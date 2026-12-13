import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import test from 'node:test';
import { accountDeletionConfig, accountDeletionHandler } from '../_shared/account-deletion.ts';

const database = 'https://ylmsejecbgavymaqscjt.supabase.co';
const origin = 'https://zoo-get.vercel.app';
const userId = '4052ade7-60af-4a56-888c-0b7d92333c29';
const sessionId = '4d41e093-f0da-4ab7-88c9-ae88ee25a307';
const requestId = '950c6bc1-6ab4-403d-b832-561ca1942874';
const receiptSecret = '06'.repeat(32);
const receipt = { p_request_id: requestId, p_receipt_hash: createHash('sha256').update(receiptSecret).digest('hex') };
const currentSecond = 1_797_135_000;
const env: Record<string, string> = {
  SUPABASE_URL: database,
  SUPABASE_ANON_KEY: 'fixture-publishable',
  SUPABASE_SERVICE_ROLE_KEY: 'fixture-service',
  ZOOGET_ENABLE_STAGING_ACCOUNT_DELETION: '1'
};
const config = accountDeletionConfig(name => env[name]);
const deletion = { action: 'delete', request_id: requestId, receipt_secret: receiptSecret };

function token(claims = {}) {
  const payload = { sub: userId, session_id: sessionId, amr: [{ method: 'password', timestamp: currentSecond }], ...claims };
  return `fixture.${Buffer.from(JSON.stringify(payload)).toString('base64url')}.signature`;
}

function request(body: unknown = deletion, bearer = token(), requestOrigin = origin) {
  return new Request(`${database}/functions/v1/staging-account-deletion`, {
    method: 'POST', headers: { Origin: requestOrigin, Authorization: bearer ? `Bearer ${bearer}` : '' },
    body: JSON.stringify(body)
  });
}

function fixture(reply: unknown = 'deleted', authStatus = 200, rpcStatus = 200) {
  const calls: { path: string; body?: unknown }[] = [];
  const fetcher: typeof fetch = async (input, init) => {
    const url = new URL(String(input));
    const headers = new Headers(init?.headers);
    assert.equal(url.origin, database);
    assert.equal(init?.redirect, 'error');
    if (url.pathname === '/auth/v1/user') {
      assert.equal(headers.get('apikey'), env.SUPABASE_ANON_KEY);
      calls.push({ path: url.pathname });
      return Response.json({ id: userId }, { status: authStatus });
    }
    assert.equal(headers.get('apikey'), env.SUPABASE_SERVICE_ROLE_KEY);
    assert.equal(headers.get('authorization'), `Bearer ${env.SUPABASE_SERVICE_ROLE_KEY}`);
    calls.push({ path: url.pathname, body: JSON.parse(String(init?.body)) });
    return Response.json(reply, { status: rpcStatus });
  };
  return { run: accountDeletionHandler(config, fetcher, () => currentSecond * 1000), calls };
}

test('account deletion requires staging project, explicit opt-in and exact browser origin', async () => {
  assert.ok(config);
  for (const [key, value] of [
    ['SUPABASE_URL', 'https://another-project.supabase.co'],
    ['SUPABASE_URL', `${database}.example.com`],
    ['SUPABASE_SERVICE_ROLE_KEY', ''],
    ['ZOOGET_ENABLE_STAGING_ACCOUNT_DELETION', 'true']
  ]) {
    const disabled = accountDeletionConfig(name => name === key ? value : env[name]);
    assert.equal(disabled, null);
    assert.equal((await accountDeletionHandler(disabled)(request())).status, 503);
  }
  const f = fixture();
  for (const otherOrigin of ['', 'null', `${origin}.example.com`]) {
    const response = await f.run(request(deletion, token(), otherOrigin));
    assert.equal(response.status, 403);
    assert.equal(response.headers.get('access-control-allow-origin'), null);
  }
  const preflight = await f.run(new Request(database, { method: 'OPTIONS', headers: { Origin: origin } }));
  assert.equal(preflight.status, 204);
  assert.equal(preflight.headers.get('access-control-allow-origin'), origin);
  assert.match(preflight.headers.get('access-control-allow-headers') ?? '', /authorization/);
  assert.deepEqual(f.calls, []);
});

test('prohibits caller supplied identities and bounds the receipt request before network access', async () => {
  const f = fixture();
  for (const body of [null, { ...deletion, user_id: userId }, { ...deletion, receipt_secret: 'short' }, { ...deletion, action: 'purge' }]) {
    assert.equal((await f.run(request(body))).status, 400);
  }
  assert.equal((await f.run(request({ ...deletion, receipt_secret: 'a'.repeat(513) }))).status, 413);
  assert.equal((await f.run(request(deletion, ''))).status, 401);
  assert.deepEqual(f.calls, []);
});

test('requires verified owner and recent password AMR from the current token before the write', async () => {
  const denied = fixture('deleted', 401);
  assert.equal((await denied.run(request())).status, 401);
  assert.deepEqual(denied.calls, [{ path: '/auth/v1/user' }]);
  for (const [claims, expected] of [
    [{ sub: requestId }, 401], [{ session_id: null }, 401],
    [{ amr: [{ method: 'otp', timestamp: currentSecond }] }, 403],
    [{ amr: [{ method: 'password', timestamp: currentSecond - 301 }], iat: currentSecond }, 403],
    [{ amr: [{ method: 'password', timestamp: currentSecond + 6 }] }, 403]
  ] as const) {
    const f = fixture();
    assert.equal((await f.run(request(deletion, token(claims)))).status, expected);
    assert.deepEqual(f.calls, [{ path: '/auth/v1/user' }]);
  }
});

test('passes the verified user and session with hashed proof to an atomic RPC', async () => {
  const f = fixture();
  const response = await f.run(request());
  assert.equal(response.status, 200);
  assert.equal(response.headers.get('cache-control'), 'no-store');
  assert.deepEqual(await response.json(), { status: 'deleted' });
  assert.deepEqual(f.calls, [
    { path: '/auth/v1/user' },
    { path: '/rest/v1/rpc/staging_delete_disposable_account_v1', body: { ...receipt, p_user_id: userId, p_session_id: sessionId } }
  ]);
});

test('receipt status uses only the opaque proof after the account session is gone', async () => {
  for (const completed of [true, false]) {
    const f = fixture(completed);
    const response = await f.run(request({ ...deletion, action: 'status' }, ''));
    assert.equal(response.status, completed ? 200 : 404);
    assert.deepEqual(await response.json(), completed ? { status: 'deleted' } : { error: 'receipt_unavailable' });
    assert.deepEqual(f.calls, [{ path: '/rest/v1/rpc/staging_disposable_account_deletion_status_v1', body: receipt }]);
  }
});

test('returns only known deletion outcomes and keeps ambiguous write results recoverable', async () => {
  for (const [reply, status, body] of [
    ['account_unavailable', 403, 'account_unavailable'], ['recent_sign_in_required', 403, 'recent_sign_in_required'],
    ['account_in_use', 409, 'account_in_use'], ['request_conflict', 409, 'request_conflict'],
    [{ detail: 'unrecognized raw database payload' }, 503, 'unavailable'], [true, 503, 'unavailable']
  ] as const) {
    const f = fixture(reply);
    const response = await f.run(request());
    assert.equal(response.status, status);
    assert.deepEqual(await response.json(), { error: body });
  }
  const f = fixture({ error: 'data must not be forwarded' }, 200, 400);
  const response = await f.run(request());
  assert.equal(response.status, 503);
  assert.deepEqual(await response.json(), { error: 'unavailable' });
});
