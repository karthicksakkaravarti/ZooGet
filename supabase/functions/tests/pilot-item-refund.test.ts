import assert from 'node:assert/strict';
import test from 'node:test';
import { pilotItemRefundConfig, pilotItemRefundHandler } from '../_shared/pilot-item-refund.ts';
import { zooGetStagingOrigin } from '../_shared/payment-http.ts';

const origin = 'https://abcdefghijklmnopqrst.supabase.co';
const [orderId, requestId, productId, attemptId, adminId, outsiderId] = Array.from({ length: 6 }, (_, i) =>
  `50000000-0000-4000-8000-${String(i + 1).padStart(12, '0')}`);
const paymentId = 'pay_ItemFixture';
const providerOrderId = 'order_ItemFixture';
const providerRefundId = 'rfnd_CurrentItem';
const receipt = `ZG-I-${attemptId.replaceAll('-', '')}`;
const amountPaise = 1465;
function authorizationFor(userId: string, aal: 'aal1' | 'aal2' = 'aal2') {
  const claims = { sub: userId, iss: origin + '/auth/v1', session_id: userId, role: 'authenticated', aal };
  return 'Bearer fixture.' + Buffer.from(JSON.stringify(claims)).toString('base64url') + '.signature';
}

const authorization = authorizationFor(adminId);
const selection = { productId, quantity: 2, reason: 'recalled' };
const environment: Record<string, string> = {
  SUPABASE_URL: origin,
  ZOOGET_PILOT_RAZORPAY_SUPABASE_URL: origin,
  ZOOGET_ENABLE_RAZORPAY_PILOT_ITEM_REFUNDS: '1',
  SUPABASE_PUBLISHABLE_KEYS: '{"default":"sb_publishable_fixture"}',
  SUPABASE_SECRET_KEYS: '{"default":"sb_secret_fixture"}',
  RAZORPAY_LIVE_KEY_ID: 'rzp_live_fixture',
  RAZORPAY_LIVE_KEY_SECRET: 'fixture-secret'
};

function configure(changes: Record<string, string> = {}) {
  return pilotItemRefundConfig(name => changes[name] ?? environment[name]);
}

function request(action = 'refund', fields: Record<string, unknown> = {}, auth = authorization) {
  return new Request('https://fixture.invalid', {
    method: 'POST', headers: auth ? { Authorization: auth } : {},
    body: JSON.stringify({ action, orderId, requestId, ...(action === 'refund' && selection), ...fields })
  });
}

function view(status: ProviderStatus | 'needs_review', amount = amountPaise) {
  return { refundId: attemptId, orderId, requestId, ...selection, status, amountPaise: amount };
}

type ProviderStatus = 'pending' | 'processed' | 'failed';
type ProviderRefund = {
  id: string; entity: 'refund'; amount: number; currency: string; payment_id: string; receipt: string; status: ProviderStatus;
};

function refund(status: ProviderStatus): ProviderRefund {
  return { id: providerRefundId, entity: 'refund', amount: amountPaise, currency: 'INR', payment_id: paymentId, receipt, status };
}

function otherRefund(n: number, status: 'processed' | 'failed'): ProviderRefund {
  return { ...refund(status), id: `rfnd_Other${n}`, receipt: `ZG-I-${n.toString(16).padStart(32, '0')}`, amount: 100 };
}

function rule(message: string, code = 'P0001') {
  return Response.json({ code, message }, { status: code === '42501' ? 403 : 400 });
}

