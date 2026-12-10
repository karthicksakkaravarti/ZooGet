package app.zooget.customer

import java.net.URI
import javax.net.ssl.HttpsURLConnection
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONObject

private val indianPhonePattern = Regex("(?:\\+?91)?([6-9][0-9]{9})")
internal val smsCodePattern = Regex("[0-9]{6}")

internal fun normalizeIndianPhone(value: String): String? {
    val compact = value.filterNot { it.isWhitespace() || it == '-' }
    val number = indianPhonePattern.matchEntire(compact)?.groupValues?.get(1) ?: return null
    return "+91$number"
}

internal class PhoneSession(
    val phone: String,
    val accessToken: String,
    val refreshToken: String,
    val expiresAtMillis: Long,
) {
    fun needsRefresh(nowMillis: Long): Boolean = expiresAtMillis <= nowMillis + 30_000
}

internal enum class AuthFailure { Unavailable, RateLimited, CodeExpired, SessionExpired, RequestFailed }

internal class PhoneAuthException(val failure: AuthFailure) : Exception()

internal class AuthReply(val status: Int, val body: String)

internal class PhoneAuthClient(
    private val post: suspend (path: String, body: JSONObject?, accessToken: String?) -> AuthReply,
) {
    suspend fun sendCode(phone: String) {
        request("otp", JSONObject().put("phone", phone).put("create_user", true).put("channel", "sms"))
    }

    suspend fun verifyCode(phone: String, code: String): PhoneSession {
        val body = JSONObject().put("phone", phone).put("token", code).put("type", "sms")
        return request("verify", body).toSession(phone)
    }

    suspend fun refresh(session: PhoneSession): PhoneSession {
        val body = JSONObject().put("refresh_token", session.refreshToken)
        return request("token?grant_type=refresh_token", body).toSession(session.phone)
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

    private fun String.toSession(phone: String): PhoneSession {
        val json = JSONObject(this)
        val accessToken = json.opt("access_token") as? String ?: error("Missing access token")
        val refreshToken = json.opt("refresh_token") as? String ?: error("Missing refresh token")
        val lifetime = (json.opt("expires_in") as? Number)?.toLong() ?: error("Missing token expiry")
        val now = System.currentTimeMillis()
        require(accessToken.isNotBlank() && refreshToken.isNotBlank() && lifetime in 1..(Long.MAX_VALUE - now) / 1_000)
        return PhoneSession(phone, accessToken, refreshToken, now + lifetime * 1_000)
    }

    companion object {
        private val rateLimitCodes = setOf("over_request_rate_limit", "over_sms_send_rate_limit")
        private val unavailableCodes = setOf("phone_provider_disabled", "sms_send_failed", "hook_timeout")
        private val expiredSessionCodes =
            setOf("refresh_token_not_found", "refresh_token_already_used", "session_not_found", "session_expired")

        fun connect(base: URI, publishableKey: String) = PhoneAuthClient { path, body, accessToken ->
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
