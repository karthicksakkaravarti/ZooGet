import assert from 'node:assert/strict';
import test from 'node:test';
import { pilotCaptureRefundConfig, pilotCaptureRefundHandler } from '../_shared/pilot-capture-refund.ts';
import { zooGetStagingOrigin } from '../_shared/payment-http.ts';

const origin = 'https://abcdefghijklmnopqrst.supabase.co';
const caseId = '40000000-0000-4000-8000-000000000001';
const attemptId = '50000000-0000-4000-8000-000000000001';
const actor = '60000000-0000-4000-8000-000000000001';
const outsider = '70000000-0000-4000-8000-000000000001';

function tokenFor(userId: string, overrides: Record<string, unknown> = {}) {
  const claims = { sub: userId, iss: origin + '/auth/v1', session_id: userId, role: 'authenticated', aal: 'aal2', ...overrides };
  return 'fixture.' + Buffer.from(JSON.stringify(claims)).toString('base64url') + '.signature';
}

const adminToken = tokenFor(actor);
const outsiderToken = tokenFor(outsider);
const providerPayment = 'pay_PilotFixture';
const providerOrder = 'order_PilotFixture';
const providerRefund = 'rfnd_PilotFixture';
const receipt = `ZG-P-${attemptId.replaceAll('-', '')}`;
const reason = 'Payment captured after the basket expired';
const timestamp = '2026-12-14T10:00:00.123456+00:00';
const amount = 9095;

const environment: Record<string, string> = {
  SUPABASE_URL: origin,
  ZOOGET_PILOT_RAZORPAY_SUPABASE_URL: origin,
  ZOOGET_ENABLE_RAZORPAY_PILOT_CAPTURE_REFUNDS: '1',
  SUPABASE_PUBLISHABLE_KEYS: '{"default":"sb_publishable_fixture"}',
  SUPABASE_SECRET_KEYS: '{"default":"sb_secret_fixture"}',
  RAZORPAY_LIVE_KEY_ID: 'rzp_live_fixture',
  RAZORPAY_LIVE_KEY_SECRET: 'fixture-secret'
};

function config(overrides: Record<string, string | undefined> = {}) {
  return pilotCaptureRefundConfig((name) => overrides[name] ?? environment[name]);
}

function request(action: string, fields: Record<string, unknown> = {}, token = adminToken) {
  return new Request('https://refund.example.invalid', {
    method: 'POST', headers: token ? { Authorization: `Bearer ${token}` } : {},
    body: JSON.stringify({ action, caseId, ...fields })
  });
}

type ProviderRefund = {
  id: string; entity: 'refund'; amount: number; currency: 'INR'; payment_id: string; receipt: string;
  status: 'pending' | 'processed' | 'failed';
};

