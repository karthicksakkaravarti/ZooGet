package app.zooget.customer

import java.time.Instant
import java.time.OffsetDateTime
import java.util.UUID
import org.json.JSONArray
import org.json.JSONObject

internal data class VerifiedLocation(val latitude: Double, val longitude: Double)

internal data class CheckoutRequest(
    val location: VerifiedLocation,
    val quantities: Map<String, Int>,
    val id: UUID = UUID.randomUUID(),
)

internal data class ReservationLine(
    val productId: String,
    val nameEn: String,
    val nameTa: String,
    val quantity: Int,
    val unitPricePaise: Int,
) {
    fun name(language: Language): String = if (language == Language.Tamil) nameTa else nameEn
    val totalPaise: Long get() = unitPricePaise.toLong() * quantity
}

internal data class CheckoutReservation(
    val id: UUID,
    val expiresAt: Instant,
    val subtotalPaise: Long,
    val items: List<ReservationLine>,
)

internal enum class CustomerOrderStatus(val backendValue: String, val messageId: Int) {
    Confirmed("confirmed", R.string.order_confirmed),
    Picking("picking", R.string.order_picking),
    Packed("packed", R.string.order_packed),
    OutForDelivery("out_for_delivery", R.string.order_out_for_delivery),
    Delivered("delivered", R.string.order_delivered),
}

internal data class CustomerOrder(
    val id: UUID,
    val status: CustomerOrderStatus,
    val subtotalPaise: Long,
    val createdAt: Instant,
    val items: List<ReservationLine>,
)

internal enum class CheckoutFailure(val backendCode: String, val messageId: Int) {
    Closed("checkout_closed", R.string.hold_closed),
    OutsideZone("outside_zone", R.string.hold_outside_zone),
    InvalidBasket("invalid_basket", R.string.hold_invalid_basket),
    StockUnavailable("stock_unavailable", R.string.hold_stock_unavailable),
    RequestConflict("request_conflict", R.string.hold_request_conflict),
    Expired("reservation_expired", R.string.hold_expired),
    AlreadyHeld("hold_exists", R.string.hold_exists),
}

internal class CheckoutRejected(val failure: CheckoutFailure) : Exception(failure.backendCode)

internal data class StorefrontReply(val status: Int, val body: String)

internal class CheckoutClient(
    private val post: suspend (name: String, body: JSONObject, accessToken: String) -> StorefrontReply,
) {
    suspend fun reserve(request: CheckoutRequest, accessToken: String): CheckoutReservation {
        val (location, quantities, requestId) = request
        require(location.latitude in -90.0..90.0 && location.longitude in -180.0..180.0)
        if (quantities.size !in 1..50 || quantities.any { (productId, quantity) ->
                !uuidPattern.matches(productId) || quantity !in 1..99
            }
        ) throw CheckoutRejected(CheckoutFailure.InvalidBasket)

        val items = JSONArray()
        for ((productId, quantity) in quantities.toSortedMap()) {
            items.put(JSONObject().put("product_id", productId).put("quantity", quantity))
        }
        val body = JSONObject()
            .put("p_latitude", location.latitude)
            .put("p_longitude", location.longitude)
            .put("p_request_id", requestId.toString())
            .put("p_items", items)
        val rows = JSONArray(call("reserve_checkout_v1", body, accessToken))
        require(rows.length() == 1)
        val row = rows.getJSONObject(0)
        val id = row.requiredUUID("reservation_id")
        val expiry = OffsetDateTime.parse(row.requiredText("expires_at")).toInstant()
        val subtotal = row.requiredInteger("subtotal_paise")
        val itemRows = row.getJSONArray("items")
        require(itemRows.length() == quantities.size)

        val lines = parseSnapshot(itemRows, subtotal)
        require(lines.associate { it.productId to it.quantity } == quantities)
        return CheckoutReservation(id, expiry, subtotal, lines)
    }

    suspend fun release(reservationId: UUID, accessToken: String): Boolean {
        val body = JSONObject().put("p_reservation_id", reservationId.toString())
        return when (call("release_checkout_v1", body, accessToken).trim()) {
            "true" -> true
            "false" -> false
            else -> error("Invalid hold release response")
        }
    }

    suspend fun orders(accessToken: String): List<CustomerOrder> {
        val rows = JSONArray(call("customer_orders_v2", JSONObject(), accessToken))
        require(rows.length() <= 25)
        val orders = List(rows.length()) { index ->
            val row = rows.getJSONObject(index)
            val status = CustomerOrderStatus.entries.firstOrNull { it.backendValue == row.opt("status") }
                ?: error("Invalid order status")
            val subtotal = row.requiredInteger("subtotal_paise")
            row.requiredUUID("reservation_id")
            CustomerOrder(
                id = row.requiredUUID("order_id"),
                status = status,
                subtotalPaise = subtotal,
                createdAt = OffsetDateTime.parse(row.requiredText("created_at")).toInstant(),
                items = parseSnapshot(row.getJSONArray("items"), subtotal),
            )
        }
        require(orders.distinctBy { it.id }.size == orders.size)
        return orders
    }

    suspend fun deliveryPin(orderId: UUID, accessToken: String): String? {
        val body = JSONObject().put("p_order_id", orderId.toString())
        val response = call("get_order_delivery_pin_v1", body, accessToken).trim()
        if (response == "null") return null
        return quotedDeliveryPin.matchEntire(response)?.groupValues?.get(1)
            ?: error("Invalid delivery PIN response")
    }

    private suspend fun call(name: String, body: JSONObject, accessToken: String): String {
        require(accessToken.isNotBlank())
        val reply = post(name, body, accessToken)
        if (reply.status in 200..299) return reply.body

        val response = runCatching { JSONObject(reply.body) }.getOrNull()
        val code = response?.opt("code")
        if (code == "P0001") {
            val message = response.opt("message")
            CheckoutFailure.entries.firstOrNull { it.backendCode == message }?.let { throw CheckoutRejected(it) }
        }
        if (name == "reserve_checkout_v1" && reply.status == 404 && code == "PGRST202") {
            throw CheckoutRejected(CheckoutFailure.Closed)
        }
        error("Checkout request failed")
    }
}

private val uuidPattern = Regex("[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}")
private val quotedDeliveryPin = Regex("\"([0-9]{6})\"")

private fun parseSnapshot(items: JSONArray, subtotal: Long): List<ReservationLine> {
    require(items.length() in 1..50)
    val lines = List(items.length()) { index ->
        val item = items.getJSONObject(index)
        val productId = item.requiredUUID("product_id").toString()
        val quantity = item.requiredInteger("quantity")
        val price = item.requiredInteger("unit_price_paise")
        require(quantity in 1..99 && price in 1..Int.MAX_VALUE.toLong())
        ReservationLine(productId, item.requiredText("name_en"), item.requiredText("name_ta"), quantity.toInt(), price.toInt())
    }
    require(lines.distinctBy { it.productId }.size == lines.size)
    require(subtotal > 0 && subtotal == lines.sumOf(ReservationLine::totalPaise))
    return lines
}

private fun JSONObject.requiredUUID(key: String): UUID {
    val value = requiredText(key)
    require(uuidPattern.matches(value))
    return UUID.fromString(value)
}

private fun JSONObject.requiredText(key: String): String =
    (opt(key) as? String)?.takeIf(String::isNotBlank) ?: error("Invalid checkout string")

private fun JSONObject.requiredInteger(key: String): Long = when (val value = opt(key)) {
    is Int -> value.toLong()
    is Long -> value
    else -> error("Invalid checkout amount")
}
