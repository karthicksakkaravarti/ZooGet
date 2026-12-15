import type { HubFulfillment } from "@zooget/core";

const issueCategories = ["pickup_delay", "address_issue", "customer_unreachable", "vehicle_issue", "safety_concern"] as const;
type Category = typeof issueCategories[number];
type Issue = { issue_id: string; category: Category; reported_at: string };
type Rider = { rider_id: string; name: string; available: boolean; availability_updated_at: string | null };
type Assignment = {
  order_id: string; rider_id: string; status: "packed" | "out_for_delivery"; revision: string;
  updated_at: string; on_hold: boolean; picked_up_at: string | null; issues: Issue[];
};
export type DispatchSnapshot = { riders: Rider[]; assignments: Assignment[] };
export type Resolution = { p_issue_id: string; p_revision: string; p_request_id: string };

function fields(row: unknown, keys: string[]): row is Record<string, unknown> {
  return typeof row === "object" && row !== null && !Array.isArray(row) &&
    Object.keys(row).length === keys.length && keys.every(key => Object.hasOwn(row, key));
}
function uuid(value: unknown): value is string {
  return typeof value === "string" && /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(value);
}
function time(value: unknown): value is string {
  return typeof value === "string" && /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d{1,6})?(?:Z|[+-]\d{2}:\d{2})$/.test(value) &&
    Number.isFinite(Date.parse(value));
}
function sameInstant(first: string, second: string) {
  const fraction = (value: string) => (/\.(\d{1,6})/.exec(value)?.[1] ?? "").padEnd(6, "0");
  return time(first) && time(second) && Date.parse(first) === Date.parse(second) && fraction(first) === fraction(second);
}
export function dispatchAccessLost(error: { code: string; message: string } | null) {
  return error !== null && (["42501", "PGRST301", "PGRST303"].includes(error.code) ||
    (error.code === "P0001" && ["forbidden", "fulfillment_disabled", "mfa_required"].includes(error.message)));
}
function rider(row: unknown): row is Rider {
  return fields(row, ["rider_id", "name", "available", "availability_updated_at"]) && uuid(row.rider_id) &&
    typeof row.name === "string" && row.name.trim().length > 0 && typeof row.available === "boolean" &&
    (time(row.availability_updated_at) || (!row.available && row.availability_updated_at === null));
}
function issue(row: unknown): row is Issue {
  return fields(row, ["issue_id", "category", "reported_at"]) && uuid(row.issue_id) &&
    issueCategories.some(category => category === row.category) && time(row.reported_at);
}
function assignment(row: unknown): row is Assignment {
  return fields(row, ["order_id", "rider_id", "status", "revision", "updated_at", "on_hold", "picked_up_at", "issues"]) &&
    uuid(row.order_id) && uuid(row.rider_id) && (row.status === "packed" || row.status === "out_for_delivery") &&
    typeof row.revision === "string" && /^[0-9a-f]{32}$/.test(row.revision) &&
    time(row.updated_at) && typeof row.on_hold === "boolean" && (row.picked_up_at === null || time(row.picked_up_at)) &&
    Array.isArray(row.issues) && row.issues.every(issue) && new Set(row.issues.map(i => i.category)).size === row.issues.length;
}

// The activity pane and queue are two separate reads. A different assignment or timestamp
// requires a queue refresh. Preserve database microseconds when comparing revisions.
export function parseDispatchSnapshot(value: unknown, queue: HubFulfillment): DispatchSnapshot | null {
  if (!queue.roles.includes("dispatcher") || !fields(value, ["riders", "assignments"]) ||
      !Array.isArray(value.riders) || !value.riders.every(rider) ||
      !Array.isArray(value.assignments) || !value.assignments.every(assignment)) return null;
  const { riders, assignments } = value;
  const roster = new Map(riders.map(row => [row.rider_id, row]));
  const issueIds = assignments.flatMap(row => row.issues.map(i => i.issue_id));
  if (roster.size !== riders.length || new Set(issueIds).size !== issueIds.length ||
      new Set(assignments.map(row => row.order_id)).size !== assignments.length ||
      roster.size !== queue.riders.length || !queue.riders.every(r => roster.get(r.id)?.name === r.name)) return null;
  const active = new Map(queue.orders.filter(o => o.riderId && roster.has(o.riderId) && o.isTestOrder && !o.isPaidPilotOrder &&
    (o.status === "packed" || o.status === "out_for_delivery")).map(o => [o.id, o]));
  if (assignments.length !== active.size || !assignments.every(row => {
    const o = active.get(row.order_id);
    return roster.has(row.rider_id) && o?.riderId === row.rider_id && o.status === row.status &&
      sameInstant(o.updatedAt, row.updated_at);
  })) return null;
  return { riders, assignments };
}

export function canResolve(snapshot: DispatchSnapshot, request: Resolution) {
  return uuid(request.p_request_id) && snapshot.assignments.some(a =>
    a.revision === request.p_revision && a.issues.some(i => i.issue_id === request.p_issue_id));
}

export function resolutionAccepted(value: unknown) {
  return fields(value, ["ok"]) && value.ok === true;
}
