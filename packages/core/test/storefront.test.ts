import assert from "node:assert/strict";
import test from "node:test";
import { cityCenterHubSlug, createStorefrontClient, filterCatalogProducts, formatPrice, isProductImageUrl } from "../src/index.ts";

const storefront = createStorefrontClient({ url: "https://example.invalid/", publishableKey: "sb_publishable_test" });
const riceRow = {
  id: "sku-1", slug: "ponni-rice", name_en: "Ponni rice", name_ta: "பொன்னி அரிசி",
  pack_size: "500 g", price_paise: 8950, category: "pantry"
} as const;
const rice = {
  id: riceRow.id, slug: riceRow.slug, nameEn: riceRow.name_en, nameTa: riceRow.name_ta,
  packSize: riceRow.pack_size, pricePaise: riceRow.price_paise, category: riceRow.category
};
const photo = "https://media.example.com/catalog/ponni%20rice.webp";
const endpoint = (version: number) => `https://example.invalid/rest/v1/rpc/storefront_catalog_v${version}`;
const catalogV3 = { ...riceRow, image_url: null, aliases_en: [], aliases_ta: [] };
const noPack = { printed_mrp_paise: null, label_en: null, label_ta: null };
const noDates = { expiry_kind: null, printed_expiry: null, printed_best_before: null };
const missing = () => Response.json({ code: "PGRST202" }, { status: 404 });

test("admin product photo links require an HTTPS hostname and a direct public path", () => {
  assert.ok(isProductImageUrl("https://media.example.com/catalog/ponni%20rice.webp"));
  assert.ok(isProductImageUrl("https://zoo-get.vercel.app/catalog/rice@2x.png"));
  for (const value of [
    "http://media.example.com/product.webp",
    "https://user:secret@media.example.com/product.webp",
    "https://media.example.com:8080/product.webp",
    "https://media.example.com/product.webp?token=secret",
    "https://media.example.com/product.webp#fragment",
    "https://media.example.com/",
    "https://images.Internal/product.webp",
    "https://127.0.0.1/product.webp",
    "https://media.example.com/product.webp\n",
    "https://media.example.com/product%co.webp",
    `https://media.example.com/${"x".repeat(512)}`
  ]) assert.equal(isProductImageUrl(value), false, value);
});

test("versioned catalog reads city-center pack details and precise dates without internal lot fields", async (context) => {
  const labelEn = "Ingredients: rice\nPacked in India\t500 g";
  const labelTa = "உள்ளடக்கம்: அரிசி\nபொதி: 500 கிராம்";
  const fetchMock = context.mock.method(globalThis, "fetch", async () => Response.json([{
    ...riceRow, image_url: photo, aliases_en: [" Café rice ".normalize("NFD")],
    aliases_ta: ["கொட்டை அரிசி".normalize("NFD")],
    printed_mrp_paise: 9_990, label_en: labelEn, label_ta: labelTa, expiry_kind: "use_by",
    printed_expiry: "2028-02-29", printed_best_before: "2028-01",
    sell_through_on: "2028-01-15", date_evidence_reference: "Internal-code"
  }]));

  assert.deepEqual(await storefront.getCatalog(), [{ ...rice, imageUrl: photo, aliasesEn: ["Café rice"], aliasesTa: ["கொட்டை அரிசி"],
    printedMrpPaise: 9_990, labelEn, labelTa, expiryKind: "use_by", printedExpiry: "2028-02-29", printedBestBefore: "2028-01" }]);
  const [url, options] = fetchMock.mock.calls[0].arguments as unknown as [string, RequestInit];
  assert.equal(url, endpoint(5));
  assert.equal(options.method, "POST");
  assert.deepEqual(JSON.parse(String(options.body)), { p_hub_slug: cityCenterHubSlug });
  assert.equal(formatPrice(8950), "₹89.5");
});

test("empty versioned metadata retains the unextended product shape", async (context) => {
  const fetchMock = context.mock.method(globalThis, "fetch", async () => Response.json([{ ...catalogV3, ...noPack, ...noDates }]));
  assert.deepEqual(await storefront.getCatalog(), [rice]);
  assert.deepEqual(fetchMock.mock.calls.map(call => call.arguments[0]), [endpoint(5)]);
});

