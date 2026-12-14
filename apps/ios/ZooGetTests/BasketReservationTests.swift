import CoreLocation
import XCTest
@testable import ZooGet

final class BasketReservationTests: XCTestCase {
    @MainActor
    func testRetriesIdenticalRequestAndReleasesOnlyTheOwnersHold() async throws {
        let fixture = CheckoutFixture([
            .init("reserve_checkout_v1", status: 503, body: "{}"),
            .init("reserve_checkout_v1", body: Self.reservationJSON),
            .init("release_checkout_v1", status: 503, body: "{}"),
            .init("release_checkout_v1", body: "true")
        ])
        let model = BasketReservation(client: fixture.client)

        await model.reserve(for: "owner", accessToken: "", location: location, items: items)
        await model.reserve(for: "owner", accessToken: "test-session", location: nil, items: items)
        XCTAssertTrue(fixture.bodies.isEmpty)
        await model.reserve(for: "owner", accessToken: "test-session", location: location, items: items)
        guard case .retry = model.state(for: "owner") else { return XCTFail("Expected a locked retry") }

        await model.reserve(for: "owner", accessToken: "test-session", location: nil, items: [])
        let request = try XCTUnwrap(fixture.bodies.first)
        XCTAssertEqual(request, fixture.bodies[1])
        XCTAssertNotNil(UUID(uuidString: try XCTUnwrap(request["p_request_id"] as? String)))
        XCTAssertEqual(request["p_latitude"] as? Double, location.latitude)
        XCTAssertEqual(request["p_longitude"] as? Double, location.longitude)
        let line = try XCTUnwrap((request["p_items"] as? [[String: Any]])?.first)
        XCTAssertEqual(line["product_id"] as? String, Self.productID)
        XCTAssertEqual(line["quantity"] as? Int, 2)

        let hold = try XCTUnwrap(model.state(for: "owner").reservation)
        XCTAssertEqual(hold.subtotalPaise, 4600)
        XCTAssertEqual(hold.items.first?.unitPricePaise, 2300)
        XCTAssertNil(model.state(for: "other-owner").reservation)
        await model.release(for: "other-owner", accessToken: "test-session")
        XCTAssertEqual(fixture.bodies.count, 2)

        await model.release(for: "owner", accessToken: "test-session")
        guard case .held(_, releaseFailed: true) = model.state(for: "owner") else {
            return XCTFail("A failed release should preserve the hold")
        }
        await model.release(for: "owner", accessToken: "test-session")
        guard case .idle(.released) = model.state(for: "owner") else { return XCTFail("Expected release") }
        XCTAssertEqual(fixture.bodies[2], fixture.bodies[3])
        XCTAssertEqual(fixture.bodies[3]["p_reservation_id"] as? String, hold.id.uuidString)
    }

    @MainActor
    func testRejectsInconsistentServerQuoteAndUnlocksAfterExpiration() async throws {
        let fixture = CheckoutFixture([
            .init("reserve_checkout_v1", body: Self.reservationJSON.replacingOccurrences(of: "4600", with: "1")),
            .init("reserve_checkout_v1", body: Self.reservationJSON)
        ])
        let model = BasketReservation(client: fixture.client)
        await model.reserve(for: "owner", accessToken: "test-session", location: location, items: items)
        XCTAssertNil(model.state(for: "owner").reservation)
        guard case .retry = model.state(for: "owner") else { return XCTFail("Expected a retry after malformed quote") }
        await model.reserve(for: "owner", accessToken: "test-session", location: location, items: items)
        let hold = try XCTUnwrap(model.state(for: "owner").reservation)
        model.expireIfNeeded(at: hold.expiresAt)
        guard case .idle(.reservationExpired) = model.state(for: "owner") else {
            return XCTFail("Expected expired hold to unlock editing")
        }
        XCTAssertEqual(fixture.bodies[0], fixture.bodies[1])
    }

    @MainActor
    func testDisabledCheckoutReleasesTheLocalBasketLock() async {
        let fixture = CheckoutFixture([
            .init("reserve_checkout_v1", status: 400, body: #"{"code":"P0001","message":"checkout_closed"}"#)
        ])
        let model = BasketReservation(client: fixture.client)
        await model.reserve(for: "owner", accessToken: "test-session", location: location, items: items)
        guard case .idle(.checkoutClosed) = model.state(for: "owner") else { return XCTFail("Expected staged checkout to close") }
        XCTAssertEqual(fixture.bodies.count, 1)
    }

    @MainActor
    func testClearingAnOwnerIgnoresAnInFlightReservationResponse() async {
        let fixture = CheckoutFixture([.init("reserve_checkout_v1", body: Self.reservationJSON)])
        let started = expectation(description: "Reservation request started")
        let (responses, finish) = AsyncStream<Void>.makeStream()
        let model = BasketReservation(client: StorefrontClient(
            baseURL: URL(string: "https://checkout.example.invalid")!, key: "sb_publishable_fixture",
            transport: { request in
                started.fulfill()
                for await _ in responses { break }
                return try await fixture.send(request)
            }
        ))
        let reservation = Task {
            await model.reserve(for: "owner", accessToken: "test-session", location: location, items: items)
        }
        await fulfillment(of: [started], timeout: 2)
        model.clearLocalState(for: "other-owner")
        XCTAssertTrue(model.state(for: "owner").locked)
        model.clearLocalState(for: "owner")
        finish.yield(())
        finish.finish()
        await reservation.value
        XCTAssertFalse(model.state(for: "owner").locked)
        XCTAssertNil(model.state(for: "owner").reservation)
        XCTAssertFalse(model.inFlight)
        XCTAssertEqual(fixture.bodies.count, 1)
    }

    private var location: CLLocationCoordinate2D { .init(latitude: 9.37, longitude: 78.83) }
    private var items: [CheckoutAttempt.Item] { [.init(productID: Self.productID, quantity: 2)] }
    private static let productID = "99439f22-5df6-4158-9983-51f596940299"
    private static let reservationJSON = """
        [{"reservation_id":"4590afda-69d7-4543-b2c2-44e63033cf10","expires_at":"2099-12-10T12:30:45.123456+00:00",
        "subtotal_paise":4600,"items":[{"product_id":"\(productID)","name_en":"Rice","name_ta":"அரிசி",
        "quantity":2,"unit_price_paise":2300}]}]
        """
}

private final class CheckoutFixture {
    struct Step {
        let function: String
        let status: Int
        let body: String

        init(_ function: String, status: Int = 200, body: String) {
            self.function = function
            self.status = status
            self.body = body
        }
    }

    private let steps: [Step]
    private(set) var bodies: [NSDictionary] = []

    init(_ steps: [Step]) { self.steps = steps }

    var client: StorefrontClient {
        StorefrontClient(baseURL: URL(string: "https://checkout.example.invalid")!, key: "sb_publishable_fixture", transport: send)
    }

    private func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let step = try XCTUnwrap(steps.dropFirst(bodies.count).first, "Unexpected checkout request")
        XCTAssertEqual(request.url?.path, "/rest/v1/rpc/\(step.function)")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "apikey"), "sb_publishable_fixture")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-session")
        let payload = try XCTUnwrap(request.httpBody)
        bodies.append(try XCTUnwrap(JSONSerialization.jsonObject(with: payload) as? NSDictionary))
        let response = try XCTUnwrap(HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: step.status, httpVersion: nil, headerFields: nil))
        return (Data(step.body.utf8), response)
    }
}
