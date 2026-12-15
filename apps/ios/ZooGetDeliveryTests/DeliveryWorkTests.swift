import Foundation
import XCTest
@testable import ZooGetDelivery

final class DeliveryWorkTests: XCTestCase {
    @MainActor
    func testInterruptedHandoffUsesItsOriginalRequestAfterRelaunch() async throws {
        let origin = try XCTUnwrap(URL(string: DeliveryClient.stagingOrigin))
        let key = "sb_publishable_test"
        let riderID = UUID()
        let orderID = UUID()
        let suite = "ZooGetDeliveryTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let store = PhoneSessionStore(baseURL: origin, service: suite + ".rider")
        let otherStore = PhoneSessionStore(baseURL: origin, service: suite + ".customer")
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? store.clear()
        }
        try store.save(PhoneSession(
            phone: "", accessToken: "rider-token", refreshToken: "refresh-token",
            expiresAt: Date().addingTimeInterval(3600), email: "rider@example.invalid", userID: riderID
        ))
        XCTAssertNil(try otherStore.load())
        let auth = PhoneAuthClient(baseURL: origin, key: key, stagingEmailOptIn: true)
        let account = PhoneAccountModel(client: auth, store: store)
        await account.restoreSession()

        var attempts: [String] = []
        let client = DeliveryClient(baseURL: origin, key: key) { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer rider-token")
            let body: String
            switch url.lastPathComponent {
            case "hub_fulfillment_v1":
                body = """
                {"roles":["rider"],"orders":[{
                  "order_id":"\(orderID)","rider_id":"\(riderID)","status":"out_for_delivery",
                  "created_at":"2026-12-11T11:20:40Z","updated_at":"2026-12-11T12:03:20Z","subtotal_paise":4500,
                  "latitude":9.37,"longitude":78.83,"allowed_actions":["deliver"],"is_test_order":true,
                  "items":[{"product_id":"\(UUID())","name_en":"Rice","name_ta":"அரிசி","quantity":1,"unit_price_paise":4500}]
                }]}
                """
            case "staging_delivery_workspace_v1":
                let assigned = """
                {"order_id":"\(orderID)","status":"out_for_delivery","revision":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
                 "updated_at":"2026-12-11T12:03:20Z","on_hold":false,"picked_up_at":null,"issues":[]}
                """
                body = """
                {"available":false,"availability_updated_at":null,
                 "assignments":[\(attempts.count < 2 ? assigned : "")],"history":[]}
                """
            case "advance_order_fulfillment_v1":
                let fields = try JSONDecoder().decode([String: String].self, from: XCTUnwrap(request.httpBody))
                XCTAssertEqual(fields["p_delivery_pin"], "041592")
                attempts.append(try XCTUnwrap(fields["p_request_id"]))
                if attempts.count == 1 { throw URLError(.timedOut) }
                body = """
                [{"order_id":"\(orderID)","rider_id":"\(riderID)","status":"delivered",
                  "updated_at":"2026-12-11T12:04:20Z","error_code":null}]
                """
            default:
                XCTFail("Unexpected endpoint")
                throw URLError(.badURL)
            }
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (Data(body.utf8), response)
        }

        let first = DeliveryWorkModel(client: client, account: account, ownerID: riderID, defaults: defaults)
        await first.refresh()
        XCTAssertEqual(first.orders.map(\.id), [orderID])
        await first.confirm(orderID, pin: "041592")
        let attempt = try XCTUnwrap(first.pending?.requestID)

