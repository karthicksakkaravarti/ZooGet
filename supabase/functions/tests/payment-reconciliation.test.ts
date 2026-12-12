import assert from 'node:assert/strict';
import test from 'node:test';
import { reconciliationConfig, reconciliationHandler } from '../_shared/payment-reconciliation.ts';
import { zooGetStagingOrigin } from '../_shared/payment-http.ts';

const caseId = '40f2d0b0-ac67-4231-b23d-03bcfc44723e';
const actorId = '91664040-a897-4033-880c-96a62a49f739';
const paymentId = 'pay_ReconciliationFixture';
const orderId = 'order_ReconciliationFixture';
const amountPaise = 30000;
const env: Record<string, string> = {
  SUPABASE_URL: zooGetStagingOrigin, SUPABASE_ANON_KEY: 'reconciliation-fixture-publishable',
  SUPABASE_SERVICE_ROLE_KEY: 'reconciliation-fixture-service-role', ZOOGET_ENABLE_RAZORPAY_TEST_PAYMENTS: '1',
  ZOOGET_ENABLE_RAZORPAY_TEST_RECONCILIATION: '1', RAZORPAY_TEST_KEY_ID: 'rzp_test_reconciliationfixture',
  RAZORPAY_TEST_KEY_SECRET: 'reconciliation-fixture-secret', RAZORPAY_TEST_WEBHOOK_SECRET: 'webhook-fixture-secret'
};
const config = reconciliationConfig(key => env[key]);
assert.ok(config);

function request(body: Record<string, unknown> = { caseId }, token = 'admin-fixture') {
  return new Request(`${zooGetStagingOrigin}/functions/v1/staging-payment-reconciliation`, {
    method: 'POST', headers: token ? { Authorization: `Bearer ${token}` } : {}, body: JSON.stringify(body)
  });
}

function refund(suffix: string | number, amount = 300, status = 'processed') {
  return { refund_id: `rfnd_TestRefund${suffix}`, receipt: `ZG-I-Fixture${suffix}`, amount_paise: amount, status };
}

function providerRefund(audit: ReturnType<typeof refund>, overrides: Record<string, unknown> = {}) {
  return {
    id: audit.refund_id, entity: 'refund', amount: audit.amount_paise, currency: 'INR', payment_id: paymentId,
    receipt: audit.receipt, status: audit.status, ...overrides
  };
}

