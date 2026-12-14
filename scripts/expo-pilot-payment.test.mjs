import assert from 'node:assert/strict';
import test from 'node:test';

import {
  archiveExpiredPilotPayment, createPendingPilotPayment, mayClearUnboundPilotPayment, pilotPaymentJournalKey, pilotPaymentScope,
  readPilotPaymentJournal, removePilotPayment, runSavedPilotPayment, verifyPilotPayment,
} from '../apps/mobile/src/pilotPaymentJournal.ts';

const project = 'https://abcdefghijklmnopqrst.supabase.co';
const otherProject = 'https://bbbbbbbbbbbbbbbbbbbb.supabase.co';
const owner = '10000000-0000-4000-8000-000000000001';
const otherOwner = '10000000-0000-4000-8000-000000000002';
const productId = '20000000-0000-4000-8000-000000000001';
const hold = {
  id: '30000000-0000-4000-8000-000000000001',
  expiresAt: new Date(Date.now() + 600_000).toISOString(),
  subtotalPaise: 1_990,
  items: [{ productId, quantity: 2, nameEn: 'rice', nameTa: 'அரிசி', unitPricePaise: 995 }],
};
const quote = {
  quoteId: '40000000-0000-4000-8000-000000000001',
  reservationId: hold.id,
  pricingRevision: '50000000-0000-4000-8000-000000000001',
  merchandisePaise: hold.subtotalPaise,
  deliveryFeePaise: 500,
  includedTaxPaise: 20,
  additionalTaxPaise: 50,
  payablePaise: 2_540,
  currency: 'INR',
  expiresAt: hold.expiresAt,
  acceptedAt: new Date().toISOString(),
};
const attempt = createPendingPilotPayment(project, owner, hold, quote);
const gateway = { keyId: 'rzp_live_FixtureOnly', orderId: 'order_FixtureOnly' };
const started = {
  mode: 'live', reservationId: hold.id, quoteId: quote.quoteId, amountPaise: quote.payablePaise, currency: 'INR',
  status: 'pending', gateway, orderId: null,
};
const confirmed = { ...started, gateway: null, status: 'confirmed', orderId: '60000000-0000-4000-8000-000000000001' };
const confirmation = {
  reservationId: hold.id, providerOrderId: gateway.orderId, providerPaymentId: 'pay_FixtureOnly', providerSignature: 'a'.repeat(64),
};
const bound = { ...attempt, providerOrderId: gateway.orderId };
const unexpected = () => assert.fail('Unexpected payment operation');

test('Expo pilot payment recovery uses its own exact project and owner namespace and stores only the checkout binding', () => {
  const key = pilotPaymentJournalKey(project, owner);
  assert.notEqual(key, pilotPaymentJournalKey(otherProject, owner));
  assert.notEqual(key, pilotPaymentJournalKey(project, otherOwner));
  assert.throws(() => pilotPaymentJournalKey('https://ylmsejecbgavymaqscjt.supabase.co', owner));
  const saved = JSON.stringify(bound);
  assert.deepEqual(readPilotPaymentJournal(saved, project, owner), { current: bound, earlier: [] });
  assert.throws(() => readPilotPaymentJournal(saved, project, otherOwner));
  assert.throws(() => readPilotPaymentJournal(saved, otherProject, owner));
  assert.deepEqual(Object.keys(bound).sort(), [
    'expiresAt', 'id', 'owner', 'payablePaise', 'projectUrl', 'providerOrderId', 'quantities', 'quoteId', 'subtotalPaise',
  ]);
  assert.deepEqual(bound.quantities, { [productId]: 2 });
  assert.equal(bound.subtotalPaise, 1_990);
  assert.equal(bound.payablePaise, 2_540);
  assert.throws(() => readPilotPaymentJournal(JSON.stringify({ ...bound, providerSignature: 'not-for-storage' }), project, owner));
});

test('Expo requires an accepted quote tied to the unexpired stock hold', () => {
  for (const invalid of [
    { ...quote, acceptedAt: null },
    { ...quote, merchandisePaise: 1 },
    { ...quote, reservationId: quote.quoteId },
    { ...quote, expiresAt: new Date(Date.parse(hold.expiresAt) - 1).toISOString() },
  ]) {
    assert.throws(() => createPendingPilotPayment(project, owner, hold, invalid));
  }
});

test('Expo rejects test mode, substituted values, and a different provider binding', () => {
  assert.equal(verifyPilotPayment(bound, started), started);
  for (const invalid of [
    { ...started, mode: 'test' },
    { ...started, gateway: { ...gateway, keyId: 'rzp_test_FixtureOnly' } },
    { ...started, gateway: { ...gateway, orderId: 'order_Different' } },
    { ...started, quoteId: hold.id },
    { ...started, reservationId: quote.quoteId },
    { ...started, amountPaise: hold.subtotalPaise },
    { ...confirmed, orderId: 'order_alias' },
  ]) {
    assert.throws(() => verifyPilotPayment(bound, invalid));
  }
});

