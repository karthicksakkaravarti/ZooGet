package app.zooget.customer

import java.io.IOException
import java.time.Instant
import java.util.UUID
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.yield
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class CheckoutTest {
    @Test
    fun validatesAddressByServerCharacterAndWhitespaceRules() {
        val address = DeliveryAddressDetails.validated("\u00a012 Main Road\u3000", "\u202fNear market ")
        assertEquals(DeliveryAddressDetails("12 Main Road", "Near market"), address)
        assertNotNull(DeliveryAddressDetails.validated("🏠".repeat(160), "🛒".repeat(120)))
        assertNull(DeliveryAddressDetails.validated("🏠".repeat(161), "Near market"))
        assertNull(DeliveryAddressDetails.validated("12 Main Road", "🛒".repeat(121)))
        assertNull(DeliveryAddressDetails.validated("\t12 Main Road", "Near market"))
        assertNull(DeliveryAddressDetails.validated("12 Main Road", "Near\u2028market"))
        assertNull(DeliveryAddressDetails.validated("\u00a0\u3000", "Near market"))
        assertNull(DeliveryAddressDetails.validated("12 Main Road", "\ud800"))
    }

    @Test
    fun addressesUseV2WithExactServerSnapshotAndNoV1Fallback() = runBlocking {
        val address = DeliveryAddressDetails("12 Main Road", "Near market")
        val attempt = CheckoutRequest(inside, basket.quantities, deliveryAddress = address)
        val row = JSONArray(quote).getJSONObject(0)
        val addressedQuote = JSONObject().put("address_line", address.addressLine).put("landmark", address.landmark)
        var calls = 0
        var reply = StorefrontReply(200, JSONArray().put(row.put("delivery_address", addressedQuote)).toString())
        val client = CheckoutClient(deliveryAddressEnabled = true) { name, body, _ ->
            calls++
            assertEquals("reserve_checkout_v2", name)
            assertEquals(attempt.id.toString(), body.getString("p_request_id"))
            assertEquals(address.addressLine, body.getString("p_address_line"))
            assertEquals(address.landmark, body.getString("p_landmark"))
            return@CheckoutClient reply
        }

        assertEquals(address, client.reserve(attempt, credential.accessToken).deliveryAddress)
        assertNotNull(runCatching { client.reserve(attempt.copy(deliveryAddress = null), credential.accessToken) }.exceptionOrNull())
        assertEquals(1, calls)

        reply = StorefrontReply(200, JSONArray().put(row.put("delivery_address", addressedQuote.put("landmark", "Another landmark"))).toString())
        assertNotNull(runCatching { client.reserve(attempt, credential.accessToken) }.exceptionOrNull())
        reply = StorefrontReply(200, quote)
        assertNotNull(runCatching { client.reserve(attempt, credential.accessToken) }.exceptionOrNull())
        reply = StorefrontReply(404, """{"code":"PGRST202"}""")
        val rejected = runCatching { client.reserve(attempt, credential.accessToken) }.exceptionOrNull() as CheckoutRejected
        assertEquals(CheckoutFailure.Closed, rejected.failure)
        assertEquals(4, calls)
    }

    @Test
    fun sandboxUsesOnlyReservationAndAcceptsOnlyExactNoChargeResponses() = runBlocking {
        var calls = 0
        val orderId = UUID.fromString("40000000-0000-4000-8000-000000000001")
        val success = """{"reservationId":"$reservationId","orderId":"$orderId","amountPaise":19800,"currency":"INR","test":true}"""
        var reply = StorefrontReply(200, success)
        val client = CheckoutClient(deliveryAddressEnabled = true, postSandbox = { body, token ->
            calls++
            assertEquals(credential.accessToken, token)
            assertEquals(setOf("reservationId"), body.keys().asSequence().toSet())
            assertEquals(reservationId.toString(), body.getString("reservationId"))
            reply
        }) { _, _, _ -> error("Sandbox should not write to an RPC directly") }
        val disabled = CheckoutClient(postSandbox = { _, _ -> error("Must never request sandbox without addresses") }) { _, _, _ ->
            error("Must never request sandbox without addresses")
        }
        assertFalse(disabled.stagingTestCheckoutEnabled)
        assertNotNull(runCatching { disabled.placeStagingTestOrder(reservationId, 19_800, credential.accessToken) }.exceptionOrNull())
        assertNotNull(runCatching { client.placeStagingTestOrder(reservationId, 19_800, "") }.exceptionOrNull())
        assertEquals(0, calls)
        assertEquals(SandboxOrder(orderId, reservationId, 19_800), client.placeStagingTestOrder(reservationId, 19_800, credential.accessToken))

        for (malformed in listOf(
            success.replace("19800", "19801"), success.replace("true", "\"true\""),
            success.replace("INR", "USD"), success.replace(reservationId.toString(), orderId.toString()),
        )) {
            reply = StorefrontReply(200, malformed)
            val error = runCatching { client.placeStagingTestOrder(reservationId, 19_800, credential.accessToken) }.exceptionOrNull()
            assertNotNull(error)
            assertFalse(error is SandboxOrderRejected)
        }

        for (failure in SandboxOrderFailure.entries) {
            reply = StorefrontReply(failure.status, JSONObject().put("code", failure.backendCode).toString())
            val error = runCatching { client.placeStagingTestOrder(reservationId, 19_800, credential.accessToken) }.exceptionOrNull() as SandboxOrderRejected
            assertEquals(failure, error.failure)
        }
        reply = StorefrontReply(503, """{"code":"reservation_expired"}""")
        val retryable = runCatching { client.placeStagingTestOrder(reservationId, 19_800, credential.accessToken) }.exceptionOrNull()
        assertNotNull(retryable)
        assertFalse(retryable is SandboxOrderRejected)
    }

    @Test
    fun sendsOnlyAuthenticatedSnapshotAndUsesTheServerPrice() = runBlocking {
        val attempt = CheckoutRequest(inside, basket.quantities)
        val client = CheckoutClient { path, payload, token ->
            assertEquals("fixture-access", token)
            when (path) {
                "reserve_checkout_v1" -> {
                    assertEquals(inside.latitude, payload.getDouble("p_latitude"), 0.0)
                    assertEquals(inside.longitude, payload.getDouble("p_longitude"), 0.0)
                    assertEquals(attempt.id.toString(), payload.getString("p_request_id"))
                    val item = payload.getJSONArray("p_items").getJSONObject(0)
                    assertEquals(setOf("product_id", "quantity"), item.keys().asSequence().toSet())
                    assertEquals(productId, item.getString("product_id"))
                    assertEquals(2, item.getInt("quantity"))
                    StorefrontReply(200, quote)
                }
                "release_checkout_v1" -> {
                    assertEquals(reservationId.toString(), payload.getString("p_reservation_id"))
                    StorefrontReply(200, "true")
                }
                else -> error("Unexpected checkout path")
            }
        }

        val held = client.reserve(attempt, "fixture-access")
        assertEquals(reservationId, held.id)
        assertEquals(expiry, held.expiresAt)
        assertEquals(19_800L, held.subtotalPaise)
        assertEquals(9_900, held.items.single().unitPricePaise)
        assertTrue(client.release(held.id, "fixture-access"))
        assertNotNull(runCatching { client.reserve(attempt, "") }.exceptionOrNull())
    }

    @Test
    fun reusesUncertainAttemptAndDoesNotUnlockUntilReleaseIsConfirmed() = runBlocking {
        val requests = mutableListOf<JSONObject>()
        var releases = 0
        val client = CheckoutClient { path, payload, _ ->
            if (path == "reserve_checkout_v1") {
                requests += payload
                if (requests.size == 1) throw IOException("Connection lost after submitting")
                StorefrontReply(200, quote)
            } else {
                assertEquals(reservationId.toString(), payload.getString("p_reservation_id"))
                if (releases++ == 0) throw IOException("Connection lost after releasing")
                StorefrontReply(200, "true")
            }
        }
        val checkout = BasketCheckout(client, this, { owner }, { credential }, {}, { expiry.minusSeconds(30) })
        checkout.reserve(inside, basket)
        checkout.reserve(inside, basket)
        yield()
        assertEquals(1, requests.size)
        assertTrue(checkout.state is CheckoutState.Retry)
        assertTrue(checkout.locked)

        checkout.reserve(null, Basket())
        yield()
        assertEquals(requests[0].toString(), requests[1].toString())
        assertEquals(reservationId, (checkout.state as CheckoutState.Held).reservation.id)

        checkout.release()
        yield()
        assertTrue((checkout.state as CheckoutState.Held).releaseFailed)
        assertTrue(checkout.locked)
        checkout.release()
        yield()
        assertEquals(CheckoutState.Idle(R.string.hold_released), checkout.state)
        assertFalse(checkout.locked)
    }

    @Test
    fun scopesTheHoldToTheAuthorizedOwnerAndExpiresOnForegroundCheck() = runBlocking {
        var currentOwner: String? = owner
        var now = expiry.minusSeconds(60)
        val response = CompletableDeferred<StorefrontReply>()
        var requests = 0
        val client = CheckoutClient { _, _, _ -> requests++; response.await() }
        val checkout = BasketCheckout(client, this, { currentOwner }, { credential }, {}, { now })
        checkout.reserve(null, basket)
        assertFalse(checkout.locked)
        currentOwner = null
        checkout.reserve(inside, basket)
        assertFalse(checkout.locked)
        assertEquals(0, requests)

        currentOwner = owner
        checkout.reserve(inside, basket)
        yield()
        assertEquals(1, requests)
        currentOwner = "different-owner"
        response.complete(StorefrontReply(200, quote))
        yield()
        assertEquals(CheckoutState.Idle(), checkout.state)

        currentOwner = owner
        assertTrue(checkout.state is CheckoutState.Held)
        now = expiry
        checkout.expireIfNeeded()
        assertEquals(CheckoutState.Idle(R.string.hold_expired), checkout.state)
        assertFalse(checkout.locked)
    }

    @Test
    fun rejectsMismatchedQuoteAndHandlesOnlyKnownCheckoutErrors() = runBlocking {
        val attempt = CheckoutRequest(inside, basket.quantities)
        var reply = StorefrontReply(200, quote.replace("19800", "1"))
        val client = CheckoutClient { _, _, _ -> reply }
        assertNotNull(runCatching { client.reserve(attempt, credential.accessToken) }.exceptionOrNull())

        reply = StorefrontReply(200, quote.replace(productId, "20000000-0000-4000-8000-000000000002"))
        assertNotNull(runCatching { client.reserve(attempt, credential.accessToken) }.exceptionOrNull())
        reply = StorefrontReply(400, """{"code":"P0001","message":"outside_zone"}""")
        var needsLocationRecheck = false
        val checkout = BasketCheckout(client, this, { owner }, { credential }, { needsLocationRecheck = true })
        checkout.reserve(inside, basket)
        yield()
        assertTrue(needsLocationRecheck)
        assertEquals(CheckoutState.Idle(R.string.hold_outside_zone), checkout.state)
        assertFalse(checkout.locked)

        reply = StorefrontReply(403, """{"code":"42501","message":"stock_unavailable"}""")
        val unknown = runCatching { client.reserve(attempt, credential.accessToken) }.exceptionOrNull()
        assertNotNull(unknown)
        assertFalse(unknown is CheckoutRejected)
    }

    private companion object {
        const val owner = "fixture-owner"
        const val productId = "20000000-0000-4000-8000-000000000001"
        val credential = CheckoutCredential(owner, "fixture-access")
        val inside = VerifiedLocation(9.36, 78.83)
        val basket = Basket(mapOf(productId to 2))
        val reservationId = UUID.fromString("30000000-0000-4000-8000-000000000001")
        val expiry = Instant.parse("2026-12-10T10:10:00Z")
        val quote = """[{"reservation_id":"$reservationId","expires_at":"2026-12-10T10:10:00+00:00",
            "subtotal_paise":19800,"items":[{"product_id":"$productId","name_en":"Ponni rice",
            "name_ta":"பொன்னி அரிசி","quantity":2,"unit_price_paise":9900}]}]"""
    }
}
