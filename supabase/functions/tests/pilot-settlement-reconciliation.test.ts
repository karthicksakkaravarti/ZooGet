import assert from 'node:assert/strict';
import test from 'node:test';
import { pilotSettlementConfig, pilotSettlementHandler } from '../_shared/pilot-settlement-reconciliation.ts';

const project = 'https://abcdefghijklmnopqrst.supabase.co';
const staging = 'https://ylmsejecbgavymaqscjt.supabase.co';
const actorId = 'f4000000-0000-4000-8000-000000000001';
const caseId = 'f4000000-0000-4000-8000-000000000002';
const day = '2026-12-14';
const environment = {
  SUPABASE_URL: project,
  ZOOGET_PILOT_RAZORPAY_SUPABASE_URL: project,
  SUPABASE_PUBLISHABLE_KEYS: JSON.stringify({ default: 'sb_publishable_fixture' }),
  SUPABASE_SECRET_KEYS: JSON.stringify({ default: 'sb_secret_fixture' }),
  RAZORPAY_LIVE_KEY_ID: 'rzp_live_fixture',
  RAZORPAY_LIVE_KEY_SECRET: 'provider-secret',
  ZOOGET_ENABLE_RAZORPAY_PILOT_SETTLEMENTS: '1'
};

function configure(overrides: Record<string, string | undefined> = {}) {
  const values: Record<string, string | undefined> = { ...environment, ...overrides };
  return pilotSettlementConfig((key) => values[key]);
}

function staffAuthorization(aal: 'aal1' | 'aal2') {
  const claims = { sub: actorId, iss: project + '/auth/v1', session_id: actorId, role: 'authenticated', aal };
  return 'Bearer fixture.' + Buffer.from(JSON.stringify(claims)).toString('base64url') + '.signature';
}

function request(body: unknown = { day }, authorization = staffAuthorization('aal2')) {
  return new Request('https://example.invalid/functions/v1/pilot-settlement-reconciliation', {
    method: 'POST', headers: { authorization }, body: JSON.stringify(body)
  });
}

const payment = {
  entity_id: 'pay_ZooGetPayment', type: 'payment', amount: 10_000,
  fee: 190, tax: 32, credit: 9_810, debit: 0, currency: 'INR',
  settled: true, on_hold: false, settlement_id: 'setl_MainBatch', settlement_utr: 'FixtureRef01',
  payment_id: null, order_id: 'order_ZooGetOrder', notes: { internal: 'do not return this' },
  description: 'Unnecessary provider description'
};
const refund = {
  ...payment, entity_id: 'rfnd_ZooGetRefund', type: 'refund', amount: 2_000,
  debit: 2_000, credit: 0, fee: 0, tax: 0, payment_id: payment.entity_id
};
const remoteRow = {
  ...payment, entity_id: 'pay_Unrelated', order_id: 'order_Unrelated',
  amount: 500, credit: 500, fee: 0, tax: 0
};
const captureEvidence = {
  kind: 'payment', provider_id: payment.entity_id, provider_payment_id: payment.entity_id,
  provider_order_id: payment.order_id, case_id: caseId, amount_paise: 10_000, currency: 'INR', verified: true
};
const refundEvidence = {
  ...captureEvidence, kind: 'refund', provider_id: refund.entity_id, amount_paise: 2_000
};

type Fixture = {
  items?: Record<string, unknown>[];
  ledger?: Record<string, unknown>[];
  batch?: Record<string, unknown>;
  access?: boolean[];
  invalidPage?: boolean;
  repeatPages?: boolean;
};

