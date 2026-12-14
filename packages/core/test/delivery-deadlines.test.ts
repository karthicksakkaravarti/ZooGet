import assert from "node:assert/strict";
import test from "node:test";
import { cityCenterHubSlug, createStorefrontClient, formatIstServiceDate } from "../src/index.ts";

const url = "https://ylmsejecbgavymaqscjt.supabase.co";
const publishableKey = "sb_publishable_fixture";
const storefront = createStorefrontClient({ url, publishableKey });
const token = "staff-session";
const observedAt = "2026-12-12T19:00:00Z";
const serviceDate = "2026-12-13";
const deadlineAt = "2026-12-11T15:20:00+00:00";
const razorpay = {
  mode: "razorpay_test", accepted: 5, on_time: 2, late: 0, cancelled: 1,
  open_overdue: 0, open_within_window: 1, unverified: 1
};
const sandbox = {
  mode: "sandbox", accepted: 0, on_time: 0, late: 0, cancelled: 0,
  open_overdue: 0, open_within_window: 0, unverified: 0
};
const overdueOrder = { order_reference: "A1B2C3D4", mode: "sandbox", status: "out_for_delivery", deadline_at: deadlineAt };
const backlog = { count: 1, oldest_deadline_at: deadlineAt, orders: [overdueOrder] };
const snapshot = {
  observed_at: observedAt, service_date: serviceDate, deadline_minutes: 20,
  unmeasured_accepted: 2, samples: [razorpay, sandbox], overdue: backlog
};
const endpoint = url + "/rest/v1/rpc/hub_delivery_deadlines_v1";

test("reads the two staging deadline samples with their cross-date backlog and IST default", async context => {
  const fetcher = context.mock.method(globalThis, "fetch", async () => Response.json(snapshot));
  assert.equal(formatIstServiceDate(new Date(observedAt)), serviceDate);
  assert.deepEqual(await storefront.getHubDeliveryDeadlines(null, token), {
    observedAt, serviceDate, deadlineMinutes: 20, unmeasuredAccepted: 2,
    samples: [
      { mode: "razorpay_test", accepted: 5, onTime: 2, late: 0, cancelled: 1, openOverdue: 0, openWithinWindow: 1, unverified: 1 },
      { mode: "sandbox", accepted: 0, onTime: 0, late: 0, cancelled: 0, openOverdue: 0, openWithinWindow: 0, unverified: 0 }
    ],
    overdue: { count: 1, oldestDeadlineAt: deadlineAt, orders: [
      { orderReference: "A1B2C3D4", mode: "sandbox", status: "out_for_delivery", deadlineAt }
    ] }
  });
  const [actualEndpoint, init] = fetcher.mock.calls[0].arguments as unknown as [string, RequestInit];
  assert.equal(actualEndpoint, endpoint);
  assert.deepEqual(JSON.parse(String(init.body)), { p_hub_slug: cityCenterHubSlug, p_service_date: null });
  const headers = new Headers(init.headers);
  assert.equal(headers.get("authorization"), `Bearer ${token}`);
  assert.equal(headers.get("apikey"), publishableKey);
});

test("passes the selected service date and accepts an empty backlog", async context => {
  const selected = "2026-12-12";
  const fetcher = context.mock.method(globalThis, "fetch", async () => Response.json({
    ...snapshot, service_date: selected, overdue: { count: 0, oldest_deadline_at: null, orders: [] }
  }));
  const result = await storefront.getHubDeliveryDeadlines(selected, token);
  assert.equal(result.serviceDate, selected);
  assert.deepEqual(result.overdue, { count: 0, oldestDeadlineAt: null, orders: [] });
  const [, init] = fetcher.mock.calls[0].arguments as unknown as [string, RequestInit];
  assert.deepEqual(JSON.parse(String(init.body)), { p_hub_slug: cityCenterHubSlug, p_service_date: selected });
});

test("requires a staging session and rejects invalid service dates before calling the independent endpoint", async context => {
  const fetcher = context.mock.method(globalThis, "fetch", async () => Response.json({ code: "PGRST202" }, { status: 404 }));
  const other = createStorefrontClient({ url: "https://other-project.invalid", publishableKey });
  await assert.rejects(other.getHubDeliveryDeadlines(null, token), /unavailable/);
  await assert.rejects(storefront.getHubDeliveryDeadlines(null, ""), /unavailable/);
  for (const invalid of ["", "2026-2-10", "2026-02-30", "0000-01-01", "2026-12-12T00:00:00Z"]) {
    await assert.rejects(storefront.getHubDeliveryDeadlines(invalid, token), /Invalid service date/);
  }
  assert.equal(fetcher.mock.callCount(), 0);
  await assert.rejects(storefront.getHubDeliveryDeadlines(null, token), /request failed/);
  assert.equal(fetcher.mock.callCount(), 1);
});

test("rejects mismatched service dates and malformed sample totals without publishing partial results", async context => {
  const fixtures = [
    { ...snapshot, service_date: "2026-12-12" },
    { ...snapshot, deadline_minutes: 19 },
    { ...snapshot, unmeasured_accepted: -1 },
    { ...snapshot, samples: [sandbox, razorpay] },
    { ...snapshot, samples: [razorpay] },
    { ...snapshot, samples: [{ ...razorpay, accepted: 4 }, sandbox] },
    { ...snapshot, samples: [{ ...razorpay, on_time: -1 }, sandbox] },
    { ...snapshot, samples: [{ ...razorpay, unverified: 0.5 }, sandbox] },
    { ...snapshot, samples: [razorpay, { ...sandbox, unexpected: 0 }] }
  ];
  const replies = fixtures.values();
  context.mock.method(globalThis, "fetch", async () => Response.json(replies.next().value));
  for (const fixture of fixtures) await assert.rejects(storefront.getHubDeliveryDeadlines(null, token), /Invalid/, JSON.stringify(fixture));
});

test("rejects malformed or unexpected overdue order fields and invalid deadline observations", async context => {
  const fixtures = [
    { ...backlog, count: 2 },
    { ...backlog, oldest_deadline_at: null },
    { ...backlog, oldest_deadline_at: "2026-12-11T15:10:00Z" },
    { ...backlog, orders: [{ ...overdueOrder, order_reference: "A1B2C3D4-31df" }] },
    { ...backlog, orders: [{ ...overdueOrder, status: "delivered" }] },
    { ...backlog, orders: [{ ...overdueOrder, mode: "other" }] },
    { ...backlog, orders: [{ ...overdueOrder, deadline_at: "2026-12-14T15:20:00Z" }] },
    { ...backlog, orders: [{ ...overdueOrder, customer_name: "fixture" }] }
  ];
  const replies = fixtures.values();
  context.mock.method(globalThis, "fetch", async () => Response.json({ ...snapshot, overdue: replies.next().value }));
  for (const fixture of fixtures) await assert.rejects(storefront.getHubDeliveryDeadlines(null, token), /Invalid/, JSON.stringify(fixture));
});