function fixture(options: {
  ledgerRefunds?: unknown[];
  providerRefunds?: ReturnType<typeof providerRefund>[];
  paymentOverrides?: Record<string, unknown>;
  ledgerOverrides?: Record<string, unknown>;
  noCase?: boolean;
  errorAt?: 'auth' | 'rpc' | 'payment' | 'refunds';
  missingPayment?: boolean;
} = {}) {
  const calls: string[] = [];
  const providerRefunds = options.providerRefunds ?? [];
  const refunded = providerRefunds.reduce((sum, row) => sum + (row.status === 'processed' ? row.amount : 0), 0);

  const fetcher: typeof fetch = async (input, init) => {
    const url = new URL(String(input));
    const headers = new Headers(init?.headers);
    assert.equal(init?.redirect, 'error');
    if (url.pathname === '/auth/v1/user') {
      calls.push('auth');
      assert.equal(url.origin, zooGetStagingOrigin);
      assert.equal(headers.get('apikey'), env.SUPABASE_ANON_KEY);
      if (options.errorAt === 'auth') throw new Error('temporary auth failure');
      if (headers.get('authorization') === 'Bearer invalid') return Response.json({}, { status: 401 });
      return Response.json({ id: headers.get('authorization') === 'Bearer admin-fixture' ? actorId : caseId });
    }
    if (url.pathname.startsWith('/rest/v1/rpc/')) {
      calls.push('rpc');
      assert.equal(url.origin, zooGetStagingOrigin);
      assert.equal(url.pathname, '/rest/v1/rpc/staging_reconciliation_capture_v1');
      assert.equal(init?.method, 'POST');
      assert.equal(headers.get('apikey'), env.SUPABASE_SERVICE_ROLE_KEY);
      assert.equal(headers.get('authorization'), `Bearer ${env.SUPABASE_SERVICE_ROLE_KEY}`);
      if (options.errorAt === 'rpc') throw new Error('temporary database failure');
      const { p_actor_id } = JSON.parse(String(init?.body));
      assert.deepEqual(JSON.parse(String(init?.body)), { p_actor_id, p_case_id: caseId });
      if (p_actor_id !== actorId) return Response.json({ code: 'P0001', message: 'forbidden' }, { status: 400 });
      if (options.noCase) return Response.json([]);
      return Response.json([{
        case_id: caseId, provider_payment_id: paymentId, provider_order_id: orderId, amount_paise: amountPaise,
        currency: 'INR', refunds: options.ledgerRefunds ?? [], ...options.ledgerOverrides
      }]);
    }
    assert.equal(url.origin, 'https://api.razorpay.com');
    assert.equal(init?.method, 'GET');
    assert.equal(init?.body, undefined);
    assert.equal(headers.get('apikey'), null);
    assert.equal(headers.get('authorization'),
      `Basic ${btoa(`${env.RAZORPAY_TEST_KEY_ID}:${env.RAZORPAY_TEST_KEY_SECRET}`)}`);
    if (url.pathname === `/v1/payments/${paymentId}`) {
      calls.push('payment');
      assert.equal(url.search, '');
      if (options.errorAt === 'payment') throw new Error('temporary provider failure');
      if (options.missingPayment) {
        return Response.json({ error: { code: 'BAD_REQUEST_ERROR', description: 'The id provided does not exist' } },
          { status: 400 });
      }
      return Response.json({
        id: paymentId, order_id: orderId, entity: 'payment', currency: 'INR', status: 'captured', captured: true,
        amount: amountPaise, amount_refunded: refunded, contact: 'fixture-private', ...options.paymentOverrides
      });
    }
    assert.equal(url.pathname, `/v1/payments/${paymentId}/refunds`);
    assert.equal(url.searchParams.get('count'), '100');
    const offset = Number(url.searchParams.get('skip'));
    calls.push(`refunds-${offset}`);
    if (options.errorAt === 'refunds') return Response.json({ error: 'temporary failure' }, { status: 503 });
    return Response.json({ items: providerRefunds.slice(offset, offset + 100) });
  };
  return { handle: reconciliationHandler(config, fetcher), calls };
}

async function assertResult(response: Response, status: string) {
  assert.equal(response.status, 200);
  assert.equal(response.headers.get('cache-control'), 'no-store');
  const data = await response.json();
  assert.equal(typeof data.checkedAt, 'string');
  assert.equal(new Date(data.checkedAt).toISOString(), data.checkedAt);
  assert.deepEqual(data, { caseId, status, checkedAt: data.checkedAt });
}

test('reconciliation requires the staging project, both opt-ins and Test Mode credentials', async () => {
  for (const [key, value] of [
    ['ZOOGET_ENABLE_RAZORPAY_TEST_RECONCILIATION', '0'], ['ZOOGET_ENABLE_RAZORPAY_TEST_PAYMENTS', '0'],
    ['SUPABASE_URL', `${zooGetStagingOrigin}.example`], ['RAZORPAY_TEST_KEY_ID', 'rzp_live_fixture'],
    ['RAZORPAY_TEST_KEY_SECRET', '']
  ]) {
    assert.equal(reconciliationConfig(name => name === key ? value : env[name]), null, key);
  }
  for (const disabled of [null, { ...config, databaseUrl: 'https://other.example' },
    { ...config, razorpay: { ...config.razorpay, keyId: 'rzp_live_fixture' } }]) {
    const response = await reconciliationHandler(disabled, async () => { assert.fail('network called'); })(request());
    assert.equal(response.status, 503);
    assert.deepEqual(await response.json(), { code: 'reconciliation_disabled' });
  }
});

