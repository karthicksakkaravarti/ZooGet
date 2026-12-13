import assert from 'node:assert/strict';
import { createHmac } from 'node:crypto';
import test from 'node:test';
import { checkoutPaymentHandler, paymentConfig, razorpayWebhookHandler } from '../_shared/checkout-payment.ts';
import { zooGetStagingOrigin } from '../_shared/payment-http.ts';

const user = '4052ade7-60af-4a56-888c-0b7d92333c29';
const unapprovedUser = 'f65d65be-c41d-4650-b8ab-100770c6e71a';
const reservationId = '4d41e093-f0da-4ab7-88c9-ae88ee25a307';
const orderId = '950c6bc1-6ab4-403d-b832-561ca1942874';
const receipt = `zg_${reservationId.replaceAll('-', '')}`;
const providerOrder = 'order_TestOne';
const providerPayment = 'pay_TestOne';
const amount = 16700;
const values: Record<string, string> = {
  SUPABASE_URL: zooGetStagingOrigin, SUPABASE_ANON_KEY: 'local-fixture-publishable',
  ZOOGET_ENABLE_RAZORPAY_TEST_PAYMENTS: '1',
  SUPABASE_SERVICE_ROLE_KEY: 'local-fixture-service-role', RAZORPAY_TEST_KEY_ID: 'rzp_test_fixture',
  RAZORPAY_TEST_KEY_SECRET: 'checkout-fixture-secret', RAZORPAY_TEST_WEBHOOK_SECRET: 'webhook-fixture-secret'
};
type TelemetrySink = NonNullable<Parameters<typeof checkoutPaymentHandler>[2]>;
type Measurement = Parameters<TelemetrySink>[0];
type MeasurementSummary = Omit<Measurement, 'event' | 'duration_ms'>;

function sign(secret: string, body: string) {
  return createHmac('sha256', secret).update(body).digest('hex');
}

function checkoutRequest(action: string, fields: Record<string, unknown> = {}, token = 'customer-jwt') {
  return new Request('https://checkout.example.invalid', {
    method: 'POST', headers: token ? { Authorization: `Bearer ${token}` } : {},
    body: JSON.stringify({ action, reservationId, ...fields })
  });
}

function eventBody(envelope: Record<string, unknown> = {}, entity = payment(true)) {
  return JSON.stringify({ ...envelope, event: 'payment.captured', payload: { payment: { entity } } }, null, 2);
}

function signedWebhook(body: string, signature = sign(values.RAZORPAY_TEST_WEBHOOK_SECRET, body)) {
  return new Request('https://webhook.example.invalid', {
    method: 'POST', headers: { 'x-razorpay-signature': signature }, body
  });
}

function payment(captured: boolean, paidAmount = amount) {
  return {
    id: providerPayment, order_id: providerOrder, amount: paidAmount, currency: 'INR', captured,
    status: captured ? 'captured' : 'authorized'
  };
}

