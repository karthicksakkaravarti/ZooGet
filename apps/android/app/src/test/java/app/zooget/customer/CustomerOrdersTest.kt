package app.zooget.customer

import java.time.Instant
import java.util.UUID
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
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
    }
}
