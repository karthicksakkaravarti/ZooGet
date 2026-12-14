package app.zooget.customer

import java.time.Instant
import java.time.OffsetDateTime
import java.util.UUID
import org.json.JSONArray
import org.json.JSONObject

internal data class VerifiedLocation(val latitude: Double, val longitude: Double)

internal data class DeliveryAddressDetails(val addressLine: String, val landmark: String) {
    companion object {
        // Match reserve_checkout_v2's whitespace, character limits, and control character checks.
        private const val TrimSpaces = " \u00A0\u1680\u2000\u2001\u2002\u2003\u2004\u2005\u2006\u2007\u2008\u2009\u200A\u202F\u205F\u3000"

        fun validated(addressLine: String, landmark: String): DeliveryAddressDetails? {
            val line = normalize(addressLine, 160) ?: return null
            val near = normalize(landmark, 120) ?: return null
            return DeliveryAddressDetails(line, near)
        }

        private fun normalize(value: String, maxCharacters: Int): String? {
            if (value.codePoints().anyMatch { point ->
                    point in 0x00..0x1f || point in 0x7f..0x9f || point in 0x2028..0x2029 || point in 0xd800..0xdfff
                }
            ) return null
            val trimmed = value.trim { it in TrimSpaces }
            return trimmed.takeIf { it.codePointCount(0, it.length) in 1..maxCharacters }
        }
    }
}

internal data class CheckoutRequest(
    val location: VerifiedLocation,
    val quantities: Map<String, Int>,
    val id: UUID = UUID.randomUUID(),
    val deliveryAddress: DeliveryAddressDetails? = null,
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
    val deliveryAddress: DeliveryAddressDetails? = null,
)

internal data class PilotCheckoutQuote(
    val id: UUID,
    val reservationId: UUID,
    val pricingRevision: UUID,
    val merchandisePaise: Long,
    val deliveryFeePaise: Long,
    val includedTaxPaise: Long,
    val additionalTaxPaise: Long,
    val payablePaise: Long,
    val currency: String,
    val expiresAt: Instant,
    val acceptedAt: Instant?,
    val cancellationPolicyRevision: UUID? = null,
)

internal enum class CustomerOrderStatus(val backendValue: String, val messageId: Int) {
    Confirmed("confirmed", R.string.order_confirmed),
    Picking("picking", R.string.order_picking),
    Packed("packed", R.string.order_packed),
    OutForDelivery("out_for_delivery", R.string.order_out_for_delivery),
    Delivered("delivered", R.string.order_delivered),
    Cancelled("cancelled", R.string.order_cancelled),
}

internal data class CustomerOrder(
    val id: UUID,
    val status: CustomerOrderStatus,
    val subtotalPaise: Long,
    val createdAt: Instant,
    val items: List<ReservationLine>,
    val deliveryAddress: DeliveryAddressDetails? = null,
    val fullRefundAmountPaise: Long? = null,
    val pilotRefund: PilotCancellationRefund? = null,
)

internal enum class PilotRefundStatus(val backendValue: String, val messageId: Int) {
    Pending("pending", R.string.pilot_order_refund_pending),
    Processed("processed", R.string.pilot_order_refund_processed),
    Failed("failed", R.string.pilot_order_refund_failed),
    NeedsReview("needs_review", R.string.pilot_order_refund_review),
}

internal data class PilotCancellationRefund(val status: PilotRefundStatus, val amountPaise: Long)

internal enum class CheckoutFailure(val backendCode: String, val messageId: Int) {
    Closed("checkout_closed", R.string.hold_closed),
    OutsideZone("outside_zone", R.string.hold_outside_zone),
    InvalidBasket("invalid_basket", R.string.hold_invalid_basket),
    InvalidDeliveryAddress("invalid_delivery_address", R.string.delivery_address_invalid),
    StockUnavailable("stock_unavailable", R.string.hold_stock_unavailable),
    RequestConflict("request_conflict", R.string.hold_request_conflict),
    Expired("reservation_expired", R.string.hold_expired),
    AlreadyHeld("hold_exists", R.string.hold_exists),
}

internal class CheckoutRejected(val failure: CheckoutFailure) : Exception(failure.backendCode)

internal data class SandboxOrder(
    val orderId: UUID,
    val reservationId: UUID,
    val amountPaise: Long,
)