function fixture(observe?: TelemetrySink, overrides: Record<string, string> = {}, enqueue?: () => Response) {
  const settings = paymentConfig(key => overrides[key] ?? values[key]);
  let created = false;
  let bound = false;
  let settled = false;
  let createCount = 0;
  let captureCount = 0;
  let lookups = 0;
  let captured = false;
  let paidAmount = amount;
  let loseCreateResponse = false;
  let providerError: Error | undefined;

  const result = () => [{
    reservation_id: reservationId, receipt, amount_paise: amount, provider_order_id: bound ? providerOrder : null,
    status: settled ? 'confirmed' : 'pending', order_id: settled ? orderId : null
  }];
  const razorpayOrder = { id: providerOrder, receipt, amount, currency: 'INR' };

  const fetcher: typeof fetch = async (input, init) => {
    const url = new URL(String(input));
    const headers = new Headers(init?.headers);
    if (url.pathname === '/auth/v1/user') {
      assert.equal(url.origin, zooGetStagingOrigin);
      if (headers.get('authorization') === 'Bearer unapproved-jwt') return Response.json({ id: unapprovedUser });
      return headers.get('authorization') === 'Bearer customer-jwt'
        ? Response.json({ id: user }) : Response.json({}, { status: 401 });
    }
    if (url.pathname.startsWith('/rest/v1/rpc/')) {
      assert.equal(url.origin, zooGetStagingOrigin);
      assert.equal(headers.get('authorization'), `Bearer ${values.SUPABASE_SERVICE_ROLE_KEY}`);
      const body = JSON.parse(String(init?.body));
      switch (url.pathname.split('/').at(-1)) {
        case 'staging_razorpay_checkout_attempt_v1':
          assert.equal(typeof body.p_prepare, 'boolean');
          if (body.p_user_id !== user) return Response.json({ code: 'P0001', message: 'forbidden' }, { status: 400 });
          return Response.json(body.p_reservation_id === reservationId ? result() : []);
        case 'bind_checkout_payment_v1':
          assert.deepEqual(body, { p_user_id: user, p_reservation_id: reservationId, p_provider_order_id: providerOrder,
            p_amount_paise: amount, p_currency: 'INR' });
          bound = true;
          return Response.json(result());
        case 'record_staging_razorpay_capture_v1':
          captureCount++;
          assert.deepEqual(body, { p_provider_order_id: providerOrder, p_provider_payment_id: providerPayment,
            p_amount_paise: amount, p_currency: 'INR' });
          if (!bound) return Response.json([]);
          settled = true;
          return Response.json(result());
        case 'enqueue_staging_razorpay_capture_v1':
          assert.equal(init?.method, 'POST');
          assert.equal(headers.get('apikey'), values.SUPABASE_SERVICE_ROLE_KEY);
          assert.deepEqual(body, { p_provider_order_id: providerOrder, p_provider_payment_id: providerPayment,
            p_amount_paise: amount, p_currency: 'INR' });
          assert.ok(enqueue, 'Unexpected enqueue request');
          return enqueue();
        default: throw new Error('Unexpected database RPC');
      }
    }
    assert.equal(url.origin, 'https://api.razorpay.com');
    if (providerError) throw providerError;
    switch (url.pathname) {
      case '/v1/orders':
        if (init?.method === 'POST') {
          assert.deepEqual(JSON.parse(String(init.body)), { amount, currency: 'INR', receipt, partial_payment: false });
          createCount++;
          created = true;
          if (loseCreateResponse) throw new Error('Simulated provider reply loss after order creation');
          return Response.json(razorpayOrder);
        }
        assert.equal(url.searchParams.get('receipt'), receipt);
        return Response.json({ items: created ? [razorpayOrder] : [] });
      case `/v1/orders/${providerOrder}/payments`:
        return Response.json({ items: captured ? [payment(true, paidAmount)] : [] });
      case `/v1/payments/${providerPayment}`:
        lookups++;
        return Response.json(payment(captured, paidAmount));
      default: throw new Error('Unexpected provider request');
    }
  };

  return {
    handle: checkoutPaymentHandler(settings, fetcher, observe), webhook: razorpayWebhookHandler(settings, fetcher, observe),
    setCapture: (value: boolean, valuePaise = amount) => { captured = value; paidAmount = valuePaise; },
    loseProviderResponse: () => { loseCreateResponse = true; },
    failProvider: (error: Error) => { providerError = error; },
    counts: () => ({ createCount, captureCount, lookups, settled })
  };
}

function assertSingleMeasurement(measurements: Measurement[], expected: MeasurementSummary) {
  assert.equal(measurements.length, 1, 'Each POST has one measurement');
  const { duration_ms, ...summary } = measurements.shift()!;
  assert.ok(Number.isSafeInteger(duration_ms) && duration_ms >= 0, 'Duration is a non-negative integer');
  assert.deepEqual(summary, { event: 'zooget_payment_operation', ...expected });
}

test('the Razorpay handlers require the staging project, the opt-in, and test credentials', async () => {
  for (const override of [
    { SUPABASE_URL: 'https://other.example.invalid' },
    { ZOOGET_ENABLE_RAZORPAY_TEST_PAYMENTS: '0' },
    { RAZORPAY_TEST_KEY_ID: 'rzp_live_fixture' },
    { RAZORPAY_TEST_WEBHOOK_SECRET: '' }
  ]) {
    const configured = { ...values, ZOOGET_ENABLE_RAZORPAY_WEBHOOK_QUEUE: '1', ...override };
    const closed = paymentConfig((name) => configured[name]);
    assert.equal(closed, null);
    const response = await checkoutPaymentHandler(closed)(checkoutRequest('start'));
    assert.equal(response.status, 503);
    assert.deepEqual(await response.json(), { code: 'payment_disabled' });
    assert.equal((await razorpayWebhookHandler(closed)(signedWebhook(eventBody()))).status, 503);
  }
});

