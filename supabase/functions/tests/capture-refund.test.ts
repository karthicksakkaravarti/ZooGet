import assert from 'node:assert/strict';
import test from 'node:test';
import { captureRefundConfig, captureRefundHandler } from '../_shared/capture-refund.ts';
import { zooGetStagingOrigin } from '../_shared/payment-http.ts';
import type { ProviderRefundStatus } from '../_shared/razorpay-refund.ts';

const caseId = '63a29659-ddf3-457f-96d3-a6633a566130';
const actorId = '0b12a379-27d8-4042-b46f-4922a6198f80';
const paymentId = 'pay_CaptureFixture';
const refundId = 'rfnd_CaptureFixture';
const receipt = `ZG-L-${caseId.replaceAll('-', '')}`;
const amountPaise = 23900;
const env: Record<string, string> = {
  SUPABASE_URL: zooGetStagingOrigin, SUPABASE_ANON_KEY: 'capture-fixture-publishable',
  SUPABASE_SERVICE_ROLE_KEY: 'capture-fixture-service-role',
  ZOOGET_ENABLE_RAZORPAY_TEST_PAYMENTS: '1', ZOOGET_ENABLE_RAZORPAY_TEST_REFUNDS: '1',
  ZOOGET_ENABLE_RAZORPAY_TEST_CAPTURE_REFUNDS: '1', RAZORPAY_TEST_KEY_ID: 'rzp_test_capturefixture',
  RAZORPAY_TEST_KEY_SECRET: 'refund-fixture-secret', RAZORPAY_TEST_WEBHOOK_SECRET: 'webhook-fixture-secret'
};
const config = captureRefundConfig(key => env[key]);
assert.ok(config);

function request(action = 'refund', overrides: Record<string, unknown> = {}, token = 'admin-fixture') {
  return new Request(`${zooGetStagingOrigin}/functions/v1/staging-capture-refund`, {
    method: 'POST', headers: token ? { Authorization: `Bearer ${token}` } : {},
    body: JSON.stringify({ action, caseId, ...overrides })
  });
}

function result(status: ProviderRefundStatus) {
  return { caseId, status, amountPaise };
}

