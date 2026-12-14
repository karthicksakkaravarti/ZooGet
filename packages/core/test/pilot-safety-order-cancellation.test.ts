import assert from "node:assert/strict";
import test from "node:test";
import { createStorefrontClient, isPilotSafetyCancellationEnabled, type PilotSafetyOrderCancellationRequest } from "../src/index.ts";

const url = "https://abcdefghijklmnopqrst.supabase.co";
const staging = "https://ylmsejecbgavymaqscjt.supabase.co";
const publishableKey = "sb_publishable_fixture";
const token = "staff-session";
const orderId = "10000000-0000-4000-8000-00000000000a";
const requestId = "20000000-0000-4000-8000-00000000000b";
const config = { url, publishableKey, pilotSafetyCancellationProjectUrl: url };
const client = createStorefrontClient(config);
const request = { orderId, requestId, incidentReference: "Shift 17 / QC-002", holdKind: "lot_recall" } as const;
const heldRpc = (version: number) => url + `/rest/v1/rpc/hub_pilot_safety_held_orders_v${version}`;
const expected = { orderId, status: "cancelled", cancelledAt: "2026-12-14T10:25:00.123456+00:00",
  refundStatus: "pending", refundAmountPaise: 13_600 };

test("staff safety cancellation stays off outside the approved paid project and rejects a nonpublishable key", async context => {
  const fetcher = context.mock.method(globalThis, "fetch", async () => assert.fail("Unexpected request"));
  assert.equal(isPilotSafetyCancellationEnabled(url, url, true), true);
  assert.equal(isPilotSafetyCancellationEnabled(url, url, false), false);
  for (const overrides of [
    { pilotSafetyCancellationProjectUrl: undefined, pilotOrderAftercareProjectUrl: url, pilotOrderCancellationProjectUrl: url },
    { url: staging, pilotSafetyCancellationProjectUrl: staging },
    { url: url + "/" },
    { publishableKey: "sb_secret_fixture" },
    { pilotSafetyCancellationProjectUrl: "https://zyxwvutsrqponmlkjihg.supabase.co" }
  ]) {
    const disabled = createStorefrontClient({ ...config, ...overrides });
    await assert.rejects(disabled.cancelPilotSafetyOrder(request, token), { code: "cancellation_disabled" });
    await assert.rejects(disabled.getPilotSafetyOrderCancellationStatus(orderId, token), { code: "cancellation_disabled" });
  }
  await assert.rejects(client.cancelPilotSafetyOrder(request, ""), { code: "unauthorized" });
  assert.equal(fetcher.mock.callCount(), 0);
});

test("staff safety cancellation validates identifiers and incident references before reaching the Edge Function", async context => {
  const fetcher = context.mock.method(globalThis, "fetch", async () => assert.fail("Unexpected request"));
  for (const patch of [
    { orderId: orderId + "\n" }, { requestId: "other" }, { incidentReference: " " },
    { incidentReference: "a".repeat(121) }, { incidentReference: "QC\t17" },
    { incidentReference: "QC@17" }
  ]) {
    await assert.rejects(client.cancelPilotSafetyOrder({ ...request, ...patch }, token), { code: "invalid_request" });
  }
  await assert.rejects(client.getPilotSafetyOrderCancellationStatus(orderId + "\n", token), { code: "invalid_request" });
  const invalidKind = { ...request, holdKind: "recall" } as unknown as PilotSafetyOrderCancellationRequest;
  await assert.rejects(client.cancelPilotSafetyOrder(invalidKind, token), { code: "invalid_request" });
  assert.equal(fetcher.mock.callCount(), 0);
});

