import assert from "node:assert/strict";
import test from "node:test";
import {
  CheckoutQuoteError, createStorefrontClient, isPilotCheckoutQuoteEnabled,
  quoteAcceptanceMatchesOffer, quoteMatchesActiveReservation, type CheckoutQuote
} from "../src/index.ts";

const storefront = createStorefrontClient({ url: "https://example.invalid/", publishableKey: "sb_publishable_test" });
const accessToken = "test-authenticated-token";
const otherId = "50000000-0000-4000-8000-000000000001";
const quote = {
  quote_id: "10000000-0000-4000-8000-00000000000a",
  reservation_id: "20000000-0000-4000-8000-00000000000b",
  pricing_revision: "30000000-0000-4000-8000-000000000001",
  merchandise_paise: 24_200,
  delivery_fee_paise: 1_800,
  included_tax_paise: 1_250,
  additional_tax_paise: 90,
  payable_paise: 26_090,
  currency: "INR",
  expires_at: "2026-12-14T10:10:00.123456+00:00",
  accepted_at: null
};
const displayed: CheckoutQuote = {
  quoteId: quote.quote_id, reservationId: quote.reservation_id, pricingRevision: quote.pricing_revision,
  merchandisePaise: 24_200, deliveryFeePaise: 1_800, includedTaxPaise: 1_250, additionalTaxPaise: 90,
  payablePaise: 26_090, currency: "INR", expiresAt: quote.expires_at, acceptedAt: null
};
const acceptedAt = "2026-12-14T10:08:00Z";

test("pilot quote UI requires the connected non-staging project to match the configured origin", () => {
  const pilot = "https://abcdefghijklmnopqrst.supabase.co";
  const staging = "https://ylmsejecbgavymaqscjt.supabase.co";
  assert.equal(isPilotCheckoutQuoteEnabled(pilot, pilot), true);
  assert.equal(isPilotCheckoutQuoteEnabled(pilot), false);
  assert.equal(isPilotCheckoutQuoteEnabled(staging, pilot), false);
  assert.equal(isPilotCheckoutQuoteEnabled(staging, staging), false);
  for (const invalidOrigin of [
    `http://${pilot.slice(8)}`, `${pilot}/`, `${pilot}:443`, `${pilot}.invalid`, `${pilot}?pilot=1`,
    `https://user@${pilot.slice(8)}`, "https://short.supabase.co"
  ]) {
    assert.equal(isPilotCheckoutQuoteEnabled(invalidOrigin, invalidOrigin), false);
  }
});

test("review and consent stay attached to the active hold and its original terms", () => {
  const reservation = { id: displayed.reservationId, subtotalPaise: 24_200, expiresAt: displayed.expiresAt };
  const now = Date.parse(acceptedAt);
  assert.equal(quoteMatchesActiveReservation(displayed, reservation, now), true);
  assert.equal(quoteMatchesActiveReservation(displayed, { ...reservation, id: otherId }, now), false);
  assert.equal(quoteMatchesActiveReservation(displayed, { ...reservation, subtotalPaise: 24_201 }, now), false);
  assert.equal(quoteMatchesActiveReservation(displayed, { ...reservation, expiresAt: acceptedAt }, now - 1), false);
  assert.equal(quoteMatchesActiveReservation(displayed, { ...reservation, expiresAt: "2026-12-14T10:10:00.123457Z" }, now), false);
  assert.equal(quoteMatchesActiveReservation(displayed, reservation, Date.parse(reservation.expiresAt)), false);

  const accepted = { ...displayed, acceptedAt };
  assert.equal(quoteAcceptanceMatchesOffer(displayed, accepted), true);
  assert.equal(quoteAcceptanceMatchesOffer(displayed, displayed), false);
  assert.equal(quoteAcceptanceMatchesOffer(displayed, { ...accepted, pricingRevision: otherId }), false);
  assert.equal(quoteAcceptanceMatchesOffer(displayed, {
    ...accepted, deliveryFeePaise: 2_000, payablePaise: 26_290
  }), false);
});

test("checkout retrieves the exact authoritative quote through the authenticated reservation RPC", async (context) => {
  const fetchMock = context.mock.method(globalThis, "fetch", async () => Response.json(quote));
  assert.deepEqual(await storefront.getCheckoutQuote(quote.reservation_id, accessToken), displayed);

  const [endpoint, options] = fetchMock.mock.calls[0].arguments as unknown as [string, RequestInit];
  assert.equal(endpoint, "https://example.invalid/rest/v1/rpc/customer_checkout_quote_v1");
  assert.equal(options.method, "POST");
  assert.deepEqual(options.headers, {
    apikey: "sb_publishable_test",
    Authorization: `Bearer ${accessToken}`,
    "Content-Type": "application/json"
  });
  assert.deepEqual(JSON.parse(String(options.body)), { p_reservation_id: quote.reservation_id });
});