internal enum class SandboxOrderFailure(val backendCode: String, val status: Int) {
    InvalidRequest("invalid_request", 400),
    Forbidden("forbidden", 403),
    Closed("checkout_closed", 409),
    OutsideZone("outside_zone", 409),
    Expired("reservation_expired", 409),
    PaymentConflict("payment_conflict", 409),
    StockUnavailable("stock_unavailable", 409),
    BelowMinimum("payment_amount_below_minimum", 409),
}

internal class SandboxOrderRejected(val failure: SandboxOrderFailure) : Exception(failure.backendCode)

internal enum class ReceiptKind(val backendValue: String, val messageId: Int) {
    Sandbox("sandbox", R.string.order_receipt_sandbox),
    RazorpayTest("razorpay_test", R.string.order_receipt_razorpay),
    RazorpayLive("razorpay_live", R.string.order_receipt_paid),
}

internal enum class OrderFulfillmentNotice(val backendValue: String, val messageId: Int) {
    StockReview("stock_review", R.string.order_receipt_stock_review),
    RecallHold("recall_hold", R.string.order_receipt_recall_hold),
    RecallNotice("recall_notice", R.string.order_receipt_recall_notice),
    LotDateHold("lot_date_hold", R.string.order_receipt_lot_date_hold);

    val blocksDeliveryPin: Boolean get() = this == RecallHold || this == LotDateHold
}

internal enum class OrderSupportCategory(val backendValue: String, val messageId: Int) {
    MissingOrDamaged("missing_or_damaged", R.string.order_support_missing_or_damaged),
    Delivery("delivery", R.string.order_support_delivery),
    Payment("payment", R.string.order_support_payment),
    Other("other", R.string.order_support_other),
}

internal enum class OrderSupportStatus(val backendValue: String, val messageId: Int) {
    Open("open", R.string.order_support_open),
    Resolved("resolved", R.string.order_support_resolved),
}

internal data class OrderSupportTicket(
    val id: UUID,
    val category: OrderSupportCategory,
    val status: OrderSupportStatus,
    val createdAt: Instant,
    val resolvedAt: Instant?,
)

internal data class OrderReceipt(
    val order: CustomerOrder,
    val kind: ReceiptKind,
    val processedRefundPaise: Long,
    val pendingRefundPaise: Long,
    val failedRefundPaise: Long,
    val tickets: List<OrderSupportTicket>,
    val pilotAmounts: PilotReceiptAmounts? = null,
    val fulfillmentNotice: OrderFulfillmentNotice? = null,
    val reviewRefundPaise: Long = 0,
)

internal data class PilotReceiptAmounts(
    val deliveryFeePaise: Long,
    val includedTaxPaise: Long,
    val additionalTaxPaise: Long,
    val paidTotalPaise: Long,
)

internal data class OrderSupportRequest(
    val orderId: UUID,
    val category: OrderSupportCategory,
    val id: UUID = UUID.randomUUID(),
)

internal enum class OrderSupportFailure(val backendCode: String, val messageId: Int) {
    Forbidden("forbidden", R.string.order_support_failed),
    InvalidRequest("invalid_request", R.string.order_support_failed),
    RequestConflict("request_conflict", R.string.order_support_failed),
    TicketAlreadyOpen("ticket_already_open", R.string.order_support_already_open),
}

internal class OrderSupportRejected(val failure: OrderSupportFailure) : Exception(failure.backendCode)

internal data class StorefrontReply(val status: Int, val body: String)

