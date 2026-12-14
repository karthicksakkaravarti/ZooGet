import { createHash } from "node:crypto";
import { readFile } from "node:fs/promises";
import { pathToFileURL } from "node:url";

const hostedSupabase = /^https:\/\/[a-z0-9]{20}\.supabase\.co$/;
const loopbackStorage = /^http:\/\/127\.0\.0\.1:\d{1,5}$/;
const stagingOrigin = "https://ylmsejecbgavymaqscjt.supabase.co";
const apiKeyPattern = /^sb_publishable_[A-Za-z0-9_-]+$/;
const uuidPattern = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const validBucket = /^[A-Za-z0-9][A-Za-z0-9._-]{0,99}$/;
const validMediaType = /^[a-z0-9][a-z0-9!#$&^_.+-]*\/[a-z0-9][a-z0-9!#$&^_.+-]*$/i;
const accessErrors = new Set(["accessdenied", "forbidden", "unauthorized", "not_authorized"]);
const missingErrors = new Set(["nosuchkey", "nosuchbucket", "not_found"]);
const invalidAuthErrors = new Set(["invalidjwt", "bad_jwt", "invalidsignature", "signaturedoesnotmatch"]);
const jsonTypes = /^application\/json(?:\s*;|$)/i;

class StorageVerificationError extends Error {
  constructor(check, objectIndex) {
    super(check);
    this.check = check;
    this.objectIndex = objectIndex;
  }
}

function requireCheck(condition, check, objectIndex) {
  if (!condition) throw new StorageVerificationError(check, objectIndex);
}

function canonicalOrigin(value) {
  if (typeof value !== "string" || !(hostedSupabase.test(value) || loopbackStorage.test(value))) return null;
  try {
    return new URL(value).origin === value ? value : null;
  } catch {
    return null;
  }
}

function objectPath(entry, index) {
  requireCheck(entry && typeof entry.bucket === "string" && validBucket.test(entry.bucket) &&
    typeof entry.path === "string" && !/[\u0000-\u001f\u007f\\]/.test(entry.path), "Invalid object coordinates", index);
  const segments = entry.path.split("/");
  requireCheck(!segments.some(segment => !segment || segment === "." || segment === ".."),
    "Invalid object coordinates", index);
  try {
    return [entry.bucket, ...segments].map(segment => encodeURIComponent(segment)).join("/");
  } catch {
    throw new StorageVerificationError("Invalid object coordinates", index);
  }
}

function prepareManifest(manifest, approvedOrigin) {
  const source = canonicalOrigin(manifest?.sourceOrigin);
  const target = canonicalOrigin(manifest?.recoveryOrigin);
  requireCheck(source && target && source !== target && target !== stagingOrigin &&
    target === approvedOrigin && hostedSupabase.test(source) === hostedSupabase.test(target),
    "Use an approved distinct recovery origin");
  requireCheck(Array.isArray(manifest.objects) && manifest.objects.length > 0, "A backup object manifest is required");
  const keys = new Set();
  let bytes = 0;
  const entries = manifest.objects.map((entry, offset) => {
    const index = offset + 1;
    const path = objectPath(entry, index);
    requireCheck(!keys.has(path), "Duplicate manifest object", index);
    keys.add(path);
    requireCheck(Number.isSafeInteger(entry.bytes) && entry.bytes >= 0 &&
      typeof entry.sha256 === "string" && /^[a-f0-9]{64}$/i.test(entry.sha256), "Invalid backup integrity evidence", index);
    requireCheck(entry.contentType === undefined ||
      (typeof entry.contentType === "string" && validMediaType.test(entry.contentType)), "Invalid backup content type", index);
    bytes += entry.bytes;
    requireCheck(Number.isSafeInteger(bytes), "The manifest byte total is not a safe integer", index);
    return { path, index, bytes: entry.bytes, sha256: entry.sha256.toLowerCase(),
      contentType: entry.contentType?.toLowerCase() };
  });
  return { target, entries, bytes, scope: hostedSupabase.test(target) ? "managed_target_readback" : "loopback_fixture" };
}

function recoverySubject(token, target) {
  requireCheck(typeof token === "string" && token.length < 16384 &&
    /^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$/.test(token), "Two recovery-session tokens are required");
  let claims;
  try {
    claims = JSON.parse(Buffer.from(token.split(".")[1], "base64url").toString("utf8"));
  } catch {
    throw new StorageVerificationError("Invalid recovery-session claims");
  }
  requireCheck(claims?.iss === `${target}/auth/v1` && claims.role === "authenticated" &&
    claims.aud === "authenticated" && claims.is_anonymous !== true && typeof claims.sub === "string" &&
    uuidPattern.test(claims.sub) && Number.isSafeInteger(claims.exp) && claims.exp > Math.floor(Date.now() / 1000),
    "The recovery-session claims do not match the approved target");
  return claims.sub.toLowerCase();
}

async function readRecoveryJson(response) {
  if (!jsonTypes.test(response.headers.get("content-type") ?? "") || !response.body) {
    await response.body?.cancel();
    return null;
  }
  const chunks = [];
  let bytes = 0;
  for await (const chunk of response.body) {
    bytes += chunk.byteLength;
    if (bytes > 131072) return null;
    chunks.push(chunk);
  }
  try {
    const value = JSON.parse(Buffer.concat(chunks).toString("utf8"));
    return value && typeof value === "object" && !Array.isArray(value) ? value : null;
  } catch {
    return null;
  }
}

function isDenied(status, body, anonymous) {
  if (!body) return false;
  const labels = [body.code, body.error].filter(value => typeof value === "string").map(value => value.toLowerCase());
  const message = typeof body.message === "string" ? body.message.toLowerCase() : "";
  const hasLabel = choices => labels.some(label => choices.has(label));
  const legacyStatus = String(body.statusCode ?? body.httpStatusCode ?? "");
  if (status === 401) {
    return anonymous && (hasLabel(invalidAuthErrors) || hasLabel(accessErrors) ||
      ["no api key found in request", "no authorization header was found",
        "missing authorization header", "invalid jwt"].includes(message));
  }
  if (hasLabel(invalidAuthErrors)) return false;
  const missing = hasLabel(missingErrors) || ["object not found", "bucket not found"].includes(message);
  const forbidden = hasLabel(accessErrors) || ["access denied", "unauthorized"].includes(message);
  return (status === 403 && forbidden) || (status === 404 && missing) ||
    (status === 400 && ((legacyStatus === "403" && forbidden) || (legacyStatus === "404" && missing)));
}

async function verifyRecoveryActor(get, token, id) {
  const response = await get("/auth/v1/user", token);
  const user = await readRecoveryJson(response);
  requireCheck(response.status === 200 && typeof user?.id === "string" && user.id.toLowerCase() === id &&
    user.role === "authenticated" && user.is_anonymous !== true, "A recovery user could not be authenticated");
}

async function verifyAuthorizedRead(get, endpoint, token, entry) {
  const response = await get(endpoint, token);
  if (response.status !== 200 || !response.body) {
    await response.body?.cancel();
    throw new StorageVerificationError("The authorized recovery download failed", entry.index);
  }
  const mediaType = response.headers.get("content-type")?.split(";")[0].trim().toLowerCase();
  if (entry.contentType && mediaType !== entry.contentType) {
    await response.body.cancel();
    throw new StorageVerificationError("The restored object has a different content type", entry.index);
  }
  const hash = createHash("sha256");
  let bytes = 0;
  for await (const chunk of response.body) {
    bytes += chunk.byteLength;
    requireCheck(bytes <= entry.bytes, "The restored object has a different byte length", entry.index);
    hash.update(chunk);
  }
  requireCheck(bytes === entry.bytes, "The restored object has a different byte length", entry.index);
  requireCheck(hash.digest("hex") === entry.sha256, "The restored object has a different SHA-256 digest", entry.index);
}

async function verifyDeniedRead(get, endpoint, token, usePublishableKey, check, index) {
  const response = await get(endpoint, token, usePublishableKey);
  if (![400, 401, 403, 404].includes(response.status)) {
    await response.body?.cancel();
    throw new StorageVerificationError(check, index);
  }
  requireCheck(isDenied(response.status, await readRecoveryJson(response), !token), check, index);
}

export async function verifyPrivateStorageRecovery(manifest, {
  approvedOrigin, publishableKey, ownerToken, otherToken
}) {
  const { target, entries, bytes, scope } = prepareManifest(manifest, approvedOrigin);
  requireCheck(typeof publishableKey === "string" && apiKeyPattern.test(publishableKey),
    "A recovery publishable key is required");
  const owner = recoverySubject(ownerToken, target);
  const other = recoverySubject(otherToken, target);
  requireCheck(owner !== other, "Two distinct recovery users are required");

  async function get(endpoint, token, usePublishableKey = true) {
    const headers = { "cache-control": "no-cache, no-store", "accept-encoding": "identity" };
    if (usePublishableKey) headers.apikey = publishableKey;
    if (token) headers.authorization = `Bearer ${token}`;
    try {
      return await fetch(new URL(endpoint, target), {
        method: "GET", headers, redirect: "error", cache: "no-store", signal: AbortSignal.timeout(30000)
      });
    } catch {
      throw new StorageVerificationError("The recovery endpoint could not be reached without a redirect");
    }
  }

  try {
    await verifyRecoveryActor(get, ownerToken, owner);
    await verifyRecoveryActor(get, otherToken, other);
    let checkedContentTypes = 0;
    for (const entry of entries) {
      const authenticated = `/storage/v1/object/authenticated/${entry.path}`;
      const publicPath = `/storage/v1/object/public/${entry.path}`;
      await verifyAuthorizedRead(get, authenticated, ownerToken, entry);
      await verifyDeniedRead(get, authenticated, otherToken, true, "Cross-user access denial was not verified", entry.index);
      await verifyDeniedRead(get, authenticated, null, true, "Anonymous authenticated-route denial was not verified", entry.index);
      await verifyDeniedRead(get, publicPath, null, false, "Anonymous public-route denial was not verified", entry.index);
      await verifyDeniedRead(get, publicPath, null, true, "Public-route denial with a publishable key was not verified", entry.index);
      // A missing object can also produce a denial. Recheck the bytes after the access probes.
      await verifyAuthorizedRead(get, authenticated, ownerToken, entry);
      if (entry.contentType) checkedContentTypes++;
    }
    return { scope, objectsVerified: entries.length, bytesVerified: bytes, contentTypesVerified: checkedContentTypes,
      crossUserDenied: entries.length, anonymousAuthenticatedRouteDenied: entries.length,
      anonymousPublicRouteDenied: entries.length, publishableKeyPublicRouteDenied: entries.length };
  } catch (error) {
    if (error instanceof StorageVerificationError) throw error;
    throw new StorageVerificationError("The recovery readback could not be verified");
  }
}

async function main(env, args) {
  requireCheck(args.length === 1, "Usage: node scripts/recovery/verify-storage.mjs <manifest.json>");
  let manifest;
  try {
    manifest = JSON.parse(await readFile(args[0], "utf8"));
  } catch {
    throw new StorageVerificationError("The backup manifest could not be read");
  }
  const report = await verifyPrivateStorageRecovery(manifest, {
    approvedOrigin: env.ZOOGET_STORAGE_RECOVERY_ORIGIN,
    publishableKey: env.ZOOGET_STORAGE_RECOVERY_PUBLISHABLE_KEY,
    ownerToken: env.ZOOGET_STORAGE_RECOVERY_OWNER_TOKEN,
    otherToken: env.ZOOGET_STORAGE_RECOVERY_OTHER_TOKEN
  });
  process.stdout.write(JSON.stringify(report) + "\n");
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  try {
    await main(process.env, process.argv.slice(2));
  } catch (error) {
    const result = error instanceof StorageVerificationError ?
      { error: error.check, ...(error.objectIndex === undefined ? {} : { objectIndex: error.objectIndex }) } :
      { error: "Private Storage recovery verification failed" };
    process.stderr.write(JSON.stringify(result) + "\n");
    process.exitCode = 1;
  }
}
