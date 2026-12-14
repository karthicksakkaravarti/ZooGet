import assert from "node:assert/strict";
import test from "node:test";
import {
  financeVerificationInIst, parsePrivacyReviewAccess, parsePrivacyReviewList, parsePrivacyReviewReferences, parsePrivacyReviewRow,
  privacyBlockers, privacyReviewActions, privacyReviewFailure, privacyReviewPageSize
} from "../apps/web/src/components/pilot-deletion-review-model.ts";

const at = "2026-12-15T07:18:33.123456+00:00";
const requestId = "11000000-0000-4000-8000-000000000001";
const allClear = Object.fromEntries(privacyBlockers.map(key => [key, 0]));
const row = { request_id: requestId, status: "under_review", requested_at: at, updated_at: at, snapshot_revision: "a".repeat(64),
  finance_reviewed_at: at, operations_reviewed_at: at, blockers: allClear };

test("requires the redacted table row and preserves the database review version", () => {
  assert.deepEqual(parsePrivacyReviewAccess([{ finance: false, operations: true }]), { finance: false, operations: true });
  assert.equal(parsePrivacyReviewAccess({ finance: false, operations: true }), null);
  const parsed = parsePrivacyReviewRow(row);
  assert.equal(parsed.snapshotRevision, row.snapshot_revision);
  assert.equal(parsed.updatedAt, at);
  assert.deepEqual(parsePrivacyReviewList([row]), [parsed]);
  assert.equal(parsePrivacyReviewList([row, row]), null);
  assert.equal(parsePrivacyReviewRow({ ...row, owner_phone: "+916000000000" }), null);
  assert.equal(parsePrivacyReviewRow({ ...row, snapshot_revision: "\n" + row.snapshot_revision }), null);
  assert.equal(parsePrivacyReviewRow({ ...row, blockers: { ...row.blockers, settlement_holds: -1 } }), null);
});

test("keeps Finance and Operations controls separate and hides approval when a blocker returns", () => {
  const parsed = parsePrivacyReviewRow(row);
  assert.deepEqual(privacyReviewActions(parsed, { finance: true, operations: false }), ["record_finance"]);
  assert.deepEqual(privacyReviewActions(parsed, { finance: false, operations: true }), ["record_operations", "mark_ready"]);
  const blocked = parsePrivacyReviewRow({ ...row, blockers: { ...row.blockers, recall_followup_holds: 1 } });
  assert.deepEqual(privacyReviewActions(blocked, { finance: false, operations: true }), ["record_operations"]);
  const ready = parsePrivacyReviewRow({ ...row, status: "ready_for_erasure" });
  assert.deepEqual(privacyReviewActions(ready, { finance: true, operations: true }), []);
  assert.equal(privacyReviewFailure({ code: "42501", message: "permission denied" }), "forbidden");
  assert.equal(privacyReviewFailure({ code: "P0001", message: "stale_review" }), "stale_review");
});

test("checks reference kinds, pagination boundaries and explicit Finance verification time", () => {
  assert.deepEqual(parsePrivacyReviewReferences({ references: [requestId], has_more: false }, "recall"),
    { references: [requestId], hasMore: false });
  assert.equal(parsePrivacyReviewReferences({ references: ["pay_fixture"], has_more: false }, "order"), null);
  assert.deepEqual(parsePrivacyReviewReferences({ references: ["pay_fixture"], has_more: false }, "provider_payment"),
    { references: ["pay_fixture"], hasMore: false });
  assert.equal(parsePrivacyReviewReferences({ references: ["pay_fixture"], has_more: true }, "provider_payment"), null);
  const references = Array.from({ length: privacyReviewPageSize }, (_, index) => `order_${index}`);
  assert.deepEqual(parsePrivacyReviewReferences({ references, has_more: true }, "provider_order"), { references, hasMore: true });
  assert.equal(parsePrivacyReviewReferences({ references: ["pay_fixture", "pay_fixture"], has_more: false }, "provider_payment"), null);
  assert.equal(financeVerificationInIst("2026-12-15T13:10"), "2026-12-15T13:10:00+05:30");
  assert.equal(financeVerificationInIst("2026-12-15T13:10:47"), "2026-12-15T13:10:47+05:30");
  assert.equal(financeVerificationInIst("2026-02-30T13:10"), null);
  assert.equal(financeVerificationInIst("2026-12-15T13:10Z"), null);
});