test("the v3 AAL2 roster carries recall, lot dates and unfillable picking shortages with only authorized summaries", async context => {
  const second = "30000000-0000-4000-8000-00000000000c";
  const third = "30000000-0000-4000-8000-00000000000d";
  const fourth = "30000000-0000-4000-8000-00000000000e";
  const stockCaseId = "40000000-0000-4000-8000-00000000000f";
  const first = { order_id: orderId, status: "picking", updated_at: expected.cancelledAt, amount_paise: 13_600,
    currency: "INR", policy_eligible: true, hold_kind: "lot_recall", provider_payment_id: "internal", rider_phone: "internal",
    stock_case_id: null, stock_case_count: null };
  const blocked = { order_id: second, status: "out_for_delivery", updated_at: "2026-12-14T10:30:00Z",
    amount_paise: null, currency: null, policy_eligible: false, hold_kind: "lot_date", stock_case_id: null, stock_case_count: null };
  const prePacking = { ...blocked, order_id: third, status: "confirmed", amount_paise: 1_200, currency: "INR" };
  const shortage = { ...first, order_id: fourth, hold_kind: "stock_shortage", stock_case_id: stockCaseId, stock_case_count: 2 };
  const fetcher = context.mock.method(globalThis, "fetch", async () => Response.json([first, blocked, prePacking, shortage]));
  assert.deepEqual(await client.getHubPilotSafetyHeldOrders(token), [
    { orderId, status: "picking", updatedAt: expected.cancelledAt, amountPaise: 13_600, currency: "INR",
      policyEligible: true, holdKind: "lot_recall" },
    { orderId: second, status: "out_for_delivery", updatedAt: blocked.updated_at, amountPaise: null, currency: null,
      policyEligible: false, holdKind: "lot_date" },
    { orderId: third, status: "confirmed", updatedAt: blocked.updated_at, amountPaise: 1_200, currency: "INR",
      policyEligible: false, holdKind: "lot_date" },
    { orderId: fourth, status: "picking", updatedAt: expected.cancelledAt, amountPaise: 13_600, currency: "INR",
      policyEligible: true, holdKind: "stock_shortage", stockCaseId, stockCaseCount: 2 }
  ]);
  const [endpoint, options] = fetcher.mock.calls[0].arguments as unknown as [string, RequestInit];
  assert.equal(endpoint, heldRpc(3));
  assert.deepEqual(JSON.parse(String(options.body)), { p_hub_slug: "ramanathapuram-city-center" });
  assert.equal(options.redirect, "error");
  assert.equal(new Headers(options.headers).get("authorization"), `Bearer ${token}`);

  for (const rows of [
    [{ ...first, policy_eligible: "true" }], [{ ...first, currency: "USD" }], [{ ...first, amount_paise: null }],
    [{ ...blocked, policy_eligible: true }], [{ ...first, status: "delivered" }], [{ ...first, hold_kind: undefined }],
    [{ ...first, hold_kind: "mixed" }], [{ ...first, hold_kind: null }], [{ ...first, stock_case_id: stockCaseId }],
    [{ ...first, stock_case_count: 0 }], [{ ...shortage, status: "packed" }], [{ ...shortage, stock_case_id: null }],
    [{ ...shortage, stock_case_count: 0 }], [{ ...shortage, stock_case_count: 51 }],
    [first, first], Array(51).fill(first)
  ]) {
    fetcher.mock.mockImplementation(async () => Response.json(rows));
    await assert.rejects(client.getHubPilotSafetyHeldOrders(token), { code: "unknown" });
  }
  fetcher.mock.mockImplementation(async () => Response.json({ code: "42501", message: "mfa_required" }, { status: 403 }));
  await assert.rejects(client.getHubPilotSafetyHeldOrders(token), { code: "mfa_required" });
  assert.ok(fetcher.mock.calls.every(call => call.arguments[0] === heldRpc(3)));
});

