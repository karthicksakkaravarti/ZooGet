const timeZone = "Asia/Kolkata";
const millisecondsPerDay = 86_400_000;
const dateFormat = new Intl.DateTimeFormat("en-CA", {
  timeZone, calendar: "iso8601", numberingSystem: "latn", year: "numeric", month: "2-digit", day: "2-digit"
});
const datePattern = /^\d{4}-\d{2}-\d{2}$/;
const timestampPattern = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?(?:Z|[+-]\d{2}:\d{2})$/;
const revisionPattern = /^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/;
const orderReferencePattern = /^[A-F0-9]{8}$/;
const openOrderStatuses = ["confirmed", "picking", "packed", "out_for_delivery"] as const;
const deliveryCountKeys = ["accepted", "onTime", "late", "cancelled", "openOverdue", "openWithinWindow", "unverified"] as const;

export type PilotOperationsDateRange = { startDate: string; endDate: string };

function dateValue(value: unknown): number {
  if (typeof value !== "string" || !datePattern.test(value) || value.startsWith("0000-")) return NaN;
  const time = Date.parse(value);
  return Number.isFinite(time) && new Date(time).toISOString().slice(0, 10) === value ? time : NaN;
}

export function pilotOperationsDateToday(now = new Date()): string {
  const parts = dateFormat.formatToParts(now);
  const year = parts.find(part => part.type === "year")?.value.padStart(4, "0");
  const month = parts.find(part => part.type === "month")?.value;
  const day = parts.find(part => part.type === "day")?.value;
  return `${year}-${month}-${day}`;
}

export function defaultPilotOperationsDateRange(now = new Date()): PilotOperationsDateRange {
  const endDate = pilotOperationsDateToday(now);
  const start = dateValue(endDate) - 13 * millisecondsPerDay;
  return { startDate: new Date(start).toISOString().slice(0, 10), endDate };
}

export function isPilotOperationsDateRangeValid(
  { startDate, endDate }: PilotOperationsDateRange, today = pilotOperationsDateToday()
): boolean {
  const first = dateValue(startDate);
  const last = dateValue(endDate);
  return last >= first && last - first < 31 * millisecondsPerDay && last <= dateValue(today);
}

function malformed(): never {
  throw new TypeError("Invalid paid-pilot operations scorecard");
}

function record(value: unknown): Record<string, unknown> {
  if (typeof value !== "object" || value === null || Array.isArray(value)) return malformed();
  return value as Record<string, unknown>;
}

function count(value: unknown): number {
  return typeof value === "number" && Number.isSafeInteger(value) && value >= 0 ? value : malformed();
}

function flag(value: unknown): boolean {
  return typeof value === "boolean" ? value : malformed();
}

function timestamp(value: unknown): string {
  if (typeof value !== "string" || !timestampPattern.test(value) ||
    !Number.isFinite(dateValue(value.slice(0, 10))) || !Number.isFinite(Date.parse(value))) return malformed();
  return value;
}

function revision(value: unknown): string {
  return typeof value === "string" && revisionPattern.test(value) ? value : malformed();
}

function optionalRevision(value: unknown): string | null {
  return value === null ? null : revision(value);
}

function decodeDelivery(value: unknown) {
  const row = record(value);
  const delivery = {
    accepted: count(row.accepted), onTime: count(row.on_time), late: count(row.late),
    cancelled: count(row.cancelled), openOverdue: count(row.open_overdue),
    openWithinWindow: count(row.open_within_window), unverified: count(row.unverified),
    onTimeBasisPoints: row.on_time_basis_points === null ? null : count(row.on_time_basis_points)
  };
  const classified = delivery.onTime + delivery.late + delivery.cancelled + delivery.openOverdue +
    delivery.openWithinWindow + delivery.unverified;
  if (delivery.accepted !== classified) malformed();
  const rate = delivery.accepted ? Number(10_000n * BigInt(delivery.onTime) / BigInt(delivery.accepted)) : null;
  if (delivery.onTimeBasisPoints !== rate) malformed();
  return delivery;
}

function decodeApproval(value: unknown) {
  const row = record(value);
  const approval = {
    hubEnabled: flag(row.hub_enabled), checkoutEnabled: flag(row.checkout_enabled),
    intakeEnabled: flag(row.intake_enabled), zoneEnabled: flag(row.zone_enabled),
    approvedZoneRevision: optionalRevision(row.approved_zone_revision),
    currentZoneRevision: optionalRevision(row.current_zone_revision),
    scheduleEnforced: flag(row.schedule_enforced),
    approvedWindowRevision: optionalRevision(row.approved_window_revision),
    currentWindowRevision: optionalRevision(row.current_window_revision),
    ready: flag(row.ready)
  };
  const ready = approval.hubEnabled && approval.checkoutEnabled && approval.intakeEnabled &&
    approval.zoneEnabled && approval.scheduleEnforced && approval.approvedZoneRevision !== null &&
    approval.approvedZoneRevision === approval.currentZoneRevision && approval.approvedWindowRevision !== null &&
    approval.approvedWindowRevision === approval.currentWindowRevision;
  if (approval.ready !== ready) malformed();
  return approval;
}

