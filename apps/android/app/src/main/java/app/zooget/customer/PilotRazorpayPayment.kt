package app.zooget.customer

import java.net.URI
import java.time.Instant
import java.util.UUID
import org.json.JSONObject

internal const val MaximumRazorpayPaise = 9_007_199_254_740_991L

internal data class PilotPaymentTerms(val quoteId: UUID, val payablePaise: Long) {
    init {
        require(payablePaise in 100L..MaximumRazorpayPaise)
    }

    companion object {
        fun accepted(quote: PilotCheckoutQuote?, hold: CheckoutReservation?, now: Instant): PilotPaymentTerms? {
            if (quote == null || hold == null || hold.deliveryAddress == null || quote.acceptedAt == null ||
                !quote.acceptedAt.isBefore(quote.expiresAt) || !quote.expiresAt.isAfter(now) ||
                quote.reservationId != hold.id || quote.merchandisePaise != hold.subtotalPaise ||
                quote.expiresAt != hold.expiresAt || quote.currency != "INR" ||
                quote.payablePaise !in 100L..MaximumRazorpayPaise
            ) return null
            return PilotPaymentTerms(quote.id, quote.payablePaise)
        }
    }
}

internal fun pilotRazorpayPaymentAllowed(
    base: URI,
    approvedOrigin: String,
    publishableKey: String,
    optedIn: Boolean,
): Boolean = optedIn && publishableKey.isNotBlank() && pilotQuoteAllowed(base, approvedOrigin)

internal class PilotRazorpayPaymentClient(
    private val post: suspend (body: JSONObject, accessToken: String) -> StorefrontReply,
) : RazorpayPaymentClient {
    override val mode = RazorpayPaymentMode.Pilot

    private enum class Action(val value: String) { Start("start"), Status("status"), Confirm("confirm") }

    override suspend fun start(attempt: RazorpayOrderAttempt, accessToken: String) =
        request(Action.Start, attempt, accessToken)

    override suspend fun status(attempt: RazorpayOrderAttempt, accessToken: String) =
        request(Action.Status, attempt, accessToken)

    override suspend fun confirm(attempt: RazorpayOrderAttempt, receipt: RazorpayPaymentReceipt, accessToken: String): RazorpayPaymentStatus {
        require(receipt.isValid() && attempt.providerOrderId == receipt.orderId)
        return request(Action.Confirm, attempt, accessToken, receipt)
    }

    private suspend fun request(
        action: Action,
        attempt: RazorpayOrderAttempt,
        accessToken: String,
        receipt: RazorpayPaymentReceipt? = null,
    ): RazorpayPaymentStatus {
        if (accessToken.isBlank()) throw RazorpayPaymentRejected(RazorpayPaymentFailure.Unauthorized)
        val terms = requireNotNull(attempt.pilotTerms)
        val body = JSONObject().put("action", action.value)
            .put("reservationId", attempt.order.reservationId.toString())
            .put("quoteId", terms.quoteId.toString())
        if (receipt != null) {
            body.put("providerOrderId", receipt.orderId).put("providerPaymentId", receipt.paymentId)
                .put("providerSignature", receipt.signature)
        }
        val reply = post(body, accessToken)
        if (reply.status != 200) reject(reply)

        val row = JSONObject(reply.body)
        require(row.opt("mode") == "live" && row.opt("currency") == "INR" &&
            row.paymentUuid("reservationId") == attempt.order.reservationId && row.paymentUuid("quoteId") == terms.quoteId &&
            row.paymentPaise("amountPaise") == terms.payablePaise && row.has("orderId") && row.has("gateway"))
        return when (row.opt("status")) {
            "confirmed" -> {
                require(row.isNull("gateway"))
                RazorpayPaymentStatus.Confirmed(row.paymentUuid("orderId"))
            }
            "refund_required" -> {
                require(row.isNull("gateway") && row.isNull("orderId"))
                RazorpayPaymentStatus.RefundRequired
            }
            "pending" -> {
                require(row.isNull("orderId"))
                if (action != Action.Start) {
                    require(row.isNull("gateway"))
                    return RazorpayPaymentStatus.Pending(null)
                }
                val gateway = row.getJSONObject("gateway")
                val candidate = RazorpayPaymentGateway(
                    gateway.get("keyId") as String, gateway.get("orderId") as String, mode,
                )
                require(candidate.isValid() && (attempt.providerOrderId == null || candidate.orderId == attempt.providerOrderId))
                RazorpayPaymentStatus.Pending(candidate)
            }
            else -> error("Invalid pilot payment result")
        }
    }

    private fun reject(reply: StorefrontReply): Nothing {
        val code = runCatching { JSONObject(reply.body).opt("code") }.getOrNull()
        val failure = when (reply.status) {
            401 -> RazorpayPaymentFailure.Unauthorized
            403 -> RazorpayPaymentFailure.Forbidden.takeIf { code == "forbidden" }
            404 -> RazorpayPaymentFailure.BindingMissing.takeIf { code == "reservation_expired" }
            409 -> when (code) {
                "reservation_expired" -> RazorpayPaymentFailure.Expired
                "checkout_closed", "quote_required" -> RazorpayPaymentFailure.Disabled
                "quote_mismatch", "payment_mismatch" -> RazorpayPaymentFailure.Mismatch
                else -> null
            }
            503 -> RazorpayPaymentFailure.Pending.takeIf { code == "payment_pending" || code == "payment_disabled" }
            else -> null
        }
        throw RazorpayPaymentRejected(failure ?: error("Pilot payment request failed"))
    }
}

internal fun JSONObject.paymentPaise(field: String): Long = when (val number = opt(field)) {
    is Int -> number.toLong()
    is Long -> number
    else -> error("Invalid payment amount")
}
