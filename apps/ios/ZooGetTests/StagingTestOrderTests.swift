import Foundation
import XCTest
@testable import ZooGet

final class StagingTestOrderTests: XCTestCase {
    private let staging = URL(string: "https://ylmsejecbgavymaqscjt.supabase.co")!
    private let reservationID = UUID(uuidString: "ACDE6395-F5FC-4284-9887-CE888691271A")!
    private let orderID = UUID(uuidString: "A5416653-5459-4809-A15C-ADCD058C2330")!

    func testStagingOrderValidatesTheOwnerTokenAndServerQuote() async throws {
        let attempt = try orderAttempt()
        let client = StorefrontClient(baseURL: staging, key: "test-key", stagingTestCheckoutOptIn: true) { request in
            XCTAssertEqual(request.url?.path, "/functions/v1/staging-test-checkout")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer customer-session")
            XCTAssertEqual(request.value(forHTTPHeaderField: "apikey"), "test-key")
            let payload = try JSONDecoder().decode([String: UUID].self, from: XCTUnwrap(request.httpBody))
            XCTAssertEqual(payload, ["reservationId": self.reservationID])
            return try self.response(request, status: 200, body: self.receipt(amountPaise: 2800))
        }
        let result = try await client.placeStagingTestOrder(attempt, accessToken: "customer-session")
        XCTAssertEqual(result.orderId, orderID)

        let malformed = StorefrontClient(baseURL: staging, key: "test-key", stagingTestCheckoutOptIn: true) { request in
            try self.response(request, status: 200, body: self.receipt(amountPaise: 2700))
        }
        do {
            _ = try await malformed.placeStagingTestOrder(attempt, accessToken: "customer-session")
            XCTFail("Accepted a mismatched order amount")
        } catch {}
    }

    func testForbiddenCheckoutIsDefinitiveAndOtherOriginsNeverSendOrders() async throws {
        let attempt = try orderAttempt()
        let forbidden = StorefrontClient(baseURL: staging, key: "test-key", stagingTestCheckoutOptIn: true) { request in
            try self.response(request, status: 403, body: #"{"code":"forbidden"}"#)
        }
        do {
            _ = try await forbidden.placeStagingTestOrder(attempt, accessToken: "customer-session")
            XCTFail("Accepted an unauthorized test order")
        } catch let notice as StagingTestOrderNotice {
            XCTAssertEqual(notice, .forbidden)
        }

        let otherOrigin = URL(string: "https://outside.example.invalid")!
        let closed = StorefrontClient(baseURL: otherOrigin, key: "test-key", stagingTestCheckoutOptIn: true) { _ in
            XCTFail("An unapproved origin received a test order")
            throw URLError(.badServerResponse)
        }
        do {
            _ = try await closed.placeStagingTestOrder(attempt, accessToken: "customer-session")
            XCTFail("Accepted checkout outside staging")
        } catch {}
    }

    private func orderAttempt() throws -> StagingTestOrderAttempt {
        let json = """
        {"reservation_id":"\(reservationID)","expires_at":"2099-12-10T12:30:45Z",
        "subtotal_paise":2800,"items":[{"product_id":"FCDE58FE-BB86-4E1C-A30C-C2C23FCA4873",
        "name_en":"Tomatoes","name_ta":"தக்காளி","quantity":1,"unit_price_paise":2800}]}
        """
        let reservation = try JSONDecoder().decode(CheckoutReservation.self, from: Data(json.utf8))
        return StagingTestOrderAttempt(reservation: reservation)
    }

    private func receipt(amountPaise: Int) -> String {
        """
        {"reservationId":"\(reservationID)","orderId":"\(orderID)","amountPaise":\(amountPaise),"currency":"INR","test":true}
        """
    }

    private func response(_ request: URLRequest, status: Int, body: String) throws -> (Data, URLResponse) {
        let url = try XCTUnwrap(request.url)
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
        return (Data(body.utf8), response)
    }
}