function fixture({
  items = [payment, refund, remoteRow, { ...remoteRow, entity_id: 'pay_UnrelatedBatch', settlement_id: 'setl_Hidden' }],
  ledger = [captureEvidence, refundEvidence], batch = {},
  access = [true, true], invalidPage = false, repeatPages = false
}: Fixture = {}) {
  const calls: URL[] = [];
  const rpcCalls: Record<string, unknown>[] = [];
  let accessIndex = 0;
  const fetcher: typeof fetch = async (input, init) => {
    assert.equal(typeof input, 'string');
    const url = new URL(String(input));
    calls.push(url);
    assert.equal(init?.redirect, 'error');
    const headers = new Headers(init?.headers);
    if (url.origin === project) {
      if (url.pathname === '/auth/v1/user') {
        assert.equal(headers.get('authorization'), staffAuthorization('aal2'));
        assert.equal(headers.get('apikey'), 'sb_publishable_fixture');
        return Response.json({ id: actorId });
      }
      assert.equal(headers.get('authorization'), null);
      assert.equal(headers.get('apikey'), 'sb_secret_fixture');
      assert.equal(init?.method, 'POST');
      const args = JSON.parse(String(init.body));
      assert.equal(args.p_user_id, actorId);
      if (url.pathname === '/rest/v1/rpc/pilot_settlement_access_v1') {
        return Response.json(access[accessIndex++]);
      }
      assert.equal(url.pathname, '/rest/v1/rpc/pilot_settlement_evidence_v1');
      rpcCalls.push(args);
      assert(args.p_payment_ids.length <= 100 && args.p_refund_ids.length <= 100);
      return Response.json(ledger.filter((row) =>
        (row.kind === 'payment' ? args.p_payment_ids : args.p_refund_ids).includes(row.provider_id)));
    }

    assert.equal(url.origin, 'https://api.razorpay.com');
    assert.equal(init?.method, 'GET');
    assert.equal(headers.get('authorization'), `Basic ${btoa('rzp_live_fixture:provider-secret')}`);
    assert.equal(headers.get('apikey'), null);
    if (url.pathname === '/v1/settlements/recon/combined') {
      assert.equal(url.searchParams.get('year'), '2026');
      assert.equal(url.searchParams.get('month'), '12');
      assert.equal(url.searchParams.get('day'), '14');
      assert.equal(url.searchParams.get('count'), '100');
      const skip = Number(url.searchParams.get('skip'));
      const page = items.slice(repeatPages ? 0 : skip, (repeatPages ? 0 : skip) + 100);
      return Response.json({ entity: 'collection', count: invalidPage ? page.length + 1 : page.length, items: page });
    }
    assert.equal(url.pathname, '/v1/settlements/setl_MainBatch');
    return Response.json({
      id: 'setl_MainBatch', entity: 'settlement', currency: 'INR', amount: 8_310,
      status: 'processed', utr: 'FixtureRef01', ...batch
    });
  };
  return { calls, rpcCalls, run: pilotSettlementHandler(configure(), fetcher) };
}

test('settlement mode requires independent opt-in, an exact non-staging project and a live key', async () => {
  for (const override of [
    { ZOOGET_ENABLE_RAZORPAY_PILOT_SETTLEMENTS: undefined },
    { SUPABASE_URL: staging, ZOOGET_PILOT_RAZORPAY_SUPABASE_URL: staging },
    { ZOOGET_PILOT_RAZORPAY_SUPABASE_URL: staging },
    { RAZORPAY_LIVE_KEY_ID: 'rzp_test_fixture' }
  ]) {
    assert.equal(configure(override), null);
  }
  const fail = pilotSettlementHandler({ ...configure()!, databaseUrl: staging }, async () => {
    assert.fail('Disabled report dispatched a request');
  });
  const response = await fail(request());
  assert.equal(response.status, 503);
  assert.deepEqual(await response.json(), { code: 'settlement_disabled' });
});

test('authorization precedes provider requests and is checked again before the report is returned', async () => {
  const denied = fixture({ access: [false] });
  const forbidden = await denied.run(request());
  assert.equal(forbidden.status, 403);
  assert.deepEqual(denied.calls.map(({ pathname }) => pathname), [
    '/auth/v1/user', '/rest/v1/rpc/pilot_settlement_access_v1'
  ]);
  const noToken = fixture();
  assert.equal((await noToken.run(request({ day }, ''))).status, 401);
  assert.equal(noToken.calls.length, 0);
  const revoked = fixture({ access: [true, false] });
  const withheld = await revoked.run(request());
  assert.equal(withheld.status, 403);
  assert.deepEqual(await withheld.json(), { code: 'forbidden' });
});

test('settlement reports require verified AAL2 before any privileged call', async () => {
  const auth = staffAuthorization('aal1');
  let authCalls = 0;
  const run = pilotSettlementHandler(configure(), async (input, options) => {
    assert.equal(String(input), project + '/auth/v1/user');
    assert.equal(new Headers(options?.headers).get('authorization'), auth);
    authCalls += 1;
    return Response.json({ id: actorId });
  });

  const response = await run(request({ day }, auth));
  assert.equal(response.status, 403);
  assert.deepEqual(await response.json(), { code: 'mfa_required' });
  assert.equal(authCalls, 1);
});

