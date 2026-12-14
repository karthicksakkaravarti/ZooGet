import assert from "node:assert/strict";
import test from "node:test";
import { cityCenterHubSlug, createStorefrontClient, isPilotFulfillmentEnabled } from "../src/index.ts";

const project = "https://abcdefghijklmnopqrst.supabase.co";
const staging = "https://ylmsejecbgavymaqscjt.supabase.co";
const publishableKey = "sb_publishable_fixture";
const token = "staff-session";
const pilot = createStorefrontClient({ url: project, publishableKey, pilotFulfillmentProjectUrl: project });
const ids = {
  order: "10000000-0000-4000-8000-000000000001",
  product: "20000000-0000-4000-8000-000000000001",
  request: "30000000-0000-4000-8000-000000000001",
  case: "40000000-0000-4000-8000-000000000001",
  lot: "50000000-0000-4000-8000-000000000001",
  recall: "60000000-0000-4000-8000-000000000001"
};
const time = "2026-12-14T10:05:00Z";
const item = { product_id: ids.product, name_en: "Ponni rice", name_ta: "பொன்னி அரிசி", quantity: 2, unit_price_paise: 2500 };
const paidRow = {
  order_id: ids.order, status: "picking", created_at: time, updated_at: time, rider_id: null,
  subtotal_paise: 5000, items: [item], latitude: null, longitude: null,
  is_test_order: false, is_paid_pilot_order: true, allowed_actions: ["pack"],
  can_report_stock_discrepancy: true, trace_lots: [{ product_id: ids.product, lot_code: "B-01", quantity: 2, pick_verified: false }]
};
const queue = (orders: unknown[], roles = ["picker"]) => ({ roles, orders, riders: [] });

test("paid stock operations require only the explicitly approved hosted project and publishable key", async context => {
  const fetcher = context.mock.method(globalThis, "fetch", async () => Response.json([]));
  assert.equal(isPilotFulfillmentEnabled(project, project, true), true);
  for (const [url, approved, enabled] of [
    [staging, staging, true], [project, project, false], [project, undefined, true],
    [project, staging, true], [`${project}/`, project, true], [` ${project}`, project, true],
    ["https://example.invalid", "https://example.invalid", true]
  ] as const) {
    assert.equal(isPilotFulfillmentEnabled(url, approved, enabled), false);
  }
  const unapprovedClients = [
    createStorefrontClient({ url: project, publishableKey }),
    createStorefrontClient({ url: project, publishableKey, pilotFulfillmentProjectUrl: staging }),
    createStorefrontClient({ url: project, publishableKey: "non-publishable-key", pilotFulfillmentProjectUrl: project })
  ];
  const replacement = { orderId: ids.order, expectedRiderId: ids.product, newRiderId: ids.case,
    requestId: ids.request, reason: "Parcel transferred" };
  for (const client of unapprovedClients) {
    await assert.rejects(client.getHubPilotFulfillment(token), { code: "fulfillment_disabled" });
    await assert.rejects(client.reassignPilotDelivery(replacement, token), { code: "fulfillment_disabled" });
    await assert.rejects(client.getHubStockDiscrepancies(token), { code: "wrong_environment" });
    await assert.rejects(client.getHubRecallLots(token), { code: "wrong_environment" });
  }
  const stagingClient = createStorefrontClient({ url: staging, publishableKey, pilotFulfillmentProjectUrl: staging });
  await assert.rejects(stagingClient.reassignPilotDelivery(replacement, token), { code: "fulfillment_disabled" });
  await assert.rejects(pilot.getHubPilotFulfillment(""), { code: "forbidden" });
  await assert.rejects(pilot.reassignPilotDelivery(replacement, ""), { code: "forbidden" });
  assert.equal(fetcher.mock.callCount(), 0);
});

