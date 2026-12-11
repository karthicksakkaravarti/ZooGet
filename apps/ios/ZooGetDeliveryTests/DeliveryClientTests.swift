import Foundation
import XCTest
@testable import ZooGetDelivery

final class DeliveryClientTests: XCTestCase {
    private let rider = UUID(uuidString: "5DEBF853-5D49-4129-B587-BF01D8F9083B")!
    private let otherRider = UUID(uuidString: "1F31A93C-CA87-4634-80D7-323E00F16B38")!
    private let order = UUID(uuidString: "A15548AD-0A8F-4869-9079-4F0C730B59C3")!
    private let otherOrder = UUID(uuidString: "0583D1AA-F324-45C5-BA80-BE8F60239544")!
    private let requestID = UUID(uuidString: "004BD17E-BE4B-4C76-AC0B-A9ADDB79B91F")!
    private let staging = URL(string: DeliveryClient.stagingOrigin)!
    private let key = "sb_publishable_test"
    private let accessToken = "test-bearer"
    private let address = #"{"address_line":"12 கடற்கரை தெரு","landmark":"Opposite the library"}"#

    func testQueueKeepsOnlyTheAssignedRidersOrdersAndAuthorizedActions() async throws {
        let client = DeliveryClient(baseURL: staging, key: key) { request in
            XCTAssertEqual(request.url?.path, "/rest/v1/rpc/hub_fulfillment_v1")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "apikey"), self.key)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer " + self.accessToken)
            let body = try JSONDecoder().decode([String: String].self, from: XCTUnwrap(request.httpBody))
            XCTAssertEqual(body, ["p_hub_slug": "ramanathapuram-city-center"])
            return try self.response(request, body: """
            {"roles":["dispatcher","rider"],"riders":[],"orders":[
                \(self.orderRow(id: self.order, riderID: self.rider, deliveryAddress: self.address)),
                \(self.orderRow(id: self.otherOrder, riderID: self.otherRider, deliveryAddress: self.address))
            ]}
            """)
        }
        let orders = try await client.orders(accessToken: accessToken, riderID: rider)
        let assigned = try XCTUnwrap(orders.first)
        XCTAssertEqual(orders.map(\.id), [order])
        XCTAssertEqual(assigned.reference, "#A15548AD")
        XCTAssertEqual(assigned.status, .outForDelivery)
        XCTAssertEqual(assigned.subtotalPaise, 7200)
        XCTAssertEqual(assigned.latitude, 9.37)
        XCTAssertEqual(assigned.deliveryAddress?.addressLine, "12 கடற்கரை தெரு")
        XCTAssertEqual(assigned.deliveryAddress?.landmark, "Opposite the library")
        XCTAssertTrue(assigned.isTestOrder)
        XCTAssertTrue(assigned.canConfirmDelivery)
    }

    func testLegacyOrdersKeepTheirPinsWithoutAddressText() async throws {
        let client = DeliveryClient(baseURL: staging, key: key) { request in
            try self.response(request, body: """
            {"roles":["rider"],"riders":[],"orders":[
                \(self.orderRow(id: self.order, riderID: self.rider)),
                \(self.orderRow(id: self.otherOrder, riderID: self.rider, deliveryAddress: "null"))
            ]}
            """)
        }
        let orders = try await client.orders(accessToken: accessToken, riderID: rider)
        XCTAssertEqual(orders.count, 2)
        XCTAssertTrue(orders.allSatisfy { $0.deliveryAddress == nil && $0.longitude == 78.83 })
    }

    func testQueueRequiresAnActiveRiderRoleBeforeItReturnsOrders() async throws {
        let client = DeliveryClient(baseURL: staging, key: key) { request in
            try self.response(request, body: """
            {"roles":["dispatcher"],"riders":[],"orders":[\(self.orderRow(id: self.order, riderID: self.rider))]}
            """)
        }
        do {
            _ = try await client.orders(accessToken: accessToken, riderID: rider)
            XCTFail("A dispatcher without the rider role could read partner orders")
        } catch let failure as DeliveryClient.Failure {
            XCTAssertEqual(failure, .forbidden)
        }
    }

    func testQueueRejectsMismatchedTotalsInvalidCoordinatesAndUnpinnedAddresses() async throws {
        let valid = orderRow(id: order, riderID: rider)
        let unpinned = orderRow(id: order, riderID: rider, deliveryAddress: address)
            .replacingOccurrences(of: "\"latitude\":9.37,\"longitude\":78.83", with: "\"latitude\":null,\"longitude\":null")
        for invalid in [
            valid.replacingOccurrences(of: "\"subtotal_paise\":7200", with: "\"subtotal_paise\":7100"),
            valid.replacingOccurrences(of: "\"latitude\":9.37", with: "\"latitude\":91"),
            unpinned
        ] {
            let client = DeliveryClient(baseURL: staging, key: key) { request in
                try self.response(request, body: """
                {"roles":["rider"],"riders":[],"orders":[\(invalid)]}
                """)
            }
            do {
                _ = try await client.orders(accessToken: accessToken, riderID: rider)
                XCTFail("Accepted an invalid partner order")
            } catch let failure as DeliveryClient.Failure {
                XCTAssertEqual(failure, .requestFailed)
            }
        }
    }

    func testConfirmationPreservesTheLeadingZeroAndRetriesTheSameRequestID() async throws {
        var attempts = 0
        let client = DeliveryClient(baseURL: staging, key: key) { request in
            XCTAssertEqual(request.url?.path, "/rest/v1/rpc/advance_order_fulfillment_v1")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer " + self.accessToken)
            let body = try JSONDecoder().decode([String: String].self, from: XCTUnwrap(request.httpBody))
            XCTAssertEqual(body, [
                "p_order_id": self.order.uuidString.lowercased(),
                "p_request_id": self.requestID.uuidString.lowercased(),
                "p_delivery_pin": "041592",
                "p_action": "deliver"
            ])
            attempts += 1
            if attempts == 1 { throw URLError(.timedOut) }
            return try self.response(request, body: self.confirmation(status: "delivered", riderID: self.rider))
        }
        do {
            try await client.confirmDelivery(
                orderID: order, pin: "041592", requestID: requestID, accessToken: accessToken, riderID: rider
            )
            XCTFail("A timed-out delivery should need retry")
        } catch let failure as DeliveryClient.Failure {
            XCTAssertEqual(failure, .requestFailed)
        }
        try await client.confirmDelivery(
            orderID: order, pin: "041592", requestID: requestID, accessToken: accessToken, riderID: rider
        )
        XCTAssertEqual(attempts, 2)
    }

    func testConfirmationDistinguishesPINRejectionsAndValidatesTheReturnedRider() async throws {
        let cases: [(String, DeliveryClient.Failure)] = [
            (confirmation(status: "out_for_delivery", riderID: rider, error: "pin_invalid"), .invalidPIN),
            (confirmation(status: "out_for_delivery", riderID: rider, error: "pin_locked"), .lockedPIN),
            (confirmation(status: "delivered", riderID: otherRider), .requestFailed)
        ]
        for (body, expected) in cases {
            let client = DeliveryClient(baseURL: staging, key: key) { request in
                try self.response(request, body: body)
            }
            do {
                try await client.confirmDelivery(
                    orderID: order, pin: "041592", requestID: requestID, accessToken: accessToken, riderID: rider
                )
                XCTFail("Accepted a rejected partner confirmation")
            } catch let failure as DeliveryClient.Failure {
                XCTAssertEqual(failure, expected)
            }
        }
    }

    func testConfirmationRefusesInvalidPINsWithoutSendingThem() async throws {
        let client = DeliveryClient(baseURL: staging, key: key) { _ in
            XCTFail("An invalid PIN reached the network")
            throw URLError(.badServerResponse)
        }
        for pin in ["41992", "004 19", "௦௪௧௫௯௨"] {
            do {
                try await client.confirmDelivery(
                    orderID: order, pin: pin, requestID: requestID, accessToken: accessToken, riderID: rider
                )
                XCTFail("An invalid PIN was accepted")
            } catch let failure as DeliveryClient.Failure {
                XCTAssertEqual(failure, .invalidRequest)
            }
        }
    }

    func testOtherOriginsNeverReceiveThePartnerToken() async throws {
        let outside = URL(string: "https://staging.example.invalid")!
        let client = DeliveryClient(baseURL: outside, key: key) { _ in
            XCTFail("The partner token reached a non-staging server")
            throw URLError(.badServerResponse)
        }
        do {
            _ = try await client.orders(accessToken: accessToken, riderID: rider)
            XCTFail("A non-staging server opened the app")
        } catch let failure as DeliveryClient.Failure {
            XCTAssertEqual(failure, .invalidRequest)
        }
    }

    private func orderRow(id: UUID, riderID: UUID, deliveryAddress: String? = nil) -> String {
        let addressField = deliveryAddress.map { "\"delivery_address\":\($0)," } ?? ""
        return """
        {"order_id":"\(id)","rider_id":"\(riderID)","status":"out_for_delivery","subtotal_paise":7200,
         "created_at":"2026-12-11T11:20:40Z","updated_at":"2026-12-11T12:03:20.12345+00:00",
         "latitude":9.37,"longitude":78.83,"allowed_actions":["deliver","dispatch"],"is_test_order":true,
         \(addressField)
         "items":[{"product_id":"FCDE58FE-BB86-4E1C-A30C-C2C23FCA4873","name_en":"Ponni Rice",
                   "name_ta":"பொன்னி அரிசி","quantity":1,"unit_price_paise":7200}]}
        """
    }

    private func confirmation(status: String, riderID: UUID, error: String? = nil) -> String {
        """
        [{"order_id":"\(order)","rider_id":"\(riderID)","status":"\(status)",
          "updated_at":"2026-12-11T12:03:20.12345+00:00","error_code":\(error.map { "\"\($0)\"" } ?? "null")}]
        """
    }

    private func response(_ request: URLRequest, status: Int = 200, body: String) throws -> (Data, URLResponse) {
        let url = try XCTUnwrap(request.url)
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
        return (Data(body.utf8), response)
    }
}
