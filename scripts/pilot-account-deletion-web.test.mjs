import assert from "node:assert/strict";
import test from "node:test";
import {
  createPilotDeletionReceipt, getPilotDeletionConfig, normalizePilotDeletionPhone, readPilotDeletionReceipt,
  requestPilotAccountDeletion, savePilotDeletionReceipt
} from "../apps/web/src/components/pilot-account-deletion-model.ts";

const databaseUrl = "https://abcdef0123456789abcd.supabase.co";
const settings = {
  databaseUrl, pilotUrl: databaseUrl, publishableKey: "sb_publishable_fixture",
  webOrigin: "https://shop.zooget.example.com", enabled: "true"
};
const config = getPilotDeletionConfig(settings);
const receipt = { requestId: "11000000-0000-4000-8000-000000000001", receiptSecret: "a".repeat(64) };
const requestedAt = "2026-12-14T13:50:20.123456+00:00";

test("paid Web request opt-in requires explicit canonical project and storefront origins", () => {
  assert.deepEqual(config, { databaseUrl, publishableKey: settings.publishableKey, webOrigin: settings.webOrigin });
  const staging = "https://ylmsejecbgavymaqscjt.supabase.co";
  for (const change of [
    { enabled: "1" }, { pilotUrl: undefined }, { databaseUrl: staging, pilotUrl: staging },
    { databaseUrl: `${databaseUrl}/`, pilotUrl: `${databaseUrl}/` }, { webOrigin: "https://zoo-get.vercel.app" },
    { webOrigin: "https://shop.zooget.example.com/" }, { webOrigin: "https://shop.zooget.example.com:443" },
    { webOrigin: "https://shop.zooget.example.com/account/delete" }, { webOrigin: "http://shop.zooget.example.com" },
    { webOrigin: "https://shop.zooget.test" }, { publishableKey: "sb_secret_fixture" }
  ]) assert.equal(getPilotDeletionConfig({ ...settings, ...change }), null);
});

test("sends SMS proof on deliberate request and only receipt keys on signed-out status", async () => {
  const proofs = [];
  const phone = normalizePilotDeletionPhone(" +91 62345-67891 ");
  assert.equal(phone, "+916234567891");
  assert.equal(normalizePilotDeletionPhone("+1 234 567 8901"), null);
  const fetcher = async (url, init) => {
    assert.equal(url, databaseUrl + "/functions/v1/pilot-account-deletion");
    assert.equal(init.method, "POST");
    assert.equal(init.headers.apikey, settings.publishableKey);
    assert.equal(new Headers(init.headers).has("authorization"), false);
    assert.equal(init.credentials, "omit");
    assert.equal(init.redirect, "error");
    proofs.push(JSON.parse(init.body));
    return Response.json({ status: "requested", requested_at: requestedAt });
  };
  assert.deepEqual(await requestPilotAccountDeletion(config, receipt, { phone, code: "123456" }, fetcher), { status: "requested", requestedAt });
  assert.deepEqual(await requestPilotAccountDeletion(config, receipt, undefined, fetcher), { status: "requested", requestedAt });
  assert.deepEqual(proofs, [
    { action: "request", request_id: receipt.requestId, receipt_secret: receipt.receiptSecret, phone, code: "123456" },
    { action: "status", request_id: receipt.requestId, receipt_secret: receipt.receiptSecret }
  ]);
});

test("only accepts the exact request acknowledgment and an explicit 404 as a missing receipt", async () => {
  for (const status of ["under_review", "ready_for_erasure"]) {
    assert.deepEqual(await requestPilotAccountDeletion(config, receipt, undefined,
      async () => Response.json({ status, requested_at: requestedAt })), { status, requestedAt });
  }
  for (const body of [
    { status: "deleted", requested_at: requestedAt }, { status: "requested", requested_at: "yesterday" },
    { status: "requested", requested_at: requestedAt, access_token: "unexpected" }
  ]) await assert.rejects(requestPilotAccountDeletion(config, receipt, undefined,
    async () => Response.json(body)), { code: "unknown" });
  await assert.rejects(requestPilotAccountDeletion(config, receipt, undefined,
    async () => Response.json({ error: "receipt_unavailable" }, { status: 404 })), { code: "receipt_unavailable" });
  await assert.rejects(requestPilotAccountDeletion(config, receipt, undefined,
    async () => Response.json({ error: "receipt_unavailable" }, { status: 503 })), { code: "unknown" });
  await assert.rejects(requestPilotAccountDeletion(config, receipt, { phone: "+916234567891", code: "123456\n" },
    () => assert.fail("invalid proof must stay local")), { code: "invalid_request" });
});

test("persists only an opaque request ID and receipt and tolerates storage being blocked", context => {
  const values = new Map();
  const current = globalThis.sessionStorage;
  context.after(() => { globalThis.sessionStorage = current; });
  globalThis.sessionStorage = { getItem: key => values.get(key), setItem: (key, value) => values.set(key, value) };
  const generated = createPilotDeletionReceipt();
  assert.match(generated.requestId, /^[0-9a-f-]{36}$/);
  assert.match(generated.receiptSecret, /^[0-9a-f]{64}$/);
  savePilotDeletionReceipt(generated);
  assert.deepEqual([...values.values()].map(JSON.parse), [generated]);
  assert.deepEqual(readPilotDeletionReceipt(), generated);
  globalThis.sessionStorage = { getItem: () => { throw new Error("storage disabled"); }, setItem: () => { throw new Error("storage disabled"); } };
  assert.equal(readPilotDeletionReceipt(), null);
  assert.doesNotThrow(() => savePilotDeletionReceipt(generated));
});