test("a missing v5 RPC retains v4 independent printed MRP and bilingual labels", async (context) => {
  const labelEn = "🥬".repeat(1_000);
  const labelTa = "அரிசி";
  const fetchMock = context.mock.method(globalThis, "fetch", async (url: string) => url === endpoint(5) ? missing() : Response.json([
    { ...catalogV3, ...noPack, printed_mrp_paise: rice.pricePaise },
    { ...catalogV3, ...noPack, id: "sku-2", label_en: labelEn, label_ta: labelTa }
  ]));
  assert.deepEqual(await storefront.getCatalog(), [
    { ...rice, printedMrpPaise: rice.pricePaise }, { ...rice, id: "sku-2", labelEn, labelTa }
  ]);
  assert.deepEqual(fetchMock.mock.calls.map(call => call.arguments[0]), [endpoint(5), endpoint(4)]);
});

test("v5 allows best-before alone or expiry alone with month precision", async context => {
  const row = { ...catalogV3, ...noPack, ...noDates };
  context.mock.method(globalThis, "fetch", async () => Response.json([
    { ...row, printed_best_before: "2028-06" },
    { ...row, id: "sku-2", expiry_kind: "expiry", printed_expiry: "2028-09" }
  ]));
  assert.deepEqual(await storefront.getCatalog(), [
    { ...rice, printedBestBefore: "2028-06" },
    { ...rice, id: "sku-2", expiryKind: "expiry", printedExpiry: "2028-09" }
  ]);
});

test("v5 rejects missing, conflicting or impossible lot dates without a legacy retry", async context => {
  const invalid = [
    { expiry_kind: undefined }, { printed_expiry: undefined }, { printed_best_before: undefined },
    { expiry_kind: "expiry" }, { printed_expiry: "2028-07" },
    { expiry_kind: "unknown", printed_expiry: "2028-07" },
    { expiry_kind: "use_by", printed_expiry: "2026-02-29" },
    { printed_best_before: "2028-04-31" }, { printed_best_before: "2028-07-01T00:00:00Z" },
    { printed_best_before: "2028-13" }, { printed_best_before: "2028-06\n" }, { printed_best_before: "0000-01" }
  ];
  let dates: Record<string, unknown> = {};
  const mock = context.mock.method(globalThis, "fetch", async () => Response.json([{ ...catalogV3, ...noPack, ...noDates, ...dates }]));
  for (const item of invalid) {
    dates = item;
    await assert.rejects(storefront.getCatalog(), /Invalid catalog response/);
  }
  assert.deepEqual(mock.mock.calls.map(call => call.arguments[0]), invalid.map(() => endpoint(5)));
});

test("v4 rejects malformed pack disclosures without a legacy retry", async (context) => {
  const labelPair = { label_en: "Ingredients: rice", label_ta: "அரிசி" };
  const invalid = [
    { printed_mrp_paise: undefined }, { printed_mrp_paise: -1 }, { printed_mrp_paise: rice.pricePaise - 1 },
    { printed_mrp_paise: rice.pricePaise + 0.5 }, { printed_mrp_paise: "8999" }, { printed_mrp_paise: 2_147_483_648 },
    { label_en: undefined }, { label_ta: undefined }, { label_en: labelPair.label_en }, { label_ta: labelPair.label_ta },
    { ...labelPair, label_en: " \t\n " }, { ...labelPair, label_ta: 100 },
    { ...labelPair, label_en: "Cafe\u0301" }, { ...labelPair, label_ta: "🥬".repeat(1_001) },
    { ...labelPair, label_en: "Rice\rPack" }, { ...labelPair, label_ta: "அரிசி\u0085" }
  ];
  let pack: Record<string, unknown> = {};
  const fetchMock = context.mock.method(globalThis, "fetch", async (url: string) => url === endpoint(5)
    ? missing() : Response.json([{ ...catalogV3, ...noPack, ...pack }]));
  for (const input of invalid) {
    pack = input;
    await assert.rejects(storefront.getCatalog(), /Invalid catalog response/);
  }
  assert.deepEqual(fetchMock.mock.calls.map(call => call.arguments[0]), invalid.flatMap(() => [endpoint(5), endpoint(4)]));
});

test("missing v5 and v4 RPCs retain v3 aliases", async (context) => {
  const fetchMock = context.mock.method(globalThis, "fetch", async (url: string) => url === endpoint(3)
    ? Response.json([{ ...catalogV3, aliases_en: ["Ponni grain"] }]) : missing());
  assert.deepEqual(await storefront.getCatalog(), [{ ...rice, aliasesEn: ["Ponni grain"] }]);
  assert.deepEqual(fetchMock.mock.calls.map(call => call.arguments[0]), [endpoint(5), endpoint(4), endpoint(3)]);
});

