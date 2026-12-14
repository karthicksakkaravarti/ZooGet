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
const pilotUrl = "https://abcdefghijklmnopqrst.supabase.co";
const pilot = createStorefrontClient({ url: pilotUrl, publishableKey, pilotOrderAftercareProjectUrl: pilotUrl });
const paidReceipt = {
  ...receipt, kind: "razorpay_live", status: "confirmed", processed_refund_paise: 0,
  currency: "INR", delivery_fee_paise: 350, included_tax_paise: 125, additional_tax_paise: 25, paid_total_paise: 2_875
};

test("paid receipt keeps fulfillment notices separate from refund evidence and rejects amounts beyond the capture", async context => {
  const held = { ...paidReceipt, status: "picking", fulfillment_notice: "stock_review",
    review_refund_paise: 0, staff_note: "internal-only" };
  const delivered = { ...paidReceipt, status: "delivered", fulfillment_notice: "recall_notice",
    processed_refund_paise: 100, review_refund_paise: 2500 };
  const replies = [held, delivered, { ...delivered, fulfillment_notice: "future_notice" },
    { ...delivered, review_refund_paise: 2800 }, { ...delivered, review_refund_paise: -1 }, paidReceipt];
  context.mock.method(globalThis, "fetch", async () => Response.json(replies.shift()));
  const heldReceipt = await pilot.getOrderReceipt(orderId, token);
  assert.ok(heldReceipt?.kind === "razorpay_live");
  assert.equal(heldReceipt.fulfillmentNotice, "stock_review");
  assert.equal(heldReceipt.processedRefundPaise, 0);
  assert.equal(heldReceipt.reviewRefundPaise, 0);
  assert.ok(!JSON.stringify(heldReceipt).includes("internal-only"));
  const deliveredReceipt = await pilot.getOrderReceipt(orderId, token);
  assert.ok(deliveredReceipt?.kind === "razorpay_live");
  assert.equal(deliveredReceipt.fulfillmentNotice, "recall_notice");
  assert.equal(deliveredReceipt.processedRefundPaise, 100);
  assert.equal(deliveredReceipt.reviewRefundPaise, 2500);
  const futureReceipt = await pilot.getOrderReceipt(orderId, token);
  assert.ok(futureReceipt?.kind === "razorpay_live");
  assert.equal(futureReceipt.fulfillmentNotice, undefined);
  await assert.rejects(pilot.getOrderReceipt(orderId, token), { code: "unknown" });
  await assert.rejects(pilot.getOrderReceipt(orderId, token), { code: "unknown" });
  const legacyReceipt = await pilot.getOrderReceipt(orderId, token);
  assert.ok(legacyReceipt?.kind === "razorpay_live");
  assert.equal(legacyReceipt.reviewRefundPaise, undefined);
});

test("staging and paid receipts carry the lot date hold while the owner PIN RPC withholds the code", async context => {
  const replies = [
    { ...receipt, status: "out_for_delivery", fulfillment_notice: "lot_date_hold", lot_date_evidence: "internal" },
    { ...paidReceipt, status: "out_for_delivery", fulfillment_notice: "lot_date_hold", lot_date_evidence: "internal" },
    null,
    null
  ];
  const fetcher = context.mock.method(globalThis, "fetch", async () => Response.json(replies.shift()));
  for (const client of [store, pilot]) {
    const held = await client.getOrderReceipt(orderId, token);
    assert.equal(held?.fulfillmentNotice, "lot_date_hold");
    assert.ok(!JSON.stringify(held).includes("internal"));
  }
  for (const client of [store, pilot]) assert.equal(await client.getDeliveryPin(orderId, token), null);
  const calls = fetcher.mock.calls.map(call => call.arguments as unknown as [string, RequestInit]);
  assert.deepEqual(calls.map(([endpoint]) => endpoint), [
    url + "/rest/v1/rpc/customer_order_receipt_v1", pilotUrl + "/rest/v1/rpc/customer_pilot_order_receipt_v1",
    url + "/rest/v1/rpc/get_order_delivery_pin_v1", pilotUrl + "/rest/v1/rpc/get_order_delivery_pin_v1"
  ]);
  for (const [, init] of calls) {
    assert.deepEqual(JSON.parse(String(init.body)), { p_order_id: orderId });
    assert.equal(new Headers(init.headers).get("authorization"), `Bearer ${token}`);
  }
});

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

