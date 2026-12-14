import type { PilotDeletionStatus } from "./pilot-account-deletion-model";

export const privacyBlockers = [
  "open_holds", "unbound_payments", "bound_payments_without_capture", "ambiguous_captures", "unresolved_refunds",
  "open_fulfillment", "open_support", "staff_conflicts", "dispute_holds", "settlement_holds", "recall_followup_holds", "finance_review_required",
  "operations_review_required", "disposition_approval_missing"
] as const;

const uuid = /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/;
const revision = /^[0-9a-f]{64}$/;
const timestamp = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?(?:Z|[+-]\d{2}:\d{2})$/;
const faults = ["forbidden", "mfa_required", "invalid_request", "request_conflict", "stale_review",
  "review_blocked", "deletion_unavailable", "request_not_found"] as const;
export const privacyReviewPageSize = 25;
export const privacyReferencePatterns = {
  order: uuid,
  support_case: uuid,
  recall: uuid,
  provider_order: /^order_[A-Za-z0-9]{1,64}$/,
  provider_payment: /^pay_[A-Za-z0-9]{1,64}$/,
  provider_receipt: /^ZG-[0-9a-f]{32}$/
};

export type PrivacyReviewFailure = (typeof faults)[number] | "unknown";
export type PrivacyReviewAccess = { finance: boolean; operations: boolean };
export type PrivacyReviewBlocker = (typeof privacyBlockers)[number];
export type PrivacyReviewAction = "start_review" | "record_finance" | "record_operations" | "mark_ready";
export type DisputeStatus = "clear" | "open" | "unknown";
export type PrivacyReferenceKind = keyof typeof privacyReferencePatterns;
export type PrivacyReviewRow = {
  requestId: string;
  status: PilotDeletionStatus;
  snapshotRevision: string;
  requestedAt: string;
  updatedAt: string;
  financeReviewedAt: string | null;
  operationsReviewedAt: string | null;
  blockers: { name: PrivacyReviewBlocker; count: number }[];
};

function object(value: unknown): Record<string, unknown> | null {
  return value && typeof value === "object" && !Array.isArray(value) ? value as Record<string, unknown> : null;
}

function exactTime(value: unknown): value is string {
  return typeof value === "string" && timestamp.exec(value)?.[0] === value && Number.isFinite(Date.parse(value));
}

export function parsePrivacyReviewAccess(value: unknown): PrivacyReviewAccess | null {
  const row = Array.isArray(value) && value.length === 1 ? object(value[0]) : null;
  if (!row || Object.keys(row).length !== 2 || typeof row.finance !== "boolean" || typeof row.operations !== "boolean") return null;
  return { finance: row.finance, operations: row.operations };
}

export function parsePrivacyReviewRow(value: unknown): PrivacyReviewRow | null {
  const row = object(value);
  if (!row || Object.keys(row).length !== 8) return null;
  const { request_id, status, snapshot_revision, requested_at, updated_at, finance_reviewed_at, operations_reviewed_at } = row;
  const counts = object(row.blockers);
  if (typeof request_id !== "string" || uuid.exec(request_id)?.[0] !== request_id ||
      (status !== "requested" && status !== "under_review" && status !== "ready_for_erasure") ||
      typeof snapshot_revision !== "string" || revision.exec(snapshot_revision)?.[0] !== snapshot_revision ||
      !exactTime(requested_at) || !exactTime(updated_at) || Date.parse(updated_at) < Date.parse(requested_at) ||
      (finance_reviewed_at !== null && !exactTime(finance_reviewed_at)) ||
      (operations_reviewed_at !== null && !exactTime(operations_reviewed_at)) || !counts ||
      Object.keys(counts).length !== privacyBlockers.length) return null;
  const blockers: PrivacyReviewRow["blockers"] = [];
  for (const name of privacyBlockers) {
    const count = counts[name];
    if (typeof count !== "number" || !Number.isSafeInteger(count) || count < 0) return null;
    if (count > 0) blockers.push({ name, count });
  }
  return { requestId: request_id, status, snapshotRevision: snapshot_revision, requestedAt: requested_at, updatedAt: updated_at,
    financeReviewedAt: finance_reviewed_at, operationsReviewedAt: operations_reviewed_at, blockers };
}

export function parsePrivacyReviewList(value: unknown): PrivacyReviewRow[] | null {
  if (!Array.isArray(value) || value.length > privacyReviewPageSize) return null;
  const result: PrivacyReviewRow[] = [];
  const ids = new Set<string>();
  for (const item of value) {
    const row = parsePrivacyReviewRow(item);
    if (!row || ids.has(row.requestId)) return null;
    ids.add(row.requestId);
    result.push(row);
  }
  return result;
}

export function privacyReviewFailure(error: unknown): PrivacyReviewFailure {
  const value = object(error);
  return faults.find(code => code === value?.message) ??
    (value?.code === "42501" || value?.code === "PGRST301" || value?.code === "PGRST302" ? "forbidden" : "unknown");
}

export function parsePrivacyReviewReferences(value: unknown, kind: PrivacyReferenceKind) {
  const row = object(value);
  if (!row || Object.keys(row).length !== 2 || !Array.isArray(row.references) || row.references.length > privacyReviewPageSize ||
      typeof row.has_more !== "boolean" || (row.has_more && row.references.length !== privacyReviewPageSize)) return null;
  const pattern = privacyReferencePatterns[kind];
  if (!row.references.every((entry): entry is string => typeof entry === "string" && pattern.exec(entry)?.[0] === entry) ||
      new Set(row.references).size !== row.references.length) return null;
  return { references: row.references, hasMore: row.has_more };
}

export function financeVerificationInIst(value: string) {
  const match = /^(\d{4}-\d{2}-\d{2})T([01]\d|2[0-3]):([0-5]\d)(?::([0-5]\d))?$/.exec(value);
  if (!match || match[0] !== value) return null;
  const midnight = new Date(`${match[1]}T00:00:00Z`);
  if (!Number.isFinite(midnight.getTime()) || midnight.toISOString().slice(0, 10) !== match[1]) return null;
  return `${match[1]}T${match[2]}:${match[3]}:${match[4] ?? "00"}+05:30`;
}

export function privacyReviewActions(row: PrivacyReviewRow, access: PrivacyReviewAccess): PrivacyReviewAction[] {
  if (row.status === "requested") return access.finance || access.operations ? ["start_review"] : [];
  if (row.status !== "under_review") return [];
  const actions: PrivacyReviewAction[] = [];
  if (access.finance) actions.push("record_finance");
  if (access.operations) {
    actions.push("record_operations");
    if (row.financeReviewedAt && row.operationsReviewedAt && !row.blockers.length) actions.push("mark_ready");
  }
  return actions;
}
