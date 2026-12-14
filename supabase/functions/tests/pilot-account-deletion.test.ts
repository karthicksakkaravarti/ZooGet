import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import test from 'node:test';
import { pilotAccountDeletionConfig, pilotAccountDeletionHandler } from '../_shared/pilot-account-deletion.ts';
import { zooGetStagingOrigin } from '../_shared/payment-http.ts';

const database = 'https://abcdefghijklmnopqrst.supabase.co';
const web = 'https://pilot.zooget.in';
const phone = '+919876543210';
const code = '314159';
const userId = '54100000-0000-4000-8000-000000000001';
const sessionId = '54100000-0000-4000-8000-000000000002';
const requestId = '54100000-0000-4000-8000-000000000003';
const secret = '583ee2de'.repeat(8);
const requestedAt = '2026-12-14T16:00:00.123456+00:00';
const now = Date.parse(requestedAt);
const approvedEnv: Record<string, string> = {
  SUPABASE_URL: database,
  ZOOGET_PILOT_ACCOUNT_DELETION_SUPABASE_URL: database,
  ZOOGET_PILOT_ACCOUNT_DELETION_WEB_ORIGIN: web,
  ZOOGET_ENABLE_PILOT_ACCOUNT_DELETION_REQUESTS: '1',
  SUPABASE_PUBLISHABLE_KEYS: '{"default":"sb_publishable_fixture"}',
  SUPABASE_SECRET_KEYS: '{"default":"sb_secret_fixture"}'
};

function config(overrides: Record<string, string> = {}) {
  return pilotAccountDeletionConfig(key => overrides[key] ?? approvedEnv[key]);
}

function request(action: 'request' | 'status', fields: Record<string, unknown> = {}, origin: string | null = web) {
  return new Request(database + '/functions/v1/pilot-account-deletion', {
    method: 'POST', headers: origin ? { Origin: origin } : {},
    body: JSON.stringify({ action, request_id: requestId, receipt_secret: secret, ...(action === 'request' && { phone, code }), ...fields })
  });
}

function fixture() {
  const events: string[] = [];
  const requests: unknown[] = [];
  const controls = {
    authStatus: 200, databaseFault: '', phone: phone.slice(1), method: 'otp', otpAt: Math.floor(now / 1000),
    claimOverrides: {} as Record<string, unknown>, requestStatus: 'requested', receiptStatus: 'requested',
    loseWriteResponse: false, loseLogout: false
  };
  let requested = false;
  let token = '';
  const fetcher: typeof fetch = async (url, init) => {
    const { origin, pathname, search } = new URL(String(url));
    const headers = new Headers(init?.headers);
    assert.equal(origin, database);
    assert.equal(init?.method, 'POST');
    assert.equal(init.redirect, 'error');
    if (pathname === '/auth/v1/verify') {
      events.push('verify');
      assert.equal(headers.get('apikey'), 'sb_publishable_fixture');
      assert.equal(headers.get('authorization'), null);
      assert.deepEqual(JSON.parse(String(init.body)), { type: 'sms', phone, token: code });
      if (controls.authStatus !== 200) return Response.json({ error: 'private error' }, { status: controls.authStatus });
      const claims = {
        sub: userId, session_id: sessionId, role: 'authenticated', iss: database + '/auth/v1',
        amr: [{ method: controls.method, timestamp: controls.otpAt }], ...controls.claimOverrides
      };
      const payload = Buffer.from(JSON.stringify(claims)).toString('base64url');
      token = `synthetic.${payload}.signature`;
      return Response.json({ access_token: token, refresh_token: 'private-refresh', user: { id: userId, phone: controls.phone } });
    }
    if (pathname === '/auth/v1/logout') {
      events.push('logout');
      assert.equal(search, '?scope=local');
      assert.equal(headers.get('apikey'), 'sb_publishable_fixture');
      assert.equal(headers.get('authorization'), `Bearer ${token}`);
      if (controls.loseLogout) throw new Error('Disconnected');
      return new Response(null, { status: 204 });
    }
    const body = JSON.parse(String(init.body));
    assert.equal(headers.get('apikey'), 'sb_secret_fixture');
    assert.equal(headers.get('authorization'), null);
    const receiptHash = createHash('sha256').update(secret).digest('hex');
    const proof = { p_request_id: requestId, p_receipt_hash: receiptHash };
    const receiptRow = { requested_at: requestedAt, internal_owner: userId, blockers: { open_support: 1 } };
    if (pathname === '/rest/v1/rpc/request_pilot_account_deletion_v1') {
      events.push('request');
      requests.push(body);
      assert.deepEqual(body, { ...proof, p_user_id: userId, p_session_id: sessionId, p_phone: phone });
      if (controls.databaseFault) return Response.json({ code: 'P0001', message: controls.databaseFault, hint: 'private' }, { status: 400 });
      requested = true;
      if (controls.loseWriteResponse) {
        controls.loseWriteResponse = false;
        throw new Error('Lost response after commit');
      }
      return Response.json([{ ...receiptRow, status: controls.requestStatus }]);
    }
    assert.equal(pathname, '/rest/v1/rpc/pilot_account_deletion_request_status_v1');
    events.push('status');
    assert.deepEqual(Object.keys(body).sort(), ['p_receipt_hash', 'p_request_id']);
    return Response.json(requested && body.p_receipt_hash === receiptHash ? [{ ...receiptRow, status: controls.receiptStatus }] : []);
  };
  return { handle: pilotAccountDeletionHandler(config(), fetcher, () => now), controls, events, requests };
}

