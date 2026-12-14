import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { createHash, createHmac } from "node:crypto";
import { once } from "node:events";
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { createServer } from "node:http";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";

import { verifyPrivateStorageRecovery } from "./recovery/verify-storage.mjs";

const ownerId = "42000000-0000-4000-8000-000000000001";
const otherId = "42000000-0000-4000-8000-000000000002";
const publishableKey = "sb_publishable_synthetic_storage_probe";
const object = { bucket: "private-restore", path: "inventory #1/அரிசி.csv", contentType: "text/csv" };
const backupBody = Buffer.from("stock,count\ntrial,123\n");
const cliFile = fileURLToPath(new URL("./recovery/verify-storage.mjs", import.meta.url));

function tokenFor(origin, subject, overrides) {
  const header = Buffer.from(JSON.stringify({ alg: "HS256", typ: "JWT" })).toString("base64url");
  const payload = Buffer.from(JSON.stringify({
    iss: `${origin}/auth/v1`, aud: "authenticated", role: "authenticated", sub: subject,
    exp: Math.floor(Date.now() / 1000) + 300, ...overrides
  })).toString("base64url");
  const signature = createHmac("sha256", "fixture-only-recovery-token-key").update(`${header}.${payload}`).digest("base64url");
  return `${header}.${payload}.${signature}`;
}

function json(reply, status, value) {
  reply.writeHead(status, { "content-type": "application/json" });
  reply.end(JSON.stringify(value));
}

function file(reply, content, mediaType = "text/csv; charset=utf-8") {
  reply.writeHead(200, { "content-type": mediaType });
  reply.end(content);
}

async function backupFixture(t, overrides = {}) {
  const folder = await mkdtemp(join(tmpdir(), "zooget-storage-rehearsal-"));
  t.after(() => rm(folder, { recursive: true, force: true }));
  const archivePath = join(folder, "private-object.backup");
  await writeFile(archivePath, backupBody, { mode: 0o600 });
  const archived = await readFile(archivePath);
  const restored = new Map([
    [`${object.bucket}/${object.path}`, {
      content: Buffer.from(overrides.restoredBody ?? archived), type: overrides.mediaType
    }]
  ]);
  // These backup bytes are deliberately separate from the restored fixture object.
  assert.notEqual(restored.values().next().value.content, archived);

  const scenarios = { anonymousAuth: 401, otherStorage: "not_found", ...overrides };
  const requests = [];
  const server = createServer((req, reply) => {
    const actor = req.headers.authorization;
    const authenticatedOwner = actor === `Bearer ${options.ownerToken}`;
    const authenticatedOther = actor === `Bearer ${options.otherToken}`;
    requests.push({
      method: req.method, pathname: req.url, publishable: req.headers.apikey === publishableKey,
      actor: authenticatedOwner ? "owner" : authenticatedOther ? "other" : "anonymous"
    });
    if (req.method !== "GET") return json(reply, 405, { code: "MethodNotAllowed" });
    if (req.url === "/auth/v1/user") {
      if (!authenticatedOwner && (!authenticatedOther || scenarios.otherAuth === "invalid")) {
        return json(reply, 401, { code: "InvalidJWT" });
      }
      const id = authenticatedOwner || scenarios.otherAuth === "wrong_identity" ? ownerId : otherId;
      return json(reply, 200, { id, role: "authenticated", email: "private-fixture@example.invalid" });
    }
    const match = req.url.match(/^\/storage\/v1\/object\/(authenticated|public)\/(.+)$/);
    if (!match) return json(reply, 404, { code: "FixtureRouteMissing" });
    const path = decodeURIComponent(match[2]);
    const recovered = restored.get(path);
    if (!recovered) return json(reply, 404, { code: "NoSuchKey", message: "Object not found" });
    if (scenarios.redirectOwner && authenticatedOwner) {
      reply.writeHead(302, { location: `${origin}/redirect-receiver` });
      return reply.end();
    }
    if (match[1] === "public") {
      if (scenarios.removeBetweenReads) restored.delete(path);
      if (scenarios.publicStorage === "public" ||
        (scenarios.publicStorage === "publishable_only" && req.headers.apikey === publishableKey)) {
        return file(reply, recovered.content);
      }
      if (scenarios.publicStorage === "gateway" && !req.headers.apikey) {
        return json(reply, 401, { message: "No API key found in request" });
      }
      return json(reply, 400, { statusCode: "404", error: "Bucket not found", message: "Bucket not found" });
    }
    if (authenticatedOwner) return file(reply, recovered.content, recovered.type);
    if (authenticatedOther) {
      if (scenarios.otherStorage === "permitted") return file(reply, recovered.content);
      if (scenarios.otherStorage === "service_error") return json(reply, 503, { code: "SlowDown" });
      if (scenarios.otherStorage === "invalid_jwt") return json(reply, 401, { code: "InvalidJWT" });
      if (scenarios.otherStorage === "new_denied") return json(reply, 403, { code: "AccessDenied" });
      if (scenarios.otherStorage === "generic") return json(reply, 400, { code: "InvalidRequest" });
      if (scenarios.otherStorage === "html") {
        reply.writeHead(404, { "content-type": "text/html" });
        return reply.end("<p>Fixture route is unavailable</p>");
      }
      return json(reply, 400, { statusCode: "404", error: "not_found", message: "Object not found" });
    }
    if (scenarios.anonymousAuth === 200) return file(reply, recovered.content);
    return json(reply, 401, { message: "No authorization header was found" });
  });
  server.listen(0, "127.0.0.1");
  await once(server, "listening");
  t.after(() => new Promise(resolve => server.close(resolve)));
  const origin = `http://127.0.0.1:${server.address().port}`;
  const options = { approvedOrigin: origin, publishableKey, ownerToken: tokenFor(origin, ownerId),
    otherToken: tokenFor(origin, otherId) };
  const entry = { ...object, bytes: archived.length, sha256: createHash("sha256").update(archived).digest("hex") };
  const manifest = { sourceOrigin: "http://127.0.0.1:39999", recoveryOrigin: origin, objects: [entry] };
  return { origin, manifest, options, requests, folder };
}