test('begin authenticates first and never creates a Razorpay order for another reservation', async () => {
  const f = fixture();
  assert.equal((await f.handle(checkoutRequest('start', {}, ''))).status, 401);
  assert.equal((await f.handle(checkoutRequest('start', {}, 'other-token'))).status, 401);
  assert.equal((await f.handle(checkoutRequest('start', { reservationId: orderId }))).status, 404);
  assert.equal(f.counts().createCount, 0);
});

test('an authenticated account without staging checkout access cannot use Razorpay', async () => {
  const f = fixture();
  for (const action of ['start', 'status', 'confirm']) {
    const response = await f.handle(checkoutRequest(action, {}, 'unapproved-jwt'));
    assert.equal(response.status, 403);
    assert.deepEqual(await response.json(), { code: 'forbidden' });
  }
  assert.deepEqual(f.counts(), { createCount: 0, captureCount: 0, lookups: 0, settled: false });
});

test('begin recovers a lost gateway response by receipt and returns only the server amount and test public key', async () => {
  const f = fixture();
  f.loseProviderResponse();
  const response = await f.handle(checkoutRequest('start', { amountPaise: 1 }));
  assert.equal(response.status, 200);
  assert.deepEqual(await response.json(), {
    reservationId, status: 'pending', orderId: null, amountPaise: amount, currency: 'INR',
    gateway: { keyId: values.RAZORPAY_TEST_KEY_ID, orderId: providerOrder }
  });
  assert.equal((await f.handle(checkoutRequest('start'))).status, 200);
  assert.equal(f.counts().createCount, 1);
});

test('checkout confirmation verifies the signature and requires provider capture before recording the order', async () => {
  const f = fixture();
  await f.handle(checkoutRequest('start'));
  const params = { providerOrderId: providerOrder, providerPaymentId: providerPayment,
    providerSignature: sign(values.RAZORPAY_TEST_KEY_SECRET, `${providerOrder}|${providerPayment}`) };
  assert.equal((await f.handle(checkoutRequest('confirm', { ...params, providerSignature: '0'.repeat(64) }))).status, 400);
  assert.equal((await f.handle(checkoutRequest('confirm', { ...params, providerOrderId: 'order_Other' }))).status, 400);
  assert.equal(f.counts().lookups, 0);

  const pending = await f.handle(checkoutRequest('confirm', params));
  assert.equal((await pending.json()).status, 'pending');
  assert.equal(f.counts().captureCount, 0);

  f.setCapture(true);
  const confirmed = await f.handle(checkoutRequest('confirm', params));
  assert.deepEqual(await confirmed.json(), { reservationId, status: 'confirmed', orderId, amountPaise: amount, currency: 'INR', gateway: null });
  await f.handle(checkoutRequest('confirm', params));
  assert.equal(f.counts().captureCount, 1);
});

test('status reconciles through Razorpay if a webhook was missed and rejects a mismatched payment', async () => {
  const f = fixture();
  await f.handle(checkoutRequest('start'));
  f.setCapture(true, amount + 1);
  assert.equal((await f.handle(checkoutRequest('status'))).status, 409);
  assert.equal(f.counts().captureCount, 0);
  f.setCapture(true);
  const status = await f.handle(checkoutRequest('status'));
  assert.equal((await status.json()).orderId, orderId);
  assert.equal(f.counts().captureCount, 1);
});

test('webhooks verify the raw bytes and acknowledge captures for orders outside ZooGet', async () => {
  const f = fixture();
  const raw = eventBody();
  assert.equal((await f.webhook(signedWebhook(raw + '\n', sign(values.RAZORPAY_TEST_WEBHOOK_SECRET, raw)))).status, 401);
  assert.equal(f.counts().captureCount, 0);
  assert.deepEqual(await (await f.webhook(signedWebhook(raw))).json(), { received: true });
  assert.equal(f.counts().settled, false);
  await f.handle(checkoutRequest('start'));
  assert.deepEqual(await (await f.webhook(signedWebhook(raw))).json(), { received: true });
  assert.equal((await f.webhook(signedWebhook(raw))).status, 200);
  assert.equal((await (await f.handle(checkoutRequest('status'))).json()).orderId, orderId);
});

