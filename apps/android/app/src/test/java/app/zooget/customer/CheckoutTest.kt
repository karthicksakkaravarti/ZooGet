package app.zooget.customer

import java.io.IOException
import java.time.Instant
import java.util.UUID
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.yield
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

class CheckoutTest {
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
