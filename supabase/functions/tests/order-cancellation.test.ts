import assert from 'node:assert/strict';
import test from 'node:test';
import { cancellationConfig, orderCancellationHandler } from '../_shared/order-cancellation.ts';
import { zooGetStagingOrigin } from '../_shared/payment-http.ts';

const orderId = '950c6bc1-6ab4-403d-b832-561ca1942874';
const userId = '4052ade7-60af-4a56-888c-0b7d92333c29';
const otherUserId = 'c135f02c-0aeb-4190-93ee-3bc77038b6b1';
const paymentId = 'pay_CancellationFixture';
const refundId = 'rfnd_CancellationFixture';
const amount = 2500;
const receipt = `ZG-C-${orderId.replaceAll('-', '')}`;
const env: Record<string, string> = {
  SUPABASE_URL: zooGetStagingOrigin, SUPABASE_ANON_KEY: 'local-fixture-publishable',
  SUPABASE_SERVICE_ROLE_KEY: 'local-fixture-service-role', ZOOGET_ENABLE_RAZORPAY_TEST_PAYMENTS: '1',
  ZOOGET_ENABLE_RAZORPAY_TEST_REFUNDS: '1', RAZORPAY_TEST_KEY_ID: 'rzp_test_fixture',
  RAZORPAY_TEST_KEY_SECRET: 'refund-fixture-secret', RAZORPAY_TEST_WEBHOOK_SECRET: 'webhook-fixture-secret'
};
const config = cancellationConfig(name => env[name]);

function request(action = 'cancel', order = orderId, token = 'owner-token', override = {}) {
  return new Request(`${zooGetStagingOrigin}/functions/v1/staging-order-cancellation`, {
    method: 'POST', headers: token ? { Authorization: `Bearer ${token}` } : {},
    body: JSON.stringify({ action, orderId: order, ...override })
  });
}

