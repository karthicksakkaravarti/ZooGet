import assert from 'node:assert/strict';
import test from 'node:test';
import { itemRefundConfig, itemRefundHandler } from '../_shared/item-refund.ts';
import { zooGetStagingOrigin } from '../_shared/payment-http.ts';

const orderId = '950c6bc1-6ab4-403d-b832-561ca1942874';
const actorId = '4052ade7-60af-4a56-888c-0b7d92333c29';
const requestId = '93d9829f-9cfe-44b3-882a-43704d9e8603';
const refundId = '43df77ea-ec6c-40f8-90f0-1880e11ce323';
const productId = '6ec39910-9b62-4955-82e6-19ea433c9d72';
const paymentId = 'pay_ItemFixture';
const receipt = `ZG-I-${refundId.replaceAll('-', '')}`;
const providerId = 'rfnd_ItemFixture';
const amount = 1500;
const env: Record<string, string> = {
  SUPABASE_URL: zooGetStagingOrigin, SUPABASE_ANON_KEY: 'local-fixture-publishable',
  SUPABASE_SERVICE_ROLE_KEY: 'local-fixture-service-role', ZOOGET_ENABLE_RAZORPAY_TEST_PAYMENTS: '1',
  ZOOGET_ENABLE_RAZORPAY_TEST_REFUNDS: '1', ZOOGET_ENABLE_RAZORPAY_TEST_ITEM_REFUNDS: '1',
  RAZORPAY_TEST_KEY_ID: 'rzp_test_fixture', RAZORPAY_TEST_KEY_SECRET: 'refund-fixture-secret',
  RAZORPAY_TEST_WEBHOOK_SECRET: 'webhook-fixture-secret'
};
const config = itemRefundConfig(key => env[key]);
const selection = { productId, quantity: 1, reason: 'damaged' };

function request(action = 'refund', override: Record<string, unknown> = {}, token = 'staff-token') {
  return new Request(`${zooGetStagingOrigin}/functions/v1/staging-item-refund`, {
    method: 'POST', headers: token ? { Authorization: `Bearer ${token}` } : {},
    body: JSON.stringify({ action, orderId, requestId, ...(action === 'refund' ? selection : {}), ...override })
  });
}

type Status = 'pending' | 'processed' | 'failed';
const priorRefund = {
  id: 'rfnd_PriorFixture', entity: 'refund', amount: 1000, currency: 'INR',
  payment_id: paymentId, receipt: 'earlier-receipt', status: 'processed'
};

