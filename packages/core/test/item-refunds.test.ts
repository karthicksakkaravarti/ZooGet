import assert from "node:assert/strict";
import test from "node:test";
import { cityCenterHubSlug, createStorefrontClient } from "../src/index.ts";

const staging = "https://ylmsejecbgavymaqscjt.supabase.co";
const store = createStorefrontClient({ url: staging, publishableKey: "sb_publishable_fixture" });
const token = "staff-session";
const orderId = "40000000-0000-4000-8000-000000000001";
const requestId = "10000000-0000-4000-8000-000000000001";
const productId = "20000000-0000-4000-8000-000000000001";
const refundId = "60000000-0000-4000-8000-000000000001";
const refund = { refund_id: refundId, request_id: requestId, product_id: productId,
  quantity: 1, reason: "missing", status: "processed", amount_paise: 2_500 };
const order = { order_id: orderId, created_at: "2026-12-12T04:00:00Z", subtotal_paise: 5_000,
  items: [{ product_id: productId, name_en: "Ponni rice", name_ta: "பொன்னி அரிசி", quantity: 2, unit_price_paise: 2_500 }],
  item_refunds: [refund] };

test("item refund workspace reads the scoped admin ledger and validates item and amount", async context => {
  const responses = [order, { ...order, item_refunds: [{ ...refund, amount_paise: 3_000 }] }];
  const fetchMock = context.mock.method(globalThis, "fetch", async () => Response.json([responses.shift()]));
  const [row] = await store.getHubItemRefundOrders(token);
  assert.equal(row.refunds[0].amountPaise, 2_500);
  assert.equal(row.refunds[0].productId, productId);
  const [url, init] = fetchMock.mock.calls[0].arguments as unknown as [string, RequestInit];
  assert.equal(url, staging + "/rest/v1/rpc/hub_item_refund_orders_v1");
  assert.deepEqual(JSON.parse(String(init.body)), { p_hub_slug: cityCenterHubSlug });
  assert.equal(new Headers(init.headers).get("authorization"), `Bearer ${token}`);
  await assert.rejects(store.getHubItemRefundOrders(token), { name: "ItemRefundError", code: "unknown" });
});

test("item refund retry sends the same request and status lookup uses its order and request IDs", async context => {
  const request = { orderId, requestId, productId, quantity: 1, reason: "missing" } as const;
  const fetchMock = context.mock.method(globalThis, "fetch", async () =>
    Response.json({ ...request, refundId, status: "processed", amountPaise: 2_500 }));
  for (let i = 0; i < 2; i++) assert.equal((await store.refundOrderItem(request, token)).refundId, refundId);
  assert.equal((await store.checkItemRefund(orderId, requestId, token)).status, "processed");
  const calls = fetchMock.mock.calls.map(call => call.arguments as unknown as [string, RequestInit]);
  assert.ok(calls.every(([url]) => url === staging + "/functions/v1/staging-item-refund"));
  assert.equal(calls[0][1].body, calls[1][1].body);
  assert.deepEqual(JSON.parse(String(calls[0][1].body)), { action: "refund", ...request });
  assert.deepEqual(JSON.parse(String(calls[2][1].body)), { action: "status", orderId, requestId });
});

test("item refund fails closed outside staging or when the provider reply changes the request", async context => {
  const other = createStorefrontClient({ url: "https://example.invalid", publishableKey: "sb_publishable_fixture" });
  const fetchMock = context.mock.method(globalThis, "fetch", async () =>
    Response.json({ orderId, requestId, productId, quantity: 2, reason: "missing", refundId, status: "processed", amountPaise: 5_000 }));
  await assert.rejects(other.checkItemRefund(orderId, requestId, token), { code: "item_refund_disabled" });
  assert.equal(fetchMock.mock.callCount(), 0);
  await assert.rejects(store.refundOrderItem({ orderId, requestId, productId, quantity: 1, reason: "missing" }, token),
    { code: "unknown" });
});
