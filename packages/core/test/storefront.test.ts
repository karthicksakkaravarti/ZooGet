import assert from "node:assert/strict";
import test from "node:test";
import { cityCenterHubSlug, createStorefrontClient, formatPrice, isProductImageUrl } from "../src/index.ts";

const storefront = createStorefrontClient({ url: "https://example.invalid/", publishableKey: "sb_publishable_test" });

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

test("catalog reads only the city-center hub and translates database fields", async (context) => {
  const fetchMock = context.mock.method(globalThis, "fetch", async () => Response.json([{
    id: "sku-1", slug: "toor-dal", name_en: "Toor dal", name_ta: "துவரம் பருப்பு",
    pack_size: "500 g", price_paise: 8950, category: "pantry"
  }]));

  assert.deepEqual(await storefront.getCatalog(), [{
    id: "sku-1", slug: "toor-dal", nameEn: "Toor dal", nameTa: "துவரம் பருப்பு",
    packSize: "500 g", pricePaise: 8950, category: "pantry"
  }]);
  const [endpoint, options] = fetchMock.mock.calls[0].arguments as unknown as [string, RequestInit];
  assert.equal(endpoint, "https://example.invalid/rest/v1/rpc/storefront_catalog_v1");
  assert.deepEqual(JSON.parse(String(options.body)), { p_hub_slug: cityCenterHubSlug });
  assert.equal(formatPrice(8950), "₹89.5");
});

test("invalid coordinates skip the network and invalid coverage responses cannot enable delivery", async (context) => {
  const fetchMock = context.mock.method(globalThis, "fetch", async () => Response.json([{ serviceable: "true" }]));
  assert.equal(await storefront.checkServiceability(91, 78), false);
  assert.equal(fetchMock.mock.callCount(), 0);
  await assert.rejects(storefront.checkServiceability(9.36, 78.83), /Invalid delivery coverage response/);
});

test("a failed hosted catalog never falls back to sample stock", async (context) => {
  context.mock.method(globalThis, "fetch", async () => new Response(null, { status: 503 }));
  await assert.rejects(storefront.getCatalog(), /storefront request failed/);
});
