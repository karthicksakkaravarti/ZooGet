#!/usr/bin/env python3
"""Capture genuine ZooGet offline preview screens on a disposable emulator."""

import argparse
import hashlib
import re
import shutil
import struct
import subprocess
import time
import xml.etree.ElementTree as ET
from pathlib import Path


PACKAGE = "app.zooget.customer"
RESOLUTION = (1080, 1920)
TOMATOES = "Tomatoes"


def run(*args, timeout=30):
    return subprocess.check_output(args, timeout=timeout)


def localized_copy(resources, language="en"):
    copy = {}
    directories = ["values"] if language == "en" else ["values", f"values-{language}"]
    for directory in directories:
        for name in ("strings.xml", "orders.xml"):
            for item in ET.parse(resources / directory / name).getroot().findall("string"):
                copy[item.attrib["name"]] = "".join(item.itertext())
    return copy


class Emulator:
    def __init__(self, adb, serial):
        if not re.fullmatch(r"emulator-[0-9]+", serial):
            raise ValueError("Pass a disposable emulator serial, such as emulator-5556")
        self.command = (adb, "-s", serial)
        if all(self.shell("getprop", prop).strip() != b"1" for prop in ("ro.kernel.qemu", "ro.boot.qemu")):
            raise ValueError("The selected device is not an Android emulator")

    def shell(self, *args):
        return run(*self.command, "shell", *args)

    def initialize(self, apk):
        if self.shell("getprop", "sys.boot_completed").strip() != b"1":
            raise ValueError("Wait for the disposable emulator to finish booting")
        self.shell("settings", "put", "global", "heads_up_notifications_enabled", "0")
        self.shell("svc", "wifi", "disable")
        self.shell("svc", "data", "disable")
        self.shell("wm", "size", "1080x1920")
        self.viewport(density=360, font_scale=1.0)
        self.shell("settings", "put", "system", "accelerometer_rotation", "0")
        self.shell("settings", "put", "system", "user_rotation", "0")
        self.shell("wm", "dismiss-keyguard")
        run(*self.command, "install", "-r", str(apk), timeout=90)
        self.shell("am", "force-stop", PACKAGE)
        if self.shell("pm", "clear", PACKAGE).strip() != b"Success":
            raise RuntimeError("Could not clear earlier app fixtures on the disposable emulator")
        self.launch()

    def viewport(self, *, density, font_scale):
        self.shell("wm", "density", str(density))
        self.shell("settings", "put", "system", "font_scale", str(font_scale))

    def launch(self):
        self.shell("am", "start", "-W", "-n", f"{PACKAGE}/.MainActivity")

    def restart(self):
        self.shell("am", "force-stop", PACKAGE)
        self.launch()

    def nodes(self):
        path = "/sdcard/zooget-store-ui.xml"
        self.shell("uiautomator", "dump", path)
        raw = run(*self.command, "exec-out", "cat", path)
        start, end = raw.find(b"<?xml"), raw.find(b"</hierarchy>")
        if start < 0 or end < start:
            raise RuntimeError("The emulator returned no accessibility hierarchy")
        return list(ET.fromstring(raw[start : end + len(b"</hierarchy>")]).iter("node"))

    def find(self, *labels, attempts=4):
        for _ in range(attempts):
            nodes = [node for node in self.nodes() if node.get("package") == PACKAGE]
            for label in filter(None, labels):
                expected = " ".join(label.split())
                for node in nodes:
                    resource = node.get("resource-id", "")
                    description = node.get("content-desc", "")
                    descriptions = [description, *description.split(", ")]
                    displayed = [node.get("text", ""), *descriptions]
                    if (resource not in (label, f"{PACKAGE}:id/{label}") and
                            all(" ".join(text.split()) != expected for text in displayed)):
                        continue
                    bounds = tuple(int(edge) for edge in re.findall(r"[0-9]+", node.get("bounds", "")))
                    if len(bounds) == 4 and bounds[0] < bounds[2] and bounds[1] < bounds[3]:
                        return bounds
            time.sleep(0.5)
        return None

    def need(self, *labels):
        bounds = self.find(*labels)
        if bounds is None:
            raise RuntimeError(f"Expected ZooGet control {labels!r} is unavailable")
        return bounds

    def tap(self, *labels):
        left, top, right, bottom = self.need(*labels)
        self.shell("input", "tap", str((left + right) // 2), str((top + bottom) // 2))
        time.sleep(0.35)

    def swipe(self, start, end):
        self.shell("input", "swipe", "520", str(start), "520", str(end), "430")
        time.sleep(0.45)

    def go_to_top(self):
        self.swipe(450, 1580)

    def search(self, copy, query, *, replace=False):
        if replace:
            self.tap("clear-catalog-search", copy["clear_catalog_search"])
        self.tap("catalog-search", copy["search_groceries"])
        self.shell("input", "text", query)
        self.need(query)
        input_state = self.shell("dumpsys", "input_method")
        if re.search(rb"(?:mInputShown|mIsInputViewShown|isInputViewShown)=true", input_state):
            self.shell("input", "keyevent", "KEYCODE_BACK")

    def screenshot(self, output):
        raw = run(*self.command, "exec-out", "screencap", "-p")
        if raw[:8] != b"\x89PNG\r\n\x1a\n" or struct.unpack(">II", raw[16:24]) != RESOLUTION:
            raise RuntimeError("Android did not return an original 1080 × 1920 PNG")
        converter = shutil.which("magick") or shutil.which("convert")
        if converter is None:
            raise RuntimeError("ImageMagick is required to export 24-bit PNGs")
        subprocess.run(
            (converter, "png:-", "-alpha", "off", "-strip", f"PNG24:{output}"),
            input=raw,
            check=True,
            timeout=30,
        )
        exported = output.read_bytes()
        if len(exported) > 8 * 1024**2 or struct.unpack(">IIBB", exported[16:26]) != (*RESOLUTION, 8, 2):
            raise RuntimeError(f"{output.name} failed the Google Play 24-bit PNG validation")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--adb", default="adb")
    parser.add_argument("--serial", required=True)
    parser.add_argument("--apk", required=True, type=Path)
    parser.add_argument("--sha256", required=True)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--resources", type=Path, default=Path("apps/android/app/src/main/res"))
    args = parser.parse_args()

    if hashlib.sha256(args.apk.read_bytes()).hexdigest() != args.sha256.lower():
        raise ValueError("The APK digest does not match the verified offline build")
    args.output.mkdir(parents=True, exist_ok=False)
    emulator = Emulator(args.adb, args.serial)
    emulator.initialize(args.apk.resolve())
    en = localized_copy(args.resources)
    ta = localized_copy(args.resources, "ta")
    add_tomatoes = ("add-tomatoes", en["add_item"].replace("%1$s", TOMATOES))
    remove_tomatoes = ("remove-tomatoes", en["remove_item"].replace("%1$s", TOMATOES))
    remove_from_basket = ("basket-remove-tomatoes", remove_tomatoes[1])

    emulator.need(en["sample_catalog"])
    emulator.need(en["check_location"])
    emulator.need(en["ordering_closed"])
    rice = emulator.need(en["add_item"].replace("%1$s", "Ponni rice"))
    dal = emulator.need(en["add_item"].replace("%1$s", "Toor dal"))
    if rice[2] > dal[0]:
        raise RuntimeError("Expected the first two catalog products in side-by-side cards")
    emulator.screenshot(args.output / "01-browse-en.png")

    emulator.tap("language-toggle", "தமிழ்")
    emulator.need(ta["sample_catalog"])
    emulator.restart()
    emulator.need(ta["sample_catalog"])
    emulator.need(ta["check_location"])
    emulator.need(ta["ordering_closed"])
    emulator.need(ta["search_groceries"])
    emulator.need(ta["add_item"].replace("%1$s", "பொன்னி அரிசி"))
    emulator.screenshot(args.output / "02-browse-ta.png")
    emulator.tap("language-toggle", "English")

    emulator.tap("category-produce", en["produce"])
    emulator.need(*add_tomatoes)
    if emulator.find(en["add_item"].replace("%1$s", "Ponni rice"), attempts=1):
        raise RuntimeError("The Produce category returned a Pantry product")
    emulator.screenshot(args.output / "03-category.png")
    emulator.tap("category-all", en["all_categories"])

    emulator.search(en, TOMATOES)
    emulator.need(*add_tomatoes)
    emulator.screenshot(args.output / "04-search.png")

    missing = "ZooGetNoMatch"
    emulator.search(en, missing, replace=True)
    emulator.need(en["search_empty"])
    if emulator.find(*add_tomatoes, attempts=1):
        raise RuntimeError("Unmatched search text still returned a product")
    emulator.screenshot(args.output / "05-search-empty.png")
    emulator.search(en, TOMATOES, replace=True)

    emulator.tap(*add_tomatoes)
    emulator.need(en["basket_count"].replace("%1$d", "1"))
    emulator.tap(*add_tomatoes)
    emulator.need(en["basket_count"].replace("%1$d", "2"))
    emulator.tap(*remove_tomatoes)
    emulator.need(en["basket_count"].replace("%1$d", "1"))
    emulator.tap(*add_tomatoes)
    emulator.tap("open-basket", en["basket_count"].replace("%1$d", "2"))
    emulator.need(en["subtotal"])
    emulator.need("₹56", "₹ 56", "₹56.00")
    emulator.screenshot(args.output / "06-basket.png")
    emulator.tap(*remove_from_basket)
    emulator.need("₹28", "₹ 28", "₹28.00")
    emulator.tap(*remove_from_basket)
    emulator.need(en["basket_empty"])

    emulator.tap(en["close"])
    if emulator.find("open-orders", en["orders"], attempts=1) is None:
        emulator.go_to_top()
    emulator.tap("open-orders", en["orders"])
    emulator.need(en["sample_tracking"])
    emulator.tap(en["order_out_for_delivery"])
    emulator.need(en["order_progress"])
    emulator.screenshot(args.output / "07-order-tracking.png")

    emulator.viewport(density=440, font_scale=1.3)
    emulator.restart()
    emulator.need(en["check_location"])
    emulator.need("catalog-search", en["search_groceries"])
    emulator.need(en["basket_count"].replace("%1$d", "0"))
    emulator.need(en["ordering_closed"])
    emulator.screenshot(args.output / "08-compact-large-type.png")

    (args.output / "smoke-results.txt").write_text(
        "English and Tamil preview catalog and closed checkout visible, including Tamil after relaunch.\n"
        "Two-column normal-width catalog, Produce filtering, search, and empty search confirmed.\n"
        "Inline basket increment/decrement, ₹56 and ₹28 totals, and empty basket confirmed.\n"
        "Sample order tracking opened.\n"
        "Compact 393dp viewport at 130% text size retained search and empty basket access.\n",
        encoding="utf-8",
    )


if __name__ == "__main__":
    main()
