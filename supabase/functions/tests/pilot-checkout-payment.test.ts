import assert from 'node:assert/strict';
import { createHmac } from 'node:crypto';
import test from 'node:test';
import { pilotCheckoutPaymentHandler, pilotPaymentConfig } from '../_shared/pilot-checkout-payment.ts';
import { zooGetStagingOrigin } from '../_shared/payment-http.ts';
import type { PaymentMeasurement, PaymentMeasurementSink } from '../_shared/payment-measurement.ts';

const pilotUrl = 'https://0123456789abcdefghij.supabase.co';
const buyer = '4052ade7-60af-4a56-888c-0b7d92333c29';
const reservation = '4d41e093-f0da-4ab7-88c9-ae88ee25a307';
const quote = '950c6bc1-6ab4-403d-b832-561ca1942874';
const order = 'b12ce0b6-2759-43d4-8a87-aa537996f34e';
const receipt = `ZG-${reservation.replaceAll('-', '')}`;
const providerOrder = 'order_PilotFixture';
const providerPayment = 'pay_PilotFixture';
const merchandise = 8000;
const payable = 9095;
const settings: Record<string, string> = {
  SUPABASE_URL: pilotUrl,
  ZOOGET_PILOT_RAZORPAY_SUPABASE_URL: pilotUrl,
  ZOOGET_ENABLE_RAZORPAY_PILOT_PAYMENTS: '1',
  SUPABASE_ANON_KEY: 'fixture-anon-key',
  SUPABASE_SERVICE_ROLE_KEY: 'fixture-service-key',
  RAZORPAY_LIVE_KEY_ID: 'rzp_live_OfflineFixture',
  RAZORPAY_LIVE_KEY_SECRET: 'offline-literal-fixture'
};

function signature() {
  return createHmac('sha256', settings.RAZORPAY_LIVE_KEY_SECRET).update(`${providerOrder}|${providerPayment}`).digest('hex');
}

function request(action: string, fields: Record<string, unknown> = {}, token = 'fixture-buyer-jwt') {
  const receiptFields = action === 'confirm' ? {
    providerOrderId: providerOrder, providerPaymentId: providerPayment, providerSignature: signature()
  } : {};
  return new Request('https://pilot-checkout.example.invalid', {
    method: 'POST', headers: token ? { Authorization: `Bearer ${token}` } : {},
    body: JSON.stringify({ action, reservationId: reservation, quoteId: quote, ...receiptFields, ...fields })
  });
}