test("missing v5 through v3 RPCs fall back to v2 and keep a valid photo", async (context) => {
  const fetchMock = context.mock.method(globalThis, "fetch", async (url: string) => url === endpoint(2)
    ? Response.json([{ ...riceRow, image_url: photo }]) : missing());
  assert.deepEqual(await storefront.getCatalog(), [{ ...rice, imageUrl: photo }]);
  assert.deepEqual(fetchMock.mock.calls.map(call => call.arguments[0]), [endpoint(5), endpoint(4), endpoint(3), endpoint(2)]);
});

test("four missing versioned RPCs fall back to the original product contract", async (context) => {
  const fetchMock = context.mock.method(globalThis, "fetch", async (url: string) => url === endpoint(1)
    ? Response.json([riceRow])
    : missing());
  assert.deepEqual(await storefront.getCatalog(), [rice]);
  assert.deepEqual(fetchMock.mock.calls.map(call => call.arguments[0]), [endpoint(5), endpoint(4), endpoint(3), endpoint(2), endpoint(1)]);
});

test("catalog validates both v3 alias arrays without downgrading on malformed data", async (context) => {
  const invalid = [undefined, null, { alias: "rice" }, [10], [" "], ["a\n"], ["🥭".repeat(81)],
    Array.from({ length: 9 }, (_, index) => `Alias ${index}`)];
  let aliases: unknown;
  const fetchMock = context.mock.method(globalThis, "fetch", async (url: string) => url !== endpoint(3) ? missing() : Response.json([{
    ...catalogV3, aliases_ta: aliases
  }]));
  for (const value of invalid) {
    aliases = value;
    await assert.rejects(storefront.getCatalog(), /Invalid catalog response/);
  }
  assert.deepEqual(fetchMock.mock.calls.map(call => call.arguments[0]), invalid.flatMap(() => [endpoint(5), endpoint(4), endpoint(3)]));
});

test("catalog search matches canonical English and Tamil names and aliases with category filtering", () => {
  const ponni = { ...rice, aliasesEn: ["Café rice"], aliasesTa: ["கொட்டை அரிசி"] };
  const detergent = { ...rice, id: "sku-2", slug: "soap", nameEn: "Dish soap", nameTa: "சோப்பு",
    category: "household" as const, aliasesEn: ["Rice cookware cleaner"] };
  const products = [ponni, detergent];
  assert.deepEqual(filterCatalogProducts(products, { category: "all", search: "  PONNI  " }), [ponni]);
  assert.deepEqual(filterCatalogProducts(products, { category: "all", search: "CAFE\u0301" }), [ponni]);
  assert.deepEqual(filterCatalogProducts(products, { category: "all", search: "கொட்டை".normalize("NFD") }), [ponni]);
  assert.deepEqual(filterCatalogProducts(products, { category: "household", search: "RICE" }), [detergent]);
  assert.deepEqual(filterCatalogProducts(products, { category: "produce", search: " " }), []);
  assert.deepEqual(filterCatalogProducts(products, { category: "pantry", search: "500 G" }), []);
  assert.deepEqual(filterCatalogProducts(products, { category: "pantry", search: "500 G", includePackSize: true }), [ponni]);
});

test("invalid coordinates skip the network and invalid coverage responses cannot enable delivery", async (context) => {
  const fetchMock = context.mock.method(globalThis, "fetch", async () => Response.json([{ serviceable: "true" }]));
  assert.equal(await storefront.checkServiceability(91, 78), false);
  assert.equal(fetchMock.mock.callCount(), 0);
  await assert.rejects(storefront.checkServiceability(9.36, 78.83), /Invalid delivery coverage response/);
});

test("a failed hosted catalog never falls back to sample stock", async (context) => {
  const failures = [
    { status: 503, code: "PGRST202" },
    { status: 404, code: "PGRST205" },
    { status: 403, code: "42501" }
  ];
  let failure = failures[0];
  const fetchMock = context.mock.method(globalThis, "fetch", async () => Response.json({ code: failure.code }, { status: failure.status }));
  for (const response of failures) {
    failure = response;
    await assert.rejects(storefront.getCatalog(), /storefront request failed/);
  }
  assert.deepEqual(fetchMock.mock.calls.map(call => call.arguments[0]), failures.map(() => endpoint(5)));
});