test('non-capture events are acknowledged without making an order and oversized bodies fail closed', async () => {
  const f = fixture();
  assert.equal((await f.webhook(signedWebhook(JSON.stringify({ event: 'payment.authorized' })))).status, 200);
  assert.equal((await f.webhook(signedWebhook('x'.repeat(65_537)))).status, 413);
  assert.equal(f.counts().captureCount, 0);
});

test('telemetry distinguishes pending checkout, expected denial, and provider dependency failure', async () => {
  const measurements: Measurement[] = [];
  const f = fixture(measurement => measurements.push(measurement));
  const endpoint = 'checkout-payment';
  const pending = await f.handle(checkoutRequest('start', { account_note: 'private customer payload' }));
  assert.equal(pending.status, 200);
  assert.equal((await pending.json()).status, 'pending');
  assertSingleMeasurement(measurements, { endpoint, action: 'start', outcome: 'pending', http_status: 200 });

  const denied = await f.handle(checkoutRequest('status', {}, 'unapproved-jwt'));
  assert.equal(denied.status, 403);
  assert.deepEqual(await denied.json(), { code: 'forbidden' });
  assertSingleMeasurement(measurements, { endpoint, action: 'status', outcome: 'expected_denial', http_status: 403 });

  f.failProvider(new Error(`Provider transport failed with ${providerPayment} and customer-jwt`));
  const dependency = await f.handle(checkoutRequest('status'));
  assert.equal(dependency.status, 503);
  assert.deepEqual(await dependency.json(), { code: 'payment_pending' });
  assertSingleMeasurement(measurements, { endpoint, action: 'status', outcome: 'dependency_failure', http_status: 503 });
});

test('telemetry reduces unknown checkout input and configuration state to fixed labels', async () => {
  const measurements: Measurement[] = [];
  const observe: TelemetrySink = measurement => measurements.push(measurement);
  const endpoint = 'checkout-payment';
  const bad = await fixture(observe).handle(checkoutRequest('private client action', {
    account_note: 'private customer payload', providerOrderId: providerOrder
  }));
  assert.equal(bad.status, 400);
  assert.deepEqual(await bad.json(), { code: 'invalid_request' });
  assertSingleMeasurement(measurements, { endpoint, action: 'unknown', outcome: 'expected_denial', http_status: 400 });

  const disabled = await checkoutPaymentHandler(null, undefined, observe)(checkoutRequest('start'));
  assert.equal(disabled.status, 503);
  assert.deepEqual(await disabled.json(), { code: 'payment_disabled' });
  assertSingleMeasurement(measurements, {
    endpoint, action: 'unknown', outcome: 'configuration_disabled', http_status: 503
  });
});

test('only matched and verified captures include valid signed envelope age', async (context) => {
  const now = Date.UTC(2026, 11, 12, 8, 0, 0, 400);
  context.mock.timers.enable({ apis: ['Date'], now });
  const epoch = Math.floor(now / 1000);
  const envelopeTime = epoch - 46;
  const measurements: Measurement[] = [];
  const f = fixture(measurement => measurements.push(measurement));
  const endpoint = 'razorpay-webhook';
  const capture = { endpoint, action: 'capture', http_status: 200 } as const;
  const raw = eventBody({ created_at: envelopeTime, account_id: 'private provider account' });
  const invalidSignature = await f.webhook(signedWebhook(raw, '0'.repeat(64)));
  assert.equal(invalidSignature.status, 401);
  assertSingleMeasurement(measurements, {
    endpoint, action: 'unknown', outcome: 'signature_rejected', http_status: 401
  });

  const unmatched = await f.webhook(signedWebhook(raw));
  assert.equal(unmatched.status, 200);
  assert.deepEqual(await unmatched.json(), { received: true });
  assertSingleMeasurement(measurements, { ...capture, outcome: 'unmatched' });

  assert.equal((await f.handle(checkoutRequest('start'))).status, 200);
  assertSingleMeasurement(measurements, {
    endpoint: 'checkout-payment', action: 'start', outcome: 'pending', http_status: 200
  });
  for (let attempt = 0; attempt < 2; attempt++) {
    const matched = await f.webhook(signedWebhook(raw));
    assert.equal(matched.status, 200);
    assert.deepEqual(await matched.json(), { received: true });
    assertSingleMeasurement(measurements, { ...capture, outcome: 'acknowledged', event_age_seconds: 46 });
  }

  for (const createdAt of [undefined, String(envelopeTime), envelopeTime + 0.25, epoch + 1, epoch - 604_801, 0]) {
    const entity = { ...payment(true), created_at: envelopeTime };
    const envelope = { created_at: createdAt, account_id: 'private provider account' };
    const response = await f.webhook(signedWebhook(eventBody(envelope, entity)));
    assert.equal(response.status, 200);
    assert.deepEqual(await response.json(), { received: true });
    assertSingleMeasurement(measurements, { ...capture, outcome: 'acknowledged' });
  }
});