function fixture(prior = [otherRefund(1, 'processed'), otherRefund(2, 'failed')]) {
  const events: string[] = [];
  const posts: Array<{ key: string | null; body: unknown }> = [];
  const observations: Array<Record<string, unknown>> = [];
  const history = prior.map(entry => ({ ...entry }));
  const pairedSubmissions = Promise.withResolvers<void>();
  const controls = {
    captured: 20000, itemAmount: amountPaise, providerUnavailable: false, lostResponse: false, lostRecord: false,
    hideCurrent: false, collectionLag: false, providerOrderMismatch: false, conflictingProviderResponse: false,
    revokeAtAuthorize: false, wrongAmountAtAuthorize: false, denied: false, forceAmountRefunded: null as number | null,
    waitForPairedSubmission: false
  };
  const state = { prepared: false, status: 'pending', savedId: null as string | null };

  function row(shouldSubmit = false, amount = controls.itemAmount) {
    return Response.json([{
      order_id: orderId, request_id: requestId, attempt_id: attemptId, product_id: productId,
      quantity: selection.quantity, reason: selection.reason, refund_status: state.status,
      amount_paise: amount, captured_amount_paise: controls.captured, currency: 'INR', provider_payment_id: paymentId,
      provider_order_id: providerOrderId, provider_refund_id: state.savedId, refund_receipt: receipt,
      should_submit: shouldSubmit,
      prior_refunds: prior.map(row => ({ provider_refund_id: row.id, refund_receipt: row.receipt,
        amount_paise: row.amount, refund_status: row.status }))
    }]);
  }

  const fetcher: typeof fetch = async (input, options) => {
    const url = new URL(String(input));
    const headers = new Headers(options?.headers);
    assert.equal(options?.redirect, 'error');
    if (url.origin === origin && url.pathname === '/auth/v1/user') {
      events.push('auth');
      assert.equal(headers.get('apikey'), 'sb_publishable_fixture');
      return Response.json({ id: headers.get('authorization') === authorization ? adminId : outsiderId });
    }
    if (url.origin === origin) {
      assert.equal(options?.method, 'POST');
      assert.equal(headers.get('apikey'), 'sb_secret_fixture');
      assert.equal(headers.get('authorization'), null);
      const body = JSON.parse(String(options?.body));
      if (body.p_user_id !== adminId) return rule('forbidden', '42501');
      assert.equal(body.p_request_id, requestId);
      assert.equal(body.p_order_id, orderId);
      if (url.pathname === '/rest/v1/rpc/pilot_item_refund_v1') {
        const action = body.p_action;
        events.push(action);
        assert.ok(['prepare', 'authorize', 'status'].includes(action));
        assert.deepEqual(body, {
          p_user_id: adminId, p_order_id: orderId, p_request_id: requestId, p_action: action,
          p_product_id: action === 'prepare' ? productId : null,
          p_quantity: action === 'prepare' ? selection.quantity : null, p_reason: action === 'prepare' ? selection.reason : null
        });
        if (controls.denied) return rule('not_refundable');
        if (action === 'status') return state.prepared ? row() : rule('refund_not_found');
        if (action === 'authorize') {
          assert.equal(state.prepared, true);
          if (controls.revokeAtAuthorize) return rule('forbidden', '42501');
        }
        state.prepared = true;
        return row(state.status === 'pending' && state.savedId === null,
          action === 'authorize' && controls.wrongAmountAtAuthorize ? controls.itemAmount + 10 : controls.itemAmount);
      }
      assert.equal(url.pathname, '/rest/v1/rpc/record_pilot_item_refund_v1');
      events.push('record');
      assert.deepEqual(body, {
        p_user_id: adminId, p_order_id: orderId, p_request_id: requestId, p_attempt_id: attemptId,
        p_provider_payment_id: paymentId, p_provider_order_id: providerOrderId,
        p_provider_refund_id: body.p_provider_refund_id, p_refund_receipt: receipt,
        p_amount_paise: controls.itemAmount, p_currency: 'INR', p_status: body.p_status
      });
      observations.push(body);
      if (controls.lostRecord) {
        controls.lostRecord = false;
        return Response.json(null, { status: 503 });
      }
      state.status = body.p_status;
      state.savedId = body.p_provider_refund_id ?? state.savedId;
      return row();
    }

    assert.equal(url.origin, 'https://api.razorpay.com');
    assert.equal(headers.get('authorization'), `Basic ${btoa('rzp_live_fixture:fixture-secret')}`);
    const paymentPath = `/v1/payments/${paymentId}`;
    if (url.pathname === paymentPath) {
      assert.equal(options?.method, undefined);
      events.push('payment');
      if (controls.providerUnavailable) return Response.json({}, { status: 503 });
      const amount_refunded = controls.forceAmountRefunded ??
        history.filter(row => row.status === 'processed').reduce((sum, row) => sum + row.amount, 0);
      return Response.json({
        id: paymentId, entity: 'payment', order_id: controls.providerOrderMismatch ? 'order_WrongFixture' : providerOrderId,
        captured: true, amount: controls.captured, currency: 'INR', amount_refunded,
        status: amount_refunded === controls.captured ? 'refunded' : 'captured'
      });
    }
    if (url.pathname === `${paymentPath}/refunds`) {
      assert.equal(options?.method, undefined);
      const skip = Number(url.searchParams.get('skip'));
      events.push(`list:${skip}`);
      assert.equal(url.searchParams.get('count'), '100');
      const visible = controls.collectionLag ? [] :
        history.filter(row => !controls.hideCurrent || row.id !== providerRefundId);
      return Response.json({ items: visible.slice(skip, skip + 100) });
    }
    if (url.pathname === `${paymentPath}/refunds/${providerRefundId}`) {
      assert.equal(options?.method, undefined);
      events.push('detail');
      return Response.json(history.find(row => row.id === providerRefundId));
    }
    assert.equal(url.pathname, `${paymentPath}/refund`);
    assert.equal(options?.method, 'POST');
    assert.equal(state.prepared, true);
    assert.ok(events.includes('authorize'));
    events.push('submit');
    const body = JSON.parse(String(options.body));
    posts.push({ key: headers.get('X-Refund-Idempotency'), body });
    let current = history.find(row => row.id === providerRefundId);
    if (!current) {
      current = { ...refund('pending'), amount: body.amount };
      history.push(current);
    }
    if (controls.waitForPairedSubmission) {
      if (posts.length === 2) pairedSubmissions.resolve();
      await pairedSubmissions.promise;
    }
    if (controls.lostResponse) {
      controls.lostResponse = false;
      throw new Error('Simulated connection loss after refund acceptance');
    }
    return Response.json(controls.conflictingProviderResponse ? { ...current, amount: current.amount + 1 } : current);
  };

  return { handle: pilotItemRefundHandler(configure(), fetcher), controls, state, events, posts, observations, history };
}

