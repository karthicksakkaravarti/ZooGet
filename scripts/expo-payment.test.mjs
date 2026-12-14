import assert from 'node:assert/strict';
import test from 'node:test';

import expoConfig from '../apps/mobile/app.json' with { type: 'json' };
import { createPendingPayment, paymentJournalKey, readPendingPayment, removePurchasedItems, verifyTestPayment } from '../apps/mobile/src/paymentJournal.ts';

const owner = '386c292d-9a7f-44ba-b680-79c9fbf20f90';
const item = '4b3df761-474a-45ab-b16e-aa5465bdff6b';
const otherItem = '941b863c-46c5-413f-a012-7f2077b7cd79';
const hold = {
  id: 'e310411d-2ee3-42a6-a82b-790f8552f70c', expiresAt: '2026-12-14T09:25:00+00:00', subtotalPaise: 2500,
  items: [{ productId: item, quantity: 2, unitPricePaise: 1250, nameEn: 'Rice', nameTa: 'அரிசி' }],
  deliveryAddress: { addressLine: '12 QA Street', landmark: 'Test landmark' },
};

test('Expo declares both Photos purposes for the bundled iOS checkout SDK', () => {
  const { infoPlist } = expoConfig.expo.ios;
  for (const key of ['NSPhotoLibraryUsageDescription', 'NSPhotoLibraryAddUsageDescription']) {
    assert.ok(typeof infoPlist?.[key] === 'string' && infoPlist[key].trim(), `${key} must describe its purpose`);
  }
});

test('Expo resumes only an owner-scoped stock hold and stores no address or payment secrets', () => {
  assert.notEqual(paymentJournalKey(owner), paymentJournalKey(otherItem));
  assert.throws(() => paymentJournalKey(`${owner}.other`));
  const attempt = { ...createPendingPayment(hold), providerOrderId: 'order_SameRazorpayOrder' };
  const raw = JSON.stringify(attempt);
  assert.deepEqual(readPendingPayment(raw), {
    id: hold.id, expiresAt: hold.expiresAt, subtotalPaise: 2500,
    quantities: { [item]: 2 }, providerOrderId: 'order_SameRazorpayOrder',
  });
  assert(!raw.includes('QA Street'));
  assert(!raw.includes('Test landmark'));
  assert(!raw.includes('rzp_'));
});

test('Expo refuses to treat a corrupt journal as an empty checkout', () => {
  const attempt = createPendingPayment(hold);
  assert.equal(readPendingPayment(null), null);
  for (const change of [
    { subtotalPaise: 0 }, { expiresAt: 'invalid' }, { providerOrderId: 'pay_wrong' },
    { quantities: {} }, { quantities: { [item]: 100 } }, { quantities: { unrecognized: 1 } },
  ]) assert.throws(() => readPendingPayment(JSON.stringify({ ...attempt, ...change })));
});

test('a recovered Expo payment must match the original reservation, amount, currency and provider order', () => {
  const attempt = { ...createPendingPayment(hold), providerOrderId: 'order_SameRazorpayOrder' };
  const response = {
    reservationId: hold.id, amountPaise: 2500, currency: 'INR', status: 'pending', orderId: null,
    gateway: { orderId: attempt.providerOrderId, keyId: 'rzp_test_Synthetic' },
  };
  assert.equal(verifyTestPayment(attempt, response), response);
  for (const change of [
    { reservationId: otherItem }, { amountPaise: 2000 }, { currency: 'USD' },
    { gateway: { ...response.gateway, orderId: 'order_Different' } }, { status: 'confirmed', orderId: 'invalid' },
  ]) assert.throws(() => verifyTestPayment(attempt, { ...response, ...change }));
});

test('the confirmed Expo order consumes only the purchased quantities', () => {
  const basket = { [item]: 3, [otherItem]: 4 };
  assert.deepEqual(removePurchasedItems(basket, { [item]: 2 }), { [item]: 1, [otherItem]: 4 });
  assert.deepEqual(removePurchasedItems(basket, { [item]: 3 }), { [otherItem]: 4 });
  assert.deepEqual(basket, { [item]: 3, [otherItem]: 4 });
});
