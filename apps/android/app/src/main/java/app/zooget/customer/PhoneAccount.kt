package app.zooget.customer

import androidx.annotation.MainThread
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import java.net.URI
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch

internal data class PhoneCodeChallenge(val phone: String, val resendAfterMillis: Long)

internal data class PhoneAccountState(
    val identifier: String? = null,
    val ownerId: String? = null,
    val challenge: PhoneCodeChallenge? = null,
    val busy: Boolean = false,
    val restoring: Boolean = true,
    val needsRestore: Boolean = false,
    val expiresAtMillis: Long? = null,
    val message: Int? = null,
) {
    val signedIn: Boolean
        get() = !restoring && !needsRestore && identifier != null && ownerId != null &&
            expiresAtMillis?.let { it > System.currentTimeMillis() } == true
}

private const val stagingWebOrigin = "https://zoo-get.vercel.app"
private const val accountDeletionPath = "/account/delete"
private val canonicalWebOrigin = Regex("https://(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\\.)+[a-z]{2,63}")
private val nonPublicWebSuffixes = setOf("localhost", "internal", "local", "test", "invalid", "example")

internal fun pilotAccountDeletionPage(base: URI, approvedProject: String, approvedWebOrigin: String, optedIn: Boolean): URI? {
    if (!optedIn || !pilotQuoteAllowed(base, approvedProject) || approvedWebOrigin == stagingWebOrigin ||
        !canonicalWebOrigin.matches(approvedWebOrigin) ||
        approvedWebOrigin.substringAfterLast('.') in nonPublicWebSuffixes) return null
    return URI(approvedWebOrigin + accountDeletionPath)
}