test('paid item refund requires its own opt-in, exact approved nonstaging project and live keys', async () => {
  const noFetch: typeof fetch = async () => assert.fail('Unexpected request while disabled');
  assert(configure({ ZOOGET_ENABLE_RAZORPAY_PILOT_PAYMENTS: '0' }));
  for (const changes of [
    { ZOOGET_ENABLE_RAZORPAY_PILOT_ITEM_REFUNDS: '0', ZOOGET_ENABLE_RAZORPAY_PILOT_ORDER_CANCELLATIONS: '1' },
    { ZOOGET_PILOT_RAZORPAY_SUPABASE_URL: `${origin}/` },
    { SUPABASE_URL: zooGetStagingOrigin, ZOOGET_PILOT_RAZORPAY_SUPABASE_URL: zooGetStagingOrigin },
    { RAZORPAY_LIVE_KEY_ID: 'rzp_test_fixture' }
  ]) {
    const result = await pilotItemRefundHandler(configure(changes), noFetch)(request());
    assert.equal(result.status, 503);
    assert.deepEqual(await result.json(), { code: 'item_refund_disabled' });
  }
});

test('request shape and authenticated administrator govern both submission and status', async () => {
  const { handle, posts, events } = fixture();
  for (const invalid of [
    request('refund', { amountPaise }), request('refund', { providerRefundId }), request('refund', { actorId: adminId }),
    request('refund', { quantity: 100 }), request('refund', { reason: 'other' }), request('refund', { requestId: `${requestId}\n` }),
    request('status', selection), request('authorize')
  ]) assert.equal((await handle(invalid)).status, 400);
  assert.equal((await handle(request('refund', {}, ''))).status, 401);
  assert.equal((await handle(request('refund', {}, authorizationFor(outsiderId)))).status, 403);
  assert.equal((await handle(request('status', {}, authorizationFor(outsiderId)))).status, 403);
  assert.deepEqual(events, ['auth', 'auth']);
  assert.equal(posts.length, 0);
});

