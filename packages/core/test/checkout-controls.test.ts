import assert from "node:assert/strict";
import test from "node:test";
import { cityCenterHubSlug, createStorefrontClient } from "../src/index.ts";

const url = "https://ylmsejecbgavymaqscjt.supabase.co";
const pilotUrl = "https://abcdefghijklmnopqrst.supabase.co";
const publishableKey = "sb_publishable_fixture";
const store = createStorefrontClient({ url, publishableKey });
const pilot = createStorefrontClient({ url: pilotUrl, publishableKey, pilotCheckoutControlProjectUrl: pilotUrl });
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

test("the approved pilot sends only manual checkout control requests with exact retry fields", async context => {
  const replies = [{ ...snapshot, can_reopen: false }, paused];
  let failedWrite = false;
  const fetcher = context.mock.method(globalThis, "fetch", async (endpoint: string) => {
    if (endpoint.endsWith("/hub_set_checkout_control_v1") && !failedWrite) {
      failedWrite = true;
      throw new TypeError("Fixture interrupted response");
    }
    return Response.json(replies.shift());
  });
  assert.deepEqual(await pilot.getHubCheckoutControl(token),
    { checkoutEnabled: true, revision, canReopen: false, history: [] });
  const request = { checkoutEnabled: false, expectedRevision: revision, requestId, reason: " " + reason };
  await assert.rejects(pilot.setHubCheckoutControl(request, token), { code: "unknown" });
  const result = await pilot.setHubCheckoutControl(request, token);
  assert.equal(result.checkoutEnabled, false);
  assert.deepEqual(result.history[0], { eventId, checkoutEnabled: false, reason, changedAt });

  const calls = fetcher.mock.calls.map(call => call.arguments as unknown as [string, RequestInit]);
  assert.deepEqual(calls.map(([endpoint]) => endpoint), [
    pilotUrl + "/rest/v1/rpc/hub_checkout_control_v1",
    pilotUrl + "/rest/v1/rpc/hub_set_checkout_control_v1",
    pilotUrl + "/rest/v1/rpc/hub_set_checkout_control_v1"
  ]);
  assert.deepEqual(JSON.parse(String(calls[0][1].body)), { p_hub_slug: cityCenterHubSlug });
  assert.deepEqual(JSON.parse(String(calls[1][1].body)), {
    p_hub_slug: cityCenterHubSlug, p_checkout_enabled: false, p_expected_revision: revision, p_request_id: requestId, p_reason: reason
  });
  assert.equal(calls[1][1].body, calls[2][1].body);
  for (const [, init] of calls) {
    const headers = new Headers(init.headers);
    assert.equal(headers.get("authorization"), `Bearer ${token}`);
    assert.equal(headers.get("apikey"), publishableKey);
    assert.equal(init.redirect, "error");
  }
});

test("manual pilot controls reject unapproved projects, missing auth and invalid changes without networking", async context => {
  const fetcher = context.mock.method(globalThis, "fetch", async () => assert.fail("Unexpected network request"));
  const request = { checkoutEnabled: true, expectedRevision: revision, requestId, reason };
  for (const client of [
    createStorefrontClient({ url: pilotUrl, publishableKey }),
    createStorefrontClient({ url: pilotUrl, publishableKey, pilotCheckoutControlProjectUrl: url }),
    createStorefrontClient({ url: pilotUrl + "/", publishableKey, pilotCheckoutControlProjectUrl: pilotUrl }),
    createStorefrontClient({ url: "https://other-project.invalid", publishableKey,
      pilotCheckoutControlProjectUrl: "https://other-project.invalid" }),
    createStorefrontClient({ url: pilotUrl, publishableKey: "sb_secret_fixture", pilotCheckoutControlProjectUrl: pilotUrl })
  ]) {
    await assert.rejects(client.getHubCheckoutControl(token), { code: "wrong_environment" });
    await assert.rejects(client.setHubCheckoutControl(request, token), { code: "wrong_environment" });
  }
  await assert.rejects(pilot.getHubCheckoutControl(" "), { code: "forbidden" });
  await assert.rejects(pilot.setHubCheckoutControl(request, ""), { code: "forbidden" });
  for (const invalid of [
    { ...request, checkoutEnabled: "true" } as unknown as typeof request,
    { ...request, expectedRevision: revision + "\n" },
    { ...request, requestId: "bad-id" },
    { ...request, reason: "x" },
    { ...request, reason: "x".repeat(161) },
    { ...request, reason: "Invalid\nreason" }
  ]) await assert.rejects(pilot.setHubCheckoutControl(invalid, token), { code: "invalid_request" });

  await assert.rejects(pilot.getHubCheckoutWindows(token), { code: "forbidden" });
  await assert.rejects(pilot.updateHubCheckoutWindows({ action: "enable", expectedRevision: revision, requestId, reason }, token),
    { code: "forbidden" });
  await assert.rejects(pilot.getCheckoutAvailability(), { code: "wrong_environment" });
  await assert.rejects(pilot.getCheckoutWindowAvailability(), { code: "forbidden" });
  assert.equal(fetcher.mock.callCount(), 0);
});

