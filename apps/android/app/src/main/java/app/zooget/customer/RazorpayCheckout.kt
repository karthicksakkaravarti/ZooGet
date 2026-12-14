package app.zooget.customer

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import java.time.Instant
import java.util.UUID
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch
import org.json.JSONObject

internal data class RazorpayPaymentPresentation(
    val id: UUID,
    val gateway: RazorpayPaymentGateway,
    val amountPaise: Long,
    val expiresAt: Instant,
)

internal data class RazorpayOrderAttempt(
    val order: CheckoutOrderAttempt,
    val expiresAt: Instant,
    val providerOrderId: String? = null,
) {
    constructor(held: CheckoutReservation) : this(CheckoutOrderAttempt(held), held.expiresAt)

    fun encode(): String = JSONObject()
        .put("order", JSONObject(order.encode()))
        .put("expiresAt", expiresAt.toString())
        .put("providerOrderId", providerOrderId ?: JSONObject.NULL)
        .toString()

    companion object {
        fun decode(raw: String): RazorpayOrderAttempt? = runCatching {
            val record = JSONObject(raw)
            val order = requireNotNull(CheckoutOrderAttempt.decode(record.getJSONObject("order").toString()))
            require(order.subtotalPaise >= 100)
            val providerOrderId = record.get("providerOrderId").let { value ->
                if (value == JSONObject.NULL) null
                else (value as String).also { require(Regex("order_[A-Za-z0-9]{1,64}").matches(it)) }
            }
            RazorpayOrderAttempt(order, Instant.parse(record.getString("expiresAt")), providerOrderId)
        }.getOrNull()
    }
}

internal sealed interface RazorpayCheckoutState {
    data object Idle : RazorpayCheckoutState
    data object Working : RazorpayCheckoutState
    data class Presenting(val payment: RazorpayPaymentPresentation, val claimed: Boolean = false) : RazorpayCheckoutState
    data class Pending(val message: Int? = null) : RazorpayCheckoutState
    data class Failed(val message: Int) : RazorpayCheckoutState
    data class Confirmed(val orderId: UUID) : RazorpayCheckoutState
    data object ExpiredUnpaid : RazorpayCheckoutState
    data object RefundRequired : RazorpayCheckoutState
}

internal fun razorpayAttemptKey(basketKey: String): String = "$basketKey.razorpay-test-payment"

