import { isInventoryLotDateReference } from "@zooget/core";

const uuid = /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/;
const activityRevision = /^[0-9a-f]{128}$/;
const timestamp = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?(?:Z|[+-]\d{2}:\d{2})$/;
const blockReasons = [
  "lot_not_eligible", "cycle_count_unverified_allocations", "cycle_count_open_discrepancy",
  "cycle_count_not_adjustable", "cycle_count_reserved_stock"
] as const;
const errors = [
  ...blockReasons, "forbidden", "mfa_required", "invalid_cycle_count", "stale_cycle_count", "request_conflict",
  "cycle_count_self_approval"
] as const;
type BlockReason = (typeof blockReasons)[number];
export type CycleCountFailure = (typeof errors)[number] | "unknown";

type LotIdentity = { lotId: string; productId: string; lotCode: string; nameEn: string; nameTa: string };
export type CycleCountLot = LotIdentity & { slug: string };
type CountBaseline = {
  catalogRevision: string;
  activityRevision: string;
  expectedUnits: number;
  reservedUnits: number;
  unseparatedOrderUnits: number | null;
  expectedShelfUnits: number | null;
};
export type CycleCountSnapshot = LotIdentity & CountBaseline & {
  allocationsVerified: boolean;
  openDiscrepancy: boolean;
  asOf: string;
};
type CountApproval = {
  approvedAt: string;
  approvedBy: string;
  approvalReference: string;
  approvedUnits: number;
  resultingCatalogRevision: string;
};
export type CycleCount = LotIdentity & CountBaseline & {
  countId: string;
  countedUnits: number;
  targetUnits: number | null;
  allocatedShortageUnits: number | null;
  blockReason: BlockReason | null;
  reason: string;
  evidenceReference: string;
  reportedAt: string;
  reportedBy: string;
  approval: CountApproval | null;
};