function fixture() {
  const events: string[] = [];
  const posts: Array<{ body: unknown; key: string | null }> = [];
  const observations: Array<Record<string, unknown>> = [];
  let attemptExists = false;
  let status = 'pending';
  let persistedRefund: string | null = null;
  const controls = {
    loseResponse: false, loseRecord: false, wrongBinding: false, revokeBeforePost: false,
    paidBackButHistoryDelayed: false, failLookup: false
  };
  const history: ProviderRefund[] = [];
  let prepareReads = 0;

  function providerEntity(): ProviderRefund {
    return { id: providerRefund, entity: 'refund', amount, currency: 'INR', payment_id: providerPayment, receipt, status: 'pending' };
  }

  function row(shouldSubmit = false) {
    return Response.json([{
      case_id: caseId, provider_payment_id: providerPayment, provider_order_id: providerOrder,
      amount_paise: amount, currency: 'INR', status: attemptExists ? status : 'not_started',
      attempt_id: attemptExists ? attemptId : null, provider_refund_id: persistedRefund,
      refund_receipt: attemptExists ? receipt : null, idempotency_key: attemptExists ? receipt : null,
      should_submit: shouldSubmit, reason: attemptExists ? reason : null, updated_at: attemptExists ? timestamp : null
    }]);
  }

  const denied = () => Response.json({ code: 'P0001', message: 'forbidden' }, { status: 400 });
  const fetcher: typeof fetch = async (input, options) => {
    const url = new URL(String(input));
    const headers = new Headers(options?.headers);
    if (url.origin === origin && url.pathname === '/auth/v1/user') {
      events.push('auth');
      assert.equal(headers.get('apikey'), 'sb_publishable_fixture');
      return headers.get('Authorization') === 'Bearer ' + adminToken ? Response.json({ id: actor })
        : Response.json({ id: outsider });
    }
    if (url.origin === origin && url.pathname.startsWith('/rest/v1/rpc/')) {
      const name = url.pathname.split('/').at(-1);
      const body = JSON.parse(String(options?.body));
      assert.equal(headers.get('apikey'), 'sb_secret_fixture');
      assert.equal(headers.get('authorization'), null);
      if (body.p_user_id !== actor) return denied();
      assert.equal(body.p_case_id, caseId);
      if (name === 'pilot_capture_refund_v1') {
        events.push(body.p_action);
        if (body.p_action !== 'prepare') {
          assert.equal(body.p_attempt_id, null);
          assert.equal(body.p_reason, null);
          return row();
        }
        prepareReads++;
        if (controls.revokeBeforePost && prepareReads >= 2) return denied();
        if (body.p_attempt_id !== attemptId || body.p_reason !== reason) {
          return Response.json({ code: 'P0001', message: 'refund_conflict' }, { status: 400 });
        }
        attemptExists = true;
        return row(status === 'pending' && persistedRefund === null);
      }
      assert.equal(name, 'record_pilot_capture_refund_v1');
      events.push('record');
      assert.deepEqual(body, {
        p_user_id: actor, p_case_id: caseId, p_attempt_id: attemptId,
        p_provider_payment_id: providerPayment, p_provider_order_id: providerOrder, p_amount_paise: amount,
        p_currency: 'INR', p_refund_receipt: receipt, p_provider_refund_id: body.p_provider_refund_id, p_status: body.p_status
      });
      observations.push(body);
      if (controls.loseRecord) {
        controls.loseRecord = false;
        return Response.json({}, { status: 503 });
      }
      status = body.p_status;
      persistedRefund = body.p_provider_refund_id ?? persistedRefund;
      return row();
    }

    assert.equal(url.origin, 'https://api.razorpay.com');
    assert.equal(headers.get('Authorization'), `Basic ${btoa('rzp_live_fixture:fixture-secret')}`);
    const paymentPath = `/v1/payments/${providerPayment}`;
    if (url.pathname === paymentPath) {
      events.push('provider_payment');
      if (controls.failLookup) return Response.json({}, { status: 503 });
      return Response.json({ entity: 'payment', id: providerPayment, order_id: controls.wrongBinding ? 'order_Other' : providerOrder,
        amount, currency: 'INR', captured: true, status: controls.paidBackButHistoryDelayed ? 'refunded' : 'captured',
        amount_refunded: controls.paidBackButHistoryDelayed ? amount : 0 });
    }
    if (url.pathname === `${paymentPath}/refunds`) {
      events.push('provider_list');
      assert.equal(url.searchParams.get('count'), '100');
      return Response.json({ items: history });
    }
    if (url.pathname === `${paymentPath}/refunds/${providerRefund}`) {
      events.push('provider_read');
      return Response.json(history[0] ?? providerEntity());
    }
    assert.equal(url.pathname, `${paymentPath}/refund`);
    assert.equal(options?.method, 'POST');
    assert.equal(options.redirect, 'error');
    assert(attemptExists);
    events.push('provider_post');
    posts.push({ key: headers.get('X-Refund-Idempotency'), body: JSON.parse(String(options.body)) });
    if (history.length === 0) history.push(providerEntity());
    if (controls.loseResponse) {
      controls.loseResponse = false;
      throw new Error('Simulated loss after the provider received the refund');
    }
    return Response.json(history[0]);
  };

  return { handle: pilotCaptureRefundHandler(config(), fetcher), controls, events, posts, observations, history, providerEntity };
}

