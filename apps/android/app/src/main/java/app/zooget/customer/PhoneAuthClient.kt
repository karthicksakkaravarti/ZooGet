package app.zooget.customer

import java.net.URI
import java.time.OffsetDateTime
import java.util.Base64
import javax.net.ssl.HttpsURLConnection
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONObject

private val indianPhonePattern = Regex("(?:\\+?91)?([6-9][0-9]{9})")
private val accountIdPattern = Regex("[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}", RegexOption.IGNORE_CASE)
internal val smsCodePattern = Regex("[0-9]{6}")

internal fun normalizeIndianPhone(value: String): String? {
    val compact = value.filterNot { it.isWhitespace() || it == '-' }
    val number = indianPhonePattern.matchEntire(compact)?.groupValues?.get(1) ?: return null
    return "+91$number"
}

internal class PhoneSession(
    val identifier: String,
    val accessToken: String,
    val refreshToken: String,
    val expiresAtMillis: Long,
    val ownerId: String?,
    val deletionReturnCheckPending: Boolean = false,
    val confirmedPhone: Boolean = false,
) {
    fun needsRefresh(nowMillis: Long): Boolean = expiresAtMillis <= nowMillis + 30_000

    fun awaitingDeletionReturn(): PhoneSession = PhoneSession(
        identifier, accessToken, refreshToken, expiresAtMillis, ownerId, deletionReturnCheckPending = true, confirmedPhone = confirmedPhone,
    )
}

internal class CheckoutCredential(val ownerId: String, val accessToken: String)

internal fun canonicalAccountId(value: String?): String? =
    value?.takeIf(accountIdPattern::matches)?.lowercase()

internal fun accountIdFromAccessToken(token: String): String? {
    val segments = token.split('.')
    if (segments.size != 3) return null
    return runCatching {
        val payload = Base64.getUrlDecoder().decode(segments[1]).toString(Charsets.UTF_8)
        canonicalAccountId(JSONObject(payload).opt("sub") as? String)
    }.getOrNull()
}

internal fun isZooGetStagingOrigin(base: URI): Boolean =
    base.scheme == "https" && base.host.equals("ylmsejecbgavymaqscjt.supabase.co", ignoreCase = true) &&
        (base.port == -1 || base.port == 443) && base.userInfo == null && base.query == null && base.fragment == null &&
        (base.rawPath.isEmpty() || base.rawPath == "/")

internal fun stagingEmailAllowed(base: URI, enabled: Boolean): Boolean = enabled && isZooGetStagingOrigin(base)

internal enum class AuthFailure { Unavailable, RateLimited, CodeExpired, SessionExpired, RequestFailed }

internal class PhoneAuthException(val failure: AuthFailure) : Exception()

internal class AuthReply(val status: Int, val body: String)

