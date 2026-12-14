package app.zooget.customer

import java.net.URI
import java.util.Base64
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
        assertEquals(phone, session.identifier)
        assertEquals(ownerId, session.ownerId)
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
        val storefront = Storefront.Connected(URI("https://example.supabase.co"), "test-public-key")
        assertEquals(StorefrontAccess.Restoring, storefront.accessFor(account.state))
        account.restore()
        yield()
        assertEquals(StorefrontAccess.SignIn, storefront.accessFor(account.state))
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
        assertEquals(phone, account.state.identifier)
        assertEquals("signed-in-refresh", storage.session?.refreshToken)
        assertEquals(StorefrontAccess.Shop, storefront.accessFor(account.state))
        assertEquals("signed-in-access", account.currentCredential()?.accessToken)

        val reopened = PhoneAccount(auth, storage, this, onStagingDeletionSessionRevoked = {
            error("Ordinary sign-out must keep the saved basket")
        })
        reopened.restore()
        yield()
        assertEquals(phone, reopened.state.identifier)
        assertEquals(StorefrontAccess.Shop, storefront.accessFor(reopened.state))
        reopened.signOut()
        yield()
        assertNull(reopened.state.identifier)
        assertNull(reopened.state.ownerId)
        assertNull(storage.session)
        assertEquals(StorefrontAccess.SignIn, storefront.accessFor(reopened.state))
        assertNull(reopened.currentCredential())
    }

    @Test
    fun expiredCredentialKeepsCatalogClosedUntilRefreshSucceedsAndClosesOnLocalSignOut(): Unit = runBlocking {
        val storefront = Storefront.Connected(URI("https://example.supabase.co"), "test-public-key")
        val storage = MemorySessionStore()
        storage.session = PhoneSession(phone, "expired-access", "old-refresh", 1, ownerId)
        val refresh = CompletableDeferred<AuthReply>()
        val remoteLogout = CompletableDeferred<AuthReply>()
        var refreshCount = 0
        val auth = PhoneAuthClient { path, body, token ->
            when (path) {
                "token?grant_type=refresh_token" -> {
                    assertEquals("old-refresh", body?.getString("refresh_token"))
                    refreshCount++
                    if (refreshCount == 1) AuthReply(503, "") else refresh.await()
                }
                "logout?scope=local" -> {
                    assertEquals("fresh-access", token)
                    remoteLogout.await()
                }
                else -> error("Unexpected auth path")
            }
        }
        val account = PhoneAccount(auth, storage, this)

        account.restore()
        yield()
        assertEquals(StorefrontAccess.Retry, storefront.accessFor(account.state))
        assertNull(account.currentCredential())

        account.restore()
        yield()
        assertEquals(StorefrontAccess.Restoring, storefront.accessFor(account.state))
        assertNull(account.currentCredential())
        refresh.complete(tokenReply("fresh"))
        yield()
        assertEquals(StorefrontAccess.Shop, storefront.accessFor(account.state))
        assertEquals("fresh-access", account.currentCredential()?.accessToken)

        account.signOut()
        yield()
        assertTrue(account.state.busy)
        assertEquals(StorefrontAccess.SignIn, storefront.accessFor(account.state))
        assertNull(account.currentCredential())
        assertNull(storage.session)
        remoteLogout.complete(AuthReply(204, ""))
    }

    @Test
    fun stagingEmailRequiresExplicitFlagAndTheExactHttpsOrigin() = runBlocking {
        val stagingOrigin = URI("https://ylmsejecbgavymaqscjt.supabase.co")
        assertTrue(stagingEmailAllowed(stagingOrigin, enabled = true))
        assertFalse(stagingEmailAllowed(stagingOrigin, enabled = false))
        assertFalse(stagingEmailAllowed(URI("https://production.supabase.co"), enabled = true))
        assertFalse(stagingEmailAllowed(URI("http://ylmsejecbgavymaqscjt.supabase.co"), enabled = true))
        assertFalse(stagingEmailAllowed(URI("https://ylmsejecbgavymaqscjt.supabase.co:8443"), enabled = true))

        val auth = PhoneAuthClient { _, _, _ -> error("Ordinary variants must not send a password request") }
        val blocked = runCatching { auth.signInWithEmail("tester@example.invalid", "fixture") }.exceptionOrNull()
        assertEquals(AuthFailure.Unavailable, (blocked as PhoneAuthException).failure)
    }

    @Test
    fun stagingPasswordUsesNormalSessionAndCheckoutReceivesRefreshedOwnerToken() = runBlocking {
        val storage = MemorySessionStore()
        val auth = PhoneAuthClient(stagingEmailSignInEnabled = true) { path, body, bearer ->
            assertNull(bearer)
            when (path) {
                "token?grant_type=password" -> {
                    assertEquals("tester@example.invalid", body?.getString("email"))
                    assertEquals(" fixture password ", body?.getString("password"))
                    tokenReply("staging", expiresIn = 1)
                }
                "token?grant_type=refresh_token" -> {
                    assertEquals("staging-refresh", body?.getString("refresh_token"))
                    tokenReply("fresh")
                }
                else -> error("Unexpected auth path")
            }
        }
        val account = PhoneAccount(auth, storage, this)
        account.restore()
        yield()
        account.signInWithEmail(" tester@example.invalid ", " fixture password ")
        yield()

        assertEquals("tester@example.invalid", account.state.identifier)
        assertEquals(ownerId, account.state.ownerId)
        val credential = account.activeCredential()
        assertEquals("fresh-access", credential?.accessToken)
        assertEquals(ownerId, credential?.ownerId)
        assertEquals("fresh-refresh", storage.session?.refreshToken)

        val ordinary = PhoneAccount(PhoneAuthClient { _, _, _ -> error("Should be cleared locally") }, storage, this)
        ordinary.restore()
        yield()
        assertNull(ordinary.activeCredential())
        assertNull(storage.session)
    }

    @Test
    fun stagingDeletionRequiresAnOptedInSyntheticAccount() = runBlocking {
        val auth = PhoneAuthClient(stagingEmailSignInEnabled = true) { _, _, _ ->
            error("Checking the Account menu must not make an Auth request")
        }
        for ((email, enabled) in listOf(
            deletionEmail to false,
            "customer@example.com" to true,
            "zooget-deletion-123@example.com" to true,
            "zooget-deletion-0123456789abcdef@example.invalid" to true,
        )) {
            val storage = MemorySessionStore().apply { session = signedInFixture(email) }
            val account = PhoneAccount(auth, storage, this, stagingAccountDeletionEnabled = enabled)
            account.restore()
            yield()
            assertTrue(account.state.signedIn)
            assertFalse(account.stagingDeletionAvailable)
            account.openStagingDeletionPage(Language.English) { error("Ineligible account opened the browser") }
            assertFalse(storage.session!!.deletionReturnCheckPending)
        }
    }

    @Test
    fun deletionPagePersistsTheReturnCheckAndKeepsAValidSessionOnReturn() = runBlocking {
        val storage = MemorySessionStore().apply { session = signedInFixture() }
        var refreshes = 0
        val auth = PhoneAuthClient(stagingEmailSignInEnabled = true) { path, body, _ ->
            assertEquals("token?grant_type=refresh_token", path)
            assertEquals("original-refresh", body?.getString("refresh_token"))
            refreshes++
            tokenReply("rotated")
        }
        val account = PhoneAccount(auth, storage, this, stagingAccountDeletionEnabled = true)
        account.restore()
        yield()
        assertTrue(account.stagingDeletionAvailable)
        account.openStagingDeletionPage(Language.Tamil) {
            assertEquals(URI("https://zoo-get.vercel.app/account/delete#ta"), it)
            assertTrue(storage.session!!.deletionReturnCheckPending)
            true
        }
        yield()
        assertEquals(0, refreshes)
        assertNull(account.currentCredential())

        val reopened = PhoneAccount(
            auth, storage, this,
            stagingAccountDeletionEnabled = true,
            onStagingDeletionSessionRevoked = { error("A valid session must keep the saved basket") },
        )
        reopened.restore()
        assertFalse(reopened.state.signedIn)
        yield()
        assertEquals("rotated-access", reopened.currentCredential()?.accessToken)
        assertEquals(ownerId, reopened.currentCredential()?.ownerId)
        assertFalse(storage.session!!.deletionReturnCheckPending)
        reopened.restore()
        yield()
        assertEquals(1, refreshes)
    }

    @Test
    fun deletionReturnRetriesAndClearsOnlyTheOldOwnersBasketBeforeClearingTheSession() = runBlocking {
        val storage = MemorySessionStore().apply { session = signedInFixture().awaitingDeletionReturn() }
        val ownersCleared = mutableListOf<String>()
        var diskReady = false
        val clearBasket: suspend (String) -> Unit = { owner ->
            assertTrue(storage.session!!.deletionReturnCheckPending)
            check(diskReady)
            ownersCleared += owner
        }
        var refreshes = 0
        val auth = PhoneAuthClient(stagingEmailSignInEnabled = true) { path, _, _ ->
            assertEquals("token?grant_type=refresh_token", path)
            if (refreshes++ == 0) AuthReply(503, "") else AuthReply(400, """{"code":"refresh_token_not_found"}""")
        }
        val account = PhoneAccount(
            auth, storage, this,
            stagingAccountDeletionEnabled = true,
            onStagingDeletionSessionRevoked = clearBasket,
        )
        account.restore()
        yield()
        assertTrue(account.state.needsRestore)
        assertTrue(storage.session!!.deletionReturnCheckPending)
        assertNull(account.currentCredential())
        assertTrue(ownersCleared.isEmpty())

        val reopened = PhoneAccount(
            auth, storage, this,
            stagingAccountDeletionEnabled = true,
            onStagingDeletionSessionRevoked = clearBasket,
        )
        reopened.restore()
        yield()
        assertTrue(storage.session!!.deletionReturnCheckPending)
        assertTrue(reopened.state.needsRestore)
        assertTrue(ownersCleared.isEmpty())

        diskReady = true
        reopened.restore()
        yield()
        assertNull(storage.session)
        assertNull(reopened.currentCredential())
        assertFalse(reopened.state.needsRestore)
        assertEquals(R.string.auth_session_expired, reopened.state.message)
        assertEquals(listOf(ownerId), ownersCleared)
        assertEquals(3, refreshes)
    }

    @Test
    fun refreshRevocationOutsideAStagingDeletionReturnKeepsTheSavedBasket() = runBlocking {
        val auth = PhoneAuthClient(stagingEmailSignInEnabled = true) { _, _, _ ->
            AuthReply(400, """{"code":"refresh_token_not_found"}""")
        }
        val expired = PhoneSession(phone, "expired-access", "old-refresh", 1, ownerId)
        for ((session, enabled) in listOf(
            expired to true,
            signedInFixture().awaitingDeletionReturn() to false,
            signedInFixture("customer@example.com").awaitingDeletionReturn() to true,
        )) {
            val storage = MemorySessionStore().apply { this.session = session }
            val account = PhoneAccount(
                auth, storage, this,
                stagingAccountDeletionEnabled = enabled,
                onStagingDeletionSessionRevoked = {
                    error("Revocation outside the staged deletion return must keep the saved basket")
                },
            )
            account.restore()
            yield()
            assertNull(storage.session)
            assertFalse(account.state.needsRestore)
        }
    }

    @Test
    fun deletionReturnDoesNotAcceptAnotherOwner() = runBlocking {
        val storage = MemorySessionStore().apply { session = signedInFixture().awaitingDeletionReturn() }
        val auth = PhoneAuthClient(stagingEmailSignInEnabled = true) { path, _, _ ->
            assertEquals("token?grant_type=refresh_token", path)
            tokenReply("other", responseOwner = "c502c18f-f3b1-4d41-99d5-e8a78e62bc47")
        }
        val account = PhoneAccount(auth, storage, this, stagingAccountDeletionEnabled = true)
        account.restore()
        yield()
        assertTrue(account.state.needsRestore)
        assertNull(account.currentCredential())
        assertEquals(ownerId, storage.session?.ownerId)
        assertTrue(storage.session!!.deletionReturnCheckPending)
    }

    @Test
    fun browserFailureKeepsTheSessionAndClearsTheReturnCheck() = runBlocking {
        val storage = MemorySessionStore().apply { session = signedInFixture() }
        val auth = PhoneAuthClient(stagingEmailSignInEnabled = true) { _, _, _ ->
            error("Opening the browser must not refresh the session")
        }
        val account = PhoneAccount(auth, storage, this, stagingAccountDeletionEnabled = true)
        account.restore()
        yield()
        account.openStagingDeletionPage(Language.English) {
            assertEquals(URI("https://zoo-get.vercel.app/account/delete"), it)
            false
        }
        yield()
        assertEquals(R.string.account_deletion_open_failed, account.state.message)
        assertEquals("original-access", account.currentCredential()?.accessToken)
        assertFalse(storage.session!!.deletionReturnCheckPending)
    }

    @Test
    fun paidDeletionRequiresAnExactPilotProjectAndCanonicalApprovedWebOrigin() {
        val pilot = "https://0123456789abcdefghij.supabase.co"
        val staging = "https://ylmsejecbgavymaqscjt.supabase.co"
        val web = "https://pilot.zooget.in"
        assertEquals(URI("$web/account/delete"), pilotAccountDeletionPage(URI(pilot), pilot, web, true))
        val maxTld = "https://pilot.${"a".repeat(63)}"
        assertEquals(URI("$maxTld/account/delete"), pilotAccountDeletionPage(URI(pilot), pilot, maxTld, true))
        assertNull(pilotAccountDeletionPage(URI(pilot), pilot, web, false))
        assertNull(pilotAccountDeletionPage(URI(pilot), "", web, true))
        assertNull(pilotAccountDeletionPage(URI(pilot), staging, web, true))
        assertNull(pilotAccountDeletionPage(URI(staging), staging, web, true))
        assertNull(pilotAccountDeletionPage(URI("$pilot/"), pilot, web, true))
        for (origin in listOf(
            "", "$web/", "$web/account/delete", "$web:443", "$web?q=owner", "$web#ta", "$web\n",
            "http://pilot.zooget.in", "https://test@pilot.zooget.in", "https://zoo-get.vercel.app",
            "https://0x7f.0x01", "https://pilot.i", "https://pilot.in9", "https://pilot.xn--in",
            "https://pilot.${"a".repeat(64)}",
        ) + listOf("localhost", "internal", "local", "test", "invalid", "example").map { "https://pilot.$it" }) {
            assertNull(origin, pilotAccountDeletionPage(URI(pilot), pilot, origin, true))
        }
    }

    @Test
    fun paidDeletionKeepsTheVerifiedSessionAndDoesNotStartTheStagingReturnCheck() = runBlocking {
        val saved = PhoneSession(phone, "original-access", "original-refresh", System.currentTimeMillis() + 3_600_000,
            ownerId, confirmedPhone = true)
        val storage = MemorySessionStore().apply { session = saved }
        val auth = PhoneAuthClient { _, _, _ -> error("Opening the paid deletion page must not change Auth state") }
        val page = URI("https://pilot.zooget.in/account/delete")
        val account = PhoneAccount(auth, storage, this, pilotDeletionPage = page)
        account.restore()
        yield()
        assertTrue(account.pilotDeletionAvailable)
        assertFalse(account.stagingDeletionAvailable)
        account.openPilotDeletionPage(Language.Tamil) {
            assertEquals(URI("$page#ta"), it)
            assertEquals(saved, storage.session)
            assertFalse(storage.session!!.deletionReturnCheckPending)
            true
        }
        yield()
        assertEquals("original-access", account.currentCredential()?.accessToken)
        account.openPilotDeletionPage(Language.English) {
            assertEquals(page, it)
            false
        }
        yield()
        assertEquals(R.string.account_deletion_open_failed, account.state.message)
        assertEquals(saved, storage.session)
        assertEquals("original-access", account.currentCredential()?.accessToken)

        storage.session = PhoneSession(phone, "unverified-access", "old-refresh", saved.expiresAtMillis, ownerId)
        val unverified = PhoneAccount(auth, storage, this, pilotDeletionPage = page)
        unverified.restore()
        yield()
        assertFalse(unverified.pilotDeletionAvailable)
        unverified.openPilotDeletionPage(Language.English) { error("Unverified account opened the deletion page") }
    }

    @Test
    fun paidDeletionUsesConfirmedPhoneEvenWhenTheAuthProfileAlsoHasEmail() = runBlocking {
        val verifiedUser = JSONObject().put("id", ownerId).put("phone", phone).put("email", deletionEmail)
            .put("phone_confirmed_at", "2026-12-14T00:00:00+00:00")
        val auth = PhoneAuthClient { _, _, _ ->
            AuthReply(200, JSONObject(tokenReply("original").body).put("user", verifiedUser).toString())
        }
        val linked = auth.verifyCode(phone, "123456")
        assertEquals(phone, linked.identifier)
        assertTrue(linked.confirmedPhone)
        val storage = MemorySessionStore().apply { session = linked }
        val account = PhoneAccount(auth, storage, this, pilotDeletionPage = URI("https://pilot.zooget.in/account/delete"))
        account.restore()
        yield()
        assertTrue(account.pilotDeletionAvailable)
        verifiedUser.put("phone_confirmed_at", JSONObject.NULL)
        assertFalse(auth.refresh(linked).confirmedPhone)
    }

    @Test
    fun legacyPhoneSessionReadsOwnerFromAuthenticatedToken() {
        val claims = JSONObject().put("sub", ownerId).toString().toByteArray(Charsets.UTF_8)
        val token = "header.${Base64.getUrlEncoder().withoutPadding().encodeToString(claims)}.signature"
        val legacy = JSONObject().put("phone", phone).put("access_token", token)
            .put("refresh_token", "legacy-refresh").put("expires_at_ms", 1_800_000_000_000L)
        val session = decodeStoredPhoneSession(legacy)
        assertEquals(phone, session.identifier)
        assertEquals(ownerId, session.ownerId)
        assertFalse(session.deletionReturnCheckPending)
        assertFalse(session.confirmedPhone)
        assertTrue(decodeStoredPhoneSession(legacy.put("deletion_return_check_pending", true)).deletionReturnCheckPending)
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

    private fun tokenReply(prefix: String, expiresIn: Int = 3600, responseOwner: String = ownerId) = AuthReply(
        200,
        JSONObject().put("access_token", "$prefix-access").put("refresh_token", "$prefix-refresh")
            .put("expires_in", expiresIn).put("user", JSONObject().put("id", responseOwner)).toString(),
    )

    private fun signedInFixture(email: String = deletionEmail) = PhoneSession(
        email, "original-access", "original-refresh", System.currentTimeMillis() + 3_600_000, ownerId,
    )

    private companion object {
        const val phone = "+916789012345"
        const val ownerId = "b304302d-c8bf-47e4-9134-e4fe78dcdd90"
        const val deletionEmail = "zooget-deletion-0123456789abcdef@example.com"
    }
}
