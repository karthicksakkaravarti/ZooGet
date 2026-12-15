import Foundation
import XCTest
@testable import ZooGetDelivery

final class DeliveryActivityTests: XCTestCase {
    @MainActor
    func testActivityReportsAvailabilityPickupAndIssueWithoutDispatchOrHandoff() async throws {
        let fixture = try WorkspaceFixture()
        defer { fixture.cleanUp() }
        let model = fixture.model()
        await model.refresh()
        XCTAssertTrue(model.hasLoaded)
        XCTAssertEqual(model.activity?.isAvailable, false)
        XCTAssertTrue(model.newAssignmentIDs.isEmpty)
        XCTAssertTrue(model.canAcknowledgePickup(fixture.id))
        XCTAssertFalse(model.canSubmitHandoff(fixture.id))
        let entry = try XCTUnwrap(model.activity?.history.first)
        XCTAssertEqual(entry.reference, "#1A2B3C4D")
        XCTAssertEqual(entry.deliveredAt, ISO8601DateFormatter().date(from: "2026-12-12T06:00:00Z"))

        await model.setAvailable(true)
        XCTAssertEqual(model.activity?.isAvailable, true)
        XCTAssertNotNil(model.activity?.availabilityUpdatedAt)
        await model.setAvailable(true)
        await model.acknowledgePickup(fixture.id)
        XCTAssertTrue(model.activity?.pickedUpIDs.contains(fixture.id) == true)
        XCTAssertFalse(model.canAcknowledgePickup(fixture.id))
        XCTAssertFalse(model.canSubmitHandoff(fixture.id))
        await model.acknowledgePickup(fixture.id)
        await model.reportIssue(fixture.id, category: .pickupDelay)
        await model.reportIssue(fixture.id, category: .pickupDelay)
        XCTAssertEqual(model.activity?.reportedIssues[fixture.id], [.pickupDelay])
        XCTAssertEqual(fixture.requests.map(\.endpoint), [
            "staging_set_rider_availability_v1", "staging_acknowledge_pickup_v1", "staging_report_delivery_issue_v1"
        ])
        XCTAssertEqual(Set(fixture.requests.map(\.key)).count, 3)
        XCTAssertNil(model.pendingActivity)
        XCTAssertEqual(model.orders.first?.status, .packed)
    }

    @MainActor
    func testRetryAfterRelaunchReusesRequestAndDeduplicatesLostResponse() async throws {
        let fixture = try WorkspaceFixture()
        defer { fixture.cleanUp() }
        let first = fixture.model()
        await first.refresh()
        fixture.failBeforeCommit = true
        await first.reportIssue(fixture.id, category: .vehicleIssue)
        let pending = try XCTUnwrap(first.pendingActivity)
        XCTAssertEqual(pending.category, .vehicleIssue)
        XCTAssertEqual(first.activityFailure, .requestFailed)
        XCTAssertNil(first.activity)
        let stored = try XCTUnwrap(fixture.defaults.persistentDomain(forName: fixture.suite))
        XCTAssertEqual(stored.count, 1)
        let saved = try XCTUnwrap(stored.values.first as? Data)
        let persisted = String(decoding: saved, as: UTF8.self)
        for forbidden in ["rider-token", "Market Street", "delivery_address", "history", "customer", "pin"] {
            XCTAssertFalse(persisted.contains(forbidden))
        }

        let restored = fixture.model()
        XCTAssertEqual(restored.pendingActivity, pending)
        await restored.retryActivity()
        XCTAssertNil(restored.pendingActivity)
        XCTAssertEqual(fixture.requests.map(\.key), [pending.requestID, pending.requestID])
        XCTAssertEqual(restored.activity?.reportedIssues[fixture.id], [.vehicleIssue])

        fixture.failAfterCommit = true
        await restored.acknowledgePickup(fixture.id)
        XCTAssertNotNil(restored.pendingActivity)
        await restored.retryActivity()
        XCTAssertNil(restored.pendingActivity)
        XCTAssertTrue(restored.activity?.pickedUpIDs.contains(fixture.id) == true)
        XCTAssertEqual(fixture.requests.count, 3, "A committed pickup should be recovered by reading the workspace")
    }

