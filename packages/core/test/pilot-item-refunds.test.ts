import assert from "node:assert/strict";
import test from "node:test";
import { cityCenterHubSlug, createStorefrontClient } from "../src/index.ts";

const url = "https://abcdefghijklmnopqrst.supabase.co";
const staging = "https://ylmsejecbgavymaqscjt.supabase.co";
const publishableKey = "sb_publishable_fixture";
const pilot = createStorefrontClient({ url, publishableKey, pilotItemRefundProjectUrl: url });
const token = "fixture-admin";
const orderId = "10000000-0000-4000-8000-000000000001";
const productId = "20000000-0000-4000-8000-000000000001";
const requestId = "30000000-0000-4000-8000-000000000001";
const refundId = "40000000-0000-4000-8000-000000000001";
const request = { orderId, productId, requestId, quantity: 1, reason: "recalled" } as const;
const line = { product_id: productId, name_en: "Rice", name_ta: "அரிசி", quantity: 2, unit_price_paise: 2500,
  refund_unit_price_paise: 2625, refund_reasons: ["missing", "recalled"] };
const ledger = { order_id: orderId, created_at: "2026-12-14T10:00:00Z", subtotal_paise: 5000,
  paid_total_paise: 5775, items: [line], item_refunds: [{ refund_id: refundId, request_id: requestId,
    product_id: productId, quantity: 1, reason: "recalled", status: "processed", amount_paise: 2625 }] };

test("paid item refunds require an explicitly configured exact pilot project", async context => {
  const fetcher = context.mock.method(globalThis, "fetch", async () => Response.json([]));
  const clients = [
    createStorefrontClient({ url, publishableKey }),
    createStorefrontClient({ url: staging, publishableKey, pilotItemRefundProjectUrl: staging }),
    createStorefrontClient({ url, publishableKey, pilotItemRefundProjectUrl: staging }),
    createStorefrontClient({ url: url + "/", publishableKey, pilotItemRefundProjectUrl: url }),
    createStorefrontClient({ url, publishableKey: "wrong-key-type", pilotItemRefundProjectUrl: url })
  ];
  for (const client of clients) {
    await assert.rejects(client.getHubPilotItemRefundOrders(token), { code: "item_refund_disabled" });
    await assert.rejects(client.refundPilotOrderItem(request, token), { code: "item_refund_disabled" });
  }
  await assert.rejects(pilot.refundPilotOrderItem({ ...request, quantity: 0 }, token), { code: "invalid_request" });
  await assert.rejects(pilot.checkPilotItemRefund(orderId, "bad-request", token), { code: "invalid_request" });
  assert.equal(fetcher.mock.callCount(), 0);
});

test("the paid ledger reuses server-approved prices and exact recovery identifiers", async context => {
  const reply = { ...request, refundId, amountPaise: 2625, status: "pending", providerPaymentId: "private" };
  const responses = [[ledger], reply, { ...reply, status: "needs_review" },
    { ...reply, quantity: 2 }, [{ ...ledger, item_refunds: [{ ...ledger.item_refunds[0], amount_paise: 2500 }] }]];
  const fetcher = context.mock.method(globalThis, "fetch", async () => Response.json(responses.shift()));
  const [order] = await pilot.getHubPilotItemRefundOrders(token);
  assert.equal(order.paidTotalPaise, 5775);
  assert.equal(order.items[0].refundUnitPricePaise, 2625);
  assert.deepEqual(order.items[0].refundReasons, ["missing", "recalled"]);
  const pending = await pilot.refundPilotOrderItem({ ...request, providerPaymentId: "injected" } as typeof request, token);
  assert.deepEqual(pending, { refundId, requestId, productId, quantity: 1, reason: "recalled", status: "pending", amountPaise: 2625 });
  assert.equal((await pilot.checkPilotItemRefund(orderId, requestId, token)).status, "needs_review");
  await assert.rejects(pilot.refundPilotOrderItem(request, token), { code: "unknown" });
  await assert.rejects(pilot.getHubPilotItemRefundOrders(token), { code: "unknown" });
  const calls = fetcher.mock.calls.map(call => call.arguments as unknown as [string, RequestInit]);
  assert.equal(calls[0][0], url + "/rest/v1/rpc/hub_pilot_item_refund_orders_v1");
  assert.deepEqual(JSON.parse(String(calls[0][1].body)), { p_hub_slug: cityCenterHubSlug });
  assert.equal(calls[1][0], url + "/functions/v1/pilot-item-refund");
  assert.deepEqual(JSON.parse(String(calls[1][1].body)), { action: "refund", ...request });
  assert.deepEqual(JSON.parse(String(calls[2][1].body)), { action: "status", orderId, requestId });
  assert.ok(calls.every(([, init]) => init.redirect === "error"));
});