internal class RazorpayCheckout(
    private val client: RazorpayTestPaymentClient,
    private val coroutineScope: CoroutineScope,
    private val ownerId: () -> String?,
    private val activeCredential: suspend () -> CheckoutCredential?,
    private val saveAttempt: suspend (String, RazorpayOrderAttempt?) -> Boolean,
    private val settleBasket: suspend (String, CheckoutOrderAttempt) -> Boolean,
    private val closeHold: (UUID) -> Unit,
    private val now: () -> Instant = Instant::now,
) {
    private data class Record(
        val owner: String,
        val generation: UUID = UUID.randomUUID(),
        val attempt: RazorpayOrderAttempt?,
        val state: RazorpayCheckoutState,
    )

    private var record by mutableStateOf<Record?>(null)
    private var running by mutableStateOf(false)
    private val current: Record? get() = record?.takeIf { it.owner == ownerId() }
    val state: RazorpayCheckoutState get() = current?.state ?: RazorpayCheckoutState.Idle
    val pendingOrder: CheckoutOrderAttempt? get() = current?.attempt?.order
    val pending: Boolean get() = pendingOrder != null
    val locked: Boolean get() = running || pending
    val presentation: RazorpayPaymentPresentation?
        get() = (state as? RazorpayCheckoutState.Presenting)?.takeUnless { running || it.claimed }?.payment

    fun restore(owner: String?, attempt: RazorpayOrderAttempt?) {
        record = owner?.let {
            Record(it, attempt = attempt, state = if (attempt == null) RazorpayCheckoutState.Idle else RazorpayCheckoutState.Pending())
        }
    }

    fun resetResult() {
        val selected = current ?: return
        if (!locked) update(selected, RazorpayCheckoutState.Idle)
    }

    fun canStart(held: CheckoutReservation?): Boolean {
        val selected = current ?: return false
        if (running || selected.state is RazorpayCheckoutState.Presenting || selected.state == RazorpayCheckoutState.ExpiredUnpaid) return false
        val saved = selected.attempt
        if (saved != null && held != null && held.id != saved.order.reservationId) return false
        if (saved == null && held != null && held.subtotalPaise < 100) return false
        return (saved?.expiresAt ?: held?.expiresAt)?.isAfter(now()) == true
    }

    fun start(held: CheckoutReservation?) {
        if (!canStart(held)) return
        val selected = current ?: return
        val attempt = selected.attempt ?: held?.let(::RazorpayOrderAttempt) ?: return
        work(selected) { token ->
            if (selected.attempt == null && !persist(selected, attempt)) return@work
            val status = client.start(attempt.order.reservationId, attempt.order.subtotalPaise, token)
            if (!sameScope(selected)) return@work
            val gateway = (status as? RazorpayPaymentStatus.Pending)?.gateway
            if (gateway != null && attempt.expiresAt.isAfter(now())) {
                if (attempt.providerOrderId != null && gateway.orderId != attempt.providerOrderId) {
                    showFailure(selected, R.string.razorpay_test_recover)
                    return@work
                }
                if (persist(selected, attempt.copy(providerOrderId = gateway.orderId))) {
                    update(selected, RazorpayCheckoutState.Presenting(
                        RazorpayPaymentPresentation(UUID.randomUUID(), gateway, attempt.order.subtotalPaise, attempt.expiresAt),
                    ))
                }
            } else {
                finish(selected, attempt, status, checked = false)
            }
        }
    }

    fun canCheck(): Boolean = pending && !running && state !is RazorpayCheckoutState.Presenting

    fun checkStatus() {
        if (!canCheck()) return
        val selected = current ?: return
        val attempt = selected.attempt ?: return
        work(selected) { token ->
            val status = client.status(attempt.order.reservationId, attempt.order.subtotalPaise, token)
            if (sameScope(selected)) finish(selected, attempt, status, checked = true)
        }
    }

    fun claimPresentation(id: UUID): Boolean {
        val selected = current ?: return false
        val ready = selected.state as? RazorpayCheckoutState.Presenting ?: return false
        if (running || ready.payment.id != id || ready.claimed) return false
        if (!ready.payment.expiresAt.isAfter(now())) {
            update(selected, RazorpayCheckoutState.Pending(R.string.razorpay_test_recover))
            return false
        }
        update(selected, ready.copy(claimed = true))
        return true
    }

    fun completePresentation(receipt: RazorpayPaymentReceipt?) {
        val selected = current ?: return
        val presenting = selected.state as? RazorpayCheckoutState.Presenting ?: return
        val attempt = selected.attempt ?: return
        if (!presenting.claimed) return
        if (receipt == null || receipt.orderId != presenting.payment.gateway.orderId) {
            update(selected, RazorpayCheckoutState.Pending(R.string.razorpay_test_recover))
            return
        }
        work(selected) { token ->
            val status = client.confirm(attempt.order.reservationId, attempt.order.subtotalPaise, receipt, token)
            if (sameScope(selected)) finish(selected, attempt, status, checked = false)
        }
    }

    fun abandonExpired() {
        val selected = current ?: return
        val attempt = selected.attempt ?: return
        if (running || selected.state != RazorpayCheckoutState.ExpiredUnpaid) return
        running = true
        coroutineScope.launch {
            try {
                if (persist(selected, null)) {
                    closeHold(attempt.order.reservationId)
                    update(selected, RazorpayCheckoutState.Idle)
                }
            } finally {
                running = false
            }
        }
    }

    private fun work(selected: Record, operation: suspend (String) -> Unit) {
        if (running) return
        running = true
        update(selected, RazorpayCheckoutState.Working)
        coroutineScope.launch {
            try {
                val credential = activeCredential()?.takeIf { it.ownerId == selected.owner }
                if (!sameScope(selected)) return@launch
                if (credential == null) showFailure(selected, R.string.hold_sign_in)
                else operation(credential.accessToken)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (rejected: RazorpayPaymentRejected) {
                if (sameScope(selected)) reject(selected, rejected.failure)
            } catch (_: Exception) {
                showFailure(selected, R.string.razorpay_test_recover)
            } finally {
                running = false
            }
        }
    }

    private suspend fun finish(selected: Record, attempt: RazorpayOrderAttempt, status: RazorpayPaymentStatus, checked: Boolean) {
        when (status) {
            is RazorpayPaymentStatus.Confirmed -> {
                val saved = settleBasket(selected.owner, attempt.order)
                if (!sameScope(selected)) return
                if (saved) record = requireNotNull(current).copy(attempt = null, state = RazorpayCheckoutState.Confirmed(status.orderId))
                else showFailure(selected, R.string.razorpay_test_save_failed)
            }
            RazorpayPaymentStatus.RefundRequired -> if (persist(selected, null)) {
                closeHold(attempt.order.reservationId)
                update(selected, RazorpayCheckoutState.RefundRequired)
            }
            is RazorpayPaymentStatus.Pending -> update(
                selected,
                if (checked && !attempt.expiresAt.isAfter(now())) RazorpayCheckoutState.ExpiredUnpaid else RazorpayCheckoutState.Pending(),
            )
        }
    }

    private suspend fun reject(selected: Record, failure: RazorpayPaymentFailure) {
        val attempt = current?.attempt
        val prePresentationDenial = failure == RazorpayPaymentFailure.Disabled || failure == RazorpayPaymentFailure.Forbidden ||
            failure == RazorpayPaymentFailure.Expired
        if (attempt != null && attempt.providerOrderId == null && prePresentationDenial && !persist(selected, null)) return
        showFailure(selected, when (failure) {
            RazorpayPaymentFailure.Expired -> R.string.hold_expired
            RazorpayPaymentFailure.Disabled, RazorpayPaymentFailure.Forbidden -> R.string.razorpay_test_unavailable
            RazorpayPaymentFailure.Unauthorized -> R.string.hold_sign_in
            RazorpayPaymentFailure.Pending, RazorpayPaymentFailure.Mismatch -> R.string.razorpay_test_recover
        })
    }

    private suspend fun persist(selected: Record, attempt: RazorpayOrderAttempt?): Boolean {
        if (!sameScope(selected)) return false
        val saved = try {
            saveAttempt(selected.owner, attempt)
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            false
        }
        if (!sameScope(selected)) return false
        if (saved) record = requireNotNull(current).copy(attempt = attempt)
        else showFailure(selected, R.string.razorpay_test_save_failed)
        return saved
    }

    private fun showFailure(selected: Record, message: Int) {
        update(selected, if (pending) RazorpayCheckoutState.Pending(message) else RazorpayCheckoutState.Failed(message))
    }

    private fun update(selected: Record, state: RazorpayCheckoutState) {
        if (sameScope(selected)) record = requireNotNull(current).copy(state = state)
    }

    private fun sameScope(selected: Record): Boolean = current?.generation == selected.generation
}
