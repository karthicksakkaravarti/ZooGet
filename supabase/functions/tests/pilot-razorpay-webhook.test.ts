import assert from 'node:assert/strict';
import { createHmac } from 'node:crypto';
import test from 'node:test';
import { zooGetStagingOrigin } from '../_shared/payment-http.ts';
import { pilotPaymentConfig } from '../_shared/pilot-payment-config.ts';
import { pilotRazorpayWebhookConfig, pilotRazorpayWebhookHandler } from '../_shared/pilot-razorpay-webhook.ts';

const project = 'https://abcdefghijklmnopqrst.supabase.co';
const accountId = 'acc_PilotFixture';
const orderId = 'order_PilotFixture';
const paymentId = 'pay_PilotFixture';
const amount = 9095;
const environment: Record<string, string> = {
  SUPABASE_URL: project,
  SUPABASE_ANON_KEY: 'fixture-publishable',
  SUPABASE_SERVICE_ROLE_KEY: 'fixture-service',
  ZOOGET_ENABLE_RAZORPAY_PILOT_PAYMENTS: '1',
  ZOOGET_ENABLE_RAZORPAY_PILOT_WEBHOOK: '1',
  ZOOGET_PILOT_RAZORPAY_SUPABASE_URL: project,
  RAZORPAY_LIVE_KEY_ID: 'rzp_live_fixture',
  RAZORPAY_LIVE_KEY_SECRET: 'fixture-payment-secret',
  RAZORPAY_LIVE_ACCOUNT_ID: accountId,
  RAZORPAY_LIVE_WEBHOOK_SECRET: 'fixture-webhook-secret'
};

const settings = (overrides: Record<string, string> = {}) => (key: string) => overrides[key] ?? environment[key];

function signedEnvelope(fields: Record<string, unknown> = {}, payment: Record<string, unknown> = {}) {
  return JSON.stringify({
    entity: 'event', account_id: accountId, event: 'payment.captured', created_at: Math.floor(Date.now() / 1000) - 2,
    payload: { payment: { entity: {
      entity: 'payment', id: paymentId, order_id: orderId, amount, currency: 'INR', status: 'captured', captured: true,
      email: 'synthetic@example.invalid', contact: 'synthetic-contact', notes: { address: 'synthetic' }, ...payment
    } } }, ...fields
  }, null, 2);
}

function webhook(body: string, signedBody = body) {
  const signature = createHmac('sha256', environment.RAZORPAY_LIVE_WEBHOOK_SECRET).update(signedBody).digest('hex');
  return new Request('https://zooget.example.invalid/webhook', {
    method: 'POST', headers: { 'X-Razorpay-Signature': signature }, body
  });
}

test('pilot gateway requires the matching hosted project, live key and explicit activation', () => {
  const config = pilotPaymentConfig(settings());
  assert.equal(config?.databaseUrl, project);
  assert.equal(config?.razorpay.keyId, 'rzp_live_fixture');
  const invalidConfigurations: Record<string, string>[] = [
    { ZOOGET_ENABLE_RAZORPAY_PILOT_PAYMENTS: '0' },
    { SUPABASE_URL: zooGetStagingOrigin, ZOOGET_PILOT_RAZORPAY_SUPABASE_URL: zooGetStagingOrigin },
    { SUPABASE_URL: `${project}:443`, ZOOGET_PILOT_RAZORPAY_SUPABASE_URL: `${project}:443` },
    { SUPABASE_URL: `${project}/`, ZOOGET_PILOT_RAZORPAY_SUPABASE_URL: `${project}/` },
    { SUPABASE_URL: `${project}\n`, ZOOGET_PILOT_RAZORPAY_SUPABASE_URL: `${project}\n` },
    { SUPABASE_URL: 'http://localhost:54321', ZOOGET_PILOT_RAZORPAY_SUPABASE_URL: 'http://localhost:54321' },
    { ZOOGET_PILOT_RAZORPAY_SUPABASE_URL: 'https://01234567890123456789.supabase.co' },
    { RAZORPAY_LIVE_KEY_ID: 'rzp_test_fixture' },
    { SUPABASE_SERVICE_ROLE_KEY: 'fixture-publishable' },
    { RAZORPAY_LIVE_KEY_SECRET: '' }
  ];
  for (const change of invalidConfigurations) {
    assert.equal(pilotPaymentConfig(settings(change)), null);
  }
  assert.equal(pilotRazorpayWebhookConfig(settings({ RAZORPAY_LIVE_ACCOUNT_ID: '' })), null);
  assert.equal(pilotRazorpayWebhookConfig(settings({ RAZORPAY_LIVE_WEBHOOK_SECRET: 'fixture-payment-secret' })), null);
  assert.equal(pilotRazorpayWebhookConfig(settings({ ZOOGET_ENABLE_RAZORPAY_PILOT_WEBHOOK: '0' })), null);
  assert.equal(pilotRazorpayWebhookConfig(settings({
    SUPABASE_URL: zooGetStagingOrigin, ZOOGET_PILOT_RAZORPAY_SUPABASE_URL: zooGetStagingOrigin
  })), null);
  assert.equal(pilotRazorpayWebhookConfig(settings({
    ZOOGET_ENABLE_RAZORPAY_PILOT_PAYMENTS: '0', RAZORPAY_LIVE_KEY_SECRET: '', RAZORPAY_LIVE_KEY_ID: ''
  }))?.accountId, accountId);
});