test("only missing rosters fall back from v3 to v2 and then to the original date holds", async context => {
  let legacyStatus = "packed";
  let newest = () => Response.json({ code: "PGRST202" }, { status: 404 });
  const original = { order_id: orderId, updated_at: expected.cancelledAt,
    amount_paise: expected.refundAmountPaise, currency: "INR", policy_eligible: true };
  let newer = () => Response.json([{ ...original, status: "confirmed", hold_kind: "lot_recall" }]);
  const fetcher = context.mock.method(globalThis, "fetch", async (endpoint: string) => endpoint === heldRpc(3) ? newest()
    : endpoint === heldRpc(2) ? newer() : Response.json([{ ...original, status: legacyStatus }]));
  assert.deepEqual(await client.getHubPilotSafetyHeldOrders(token), [{
    orderId, status: "confirmed", updatedAt: expected.cancelledAt, amountPaise: expected.refundAmountPaise,
    currency: "INR", policyEligible: true, holdKind: "lot_recall"
  }]);
  newer = () => Response.json([{ ...original, status: "picking", hold_kind: "stock_shortage" }]);
  await assert.rejects(client.getHubPilotSafetyHeldOrders(token), { code: "unknown" });
  newer = () => Response.json({ code: "PGRST202" }, { status: 404 });
  assert.deepEqual(await client.getHubPilotSafetyHeldOrders(token), [{
    orderId, status: "packed", updatedAt: expected.cancelledAt, amountPaise: expected.refundAmountPaise,
    currency: "INR", policyEligible: true
  }]);
  legacyStatus = "picking";
  await assert.rejects(client.getHubPilotSafetyHeldOrders(token), { code: "unknown" });
  newest = () => Response.json({ code: "PGRST205" }, { status: 404 });
  await assert.rejects(client.getHubPilotSafetyHeldOrders(token), { code: "unknown" });
  assert.deepEqual(fetcher.mock.calls.map(call => call.arguments[0]), [3, 2, 3, 2, 3, 2, 1, 3, 2, 1, 3].map(heldRpc));
});

test("staff cancellation retries the same approved payload and status cannot submit cancellation evidence", async context => {
  let attempt = 0;
  const fetcher = context.mock.method(globalThis, "fetch", async () => {
    if (++attempt === 1) throw new Error("Unexpected interruption with sensitive details");
    return Response.json({ ...expected, providerRefundId: "internal" });
  });
  await assert.rejects(client.cancelPilotSafetyOrder(request, token), { code: "unknown", message: "unknown" });
  assert.deepEqual(await client.cancelPilotSafetyOrder({
    ...request, orderId: orderId.toUpperCase(), requestId: requestId.toUpperCase(),
    incidentReference: " " + request.incidentReference + " "
  }, token), expected);
  assert.deepEqual(await client.getPilotSafetyOrderCancellationStatus(orderId, token), expected);
  assert.deepEqual(await client.retryPilotSafetyOrderCancellation(orderId, token), expected);
  for (const [index, call] of fetcher.mock.calls.entries()) {
    const [endpoint, options] = call.arguments as unknown as [string, RequestInit];
    assert.equal(endpoint, url + "/functions/v1/pilot-safety-order-cancellation");
    assert.equal(options.redirect, "error");
    assert.equal(new Headers(options.headers).get("authorization"), `Bearer ${token}`);
    assert.deepEqual(JSON.parse(String(options.body)), index < 2 ? { action: "cancel", ...request }
      : { action: index === 2 ? "status" : "retry", orderId });
  }
});

test("old cancellation callers can omit the hold kind while a v2 date hold is sent verbatim", async context => {
  const fetcher = context.mock.method(globalThis, "fetch", async () => Response.json(expected));
  const legacy = { orderId, requestId, incidentReference: request.incidentReference };
  assert.deepEqual(await client.cancelPilotSafetyOrder(legacy, token), expected);
  assert.deepEqual(await client.cancelPilotSafetyOrder({ ...legacy, holdKind: "lot_date" }, token), expected);
  const calls = fetcher.mock.calls.map(call => call.arguments as unknown as [string, RequestInit]);
  assert.deepEqual(calls.map(([, options]) => JSON.parse(String(options.body))), [
    { action: "cancel", ...legacy }, { action: "cancel", ...legacy, holdKind: "lot_date" }
  ]);
});

