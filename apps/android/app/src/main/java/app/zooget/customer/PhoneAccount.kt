package app.zooget.customer

import androidx.annotation.MainThread
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch

internal data class PhoneCodeChallenge(val phone: String, val resendAfterMillis: Long)

internal data class PhoneAccountState(
    val phone: String? = null,
    val challenge: PhoneCodeChallenge? = null,
    val busy: Boolean = false,
    val needsRestore: Boolean = false,
    val message: Int? = null,
)

@MainThread
internal class PhoneAccount(
    private val auth: PhoneAuthClient,
    private val sessions: PhoneSessionStore,
    private val scope: CoroutineScope,
) {
    var state by mutableStateOf(PhoneAccountState())
        private set
    private var session: PhoneSession? = null
    private var loaded = false
    private var lastChallenge: PhoneCodeChallenge? = null

    fun restore() {
        if (loaded && session?.needsRefresh(System.currentTimeMillis()) != true) return
        perform(R.string.auth_restore_failed, onFailure = {
            state = state.copy(phone = null, needsRestore = true, message = it)
        }) {
            if (!loaded) {
                session = sessions.load()
                loaded = true
            }
            val saved = session
            if (saved == null) {
                state = PhoneAccountState(busy = true)
            } else if (!saved.needsRefresh(System.currentTimeMillis())) {
                state = PhoneAccountState(phone = saved.phone, busy = true)
            } else {
                try {
                    keepSession(auth.refresh(saved))
                } catch (failure: PhoneAuthException) {
                    if (failure.failure != AuthFailure.SessionExpired) throw failure
                    sessions.clear()
                    session = null
                    state = PhoneAccountState(busy = true, message = R.string.auth_session_expired)
                }
            }
        }
    }

    fun sendCode(rawPhone: String) {
        if (state.busy || !loaded || session != null) return
        val normalized = normalizeIndianPhone(rawPhone)
        if (normalized == null) {
            state = state.copy(message = R.string.auth_invalid_phone)
            return
        }
        requestCode(normalized)
    }

    fun resendCode() {
        val phone = state.challenge?.phone ?: return
        requestCode(phone)
    }

    fun changePhone() {
        if (!state.busy) state = state.copy(challenge = null, message = null)
    }

    fun verifyCode(code: String) {
        val phone = state.challenge?.phone ?: return
        if (state.busy) return
        if (!smsCodePattern.matches(code)) {
            state = state.copy(message = R.string.auth_invalid_code)
            return
        }
        perform(R.string.auth_verify_failed) {
            keepSession(auth.verifyCode(phone, code))
        }
    }

    fun signOut() {
        perform(R.string.auth_signout_failed) {
            val saved = session
            sessions.clear()
            session = null
            loaded = true
            state = PhoneAccountState(busy = true)
            if (saved != null) {
                try {
                    val current = if (saved.needsRefresh(System.currentTimeMillis())) auth.refresh(saved) else saved
                    auth.signOut(current)
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (failure: PhoneAuthException) {
                    if (failure.failure != AuthFailure.SessionExpired) {
                        state = state.copy(message = R.string.auth_signed_out_locally)
                    }
                } catch (_: Exception) {
                    state = state.copy(message = R.string.auth_signed_out_locally)
                }
            }
        }
    }

    private fun requestCode(phone: String) {
        if (state.busy) return
        val previous = lastChallenge
        if (previous?.phone == phone && System.currentTimeMillis() < previous.resendAfterMillis) {
            state = state.copy(message = R.string.auth_rate_limited)
            return
        }
        perform(R.string.auth_send_failed) {
            auth.sendCode(phone)
            val challenge = PhoneCodeChallenge(phone, System.currentTimeMillis() + 60_000)
            lastChallenge = challenge
            state = state.copy(challenge = challenge)
        }
    }

    private suspend fun keepSession(updated: PhoneSession) {
        sessions.save(updated)
        session = updated
        state = PhoneAccountState(phone = updated.phone, busy = true)
    }

    private fun perform(
        fallbackMessage: Int,
        onFailure: (Int) -> Unit = { state = state.copy(message = it) },
        action: suspend () -> Unit,
    ) {
        if (state.busy) return
        state = state.copy(busy = true, message = null)
        scope.launch {
            try {
                action()
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (failure: PhoneAuthException) {
                onFailure(
                    when (failure.failure) {
                        AuthFailure.Unavailable -> R.string.auth_unavailable
                        AuthFailure.RateLimited -> R.string.auth_rate_limited
                        AuthFailure.CodeExpired -> R.string.auth_code_expired
                        AuthFailure.SessionExpired, AuthFailure.RequestFailed -> fallbackMessage
                    },
                )
            } catch (_: Exception) {
                onFailure(fallbackMessage)
            } finally {
                state = state.copy(busy = false)
            }
        }
    }
}
