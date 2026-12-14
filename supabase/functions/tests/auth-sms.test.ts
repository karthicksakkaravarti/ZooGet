import assert from 'node:assert/strict';
import { test } from 'node:test';
import { Webhook } from 'standardwebhooks';
import { authSmsConfig, sendSmsHandler } from '../_shared/auth-sms.ts';
import { zooGetStagingOrigin } from '../_shared/payment-http.ts';

const databaseUrl = 'https://pppppppppppppppppppp.supabase.co';
const recipient = '919123456789';
const otp = '001234';
const secret = `whsec_${Buffer.alloc(32, 1).toString('base64')}`;
const environment: Record<string, string> = {
  SUPABASE_URL: databaseUrl,
  SUPABASE_SERVICE_ROLE_KEY: 'mock-service-key',
  ZOOGET_ENABLE_MSG91_AUTH_SMS: '1',
  ZOOGET_MSG91_AUTH_PROJECT_URL: databaseUrl,
  ZOOGET_AUTH_SMS_HOOK_SECRET: `v1,${secret}`,
  MSG91_AUTH_KEY: 'mock-provider-key',
  MSG91_AUTH_SMS_TEMPLATE_ID: '648a2bb6a24703434c5da242',
  MSG91_AUTH_SMS_OTP_VARIABLE: 'OTP',
};
const eventId = 'msg_test_42';
const payload = JSON.stringify({ user: { phone: `+${recipient}` }, sms: { otp } });
const sender = new Webhook(secret);

function signedRequest(body = payload, time = new Date(), signedBody = body, transportId = eventId) {
  return new Request(`${databaseUrl}/functions/v1/send-sms`, {
    method: 'POST',
    headers: {
      'content-type': 'application/json',
      'webhook-id': transportId,
      'webhook-timestamp': String(Math.floor(time.getTime() / 1000)),
      'webhook-signature': sender.sign(transportId, time, signedBody),
    },
    body,
  });
}

function setup({
  env = environment,
  provider = async (_signal: AbortSignal) => Response.json({ type: 'success', message: 'mock-request-id' }),
  unavailableReceipt,
}: {
  env?: Record<string, string>;
  provider?: (signal: AbortSignal) => Promise<Response>;
  unavailableReceipt?: 'claim' | 'finish';
} = {}) {
  const requests: { url: string; body: Record<string, unknown>; headers: Headers; redirect?: RequestRedirect }[] = [];
  const outcomes: string[] = [];
  const ledger = new Map<string, string>();
  const handler = sendSmsHandler(
    authSmsConfig((key) => env[key]),
    (key, raw, headers) => new Webhook(key).verify(raw, headers),
    async (input, init) => {
      const url = String(input);
      const body = JSON.parse(String(init?.body));
      requests.push({ url, body, headers: new Headers(init?.headers), redirect: init?.redirect });
      if (url === 'https://control.msg91.com/api/v5/flow') return await provider(init!.signal!);
      assert.ok(url.startsWith(`${databaseUrl}/rest/v1/rpc/`));
      const hash = body.p_event_hash;
      if (url.endsWith('/claim_auth_sms_delivery_v1')) {
        if (unavailableReceipt === 'claim') return new Response(null, { status: 502 });
        const existing = ledger.get(hash);
        if (existing) return Response.json(existing);
        ledger.set(hash, 'processing');
        return Response.json('claimed');
      }
      assert.ok(url.endsWith('/finish_auth_sms_delivery_v1'));
      if (unavailableReceipt === 'finish') return new Response(null, { status: 502 });
      ledger.set(hash, body.p_sent ? 'sent' : 'failed');
      return Response.json(true);
    },
    (outcome) => outcomes.push(outcome),
  );
  return { handler, ledger, outcomes, requests };
}