test('pilot webhook prevents unsigned, altered, cross-account and disabled requests from reaching the database', async () => {
  const noFetch: typeof fetch = async () => assert.fail('Unexpected outbound request');
  const handler = pilotRazorpayWebhookHandler(pilotRazorpayWebhookConfig(settings()), noFetch);
  const body = signedEnvelope();
  function unsigned() { return new Request('https://zooget.example.invalid/webhook', { method: 'POST', body }); }
  const disabled = pilotRazorpayWebhookHandler(pilotRazorpayWebhookConfig(settings({ RAZORPAY_LIVE_WEBHOOK_SECRET: '' })), noFetch);
  assert.equal((await disabled(webhook(body))).status, 503);
  assert.equal((await handler(unsigned())).status, 401);
  assert.equal((await handler(webhook(body.replace('9095', '9096'), body))).status, 401);
  assert.equal((await handler(webhook(signedEnvelope({ account_id: 'acc_OtherMerchant' })))).status, 403);
  assert.equal((await handler(webhook(signedEnvelope({}, { status: 'authorized' })))).status, 409);
  assert.equal((await handler(webhook(signedEnvelope({}, { order_id: 'not-an-order' })))).status, 409);
  assert.equal((await handler(webhook(signedEnvelope({}, { amount: 100.5 })))).status, 409);
  assert.equal((await handler(webhook(' '.repeat(65_537)))).status, 413);
  for (const event of [signedEnvelope({ event: 'payment.authorized' }), signedEnvelope({}, { order_id: null })]) {
    const response = await handler(webhook(event));
    assert.equal(response.status, 200);
    assert.deepEqual(await response.json(), { received: true });
  }
});

test('verified webhook acknowledges only durable decisions and sends only captured financial evidence', async () => {
  type Sink = NonNullable<Parameters<typeof pilotRazorpayWebhookHandler>[2]>;
  const seen: Parameters<Sink>[0][] = [];
  let outcome: unknown = 'acknowledged';
  let databaseStatus = 200;
  let expectedCurrency = 'INR';
  let calls = 0;
  const handler = pilotRazorpayWebhookHandler(pilotRazorpayWebhookConfig(settings()), async (input, init) => {
    calls++;
    assert.equal(String(input), `${project}/rest/v1/rpc/pilot_receive_razorpay_capture_v1`);
    assert.equal(init?.method, 'POST');
    assert.equal(init?.redirect, 'error');
    const headers = new Headers(init?.headers);
    assert.equal(headers.get('apikey'), 'fixture-service');
    assert.equal(headers.get('authorization'), 'Bearer fixture-service');
    assert.deepEqual(JSON.parse(String(init?.body)), {
      p_provider_order_id: orderId, p_provider_payment_id: paymentId, p_amount_paise: amount, p_currency: expectedCurrency
    });
    return Response.json(outcome, { status: databaseStatus });
  }, (measurement) => { seen.push(measurement); });

  for (const stored of ['acknowledged', 'unmatched', 'refund_required', 'needs_review']) {
    outcome = stored;
    expectedCurrency = stored === 'needs_review' ? 'USD' : 'INR';
    const response = await handler(webhook(signedEnvelope({}, { currency: expectedCurrency })));
    assert.equal(response.status, 200);
    assert.equal(response.headers.get('cache-control'), 'no-store');
    assert.deepEqual(await response.json(), { received: true });
    assert.equal(seen.at(-1)?.outcome, stored);
  }

  expectedCurrency = 'INR';
  outcome = 'unexpected_result';
  assert.equal((await handler(webhook(signedEnvelope()))).status, 503);
  databaseStatus = 500;
  const failed = await handler(webhook(signedEnvelope()));
  assert.equal(failed.status, 503);
  assert.deepEqual(await failed.json(), { code: 'payment_pending' });
  assert.equal(calls, 6);
  assert(seen.every((item) => item.endpoint === 'pilot-razorpay-webhook'));
  assert(!JSON.stringify(seen).includes(paymentId));
  assert(!JSON.stringify(seen).includes(accountId));
});

test('modern Supabase keys use the private API key without a JWT bearer for the database', async () => {
  const config = settings({
    SUPABASE_PUBLISHABLE_KEYS: JSON.stringify({ default: 'sb_publishable_pilot_fixture' }),
    SUPABASE_SECRET_KEYS: JSON.stringify({ default: 'sb_secret_pilot_fixture' }),
    SUPABASE_ANON_KEY: '', SUPABASE_SERVICE_ROLE_KEY: ''
  });
  assert.equal(pilotPaymentConfig(config)?.anonKey, 'sb_publishable_pilot_fixture');
  let invoked = false;
  const handler = pilotRazorpayWebhookHandler(pilotRazorpayWebhookConfig(config), async (_input, init) => {
    invoked = true;
    const headers = new Headers(init?.headers);
    assert.equal(headers.get('apikey'), 'sb_secret_pilot_fixture');
    assert.equal(headers.get('authorization'), null);
    return Response.json('acknowledged');
  });
  assert.equal((await handler(webhook(signedEnvelope()))).status, 200);
  assert.equal(invoked, true);
});