    @MainActor
    func testAssignmentNotificationsTrackChangesAndReassignmentInvalidatesPendingWrite() async throws {
        let fixture = try WorkspaceFixture()
        defer { fixture.cleanUp() }
        fixture.assigned = false
        let model = fixture.model()
        await model.refresh()
        fixture.assigned = true
        await model.refresh()
        XCTAssertEqual(model.newAssignmentIDs, [fixture.id])
        model.dismissAssignmentAlerts()
        await model.refresh()
        XCTAssertTrue(model.newAssignmentIDs.isEmpty)
        fixture.failBeforeCommit = true
        await model.acknowledgePickup(fixture.id)
        XCTAssertNotNil(model.pendingActivity)
        fixture.revision = String(repeating: "b", count: 32)
        await model.retryActivity()
        XCTAssertNil(model.pendingActivity)
        XCTAssertEqual(fixture.requests.count, 1)
        XCTAssertTrue(model.canAcknowledgePickup(fixture.id))
        fixture.assigned = false
        await model.refresh()
        XCTAssertTrue(model.orders.isEmpty)
        XCTAssertTrue(model.newAssignmentIDs.isEmpty)
        XCTAssertFalse(model.canReportIssue(fixture.id))
        await model.reportIssue(fixture.id, category: .addressIssue)
        XCTAssertEqual(fixture.requests.count, 1)
    }

    @MainActor
    func testWorkspaceHoldAllowsIssueAndDenialClearsCustomerData() async throws {
        let fixture = try WorkspaceFixture()
        defer { fixture.cleanUp() }
        fixture.status = "out_for_delivery"
        fixture.held = true
        let model = fixture.model()
        await model.refresh()
        XCTAssertTrue(model.isDeliveryHeld(fixture.id))
        XCTAssertFalse(model.canAcknowledgePickup(fixture.id))
        XCTAssertFalse(model.canSubmitHandoff(fixture.id))
        XCTAssertTrue(model.canReportIssue(fixture.id))
        await model.reportIssue(fixture.id, category: .safetyConcern)
        XCTAssertEqual(model.activity?.reportedIssues[fixture.id], [.safetyConcern])
        fixture.denyActivity = true
        await model.refresh()
        XCTAssertNil(model.activity)
        XCTAssertTrue(model.orders.isEmpty)
        XCTAssertFalse(model.hasLoaded)
        XCTAssertFalse(model.canReportIssue(fixture.id))
        XCTAssertFalse(model.canSubmitHandoff(fixture.id))
        XCTAssertEqual(model.refreshFailure, .forbidden)
    }

    @MainActor
    func testForbiddenHandoffRemovesEveryDestinationUntilBothReadsAuthorizeAccess() async throws {
        let fixture = try WorkspaceFixture()
        defer { fixture.cleanUp() }
        fixture.status = "out_for_delivery"
        fixture.assigned = false
        let model = fixture.model()
        await model.refresh()
        let other = UUID()
        fixture.secondOrder = other
        fixture.assigned = true
        await model.refresh()
        XCTAssertEqual(model.orders.compactMap(\.deliveryAddress).count, 2)
        XCTAssertEqual(model.newAssignmentIDs, [fixture.id, other])
        XCTAssertTrue(model.canSubmitHandoff(other))

        fixture.handoffFailure = 400 // Domain denial from advance_order_fulfillment_v1.
        await model.confirm(fixture.id, pin: "041592")
        XCTAssertEqual(model.refreshFailure, .forbidden)
        XCTAssertTrue(model.orders.isEmpty)
        XCTAssertTrue(model.newAssignmentIDs.isEmpty)
        XCTAssertNil(model.notice)
        XCTAssertNil(model.pending)
        XCTAssertNil(model.activity)
        XCTAssertFalse(model.hasLoaded)
        XCTAssertFalse(model.canSubmitHandoff(other))
        XCTAssertFalse(model.canReportIssue(other))
        await model.confirm(other, pin: "041592")
        XCTAssertEqual(fixture.handoffs.count, 1)

        // The old queue can still answer while the session-aware read is down.
        fixture.workspaceOffline = true
        await model.refresh()
        XCTAssertEqual(model.refreshFailure, .forbidden)
        XCTAssertTrue(model.orders.isEmpty)
        XCTAssertFalse(model.canSubmitHandoff(other))
        fixture.workspaceOffline = false
        await model.refresh()
        XCTAssertNil(model.refreshFailure)
        XCTAssertTrue(model.canSubmitHandoff(other))
    }

