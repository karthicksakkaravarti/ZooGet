import assert from "node:assert/strict";
import test from "node:test";
import {
  homeError, move, previewProducts, readAdminProducts, readHome, readWriteResult,
  sameLayout, toggleSection, validBanner, validLayout
} from "../apps/web/src/components/storefront-editor-model.ts";

const id = "ab000000-0000-4000-8000-000000000001";
const id2 = "ab000000-0000-4000-8000-000000000002";
const id3 = "ab000000-0000-4000-8000-000000000003";
const id4 = "ab000000-0000-4000-8000-000000000004";
const layout = {
  schema: 1, theme: "winter", bannerEn: "Winter sale", bannerTa: "குளிர்காலச் சலுகை",
  sections: ["campaign", "collections", "featured", "products"], featuredIds: []
};
const seed = { revision: 1, layout, canUndo: false };
const draft = { ...layout, theme: "leaf", sections: ["products", "featured"], featuredIds: [id2, id] };
const saved = { revision: 2, layout: draft, canUndo: true };

test("the editor accepts exactly one versioned, declarative Home from the admin RPC", () => {
  assert.deepEqual(readHome(seed), seed);
  for (const row of [null, [seed], {}, { ...seed, revision: 0 }, { ...seed, revision: 1.1 },
    { ...seed, revision: "1" }, { ...seed, canUndo: 0 }, { ...seed, unsupported: "text" }]) {
    assert.equal(readHome(row), null);
  }
  for (const change of [{ schema: 2 }, { theme: "custom" }, { url: "https://example.org" },
    { sections: [] }, { sections: ["campaign"] }, { sections: ["products", "products"] },
    { sections: ["products", "external"] }, { featuredIds: [id, id.toUpperCase()] },
    { featuredIds: ["unknown"] }, { featuredIds: Array.from({ length: 13 }, () => crypto.randomUUID()) }]) {
    assert.equal(validLayout({ ...layout, ...change }), false);
  }
  assert.ok(validLayout({ ...layout, theme: "sunrise", sections: ["products"],
    featuredIds: Array.from({ length: 12 }, () => crypto.randomUUID()) }));
  assert.deepEqual(readHome({ ...seed, layout: { ...layout, featuredIds: [id.toUpperCase()] } }).layout.featuredIds, [id]);
});

test("banners allow Tamil and count Unicode scalars, excluding control characters", () => {
  for (const value of ["குளிர்காலச் சலுகை", "🍊".repeat(60), "அ".repeat(60)]) {
    assert.ok(validBanner(value));
  }
  for (const value of [null, "", " \u00a0 ", "A\u2028B", "A\u0085B", "A\nB", "A\u0000B", "\ud800", "🍊".repeat(61)]) {
    assert.equal(validBanner(value), false);
  }
});

test("section ordering and product ordering never mutate the published revision", () => {
  const parts = move(layout.sections, 0, 1);
  assert.deepEqual(parts, ["collections", "campaign", "featured", "products"]);
  assert.deepEqual(move(parts, 1, -1), layout.sections);
  assert.deepEqual(move(parts, 0, -1), parts);
  assert.deepEqual(move(parts, 3, 1), parts);
  assert.deepEqual(toggleSection(parts, "products"), parts);
  const hidden = toggleSection(parts, "campaign");
  assert.deepEqual(hidden, ["collections", "featured", "products"]);
  assert.deepEqual(toggleSection(hidden, "campaign"), [...hidden, "campaign"]);
  assert.ok(!sameLayout(layout, { ...layout, sections: parts }));
  assert.ok(!sameLayout(draft, { ...draft, featuredIds: move(draft.featuredIds, 1, -1) }));
  assert.deepEqual(draft.featuredIds, [id2, id]);
});

test("the phone preview follows pick order and omits unlisted, missing and out-of-stock products", () => {
  const item = { id, name_en: "Carrot", name_ta: "கேரட்", slug: "carrot", pack_size: "1 kg", price_paise: 4200,
    revision: "123.456", category: "produce", enabled: true, available_units: 2 };
  const other = { ...item, id: id2, category: "pantry" };
  const rows = [item, other, { ...item, id: id3, enabled: false }, { ...item, id: id4, available_units: 0 }];
  assert.deepEqual(readAdminProducts(rows), rows);
  assert.deepEqual(readAdminProducts([]), []);
  for (const bad of [null, [item, item], [null], [{ ...item, enabled: "false" }], [{ ...item, price_paise: -1 }]]) {
    assert.equal(readAdminProducts(bad), null);
  }
  const data = previewProducts(rows, [id4, id3, id2, id, crypto.randomUUID()]);
  assert.deepEqual(data, { products: [item, other], featured: [other, item], groups: ["produce", "pantry"], hero: other });
  assert.equal(previewProducts(rows, [id3]).hero, item);
  assert.equal(previewProducts([], [id]).hero, undefined);
});

test("publish and undo check acknowledgements against the expected revision without an automatic retry", () => {
  assert.deepEqual(readWriteResult(saved, seed, draft), saved);
  assert.deepEqual(readWriteResult({ ...seed, revision: 3 }, saved), { ...seed, revision: 3 });
  for (const bad of [null, [saved], { ...saved, revision: 1 }, { ...saved, revision: 3 },
    { ...saved, canUndo: false }, { ...saved, layout }]) {
    assert.equal(readWriteResult(bad, seed, draft), null);
  }
  assert.equal(readWriteResult(saved, seed), null);
  for (const message of ["stale_revision", "nothing_to_undo"]) assert.equal(homeError({ message, code: "P0001" }), "stale");
  for (const message of ["forbidden", "mfa_required"]) assert.equal(homeError({ message, code: "P0001" }), "forbidden");
  assert.equal(homeError({ message: "Unauthorized", code: "42501" }), "forbidden");
  assert.equal(homeError({ message: "invalid_home_layout", code: "P0001" }), "invalid");
  assert.equal(homeError({ message: "network error", code: "" }), "unknown");
});