function fixture(overrides: Record<string, string> = {}, sink?: PaymentMeasurementSink) {
  const values = { ...settings, ...overrides };
  const config = pilotPaymentConfig(key => values[key]);
  assert.ok(config);
  const liveConfig = config;
  const calls: string[] = [];
  const prepares: boolean[] = [];
  const state = {
    created: false, prepared: false, bound: false, closed: false, loseCreateResponse: false, closeAfterOrderRead: false,
    loseBindResponse: false, settleAfterOrderRead: false,
    providerPaid: false, visibleCapture: false, capturedAmount: payable, status: 'pending',
    captureDisposition: 'confirmed', bindOverride: {} as Record<string, unknown>, captureOverride: {} as Record<string, unknown>,
    orderOverride: {} as Record<string, unknown>, quoteAccepted: true, providerCreates: 0, records: 0
  };
  function row(extra: Record<string, unknown> = {}) {
    return [{
      reservation_id: reservation, quote_id: quote, receipt, amount_paise: payable, currency: 'INR',
      provider_order_id: state.bound ? providerOrder : null, status: state.status,
      order_id: state.status === 'confirmed' ? order : null, ...extra
    }];
  }
  function gatewayOrder() {
    return {
      id: providerOrder, receipt, amount: payable, currency: 'INR',
      status: state.providerPaid ? 'paid' : 'created',
      amount_paid: state.providerPaid ? payable : 0, amount_due: state.providerPaid ? 0 : payable,
      ...state.orderOverride
    };
  }
  function gatewayPayment() {
    return {
      id: providerPayment, order_id: providerOrder, amount: state.capturedAmount, currency: 'INR',
      captured: state.visibleCapture, status: state.visibleCapture ? 'captured' : 'authorized'
    };
  }
  function reject(message: string) {
    return Response.json({ code: 'P0001', message }, { status: 400 });
  }
  const fetcher: typeof fetch = async (input, init) => {
    const url = new URL(String(input));
    const headers = new Headers(init?.headers);
    calls.push(url.pathname);
    assert.equal(init?.redirect, 'error');
    if (url.pathname === '/auth/v1/user') {
      assert.equal(url.origin, pilotUrl);
      assert.equal(headers.get('apikey'), liveConfig.anonKey);
      return headers.get('authorization') === 'Bearer fixture-buyer-jwt'
        ? Response.json({ id: buyer }) : Response.json({}, { status: 401 });
    }
    if (url.pathname.startsWith('/rest/v1/rpc/')) {
      assert.equal(url.origin, pilotUrl);
      assert.equal(headers.get('apikey'), liveConfig.serviceRoleKey);
      assert.equal(headers.get('authorization'),
        liveConfig.serviceRoleKey.startsWith('sb_secret_') ? null : `Bearer ${liveConfig.serviceRoleKey}`);
      const body = JSON.parse(String(init?.body));
      switch (url.pathname.split('/').at(-1)) {
        case 'pilot_checkout_payment_attempt_v1':
          assert.deepEqual(body, {
            p_user_id: buyer, p_reservation_id: body.p_reservation_id, p_quote_id: body.p_quote_id, p_prepare: body.p_prepare
          });
          assert.equal(typeof body.p_prepare, 'boolean');
          prepares.push(body.p_prepare);
          if (body.p_reservation_id !== reservation) return Response.json([]);
          if (body.p_quote_id !== quote) return body.p_prepare ? reject('quote_mismatch') : Response.json([]);
          if (body.p_prepare) {
            if (!state.quoteAccepted) return reject('quote_required');
            if (state.closed && state.status === 'pending') return reject('checkout_closed');
            state.prepared = true;
          }
          return Response.json(state.prepared && (body.p_prepare || state.bound) ? row() : []);
        case 'pilot_bind_checkout_payment_v1':
          assert.deepEqual(body, {
            p_user_id: buyer, p_reservation_id: reservation, p_quote_id: quote, p_provider_order_id: providerOrder
          });
          if (state.closed) return reject('checkout_closed');
          state.bound = true;
          if (state.loseBindResponse) throw new Error('Synthetic response lost after persisting binding');
          return Response.json(row(state.bindOverride));
        case 'pilot_record_checkout_capture_v1':
          assert.deepEqual(body, {
            p_provider_order_id: providerOrder, p_provider_payment_id: providerPayment,
            p_amount_paise: payable, p_currency: 'INR'
          });
          if (!state.bound) return Response.json([]);
          state.records++;
          state.status = state.captureDisposition;
          return Response.json(row(state.captureOverride));
        default: throw new Error('Unexpected customer pilot RPC');
      }
    }
    assert.equal(url.origin, 'https://api.razorpay.com');
    assert.equal(headers.get('authorization'), `Basic ${btoa(`${settings.RAZORPAY_LIVE_KEY_ID}:${settings.RAZORPAY_LIVE_KEY_SECRET}`)}`);
    switch (url.pathname) {
      case '/v1/orders':
        if (init?.method === 'POST') {
          assert.deepEqual(JSON.parse(String(init.body)), { amount: payable, currency: 'INR', receipt, partial_payment: false });
          state.created = true;
          state.providerCreates++;
          if (state.loseCreateResponse) throw new Error('Synthetic response lost after creation');
          return Response.json(gatewayOrder());
        }
        assert.equal(url.searchParams.get('receipt'), receipt);
        return Response.json({ items: state.created ? [gatewayOrder()] : [] });
      case `/v1/orders/${providerOrder}`:
        if (state.closeAfterOrderRead) state.closed = true;
        if (state.settleAfterOrderRead) {
          state.closed = true;
          state.status = 'confirmed';
        }
        return Response.json(gatewayOrder());
      case `/v1/orders/${providerOrder}/payments`:
        return Response.json({ items: state.visibleCapture ? [gatewayPayment()] : [] });
      case `/v1/payments/${providerPayment}`:
        return Response.json(gatewayPayment());
      default: throw new Error('Unexpected provider path');
    }
  };
  return { handle: pilotCheckoutPaymentHandler(liveConfig, fetcher, sink), state, calls, prepares };
}

const pendingView = {
  mode: 'live', reservationId: reservation, quoteId: quote, amountPaise: payable, currency: 'INR',
  status: 'pending', orderId: null, gateway: null
};