function isRecord(value: unknown): value is Record<string, unknown> {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

function isText(value: unknown): value is string {
  return typeof value === "string" && value.trim().length > 0;
}

function isUuid(value: unknown): value is string {
  return typeof value === "string" && value.length === 36 && uuid.test(value);
}

function isTime(value: unknown): value is string {
  return typeof value === "string" && timestamp.exec(value)?.[0] === value && Number.isFinite(Date.parse(value));
}

function isUnits(value: unknown): value is number {
  return typeof value === "number" && Number.isSafeInteger(value) && value >= 0;
}

function isStockUnits(value: unknown): value is number {
  return isUnits(value) && value <= 2_147_483_647;
}

function isBlockReason(value: unknown): value is BlockReason {
  return blockReasons.some(reason => reason === value);
}

export function cycleCountFailure(error: unknown): CycleCountFailure {
  const message = isRecord(error) ? error.message : undefined;
  return errors.find(code => code === message) ?? "unknown";
}

function parseIdentity(value: Record<string, unknown>): LotIdentity | null {
  const { lot_id, product_id, lot_code, name_en, name_ta } = value;
  if (!isUuid(lot_id) || !isUuid(product_id) || !isText(lot_code) || !isText(name_en) || !isText(name_ta)) return null;
  return { lotId: lot_id, productId: product_id, lotCode: lot_code, nameEn: name_en, nameTa: name_ta };
}

function parseBaseline(value: Record<string, unknown>, expectedUnits: unknown): CountBaseline | null {
  const { catalog_revision, activity_revision, reserved_units, unseparated_order_units, expected_shelf_units } = value;
  if (!isUuid(catalog_revision) || typeof activity_revision !== "string" ||
      activityRevision.exec(activity_revision)?.[0] !== activity_revision || !isStockUnits(expectedUnits) ||
      !isUnits(reserved_units) || (unseparated_order_units !== null && !isUnits(unseparated_order_units)) ||
      (unseparated_order_units === null ? expected_shelf_units !== null :
        !isUnits(expected_shelf_units) || expected_shelf_units !== expectedUnits + unseparated_order_units)) return null;
  return {
    catalogRevision: catalog_revision, activityRevision: activity_revision, expectedUnits, reservedUnits: reserved_units,
    unseparatedOrderUnits: unseparated_order_units, expectedShelfUnits: expected_shelf_units as number | null
  };
}

function parseList<T>(value: unknown, parse: (row: unknown) => T | null, key: (row: T) => string): T[] | null {
  if (!Array.isArray(value) || value.length > 50) return null;
  const items: T[] = [];
  const ids = new Set<string>();
  for (const row of value) {
    const parsed = parse(row);
    if (!parsed || ids.has(key(parsed))) return null;
    ids.add(key(parsed));
    items.push(parsed);
  }
  return items;
}

export function parseCycleCountLots(value: unknown): CycleCountLot[] | null {
  return parseList(value, row => {
    if (!isRecord(row) || !isText(row.slug)) return null;
    const lot = parseIdentity(row);
    return lot && { ...lot, slug: row.slug };
  }, row => row.lotId);
}

export function parseCycleCountSnapshot(value: unknown, lotId: string): CycleCountSnapshot | null {
  if (!isRecord(value)) return null;
  const identity = parseIdentity(value);
  const baseline = parseBaseline(value, value.available_units);
  const { allocations_verified, open_discrepancy, as_of } = value;
  if (!identity || identity.lotId !== lotId || !baseline || typeof allocations_verified !== "boolean" ||
      (allocations_verified && baseline.unseparatedOrderUnits === null) ||
      typeof open_discrepancy !== "boolean" || !isTime(as_of)) return null;
  return { ...identity, ...baseline, allocationsVerified: allocations_verified, openDiscrepancy: open_discrepancy, asOf: as_of };
}

export function parseCycleCount(value: unknown): CycleCount | null {
  if (!isRecord(value)) return null;
  const identity = parseIdentity(value);
  const baseline = parseBaseline(value, value.expected_units);
  const { count_id, counted_units, target_units, allocated_shortage_units, approval_block_reason, reason,
    evidence_reference, reported_at, reported_by, approved_at, approved_by, approval_reference, approved_units,
    resulting_catalog_revision } = value;
  if (!identity || !baseline || !isUuid(count_id) || !isStockUnits(counted_units) ||
      (approval_block_reason !== null && !isBlockReason(approval_block_reason)) ||
      !isText(reason) || !isInventoryLotDateReference(evidence_reference) || !isTime(reported_at) || !isUuid(reported_by)) return null;
  const unseparated = baseline.unseparatedOrderUnits;
  if (unseparated === null
    ? target_units !== null || allocated_shortage_units !== null
    : target_units !== Math.max(0, counted_units - unseparated) || allocated_shortage_units !== Math.max(0, unseparated - counted_units)) return null;
  if (approval_block_reason === null && (typeof target_units !== "number" || target_units >= baseline.expectedUnits ||
      target_units < baseline.reservedUnits)) return null;

  let approval: CountApproval | null = null;
  if ([approved_at, approved_by, approval_reference, approved_units, resulting_catalog_revision].some(field => field !== null)) {
    if (!isTime(approved_at) || Date.parse(approved_at) < Date.parse(reported_at) ||
        !isUuid(approved_by) || approved_by === reported_by || !isInventoryLotDateReference(approval_reference) ||
        !isStockUnits(approved_units) || approved_units !== target_units || approval_block_reason !== null ||
        !isUuid(resulting_catalog_revision) || resulting_catalog_revision === baseline.catalogRevision) return null;
    approval = { approvedAt: approved_at, approvedBy: approved_by, approvalReference: approval_reference,
      approvedUnits: approved_units, resultingCatalogRevision: resulting_catalog_revision };
  }
  return { ...identity, ...baseline, countId: count_id, countedUnits: counted_units, targetUnits: target_units as number | null,
    allocatedShortageUnits: allocated_shortage_units as number | null, blockReason: approval_block_reason,
    reason, evidenceReference: evidence_reference, reportedAt: reported_at, reportedBy: reported_by, approval };
}

export function parseCycleCountHistory(value: unknown): CycleCount[] | null {
  return parseList(value, parseCycleCount, row => row.countId);
}

export function countSnapshotMatches(count: CycleCount, snapshot: CycleCountSnapshot) {
  return count.lotId === snapshot.lotId && count.productId === snapshot.productId &&
    count.catalogRevision === snapshot.catalogRevision && count.activityRevision === snapshot.activityRevision &&
    count.expectedUnits === snapshot.expectedUnits && count.reservedUnits === snapshot.reservedUnits &&
    count.unseparatedOrderUnits === snapshot.unseparatedOrderUnits && snapshot.allocationsVerified && !snapshot.openDiscrepancy;
}
