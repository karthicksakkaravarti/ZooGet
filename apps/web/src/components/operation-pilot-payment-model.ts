const caseStates = ["unmatched", "needs_review", "refund_required", "resolved"] as const;
const evidenceStates = ["unmatched", "needs_review", "refund_required", "acknowledged", "confirmed", "conflict"] as const;
const refundStates = ["not_started", "pending", "processed", "failed", "needs_review"] as const;
const sources = ["webhook", "capture", "both"] as const;
const uuid = /^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/;
const currency = /^[A-Z]{3}$/;
export const pilotCasePageSize = 25;

type CaseState = typeof caseStates[number];
type EvidenceState = typeof evidenceStates[number];
type RefundState = typeof refundStates[number];

export type PilotCase = {
  id: string;
  status: CaseState;
  source: typeof sources[number];
  amountPaise: number;
  currency: string;
  receivedAt: string;
  resolvedAt: string | null;
  lastRetryAt: string | null;
  conflictCount: number;
  canRetry: boolean;
  canRefund: boolean;
};

type PaymentEvidence = {
  state: EvidenceState;
  amountPaise: number;
  currency: string;
  receivedAt: string;
};

export type PilotCaseDetail = {
  summary: PilotCase;
  receipt: PaymentEvidence | null;
  capture: PaymentEvidence | null;
  conflicts: PaymentEvidence[];
  hasMoreConflicts: boolean;
  replays: { attemptedAt: string; outcome: CaseState }[];
};

export type PilotRefund = {
  caseId: string;
  attemptId: string | null;
  amountPaise: number;
  status: RefundState;
  reason: string | null;
  updatedAt: string | null;
};

export function normalizePilotRefundReason(value: string) {
  if (/[\u0000-\u001f\u007f-\u009f\u2028\u2029]/u.test(value)) return null;
  const reason = value.trim().replace(/ +/g, " ");
  const length = Array.from(reason).length;
  return length >= 3 && length <= 240 ? reason : null;
}

function malformed(): never {
  throw new Error("Invalid pilot payment response");
}

function record(value: unknown): Record<string, unknown> {
  if (!value || typeof value !== "object" || Array.isArray(value)) malformed();
  return value as Record<string, unknown>;
}

function match(value: unknown, pattern: RegExp) {
  return typeof value === "string" && pattern.test(value) ? value : malformed();
}

function choice<T extends string>(value: unknown, choices: readonly T[]) {
  return choices.find(item => item === value) ?? malformed();
}

function integer(value: unknown, min = 0) {
  return typeof value === "number" && Number.isSafeInteger(value) && value >= min ? value : malformed();
}

function time(value: unknown) {
  return typeof value === "string" && Number.isFinite(Date.parse(value)) ? value : malformed();
}

function optionalTime(value: unknown) {
  return value === null ? null : time(value);
}

function boolean(value: unknown) {
  return typeof value === "boolean" ? value : malformed();
}

function parseCase(value: unknown): PilotCase {
  const row = record(value);
  return {
    id: match(row.case_id, uuid),
    status: choice(row.status, caseStates),
    source: choice(row.source, sources),
    amountPaise: integer(row.amount_paise, 1),
    currency: match(row.currency, currency),
    receivedAt: time(row.received_at),
    resolvedAt: optionalTime(row.resolved_at),
    lastRetryAt: optionalTime(row.last_retry_at),
    conflictCount: integer(row.conflict_count),
    canRetry: boolean(row.can_retry),
    canRefund: boolean(row.can_refund)
  };
}

export function parsePilotCases(value: unknown) {
  const data = record(value);
  if (!Array.isArray(data.cases) || data.cases.length > pilotCasePageSize) malformed();
  return { cases: data.cases.map(parseCase), hasMore: boolean(data.has_more) };
}

function parseEvidence(value: unknown): PaymentEvidence {
  const evidence = record(value);
  return {
    state: choice(evidence.state, evidenceStates),
    amountPaise: integer(evidence.amount_paise, 1),
    currency: match(evidence.currency, currency),
    receivedAt: time(evidence.received_at)
  };
}

export function parsePilotCaseDetail(value: unknown, caseId: string): PilotCaseDetail {
  const data = record(value);
  const summary = parseCase(data.case);
  if (summary.id !== caseId || !Array.isArray(data.conflicts) || data.conflicts.length > 20 ||
      !Array.isArray(data.replays) || data.replays.length > 10) malformed();
  return {
    summary,
    receipt: data.receipt === null ? null : parseEvidence(data.receipt),
    capture: data.capture === null ? null : parseEvidence(data.capture),
    conflicts: data.conflicts.map(parseEvidence),
    hasMoreConflicts: boolean(data.has_more_conflicts),
    replays: data.replays.map((replay: unknown) => {
      const row = record(replay);
      if (row.reason !== "binding_checked") malformed();
      return { attemptedAt: time(row.attempted_at), outcome: choice(row.outcome, caseStates) };
    })
  };
}

export function parsePilotReplay(value: unknown, caseId: string) {
  const data = record(value);
  if (data.case_id !== caseId) malformed();
  return { outcome: choice(data.status, caseStates), attemptedAt: time(data.attempted_at) };
}

export function parsePilotRefund(value: unknown, expected: Pick<PilotCase, "id" | "amountPaise" | "currency">): PilotRefund {
  const data = record(value);
  const status = choice(data.status, refundStates);
  if (data.caseId !== expected.id || data.currency !== "INR" || expected.currency !== "INR" ||
      integer(data.amountPaise, 100) !== expected.amountPaise) malformed();
  const noAttempt = data.attemptId === null;
  if (noAttempt !== (status === "not_started") ||
      (noAttempt ? data.reason !== null || data.updatedAt !== null :
        typeof data.reason !== "string" || normalizePilotRefundReason(data.reason) !== data.reason ||
        typeof data.updatedAt !== "string")) malformed();
  return {
    caseId: expected.id,
    amountPaise: expected.amountPaise,
    status,
    attemptId: noAttempt ? null : match(data.attemptId, uuid),
    reason: data.reason as string | null,
    updatedAt: optionalTime(data.updatedAt)
  };
}