function fixture(options: {
  claimError?: string;
  claimOverride?: Record<string, unknown>;
  providerOverride?: Record<string, unknown>;
  paymentOverride?: Record<string, unknown>;
  previous?: Record<string, unknown>[];
  status?: Status;
  lostResponse?: 'before' | 'after';
  dropFirstStore?: boolean;
  alreadyIssued?: boolean;
  paging?: boolean;
} = {}) {
  let claimed = false;
  let issued = options.alreadyIssued ?? false;
  let saved: Status | null = null;
  let providerStatus = options.status ?? 'processed';
  let providerReads = 0;
  let stores = 0;
  const posts: { header: string | null; payload: string }[] = [];

  function claim() {
    return [{
      refund_id: refundId, order_id: orderId, request_id: requestId, product_id: productId,
      quantity: 1, reason: 'damaged', status: saved ?? 'pending', amount_paise: amount,
      provider_payment_id: paymentId, provider_refund_id: saved ? providerId : null, refund_receipt: receipt,
      ...options.claimOverride
    }];
  }

  function provider() {
    return {
      id: providerId, entity: 'refund', amount, currency: 'INR', payment_id: paymentId, receipt,
      status: providerStatus, ...options.providerOverride
    };
  }

  const fetcher: typeof fetch = async (input, init) => {
    const url = new URL(String(input));
    const headers = new Headers(init?.headers);
    if (url.pathname === '/auth/v1/user') {
      assert.equal(url.origin, zooGetStagingOrigin);
      assert.equal(headers.get('apikey'), env.SUPABASE_ANON_KEY);
      if (headers.get('authorization') === 'Bearer staff-token') return Response.json({ id: actorId });
      return Response.json({}, { status: 401 });
    }
    if (url.pathname.startsWith('/rest/v1/rpc/')) {
      assert.equal(url.origin, zooGetStagingOrigin);
      assert.equal(headers.get('apikey'), env.SUPABASE_SERVICE_ROLE_KEY);
      assert.equal(headers.get('authorization'), `Bearer ${env.SUPABASE_SERVICE_ROLE_KEY}`);
      assert.equal(init?.redirect, 'error');
      const body = JSON.parse(String(init?.body));
      if (url.pathname.endsWith('/staging_hub_item_refund_v1')) {
        const isSubmit = body.p_product_id !== null;
        assert.deepEqual(body, {
          p_actor_id: actorId, p_order_id: orderId, p_request_id: requestId,
          p_product_id: isSubmit ? productId : null, p_quantity: isSubmit ? 1 : null,
          p_reason: isSubmit ? 'damaged' : null
        });
        if (options.claimError || (!isSubmit && !claimed)) {
          return Response.json({ code: 'P0001', message: options.claimError ?? 'refund_not_found' }, { status: 400 });
        }
        claimed = true;
        return Response.json(claim());
      }
      assert.equal(url.pathname, '/rest/v1/rpc/record_staging_item_refund_v1');
      assert.deepEqual(body, {
        p_refund_id: refundId, p_provider_payment_id: paymentId, p_provider_refund_id: providerId,
        p_amount_paise: amount, p_status: providerStatus
      });
      stores++;
      if (stores === 1 && options.dropFirstStore) throw new Error('write-back connection lost');
      saved = providerStatus;
      return Response.json(claim());
    }
    assert.equal(claimed, true, 'provider access requires a durable admin claim');
    assert.equal(url.origin, 'https://api.razorpay.com');
    assert.equal(init?.redirect, 'error');
    assert.equal(headers.get('apikey'), null);
    assert.equal(headers.get('authorization'), `Basic ${btoa(`${env.RAZORPAY_TEST_KEY_ID}:${env.RAZORPAY_TEST_KEY_SECRET}`)}`);
    if (url.pathname === `/v1/payments/${paymentId}/refunds`) {
      providerReads++;
      assert.equal(url.searchParams.get('count'), '100');
      if (options.paging && url.searchParams.get('skip') === null) {
        return Response.json({ items: Array.from({ length: 100 }, (_, i) => ({
          ...priorRefund, id: `rfnd_Old${i}`, status: 'failed'
        })) });
      }
      assert.equal(url.searchParams.get('skip'), options.paging ? '100' : null);
      return Response.json({ items: [...(options.previous ?? []), ...(issued ? [provider()] : [])] });
    }
    if (url.pathname === `/v1/payments/${paymentId}`) {
      providerReads++;
      return Response.json({
        id: paymentId, entity: 'payment', status: 'captured', captured: true, currency: 'INR',
        amount: 4000, amount_refunded: 0, ...options.paymentOverride
      });
    }
    if (url.pathname === `/v1/payments/${paymentId}/refunds/${providerId}`) {
      providerReads++;
      return Response.json(provider());
    }
    assert.equal(url.pathname, `/v1/payments/${paymentId}/refund`);
    assert.equal(init?.method, 'POST');
    assert.equal(headers.get('X-Refund-Idempotency'), receipt);
    assert.deepEqual(JSON.parse(String(init?.body)), { amount, speed: 'normal', receipt });
    posts.push({ header: headers.get('X-Refund-Idempotency'), payload: String(init?.body) });
    if (posts.length === 1 && options.lostResponse === 'before') return Response.json({}, { status: 409 });
    issued = true;
    if (posts.length === 1 && options.lostResponse === 'after') throw new Error('provider response lost');
    return Response.json(provider());
  };
  return { handle: itemRefundHandler(config, fetcher), posts,
    counts: () => ({ providerReads, stores }), processed: () => { providerStatus = 'processed'; } };
}

function result(status: Status) {
  return { refundId, orderId, requestId, ...selection, status, amountPaise: amount };
}

test('item refund requires its own flag, both earlier flags, the stage origin and Test Mode', async () => {
  for (const override of [
    { ZOOGET_ENABLE_RAZORPAY_TEST_ITEM_REFUNDS: '0' }, { ZOOGET_ENABLE_RAZORPAY_TEST_REFUNDS: '0' },
    { ZOOGET_ENABLE_RAZORPAY_TEST_PAYMENTS: '0' }, { SUPABASE_URL: 'https://other.example.invalid' },
    { RAZORPAY_TEST_KEY_ID: 'rzp_live_fixture' }
  ]) {
    const values: Record<string, string> = { ...env, ...override };
    assert.equal(itemRefundConfig(key => values[key]), null);
  }
  const response = await itemRefundHandler(null, () => assert.fail('disabled handler contacted a server'))(request());
  assert.equal(response.status, 503);
  assert.deepEqual(await response.json(), { code: 'item_refund_disabled' });
});

