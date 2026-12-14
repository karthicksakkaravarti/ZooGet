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
    fun pilotCancellationKeepsTheVerifiedFullAmountAndScopesEachActionToTheOwnerAndOrder() = runBlocking {
        val amount = 6_325L
        val pending = PilotCancellationRefund(PilotRefundStatus.Pending, amount)
        var row = pilotCancellationRow("confirmed", amount)
        val actions = mutableListOf<String>()
        val reply = JSONObject()
            .put("orderId", orderId.toString()).put("status", "cancelled")
            .put("cancelledAt", "2026-12-11T06:10:00.123456+00:00")
            .put("refundStatus", "pending").put("refundAmountPaise", amount)
        val client = CheckoutClient(
            pilotAftercareEnabled = true,
            postPilotCancellation = { body, token ->
                assertEquals("fixture-access", token)
                assertEquals(2, body.length())
                assertEquals(orderId.toString(), body.getString("orderId"))
                actions.add(body.getString("action"))
                StorefrontReply(200, reply.toString())
            },
        ) { name, _, token ->
            assertEquals("customer_pilot_orders_v1", name)
            assertEquals("fixture-access", token)
            StorefrontReply(200, JSONArray().put(row).toString())
        }

        val confirmed = client.orders("fixture-access").single()
        assertEquals(amount, confirmed.fullRefundAmountPaise)
        assertEquals(5_600L, confirmed.subtotalPaise)
        assertNull(confirmed.pilotRefund)
        assertTrue(runCatching { client.updatePilotCancellation(confirmed, submit = false, "fixture-access") }.isFailure)
        assertTrue(runCatching { client.updatePilotCancellation(confirmed, submit = true, "") }.isFailure)
        assertTrue(actions.isEmpty())
        assertEquals(pending, client.updatePilotCancellation(confirmed, submit = true, "fixture-access"))

        row = pilotCancellationRow("cancelled", refundStatus = "pending", refundAmount = amount)
        val cancelled = client.orders("fixture-access").single()
        assertNull(cancelled.fullRefundAmountPaise)
        assertEquals(pending, cancelled.pilotRefund)
        client.updatePilotCancellation(cancelled, submit = false, "fixture-access")
        client.updatePilotCancellation(cancelled, submit = true, "fixture-access")
        assertEquals(listOf("cancel", "status", "cancel"), actions)

        reply.put("refundAmountPaise", confirmed.subtotalPaise)
        assertTrue(runCatching { client.updatePilotCancellation(cancelled, submit = false, "fixture-access") }.isFailure)
        reply.put("refundAmountPaise", amount).put("orderId", UUID.randomUUID().toString())
        assertTrue(runCatching { client.updatePilotCancellation(cancelled, submit = false, "fixture-access") }.isFailure)

        row = pilotCancellationRow("cancelled", refundStatus = "needs_review", refundAmount = amount)
        reply.put("orderId", orderId.toString()).put("refundStatus", "needs_review")
        val reviewing = client.orders("fixture-access").single()
        assertTrue(runCatching { client.updatePilotCancellation(reviewing, submit = true, "fixture-access") }.isFailure)
        assertEquals(PilotCancellationRefund(PilotRefundStatus.NeedsReview, amount),
            client.updatePilotCancellation(reviewing, submit = false, "fixture-access"))
        assertEquals("status", actions.last())

        for (terminal in listOf(PilotRefundStatus.Processed, PilotRefundStatus.Failed)) {
            row = pilotCancellationRow("cancelled", refundStatus = terminal.backendValue, refundAmount = amount)
            val updated = client.orders("fixture-access").single()
            assertEquals(PilotCancellationRefund(terminal, amount), updated.pilotRefund)
            val callsBefore = actions.size
            assertTrue(runCatching { client.updatePilotCancellation(updated, submit = false, "fixture-access") }.isFailure)
            assertTrue(runCatching { client.updatePilotCancellation(updated, submit = true, "fixture-access") }.isFailure)
            assertEquals(callsBefore, actions.size)
        }
    }

    @Test
    fun cancellationSnapshotsRejectInvalidAmountsOrStatusesAndKeepHistoricalOrders() = runBlocking {
        var row = pilotCancellationRow("cancelled")
        val client = CheckoutClient(pilotAftercareEnabled = true, postPilotCancellation = { _, _ -> error("Unexpected action") }) {
                _, _, _ -> StorefrontReply(200, JSONArray().put(row).toString())
        }
        assertNull(client.orders("fixture-access").single().pilotRefund)
        val invalid = listOf(
            pilotCancellationRow("picking", 6_325),
            pilotCancellationRow("confirmed", 5_599),
            pilotCancellationRow("confirmed", 6_325).put("can_cancel", false),
            pilotCancellationRow("confirmed").put("can_cancel", true),
            pilotCancellationRow("cancelled", refundStatus = "processed"),
            pilotCancellationRow("cancelled", refundAmount = 6_325),
            pilotCancellationRow("cancelled", refundStatus = "unrecognized", refundAmount = 6_325),
            pilotCancellationRow("cancelled", refundStatus = "pending", refundAmount = 5_599),
        )
        for (snapshot in invalid) {
            row = snapshot
            assertTrue(runCatching { client.orders("fixture-access") }.isFailure)
        }
    }

    @Test
    fun paidOrderCancellationCannotUseStagingAftercareAndRequiresItsOwnActivation() = runBlocking {
        var actions = 0
        val proposedAction: suspend (JSONObject, String) -> StorefrontReply = { _, _ ->
            actions++
            error("The disabled endpoint must not be called")
        }
        val staging = CheckoutClient(stagingAftercareEnabled = true, postPilotCancellation = proposedAction) { name, _, _ ->
            assertEquals("customer_orders_v4", name)
            StorefrontReply(200, orders)
        }
        val pilotAftercare = CheckoutClient(pilotAftercareEnabled = true) { name, _, _ ->
            assertEquals("customer_orders_v4", name)
            StorefrontReply(200, orders)
        }
        for (client in listOf(staging, pilotAftercare)) {
            assertFalse(client.pilotCancellationEnabled)
            val order = client.orders("fixture-access").single()
            assertNull(order.fullRefundAmountPaise)
            assertTrue(runCatching { client.updatePilotCancellation(order, submit = true, "fixture-access") }.isFailure)
        }
        assertEquals(0, actions)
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
            "processed_refund_paise" to 6_326,
            "pending_refund_paise" to 6_326,
            "failed_refund_paise" to 6_326,
            "review_refund_paise" to -1,
        )) {
            response = paidReceipt().put(field, badValue).toString()
            assertTrue(field, runCatching { pilot.orderReceipt(orderId, "fixture-access") }.isFailure)
        }
    }

    @Test
    fun paidReceiptSeparatesFulfillmentNoticesFromVerifiedRefunds() = runBlocking {
        var payload = paidReceipt()
        val pilot = CheckoutClient(pilotAftercareEnabled = true) { name, _, _ ->
            assertEquals("customer_pilot_order_receipt_v1", name)
            StorefrontReply(200, payload.toString())
        }
        val older = checkNotNull(pilot.orderReceipt(orderId, "fixture-access"))
        assertNull(older.fulfillmentNotice)
        assertEquals(0L, older.reviewRefundPaise)

        for (notice in OrderFulfillmentNotice.entries) {
            payload = paidReceipt().put("fulfillment_notice", notice.backendValue)
            val receipt = checkNotNull(pilot.orderReceipt(orderId, "fixture-access"))
            assertEquals(notice, receipt.fulfillmentNotice)
            assertEquals(0L, receipt.processedRefundPaise)
            assertEquals(0L, receipt.reviewRefundPaise)
        }
        payload.put("fulfillment_notice", "new_notice")
        assertNull(pilot.orderReceipt(orderId, "fixture-access")?.fulfillmentNotice)

        payload = paidReceipt().put("status", "cancelled").put("processed_refund_paise", 6_325)
        assertEquals(6_325L, checkNotNull(pilot.orderReceipt(orderId, "fixture-access")).processedRefundPaise)

        payload = paidReceipt().put("status", "delivered").put("fulfillment_notice", "recall_notice")
            .put("processed_refund_paise", 1_200).put("pending_refund_paise", 300).put("review_refund_paise", 4_800)
        val reviewed = checkNotNull(pilot.orderReceipt(orderId, "fixture-access"))
        assertEquals(OrderFulfillmentNotice.RecallNotice, reviewed.fulfillmentNotice)
        assertEquals(1_200L, reviewed.processedRefundPaise)
        assertEquals(300L, reviewed.pendingRefundPaise)
        assertEquals(4_800L, reviewed.reviewRefundPaise)
        payload.put("review_refund_paise", 4_826)
        assertTrue(runCatching { pilot.orderReceipt(orderId, "fixture-access") }.isFailure)
    }

    @Test
    fun stagingDateHoldBlocksPinWhileOtherStagingNoticesStayOptional() = runBlocking {
        val payload = paidReceipt().put("kind", "sandbox").put("status", "out_for_delivery")
        val staged = CheckoutClient(stagingAftercareEnabled = true) { name, _, _ ->
            assertEquals("customer_order_receipt_v1", name)
            StorefrontReply(200, payload.toString())
        }
        payload.put("fulfillment_notice", "lot_date_hold")
        val held = checkNotNull(staged.orderReceipt(orderId, "fixture-access"))
        assertEquals(OrderFulfillmentNotice.LotDateHold, held.fulfillmentNotice)
        assertTrue(held.fulfillmentNotice?.blocksDeliveryPin == true)
        assertTrue(OrderFulfillmentNotice.RecallHold.blocksDeliveryPin)
        assertFalse(OrderFulfillmentNotice.RecallNotice.blocksDeliveryPin)
        for (unknown in listOf("recall_hold", "future_notice")) {
            payload.put("fulfillment_notice", unknown)
            assertNull(staged.orderReceipt(orderId, "fixture-access")?.fulfillmentNotice)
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

        fun pilotCancellationRow(
            status: String,
            fullRefund: Long? = null,
            refundStatus: String? = null,
            refundAmount: Long? = null,
        ) = JSONArray(orders).getJSONObject(0).apply {
            put("status", status)
            put("can_cancel", fullRefund != null)
            put("full_refund_amount_paise", fullRefund ?: JSONObject.NULL)
            put("refund_status", refundStatus ?: JSONObject.NULL)
            put("refund_amount_paise", refundAmount ?: JSONObject.NULL)
        }
    }
}