function fixture(options: {
  cancellationError?: 'forbidden' | 'not_cancellable';
  synthetic?: boolean;
  refundStatus?: 'pending' | 'processed' | 'failed';
  lostFirstPost?: 'before-acceptance' | 'after-acceptance';
  malformed?: Record<string, unknown>;
  unrelatedRefund?: boolean;
} = {}) {
  let cancelled = false;
  let recordedRefund: { id: string; status: string } | null = null;
  let realRefund = false;
  let providerStatus = options.refundStatus ?? 'processed';
  let saved = 0;
  let providerReads = 0;
  const posts: { key: string | null; body: string | null }[] = [];

  function dbResult() {
    return [{
      order_id: orderId, refund_status: options.synthetic ? 'not_required' : recordedRefund?.status ?? 'pending',
      refund_amount_paise: options.synthetic ? 0 : amount, provider_payment_id: options.synthetic ? null : paymentId,
      provider_refund_id: recordedRefund?.id ?? null, refund_receipt: options.synthetic ? null : receipt
    }];
  }

  function providerResult() {
    return { id: refundId, entity: 'refund', payment_id: paymentId, amount, currency: 'INR',
      receipt, status: providerStatus, ...options.malformed };
  }

  const fetcher: typeof fetch = async (input, init) => {
    const url = new URL(String(input));
    const headers = new Headers(init?.headers);
    if (url.pathname === '/auth/v1/user') {
      assert.equal(url.origin, zooGetStagingOrigin);
      assert.equal(headers.get('apikey'), env.SUPABASE_ANON_KEY);
      if (headers.get('authorization') === 'Bearer owner-token') return Response.json({ id: userId });
      if (headers.get('authorization') === 'Bearer other-token') return Response.json({ id: otherUserId });
      return Response.json({}, { status: 401 });
    }
    if (url.pathname.startsWith('/rest/v1/rpc/')) {
      assert.equal(url.origin, zooGetStagingOrigin);
      assert.equal(headers.get('authorization'), `Bearer ${env.SUPABASE_SERVICE_ROLE_KEY}`);
      assert.equal(init?.redirect, 'error');
      const body = JSON.parse(String(init?.body));
      if (url.pathname.endsWith('/staging_order_cancellation_v1')) {
        if (body.p_order_id !== orderId || body.p_user_id !== userId) return Response.json([]);
        if (options.cancellationError) {
          return Response.json({ code: 'P0001', message: options.cancellationError }, { status: 400 });
        }
        if (body.p_cancel) cancelled = true;
        if (!cancelled) return Response.json({ code: 'P0001', message: 'not_cancelled' }, { status: 400 });
        return Response.json(dbResult());
      }
      assert.equal(url.pathname, '/rest/v1/rpc/record_staging_order_refund_v1');
      assert.deepEqual(body, { p_order_id: orderId, p_provider_payment_id: paymentId,
        p_provider_refund_id: refundId, p_refund_amount_paise: amount, p_refund_status: providerStatus });
      assert.equal(cancelled, true);
      saved++;
      recordedRefund = { id: refundId, status: providerStatus };
      return Response.json(dbResult());
    }
    assert.equal(cancelled, true, 'no gateway call before durable owner cancellation');
    assert.equal(url.origin, 'https://api.razorpay.com');
    assert.equal(headers.get('authorization'), `Basic ${btoa(`${env.RAZORPAY_TEST_KEY_ID}:${env.RAZORPAY_TEST_KEY_SECRET}`)}`);
    assert.equal(headers.get('apikey'), null);
    assert.equal(init?.redirect, 'error');
    if (url.pathname === `/v1/payments/${paymentId}/refunds`) {
      providerReads++;
      if (options.unrelatedRefund) return Response.json({ items: [{ ...providerResult(), receipt: 'external-refund' }] });
      return Response.json({ items: realRefund ? [providerResult()] : [] });
    }
    if (url.pathname === `/v1/payments/${paymentId}/refunds/${refundId}`) {
      providerReads++;
      return Response.json(providerResult());
    }
    assert.equal(url.pathname, `/v1/payments/${paymentId}/refund`);
    assert.equal(init?.method, 'POST');
    posts.push({ key: headers.get('X-Refund-Idempotency'), body: String(init?.body) });
    assert.equal(posts.at(-1)?.key, receipt);
    assert.deepEqual(JSON.parse(String(init?.body)), { amount, speed: 'normal', receipt });
    if (posts.length === 1 && options.lostFirstPost === 'before-acceptance') {
      return Response.json({}, { status: 409 });
    }
    realRefund = true;
    if (posts.length === 1 && options.lostFirstPost === 'after-acceptance') throw new Error('response lost');
    return Response.json(providerResult());
  };
  return {
    handle: orderCancellationHandler(config, fetcher), posts,
    counts: () => ({ saved, providerReads }), setProcessed: () => { providerStatus = 'processed'; }
  };
}

function result(refundStatus: string, refundAmountPaise = amount) {
  return { orderId, status: 'cancelled', refundStatus, refundAmountPaise };
}

test('refund cancellation requires its own opt-in, the staging origin and test credentials', async () => {
  for (const override of [
    { ZOOGET_ENABLE_RAZORPAY_TEST_REFUNDS: '0' }, { SUPABASE_URL: 'https://other.example.invalid' },
    { RAZORPAY_TEST_KEY_ID: 'rzp_live_fixture' }, { ZOOGET_ENABLE_RAZORPAY_TEST_PAYMENTS: '0' }
  ]) {
    const values: Record<string, string> = { ...env, ...override };
    const disabled = cancellationConfig(name => values[name]);
    assert.equal(disabled, null);
    const response = await orderCancellationHandler(disabled, () => assert.fail('disabled config contacted a server'))(request());
    assert.equal(response.status, 503);
  }
});

