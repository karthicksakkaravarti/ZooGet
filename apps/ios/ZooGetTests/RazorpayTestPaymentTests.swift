import Foundation
import XCTest
@testable import ZooGet

final class RazorpayTestPaymentTests: XCTestCase {
    private let staging = URL(string: "https://ylmsejecbgavymaqscjt.supabase.co")!
    private let reservationID = UUID(uuidString: "ACDE6395-F5FC-4284-9887-CE888691271A")!
    private let orderID = UUID(uuidString: "A5416653-5459-4809-A15C-ADCD058C2330")!
    private let key = "sb_publishable_payment_fixture"
    private let scope = "zooget.basket.customer-owner"
    private let pilot = URL(string: "https://abcdefghijklmnopqrst.supabase.co")!
    private let quoteID = UUID(uuidString: "C2533F43-E8DF-40FA-85AE-B50273E3170F")!

    @MainActor
    func testPilotRequiresAcceptedPayableAndRecoversIssuedPaymentAfterExpiry() async throws {
        let hold = try reservation()
        let saved = defaults()
        defer { saved.store.removePersistentDomain(forName: saved.name) }
        var clock = hold.expiresAt.addingTimeInterval(-60)
        var actions: [String] = []
        var confirmed = false
        let client = RazorpayPaymentClient(baseURL: pilot, key: key, optedIn: true, pilotProjectURL: pilot.absoluteString) {
            request in
            XCTAssertEqual(request.url?.absoluteString, "\(self.pilot)/functions/v1/pilot-checkout-payment")
            let body = try XCTUnwrap(self.requestBody(request))
            let action = try XCTUnwrap(body["action"])
            XCTAssertEqual(body, [
                "action": action,
                "reservationId": self.reservationID.uuidString.lowercased(),
                "quoteId": self.quoteID.uuidString.lowercased()
            ])
            actions.append(action)
            let result = self.payment(
                status: confirmed ? "confirmed" : "pending", orderId: confirmed ? self.orderID : nil,
                amount: 3450, gateway: action == "start" ? self.gateway(keyID: "rzp_live_fixture") : "null"
            )
            return try self.response(request, body: "{\"mode\":\"live\",\"quoteId\":\"\(self.quoteID)\"," + result.dropFirst())
        }
        let flow = RazorpayPaymentFlow(client: client, defaults: saved.store, now: { clock })
        _ = await flow.start(hold, acceptedQuote: try quote(accepted: false), scope: scope, accessToken: "fixture")
        XCTAssertTrue(actions.isEmpty)
        _ = await flow.start(hold, acceptedQuote: try quote(accepted: true), scope: scope, accessToken: "fixture")
        guard case let .presenting(presentation) = flow.state(for: scope) else {
            return XCTFail("Accepted checkout failed to produce a payment presentation")
        }
        XCTAssertEqual(presentation.mode, .pilotLive)
        XCTAssertEqual(presentation.amountPaise, 3450)
        XCTAssertEqual(flow.pending(for: scope)?.providerOrderID, "order_TestOrder")

        clock = hold.expiresAt.addingTimeInterval(1)
        let relaunched = RazorpayPaymentFlow(client: client, defaults: saved.store, now: { clock })
        XCTAssertNil(relaunched.pending(for: "another-owner"))
        XCTAssertTrue(relaunched.previous(for: "another-owner").isEmpty)
        _ = await relaunched.reconcile(scope: scope, accessToken: "fixture")
        relaunched.discardExpired(scope: scope)
        XCTAssertEqual(relaunched.state(for: scope), .pending)
        XCTAssertEqual(relaunched.pending(for: scope)?.productQuantities, ["fcde58fe-bb86-4e1c-a30c-c2c23fca4873": 1])
        relaunched.continueShopping(scope: scope)
        let resumed = RazorpayPaymentFlow(client: client, defaults: saved.store, now: { clock })
        XCTAssertNil(resumed.pending(for: scope))
        XCTAssertEqual(resumed.previous(for: scope).map(\.reservationID), [reservationID])
        resumed.acknowledgePrevious(reservationID: reservationID, scope: scope)
        XCTAssertEqual(resumed.previous(for: scope).count, 1, "A pending payment must remain recoverable")
        confirmed = true
        await resumed.reconcilePrevious(reservationID: reservationID, scope: scope, accessToken: "fixture")
        XCTAssertEqual(resumed.previousState(for: reservationID, scope: scope), .confirmed(orderID))
        XCTAssertNil(resumed.pending(for: scope))
        XCTAssertEqual(actions, ["start", "status", "status"])
        resumed.acknowledgePrevious(reservationID: reservationID, scope: scope)
        XCTAssertTrue(RazorpayPaymentFlow(client: client, defaults: saved.store).previous(for: scope).isEmpty)
    }