test('Expo saves the provider binding before checkout and confirms with the latest same-owner token', async () => {
  let token = 'before-razorpay';
  const calls = [];
  const scope = pilotPaymentScope(attempt);
  assert.deepEqual(scope, { reservationId: hold.id, quoteId: quote.quoteId, payablePaise: quote.payablePaise });
  const result = await runSavedPilotPayment('start', attempt, {
    storefront: {
      startPilotCheckoutPayment: async (...args) => { calls.push(['start', ...args]); return started; },
      getPilotCheckoutPayment: unexpected,
      confirmPilotCheckoutPayment: async (...args) => { calls.push(['confirm', ...args]); return confirmed; },
    },
    accessToken: () => token,
    saveBinding: async (value) => { calls.push(['save', value]); return true; },
    present: async (value, payment) => {
      calls.push(['present', value, payment]);
      token = 'after-razorpay';
      return confirmation;
    },
  });
  assert.equal(result, confirmed);
  assert.deepEqual(calls, [
    ['start', scope, 'before-razorpay'], ['save', bound], ['present', bound, started],
    ['confirm', scope, confirmation, 'after-razorpay'],
  ]);
});

test('Expo does not open checkout after a storage failure or confirm from a superseded owner scope', async () => {
  const storefront = {
    startPilotCheckoutPayment: async () => started,
    getPilotCheckoutPayment: unexpected,
    confirmPilotCheckoutPayment: unexpected,
  };
  assert.equal(await runSavedPilotPayment('start', attempt, {
    storefront, accessToken: () => 'before-razorpay', saveBinding: async () => false, present: unexpected,
  }), null);

  let active = true;
  assert.equal(await runSavedPilotPayment('start', attempt, {
    storefront, accessToken: () => active ? 'before-razorpay' : null, saveBinding: async () => true,
    present: async () => { active = false; return confirmation; },
  }), null);
  await assert.rejects(runSavedPilotPayment('start', attempt, {
    storefront, accessToken: () => 'before-razorpay', saveBinding: async () => true,
    present: async () => ({ ...confirmation, providerOrderId: 'order_Different' }),
  }), /callback differs/);
});

test('Expo checks an expired bound payment by the exact quote and never clears it as an unissued attempt', async () => {
  const expiresAt = '2025-01-01T00:00:00.000Z';
  const late = { ...bound, expiresAt };
  const client = {
    storefront: {
      startPilotCheckoutPayment: unexpected,
      getPilotCheckoutPayment: async (scope, token) => {
        assert.deepEqual(scope, pilotPaymentScope(late));
        assert.equal(token, 'same-owner-after-restart');
        return confirmed;
      },
      confirmPilotCheckoutPayment: unexpected,
    },
    accessToken: () => 'same-owner-after-restart',
    saveBinding: unexpected,
    present: unexpected,
  };
  assert.equal(await runSavedPilotPayment('start', late, client), null);
  assert.equal(await runSavedPilotPayment('status', late, client), confirmed);
  assert.equal(mayClearUnboundPilotPayment(late, true), false);
  assert.equal(mayClearUnboundPilotPayment({ ...attempt, expiresAt }, false), false);
  assert.equal(mayClearUnboundPilotPayment(attempt, true), false);
  assert.equal(mayClearUnboundPilotPayment({ ...attempt, expiresAt }, true), true);
});

test('Expo keeps several expired attempts recoverable beside a new basket', async () => {
  const expiresAt = '2025-01-01T00:00:00.000Z';
  const ambiguous = { ...attempt, expiresAt, id: '70000000-0000-4000-8000-000000000001' };
  const issued = { ...bound, expiresAt };
  const current = { ...attempt, id: '80000000-0000-4000-8000-000000000001' };
  assert.equal(archiveExpiredPilotPayment({ current, earlier: [] }), null);
  const firstArchive = archiveExpiredPilotPayment({ current: issued, earlier: [] });
  const secondArchive = archiveExpiredPilotPayment({ ...firstArchive, current: ambiguous });
  assert.deepEqual(secondArchive, { current: null, earlier: [ambiguous, issued] });
  const withNewBasket = { ...secondArchive, current };
  const recovered = readPilotPaymentJournal(JSON.stringify(withNewBasket), project, owner);
  assert.deepEqual(recovered, withNewBasket);
  assert.throws(() => readPilotPaymentJournal(JSON.stringify({ current: issued, earlier: [issued] }), project, owner));

  const result = await runSavedPilotPayment('status', recovered.earlier[1], {
    storefront: {
      startPilotCheckoutPayment: unexpected,
      getPilotCheckoutPayment: async (scope) => {
        assert.equal(scope.reservationId, issued.id);
        return confirmed;
      },
      confirmPilotCheckoutPayment: unexpected,
    },
    accessToken: () => 'same-owner',
    saveBinding: unexpected,
    present: unexpected,
  });
  assert.equal(result.status, 'confirmed');
  assert.deepEqual(removePilotPayment(recovered, issued.id), { current, earlier: [ambiguous] });
});