test('the report matches captures and refunds across dates and keeps unrelated merchant activity private', async () => {
  const { run, calls, rpcCalls } = fixture();
  const response = await run(request());
  assert.equal(response.status, 200);
  assert.equal(response.headers.get('cache-control'), 'no-store');
  assert.deepEqual(rpcCalls[0].p_refund_ids, ['rfnd_ZooGetRefund']);
  assert.deepEqual(rpcCalls[0].p_payment_ids, ['pay_ZooGetPayment', 'pay_Unrelated', 'pay_UnrelatedBatch']);
  const report = await response.json();
  assert.deepEqual(report, {
    day, currency: 'INR', rowCount: 3, unattributedRowCount: 1, unattributedNetPaise: 500,
    rows: [
      { kind: 'payment', caseId, status: 'matched', reason: null, grossPaise: 10_000, feePaise: 190, taxPaise: 32,
        netPaise: 9_810, settlementId: 'setl_MainBatch' },
      { kind: 'refund', caseId, status: 'matched', reason: null, grossPaise: 2_000, feePaise: 0, taxPaise: 0,
        netPaise: -2_000, settlementId: 'setl_MainBatch' }
    ],
    batches: [
      { id: 'setl_MainBatch', utr: 'FixtureRef01', status: 'processed', merchantAmountPaise: 8_310,
        pilotNetPaise: 7_810, unattributedNetPaise: 500, mismatch: false }
    ]
  });
  assert(!calls.some(({ pathname }) => pathname.endsWith('setl_Hidden')));
});

test('out-of-band refunds, conflicting amounts, holds and associated adjustments remain visible', async () => {
  const { run } = fixture({
    items: [
      { ...payment, amount: 10_001 }, refund,
      { ...refund, entity_id: 'adj_ZooGet', type: 'adjustment' },
      { ...refund, entity_id: 'rfnd_Held', on_hold: true, settled: false, settlement_id: null, settlement_utr: null }
    ],
    ledger: [captureEvidence, { ...refundEvidence, provider_id: 'rfnd_Held' }], batch: { amount: 5_810 }
  });
  const response = await run(request());
  assert.equal(response.status, 200);
  const result = await response.json();
  assert.deepEqual(result.rows.map(({ status, reason }) => [status, reason]), [
    ['needs_review', 'value_mismatch'], ['needs_review', 'missing_refund'],
    ['needs_review', 'adjustment'], ['pending', 'on_hold']
  ]);
  assert.equal(result.batches[0].pilotNetPaise, 5_810);
});

test('UTR mismatch, batch total mismatch and invalid ledger evidence cannot appear matched', async () => {
  for (const batch of [{ utr: 'DifferentRef' }, { amount: 8_311 }, { utr: null }, { status: 'failed' }]) {
    const response = await fixture({ batch }).run(request());
    const result = await response.json();
    assert.equal(result.batches[0].mismatch, true);
    assert(result.rows.every(({ reason }) => reason === 'batch_mismatch'));
  }
  const response = await fixture({ ledger: [{ ...captureEvidence, verified: false }, refundEvidence] }).run(request());
  const result = await response.json();
  assert.equal(result.rows[0].reason, 'ledger_conflict');
  const smallCapture = fixture({
    items: [{ ...payment, amount: 75, credit: 75, fee: 0, tax: 0 }],
    ledger: [{ ...captureEvidence, amount_paise: 75, verified: false }], batch: { amount: 75 }
  });
  const smallResult = await (await smallCapture.run(request())).json();
  assert.equal(smallResult.rows[0].reason, 'ledger_conflict');
});

test('pagination and aggregate bounds fail closed and never show a partial report', async () => {
  const items = Array.from({ length: 501 }, (_, index) => ({
    ...remoteRow, entity_id: `pay_Outside${index}`, settlement_id: 'setl_Hidden'
  }));
  const overLimit = fixture({ items, ledger: [] });
  const response = await overLimit.run(request());
  assert.equal(response.status, 422);
  assert.deepEqual(await response.json(), { code: 'settlement_limit' });
  assert.equal(overLimit.rpcCalls.length, 0);
  for (const options of [{ invalidPage: true }, { items, repeatPages: true }]) {
    const result = await fixture(options).run(request());
    assert.equal(result.status, 503);
    assert.deepEqual(await result.json(), { code: 'settlement_unavailable' });
  }

  const history = fixture({ items: [...items.slice(0, 100), payment], ledger: [captureEvidence], batch: { amount: 9_810 } });
  const result = await history.run(request());
  assert.equal(result.status, 200);
  assert.equal((await result.json()).rowCount, 1);
  assert.equal(history.rpcCalls.length, 2);
});

test('an empty pilot date returns no unrelated transactions, and invalid dates never reach dependencies', async () => {
  const { run, calls } = fixture({ items: [remoteRow], ledger: [] });
  for (const body of [{ day: '2026-02-30' }, { day, actorId }, null, { day: '2026-12-14\n' }]) {
    assert.equal((await run(request(body))).status, 400);
    assert.equal(calls.length, 0);
  }
  const result = await run(request());
  assert.deepEqual(await result.json(), {
    day, currency: 'INR', rowCount: 0, unattributedRowCount: 0, unattributedNetPaise: 0, rows: [], batches: []
  });
});