test("paid rider replacement preserves the request on retry and only accepts the expected assignment", async context => {
  const expectedRiderId = "72000000-0000-4000-8000-000000000001";
  const newRiderId = "72000000-0000-4000-8000-000000000002";
  const request = { orderId: ids.order, expectedRiderId, newRiderId, requestId: ids.request, reason: " Parcel transferred " };
  const updated = { order_id: ids.order, status: "out_for_delivery", updated_at: time, rider_id: newRiderId };
  const replies = [
    () => { throw new TypeError("Connection interrupted"); },
    () => Response.json(updated),
    () => Response.json({ ...updated, rider_id: expectedRiderId }),
    () => Response.json({ code: "P0001", message: "product_recall_hold" }, { status: 400 }),
    () => Response.json({ code: "P0001", message: "request_conflict" }, { status: 400 })
  ];
  const fetcher = context.mock.method(globalThis, "fetch", async () => replies.shift()?.());
  await assert.rejects(pilot.reassignPilotDelivery({ ...request, newRiderId: expectedRiderId }, token), { code: "invalid_rider" });
  await assert.rejects(pilot.reassignPilotDelivery({ ...request, reason: "Two\nlines" }, token), { code: "invalid_request" });
  await assert.rejects(pilot.reassignStagingDelivery(request, token), { code: "forbidden" });
  assert.equal(fetcher.mock.callCount(), 0);
  await assert.rejects(pilot.reassignPilotDelivery(request, token), { code: "unknown" });
  assert.deepEqual(await pilot.reassignPilotDelivery(request, token), {
    id: ids.order, status: "out_for_delivery", updatedAt: time, riderId: newRiderId
  });
  await assert.rejects(pilot.reassignPilotDelivery(request, token), { code: "unknown" });
  await assert.rejects(pilot.reassignPilotDelivery(request, token), { code: "product_recall_hold" });
  await assert.rejects(pilot.reassignPilotDelivery(request, token), { code: "request_conflict" });
  const calls = fetcher.mock.calls.map(call => call.arguments as unknown as [string, RequestInit]);
  assert.equal(calls.length, 5);
  for (const [url, req] of calls) {
    assert.equal(url, project + "/rest/v1/rpc/reassign_pilot_delivery_v1");
    assert.equal(req.redirect, "error");
    assert.equal(new Headers(req.headers).get("Authorization"), `Bearer ${token}`);
    assert.deepEqual(JSON.parse(String(req.body)), { p_order_id: ids.order, p_expected_rider_id: expectedRiderId,
      p_new_rider_id: newRiderId, p_request_id: ids.request, p_reason: "Parcel transferred" });
  }
});

test("paid queue validates the paid marker and suppresses packing or stock actions when held", async context => {
  const payloads = [
    queue([paidRow]),
    queue([{ ...paidRow, recall_hold: true, allowed_actions: ["pack", "assign_rider"] }]),
    queue([{ ...paidRow, is_paid_pilot_order: undefined }]),
    queue([{ ...paidRow, is_test_order: true }]),
    queue([paidRow], ["rider"]),
    queue([paidRow])
  ];
  const fetcher = context.mock.method(globalThis, "fetch", async () => Response.json(payloads.shift()));
  const [line] = (await pilot.getHubPilotFulfillment(token)).orders;
  assert.equal(line.isPaidPilotOrder, true);
  assert.equal(line.isTestOrder, false);
  assert.equal(line.canReportStockDiscrepancy, true);
  assert.deepEqual(line.allowedActions, []);
  const [held] = (await pilot.getHubPilotFulfillment(token)).orders;
  assert.equal(held.canReportStockDiscrepancy, false);
  assert.deepEqual(held.allowedActions, []);
  for (let attempt = 0; attempt < 3; attempt++) {
    await assert.rejects(pilot.getHubPilotFulfillment(token), { code: "unknown" });
  }
  const [legacy] = (await pilot.getHubFulfillment(token)).orders;
  assert.equal(legacy.isPaidPilotOrder, undefined);
  assert.equal(legacy.canReportStockDiscrepancy, false);
  const calls = fetcher.mock.calls.map(call => call.arguments as unknown as [string, RequestInit]);
  assert.deepEqual(calls.map(([url]) => url), [
    ...Array(5).fill(project + "/rest/v1/rpc/hub_pilot_fulfillment_v1"),
    project + "/rest/v1/rpc/hub_fulfillment_v1"
  ]);
  assert.ok(calls.every(([, request]) => request.redirect === "error"));
});