    @MainActor
    func testExpiredHandoffCannotReplayAfterRelaunchUntilAccessIsVerified() async throws {
        let fixture = try WorkspaceFixture()
        defer { fixture.cleanUp() }
        fixture.status = "out_for_delivery"
        let model = fixture.model()
        await model.refresh()
        fixture.handoffFailure = 401
        await model.confirm(fixture.id, pin: "041592")
        let originalID = try XCTUnwrap(model.pending?.requestID)
        XCTAssertEqual(model.refreshFailure, .sessionExpired)
        XCTAssertTrue(model.orders.isEmpty)
        XCTAssertNil(model.activity)
        XCTAssertFalse(model.canSubmitHandoff(fixture.id))
        await model.confirm(fixture.id, pin: "041592")
        XCTAssertEqual(fixture.handoffs, [originalID])

        fixture.handoffFailure = nil
        fixture.workspaceOffline = true
        let restored = fixture.model()
        await restored.confirm(fixture.id, pin: "041592")
        XCTAssertTrue(restored.orders.isEmpty)
        XCTAssertFalse(restored.canSubmitHandoff(fixture.id))
        XCTAssertEqual(fixture.handoffs, [originalID])
        fixture.workspaceOffline = false
        await restored.refresh()
        XCTAssertTrue(restored.canSubmitHandoff(fixture.id))
        await restored.confirm(fixture.id, pin: "041592")
        XCTAssertEqual(fixture.handoffs, [originalID, originalID])
        XCTAssertNil(restored.pending)
        XCTAssertTrue(restored.orders.isEmpty)
    }

    @MainActor
    func testStaleOrMalformedWorkspaceCannotPermitChanges() async throws {
        let fixture = try WorkspaceFixture()
        defer { fixture.cleanUp() }
        let model = fixture.model()
        fixture.mismatch = true
        await model.refresh()
        XCTAssertTrue(model.orders.isEmpty)
        XCTAssertEqual(model.activityFailure, .staleOrder)
        fixture.mismatch = false
        fixture.revision = "invalid-revision"
        await model.refresh()
        XCTAssertNil(model.activity)
        XCTAssertEqual(model.activityFailure, .requestFailed)
        XCTAssertFalse(model.canAcknowledgePickup(fixture.id))
        await model.setAvailable(true)
        XCTAssertTrue(fixture.requests.isEmpty)

        fixture.revision = String(repeating: "a", count: 32)
        fixture.reference = "12 Market Street"
        await model.refresh()
        XCTAssertNil(model.activity)
        XCTAssertEqual(model.activityFailure, .requestFailed)
    }