test('pilot configuration rejects staging, absent opt-in, mismatched origin and test credentials', async () => {
  for (const overrides of [
    { ZOOGET_ENABLE_RAZORPAY_PILOT_PAYMENTS: '0' },
    { SUPABASE_URL: zooGetStagingOrigin, ZOOGET_PILOT_RAZORPAY_SUPABASE_URL: zooGetStagingOrigin },
    { SUPABASE_URL: pilotUrl + '/', ZOOGET_PILOT_RAZORPAY_SUPABASE_URL: pilotUrl + '/' },
    { ZOOGET_PILOT_RAZORPAY_SUPABASE_URL: 'https://11111111111111111111.supabase.co' },
    { RAZORPAY_LIVE_KEY_ID: 'rzp_test_fixture' },
    { RAZORPAY_LIVE_KEY_SECRET: '' }
  ]) {
    const values: Record<string, string | undefined> = { ...settings, ...overrides };
    assert.equal(pilotPaymentConfig(key => values[key]), null);
  }
  const response = await pilotCheckoutPaymentHandler(null)(request('start'));
  assert.equal(response.status, 503);
  assert.deepEqual(await response.json(), { code: 'payment_disabled' });
});

test('a valid scope, signed-in buyer and prior quote consent are necessary before provider I/O', async () => {
  const f = fixture();
  for (const [action, fields] of [
    ['start', { amountPaise: merchandise }], ['status', { currency: 'INR' }],
    ['start', { providerPaymentId: providerPayment }], ['status', { quoteId: 'bad-id' }],
    ['confirm', { providerSignature: 'not-a-signature' }]
  ] as const) {
    assert.equal((await f.handle(request(action, fields))).status, 400);
  }
  assert.equal(f.calls.length, 0);
  assert.equal((await f.handle(request('start', {}, 'different-token'))).status, 401);
  assert.equal((await f.handle(request('start', { reservationId: order }))).status, 404);
  const mismatch = await f.handle(request('start', { quoteId: order }));
  assert.equal(mismatch.status, 409);
  assert.deepEqual(await mismatch.json(), { code: 'quote_mismatch' });
  f.state.quoteAccepted = false;
  const unaccepted = await f.handle(request('start'));
  assert.equal(unaccepted.status, 409);
  assert.deepEqual(await unaccepted.json(), { code: 'quote_required' });
  assert.ok(f.calls.every(path => path.startsWith('/auth/') || path.startsWith('/rest/')));
});

test('start recovers a lost provider order creation response and exposes only a persisted binding and quoted payable', async () => {
  const f = fixture({
    SUPABASE_PUBLISHABLE_KEYS: JSON.stringify({ default: 'sb_publishable_fixture' }),
    SUPABASE_SECRET_KEYS: JSON.stringify({ default: 'sb_secret_fixture' })
  });
  f.state.loseCreateResponse = true;
  const expected = { ...pendingView, gateway: { keyId: settings.RAZORPAY_LIVE_KEY_ID, orderId: providerOrder } };
  const started = await f.handle(request('start'));
  assert.deepEqual(await started.json(), expected);
  assert.equal(started.headers.get('cache-control'), 'no-store');
  assert.deepEqual(f.prepares, [true, true]);
  assert.equal(f.state.providerCreates, 1);
  assert.equal(f.state.bound, true);
  assert.deepEqual(await (await f.handle(request('start'))).json(), expected);
  assert.equal(f.state.providerCreates, 1);
  assert.deepEqual(await (await f.handle(request('status'))).json(), pendingView);
  assert.equal(f.prepares.at(-1), false);
});

test('a wrong bind response, provider amount, already-paid order or last-moment pause cannot expose a gateway', async () => {
  for (const [update, status, code] of [
    [{ bindOverride: { quote_id: order } }, 503, 'payment_pending'],
    [{ bindOverride: { amount_paise: merchandise } }, 503, 'payment_pending'],
    [{ orderOverride: { amount: merchandise } }, 409, 'payment_mismatch'],
    [{ providerPaid: true }, 503, 'payment_pending'],
    [{ closeAfterOrderRead: true }, 409, 'checkout_closed']
  ] as const) {
    const f = fixture();
    Object.assign(f.state, update);
    const response = await f.handle(request('start'));
    assert.equal(response.status, status);
    assert.deepEqual(await response.json(), { code });
    assert.equal(f.state.records, 0);
  }
});

