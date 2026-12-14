package app.zooget.customer

import java.time.Instant
import java.util.UUID
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Test

class CheckoutOrderAttemptTest {
    private val firstProduct = "4a935cd1-746b-44bc-97cd-d92fdfd4ac9f"
    private val secondProduct = "0c8528b4-e1af-424d-9531-00a0276ca8fe"

    @Test
    fun recoveryRecordKeepsTheExactHoldAndNeverStoresAnAddress() {
        val reservation = CheckoutReservation(
            UUID.randomUUID(), Instant.parse("2026-12-14T00:00:00Z"), 5000,
            listOf(ReservationLine(firstProduct, "Rice", "அரிசி", 2, 2500)),
            DeliveryAddressDetails.validated("Synthetic street 5", "Test landmark"),
        )
        val attempt = CheckoutOrderAttempt(reservation)
        val encoded = attempt.encode()

        assertEquals(attempt, CheckoutOrderAttempt.decode(encoded))
        assertFalse(encoded.contains("Synthetic street"))
        assertFalse(encoded.contains("Test landmark"))
        assertEquals(
            Basket(mapOf(firstProduct to 1, secondProduct to 4)),
            attempt.remainingBasket(Basket(mapOf(firstProduct to 3, secondProduct to 4))),
        )
    }

    @Test
    fun rejectsMalformedRecoveryRecordsInsteadOfStartingAnotherOrderForThem() {
        val encoded = CheckoutOrderAttempt(UUID.randomUUID(), 2500, mapOf(firstProduct to 1)).encode()

        assertNull(CheckoutOrderAttempt.decode("broken"))
        assertNull(CheckoutOrderAttempt.decode(JSONObject(encoded).put("reservationId", "1-2-3-4-5").toString()))
        assertNull(CheckoutOrderAttempt.decode(JSONObject(encoded).put("subtotalPaise", 25.5).toString()))
        assertNull(CheckoutOrderAttempt.decode(JSONObject(encoded).put("quantities", JSONObject().put(firstProduct, 0)).toString()))
    }
}
