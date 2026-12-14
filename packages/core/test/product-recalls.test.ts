import assert from "node:assert/strict";
import test from "node:test";
import { cityCenterHubSlug, createStorefrontClient } from "../src/index.ts";

const url = "https://ylmsejecbgavymaqscjt.supabase.co";
const publishableKey = "sb_publishable_fixture";
const store = createStorefrontClient({ url, publishableKey });
const token = "staff-session";
const lotId = "10000000-0000-4000-8000-000000000001";
const productId = "20000000-0000-4000-8000-000000000001";
const orderId = "30000000-0000-4000-8000-000000000001";
const recallId = "40000000-0000-4000-8000-000000000001";
const lotCode = "QA.Batch-03";
const supplier = "Test Supplier";
const reason = "Seal integrity check";
const receivedAt = "2026-12-13T04:00:00Z";
const lot = { lot_id: lotId, product_id: productId, product_name: "Ponni rice", lot_code: lotCode, supplier,
  received_units: 4, received_at: receivedAt, active: true, storefront_enabled: true, available_units: 4,
  recall_id: null, recall_reason: null, recalled_at: null, quarantined_units: null };
const recalled = { ...lot, recall_id: recallId, recall_reason: reason, recalled_at: "2026-12-13T04:30:00Z",
  quarantined_units: 2, storefront_enabled: false, available_units: 2 };
const receipt = { productId, lotCode: " " + lotCode, supplier, units: 4 };
const receiptArgs = { p_hub_slug: cityCenterHubSlug, p_product_id: productId, p_lot_code: lotCode, p_supplier: supplier, p_units: 4 };
const noDates = { expiry_kind: null, printed_expiry: null, printed_best_before: null,
  sell_through_on: null, date_evidence_reference: null };
const noQuarantine = { date_quarantined_units: null, date_quarantine_recorded_units: null, date_quarantine_reference: null };
const active = { ...lot, ...noDates, ...noQuarantine, date_status: "untracked" };
const verified = { ...active, expiry_kind: "expiry", printed_expiry: "2027-05", printed_best_before: "2027-04-30",
  sell_through_on: "2027-04-29", date_evidence_reference: "Fixture label / 14", date_status: "verified" };
const datedReceipt = { ...receipt, expiryKind: "expiry" as const, printedExpiry: "2027-05", printedBestBefore: "2027-04-30",
  sellThroughOn: "2027-04-29", dateEvidenceReference: " Fixture label / 14 " };
const rpc = (name: string) => url + "/rest/v1/rpc/" + name;
const missing = () => Response.json({ code: "PGRST202" }, { status: 404 });

test("staging receipt, picked lot confirmation and recall send only scoped staff input", async context => {
  const data = [[active], [active], [active], true, [recalled]];
  const fetcher = context.mock.method(globalThis, "fetch", async () => Response.json(data.shift()));
  const [listed] = await store.getHubRecallLots(token);
  assert.equal(listed.lotCode, lotCode);
  assert.equal(listed.dateStatus, "untracked");
  assert.deepEqual(await store.receiveInventoryLot(receipt, token), listed);
  assert.deepEqual(await store.receiveInventoryLot(receipt, token), listed);
  await store.confirmPickedLot({ orderId, productId, lotCode }, token);
  assert.equal((await store.startProductRecall(lotId, reason, token)).quarantinedUnits, 2);
  const calls = fetcher.mock.calls.map(call => call.arguments as unknown as [string, RequestInit]);
  assert.ok(calls.every(([, init]) => new Headers(init.headers).get("authorization") === `Bearer ${token}`));
  assert.equal(calls[0][0], rpc("hub_recall_lots_v2"));
  assert.deepEqual(JSON.parse(String(calls[0][1].body)), { p_hub_slug: cityCenterHubSlug });
  assert.deepEqual(JSON.parse(String(calls[1][1].body)), {
    ...receiptArgs, p_expiry_kind: null, p_printed_expiry: null, p_printed_best_before: null,
    p_sell_through_on: null, p_date_evidence_reference: null
  });
  assert.equal(calls[1][1].body, calls[2][1].body);
  assert.deepEqual(JSON.parse(String(calls[3][1].body)), { p_order_id: orderId, p_product_id: productId, p_lot_code: lotCode });
  assert.deepEqual(JSON.parse(String(calls[4][1].body)), { p_lot_id: lotId, p_reason: reason });
});