test("paid stock and lot operations send scoped input to paid RPCs and surface the server holds", async context => {
  const open = { case_id: ids.case, order_id: ids.order, product_id: ids.product, name_en: item.name_en,
    name_ta: item.name_ta, missing_units: 1, status: "open", reported_at: time,
    resolved_at: null, stock_before_units: null, stock_after_units: null };
  const resolved = { ...open, status: "resolved", resolved_at: time, stock_before_units: 5, stock_after_units: 4 };
  const lot = { lot_id: ids.lot, product_id: ids.product, product_name: item.name_en, lot_code: "B-01",
    supplier: "Fixture supplier", received_at: time, received_units: 5, active: true, available_units: 4,
    storefront_enabled: true, recall_id: null, recall_reason: null, recalled_at: null, quarantined_units: null };
  const recalled = { ...lot, storefront_enabled: false, recall_id: ids.recall, recall_reason: "Seal inspection",
    recalled_at: time, quarantined_units: 4 };
  const datedLot = { ...lot, date_status: "untracked", expiry_kind: null, printed_expiry: null,
    printed_best_before: null, sell_through_on: null, date_evidence_reference: null,
    date_quarantined_units: null, date_quarantine_recorded_units: null, date_quarantine_reference: null };
  const responses = [
    Response.json([open]), Response.json([open]), Response.json([resolved]), Response.json([datedLot]),
    Response.json([datedLot]), Response.json(true), Response.json([recalled]),
    Response.json({ orders: [{ order_id: ids.order, status: "picking", quantity: 2, pick_verified: true }],
      total_count: 1, unverified_count: 0 }),
    Response.json({ code: "P0001", message: "product_recall_hold" }, { status: 400 }),
    Response.json({ code: "P0001", message: "stock_discrepancy_open" }, { status: 400 })
  ];
  const fetcher = context.mock.method(globalThis, "fetch", async () => responses.shift());
  const report = { orderId: ids.order, productId: ids.product, missingUnits: 1, requestId: ids.request };
  const confirmation = { orderId: ids.order, productId: ids.product, lotCode: " B-01 " };
  assert.equal((await pilot.getHubStockDiscrepancies(token))[0].caseId, ids.case);
  assert.equal((await pilot.reportStockDiscrepancy(report, token)).status, "open");
  assert.equal((await pilot.resolveStockDiscrepancy(ids.case, token)).stockAfterUnits, 4);
  assert.equal((await pilot.getHubRecallLots(token))[0].lotCode, "B-01");
  await pilot.receiveInventoryLot({ productId: ids.product, lotCode: " B-01 ", supplier: lot.supplier, units: 5 }, token);
  await pilot.confirmPickedLot(confirmation, token);
  assert.equal((await pilot.startProductRecall(ids.lot, recalled.recall_reason, token)).quarantinedUnits, 4);
  assert.equal((await pilot.getHubRecallOrders(ids.recall, 0, token)).orders[0].orderId, ids.order);
  await assert.rejects(pilot.reportStockDiscrepancy(report, token), { code: "product_recall_hold" });
  await assert.rejects(pilot.confirmPickedLot(confirmation, token), { code: "stock_discrepancy_open" });
  const calls = fetcher.mock.calls.map(call => call.arguments as unknown as [string, RequestInit]);
  assert.deepEqual(calls.map(([url]) => url), [
    "hub_pilot_stock_discrepancies_v1", "report_pilot_stock_discrepancy_v1", "resolve_pilot_stock_discrepancy_v1",
    "hub_pilot_recall_lots_v2", "receive_pilot_inventory_lot_v2", "confirm_pilot_picked_lot_v1",
    "start_pilot_product_recall_v1", "hub_pilot_recall_orders_v1", "report_pilot_stock_discrepancy_v1",
    "confirm_pilot_picked_lot_v1"
  ].map(name => project + "/rest/v1/rpc/" + name));
  assert.deepEqual(JSON.parse(String(calls[1][1].body)), { p_order_id: ids.order, p_product_id: ids.product,
    p_missing_units: 1, p_request_id: ids.request });
  assert.deepEqual(JSON.parse(String(calls[4][1].body)), { p_hub_slug: cityCenterHubSlug, p_product_id: ids.product,
    p_lot_code: "B-01", p_supplier: lot.supplier, p_units: 5, p_expiry_kind: null, p_printed_expiry: null,
    p_printed_best_before: null, p_sell_through_on: null, p_date_evidence_reference: null });
  assert.deepEqual(JSON.parse(String(calls[5][1].body)), { p_order_id: ids.order, p_product_id: ids.product,
    p_lot_code: "B-01" });
  assert.ok(calls.every(([, request]) => request.redirect === "error" &&
    new Headers(request.headers).get("Authorization") === `Bearer ${token}`));
});