test("checkout explicitly accepts a specific quote and can subsequently retrieve its acceptance", async (context) => {
  const fetchMock = context.mock.method(globalThis, "fetch", async () => Response.json({
    ...quote, accepted_at: acceptedAt, future_receipt_reference: "receipt-reference"
  }));
  const expected = { ...displayed, acceptedAt };
  assert.deepEqual(await storefront.acceptCheckoutQuote(
    quote.reservation_id.toUpperCase(), quote.quote_id.toUpperCase(), accessToken
  ), expected);
  assert.deepEqual(await storefront.getCheckoutQuote(quote.reservation_id, accessToken), expected);

  const [endpoint, options] = fetchMock.mock.calls[0].arguments as unknown as [string, RequestInit];
  assert.equal(endpoint, "https://example.invalid/rest/v1/rpc/accept_checkout_quote_v1");
  assert.equal(options.method, "POST");
  assert.equal((options.headers as Record<string, string>).Authorization, `Bearer ${accessToken}`);
  assert.deepEqual(JSON.parse(String(options.body)), { p_reservation_id: quote.reservation_id, p_quote_id: quote.quote_id });
});

test("the policy pinned at quote issuance stays part of the terms accepted by the buyer", async context => {
  let response: unknown = { ...quote, cancellation_policy_revision: otherId, full_cancellation_before_picking: true };
  context.mock.method(globalThis, "fetch", async () => Response.json(response));
  const offer = await storefront.getCheckoutQuote(quote.reservation_id, accessToken);
  assert.equal(offer.cancellationPolicyRevision, otherId);
  assert.equal(offer.fullCancellationBeforePicking, true);
  assert.equal(quoteAcceptanceMatchesOffer(offer, { ...offer, acceptedAt }), true);
  assert.equal(quoteAcceptanceMatchesOffer(offer, { ...offer, acceptedAt,
    cancellationPolicyRevision: quote.pricing_revision }), false);
  assert.equal(quoteAcceptanceMatchesOffer(offer, { ...displayed, acceptedAt }), false);
  assert.equal(quoteAcceptanceMatchesOffer(displayed, { ...displayed, acceptedAt,
    cancellationPolicyRevision: null, fullCancellationBeforePicking: false }), true);

  for (const fields of [
    { cancellation_policy_revision: otherId },
    { cancellation_policy_revision: otherId, full_cancellation_before_picking: false },
    { cancellation_policy_revision: null, full_cancellation_before_picking: true },
    { cancellation_policy_revision: "unverified-policy", full_cancellation_before_picking: true }
  ]) {
    response = { ...quote, ...fields };
    await assert.rejects(storefront.getCheckoutQuote(quote.reservation_id, accessToken), { code: "unknown" });
  }
});

test("quote totals permit integer-paise boundaries and include tax only as information", async (context) => {
  const boundary = {
    ...quote, merchandise_paise: Number.MAX_SAFE_INTEGER - 2, delivery_fee_paise: 1,
    additional_tax_paise: 1, included_tax_paise: Number.MAX_SAFE_INTEGER - 1, payable_paise: Number.MAX_SAFE_INTEGER
  };
  context.mock.method(globalThis, "fetch", async () => Response.json(boundary));
  const result = await storefront.getCheckoutQuote(quote.reservation_id, accessToken);
  assert.equal(result.payablePaise, Number.MAX_SAFE_INTEGER);
  assert.equal(result.includedTaxPaise, Number.MAX_SAFE_INTEGER - 1);
});

test("valid acceptance in the last millisecond is retained at database precision", async (context) => {
  const timestamp = "2026-12-14T15:40:00.123455+05:30";
  context.mock.method(globalThis, "fetch", async () => Response.json({ ...quote, accepted_at: timestamp }));
  assert.equal((await storefront.getCheckoutQuote(quote.reservation_id, accessToken)).acceptedAt, timestamp);
});

