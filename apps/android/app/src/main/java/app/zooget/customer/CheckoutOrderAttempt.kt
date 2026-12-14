package app.zooget.customer

import java.util.UUID
import org.json.JSONObject

internal data class CheckoutOrderAttempt(
    val reservationId: UUID,
    val subtotalPaise: Long,
    val quantities: Map<String, Int>,
) {
    constructor(reservation: CheckoutReservation) : this(
        reservation.id,
        reservation.subtotalPaise,
        reservation.items.associate { it.productId to it.quantity },
    )

    fun remainingBasket(basket: Basket): Basket = quantities.entries.fold(basket) { remaining, (id, quantity) ->
        remaining.change(id, -quantity)
    }

    fun encode(): String = JSONObject()
        .put("reservationId", reservationId.toString())
        .put("subtotalPaise", subtotalPaise)
        .put("quantities", JSONObject(quantities))
        .toString()

    companion object {
        fun decode(raw: String): CheckoutOrderAttempt? = runCatching {
            val record = JSONObject(raw)
            val id = UUID.fromString(record.getString("reservationId"))
            require(id.toString() == record.getString("reservationId"))
            val amount = when (val number = record.get("subtotalPaise")) {
                is Int -> number.toLong()
                is Long -> number
                else -> error("Invalid recorded subtotal")
            }
            require(amount > 0)
            val lines = record.getJSONObject("quantities")
            require(lines.length() in 1..50)
            val quantities = lines.keys().asSequence().associateWith { productId ->
                require(UUID.fromString(productId).toString() == productId)
                (lines.get(productId) as Int).also { require(it in 1..99) }
            }
            CheckoutOrderAttempt(id, amount, quantities)
        }.getOrNull()
    }
}
