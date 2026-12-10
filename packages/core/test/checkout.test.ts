import assert from "node:assert/strict";
import test from "node:test";
import { CheckoutError, createStorefrontClient, type CheckoutRequest } from "../src/index.ts";

const storefront = createStorefrontClient({ url: "https://example.invalid/", publishableKey: "sb_publishable_test" });
const accessToken = "test-authenticated-token";
const request: CheckoutRequest = {
  latitude: 9.36,
  longitude: 78.83,
  requestId: "10000000-0000-4000-8000-000000000001",
  items: [
    { productId: "20000000-0000-4000-8000-000000000001", quantity: 2 },
    { productId: "20000000-0000-4000-8000-000000000002", quantity: 3 }
  ]
};
const reservation = {
  reservation_id: "30000000-0000-4000-8000-000000000001",
  expires_at: "2026-12-10T10:10:00.000Z",
  subtotal_paise: 24_200,
  items: [
    { product_id: request.items[0].productId, name_en: "Ponni rice", name_ta: "பொன்னி அரிசி", quantity: 2, unit_price_paise: 7_900 },
    { product_id: request.items[1].productId, name_en: "Tomatoes", name_ta: "தக்காளி", quantity: 3, unit_price_paise: 2_800 }
  ]
};
const authenticatedHeaders = {
  apikey: "sb_publishable_test",
  "Content-Type": "application/json",
  Authorization: `Bearer ${accessToken}`
};

test("checkout reserves through the authenticated RPC and uses the authoritative quote", async (context) => {
  const fetchMock = context.mock.method(globalThis, "fetch", async () => Response.json([reservation]));

  assert.deepEqual(await storefront.reserveCheckout(request, accessToken), {
    id: reservation.reservation_id,
    expiresAt: reservation.expires_at,
    subtotalPaise: 24_200,
    items: [
      { productId: request.items[0].productId, nameEn: "Ponni rice", nameTa: "பொன்னி அரிசி", quantity: 2, unitPricePaise: 7_900 },
      { productId: request.items[1].productId, nameEn: "Tomatoes", nameTa: "தக்காளி", quantity: 3, unitPricePaise: 2_800 }
    ]
  });

  assert.equal(fetchMock.mock.callCount(), 1);
  const [endpoint, options] = fetchMock.mock.calls[0].arguments as unknown as [string, RequestInit];
  assert.equal(endpoint, "https://example.invalid/rest/v1/rpc/reserve_checkout_v1");
  assert.equal(options.method, "POST");
  assert.deepEqual(options.headers, authenticatedHeaders);
  assert.deepEqual(JSON.parse(String(options.body)), {
    p_latitude: 9.36,
    p_longitude: 78.83,
    p_request_id: request.requestId,
    p_items: [
      { product_id: request.items[0].productId, quantity: 2 },
      { product_id: request.items[1].productId, quantity: 3 }
    ]
  });
});

test("a caller retry preserves the exact basket and idempotency key after a network failure", async (context) => {
  let attempts = 0;
  const fetchMock = context.mock.method(globalThis, "fetch", async () => {
    attempts += 1;
    if (attempts === 1) throw new Error("network disconnected");
    return Response.json([reservation]);
  });

  await assert.rejects(storefront.reserveCheckout(request, accessToken), { name: "CheckoutError", code: "unknown" });
  assert.equal(fetchMock.mock.callCount(), 1);
  await storefront.reserveCheckout(request, accessToken);

  assert.equal(fetchMock.mock.callCount(), 2);
  const [[, first], [, second]] = fetchMock.mock.calls.map((call) => call.arguments as unknown as [string, RequestInit]);
  assert.equal(first.body, second.body);
  assert.equal(JSON.parse(String(second.body)).p_request_id, request.requestId);
});

test("checkout rejects inconsistent or malformed reservation lines", async (context) => {
  const firstLine = reservation.items[0];
  const cases = [
    { label: "subtotal differs from the line sum", data: { ...reservation, subtotal_paise: reservation.subtotal_paise - 1 } },
    { label: "quantity is fractional", data: { ...reservation, subtotal_paise: 11_850, items: [{ ...firstLine, quantity: 1.5 }] } },
    { label: "unit price contains fractional paise", data: { ...reservation, subtotal_paise: 15_801, items: [{ ...firstLine, unit_price_paise: 7_900.5 }] } },
    { label: "identical product IDs have a matching subtotal", data: { ...reservation, subtotal_paise: 31_600, items: [firstLine, firstLine] } }
  ];

  for (const { label, data } of cases) {
    await context.test(label, async (subtest) => {
      subtest.mock.method(globalThis, "fetch", async () => Response.json([data]));
      await assert.rejects(storefront.reserveCheckout(request, accessToken), { name: "CheckoutError", code: "unknown" });
    });
  }
});

test("checkout returns known application errors and hides unrelated provider errors", async (context) => {
  const cases = [
    { label: "known application error", response: { code: "P0001", message: "stock_unavailable" }, expected: "stock_unavailable" },
    { label: "known message with an unrelated SQLSTATE", response: { code: "42501", message: "stock_unavailable" }, expected: "unknown" },
    { label: "unrecognized application error", response: { code: "P0001", message: "database detail" }, expected: "unknown" }
  ];

  for (const { label, response, expected } of cases) {
    await context.test(label, async (subtest) => {
      subtest.mock.method(globalThis, "fetch", async () => Response.json(response, { status: 400 }));
      await assert.rejects(storefront.reserveCheckout(request, accessToken), (error: unknown) =>
        error instanceof CheckoutError && error.code === expected && error.message === expected
      );
    });
  }
});

test("checkout actions require a token before accessing the network", async (context) => {
  const fetchMock = context.mock.method(globalThis, "fetch", async () => Response.json(false));

  await assert.rejects(storefront.reserveCheckout(request, ""), { name: "CheckoutError", code: "unknown" });
  await assert.rejects(storefront.releaseCheckout(reservation.reservation_id, ""), { name: "CheckoutError", code: "unknown" });
  assert.equal(fetchMock.mock.callCount(), 0);
});

test("release sends the reservation ID and returns the server's boolean", async (context) => {
  const responses = [true, false];
  const fetchMock = context.mock.method(globalThis, "fetch", async () => Response.json(responses.shift()));

  assert.equal(await storefront.releaseCheckout(reservation.reservation_id, accessToken), true);
  assert.equal(await storefront.releaseCheckout(reservation.reservation_id, accessToken), false);
  assert.equal(fetchMock.mock.callCount(), 2);

  for (const call of fetchMock.mock.calls) {
    const [endpoint, options] = call.arguments as unknown as [string, RequestInit];
    assert.equal(endpoint, "https://example.invalid/rest/v1/rpc/release_checkout_v1");
    assert.equal(options.method, "POST");
    assert.deepEqual(options.headers, authenticatedHeaders);
    assert.deepEqual(JSON.parse(String(options.body)), { p_reservation_id: reservation.reservation_id });
  }
});

test("release rejects a non-scalar response", async (context) => {
  context.mock.method(globalThis, "fetch", async () => Response.json([{ released: true }]));

  await assert.rejects(storefront.releaseCheckout(reservation.reservation_id, accessToken), { name: "CheckoutError", code: "unknown" });
});