test('a lost binding response is recovered from the existing payment without creating another provider order', async () => {
  const f = fixture();
  f.state.loseBindResponse = true;
  const lost = await f.handle(request('start'));
  assert.equal(lost.status, 503);
  assert.deepEqual(await lost.json(), { code: 'payment_pending' });
  assert.equal(f.state.bound, true);
  assert.equal(f.state.providerCreates, 1);
  const replayed = await f.handle(request('start'));
  assert.equal(replayed.status, 200);
  assert.deepEqual(await replayed.json(), {
    ...pendingView, gateway: { keyId: settings.RAZORPAY_LIVE_KEY_ID, orderId: providerOrder }
  });
  assert.equal(f.state.providerCreates, 1);
  assert.equal(f.calls.filter(path => path.endsWith('/pilot_bind_checkout_payment_v1')).length, 1);
});

test('start returns a concurrently settled binding after final admission closes without exposing a gateway', async () => {
  const f = fixture();
  f.state.settleAfterOrderRead = true;
  const response = await f.handle(request('start'));
  assert.equal(response.status, 200);
  assert.deepEqual(await response.json(), { ...pendingView, status: 'confirmed', orderId: order });
  assert.deepEqual(f.prepares, [true, true]);
  assert.equal(f.state.records, 0);
});

test('confirmation uses the authenticated bound order, verified signature and exact captured payable', async () => {
  const f = fixture();
  assert.equal((await f.handle(request('start'))).status, 200);
  assert.equal((await f.handle(request('confirm', { providerSignature: 'a'.repeat(64) }))).status, 400);
  assert.ok(!f.calls.includes(`/v1/payments/${providerPayment}`));
  assert.deepEqual(await (await f.handle(request('confirm'))).json(), pendingView);
  assert.equal(f.state.records, 0);
  f.state.visibleCapture = true;
  f.state.capturedAmount = merchandise;
  const mismatch = await f.handle(request('confirm'));
  assert.equal(mismatch.status, 409);
  assert.equal(f.state.records, 0);
  f.state.capturedAmount = payable;
  f.state.closed = true;
  assert.deepEqual(await (await f.handle(request('confirm'))).json(), {
    ...pendingView, status: 'confirmed', orderId: order
  });
  assert.equal(f.prepares.at(-1), false);
  assert.equal(f.state.records, 1);
  assert.equal((await f.handle(request('confirm', { providerSignature: 'a'.repeat(64) }))).status, 400);
  assert.equal(f.state.records, 1);
});

test('status retains late capture settlement during a pause without emitting a gateway', async () => {
  const f = fixture();
  assert.equal((await f.handle(request('start'))).status, 200);
  f.state.closed = true;
  f.state.visibleCapture = true;
  f.state.captureDisposition = 'refund_required';
  const expected = { ...pendingView, status: 'refund_required' };
  assert.deepEqual(await (await f.handle(request('status'))).json(), expected);
  assert.deepEqual(await (await f.handle(request('status'))).json(), expected);
  assert.deepEqual(f.prepares, [true, true, false, false, false]);
  assert.equal(f.state.records, 1);
});

test('customer pilot telemetry uses fixed quote and admission outcomes without payment data', async () => {
  const measurements: PaymentMeasurement[] = [];
  const f = fixture({}, measurement => measurements.push(measurement));
  const disabled = pilotCheckoutPaymentHandler(null, fetch, measurement => measurements.push(measurement));
  await disabled(request('start'));
  await f.handle(request('start', { quoteId: order }));
  f.state.quoteAccepted = false;
  await f.handle(request('start'));
  f.state.quoteAccepted = true;
  f.state.closed = true;
  await f.handle(request('start'));
  f.state.closed = false;
  await f.handle(request('start'));

  assert.deepEqual(measurements.map(({ duration_ms, ...measurement }) => {
    assert.ok(Number.isSafeInteger(duration_ms) && duration_ms >= 0);
    return measurement;
  }), [
    { event: 'zooget_payment_operation', endpoint: 'pilot-checkout-payment', action: 'unknown',
      outcome: 'configuration_disabled', http_status: 503 },
    { event: 'zooget_payment_operation', endpoint: 'pilot-checkout-payment', action: 'start',
      outcome: 'integrity_failure', http_status: 409 },
    { event: 'zooget_payment_operation', endpoint: 'pilot-checkout-payment', action: 'start',
      outcome: 'expected_denial', http_status: 409 },
    { event: 'zooget_payment_operation', endpoint: 'pilot-checkout-payment', action: 'start',
      outcome: 'checkout_paused', http_status: 409 },
    { event: 'zooget_payment_operation', endpoint: 'pilot-checkout-payment', action: 'start',
      outcome: 'pending', http_status: 200 }
  ]);
});
