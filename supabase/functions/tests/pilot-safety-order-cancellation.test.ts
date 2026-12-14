import assert from 'node:assert/strict';
import test from 'node:test';
import { pilotSafetyOrderCancellationConfig, pilotSafetyOrderCancellationHandler } from '../_shared/pilot-safety-order-cancellation.ts';
import { pilotOrderCancellationHandler } from '../_shared/pilot-order-cancellation.ts';
import { zooGetStagingOrigin } from '../_shared/payment-http.ts';

const origin = 'https://abcdefghijklmnopqrst.supabase.co';
const orderId = '4a000000-0000-4000-8000-000000000001';
const requestId = '5b000000-0000-4000-8000-000000000001';
const stockCaseId = '5b000000-0000-4000-8000-000000000002';
const attemptId = '6c000000-0000-4000-8000-000000000001';
const admin = '7d000000-0000-4000-8000-000000000001';
const nextShiftAdmin = '8e000000-0000-4000-8000-000000000001';
const sessionId = '9f000000-0000-4000-8000-000000000001';
const paymentId = 'pay_SafetyFixture';
const providerOrderId = 'order_SafetyFixture';
const refundId = 'rfnd_SafetyFixture';
const receipt = `ZG-C-${attemptId.replaceAll('-', '')}`;
const incidentReference = 'LOT-17 / South_hub.2';
const cancelledAt = '2026-12-14T10:00:00.123456+00:00';
const shortageReview = {
  holdKind: 'stock_shortage', stockCaseId, expectedUpdatedAt: '2026-12-14T10:00:00.013246+00:00'
} as const;
const amount = 9095;

const environment: Record<string, string> = {
  SUPABASE_URL: origin,
  ZOOGET_PILOT_RAZORPAY_SUPABASE_URL: origin,
  ZOOGET_ENABLE_RAZORPAY_PILOT_SAFETY_ORDER_CANCELLATIONS: '1',
  SUPABASE_PUBLISHABLE_KEYS: '{"default":"sb_publishable_fixture"}',
  SUPABASE_SECRET_KEYS: '{"default":"sb_secret_fixture"}',
  RAZORPAY_LIVE_KEY_ID: 'rzp_live_fixture',
  RAZORPAY_LIVE_KEY_SECRET: 'fixture-secret'
};

function config(overrides: Record<string, string> = {}) {
  return pilotSafetyOrderCancellationConfig(name => overrides[name] ?? environment[name]);
}

function token(userId = admin, aal = 'aal2') {
  const claims = btoa(JSON.stringify({ sub: userId, role: 'authenticated', iss: `${origin}/auth/v1`,
    session_id: sessionId, aal })).replaceAll('+', '-').replaceAll('/', '_').replace(/=+$/, '');
  // The mock Auth service below decides which exact fixture bearers were verified.
  return `fixture.${claims}.signature`;
}

function request(action: string, fields: Record<string, unknown> = {}, bearer = token()) {
  return new Request('https://safety.example.invalid', {
    method: 'POST', headers: bearer ? { Authorization: `Bearer ${bearer}` } : {},
    body: JSON.stringify({ action, orderId,
      ...(action === 'cancel' && { requestId, incidentReference }), ...fields })
  });
}

function domainFault(message: string, code = 'P0001') {
  return Response.json({ code, message, details: 'private diagnostic' }, { status: 400 });
}

function summary(refundStatus = 'pending') {
  return { orderId, status: 'cancelled', cancelledAt, refundStatus, refundAmountPaise: amount };
}

