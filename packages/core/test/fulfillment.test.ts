import assert from "node:assert/strict";
import test from "node:test";
import { cityCenterHubSlug, createStorefrontClient } from "../src/index.ts";

const store = createStorefrontClient({ url: "https://example.invalid", publishableKey: "sb_publishable_fixture" });
const accessToken = "staff-or-owner-session";
const id = "40000000-0000-4000-8000-000000000001";
const reservationId = "30000000-0000-4000-8000-000000000001";
const rider = "50000000-0000-4000-8000-000000000001";
const requestId = "10000000-0000-4000-8000-000000000001";
const time = "2026-12-10T10:30:00.000Z";
const items = [{ product_id: "20000000-0000-4000-8000-000000000001", name_en: "Ponni rice", name_ta: "பொன்னி அரிசி",
  quantity: 2, unit_price_paise: 8_100 }];
const row = { order_id: id, status: "out_for_delivery", created_at: time, updated_at: time, subtotal_paise: 16_200,
  items, rider_id: rider, latitude: 9.37, longitude: 78.83, allowed_actions: ["deliver"] };
const stagingUrl = "https://ylmsejecbgavymaqscjt.supabase.co";
const stagingStore = createStorefrontClient({ url: stagingUrl, publishableKey: "sb_publishable_fixture" });
const newRider = "50000000-0000-4000-8000-000000000002";
const replacement = { orderId: id, expectedRiderId: rider, newRiderId: newRider, requestId, reason: "  Partner unavailable  " };
const reassignResult = { order_id: id, status: "out_for_delivery", updated_at: time, rider_id: newRider };

test("staff dashboard reads the city-center queue and uses only server-provided actions and route", async (context) => {
  const fetchMock = context.mock.method(globalThis, "fetch", async () => Response.json({ roles: ["rider"], riders: [], orders: [row] }));
  assert.deepEqual(await store.getHubFulfillment(accessToken), {
    roles: ["rider"], riders: [], orders: [{
      id, status: "out_for_delivery", createdAt: time, updatedAt: time, subtotalPaise: 16_200,
      items: [{ productId: items[0].product_id, nameEn: "Ponni rice", nameTa: "பொன்னி அரிசி", quantity: 2, unitPricePaise: 8_100 }],
      riderId: rider, isTestOrder: false, riderName: null, latitude: 9.37, longitude: 78.83, deliveryAddress: null, allowedActions: ["deliver"]
    }]
  });
  const [url, init] = fetchMock.mock.calls[0].arguments as unknown as [string, RequestInit];
  assert.equal(url, "https://example.invalid/rest/v1/rpc/hub_fulfillment_v1");
  assert.deepEqual(JSON.parse(String(init.body)), { p_hub_slug: cityCenterHubSlug });
  assert.equal(new Headers(init.headers).get("authorization"), `Bearer ${accessToken}`);
});

test("staff dashboard retains test-order and assigned partner details when returned", async (context) => {
  const deliveryAddress = { address_line: "12 கடற்கரை தெரு", landmark: "Opposite the library" };
  context.mock.method(globalThis, "fetch", async () => Response.json({
    roles: ["dispatcher"], riders: [], orders: [
      { ...row, is_test_order: true, rider_name: "City-center pilot", delivery_address: deliveryAddress }
    ]
  }));
  const [order] = (await store.getHubFulfillment(accessToken)).orders;
  assert.equal(order.isTestOrder, true);
  assert.equal(order.riderName, "City-center pilot");
  assert.deepEqual(order.deliveryAddress, { addressLine: deliveryAddress.address_line, landmark: deliveryAddress.landmark });
});

test("fulfillment accepts a redacted address and rejects malformed or unpinned addresses", async (context) => {
  const deliveryAddress = { address_line: "12 Market Road", landmark: "Opposite the library" };
  const responses = [
    { ...row, latitude: null, longitude: null, delivery_address: null },
    { ...row, latitude: null, longitude: null, delivery_address: deliveryAddress },
    { ...row, delivery_address: { ...deliveryAddress, landmark: " " } }
  ];
  context.mock.method(globalThis, "fetch", async () => Response.json({ roles: ["picker"], riders: [], orders: [responses.shift()] }));
  assert.equal((await store.getHubFulfillment(accessToken)).orders[0].deliveryAddress, null);
  await assert.rejects(store.getHubFulfillment(accessToken), { name: "FulfillmentError", code: "unknown" });
  await assert.rejects(store.getHubFulfillment(accessToken), { name: "FulfillmentError", code: "unknown" });
});

test("fulfillment fails closed for missing sessions and maps server role denials", async (context) => {
  const fetchMock = context.mock.method(globalThis, "fetch", async () => Response.json(
    { code: "P0001", message: "forbidden" }, { status: 400 }
  ));
  await assert.rejects(store.getHubFulfillment(""), { name: "FulfillmentError", code: "forbidden" });
  assert.equal(fetchMock.mock.callCount(), 0);
  await assert.rejects(store.getHubFulfillment(accessToken), { name: "FulfillmentError", code: "forbidden" });
});