internal class CheckoutClient(
    private val stagingAftercareEnabled: Boolean = false,
    val deliveryAddressEnabled: Boolean = false,
    private val postSandbox: (suspend (body: JSONObject, accessToken: String) -> StorefrontReply)? = null,
    val pilotQuoteEnabled: Boolean = false,
    val pilotAftercareEnabled: Boolean = false,
    private val postPilotCancellation: (suspend (body: JSONObject, accessToken: String) -> StorefrontReply)? = null,
    private val post: suspend (name: String, body: JSONObject, accessToken: String) -> StorefrontReply,
) {
    val orderAftercareEnabled: Boolean get() = stagingAftercareEnabled || pilotAftercareEnabled
    val pilotCancellationEnabled: Boolean get() = pilotAftercareEnabled && postPilotCancellation != null
    val stagingTestCheckoutEnabled: Boolean get() = !pilotQuoteEnabled && deliveryAddressEnabled && postSandbox != null
    private val openSupportRpc = if (pilotAftercareEnabled) "customer_open_pilot_order_support_v1" else "customer_open_order_support_v1"

    suspend fun reserve(request: CheckoutRequest, accessToken: String): CheckoutReservation {
        val (location, quantities, requestId, requestedAddress) = request
        require(location.latitude in -90.0..90.0 && location.longitude in -180.0..180.0)
        if (quantities.size !in 1..50 || quantities.any { (productId, quantity) ->
                !uuidPattern.matches(productId) || quantity !in 1..99
            }
        ) throw CheckoutRejected(CheckoutFailure.InvalidBasket)
        val address = requestedAddress?.let { DeliveryAddressDetails.validated(it.addressLine, it.landmark) }
        if (deliveryAddressEnabled != (requestedAddress != null) || (requestedAddress != null && address == null)) {
            throw CheckoutRejected(CheckoutFailure.InvalidDeliveryAddress)
        }

        val items = JSONArray()
        for ((productId, quantity) in quantities.toSortedMap()) {
            items.put(JSONObject().put("product_id", productId).put("quantity", quantity))
        }
        val body = JSONObject()
            .put("p_latitude", location.latitude)
            .put("p_longitude", location.longitude)
            .put("p_request_id", requestId.toString())
            .put("p_items", items)
        if (address != null) {
            body.put("p_address_line", address.addressLine).put("p_landmark", address.landmark)
        }
        val name = if (address == null) "reserve_checkout_v1" else "reserve_checkout_v2"
        val rows = JSONArray(call(name, body, accessToken))
        require(rows.length() == 1)
        val row = rows.getJSONObject(0)
        val id = row.requiredUUID("reservation_id")
        val expiry = OffsetDateTime.parse(row.requiredText("expires_at")).toInstant()
        val subtotal = row.requiredInteger("subtotal_paise")
        val itemRows = row.getJSONArray("items")
        require(itemRows.length() == quantities.size)

        val lines = parseSnapshot(itemRows, subtotal)
        require(lines.associate { it.productId to it.quantity } == quantities)
        val confirmedAddress = row.deliveryAddress()
        require(confirmedAddress == address)
        return CheckoutReservation(id, expiry, subtotal, lines, confirmedAddress)
    }

    suspend fun release(reservationId: UUID, accessToken: String): Boolean {
        val body = JSONObject().put("p_reservation_id", reservationId.toString())
        return when (call("release_checkout_v1", body, accessToken).trim()) {
            "true" -> true
            "false" -> false
            else -> error("Invalid hold release response")
        }
    }

    suspend fun pilotCheckoutQuote(reservation: CheckoutReservation, accessToken: String): PilotCheckoutQuote {
        check(pilotQuoteEnabled && deliveryAddressEnabled)
        require(reservation.deliveryAddress != null)
        val body = JSONObject().put("p_reservation_id", reservation.id.toString())
        return parsePilotQuote(JSONObject(call("customer_checkout_quote_v1", body, accessToken)), reservation)
    }

    suspend fun acceptPilotCheckoutQuote(
        reservation: CheckoutReservation,
        quote: PilotCheckoutQuote,
        accessToken: String,
    ): PilotCheckoutQuote {
        check(pilotQuoteEnabled && deliveryAddressEnabled)
        require(reservation.deliveryAddress != null && quote.reservationId == reservation.id &&
            quote.merchandisePaise == reservation.subtotalPaise && quote.expiresAt == reservation.expiresAt &&
            quote.acceptedAt == null)
        val body = JSONObject().put("p_reservation_id", reservation.id.toString()).put("p_quote_id", quote.id.toString())
        val accepted = parsePilotQuote(JSONObject(call("accept_checkout_quote_v1", body, accessToken)), reservation)
        require(accepted.acceptedAt != null && accepted.copy(acceptedAt = null) == quote)
        return accepted
    }

    suspend fun placeStagingTestOrder(reservationId: UUID, subtotalPaise: Long, accessToken: String): SandboxOrder {
        check(stagingTestCheckoutEnabled)
        require(accessToken.isNotBlank() && subtotalPaise > 0)
        val body = JSONObject().put("reservationId", reservationId.toString())
        val reply = checkNotNull(postSandbox).invoke(body, accessToken)
        if (reply.status != 200) {
            val code = runCatching { JSONObject(reply.body).opt("code") }.getOrNull()
            SandboxOrderFailure.entries.firstOrNull { it.status == reply.status && it.backendCode == code }?.let {
                throw SandboxOrderRejected(it)
            }
            error("Test checkout request failed")
        }
        val row = JSONObject(reply.body)
        val actualReservation = row.requiredUUID("reservationId")
        val amount = row.requiredInteger("amountPaise")
        require(actualReservation == reservationId && amount == subtotalPaise && amount >= 100 &&
            row.opt("currency") == "INR" && row.opt("test") == true)
        return SandboxOrder(row.requiredUUID("orderId"), actualReservation, amount)
    }

    suspend fun orders(accessToken: String): List<CustomerOrder> {
        val name = when {
            pilotCancellationEnabled -> "customer_pilot_orders_v1"
            orderAftercareEnabled -> "customer_orders_v4"
            deliveryAddressEnabled -> "customer_orders_v3"
            else -> "customer_orders_v2"
        }
        val rows = JSONArray(call(name, JSONObject(), accessToken))
        require(rows.length() <= 25)
        val orders = List(rows.length()) { index ->
            val row = rows.getJSONObject(index)
            row.requiredUUID("reservation_id")
            val order = parseOrder(row)
            require(orderAftercareEnabled || order.status != CustomerOrderStatus.Cancelled)
            if (pilotCancellationEnabled) order.withPilotCancellation(row) else order
        }
        require(orders.distinctBy { it.id }.size == orders.size)
        return orders
    }

    suspend fun updatePilotCancellation(order: CustomerOrder, submit: Boolean, accessToken: String): PilotCancellationRefund {
        check(pilotCancellationEnabled)
        require(accessToken.isNotBlank())
        val amount = when (order.status) {
            CustomerOrderStatus.Confirmed -> order.fullRefundAmountPaise?.takeIf { submit }
            CustomerOrderStatus.Cancelled -> order.pilotRefund?.takeIf {
                it.status == PilotRefundStatus.Pending || (!submit && it.status == PilotRefundStatus.NeedsReview)
            }?.amountPaise
            else -> null
        }
        require(amount != null && amount in maxOf(100L, order.subtotalPaise)..MaxQuotePaise)
        val body = JSONObject().put("action", if (submit) "cancel" else "status").put("orderId", order.id.toString())
        val reply = checkNotNull(postPilotCancellation)(body, accessToken)
        check(reply.status == 200) { "Pilot order cancellation could not be confirmed" }
        val result = JSONObject(reply.body)
        require(result.requiredUUID("orderId") == order.id && result.opt("status") == "cancelled" &&
            result.requiredInteger("refundAmountPaise") == amount &&
            OffsetDateTime.parse(result.requiredText("cancelledAt")).toInstant() >= order.createdAt)
        val status = PilotRefundStatus.entries.single { it.backendValue == result.opt("refundStatus") }
        return PilotCancellationRefund(status, amount)
    }

    suspend fun deliveryPin(orderId: UUID, accessToken: String): String? {
        val body = JSONObject().put("p_order_id", orderId.toString())
        val response = call("get_order_delivery_pin_v1", body, accessToken).trim()
        if (response == "null") return null
        return quotedDeliveryPin.matchEntire(response)?.groupValues?.get(1)
            ?: error("Invalid delivery PIN response")
    }

    suspend fun orderReceipt(orderId: UUID, accessToken: String): OrderReceipt? {
        check(orderAftercareEnabled)
        val body = JSONObject().put("p_order_id", orderId.toString())
        val name = if (pilotAftercareEnabled) "customer_pilot_order_receipt_v1" else "customer_order_receipt_v1"
        val response = call(name, body, accessToken).trim()
        if (response == "null") return null
        val row = JSONObject(response)
        val order = parseOrder(row)
        require(order.id == orderId)
        val kind = ReceiptKind.entries.single { it.backendValue == row.opt("kind") }
        require(pilotAftercareEnabled == (kind == ReceiptKind.RazorpayLive))
        val pilotAmounts = if (pilotAftercareEnabled) parsePilotReceiptAmounts(row, order.subtotalPaise) else null
        val tickets = row.getJSONArray("tickets").let { items ->
            List(items.length()) { index -> parseSupportTicket(items.getJSONObject(index), orderId) }
        }
        require(tickets.distinctBy { it.id }.size == tickets.size)
        val processed = row.requiredInteger("processed_refund_paise")
        val pending = row.requiredInteger("pending_refund_paise")
        val failed = row.requiredInteger("failed_refund_paise")
        val review = if (pilotAmounts != null && !row.isNull("review_refund_paise")) {
            row.requiredInteger("review_refund_paise")
        } else 0L
        val refundableTotal = pilotAmounts?.paidTotalPaise ?: order.subtotalPaise
        require(processed in 0..refundableTotal && pending in 0..(refundableTotal - processed) &&
            review in 0..(refundableTotal - processed - pending) && failed >= 0)
        require(kind != ReceiptKind.Sandbox || (processed == 0L && pending == 0L && failed == 0L))
        require(kind != ReceiptKind.RazorpayLive || failed <= refundableTotal)
        val notice = OrderFulfillmentNotice.entries.firstOrNull { it.backendValue == row.opt("fulfillment_notice") }
            ?.takeIf { kind == ReceiptKind.RazorpayLive || it == OrderFulfillmentNotice.LotDateHold }
        return OrderReceipt(
            order, kind, processed, pending, failed, tickets, pilotAmounts,
            fulfillmentNotice = notice, reviewRefundPaise = review,
        )
    }

    suspend fun openOrderSupport(request: OrderSupportRequest, accessToken: String): OrderSupportTicket {
        check(orderAftercareEnabled)
        val body = JSONObject()
            .put("p_order_id", request.orderId.toString())
            .put("p_category", request.category.backendValue)
            .put("p_request_id", request.id.toString())
        val rows = JSONArray(call(openSupportRpc, body, accessToken))
        require(rows.length() == 1)
        return parseSupportTicket(rows.getJSONObject(0), request.orderId).also {
            require(it.category == request.category)
        }
    }

    private suspend fun call(name: String, body: JSONObject, accessToken: String): String {
        require(accessToken.isNotBlank())
        val reply = post(name, body, accessToken)
        if (reply.status in 200..299) return reply.body

        val response = runCatching { JSONObject(reply.body) }.getOrNull()
        val code = response?.opt("code")
        if (name == openSupportRpc && code == "42501") throw OrderSupportRejected(OrderSupportFailure.Forbidden)
        if (code == "P0001") {
            val message = response.opt("message")
            if (name == openSupportRpc) {
                OrderSupportFailure.entries.firstOrNull { it.backendCode == message }?.let {
                    throw OrderSupportRejected(it)
                }
            }
            CheckoutFailure.entries.firstOrNull { it.backendCode == message }?.let { throw CheckoutRejected(it) }
        }
        if ((name == "reserve_checkout_v1" || name == "reserve_checkout_v2") && reply.status == 404 && code == "PGRST202") {
            throw CheckoutRejected(CheckoutFailure.Closed)
        }
        error("Checkout request failed")
    }
}