test('opt-in requires distinct approved production Supabase and web origins', async () => {
  assert(config());
  for (const overrides of [
    { ZOOGET_ENABLE_PILOT_ACCOUNT_DELETION_REQUESTS: '0' },
    { ZOOGET_PILOT_ACCOUNT_DELETION_SUPABASE_URL: database + '/' },
    { SUPABASE_URL: zooGetStagingOrigin, ZOOGET_PILOT_ACCOUNT_DELETION_SUPABASE_URL: zooGetStagingOrigin },
    ...['http://pilot.zooget.in', 'https://zoo-get.vercel.app', web + '/', web + ':8443', web + ':443',
      'https://name@pilot.zooget.in', web + '#ta', 'https://localhost', 'https://127.0.0.1']
      .map(origin => ({ ZOOGET_PILOT_ACCOUNT_DELETION_WEB_ORIGIN: origin }))
  ]) {
    const handle = pilotAccountDeletionHandler(config(overrides), async () => assert.fail('Disabled handler reached an upstream'));
    const response = await handle(request('request'));
    assert.equal(response.status, 503);
    assert.deepEqual(await response.json(), { error: 'deletion_unavailable' });
  }
});

test('checks CORS and exact input before contacting Auth or the database', async () => {
  const { handle, events } = fixture();
  const preflight = await handle(new Request(database, { method: 'OPTIONS', headers: { Origin: web } }));
  assert.equal(preflight.status, 204);
  assert.equal(preflight.headers.get('access-control-allow-origin'), web);
  for (const origin of [null, 'null', web + '.evil.invalid']) {
    const response = await handle(request('request', {}, origin));
    assert.equal(response.status, 403);
    assert.equal(response.headers.get('access-control-allow-origin'), null);
  }
  for (const bad of [
    request('status', { phone }), request('status', { request_id: requestId + '\n' }),
    request('request', { phone: '+1' + phone.slice(3) }), request('request', { code: '３１４１５９' }),
    request('request', { code: code + '\n' }), request('request', { code: undefined }), request('request', { user_id: userId }),
    request('request', { receipt_secret: secret.toUpperCase() }), request('status', { receipt_secret: 'f'.repeat(600) })
  ]) {
    const response = await handle(bad);
    assert.ok([400, 413].includes(response.status));
    assert.deepEqual(await response.json(), { error: 'invalid_request' });
  }
  assert.deepEqual(events, []);
});