        let restored = DeliveryWorkModel(client: client, account: account, ownerID: riderID, defaults: defaults)
        XCTAssertEqual(restored.pending?.requestID, attempt)
        XCTAssertTrue(restored.orders.isEmpty)
        await restored.confirm(orderID, pin: "041592")
        XCTAssertEqual(attempts, [attempt.uuidString.lowercased(), attempt.uuidString.lowercased()])
        XCTAssertNil(restored.pending)
        guard case let .finished(confirmedID) = restored.notice else {
            return XCTFail("Retry did not resolve the saved handoff")
        }
        XCTAssertEqual(confirmedID, orderID)
    }

    @MainActor
    func testPaidRecallBlocksPendingRetryUntilTheQueueConfirmsTheAssignmentAgain() async throws {
        try await verifyPaidHoldBlocksPendingRetry(lotDateHold: false)
    }

    @MainActor
    func testPaidDateHoldBlocksPendingRetryUntilTheQueueConfirmsTheAssignmentAgain() async throws {
        try await verifyPaidHoldBlocksPendingRetry(lotDateHold: true)
    }

    @MainActor
    private func verifyPaidHoldBlocksPendingRetry(lotDateHold: Bool) async throws {
        let origin = try XCTUnwrap(URL(string: "https://abcdefghijklmnopqrst.supabase.co"))
        let riderID = UUID()
        let orderID = UUID()
        let suite = "ZooGetDeliveryTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let store = PhoneSessionStore(baseURL: origin, service: suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? store.clear()
        }
        try store.save(PhoneSession(phone: "+919876543210", accessToken: "paid-rider", refreshToken: "refresh",
                                    expiresAt: Date().addingTimeInterval(3600), userID: riderID))
        var isHeld = false
        var isAssigned = true
        var attempts: [String] = []
        let holdField = lotDateHold ? "lot_date_hold" : "recall_hold"
        let client = DeliveryClient(baseURL: origin, key: "sb_publishable_test", stagingEmailOptIn: false,
                                    paidPilotOptIn: true, pilotProjectURL: origin.absoluteString) { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer paid-rider")
            switch url.lastPathComponent {
            case "hub_pilot_fulfillment_v1":
                let row = """
                    {"order_id":"\(orderID)","rider_id":"\(riderID)","status":"out_for_delivery",
                     "created_at":"2026-12-11T11:20:40Z","updated_at":"2026-12-11T12:03:20Z","subtotal_paise":4500,
                     "latitude":9.37,"longitude":78.83,"allowed_actions":["deliver"],"is_test_order":false,
                     "is_paid_pilot_order":true,"\(holdField)":\(isHeld),
                     "items":[{"product_id":"\(UUID())","name_en":"Rice","name_ta":"அரிசி","quantity":1,"unit_price_paise":4500}]}
                    """
                let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
                let queue = "{\"roles\":[\"rider\"],\"orders\":[\(isAssigned ? row : "")]}"
                return (Data(queue.utf8), response)
            case "advance_order_fulfillment_v1":
                let fields = try JSONDecoder().decode([String: String].self, from: XCTUnwrap(request.httpBody))
                XCTAssertEqual(fields["p_order_id"], orderID.uuidString.lowercased())
                XCTAssertEqual(fields["p_delivery_pin"], "041592")
                attempts.append(try XCTUnwrap(fields["p_request_id"]))
                if attempts.count == 1 {
                    if lotDateHold {
                        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
                        let result = """
                            [{"order_id":"\(orderID)","rider_id":"\(riderID)","status":"out_for_delivery",
                              "updated_at":"2026-12-11T12:03:20Z","error_code":"lot_date_hold"}]
                            """
                        return (Data(result.utf8), response)
                    }
                    let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 400, httpVersion: nil, headerFields: nil))
                    return (Data(#"{"code":"P0001","message":"product_recall_hold"}"#.utf8), response)
                }
                throw URLError(.timedOut)
            default:
                XCTFail("Unexpected endpoint")
                throw URLError(.badURL)
            }
        }
        let account = PhoneAccountModel(client: try XCTUnwrap(client.authClient()), store: store)
        let first = DeliveryWorkModel(client: client, account: account, ownerID: riderID, defaults: defaults)
        await first.refresh()
        XCTAssertEqual(first.orders.map(\.id), [orderID])
        await first.confirm(orderID, pin: "041592")
        let attempt = try XCTUnwrap(first.pending?.requestID)
        XCTAssertTrue(lotDateHold ? first.isLotDateHeld(orderID) : first.isRecallHeld(orderID))
        XCTAssertFalse(first.canSubmitHandoff(orderID))

        let restored = DeliveryWorkModel(client: client, account: account, ownerID: riderID, defaults: defaults)
        XCTAssertEqual(restored.pending?.requestID, attempt)
        XCTAssertTrue(lotDateHold ? restored.isLotDateHeld(orderID) : restored.isRecallHeld(orderID))
        await restored.confirm(orderID, pin: "041592")
        isHeld = true
        await restored.refresh()
        await restored.confirm(orderID, pin: "041592")
        XCTAssertEqual(attempts, [attempt.uuidString.lowercased()])

        isHeld = false
        await restored.refresh()
        XCTAssertTrue(restored.canSubmitHandoff(orderID))
        await restored.confirm(orderID, pin: "041592")
        XCTAssertEqual(attempts, Array(repeating: attempt.uuidString.lowercased(), count: 2))

        isAssigned = false
        await restored.refresh()
        XCTAssertNil(restored.pending)
        guard case let .assignmentEnded(endedID) = restored.notice else {
            return XCTFail("Missing assignment was not reconciled")
        }
        XCTAssertEqual(endedID, orderID)
        await restored.confirm(orderID, pin: "041592")
        XCTAssertEqual(attempts.count, 2)
    }
}
