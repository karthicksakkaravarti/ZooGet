import Foundation
import XCTest
@testable import ZooGet

final class CustomerDeliveryTargetTests: XCTestCase {
    private let staging = URL(string: "https://ylmsejecbgavymaqscjt.supabase.co")!
    private let pilot = URL(string: "https://abcdefghijklmnopqrst.supabase.co")!
    private let key = "sb_publishable_fixture"
    private let id = UUID(uuidString: "BCA6C385-3077-421D-A49D-49C7D1477B0F")!

    private var order: String {
        """
        {"order_id":"\(id)","reservation_id":"D6D72018-AD51-42CD-BCEC-BED4956B9A57",
        "created_at":"2026-12-15T12:01:00.111111+00:00","status":"picking","subtotal_paise":5900,
        "items":[{"product_id":"484F9D79-03A1-4651-A952-6E91502F41D8","name_en":"Rice",
        "name_ta":"அரிசி","quantity":1,"unit_price_paise":5900}]}
        """
    }

    private func receipt(_ kind: String = "razorpay_test", extra: String = "") throws -> CustomerOrderReceipt {
        let pricing = kind == "razorpay_live"
            ? #","delivery_fee_paise":0,"additional_tax_paise":0,"included_tax_paise":0,"paid_total_paise":5900,"currency":"INR""#
            : ""
        let json = """
        \(order.dropLast()),"kind":"\(kind)","tickets":[],"processed_refund_paise":0,
        "pending_refund_paise":0,"failed_refund_paise":0\(pricing)\(extra)}
        """
        return try JSONDecoder().decode(CustomerOrderReceipt.self, from: Data(json.utf8))
    }

    private func target(
        mode: String = "razorpay_test", status: String = "picking",
        observed: String = "2026-12-15T12:04:00.123456Z", deadline: String = "2026-12-15T12:24:00.123456+00:00"
    ) -> String {
        """
        {"order_id":"\(id)","status":"\(status)","mode":"\(mode)","observed_at":"\(observed)","target_at":"\(deadline)"}
        """
    }

    private func response(_ request: URLRequest, _ body: String, status: Int = 200) throws -> (Data, URLResponse) {
        let url = try XCTUnwrap(request.url)
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
        return (Data(body.utf8), response)
    }

    func testOwnerRequestAndBoundedServerTimeAcrossPaymentModes() async throws {
        let current = try JSONDecoder().decode(CustomerOrder.self, from: Data(order.utf8))
        for kind in ["sandbox", "razorpay_test", "razorpay_live"] {
            let live = kind == "razorpay_live"
            let base = live ? pilot : staging
            let client = StorefrontClient(
                baseURL: base, key: key, stagingOrderAftercareOptIn: !live,
                pilotQuoteProjectURL: live ? base.absoluteString : nil, pilotOrderAftercareOptIn: live
            ) { request in
                XCTAssertEqual(request.url?.host, base.host)
                XCTAssertEqual(request.url?.path, "/rest/v1/rpc/customer_delivery_target_v1")
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer owner")
                XCTAssertEqual(request.value(forHTTPHeaderField: "apikey"), self.key)
                let body = try JSONDecoder().decode([String: UUID].self, from: XCTUnwrap(request.httpBody))
                XCTAssertEqual(body, ["p_order_id": self.id])
                return try self.response(request, self.target(mode: kind))
            }
            let result = try await client.deliveryTarget(for: current, receipt: receipt(kind), accessToken: "owner")
            let value = try XCTUnwrap(result)
            XCTAssertEqual(value.mode.rawValue, kind)
            XCTAssertEqual(value.targetAt.timeIntervalSince(value.observedAt), 1200, accuracy: 0.000001)
            XCTAssertFalse(value.isDelayed)
            let english = value.time(value.targetAt, language: .english)
            XCTAssertTrue(english.contains("5:54"))
            XCTAssertTrue(english.uppercased().contains("PM"))
            XCTAssertTrue(english.hasSuffix("IST"))
            XCTAssertTrue(value.time(value.targetAt, language: .tamil).hasSuffix("IST"))
        }
    }

    func testOnlyTheServerObservationDeterminesDelayIncludingLateCaptureAndExactEquality() throws {
        for status in ["confirmed", "picking", "packed", "out_for_delivery"] {
            let same = target(status: status, deadline: "2026-12-15T17:34:00.123456+05:30")
            let early = target(status: status, deadline: "2026-12-15T12:04:00.123455Z")
            let lateCapture = target(status: status, deadline: "2026-12-15T11:59:00Z")
            for (json, delayed) in [(same, false), (early, true), (lateCapture, true)] {
                let value = try JSONDecoder().decode(CustomerDeliveryTarget.self, from: Data(json.utf8))
                XCTAssertEqual(value.isDelayed, delayed)
            }
        }
    }

