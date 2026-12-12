import assert from "node:assert/strict";
import test from "node:test";
import { cityCenterHubSlug, createStorefrontClient } from "../src/index.ts";

const url = "https://ylmsejecbgavymaqscjt.supabase.co";
const publishableKey = "sb_publishable_fixture";
const store = createStorefrontClient({ url, publishableKey });
const token = "staff-session";
const caseId = "10000000-0000-4000-8000-000000000001";
const orderId = "20000000-0000-4000-8000-000000000001";
const productId = "30000000-0000-4000-8000-000000000001";
const requestId = "40000000-0000-4000-8000-000000000001";
const reportedAt = "2026-12-12T04:00:00Z";
const reply = { case_id: caseId, order_id: orderId, product_id: productId, name_en: "Ponni rice", name_ta: "பொன்னி அரிசி",
  missing_units: 1, status: "open", reported_at: reportedAt, resolved_at: null, stock_before_units: null, stock_after_units: null };
const resolved = { ...reply, status: "resolved", resolved_at: "2026-12-12T04:05:00Z", stock_before_units: 3, stock_after_units: 2 };

test("stock discrepancy requests are authenticated and the server owns the stock adjustment", async context => {
  const results = [reply, reply, reply, resolved, resolved];
  const fetcher = context.mock.method(globalThis, "fetch", async () => Response.json([results.shift()]));
  const [listed] = await store.getHubStockDiscrepancies(token);
  assert.equal(listed.caseId, caseId);
  assert.equal(listed.stockAfterUnits, null);
  const report = { orderId, productId, missingUnits: 1, requestId };
  assert.deepEqual(await store.reportStockDiscrepancy(report, token), listed);
  assert.deepEqual(await store.reportStockDiscrepancy(report, token), listed);
  const settled = await store.resolveStockDiscrepancy(caseId, token);
  assert.equal(settled.stockAfterUnits, 2);
  assert.deepEqual(await store.resolveStockDiscrepancy(caseId, token), settled);
  const calls = fetcher.mock.calls.map(call => call.arguments as unknown as [string, RequestInit]);
  assert.ok(calls.every(([, init]) => new Headers(init.headers).get("authorization") === `Bearer ${token}`));
  assert.equal(calls[0][0], url + "/rest/v1/rpc/hub_stock_discrepancies_v1");
  assert.deepEqual(JSON.parse(String(calls[0][1].body)), { p_hub_slug: cityCenterHubSlug });
  assert.equal(calls[1][0], url + "/rest/v1/rpc/report_stock_discrepancy_v1");
  assert.deepEqual(JSON.parse(String(calls[1][1].body)), {
    p_order_id: orderId, p_product_id: productId, p_missing_units: 1, p_request_id: requestId
  });
  assert.equal(calls[1][1].body, calls[2][1].body);
  assert.equal(calls[3][0], url + "/rest/v1/rpc/resolve_stock_discrepancy_v1");
  assert.deepEqual(JSON.parse(String(calls[3][1].body)), { p_case_id: caseId });
  assert.equal(calls[3][1].body, calls[4][1].body);
});

test("discrepancy retries display shortages and reject inconsistent resolution audits", async context => {
  const responses = [
    Response.json({ code: "P0001", message: "insufficient_stock" }, { status: 400 }),
    Response.json([{ ...resolved, stock_after_units: 1 }]),
    Response.json([{ ...resolved, case_id: orderId }])
  ];
  const fetcher = context.mock.method(globalThis, "fetch", async () => responses.shift());
  const other = createStorefrontClient({ url: "https://outside-staging.invalid", publishableKey });
  await assert.rejects(other.resolveStockDiscrepancy(caseId, token), { code: "wrong_environment" });
  await assert.rejects(store.resolveStockDiscrepancy(caseId, ""), { code: "forbidden" });
  assert.equal(fetcher.mock.callCount(), 0);
  await assert.rejects(store.resolveStockDiscrepancy(caseId, token), { code: "insufficient_stock" });
  await assert.rejects(store.resolveStockDiscrepancy(caseId, token), { code: "unknown" });
  await assert.rejects(store.resolveStockDiscrepancy(caseId, token), { code: "unknown" });
});

test("an open stock discrepancy suppresses Pack, including on a stale queue response", async context => {
  context.mock.method(globalThis, "fetch", async () => Response.json({
    roles: ["picker"], riders: [], orders: [{
      order_id: orderId, status: "picking", updated_at: reportedAt, created_at: reportedAt, is_test_order: true,
      subtotal_paise: 2500, rider_id: null, latitude: null, longitude: null, stock_discrepancy: true,
      can_report_stock_discrepancy: true, allowed_actions: ["pack"],
      items: [{ product_id: productId, name_en: "Ponni rice", name_ta: "பொன்னி அரிசி", quantity: 1, unit_price_paise: 2500 }]
    }]
  }));
  const [order] = (await store.getHubFulfillment(token)).orders;
  assert.equal(order.stockDiscrepancy, true);
  assert.equal(order.canReportStockDiscrepancy, true);
  assert.deepEqual(order.allowedActions, []);
});
