import assert from 'node:assert/strict';
import test from 'node:test';
import { pilotOrderCancellationConfig, pilotOrderCancellationHandler } from '../_shared/pilot-order-cancellation.ts';
import { zooGetStagingOrigin } from '../_shared/payment-http.ts';

const origin = 'https://abcdefghijklmnopqrst.supabase.co';
const orderId = '40000000-0000-4000-8000-000000000001';
const attemptId = '50000000-0000-4000-8000-000000000001';
const owner = '60000000-0000-4000-8000-000000000001';
const otherBuyer = '70000000-0000-4000-8000-000000000001';
const paymentId = 'pay_PilotFixture';
const providerOrderId = 'order_PilotFixture';
const refundId = 'rfnd_PilotFixture';
const receipt = `ZG-C-${attemptId.replaceAll('-', '')}`;
const cancelledAt = '2026-12-14T10:00:00.123456+00:00';
const amount = 9095;

const environment: Record<string, string> = {
  SUPABASE_URL: origin,
  ZOOGET_PILOT_RAZORPAY_SUPABASE_URL: origin,
  ZOOGET_ENABLE_RAZORPAY_PILOT_ORDER_CANCELLATIONS: '1',
  SUPABASE_PUBLISHABLE_KEYS: '{"default":"sb_publishable_fixture"}',
  SUPABASE_SECRET_KEYS: '{"default":"sb_secret_fixture"}',
  RAZORPAY_LIVE_KEY_ID: 'rzp_live_fixture',
  RAZORPAY_LIVE_KEY_SECRET: 'fixture-secret'
};

function configure(overrides: Record<string, string> = {}) {
  return pilotOrderCancellationConfig((name) => overrides[name] ?? environment[name]);
}

function request(action: string, fields: Record<string, unknown> = {}, token = 'owner-token') {
  return new Request('https://cancel.example.invalid', {
    method: 'POST', headers: token ? { Authorization: `Bearer ${token}` } : {},
    body: JSON.stringify({ action, orderId, ...fields })
  });
}

function publicCancellation(refundStatus: 'pending' | 'processed' | 'failed' | 'needs_review') {
  return { orderId, status: 'cancelled', cancelledAt, refundStatus, refundAmountPaise: amount };
}

type ProviderRefund = {
  id: string; entity: 'refund'; amount: number; currency: string; payment_id: string; receipt: string;
  status: 'pending' | 'processed' | 'failed';
};

function refund(): ProviderRefund {
  return { id: refundId, entity: 'refund', amount, currency: 'INR', payment_id: paymentId, receipt, status: 'pending' };
}

function error(code: string, message: string, status = 400) {
  return Response.json({ code, message }, { status });
}

