package app.zooget.customer

import java.io.IOException
import java.net.URI
import java.util.UUID
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

class RazorpayTestPaymentTest {
    @Test
    fun sendsTheSameReservationForStartStatusAndConfirmation() = runBlocking {
        val requests = mutableListOf<JSONObject>()
        val client = RazorpayTestPaymentClient { body, token ->
            assertEquals(accessToken, token)
            requests += body
            when (body.opt("action")) {
                "start" -> StorefrontReply(200, response("pending", gateway = testGateway))
                "status" -> StorefrontReply(200, response("pending"))
                "confirm" -> StorefrontReply(200, response("confirmed", order = orderId.toString()))
                else -> error("Unexpected Razorpay payment request")
            }
        }

        assertEquals(RazorpayPaymentStatus.Pending(gateway), client.start(reservationId, amountPaise, accessToken))
        assertEquals(RazorpayPaymentStatus.Pending(null), client.status(reservationId, amountPaise, accessToken))
        assertEquals(RazorpayPaymentStatus.Confirmed(orderId), client.confirm(reservationId, amountPaise, receipt, accessToken))
        assertEquals(listOf("start", "status", "confirm"), requests.map { it.getString("action") })
        assertTrue(requests.all { it.getString("reservationId") == reservationId.toString() })
        assertTrue(requests.take(2).all { it.keys().asSequence().toSet() == setOf("action", "reservationId") })
        assertEquals(setOf("action", "reservationId", "providerOrderId", "providerPaymentId", "providerSignature"),
            requests.last().keys().asSequence().toSet())
        assertEquals(receipt.orderId, requests.last().getString("providerOrderId"))
        assertEquals(receipt.paymentId, requests.last().getString("providerPaymentId"))
        assertEquals(receipt.signature, requests.last().getString("providerSignature"))
    }

    @Test
    fun rejectsInvalidGatewayAndUnrelatedPaymentResponse() = runBlocking {
        var answer = response("pending", gateway = testGateway)
        val client = RazorpayTestPaymentClient { _, _ -> StorefrontReply(200, answer) }

        for (malformed in listOf(
            response("pending", gateway = testGateway.replace("rzp_test_", "rzp_live_")),
            response("pending", gateway = testGateway.replace("order_TestRail1", "pay_TestRail1")),
            response("pending", gateway = testGateway, order = orderId.toString()),
            answer.replace(reservationId.toString(), orderId.toString()),
            answer.replace("2450", "2451"), answer.replace("2450", "\"2450\""),
            answer.replace("INR", "USD"), response("pending"),
        )) {
            answer = malformed
            assertNotNull(runCatching { client.start(reservationId, amountPaise, accessToken) }.exceptionOrNull())
        }

        answer = response("pending", gateway = testGateway)
        assertNotNull(runCatching { client.status(reservationId, amountPaise, accessToken) }.exceptionOrNull())
        assertNotNull(runCatching { client.confirm(reservationId, amountPaise, receipt, accessToken) }.exceptionOrNull())
        answer = response("confirmed", order = "1-1-1-1-1")
        assertNotNull(runCatching { client.status(reservationId, amountPaise, accessToken) }.exceptionOrNull())
        answer = response("refund_required")
        assertEquals(RazorpayPaymentStatus.RefundRequired, client.status(reservationId, amountPaise, accessToken))
        answer = response("refund_required", order = orderId.toString())
        assertNotNull(runCatching { client.status(reservationId, amountPaise, accessToken) }.exceptionOrNull())
    }

    @Test
    fun rejectsUnusableCallbackOrCredentialBeforeSending() = runBlocking {
        var calls = 0
        val client = RazorpayTestPaymentClient { _, _ ->
            calls++
            error("Invalid payment input should not reach the network")
        }
        val rejected = runCatching { client.start(reservationId, amountPaise, " ") }.exceptionOrNull() as RazorpayPaymentRejected
        assertEquals(RazorpayPaymentFailure.Unauthorized, rejected.failure)
        assertNotNull(runCatching { client.start(reservationId, 99, accessToken) }.exceptionOrNull())
        for (invalid in listOf(receipt.copy(orderId = "pay_unrelated"), receipt.copy(paymentId = "other"), receipt.copy(signature = "Z".repeat(64)))) {
            assertNotNull(runCatching { client.confirm(reservationId, amountPaise, invalid, accessToken) }.exceptionOrNull())
        }
        assertEquals(0, calls)
    }