test('pilot capture refunds require explicit live refund activation in the approved hosted project', async () => {
  const noFetch: typeof fetch = async () => assert.fail('Unexpected request');
  assert(config({ ZOOGET_ENABLE_RAZORPAY_PILOT_PAYMENTS: '0' }));
  for (const override of [
    { ZOOGET_ENABLE_RAZORPAY_PILOT_CAPTURE_REFUNDS: '0' }, { RAZORPAY_LIVE_KEY_ID: 'rzp_test_fixture' },
    { ZOOGET_PILOT_RAZORPAY_SUPABASE_URL: `${origin}/` },
    { SUPABASE_URL: zooGetStagingOrigin, ZOOGET_PILOT_RAZORPAY_SUPABASE_URL: zooGetStagingOrigin }
  ]) {
    const response = await pilotCaptureRefundHandler(config(override), noFetch)(request('refund', { attemptId, reason }));
    assert.equal(response.status, 503);
    assert.deepEqual(await response.json(), { code: 'capture_refund_disabled' });
  }
});

test('requests reject client money, provider identifiers, missing reasons and unauthorised operators', async () => {
  const { handle, events, posts } = fixture();
  for (const input of [request('refund', { attemptId }), request('refund', { attemptId, reason: 'bad\nline' }),
    request('refund', { attemptId, reason, amountPaise: 1 }), request('refund', { attemptId, reason, providerPayment }),
    request('status', { attemptId }), request('refund', { attemptId: 'not-a-uuid', reason })]) {
    assert.equal((await handle(input)).status, 400);
  }
  assert.equal((await handle(request('refund', { attemptId, reason }, ''))).status, 401);
  assert.equal((await handle(request('refund', { attemptId, reason }, outsiderToken))).status, 403);
  assert.deepEqual(events, ['auth']);
  assert.equal(posts.length, 0);
});

test('pilot refund actions require an authenticated AAL2 staff session before contacting the ledger', async () => {
  for (const action of ['preview', 'status', 'refund']) {
    const fields = action === 'refund' ? { attemptId, reason } : {};
    for (const assurance of ['aal1', undefined]) {
      const token = tokenFor(actor, { aal: assurance, user_metadata: { aal: 'aal2' } });
      let authCalls = 0;
      const handle = pilotCaptureRefundHandler(config(), async (input, options) => {
        assert.equal(String(input), origin + '/auth/v1/user');
        assert.equal(new Headers(options?.headers).get('authorization'), 'Bearer ' + token);
        authCalls += 1;
        return Response.json({ id: actor });
      });

      const response = await handle(request(action, fields, token));
      assert.equal(response.status, 403);
      assert.deepEqual(await response.json(), { code: 'mfa_required' });
      assert.equal(authCalls, 1);
    }
  }
});

test('pilot refund actions reject claims Auth did not verify and invalid verified staff bindings', async () => {
  for (const [overrides, acceptedByAuth] of [
    [{ session_id: 'invalid' }, true],
    [{ iss: 'https://other.example.invalid/auth/v1' }, true],
    [{ role: 'service_role' }, true],
    [{ sub: outsider }, true],
    [{ user_metadata: { changed: true } }, false]
  ] as const) {
    const token = tokenFor(actor, overrides);
    let authCalls = 0;
    const handle = pilotCaptureRefundHandler(config(), async (input, options) => {
      assert.equal(String(input), origin + '/auth/v1/user');
      assert.equal(options?.redirect, 'error');
      assert.equal(new Headers(options?.headers).get('authorization'), 'Bearer ' + token);
      authCalls += 1;
      return acceptedByAuth ? Response.json({ id: actor }) : Response.json({}, { status: 401 });
    });

    const response = await handle(request('refund', { attemptId, reason }, token));
    assert.equal(response.status, 401);
    assert.deepEqual(await response.json(), { code: 'unauthorized' });
    assert.equal(authCalls, 1);
  }
});

