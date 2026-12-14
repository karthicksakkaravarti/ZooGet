import assert from 'node:assert/strict';
import test from 'node:test';

import { createStorefrontClient, isPilotCheckoutQuoteEnabled } from '../packages/core/src/index.ts';
import { requestPilotCheckoutQuote } from '../apps/mobile/src/pilotCheckoutQuote.ts';

const reservation = {
  id: '20000000-0000-4000-8000-000000000001',
  subtotalPaise: 2_400,
  expiresAt: new Date(Date.now() + 600_000).toISOString(),
};
const accessToken = 'test-customer-token';
const quote = {
  quoteId: '30000000-0000-4000-8000-000000000001',
  reservationId: reservation.id,
  pricingRevision: '40000000-0000-4000-8000-000000000001',
  merchandisePaise: reservation.subtotalPaise,
  deliveryFeePaise: 600,
  includedTaxPaise: 120,
  additionalTaxPaise: 10,
  payablePaise: 3_010,
  currency: 'INR',
  expiresAt: reservation.expiresAt,
  acceptedAt: null,
};
const wireQuote = {
  quote_id: quote.quoteId, reservation_id: quote.reservationId, pricing_revision: quote.pricingRevision,
  merchandise_paise: quote.merchandisePaise, delivery_fee_paise: quote.deliveryFeePaise,
  included_tax_paise: quote.includedTaxPaise, additional_tax_paise: quote.additionalTaxPaise, payable_paise: quote.payablePaise,
  currency: quote.currency, expires_at: quote.expiresAt, accepted_at: null,
};
const accepted = { ...quote, acceptedAt: new Date().toISOString() };

test('Expo quote review is scoped to an explicit exact hosted project and excluded from staging and preview', () => {
  const pilot = 'https://abcdefghijklmnopqrst.supabase.co';
  const staging = 'https://ylmsejecbgavymaqscjt.supabase.co';
  assert.equal(isPilotCheckoutQuoteEnabled(pilot, pilot), true);
  assert.equal(isPilotCheckoutQuoteEnabled(staging, staging), false);
  assert.equal(isPilotCheckoutQuoteEnabled(staging, pilot), false);
  assert.equal(isPilotCheckoutQuoteEnabled(undefined, pilot), false);
  assert.equal(isPilotCheckoutQuoteEnabled(pilot, undefined), false);
  assert.equal(isPilotCheckoutQuoteEnabled(`${pilot}/`, pilot), false);
  assert.equal(isPilotCheckoutQuoteEnabled(`${pilot}/site`, `${pilot}/site`), false);
});

test('Expo loads the server total for the addressed hold and rejects a substituted subtotal or invalid payable amount', async (context) => {
  const storefront = createStorefrontClient({ url: 'https://example.invalid', publishableKey: 'test-public-key' });
  const replies = [
    wireQuote,
    { ...wireQuote, merchandise_paise: 2_500, payable_paise: 3_110 },
    { ...wireQuote, payable_paise: wireQuote.merchandise_paise },
    { ...wireQuote, expires_at: new Date(Date.parse(reservation.expiresAt) - 1_000).toISOString() },
  ];
  const fetchMock = context.mock.method(globalThis, 'fetch', async (url, options) => {
    assert.equal(url, 'https://example.invalid/rest/v1/rpc/customer_checkout_quote_v1');
    assert.equal(options.headers.Authorization, `Bearer ${accessToken}`);
    assert.deepEqual(JSON.parse(options.body), { p_reservation_id: reservation.id });
    return Response.json(replies.shift());
  });
  assert.deepEqual(await requestPilotCheckoutQuote(storefront, reservation, accessToken, () => true), quote);
  for (let attempt = 0; attempt < 3; attempt += 1) {
    await assert.rejects(requestPilotCheckoutQuote(storefront, reservation, accessToken, () => true),
      { name: 'CheckoutQuoteError', code: 'unknown' });
  }
  assert.equal(fetchMock.mock.callCount(), 4);
});

test('Expo retries the same offer after a failure and requires acceptance to preserve its price and revision', async () => {
  const requests = [];
  const storefront = {
    getCheckoutQuote: async () => assert.fail('Acceptance must not issue an offer'),
    acceptCheckoutQuote: async (...args) => {
      requests.push(args);
      if (requests.length === 1) throw new Error('Network disconnected');
      if (requests.length === 2) return { ...accepted, deliveryFeePaise: 700, payablePaise: 3_110 };
      if (requests.length === 3) return { ...accepted, pricingRevision: '50000000-0000-4000-8000-000000000001' };
      return accepted;
    },
  };

  const accept = () => requestPilotCheckoutQuote(storefront, reservation, accessToken, () => true, quote);
  await assert.rejects(accept(), /Network disconnected/);
  await assert.rejects(accept(), { name: 'CheckoutQuoteError', code: 'unknown' });
  await assert.rejects(accept(), { name: 'CheckoutQuoteError', code: 'unknown' });
  assert.deepEqual(await accept(), accepted);
  assert.deepEqual(requests, Array.from({ length: 4 }, () => [reservation.id, quote.quoteId, accessToken]));
});

test('Expo ignores a result when the owner or hold scope is invalidated and skips obsolete requests', async () => {
  for (const offer of [undefined, quote]) {
    const pending = Promise.withResolvers();
    let calls = 0;
    const storefront = {
      getCheckoutQuote: () => { calls += 1; return pending.promise; },
      acceptCheckoutQuote: () => { calls += 1; return pending.promise; },
    };
    let current = true;
    const request = requestPilotCheckoutQuote(storefront, reservation, accessToken, () => current, offer);
    current = false;
    pending.resolve(offer ? accepted : quote);
    assert.equal(await request, null);
    assert.equal(await requestPilotCheckoutQuote(storefront, reservation, accessToken, () => current, offer), null);
    assert.equal(calls, 1);
  }
});

test('Expo refuses acceptance for an expired, already accepted, or different hold offer before dispatch', async () => {
  let calls = 0;
  const storefront = {
    getCheckoutQuote: async () => { calls += 1; },
    acceptCheckoutQuote: async () => { calls += 1; },
  };
  const cases = [
    [reservation, accepted],
    [reservation, { ...quote, reservationId: '60000000-0000-4000-8000-000000000001' }],
    [{ ...reservation, expiresAt: '2000-01-01T00:00:00Z' }, { ...quote, expiresAt: '2000-01-01T00:00:00Z' }],
  ];
  for (const [hold, offer] of cases) {
    await assert.rejects(requestPilotCheckoutQuote(storefront, hold, accessToken, () => true, offer),
      { name: 'CheckoutQuoteError', code: 'unknown' });
  }
  assert.equal(calls, 0);
});