test("admin cancellation history returns test refund status without provider metadata", async (context) => {
  const cancelled = { order_id: id, cancelled_at: time, refund_status: "processed", refund_amount_paise: 16_200,
    provider_refund_id: "ignored" };
  const request = context.mock.method(globalThis, "fetch", async () => Response.json([cancelled]));
  assert.deepEqual(await store.getHubCancellationRefunds(accessToken), [
    { orderId: id, cancelledAt: time, status: "processed", amountPaise: 16_200 }
  ]);
  const [url, init] = request.mock.calls[0].arguments as unknown as [string, RequestInit];
  assert.equal(url, "https://example.invalid/rest/v1/rpc/hub_cancellation_refunds_v1");
  assert.deepEqual(JSON.parse(String(init.body)), { p_hub_slug: cityCenterHubSlug });
  assert.equal(new Headers(init.headers).get("authorization"), `Bearer ${accessToken}`);
});

test("admin cancellation history rejects an inconsistent refund amount and respects role denial", async (context) => {
  context.mock.method(globalThis, "fetch", async () => Response.json([
    { order_id: id, cancelled_at: time, refund_status: "not_required", refund_amount_paise: 100 }
  ]));
  await assert.rejects(store.getHubCancellationRefunds(accessToken), { name: "FulfillmentError", code: "unknown" });
  await assert.rejects(store.getHubCancellationRefunds(""), { name: "FulfillmentError", code: "forbidden" });
});

test("an unknown dashboard action or a partial coordinate pair cannot enable staff controls", async (context) => {
  const responses = [{ ...row, allowed_actions: ["refund"] }, { ...row, longitude: null }];
  context.mock.method(globalThis, "fetch", async () => Response.json({ roles: ["rider"], riders: [], orders: [responses.shift()] }));
  await assert.rejects(store.getHubFulfillment(accessToken), { name: "FulfillmentError", code: "unknown" });
  await assert.rejects(store.getHubFulfillment(accessToken), { name: "FulfillmentError", code: "unknown" });
});

test("a lot date hold blocks stale delivery and pick actions in the queue", async context => {
  const responses = [
    { roles: ["rider"], riders: [], orders: [{ ...row, lot_date_hold: true }] },
    { roles: ["picker"], riders: [], orders: [{ ...row, status: "picking", is_test_order: true,
      lot_date_hold: true, can_report_stock_discrepancy: true, allowed_actions: ["pack"] }] },
    { roles: ["rider"], riders: [], orders: [{ ...row, lot_date_hold: "true" }] },
    { roles: ["rider"], riders: [], orders: [row] }
  ];
  context.mock.method(globalThis, "fetch", async () => Response.json(responses.shift()));
  const [delivery] = (await store.getHubFulfillment(accessToken)).orders;
  assert.equal(delivery.lotDateHold, true);
  assert.deepEqual(delivery.allowedActions, []);
  const [picking] = (await store.getHubFulfillment(accessToken)).orders;
  assert.equal(picking.canReportStockDiscrepancy, false);
  assert.deepEqual(picking.allowedActions, []);
  await assert.rejects(store.getHubFulfillment(accessToken), { code: "unknown" });
  assert.deepEqual((await store.getHubFulfillment(accessToken)).orders[0].allowedActions, ["deliver"]);
});

test("a hold detected during an action surfaces the same lot date error for fulfillment, picked lots and stock", async context => {
  const replies = [
    Response.json([{ ...row, error_code: "lot_date_hold" }]),
    ...Array.from({ length: 3 }, () => Response.json({ code: "P0001", message: "lot_date_hold" }, { status: 400 }))
  ];
  context.mock.method(globalThis, "fetch", async () => replies.shift());
  await assert.rejects(stagingStore.advanceFulfillment({ orderId: id, action: "deliver", requestId, deliveryPin: "001234" }, accessToken),
    { code: "lot_date_hold" });
  await assert.rejects(stagingStore.reassignStagingDelivery(replacement, accessToken), { code: "lot_date_hold" });
  await assert.rejects(stagingStore.confirmPickedLot({ orderId: id, productId: items[0].product_id, lotCode: "B-01" }, accessToken),
    { code: "lot_date_hold" });
  await assert.rejects(stagingStore.resolveStockDiscrepancy(requestId, accessToken), { code: "lot_date_hold" });
});