test("compares independently backed-up bytes and proves four denials against the restored object", async t => {
  const { manifest, options, requests } = await backupFixture(t);
  assert.deepEqual(await verifyPrivateStorageRecovery(manifest, options), {
    scope: "loopback_fixture", objectsVerified: 1, bytesVerified: backupBody.length, contentTypesVerified: 1,
    crossUserDenied: 1, anonymousAuthenticatedRouteDenied: 1,
    anonymousPublicRouteDenied: 1, publishableKeyPublicRouteDenied: 1
  });
  assert.deepEqual(requests.map(({ method, actor, publishable }) => [method, actor, publishable]), [
    ["GET", "owner", true], ["GET", "other", true], ["GET", "owner", true], ["GET", "other", true],
    ["GET", "anonymous", true], ["GET", "anonymous", false], ["GET", "anonymous", true], ["GET", "owner", true]
  ]);
  assert.ok(requests[2].pathname.includes("inventory%20%231/"));
});

test("the new Storage access-denied response and a gateway protected public route are supported", async t => {
  const { manifest, options } = await backupFixture(t, { otherStorage: "new_denied", publicStorage: "gateway" });
  assert.equal((await verifyPrivateStorageRecovery(manifest, options)).objectsVerified, 1);
});

test("checks checksums, byte counts and backup media types independently", async t => {
  const { manifest, options } = await backupFixture(t);
  const [object] = manifest.objects;
  for (const [changes, message] of [
    [{ bytes: object.bytes + 1 }, /different byte length/],
    [{ bytes: object.bytes - 1 }, /different byte length/],
    [{ sha256: "0".repeat(64) }, /different SHA-256 digest/],
    [{ contentType: "application/pdf" }, /different content type/]
  ]) {
    await assert.rejects(verifyPrivateStorageRecovery({ ...manifest, objects: [{ ...object, ...changes }] }, options), message);
  }
});

test("rejects a valid-looking but unauthenticated second user", async t => {
  const { manifest, options, requests } = await backupFixture(t, { otherAuth: "invalid" });
  await assert.rejects(verifyPrivateStorageRecovery(manifest, options), /could not be authenticated/);
  assert.deepEqual(requests.map(req => req.pathname), ["/auth/v1/user", "/auth/v1/user"]);
});

test("rejects a different identity returned for the second session", async t => {
  const { manifest, options } = await backupFixture(t, { otherAuth: "wrong_identity" });
  await assert.rejects(verifyPrivateStorageRecovery(manifest, options), /could not be authenticated/);
});

test("wrong-user errors prove denial only when they establish an access or visibility restriction", async t => {
  for (const otherStorage of ["permitted", "invalid_jwt", "generic", "html", "service_error"]) {
    await t.test(otherStorage, async child => {
      const { manifest, options } = await backupFixture(child, { otherStorage });
      await assert.rejects(verifyPrivateStorageRecovery(manifest, options), /Cross-user access denial was not verified/);
    });
  }
});

test("detects readable objects through either anonymous route or with a publishable key", async t => {
  for (const [cases, message] of [
    [{ anonymousAuth: 200 }, /Anonymous authenticated-route denial was not verified/],
    [{ publicStorage: "public" }, /Anonymous public-route denial was not verified/],
    [{ publicStorage: "publishable_only" }, /Public-route denial with a publishable key was not verified/]
  ]) {
    const { manifest, options } = await backupFixture(t, cases);
    await assert.rejects(verifyPrivateStorageRecovery(manifest, options), message);
  }
});

