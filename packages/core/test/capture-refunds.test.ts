import assert from "node:assert/strict";
import test from "node:test";
import { cityCenterHubSlug, createStorefrontClient } from "../src/index.ts";

const staging = "https://ylmsejecbgavymaqscjt.supabase.co";
const publishableKey = "sb_publishable_fixture";
const store = createStorefrontClient({ url: staging, publishableKey });
const token = "staff-session";
const caseId = "40000000-0000-4000-8000-000000000001";
const receivedAt = "2026-12-12T04:00:00Z";
const amountPaise = 2_500;
const capture = { caseId, amountPaise };

test("payment review uses an authenticated hub lookup with opaque case IDs", async context => {
  const row = { case_id: caseId, received_at: receivedAt, amount_paise: amountPaise, status: "needs_review",
    order_id: null, provider_payment_id: "pay_private" };
  const data = [[row], [row, row]];
  const fetchMock = context.mock.method(globalThis, "fetch", async () => Response.json(data.shift()));
  assert.deepEqual(await store.getHubCaptureRefunds(token), [
    { ...capture, receivedAt, status: "needs_review", orderId: null }
  ]);
  const [url, init] = fetchMock.mock.calls[0].arguments as unknown as [string, RequestInit];
  assert.equal(url, staging + "/rest/v1/rpc/hub_capture_refunds_v1");
  assert.deepEqual(JSON.parse(String(init.body)), { p_hub_slug: cityCenterHubSlug });
  assert.equal(new Headers(init.headers).get("authorization"), `Bearer ${token}`);
  await assert.rejects(store.getHubCaptureRefunds(token), { name: "CaptureRefundError", code: "unknown" });
});

test("refund retries and status checks use the same case without accepting a client amount", async context => {
  const fetchMock = context.mock.method(globalThis, "fetch", async () =>
    Response.json({ ...capture, status: "processed" }));
  assert.equal((await store.refundCapturedPayment(capture, token)).status, "processed");
  assert.equal((await store.refundCapturedPayment(capture, token)).status, "processed");
  assert.equal((await store.checkCaptureRefund(capture, token)).status, "processed");
  const calls = fetchMock.mock.calls.map(call => call.arguments as unknown as [string, RequestInit]);
  assert.ok(calls.every(([url]) => url === staging + "/functions/v1/staging-capture-refund"));
  assert.deepEqual(JSON.parse(String(calls[0][1].body)), { action: "refund", caseId });
  assert.equal(calls[0][1].body, calls[1][1].body);
  assert.deepEqual(JSON.parse(String(calls[2][1].body)), { action: "status", caseId });
  await assert.rejects(store.checkCaptureRefund({ caseId, amountPaise: amountPaise + 100 }, token), { code: "unknown" });
});

test("a refund action outside the staging Supabase project never sends a request", async context => {
  const other = createStorefrontClient({ url: "https://example.invalid", publishableKey });
  const fetchMock = context.mock.method(globalThis, "fetch");
  await assert.rejects(other.refundCapturedPayment(capture, token), { code: "capture_refund_disabled" });
  assert.equal(fetchMock.mock.callCount(), 0);
});
