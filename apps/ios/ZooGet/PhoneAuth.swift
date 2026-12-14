import Foundation

struct PhoneSession: Codable {
    let phone: String
    let accessToken: String
    let refreshToken: String
    let expiresAt: Date
    var email: String? = nil
    var userID: UUID? = nil

    var needsRefresh: Bool { expiresAt.timeIntervalSinceNow <= 60 }
    var ownerID: String { (userID ?? tokenUserID)?.uuidString.lowercased() ?? phone }

    private var tokenUserID: UUID? {
        guard let payload = accessToken.split(separator: ".").dropFirst().first else { return nil }
        var base64 = payload.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        struct Claims: Decodable { let sub: UUID }
        guard let data = Data(base64Encoded: base64) else { return nil }
        return (try? JSONDecoder().decode(Claims.self, from: data))?.sub
    }
}

struct PhoneAuthClient {
    typealias Transport = (URLRequest) async throws -> (Data, URLResponse)

    enum Failure: Error, Equatable {
        case invalidResponse, invalidSession, rateLimited, codeExpired, unavailable, requestFailed
    }

    let baseURL: URL
    private let key: String
    let allowsStagingEmailSignIn: Bool
    private let allowsAccountCreation: Bool
    private let transport: Transport

    init(
        baseURL: URL,
        key: String,
        stagingEmailOptIn: Bool = Bundle.main.object(forInfoDictionaryKey: "ZooGetStagingEmailSignIn") as? String == "1",
        allowsAccountCreation: Bool = true,
        transport: @escaping Transport = { try await ZooGetHTTPTransport.session.data(for: $0) }
    ) {
        self.baseURL = baseURL
        self.key = key
        allowsStagingEmailSignIn = stagingEmailOptIn && baseURL.absoluteString == "https://ylmsejecbgavymaqscjt.supabase.co"
        self.allowsAccountCreation = allowsAccountCreation
        self.transport = transport
    }

    static func indianPhoneNumber(_ input: String) -> String? {
        let compact = String(input.filter { !$0.isWhitespace && $0 != "-" })
        let national = compact.hasPrefix("+91") ? String(compact.dropFirst(3)) : compact
        guard national.utf8.count == 10, let first = national.utf8.first, (54...57).contains(first),
              national.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return "+91" + national
    }

    static func isValidCode(_ code: String) -> Bool {
        code.utf8.count == 6 && code.utf8.allSatisfy { (48...57).contains($0) }
    }

    func requestCode(for phone: String) async throws {
        struct Body: Encodable {
            let phone: String
            let create_user: Bool
        }
        _ = try await post("otp", body: Body(phone: phone, create_user: allowsAccountCreation))
    }

    func verifyCode(_ code: String, for phone: String) async throws -> PhoneSession {
        let data = try await post("verify", body: ["phone": phone, "token": code, "type": "sms"])
        return try decodeSession(data, phone: phone)
    }

    func signInWithStagingEmail(_ email: String, password: String) async throws -> PhoneSession {
        guard allowsStagingEmailSignIn else { throw Failure.unavailable }
        let data = try await post(
            "token", query: URLQueryItem(name: "grant_type", value: "password"),
            body: ["email": email, "password": password]
        )
        return try decodeSession(data, phone: "", email: email)
    }

    func refresh(_ session: PhoneSession) async throws -> PhoneSession {
        let data = try await post(
            "token",
            query: URLQueryItem(name: "grant_type", value: "refresh_token"),
            body: ["refresh_token": session.refreshToken]
        )
        return try decodeSession(data, phone: session.phone, email: session.email, userID: session.userID)
    }

    func signOut(_ session: PhoneSession) async throws {
        do {
            _ = try await post(
                "logout",
                query: URLQueryItem(name: "scope", value: "local"),
                body: nil as [String: String]?,
                bearer: session.accessToken
            )
        } catch Failure.invalidSession {
            // The backend has already rejected this session.
        }
    }

    private func post<Body: Encodable>(
        _ path: String, query: URLQueryItem? = nil, body: Body?, bearer: String? = nil
    ) async throws -> Data {
        let endpoint = baseURL.appending(path: "auth/v1").appending(path: path)
        var url = URLRequest(url: query.map { endpoint.appending(queryItems: [$0]) } ?? endpoint, timeoutInterval: 12)
        url.httpMethod = "POST"
        url.cachePolicy = .reloadIgnoringLocalCacheData
        url.setValue(key, forHTTPHeaderField: "apikey")
        url.setValue("2024-01-01", forHTTPHeaderField: "X-Supabase-API-Version")
        if let bearer { url.setValue("Bearer " + bearer, forHTTPHeaderField: "Authorization") }
        if let body {
            url.setValue("application/json", forHTTPHeaderField: "Content-Type")
            url.httpBody = try JSONEncoder().encode(body)
        }

        let (data, response) = try await transport(url)
        guard let http = response as? HTTPURLResponse else { throw Failure.invalidResponse }
        if (200..<300).contains(http.statusCode) { return data }

        let code = (try? JSONDecoder().decode(ErrorBody.self, from: data))?.code
        if http.statusCode == 429 || code == "over_sms_send_rate_limit" { throw Failure.rateLimited }
        if code == "otp_expired" { throw Failure.codeExpired }
        if code == "phone_provider_disabled" { throw Failure.unavailable }
        let invalidSessionCodes = [
            "invalid_credentials", "invalid_grant", "refresh_token_not_found", "refresh_token_already_used",
            "session_not_found", "session_expired", "user_not_found", "user_banned"
        ]
        if path == "token", invalidSessionCodes.contains(code ?? "") {
            throw Failure.invalidSession
        }
        if path == "logout", [401, 403, 404].contains(http.statusCode) {
            throw Failure.invalidSession
        }
        throw Failure.requestFailed
    }

    private struct ErrorBody: Decodable {
        let code: String?

        // Older Auth responses use an integer for the code and a string for error_code.
        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            code = (try? values.decode(String.self, forKey: .error_code))
                ?? (try? values.decode(String.self, forKey: .code))
                ?? (try? values.decode(String.self, forKey: .error))
        }

        private enum CodingKeys: String, CodingKey { case error_code, code, error }
    }

    private func decodeSession(_ data: Data, phone: String, email: String? = nil, userID: UUID? = nil) throws -> PhoneSession {
        struct Response: Decodable {
            struct User: Decodable { let id: UUID }
            let access_token: String
            let refresh_token: String
            let token_type: String?
            let expires_in: TimeInterval
            let user: User?
        }
        let response = try JSONDecoder().decode(Response.self, from: data)
        guard (response.token_type?.lowercased() ?? "bearer") == "bearer", !response.access_token.isEmpty,
              !response.refresh_token.isEmpty, response.expires_in.isFinite, response.expires_in > 0 else {
            throw Failure.invalidResponse
        }
        let session = PhoneSession(
            phone: phone,
            accessToken: response.access_token,
            refreshToken: response.refresh_token,
            expiresAt: Date().addingTimeInterval(response.expires_in),
            email: email,
            userID: response.user?.id ?? userID
        )
        guard !session.ownerID.isEmpty else { throw Failure.invalidResponse }
        guard userID == nil || session.userID == userID else { throw Failure.invalidSession }
        return session
    }
}