test('telemetry labels a signed non-capture event without forwarding its name or body', async () => {
  const measurements: Measurement[] = [];
  const f = fixture(measurement => measurements.push(measurement));
  const ignored = await f.webhook(signedWebhook(JSON.stringify({
    event: 'private unrecognized provider event', created_at: Math.floor(Date.now() / 1000) - 14,
    payload: { providerPaymentId: providerPayment }
  })));
  assert.equal(ignored.status, 200);
  assert.deepEqual(await ignored.json(), { received: true });
  assertSingleMeasurement(measurements, {
    endpoint: 'razorpay-webhook', action: 'other', outcome: 'ignored', http_status: 200
  });
});

test('telemetry sink failures preserve responses from both payment handlers', async () => {
  for (const rejectAsynchronously of [false, true]) {
    let observations = 0;
    const failure = new Error('Fixture observation failure');
    const f = fixture(() => {
      observations++;
      if (rejectAsynchronously) return Promise.reject(failure);
      throw failure;
    });
    const checkout = await f.handle(checkoutRequest('start'));
    assert.equal(checkout.status, 200);
    assert.deepEqual(await checkout.json(), {
      reservationId, status: 'pending', orderId: null, amountPaise: amount, currency: 'INR',
      gateway: { keyId: values.RAZORPAY_TEST_KEY_ID, orderId: providerOrder }
    });
    const webhook = await f.webhook(signedWebhook(eventBody()));
    assert.equal(webhook.status, 200);
    assert.deepEqual(await webhook.json(), { received: true });
    assert.equal(observations, 2);
  }
});

test('OPTIONS and other non-POST requests produce no telemetry', async () => {
  const measurements: Measurement[] = [];
  const f = fixture(measurement => measurements.push(measurement));
  for (const method of ['OPTIONS', 'GET']) {
    const request = () => new Request('https://payment.example.invalid', { method });
    assert.equal((await f.handle(request())).status, method === 'OPTIONS' ? 204 : 405);
    assert.equal((await f.webhook(request())).status, 405);
  }
  assert.deepEqual(measurements, []);
});

const queueEnabled = { ZOOGET_ENABLE_RAZORPAY_WEBHOOK_QUEUE: '1' };

test('a lost response after enqueue requests a retry and the replay acknowledges the same capture', async context => {
  const now = Date.UTC(2026, 11, 12, 9);
  context.mock.timers.enable({ apis: ['Date'], now });
  const raw = eventBody({ created_at: Math.floor(now / 1000) - 42 });
  const measurements: Measurement[] = [];
  let requests = 0;
  let durableReceipts = 0;
  const f = fixture(measurement => measurements.push(measurement), queueEnabled, () => {
    requests++;
    if (durableReceipts === 0) {
      durableReceipts++;
      throw new TypeError('Response lost after committing the durable receipt');
    }
    return Response.json('queued');
  });

  const badSignature = await f.webhook(signedWebhook(raw, '0'.repeat(64)));
  assert.equal(badSignature.status, 401);
  assert.equal(requests, 0);
  assertSingleMeasurement(measurements, {
    endpoint: 'razorpay-webhook', action: 'unknown', outcome: 'signature_rejected', http_status: 401
  });

  const interrupted = await f.webhook(signedWebhook(raw));
  assert.equal(interrupted.status, 503);
  assert.deepEqual(await interrupted.json(), { code: 'payment_pending' });
  assert.equal(durableReceipts, 1);
  assertSingleMeasurement(measurements, {
    endpoint: 'razorpay-webhook', action: 'capture', outcome: 'dependency_failure', http_status: 503
  });

  const replay = await f.webhook(signedWebhook(raw));
  assert.equal(replay.status, 200);
  assert.deepEqual(await replay.json(), { received: true });
  assert.equal(requests, 2);
  assert.equal(durableReceipts, 1);
  assert.equal(f.counts().captureCount, 0, 'Queued webhooks do not call direct settlement');
  assertSingleMeasurement(measurements, {
    endpoint: 'razorpay-webhook', action: 'capture', outcome: 'queued', http_status: 200, event_age_seconds: 42
  });
});