test('requires explicit activation, an exact production project and complete provider configuration', async () => {
  for (const overrides of [
    { ZOOGET_ENABLE_MSG91_AUTH_SMS: '0' },
    { ZOOGET_MSG91_AUTH_PROJECT_URL: `${databaseUrl}/` },
    { SUPABASE_URL: zooGetStagingOrigin, ZOOGET_MSG91_AUTH_PROJECT_URL: zooGetStagingOrigin },
    { SUPABASE_URL: 'https://example.com', ZOOGET_MSG91_AUTH_PROJECT_URL: 'https://example.com' },
    { ZOOGET_AUTH_SMS_HOOK_SECRET: secret },
    { MSG91_AUTH_KEY: '' },
    { MSG91_AUTH_SMS_TEMPLATE_ID: '' },
    { MSG91_AUTH_SMS_OTP_VARIABLE: 'Mobiles' },
  ]) {
    const { handler, requests } = setup({ env: { ...environment, ...overrides } as Record<string, string> });
    const response = await handler(signedRequest());
    assert.equal(response.status, 503);
    assert.equal(response.headers.get('cache-control'), 'no-store');
    assert.deepEqual(await response.json(), { error: { http_code: 503, message: 'SMS delivery unavailable.' } });
    assert.deepEqual(requests, []);
  }
});

test('rejects unsigned, tampered, and expired requests with no outbound calls', async () => {
  const { handler, requests } = setup();
  const invalid = [
    new Request(databaseUrl, { method: 'POST', body: payload }),
    signedRequest(payload.replace(otp, '001235'), new Date(), payload),
    signedRequest(payload, new Date(Date.now() - 10 * 60 * 1_000)),
  ];
  for (const request of invalid) assert.equal((await handler(request)).status, 401);
  const get = await handler(new Request(databaseUrl));
  assert.equal(get.status, 405);
  assert.equal(get.headers.get('allow'), 'POST');
  assert.deepEqual(requests, []);
});

test('rejects invalid signed data and limits the raw body to 20 KiB', async () => {
  const { handler, requests } = setup();
  for (const value of [
    {},
    { user: { phone: '+12125550101' }, sms: { otp } },
    { user: { phone: recipient }, sms: { otp: 123456 } },
    { user: { phone: recipient }, sms: { otp: '12345' } },
    { user: { phone: recipient }, sms: { phone: '+12125550101', otp } },
    { user: { phone: recipient }, sms: { otp }, metadata: { uuid: 'invalid' } },
  ]) assert.equal((await handler(signedRequest(JSON.stringify(value)))).status, 400);
  assert.equal((await handler(signedRequest(`${payload}${' '.repeat(20 * 1024)}`))).status, 413);
  assert.deepEqual(requests, []);
});

test('passes the Supabase-issued OTP to MSG91 exactly once and stores only the event hash and outcome', async () => {
  const { handler, ledger, outcomes, requests } = setup();
  const response = await handler(signedRequest());
  assert.equal(response.status, 200);
  assert.deepEqual(await response.json(), {});
  const duplicate = await handler(signedRequest());
  assert.equal(duplicate.status, 200);
  const [claim, send, finish, replay] = requests;
  assert.equal(requests.length, 4);
  assert.ok(requests.every((request) => request.redirect === 'error'));
  const hash = claim.body.p_event_hash;
  assert.match(String(hash), /^[0-9a-f]{64}$/);
  assert.deepEqual(claim.body, { p_event_hash: hash });
  assert.deepEqual(finish.body, { p_event_hash: hash, p_sent: true });
  assert.deepEqual(replay.body, claim.body);
  assert.deepEqual([...ledger.values()], ['sent']);
  assert.equal(claim.headers.get('authorization'), `Bearer ${environment.SUPABASE_SERVICE_ROLE_KEY}`);
  assert.equal(send.headers.get('authkey'), environment.MSG91_AUTH_KEY);
  assert.equal(send.headers.get('accept'), 'application/json');
  assert.equal(send.headers.get('authorization'), null);
  assert.equal(send.url, 'https://control.msg91.com/api/v5/flow');
  assert.deepEqual(send.body, {
    template_id: environment.MSG91_AUTH_SMS_TEMPLATE_ID,
    recipients: [{ mobiles: recipient, OTP: otp }],
  });
  assert.deepEqual(outcomes, ['provider_accepted']);
});

