import assert from "node:assert/strict";
import test from "node:test";
import { createStorefrontClient } from "../src/index.ts";

const url = "https://abcdefghijklmnopqrst.supabase.co";
const staging = "https://ylmsejecbgavymaqscjt.supabase.co";
const publishableKey = "sb_publishable_fixture";
const accessToken = "fixture-session";
const orderId = "10000000-0000-4000-8000-00000000000a";
const reservationId = "20000000-0000-4000-8000-00000000000b";
const productId = "30000000-0000-4000-8000-00000000000c";
const cancelledAt = "2026-12-14T10:25:00.123456+00:00";
const config = { url, publishableKey, pilotOrderAftercareProjectUrl: url, pilotOrderCancellationProjectUrl: url };
const client = createStorefrontClient(config);

const order = {
  order_id: orderId, reservation_id: reservationId, status: "confirmed", subtotal_paise: 10_000,
  created_at: "2026-12-14T10:20:00Z",
  items: [{ product_id: productId, name_en: "Rice", name_ta: "அரிசி", quantity: 1, unit_price_paise: 10_000 }],
  delivery_address: { address_line: "7 Main Street", landmark: "Library" },
  can_cancel: true, full_refund_amount_paise: 13_600, refund_status: null, refund_amount_paise: null
};

test("paid cancellation requires both exact-origin opt-ins and a signed-in owner", async context => {
  const fetchMock = context.mock.method(globalThis, "fetch", async () => assert.fail("Unexpected request"));
  for (const overrides of [
    { pilotOrderCancellationProjectUrl: undefined },
    { pilotOrderAftercareProjectUrl: undefined },
    { url: staging, pilotOrderAftercareProjectUrl: staging, pilotOrderCancellationProjectUrl: staging },
    { url: url + "/" },
    { pilotOrderCancellationProjectUrl: "https://zyxwvutsrqponmlkjihg.supabase.co" }
  ]) {
    const disabled = createStorefrontClient({ ...config, ...overrides });
    await assert.rejects(disabled.getPilotCancellationOrdersWithAddress(accessToken), { code: "cancellation_disabled" });
    await assert.rejects(disabled.cancelPilotOrder(orderId, accessToken), { code: "cancellation_disabled" });
    await assert.rejects(disabled.getPilotOrderCancellationStatus(orderId, accessToken), { code: "cancellation_disabled" });
  }
  await assert.rejects(client.cancelPilotOrder(orderId, ""), { code: "unauthorized" });
  await assert.rejects(client.getPilotOrderCancellationStatus(orderId + "\n", accessToken), { code: "invalid_request" });
  assert.equal(fetchMock.mock.callCount(), 0);
});

test("pilot orders preserve the full eligible refund and current status with the delivery snapshot", async context => {
  const cancelled = {
    ...order, order_id: "10000000-0000-4000-8000-000000000002", status: "cancelled",
    can_cancel: false, full_refund_amount_paise: null, refund_status: "needs_review", refund_amount_paise: 13_600
  };
  const fetchMock = context.mock.method(globalThis, "fetch", async () => Response.json([order, cancelled]));
  const [eligible, underReview] = await client.getPilotCancellationOrdersWithAddress(accessToken);
  assert.equal(eligible.fullRefundAmountPaise, 13_600);
  assert.deepEqual(eligible.deliveryAddress, { addressLine: "7 Main Street", landmark: "Library" });
  assert.equal(underReview.canCancel, false);
  assert.equal(underReview.refundStatus, "needs_review");
  assert.equal(underReview.refundAmountPaise, 13_600);
  const [endpoint, options] = fetchMock.mock.calls[0].arguments as unknown as [string, RequestInit];
  assert.equal(endpoint, url + "/rest/v1/rpc/customer_pilot_orders_v1");
  assert.equal(options.redirect, "error");
  assert.equal((options.headers as Record<string, string>).Authorization, `Bearer ${accessToken}`);
  assert.deepEqual(JSON.parse(String(options.body)), {});
});