test('uses an actual SMS verification and the live session to submit only the hashed receipt', async () => {
  const { handle, controls, events } = fixture();
  controls.loseLogout = true;
  const response = await handle(request('request'));
  assert.equal(response.status, 200);
  assert.equal(response.headers.get('cache-control'), 'no-store');
  assert.deepEqual(await response.json(), { status: 'requested', requested_at: requestedAt });
  assert.deepEqual(events, ['verify', 'request', 'logout']);
});

test('wrong, rate-limited, cross-project, old or different-phone verification issues no deletion request', async () => {
  const { handle, controls, events } = fixture();
  controls.authStatus = 422;
  const failed = await handle(request('request'));
  assert.equal(failed.status, 403);
  assert.deepEqual(await failed.json(), { error: 'verification_failed' });
  controls.authStatus = 429;
  const limited = await handle(request('request'));
  assert.equal(limited.status, 429);
  assert.deepEqual(await limited.json(), { error: 'verification_rate_limited' });
  controls.authStatus = 200;
  controls.otpAt -= 301;
  assert.deepEqual(await (await handle(request('request'))).json(), { error: 'recent_sign_in_required' });
  controls.otpAt += 301;
  controls.method = 'password';
  assert.deepEqual(await (await handle(request('request'))).json(), { error: 'recent_sign_in_required' });
  controls.method = 'otp';
  controls.phone = '919876543211';
  assert.equal((await handle(request('request'))).status, 503);
  controls.phone = phone;
  controls.claimOverrides = { iss: zooGetStagingOrigin + '/auth/v1' };
  assert.equal((await handle(request('request'))).status, 503);
  assert.ok(!events.includes('request'));
});

test('status reconciles a lost committed response without contacting Auth or submitting again', async () => {
  const { handle, controls, events, requests } = fixture();
  controls.loseWriteResponse = true;
  assert.equal((await handle(request('request'))).status, 503);
  events.length = 0;
  const recovered = await handle(request('status'));
  assert.deepEqual(await recovered.json(), { status: 'requested', requested_at: requestedAt });
  const otherSecret = await handle(request('status', { receipt_secret: '0'.repeat(64) }));
  assert.equal(otherSecret.status, 404);
  assert.deepEqual(await otherSecret.json(), { error: 'receipt_unavailable' });
  assert.deepEqual(events, ['status', 'status']);
  assert.equal(requests.length, 1);
});

test('returns only the verified receipt review state and original timestamp while signed out', async () => {
  const { handle, controls, events } = fixture();
  assert.equal((await handle(request('request'))).status, 200);
  events.length = 0;
  for (const status of ['under_review', 'ready_for_erasure', 'under_review']) {
    controls.receiptStatus = status;
    const response = await handle(request('status'));
    assert.equal(response.status, 200);
    assert.equal(response.headers.get('cache-control'), 'no-store');
    assert.deepEqual(await response.json(), { status, requested_at: requestedAt });
  }
  controls.receiptStatus = 'deleted';
  const unexpectedStatus = await handle(request('status'));
  assert.equal(unexpectedStatus.status, 503);
  assert.deepEqual(await unexpectedStatus.json(), { error: 'unavailable' });
  assert.deepEqual(events, ['status', 'status', 'status', 'status']);
});

test('returns only recognized policy errors and never treats a malformed result as a deletion', async () => {
  const { handle, controls } = fixture();
  for (const [error, status] of [
    ['deletion_unavailable', 503], ['account_unavailable', 403], ['already_requested', 409], ['request_conflict', 409]
  ] as const) {
    controls.databaseFault = error;
    const response = await handle(request('request'));
    assert.equal(response.status, status);
    assert.deepEqual(await response.json(), { error });
  }
  controls.databaseFault = 'secret diagnostic';
  assert.deepEqual(await (await handle(request('request'))).json(), { error: 'unavailable' });
  controls.databaseFault = '';
  for (const status of ['deleted', 'under_review', 'ready_for_erasure']) {
    controls.requestStatus = status;
    assert.deepEqual(await (await handle(request('request'))).json(), { error: 'unavailable' });
  }
});