function fixture() {
  const events: string[] = [];
  const rpcRequests: Array<Record<string, unknown>> = [];
  const providerPosts: Array<{ key: string | null; body: unknown }> = [];
  const ledger = { prepared: false, status: 'pending', providerRefund: null as string | null, reference: null as string | null };
  const controls = { staffDenied: false, revokedAtAuthorize: false, invalidAttemptAtAuthorize: false,
    providerOutage: false, providerOrderMismatch: false, lostProviderResponse: false, lostRecord: false, processed: false,
    currentHoldKind: null as 'lot_date' | 'lot_recall' | 'stock_shortage' | null,
    currentStockCase: stockCaseId, currentShortageUpdatedAt: String(shortageReview.expectedUpdatedAt) };
  let providerHasRefund = false;

  function row(shouldSubmit: boolean, attempt = attemptId) {
    return Response.json([{
      order_id: orderId, attempt_id: attempt, cancelled_at: cancelledAt, refund_status: ledger.status, amount_paise: amount,
      currency: 'INR', provider_payment_id: paymentId, provider_order_id: providerOrderId, provider_refund_id: ledger.providerRefund,
      refund_receipt: `ZG-C-${attempt.replaceAll('-', '')}`, should_submit: shouldSubmit, incident_reference: ledger.reference
    }]);
  }

  function providerRefund() {
    return { id: refundId, entity: 'refund', amount, currency: 'INR', payment_id: paymentId, receipt,
      status: controls.processed ? 'processed' : 'pending' };
  }

  const fetcher: typeof fetch = async (input, options) => {
    const url = new URL(String(input));
    const headers = new Headers(options?.headers);
    assert.equal(options?.redirect, 'error');
    if (url.origin === origin && url.pathname === '/auth/v1/user') {
      events.push('auth');
      assert.equal(headers.get('apikey'), 'sb_publishable_fixture');
      const bearer = headers.get('authorization');
      if (bearer === `Bearer ${token(nextShiftAdmin)}`) return Response.json({ id: nextShiftAdmin });
      if (bearer === `Bearer ${token()}` || bearer === `Bearer ${token(admin, 'aal1')}`) return Response.json({ id: admin });
      return new Response(null, { status: 401 });
    }
    if (url.origin === origin && url.pathname.startsWith('/rest/v1/rpc/')) {
      assert.equal(headers.get('apikey'), 'sb_secret_fixture');
      assert.equal(headers.get('authorization'), null);
      assert.equal(options?.method, 'POST');
      const body = JSON.parse(String(options.body));
      rpcRequests.push(body);
      assert([admin, nextShiftAdmin].includes(body.p_actor_id));
      assert.equal(body.p_order_id, orderId);
      const legacy = url.pathname.endsWith('/pilot_safety_order_cancellation_v1');
      const reviewed = url.pathname.endsWith('/pilot_safety_order_cancellation_v2');
      const shortage = url.pathname.endsWith('/pilot_safety_order_cancellation_v3');
      if (legacy || reviewed || shortage) {
        const { p_action: action } = body;
        events.push(action);
        if (controls.staffDenied) return domainFault('forbidden', '42501');
        if (action === 'prepare' || action === 'authorize') {
          const fields = ['p_action', 'p_actor_id', 'p_incident_reference', 'p_order_id', 'p_request_id'];
          if (reviewed || shortage) {
            fields.push('p_hold_kind');
            if (body.p_hold_kind !== controls.currentHoldKind) return domainFault('not_cancellable');
          }
          if (shortage) {
            fields.push('p_stock_case_id', 'p_expected_updated_at');
            if (body.p_stock_case_id !== controls.currentStockCase ||
                body.p_expected_updated_at !== controls.currentShortageUpdatedAt) return domainFault('not_cancellable');
          }
          assert.deepEqual(Object.keys(body).sort(), fields.sort());
          assert.equal(body.p_request_id, requestId);
          if (ledger.reference !== null && ledger.reference !== body.p_incident_reference) return domainFault('request_conflict');
          ledger.reference = body.p_incident_reference;
        } else {
          assert.deepEqual(Object.keys(body).sort(), ['p_action', 'p_actor_id', 'p_order_id']);
        }
        if (action === 'prepare') ledger.prepared = true;
        if (!ledger.prepared) return domainFault('not_cancelled');
        if (action === 'authorize' || action === 'authorize_resume') {
          if (controls.revokedAtAuthorize) return domainFault('forbidden', '42501');
          if (controls.invalidAttemptAtAuthorize) return row(true, '6c000000-0000-4000-8000-000000000002');
        }
        return row(action !== 'status' && ledger.status === 'pending' && ledger.providerRefund === null);
      }
      assert.equal(url.pathname, '/rest/v1/rpc/record_pilot_safety_order_refund_v1');
      events.push('record');
      assert.deepEqual(body, {
        p_actor_id: body.p_actor_id, p_order_id: orderId, p_attempt_id: attemptId, p_provider_payment_id: paymentId,
        p_provider_order_id: providerOrderId, p_provider_refund_id: body.p_provider_refund_id, p_refund_receipt: receipt,
        p_amount_paise: amount, p_currency: 'INR', p_status: body.p_status
      });
      if (controls.lostRecord) { controls.lostRecord = false; return new Response(null, { status: 503 }); }
      ledger.status = body.p_status;
      ledger.providerRefund = body.p_provider_refund_id;
      return row(false);
    }
    assert.equal(url.origin, 'https://api.razorpay.com');
    assert.equal(headers.get('authorization'), `Basic ${btoa('rzp_live_fixture:fixture-secret')}`);
    const paymentPath = `/v1/payments/${paymentId}`;
    if (url.pathname === paymentPath) {
      events.push('provider_payment');
      assert.equal(options?.method, undefined);
      if (controls.providerOutage) return new Response(null, { status: 503 });
      return Response.json({ id: paymentId, entity: 'payment', order_id: controls.providerOrderMismatch ? 'order_wrong' : providerOrderId,
        amount, currency: 'INR', captured: true, status: 'captured', amount_refunded: controls.processed ? amount : 0 });
    }
    if (url.pathname === `${paymentPath}/refunds`) {
      events.push('provider_list');
      assert.equal(options?.method, undefined);
      return Response.json({ items: providerHasRefund ? [providerRefund()] : [] });
    }
    if (url.pathname === `${paymentPath}/refunds/${refundId}`) {
      events.push('provider_read');
      assert.equal(options?.method, undefined);
      return Response.json(providerRefund());
    }
    assert.equal(url.pathname, `${paymentPath}/refund`);
    assert.equal(options?.method, 'POST');
    assert(['authorize', 'authorize_resume'].includes(events.at(-1)!));
    events.push('provider_post');
    providerPosts.push({ key: headers.get('X-Refund-Idempotency'), body: JSON.parse(String(options.body)) });
    providerHasRefund = true;
    if (controls.lostProviderResponse) throw new Error('Simulated lost response after the provider received the request');
    return Response.json(providerRefund());
  };

  return { handler: pilotSafetyOrderCancellationHandler(config(), fetcher), controls, events, rpcRequests, providerPosts };
}

