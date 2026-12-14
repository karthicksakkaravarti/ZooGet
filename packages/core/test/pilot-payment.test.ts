import assert from "node:assert/strict";
import test from "node:test";
import { createStorefrontClient } from "../src/index.ts";

const pilot = "https://abcdefghijklmnopqrst.supabase.co";
const staging = "https://ylmsejecbgavymaqscjt.supabase.co";
const accessToken = "fixture-session";
const publishableKey = "sb_publishable_payment_fixture";
const scope = {
  reservationId: "20000000-0000-4000-8000-00000000000b",
  quoteId: "10000000-0000-4000-8000-00000000000a",
  payablePaise: 3_450
};
const baseResponse = {
  reservationId: scope.reservationId, quoteId: scope.quoteId, mode: "live",
  amountPaise: scope.payablePaise, currency: "INR", status: "pending", orderId: null,
  gateway: { keyId: "rzp_live_fixture", orderId: "order_PilotFixture" }
};
const receipt = {
  reservationId: scope.reservationId,
  providerOrderId: baseResponse.gateway.orderId,
  providerPaymentId: "pay_PilotFixture",
  providerSignature: "a".repeat(64)
};
const client = createStorefrontClient({ url: pilot, publishableKey, pilotPaymentProjectUrl: pilot });

test("live payment sends only the owner token and quote identifiers to the exact approved project", async (context) => {
  const fetchMock = context.mock.method(globalThis, "fetch", async () => Response.json(baseResponse));
  assert.deepEqual(await client.startPilotCheckoutPayment(scope, accessToken), baseResponse);
  const [url, options] = fetchMock.mock.calls[0].arguments as unknown as [string, RequestInit];
  assert.equal(url, `${pilot}/functions/v1/pilot-checkout-payment`);
  assert.equal(options.redirect, "error");
  assert.equal((options.headers as Record<string, string>).Authorization, `Bearer ${accessToken}`);
  assert.deepEqual(JSON.parse(String(options.body)), {
    action: "start", reservationId: scope.reservationId, quoteId: scope.quoteId
  });

  for (const [url, enabledProject] of [[pilot, undefined], [pilot, staging], [staging, staging]]) {
    const disabled = createStorefrontClient({ url: url!, publishableKey, pilotPaymentProjectUrl: enabledProject });
    await assert.rejects(disabled.startPilotCheckoutPayment(scope, accessToken), { code: "payment_disabled" });
  }
  await assert.rejects(client.startPilotCheckoutPayment({ ...scope, quoteId: "bad-id" }, accessToken), { code: "invalid_request" });
  await assert.rejects(client.getPilotCheckoutPayment(scope, ""), { code: "unauthorized" });
  assert.equal(fetchMock.mock.calls.length, 1);
});

test("live payment rejects an inconsistent total, quote, mode, gateway key or terminal order", async (context) => {
  let response: unknown = baseResponse;
  context.mock.method(globalThis, "fetch", async () => Response.json(response));
  for (const override of [
    { amountPaise: 2_800 }, { quoteId: scope.reservationId }, { mode: "test" },
    { gateway: { ...baseResponse.gateway, keyId: "rzp_test_fixture" } }, { gateway: null },
    { status: "confirmed", orderId: "invalid-order", gateway: null }
  ]) {
    response = { ...baseResponse, ...override };
    await assert.rejects(client.startPilotCheckoutPayment(scope, accessToken), { code: "unknown" });
  }
  response = baseResponse;
  await assert.rejects(client.getPilotCheckoutPayment(scope, accessToken), { code: "unknown" });
});

test("confirmation verifies the receipt scope and status preserves definitive unbound evidence", async (context) => {
  const orderId = "30000000-0000-4000-8000-000000000001";
  const response = { ...baseResponse, status: "confirmed", orderId, gateway: null };
  const fetchMock = context.mock.method(globalThis, "fetch", async () => Response.json(response));
  await assert.rejects(client.confirmPilotCheckoutPayment(
    scope, { ...receipt, reservationId: scope.quoteId }, accessToken
  ), { code: "invalid_request" });
  assert.deepEqual(await client.confirmPilotCheckoutPayment(scope, receipt, accessToken), response);
  const options = (fetchMock.mock.calls[0].arguments as unknown as [string, RequestInit])[1];
  assert.deepEqual(JSON.parse(String(options.body)), { action: "confirm", quoteId: scope.quoteId, ...receipt });

  for (const status of [404, 409]) {
    fetchMock.mock.mockImplementation(async () => Response.json({ code: "reservation_expired" }, { status }));
    await assert.rejects(client.getPilotCheckoutPayment(scope, accessToken), {
      code: "reservation_expired", httpStatus: status
    });
  }
});