function fixture() {
  const events: string[] = [];
  const posts: Array<{ body: unknown; key: string | null }> = [];
  const observations: Array<Record<string, unknown>> = [];
  const history: ProviderRefund[] = [];
  let initialPrepareCount = 0;
  let status = 'pending';
  let savedRefund: string | null = null;
  const controls = {
    allowCancel: true, revokeAtAuthorize: false, partialAmount: false, holdRefundVisibility: false,
    lostResponse: false, lostRecord: false, wrongProviderOrder: false, providerOutage: false, authorizationAmountChange: false,
    corruptReceipt: false, providerMalformed: false, reviewAtAuthorize: false
  };

  function row(shouldSubmit: boolean, amountPaise = amount) {
    return Response.json([{
      order_id: orderId, attempt_id: attemptId, cancelled_at: cancelledAt, refund_status: status, amount_paise: amountPaise,
      currency: 'INR', provider_payment_id: paymentId, provider_order_id: providerOrderId, provider_refund_id: savedRefund,
      refund_receipt: controls.corruptReceipt ? 'ZG-C-unexpected' : receipt, should_submit: shouldSubmit
    }]);
  }

  const fetcher: typeof fetch = async (input, options) => {
    const url = new URL(String(input));
    const headers = new Headers(options?.headers);
    assert.equal(options?.redirect, 'error');
    if (url.origin === origin && url.pathname === '/auth/v1/user') {
      events.push('auth');
      assert.equal(headers.get('apikey'), 'sb_publishable_fixture');
      return Response.json({ id: headers.get('authorization') === 'Bearer owner-token' ? owner : otherBuyer });
    }
    if (url.origin === origin && url.pathname.startsWith('/rest/v1/rpc/')) {
      const name = url.pathname.split('/').at(-1);
      const body = JSON.parse(String(options?.body));
      assert.equal(options?.method, 'POST');
      assert.equal(headers.get('apikey'), 'sb_secret_fixture');
      assert.equal(headers.get('authorization'), null);
      if (body.p_user_id !== owner) return error('42501', 'forbidden', 403);
      if (body.p_order_id !== orderId) return error('P0001', 'order_not_found');
      if (name === 'pilot_order_cancellation_v1') {
        events.push(body.p_action);
        assert.deepEqual(Object.keys(body).sort(), ['p_action', 'p_order_id', 'p_user_id']);
        switch (body.p_action) {
          case 'prepare':
            if (!controls.allowCancel) return error('P0001', 'not_cancellable');
            if (initialPrepareCount === 0) initialPrepareCount++;
            return row(status === 'pending' && savedRefund === null);
          case 'status':
            return initialPrepareCount ? row(false) : error('P0001', 'not_cancelled');
          case 'authorize':
            if (controls.revokeAtAuthorize) return error('42501', 'forbidden', 403);
            assert.equal(initialPrepareCount, 1);
            if (controls.reviewAtAuthorize) {
              status = 'needs_review';
              return row(false);
            }
            return row(status === 'pending' && savedRefund === null, controls.authorizationAmountChange ? amount + 5 : amount);
          default:
            assert.fail('Unexpected action');
        }
      }
      assert.equal(name, 'record_pilot_order_refund_v1');
      events.push('record');
      assert.deepEqual(body, {
        p_user_id: owner, p_order_id: orderId, p_attempt_id: attemptId, p_provider_payment_id: paymentId,
        p_provider_order_id: providerOrderId, p_provider_refund_id: body.p_provider_refund_id, p_refund_receipt: receipt,
        p_amount_paise: amount, p_currency: 'INR', p_status: body.p_status
      });
      observations.push(body);
      if (controls.lostRecord) {
        controls.lostRecord = false;
        return Response.json({}, { status: 503 });
      }
      status = body.p_status;
      savedRefund = body.p_provider_refund_id ?? savedRefund;
      return row(false);
    }

    assert.equal(url.origin, 'https://api.razorpay.com');
    assert.equal(headers.get('authorization'), `Basic ${btoa('rzp_live_fixture:fixture-secret')}`);
    const paymentPath = `/v1/payments/${paymentId}`;
    if (url.pathname === paymentPath) {
      events.push('provider_payment');
      assert.equal(options?.method, undefined);
      if (controls.providerOutage) return Response.json({}, { status: 503 });
      if (controls.providerMalformed) return Response.json(['unrecognised provider response']);
      return Response.json({
        entity: 'payment', id: paymentId, order_id: controls.wrongProviderOrder ? 'order_Other' : providerOrderId,
        amount, currency: 'INR', captured: true, status: 'captured',
        amount_refunded: controls.partialAmount ? 150 : history[0]?.status === 'processed' ? amount : 0
      });
    }
    if (url.pathname === `${paymentPath}/refunds`) {
      events.push('provider_list');
      assert.equal(options?.method, undefined);
      assert.equal(url.searchParams.get('count'), '100');
      return Response.json({ items: controls.holdRefundVisibility ? [] : history });
    }
    if (url.pathname === `${paymentPath}/refunds/${refundId}`) {
      events.push('provider_read');
      assert.equal(options?.method, undefined);
      return Response.json(history[0]);
    }
    assert.equal(url.pathname, `${paymentPath}/refund`);
    assert.equal(options?.method, 'POST');
    assert.equal(initialPrepareCount, 1);
    events.push('provider_post');
    posts.push({ key: headers.get('X-Refund-Idempotency'), body: JSON.parse(String(options.body)) });
    if (history.length === 0) history.push(refund());
    if (controls.lostResponse) {
      controls.lostResponse = false;
      throw new Error('Simulated loss after the provider received the refund');
    }
    return Response.json(history[0]);
  };

  return { handle: pilotOrderCancellationHandler(configure(), fetcher), controls, events, posts, observations, history };
}