test('item refund status and submission both require verified AAL2 before any privileged call', async () => {
  const auth = authorizationFor(adminId, 'aal1');
  let authCalls = 0;
  const handle = pilotItemRefundHandler(configure(), async (input, options) => {
    assert.equal(String(input), origin + '/auth/v1/user');
    assert.equal(new Headers(options?.headers).get('authorization'), auth);
    authCalls += 1;
    return Response.json({ id: adminId });
  });

  for (const action of ['refund', 'status']) {
    const response = await handle(request(action, {}, auth));
    assert.equal(response.status, 403);
    assert.deepEqual(await response.json(), { code: 'mfa_required' });
  }
  assert.equal(authCalls, 2);
});

test('status without a durable claim and rejected refund policy make no provider request', async () => {
  const { handle, events, controls } = fixture();
  assert.equal((await handle(request('status'))).status, 404);
  controls.denied = true;
  assert.deepEqual(await (await handle(request())).json(), { code: 'not_refundable' });
  assert.deepEqual(events, ['auth', 'status', 'auth', 'prepare']);
});

test('the partial refund uses the pinned amount and exact previous refund history before SQL reauthorization', async () => {
  const { handle, events, history, posts } = fixture();
  const response = await handle(request());
  assert.equal(response.status, 200);
  assert.equal(response.headers.get('cache-control'), 'no-store');
  assert.deepEqual(await response.json(), view('pending'));
  assert.deepEqual(events, ['auth', 'prepare', 'payment', 'list:0', 'authorize', 'submit', 'record']);
  assert.deepEqual(posts, [{ key: receipt, body: { amount: amountPaise, speed: 'normal', receipt } }]);
  history[2].status = 'processed';
  events.length = 0;
  assert.deepEqual(await (await handle(request('status'))).json(), view('processed'));
  assert.deepEqual(events, ['auth', 'status', 'payment', 'detail', 'record']);
  events.length = 0;
  assert.deepEqual(await (await handle(request())).json(), view('processed'));
  assert.deepEqual(events, ['auth', 'prepare']);
  assert.equal(posts.length, 1);
});

test('a status refresh cannot turn a durable pending claim into a provider submission', async () => {
  const { handle, controls, events, posts } = fixture();
  controls.providerUnavailable = true;
  assert.deepEqual(await (await handle(request())).json(), view('pending'));
  controls.providerUnavailable = false;
  events.length = 0;
  assert.deepEqual(await (await handle(request('status'))).json(), view('pending'));
  assert.deepEqual(events, ['auth', 'status', 'payment', 'list:0']);
  assert.equal(posts.length, 0);
  assert.deepEqual(await (await handle(request())).json(), view('pending'));
  assert.equal(posts.length, 1);
});

test('a lost provider response and interrupted write-back reconcile without a duplicate submission', async () => {
  const { handle, controls, posts, observations, history } = fixture();
  controls.lostResponse = true;
  controls.lostRecord = true;
  assert.deepEqual(await (await handle(request())).json(), view('pending'));
  assert.equal(posts.length, 1);
  assert.equal(observations.length, 1);
  history[2].status = 'processed';
  assert.deepEqual(await (await handle(request('status'))).json(), view('processed'));
  assert.equal(observations[1].p_provider_refund_id, providerRefundId);
  assert.equal(posts.length, 1);
});

test('an explicitly retried request uses the original idempotency key when the first submission is not yet visible', async () => {
  const { handle, controls, history, posts, observations } = fixture();
  controls.lostResponse = true;
  controls.hideCurrent = true;
  assert.deepEqual(await (await handle(request())).json(), view('pending'));
  assert.equal(posts.length, 1);
  assert.equal(observations.length, 0);
  assert.deepEqual(await (await handle(request('status'))).json(), view('pending'));
  assert.equal(posts.length, 1);
  assert.deepEqual(await (await handle(request())).json(), view('pending'));
  assert.equal(history.length, 3);
  assert.deepEqual(posts, [posts[0], posts[0]]);
});