test('safety cancellation requires its own flag, exact approved non-staging host and live credentials', async () => {
  assert(config({ ZOOGET_ENABLE_RAZORPAY_PILOT_ORDER_CANCELLATIONS: '0' }));
  for (const overrides of [
    { ZOOGET_ENABLE_RAZORPAY_PILOT_SAFETY_ORDER_CANCELLATIONS: '0', ZOOGET_ENABLE_RAZORPAY_PILOT_ORDER_CANCELLATIONS: '1' },
    { ZOOGET_PILOT_RAZORPAY_SUPABASE_URL: `${origin}/` },
    { SUPABASE_URL: zooGetStagingOrigin, ZOOGET_PILOT_RAZORPAY_SUPABASE_URL: zooGetStagingOrigin },
    { RAZORPAY_LIVE_KEY_ID: 'rzp_test_fixture' }
  ]) {
    const handle = pilotSafetyOrderCancellationHandler(config(overrides), async () => assert.fail('Disabled endpoint made a request'));
    const response = await handle(request('cancel'));
    assert.equal(response.status, 503);
    assert.deepEqual(await response.json(), { code: 'cancellation_disabled' });
  }
});

test('rejects extra fields and invalid evidence before Auth, then enforces AAL2 and a database admin check', async () => {
  const { handler, controls, events } = fixture();
  for (const bad of [
    request('cancel', { actorId: admin }), request('cancel', { amountPaise: amount }), request('status', { requestId }),
    request('retry', { incidentReference }), request('cancel', { requestId: requestId.toUpperCase() }),
    request('retry', { holdKind: 'lot_recall' }), request('cancel', { holdKind: 'recall_hold' }),
    request('cancel', { holdKind: null }), request('cancel', { holdKind: 'lot_recall', actorId: admin }),
    request('cancel', { holdKind: 'stock_shortage' }), request('cancel', { ...shortageReview, stockCaseId: 'different' }),
    request('cancel', { ...shortageReview, expectedUpdatedAt: 'now' }),
    request('cancel', { ...shortageReview, expectedUpdatedAt: '2026-12-14T10:00:00.0132468+00:00' }),
    request('cancel', { ...shortageReview, holdKind: 'lot_date' }),
    request('retry', shortageReview),
    request('cancel', { orderId: `${orderId}\n` }), request('cancel', { incidentReference: 'bad\nref' }),
    request('cancel', { incidentReference: 'X'.repeat(121) }), request('cancel', { incidentReference: '#unsafe' }),
    request('authorize'), request('cancel', { requestId: undefined })
  ]) assert.equal((await handler(bad)).status, 400);
  assert.equal((await handler(request('cancel', {}, ''))).status, 401);
  assert.deepEqual(events, []);
  const unverified = token().replace(/\.signature$/, '.invalid');
  assert.equal((await handler(request('cancel', {}, unverified))).status, 401);
  const weak = await handler(request('cancel', {}, token(admin, 'aal1')));
  assert.equal(weak.status, 403);
  assert.deepEqual(await weak.json(), { code: 'mfa_required' });
  controls.staffDenied = true;
  const nonAdmin = await handler(request('cancel'));
  assert.equal(nonAdmin.status, 403);
  assert.deepEqual(await nonAdmin.json(), { code: 'forbidden' });
  assert.deepEqual(events, ['auth', 'auth', 'auth', 'prepare']);
});