internal class PhoneAuthClient(
    val stagingEmailSignInEnabled: Boolean = false,
    private val post: suspend (path: String, body: JSONObject?, accessToken: String?) -> AuthReply,
) {
    suspend fun sendCode(phone: String) {
        request("otp", JSONObject().put("phone", phone).put("create_user", true).put("channel", "sms"))
    }

    suspend fun verifyCode(phone: String, code: String): PhoneSession {
        val body = JSONObject().put("phone", phone).put("token", code).put("type", "sms")
        return request("verify", body).toSession(phone, knownConfirmedPhone = true)
    }

    suspend fun signInWithEmail(email: String, password: String): PhoneSession {
        if (!stagingEmailSignInEnabled) throw PhoneAuthException(AuthFailure.Unavailable)
        val body = JSONObject().put("email", email).put("password", password)
        return request("token?grant_type=password", body).toSession(email)
    }

    suspend fun refresh(session: PhoneSession): PhoneSession {
        val body = JSONObject().put("refresh_token", session.refreshToken)
        return request("token?grant_type=refresh_token", body).toSession(session.identifier, session.ownerId, session.confirmedPhone)
    }

    suspend fun signOut(session: PhoneSession) {
        request("logout?scope=local", accessToken = session.accessToken)
    }

    private suspend fun request(
        path: String,
        body: JSONObject? = null,
        accessToken: String? = null,
    ): String {
        val reply = post(path, body, accessToken)
        if (reply.status in 200..299) return reply.body
        val errorCode = runCatching {
            val error = JSONObject(reply.body)
            (error.opt("code") as? String) ?: error.optString("error_code")
        }.getOrDefault("")
        val failure = when {
            reply.status == 429 || errorCode in rateLimitCodes -> AuthFailure.RateLimited
            errorCode in unavailableCodes -> AuthFailure.Unavailable
            errorCode == "otp_expired" -> AuthFailure.CodeExpired
            errorCode in expiredSessionCodes -> AuthFailure.SessionExpired
            else -> AuthFailure.RequestFailed
        }
        throw PhoneAuthException(failure)
    }

    private fun String.toSession(
        identifier: String,
        expectedOwnerId: String? = null,
        knownConfirmedPhone: Boolean = false,
    ): PhoneSession {
        val json = JSONObject(this)
        val accessToken = json.opt("access_token") as? String ?: error("Missing access token")
        val refreshToken = json.opt("refresh_token") as? String ?: error("Missing refresh token")
        val user = json.optJSONObject("user")
        val userOwner = canonicalAccountId(user?.opt("id") as? String)
        val tokenOwner = accountIdFromAccessToken(accessToken)
        require(userOwner == null || tokenOwner == null || userOwner == tokenOwner)
        val ownerId = userOwner ?: tokenOwner ?: error("Missing account identifier")
        require(expectedOwnerId == null || ownerId == expectedOwnerId)
        val lifetime = (json.opt("expires_in") as? Number)?.toLong() ?: error("Missing token expiry")
        val now = System.currentTimeMillis()
        require(accessToken.isNotBlank() && refreshToken.isNotBlank() && lifetime in 1..(Long.MAX_VALUE - now) / 1_000)
        val confirmedPhone = when {
            user?.opt("is_anonymous") == true -> false
            user?.has("phone") == true || user?.has("phone_confirmed_at") == true -> {
                val phone = (user.opt("phone") as? String)?.let(::normalizeIndianPhone)
                val confirmedAt = user.opt("phone_confirmed_at") as? String
                phone != null && confirmedAt != null &&
                    runCatching { OffsetDateTime.parse(confirmedAt) }.isSuccess
            }
            else -> knownConfirmedPhone
        }
        return PhoneSession(identifier, accessToken, refreshToken, now + lifetime * 1_000, ownerId, confirmedPhone = confirmedPhone)
    }

    companion object {
        private val rateLimitCodes = setOf("over_request_rate_limit", "over_sms_send_rate_limit")
        private val unavailableCodes = setOf("phone_provider_disabled", "sms_send_failed", "hook_timeout")
        private val expiredSessionCodes =
            setOf("refresh_token_not_found", "refresh_token_already_used", "session_not_found", "session_expired")

        fun connect(base: URI, publishableKey: String): PhoneAuthClient {
            val stagingEmail = stagingEmailAllowed(base, BuildConfig.ENABLE_STAGING_EMAIL_SIGN_IN)
            return PhoneAuthClient(stagingEmail) { path, body, accessToken ->
                withContext(Dispatchers.IO) {
                    val connection = base.resolve("/auth/v1/$path").toURL().openConnection() as HttpsURLConnection
                    try {
                        connection.requestMethod = "POST"
                        connection.instanceFollowRedirects = false
                        connection.useCaches = false
                        connection.connectTimeout = 8_000
                        connection.readTimeout = 8_000
                        connection.setRequestProperty("apikey", publishableKey)
                        connection.setRequestProperty("X-Supabase-API-Version", "2024-01-01")
                        accessToken?.let { connection.setRequestProperty("Authorization", "Bearer $it") }
                        body?.let {
                            connection.setRequestProperty("Content-Type", "application/json")
                            connection.doOutput = true
                            connection.outputStream.use { stream -> stream.write(it.toString().toByteArray(Charsets.UTF_8)) }
                        }
                        val status = connection.responseCode
                        val response = if (status in 200..299) connection.inputStream else connection.errorStream
                        AuthReply(status, response?.bufferedReader()?.use { it.readText() }.orEmpty())
                    } finally {
                        connection.disconnect()
                    }
                }
            }
        }
    }
}