test("v2 date receipt verifies stored precision, dates and evidence across exact retries", async context => {
  const responses = [[verified], [{ ...verified, date_status: "cutoff_passed" }], [{ ...verified, printed_expiry: "2027-05-01" }]];
  const fetcher = context.mock.method(globalThis, "fetch", async () => Response.json(responses.shift()));
  const received = await store.receiveInventoryLot(datedReceipt, token);
  assert.equal(received.expiryKind, "expiry");
  assert.equal(received.printedExpiry, "2027-05");
  assert.equal(received.printedBestBefore, "2027-04-30");
  assert.equal(received.dateEvidenceReference, "Fixture label / 14");
  assert.equal((await store.receiveInventoryLot(datedReceipt, token)).dateStatus, "cutoff_passed");
  await assert.rejects(store.receiveInventoryLot(datedReceipt, token), { code: "unknown" });
  const calls = fetcher.mock.calls.map(call => call.arguments as unknown as [string, RequestInit]);
  assert.ok(calls.every(([target, init]) => target === rpc("receive_inventory_lot_v2") && init.body === calls[0][1].body));
  assert.deepEqual(JSON.parse(String(calls[0][1].body)), {
    ...receiptArgs, p_expiry_kind: "expiry", p_printed_expiry: "2027-05", p_printed_best_before: "2027-04-30",
    p_sell_through_on: "2027-04-29", p_date_evidence_reference: "Fixture label / 14"
  });
});

test("unavailable v2 permits only lossless fallback, with no downgrade after a wrong response", async context => {
  let response = missing;
  const fetcher = context.mock.method(globalThis, "fetch", async (target: string) => target.endsWith("_v2")
    ? response() : Response.json([lot]));
  const [listed] = await store.getHubRecallLots(token);
  assert.equal(listed.dateStatus, undefined);
  assert.deepEqual(await store.receiveInventoryLot(receipt, token), listed);
  await assert.rejects(store.receiveInventoryLot(datedReceipt, token), { code: "lot_dates_unavailable" });
  response = () => Response.json({ code: "PGRST205" }, { status: 404 });
  await assert.rejects(store.receiveInventoryLot(receipt, token), { code: "unknown" });
  response = () => Response.json([lot]);
  await assert.rejects(store.getHubRecallLots(token), { code: "unknown" });
  const calls = fetcher.mock.calls.map(call => call.arguments as unknown as [string, RequestInit]);
  assert.deepEqual(calls.map(([target]) => target), [
    "hub_recall_lots_v2", "hub_recall_lots_v1", "receive_inventory_lot_v2", "receive_inventory_lot_v1",
    "receive_inventory_lot_v2", "receive_inventory_lot_v2", "hub_recall_lots_v2"
  ].map(rpc));
  assert.deepEqual(JSON.parse(String(calls[3][1].body)), receiptArgs);
});

test("roster distinguishes missing date evidence from verified and quarantine states", async context => {
  const variants = [
    { ...active, date_status: "missing_dates" }, verified, { ...verified, date_status: "cutoff_passed" },
    { ...verified, date_status: "quarantined", date_quarantined_units: 0,
      date_quarantine_recorded_units: 4, date_quarantine_reference: "Stock check" }
  ];
  let rows = variants;
  context.mock.method(globalThis, "fetch", async () => Response.json(rows));
  assert.deepEqual((await store.getHubRecallLots(token)).map(row => row.dateStatus),
    ["missing_dates", "verified", "cutoff_passed", "quarantined"]);
  for (const invalid of [
    { ...active, date_status: null }, { ...verified, expiry_kind: "use by" },
    { ...verified, date_evidence_reference: "bad@code" }, { ...verified, sell_through_on: "2027-04" },
    { ...variants[3], date_quarantine_recorded_units: null }
  ]) {
    rows = [invalid] as typeof variants;
    await assert.rejects(store.getHubRecallLots(token), { code: "unknown" });
  }
});

test("cutoff quarantine sends counted units and reference and validates the returned action", async context => {
  const input = { lotId, countedUnits: 0, reference: " Stock check  " };
  const quarantined = { ...verified, date_status: "quarantined", storefront_enabled: false, active: false,
    available_units: 0, date_quarantined_units: 0, date_quarantine_recorded_units: 4, date_quarantine_reference: "Stock check" };
  const responses = [[quarantined], [{ ...quarantined, lot_id: orderId }], [{ ...quarantined, storefront_enabled: true }],
    [{ ...quarantined, date_quarantined_units: 1 }], [{ ...quarantined, date_quarantine_reference: "Other reference" }]];
  const fetcher = context.mock.method(globalThis, "fetch", async () => Response.json(responses.shift()));
  const result = await store.quarantineInventoryLot(input, token);
  assert.equal(result.dateQuarantinedUnits, 0);
  assert.equal(result.dateQuarantineRecordedUnits, 4);
  for (let index = 0; index < 4; index++) await assert.rejects(store.quarantineInventoryLot(input, token), { code: "unknown" });
  const calls = fetcher.mock.calls.map(call => call.arguments as unknown as [string, RequestInit]);
  const params = { p_hub_slug: cityCenterHubSlug, p_lot_id: lotId, p_counted_units: 0, p_reference: "Stock check" };
  for (const [target, init] of calls) {
    assert.equal(target, rpc("quarantine_inventory_lot_v1"));
    assert.deepEqual(JSON.parse(String(init.body)), params);
  }
});

