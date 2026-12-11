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
const config = paymentConfig((key) => values[key]);

function sign(secret: string, body: string) {
  return createHmac('sha256', secret).update(body).digest('hex');
}

function checkoutRequest(action: string, fields: Record<string, unknown> = {}, token = 'customer-jwt') {
  return new Request('https://checkout.example.invalid', {
    method: 'POST', headers: token ? { Authorization: `Bearer ${token}` } : {},
    body: JSON.stringify({ action, reservationId, ...fields })
  });
}

function eventBody() {
  return JSON.stringify({ event: 'payment.captured', payload: { payment: { entity: payment(true) } } }, null, 2);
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

function fixture() {
  let created = false;
  let bound = false;
  let settled = false;
  let createCount = 0;
  let captureCount = 0;
  let lookups = 0;
  let captured = false;
  let paidAmount = amount;
  let loseCreateResponse = false;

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
        default: throw new Error('Unexpected database RPC');
      }
    }
    assert.equal(url.origin, 'https://api.razorpay.com');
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
    handle: checkoutPaymentHandler(config, fetcher), webhook: razorpayWebhookHandler(config, fetcher),
    setCapture: (value: boolean, valuePaise = amount) => { captured = value; paidAmount = valuePaise; },
    loseProviderResponse: () => { loseCreateResponse = true; },
    counts: () => ({ createCount, captureCount, lookups, settled })
  };
}

test('the Razorpay handlers require the staging project, the opt-in, and test credentials', async () => {
  for (const override of [
    { SUPABASE_URL: 'https://other.example.invalid' },
    { ZOOGET_ENABLE_RAZORPAY_TEST_PAYMENTS: '0' },
    { RAZORPAY_TEST_KEY_ID: 'rzp_live_fixture' },
    { RAZORPAY_TEST_WEBHOOK_SECRET: '' }
  ]) {
    const configured = { ...values, ...override };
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