test("pilot orders reject stale eligibility, inconsistent refund amounts and mismatched state", async context => {
  for (const patch of [
    { status: "picking" },
    { full_refund_amount_paise: null },
    { full_refund_amount_paise: 9_999 },
    { can_cancel: false },
    { refund_status: "pending", refund_amount_paise: 13_600 },
    { status: "cancelled", can_cancel: false, full_refund_amount_paise: null,
      refund_status: "pending", refund_amount_paise: null },
    { can_cancel: false, full_refund_amount_paise: null, refund_status: "not_required" }
  ]) {
    await context.test(JSON.stringify(patch), async subtest => {
      subtest.mock.method(globalThis, "fetch", async () => Response.json([{ ...order, ...patch }]));
      await assert.rejects(client.getPilotCancellationOrdersWithAddress(accessToken), { code: "unknown" });
    });
  }
});

test("cancellation retry and status check send only the same canonical order ID and action", async context => {
  const expected = { orderId, status: "cancelled", cancelledAt, refundStatus: "pending", refundAmountPaise: 13_600 };
  const fetchMock = context.mock.method(globalThis, "fetch", async () => Response.json({
    ...expected, providerRefundId: "must-not-surface"
  }));
  assert.deepEqual(await client.cancelPilotOrder(orderId.toUpperCase(), accessToken), expected);
  assert.deepEqual(await client.cancelPilotOrder(orderId, accessToken), expected);
  assert.deepEqual(await client.getPilotOrderCancellationStatus(orderId, accessToken), expected);
  for (const [index, call] of fetchMock.mock.calls.entries()) {
    const [endpoint, options] = call.arguments as unknown as [string, RequestInit];
    assert.equal(endpoint, url + "/functions/v1/pilot-order-cancellation");
    assert.equal(options.redirect, "error");
    assert.deepEqual(JSON.parse(String(options.body)), { action: index === 2 ? "status" : "cancel", orderId });
  }
});

test("transport and inconsistent refund outcomes cannot appear as a verified cancellation", async context => {
  const expected = { orderId, status: "cancelled", cancelledAt, refundStatus: "processed", refundAmountPaise: 13_600 };
  const fetchMock = context.mock.method(globalThis, "fetch", async () => Response.json(expected));
  for (const patch of [
    { orderId: reservationId }, { cancelledAt: "2026-12-14" }, { refundStatus: "not_required" },
    { status: "confirmed" }, { refundAmountPaise: 99 }, { refundAmountPaise: "13600" }
  ]) {
    fetchMock.mock.mockImplementation(async () => Response.json({ ...expected, ...patch }));
    await assert.rejects(client.getPilotOrderCancellationStatus(orderId, accessToken), { code: "unknown" });
  }
  fetchMock.mock.mockImplementation(async () => Response.json({ code: "not_cancellable" }, { status: 409 }));
  await assert.rejects(client.cancelPilotOrder(orderId, accessToken), { code: "not_cancellable" });
  fetchMock.mock.mockImplementation(async () => { throw new Error("Private transport detail"); });
  await assert.rejects(client.cancelPilotOrder(orderId, accessToken), { code: "unknown", message: "unknown" });
});

test("pilot staff review shows the pending stock decision with the verified cancellation refund", async context => {
  const expiredProductId = "50000000-0000-4000-8000-000000000005";
  const safetyWithheldProductId = "60000000-0000-4000-8000-000000000006";
  const fetchMock = context.mock.method(globalThis, "fetch", async () => Response.json([{
    order_id: orderId, cancelled_at: cancelledAt, refund_status: "needs_review", refund_amount_paise: 13_600,
    withheld_items: [
      { product_id: productId, quantity: 1, reason: "lot_recalled" },
      { product_id: expiredProductId, quantity: 2, reason: "lot_date_hold" },
      { product_id: safetyWithheldProductId, quantity: 3, reason: "safety_withheld" }
    ]
  }]));
  assert.deepEqual(await client.getHubPilotCancellationRefunds(accessToken), [{
    orderId, cancelledAt, status: "needs_review", amountPaise: 13_600,
    withheldItems: [
      { productId, quantity: 1, reason: "lot_recalled" },
      { productId: expiredProductId, quantity: 2, reason: "lot_date_hold" },
      { productId: safetyWithheldProductId, quantity: 3, reason: "safety_withheld" }
    ]
  }]);
  const [endpoint, options] = fetchMock.mock.calls[0].arguments as unknown as [string, RequestInit];
  assert.equal(endpoint, url + "/rest/v1/rpc/hub_pilot_cancellation_refunds_v1");
  assert.deepEqual(JSON.parse(String(options.body)), { p_hub_slug: "ramanathapuram-city-center" });
});