function decodeCapacity(value: unknown, observedAt: string) {
  if (value === null) return null;
  const row = record(value);
  const capacity = {
    windowId: revision(row.window_id), startsAt: timestamp(row.starts_at), endsAt: timestamp(row.ends_at),
    orderLimit: count(row.order_limit), accepted: count(row.accepted), held: count(row.held),
    remaining: count(row.remaining)
  };
  const observed = Date.parse(observedAt);
  // Rounding both PostgreSQL timestamps to milliseconds can make a just-before-end observation equal the end.
  if (capacity.orderLimit < 1 || Date.parse(capacity.startsAt) > observed || Date.parse(capacity.endsAt) < observed ||
      capacity.remaining !== Math.max(0, capacity.orderLimit - capacity.accepted - capacity.held)) malformed();
  return capacity;
}

function decodeEvidence(value: unknown, delivery: ReturnType<typeof decodeDelivery>, orderActivityDays: number) {
  const row = record(value);
  const evidence = {
    orderActivityDays: count(row.order_activity_days),
    orderedUnits: count(row.ordered_units),
    pickedUnitsWithLotEvidence: count(row.picked_units_with_lot_evidence)
  };
  if (evidence.orderActivityDays !== orderActivityDays || evidence.orderedUnits < delivery.accepted ||
    evidence.pickedUnitsWithLotEvidence > evidence.orderedUnits) malformed();
  return evidence;
}

function decodeFinance(value: unknown) {
  const row = record(value);
  if (row.bank_match_verified !== false) malformed();
  const finance = {
    confirmedCaptures: count(row.confirmed_captures), confirmedCapturePaise: count(row.confirmed_capture_paise),
    refundRequiredCaptures: count(row.refund_required_captures),
    refundRequiredCapturePaise: count(row.refund_required_capture_paise),
    additionalCaptures: count(row.additional_captures), processedRefunds: count(row.processed_refunds),
    processedRefundPaise: count(row.processed_refund_paise), bankMatchVerified: false as const
  };
  if ((finance.confirmedCaptures === 0) !== (finance.confirmedCapturePaise === 0) ||
    (finance.refundRequiredCaptures === 0) !== (finance.refundRequiredCapturePaise === 0) ||
    finance.additionalCaptures > finance.confirmedCaptures + finance.refundRequiredCaptures ||
    (finance.processedRefunds === 0) !== (finance.processedRefundPaise === 0)) malformed();
  return finance;
}

function decodeExceptions(value: unknown) {
  const row = record(value);
  return {
    unmatchedCaptures: count(row.unmatched_captures), conflictingCaptures: count(row.conflicting_captures),
    lateCaptureRefunds: count(row.late_capture_refunds), stockHolds: count(row.stock_holds),
    recallHolds: count(row.recall_holds), unverifiedHandoffs: count(row.unverified_handoffs),
    missingPaymentEvidence: count(row.missing_payment_evidence), openOverdue: count(row.open_overdue)
  };
}

function decodeOverdueOrders(value: unknown, observedAt: string, count: number) {
  if (!Array.isArray(value) || value.length !== Math.min(10, count)) return malformed();
  const observed = Date.parse(observedAt);
  let previous = -Infinity;
  return value.map(entry => {
    const row = record(entry);
    const orderReference = row.order_reference;
    const deadlineAt = timestamp(row.deadline_at);
    const deadline = Date.parse(deadlineAt);
    const status = openOrderStatuses.find(status => row.status === status);
    if (typeof orderReference !== "string" || !orderReferencePattern.test(orderReference) || !status ||
      deadline < previous || deadline > observed) return malformed();
    previous = deadline;
    return { orderReference, status, deadlineAt };
  });
}

export function decodePilotOperationsScorecard(value: unknown, expected: PilotOperationsDateRange) {
  const row = record(value);
  const observedAt = timestamp(row.observed_at);
  if (row.time_zone !== timeZone || row.deadline_minutes !== 20 || row.start_date !== expected.startDate ||
    row.end_date !== expected.endDate || !isPilotOperationsDateRangeValid(expected, pilotOperationsDateToday(new Date(observedAt)))) {
    malformed();
  }

  const first = dateValue(expected.startDate);
  const requestedDayCount = 1 + (dateValue(expected.endDate) - first) / millisecondsPerDay;
  if (!Array.isArray(row.days) || row.days.length !== requestedDayCount) malformed();
  const delivery = decodeDelivery(row.delivery);
  const days = row.days.map((value, index) => {
    const day = record(value);
    const serviceDate = new Date(first + index * millisecondsPerDay).toISOString().slice(0, 10);
    if (day.service_date !== serviceDate) malformed();
    return { serviceDate, ...decodeDelivery(day) };
  });
  if (deliveryCountKeys.some(key => days.reduce((total, day) => total + day[key], 0) !== delivery[key])) malformed();
  const exceptions = decodeExceptions(row.exceptions);

  return {
    observedAt, timeZone, startDate: expected.startDate, endDate: expected.endDate, deadlineMinutes: row.deadline_minutes,
    approval: decodeApproval(row.approval), capacity: decodeCapacity(row.capacity, observedAt), delivery, days,
    evidence: decodeEvidence(row.evidence, delivery, days.filter(day => day.accepted > 0).length),
    finance: decodeFinance(row.finance), exceptions,
    overdueOrders: decodeOverdueOrders(row.overdue_orders, observedAt, exceptions.openOverdue)
  };
}

export type PilotOperationsScorecard = ReturnType<typeof decodePilotOperationsScorecard>;