    @MainActor
    func testSignedOutSessionCannotWriteAndPaidBuildNeverUsesStagingActivity() async throws {
        let fixture = try WorkspaceFixture()
        defer { fixture.cleanUp() }
        fixture.status = "out_for_delivery"
        let model = fixture.model()
        await model.refresh()
        XCTAssertTrue(model.canSubmitHandoff(fixture.id))
        await model.account.signOut()
        XCTAssertTrue(model.orders.isEmpty)
        XCTAssertNil(model.activity)
        XCTAssertFalse(model.canSubmitHandoff(fixture.id))
        await model.confirm(fixture.id, pin: "041592")
        XCTAssertTrue(fixture.handoffs.isEmpty)
        await model.setAvailable(true)
        await model.reportIssue(fixture.id, category: .addressIssue)
        XCTAssertTrue(fixture.requests.isEmpty)
        XCTAssertFalse(model.canAcknowledgePickup(fixture.id))

        let pilot = try XCTUnwrap(URL(string: "https://abcdefghijklmnopqrst.supabase.co"))
        let client = DeliveryClient(baseURL: pilot, key: "sb_publishable_test", stagingEmailOptIn: false,
                                    paidPilotOptIn: true, pilotProjectURL: pilot.absoluteString) { _ in
            XCTFail("Staging workspace attempted in the paid environment")
            throw URLError(.badURL)
        }
        do {
            _ = try await client.activity(accessToken: "paid")
            XCTFail("Paid build read trial activity")
        } catch let failure as DeliveryClient.Failure {
            XCTAssertEqual(failure, .invalidRequest)
        }
        do {
            try await client.submit(DeliveryActivityChange(.availability(true)), accessToken: "paid")
            XCTFail("Paid build wrote trial availability")
        } catch let failure as DeliveryClient.Failure {
            XCTAssertEqual(failure, .invalidRequest)
        }
    }
}

private final class WorkspaceFixture {
    let id = UUID()
    let rider = UUID()
    let suite = "ZooGetDeliveryTests.\(UUID())"
    let defaults: UserDefaults
    private let store: PhoneSessionStore
    private let origin = URL(string: DeliveryClient.stagingOrigin)!
    var requests: [(endpoint: String, key: UUID)] = []
    var revision = String(repeating: "a", count: 32)
    var status = "packed"
    var assigned = true
    var secondOrder: UUID?
    var handoffFailure: Int?
    var handoffs: [UUID] = []
    var workspaceOffline = false
    var held = false
    var failBeforeCommit = false
    var failAfterCommit = false
    var denyActivity = false
    var mismatch = false
    var reference = "1A2B3C4D"
    private var available = false
    private var pickedUp = false
    private var issue: DeliveryIssueCategory?

    init() throws {
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        store = PhoneSessionStore(baseURL: origin, service: suite)
        try store.save(PhoneSession(phone: "", accessToken: "rider-token", refreshToken: "refresh-token",
                                    expiresAt: .now.addingTimeInterval(3600), email: "rider@example.invalid", userID: rider))
    }

    func cleanUp() {
        defaults.removePersistentDomain(forName: suite)
        try? store.clear()
    }

    @MainActor
    func model() -> DeliveryWorkModel {
        let client = DeliveryClient(baseURL: origin, key: "sb_publishable_test", transport: respond)
        let account = PhoneAccountModel(client: client.authClient()!, store: store, defaults: defaults)
        return DeliveryWorkModel(client: client, account: account, ownerID: rider, defaults: defaults)
    }