test("checkout rejects inconsistent or malformed quote responses", async (context) => {
  const cases = [
    { label: "supplied subtotal instead of payable", response: { ...quote, payable_paise: quote.merchandise_paise } },
    { label: "included tax counted twice", response: { ...quote, payable_paise: quote.payable_paise + quote.included_tax_paise } },
    { label: "included tax larger than merchandise and delivery", response: { ...quote, included_tax_paise: 26_001 } },
    { label: "total exceeds safe integers", response: { ...quote, merchandise_paise: Number.MAX_SAFE_INTEGER, payable_paise: Number.MAX_SAFE_INTEGER + 1 } },
    { label: "overflow masked by a safe quoted amount", response: { ...quote, merchandise_paise: Number.MAX_SAFE_INTEGER, payable_paise: Number.MAX_SAFE_INTEGER } },
    { label: "no merchandise amount", response: { ...quote, merchandise_paise: 0, payable_paise: 1_890 } },
    { label: "charge is below the provider minimum", response: { ...quote, merchandise_paise: 99, delivery_fee_paise: 0,
      included_tax_paise: 0, additional_tax_paise: 0, payable_paise: 99 } },
    { label: "fractional tax", response: { ...quote, additional_tax_paise: 1.5 } },
    { label: "numeric string instead of integer paise", response: { ...quote, merchandise_paise: "24200" } },
    { label: "negative delivery fee", response: { ...quote, delivery_fee_paise: -1, payable_paise: 24_289 } },
    { label: "unrecognized currency", response: { ...quote, currency: "USD" } },
    { label: "invalid pricing revision", response: { ...quote, pricing_revision: 1 } },
    { label: "wrong reservation", response: { ...quote, reservation_id: otherId } },
    { label: "noncanonical quote ID", response: { ...quote, quote_id: `${quote.quote_id}\n` } },
    { label: "missing acceptance", response: { ...quote, accepted_at: undefined } },
    { label: "date without time", response: { ...quote, expires_at: "2026-12-14" } },
    { label: "rolled calendar date", response: { ...quote, expires_at: "2026-02-31T10:10:00Z" } },
    { label: "acceptance after expiration", response: { ...quote, accepted_at: "2026-12-14T10:11:00Z" } },
    { label: "acceptance at expiration", response: { ...quote, accepted_at: quote.expires_at } },
    { label: "acceptance a microsecond after expiration", response: { ...quote, accepted_at: "2026-12-14T10:10:00.123457Z" } },
    { label: "array instead of exact object", response: [quote] }
  ];
  for (const { label, response } of cases) {
    await context.test(label, async (subtest) => {
      subtest.mock.method(globalThis, "fetch", async () => Response.json(response));
      await assert.rejects(storefront.getCheckoutQuote(quote.reservation_id, accessToken),
        { name: "CheckoutQuoteError", code: "unknown" });
    });
  }
});

test("checkout quote requests normalize transport and invalid JSON failures", async (context) => {
  let firstRequest = true;
  context.mock.method(globalThis, "fetch", async () => {
    if (firstRequest) {
      firstRequest = false;
      throw new Error("network disconnected");
    }
    return new Response("invalid JSON");
  });
  await assert.rejects(storefront.getCheckoutQuote(quote.reservation_id, accessToken),
    { name: "CheckoutQuoteError", code: "unknown" });
  await assert.rejects(storefront.getCheckoutQuote(quote.reservation_id, accessToken),
    { name: "CheckoutQuoteError", code: "unknown" });
});

test("checkout rejection leaves mismatched or unaccepted quotes unusable", async (context) => {
  const responses = [{ ...quote, quote_id: otherId, accepted_at: acceptedAt }, quote];
  context.mock.method(globalThis, "fetch", async () => Response.json(responses.shift()));
  for (let index = 0; index < 2; index += 1) {
    await assert.rejects(storefront.acceptCheckoutQuote(quote.reservation_id, quote.quote_id, accessToken),
      { name: "CheckoutQuoteError", code: "unknown" });
  }
});

test("checkout quote methods reject missing authentication and invalid IDs before dispatch", async (context) => {
  const fetchMock = context.mock.method(globalThis, "fetch", async () => assert.fail("Unexpected request"));
  await assert.rejects(storefront.getCheckoutQuote(quote.reservation_id, ""), { name: "CheckoutQuoteError", code: "forbidden" });
  await assert.rejects(storefront.acceptCheckoutQuote(quote.reservation_id, quote.quote_id, ""),
    { name: "CheckoutQuoteError", code: "forbidden" });
  await assert.rejects(storefront.getCheckoutQuote(`${quote.reservation_id}\n`, accessToken),
    { name: "CheckoutQuoteError", code: "unknown" });
  await assert.rejects(storefront.acceptCheckoutQuote(quote.reservation_id, "wrong-quote", accessToken),
    { name: "CheckoutQuoteError", code: "unknown" });
  assert.equal(fetchMock.mock.callCount(), 0);
});

test("checkout quote RPCs surface known business errors and hide unrelated backend details", async (context) => {
  const cases = [
    ...["checkout_closed", "forbidden", "quote_required", "quote_mismatch", "pricing_unavailable", "reservation_expired"]
      .map((code) => ({ sqlState: "P0001", message: code, code })),
    { sqlState: "42501", message: "violates database access restrictions", code: "forbidden" },
    { sqlState: "XXXXX", message: "quote_mismatch", code: "unknown" },
    { sqlState: "P0001", message: "internal database details", code: "unknown" }
  ];
  for (const { sqlState, message, code } of cases) {
    await context.test(`${sqlState} ${message}`, async (subtest) => {
      subtest.mock.method(globalThis, "fetch", async () => Response.json({ code: sqlState, message }, { status: 400 }));
      await assert.rejects(storefront.acceptCheckoutQuote(quote.reservation_id, quote.quote_id, accessToken),
        (error: unknown) => error instanceof CheckoutQuoteError && error.code === code && error.message === code);
    });
  }
});