private val uuidPattern = Regex("[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}")
private val quotedDeliveryPin = Regex("\"([0-9]{6})\"")
private const val MaxQuotePaise = 9_007_199_254_740_991L

private fun parsePilotReceiptAmounts(row: JSONObject, subtotal: Long): PilotReceiptAmounts {
    val deliveryFee = row.requiredInteger("delivery_fee_paise")
    val includedTax = row.requiredInteger("included_tax_paise")
    val additionalTax = row.requiredInteger("additional_tax_paise")
    val paidTotal = row.requiredInteger("paid_total_paise")
    require(row.opt("currency") == "INR" && subtotal in 1..MaxQuotePaise &&
        deliveryFee in 0..MaxQuotePaise && additionalTax in 0..MaxQuotePaise &&
        includedTax in 0..(subtotal + deliveryFee) && paidTotal in 100..MaxQuotePaise &&
        paidTotal == subtotal + deliveryFee + additionalTax)
    return PilotReceiptAmounts(deliveryFee, includedTax, additionalTax, paidTotal)
}

private fun parsePilotQuote(row: JSONObject, reservation: CheckoutReservation): PilotCheckoutQuote {
    val reservationId = row.requiredUUID("reservation_id")
    val merchandise = row.requiredInteger("merchandise_paise")
    val deliveryFee = row.requiredInteger("delivery_fee_paise")
    val includedTax = row.requiredInteger("included_tax_paise")
    val additionalTax = row.requiredInteger("additional_tax_paise")
    val payable = row.requiredInteger("payable_paise")
    val currency = row.requiredText("currency")
    val expiresAt = OffsetDateTime.parse(row.requiredText("expires_at")).toInstant()
    require(row.has("accepted_at"))
    val acceptedAt = if (row.isNull("accepted_at")) null else
        OffsetDateTime.parse(row.requiredText("accepted_at")).toInstant()
    val cancellationPolicyRevision = if (row.isNull("cancellation_policy_revision")) null
        else row.requiredUUID("cancellation_policy_revision")
    val fullCancellation = if (row.isNull("full_cancellation_before_picking")) false
        else row.get("full_cancellation_before_picking") as? Boolean ?: error("Invalid cancellation policy")

    require(reservationId == reservation.id && expiresAt == reservation.expiresAt && currency == "INR")
    require(merchandise == reservation.subtotalPaise && merchandise in 1..MaxQuotePaise &&
        deliveryFee in 0..MaxQuotePaise && additionalTax in 0..MaxQuotePaise)
    require(includedTax in 0..(merchandise + deliveryFee) && payable in 100..MaxQuotePaise &&
        payable == merchandise + deliveryFee + additionalTax)
    require(acceptedAt == null || acceptedAt.isBefore(expiresAt))
    require(fullCancellation == (cancellationPolicyRevision != null))

    return PilotCheckoutQuote(
        id = row.requiredUUID("quote_id"),
        reservationId = reservationId,
        pricingRevision = row.requiredUUID("pricing_revision"),
        merchandisePaise = merchandise,
        deliveryFeePaise = deliveryFee,
        includedTaxPaise = includedTax,
        additionalTaxPaise = additionalTax,
        payablePaise = payable,
        currency = currency,
        expiresAt = expiresAt,
        acceptedAt = acceptedAt,
        cancellationPolicyRevision = cancellationPolicyRevision,
    )
}

