package app.zooget.customer

import java.net.URI
import java.util.UUID
import org.json.JSONObject

internal enum class RazorpayPaymentMode { Test, Pilot }

internal data class RazorpayPaymentGateway(
    val keyId: String,
    val orderId: String,
    val mode: RazorpayPaymentMode = RazorpayPaymentMode.Test,
) {
    fun isValid(): Boolean = keyPattern().matches(keyId) && validRazorpayOrder(orderId)

    private fun keyPattern(): Regex = when (mode) {
        RazorpayPaymentMode.Test -> razorpayTestKeyPattern
        RazorpayPaymentMode.Pilot -> razorpayLiveKeyPattern
    }
}

internal data class RazorpayPaymentReceipt(val orderId: String, val paymentId: String, val signature: String) {
    fun isValid(): Boolean = razorpayOrderPattern.matches(orderId) && razorpayPaymentPattern.matches(paymentId) &&
        razorpaySignaturePattern.matches(signature)
}

internal sealed interface RazorpayPaymentStatus {
    data class Pending(val gateway: RazorpayPaymentGateway?) : RazorpayPaymentStatus
    data class Confirmed(val orderId: UUID) : RazorpayPaymentStatus
    data object RefundRequired : RazorpayPaymentStatus
}

internal enum class RazorpayPaymentFailure { Expired, Disabled, Forbidden, Unauthorized, Pending, Mismatch, BindingMissing }

internal class RazorpayPaymentRejected(val failure: RazorpayPaymentFailure) : Exception()

private val razorpayTestKeyPattern = Regex("rzp_test_[A-Za-z0-9]+")
private val razorpayLiveKeyPattern = Regex("rzp_live_[A-Za-z0-9]+")
private val razorpayOrderPattern = Regex("order_[A-Za-z0-9]{1,64}")
private val razorpayPaymentPattern = Regex("pay_[A-Za-z0-9]{1,64}")
private val razorpaySignaturePattern = Regex("[0-9a-fA-F]{64}")
private val supabasePublishableKeyPattern = Regex("sb_publishable_[A-Za-z0-9_-]+")

internal fun validRazorpayOrder(id: String): Boolean = razorpayOrderPattern.matches(id)

internal fun razorpayTestPaymentAllowed(
    base: URI,
    publishableKey: String,
    addressEnabled: Boolean,
    optedIn: Boolean,
): Boolean = optedIn && addressEnabled && isZooGetStagingOrigin(base) &&
    supabasePublishableKeyPattern.matches(publishableKey)

internal class RazorpayTestPaymentClient(
    private val post: suspend (body: JSONObject, accessToken: String) -> StorefrontReply,
) : RazorpayPaymentClient {
    override val mode = RazorpayPaymentMode.Test

    private enum class Action(val value: String) { Start("start"), Status("status"), Confirm("confirm") }

    override suspend fun start(attempt: RazorpayOrderAttempt, accessToken: String) =
        start(attempt.order.reservationId, attempt.order.subtotalPaise, accessToken)

    override suspend fun status(attempt: RazorpayOrderAttempt, accessToken: String) =
        status(attempt.order.reservationId, attempt.order.subtotalPaise, accessToken)

    override suspend fun confirm(attempt: RazorpayOrderAttempt, receipt: RazorpayPaymentReceipt, accessToken: String) =
        confirm(attempt.order.reservationId, attempt.order.subtotalPaise, receipt, accessToken)

    suspend fun start(reservationId: UUID, subtotalPaise: Long, accessToken: String): RazorpayPaymentStatus =
        request(Action.Start, reservationId, subtotalPaise, accessToken)

    suspend fun status(reservationId: UUID, subtotalPaise: Long, accessToken: String): RazorpayPaymentStatus =
        request(Action.Status, reservationId, subtotalPaise, accessToken)

    suspend fun confirm(
        reservationId: UUID,
        subtotalPaise: Long,
        receipt: RazorpayPaymentReceipt,
        accessToken: String,
    ): RazorpayPaymentStatus {
        require(receipt.isValid())
        return request(Action.Confirm, reservationId, subtotalPaise, accessToken, receipt)
    }

    private suspend fun request(
        action: Action,
        reservationId: UUID,
        subtotalPaise: Long,
        accessToken: String,
        receipt: RazorpayPaymentReceipt? = null,
    ): RazorpayPaymentStatus {
        if (accessToken.isBlank()) throw RazorpayPaymentRejected(RazorpayPaymentFailure.Unauthorized)
        require(subtotalPaise in 100L..9_007_199_254_740_991L)

        val body = JSONObject().put("action", action.value).put("reservationId", reservationId.toString())
        if (receipt != null) {
            body.put("providerOrderId", receipt.orderId)
                .put("providerPaymentId", receipt.paymentId)
                .put("providerSignature", receipt.signature)
        }
        val reply = post(body, accessToken)
        if (reply.status != 200) reject(reply)

        val row = JSONObject(reply.body)
        val amount = when (val raw = row.opt("amountPaise")) {
            is Int -> raw.toLong()
            is Long -> raw
            else -> error("Invalid test payment subtotal")
        }
        require(row.paymentUuid("reservationId") == reservationId && amount == subtotalPaise && row.opt("currency") == "INR")
        require(row.has("orderId") && row.has("gateway"))
        return when (row.opt("status")) {
            "confirmed" -> {
                require(row.isNull("gateway"))
                RazorpayPaymentStatus.Confirmed(row.paymentUuid("orderId"))
            }
            "refund_required" -> {
                require(row.isNull("orderId") && row.isNull("gateway"))
                RazorpayPaymentStatus.RefundRequired
            }
            "pending" -> {
                require(row.isNull("orderId"))
                if (action == Action.Start) {
                    val gateway = row.getJSONObject("gateway")
                    val keyId = gateway.opt("keyId") as? String ?: error("Invalid Razorpay test key")
                    val orderId = gateway.opt("orderId") as? String ?: error("Invalid Razorpay order")
                    val paymentGateway = RazorpayPaymentGateway(keyId, orderId)
                    require(paymentGateway.isValid())
                    RazorpayPaymentStatus.Pending(paymentGateway)
                } else {
                    require(row.isNull("gateway"))
                    RazorpayPaymentStatus.Pending(null)
                }
            }
            else -> error("Invalid Razorpay test payment status")
        }
    }

    private fun reject(reply: StorefrontReply): Nothing {
        val code = runCatching { JSONObject(reply.body).opt("code") }.getOrNull()
        val failure = when (reply.status) {
            401 -> RazorpayPaymentFailure.Unauthorized
            403 -> RazorpayPaymentFailure.Forbidden.takeIf { code == "forbidden" }
            404 -> RazorpayPaymentFailure.Expired.takeIf { code == "reservation_expired" }
            409 -> when (code) {
                "reservation_expired" -> RazorpayPaymentFailure.Expired
                "payment_disabled" -> RazorpayPaymentFailure.Disabled
                "payment_mismatch" -> RazorpayPaymentFailure.Mismatch
                else -> null
            }
            503 -> when (code) {
                "payment_disabled" -> RazorpayPaymentFailure.Disabled
                "payment_pending" -> RazorpayPaymentFailure.Pending
                else -> null
            }
            else -> null
        }
        throw RazorpayPaymentRejected(failure ?: error("Razorpay test payment request failed"))
    }
}

internal fun JSONObject.paymentUuid(field: String): UUID {
    val raw = opt(field) as? String ?: error("Invalid test payment identifier")
    return UUID.fromString(raw).also { require(raw.equals(it.toString(), ignoreCase = true)) }
}