test('provider access requires a narrow request, valid sign-in and an authorized Razorpay Test Mode case', async () => {
  const f = fixture();
  assert.equal((await f.handle(request({ caseId, providerPaymentId: paymentId }))).status, 400);
  assert.equal((await f.handle(request({ caseId: 'x'.repeat(1200) }))).status, 413);
  assert.equal((await f.handle(request({ caseId }, ''))).status, 401);
  assert.deepEqual(f.calls, []);
  assert.equal((await f.handle(request({ caseId }, 'invalid'))).status, 401);
  const forbidden = await f.handle(request({ caseId }, 'buyer'));
  assert.equal(forbidden.status, 403);
  assert.deepEqual(await forbidden.json(), { code: 'forbidden' });
  assert.deepEqual(f.calls, ['auth', 'auth', 'rpc']);
  const missing = fixture({ noCase: true });
  const response = await missing.handle(request());
  assert.equal(response.status, 404);
  assert.deepEqual(await response.json(), { code: 'reconciliation_not_found' });
  assert.deepEqual(missing.calls, ['auth', 'rpc']);
  const poisoned = fixture({ ledgerOverrides: { provider_payment_id: 'pay_a/../../refund' } });
  assert.equal((await poisoned.handle(request())).status, 503);
  assert.deepEqual(poisoned.calls, ['auth', 'rpc']);
});

test('matches every Razorpay refund page against ledger identities and returns only the result', async () => {
  const audits = Array.from({ length: 101 }, (_, index) => refund(index, 100));
  const f = fixture({ ledgerRefunds: audits, providerRefunds: audits.map(audit => providerRefund(audit)) });
  await assertResult(await f.handle(request({ caseId: caseId.toUpperCase() })), 'matched');
  assert.deepEqual(f.calls, ['auth', 'rpc', 'payment', 'refunds-0', 'refunds-100']);

  const refunded = refund('Full', amountPaise);
  const full = fixture({ ledgerRefunds: [refunded], providerRefunds: [providerRefund(refunded)],
    paymentOverrides: { status: 'refunded' } });
  await assertResult(await full.handle(request()), 'matched');
});

test('pending and failed refunds stay in review, including an exact receipt awaiting local write-back', async () => {
  const pending = refund('Pending', 300, 'pending');
  const failed = refund('Failed', 300, 'failed');
  for (const providerRefunds of [[], [providerRefund(pending, { status: 'pending' })], [providerRefund(pending, { status: 'processed' })]]) {
    const f = fixture({ ledgerRefunds: [{ ...pending, refund_id: null }], providerRefunds });
    await assertResult(await f.handle(request()), 'needs_review');
  }
  const f = fixture({ ledgerRefunds: [failed], providerRefunds: [providerRefund(failed)] });
  await assertResult(await f.handle(request()), 'needs_review');
});

test('missing provider captures and inconsistent refund evidence are explicit mismatches', async () => {
  const stored = refund('Different');
  const correctlyRefunded = [providerRefund(stored)];
  for (const options of [
    { missingPayment: true },
    { paymentOverrides: { captured: false } },
    { paymentOverrides: { order_id: 'order_Another' } },
    { ledgerRefunds: [stored], providerRefunds: [] },
    { ledgerRefunds: [stored], providerRefunds: [providerRefund(stored, { receipt: null })] },
    { ledgerRefunds: [stored], providerRefunds: [providerRefund(stored, { id: 'rfnd_Different' })] },
    { ledgerRefunds: [stored], providerRefunds: [providerRefund(stored, { status: 'pending' })] },
    { ledgerRefunds: [stored], providerRefunds: [providerRefund(stored, { amount: 299 })] },
    { ledgerRefunds: [stored], providerRefunds: correctlyRefunded, paymentOverrides: { amount_refunded: 0 } },
    { providerRefunds: correctlyRefunded }
  ]) {
    await assertResult(await fixture(options).handle(request()), 'mismatch');
  }
});

test('uncertain dependency responses fail closed without disclosing backend data', async () => {
  for (const errorAt of ['auth', 'rpc', 'payment', 'refunds'] as const) {
    const response = await fixture({ errorAt }).handle(request());
    assert.equal(response.status, 503);
    assert.deepEqual(await response.json(), { code: 'reconciliation_unavailable' });
  }
});
