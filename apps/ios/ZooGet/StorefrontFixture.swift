#if DEBUG
import Foundation

enum StorefrontFixture {
    private static let process = ProcessInfo.processInfo
    private static let restockingCatalog = process.arguments.contains("--uitest-catalog-refresh")
    private static let staging = restockingCatalog || process.arguments.contains("--uitest-staging-auth")
    private static let enabled = staging || process.arguments.contains("--uitest-auth")
    private static let isolatedOrigin = URL(string: "https://\(process.environment["ZOOGET_TEST_DEFAULTS"] ?? UUID().uuidString).fixture.invalid")!
    private static let origin = staging ? URL(string: "https://ylmsejecbgavymaqscjt.supabase.co")! : isolatedOrigin
    private static let key = "sb_publishable_ui_test"
    @MainActor private static var didReadCatalog = false

    static var client: StorefrontClient? {
        guard enabled else { return nil }
        return StorefrontClient(baseURL: origin, key: key, transport: send)
    }

    @MainActor static var account: PhoneAccountModel? {
        guard enabled else { return nil }
        return PhoneAccountModel(
            client: PhoneAuthClient(baseURL: origin, key: key, stagingEmailOptIn: staging, transport: send),
            store: PhoneSessionStore(baseURL: isolatedOrigin)
        )
    }

    private static func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        guard let url = request.url else { throw URLError(.badURL) }
        let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let authenticated = request.value(forHTTPHeaderField: "Authorization") == "Bearer ui-test-access"
        let session = #"{"access_token":"ui-test-access","refresh_token":"ui-test-refresh","expires_in":3600,"user":{"id":"A5416653-5459-4809-A15C-ADCD058C23EF"}}"#
        let result: (Int, String)
        switch (url.path(), url.query()) {
        case ("/auth/v1/otp", nil) where body?["phone"] as? String == "+919876543210":
            result = (200, "{}")
        case ("/auth/v1/verify", nil) where body?["token"] as? String == "123456" && body?["phone"] as? String == "+919876543210":
            result = (200, session)
        case ("/auth/v1/token", "grant_type=password") where staging && body?["email"] as? String == "test@example.invalid" && body?["password"] as? String == "fixture-password":
            result = (200, session)
        case ("/auth/v1/token", "grant_type=refresh_token") where body?["refresh_token"] as? String == "ui-test-refresh":
            result = (200, session)
        case ("/auth/v1/logout", "scope=local") where authenticated:
            result = (204, "")
        case ("/rest/v1/rpc/storefront_catalog_v1", nil) where authenticated:
            result = (200, await catalogResponse())
        case ("/rest/v1/rpc/customer_orders_v2", nil) where authenticated:
            result = (200, "[]")
        default:
            result = (400, #"{"error_code":"invalid_credentials"}"#)
        }
        guard let response = HTTPURLResponse(url: url, statusCode: result.0, httpVersion: nil, headerFields: nil) else {
            throw URLError(.badServerResponse)
        }
        return (Data(result.1.utf8), response)
    }

    @MainActor private static func catalogResponse() -> String {
        if restockingCatalog, !didReadCatalog {
            didReadCatalog = true
            return "[]"
        }
        return #"[{"id":"tomatoes","name_en":"Tomatoes","name_ta":"தக்காளி","pack_size":"500 g","price_paise":2800,"category":"produce"}]"#
    }
}
#endif