test('the Edge authenticates staff and honors the database gate before provider access', async () => {
  const f = fixture();
  assert.equal((await f.handle(request('refund', {}, ''))).status, 401);
  assert.equal((await f.handle(request('refund', {}, 'invalid'))).status, 401);
  assert.equal((await f.handle(request('status'))).status, 404);
  for (const candidate of [
    request('refund', { amountPaise: 2000 }), request('refund', { reason: 'other' }),
    request('refund', { quantity: 0 }), request('refund', { quantity: 1.5 }), request('status', { productId })
  ]) {
    assert.equal((await f.handle(candidate)).status, 400);
  }
  assert.deepEqual(f.counts(), { providerReads: 0, stores: 0 });
  for (const [code, status] of [
    ['forbidden', 403], ['not_refundable', 409], ['request_conflict', 409], ['refund_in_progress', 409],
    ['refund_quantity_exceeded', 409], ['refund_amount_exceeded', 409], ['refund_amount_too_small', 409]
  ] as const) {
    const denied = fixture({ claimError: code });
    const response = await denied.handle(request());
    assert.equal(response.status, status);
    assert.deepEqual(await response.json(), { code });
    assert.equal(denied.posts.length, 0);
    assert.deepEqual(denied.counts(), { providerReads: 0, stores: 0 });
  }
});

test('subsequent partial refunds use the durable amount and accept earlier provider refunds', async () => {
  const f = fixture({ previous: [priorRefund], paymentOverride: { amount_refunded: 1000 } });
  const response = await f.handle(request('refund', { orderId: orderId.toUpperCase() }));
  assert.equal(response.status, 200);
  assert.deepEqual(await response.json(), result('processed'));
  assert.deepEqual(await (await f.handle(request('status'))).json(), result('processed'));
  assert.equal(f.posts.length, 1);
  assert.deepEqual(f.counts(), { providerReads: 2, stores: 1 });
});

test('the provider payment and all nonfailed refund records must leave enough balance', async () => {
  for (const options of [
    { paymentOverride: { amount_refunded: 3000 } },
    { previous: [{ ...priorRefund, status: 'pending', amount: 3000 }] },
    { previous: [{ ...priorRefund, payment_id: 'pay_OtherFixture' }] },
    { paymentOverride: { id: 'pay_OtherFixture' } },
    { paymentOverride: { status: 'authorized' } }
  ]) {
    const f = fixture(options);
    assert.deepEqual(await (await f.handle(request())).json(), result('pending'));
    assert.equal(f.posts.length, 0);
    assert.equal(f.counts().stores, 0);
  }
});

test('a lost submit or write-back recovers the first refund from its exact durable receipt', async () => {
  const f = fixture({ lostResponse: 'after', dropFirstStore: true, previous: [priorRefund] });
  assert.deepEqual(await (await f.handle(request())).json(), result('pending'));
  assert.deepEqual(await (await f.handle(request('status'))).json(), result('processed'));
  assert.equal(f.posts.length, 1);
  assert.equal(f.counts().stores, 2);
});

test('an ambiguous attempt can resend the same provider request with the same idempotency key', async () => {
  const f = fixture({ lostResponse: 'before' });
  assert.deepEqual(await (await f.handle(request())).json(), result('pending'));
  assert.deepEqual(await (await f.handle(request('status'))).json(), result('processed'));
  assert.equal(f.posts.length, 2);
  assert.deepEqual(f.posts[0], f.posts[1]);
});

test('the refund lookup can find a receipt beyond the first provider results page', async () => {
  const f = fixture({ alreadyIssued: true, paging: true });
  assert.deepEqual(await (await f.handle(request())).json(), result('processed'));
  assert.equal(f.posts.length, 0);
  assert.deepEqual(f.counts(), { providerReads: 2, stores: 1 });
});

test('known refund IDs are polled until processed and provider failures are retained', async () => {
  const f = fixture({ status: 'pending' });
  assert.deepEqual(await (await f.handle(request())).json(), result('pending'));
  f.processed();
  assert.deepEqual(await (await f.handle(request('status'))).json(), result('processed'));
  assert.equal(f.posts.length, 1);
  assert.deepEqual(f.counts(), { providerReads: 3, stores: 2 });
  const failed = fixture({ status: 'failed' });
  assert.deepEqual(await (await failed.handle(request())).json(), result('failed'));
  assert.deepEqual(await (await failed.handle(request('status'))).json(), result('failed'));
  assert.equal(failed.posts.length, 1);
  assert.equal(failed.counts().stores, 1);
});

test('incorrect identifiers, amount, refund receipt or currency never advance the ledger', async () => {
  for (const providerOverride of [
    { payment_id: 'pay_AnotherFixture' }, { receipt: 'another-receipt' }, { amount: amount + 1 },
    { currency: 'USD' }, { status: 'unknown' }
  ]) {
    const f = fixture({ providerOverride });
    assert.deepEqual(await (await f.handle(request())).json(), result('pending'));
    assert.equal(f.counts().stores, 0);
  }
  for (const claimOverride of [{ refund_receipt: 'ZG-I-other' }, { amount_paise: 99 }, { quantity: 2 }]) {
    const f = fixture({ claimOverride });
    const response = await f.handle(request());
    assert.equal(response.status, 503);
    assert.deepEqual(await response.json(), { code: 'refund_pending' });
    assert.deepEqual(f.counts(), { providerReads: 0, stores: 0 });
  }
});