test('uses exact committed evidence and authorizes immediately before one idempotent provider refund', async () => {
  const { handler, events, rpcRequests, providerPosts } = fixture();
  const response = await handler(request('cancel', { incidentReference: ` ${incidentReference} ` }));
  assert.equal(response.headers.get('cache-control'), 'no-store');
  assert.deepEqual(await response.json(), summary());
  assert.deepEqual(events, ['auth', 'prepare', 'provider_payment', 'provider_list', 'authorize', 'provider_post', 'record']);
  for (const body of rpcRequests.slice(0, 2)) assert.equal(body.p_incident_reference, incidentReference);
  assert.deepEqual(providerPosts, [{ key: receipt, body: { amount, speed: 'normal', receipt } }]);
  const conflict = await handler(request('cancel', { incidentReference: 'Different incident' }));
  assert.equal(conflict.status, 409);
  assert.deepEqual(await conflict.json(), { code: 'request_conflict' });
  assert.equal(providerPosts.length, 1);
});

test('binds recalled-order confirmation to the same category in preparation and provider authorization', async () => {
  const { handler, controls, events, rpcRequests, providerPosts } = fixture();
  controls.currentHoldKind = 'lot_recall';
  const stale = await handler(request('cancel', { holdKind: 'lot_date' }));
  assert.equal(stale.status, 409);
  assert.deepEqual(await stale.json(), { code: 'not_cancellable' });
  assert.deepEqual(events, ['auth', 'prepare']);
  assert.equal(providerPosts.length, 0);

  events.length = 0;
  rpcRequests.length = 0;
  const confirmed = await handler(request('cancel', { holdKind: 'lot_recall' }));
  assert.deepEqual(await confirmed.json(), summary());
  assert.deepEqual(events, ['auth', 'prepare', 'provider_payment', 'provider_list', 'authorize', 'provider_post', 'record']);
  assert.deepEqual(rpcRequests.slice(0, 2).map(body => body.p_hold_kind), ['lot_recall', 'lot_recall']);
  assert.deepEqual(providerPosts, [{ key: receipt, body: { amount, speed: 'normal', receipt } }]);
});

test('binds a picking shortage to its case and microsecond review version before provider submission', async () => {
  const { handler, controls, events, rpcRequests, providerPosts } = fixture();
  controls.currentHoldKind = 'stock_shortage';
  const staleCase = await handler(request('cancel', { ...shortageReview, stockCaseId: requestId }));
  const staleVersion = await handler(request('cancel', {
    ...shortageReview, expectedUpdatedAt: '2026-12-14T10:00:00.013245+00:00'
  }));
  for (const response of [staleCase, staleVersion]) {
    assert.equal(response.status, 409);
    assert.deepEqual(await response.json(), { code: 'not_cancellable' });
  }
  assert.deepEqual(events, ['auth', 'prepare', 'auth', 'prepare']);
  assert.equal(providerPosts.length, 0);

  events.length = 0;
  rpcRequests.length = 0;
  const confirmed = await handler(request('cancel', shortageReview));
  assert.equal(confirmed.status, 200);
  assert.deepEqual(await confirmed.json(), summary());
  assert.deepEqual(events, ['auth', 'prepare', 'provider_payment', 'provider_list', 'authorize', 'provider_post', 'record']);
  for (const evidence of rpcRequests.slice(0, 2)) {
    assert.equal(evidence.p_stock_case_id, stockCaseId);
    assert.equal(evidence.p_expected_updated_at, shortageReview.expectedUpdatedAt);
    assert.equal(evidence.p_hold_kind, shortageReview.holdKind);
  }
  assert.deepEqual(providerPosts, [{ key: receipt, body: { amount, speed: 'normal', receipt } }]);
});