test("pilot checkout controls preserve authorization and reopen refusals from the server", async context => {
  const replies = [
    Response.json({ code: "42501", message: "mfa_required" }, { status: 403 }),
    Response.json({ message: "JWT expired" }, { status: 401 }),
    Response.json({ code: "P0001", message: "service_area_unavailable" }, { status: 400 }),
    Response.json({ code: "P0001", message: "stale_checkout_control" }, { status: 400 }),
    Response.json({ code: "P0001", message: "request_conflict" }, { status: 400 }),
    Response.json({ ...snapshot, can_reopen: "yes" })
  ];
  const fetcher = context.mock.method(globalThis, "fetch", async () => replies.shift());
  await assert.rejects(pilot.getHubCheckoutControl(token), { code: "forbidden" });
  const request = { checkoutEnabled: true, expectedRevision: revision, requestId, reason };
  for (const code of ["forbidden", "service_area_unavailable", "stale_checkout_control", "request_conflict", "unknown"]) {
    await assert.rejects(pilot.setHubCheckoutControl(request, token), { code });
  }
  assert.equal(fetcher.mock.callCount(), 6);
});

const startsAt = "2026-12-13T05:00:00Z";
const endsAt = "2026-12-13T06:00:00Z";
const windowId = "40000000-0000-4000-8000-000000000001";
const windowRow = {
  window_id: windowId, starts_at: startsAt, ends_at: endsAt, order_limit: 6,
  accepted_count: 0, held_count: 0, can_cancel: true
};
const capacity = {
  observed_at: changedAt, revision, enforcement_enabled: false,
  availability: { status: "open", opens_at: null }, windows: [windowRow], history: []
};

test("loads the admin window snapshot and sends exact action fields on a retry", async context => {
  const fetcher = context.mock.method(globalThis, "fetch", async () => Response.json(capacity));
  const first = await store.getHubCheckoutWindows(token);
  assert.deepEqual(first, {
    observedAt: changedAt, revision, enforcementEnabled: false, availability: { status: "open", opensAt: null },
    windows: [{ windowId, startsAt, endsAt, orderLimit: 6, acceptedCount: 0, heldCount: 0, canCancel: true }], history: []
  });
  const base = { expectedRevision: revision, requestId, reason: " " + reason };
  const schedule = { ...base, action: "schedule" as const, startsAt, endsAt, orderLimit: 6 };
  await store.updateHubCheckoutWindows(schedule, token);
  await store.updateHubCheckoutWindows(schedule, token);
  await store.updateHubCheckoutWindows({ ...base, action: "enable" }, token);
  await store.updateHubCheckoutWindows({ ...base, action: "disable" }, token);
  await store.updateHubCheckoutWindows({ ...base, action: "cancel", windowId }, token);
  const calls = fetcher.mock.calls.map(call => call.arguments as unknown as [string, RequestInit]);
  assert.equal(calls[0][0], url + "/rest/v1/rpc/hub_checkout_windows_v1");
  assert.ok(calls.slice(1).every(([endpoint]) => endpoint === url + "/rest/v1/rpc/hub_update_checkout_windows_v1"));
  assert.ok(calls.every(([, init]) => new Headers(init.headers).get("authorization") === `Bearer ${token}`));
  assert.equal(calls[1][1].body, calls[2][1].body);
  const fields = {
    p_hub_slug: cityCenterHubSlug, p_expected_revision: revision, p_request_id: requestId, p_reason: reason,
    p_starts_at: null, p_ends_at: null, p_order_limit: null, p_window_id: null
  };
  assert.deepEqual(calls.slice(2).map(([, init]) => JSON.parse(String(init.body))), [
    { ...fields, p_action: "schedule", p_starts_at: startsAt, p_ends_at: endsAt, p_order_limit: 6 },
    { ...fields, p_action: "enable" }, { ...fields, p_action: "disable" }, { ...fields, p_action: "cancel", p_window_id: windowId }
  ]);
});

