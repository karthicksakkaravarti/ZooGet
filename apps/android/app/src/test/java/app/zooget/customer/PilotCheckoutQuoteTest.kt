package app.zooget.customer

import java.io.IOException
import java.net.URI
import java.time.Instant
import java.util.UUID
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class PilotCheckoutQuoteTest {
    private val reservation = CheckoutReservation(
        UUID.fromString("40000000-0000-4000-8000-000000000001"),
        Instant.parse("2026-12-15T10:00:00Z"),
        8_000,
        emptyList(),
        DeliveryAddressDetails("12 Main Road", "Near market"),
    )
    private val quoteId = UUID.fromString("40000000-0000-4000-8000-000000000002")
    private val revision = UUID.fromString("40000000-0000-4000-8000-000000000003")
    private val acceptedAt = "2026-12-15T09:56:00Z"

    @Test
    fun quoteOriginMustBeAnExplicitMatchOnANonStagingHostedProject() {
        val origin = "https://0123456789abcdefghij.supabase.co"
        val staging = "https://ylmsejecbgavymaqscjt.supabase.co"
        assertTrue(pilotQuoteAllowed(URI(origin), origin))
        assertFalse(pilotQuoteAllowed(URI(origin), ""))
        assertFalse(pilotQuoteAllowed(URI(origin + "/"), origin))
        assertFalse(pilotQuoteAllowed(URI(origin), "https://0123456789abcdefghik.supabase.co"))
        for (invalid in listOf(staging, "$origin/", "$origin:443", "$origin.evil.test", "http://localhost")) {
            assertFalse(pilotQuoteAllowed(URI(invalid), invalid))
        }
    }

    @Test
    fun quoteReviewUsesOnlyTheHeldReservationAndDoesNotConsentOrEnableSandbox() = runBlocking {
        var requests = 0
        var sandboxRequests = 0
        val client = CheckoutClient(
            deliveryAddressEnabled = true,
            pilotQuoteEnabled = true,
            postSandbox = { _, _ ->
                sandboxRequests++
                error("Sandbox must be disabled during pilot review")
            },
        ) { name, body, token ->
            requests++
            assertEquals("customer_checkout_quote_v1", name)
            assertEquals(setOf("p_reservation_id"), body.keys().asSequence().toSet())
            assertEquals(reservation.id.toString(), body.getString("p_reservation_id"))
            assertEquals("owner-token", token)
            StorefrontReply(200, offer().toString())
        }
        val quote = client.pilotCheckoutQuote(reservation, "owner-token")
        assertEquals(8_000L, quote.merchandisePaise)
        assertEquals(900L, quote.deliveryFeePaise)
        assertEquals(280L, quote.includedTaxPaise)
        assertEquals(195L, quote.additionalTaxPaise)
        assertEquals(9_095L, quote.payablePaise)
        assertEquals("INR", quote.currency)
        assertNull(quote.acceptedAt)
        assertFalse(client.stagingTestCheckoutEnabled)
        assertNotNull(runCatching { client.placeStagingTestOrder(reservation.id, 8_000, "owner-token") }.exceptionOrNull())
        assertEquals(1, requests)
        assertEquals(0, sandboxRequests)
    }

    @Test
    fun quoteRejectsMalformattedMoneyAndAnInconsistentHold() = runBlocking {
        var reply = offer()
        val client = CheckoutClient(deliveryAddressEnabled = true, pilotQuoteEnabled = true) { _, _, _ ->
            StorefrontReply(200, reply.toString())
        }
        val invalid = listOf(
            offer().put("payable_paise", 9_375),
            offer().put("payable_paise", "9095"),
            offer().put("delivery_fee_paise", -5),
            offer().put("included_tax_paise", 8_901),
            offer().put("additional_tax_paise", -1),
            offer().put("merchandise_paise", 7_999).put("payable_paise", 9_094),
            offer().put("reservation_id", quoteId.toString()),
            offer().put("expires_at", "2026-12-15T10:00:01Z"),
            offer().put("currency", "USD"),
            offer().put("accepted_at", reservation.expiresAt.toString()),
            offer().also { it.remove("accepted_at") },
        )
        for (response in invalid) {
            reply = response
            assertNotNull(runCatching { client.pilotCheckoutQuote(reservation, "owner-token") }.exceptionOrNull())
        }
        var disabledRequests = 0
        val disabled = CheckoutClient(deliveryAddressEnabled = true) { _, _, _ ->
            disabledRequests++
            error("A disabled quote must not call the server")
        }
        assertNotNull(runCatching { disabled.pilotCheckoutQuote(reservation, "owner-token") }.exceptionOrNull())
        assertEquals(0, disabledRequests)
    }

    @Test
    fun explicitConsentRetriesTheSameQuoteAndRequiresUnchangedTermsAndAcceptance() = runBlocking {
        val sentQuotes = mutableListOf<String>()
        var acceptance = offer(acceptedAt)
        var loseFirstAcceptance = true
        val client = CheckoutClient(deliveryAddressEnabled = true, pilotQuoteEnabled = true) { name, body, token ->
            assertEquals("owner-token", token)
            if (name == "customer_checkout_quote_v1") {
                StorefrontReply(200, offer().toString())
            } else {
                assertEquals("accept_checkout_quote_v1", name)
                assertEquals(setOf("p_reservation_id", "p_quote_id"), body.keys().asSequence().toSet())
                assertEquals(reservation.id.toString(), body.getString("p_reservation_id"))
                sentQuotes.add(body.getString("p_quote_id"))
                if (loseFirstAcceptance) {
                    loseFirstAcceptance = false
                    throw IOException("Simulated response loss")
                }
                StorefrontReply(200, acceptance.toString())
            }
        }
        val draft = client.pilotCheckoutQuote(reservation, "owner-token")
        assertTrue(sentQuotes.isEmpty())
        assertTrue(runCatching { client.acceptPilotCheckoutQuote(reservation, draft, "owner-token") }.exceptionOrNull() is IOException)
        val accepted = client.acceptPilotCheckoutQuote(reservation, draft, "owner-token")
        assertEquals(listOf(quoteId.toString(), quoteId.toString()), sentQuotes)
        assertEquals(Instant.parse(acceptedAt), accepted.acceptedAt)
        assertEquals(draft, accepted.copy(acceptedAt = null))

        acceptance = offer(acceptedAt).put("delivery_fee_paise", 901).put("payable_paise", 9_096)
        assertNotNull(runCatching { client.acceptPilotCheckoutQuote(reservation, draft, "owner-token") }.exceptionOrNull())
        acceptance = offer(acceptedAt).put("pricing_revision", quoteId.toString())
        assertNotNull(runCatching { client.acceptPilotCheckoutQuote(reservation, draft, "owner-token") }.exceptionOrNull())
        acceptance = offer()
        assertNotNull(runCatching { client.acceptPilotCheckoutQuote(reservation, draft, "owner-token") }.exceptionOrNull())
        val requests = sentQuotes.size
        assertNotNull(runCatching {
            client.acceptPilotCheckoutQuote(reservation.copy(id = revision), draft, "owner-token")
        }.exceptionOrNull())
        assertEquals(requests, sentQuotes.size)
        assertTrue(sentQuotes.all { it == quoteId.toString() })
    }

    @Test
    fun paidCancellationTermsStayBoundToTheReviewedQuote() = runBlocking {
        val policy = UUID.fromString("40000000-0000-4000-8000-000000000004")
        fun withPolicy(offer: JSONObject, value: UUID = policy) =
            offer.put("cancellation_policy_revision", value.toString()).put("full_cancellation_before_picking", true)
        var response = withPolicy(offer())
        val client = CheckoutClient(deliveryAddressEnabled = true, pilotQuoteEnabled = true) { _, _, _ ->
            StorefrontReply(200, response.toString())
        }
        val draft = client.pilotCheckoutQuote(reservation, "owner-token")
        assertEquals(policy, draft.cancellationPolicyRevision)
        response = withPolicy(offer(acceptedAt), revision)
        assertTrue(runCatching { client.acceptPilotCheckoutQuote(reservation, draft, "owner-token") }.isFailure)
        response = withPolicy(offer(acceptedAt))
        assertEquals(policy, client.acceptPilotCheckoutQuote(reservation, draft, "owner-token").cancellationPolicyRevision)
        response = withPolicy(offer()).put("full_cancellation_before_picking", false)
        assertTrue(runCatching { client.pilotCheckoutQuote(reservation, "owner-token") }.isFailure)
        response = offer().put("full_cancellation_before_picking", true)
        assertTrue(runCatching { client.pilotCheckoutQuote(reservation, "owner-token") }.isFailure)
    }

    private fun offer(accepted: String? = null) = JSONObject()
        .put("quote_id", quoteId.toString())
        .put("reservation_id", reservation.id.toString())
        .put("pricing_revision", revision.toString())
        .put("merchandise_paise", 8_000)
        .put("delivery_fee_paise", 900)
        .put("included_tax_paise", 280)
        .put("additional_tax_paise", 195)
        .put("payable_paise", 9_095)
        .put("currency", "INR")
        .put("expires_at", reservation.expiresAt.toString())
        .put("accepted_at", accepted ?: JSONObject.NULL)
}