private fun CustomerOrder.withPilotCancellation(row: JSONObject): CustomerOrder {
    require(row.has("full_refund_amount_paise") && row.has("refund_status") && row.has("refund_amount_paise"))
    val canCancel = row.opt("can_cancel") as? Boolean ?: error("Missing cancellation eligibility")
    val fullRefund = if (row.isNull("full_refund_amount_paise")) null else row.requiredInteger("full_refund_amount_paise")
    val refundStatus = if (row.isNull("refund_status")) null
        else PilotRefundStatus.entries.single { it.backendValue == row.opt("refund_status") }
    val refundAmount = if (row.isNull("refund_amount_paise")) null else row.requiredInteger("refund_amount_paise")
    val allowedFullAmount = maxOf(100L, subtotalPaise)..MaxQuotePaise
    require(if (canCancel) status == CustomerOrderStatus.Confirmed && fullRefund != null && fullRefund in allowedFullAmount
        else fullRefund == null)
    val refund = if (refundStatus == null && refundAmount == null) null else {
        require(status == CustomerOrderStatus.Cancelled && refundStatus != null &&
            refundAmount != null && refundAmount in allowedFullAmount)
        PilotCancellationRefund(refundStatus, refundAmount)
    }
    return copy(fullRefundAmountPaise = fullRefund, pilotRefund = refund)
}

