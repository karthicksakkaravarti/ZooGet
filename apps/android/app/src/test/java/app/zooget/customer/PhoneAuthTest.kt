package app.zooget.customer

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.yield
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class PhoneAuthTest {
    @Test
    fun normalizesIndianPhonesAndRejectsInvalidInput() {
        assertEquals(phone, normalizeIndianPhone("67890-12345"))
        assertEquals(phone, normalizeIndianPhone("+91 67890 12345"))
        assertNull(normalizeIndianPhone("+1 67890 12345"))
        assertNull(normalizeIndianPhone("5789012345"))
        assertNull(normalizeIndianPhone("67890123456"))
        assertFalse(smsCodePattern.matches("1 2345"))
    }

    @Test
    fun requestsSmsAndUsesFlatTokenResponsesAndLocalSignOut() = runBlocking {
        val paths = mutableListOf<String>()
        val auth = PhoneAuthClient { path, body, token ->
            paths += path
            when (path) {
                "otp" -> {
                    assertEquals(phone, body?.getString("phone"))
                    assertTrue(body?.getBoolean("create_user") == true)
                    assertEquals("sms", body?.getString("channel"))
                    assertNull(token)
                    AuthReply(200, "{}")
                }
                "verify" -> {
                    assertEquals(phone, body?.getString("phone"))
                    assertEquals("123456", body?.getString("token"))
                    assertEquals("sms", body?.getString("type"))
                    assertNull(token)
                    tokenReply("original")
                }
                "token?grant_type=refresh_token" -> {
                    assertEquals("original-refresh", body?.getString("refresh_token"))
                    assertNull(token)
                    tokenReply("rotated")
                }
                "logout?scope=local" -> {
                    assertEquals("rotated-access", token)
                    assertNull(body)
                    AuthReply(204, "")
                }
                else -> error("Unexpected auth path")
            }
        }

        auth.sendCode(phone)
        val session = auth.verifyCode(phone, "123456")
        assertEquals(phone, session.phone)
        assertFalse(session.needsRefresh(System.currentTimeMillis()))
        val rotated = auth.refresh(session)
        assertEquals("rotated-refresh", rotated.refreshToken)
        auth.signOut(rotated)
        assertEquals(listOf("otp", "verify", "token?grant_type=refresh_token", "logout?scope=local"), paths)
    }

    @Test
    fun mapsProviderThrottleAndCodeExpiryToSafeErrors() = runBlocking {
        val cases = listOf(
            AuthReply(422, """{"code":"phone_provider_disabled"}""") to AuthFailure.Unavailable,
            AuthReply(429, "") to AuthFailure.RateLimited,
            AuthReply(403, """{"code":403,"error_code":"otp_expired"}""") to AuthFailure.CodeExpired,
            AuthReply(503, """{"message":"server detail"}""") to AuthFailure.RequestFailed,
        )
        for ((reply, expected) in cases) {
            val auth = PhoneAuthClient { _, _, _ -> reply }
            val failure = runCatching { auth.sendCode(phone) }.exceptionOrNull() as PhoneAuthException
            assertEquals(expected, failure.failure)
            assertNull(failure.message)
        }
    }

    @Test
    fun keepsOneChallengeAndRestoresThenClearsTheVerifiedSession() = runBlocking {
        val otpResponse = CompletableDeferred<AuthReply>()
        var otpRequests = 0
        val storage = MemorySessionStore()
        val auth = PhoneAuthClient { path, _, _ ->
            when (path) {
                "otp" -> {
                    otpRequests++
                    otpResponse.await()
                }
                "verify" -> tokenReply("signed-in")
                "logout?scope=local" -> AuthReply(204, "")
                else -> error("Unexpected auth path")
            }
        }
        val account = PhoneAccount(auth, storage, this)
        account.restore()
        yield()
        account.sendCode(phone)
        account.sendCode("+919876543210")
        yield()
        assertEquals(1, otpRequests)
        assertNull(storage.session)
        otpResponse.complete(AuthReply(200, "{}"))
        yield()
        val challenge = account.state.challenge
        assertEquals(phone, challenge?.phone)
        account.resendCode()
        assertEquals(challenge, account.state.challenge)
        assertEquals(R.string.auth_rate_limited, account.state.message)
        account.verifyCode("123456")
        yield()
        assertEquals(phone, account.state.phone)
        assertEquals("signed-in-refresh", storage.session?.refreshToken)

        val reopened = PhoneAccount(auth, storage, this)
        reopened.restore()
        yield()
        assertEquals(phone, reopened.state.phone)
        reopened.signOut()
        yield()
        assertNull(reopened.state.phone)
        assertNull(storage.session)
    }

    private class MemorySessionStore : PhoneSessionStore {
        var session: PhoneSession? = null
        override suspend fun load() = session
        override suspend fun save(session: PhoneSession) {
            this.session = session
        }
        override suspend fun clear() {
            session = null
        }
    }

    private fun tokenReply(prefix: String) = AuthReply(
        200,
        JSONObject().put("access_token", "$prefix-access").put("refresh_token", "$prefix-refresh")
            .put("expires_in", 3600).toString(),
    )

    private companion object {
        const val phone = "+916789012345"
    }
}
