import assert from "node:assert/strict";
import test from "node:test";
import { cityCenterHubSlug, createStorefrontClient } from "../src/index.ts";

const url = "https://ylmsejecbgavymaqscjt.supabase.co";
const publishableKey = "sb_publishable_fixture";
const store = createStorefrontClient({ url, publishableKey });
const token = "admin-session";
const observedAt = "2026-12-13T03:45:00+00:00";
const oldestAt = "2026-12-13T03:16:00+00:00";
const lastRunAt = "2026-12-13T03:44:00+00:00";
const keys = ["confirmed", "picking", "packed", "out_for_delivery", "stock_discrepancies", "payment_review", "order_support"];
const queues = keys.map((key, count) => ({ key, count, oldest_at: count === 0 ? null : oldestAt }));
const snapshot = { observed_at: observedAt, ordering_open: true, queues };
const captureWorker = {
  pending_count: 3, due_count: 2, needs_review_count: 1, oldest_pending_at: oldestAt,
  scheduler_state: "active", last_successful_run_at: lastRunAt
};
const snapshotWithWorker = { ...snapshot, capture_worker: captureWorker };
const parsedSnapshot = {
  observedAt, orderingOpen: true, queues: queues.map(({ key, count, oldest_at }) => ({ key, count, oldestAt: oldest_at }))
};
const overviewV1 = url + "/rest/v1/rpc/hub_operations_overview_v1";
const overviewV2 = url + "/rest/v1/rpc/hub_operations_overview_v2";

test("reads the fixed-order hub snapshot and capture worker with the signed-in staff token", async context => {
  const fetcher = context.mock.method(globalThis, "fetch", async () => Response.json(snapshotWithWorker));
  assert.deepEqual(await store.getHubOperationsOverview(token), {
    ...parsedSnapshot, captureWorker: {
      pendingCount: 3, dueCount: 2, needsReviewCount: 1, oldestPendingAt: oldestAt,
      schedulerState: "active", lastSuccessfulRunAt: lastRunAt
    }
  });
  const [endpoint, init] = fetcher.mock.calls[0].arguments as unknown as [string, RequestInit];
  assert.equal(endpoint, overviewV2);
  assert.deepEqual(JSON.parse(String(init.body)), { p_hub_slug: cityCenterHubSlug });
  const headers = new Headers(init.headers);
  assert.equal(headers.get("authorization"), `Bearer ${token}`);
  assert.equal(headers.get("apikey"), publishableKey);
});

test("uses v1 after a confirmed missing v2 function and leaves worker details unknown", async context => {
  const replies = [Response.json({ code: "PGRST202" }, { status: 404 }), Response.json(snapshot)];
  const fetcher = context.mock.method(globalThis, "fetch", async () => replies.shift());
  assert.deepEqual(await store.getHubOperationsOverview(token), parsedSnapshot);
  const calls = fetcher.mock.calls.map(call => call.arguments as unknown as [string, RequestInit]);
  assert.deepEqual(calls.map(([endpoint]) => endpoint), [overviewV2, overviewV1]);
  assert.equal(calls[0][1].body, calls[1][1].body);
  assert.equal(new Headers(calls[1][1].headers).get("authorization"), `Bearer ${token}`);
});

test("rejects malformed snapshots without publishing partial counts", async context => {
  const invalid = [
    { ...snapshot, observed_at: "invalid" },
    { ...snapshot, ordering_open: null },
    { ...snapshot, queues: queues.slice(1) },
    { ...snapshot, queues: [...queues].reverse() },
    { ...snapshot, queues: [{ ...queues[0], count: -1 }, ...queues.slice(1)] },
    { ...snapshot, queues: [{ ...queues[0], oldest_at: oldestAt }, ...queues.slice(1)] },
    { ...snapshot, queues: [queues[0], { ...queues[1], oldest_at: null }, ...queues.slice(2)] }
  ];
  const fetcher = context.mock.method(globalThis, "fetch", async () => Response.json(invalid.shift()));
  const expectedRejections = invalid.length;
  for (let i = 0; i < expectedRejections; i++) {
    await assert.rejects(store.getHubOperationsOverview(token), /Invalid operations overview/);
  }
  assert.equal(fetcher.mock.callCount(), expectedRejections);
});

test("validates capture worker counts, scheduler state, timestamps and empty values", async context => {
  const invalid = [
    undefined, null,
    { ...captureWorker, pending_count: -1 },
    { ...captureWorker, due_count: 4 },
    { ...captureWorker, needs_review_count: 0.5 },
    { ...captureWorker, pending_count: 0, due_count: 0 },
    { ...captureWorker, oldest_pending_at: null },
    { ...captureWorker, oldest_pending_at: "invalid" },
    { ...captureWorker, scheduler_state: "healthy" },
    { ...captureWorker, scheduler_state: "unavailable" },
    { ...captureWorker, scheduler_state: "not_registered" },
    { ...captureWorker, last_successful_run_at: "invalid" },
    { ...captureWorker, last_successful_run_at: "2026-12-13T03:46:00+00:00" }
  ];
  const fetcher = context.mock.method(globalThis, "fetch", async () => Response.json({
    ...snapshot, capture_worker: invalid.shift()
  }));
  const expectedRejections = invalid.length;
  for (let i = 0; i < expectedRejections; i++) {
    await assert.rejects(store.getHubOperationsOverview(token), /Invalid capture worker overview/);
  }
  assert.equal(fetcher.mock.callCount(), expectedRejections);
  assert.ok(fetcher.mock.calls.every(call => (call.arguments as unknown as [string])[0] === overviewV2));
});

test("accepts pending work without a successful run or a registered scheduler", async context => {
  const schedulerStates = ["active", "paused", "not_registered", "unavailable"] as const;
  const remainingStates = [...schedulerStates];
  context.mock.method(globalThis, "fetch", async () => Response.json({
    ...snapshot, capture_worker: { ...captureWorker, scheduler_state: remainingStates.shift(), last_successful_run_at: null }
  }));
  for (const state of schedulerStates) {
    const overview = await store.getHubOperationsOverview(token);
    assert.equal(overview.captureWorker?.schedulerState, state);
    assert.equal(overview.captureWorker?.pendingCount, 3);
    assert.equal(overview.captureWorker?.lastSuccessfulRunAt, null);
  }
});

test("requires a staging staff session and rejects errors other than a confirmed v2 absence", async context => {
  const responses = [
    Response.json({ code: "42501" }, { status: 403 }),
    Response.json({ code: "PGRST202" }, { status: 403 }),
    Response.json({ code: "other" }, { status: 404 }),
    Response.json({ code: "PGRST202" }, { status: 503 })
  ];
  const fetcher = context.mock.method(globalThis, "fetch", async () => responses.shift());
  const other = createStorefrontClient({ url: "https://other-project.invalid", publishableKey });
  await assert.rejects(store.getHubOperationsOverview(""), /unavailable/);
  await assert.rejects(other.getHubOperationsOverview(token), /unavailable/);
  assert.equal(fetcher.mock.callCount(), 0);
  const expectedRejections = responses.length;
  for (let i = 0; i < expectedRejections; i++) {
    await assert.rejects(store.getHubOperationsOverview(token), /request failed/);
  }
  assert.equal(fetcher.mock.callCount(), expectedRejections);
  assert.ok(fetcher.mock.calls.every(call => (call.arguments as unknown as [string])[0] === overviewV2));
});