test("shortage cancellation requires exact case and raw timestamp and replays them only on deliberate cancel", async context => {
  const shortage = { ...request, holdKind: "stock_shortage", stockCaseId: "40000000-0000-4000-8000-00000000000a",
    expectedUpdatedAt: "2026-12-14T10:25:00.123451+05:30" } as const;
  let callCount = 0;
  const fetcher = context.mock.method(globalThis, "fetch", async () => {
    if (++callCount === 1) throw new Error("Interrupted");
    return Response.json(expected);
  });
  for (const incomplete of [
    { ...shortage, stockCaseId: undefined }, { ...shortage, expectedUpdatedAt: undefined },
    { ...shortage, stockCaseId: "other" }, { ...shortage, expectedUpdatedAt: "2026-12-14" },
    { ...shortage, holdKind: "lot_date" }
  ]) {
    await assert.rejects(client.cancelPilotSafetyOrder(incomplete as PilotSafetyOrderCancellationRequest, token), { code: "invalid_request" });
  }
  assert.equal(fetcher.mock.callCount(), 0);
  await assert.rejects(client.cancelPilotSafetyOrder(shortage, token), { code: "unknown" });
  await client.getPilotSafetyOrderCancellationStatus(orderId, token);
  assert.deepEqual(await client.cancelPilotSafetyOrder(shortage, token), expected);
  await client.retryPilotSafetyOrderCancellation(orderId, token);
  const calls = fetcher.mock.calls.map(call => call.arguments as unknown as [string, RequestInit]);
  assert.deepEqual(calls.map(([, options]) => JSON.parse(String(options.body))), [
    { action: "cancel", ...shortage }, { action: "status", orderId }, { action: "cancel", ...shortage }, { action: "retry", orderId }
  ]);
  fetcher.mock.mockImplementation(async () => Response.json({ code: "not_cancellable" }, { status: 409 }));
  await assert.rejects(client.cancelPilotSafetyOrder(shortage, token), { code: "not_cancellable" });
});

test("safety refund recovery uses a scoped read and exposes retry only for a pending recorded attempt", async context => {
  const row = { order_id: orderId, cancelled_at: expected.cancelledAt, refund_status: "pending",
    amount_paise: expected.refundAmountPaise, safety_cancellation: true, retryable: true, incident_reference: "internal" };
  const fetcher = context.mock.method(globalThis, "fetch", async () => Response.json([row]));
  assert.deepEqual(await client.getHubPilotSafetyRefundRecovery(token), [{ ...expected, retryable: true }]);
  const [endpoint, options] = fetcher.mock.calls[0].arguments as unknown as [string, RequestInit];
  assert.equal(endpoint, url + "/rest/v1/rpc/hub_pilot_safety_refund_recovery_v1");
  assert.deepEqual(JSON.parse(String(options.body)), { p_hub_slug: "ramanathapuram-city-center" });
  assert.equal(new Headers(options.headers).get("authorization"), `Bearer ${token}`);
  for (const rows of [
    [{ ...row, safety_cancellation: false }], [{ ...row, retryable: null }],
    [{ ...row, refund_status: "processed" }], [row, row], Array(26).fill(row)
  ]) {
    fetcher.mock.mockImplementation(async () => Response.json(rows));
    await assert.rejects(client.getHubPilotSafetyRefundRecovery(token), { code: "unknown" });
  }
  fetcher.mock.mockImplementation(async () => Response.json([{ ...row, refund_status: "needs_review", retryable: false }]));
  assert.deepEqual(await client.getHubPilotSafetyRefundRecovery(token), [{ ...expected, refundStatus: "needs_review", retryable: false }]);
});

test("staff cancellation fails closed on malformed summaries and preserves authorization, conflict and pending responses", async context => {
  const fetcher = context.mock.method(globalThis, "fetch", async () => Response.json(expected));
  for (const patch of [
    { orderId: requestId }, { status: "packed" }, { cancelledAt: "2026-12-14" }, { refundStatus: "not_required" },
    { refundAmountPaise: 99 }, { refundAmountPaise: "13600" }
  ]) {
    fetcher.mock.mockImplementation(async () => Response.json({ ...expected, ...patch }));
    await assert.rejects(client.getPilotSafetyOrderCancellationStatus(orderId, token), { code: "unknown" });
  }
  for (const [code, status] of [["unauthorized", 401], ["mfa_required", 403], ["forbidden", 403],
    ["not_cancellable", 409], ["request_conflict", 409], ["refund_pending", 503]] as const) {
    fetcher.mock.mockImplementation(async () => Response.json({ code }, { status }));
    await assert.rejects(client.cancelPilotSafetyOrder(request, token), { code });
  }
});
