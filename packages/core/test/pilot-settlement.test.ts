import assert from "node:assert/strict";
import test from "node:test";
import { createStorefrontClient } from "../src/index.ts";

const url = "https://abcdefghijklmnopqrst.supabase.co";
const stagingUrl = "https://ylmsejecbgavymaqscjt.supabase.co";
const publishableKey = "sb_publishable_settlement_fixture";
const store = createStorefrontClient({ url, publishableKey, pilotSettlementProjectUrl: url });
const token = "staff-session";
const day = "2026-12-13";
const caseId = "10000000-0000-4000-8000-000000000001";
const settlementId = "setl_Fixture";
const payment = { kind: "payment", caseId, status: "matched", reason: null, grossPaise: 5_000, feePaise: 75,
  taxPaise: 15, netPaise: 4_910, settlementId };
const refund = { kind: "refund", caseId, status: "matched", reason: null, grossPaise: 800, feePaise: 0,
  taxPaise: 0, netPaise: -800, settlementId };
const pending = { ...payment, status: "pending", reason: "on_hold", settlementId: null };
const batch = { id: settlementId, utr: "UTR_1234", status: "processed", merchantAmountPaise: 4_310,
  pilotNetPaise: 4_110, unattributedNetPaise: 200, mismatch: false };
const report = { day, currency: "INR", rowCount: 4, unattributedRowCount: 1, unattributedNetPaise: 200,
  rows: [payment, refund, pending], batches: [batch] };

test("pilot settlement fetch uses an authenticated dated request and preserves signed batch amounts", async context => {
  const fetcher = context.mock.method(globalThis, "fetch", async () => Response.json({
    ...report,
    rows: [{ ...payment, providerPaymentId: "private" }, refund, pending],
    batches: [{ ...batch, accountNumber: "private" }]
  }));
  assert.deepEqual(await store.getPilotSettlementReport(day, token), report);
  const [calledUrl, init] = fetcher.mock.calls[0].arguments as unknown as [string, RequestInit];
  assert.equal(calledUrl, url + "/functions/v1/pilot-settlement-reconciliation");
  assert.equal(init.method, "POST");
  assert.equal(init.redirect, "error");
  assert.deepEqual(JSON.parse(String(init.body)), { day });
  assert.equal(new Headers(init.headers).get("authorization"), `Bearer ${token}`);
});

test("pilot settlement fetch fails closed before calling an unapproved project or sending a malformed date", async context => {
  const fetcher = context.mock.method(globalThis, "fetch", async () => Response.json(report));
  for (const client of [
    createStorefrontClient({ url, publishableKey }),
    createStorefrontClient({ url, publishableKey, pilotSettlementProjectUrl: stagingUrl }),
    createStorefrontClient({ url: stagingUrl, publishableKey, pilotSettlementProjectUrl: stagingUrl }),
    createStorefrontClient({ url: `${url}/`, publishableKey, pilotSettlementProjectUrl: url })
  ]) await assert.rejects(client.getPilotSettlementReport(day, token), { code: "settlement_disabled" });
  await assert.rejects(store.getPilotSettlementReport(day, ""), { code: "unauthorized" });
  await assert.rejects(store.getPilotSettlementReport("2026-02-30", token), { code: "invalid_request" });
  assert.equal(fetcher.mock.callCount(), 0);
});

test("pilot settlement parser rejects inconsistent evidence and unsigned fields with invalid magnitudes", async context => {
  const invalid = [
    { ...report, day: "2026-12-12" },
    { ...report, currency: "USD" },
    { ...report, rowCount: 5 },
    { ...report, unattributedNetPaise: 201 },
    { ...report, rows: [{ ...payment, feePaise: -1 }, refund, pending] },
    { ...report, rows: [{ ...payment, netPaise: Number.MAX_SAFE_INTEGER + 1 }, refund, pending] },
    { ...report, rows: [{ ...payment, settlementId: null }, refund, pending] },
    { ...report, batches: [{ ...batch, status: "failed" }] },
    { ...report, batches: [{ ...batch, utr: null }] },
    { ...report, batches: [{ ...batch, merchantAmountPaise: 4_311 }] },
    { ...report, batches: [{ ...batch, mismatch: true }] },
    { ...report, batches: [{ ...batch, pilotNetPaise: 4_111 }] },
    { ...report, batches: [batch, { ...batch, id: "setl_Unrelated" }] },
    { ...report, batches: [batch, batch] },
    { ...report, batches: [] }
  ];
  context.mock.method(globalThis, "fetch", async () => Response.json(invalid.shift()));
  for (let index = invalid.length; index > 0; index--) {
    await assert.rejects(store.getPilotSettlementReport(day, token), { code: "unknown" });
  }
});

test("pilot settlement status reports preserve review and operational errors", async context => {
  const needsReview = { ...report, batches: [{ ...batch, mismatch: true }],
    rows: [
      { ...payment, status: "needs_review", reason: "batch_mismatch" },
      { ...refund, status: "needs_review", reason: "ledger_conflict" },
      pending
    ] };
  const awaitingSettlement = { ...report, batches: [{ ...batch, status: "created", utr: null, merchantAmountPaise: 0 }],
    rows: [payment, refund, pending].map(row => ({ ...row, status: "pending", reason: "awaiting_settlement" })) };
  const empty = { ...report, rowCount: 0, unattributedRowCount: 0, unattributedNetPaise: 0, rows: [], batches: [] };
  const responses = [
    Response.json(needsReview), Response.json(awaitingSettlement), Response.json(empty),
    Response.json({ code: "settlement_limit" }, { status: 503 }),
    Response.json({ code: "gateway_auth_denied" }, { status: 401 }),
    Response.json({ code: "forbidden" }, { status: 403 })
  ];
  context.mock.method(globalThis, "fetch", async () => responses.shift());
  assert.deepEqual(await store.getPilotSettlementReport(day, token), needsReview);
  assert.deepEqual(await store.getPilotSettlementReport(day, token), awaitingSettlement);
  assert.deepEqual(await store.getPilotSettlementReport(day, token), empty);
  await assert.rejects(store.getPilotSettlementReport(day, token), { code: "settlement_limit" });
  await assert.rejects(store.getPilotSettlementReport(day, token), { code: "unauthorized" });
  await assert.rejects(store.getPilotSettlementReport(day, token), { code: "forbidden" });
});
