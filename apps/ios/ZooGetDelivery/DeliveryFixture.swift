#if DEBUG && targetEnvironment(simulator)
import Foundation

/// A closed transport for XCUITest. Even unknown requests never leave the simulator.
actor DeliveryFixture {
    static let enabled = ProcessInfo.processInfo.arguments.contains("--uitest-rider")
    static let store = PhoneSessionStore(
        baseURL: URL(string: "https://delivery.invalid")!, service: "app.zooget.delivery.uitests"
    )
    static let client: DeliveryClient = {
        let fixture = DeliveryFixture()
        try? store.clear()
        if !ProcessInfo.processInfo.arguments.contains("--show-login") {
            try? store.save(PhoneSession(
                phone: "", accessToken: "fixture-rider", refreshToken: "fixture-refresh",
                expiresAt: Date().addingTimeInterval(3600), email: "rider@example.invalid", userID: rider
            ))
        }
        return DeliveryClient(baseURL: URL(string: DeliveryClient.stagingOrigin)!,
                              key: "sb_publishable_ui_test", transport: { try await fixture.send($0) })
    }()

    private static let rider = UUID()
    private let order = "B25801F3-AC1B-4A3B-B209-D2304FA91111"
    private let revision = "0123456789abcdef0123456789abcdef"
    private let now = Date()
    private let flags = ProcessInfo.processInfo.arguments
    private var available = false
    private var pickedUp = false
    private var issue: String?
    private var finished = false
    private var reads = 0
    private var workspaceReads = 0

    private func send(_ request: URLRequest) throws -> (Data, URLResponse) {
        guard let url = request.url, request.httpMethod == "POST" else { throw URLError(.badURL) }
        let parameters = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        let rider = Self.rider.uuidString
        let time = now.ISO8601Format()
        let packed = flags.contains("--packed")
        let status = packed ? "packed" : "out_for_delivery"
        let result: Any
        if url.path == "/auth/v1/token", parameters["email"] as? String == "rider@example.invalid",
           parameters["password"] as? String == "fixture" {
            result = ["access_token": "fixture-rider", "refresh_token": "fixture-refresh",
                      "expires_in": 3600, "user": ["id": rider]] as [String: Any]
        } else {
            guard request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-rider"
            else { throw URLError(.userAuthenticationRequired) }
            if url.lastPathComponent == "hub_fulfillment_v1" { reads += 1 }
            let visible = !finished && !flags.contains("--empty") && (!flags.contains("--incoming") || reads > 1)
            let active: [String: Any] = ["order_id": order, "status": status, "updated_at": time]
            switch url.lastPathComponent {
            case "logout":
                result = [String: String]()
            case "hub_fulfillment_v1":
                let line: [String: Any] = ["product_id": "061300C5-CD91-4749-A7F1-0AE4CAAA1736",
                    "name_en": "Ponni rice", "name_ta": "பொன்னி அரிசி", "quantity": 1, "unit_price_paise": 7900]
                let details: [String: Any] = ["rider_id": rider, "created_at": now.addingTimeInterval(-360).ISO8601Format(),
                    "is_test_order": true, "items": [line], "subtotal_paise": 7900,
                    "allowed_actions": packed ? [] : ["deliver"], "latitude": 9.37, "longitude": 78.83,
                    "delivery_address": ["address_line": "12 Example Street", "landmark": "Test gate"]]
                result = ["roles": ["rider"], "orders": visible ? [active.merging(details) { $1 }] : []] as [String: Any]
            case "staging_delivery_workspace_v1":
                workspaceReads += 1
                if flags.contains("--interrupted"), workspaceReads == 1 { throw URLError(.timedOut) }
                let metadata: [String: Any] = ["revision": revision, "on_hold": false,
                    "picked_up_at": pickedUp ? time as Any : NSNull(),
                    "issues": issue.map { [["category": $0, "reported_at": time]] } ?? []]
                var history = [["order_reference": "C2AE4481", "delivered_at": now.addingTimeInterval(-3600).ISO8601Format()]]
                if finished { history.insert(["order_reference": String(order.prefix(8)), "delivered_at": time], at: 0) }
                result = ["available": available, "availability_updated_at": time,
                          "assignments": visible ? [active.merging(metadata) { $1 }] : [],
                          "history": flags.contains("--empty") ? [] : history] as [String: Any]
            case "staging_set_rider_availability_v1":
                guard let value = parameters["p_available"] as? Bool else { throw URLError(.badURL) }
                available = value
                result = ["ok": true]
            case "staging_acknowledge_pickup_v1", "staging_report_delivery_issue_v1":
                guard visible, parameters["p_revision"] as? String == revision,
                      (parameters["p_order_id"] as? String)?.uppercased() == order else { throw URLError(.badURL) }
                if url.lastPathComponent == "staging_report_delivery_issue_v1" {
                    issue = parameters["p_category"] as? String
                } else { pickedUp = true }
                result = ["ok": true]
            case "advance_order_fulfillment_v1":
                guard visible, !packed, (parameters["p_order_id"] as? String)?.uppercased() == order,
                      parameters["p_action"] as? String == "deliver" else { throw URLError(.badURL) }
                finished = parameters["p_delivery_pin"] as? String == "041592"
                result = [["order_id": order, "rider_id": rider, "status": finished ? "delivered" : status,
                           "updated_at": time, "error_code": finished ? NSNull() : "pin_invalid" as Any] as [String: Any]]
            default:
                throw URLError(.unsupportedURL)
            }
        }
        return (try JSONSerialization.data(withJSONObject: result),
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}
#endif
