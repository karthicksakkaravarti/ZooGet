import assert from 'node:assert/strict';
import test from 'node:test';

import { getCaptureWorkerAlerts } from '../apps/web/src/components/capture-worker-alerts.ts';

const observedAt = '2026-12-14T09:30:00.000Z';
const snapshot = {
  pendingCount: 2,
  dueCount: 1,
  needsReviewCount: 0,
  oldestPendingAt: '2026-12-14T09:22:00.000Z',
  schedulerState: 'active',
  lastSuccessfulRunAt: '2026-12-14T09:29:45.000Z',
};

test('a recent successful run is healthy even when the oldest pending capture is older', () => {
  assert.deepEqual(getCaptureWorkerAlerts(snapshot, observedAt), []);
  assert.deepEqual(getCaptureWorkerAlerts({ ...snapshot, lastSuccessfulRunAt: observedAt }, observedAt), []);
});

test('scheduler and run warnings require at least one due capture', () => {
  const deferredRetries = { ...snapshot, dueCount: 0, lastSuccessfulRunAt: null };
  for (const schedulerState of ['active', 'paused', 'not_registered', 'unavailable']) {
    assert.deepEqual(getCaptureWorkerAlerts({ ...deferredRetries, schedulerState }, observedAt), []);
  }
});

test('a due capture reports the scheduler state when scheduling is inactive or unknown', () => {
  for (const [schedulerState, expected] of [
    ['paused', 'scheduler_paused'],
    ['not_registered', 'scheduler_not_registered'],
    ['unavailable', 'scheduler_unavailable'],
  ]) {
    const worker = { ...snapshot, schedulerState, lastSuccessfulRunAt: null };
    assert.deepEqual(getCaptureWorkerAlerts(worker, observedAt), [expected]);
  }
});

test('missing, invalid, or future successes are not recent runs', () => {
  for (const lastSuccessfulRunAt of [null, 'invalid', '2026-12-14T09:30:00.001Z']) {
    assert.deepEqual(getCaptureWorkerAlerts({ ...snapshot, lastSuccessfulRunAt }, observedAt), ['no_recent_run']);
  }
  assert.deepEqual(getCaptureWorkerAlerts(snapshot, 'invalid'), ['scheduler_unavailable']);
});

test('a success at least 60 seconds before the snapshot is stale and recovery clears the warning', () => {
  const boundary = { ...snapshot, lastSuccessfulRunAt: '2026-12-14T09:29:00.000Z' };
  assert.deepEqual(getCaptureWorkerAlerts(boundary, '2026-12-14T09:29:59.999Z'), []);
  assert.deepEqual(getCaptureWorkerAlerts(boundary, observedAt), ['stale_run']);
  assert.deepEqual(getCaptureWorkerAlerts(snapshot, observedAt), []);
});

test('captures needing review are reported independently of due work and scheduler health', () => {
  const needsReview = { ...snapshot, needsReviewCount: 1 };
  assert.deepEqual(getCaptureWorkerAlerts({ ...needsReview, dueCount: 0 }, observedAt), ['needs_review']);
  assert.deepEqual(getCaptureWorkerAlerts(needsReview, observedAt), ['needs_review']);
  assert.deepEqual(getCaptureWorkerAlerts({ ...needsReview, schedulerState: 'paused' }, observedAt), [
    'needs_review',
    'scheduler_paused',
  ]);
});