    func testPilotModeRejectsStagingAndTestGateway() async throws {
        let hold = try reservation()
        let attempt = try XCTUnwrap(RazorpayPaymentAttempt(reservation: hold, quote: quote(accepted: true), now: .now))
        XCTAssertEqual(RazorpayPaymentClient(
            baseURL: staging, key: key, optedIn: true, pilotProjectURL: staging.absoluteString
        ).mode, .stagingTest)
        XCTAssertFalse(RazorpayPaymentClient(
            baseURL: pilot, key: key, optedIn: false, pilotProjectURL: pilot.absoluteString
        ).enabled)
        XCTAssertFalse(RazorpayPaymentClient(
            baseURL: pilot, key: key, optedIn: true, pilotProjectURL: staging.absoluteString
        ).enabled)
        let client = RazorpayPaymentClient(baseURL: pilot, key: key, optedIn: true, pilotProjectURL: pilot.absoluteString) {
            request in
            let result = self.payment(amount: 3450, gateway: self.validGateway)
            return try self.response(request, body: "{\"mode\":\"live\",\"quoteId\":\"\(self.quoteID)\"," + result.dropFirst())
        }
        do {
            _ = try await client.start(attempt, accessToken: "fixture")
            XCTFail("Live checkout accepted a Test Mode key")
        } catch let error as RazorpayPaymentError {
            XCTAssertEqual(error, .invalidResponse)
        }
    }

    func testServerRequestUsesTheReservationQuoteAndValidatesTestCredentials() async throws {
        let hold = try reservation()
        let attempt = RazorpayPaymentAttempt(reservation: hold)
        for result in [payment(gateway: validGateway), payment(gateway: gateway(keyID: "rzp_live_fixture")),
                       payment(amount: 100, gateway: validGateway)] {
            let client = RazorpayPaymentClient(baseURL: staging, key: key, optedIn: true) { request in
                XCTAssertEqual(request.url?.absoluteString, "\(self.staging)/functions/v1/checkout-payment")
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertEqual(request.value(forHTTPHeaderField: "apikey"), self.key)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-session")
                XCTAssertEqual(try self.requestBody(request), [
                    "action": "start",
                    "reservationId": self.reservationID.uuidString.lowercased()
                ])
                return try self.response(request, body: result)
            }
            if result == payment(gateway: validGateway) {
                let status = try await client.start(attempt, accessToken: "fixture-session")
                XCTAssertEqual(status, .pending(.init(keyID: "rzp_test_fixture", providerOrderID: "order_TestOrder")))
            } else {
                do {
                    _ = try await client.start(attempt, accessToken: "fixture-session")
                    XCTFail("Accepted an invalid gateway response")
                } catch let error as RazorpayPaymentError {
                    XCTAssertEqual(error, .invalidResponse)
                }
            }
        }

        let wrongOrigin = URL(string: "https://outside.example.invalid")!
        let closed = RazorpayPaymentClient(baseURL: wrongOrigin, key: key, optedIn: true) { _ in
            XCTFail("Checkout called an unapproved origin")
            throw URLError(.badURL)
        }
        do {
            _ = try await closed.start(attempt, accessToken: "fixture-session")
            XCTFail("Accepted payment outside staging")
        } catch let error as RazorpayPaymentError {
            XCTAssertEqual(error, .disabled)
        }
    }