@MainThread
internal class PhoneAccount(
    private val auth: PhoneAuthClient,
    private val sessions: PhoneSessionStore,
    private val scope: CoroutineScope,
    private val stagingAccountDeletionEnabled: Boolean = false,
    private val onStagingDeletionSessionRevoked: suspend (String) -> Unit = {},
    private val pilotDeletionPage: URI? = null,
) {
    var state by mutableStateOf(PhoneAccountState())
        private set
    val stagingEmailSignInEnabled: Boolean get() = auth.stagingEmailSignInEnabled
    val stagingDeletionAvailable: Boolean
        get() = state.signedIn && state.identifier?.let(::isStagingDeletionFixture) == true
    val pilotDeletionAvailable: Boolean
        get() = state.signedIn && pilotDeletionPage != null && session?.confirmedPhone == true
    private var session: PhoneSession? = null
    private var loaded = false
    private var lastChallenge: PhoneCodeChallenge? = null

    fun restore() {
        if (state.busy || (loaded && !state.needsRestore && session?.let(::shouldRestoreSession) != true)) return
        state = state.copy(restoring = !state.signedIn || session?.deletionReturnCheckPending == true)
        perform(R.string.auth_restore_failed, onFailure = ::showRestoreError) {
            if (!loaded) {
                val saved = sessions.load()
                if (!stagingEmailSignInEnabled && saved?.identifier?.contains('@') == true) {
                    sessions.clear()
                } else {
                    session = saved
                }
                loaded = true
            }
            val saved = session
            if (saved == null) {
                state = PhoneAccountState(busy = true)
            } else if (shouldRestoreSession(saved)) {
                refreshSession(saved)
            } else {
                state = signedInState(saved)
            }
        }
    }

    fun currentCredential(): CheckoutCredential? {
        if (!state.signedIn) return null
        val saved = session ?: return null
        if (saved.deletionReturnCheckPending) return null
        val owner = saved.ownerId ?: return null
        return CheckoutCredential(owner, saved.accessToken)
    }

    suspend fun activeCredential(): CheckoutCredential? {
        val saved = session ?: return null
        if (state.busy || state.needsRestore || state.restoring || saved.deletionReturnCheckPending) return null
        if (shouldRefresh(saved)) {
            state = state.copy(busy = true, message = null)
            try {
                refreshSession(saved)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (failure: Exception) {
                showRestoreError(R.string.auth_restore_failed)
                throw failure
            } finally {
                state = state.copy(busy = false, restoring = false)
            }
        }
        return currentCredential()
    }

    fun signInWithEmail(rawEmail: String, password: String) {
        if (!stagingEmailSignInEnabled || state.busy || state.restoring || state.needsRestore || !loaded || session != null) return
        val email = rawEmail.trim()
        if (email.length > 254 || !emailPattern.matches(email) || password.isEmpty()) {
            state = state.copy(message = R.string.auth_staging_invalid_credentials)
            return
        }
        perform(R.string.auth_staging_signin_failed) {
            keepSession(auth.signInWithEmail(email, password))
        }
    }

    fun openStagingDeletionPage(language: Language, open: (URI) -> Boolean) {
        val saved = session?.takeIf { stagingDeletionAvailable && !state.busy } ?: return
        perform(R.string.account_deletion_open_failed) {
            val pending = saved.awaitingDeletionReturn()
            sessions.save(pending)
            session = pending
            val deletionUrl = stagingWebOrigin + accountDeletionPath
            val page = if (language == Language.Tamil) "$deletionUrl#ta" else deletionUrl
            if (!open(URI(page))) {
                sessions.save(saved)
                session = saved
                state = state.copy(message = R.string.account_deletion_open_failed)
            }
        }
    }

    fun openPilotDeletionPage(language: Language, open: (URI) -> Boolean) {
        val page = pilotDeletionPage?.takeIf { pilotDeletionAvailable && !state.busy } ?: return
        perform(R.string.account_deletion_open_failed) {
            val localizedPage = if (language == Language.Tamil) URI("$page#ta") else page
            if (!open(localizedPage)) state = state.copy(message = R.string.account_deletion_open_failed)
        }
    }

    fun sendCode(rawPhone: String) {
        if (state.busy || state.restoring || state.needsRestore || !loaded || session != null) return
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
            state = PhoneAccountState(busy = true, restoring = false)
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
        require(updated.ownerId != null && updated.identifier.isNotBlank() &&
            updated.accessToken.isNotBlank() && updated.expiresAtMillis > System.currentTimeMillis())
        sessions.save(updated)
        session = updated
        state = signedInState(updated)
    }

    private fun shouldRefresh(saved: PhoneSession): Boolean =
        saved.ownerId == null || saved.identifier.isBlank() || saved.accessToken.isBlank() ||
            saved.needsRefresh(System.currentTimeMillis())

    private fun shouldRestoreSession(saved: PhoneSession): Boolean =
        saved.deletionReturnCheckPending || shouldRefresh(saved)

    private fun isStagingDeletionFixture(identifier: String): Boolean =
        stagingAccountDeletionEnabled && stagingEmailSignInEnabled && deletionFixtureEmail.matches(identifier)

    private suspend fun refreshSession(saved: PhoneSession) {
        try {
            keepSession(auth.refresh(saved))
        } catch (failure: PhoneAuthException) {
            if (failure.failure != AuthFailure.SessionExpired) throw failure
            if (saved.deletionReturnCheckPending && isStagingDeletionFixture(saved.identifier)) {
                saved.ownerId?.let { onStagingDeletionSessionRevoked(it) }
            }
            sessions.clear()
            session = null
            state = PhoneAccountState(busy = true, restoring = state.restoring, message = R.string.auth_session_expired)
        }
    }

    private fun showRestoreError(message: Int) {
        state = PhoneAccountState(busy = true, restoring = false, needsRestore = true, message = message)
    }

    private fun signedInState(session: PhoneSession) =
        PhoneAccountState(
            identifier = session.identifier,
            ownerId = session.ownerId,
            busy = true,
            restoring = state.restoring,
            expiresAtMillis = session.expiresAtMillis,
        )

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
                state = state.copy(busy = false, restoring = false)
            }
        }
    }

    private companion object {
        val emailPattern = Regex("[^@\\s]+@[^@\\s]+\\.[^@\\s]+")
        val deletionFixtureEmail = Regex("zooget-deletion-[a-f0-9]{16,32}@example\\.com")
    }
}