    func testRejectsClosedOrdersUnknownModesInvalidTimesAndExcessiveWindows() {
        for payload in [
            target(status: "delivered"), target(status: "cancelled"), target(status: "unknown"),
            target(mode: "production"), target(deadline: "2026-12-15T12:24:00.123457Z"),
            target(deadline: "2026-02-30T12:04:00Z"), target(deadline: "2026-12-15T12:04:00Z+05:30"),
            target(deadline: "2026-12-15T12:20:00"), target(observed: "2026-12-15T25:00:00Z"),
            target(deadline: "2026-12-15T12:04:00+23:00"), target(observed: "bad"), "{}"
        ] {
            XCTAssertThrowsError(try JSONDecoder().decode(CustomerDeliveryTarget.self, from: Data(payload.utf8)), payload)
        }
    }

    func testRejectsWrongOrderStaleStatusDifferentKindAndObservationsBeforeAcceptance() async throws {
        let current = try JSONDecoder().decode(CustomerOrder.self, from: Data(order.utf8))
        let proof = try receipt()
        for payload in [
            target().replacingOccurrences(of: id.uuidString, with: UUID().uuidString),
            target(status: "packed"), target(mode: "sandbox"), target(mode: "razorpay_live"),
            target(observed: "2026-12-15T12:00:00Z", deadline: "2026-12-15T12:10:00Z")
        ] {
            _ = try JSONDecoder().decode(CustomerDeliveryTarget.self, from: Data(payload.utf8))
            let client = StorefrontClient(baseURL: staging, key: key, stagingOrderAftercareOptIn: true) { request in
                try self.response(request, payload)
            }
            do {
                _ = try await client.deliveryTarget(for: current, receipt: proof, accessToken: "owner")
                XCTFail("Accepted conflicting delivery evidence")
            } catch {}
        }
    }

    func testNoRequestWithoutMatchingOwnerConfigurationAndClearReceipt() async throws {
        let current = try JSONDecoder().decode(CustomerOrder.self, from: Data(order.utf8))
        let blockedTransport: PhoneAuthClient.Transport = { _ in
            XCTFail("This combination must never request a target")
            throw URLError(.badURL)
        }
        let client = StorefrontClient(baseURL: staging, key: key, stagingOrderAftercareOptIn: true, transport: blockedTransport)
        let disabled = StorefrontClient(baseURL: staging, key: key, transport: blockedTransport)
        let live = StorefrontClient(baseURL: pilot, key: key, pilotQuoteProjectURL: pilot.absoluteString,
                                    pilotOrderAftercareOptIn: true, transport: blockedTransport)
        let proof = try receipt()
        let held = try receipt(extra: #","fulfillment_notice":"lot_date_hold""#)
        let paid = try receipt("razorpay_live")
        for (origin, evidence, token) in [(client, proof, ""), (disabled, proof, "owner"), (client, held, "owner"),
                                         (client, paid, "owner"), (live, proof, "owner")] {
            let result = try await origin.deliveryTarget(for: current, receipt: evidence, accessToken: token)
            XCTAssertNil(result)
        }
    }

    @MainActor
    func testUnavailableResponsesAndSignOutClearOnlyTheTarget() async throws {
        let store = PhoneSessionStore(baseURL: staging, service: "ZooGetDeliveryTargetTests.\(UUID())")
        defer { try? store.clear() }
        try store.save(PhoneSession(phone: "", accessToken: "owner", refreshToken: "fixture",
                                    expiresAt: .now.addingTimeInterval(3600), email: "test@example.invalid", userID: UUID()))
        let auth = PhoneAuthClient(baseURL: staging, key: key, stagingEmailOptIn: true) { request in
            XCTAssertEqual(request.url?.path, "/auth/v1/logout")
            return try self.response(request, "{}")
        }
        let account = PhoneAccountModel(client: auth, store: store)
        await account.restoreSession()
        let proof = try receipt()
        let sample = CustomerOrdersModel(source: .sample)
        await sample.refreshDeliveryTarget(for: id, receipt: proof)
        XCTAssertNil(sample.deliveryTarget(for: id))
        var responses = [(200, target()), (404, "{}"), (200, target()), (200, "null"),
                         (200, target()), (401, "{}"), (200, target())]
        let client = StorefrontClient(baseURL: staging, key: key, stagingOrderAftercareOptIn: true) { request in
            if request.url?.lastPathComponent == "customer_orders_v2" {
                return try self.response(request, "[\(self.order)]")
            }
            XCTAssertEqual(request.url?.lastPathComponent, "customer_delivery_target_v1")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer owner")
            let (code, payload) = try XCTUnwrap(responses.first)
            responses.removeFirst()
            if responses.isEmpty { await account.signOut() }
            return try self.response(request, payload, status: code)
        }
        let model = CustomerOrdersModel(source: .connected(client, account))
        await model.refresh()
        for available in [true, false, true, false, true, false] {
            await model.refreshDeliveryTarget(for: id, receipt: proof)
            XCTAssertEqual(model.deliveryTarget(for: id) != nil, available)
            XCTAssertEqual(model.order(id)?.status, .picking)
        }
        await model.refreshDeliveryTarget(for: id, receipt: proof)
        XCTAssertTrue(responses.isEmpty)
        XCTAssertFalse(model.canAccess)
        XCTAssertNil(model.deliveryTarget(for: id))
    }
}