test("the paid receipt reads the accepted total only on the exact approved pilot project", async context => {
  const fetcher = context.mock.method(globalThis, "fetch", async () => Response.json({
    ...paidReceipt, provider_payment_id: "private_payment", user_id: "private_buyer"
  }));
  for (const client of [
    createStorefrontClient({ url: pilotUrl, publishableKey }),
    createStorefrontClient({ url: pilotUrl, publishableKey, pilotOrderAftercareProjectUrl: url }),
    createStorefrontClient({ url: `${pilotUrl}/`, publishableKey, pilotOrderAftercareProjectUrl: pilotUrl })
  ]) {
    await assert.rejects(client.getOrderReceipt(orderId, token), { code: "aftercare_disabled" });
  }
  assert.equal(fetcher.mock.callCount(), 0);

  const order = await pilot.getOrderReceipt(orderId, token);
  assert.equal(order?.kind, "razorpay_live");
  if (order?.kind !== "razorpay_live") assert.fail("Expected a paid pilot receipt");
  assert.equal(order.subtotalPaise, 2_500);
  assert.equal(order.deliveryFeePaise, 350);
  assert.equal(order.includedTaxPaise, 125);
  assert.equal(order.additionalTaxPaise, 25);
  assert.equal(order.paidTotalPaise, 2_875);
  assert.equal(order.currency, "INR");
  assert(!JSON.stringify(order).includes("private"));
  const [[path, init]] = fetcher.mock.calls.map(call => call.arguments as unknown as [string, RequestInit]);
  assert.equal(path, pilotUrl + "/rest/v1/rpc/customer_pilot_order_receipt_v1");
  assert.equal(init.redirect, "error");
  assert.deepEqual(JSON.parse(String(init.body)), { p_order_id: orderId });
  await assert.rejects(store.getOrderReceipt(orderId, token), { code: "unknown" });
});

test("pilot receipts reject staged, inconsistent and unscoped payment evidence", async context => {
  const replies = [
    receipt,
    { ...paidReceipt, paid_total_paise: 2_500 },
    { ...paidReceipt, included_tax_paise: 2_851 },
    { ...paidReceipt, currency: "USD" },
    { ...paidReceipt, processed_refund_paise: 2_876 },
    { ...paidReceipt, delivery_fee_paise: -1 },
    { ...paidReceipt, order_id: productId },
    { ...paidReceipt, tickets: [{ ...ticket, order_id: productId }] },
    { ...paidReceipt, subtotal_paise: 50, items: [{ ...receipt.items[0], unit_price_paise: 50 }],
      included_tax_paise: 10, paid_total_paise: 425 },
    null
  ];
  context.mock.method(globalThis, "fetch", async () => Response.json(replies.shift()));
  for (let index = 0; index < 8; index += 1) {
    await assert.rejects(pilot.getOrderReceipt(orderId, token), { code: "unknown" });
  }
  assert.equal((await pilot.getOrderReceipt(orderId, token))?.subtotalPaise, 50);
  assert.equal(await pilot.getOrderReceipt(orderId, token), null);
});

test("pilot support uses separate endpoints and a stable retry identifier across customer and admin actions", async context => {
  const order = { ...paidReceipt, reservation_id: requestId, delivery_address: { address_line: "12 Main Road", landmark: "Market" } };
  const replies = [[order], [ticket], [ticket], { tickets: [ticket], total_count: 1 }, [resolved]];
  const fetcher = context.mock.method(globalThis, "fetch", async () => Response.json(replies.shift()));
  const [result] = await pilot.getAftercareOrdersWithAddress(token);
  assert.deepEqual(result.deliveryAddress, { addressLine: "12 Main Road", landmark: "Market" });
  const request = { orderId, requestId, category: "delivery" } as const;
  assert.equal((await pilot.openOrderSupport(request, token)).ticketId, ticketId);
  assert.equal((await pilot.openOrderSupport(request, token)).ticketId, ticketId);
  assert.equal((await pilot.getHubOrderSupport(0, token)).totalCount, 1);
  assert.equal((await pilot.resolveOrderSupport(ticketId, token)).status, "resolved");
  const calls = fetcher.mock.calls.map(call => call.arguments as unknown as [string, RequestInit]);
  assert.deepEqual(calls.map(([endpoint]) => endpoint.slice(endpoint.lastIndexOf("/") + 1)), [
    "customer_orders_v4", "customer_open_pilot_order_support_v1", "customer_open_pilot_order_support_v1",
    "hub_pilot_order_support_v1", "resolve_pilot_order_support_v1"
  ]);
  assert(calls.every(([endpoint, init]) => endpoint.startsWith(pilotUrl + "/") && init.redirect === "error"));
  assert.deepEqual(JSON.parse(String(calls[1][1].body)), { p_order_id: orderId, p_category: "delivery", p_request_id: requestId });
  assert.equal(calls[1][1].body, calls[2][1].body);
});