test('the pilot cancellation needs its own opt-in, exact approved hosted project and live keys', async () => {
  const noFetch: typeof fetch = async () => assert.fail('Unexpected request with feature disabled');
  assert(configure({ ZOOGET_ENABLE_RAZORPAY_PILOT_PAYMENTS: '0' }));
  for (const overrides of [
    { ZOOGET_ENABLE_RAZORPAY_PILOT_ORDER_CANCELLATIONS: '0', ZOOGET_ENABLE_RAZORPAY_PILOT_CAPTURE_REFUNDS: '1' },
    { ZOOGET_PILOT_RAZORPAY_SUPABASE_URL: `${origin}/` },
    { SUPABASE_URL: zooGetStagingOrigin, ZOOGET_PILOT_RAZORPAY_SUPABASE_URL: zooGetStagingOrigin },
    { RAZORPAY_LIVE_KEY_ID: 'rzp_test_fixture' }
  ]) {
    const response = await pilotOrderCancellationHandler(configure(overrides), noFetch)(request('cancel'));
    assert.equal(response.status, 503);
    assert.deepEqual(await response.json(), { code: 'cancellation_disabled' });
  }
});

test('cancellation input contains only the action and exact order id; another buyer cannot read or cancel it', async () => {
  const { handle, events, posts } = fixture();
  for (const input of [
    request('prepare'), request('cancel', { amountPaise: amount }), request('cancel', { paymentId }),
    request('cancel', { userId: owner }), request('cancel', { orderId: `${orderId}\n` }), request('status', { refundId })
  ]) assert.equal((await handle(input)).status, 400);
  assert.equal((await handle(request('cancel', {}, ''))).status, 401);
  assert.equal((await handle(request('cancel', {}, 'other-token'))).status, 403);
  assert.equal((await handle(request('status', {}, 'other-token'))).status, 403);
  assert.deepEqual(events, ['auth', 'auth']);
  assert.equal(posts.length, 0);
});

test('status reports missing cancellation without touching Razorpay; packing or policy rejection does not move money', async () => {
  const { handle, controls, events, posts } = fixture();
  const missing = await handle(request('status'));
  assert.equal(missing.status, 409);
  assert.deepEqual(await missing.json(), { code: 'not_cancelled' });
  controls.allowCancel = false;
  const denied = await handle(request('cancel'));
  assert.equal(denied.status, 409);
  assert.deepEqual(await denied.json(), { code: 'not_cancellable' });
  assert.deepEqual(events, ['auth', 'status', 'auth', 'prepare']);
  assert.equal(posts.length, 0);
});

test('the committed cancellation pins full INR paid amount, exact receipt and idempotency key before submission', async () => {
  const { handle, events, posts, history } = fixture();
  const response = await handle(request('cancel'));
  assert.equal(response.status, 200);
  assert.equal(response.headers.get('cache-control'), 'no-store');
  assert.deepEqual(await response.json(), publicCancellation('pending'));
  assert.deepEqual(events, ['auth', 'prepare', 'provider_payment', 'provider_list', 'authorize', 'provider_post', 'record']);
  assert.deepEqual(posts, [{ key: receipt, body: { amount, speed: 'normal', receipt } }]);

  events.length = 0;
  history[0].status = 'processed';
  assert.deepEqual(await (await handle(request('status'))).json(), publicCancellation('processed'));
  assert.deepEqual(events, ['auth', 'status', 'provider_payment', 'provider_read', 'record']);

  events.length = 0;
  assert.deepEqual(await (await handle(request('cancel'))).json(), publicCancellation('processed'));
  assert.deepEqual(events, ['auth', 'prepare']);
  assert.equal(posts.length, 1);
});

test('status never submits; a later cancel retries the sole persisted intent when Razorpay was unavailable', async () => {
  const { handle, controls, events, posts } = fixture();
  controls.providerOutage = true;
  assert.deepEqual(await (await handle(request('cancel'))).json(), publicCancellation('pending'));
  assert.equal(posts.length, 0);
  controls.providerOutage = false;
  events.length = 0;
  assert.deepEqual(await (await handle(request('status'))).json(), publicCancellation('pending'));
  assert.deepEqual(events, ['auth', 'status', 'provider_payment', 'provider_list']);
  assert.equal(posts.length, 0);
  const retry = await handle(request('cancel'));
  assert.deepEqual(await retry.json(), publicCancellation('pending'));
  assert.deepEqual(posts, [{ key: receipt, body: { amount, speed: 'normal', receipt } }]);
});

