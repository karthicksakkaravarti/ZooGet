import assert from "node:assert/strict";
import test from "node:test";
import { defaultDesign, isStoreDesign, makeBlock, visibleBlocks } from "../packages/core/src/store-design.ts";
import {
  addBlock, addTheme, addTab, canInsert, lowContrast, maxBlocks, maxTabs, maxThemes,
  needsTitle, palette, pickerLimit, place, placeProduct, removeTab, removeTheme, validLabel,
} from "../apps/web/src/components/design-tools-model.ts";

test("drop gaps and arrow controls use the same immutable move in either direction", () => {
  const list = Object.freeze(["a", "b", "c", "d"]);
  assert.deepEqual(place(list, "b", 4), ["a", "c", "d", "b"]);
  assert.deepEqual(place(list, "c", 0), ["c", "a", "b", "d"]);
  assert.deepEqual(place(list, "b", 3), ["a", "c", "b", "d"]);
  assert.deepEqual(place(list, "b", 0), ["b", "a", "c", "d"]);
  assert.deepEqual(place(list, "x", 2), ["a", "b", "x", "c", "d"]);
  for (const gap of [1, 2, -1, 5, .5, NaN]) assert.equal(place(list, "b", gap), list);
});

test("all palette entries can be inserted, except a second tabs or search block", () => {
  const seed = defaultDesign();
  for (const kind of palette) {
    const next = addBlock(seed, kind, "sample", 1);
    if (kind === "search" || kind === "tabs") {
      assert.equal(seed, next);
      const other = seed.blocks.filter(block => block.kind !== kind);
      assert.equal(canInsert(other, kind), true);
    } else {
      assert.deepEqual(next.blocks[1], makeBlock(kind, "sample"));
      assert.ok(isStoreDesign(next));
    }
  }
  assert.equal(addBlock(seed, "text", "search", 1), seed);
  assert.equal(addBlock(seed, "text", "new", -1), seed);
  let full = seed;
  while (full.blocks.length < maxBlocks) full = addBlock(full, "text", "b" + full.blocks.length, 1);
  assert.ok(isStoreDesign(full));
  assert.equal(addBlock(full, "spacer", "extra", 1), full);
});

test("block copies preserve styling, scope and picks without sharing arrays", () => {
  const seed = defaultDesign();
  const shelf = seed.blocks.find(block => block.kind === "shelf");
  shelf.productIds = ["02db0879-bfb2-4665-9848-ae3103ad9e40"];
  shelf.foreground = "#172B44";
  const next = addBlock(seed, "shelf", "shelf_copy", 2, shelf);
  assert.deepEqual(next.blocks[2], { ...shelf, id: "shelf_copy" });
  assert.ok(isStoreDesign(next));
  next.blocks[2].productIds.pop();
  next.blocks[2].tabIds.pop();
  assert.equal(shelf.productIds.length, 1);
  assert.deepEqual(shelf.tabIds, ["all"]);
});

test("cloning a shop tab keeps its scoped blocks and manual product list", () => {
  const seed = defaultDesign();
  const tab = seed.tabs[0];
  tab.source = "manual";
  tab.productIds = ["02db0879-bfb2-4665-9848-ae3103ad9e40"];
  const next = addTab(seed, "clone", tab);
  const clone = next.tabs.at(-1);
  assert.deepEqual(clone.productIds, tab.productIds);
  assert.notEqual(clone.productIds, tab.productIds);
  assert.equal(clone.en, "All (2)");
  assert.equal(clone.ta, tab.ta + " (2)");
  assert.deepEqual(visibleBlocks(next, "clone"), visibleBlocks(next, tab.id));
  assert.equal(next.defaultTabId, seed.defaultTabId);
  assert.ok(isStoreDesign(next));
  assert.equal(addTab(next, "clone"), next);
  let full = next;
  while (full.tabs.length < maxTabs) full = addTab(full, "tab" + full.tabs.length);
  assert.equal(new Set(full.tabs.map(t => t.en)).size, maxTabs);
  assert.equal(new Set(full.tabs.map(t => t.ta)).size, maxTabs);
  assert.ok(isStoreDesign(full));
  assert.equal(addTab(full, "extra"), full);
});

