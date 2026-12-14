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


def run(*args, timeout=30):
    return subprocess.check_output(args, timeout=timeout)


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
        self.shell("wm", "density", "360")
        self.shell("settings", "put", "system", "accelerometer_rotation", "0")
        self.shell("settings", "put", "system", "user_rotation", "0")
        self.shell("wm", "dismiss-keyguard")
        run(*self.command, "install", "-r", str(apk), timeout=90)
        self.shell("am", "force-stop", PACKAGE)
        if self.shell("pm", "clear", PACKAGE).strip() != b"Success":
            raise RuntimeError("Could not clear earlier app fixtures on the disposable emulator")
        self.shell("am", "start", "-W", "-n", f"{PACKAGE}/.MainActivity")

    def nodes(self):
        path = "/sdcard/zooget-store-ui.xml"
        self.shell("uiautomator", "dump", path)
        raw = run(*self.command, "exec-out", "cat", path)
        start, end = raw.find(b"<?xml"), raw.find(b"</hierarchy>")
        if start < 0 or end < start:
            raise RuntimeError("The emulator returned no accessibility hierarchy")
        return list(ET.fromstring(raw[start : end + len(b"</hierarchy>")]).iter("node"))

    def find(self, label, attempts=4):
        for _ in range(attempts):
            for node in self.nodes():
                if node.get("package") != PACKAGE:
                    continue
                if label in (node.get("text"), node.get("content-desc")):
                    bounds = tuple(int(edge) for edge in re.findall(r"[0-9]+", node.get("bounds", "")))
                    if len(bounds) == 4 and bounds[0] < bounds[2] and bounds[1] < bounds[3]:
                        return bounds
            time.sleep(0.5)
        return None

    def need(self, label):
        bounds = self.find(label)
        if bounds is None:
            raise RuntimeError(f"Expected ZooGet control {label!r} is unavailable")
        return bounds

    def tap(self, label):
        left, top, right, bottom = self.need(label)
        self.shell("input", "tap", str((left + right) // 2), str((top + bottom) // 2))
        time.sleep(0.35)

    def swipe(self, start, end):
        self.shell("input", "swipe", "520", str(start), "520", str(end), "430")
        time.sleep(0.45)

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
    args = parser.parse_args()

    if hashlib.sha256(args.apk.read_bytes()).hexdigest() != args.sha256.lower():
        raise ValueError("The APK digest does not match the verified offline build")
    args.output.mkdir(parents=True, exist_ok=False)
    emulator = Emulator(args.adb, args.serial)
    emulator.initialize(args.apk.resolve())

    emulator.need("Sample catalog")
    emulator.need("Groceries for the city center")
    emulator.need("Add Ponni rice")
    emulator.screenshot(args.output / "01-browse.png")

    emulator.tap("Search groceries")
    emulator.shell("input", "text", "Tomatoes")
    emulator.shell("input", "keyevent", "KEYCODE_BACK")
    if emulator.find("Add Tomatoes", attempts=1) is None:
        emulator.swipe(1490, 1060)
    emulator.need("Add Tomatoes")
    emulator.screenshot(args.output / "02-search.png")
    emulator.tap("Add Tomatoes")
    emulator.tap("Add Tomatoes")
    emulator.tap("Basket (2)")
    emulator.need("Item subtotal")
    emulator.screenshot(args.output / "03-basket.png")

    emulator.tap("Close")
    if emulator.find("Orders", attempts=1) is None:
        emulator.swipe(530, 1620)
    emulator.tap("Orders")
    emulator.need("Sample tracking")
    emulator.tap("Out for delivery")
    emulator.need("Delivery progress")
    emulator.screenshot(args.output / "04-order-tracking.png")


if __name__ == "__main__":
    main()
