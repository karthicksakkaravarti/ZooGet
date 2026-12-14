import assert from "node:assert/strict";
import { registerHooks } from "node:module";
import test from "node:test";

const parserUrl = new URL("../apps/web/src/components/catalog-draft-csv.ts", import.meta.url);
const modelUrl = new URL("./admin-model.ts", parserUrl);
// Match Next's module handling for these two source files in Node's test runner.
const hook = registerHooks({
  resolve(specifier, context, nextResolve) {
    const resolved = nextResolve(context.parentURL === parserUrl.href && specifier === "./admin-model"
      ? modelUrl.href : specifier, context);
    return resolved.url === parserUrl.href || resolved.url === modelUrl.href
      ? { ...resolved, format: "module-typescript" } : resolved;
  }
});
const { catalogDraftCsvHeader, maxCatalogDraftCsvBytes, maxCatalogDraftCsvRows, parseCatalogDraftCsv } =
  await import(parserUrl.href).finally(() => hook.deregister());

const header = "slug,name_en,name_ta,pack_size,category,price_rupees,image_url";
const validLine = "rice-1kg,Ponni rice,பொன்னி அரிசி,1 kg,pantry,58.05,";
const rice = {
  slug: "rice-1kg", name_en: "Ponni rice", name_ta: "பொன்னி அரிசி", pack_size: "1 kg",
  category: "pantry", price_paise: 5805, image_url: null
};

function parse(data) {
  return parseCatalogDraftCsv(header + "\n" + data);
}

test("decodes UTF-8 BOM, CRLF, commas and escaped quotes and returns canonical draft fields", () => {
  assert.equal(catalogDraftCsvHeader, header);
  const url = "https://images.example.com/catalog/ponni%20rice.png";
  const row = 'rice-1kg,"Rice, ""Ponni""","பொன்னி அரிசி",1 kg,pantry,58.05,' + url;
  const next = "milk-500ml, Milk , பால் ,500 ml,produce,25.5,";
  assert.deepEqual(parseCatalogDraftCsv("\uFEFF" + header + "\r\n" + row + "\r\n" + next), {
    rows: [
      { ...rice, name_en: 'Rice, "Ponni"', image_url: url },
      { slug: "milk-500ml", name_en: "Milk", name_ta: "பால்", pack_size: "500 ml",
        category: "produce", price_paise: 2550, image_url: null }
    ]
  });
});

test("quoted column labels and multiline product names preserve CSV field boundaries", () => {
  const quotedHeader = header.split(",").map(field => '"' + field + '"').join(",");
  const row = 'rice-1kg,"Ponni\r\nrice",பொன்னி அரிசி,1 kg,pantry,58.05,""';
  assert.deepEqual(parseCatalogDraftCsv(quotedHeader + "\r\n" + row + "\r\n"), {
    rows: [{ ...rice, name_en: "Ponni\r\nrice" }]
  });
  assert.deepEqual(parse(row + "\r\n\r\n" + validLine), { error: "duplicate_slug", line: 5 });
  assert.deepEqual(parse(validLine.slice(0, -1)), { rows: [rice] });
});

test("file headers are exact and a header-only file cannot submit drafts", () => {
  for (const wrong of [
    "",
    "slug,name_en,name_ta,pack_size,category,image_url,price_rupees",
    header.replace("slug", "Slug"),
    header.replace(",image_url", ""),
    header + ",enabled",
    "\n" + header
  ]) assert.deepEqual(parseCatalogDraftCsv(wrong), { error: "invalid_header", line: 1 });
  assert.deepEqual(parseCatalogDraftCsv(header + "\r\n\r\n  \n"), { error: "empty_catalog", line: 2 });
});

test("malformed CSV never returns a partial batch and reports the first bad record's line", () => {
  for (const malformed of [
    validLine.replace("Ponni rice", '"Ponni rice'),
    validLine.replace("Ponni rice", 'Ponni "rice'),
    validLine.replace("Ponni rice", '"Ponni" rice'),
    validLine.slice(0, validLine.indexOf(",58.05")),
    validLine + ",extra"
  ]) assert.deepEqual(parse(validLine + "\n" + malformed), { error: "invalid_csv", line: 3 });
});

test("enforces the draft count and UTF-8 file size boundary", () => {
  const batch = Array.from({ length: maxCatalogDraftCsvRows }, (_, index) =>
    validLine.replace("rice-1kg", "rice-" + index)).join("\n");
  assert.equal(maxCatalogDraftCsvRows, 500);
  assert.equal(parse(batch).rows?.length, 500);
  assert.deepEqual(parse(batch + "\nrice-extra" + validLine.slice("rice-1kg".length)),
    { error: "too_many_rows", line: 502 });
  const base = header + "\n" + validLine + "\n";
  const atLimit = base + " ".repeat(maxCatalogDraftCsvBytes - Buffer.byteLength(base));
  assert.deepEqual(parseCatalogDraftCsv(atLimit), { rows: [rice] });
  assert.deepEqual(parseCatalogDraftCsv(atLimit + " "), { error: "file_too_large", line: 1 });
  assert.deepEqual(parse("அ".repeat(Math.ceil(maxCatalogDraftCsvBytes / 3))), { error: "file_too_large", line: 1 });
});

test("books an exact positive INR price in int32 paise", () => {
  for (const [amount, paise] of [["0.01", 1], ["1.2", 120], ["21", 2100], ["21474836.47", 2147483647]]) {
    assert.equal(parse(validLine.replace("58.05", amount)).rows?.[0].price_paise, paise);
  }
  for (const amount of ["", "0", "-1", "1e2", "19.999", "21474836.48", "₹58.05", '"1,000"']) {
    assert.deepEqual(parse(validLine.replace("58.05", amount)), { error: "invalid_product", line: 2 });
  }
});

test("accepts the catalog's Unicode field limits and rejects invalid identifiers and fields", () => {
  assert.equal(parse(validLine.replace("Ponni rice", "🌾".repeat(120))).rows?.[0].name_en, "🌾".repeat(120));
  for (const invalid of [
    validLine.replace("rice-1kg", "Rice-1kg"),
    validLine.replace("rice-1kg", "r".repeat(81)),
    validLine.replace("rice-1kg", "rice--1kg"),
    validLine.replace("Ponni rice", "🌾".repeat(121)),
    validLine.replace("பொன்னி அரிசி", ""),
    validLine.replace("பொன்னி அரிசி", "அ".repeat(121)),
    validLine.replace("1 kg", "x".repeat(61)),
    validLine.replace("1 kg", "1\u0000 kg"),
    validLine.replace("pantry", "other")
  ]) assert.deepEqual(parse(invalid), { error: "invalid_product", line: 2 });
});

test("image links use the catalog's HTTPS path policy", () => {
  for (const url of [
    "http://images.example.com/catalog/rice.png",
    "https://images.example.com/catalog/rice.png?token=private",
    "https://images.example.com/catalog/rice.png#detail",
    "https://admin@images.example.com/catalog/rice.png",
    "https://images.storage.internal/catalog/rice.png",
    "https://images.example.com/"
  ]) assert.deepEqual(parse(validLine + url), { error: "invalid_product_image", line: 2 });
});