test("a vanished restore object cannot turn missing-object responses into successful permissions proof", async t => {
  const { manifest, options } = await backupFixture(t, { removeBetweenReads: true });
  await assert.rejects(verifyPrivateStorageRecovery(manifest, options), /authorized recovery download failed/);
});

test("a redirect ends the request without sending a bearer token beyond the original URL", async t => {
  const { manifest, options, requests } = await backupFixture(t, { redirectOwner: true });
  await assert.rejects(verifyPrivateStorageRecovery(manifest, options), /without a redirect/);
  assert.ok(!requests.some(req => req.pathname === "/redirect-receiver"));
});

test("validates recovery scope, credentials and manifest structure before opening a connection", async t => {
  const { origin, manifest, options, requests } = await backupFixture(t);
  const [entry] = manifest.objects;
  const tests = [
    [{ ...manifest, sourceOrigin: origin }, options, /distinct recovery origin/],
    [manifest, { ...options, approvedOrigin: "http://127.0.0.1:45800" }, /distinct recovery origin/],
    [{ ...manifest, sourceOrigin: "https://bbbbbbbbbbbbbbbbbbbb.supabase.co" }, options, /distinct recovery origin/],
    [{ sourceOrigin: "https://bbbbbbbbbbbbbbbbbbbb.supabase.co",
      recoveryOrigin: "https://ylmsejecbgavymaqscjt.supabase.co", objects: [entry] },
    { ...options, approvedOrigin: "https://ylmsejecbgavymaqscjt.supabase.co" }, /distinct recovery origin/],
    [manifest, { ...options, publishableKey: "sb_secret_emergency_credential" }, /publishable key/],
    [manifest, { ...options, otherToken: options.ownerToken }, /distinct recovery users/],
    [manifest, { ...options, otherToken: tokenFor(manifest.sourceOrigin, otherId) }, /approved target/],
    [manifest, { ...options, otherToken: tokenFor(origin, otherId, { exp: 1 }) }, /approved target/],
    [manifest, { ...options, otherToken: tokenFor(origin, otherId, { role: "service_role" }) }, /approved target/],
    [{ ...manifest, objects: [entry, entry] }, options, /Duplicate manifest object/],
    [{ ...manifest, objects: [{ ...entry, path: "../former-path" }] }, options, /Invalid object coordinates/]
  ];
  for (const [manifest, options, expected] of tests) {
    await assert.rejects(verifyPrivateStorageRecovery(manifest, options), expected);
  }
  assert.equal(requests.length, 0);
});

test("CLI publishes a count-only report and removes credentials and object coordinates from errors", async t => {
  const { folder, manifest, options } = await backupFixture(t);
  const filename = join(folder, "backup-manifest.json");
  const env = {
    ...process.env,
    ZOOGET_STORAGE_RECOVERY_ORIGIN: options.approvedOrigin,
    ZOOGET_STORAGE_RECOVERY_PUBLISHABLE_KEY: options.publishableKey,
    ZOOGET_STORAGE_RECOVERY_OWNER_TOKEN: options.ownerToken,
    ZOOGET_STORAGE_RECOVERY_OTHER_TOKEN: options.otherToken
  };
  async function run(input) {
    await writeFile(filename, JSON.stringify(input), { mode: 0o600 });
    const child = spawn(process.execPath, [cliFile, filename], { env, stdio: ["ignore", "pipe", "pipe"] });
    let stdout = "";
    let stderr = "";
    child.stdout.setEncoding("utf8").on("data", chunk => { stdout += chunk; });
    child.stderr.setEncoding("utf8").on("data", chunk => { stderr += chunk; });
    const [code] = await once(child, "close");
    for (const privateValue of [object.bucket, object.path, manifest.recoveryOrigin, options.publishableKey,
      options.ownerToken, options.otherToken, "private-fixture@example.invalid"]) {
      assert.ok(!(stdout + stderr).includes(privateValue));
    }
    return { code, stdout, stderr };
  }
  const success = await run(manifest);
  assert.equal(success.code, 0);
  assert.equal(JSON.parse(success.stdout).objectsVerified, 1);
  assert.equal(success.stderr, "");
  const bad = await run({ ...manifest, objects: [{ ...manifest.objects[0], sha256: "0".repeat(64) }] });
  assert.equal(bad.code, 1);
  assert.equal(bad.stdout, "");
  assert.deepEqual(JSON.parse(bad.stderr), { error: "The restored object has a different SHA-256 digest", objectIndex: 1 });
});