    @MainActor
    func testDismissalAndRelaunchRecoverOnlyTheSameHoldUntilBasketCommit() async throws {
        let hold = try reservation()
        let saved = defaults()
        defer { saved.store.removePersistentDomain(forName: saved.name) }
        var actions: [String] = []
        let client = RazorpayPaymentClient(baseURL: staging, key: key, optedIn: true) { request in
            let body = try XCTUnwrap(self.requestBody(request))
            XCTAssertEqual(body["reservationId"], self.reservationID.uuidString.lowercased())
            let action = try XCTUnwrap(body["action"])
            actions.append(action)
            return try self.response(request, body: action == "start" ?
                self.payment(gateway: self.validGateway) : self.payment(status: "confirmed", orderId: self.orderID))
        }
        let first = RazorpayPaymentFlow(client: client, defaults: saved.store)
        let start = await first.start(hold, scope: scope, accessToken: "fixture-session")
        XCTAssertNil(start)
        guard case let .presenting(presentation) = first.state(for: scope) else {
            return XCTFail("Test checkout did not produce a presentation")
        }
        XCTAssertTrue(first.pending(for: scope)?.checkoutWasIssued == true)
        first.resetResult(scope: "unrelated-account")
        XCTAssertEqual(first.state(for: scope), .presenting(presentation))
        first.dismiss(presentation, scope: scope)
        XCTAssertEqual(first.state(for: scope), .pending)

        let relaunched = RazorpayPaymentFlow(client: client, defaults: saved.store)
        XCTAssertEqual(relaunched.state(for: scope), .pending)
        XCTAssertNil(relaunched.pending(for: "unrelated-account"))
        let otherHold = try reservation(id: UUID())
        let other = await relaunched.start(otherHold, scope: scope, accessToken: "fixture-session")
        XCTAssertNil(other)
        let recovered = await relaunched.reconcile(scope: scope, accessToken: "fixture-session")
        let confirmation = try XCTUnwrap(recovered)
        XCTAssertEqual(confirmation.orderID, orderID)
        XCTAssertEqual(confirmation.attempt.reservationID, reservationID)
        XCTAssertEqual(actions, ["start", "status"])
        XCTAssertNotNil(relaunched.pending(for: scope), "Basket updates must be committed before removing recovery metadata")
        relaunched.acknowledgeConfirmation(confirmation, scope: scope)
        XCTAssertNil(RazorpayPaymentFlow(client: client, defaults: saved.store).pending(for: scope))
    }

    @MainActor
    func testExpiredHoldCanBeDiscardedOnlyAfterCheckingTheProvider() async throws {
        let hold = try reservation()
        var clock = hold.expiresAt.addingTimeInterval(-60)
        let saved = defaults()
        defer { saved.store.removePersistentDomain(forName: saved.name) }
        let client = RazorpayPaymentClient(baseURL: staging, key: key, optedIn: true) { request in
            let starting = try self.requestBody(request)?["action"] == "start"
            return try self.response(request, body: self.payment(gateway: starting ? self.validGateway : "null"))
        }
        let checkout = RazorpayPaymentFlow(client: client, defaults: saved.store, now: { clock })
        _ = await checkout.start(hold, scope: scope, accessToken: "fixture-session")
        guard case let .presenting(presentation) = checkout.state(for: scope) else {
            return XCTFail("Test checkout did not produce a presentation")
        }
        checkout.dismiss(presentation, scope: scope)
        clock = hold.expiresAt.addingTimeInterval(1)
        checkout.discardExpired(scope: scope)
        XCTAssertNotNil(checkout.pending(for: scope))
        _ = await checkout.reconcile(scope: scope, accessToken: "fixture-session")
        XCTAssertEqual(checkout.state(for: scope), .expiredUnpaid)
        checkout.discardExpired(scope: scope)
        XCTAssertEqual(checkout.state(for: scope), .idle)
        XCTAssertNil(checkout.pending(for: scope))
    }

    @MainActor
    func testSignedReceiptRequiresThePresentedOrderAndUsesServerRefundStatus() async throws {
        let hold = try reservation()
        let saved = defaults()
        defer { saved.store.removePersistentDomain(forName: saved.name) }
        let signature = String(repeating: "ab", count: 32)
        var confirmationRequests = 0
        let client = RazorpayPaymentClient(baseURL: staging, key: key, optedIn: true) { request in
            let body = try XCTUnwrap(self.requestBody(request))
            if body["action"] == "start" {
                return try self.response(request, body: self.payment(gateway: self.validGateway))
            }
            confirmationRequests += 1
            XCTAssertEqual(body, [
                "action": "confirm",
                "reservationId": self.reservationID.uuidString.lowercased(),
                "providerOrderId": "order_TestOrder",
                "providerPaymentId": "pay_TestPayment",
                "providerSignature": signature
            ])
            return try self.response(request, body: self.payment(status: "refund_required"))
        }
        let checkout = RazorpayPaymentFlow(client: client, defaults: saved.store)
        _ = await checkout.start(hold, scope: scope, accessToken: "fixture-session")
        guard case let .presenting(presentation) = checkout.state(for: scope) else {
            return XCTFail("Test checkout did not produce a presentation")
        }
        let wrongReceipt = RazorpayPaymentReceipt(
            providerOrderID: "order_Different", providerPaymentID: "pay_TestPayment", signature: signature
        )
        _ = await checkout.confirm(wrongReceipt, presentation: presentation, scope: scope, accessToken: "fixture-session")
        XCTAssertEqual(confirmationRequests, 0)
        XCTAssertEqual(checkout.state(for: scope), .failed(.invalidResponse))
        XCTAssertNotNil(checkout.pending(for: scope))

        _ = await checkout.start(hold, scope: scope, accessToken: "fixture-session")
        guard case let .presenting(retry) = checkout.state(for: scope) else {
            return XCTFail("Could not resume the same test checkout")
        }
        let receipt = RazorpayPaymentReceipt(
            providerOrderID: retry.providerOrderID, providerPaymentID: "pay_TestPayment", signature: signature
        )
        let confirmation = await checkout.confirm(receipt, presentation: retry, scope: scope, accessToken: "fixture-session")
        XCTAssertEqual(confirmationRequests, 1)
        XCTAssertNil(confirmation)
        XCTAssertEqual(checkout.state(for: scope), .refundRequired)
        XCTAssertNil(checkout.pending(for: scope))
    }

