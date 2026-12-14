import type { CaptureWorkerOverview } from "@zooget/core";

export type CaptureWorkerAlert = "needs_review" | "scheduler_paused" | "scheduler_not_registered" |
  "scheduler_unavailable" | "no_recent_run" | "stale_run";

// Allow four intervals of the staging capture worker's 15-second schedule.
const staleRunAfterMs = 60_000;

export function getCaptureWorkerAlerts(worker: CaptureWorkerOverview, observedAt: string): CaptureWorkerAlert[] {
  const alerts: CaptureWorkerAlert[] = [];
  if (worker.needsReviewCount > 0) alerts.push("needs_review");
  if (worker.dueCount === 0) return alerts;

  if (worker.schedulerState !== "active") {
    alerts.push(`scheduler_${worker.schedulerState}`);
    return alerts;
  }

  const observedTime = Date.parse(observedAt);
  const lastRunTime = worker.lastSuccessfulRunAt === null ? NaN : Date.parse(worker.lastSuccessfulRunAt);
  if (!Number.isFinite(observedTime)) {
    alerts.push("scheduler_unavailable");
  } else if (!Number.isFinite(lastRunTime) || lastRunTime > observedTime) {
    alerts.push("no_recent_run");
  } else if (observedTime - lastRunTime >= staleRunAfterMs) {
    alerts.push("stale_run");
  }
  return alerts;
}