test("delivery reuses the caller request id and handles a committed PIN error as a failure", async (context) => {
  const request = { orderId: id, action: "deliver" as const, requestId, deliveryPin: "001234" };
  const fetchMock = context.mock.method(globalThis, "fetch", async () => Response.json([
    { order_id: id, status: row.status, updated_at: time, rider_id: rider, error_code: "pin_locked" }
  ]));
  await assert.rejects(store.advanceFulfillment(request, accessToken), { name: "FulfillmentError", code: "pin_locked" });
  const [url, init] = fetchMock.mock.calls[0].arguments as unknown as [string, RequestInit];
  assert.equal(url, "https://example.invalid/rest/v1/rpc/advance_order_fulfillment_v1");
  assert.deepEqual(JSON.parse(String(init.body)), { p_order_id: id, p_action: "deliver", p_request_id: requestId,
    p_rider_id: null, p_delivery_pin: "001234" });
});

test("dispatcher replacement can retry the identical staged request after an uncertain result", async context => {
  let interrupted = true;
  const fetcher = context.mock.method(globalThis, "fetch", async () => {
    if (interrupted) {
      interrupted = false;
      throw new TypeError("Connection lost");
    }
    return Response.json(reassignResult);
  });
  await assert.rejects(stagingStore.reassignStagingDelivery(replacement, accessToken), { code: "unknown" });
  assert.deepEqual(await stagingStore.reassignStagingDelivery(replacement, accessToken), {
    id, status: "out_for_delivery", updatedAt: time, riderId: newRider
  });
  const [[endpoint, first], [, second]] = fetcher.mock.calls.map(call => call.arguments as unknown as [string, RequestInit]);
  assert.equal(endpoint, stagingUrl + "/rest/v1/rpc/reassign_staging_delivery_v1");
  assert.equal(new Headers(first.headers).get("authorization"), `Bearer ${accessToken}`);
  assert.deepEqual(JSON.parse(String(first.body)), {
    p_order_id: id, p_expected_rider_id: rider, p_new_rider_id: newRider,
    p_request_id: requestId, p_reason: "Partner unavailable"
  });
  assert.equal(second.body, first.body);
});

test("dispatcher replacement validates scope, reason and the returned assignment", async context => {
  const replies = [
    Response.json({ code: "P0001", message: "stale_transition" }, { status: 400 }),
    Response.json({ ...reassignResult, rider_id: rider }),
    Response.json([reassignResult])
  ];
  const fetcher = context.mock.method(globalThis, "fetch", async () => replies.shift());
  await assert.rejects(store.reassignStagingDelivery(replacement, accessToken), { code: "forbidden" });
  await assert.rejects(stagingStore.reassignStagingDelivery(replacement, ""), { code: "forbidden" });
  await assert.rejects(stagingStore.reassignStagingDelivery({ ...replacement, reason: "ab" }, accessToken), { code: "invalid_request" });
  await assert.rejects(stagingStore.reassignStagingDelivery({ ...replacement, reason: "å".repeat(161) }, accessToken),
    { code: "invalid_request" });
  await assert.rejects(stagingStore.reassignStagingDelivery({ ...replacement, newRiderId: rider }, accessToken),
    { code: "invalid_rider" });
  assert.equal(fetcher.mock.callCount(), 0);
  await assert.rejects(stagingStore.reassignStagingDelivery(replacement, accessToken), { code: "stale_transition" });
  await assert.rejects(stagingStore.reassignStagingDelivery(replacement, accessToken), { code: "unknown" });
  await assert.rejects(stagingStore.reassignStagingDelivery(replacement, accessToken), { code: "unknown" });
});

test("customer order history accepts tracking states without embedding the delivery PIN", async (context) => {
  context.mock.method(globalThis, "fetch", async () => Response.json([{
    order_id: id, reservation_id: reservationId, status: "out_for_delivery", subtotal_paise: 16_200, created_at: time, items
  }]));
  const [order] = await store.getOrders(accessToken);
  assert.equal(order.status, "out_for_delivery");
  assert.equal(Object.hasOwn(order, "deliveryPin"), false);
});

test("the delivery PIN accepts leading zeroes and is explicitly fetched only with a session", async (context) => {
  const responses = ["001234", null, 1234];
  const fetchMock = context.mock.method(globalThis, "fetch", async () => Response.json(responses.shift()));
  await assert.rejects(store.getDeliveryPin(id, ""), { name: "FulfillmentError", code: "forbidden" });
  assert.equal(fetchMock.mock.callCount(), 0);
  assert.equal(await store.getDeliveryPin(id, accessToken), "001234");
  assert.equal(await store.getDeliveryPin(id, accessToken), null);
  await assert.rejects(store.getDeliveryPin(id, accessToken), { name: "FulfillmentError", code: "unknown" });
  const [url, init] = fetchMock.mock.calls[0].arguments as unknown as [string, RequestInit];
  assert.equal(url, "https://example.invalid/rest/v1/rpc/get_order_delivery_pin_v1");
  assert.deepEqual(JSON.parse(String(init.body)), { p_order_id: id });
});