    @MainActor
    func testDefinitiveEligibilityFailureDoesNotTrapTheBasket() async throws {
        let hold = try reservation()
        let saved = defaults()
        defer { saved.store.removePersistentDomain(forName: saved.name) }
        let client = RazorpayPaymentClient(baseURL: staging, key: key, optedIn: true) { request in
            try self.response(request, status: 403, body: #"{"code":"forbidden"}"#)
        }
        let checkout = RazorpayPaymentFlow(client: client, defaults: saved.store)
        let result = await checkout.start(hold, scope: scope, accessToken: "fixture-session")
        XCTAssertNil(result)
        XCTAssertEqual(checkout.state(for: scope), .failed(.forbidden))
        XCTAssertNil(checkout.pending(for: scope))
    }

    private func reservation(id: UUID? = nil) throws -> CheckoutReservation {
        try JSONDecoder().decode(CheckoutReservation.self, from: Data("""
        {"reservation_id":"\(id ?? reservationID)","expires_at":"2099-12-10T12:30:45Z","subtotal_paise":2800,
        "delivery_address":{"address_line":"Fixture street","landmark":"Fixture shop"},
        "items":[{"product_id":"FCDE58FE-BB86-4E1C-A30C-C2C23FCA4873","name_en":"Tomatoes","name_ta":"தக்காளி",
        "quantity":1,"unit_price_paise":2800}]}
        """.utf8))
    }

    private func quote(accepted: Bool) throws -> PilotCheckoutQuote {
        let consent = accepted ? #""2099-12-10T12:29:43Z""# : "null"
        return try JSONDecoder().decode(PilotCheckoutQuote.self, from: Data("""
        {"quote_id":"\(quoteID)","reservation_id":"\(reservationID)","pricing_revision":"\(UUID())",
        "merchandise_paise":2800,"delivery_fee_paise":600,"included_tax_paise":70,"additional_tax_paise":50,
        "payable_paise":3450,"currency":"INR","expires_at":"2099-12-10T12:30:45Z","accepted_at":\(consent)}
        """.utf8))
    }

    private var validGateway: String { gateway(keyID: "rzp_test_fixture") }

    private func gateway(keyID: String) -> String {
        #"{"keyId":"\#(keyID)","orderId":"order_TestOrder"}"#
    }

    private func payment(
        status: String = "pending", orderId: UUID? = nil, amount: Int = 2800, gateway: String = "null"
    ) -> String {
        let order = orderId.map { "\"\($0)\"" } ?? "null"
        return """
        {"reservationId":"\(reservationID)","status":"\(status)","orderId":\(order),
        "amountPaise":\(amount),"currency":"INR","gateway":\(gateway)}
        """
    }

    private func requestBody(_ request: URLRequest) throws -> [String: String]? {
        try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: String]
    }

    private func response(_ request: URLRequest, status: Int = 200, body: String) throws -> (Data, URLResponse) {
        let url = try XCTUnwrap(request.url)
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
        return (Data(body.utf8), response)
    }

    private func defaults() -> (store: UserDefaults, name: String) {
        let name = "zooget.razorpay-payment-tests.\(UUID())"
        return (UserDefaults(suiteName: name)!, name)
    }
}
