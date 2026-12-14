package app.zooget.customer

import java.net.URI
import java.time.Instant
import java.util.UUID
import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class CustomerOrdersTest {
    @Test
    fun readsOnlyAuthenticatedOrderSnapshotsWithoutRequestingAPin() = runBlocking {
        var calls = 0
        val client = CheckoutClient { name, body, token ->
            calls++
            assertEquals("customer_orders_v2", name)
            assertEquals(0, body.length())
            assertEquals("fixture-access", token)
            StorefrontReply(200, orders)
        }

        assertTrue(runCatching { client.orders("") }.isFailure)
        assertEquals(0, calls)
        val order = client.orders("fixture-access").single()
        assertEquals(1, calls)
        assertEquals(orderId, order.id)
        assertEquals(CustomerOrderStatus.OutForDelivery, order.status)
        assertEquals(Instant.parse("2026-12-11T06:00:00Z"), order.createdAt)
        assertEquals(5_600L, order.subtotalPaise)
        assertEquals("தக்காளி", order.items.single().name(Language.Tamil))
    }

    @Test
    fun stagingOrderHistoryReadsThePlacedDeliveryAddressAndAcceptsLegacyRows() = runBlocking {
        val address = DeliveryAddressDetails("12 சோதனைத் தெரு", "Sample blue gate")
        val row = JSONArray(orders).getJSONObject(0)
        val client = CheckoutClient(stagingAftercareEnabled = true) { name, body, token ->
            assertEquals("customer_orders_v4", name)
            assertEquals(0, body.length())
            assertEquals("fixture-access", token)
            StorefrontReply(200, JSONArray().put(row).toString())
        }

        assertNull(client.orders("fixture-access").single().deliveryAddress)
        row.put("delivery_address", JSONObject.NULL)
        assertNull(client.orders("fixture-access").single().deliveryAddress)
        row.put("delivery_address", JSONObject()
            .put("address_line", address.addressLine)
            .put("landmark", address.landmark))
        assertEquals(address, client.orders("fixture-access").single().deliveryAddress)
    }

    @Test
    fun rejectsInvalidOrderSnapshotsAndHandlesAnEmptyHistory() = runBlocking {
        var response = orders.replace("5600", "1")
        val client = CheckoutClient { _, _, _ -> StorefrontReply(200, response) }
        assertTrue(runCatching { client.orders("fixture-access") }.isFailure)

        response = orders.replace("out_for_delivery", "unrecognized")
        assertTrue(runCatching { client.orders("fixture-access") }.isFailure)

        response = "[]"
        assertTrue(client.orders("fixture-access").isEmpty())
    }

    @Test
    fun loadsTheDeliveryPinOnlyOnRequestAndPreservesItsLeadingZero() = runBlocking {
        var response = "\"041592\""
        val client = CheckoutClient { name, body, token ->
            assertEquals("get_order_delivery_pin_v1", name)
            assertEquals(orderId.toString(), body.getString("p_order_id"))
            assertEquals(1, body.length())
            assertEquals("fixture-access", token)
            StorefrontReply(200, response)
        }

        assertEquals("041592", client.deliveryPin(orderId, "fixture-access"))
        response = "null"
        assertNull(client.deliveryPin(orderId, "fixture-access"))
        response = "41592"
        assertTrue(runCatching { client.deliveryPin(orderId, "fixture-access") }.isFailure)
    }

    @Test
    fun stagingCanReadCancelledOrderReceiptsAndRejectsOtherOrders() = runBlocking {
        var response = orders.replace("out_for_delivery", "cancelled")
        var callName = "customer_orders_v4"
        val staged = CheckoutClient(stagingAftercareEnabled = true) { name, body, token ->
            assertEquals(callName, name)
            assertEquals("fixture-access", token)
            if (name == "customer_order_receipt_v1") assertEquals(orderId.toString(), body.getString("p_order_id"))
            StorefrontReply(200, response)
        }
        assertEquals(CustomerOrderStatus.Cancelled, staged.orders("fixture-access").single().status)

        callName = "customer_order_receipt_v1"
        response = receipt()
        val result = checkNotNull(staged.orderReceipt(orderId, "fixture-access"))
        assertEquals(ReceiptKind.RazorpayTest, result.kind)
        assertEquals(5_600L, result.processedRefundPaise)
        assertEquals(OrderSupportStatus.Open, result.tickets.single().status)

        response = "null"
        assertNull(staged.orderReceipt(orderId, "fixture-access"))
        response = receipt().replace(orderId.toString(), UUID.randomUUID().toString())
        assertTrue(runCatching { staged.orderReceipt(orderId, "fixture-access") }.isFailure)

        val live = CheckoutClient { _, _, _ -> error("Aftercare should never reach this environment") }
        assertTrue(runCatching { live.orderReceipt(orderId, "fixture-access") }.isFailure)
    }

    @Test
    fun retryingOrderSupportSendsTheSameOwnedOrderAndRequestIdentifier() = runBlocking {
        val request = OrderSupportRequest(orderId, OrderSupportCategory.Delivery)
        var fail = true
        val staged = CheckoutClient(stagingAftercareEnabled = true) { name, body, token ->
            assertEquals("customer_open_order_support_v1", name)
            assertEquals("fixture-access", token)
            assertEquals(3, body.length())
            assertEquals(orderId.toString(), body.getString("p_order_id"))
            assertEquals("delivery", body.getString("p_category"))
            assertEquals(request.id.toString(), body.getString("p_request_id"))
            if (fail) StorefrontReply(503, "{}") else StorefrontReply(200, "[$ticket]")
        }
        assertTrue(runCatching { staged.openOrderSupport(request, "fixture-access") }.isFailure)
        fail = false
        assertEquals(OrderSupportCategory.Delivery, staged.openOrderSupport(request, "fixture-access").category)
    }

    @Test
    fun pilotAftercareRequiresOptInAndTheExactApprovedNonStagingOrigin() {
        val pilot = "https://abcdefghijklmnopqrst.supabase.co"
        val staging = "https://ylmsejecbgavymaqscjt.supabase.co"
        assertTrue(pilotAftercareAllowed(URI(pilot), pilot, true))
        assertFalse(pilotAftercareAllowed(URI(pilot), pilot, false))
        assertFalse(pilotAftercareAllowed(URI(pilot), "", true))
        assertFalse(pilotAftercareAllowed(URI(pilot), "https://abcdefghijklmnopqrsu.supabase.co", true))
        assertFalse(pilotAftercareAllowed(URI("$pilot/"), pilot, true))
        assertFalse(pilotAftercareAllowed(URI(staging), staging, true))
    }

    @Test
    fun pilotReceiptsKeepTheMerchandiseSnapshotSeparateFromTheVerifiedInrCharge() = runBlocking {
        var receiptResponse = paidReceipt().toString()
        val pilot = CheckoutClient(pilotAftercareEnabled = true) { name, body, token ->
            assertEquals("fixture-access", token)
            when (name) {
                "customer_orders_v4" -> {
                    assertEquals(0, body.length())
                    StorefrontReply(200, orders)
                }
                "customer_pilot_order_receipt_v1" -> {
                    assertEquals(1, body.length())
                    assertEquals(orderId.toString(), body.getString("p_order_id"))
                    StorefrontReply(200, receiptResponse)
                }
                else -> error("Unexpected order RPC: $name")
            }
        }

        assertEquals(orderId, pilot.orders("fixture-access").single().id)
        val receipt = checkNotNull(pilot.orderReceipt(orderId, "fixture-access"))
        assertEquals(ReceiptKind.RazorpayLive, receipt.kind)
        assertEquals(5_600L, receipt.order.subtotalPaise)
        assertEquals(PilotReceiptAmounts(650, 125, 75, 6_325), receipt.pilotAmounts)
        assertEquals(0L, receipt.processedRefundPaise)
        assertEquals(OrderSupportStatus.Open, receipt.tickets.single().status)
        receiptResponse = "null"
        assertNull(pilot.orderReceipt(orderId, "fixture-access"))
    }

    @Test
    fun pilotReceiptRejectsWrongOrderOrModeAndUnverifiedAmounts() = runBlocking {
        var response = paidReceipt().toString()
        val pilot = CheckoutClient(pilotAftercareEnabled = true) { _, _, _ -> StorefrontReply(200, response) }
        val staged = CheckoutClient(stagingAftercareEnabled = true) { _, _, _ -> StorefrontReply(200, response) }
        assertTrue(runCatching { staged.orderReceipt(orderId, "fixture-access") }.isFailure)

        for ((field, badValue) in listOf(
            "order_id" to UUID.randomUUID().toString(),
            "kind" to "razorpay_test",
            "currency" to "USD",
            "paid_total_paise" to 5_600,
            "paid_total_paise" to 6_450,
            "delivery_fee_paise" to "650",
            "delivery_fee_paise" to Long.MAX_VALUE,
            "included_tax_paise" to 6_251,
            "additional_tax_paise" to -1,
            "processed_refund_paise" to 1,
            "pending_refund_paise" to 1,
            "failed_refund_paise" to 1,
        )) {
            response = paidReceipt().put(field, badValue).toString()
            assertTrue(field, runCatching { pilot.orderReceipt(orderId, "fixture-access") }.isFailure)
        }
    }

    @Test
    fun pilotSupportRetriesTheSameRequestAndRejectsTicketsOutsideItsOrderOrCategory() = runBlocking {
        val request = OrderSupportRequest(orderId, OrderSupportCategory.Delivery)
        var calls = 0
        var reply = StorefrontReply(503, "{}")
        val pilot = CheckoutClient(pilotAftercareEnabled = true) { name, body, token ->
            calls++
            assertEquals("customer_open_pilot_order_support_v1", name)
            assertEquals("fixture-access", token)
            assertEquals(3, body.length())
            assertEquals(orderId.toString(), body.getString("p_order_id"))
            assertEquals("delivery", body.getString("p_category"))
            assertEquals(request.id.toString(), body.getString("p_request_id"))
            reply
        }
        assertTrue(runCatching { pilot.openOrderSupport(request, "") }.isFailure)
        assertEquals(0, calls)
        assertTrue(runCatching { pilot.openOrderSupport(request, "fixture-access") }.isFailure)
        reply = StorefrontReply(200, "[$ticket]")
        assertEquals(OrderSupportCategory.Delivery, pilot.openOrderSupport(request, "fixture-access").category)
        assertEquals(2, calls)

        reply = StorefrontReply(409, """{"code":"P0001","message":"ticket_already_open"}""")
        val rejected = runCatching { pilot.openOrderSupport(request, "fixture-access") }.exceptionOrNull()
        assertEquals(OrderSupportFailure.TicketAlreadyOpen, (rejected as OrderSupportRejected).failure)
        reply = StorefrontReply(200, """[${ticket.replace("delivery", "payment")}]""")
        assertTrue(runCatching { pilot.openOrderSupport(request, "fixture-access") }.isFailure)
        reply = StorefrontReply(200, """[${ticket.replace(orderId.toString(), UUID.randomUUID().toString())}]""")
        assertTrue(runCatching { pilot.openOrderSupport(request, "fixture-access") }.isFailure)
    }

    private companion object {
        val orderId = UUID.fromString("31ddaf52-f671-4e2e-9dd8-f65a66536115")
        val orders = """
            [{
              "order_id": "$orderId",
              "reservation_id": "d5902c7b-0520-449f-8b93-28bf0c057fa8",
              "status": "out_for_delivery",
              "subtotal_paise": 5600,
              "created_at": "2026-12-11T06:00:00+00:00",
              "items": [{
                "product_id": "8ca9efb5-48dc-4133-b9e7-ce49e254ac52",
                "name_en": "Tomatoes",
                "name_ta": "தக்காளி",
                "quantity": 2,
                "unit_price_paise": 2800
              }]
            }]
        """.trimIndent()
        val ticket = """{
            "ticket_id":"02d702c1-fc3c-4d2d-b726-515fb30f546a", "order_id":"$orderId", "category":"delivery",
            "created_at":"2026-12-11T06:10:00Z", "resolved_at":null, "status":"open"
        }"""

        fun receipt() = JSONArray(orders).getJSONObject(0).apply {
            remove("reservation_id")
            put("kind", "razorpay_test")
            put("status", "cancelled")
            put("processed_refund_paise", 5_600)
            put("pending_refund_paise", 0)
            put("failed_refund_paise", 0)
            put("tickets", JSONArray("[$ticket]"))
        }.toString()

        fun paidReceipt() = JSONObject(receipt()).apply {
            put("kind", "razorpay_live")
            put("status", "out_for_delivery")
            put("currency", "INR")
            put("delivery_fee_paise", 650)
            put("included_tax_paise", 125)
            put("additional_tax_paise", 75)
            put("paid_total_paise", 6_325)
            put("processed_refund_paise", 0)
        }
    }
}