test('status cannot start a refund, but a new shift can explicitly resume the same attempt without browser evidence', async () => {
  const { handler, controls, events, rpcRequests, providerPosts } = fixture();
  for (const action of ['status', 'retry']) {
    const response = await handler(request(action));
    assert.equal(response.status, 409);
    assert.deepEqual(await response.json(), { code: 'not_cancelled' });
  }
  assert.deepEqual(events, ['auth', 'status', 'auth', 'resume']);
  controls.providerOutage = true;
  assert.deepEqual(await (await handler(request('cancel', { incidentReference: ' A ' }))).json(), summary());
  controls.providerOutage = false;
  events.length = 0;
  assert.deepEqual(await (await handler(request('status', {}, token(nextShiftAdmin)))).json(), summary());
  assert.deepEqual(events, ['auth', 'status', 'provider_payment', 'provider_list']);
  assert.equal(providerPosts.length, 0);
  events.length = 0;
  assert.deepEqual(await (await handler(request('retry', {}, token(nextShiftAdmin)))).json(), summary());
  assert.deepEqual(events, ['auth', 'resume', 'provider_payment', 'provider_list', 'authorize_resume', 'provider_post', 'record']);
  for (const body of rpcRequests.slice(-3, -1)) assert.deepEqual(body, {
    p_actor_id: nextShiftAdmin, p_order_id: orderId, p_action: body.p_action
  });
  assert.equal(providerPosts[0].key, receipt);
});

test('wrong provider evidence and changed or revoked authorization never submit a refund', async () => {
  const wrong = fixture();
  wrong.controls.providerOrderMismatch = true;
  assert.deepEqual(await (await wrong.handler(request('cancel'))).json(), summary('needs_review'));
  assert.equal(wrong.providerPosts.length, 0);

  const changed = fixture();
  changed.controls.invalidAttemptAtAuthorize = true;
  assert.deepEqual(await (await changed.handler(request('cancel'))).json(), summary());
  assert.equal(changed.providerPosts.length, 0);

  const revoked = fixture();
  revoked.controls.providerOutage = true;
  await revoked.handler(request('cancel'));
  revoked.controls.providerOutage = false;
  revoked.controls.revokedAtAuthorize = true;
  const response = await revoked.handler(request('retry', {}, token(nextShiftAdmin)));
  assert.equal(response.status, 403);
  assert.equal(revoked.providerPosts.length, 0);
  assert.equal(revoked.events.at(-1), 'authorize_resume');
});

test('status reconciles a lost provider response and lost ledger write without a second provider POST', async () => {
  const { handler, controls, events, providerPosts } = fixture();
  controls.lostProviderResponse = true;
  controls.lostRecord = true;
  assert.deepEqual(await (await handler(request('cancel'))).json(), summary());
  controls.processed = true;
  events.length = 0;
  assert.deepEqual(await (await handler(request('status'))).json(), summary('processed'));
  assert.deepEqual(events, ['auth', 'status', 'provider_payment', 'provider_list', 'record']);
  assert.equal(providerPosts.length, 1);
});

test('owner status can read only a previously recognized safety cancellation summary and cannot resume it', async () => {
  const events: string[] = [];
  let responseOrderId = orderId;
  let sqlState = 'P0001';
  const fetcher: typeof fetch = async (input, options) => {
    const url = new URL(String(input));
    assert.equal(url.origin, origin, 'Owner safety status must not contact the provider');
    if (url.pathname === '/auth/v1/user') return Response.json({ id: admin });
    const name = url.pathname.split('/').at(-1);
    events.push(name!);
    const scope = { p_user_id: admin, p_order_id: orderId };
    if (name === 'pilot_order_cancellation_v1') return domainFault('safety_cancellation', sqlState);
    assert.equal(name, 'pilot_safety_order_cancellation_owner_status_v1');
    assert.deepEqual(JSON.parse(String(options?.body)), scope);
    return Response.json([{ order_id: responseOrderId, cancelled_at: cancelledAt, refund_status: 'pending', amount_paise: amount,
      provider_payment_id: paymentId, incident_reference: incidentReference }]);
  };
  const handle = pilotOrderCancellationHandler(config(), fetcher);
  const received = await handle(request('status'));
  assert.deepEqual(await received.json(), summary());
  assert.deepEqual(events, ['pilot_order_cancellation_v1', 'pilot_safety_order_cancellation_owner_status_v1']);
  events.length = 0;
  // The legacy owner endpoint never accepted incident or request fields.
  const cancel = await handle(request('cancel', { requestId: undefined, incidentReference: undefined }));
  assert.equal(cancel.status, 409);
  assert.deepEqual(await cancel.json(), { code: 'not_cancellable' });
  assert.deepEqual(events, ['pilot_order_cancellation_v1']);
  responseOrderId = requestId;
  assert.equal((await handle(request('status'))).status, 503);
  events.length = 0;
  sqlState = '42501';
  assert.equal((await handle(request('status'))).status, 403);
  assert.deepEqual(events, ['pilot_order_cancellation_v1']);
});
