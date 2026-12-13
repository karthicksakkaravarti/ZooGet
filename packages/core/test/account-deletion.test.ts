import assert from "node:assert/strict";
import test from "node:test";
import { createStorefrontClient } from "../src/index.ts";

const url = "https://ylmsejecbgavymaqscjt.supabase.co";
const publishableKey = "sb_publishable_fixture";
const store = createStorefrontClient({ url, publishableKey });
const receipt = {
  requestId: "015f1a5f-e2fc-43de-854b-c5fecb974842",
  receiptSecret: "c3".repeat(32)
};

test("reuses the same deletion receipt after an interrupted response and checks it without customer authorization", async context => {
  let calls = 0;
  const fetcher = context.mock.method(globalThis, "fetch", async () => {
    calls++;
    if (calls === 1) throw new TypeError("fixture connection lost");
    return Response.json({ status: "deleted" });
  });
  await assert.rejects(store.deleteStagingAccount(receipt, "fresh-session"), { code: "unknown" });
  await store.deleteStagingAccount(receipt, "fresh-session");
  assert.equal(await store.getStagingAccountDeletionStatus(receipt), "deleted");

  const requests = fetcher.mock.calls.map(call => call.arguments as unknown as [string, RequestInit]);
  assert.deepEqual(requests.map(([endpoint, init]) => {
    const headers = new Headers(init.headers);
    assert.equal(endpoint, url + "/functions/v1/staging-account-deletion");
    assert.equal(init.method, "POST");
    assert.equal(headers.get("apikey"), publishableKey);
    const { action, request_id, receipt_secret } = JSON.parse(String(init.body));
    assert.equal(request_id, receipt.requestId);
    assert.equal(receipt_secret, receipt.receiptSecret);
    return [action, headers.get("authorization")];
  }), [["delete", "Bearer fresh-session"], ["delete", "Bearer fresh-session"], ["status", null]]);
});

test("distinguishes a missing deletion receipt from an outage and accepts only confirmed deletion", async context => {
  const replies = [
    Response.json({ error: "receipt_unavailable" }, { status: 404 }),
    Response.json({ error: "unavailable" }, { status: 503 }),
    Response.json({ status: "unknown" }),
    Response.json({ error: "recent_sign_in_required" }, { status: 403 }),
    Response.json({ error: "request_conflict" }, { status: 409 })
  ];
  context.mock.method(globalThis, "fetch", async () => replies.shift());
  assert.equal(await store.getStagingAccountDeletionStatus(receipt), "receipt_unavailable");
  await assert.rejects(store.getStagingAccountDeletionStatus(receipt), { code: "unavailable" });
  await assert.rejects(store.deleteStagingAccount(receipt, "fresh-session"), { code: "unknown" });
  await assert.rejects(store.deleteStagingAccount(receipt, "old-session"), { code: "recent_sign_in_required" });
  await assert.rejects(store.deleteStagingAccount(receipt, "fresh-session"), { code: "request_conflict" });
});

test("validates the staging project, receipt and deletion session before sending", async context => {
  const fetcher = context.mock.method(globalThis, "fetch");
  const other = createStorefrontClient({ url: "https://other-project.invalid", publishableKey });
  await assert.rejects(other.getStagingAccountDeletionStatus(receipt), { code: "unavailable" });
  await assert.rejects(store.getStagingAccountDeletionStatus({ ...receipt, receiptSecret: "invalid" }), { code: "invalid_request" });
  await assert.rejects(store.deleteStagingAccount(receipt, ""), { code: "unauthorized" });
  assert.equal(fetcher.mock.callCount(), 0);
});
