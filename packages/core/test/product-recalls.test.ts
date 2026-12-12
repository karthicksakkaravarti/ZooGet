import assert from "node:assert/strict";
import test from "node:test";
import { cityCenterHubSlug, createStorefrontClient } from "../src/index.ts";

const url = "https://ylmsejecbgavymaqscjt.supabase.co";
const publishableKey = "sb_publishable_fixture";
const store = createStorefrontClient({ url, publishableKey });
const token = "staff-session";
const lotId = "10000000-0000-4000-8000-000000000001";
const productId = "20000000-0000-4000-8000-000000000001";
const orderId = "30000000-0000-4000-8000-000000000001";
const recallId = "40000000-0000-4000-8000-000000000001";
const lotCode = "QA.Batch-03";
const supplier = "Test Supplier";
const reason = "Seal integrity check";
const receivedAt = "2026-12-13T04:00:00Z";
const lot = { lot_id: lotId, product_id: productId, product_name: "Ponni rice", lot_code: lotCode, supplier,
  received_units: 4, received_at: receivedAt, active: true, storefront_enabled: true, available_units: 4,
  recall_id: null, recall_reason: null, recalled_at: null, quarantined_units: null };
const recalled = { ...lot, recall_id: recallId, recall_reason: reason, recalled_at: "2026-12-13T04:30:00Z",
  quarantined_units: 2, storefront_enabled: false, available_units: 2 };

test("staging receipt, picked lot confirmation and recall send only scoped staff input", async context => {
  const data = [[lot], [lot], [lot], true, [recalled]];
  const fetcher = context.mock.method(globalThis, "fetch", async () => Response.json(data.shift()));
  const [listed] = await store.getHubRecallLots(token);
  assert.equal(listed.lotCode, lotCode);
  const receipt = { productId, lotCode: " " + lotCode, supplier, units: 4 };
  assert.deepEqual(await store.receiveInventoryLot(receipt, token), listed);
  assert.deepEqual(await store.receiveInventoryLot(receipt, token), listed);
  await store.confirmPickedLot({ orderId, productId, lotCode }, token);
  assert.equal((await store.startProductRecall(lotId, reason, token)).quarantinedUnits, 2);
  const calls = fetcher.mock.calls.map(call => call.arguments as unknown as [string, RequestInit]);
  assert.ok(calls.every(([, init]) => new Headers(init.headers).get("authorization") === `Bearer ${token}`));
  assert.equal(calls[0][0], url + "/rest/v1/rpc/hub_recall_lots_v1");
  assert.deepEqual(JSON.parse(String(calls[0][1].body)), { p_hub_slug: cityCenterHubSlug });
  assert.deepEqual(JSON.parse(String(calls[1][1].body)), {
    p_hub_slug: cityCenterHubSlug, p_product_id: productId, p_lot_code: lotCode, p_supplier: supplier, p_units: 4
  });
  assert.equal(calls[1][1].body, calls[2][1].body);
  assert.deepEqual(JSON.parse(String(calls[3][1].body)), { p_order_id: orderId, p_product_id: productId, p_lot_code: lotCode });
  assert.deepEqual(JSON.parse(String(calls[4][1].body)), { p_lot_id: lotId, p_reason: reason });
});

test("recall lookup keeps exact and unverified counts and omits private customer details", async context => {
  const fetcher = context.mock.method(globalThis, "fetch", async () => Response.json({
    orders: [{ order_id: orderId, status: "delivered", quantity: 1, pick_verified: true, internal_contact: "private" }],
    total_count: 26, unverified_count: 3
  }));
  const result = await store.getHubRecallOrders(recallId, 25, token);
  assert.deepEqual(result, {
    orders: [{ orderId, status: "delivered", quantity: 1, pickVerified: true }], totalCount: 26, unverifiedCount: 3
  });
  const [calledUrl, init] = fetcher.mock.calls[0].arguments as unknown as [string, RequestInit];
  assert.equal(calledUrl, url + "/rest/v1/rpc/hub_recall_orders_v1");
  assert.deepEqual(JSON.parse(String(init.body)), { p_recall_id: recallId, p_offset: 25 });
});

test("recall actions reject non-staging and mismatched or still-sellable acknowledgement", async context => {
  const data = [[{ ...recalled, storefront_enabled: true }], [{ ...recalled, lot_id: orderId }]];
  const fetcher = context.mock.method(globalThis, "fetch", async () => Response.json(data.shift()));
  const other = createStorefrontClient({ url: "https://example.invalid", publishableKey });
  await assert.rejects(other.startProductRecall(lotId, reason, token), { code: "wrong_environment" });
  await assert.rejects(store.getHubRecallOrders(recallId, 0, ""), { code: "forbidden" });
  assert.equal(fetcher.mock.callCount(), 0);
  await assert.rejects(store.startProductRecall(lotId, reason, token), { code: "unknown" });
  await assert.rejects(store.startProductRecall(lotId, reason, token), { code: "unknown" });
});

test("unverified lot and recall flags suppress stale queue actions", async context => {
  const row = { order_id: orderId, status: "picking", updated_at: receivedAt, created_at: receivedAt,
    is_test_order: true, subtotal_paise: 2_500, rider_id: null, latitude: null, longitude: null,
    allowed_actions: ["pack"], trace_lots: [{ product_id: productId, lot_code: lotCode, quantity: 1, pick_verified: false }],
    items: [{ product_id: productId, name_en: "Ponni rice", name_ta: "பொன்னி அரிசி", quantity: 1, unit_price_paise: 2_500 }] };
  context.mock.method(globalThis, "fetch", async () =>
    Response.json({ roles: ["picker"], riders: [], orders: [row, { ...row, recall_hold: true }] }));
  const [awaitingVerification, affected] = (await store.getHubFulfillment(token)).orders;
  assert.equal(awaitingVerification.traceLots?.[0].lotCode, lotCode);
  assert.deepEqual(awaitingVerification.allowedActions, []);
  assert.equal(affected.recallHold, true);
  assert.deepEqual(affected.allowedActions, []);
});