test('two simultaneous retries keep one approved amount and one provider refund identity', { timeout: 3000 }, async () => {
  const { handle, controls, events, history, observations, posts } = fixture();
  controls.waitForPairedSubmission = true;
  controls.hideCurrent = true;
  const replies = await Promise.all([handle(request()), handle(request())]);
  assert.deepEqual(await Promise.all(replies.map(async reply => reply.json())), [view('pending'), view('pending')]);
  assert.equal(events.filter(event => event === 'authorize').length, 2);
  assert.deepEqual(posts, [posts[0], posts[0]]);
  assert.equal(history.filter(row => row.id === providerRefundId).length, 1);
  assert.deepEqual(observations.map(row => row.p_provider_refund_id), [providerRefundId, providerRefundId]);
});

test('existing unrelated refund or changed recorded history becomes needs_review and prevents money movement', async () => {
  for (const contradict of [
    (history: ProviderRefund[]) => history.push(otherRefund(99, 'processed')),
    (history: ProviderRefund[]) => { history[0].amount++; },
    (history: ProviderRefund[]) => { history[0].status = 'failed'; }
  ]) {
    const { handle, history, posts, observations } = fixture();
    contradict(history);
    assert.deepEqual(await (await handle(request())).json(), view('needs_review'));
    assert.equal(observations[0].p_status, 'needs_review');
    assert.equal(observations[0].p_provider_refund_id, null);
    assert.deepEqual(await (await handle(request())).json(), view('needs_review'));
    assert.equal(posts.length, 0);
  }
});

test('an incorrect capture or provider refund result requires review without a second submission', async () => {
  const wrongCapture = fixture();
  wrongCapture.controls.providerOrderMismatch = true;
  assert.deepEqual(await (await wrongCapture.handle(request())).json(), view('needs_review'));
  assert.equal(wrongCapture.posts.length, 0);

  const wrongRefund = fixture();
  wrongRefund.controls.conflictingProviderResponse = true;
  assert.deepEqual(await (await wrongRefund.handle(request())).json(), view('needs_review'));
  assert.equal(wrongRefund.posts.length, 1);
  const current = wrongRefund.history.at(-1)!;
  assert.equal(current.id, providerRefundId);
  current.status = 'processed';
  assert.deepEqual(await (await wrongRefund.handle(request('status'))).json(), view('processed'));
  assert.equal(wrongRefund.posts.length, 1);
});

test('incomplete history, a changed balance and revoked SQL authorization prevent an outbound refund', async () => {
  for (const changed of ['collectionLag', 'forceAmountRefunded', 'wrongAmountAtAuthorize', 'revokeAtAuthorize'] as const) {
    const { handle, controls, posts } = fixture();
    if (changed === 'forceAmountRefunded') controls[changed] = 125;
    else controls[changed] = true;
    const response = await handle(request());
    if (changed === 'revokeAtAuthorize') {
      assert.equal(response.status, 403);
    } else {
      assert.deepEqual(await response.json(), view('pending'));
    }
    assert.equal(posts.length, 0);
  }
});

test('known refund history paginates and a line worth the whole capture may finish as an item refund', async () => {
  const longHistory = fixture(Array.from({ length: 100 }, (_, i) => otherRefund(i + 1, 'processed')));
  assert.deepEqual(await (await longHistory.handle(request())).json(), view('pending'));
  assert.deepEqual(longHistory.events, ['auth', 'prepare', 'payment', 'list:0', 'list:100', 'authorize', 'submit', 'record']);
  const singleLine = fixture([]);
  singleLine.controls.captured = amountPaise;
  assert.deepEqual(await (await singleLine.handle(request())).json(), view('pending'));
  singleLine.history[0].status = 'processed';
  assert.deepEqual(await (await singleLine.handle(request('status'))).json(), view('processed'));
});