test('uses the signed SMS recipient and stable Auth action UUID across transport retries', async () => {
  const smsPayload = JSON.stringify({
    metadata: { uuid: '8ac376dd-f7d8-49be-bad1-24de70773add', name: 'send-sms' },
    user: { phone: '918123456789' },
    sms: { phone: `+${recipient}`, otp },
  });
  const { handler, requests } = setup({ env: {
    ...environment,
    SUPABASE_SECRET_KEYS: JSON.stringify({ default: 'sb_secret_mock_service_key' }),
    SUPABASE_SERVICE_ROLE_KEY: '',
  } });
  assert.equal((await handler(signedRequest(smsPayload))).status, 200);
  assert.equal((await handler(signedRequest(smsPayload, new Date(), smsPayload, 'msg_retry_42'))).status, 200);
  assert.equal(requests.filter((request) => request.url.includes('msg91.com')).length, 1);
  assert.deepEqual(requests[1].body.recipients, [{ mobiles: recipient, OTP: otp }]);
  assert.equal(requests[0].headers.get('apikey'), 'sb_secret_mock_service_key');
  assert.equal(requests[0].headers.get('authorization'), null);
  assert.deepEqual(requests[0].body, requests[3].body);
});

test('a concurrent duplicate cannot dispatch the same event', async () => {
  let providerCalls = 0;
  const { handler } = setup({ provider: async () => {
    providerCalls++;
    return Response.json({ type: 'success' });
  } });
  const results = await Promise.all(Array.from({ length: 8 }, async () => (await handler(signedRequest())).status));
  assert.ok(results.includes(200));
  assert.ok(results.every((status) => status === 200 || status === 503));
  assert.equal(providerCalls, 1);
});

test('provider errors never leak their details or retry the same event', async () => {
  const errors = [
    { response: () => Response.json({ type: 'error', message: `${recipient}: ${otp}` }), measured: 'provider_rejected' },
    { response: () => new Response(recipient, { status: 429 }), measured: 'provider_rate_limited' },
    { response: () => new Response(recipient), measured: 'provider_unavailable' },
  ];
  for (const { response, measured } of errors) {
    const { handler, ledger, requests, outcomes } = setup({ provider: async () => response() });
    const rejected = await handler(signedRequest(payload.replace(`+${recipient}`, recipient)));
    assert.equal(rejected.status, 503);
    assert.deepEqual(await rejected.json(), { error: { http_code: 503, message: 'SMS delivery unavailable.' } });
    assert.equal((await handler(signedRequest())).status, 503);
    assert.equal(requests.filter((request) => request.url.includes('msg91.com')).length, 1);
    assert.deepEqual([...ledger.values()], ['failed']);
    assert.deepEqual(outcomes, [measured]);
  }
});

test('an ambiguous provider timeout is bounded and cannot cause a duplicate send', async () => {
  const { handler, ledger, requests, outcomes } = setup({ provider: async (signal) => {
    // Wait for the handler's actual timeout signal while keeping the test task alive.
    return await new Promise((_, reject) => {
      const guard = setTimeout(() => reject(new Error('Provider timeout did not abort')), 3_000);
      signal.addEventListener('abort', () => {
        clearTimeout(guard);
        reject(signal.reason);
      }, { once: true });
    });
  } });
  const started = Date.now();
  assert.equal((await handler(signedRequest())).status, 503);
  assert.ok(Date.now() - started < 3_000);
  assert.deepEqual([...ledger.values()], ['failed']);
  assert.deepEqual(outcomes, ['provider_unavailable']);
  assert.equal((await handler(signedRequest())).status, 503);
  assert.equal(requests.filter((request) => request.url.includes('msg91.com')).length, 1);
});

test('claim failure prevents sending and a failed final receipt preserves the original acceptance', async () => {
  const claim = setup({ unavailableReceipt: 'claim' });
  assert.equal((await claim.handler(signedRequest())).status, 503);
  assert.equal(claim.requests.length, 1);
  const finish = setup({ unavailableReceipt: 'finish' });
  assert.equal((await finish.handler(signedRequest())).status, 200);
  assert.equal((await finish.handler(signedRequest())).status, 503);
  assert.deepEqual([...finish.ledger.values()], ['processing']);
  assert.deepEqual(finish.outcomes, ['provider_accepted', 'receipt_unavailable']);
  assert.equal(finish.requests.filter((request) => request.url.includes('msg91.com')).length, 1);
});
