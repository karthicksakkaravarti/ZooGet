import assert from 'node:assert/strict';
import { generateKeyPairSync, verify } from 'node:crypto';
import { mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { assignTestFlightBuild } from './assign-testflight-build.mjs';

const app = { type: 'apps', id: '6845697701' };
const build = { type: 'builds', id: 'processed-build-id' };
const release = { type: 'preReleaseVersions', id: 'ios-version-id' };
const groupPath = '/v1/betaGroups/b68207ee-9090-4933-9f4d-60ff77764e45';
const groupBuildsPath = `${groupPath}/relationships/builds`;

async function appleFixture(t, { internal = true, state = 'VALID', member = false, team = false } = {}) {
  const dir = await mkdtemp(join(tmpdir(), 'zooget-testflight-test-'));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const { publicKey, privateKey } = generateKeyPairSync('ec', { namedCurve: 'P-256' });
  const keyPath = join(dir, 'test-key.p8');
  await writeFile(keyPath, privateKey.export({ type: 'pkcs8', format: 'pem' }), { mode: 0o600 });
  const env = {
    ZOOGET_ASC_KEY_ID: 'KEYID',
    ZOOGET_ASC_KEY_PATH: keyPath,
    ...(team ? { ZOOGET_ASC_ISSUER_ID: 'team-issuer-id' } : {}),
  };
  const calls = [];
  const fetchRequest = async (url, options) => {
    assert.equal(url.origin, 'https://api.appstoreconnect.apple.com');
    assert.equal(options.redirect, 'error');
    const [header, claims, signature] = options.headers.Authorization.slice('Bearer '.length).split('.');
    const decode = part => JSON.parse(Buffer.from(part, 'base64url').toString('utf8'));
    assert.deepEqual(decode(header), { alg: 'ES256', kid: 'KEYID', typ: 'JWT' });
    const payload = decode(claims);
    assert.equal(payload.aud, 'appstoreconnect-v1');
    assert.equal(payload.exp - payload.iat, 300);
    if (team) {
      assert.equal(payload.iss, 'team-issuer-id');
      assert.equal(payload.sub, undefined);
    } else {
      assert.equal(payload.sub, 'user');
      assert.equal(payload.iss, undefined);
    }
    const rawSignature = Buffer.from(signature, 'base64url');
    assert.equal(rawSignature.length, 64);
    assert.ok(verify('sha256', Buffer.from(`${header}.${claims}`), { key: publicKey, dsaEncoding: 'ieee-p1363' }, rawSignature));

    calls.push(`${options.method ?? 'GET'} ${url.pathname}`);
    switch (url.pathname) {
      case groupPath:
        assert.equal(url.searchParams.get('include'), 'app');
        return Response.json({
          data: {
            type: 'betaGroups',
            id: groupPath.split('/').at(-1),
            attributes: { name: 'ZooGet Internal', isInternalGroup: internal },
            relationships: { app: { data: app } },
          },
          included: [{ ...app, attributes: { bundleId: 'app.zooget.customer' } }],
        });
      case '/v1/builds':
        assert.equal(url.searchParams.get('filter[app]'), app.id);
        assert.equal(url.searchParams.get('filter[version]'), '4');
        assert.equal(url.searchParams.get('filter[preReleaseVersion.version]'), '0.1.0');
        assert.equal(url.searchParams.get('filter[preReleaseVersion.platform]'), 'IOS');
        return Response.json({
          data: [{
            ...build,
            attributes: { version: '4', processingState: state, expired: false },
            relationships: { app: { data: app }, preReleaseVersion: { data: release } },
          }],
          included: [{ ...release, attributes: { version: '0.1.0', platform: 'IOS' } }],
        });
      case groupBuildsPath:
        if (options.method === 'POST') {
          assert.deepEqual(JSON.parse(options.body), { data: [build] });
          member = true;
          return new Response(null, { status: 204 });
        }
        return Response.json({ data: member ? [build] : [] });
      default:
        assert.fail(`Unexpected request path ${url.pathname}`);
    }
  };
  return { options: { env, fetchRequest }, calls };
}

test('signs with an individual key, assigns the exact build, and reads back the association', async t => {
  const { options, calls } = await appleFixture(t);
  assert.equal(await assignTestFlightBuild('0.1.0', '4', options), 'assigned');
  assert.deepEqual(calls, [
    `GET ${groupPath}`, 'GET /v1/builds', `GET ${groupBuildsPath}`,
    `POST ${groupBuildsPath}`, `GET ${groupBuildsPath}`,
  ]);
});

test('signs with a team issuer and leaves an existing association alone', async t => {
  const { options, calls } = await appleFixture(t, { team: true, member: true });
  assert.equal(await assignTestFlightBuild('0.1.0', '4', options), 'already assigned');
  assert.equal(calls.length, 3);
  assert.ok(calls.every(call => call.startsWith('GET ')));
});

test('refuses an external group or a build that is still processing before assignment', async t => {
  const external = await appleFixture(t, { internal: false });
  await assert.rejects(assignTestFlightBuild('0.1.0', '4', external.options), /did not confirm/);
  const processing = await appleFixture(t, { state: 'PROCESSING' });
  await assert.rejects(assignTestFlightBuild('0.1.0', '4', processing.options), /must finish processing/);
  assert.equal(external.calls.length, 2);
  assert.equal(processing.calls.length, 2);
});

test('reports a missing key without making an App Store Connect request', async () => {
  const fetchRequest = () => assert.fail('Unexpected request without credentials');
  await assert.rejects(assignTestFlightBuild('0.1.0', '4', { env: {}, fetchRequest }), /ZOOGET_ASC_KEY_PATH/);
});
