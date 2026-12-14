package app.zooget.customer

import java.time.Instant
import java.util.UUID
import kotlinx.coroutines.CompletableDeferred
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

class RazorpayCheckoutTest {
    @Test
    fun persistsTheHoldBeforeStartingAndOnlyReopensTheSameProviderOrder() = runBlocking {
        val fixture = Fixture()
        var offeredOrderId = receipt.orderId
        val client = RazorpayTestPaymentClient { request, token ->
            assertEquals("fixture-$owner", token)
            assertEquals(held.id.toString(), request.getString("reservationId"))
            assertEquals(CheckoutOrderAttempt(held), fixture.savedAttempt(owner)?.order)
            when (request.getString("action")) {
                "start" -> response("pending", providerOrderId = offeredOrderId)
                "confirm" -> {
                    assertEquals(receipt.orderId, request.getString("providerOrderId"))
                    assertEquals(receipt.paymentId, request.getString("providerPaymentId"))
                    assertEquals(receipt.signature, request.getString("providerSignature"))
                    response("confirmed", orderId = orderId)
                }
                else -> error("Unexpected payment action")
            }
        }
        val initial = fixture.checkout(client, this)
        initial.start(held)
        yield()

        val firstPresentation = checkNotNull(initial.presentation)
        val saved = checkNotNull(fixture.journal[owner])
        assertEquals(receipt.orderId, fixture.savedAttempt(owner)?.providerOrderId)
        for (unneeded in listOf(testKey, receipt.paymentId, receipt.signature, "Fixture street", "Fixture market")) {
            assertFalse(saved.contains(unneeded))
        }
        assertTrue(initial.claimPresentation(firstPresentation.id))
        assertFalse(initial.claimPresentation(firstPresentation.id))

        val restored = fixture.checkout(client, this)
        offeredOrderId = "order_Different"
        restored.start(null)
        yield()
        assertNull(restored.presentation)
        assertEquals(saved, fixture.journal[owner])
        assertTrue(restored.locked)

        offeredOrderId = receipt.orderId
        restored.start(null)
        yield()
        val resumed = checkNotNull(restored.presentation)
        assertEquals(firstPresentation.gateway, resumed.gateway)
        assertEquals(held.subtotalPaise, resumed.amountPaise)
        assertTrue(restored.claimPresentation(resumed.id))
        restored.completePresentation(receipt.copy(orderId = "order_Different"))
        assertTrue(fixture.settlements.isEmpty())
        assertTrue(restored.canCheck())

        restored.start(null)
        yield()
        assertTrue(restored.claimPresentation(checkNotNull(restored.presentation).id))
        restored.completePresentation(receipt)
        yield()
        restored.completePresentation(receipt)
        assertEquals(RazorpayCheckoutState.Confirmed(orderId), restored.state)
        assertEquals(listOf(owner to CheckoutOrderAttempt(held)), fixture.settlements)
        assertNull(fixture.journal[owner])
        assertFalse(restored.locked)
    }

    @Test
    fun confirmsOnlyTheOriginalOwnersAttemptAfterAnAccountSwitch() = runBlocking {
        val fixture = Fixture()
        val inFlightConfirmation = CompletableDeferred<StorefrontReply>()
        var confirmationStarted = false
        val client = RazorpayTestPaymentClient { request, token ->
            assertEquals("fixture-$owner", token)
            assertEquals(held.id.toString(), request.getString("reservationId"))
            when (request.getString("action")) {
                "start" -> response("pending", providerOrderId = receipt.orderId)
                "confirm" -> {
                    confirmationStarted = true
                    inFlightConfirmation.await()
                }
                "status" -> response("confirmed", orderId = orderId)
                else -> error("Unexpected payment action")
            }
        }
        val checkout = fixture.checkout(client, this)
        checkout.start(held)
        yield()
        assertTrue(checkout.claimPresentation(checkNotNull(checkout.presentation).id))
        checkout.completePresentation(receipt)
        yield()
        assertTrue(confirmationStarted)

        fixture.currentOwner = "other-owner"
        checkout.restore(fixture.currentOwner, null)
        inFlightConfirmation.complete(response("confirmed", orderId = orderId))
        yield()
        assertEquals(RazorpayCheckoutState.Idle, checkout.state)
        assertFalse(checkout.canCheck())
        assertTrue(fixture.settlements.isEmpty())
        assertNotNull(fixture.journal[owner])
        assertNull(fixture.journal["other-owner"])

        fixture.currentOwner = owner
        checkout.restore(owner, fixture.savedAttempt(owner))
        checkout.checkStatus()
        yield()
        checkout.checkStatus()
        assertEquals(RazorpayCheckoutState.Confirmed(orderId), checkout.state)
        assertEquals(listOf(owner to CheckoutOrderAttempt(held)), fixture.settlements)
    }

