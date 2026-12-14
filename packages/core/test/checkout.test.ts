import assert from "node:assert/strict";
import test from "node:test";
import { CheckoutError, createStorefrontClient, normalizeDeliveryAddress, type CheckoutRequest } from "../src/index.ts";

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

const deliveryAddress = { addressLine: "12 பயனர் தெரு", landmark: "மணி மண்டபம்" };
const deliveryAddressWire = { address_line: deliveryAddress.addressLine, landmark: deliveryAddress.landmark };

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

test("addressed checkout reserves the verified pin and normalized address through v2", async (context) => {
  const fetchMock = context.mock.method(globalThis, "fetch", async () => Response.json([{
    ...reservation, delivery_address: deliveryAddressWire
  }]));
  const input = { ...request, deliveryAddress: { addressLine: `\u3000${deliveryAddress.addressLine}\u00a0`, landmark: deliveryAddress.landmark } };
  const hold = await storefront.reserveCheckoutWithAddress(input, accessToken);
  assert.equal(hold.id, reservation.reservation_id);
  assert.equal(hold.subtotalPaise, reservation.subtotal_paise);
  assert.deepEqual(hold.deliveryAddress, deliveryAddress);
  const [endpoint, options] = fetchMock.mock.calls[0].arguments as unknown as [string, RequestInit];
  assert.equal(endpoint, "https://example.invalid/rest/v1/rpc/reserve_checkout_v2");
  assert.deepEqual(options.headers, authenticatedHeaders);
  assert.deepEqual(JSON.parse(String(options.body)), {
    p_latitude: request.latitude, p_longitude: request.longitude, p_request_id: request.requestId,
    p_items: request.items.map(({ productId, quantity }) => ({ product_id: productId, quantity })),
    p_address_line: deliveryAddress.addressLine, p_landmark: deliveryAddress.landmark
  });
});

test("addressed checkout rejects invalid input and mismatched server snapshots", async (context) => {
  const point = "🏠";
  assert.ok(normalizeDeliveryAddress(point.repeat(160), point.repeat(120)));
  assert.equal(normalizeDeliveryAddress(point.repeat(161), "Near temple"), null);
  assert.equal(normalizeDeliveryAddress("12 Main Road", "\ud800"), null);
  assert.equal(normalizeDeliveryAddress("12 Main Road", "\u00a0\u3000"), null);

  const replies = [
    { ...reservation, delivery_address: null },
    { ...reservation, delivery_address: { ...deliveryAddressWire, address_line: "13 Old Road" } },
    { ...reservation, delivery_address: deliveryAddressWire,
      items: reservation.items.map((line, index) => index === 0 ? { ...line, product_id: request.requestId } : line) }
  ];
  const fetcher = context.mock.method(globalThis, "fetch", async () => Response.json([replies.shift()]));
  await assert.rejects(storefront.reserveCheckoutWithAddress({
    ...request, deliveryAddress: { ...deliveryAddress, landmark: "Near\nTemple" }
  }, accessToken), { name: "CheckoutError", code: "unknown" });
  assert.equal(fetcher.mock.callCount(), 0);
  for (let index = 0; index < 3; index += 1) {
    await assert.rejects(storefront.reserveCheckoutWithAddress({ ...request, deliveryAddress }, accessToken),
      { name: "CheckoutError", code: "unknown" });
  }
  assert.equal(fetcher.mock.callCount(), 3);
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

test("payment requests use the authenticated Edge endpoint and reject a live checkout key", async (context) => {
  const payment = {
    reservationId: reservation.reservation_id, status: "pending", orderId: null, amountPaise: reservation.subtotal_paise,
    currency: "INR", gateway: { keyId: "rzp_test_fixture", orderId: "order_Fixture" }
  };
  const responses = [
    Response.json(payment),
    Response.json({ ...payment, gateway: { ...payment.gateway, keyId: "rzp_live_fixture" } }),
    Response.json({ code: "forbidden" }, { status: 403 })
  ];
  const fetchMock = context.mock.method(globalThis, "fetch", async () => responses.shift()!);

  assert.deepEqual(await storefront.startPayment(reservation.reservation_id, accessToken), payment);
  await assert.rejects(storefront.startPayment(reservation.reservation_id, accessToken), { name: "CheckoutPaymentError", code: "unknown" });
  await assert.rejects(storefront.startPayment(reservation.reservation_id, accessToken), { name: "CheckoutPaymentError", code: "forbidden" });
  for (const call of fetchMock.mock.calls) {
    const [endpoint, options] = call.arguments as unknown as [string, RequestInit];
    assert.equal(endpoint, "https://example.invalid/functions/v1/checkout-payment");
    assert.deepEqual(options.headers, authenticatedHeaders);
    assert.deepEqual(JSON.parse(String(options.body)), { action: "start", reservationId: reservation.reservation_id });
  }
});

test("customer orders use the authenticated RPC and parse the stored confirmed snapshot", async (context) => {
  const orderId = "40000000-0000-4000-8000-000000000001";
  const created = "2026-12-10T10:00:00.000Z";
  const order = {
    order_id: orderId, reservation_id: reservation.reservation_id, status: "confirmed",
    subtotal_paise: reservation.subtotal_paise, created_at: created, items: reservation.items
  };
  const fetchMock = context.mock.method(globalThis, "fetch", async () => Response.json([order]));
  const [actual] = await storefront.getOrders(accessToken);
  assert.equal(actual.id, orderId);
  assert.equal(actual.status, "confirmed");
  assert.equal(actual.createdAt, created);
  assert.equal(actual.subtotalPaise, 24_200);
  assert.equal(actual.items[0].unitPricePaise, 7900);
  const [endpoint, options] = fetchMock.mock.calls[0].arguments as unknown as [string, RequestInit];
  assert.equal(endpoint, "https://example.invalid/rest/v1/rpc/customer_orders_v2");
  assert.deepEqual(options.headers, authenticatedHeaders);
  assert.deepEqual(JSON.parse(String(options.body)), {});
});

test("address-aware history preserves legacy orders with no address and exposes verified snapshots", async context => {
  const order = {
    order_id: "40000000-0000-4000-8000-000000000001", reservation_id: reservation.reservation_id, status: "confirmed",
    subtotal_paise: reservation.subtotal_paise, created_at: "2026-12-10T10:00:00.000Z", items: reservation.items
  };
  const replies = [[
    { ...order, delivery_address: deliveryAddressWire },
    { ...order, order_id: "40000000-0000-4000-8000-000000000002", delivery_address: null }
  ], [order]];
  const fetcher = context.mock.method(globalThis, "fetch", async () => Response.json(replies.shift()));
  const orders = await storefront.getOrdersWithAddress(accessToken);
  assert.deepEqual(orders.map(item => item.deliveryAddress), [deliveryAddress, null]);
  await assert.rejects(storefront.getOrdersWithAddress(accessToken), { name: "CheckoutError", code: "unknown" });
  const [endpoint, options] = fetcher.mock.calls[0].arguments as unknown as [string, RequestInit];
  assert.equal(endpoint, "https://example.invalid/rest/v1/rpc/customer_orders_v3");
  assert.deepEqual(options.headers, authenticatedHeaders);
  assert.deepEqual(JSON.parse(String(options.body)), {});
});
