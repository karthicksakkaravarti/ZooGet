import assert from "node:assert/strict";
import test from "node:test";
import { cityCenterHubSlug, createStorefrontClient } from "../src/index.ts";

const url = "https://ylmsejecbgavymaqscjt.supabase.co";
const publishableKey = "sb_publishable_fixture";
const store = createStorefrontClient({ url, publishableKey });
const token = "admin-session";
const observedAt = "2026-12-13T03:45:00+00:00";
const oldestAt = "2026-12-13T03:16:00+00:00";
const keys = ["confirmed", "picking", "packed", "out_for_delivery", "stock_discrepancies", "payment_review", "order_support"];
const queues = keys.map((key, count) => ({ key, count, oldest_at: count === 0 ? null : oldestAt }));
const snapshot = { observed_at: observedAt, ordering_open: true, queues };

test("reads the fixed-order hub snapshot with the signed-in staff token", async context => {
  const fetcher = context.mock.method(globalThis, "fetch", async () => Response.json(snapshot));
  assert.deepEqual(await store.getHubOperationsOverview(token), {
    observedAt, orderingOpen: true, queues: queues.map(({ key, count, oldest_at }) => ({ key, count, oldestAt: oldest_at }))
  });
  const [endpoint, init] = fetcher.mock.calls[0].arguments as unknown as [string, RequestInit];
  assert.equal(endpoint, url + "/rest/v1/rpc/hub_operations_overview_v1");
  assert.deepEqual(JSON.parse(String(init.body)), { p_hub_slug: cityCenterHubSlug });
  const headers = new Headers(init.headers);
  assert.equal(headers.get("authorization"), `Bearer ${token}`);
  assert.equal(headers.get("apikey"), publishableKey);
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

test("requires a staging staff session and rejects an access denial", async context => {
  const fetcher = context.mock.method(globalThis, "fetch", async () => Response.json({ code: "42501" }, { status: 403 }));
  const other = createStorefrontClient({ url: "https://other-project.invalid", publishableKey });
  await assert.rejects(store.getHubOperationsOverview(""), /unavailable/);
  await assert.rejects(other.getHubOperationsOverview(token), /unavailable/);
  assert.equal(fetcher.mock.callCount(), 0);
  await assert.rejects(store.getHubOperationsOverview(token), /request failed/);
  assert.equal(fetcher.mock.callCount(), 1);
});
