import assert from "node:assert/strict";
import test from "node:test";
import { cityCenterHubSlug, createStorefrontClient } from "../src/index.ts";

const url = "https://ylmsejecbgavymaqscjt.supabase.co";
const publishableKey = "sb_publishable_fixture";
const store = createStorefrontClient({ url, publishableKey });
const token = "staff-session";
const caseId = "10000000-0000-4000-8000-000000000001";
const day = "2026-12-13";
const checkedAt = "2026-12-13T06:00:00Z";
const entry = { case_id: caseId, order_id: null, received_at: "2026-12-12T20:00:00Z",
  kind: "razorpay_test", amount_paise: 2_500, disposition: "refund_required",
  processed_refund_paise: 2_500, pending_refund_paise: 0, failed_refund_paise: 0, needs_review: false };
const summary = { test_capture_count: 1, test_capture_paise: 2_500, test_processed_refund_paise: 2_500,
  test_pending_refund_paise: 0, test_failed_refund_paise: 0, sandbox_count: 1, sandbox_nominal_paise: 5_000, review_count: 0 };

test("reconciliation keeps capture-date totals and no-charge sandbox amounts separate", async context => {
  const fetcher = context.mock.method(globalThis, "fetch", async () =>
    Response.json({ day, as_of: checkedAt, summary, entries: [{ ...entry, provider_payment_id: "private" }] }));
  const report = await store.getHubPaymentReconciliation(day, 0, token);
  assert.equal(report.summary.testCapturePaise, 2_500);
  assert.equal(report.summary.testProcessedRefundPaise, 2_500);
  assert.equal(report.summary.sandboxNominalPaise, 5_000);
  assert.equal(report.entries[0].receivedAt, entry.received_at);
  assert.equal(report.entries[0].orderId, null);
  assert.ok(!("provider_payment_id" in report.entries[0]));
  const [calledUrl, init] = fetcher.mock.calls[0].arguments as unknown as [string, RequestInit];
  assert.equal(calledUrl, url + "/rest/v1/rpc/hub_payment_reconciliation_v1");
  assert.deepEqual(JSON.parse(String(init.body)), { p_hub_slug: cityCenterHubSlug, p_day: day, p_offset: 0 });
  assert.equal(new Headers(init.headers).get("authorization"), `Bearer ${token}`);
});

test("provider reconciliation submits only an opaque case and verifies response identity", async context => {
  const values = [{ caseId, status: "matched", checkedAt }, { caseId: "unrelated", status: "matched", checkedAt }];
  const fetcher = context.mock.method(globalThis, "fetch", async () => Response.json(values.shift()));
  assert.deepEqual(await store.verifyReconciliationCapture(caseId, token), { caseId, status: "matched", checkedAt });
  await assert.rejects(store.verifyReconciliationCapture(caseId, token), { code: "unknown" });
  const [calledUrl, init] = fetcher.mock.calls[0].arguments as unknown as [string, RequestInit];
  assert.equal(calledUrl, url + "/functions/v1/staging-payment-reconciliation");
  assert.deepEqual(JSON.parse(String(init.body)), { caseId });
});

test("the report and provider verification fail closed without valid staging inputs", async context => {
  const fetcher = context.mock.method(globalThis, "fetch", async () => Response.json({}));
  const other = createStorefrontClient({ url: "https://outside-staging.invalid", publishableKey });
  await assert.rejects(other.getHubPaymentReconciliation(day, 0, token), { code: "reconciliation_disabled" });
  await assert.rejects(other.verifyReconciliationCapture(caseId, token), { code: "reconciliation_disabled" });
  await assert.rejects(store.verifyReconciliationCapture(caseId, ""), { code: "forbidden" });
  await assert.rejects(store.getHubPaymentReconciliation("2026-02-30", 0, token), { code: "invalid_request" });
  assert.equal(fetcher.mock.callCount(), 0);
});
