import XCTest
@testable import ZooGet

final class PhoneAccountTests: XCTestCase {
    @MainActor
    func testCodeVerificationRestoresAndSignsOutOnlyCurrentSession() async throws {
        let origin = fixtureOrigin()
        let store = PhoneSessionStore(baseURL: origin)
        defer { try? store.clear() }
        let fixture = AuthFixture([
            .init("otp", body: ["phone": "+919876543210", "create_user": true]),
            .init(
                "verify",
                body: ["phone": "+919876543210", "token": "123456", "type": "sms"],
                response: Self.sessionResponse
            ),
            .init("logout", query: "scope=local", bearer: "fixture-access", status: 204)
        ])
        let client = PhoneAuthClient(baseURL: origin, key: "sb_publishable_fixture", transport: fixture.send)
        let account = PhoneAccountModel(client: client)

        await account.requestCode(for: "+1 9876543210")
        XCTAssertEqual(account.issue, .invalidPhone)
        await account.requestCode(for: "+91 98765-43210")
        XCTAssertEqual(account.pendingPhone, "+919876543210")
        await account.verify("１２３４５６")
        XCTAssertEqual(account.issue, .invalidCode)
        await account.verify("123456")
        XCTAssertEqual(account.session?.phone, "+919876543210")
        XCTAssertEqual(try store.load()?.refreshToken, "fixture-refresh")
        XCTAssertNil(try PhoneSessionStore(baseURL: fixtureOrigin()).load())

        let restored = PhoneAccountModel(client: client)
        await restored.restoreSession()
        XCTAssertEqual(restored.session?.accessToken, "fixture-access")
        await restored.signOut()
        XCTAssertNil(restored.session)
        XCTAssertNil(try store.load())
        XCTAssertEqual(fixture.requestCount, 3)
    }

    @MainActor
    func testRefreshRetainsSessionOnTransientFailureAndRotatesUntilRejected() async throws {
        let origin = fixtureOrigin()
        let store = PhoneSessionStore(baseURL: origin)
        defer { try? store.clear() }
        try store.save(.init(
            phone: "+919876543210", accessToken: "old-access",
            refreshToken: "old-refresh", expiresAt: .distantPast
        ))
        let fixture = AuthFixture([
            .init("token", query: "grant_type=refresh_token", body: ["refresh_token": "old-refresh"], status: 503),
            .init(
                "token", query: "grant_type=refresh_token", body: ["refresh_token": "old-refresh"],
                response: Self.sessionResponse
            ),
            .init(
                "token", query: "grant_type=refresh_token", body: ["refresh_token": "fixture-refresh"], status: 400,
                response: #"{"code":400,"error_code":"refresh_token_not_found"}"#
            )
        ])
        let client = PhoneAuthClient(baseURL: origin, key: "sb_publishable_fixture", transport: fixture.send)

        let account = PhoneAccountModel(client: client)
        await account.restoreSession()
        XCTAssertEqual(account.issue, .restoreFailed)
        XCTAssertNil(account.activeSession)
        XCTAssertEqual(try store.load()?.refreshToken, "old-refresh")
        await account.restoreSession()
        XCTAssertEqual(account.session?.accessToken, "fixture-access")
        XCTAssertEqual(try store.load()?.refreshToken, "fixture-refresh")

        try store.save(.init(
            phone: "+919876543210", accessToken: "fixture-access",
            refreshToken: "fixture-refresh", expiresAt: .distantPast
        ))
        let restored = PhoneAccountModel(client: client)
        await restored.restoreSession()
        XCTAssertEqual(restored.issue, .restoreFailed)
        XCTAssertNil(restored.session)
        XCTAssertNil(try store.load())
        XCTAssertEqual(fixture.requestCount, 3)
    }

    @MainActor
    func testDiscardingAnExpiredSessionPermitsAFreshSignIn() async throws {
        let origin = fixtureOrigin()
        let store = PhoneSessionStore(baseURL: origin)
        defer { try? store.clear() }
        try store.save(.init(
            phone: "+919876543210", accessToken: "old-access",
            refreshToken: "old-refresh", expiresAt: .distantPast
        ))
        let fixture = AuthFixture([
            .init("token", query: "grant_type=refresh_token", body: ["refresh_token": "old-refresh"], status: 503),
            .init("otp", body: ["phone": "+919876543210", "create_user": true])
        ])
        let account = PhoneAccountModel(client: PhoneAuthClient(
            baseURL: origin, key: "sb_publishable_fixture", transport: fixture.send
        ))

        await account.restoreSession()
        XCTAssertTrue(account.didRestoreSession)
        XCTAssertTrue(account.needsSessionRecovery)
        await account.requestCode(for: "9876543210")
        XCTAssertEqual(fixture.requestCount, 1)

        account.discardSavedSession()
        XCTAssertFalse(account.needsSessionRecovery)
        XCTAssertNil(try store.load())
        await account.requestCode(for: "9876543210")
        XCTAssertEqual(account.pendingPhone, "+919876543210")
        XCTAssertEqual(fixture.requestCount, 2)
    }