function fixture(options: {
  ineligible?: boolean;
  rowOverrides?: Record<string, unknown>;
  providerOverrides?: Record<string, unknown>;
  unrelatedRefund?: boolean;
  loseProviderResponse?: boolean;
  loseWriteBack?: boolean;
  status?: ProviderRefundStatus;
} = {}) {
  let claimed = false;
  let created = false;
  let stored: ProviderRefundStatus | null = null;
  let providerStatus = options.status ?? 'processed';
  const calls: string[] = [];

  function providerRefund() {
    return {
      id: refundId, entity: 'refund', amount: amountPaise, currency: 'INR',
      payment_id: paymentId, receipt, status: providerStatus, ...options.providerOverrides
    };
  }

  function row() {
    return [{
      case_id: caseId, amount_paise: amountPaise, status: stored ?? 'pending',
      provider_payment_id: paymentId, provider_refund_id: stored ? refundId : null, refund_receipt: receipt,
      ...options.rowOverrides
    }];
  }

  function rejectClaim(message: string) {
    return Response.json({ code: 'P0001', message }, { status: 400 });
  }

  const fetcher: typeof fetch = async (input, init) => {
    const url = new URL(String(input));
    const headers = new Headers(init?.headers);
    assert.equal(init?.redirect, 'error');
    if (url.pathname === '/auth/v1/user') {
      calls.push('auth');
      assert.equal(url.origin, zooGetStagingOrigin);
      assert.equal(headers.get('apikey'), env.SUPABASE_ANON_KEY);
      if (headers.get('authorization') === 'Bearer invalid') return Response.json({}, { status: 401 });
      return Response.json({ id: headers.get('authorization') === 'Bearer admin-fixture' ? actorId : caseId });
    }
    if (url.pathname.startsWith('/rest/v1/rpc/')) {
      assert.equal(url.origin, zooGetStagingOrigin);
      assert.equal(init?.method, 'POST');
      assert.equal(headers.get('apikey'), env.SUPABASE_SERVICE_ROLE_KEY);
      assert.equal(headers.get('authorization'), `Bearer ${env.SUPABASE_SERVICE_ROLE_KEY}`);
      const body = JSON.parse(String(init?.body));
      if (url.pathname.endsWith('/staging_capture_refund_v1')) {
        calls.push(body.p_start ? 'start' : 'status');
        if (body.p_actor_id === caseId) return rejectClaim('forbidden');
        assert.equal(typeof body.p_start, 'boolean');
        assert.deepEqual(body, { p_actor_id: actorId, p_case_id: caseId, p_start: body.p_start });
        if (options.ineligible) return Response.json([]);
        if (!body.p_start && !claimed) return rejectClaim('refund_not_started');
        claimed = true;
        return Response.json(row());
      }
      assert.equal(url.pathname, '/rest/v1/rpc/record_staging_capture_refund_v1');
      calls.push('save');
      assert.deepEqual(body, {
        p_case_id: caseId, p_provider_payment_id: paymentId, p_provider_refund_id: refundId,
        p_amount_paise: amountPaise, p_status: providerStatus
      });
      if (options.loseWriteBack && calls.filter(call => call === 'save').length === 1) {
        throw new Error('connection lost before persisting provider lookup');
      }
      stored = providerStatus;
      return Response.json(row());
    }
    assert.equal(claimed, true, 'provider access requires a durable admin claim');
    assert.equal(url.origin, 'https://api.razorpay.com');
    assert.equal(headers.get('apikey'), null);
    assert.equal(headers.get('authorization'),
      `Basic ${btoa(`${env.RAZORPAY_TEST_KEY_ID}:${env.RAZORPAY_TEST_KEY_SECRET}`)}`);
    if (url.pathname === `/v1/payments/${paymentId}/refunds`) {
      calls.push('list');
      assert.equal(url.search, '?count=100');
      const items = options.unrelatedRefund ? [{ ...providerRefund(), receipt: 'unrelated-receipt' }]
        : created ? [providerRefund()] : [];
      return Response.json({ items });
    }
    if (url.pathname === `/v1/payments/${paymentId}/refunds/${refundId}`) {
      calls.push('lookup');
      return Response.json(providerRefund());
    }
    assert.equal(url.pathname, `/v1/payments/${paymentId}/refund`);
    calls.push('refund');
    assert.equal(init?.method, 'POST');
    assert.equal(headers.get('X-Refund-Idempotency'), receipt);
    assert.deepEqual(JSON.parse(String(init?.body)), { amount: amountPaise, speed: 'normal', receipt });
    assert.equal(created, false);
    created = true;
    if (options.loseProviderResponse) throw new Error('refund accepted but response lost');
    return Response.json(providerRefund());
  };
  return { handle: captureRefundHandler(config, fetcher), calls,
    process: () => { providerStatus = 'processed'; } };
}

test('capture refunds require all test flags, the staging origin and Test Mode credentials', async () => {
  for (const [key, value] of [
    ['ZOOGET_ENABLE_RAZORPAY_TEST_CAPTURE_REFUNDS', '0'],
    ['ZOOGET_ENABLE_RAZORPAY_TEST_REFUNDS', '0'],
    ['ZOOGET_ENABLE_RAZORPAY_TEST_PAYMENTS', '0'],
    ['SUPABASE_URL', `${zooGetStagingOrigin}.other.example`],
    ['RAZORPAY_TEST_KEY_ID', 'rzp_live_fixture'],
    ['RAZORPAY_TEST_KEY_SECRET', ''],
    ['RAZORPAY_TEST_WEBHOOK_SECRET', '']
  ]) {
    assert.equal(captureRefundConfig(name => name === key ? value : env[name]), null, key);
  }
  for (const disabled of [
    null, { ...config, databaseUrl: 'https://other.example' },
    { ...config, razorpay: { ...config.razorpay, keyId: 'rzp_live_fixture' } }
  ]) {
    let fetchCount = 0;
    const response = await captureRefundHandler(disabled, async () => {
      fetchCount++;
      return Response.json({});
    })(request());
    assert.equal(response.status, 503);
    assert.deepEqual(await response.json(), { code: 'capture_refund_disabled' });
    assert.equal(fetchCount, 0);
  }
});