test("window policy reads and writes fail closed on missing staff authorization, stale revisions and invalid data", async context => {
  const replies = [
    Response.json({ code: "42501" }, { status: 403 }),
    Response.json({ code: "P0001", message: "stale_capacity_policy" }, { status: 400 }),
    Response.json({ ...capacity, windows: [{ ...windowRow, can_cancel: "yes" }] })
  ];
  const fetcher = context.mock.method(globalThis, "fetch", async () => replies.shift());
  await assert.rejects(store.getHubCheckoutWindows(""), { code: "forbidden" });
  assert.equal(fetcher.mock.callCount(), 0);
  await assert.rejects(store.getHubCheckoutWindows(token), { code: "forbidden" });
  await assert.rejects(store.updateHubCheckoutWindows({ action: "enable", expectedRevision: revision, requestId, reason }, token),
    { code: "stale_capacity_policy" });
  await assert.rejects(store.getHubCheckoutWindows(token), { code: "unknown" });
});

test("customer availability shows scheduled time and at capacity without an auth token", async context => {
  const replies = [{ status: "scheduled", opens_at: startsAt }, { status: "at_capacity", opens_at: null }];
  const fetcher = context.mock.method(globalThis, "fetch", async () => Response.json(replies.shift()));
  assert.deepEqual(await store.getCheckoutWindowAvailability(), { status: "scheduled", opensAt: startsAt });
  assert.deepEqual(await store.getCheckoutWindowAvailability(), { status: "at_capacity", opensAt: null });
  for (const call of fetcher.mock.calls) {
    const [endpoint, init] = call.arguments as unknown as [string, RequestInit];
    assert.equal(endpoint, url + "/rest/v1/rpc/storefront_checkout_window_status_v1");
    assert.deepEqual(JSON.parse(String(init.body)), { p_hub_slug: cityCenterHubSlug });
    assert.equal(new Headers(init.headers).get("authorization"), null);
  }
});

test("customer availability uses the legacy boolean only after a confirmed missing window endpoint", async context => {
  const replies = [
    Response.json({ code: "PGRST202" }, { status: 404 }), Response.json(false),
    Response.json({ code: "PGRST202" }, { status: 403 }),
    Response.json({ status: "scheduled", opens_at: null })
  ];
  const fetcher = context.mock.method(globalThis, "fetch", async () => replies.shift());
  assert.deepEqual(await store.getCheckoutWindowAvailability(), { status: "paused", opensAt: null });
  await assert.rejects(store.getCheckoutWindowAvailability(), { code: "unknown" });
  await assert.rejects(store.getCheckoutWindowAvailability(), { code: "unknown" });
  assert.deepEqual(fetcher.mock.calls.map(call => String((call.arguments as unknown as [string])[0]).split("/").at(-1)), [
    "storefront_checkout_window_status_v1", "storefront_checkout_status_v1",
    "storefront_checkout_window_status_v1", "storefront_checkout_window_status_v1"
  ]);
});
