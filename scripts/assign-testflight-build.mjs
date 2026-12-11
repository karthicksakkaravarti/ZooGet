import { createPrivateKey, sign } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { setTimeout as delay } from 'node:timers/promises';

const appleApi = 'https://api.appstoreconnect.apple.com';
const appId = '6845697701';
const bundleId = 'app.zooget.customer';
const groupId = 'b68207ee-9090-4933-9f4d-60ff77764e45';
const groupName = 'ZooGet Internal';
const groupPath = `/v1/betaGroups/${groupId}`;
const groupBuildsPath = `${groupPath}/relationships/builds`;
const usage = 'Usage: node scripts/assign-testflight-build.mjs <app-version> <build-number>';

function appleToken(env) {
  const keyId = env.ZOOGET_ASC_KEY_ID?.trim();
  const keyPath = env.ZOOGET_ASC_KEY_PATH?.trim();
  const issuer = env.ZOOGET_ASC_ISSUER_ID?.trim();
  if (!keyId || !keyPath) {
    throw new Error('Set ZOOGET_ASC_KEY_ID and ZOOGET_ASC_KEY_PATH for App Store Connect. Team keys also need ZOOGET_ASC_ISSUER_ID.');
  }

  let key;
  try {
    key = createPrivateKey(readFileSync(keyPath));
  } catch {
    throw new Error('Could not load the App Store Connect private key from ZOOGET_ASC_KEY_PATH.');
  }
  if (key.asymmetricKeyType !== 'ec' || key.asymmetricKeyDetails?.namedCurve !== 'prime256v1') {
    throw new Error('The App Store Connect private key must be a P-256 key.');
  }

  const issuedAt = Math.floor(Date.now() / 1000);
  const header = { alg: 'ES256', kid: keyId, typ: 'JWT' };
  const payload = {
    ...(issuer ? { iss: issuer } : { sub: 'user' }),
    iat: issuedAt,
    exp: issuedAt + 300,
    aud: 'appstoreconnect-v1',
  };
  const encoded = [header, payload].map(part => Buffer.from(JSON.stringify(part)).toString('base64url')).join('.');
  const signature = sign('sha256', Buffer.from(encoded), { key, dsaEncoding: 'ieee-p1363' });
  return `${encoded}.${signature.toString('base64url')}`;
}

function appleClient(token, fetchRequest) {
  return async (path, expectedPath, buildId) => {
    const url = new URL(path, appleApi);
    if (url.origin !== appleApi || url.pathname !== expectedPath || url.username || url.password) {
      throw new Error('App Store Connect returned an unexpected API link.');
    }
    const headers = { Accept: 'application/json', Authorization: `Bearer ${token}` };
    const options = { headers, redirect: 'error', signal: AbortSignal.timeout(20_000) };
    if (buildId) {
      options.method = 'POST';
      headers['Content-Type'] = 'application/json';
      options.body = JSON.stringify({ data: [{ type: 'builds', id: buildId }] });
    }

    let response;
    try {
      response = await fetchRequest(url, options);
    } catch {
      throw new Error('Could not reach the App Store Connect API. Retry after checking connectivity.');
    }
    if (buildId && (response.status === 204 || response.status === 409)) return response.status;
    if (response.status === 401 || response.status === 403) {
      throw new Error(`App Store Connect denied access (HTTP ${response.status}). Check the API key and its ZooGet build management permissions.`);
    }
    if (!response.ok) throw new Error(`App Store Connect returned HTTP ${response.status}.`);
    try {
      return await response.json();
    } catch {
      throw new Error('App Store Connect returned an unreadable response.');
    }
  };
}

async function groupHasBuild(request, buildId) {
  let page = `${groupBuildsPath}?limit=200`;
  while (page) {
    const { data, links } = await request(page, groupBuildsPath);
    if (!Array.isArray(data)) throw new Error('App Store Connect did not return the group’s build list.');
    if (data.some(build => build.type === 'builds' && build.id === buildId)) return true;
    page = links?.next;
  }
  return false;
}

export async function assignTestFlightBuild(version, buildNumber, { env = process.env, fetchRequest = fetch } = {}) {
  const versionPattern = /^\d+(?:\.\d+){0,2}$/;
  if (!versionPattern.test(version) || !versionPattern.test(buildNumber)) throw new Error(usage);
  const request = appleClient(appleToken(env), fetchRequest);
  const groupQuery = new URLSearchParams({
    include: 'app',
    'fields[betaGroups]': 'name,isInternalGroup,app',
    'fields[apps]': 'bundleId',
  });
  const buildQuery = new URLSearchParams({
    'filter[app]': appId,
    'filter[version]': buildNumber,
    'filter[preReleaseVersion.version]': version,
    'filter[preReleaseVersion.platform]': 'IOS',
    include: 'app,preReleaseVersion',
    'fields[builds]': 'version,processingState,expired,app,preReleaseVersion',
    'fields[apps]': 'bundleId',
    'fields[preReleaseVersions]': 'version,platform',
    limit: '2',
  });
  const [group, builds] = await Promise.all([
    request(`${groupPath}?${groupQuery}`, groupPath),
    request(`/v1/builds?${buildQuery}`, '/v1/builds'),
  ]);
  const linkedApp = group.data?.relationships?.app?.data;
  const verifiedApp = group.included?.some(app => app.type === 'apps' && app.id === appId && app.attributes?.bundleId === bundleId);
  if (group.data?.type !== 'betaGroups' || group.data.id !== groupId || group.data.attributes?.name !== groupName ||
      group.data.attributes.isInternalGroup !== true || linkedApp?.type !== 'apps' || linkedApp.id !== appId || !verifiedApp) {
    throw new Error('App Store Connect did not confirm the ZooGet Internal group and its app.');
  }

  const build = builds.data?.[0];
  const buildApp = build?.relationships?.app?.data;
  const versionId = build?.relationships?.preReleaseVersion?.data?.id;
  const release = builds.included?.find(item => item.type === 'preReleaseVersions' && item.id === versionId);
  if (builds.data?.length !== 1 || builds.links?.next || build?.type !== 'builds' || !build.id ||
      buildApp?.type !== 'apps' || buildApp.id !== appId ||
      build.attributes?.version !== buildNumber || release?.attributes?.version !== version || release.attributes.platform !== 'IOS') {
    throw new Error(`App Store Connect could not identify one ZooGet iOS build ${version} (${buildNumber}).`);
  }
  if (build.attributes.processingState !== 'VALID' || build.attributes.expired !== false) {
    throw new Error(`ZooGet iOS build ${version} (${buildNumber}) must finish processing and be available for testing.`);
  }

  if (await groupHasBuild(request, build.id)) return 'already assigned';
  const status = await request(groupBuildsPath, groupBuildsPath, build.id);
  for (const waitMs of [0, 500, 1000]) {
    if (waitMs) await delay(waitMs);
    if (await groupHasBuild(request, build.id)) return status === 409 ? 'already assigned' : 'assigned';
  }
  throw new Error(`App Store Connect returned HTTP ${status}. Group membership could not be confirmed. Retry to verify the build.`);
}

if (import.meta.main) {
  const [version, buildNumber, extra] = process.argv.slice(2);
  try {
    if (!version || !buildNumber || extra !== undefined) throw new Error(usage);
    const result = await assignTestFlightBuild(version, buildNumber);
    console.log(`ZooGet iOS ${version} (${buildNumber}) is ${result} to ${groupName}.`);
  } catch (error) {
    console.error(error.message);
    process.exitCode = 1;
  }
}