private fun parseOrder(row: JSONObject): CustomerOrder {
    val status = CustomerOrderStatus.entries.single { it.backendValue == row.opt("status") }
    val subtotal = row.requiredInteger("subtotal_paise")
    return CustomerOrder(
        id = row.requiredUUID("order_id"),
        status = status,
        subtotalPaise = subtotal,
        createdAt = OffsetDateTime.parse(row.requiredText("created_at")).toInstant(),
        items = parseSnapshot(row.getJSONArray("items"), subtotal),
        deliveryAddress = row.deliveryAddress(),
    )
}

private fun JSONObject.deliveryAddress(): DeliveryAddressDetails? {
    if (isNull("delivery_address")) return null
    val row = getJSONObject("delivery_address")
    val line = row.requiredText("address_line")
    val landmark = row.requiredText("landmark")
    val address = requireNotNull(DeliveryAddressDetails.validated(line, landmark))
    require(address.addressLine == line && address.landmark == landmark)
    return address
}

private fun parseSupportTicket(row: JSONObject, orderId: UUID): OrderSupportTicket {
    require(row.requiredUUID("order_id") == orderId && row.has("resolved_at"))
    val status = OrderSupportStatus.entries.single { it.backendValue == row.opt("status") }
    val category = OrderSupportCategory.entries.single { it.backendValue == row.opt("category") }
    val createdAt = OffsetDateTime.parse(row.requiredText("created_at")).toInstant()
    val resolvedAt = if (row.isNull("resolved_at")) null else OffsetDateTime.parse(row.requiredText("resolved_at")).toInstant()
    require(if (status == OrderSupportStatus.Open) resolvedAt == null else resolvedAt != null && !resolvedAt.isBefore(createdAt))
    return OrderSupportTicket(row.requiredUUID("ticket_id"), category, status, createdAt, resolvedAt)
}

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