test("removing a tab clears links and hides exclusive blocks instead of exposing them", () => {
  const seed = defaultDesign();
  const banner = makeBlock("banner", "banner");
  banner.target = "all";
  banner.tabIds = ["all", "produce"];
  seed.blocks.push(banner);
  const next = removeTab(seed, "all");
  assert.equal(next.defaultTabId, "produce");
  assert.equal(next.blocks.at(-1).target, "");
  assert.deepEqual(next.blocks.at(-1).tabIds, ["produce"]);
  assert.equal(next.blocks.at(-1).hidden, false);
  assert.deepEqual(visibleBlocks(next, "produce").map(b => b.id), ["search", "tabs", "grid", "banner"]);
  assert.ok(isStoreDesign(next));
  assert.equal(banner.target, "all");
  const exclusive = { ...seed, blocks: seed.blocks.filter(b => b.kind === "shelf") };
  assert.equal(removeTab(exclusive, "all"), exclusive);
  const onlyTab = { ...seed, tabs: [seed.tabs[0]] };
  assert.equal(removeTab(onlyTab, "all"), onlyTab);
});

test("custom themes become selected, can be cloned and always have a valid fallback", () => {
  const seed = defaultDesign();
  const fresh = addTheme(seed, "custom", false);
  assert.equal(fresh.themeId, "custom");
  fresh.themes.at(-1).name = "🌱".repeat(40);
  fresh.themes.at(-1).canvas = "#001122";
  const copy = addTheme(fresh, "clone", true);
  assert.equal(copy.themeId, "clone");
  assert.equal(copy.themes.at(-1).canvas, "#001122");
  assert.equal(Array.from(copy.themes.at(-1).name).length, 40);
  assert.ok(isStoreDesign(copy));
  assert.equal(removeTheme(copy, "clone").themeId, seed.themeId);
  assert.equal(removeTheme(copy, "winter").themeId, "clone");
  const only = { ...seed, themes: [seed.themes[0]] };
  assert.equal(removeTheme(only, only.themeId), only);
  let full = copy;
  while (full.themes.length < maxThemes) full = addTheme(full, "theme" + full.themes.length, false);
  assert.ok(isStoreDesign(full));
  assert.equal(addTheme(full, "extra", true), full);
});

test("manual picks allow moving existing unavailable items, reject hidden additions, and cap new picks", () => {
  const ids = ["a", "b"];
  assert.equal(placeProduct(ids, "c", 1, false), ids);
  assert.deepEqual(placeProduct(ids, "c", 1, true), ["a", "c", "b"]);
  assert.deepEqual(placeProduct(ids, "a", 2, false), ["b", "a"]);
  const full = Array.from({ length: pickerLimit }, (_, i) => String(i));
  assert.equal(placeProduct(full, "extra", 0, true), full);
  const moved = placeProduct(full, "0", full.length, false);
  assert.equal(moved.length, pickerLimit);
  assert.equal(moved.at(-1), "0");
});

test("form copy checks match shared scalar and optional image-title rules", () => {
  assert.ok(validLabel("தமிழ் 🌱", 7, true));
  assert.ok(!validLabel("தமிழ் 🌱", 6, true));
  for (const text of [" ", "\u0085", "\u2028", "\u2029", "\u0001", "\ud800"]) {
    assert.ok(!validLabel(text, 160, true));
  }
  for (const kind of palette) {
    const block = makeBlock(kind, "sample");
    block.en = "";
    const draft = { ...defaultDesign(), blocks: [block] };
    assert.equal(needsTitle(block), !isStoreDesign(draft));
    block.image = "02db0879-bfb2-4665-9848-ae3103ad9e40.jpg";
    assert.equal(needsTitle(block), !isStoreDesign(draft));
  }
});

test("readability warning checks actual contrast for light and dark canvases", () => {
  assert.equal(lowContrast("#FFFFFF", "#0B2245"), false);
  assert.equal(lowContrast("#101010", "#FEFEFE"), false);
  assert.equal(lowContrast("#778899", "#667788"), true);
});
