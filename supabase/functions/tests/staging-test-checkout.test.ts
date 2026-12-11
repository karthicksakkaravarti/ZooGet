import assert from 'node:assert/strict';
import test from 'node:test';
import { stagingCheckoutConfig, stagingCheckoutHandler } from '../_shared/staging-test-checkout.ts';

const origin = 'https://ylmsejecbgavymaqscjt.supabase.co';
const userId = '4052ade7-60af-4a56-888c-0b7d92333c29';
const reservationId = '4d41e093-f0da-4ab7-88c9-ae88ee25a307';
const orderId = '950c6bc1-6ab4-403d-b832-561ca1942874';
const values: Record<string, string> = {
  SUPABASE_URL: origin,
  SUPABASE_ANON_KEY: 'fixture-staging-publishable',
  SUPABASE_SERVICE_ROLE_KEY: 'fixture-staging-role',
  ZOOGET_ENABLE_STAGING_TEST_CHECKOUT: '1'
};
const config = stagingCheckoutConfig((key) => values[key]);
const order = { reservation_id: reservationId, order_id: orderId, amount_paise: 8600, currency: 'INR' };

function request(value: unknown = { reservationId }, token = 'customer-jwt') {
  return new Request(`${origin}/functions/v1/staging-test-checkout`, {
    method: 'POST',
    headers: token ? { Authorization: `Bearer ${token}` } : {},
    body: JSON.stringify(value)
  });
}

function fixture(orderResponse = () => Response.json([order]), authStatus = 200) {
  const calls: string[] = [];
  const fetcher: typeof fetch = async (input, init) => {
    const url = new URL(String(input));
    const headers = new Headers(init?.headers);
    assert.equal(url.origin, origin);
    calls.push(url.pathname);
    if (url.pathname === '/auth/v1/user') {
      assert.equal(headers.get('authorization'), 'Bearer customer-jwt');
      assert.equal(headers.get('apikey'), values.SUPABASE_ANON_KEY);
      return Response.json({ id: userId }, { status: authStatus });
    }
    assert.equal(url.pathname, '/rest/v1/rpc/place_staging_test_order_v1');
    assert.equal(init?.method, 'POST');
    assert.equal(headers.get('authorization'), `Bearer ${values.SUPABASE_SERVICE_ROLE_KEY}`);
    assert.deepEqual(JSON.parse(String(init?.body)), { p_user_id: userId, p_reservation_id: reservationId });
    return orderResponse();
  };
  return { handle: stagingCheckoutHandler(config, fetcher), calls };
}

test('the test checkout requires the exact staging project and explicit opt-in', async () => {
  assert.ok(config);
  for (const [key, value] of [
    ['SUPABASE_URL', 'https://another-project.supabase.co'],
    ['SUPABASE_URL', `${origin}.example.invalid`],
    ['ZOOGET_ENABLE_STAGING_TEST_CHECKOUT', 'true'],
    ['SUPABASE_SERVICE_ROLE_KEY', '']
  ]) {
    const invalid = stagingCheckoutConfig((name) => name === key ? value : values[name]);
    assert.equal(invalid, null);
    const response = await stagingCheckoutHandler(invalid, () => { throw new Error('Unexpected request'); })(request());
    assert.equal(response.status, 503);
    assert.deepEqual(await response.json(), { code: 'payment_disabled' });
  }
});

test('the caller cannot supply a replacement user, price or oversized payload', async () => {
  const f = fixture();
  assert.equal((await f.handle(request({ reservationId, userId }))).status, 400);
  assert.equal((await f.handle(request({ reservationId, amountPaise: 1 }))).status, 400);
  assert.equal((await f.handle(request({ reservationId: 'x'.repeat(1025) }))).status, 413);
  assert.deepEqual(f.calls, []);
});

test('the function authenticates before it calls the order RPC', async () => {
  const f = fixture(() => { throw new Error('Unexpected RPC'); }, 401);
  assert.equal((await f.handle(request({ reservationId }, ''))).status, 401);
  assert.equal((await f.handle(request())).status, 401);
  assert.deepEqual(f.calls, ['/auth/v1/user']);
});

test('uses the authenticated owner and authoritative order response for the simulated order', async () => {
  const f = fixture();
  const result = await f.handle(request({ reservationId: reservationId.toUpperCase() }));
  assert.equal(result.status, 200);
  assert.equal(result.headers.get('cache-control'), 'no-store');
  assert.deepEqual(await result.json(), { reservationId, orderId, amountPaise: 8600, currency: 'INR', test: true });
  assert.deepEqual(f.calls, ['/auth/v1/user', '/rest/v1/rpc/place_staging_test_order_v1']);
});

test('reports allowlist denial and definitive reservation failures without leaking database errors', async () => {
  for (const [message, status, code] of [
    ['forbidden', 403, 'forbidden'],
    ['checkout_closed', 409, 'checkout_closed'],
    ['outside_zone', 409, 'outside_zone'],
    ['payment_conflict', 409, 'payment_conflict'],
    ['reservation_expired', 409, 'reservation_expired'],
    ['stock_unavailable', 409, 'stock_unavailable'],
    ['payment_amount_below_minimum', 409, 'payment_amount_below_minimum'],
    ['unexpected database text', 503, 'payment_pending']
  ] as const) {
    const f = fixture(() => Response.json({ code: 'P0001', message }, { status: 400 }));
    const response = await f.handle(request());
    assert.equal(response.status, status);
    assert.deepEqual(await response.json(), { code });
  }
});

test('ambiguous or malformed upstream replies never confirm an order to the client', async () => {
  for (const row of [null, { ...order, reservation_id: orderId }, { ...order, amount_paise: 1 }, { ...order, order_id: null }]) {
    const f = fixture(() => Response.json([row]));
    const response = await f.handle(request());
    assert.equal(response.status, 503);
    assert.deepEqual(await response.json(), { code: 'payment_pending' });
  }
  const timeout = fixture(() => { throw new Error('Lost response'); });
  const response = await timeout.handle(request());
  assert.equal(response.status, 503);
  assert.deepEqual(await response.json(), { code: 'payment_pending' });
});