test("lot date writes surface authoritative validation, stale conflicts and authorization", async context => {
  const messages = ["invalid_inventory_lot_dates", "lot_dates_required", "lot_outside_sale_through", "request_conflict", "lot_date_not_expired"];
  const fetcher = context.mock.method(globalThis, "fetch", async () =>
    Response.json({ code: "P0001", message: messages.shift() }, { status: 400 }));
  await assert.rejects(store.receiveInventoryLot(datedReceipt, ""), { code: "forbidden" });
  const other = createStorefrontClient({ url: "https://example.invalid", publishableKey });
  await assert.rejects(other.quarantineInventoryLot({ lotId, countedUnits: 0, reference: "QC" }, token), { code: "wrong_environment" });
  assert.equal(fetcher.mock.callCount(), 0);
  for (const code of messages.slice(0, 4)) await assert.rejects(store.receiveInventoryLot(datedReceipt, token), { code });
  await assert.rejects(store.quarantineInventoryLot({ lotId, countedUnits: 0, reference: "QC" }, token), { code: "lot_date_not_expired" });
  assert.equal(fetcher.mock.callCount(), 5);
});

test("recall lookup keeps exact and unverified counts and omits private customer details", async context => {
  const fetcher = context.mock.method(globalThis, "fetch", async () => Response.json({
    orders: [{ order_id: orderId, status: "delivered", quantity: 1, pick_verified: true, internal_contact: "private" }],
    total_count: 26, unverified_count: 3
  }));
  const result = await store.getHubRecallOrders(recallId, 25, token);
  assert.deepEqual(result, {
    orders: [{ orderId, status: "delivered", quantity: 1, pickVerified: true }], totalCount: 26, unverifiedCount: 3
  });
  const [calledUrl, init] = fetcher.mock.calls[0].arguments as unknown as [string, RequestInit];
  assert.equal(calledUrl, url + "/rest/v1/rpc/hub_recall_orders_v1");
  assert.deepEqual(JSON.parse(String(init.body)), { p_recall_id: recallId, p_offset: 25 });
});

test("recall actions reject non-staging and mismatched or still-sellable acknowledgement", async context => {
  const data = [[{ ...recalled, storefront_enabled: true }], [{ ...recalled, lot_id: orderId }]];
  const fetcher = context.mock.method(globalThis, "fetch", async () => Response.json(data.shift()));
  const other = createStorefrontClient({ url: "https://example.invalid", publishableKey });
  await assert.rejects(other.startProductRecall(lotId, reason, token), { code: "wrong_environment" });
  await assert.rejects(store.getHubRecallOrders(recallId, 0, ""), { code: "forbidden" });
  assert.equal(fetcher.mock.callCount(), 0);
  await assert.rejects(store.startProductRecall(lotId, reason, token), { code: "unknown" });
  await assert.rejects(store.startProductRecall(lotId, reason, token), { code: "unknown" });
});

test("unverified lot and recall flags suppress stale queue actions", async context => {
  const row = { order_id: orderId, status: "picking", updated_at: receivedAt, created_at: receivedAt,
    is_test_order: true, subtotal_paise: 2_500, rider_id: null, latitude: null, longitude: null,
    allowed_actions: ["pack"], trace_lots: [{ product_id: productId, lot_code: lotCode, quantity: 1, pick_verified: false }],
    items: [{ product_id: productId, name_en: "Ponni rice", name_ta: "பொன்னி அரிசி", quantity: 1, unit_price_paise: 2_500 }] };
  context.mock.method(globalThis, "fetch", async () =>
    Response.json({ roles: ["picker"], riders: [], orders: [row, { ...row, recall_hold: true }] }));
  const [awaitingVerification, affected] = (await store.getHubFulfillment(token)).orders;
  assert.equal(awaitingVerification.traceLots?.[0].lotCode, lotCode);
  assert.deepEqual(awaitingVerification.allowedActions, []);
  assert.equal(affected.recallHold, true);
  assert.deepEqual(affected.allowedActions, []);
});
