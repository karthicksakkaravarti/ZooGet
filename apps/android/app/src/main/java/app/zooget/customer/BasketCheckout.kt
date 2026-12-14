package app.zooget.customer

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import java.time.Duration
import java.time.Instant
import java.util.UUID
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

internal sealed interface CheckoutState {
    data class Idle(val message: Int? = null) : CheckoutState
    data object Reserving : CheckoutState
    data class Retry(val attempt: CheckoutRequest) : CheckoutState
    data class Held(
        val reservation: CheckoutReservation,
        val releasing: Boolean = false,
        val releaseFailed: Boolean = false,
    ) : CheckoutState
}

internal class BasketCheckout(
    private val client: CheckoutClient,
    private val scope: CoroutineScope,
    private val ownerId: () -> String?,
    private val activeCredential: suspend () -> CheckoutCredential?,
    private val onOutsideZone: () -> Unit,
    private val now: () -> Instant = Instant::now,
) {
    private data class Record(val owner: String, val state: CheckoutState)

    private var record by mutableStateOf<Record?>(null)
    private var busy by mutableStateOf(false)
    private var expiryJob: Job? = null

    val state: CheckoutState
        get() = record?.takeIf { it.owner == ownerId() }?.state ?: CheckoutState.Idle()
    val locked: Boolean get() = busy || state !is CheckoutState.Idle

    fun canReserve(location: VerifiedLocation?, basket: Basket, address: DeliveryAddressDetails? = null): Boolean =
        !busy && ownerId() != null && when (state) {
            is CheckoutState.Retry -> true
            is CheckoutState.Idle -> location != null && basket.quantities.isNotEmpty() &&
                (!client.deliveryAddressEnabled || address != null)
            CheckoutState.Reserving, is CheckoutState.Held -> false
        }

    fun reserve(location: VerifiedLocation?, basket: Basket, address: DeliveryAddressDetails? = null) {
        if (!canReserve(location, basket, address)) return
        val owner = ownerId() ?: return
        val retry = state as? CheckoutState.Retry
        val attempt = retry?.attempt ?: CheckoutRequest(location ?: return, basket.quantities.toMap(), deliveryAddress = address)
        busy = true
        publish(owner, CheckoutState.Reserving)
        scope.launch {
            try {
                val credential = credentialFor(owner)
                if (credential == null) {
                    publish(owner, retry ?: CheckoutState.Idle(R.string.hold_sign_in))
                    return@launch
                }
                val hold = client.reserve(attempt, credential.accessToken)
                publish(owner, CheckoutState.Held(hold))
                expireIfNeeded()
                scheduleExpiry()
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (rejected: CheckoutRejected) {
                if (rejected.failure == CheckoutFailure.OutsideZone && ownerId() == owner) onOutsideZone()
                publish(owner, CheckoutState.Idle(rejected.failure.messageId))
            } catch (_: Exception) {
                publish(owner, CheckoutState.Retry(attempt))
            } finally {
                busy = false
            }
        }
    }

    fun release() {
        expireIfNeeded()
        val owner = ownerId() ?: return
        val held = state as? CheckoutState.Held ?: return
        if (busy) return
        busy = true
        publish(owner, held.copy(releasing = true, releaseFailed = false))
        scope.launch {
            try {
                val credential = credentialFor(owner)
                val released = credential?.let { client.release(held.reservation.id, it.accessToken) }
                when (released) {
                    true -> publish(owner, CheckoutState.Idle(R.string.hold_released))
                    false -> publish(owner, CheckoutState.Idle(R.string.hold_expired))
                    null -> publish(owner, held.copy(releaseFailed = true))
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                publish(owner, held.copy(releaseFailed = true))
            } finally {
                busy = false
                expireIfNeeded()
                scheduleExpiry()
            }
        }
    }

    fun expireIfNeeded() {
        val current = record ?: return
        val held = current.state as? CheckoutState.Held ?: return
        if (!held.releasing && !held.reservation.expiresAt.isAfter(now())) {
            publish(current.owner, CheckoutState.Idle(R.string.hold_expired))
        }
    }

    fun complete(reservationId: UUID) {
        val owner = ownerId() ?: return
        val current = state
        if (current is CheckoutState.Idle || current is CheckoutState.Held && current.reservation.id == reservationId) {
            publish(owner, CheckoutState.Idle())
        }
    }

    private fun scheduleExpiry() {
        expiryJob?.cancel()
        val held = record?.state as? CheckoutState.Held ?: return
        expiryJob = scope.launch {
            while (true) {
                val remaining = Duration.between(now(), held.reservation.expiresAt)
                if (remaining.isNegative || remaining.isZero) break
                delay(minOf(remaining, Duration.ofMinutes(1)).toMillis().coerceAtLeast(1))
            }
            expireIfNeeded()
        }
    }

    private suspend fun credentialFor(owner: String): CheckoutCredential? =
        activeCredential()?.takeIf { it.ownerId == owner && ownerId() == owner }

    private fun publish(owner: String, state: CheckoutState) {
        record = Record(owner, state)
        if (state !is CheckoutState.Held) {
            expiryJob?.cancel()
            expiryJob = null
        }
    }
}