    @Test
    fun distinguishesOnlyDocumentedPaymentFaultsAndLeavesOtherFailuresRetryable() = runBlocking {
        var answer = StorefrontReply(503, "")
        val client = RazorpayTestPaymentClient { _, _ -> answer }
        val errors = listOf(
            Triple(401, "", RazorpayPaymentFailure.Unauthorized),
            Triple(403, "forbidden", RazorpayPaymentFailure.Forbidden),
            Triple(404, "reservation_expired", RazorpayPaymentFailure.Expired),
            Triple(409, "reservation_expired", RazorpayPaymentFailure.Expired),
            Triple(409, "payment_disabled", RazorpayPaymentFailure.Disabled),
            Triple(409, "payment_mismatch", RazorpayPaymentFailure.Mismatch),
            Triple(503, "payment_disabled", RazorpayPaymentFailure.Disabled),
            Triple(503, "payment_pending", RazorpayPaymentFailure.Pending),
        )
        for ((status, code, failure) in errors) {
            answer = StorefrontReply(status, JSONObject().put("code", code).toString())
            val rejected = runCatching { client.status(reservationId, amountPaise, accessToken) }.exceptionOrNull() as RazorpayPaymentRejected
            assertEquals(failure, rejected.failure)
        }
        answer = StorefrontReply(500, """{"code":"reservation_expired"}""")
        val unknown = runCatching { client.status(reservationId, amountPaise, accessToken) }.exceptionOrNull()
        assertNotNull(unknown)
        assertFalse(unknown is RazorpayPaymentRejected)
        val dropped = RazorpayTestPaymentClient { _, _ -> throw IOException("Lost the response") }
        assertTrue(runCatching { dropped.start(reservationId, amountPaise, accessToken) }.exceptionOrNull() is IOException)
    }

    @Test
    fun allowsOnlyOptedInStagingAddressesAndPublishableKeys() {
        val stage = URI("https://ylmsejecbgavymaqscjt.supabase.co")
        val key = "sb_publishable_staging-key"
        assertTrue(razorpayTestPaymentAllowed(stage, key, addressEnabled = true, optedIn = true))
        assertFalse(razorpayTestPaymentAllowed(stage, key, addressEnabled = false, optedIn = true))
        assertFalse(razorpayTestPaymentAllowed(stage, key, addressEnabled = true, optedIn = false))
        assertFalse(razorpayTestPaymentAllowed(stage, "sb_secret_key", addressEnabled = true, optedIn = true))
        for (origin in listOf("https://example.com", "$stage.example.com", "$stage/another-path", "$stage:8443")) {
            assertFalse(razorpayTestPaymentAllowed(URI(origin), key, addressEnabled = true, optedIn = true))
        }
    }

    private companion object {
        const val accessToken = "fixture-access"
        const val amountPaise = 2450L
        val reservationId = UUID.fromString("d7fb5670-611d-44a5-93d9-e0a979388709")
        val orderId = UUID.fromString("93fef93c-3f67-4f1d-81dc-d4ae5b92d882")
        val gateway = RazorpayPaymentGateway("rzp_test_Account1", "order_TestRail1")
        val testGateway = """{"keyId":"${gateway.keyId}","orderId":"${gateway.orderId}"}"""
        val receipt = RazorpayPaymentReceipt(gateway.orderId, "pay_Rehearsal1", "a9".repeat(32))

        fun response(status: String, gateway: String = "null", order: String? = null): String {
            val orderJson = order?.let { "\"$it\"" } ?: "null"
            return """{"reservationId":"$reservationId","status":"$status","orderId":$orderJson,"amountPaise":$amountPaise,"currency":"INR","gateway":$gateway}"""
        }
    }
}
