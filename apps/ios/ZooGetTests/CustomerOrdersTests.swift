import Foundation
import XCTest
@testable import ZooGet

final class CustomerOrdersTests: XCTestCase {
    private let origin = URL(string: "https://orders.fixture.invalid")!
    private let orderID = UUID(uuidString: "9D34D7A1-4C90-480F-9528-0468BB0E3221")!
    private let orderRow = """
    {"order_id":"9d34d7a1-4c90-480f-9528-0468bb0e3221",
    "reservation_id":"acde6395-f5fc-4284-9887-ce888691271a",
    "status":"out_for_delivery","subtotal_paise":5600,"created_at":"2026-12-10T12:00:00.123456+00:00",
    "items":[{"product_id":"4edfe3f1-846c-42a3-9028-a47cedf373f0",
    "name_en":"Tomatoes","name_ta":"தக்காளி","quantity":2,"unit_price_paise":2800}]}
    """

    func testOrdersAndPINUseTheSignedInBearerAndPreserveTheLeadingZero() async throws {
        let client = StorefrontClient(baseURL: origin, key: "test-key") { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer customer-session")
            XCTAssertEqual(request.value(forHTTPHeaderField: "apikey"), "test-key")
            let url = try XCTUnwrap(request.url)
            let body = try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: String]
            if url.path == "/rest/v1/rpc/customer_orders_v2" {
                XCTAssertEqual(body, [:])
                return (Data("[\(self.orderRow)]".utf8), self.response(url, status: 200))
            }
            XCTAssertEqual(url.path, "/rest/v1/rpc/get_order_delivery_pin_v1")
            XCTAssertEqual(body?["p_order_id"]?.uppercased(), self.orderID.uuidString)
            return (Data(#""041592""#.utf8), self.response(url, status: 200))
        }
        let orders = try await client.orders(accessToken: "customer-session")
        XCTAssertEqual(orders.map(\.id), [orderID])
        XCTAssertEqual(orders.first?.status, .outForDelivery)
        XCTAssertEqual(orders.first?.items.first?.quantity, 2)
        let pin = try await client.deliveryPIN(for: orderID, accessToken: "customer-session")
        XCTAssertEqual(pin, "041592")
    }

    func testOrdersRejectMissingSessionsAndInconsistentTotals() async throws {
        let unsigned = StorefrontClient(baseURL: origin, key: "test-key") { _ in
            XCTFail("Requests without a session must not reach transport")
            throw URLError(.userAuthenticationRequired)
        }
        do {
            _ = try await unsigned.orders(accessToken: "")
            XCTFail("Unsigned order history was accepted")
        } catch {}
        do {
            _ = try await unsigned.deliveryPIN(for: orderID, accessToken: "")
            XCTFail("Unsigned delivery PIN was accepted")
        } catch {}

        let mismatchedTotal = orderRow.replacingOccurrences(of: "5600", with: "5000")
        let malformed = StorefrontClient(baseURL: origin, key: "test-key") { request in
            let url = try XCTUnwrap(request.url)
            return (Data("[\(mismatchedTotal)]".utf8), self.response(url, status: 200))
        }
        do {
            _ = try await malformed.orders(accessToken: "customer-session")
            XCTFail("An inconsistent order total was accepted")
        } catch is DecodingError {}
    }

    func testPINCanBeUnavailableAndRejectsMalformedCodes() async throws {
        let unavailable = StorefrontClient(baseURL: origin, key: "test-key") { request in
            let url = try XCTUnwrap(request.url)
            return (Data("null".utf8), self.response(url, status: 200))
        }
        let missingPIN = try await unavailable.deliveryPIN(for: orderID, accessToken: "customer-session")
        XCTAssertNil(missingPIN)

        let malformed = StorefrontClient(baseURL: origin, key: "test-key") { request in
            let url = try XCTUnwrap(request.url)
            return (Data(#""12345a""#.utf8), self.response(url, status: 200))
        }
        do {
            _ = try await malformed.deliveryPIN(for: orderID, accessToken: "customer-session")
            XCTFail("A non-numeric delivery PIN was accepted")
        } catch {}
    }

    private func response(_ url: URL, status: Int) -> HTTPURLResponse {
        HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
    }
}