test('only an authenticated owner of a cancellable order can reach the refund provider', async () => {
  const f = fixture();
  assert.equal((await f.handle(request('cancel', orderId, ''))).status, 401);
  assert.equal((await f.handle(request('cancel', orderId, 'invalid'))).status, 401);
  assert.equal((await f.handle(request('cancel', orderId, 'other-token'))).status, 404);
  assert.equal((await f.handle(request('status'))).status, 409);
  assert.equal((await f.handle(request('cancel', orderId, 'owner-token', { amountPaise: 1 }))).status, 400);
  for (const cancellationError of ['forbidden', 'not_cancellable'] as const) {
    const denied = fixture({ cancellationError });
    const response = await denied.handle(request());
    assert.equal(response.status, cancellationError === 'forbidden' ? 403 : 409);
    assert.deepEqual(await response.json(), { code: cancellationError });
    assert.equal(denied.posts.length, 0);
    assert.equal(denied.counts().providerReads, 0);
  }
  assert.equal(f.posts.length, 0);
  assert.equal(f.counts().providerReads, 0);
});

test('a no-charge order cancels without contacting Razorpay', async () => {
  const f = fixture({ synthetic: true });
  assert.deepEqual(await (await f.handle(request())).json(), result('not_required', 0));
  assert.deepEqual(await (await f.handle(request('status'))).json(), result('not_required', 0));
  assert.deepEqual(f.counts(), { saved: 0, providerReads: 0 });
  assert.equal(f.posts.length, 0);
});

test('an incomplete refund is refreshed by verified provider ID until processed', async () => {
  const f = fixture({ refundStatus: 'pending' });
  assert.deepEqual(await (await f.handle(request())).json(), result('pending'));
  f.setProcessed();
  assert.deepEqual(await (await f.handle(request('status'))).json(), result('processed'));
  assert.deepEqual(await (await f.handle(request())).json(), result('processed'));
  assert.equal(f.posts.length, 1);
  assert.deepEqual(f.counts(), { saved: 2, providerReads: 2 });
});

test('a provider failure with a verified refund ID is reported without starting a new refund', async () => {
  const f = fixture({ refundStatus: 'failed' });
  assert.deepEqual(await (await f.handle(request())).json(), result('failed'));
  assert.deepEqual(await (await f.handle(request('status'))).json(), result('failed'));
  assert.equal(f.posts.length, 1);
  assert.equal(f.counts().saved, 1);
});

test('a conflicting or interrupted request retries the identical stored receipt and amount', async () => {
  const f = fixture({ lostFirstPost: 'before-acceptance' });
  assert.deepEqual(await (await f.handle(request())).json(), result('pending'));
  assert.deepEqual(await (await f.handle(request('status'))).json(), result('processed'));
  assert.equal(f.posts.length, 2);
  assert.deepEqual(f.posts[0], f.posts[1]);
  assert.equal(f.counts().saved, 1);
});

test('a refund with a lost provider response is recovered by receipt instead of being created twice', async () => {
  const f = fixture({ lostFirstPost: 'after-acceptance' });
  assert.deepEqual(await (await f.handle(request())).json(), result('processed'));
  assert.equal(f.posts.length, 1);
  assert.deepEqual(f.counts(), { saved: 1, providerReads: 2 });
});

test('provider mismatch or an unrelated refund leaves the cancellation pending for review', async () => {
  for (const malformed of [
    { payment_id: 'pay_Unrelated' }, { id: 'pay_WrongType' }, { entity: 'payment' }, { amount: amount + 1 },
    { currency: 'USD' }, { receipt: 'wrong-refund-receipt' }, { status: 'unknown' }
  ]) {
    const f = fixture({ malformed });
    assert.deepEqual(await (await f.handle(request())).json(), result('pending'));
    assert.equal(f.counts().saved, 0);
  }
  const f = fixture({ unrelatedRefund: true });
  assert.deepEqual(await (await f.handle(request())).json(), result('pending'));
  assert.equal(f.posts.length, 0);
  assert.equal(f.counts().saved, 0);
});
