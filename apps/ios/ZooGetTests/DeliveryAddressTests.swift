import CoreLocation
import XCTest
@testable import ZooGet

final class DeliveryAddressTests: XCTestCase {
    func testValidatesAndRestoresSingleLineAddressWithTamilLandmark() throws {
        let destination = try XCTUnwrap(DeliveryDestination(
            addressLine: "  12 South Street  ", landmark: "  கோவில் அருகில் ",
            coordinate: .init(latitude: 9.37, longitude: 78.83)
        ))
        XCTAssertEqual(destination.addressLine, "12 South Street")
        XCTAssertEqual(destination.landmark, "கோவில் அருகில்")
        let data = try JSONEncoder().encode(destination)
        XCTAssertEqual(try JSONDecoder().decode(DeliveryDestination.self, from: data), destination)

        XCTAssertNil(DeliveryAddressDetails(addressLine: "12 South Street\nSecond line", landmark: "Temple"))
        XCTAssertNil(DeliveryAddressDetails(addressLine: "12 South Street", landmark: " "))
        XCTAssertNil(DeliveryAddressDetails(addressLine: String(repeating: "a", count: 161), landmark: "Temple"))
        XCTAssertNil(DeliveryDestination(
            addressLine: "12 South Street", landmark: "Temple", coordinate: .init(latitude: 91, longitude: 78.83)
        ))
    }

    @MainActor
    func testV2RetryKeepsSameAddressAndPinAndRequiresMatchingQuote() async throws {
        let productID = "99439f22-5df6-4158-9983-51f596940299"
        let original = try XCTUnwrap(DeliveryAddressDetails(addressLine: "12 South Street", landmark: "Temple"))
        let changed = try XCTUnwrap(DeliveryAddressDetails(addressLine: "2 North Street", landmark: "Library"))
        let pin = CLLocationCoordinate2D(latitude: 9.37, longitude: 78.83)
        let items = [CheckoutAttempt.Item(productID: productID, quantity: 1)]
        var requests: [NSDictionary] = []
        let client = StorefrontClient(baseURL: Self.staging, key: "sb_publishable_fixture", deliveryAddressOptIn: true) { request in
            XCTAssertEqual(request.url?.path, "/rest/v1/rpc/reserve_checkout_v2")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer customer-token")
            let payload = try XCTUnwrap(request.httpBody)
            requests.append(try XCTUnwrap(JSONSerialization.jsonObject(with: payload) as? NSDictionary))
            let response = try XCTUnwrap(HTTPURLResponse(
                url: try XCTUnwrap(request.url), statusCode: requests.count == 1 ? 503 : 200,
                httpVersion: nil, headerFields: nil
            ))
            let address = requests.count == 2 ? changed : original
            let quote = """
                [{"reservation_id":"4590afda-69d7-4543-b2c2-44e63033cf10","expires_at":"2099-12-10T12:30:45+00:00",
                "subtotal_paise":2300,"items":[{"product_id":"\(productID)","name_en":"Rice","name_ta":"அரிசி",
                "quantity":1,"unit_price_paise":2300}],
                "delivery_address":{"address_line":"\(address.addressLine)","landmark":"\(address.landmark)"}}]
                """
            return (Data(quote.utf8), response)
        }
        let reservation = BasketReservation(client: client)
        await reservation.reserve(for: "owner", accessToken: "customer-token", location: pin, items: items, deliveryAddress: original)
        await reservation.reserve(
            for: "owner", accessToken: "customer-token", location: .init(latitude: 9.38, longitude: 78.83),
            items: items, deliveryAddress: changed
        )
        guard case .retry = reservation.state(for: "owner") else {
            return XCTFail("A mismatched address must keep the same reservation retry")
        }
        await reservation.reserve(for: "owner", accessToken: "customer-token", location: nil, items: [])

        let first = try XCTUnwrap(requests.first)
        XCTAssertEqual(requests, [first, first, first])
        XCTAssertEqual(first["p_address_line"] as? String, "12 South Street")
        XCTAssertEqual(first["p_landmark"] as? String, "Temple")
        XCTAssertEqual(first["p_latitude"] as? Double, pin.latitude)
        XCTAssertEqual(first["p_longitude"] as? Double, pin.longitude)
        XCTAssertEqual(reservation.state(for: "owner").reservation?.deliveryAddress, original)
        XCTAssertNil(reservation.state(for: "another-owner").reservation)
    }

    func testV2AddressOptInDoesNotSendAddressToAnotherOrigin() async throws {
        let address = try XCTUnwrap(DeliveryAddressDetails(addressLine: "12 South Street", landmark: "Temple"))
        let client = StorefrontClient(
            baseURL: try XCTUnwrap(URL(string: "https://another.example.invalid")),
            key: "sb_publishable_fixture", deliveryAddressOptIn: true
        ) { _ in
            XCTFail("Unexpected address disclosure to another origin")
            throw URLError(.badURL)
        }
        let attempt = CheckoutAttempt(
            location: .init(latitude: 9.37, longitude: 78.83),
            items: [.init(productID: "99439f22-5df6-4158-9983-51f596940299", quantity: 1)],
            deliveryAddress: address
        )
        do {
            _ = try await client.reserve(attempt, accessToken: "customer-token")
            XCTFail("V2 requires the ZooGet staging origin")
        } catch let notice as CheckoutNotice {
            XCTAssertEqual(notice, .invalidDeliveryAddress)
        }
    }

    private static let staging = URL(string: "https://ylmsejecbgavymaqscjt.supabase.co")!
}
