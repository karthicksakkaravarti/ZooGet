import assert from "node:assert/strict";
import test from "node:test";
import { cityCenterHubSlug, createStorefrontClient } from "../src/index.ts";

const url = "https://ylmsejecbgavymaqscjt.supabase.co";
const publishableKey = "sb_publishable_fixture";
const store = createStorefrontClient({ url, publishableKey });
const token = "customer-session";
const orderId = "10000000-0000-4000-8000-000000000001";
const productId = "20000000-0000-4000-8000-000000000001";
const ticketId = "30000000-0000-4000-8000-000000000001";
const requestId = "40000000-0000-4000-8000-000000000001";
const createdAt = "2026-12-13T03:00:00Z";
const ticket = { order_id: orderId, ticket_id: ticketId, category: "delivery", status: "open",
  created_at: createdAt, resolved_at: null };
const resolved = { ...ticket, status: "resolved", resolved_at: "2026-12-13T03:02:00Z" };
const receipt = { order_id: orderId, created_at: createdAt, status: "cancelled", kind: "razorpay_test",
  subtotal_paise: 2_500, items: [{ product_id: productId, name_en: "Ponni rice", name_ta: "பொன்னி அரிசி",
    quantity: 1, unit_price_paise: 2_500 }], processed_refund_paise: 2_500, pending_refund_paise: 0,
  failed_refund_paise: 0, tickets: [ticket] };

test("the owner receipt retains original total, refund and ticket status with no private references", async context => {
  const replies = [{ ...receipt, delivery_address: "private", provider_payment_id: "private" }, null,
    { ...receipt, tickets: [{ ...ticket, order_id: productId }] }];
  const fetcher = context.mock.method(globalThis, "fetch", async () => Response.json(replies.shift()));
  const order = await store.getOrderReceipt(orderId, token);
  assert.ok(order);
  assert.equal(order.status, "cancelled");
  assert.equal(order.subtotalPaise, 2_500);
  assert.equal(order.processedRefundPaise, 2_500);
  assert.equal(order.tickets[0].ticketId, ticketId);
  assert.ok(!JSON.stringify(order).includes("private"));
  const [calledUrl, init] = fetcher.mock.calls[0].arguments as unknown as [string, RequestInit];
  assert.equal(calledUrl, url + "/rest/v1/rpc/customer_order_receipt_v1");
  assert.deepEqual(JSON.parse(String(init.body)), { p_order_id: orderId });
  assert.equal(new Headers(init.headers).get("authorization"), `Bearer ${token}`);
  assert.equal(await store.getOrderReceipt(orderId, token), null);
  await assert.rejects(store.getOrderReceipt(orderId, token), { code: "unknown" });
});

test("support retries reuse the owner request and the admin can resolve only the selected case", async context => {
  const replies = [[ticket], [ticket], { tickets: [ticket], total_count: 1 }, [resolved], [resolved]];
  const fetcher = context.mock.method(globalThis, "fetch", async () => Response.json(replies.shift()));
  const request = { orderId, requestId, category: "delivery" } as const;
  assert.equal((await store.openOrderSupport(request, token)).status, "open");
  assert.equal((await store.openOrderSupport(request, token)).ticketId, ticketId);
  assert.equal((await store.getHubOrderSupport(0, token)).totalCount, 1);
  assert.equal((await store.resolveOrderSupport(ticketId, token)).status, "resolved");
  await assert.rejects(store.resolveOrderSupport(orderId, token), { code: "unknown" });
  const calls = fetcher.mock.calls.map(call => call.arguments as unknown as [string, RequestInit]);
  assert.equal(calls[0][0], url + "/rest/v1/rpc/customer_open_order_support_v1");
  assert.equal(calls[0][1].body, calls[1][1].body);
  assert.deepEqual(JSON.parse(String(calls[0][1].body)), { p_order_id: orderId, p_category: "delivery", p_request_id: requestId });
  assert.deepEqual(JSON.parse(String(calls[2][1].body)), { p_hub_slug: cityCenterHubSlug, p_offset: 0 });
  assert.equal(calls[3][0], url + "/rest/v1/rpc/resolve_order_support_v1");
  assert.deepEqual(JSON.parse(String(calls[3][1].body)), { p_ticket_id: ticketId });
});

test("optional staging aftercare lists cancelled orders without changing the legacy Orders API", async context => {
  const fetcher = context.mock.method(globalThis, "fetch", async () =>
    Response.json([{ ...receipt, reservation_id: requestId }]));
  const other = createStorefrontClient({ url: "https://non-staging.invalid", publishableKey });
  await assert.rejects(other.getOrderReceipt(orderId, token), { code: "aftercare_disabled" });
  assert.equal(fetcher.mock.callCount(), 0);
  const [order] = await store.getAftercareOrders(token);
  assert.equal(order.status, "cancelled");
  const [calledUrl] = fetcher.mock.calls[0].arguments as unknown as [string, RequestInit];
  assert.equal(calledUrl, url + "/rest/v1/rpc/customer_orders_v4");
  await assert.rejects(store.getOrders(token), { code: "unknown" });
});

test("address-aware aftercare keeps cancelled orders and requires a valid address snapshot", async context => {
  const order = { ...receipt, reservation_id: requestId };
  const replies = [[{ ...order, delivery_address: { address_line: "12 Main Road", landmark: "Market" } }],
    [{ ...order, delivery_address: { address_line: "12 Main Road", landmark: "\u007f" } }]];
  const fetcher = context.mock.method(globalThis, "fetch", async () => Response.json(replies.shift()));
  const [result] = await store.getAftercareOrdersWithAddress(token);
  assert.equal(result.status, "cancelled");
  assert.deepEqual(result.deliveryAddress, { addressLine: "12 Main Road", landmark: "Market" });
  await assert.rejects(store.getAftercareOrdersWithAddress(token), { name: "OrderAftercareError", code: "unknown" });
  const [calledUrl, init] = fetcher.mock.calls[0].arguments as unknown as [string, RequestInit];
  assert.equal(calledUrl, url + "/rest/v1/rpc/customer_orders_v4");
  assert.equal(new Headers(init.headers).get("authorization"), `Bearer ${token}`);
});