    private func respond(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let url = try XCTUnwrap(request.url)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer rider-token")
        if url.lastPathComponent == "logout" {
            return (Data(), try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 204, httpVersion: nil, headerFields: nil)))
        }
        XCTAssertEqual(request.httpMethod, "POST")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        let time = "2026-12-12T07:00:00.123456+00:00"
        let orderIDs = assigned ? [id, secondOrder].compactMap { $0 } : []
        let output: String
        switch url.lastPathComponent {
        case "hub_fulfillment_v1":
            let orders = orderIDs.map { id in
            """
            {"order_id":"\(id)","rider_id":"\(rider)","status":"\(status)","is_test_order":true,
             "created_at":"2026-12-12T06:56:00Z","updated_at":"\(time)","subtotal_paise":4500,
             "latitude":9.37,"longitude":78.83,"delivery_address":{"address_line":"12 Market Street","landmark":"Clock tower"},
             "allowed_actions":["deliver"],"items":[{"product_id":"\(UUID())","name_en":"Rice","name_ta":"அரிசி",
             "quantity":1,"unit_price_paise":4500}]}
            """
            }.joined(separator: ",")
            output = "{\"roles\":[\"rider\"],\"orders\":[\(orders)]}"
        case "staging_delivery_workspace_v1":
            XCTAssertTrue(body.isEmpty)
            if workspaceOffline { throw URLError(.notConnectedToInternet) }
            if denyActivity {
                return (Data(), try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 403, httpVersion: nil, headerFields: nil)))
            }
            let issues = issue.map { "{\"category\":\"\($0.rawValue)\",\"reported_at\":\"\(time)\"}" } ?? ""
            let stamp = "\"\(time)\""
            let assignments = orderIDs.map { id in
            """
            {"order_id":"\(id)","revision":"\(revision)","status":"\(status)","updated_at":"\(mismatch ? "2026-12-12T07:01:00Z" : time)",
             "on_hold":\(held),"picked_up_at":\(pickedUp ? stamp : "null"),"issues":[\(issues)]}
            """
            }.joined(separator: ",")
            output = """
            {"available":\(available),"availability_updated_at":\(available ? stamp : "null"),
             "assignments":[\(assignments)],"history":[{"order_reference":"\(reference)","delivered_at":"2026-12-12T06:00:00Z"}]}
            """
        case "advance_order_fulfillment_v1":
            handoffs.append(try XCTUnwrap((body["p_request_id"] as? String).flatMap(UUID.init(uuidString:))))
            XCTAssertEqual(body["p_order_id"] as? String, id.uuidString.lowercased())
            if let handoffFailure {
                let failure = Data(#"{"code":"P0001","message":"forbidden"}"#.utf8)
                let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: handoffFailure, httpVersion: nil, headerFields: nil))
                return (failure, response)
            }
            assigned = false
            output = """
            [{"order_id":"\(id)","rider_id":"\(rider)","status":"delivered","updated_at":"\(time)","error_code":null}]
            """
        case "staging_set_rider_availability_v1", "staging_acknowledge_pickup_v1", "staging_report_delivery_issue_v1":
            let key = try XCTUnwrap((body["p_request_id"] as? String).flatMap(UUID.init(uuidString:)))
            requests.append((url.lastPathComponent, key))
            if failBeforeCommit {
                failBeforeCommit = false
                throw URLError(.timedOut)
            }
            if url.lastPathComponent == "staging_set_rider_availability_v1" {
                XCTAssertEqual(Set(body.keys), ["p_available", "p_request_id"])
                available = try XCTUnwrap(body["p_available"] as? Bool)
            } else {
                XCTAssertEqual(body["p_revision"] as? String, revision)
                XCTAssertEqual(body["p_order_id"] as? String, id.uuidString.lowercased())
                if url.lastPathComponent == "staging_acknowledge_pickup_v1" {
                    XCTAssertEqual(Set(body.keys), ["p_order_id", "p_revision", "p_request_id"])
                    pickedUp = true
                } else {
                    XCTAssertEqual(Set(body.keys), ["p_order_id", "p_revision", "p_request_id", "p_category"])
                    issue = try XCTUnwrap((body["p_category"] as? String).flatMap(DeliveryIssueCategory.init(rawValue:)))
                }
            }
            if failAfterCommit {
                failAfterCommit = false
                throw URLError(.timedOut)
            }
            output = #"{"ok":true}"#
        default:
            XCTFail("Unexpected endpoint: \(url.lastPathComponent)")
            throw URLError(.badURL)
        }
        return (Data(output.utf8), try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
    }
}