test('lost response or failed persistence recovers the exact provider refund without a second POST', async () => {
  const { handle, controls, posts, observations, history } = fixture();
  controls.lostResponse = true;
  controls.lostRecord = true;
  assert.deepEqual(await (await handle(request('cancel'))).json(), publicCancellation('pending'));
  history[0].status = 'processed';
  assert.deepEqual(await (await handle(request('status'))).json(), publicCancellation('processed'));
  assert.equal(posts.length, 1);
  assert.equal(observations.length, 2);
  assert.equal(observations[1].p_provider_refund_id, refundId);
});

test('a provider charge mismatch or unrelated refund is recorded for review without submitting', async () => {
  const wrongOrder = fixture();
  wrongOrder.controls.wrongProviderOrder = true;
  assert.deepEqual(await (await wrongOrder.handle(request('cancel'))).json(), publicCancellation('needs_review'));
  assert.equal(wrongOrder.observations[0].p_provider_refund_id, null);
  assert.equal(wrongOrder.posts.length, 0);
  const unrelated = fixture();
  unrelated.history.push({ ...refund(), receipt: 'external-refund-000' });
  assert.deepEqual(await (await unrelated.handle(request('cancel'))).json(), publicCancellation('needs_review'));
  assert.equal(unrelated.posts.length, 0);
  unrelated.history[0] = { ...refund(), status: 'processed' };
  assert.deepEqual(await (await unrelated.handle(request('status'))).json(), publicCancellation('processed'));
  assert.equal(unrelated.posts.length, 0);
});

test('a changed or revoked authorisation and an unverifiable receipt cannot reach provider submission', async () => {
  const changed = fixture();
  changed.controls.authorizationAmountChange = true;
  assert.deepEqual(await (await changed.handle(request('cancel'))).json(), publicCancellation('pending'));
  assert.equal(changed.posts.length, 0);

  const revoked = fixture();
  revoked.controls.revokeAtAuthorize = true;
  assert.equal((await revoked.handle(request('cancel'))).status, 403);
  assert.equal(revoked.posts.length, 0);

  const corrupt = fixture();
  corrupt.controls.corruptReceipt = true;
  const invalid = await corrupt.handle(request('cancel'));
  assert.equal(invalid.status, 503);
  assert.deepEqual(await invalid.json(), { code: 'refund_pending' });
  assert.deepEqual(corrupt.events, ['auth', 'prepare']);
});

test('a visible partial balance with delayed refund history blocks a new full refund', async () => {
  const { handle, controls, posts, events } = fixture();
  controls.partialAmount = true;
  controls.holdRefundVisibility = true;
  assert.deepEqual(await (await handle(request('cancel'))).json(), publicCancellation('pending'));
  assert.deepEqual(events, ['auth', 'prepare', 'provider_payment', 'provider_list']);
  assert.equal(posts.length, 0);
});

test('manual review entered at fresh authorization does not submit the refund', async () => {
  const { handle, controls, events, posts } = fixture();
  controls.reviewAtAuthorize = true;
  const response = await handle(request('cancel'));
  assert.deepEqual(await response.json(), publicCancellation('needs_review'));
  assert.deepEqual(events, ['auth', 'prepare', 'provider_payment', 'provider_list', 'authorize']);
  assert.equal(posts.length, 0);
});

test('malformed provider data leaves the committed cancellation recoverable', async () => {
  const { handle, controls, posts } = fixture();
  controls.providerMalformed = true;
  const response = await handle(request('cancel'));
  assert.equal(response.status, 200);
  assert.deepEqual(await response.json(), publicCancellation('pending'));
  assert.equal(posts.length, 0);
});

test('concurrent retries use one refund identity and one exact request body', async () => {
  const { handle, history, posts } = fixture();
  const replies = await Promise.all([handle(request('cancel')), handle(request('cancel'))]);
  for (const reply of replies) {
    assert.equal(reply.status, 200);
    assert.deepEqual(await reply.json(), publicCancellation('pending'));
  }
  assert.equal(history.length, 1);
  assert(posts.length > 0);
  for (const post of posts) assert.deepEqual(post, { key: receipt, body: { amount, speed: 'normal', receipt } });
});