test('queued webhooks acknowledge only the permitted scalar receipt outcomes', async context => {
  const now = Date.UTC(2026, 11, 12, 9);
  context.mock.timers.enable({ apis: ['Date'], now });
  const raw = eventBody({ created_at: Math.floor(now / 1000) - 26 });
  const measurements: Measurement[] = [];
  const outcomes = ['acknowledged', 'refund_required', 'needs_review', 'unmatched'] as const;
  let index = 0;
  const f = fixture(measurement => measurements.push(measurement), queueEnabled, () => Response.json(outcomes[index++]));

  for (const outcome of outcomes) {
    const response = await f.webhook(signedWebhook(raw));
    assert.equal(response.status, 200);
    assert.deepEqual(await response.json(), { received: true });
    assertSingleMeasurement(measurements, {
      endpoint: 'razorpay-webhook', action: 'capture', outcome, http_status: 200,
      ...(outcome === 'unmatched' ? {} : { event_age_seconds: 26 })
    });
  }
  assert.equal(f.counts().captureCount, 0);
});

test('queued receipt mismatches are rejected and invalid database results stay retryable', async () => {
  const measurements: Measurement[] = [];
  const failures = [
    { reply: Response.json({ code: 'P0001', message: 'payment_mismatch' }, { status: 400 }), status: 409,
      code: 'payment_mismatch', outcome: 'integrity_failure' },
    { reply: Response.json({ code: 'P0001', message: 'forbidden' }, { status: 403 }), status: 503,
      code: 'payment_pending', outcome: 'dependency_failure' },
    { reply: Response.json(['queued']), status: 503, code: 'payment_pending', outcome: 'dependency_failure' },
    { reply: Response.json({ status: 'queued' }), status: 503, code: 'payment_pending', outcome: 'dependency_failure' },
    { reply: Response.json('arbitrary private database value'), status: 503,
      code: 'payment_pending', outcome: 'dependency_failure' }
  ] as const;
  let index = 0;
  const f = fixture(measurement => measurements.push(measurement), queueEnabled, () => failures[index++].reply);

  for (const { status, code, outcome } of failures) {
    const response = await f.webhook(signedWebhook(eventBody()));
    assert.equal(response.status, status);
    assert.deepEqual(await response.json(), { code });
    assertSingleMeasurement(measurements, {
      endpoint: 'razorpay-webhook', action: 'capture', outcome, http_status: status
    });
  }
  assert.equal(f.counts().captureCount, 0);
});

test('only the exact queue opt-in changes webhook behavior and checkout still settles directly', async () => {
  for (const value of ['', '0', 'true', ' 1']) {
    const f = fixture(undefined, { ZOOGET_ENABLE_RAZORPAY_WEBHOOK_QUEUE: value });
    assert.equal((await f.handle(checkoutRequest('start'))).status, 200);
    assert.equal((await f.webhook(signedWebhook(eventBody()))).status, 200);
    assert.equal(f.counts().captureCount, 1);
    assert.equal(f.counts().settled, true);
  }

  const f = fixture(undefined, queueEnabled);
  assert.equal((await f.handle(checkoutRequest('start'))).status, 200);
  f.setCapture(true);
  const checkoutStatus = await f.handle(checkoutRequest('status'));
  assert.equal(checkoutStatus.status, 200);
  assert.equal((await checkoutStatus.json()).status, 'confirmed');
  assert.equal(f.counts().captureCount, 1);
});