test('preview is a DB-only review and status never submits, even for an authorised pending attempt', async () => {
  const { handle, events, controls, posts } = fixture();
  const preview = await handle(request('preview'));
  assert.deepEqual(await preview.json(), { caseId, amountPaise: amount, currency: 'INR', attemptId: null,
    status: 'not_started', reason: null, updatedAt: null });
  assert.deepEqual(events, ['auth', 'preview']);

  controls.failLookup = true;
  const prepared = await handle(request('refund', { attemptId, reason }));
  assert.equal((await prepared.json()).status, 'pending');
  controls.failLookup = false;
  events.length = 0;
  const status = await handle(request('status'));
  const body = await status.json();
  assert.equal(body.status, 'pending');
  assert.equal(body.attemptId, attemptId);
  assert.equal(body.reason, reason);
  assert.deepEqual(events, ['auth', 'status', 'provider_payment', 'provider_list']);
  assert.equal(posts.length, 0);
});

test('refund uses the pinned attempt and original validated balance with fresh approval before posting', async () => {
  const { handle, events, posts, history } = fixture();
  const response = await handle(request('refund', { attemptId, reason: ` ${reason.replace('captured after', 'captured  after')} ` }));
  assert.equal(response.status, 200);
  assert.deepEqual(await response.json(), { caseId, amountPaise: amount, currency: 'INR', attemptId, status: 'pending', reason, updatedAt: timestamp });
  assert.deepEqual(events, ['auth', 'prepare', 'provider_payment', 'provider_list', 'prepare', 'provider_post', 'record']);
  assert.deepEqual(posts, [{ key: receipt, body: { amount, speed: 'normal', receipt } }]);

  const conflict = await handle(request('refund', { attemptId, reason: 'Another refund reason' }));
  assert.equal(conflict.status, 409);
  assert.equal((await conflict.json()).code, 'refund_conflict');
  history[0].status = 'processed';
  const processed = await handle(request('status'));
  assert.equal((await processed.json()).status, 'processed');
  assert.equal(posts.length, 1);
  const terminal = await handle(request('refund', { attemptId, reason }));
  assert.equal((await terminal.json()).status, 'processed');
  assert.equal(posts.length, 1);
});

test('an interrupted response or write-back is recovered by exact provider receipt without another refund', async () => {
  const { handle, controls, history, posts, observations } = fixture();
  controls.loseResponse = true;
  controls.loseRecord = true;
  const uncertain = await handle(request('refund', { attemptId, reason }));
  assert.equal((await uncertain.json()).status, 'pending');
  history[0].status = 'processed';
  const recovered = await handle(request('status'));
  assert.equal((await recovered.json()).status, 'processed');
  assert.equal(posts.length, 1);
  assert.equal(observations.length, 2);
  assert.equal(observations.at(-1)?.p_provider_refund_id, providerRefund);
});

test('wrong provider binding and an unrelated refund enter review without sending money', async () => {
  const first = fixture();
  first.controls.wrongBinding = true;
  const mismatch = await first.handle(request('refund', { attemptId, reason }));
  assert.equal((await mismatch.json()).status, 'needs_review');
  assert.equal(first.observations[0].p_provider_refund_id, null);
  assert.equal(first.posts.length, 0);

  const second = fixture();
  second.history.push({ ...second.providerEntity(), receipt: 'external-refund-receipt' });
  const external = await second.handle(request('refund', { attemptId, reason }));
  assert.equal((await external.json()).status, 'needs_review');
  assert.equal(second.posts.length, 0);
});

test('a case needing review can be resolved by verified provider reads without issuing a refund', async () => {
  const { handle, controls, history, posts, providerEntity } = fixture();
  controls.wrongBinding = true;
  const disputed = await handle(request('refund', { attemptId, reason }));
  assert.equal((await disputed.json()).status, 'needs_review');
  controls.wrongBinding = false;
  history.push({ ...providerEntity(), status: 'processed' });
  const check = await handle(request('status'));
  assert.equal((await check.json()).status, 'processed');
  assert.equal(posts.length, 0);
});

test('a delayed provider ledger or revoked admin cannot trigger a refund POST', async () => {
  const delayed = fixture();
  delayed.controls.paidBackButHistoryDelayed = true;
  assert.equal((await (await delayed.handle(request('refund', { attemptId, reason }))).json()).status, 'pending');
  assert.equal(delayed.posts.length, 0);

  const revoked = fixture();
  revoked.controls.revokeBeforePost = true;
  const denied = await revoked.handle(request('refund', { attemptId, reason }));
  assert.equal(denied.status, 403);
  assert.equal(revoked.posts.length, 0);
});
