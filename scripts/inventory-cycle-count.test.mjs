import assert from "node:assert/strict";
import test from "node:test";
import {
  countSnapshotMatches, cycleCountFailure, parseCycleCount, parseCycleCountHistory, parseCycleCountLots, parseCycleCountSnapshot
} from "../apps/web/src/components/inventory-cycle-count-model.ts";

const at = "2026-12-14T12:18:33.123456+05:30";
const lot = {
  lot_id: "11000000-0000-4000-8000-000000000001", product_id: "21000000-0000-4000-8000-000000000001",
  lot_code: "RICE-16", name_en: "Rice", name_ta: "அரிசி"
};
const baseline = {
  catalog_revision: "31000000-0000-4000-8000-000000000001", activity_revision: "a".repeat(128),
  reserved_units: 3, unseparated_order_units: 4, expected_shelf_units: 16
};
const snapshot = { ...lot, ...baseline, available_units: 12, allocations_verified: true, open_discrepancy: false, as_of: at };
const count = {
  ...lot, ...baseline, expected_units: 12, counted_units: 14, target_units: 10, allocated_shortage_units: 0,
  count_id: "41000000-0000-4000-8000-000000000001", approval_block_reason: null, reason: "Two units missing",
  evidence_reference: "RMA/count-001", reported_at: at, reported_by: "51000000-0000-4000-8000-000000000001",
  approved_at: null, approved_by: null, approval_reference: null, approved_units: null, resulting_catalog_revision: null
};

test("compares a count to current checkout and picking activity as well as catalog stock", () => {
  const recorded = parseCycleCount(count);
  const matching = candidate => countSnapshotMatches(recorded, parseCycleCountSnapshot(candidate, lot.lot_id));
  assert.equal(matching(snapshot), true);
  assert.equal(matching({ ...snapshot, activity_revision: "b".repeat(128) }), false);
  assert.equal(matching({ ...snapshot, reserved_units: 4 }), false);
  assert.equal(matching({ ...snapshot, allocations_verified: false }), false);
  assert.equal(matching({ ...snapshot, open_discrepancy: true }), false);
  assert.equal(parseCycleCountSnapshot({ ...snapshot, expected_shelf_units: 15 }, lot.lot_id), null);
});

test("decodes a blocked physical count without inventing a stock change", () => {
  const unverified = {
    ...count, unseparated_order_units: null, expected_shelf_units: null, target_units: null, allocated_shortage_units: null,
    approval_block_reason: "cycle_count_unverified_allocations"
  };
  assert.equal(parseCycleCount(unverified)?.expectedShelfUnits, null);
  assert.equal(parseCycleCount(unverified)?.approval, null);
  assert.equal(parseCycleCount({ ...unverified, target_units: 10 }), null);
  assert.equal(parseCycleCount({ ...count, counted_units: 6, target_units: 2 }), null);
  assert.equal(parseCycleCount({ ...count, target_units: 9 }), null);
});

test("rejects incomplete, self-approved and duplicate count evidence", () => {
  const approved = {
    ...count, approved_at: at, approved_by: "51000000-0000-4000-8000-000000000002", approval_reference: "RMA/approve-001",
    approved_units: 10, resulting_catalog_revision: "31000000-0000-4000-8000-000000000002"
  };
  assert.equal(parseCycleCount(approved)?.approval?.approvedUnits, 10);
  assert.equal(parseCycleCount({ ...approved, approved_by: count.reported_by }), null);
  assert.equal(parseCycleCount({ ...approved, approval_reference: null }), null);
  assert.equal(parseCycleCountHistory([count, approved]), null);
  const searchable = { ...lot, slug: "rice" };
  assert.equal(parseCycleCountLots([searchable])?.[0].nameTa, "அரிசி");
  assert.equal(parseCycleCountLots([searchable, searchable]), null);
  assert.equal(cycleCountFailure({ message: "stale_cycle_count" }), "stale_cycle_count");
  assert.equal(cycleCountFailure(new TypeError("fetch failed")), "unknown");
});
