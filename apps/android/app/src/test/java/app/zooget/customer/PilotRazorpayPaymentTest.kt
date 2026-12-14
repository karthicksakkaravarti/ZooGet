package app.zooget.customer

import java.net.URI
import java.time.Instant
import java.util.UUID
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.yield
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class PilotRazorpayPaymentTest {
    @Test
    fun liveCheckoutRequiresItsOwnFlagAndTheExactApprovedNonStagingProject() {
        val origin = "https://0123456789abcdefghij.supabase.co"
        val staging = "https://ylmsejecbgavymaqscjt.supabase.co"
        assertTrue(pilotRazorpayPaymentAllowed(URI(origin), origin, "sb_publishable_fixture", true))
        assertFalse(pilotRazorpayPaymentAllowed(URI(origin), origin, "sb_publishable_fixture", false))
        assertFalse(pilotRazorpayPaymentAllowed(URI(staging), staging, "sb_publishable_fixture", true))
        assertFalse(pilotRazorpayPaymentAllowed(URI(origin), staging, "sb_publishable_fixture", true))
        assertFalse(pilotRazorpayPaymentAllowed(URI("$origin/"), "$origin/", "sb_publishable_fixture", true))
        assertFalse(pilotRazorpayPaymentAllowed(URI(origin), origin, "", true))
    }

    @Test
    fun validatesTheLiveResponseAndAcceptedPayableInsteadOfMerchandise() = runBlocking {
        var reply = liveReply("pending", gateway = true)
        val client = PilotRazorpayPaymentClient { body, token ->
            assertEquals("owner-token", token)
            assertEquals(setOf("action", "reservationId", "quoteId"), body.keys().asSequence().toSet())
            assertEquals(hold.id.toString(), body.getString("reservationId"))
            assertEquals(quote.id.toString(), body.getString("quoteId"))
            reply
        }
        val attempt = pilotAttempt()
        val expected = RazorpayPaymentGateway("rzp_live_Fixture", "order_Pilot", RazorpayPaymentMode.Pilot)
        assertEquals(RazorpayPaymentStatus.Pending(expected), client.start(attempt, "owner-token"))
        assertNotNull(runCatching { client.status(attempt, "owner-token") }.exceptionOrNull())
        assertNotNull(runCatching {
            client.start(attempt.copy(providerOrderId = "order_Different"), "owner-token")
        }.exceptionOrNull())

        val valid = JSONObject(liveReply("pending", gateway = true).body)
        val invalid = listOf(
            JSONObject(valid.toString()).put("mode", "test"),
            JSONObject(valid.toString()).put("amountPaise", hold.subtotalPaise),
            JSONObject(valid.toString()).put("quoteId", orderId.toString()),
            JSONObject(valid.toString()).put("reservationId", orderId.toString()),
            JSONObject(valid.toString()).put("currency", "USD"),
            JSONObject(valid.toString()).put("gateway", JSONObject().put("keyId", "rzp_test_Fixture").put("orderId", "order_Pilot")),
        )
        for (body in invalid) {
            reply = StorefrontReply(200, body.toString())
            assertNotNull(runCatching { client.start(attempt, "owner-token") }.exceptionOrNull())
        }
    }

    @Test
    fun persistsQuoteAndOrderBeforeSdkAndOnlySettlesAfterVerifiedServerConfirmation() = runBlocking {
        val fixture = Fixture()
        val client = PilotRazorpayPaymentClient { body, _ ->
            val journal = checkNotNull(fixture.saved)
            assertEquals(PilotPaymentTerms(quote.id, quote.payablePaise), journal.pilotTerms)
            assertEquals(CheckoutOrderAttempt(hold), journal.order)
            when (body.getString("action")) {
                "start" -> liveReply("pending", gateway = true)
                "confirm" -> {
                    assertEquals(receipt.orderId, journal.providerOrderId)
                    assertEquals(receipt.orderId, body.getString("providerOrderId"))
                    assertEquals(receipt.paymentId, body.getString("providerPaymentId"))
                    assertEquals(receipt.signature, body.getString("providerSignature"))
                    liveReply("pending")
                }
                "status" -> liveReply("confirmed", confirmedOrder = orderId)
                else -> error("Unexpected pilot action")
            }
        }
        val checkout = fixture.checkout(client, this)
        assertFalse(checkout.canStart(hold))
        assertFalse(checkout.canStart(hold, quote.copy(acceptedAt = null)))
        assertFalse(checkout.canStart(hold, quote.copy(reservationId = orderId)))
        assertFalse(checkout.canStart(hold, quote.copy(merchandisePaise = 1)))
        checkout.start(hold, quote)
        yield()
        val presentation = checkNotNull(checkout.presentation)
        assertEquals(quote.payablePaise, presentation.amountPaise)
        assertEquals(receipt.orderId, fixture.saved?.providerOrderId)
        assertEquals(fixture.saved, RazorpayOrderAttempt.decode(checkNotNull(fixture.saved).encode()))
        assertTrue(checkout.claimPresentation(presentation.id))
        checkout.completePresentation(receipt)
        yield()
        assertEquals(RazorpayCheckoutState.Pending(), checkout.state)
        assertTrue(fixture.settled.isEmpty())
        assertNotNull(fixture.saved)

        val restored = fixture.checkout(client, this)
        restored.checkStatus()
        yield()
        assertEquals(RazorpayCheckoutState.Confirmed(orderId), restored.state)
        assertEquals(listOf(CheckoutOrderAttempt(hold)), fixture.settled)
        assertNull(fixture.saved)
    }

    @Test
    fun keepsAnExpiredLiveBindingUntilTheServerReportsATerminalOutcome() = runBlocking {
        val fixture = Fixture()
        val attempt = pilotAttempt().copy(providerOrderId = receipt.orderId)
        fixture.now = hold.expiresAt.plusSeconds(1)
        fixture.saved = attempt
        var reply = liveReply("pending")
        val client = PilotRazorpayPaymentClient { body, _ ->
            assertEquals("status", body.getString("action"))
            reply
        }
        val checkout = fixture.checkout(client, this)
        assertFalse(checkout.canStart(null))
        assertFalse(checkout.locked)
        checkout.checkPreviousStatus(hold.id)
        yield()
        assertEquals(RazorpayCheckoutState.Pending(), checkout.previousPayments.single().state)
        checkout.abandonExpired()
        yield()
        assertEquals(attempt, fixture.saved)
        assertFalse(checkout.locked)

        reply = liveReply("refund_required")
        checkout.checkPreviousStatus(hold.id)
        yield()
        assertEquals(RazorpayCheckoutState.RefundRequired, checkout.previousPayments.single().state)
        assertTrue(fixture.settled.isEmpty())
        assertNull(fixture.saved)
    }

    @Test
    fun onlyAnExpiredUnexposedAttemptCanClearAfterAConfirmedMissingBinding() = runBlocking {
        val fixture = Fixture()
        fixture.now = hold.expiresAt.plusSeconds(1)
        fixture.saved = pilotAttempt()
        val client = PilotRazorpayPaymentClient { body, _ ->
            assertEquals("status", body.getString("action"))
            StorefrontReply(404, """{"code":"reservation_expired"}""")
        }
        val checkout = fixture.checkout(client, this)
        checkout.checkPreviousStatus(hold.id)
        yield()
        assertEquals(RazorpayCheckoutState.ExpiredUnpaid, checkout.previousPayments.single().state)
        assertNull(fixture.saved)
        assertTrue(fixture.settled.isEmpty())
    }

    @Test
    fun aLaterHoldCanPayAndRecoverAlongsideMultiplePreviousPayments() = runBlocking {
        val fixture = Fixture()
        val prior = pilotAttempt().copy(providerOrderId = receipt.orderId)
        val earlier = prior.copy(
            order = CheckoutOrderAttempt(hold.copy(id = UUID.randomUUID())),
            pilotTerms = PilotPaymentTerms(UUID.randomUUID(), quote.payablePaise),
            providerOrderId = "order_Earlier",
        )
        fixture.now = hold.expiresAt.plusSeconds(1)
        fixture.journal = listOf(prior, earlier)
        val next = hold.copy(id = UUID.randomUUID(), expiresAt = hold.expiresAt.plusSeconds(300))
        val nextQuote = quote.copy(id = UUID.randomUUID(), reservationId = next.id, expiresAt = next.expiresAt)
        val actions = mutableListOf<Pair<String, String>>()
        val client = PilotRazorpayPaymentClient { body, _ ->
            val action = body.getString("action")
            val reservation = body.getString("reservationId")
            actions.add(action to reservation)
            val response = when (reservation) {
                next.id.toString() -> liveReply("pending", gateway = true, terms = nextQuote, providerOrderId = "order_Next")
                prior.order.reservationId.toString() -> liveReply("confirmed", confirmedOrder = orderId)
                else -> error("Unexpected payment scope")
            }
            response
        }
        val checkout = fixture.checkout(client, this)
        assertTrue(checkout.canStart(next, nextQuote))
        assertFalse(checkout.canStart(hold, quote))
        checkout.start(next, nextQuote)
        yield()
        val presentation = checkNotNull(checkout.presentation)
        assertEquals("order_Next", presentation.gateway.orderId)
        assertTrue(checkout.claimPresentation(presentation.id))
        checkout.completePresentation(null)
        assertEquals(setOf(hold.id, earlier.order.reservationId, next.id), fixture.journal.map { it.order.reservationId }.toSet())

        val relaunched = fixture.checkout(client, this)
        assertEquals(next.id, relaunched.pendingOrder?.reservationId)
        assertEquals(setOf(hold.id, earlier.order.reservationId), relaunched.previousPayments.map { it.id }.toSet())
        relaunched.checkPreviousStatus(hold.id)
        yield()
        assertEquals(RazorpayCheckoutState.Confirmed(orderId), relaunched.previousPayments.first { it.id == hold.id }.state)
        assertEquals(next.id, relaunched.pendingOrder?.reservationId)
        assertEquals(listOf(next.id, earlier.order.reservationId), fixture.journal.map { it.order.reservationId })
        assertEquals(listOf("start" to next.id.toString(), "status" to hold.id.toString()), actions)
        assertEquals(fixture.journal, decodePilotRazorpayJournal(encodePilotRazorpayJournal(fixture.journal)))
        assertEquals(listOf(prior), decodePilotRazorpayJournal(prior.encode()))
    }

    @Test
    fun pilotGatewayMinimumUsesThePayableEvenWhenMerchandiseIsBelowOneRupee() {
        val smallHold = hold.copy(subtotalPaise = 90, items = hold.items.map { it.copy(unitPricePaise = 45) })
        val acceptedQuote = quote.copy(merchandisePaise = 90, deliveryFeePaise = 10,
            includedTaxPaise = 0, additionalTaxPaise = 0, payablePaise = 100)
        val terms = PilotPaymentTerms.accepted(acceptedQuote, smallHold, hold.expiresAt.minusSeconds(30))
        assertEquals(PilotPaymentTerms(quote.id, 100), terms)
        val attempt = RazorpayOrderAttempt(CheckoutOrderAttempt(smallHold), hold.expiresAt, pilotTerms = terms)
        assertEquals(attempt, RazorpayOrderAttempt.decode(attempt.encode()))
    }

    private class Fixture {
        var now = hold.expiresAt.minusSeconds(30)
        var journal = emptyList<RazorpayOrderAttempt>()
        var saved: RazorpayOrderAttempt?
            get() = journal.singleOrNull()
            set(value) { journal = listOfNotNull(value) }
        val settled = mutableListOf<CheckoutOrderAttempt>()

        fun checkout(client: PilotRazorpayPaymentClient, scope: CoroutineScope) = RazorpayCheckout(
            client, scope, ownerId = { "buyer" }, activeCredential = { CheckoutCredential("buyer", "owner-token") },
            saveAttempts = { _, attempts ->
                journal = attempts
                true
            },
            settleBasket = { _, attempt, remaining ->
                settled.add(attempt.order)
                journal = remaining
                true
            },
            closeHold = {},
            now = { now },
        ).also { it.restore("buyer", journal) }
    }

    private companion object {
        val orderId: UUID = UUID.fromString("50000000-0000-4000-8000-000000000001")
        val hold = CheckoutReservation(
            UUID.fromString("50000000-0000-4000-8000-000000000002"),
            Instant.parse("2026-12-15T10:00:00Z"),
            8000,
            listOf(ReservationLine("50000000-0000-4000-8000-000000000003", "Rice", "அரிசி", 2, 4000)),
            DeliveryAddressDetails("Synthetic road", "Synthetic market"),
        )
        val quote = PilotCheckoutQuote(
            UUID.fromString("50000000-0000-4000-8000-000000000004"), hold.id,
            UUID.fromString("50000000-0000-4000-8000-000000000005"), hold.subtotalPaise,
            900, 280, 195, 9095, "INR", hold.expiresAt, hold.expiresAt.minusSeconds(60),
        )
        val receipt = RazorpayPaymentReceipt("order_Pilot", "pay_Pilot", "a".repeat(64))

        fun pilotAttempt() = RazorpayOrderAttempt(
            CheckoutOrderAttempt(hold), hold.expiresAt, pilotTerms = PilotPaymentTerms(quote.id, quote.payablePaise),
        )

        fun liveReply(
            status: String, gateway: Boolean = false, confirmedOrder: UUID? = null, terms: PilotCheckoutQuote = quote,
            providerOrderId: String = receipt.orderId,
        ) = StorefrontReply(
            200, JSONObject()
                .put("mode", "live").put("currency", "INR").put("status", status)
                .put("amountPaise", terms.payablePaise).put("reservationId", terms.reservationId.toString()).put("quoteId", terms.id.toString())
                .put("orderId", confirmedOrder?.toString() ?: JSONObject.NULL)
                .put("gateway", if (gateway) JSONObject().put("keyId", "rzp_live_Fixture").put("orderId", providerOrderId) else JSONObject.NULL)
                .toString(),
        )
    }
}
