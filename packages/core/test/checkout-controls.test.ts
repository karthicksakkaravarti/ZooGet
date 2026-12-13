import assert from "node:assert/strict";
import test from "node:test";
import { cityCenterHubSlug, createStorefrontClient } from "../src/index.ts";

const url = "https://ylmsejecbgavymaqscjt.supabase.co";
const publishableKey = "sb_publishable_fixture";
const store = createStorefrontClient({ url, publishableKey });
const token = "admin-session";
const revision = "10000000-0000-4000-8000-000000000001";
const anotherRevision = "10000000-0000-4000-8000-000000000002";
const requestId = "20000000-0000-4000-8000-000000000001";
const eventId = "30000000-0000-4000-8000-000000000001";
const reason = "Stage safety drill";
const changedAt = "2026-12-13T04:00:00Z";
const snapshot = { checkout_enabled: true, revision, can_reopen: true, history: [] };
const paused = { ...snapshot, checkout_enabled: false, revision: anotherRevision,
  history: [{ event_id: eventId, checkout_enabled: false, reason, changed_at: changedAt }] };

test("scoped admin reads and retries send the exact revision and request", async context => {
  const replies = [snapshot, paused, paused];
  const fetcher = context.mock.method(globalThis, "fetch", async () => Response.json(replies.shift()));
  assert.deepEqual(await store.getHubCheckoutControl(token), { checkoutEnabled: true, revision, canReopen: true, history: [] });
  const request = { checkoutEnabled: false, expectedRevision: revision, requestId, reason: " " + reason };
  const result = await store.setHubCheckoutControl(request, token);
  assert.equal(result.checkoutEnabled, false);
  assert.deepEqual(result.history[0], { eventId, checkoutEnabled: false, reason, changedAt });
  assert.deepEqual(await store.setHubCheckoutControl(request, token), result);
  const calls = fetcher.mock.calls.map(call => call.arguments as unknown as [string, RequestInit]);
  assert.equal(calls[0][0], url + "/rest/v1/rpc/hub_checkout_control_v1");
  assert.equal(calls[1][0], url + "/rest/v1/rpc/hub_set_checkout_control_v1");
  assert.deepEqual(JSON.parse(String(calls[1][1].body)), {
    p_hub_slug: cityCenterHubSlug, p_checkout_enabled: false, p_expected_revision: revision, p_request_id: requestId, p_reason: reason
  });
  assert.equal(calls[1][1].body, calls[2][1].body);
  assert.ok(calls.every(([, init]) => new Headers(init.headers).get("authorization") === `Bearer ${token}`));
});

test("checkout availability is public boolean-only and checkout control rejects outside staging", async context => {
  const replies = [false, { checkout_enabled: false, reason }];
  const fetcher = context.mock.method(globalThis, "fetch", async () => Response.json(replies.shift()));
  const other = createStorefrontClient({ url: "https://other-project.invalid", publishableKey });
  await assert.rejects(other.getHubCheckoutControl(token), { code: "wrong_environment" });
  await assert.rejects(store.getHubCheckoutControl(""), { code: "forbidden" });
  assert.equal(fetcher.mock.callCount(), 0);
  assert.equal(await store.getCheckoutAvailability(), false);
  const [calledUrl, init] = fetcher.mock.calls[0].arguments as unknown as [string, RequestInit];
  assert.equal(calledUrl, url + "/rest/v1/rpc/storefront_checkout_status_v1");
  assert.deepEqual(JSON.parse(String(init.body)), { p_hub_slug: cityCenterHubSlug });
  assert.equal(new Headers(init.headers).get("authorization"), null);
  await assert.rejects(store.getCheckoutAvailability(), { code: "unknown" });
});

test("stale checkout revision requires a fresh snapshot", async context => {
  context.mock.method(globalThis, "fetch", async () => Response.json({ code: "P0001", message: "stale_checkout_control" }, { status: 400 }));
  await assert.rejects(store.setHubCheckoutControl({ checkoutEnabled: false, expectedRevision: revision, requestId, reason }, token),
    { code: "stale_checkout_control" });
});