test('valid request and admin claim are required before provider access', async () => {
  const f = fixture();
  for (const invalid of [
    request('status', { amountPaise: 25000 }), request('refund', { caseId: 'pay_fixture' }),
    request('refund', { actorId }), request('other')
  ]) {
    assert.equal((await f.handle(invalid)).status, 400);
  }
  assert.equal((await f.handle(request('refund', {}, ''))).status, 401);
  assert.deepEqual(f.calls, []);
  assert.equal((await f.handle(request('refund', {}, 'invalid'))).status, 401);
  for (const [action, token, status, code] of [
    ['refund', 'customer-fixture', 403, 'forbidden'], ['status', 'customer-fixture', 403, 'forbidden'],
    ['status', 'admin-fixture', 409, 'refund_not_started']
  ] as const) {
    const response = await f.handle(request(action, {}, token));
    assert.equal(response.status, status);
    assert.deepEqual(await response.json(), { code });
  }
  assert.deepEqual(f.calls, ['auth', 'auth', 'start', 'auth', 'status', 'auth', 'status']);
  const missing = fixture({ ineligible: true });
  const response = await missing.handle(request());
  assert.equal(response.status, 404);
  assert.deepEqual(await response.json(), { code: 'refund_not_found' });
  assert.deepEqual(missing.calls, ['auth', 'start']);
});

test('full refund uses the claimed payment, amount and receipt, and returns only the admin view', async () => {
  const f = fixture();
  const response = await f.handle(request('refund', { caseId: caseId.toUpperCase() }));
  assert.equal(response.status, 200);
  assert.equal(response.headers.get('cache-control'), 'no-store');
  assert.deepEqual(await response.json(), result('processed'));
  assert.deepEqual(await (await f.handle(request())).json(), result('processed'));
  assert.deepEqual(await (await f.handle(request('status'))).json(), result('processed'));
  assert.deepEqual(f.calls, ['auth', 'start', 'list', 'refund', 'save', 'auth', 'start', 'auth', 'status']);
});

test('lost provider response and write-back recover from the same durable receipt', async () => {
  const f = fixture({ loseProviderResponse: true, loseWriteBack: true });
  assert.deepEqual(await (await f.handle(request())).json(), result('pending'));
  assert.deepEqual(await (await f.handle(request('status'))).json(), result('processed'));
  assert.deepEqual(f.calls, ['auth', 'start', 'list', 'refund', 'list', 'save', 'auth', 'status', 'list', 'save']);
});

test('status polls the known refund ID and a verified failure stays terminal', async () => {
  const pending = fixture({ status: 'pending' });
  assert.deepEqual(await (await pending.handle(request())).json(), result('pending'));
  pending.process();
  assert.deepEqual(await (await pending.handle(request('status'))).json(), result('processed'));
  assert.deepEqual(pending.calls, ['auth', 'start', 'list', 'refund', 'save', 'auth', 'status', 'lookup', 'save']);
  const failed = fixture({ status: 'failed' });
  assert.deepEqual(await (await failed.handle(request())).json(), result('failed'));
  assert.deepEqual(await (await failed.handle(request())).json(), result('failed'));
  assert.deepEqual(failed.calls, ['auth', 'start', 'list', 'refund', 'save', 'auth', 'start']);
});

test('inconsistent claims, unrelated refunds and mismatched provider responses never advance the ledger', async () => {
  for (const rowOverrides of [
    { case_id: actorId }, { refund_receipt: 'wrong-receipt' }, { amount_paise: 99 },
    { status: 'processed', provider_refund_id: null }
  ]) {
    const f = fixture({ rowOverrides });
    const response = await f.handle(request());
    assert.equal(response.status, 503);
    assert.deepEqual(await response.json(), { code: 'refund_pending' });
    assert.deepEqual(f.calls, ['auth', 'start']);
  }
  const prior = fixture({ unrelatedRefund: true });
  assert.deepEqual(await (await prior.handle(request())).json(), result('pending'));
  assert.deepEqual(prior.calls, ['auth', 'start', 'list']);
  for (const providerOverrides of [
    { amount: amountPaise + 1 }, { currency: 'USD' }, { payment_id: 'pay_AnotherFixture' },
    { receipt: 'wrong-receipt' }, { status: 'unexpected' }
  ]) {
    const f = fixture({ providerOverrides });
    assert.deepEqual(await (await f.handle(request())).json(), result('pending'));
    assert.deepEqual(f.calls, ['auth', 'start', 'list', 'refund']);
  }
});
