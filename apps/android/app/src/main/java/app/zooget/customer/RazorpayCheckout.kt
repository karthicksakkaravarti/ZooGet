package app.zooget.customer

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import java.time.Instant
import java.util.UUID
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch
import org.json.JSONArray
import org.json.JSONObject

internal interface RazorpayPaymentClient {
    val mode: RazorpayPaymentMode
    suspend fun start(attempt: RazorpayOrderAttempt, accessToken: String): RazorpayPaymentStatus
    suspend fun status(attempt: RazorpayOrderAttempt, accessToken: String): RazorpayPaymentStatus
    suspend fun confirm(
        attempt: RazorpayOrderAttempt,
        receipt: RazorpayPaymentReceipt,
        accessToken: String,
    ): RazorpayPaymentStatus
}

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
    val pilotTerms: PilotPaymentTerms? = null,
) {
    constructor(held: CheckoutReservation) : this(CheckoutOrderAttempt(held), held.expiresAt)

    val mode: RazorpayPaymentMode get() = if (pilotTerms == null) RazorpayPaymentMode.Test else RazorpayPaymentMode.Pilot
    val amountPaise: Long get() = pilotTerms?.payablePaise ?: order.subtotalPaise

    fun encode(): String = JSONObject()
        .put("order", JSONObject(order.encode()))
        .put("expiresAt", expiresAt.toString())
        .put("providerOrderId", providerOrderId ?: JSONObject.NULL)
        .apply {
            pilotTerms?.let {
                put("pilot", JSONObject().put("quoteId", it.quoteId.toString()).put("payablePaise", it.payablePaise))
            }
        }
        .toString()

    companion object {
        fun decode(raw: String): RazorpayOrderAttempt? = runCatching {
            val record = JSONObject(raw)
            val order = requireNotNull(CheckoutOrderAttempt.decode(record.getJSONObject("order").toString()))
            val terms = if (record.has("pilot")) {
                val pilot = record.getJSONObject("pilot")
                PilotPaymentTerms(pilot.paymentUuid("quoteId"), pilot.paymentPaise("payablePaise"))
            } else null
            require(terms != null || order.subtotalPaise >= 100)
            val providerOrderId = record.get("providerOrderId").let { value ->
                if (value == JSONObject.NULL) null
                else (value as String).also { require(validRazorpayOrder(it)) }
            }
            RazorpayOrderAttempt(order, Instant.parse(record.getString("expiresAt")), providerOrderId, terms)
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
internal fun pilotRazorpayAttemptKey(basketKey: String): String = "$basketKey.razorpay-pilot-payment"

internal fun encodePilotRazorpayJournal(attempts: List<RazorpayOrderAttempt>): String =
    JSONArray(attempts.map { JSONObject(it.encode()) }).toString()

internal fun decodePilotRazorpayJournal(raw: String): List<RazorpayOrderAttempt> {
    val attempts = if (raw.trimStart().startsWith("{")) {
        listOfNotNull(RazorpayOrderAttempt.decode(raw))
    } else {
        runCatching {
            val journal = JSONArray(raw)
            (0 until journal.length()).mapNotNull { index ->
                journal.optJSONObject(index)?.toString()?.let(RazorpayOrderAttempt::decode)
            }
        }.getOrDefault(emptyList())
    }
    return attempts.filter { it.mode == RazorpayPaymentMode.Pilot }.distinctBy { it.order.reservationId }
}

internal data class PreviousPilotPayment(
    val attempt: RazorpayOrderAttempt,
    val state: RazorpayCheckoutState = RazorpayCheckoutState.Pending(),
) {
    val id: UUID get() = attempt.order.reservationId
    val resolved: Boolean get() = state is RazorpayCheckoutState.Confirmed ||
        state == RazorpayCheckoutState.RefundRequired || state == RazorpayCheckoutState.ExpiredUnpaid
}

internal class RazorpayCheckout(
    private val client: RazorpayPaymentClient,
    private val coroutineScope: CoroutineScope,
    private val ownerId: () -> String?,
    private val activeCredential: suspend () -> CheckoutCredential?,
    private val saveAttempts: suspend (String, List<RazorpayOrderAttempt>) -> Boolean,
    private val settleBasket: suspend (String, RazorpayOrderAttempt, List<RazorpayOrderAttempt>) -> Boolean,
    private val closeHold: (UUID) -> Unit,
    private val now: () -> Instant = Instant::now,
) {
    private data class Record(
        val owner: String,
        val generation: UUID = UUID.randomUUID(),
        val attempt: RazorpayOrderAttempt?,
        val state: RazorpayCheckoutState,
        val previous: List<PreviousPilotPayment> = emptyList(),
    )

    private var record by mutableStateOf<Record?>(null)
    private var running by mutableStateOf(false)
    private val current: Record? get() = record?.takeIf { it.owner == ownerId() }
    val state: RazorpayCheckoutState get() = current?.state ?: RazorpayCheckoutState.Idle
    val pendingOrder: CheckoutOrderAttempt? get() = current?.attempt?.order
    val pendingAmountPaise: Long? get() = current?.attempt?.amountPaise
    val pending: Boolean get() = pendingOrder != null
    val locked: Boolean get() = running || pending || state is RazorpayCheckoutState.Presenting
    val canCheckPrevious: Boolean get() = !running && state !is RazorpayCheckoutState.Presenting
    val previousPayments: List<PreviousPilotPayment> get() = current?.previous.orEmpty()
    val pilotExpiry: Instant? get() = if (pilot && !running && state !is RazorpayCheckoutState.Presenting) {
        current?.attempt?.expiresAt
    } else null
    val presentation: RazorpayPaymentPresentation?
        get() = (state as? RazorpayCheckoutState.Presenting)?.takeUnless { running || it.claimed }?.payment
    private val pilot: Boolean get() = client.mode == RazorpayPaymentMode.Pilot
    private val recoveryMessage: Int get() = if (pilot) R.string.pilot_payment_recover else R.string.razorpay_test_recover

    fun restore(owner: String?, attempt: RazorpayOrderAttempt?) {
        restore(owner, listOfNotNull(attempt))
    }

    fun restore(owner: String?, attempts: List<RazorpayOrderAttempt>) {
        val compatible = attempts.filter { it.mode == client.mode }
        val active = compatible.firstOrNull { !pilot || it.expiresAt.isAfter(now()) }
        record = owner?.let {
            Record(it, attempt = active,
                state = if (active == null) RazorpayCheckoutState.Idle else RazorpayCheckoutState.Pending(),
                previous = if (pilot) compatible.filter { it != active }.map { PreviousPilotPayment(it) } else emptyList())
        }
    }

    fun expirePilotHold() {
        val selected = current ?: return
        val attempt = selected.attempt ?: return
        if (pilotExpiry?.isAfter(now()) != false) return
        record = selected.copy(
            attempt = null, state = RazorpayCheckoutState.Idle,
            previous = listOf(PreviousPilotPayment(attempt)) + selected.previous,
        )
    }

    fun resetResult() {
        val selected = current ?: return
        if (!locked) update(selected, RazorpayCheckoutState.Idle)
    }

    fun canStart(held: CheckoutReservation?, quote: PilotCheckoutQuote? = null): Boolean {
        val selected = current ?: return false
        if (running || selected.state is RazorpayCheckoutState.Presenting || selected.state == RazorpayCheckoutState.ExpiredUnpaid) return false
        val saved = selected.attempt
        if (pilot && held == null) return false
        if (saved != null && held != null && held.id != saved.order.reservationId) return false
        if (saved == null) {
            if (pilot && PilotPaymentTerms.accepted(quote, held, now()) == null) return false
            if (!pilot && held != null && held.subtotalPaise < 100) return false
        }
        return (saved?.expiresAt ?: held?.expiresAt)?.isAfter(now()) == true
    }

    fun start(held: CheckoutReservation?, quote: PilotCheckoutQuote? = null) {
        if (!canStart(held, quote)) return
        val selected = current ?: return
        val attempt = selected.attempt ?: held?.let {
            val terms = if (pilot) PilotPaymentTerms.accepted(quote, it, now()) ?: return else null
            RazorpayOrderAttempt(CheckoutOrderAttempt(it), it.expiresAt, pilotTerms = terms)
        } ?: return
        work(selected) { token ->
            if (selected.attempt == null && !persist(selected, attempt)) return@work
            val status = client.start(attempt, token)
            if (!sameScope(selected)) return@work
            val gateway = (status as? RazorpayPaymentStatus.Pending)?.gateway
            if (gateway != null && attempt.expiresAt.isAfter(now())) {
                if (gateway.mode != client.mode || (attempt.providerOrderId != null && gateway.orderId != attempt.providerOrderId)) {
                    showFailure(selected, recoveryMessage)
                    return@work
                }
                if (persist(selected, attempt.copy(providerOrderId = gateway.orderId))) {
                    update(selected, RazorpayCheckoutState.Presenting(
                        RazorpayPaymentPresentation(UUID.randomUUID(), gateway, attempt.amountPaise, attempt.expiresAt),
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
        work(selected, checking = true) { token ->
            val status = client.status(attempt, token)
            if (sameScope(selected)) finish(selected, attempt, status, checked = true)
        }
    }

    fun checkPreviousStatus(id: UUID) {
        if (!canCheckPrevious) return
        val selected = current ?: return
        val previous = selected.previous.firstOrNull { it.id == id && !it.resolved } ?: return
        work(selected, checking = true, previous = previous) { token ->
            val status = client.status(previous.attempt, token)
            if (sameScope(selected)) finish(selected, previous.attempt, status, checked = true, previous = previous)
        }
    }

    fun claimPresentation(id: UUID): Boolean {
        val selected = current ?: return false
        val ready = selected.state as? RazorpayCheckoutState.Presenting ?: return false
        if (running || ready.payment.id != id || ready.claimed) return false
        if (!ready.payment.expiresAt.isAfter(now())) {
            update(selected, RazorpayCheckoutState.Pending(recoveryMessage))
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
            update(selected, RazorpayCheckoutState.Pending(recoveryMessage))
            return
        }
        work(selected) { token ->
            val status = client.confirm(attempt, receipt, token)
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

    private fun work(
        selected: Record,
        checking: Boolean = false,
        previous: PreviousPilotPayment? = null,
        operation: suspend (String) -> Unit,
    ) {
        if (running) return
        running = true
        update(selected, RazorpayCheckoutState.Working, previous)
        coroutineScope.launch {
            try {
                val credential = activeCredential()?.takeIf { it.ownerId == selected.owner }
                if (!sameScope(selected)) return@launch
                if (credential == null) showFailure(selected, R.string.hold_sign_in, previous)
                else operation(credential.accessToken)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (rejected: RazorpayPaymentRejected) {
                if (sameScope(selected)) reject(selected, rejected.failure, checking, previous)
            } catch (_: Exception) {
                showFailure(selected, recoveryMessage, previous)
            } finally {
                running = false
                expirePilotHold()
            }
        }
    }

    private suspend fun finish(
        selected: Record,
        attempt: RazorpayOrderAttempt,
        status: RazorpayPaymentStatus,
        checked: Boolean,
        previous: PreviousPilotPayment? = null,
    ) {
        when (status) {
            is RazorpayPaymentStatus.Confirmed -> {
                val saved = settleBasket(selected.owner, attempt, journalWithout(attempt))
                if (!sameScope(selected)) return
                if (saved) {
                    if (previous == null) record = requireNotNull(current).copy(attempt = null)
                    update(selected, RazorpayCheckoutState.Confirmed(status.orderId), previous)
                } else showFailure(selected, R.string.razorpay_test_save_failed, previous)
            }
            RazorpayPaymentStatus.RefundRequired -> if (persist(selected, null, previous)) {
                closeHold(attempt.order.reservationId)
                update(selected, RazorpayCheckoutState.RefundRequired, previous)
            }
            is RazorpayPaymentStatus.Pending -> update(
                selected,
                if (!pilot && checked && !attempt.expiresAt.isAfter(now())) RazorpayCheckoutState.ExpiredUnpaid
                else RazorpayCheckoutState.Pending(),
                previous,
            )
        }
    }

    private suspend fun reject(
        selected: Record, failure: RazorpayPaymentFailure, checking: Boolean, previous: PreviousPilotPayment?,
    ) {
        val attempt = previous?.attempt ?: current?.attempt
        if (pilot && checking && failure == RazorpayPaymentFailure.BindingMissing && attempt != null &&
            attempt.providerOrderId == null && !attempt.expiresAt.isAfter(now())
        ) {
            // This app never opened the SDK without first recording the provider order.
            if (previous != null) {
                if (persist(selected, null, previous)) update(selected, RazorpayCheckoutState.ExpiredUnpaid, previous)
            } else if (persist(selected, null)) {
                closeHold(attempt.order.reservationId)
                update(selected, RazorpayCheckoutState.ExpiredUnpaid)
            }
            return
        }
        val prePresentationDenial = failure == RazorpayPaymentFailure.Disabled || failure == RazorpayPaymentFailure.Forbidden ||
            failure == RazorpayPaymentFailure.Expired
        if (!pilot && attempt != null && attempt.providerOrderId == null && prePresentationDenial && !persist(selected, null)) return
        showFailure(selected, when (failure) {
            RazorpayPaymentFailure.Expired -> R.string.hold_expired
            RazorpayPaymentFailure.Disabled, RazorpayPaymentFailure.Forbidden ->
                if (pilot) R.string.pilot_quote_payment_unavailable else R.string.razorpay_test_unavailable
            RazorpayPaymentFailure.Unauthorized -> R.string.hold_sign_in
            RazorpayPaymentFailure.Pending, RazorpayPaymentFailure.Mismatch, RazorpayPaymentFailure.BindingMissing -> recoveryMessage
        }, previous)
    }

    private fun journalWithout(attempt: RazorpayOrderAttempt?): List<RazorpayOrderAttempt> {
        val active = current ?: return emptyList()
        return (listOfNotNull(active.attempt) + active.previous.filterNot { it.resolved }.map { it.attempt })
            .filterNot { it.order.reservationId == attempt?.order?.reservationId }
    }

    private suspend fun persist(
        selected: Record, attempt: RazorpayOrderAttempt?, previous: PreviousPilotPayment? = null,
    ): Boolean {
        if (!sameScope(selected)) return false
        val retained = journalWithout(previous?.attempt ?: current?.attempt)
        val saved = try {
            saveAttempts(selected.owner, listOfNotNull(attempt) + retained)
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            false
        }
        if (!sameScope(selected)) return false
        if (saved) {
            if (previous == null) record = requireNotNull(current).copy(attempt = attempt)
        } else showFailure(selected, R.string.razorpay_test_save_failed, previous)
        return saved
    }

    private fun showFailure(selected: Record, message: Int, previous: PreviousPilotPayment? = null) {
        val state = if (pending || previous != null) RazorpayCheckoutState.Pending(message) else RazorpayCheckoutState.Failed(message)
        update(selected, state, previous)
    }

    private fun update(selected: Record, state: RazorpayCheckoutState, previous: PreviousPilotPayment? = null) {
        if (!sameScope(selected)) return
        val active = requireNotNull(current)
        record = if (previous == null) active.copy(state = state)
        else active.copy(previous = active.previous.map { if (it.id == previous.id) it.copy(state = state) else it })
    }

    private fun sameScope(selected: Record): Boolean = current?.generation == selected.generation
}