    @MainActor
    func testDisabledProviderAndExpiredOtpHaveSafeMessages() async {
        let fixture = AuthFixture([
            .init("otp", status: 400, response: #"{"code":"phone_provider_disabled","message":"provider disabled"}"#),
            .init("otp"),
            .init("verify", status: 403, response: #"{"code":403,"error_code":"otp_expired"}"#)
        ])
        let account = PhoneAccountModel(client: PhoneAuthClient(
            baseURL: fixtureOrigin(), key: "sb_publishable_fixture", transport: fixture.send
        ))
        await account.requestCode(for: "9876543210")
        XCTAssertNil(account.pendingPhone)
        XCTAssertEqual(account.issue, .unavailable)
        await account.requestCode(for: "9876543210")
        await account.verify("123456")
        XCTAssertEqual(account.issue, .codeExpired)
        XCTAssertEqual(account.pendingPhone, "+919876543210")
        XCTAssertNil(account.session)
        XCTAssertEqual(fixture.requestCount, 3)
    }

    func testStagingEmailRequiresTheStagingOriginAndAnOptIn() async {
        let staging = URL(string: "https://ylmsejecbgavymaqscjt.supabase.co")!
        let fixture = AuthFixture([])
        for (url, optIn) in [(staging, false), (fixtureOrigin(), true)] {
            let client = PhoneAuthClient(
                baseURL: url, key: "sb_publishable_fixture", stagingEmailOptIn: optIn, transport: fixture.send
            )
            do {
                _ = try await client.signInWithStagingEmail("test@example.invalid", password: "fixture-password")
                XCTFail("The staging flow should be disabled")
            } catch {
                XCTAssertEqual(error as? PhoneAuthClient.Failure, .unavailable)
            }
        }
        XCTAssertEqual(fixture.requestCount, 0)
    }

    func testStagingEmailUsesSupabasePasswordGrantAndPreservesTheOwnerOnRefresh() async throws {
        let email = "test@example.invalid"
        let owner = "e39a7ed0-ddc2-47e1-a85d-e968fa95820f"
        let signedIn = """
        {"access_token":"fixture-access","refresh_token":"fixture-refresh","expires_in":3600,"user":{"id":"\(owner)"}}
        """
        let fixture = AuthFixture([
            .init("token", query: "grant_type=password", body: ["email": email, "password": "fixture-password"], response: signedIn),
            .init("token", query: "grant_type=refresh_token", body: ["refresh_token": "fixture-refresh"], response: Self.sessionResponse),
            .init("logout", query: "scope=local", bearer: "fixture-access", status: 204)
        ])
        let client = PhoneAuthClient(
            baseURL: URL(string: "https://ylmsejecbgavymaqscjt.supabase.co")!, key: "sb_publishable_fixture",
            stagingEmailOptIn: true, transport: fixture.send
        )
        let session = try await client.signInWithStagingEmail(email, password: "fixture-password")
        XCTAssertEqual(session.ownerID, owner)
        XCTAssertEqual(session.email, email)
        let refreshed = try await client.refresh(session)
        XCTAssertEqual(refreshed.ownerID, owner)
        XCTAssertEqual(refreshed.email, email)
        try await client.signOut(refreshed)
        XCTAssertEqual(fixture.requestCount, 3)
    }

    private func fixtureOrigin() -> URL {
        URL(string: "https://\(UUID().uuidString.lowercased()).example.invalid")!
    }

    private static let sessionResponse =
        #"{"access_token":"fixture-access","refresh_token":"fixture-refresh","token_type":"bearer","expires_in":3600}"#
}

private final class AuthFixture {
    struct Step {
        let endpoint: String
        let query: String?
        let body: NSDictionary?
        let bearer: String?
        let status: Int
        let response: String

        init(
            _ endpoint: String, query: String? = nil, body: NSDictionary? = nil, bearer: String? = nil,
            status: Int = 200, response: String = "{}"
        ) {
            self.endpoint = endpoint
            self.query = query
            self.body = body
            self.bearer = bearer
            self.status = status
            self.response = response
        }
    }

    let steps: [Step]
    private(set) var requestCount = 0

    init(_ steps: [Step]) { self.steps = steps }

    func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let step = try XCTUnwrap(steps.dropFirst(requestCount).first, "Unexpected Auth request")
        requestCount += 1
        XCTAssertEqual(request.url?.path, "/auth/v1/\(step.endpoint)")
        XCTAssertEqual(request.url?.query, step.query)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "apikey"), "sb_publishable_fixture")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), step.bearer.map { "Bearer \($0)" })
        if let expected = step.body {
            let body = try XCTUnwrap(request.httpBody)
            let actual = try JSONSerialization.jsonObject(with: body) as? NSDictionary
            XCTAssertEqual(actual, expected)
        }
        let response = try XCTUnwrap(HTTPURLResponse(
            url: try XCTUnwrap(request.url), statusCode: step.status, httpVersion: nil, headerFields: nil
        ))
        return (Data(step.response.utf8), response)
    }
}
