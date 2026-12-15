import assert from "node:assert/strict";
import test from "node:test";
import { canResolve, dispatchAccessLost, parseDispatchSnapshot, resolutionAccepted } from "../apps/web/src/components/dispatch-workspace-model.ts";

const riderId = "11000000-0000-4000-8000-000000000001";
const orderId = "22000000-0000-4000-8000-000000000001";
const issueId = "33000000-0000-4000-8000-000000000001";
const at = "2026-12-15T07:18:33.123456+00:00";
const revision = "a".repeat(32);
const rider = { rider_id: riderId, name: "Partner", available: true, availability_updated_at: at };
const issue = { issue_id: issueId, category: "pickup_delay", reported_at: at };
const assignment = { order_id: orderId, rider_id: riderId, status: "packed", updated_at: at, on_hold: false,
  picked_up_at: null, revision, issues: [issue] };
const snapshot = { riders: [rider], assignments: [assignment] };
const order = { id: orderId, riderId, status: "packed", updatedAt: at, isTestOrder: true };
const queue = { roles: ["dispatcher"], riders: [{ id: riderId, name: "Partner" }], orders: [order] };

test("dispatch activity is restricted to matching current test assignments and the dispatcher roster", () => {
  assert.deepEqual(parseDispatchSnapshot(snapshot, queue), snapshot);
  assert.deepEqual(parseDispatchSnapshot({ riders: [], assignments: [] }, { ...queue, riders: [] }), { riders: [], assignments: [] });
  for (const roles of [["picker"], ["rider"], [], ["admin"]]) {
    assert.equal(parseDispatchSnapshot(snapshot, { ...queue, roles }), null);
  }
  for (const replacement of [{ status: "out_for_delivery" }, { riderId: issueId }, { isTestOrder: false },
    { isPaidPilotOrder: true }, { updatedAt: at.replace("456", "457") }]) {
    assert.equal(parseDispatchSnapshot(snapshot, { ...queue, orders: [{ ...order, ...replacement }] }), null);
  }
});

test("no invented availability or private information in dispatcher activity", () => {
  const unknown = { ...rider, available: false, availability_updated_at: null };
  assert.equal(parseDispatchSnapshot({ ...snapshot, riders: [unknown] }, queue).riders[0].available, false);
  for (const riders of [[rider, rider], [{ ...rider, availability_updated_at: null }], [{ ...rider, session: "redacted" }]]) {
    assert.equal(parseDispatchSnapshot({ ...snapshot, riders }, queue), null);
  }
  for (const row of [{ revision: "0" }, { picked_up_at: "unknown" }, { issues: [issue, issue] },
    { issues: [{ ...issue, category: "other" }] }, { issues: [{ ...issue, phone: "redacted" }] },
    { address: "redacted" }, { on_hold: 1 }]) {
    assert.equal(parseDispatchSnapshot({ ...snapshot, assignments: [{ ...assignment, ...row }] }, queue), null);
  }
});

test("the queue keeps active work visible across offsets and excludes a suspended partner", () => {
  const orders = [{ ...order, updatedAt: "2026-12-15T12:48:33.123456+05:30" }, { ...order, id: crypto.randomUUID(), riderId: crypto.randomUUID() }];
  assert.deepEqual(parseDispatchSnapshot(snapshot, { ...queue, orders }), snapshot);
  const seconds = { ...order, updatedAt: at.replace(".123456", ".100") };
  assert.ok(parseDispatchSnapshot({ ...snapshot, assignments: [{ ...assignment, updated_at: at.replace(".123456", ".1") }] },
    { ...queue, orders: [seconds] }));
  assert.equal(dispatchAccessLost({ code: "P0001", message: "forbidden" }), true);
  assert.equal(dispatchAccessLost({ code: "PGRST301" }), true);
  assert.equal(dispatchAccessLost({ code: "P0001", message: "stale_transition" }), false);
  assert.equal(dispatchAccessLost(null), false);
});

test("resolutions require the exact active issue, assignment revision and a valid request id", () => {
  const request = { p_issue_id: issueId, p_revision: revision, p_request_id: crypto.randomUUID() };
  assert.equal(canResolve(snapshot, request), true);
  assert.equal(canResolve(snapshot, { ...request, p_issue_id: orderId }), false);
  assert.equal(canResolve(snapshot, { ...request, p_revision: "b".repeat(32) }), false);
  assert.equal(canResolve(snapshot, { ...request, p_request_id: "" }), false);
  assert.equal(resolutionAccepted({ ok: true }), true);
  for (const data of [undefined, null, [], { ok: false }, { ok: true, unrecognized: true }]) {
    assert.equal(resolutionAccepted(data), false);
  }
});