    @Test
    fun neverPresentsCheckoutIfEitherRecoveryWriteFails() = runBlocking {
        val fixture = Fixture()
        var starts = 0
        val checkout = fixture.checkout(RazorpayTestPaymentClient { request, _ ->
            assertEquals("start", request.getString("action"))
            starts++
            response("pending", providerOrderId = receipt.orderId)
        }, this)

        fixture.save = { false }
        checkout.start(held)
        yield()
        assertEquals(0, starts)
        assertNull(checkout.presentation)
        assertEquals(RazorpayCheckoutState.Failed(R.string.razorpay_test_save_failed), checkout.state)

        fixture.save = { it?.providerOrderId == null }
        checkout.start(held)
        yield()
        assertEquals(1, starts)
        assertNull(checkout.presentation)
        assertEquals(RazorpayCheckoutState.Pending(R.string.razorpay_test_save_failed), checkout.state)
        assertEquals(RazorpayOrderAttempt(held), fixture.savedAttempt(owner))
        assertTrue(checkout.locked)
    }

    @Test
    fun requiresAServerStatusCheckBeforeDiscardingAnExpiredAttempt() = runBlocking {
        val fixture = Fixture()
        val checkout = fixture.checkout(RazorpayTestPaymentClient { request, _ ->
            assertEquals("status", request.getString("action"))
            assertEquals(held.id.toString(), request.getString("reservationId"))
            response("pending")
        }, this)
        val attempt = RazorpayOrderAttempt(held).copy(providerOrderId = receipt.orderId)
        fixture.now = held.expiresAt.plusSeconds(1)
        fixture.journal[owner] = attempt.encode()
        checkout.restore(owner, fixture.savedAttempt(owner))

        checkout.abandonExpired()
        assertFalse(checkout.canStart(null))
        assertTrue(checkout.locked)
        assertEquals(attempt, fixture.savedAttempt(owner))

        checkout.checkStatus()
        yield()
        assertEquals(RazorpayCheckoutState.ExpiredUnpaid, checkout.state)
        checkout.abandonExpired()
        yield()
        assertNull(fixture.journal[owner])
        assertTrue(fixture.settlements.isEmpty())
        assertEquals(listOf(held.id), fixture.closedHolds)
        assertFalse(checkout.locked)
    }

    private class Fixture {
        var currentOwner = owner
        var now: Instant = held.expiresAt.minusSeconds(30)
        var save: (RazorpayOrderAttempt?) -> Boolean = { true }
        val journal = mutableMapOf<String, String>()
        val settlements = mutableListOf<Pair<String, CheckoutOrderAttempt>>()
        val closedHolds = mutableListOf<UUID>()

        fun savedAttempt(owner: String): RazorpayOrderAttempt? = journal[owner]?.let(RazorpayOrderAttempt::decode)

        fun checkout(client: RazorpayTestPaymentClient, scope: CoroutineScope): RazorpayCheckout = RazorpayCheckout(
            client = client,
            coroutineScope = scope,
            ownerId = { currentOwner },
            activeCredential = { CheckoutCredential(currentOwner, "fixture-$currentOwner") },
            saveAttempts = { owner, attempts ->
                val attempt = attempts.singleOrNull()
                if (!save(attempt)) {
                    false
                } else {
                    if (attempt == null) journal.remove(owner) else journal[owner] = attempt.encode()
                    true
                }
            },
            settleBasket = { owner, attempt, remaining ->
                assertEquals(currentOwner, owner)
                assertTrue(remaining.isEmpty())
                journal.remove(owner)
                settlements.add(owner to attempt.order)
            },
            closeHold = { closedHolds.add(it) },
            now = { now },
        ).also { it.restore(currentOwner, savedAttempt(currentOwner)) }
    }

    private companion object {
        const val owner = "original-owner"
        const val testKey = "rzp_test_Fixture123"
        val held = CheckoutReservation(
            UUID.fromString("b46447e2-759e-4bde-8554-7ae42abad0c0"),
            Instant.parse("2026-12-14T11:00:00Z"),
            2500L,
            listOf(ReservationLine("4a935cd1-746b-44bc-97cd-d92fdfd4ac9f", "Rice", "அரிசி", 1, 2500)),
            DeliveryAddressDetails("Fixture street", "Fixture market"),
        )
        val receipt = RazorpayPaymentReceipt("order_Fixture123", "pay_Fixture123", "f1".repeat(32))
        val orderId = UUID.fromString("b73fa63e-718a-472d-bb08-4bb32b1500a0")

        fun response(status: String, providerOrderId: String? = null, orderId: UUID? = null): StorefrontReply {
            val gateway = providerOrderId?.let { JSONObject().put("keyId", testKey).put("orderId", it) }
            val body = JSONObject().put("reservationId", held.id.toString())
                .put("status", status)
                .put("orderId", orderId?.toString() ?: JSONObject.NULL)
                .put("amountPaise", held.subtotalPaise)
                .put("currency", "INR")
                .put("gateway", gateway ?: JSONObject.NULL)
            return StorefrontReply(200, body.toString())
        }
    }
}
