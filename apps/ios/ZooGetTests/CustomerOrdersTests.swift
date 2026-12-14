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

    func testStagingCancellationUsesTheOwnerSessionAndValidatesTheRefund() async throws {
        let staging = URL(string: "https://ylmsejecbgavymaqscjt.supabase.co")!
        let confirmed = orderJSON(status: "confirmed", extra: #","can_cancel":true"#)
        let client = StorefrontClient(
            baseURL: staging, key: "sb_publishable_fixture", stagingOrderCancellationOptIn: true
        ) { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer customer-session")
            XCTAssertEqual(request.value(forHTTPHeaderField: "apikey"), "sb_publishable_fixture")
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.host, staging.host)
            if url.path == "/rest/v1/rpc/customer_orders_v4" {
                return (Data("[\(confirmed)]".utf8), self.response(url, status: 200))
            }
            XCTAssertEqual(url.path, "/functions/v1/staging-order-cancellation")
            let body = try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: String]
            XCTAssertEqual(body?["orderId"]?.uppercased(), self.orderID.uuidString)
            if body?["action"] == "cancel" {
                return (Data("""
                    {"orderId":"\(self.orderID)","status":"cancelled","refundStatus":"pending","refundAmountPaise":5600}
                    """.utf8), self.response(url, status: 200))
            }
            XCTAssertEqual(body?["action"], "status")
            return (Data("""
                {"orderId":"\(self.orderID)","status":"cancelled","refundStatus":"processed","refundAmountPaise":5500}
                """.utf8), self.response(url, status: 200))
        }
        let orders = try await client.orders(accessToken: "customer-session")
        let order = try XCTUnwrap(orders.first)
        XCTAssertTrue(order.canCancel)
        let refund = try await client.updateCancellation(.cancel, for: order, accessToken: "customer-session")
        XCTAssertEqual(refund.status, .pending)
        XCTAssertEqual(refund.amountPaise, 5600)
        do {
            _ = try await client.updateCancellation(.status, for: order, accessToken: "customer-session")
            XCTFail("A refund that disagrees with the held order amount was accepted")
        } catch {}
    }

    func testCancelledOrderProjectionRejectsMissingOrInconsistentRefundFields() throws {
        let decoder = JSONDecoder()
        let cancelled = try decoder.decode(CustomerOrder.self, from: Data(
            orderJSON(status: "cancelled", extra: #","can_cancel":false,"refund_status":"processed","refund_amount_paise":5600"#).utf8
        ))
        XCTAssertEqual(cancelled.status, .cancelled)
        XCTAssertEqual(cancelled.refund?.status, .processed)
        XCTAssertFalse(cancelled.canCancel)

        for payload in [
            orderJSON(status: "cancelled", extra: #","can_cancel":true"#),
            orderJSON(status: "cancelled", extra: #","refund_status":"not_required","refund_amount_paise":5600"#),
            orderJSON(status: "out_for_delivery", extra: #","can_cancel":true"#),
        ] {
            XCTAssertThrowsError(try decoder.decode(CustomerOrder.self, from: Data(payload.utf8)))
        }
        let simulated = try decoder.decode(CustomerOrder.self, from: Data(
            orderJSON(status: "cancelled", extra: #","refund_status":"not_required","refund_amount_paise":0"#).utf8
        ))
        XCTAssertEqual(simulated.refund?.status, .notRequired)
        XCTAssertEqual(simulated.refund?.amountPaise, 0)
    }

    func testCancellationFlagCannotInvokeTheEdgeFunctionOnAnotherOrigin() async throws {
        let client = StorefrontClient(
            baseURL: origin, key: "sb_publishable_fixture", stagingOrderCancellationOptIn: true
        ) { _ in
            XCTFail("An unapproved origin must never receive a cancellation request")
            throw URLError(.userAuthenticationRequired)
        }
        let order = try JSONDecoder().decode(CustomerOrder.self, from: Data(
            orderJSON(status: "confirmed", extra: #","can_cancel":true"#).utf8
        ))
        XCTAssertFalse(client.allowsStagingOrderCancellation)
        do {
            _ = try await client.updateCancellation(.cancel, for: order, accessToken: "customer-session")
            XCTFail("Cancellation was accepted with the wrong origin")
        } catch CustomerCancellationError.disabled {}
    }

    func testPilotCancellationUsesApprovedHistoryAndExactRefundIncludingDeliveryAndTax() async throws {
        let pilot = URL(string: "https://abcdefghijklmnopqrst.supabase.co")!
        let confirmed = orderJSON(status: "confirmed", extra: #","can_cancel":true,"full_refund_amount_paise":6350"#)
        var replies = [6350, 6350, 5600]
        var actions: [String] = []
        let client = StorefrontClient(baseURL: pilot, key: "sb_publishable_fixture",
                                      pilotQuoteProjectURL: pilot.absoluteString, pilotOrderAftercareOptIn: true,
                                      pilotOrderCancellationOptIn: true) { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.host, pilot.host)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer customer-session")
            if url.path == "/rest/v1/rpc/customer_pilot_orders_v1" {
                return (Data("[\(confirmed)]".utf8), self.response(url, status: 200))
            }
            XCTAssertEqual(url.path, "/functions/v1/pilot-order-cancellation")
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: String])
            let action = try XCTUnwrap(body["action"])
            actions.append(action)
            XCTAssertEqual(body, ["action": action, "orderId": self.orderID.uuidString])
            return (Data("""
                {"orderId":"\(self.orderID)","status":"cancelled","cancelledAt":"2026-12-10T12:01:00Z",
                 "refundStatus":"pending","refundAmountPaise":\(replies.removeFirst())}
                """.utf8), self.response(url, status: 200))
        }
        let orders = try await client.orders(accessToken: "customer-session")
        let order = try XCTUnwrap(orders.first)
        XCTAssertTrue(order.usesPilotCancellation)
        XCTAssertEqual(order.fullRefundAmountPaise, 6350)
        let refund = try await client.updateCancellation(.cancel, for: order, accessToken: "customer-session")
        XCTAssertEqual(refund.amountPaise, 6350)
        let cancelled = CustomerOrder(cancelled: order, refund: refund)
        let checked = try await client.updateCancellation(.status, for: cancelled, accessToken: "customer-session")
        XCTAssertEqual(checked, refund)
        do {
            _ = try await client.updateCancellation(.cancel, for: cancelled, accessToken: "customer-session")
            XCTFail("Merchandise-only refund was accepted for a paid total")
        } catch {}
        XCTAssertEqual(actions, ["cancel", "status", "cancel"])
    }

    func testPilotCancellationDefaultsOffAndRejectsUnverifiedOrderAmounts() throws {
        let pilot = URL(string: "https://abcdefghijklmnopqrst.supabase.co")!
        let staging = URL(string: "https://ylmsejecbgavymaqscjt.supabase.co")!
        XCTAssertFalse(StorefrontClient(baseURL: pilot, key: "sb_publishable_fixture",
                                        pilotQuoteProjectURL: pilot.absoluteString,
                                        pilotOrderCancellationOptIn: true).allowsPilotOrderCancellation)
        XCTAssertFalse(StorefrontClient(baseURL: staging, key: "sb_publishable_fixture",
                                        pilotQuoteProjectURL: staging.absoluteString, pilotOrderAftercareOptIn: true,
                                        pilotOrderCancellationOptIn: true).allowsPilotOrderCancellation)
        for payload in [
            orderJSON(status: "confirmed", extra: #","can_cancel":true,"full_refund_amount_paise":null"#),
            orderJSON(status: "confirmed", extra: #","can_cancel":true,"full_refund_amount_paise":5500"#),
            orderJSON(status: "picking", extra: #","can_cancel":true,"full_refund_amount_paise":6350"#),
            orderJSON(status: "cancelled", extra: #","can_cancel":false,"full_refund_amount_paise":null,"refund_status":"not_required","refund_amount_paise":0"#)
        ] {
            XCTAssertThrowsError(try JSONDecoder().decode(CustomerOrder.self, from: Data(payload.utf8)))
        }
        let reviewed = try JSONDecoder().decode(CustomerOrder.self, from: Data(orderJSON(
            status: "cancelled", extra: #","can_cancel":false,"full_refund_amount_paise":null,"refund_status":"needs_review","refund_amount_paise":6350"#
        ).utf8))
        XCTAssertEqual(reviewed.refund?.status, .needsReview)
    }

    func testStagingItemRefundHistoryUsesTheOwnerSessionWithoutCountingFailedRetries() async throws {
        let staging = URL(string: "https://ylmsejecbgavymaqscjt.supabase.co")!
        let payload = orderWithItemRefunds([
            itemRefund("10000000-0000-4000-8000-000000000001", status: "failed"),
            itemRefund("10000000-0000-4000-8000-000000000002", status: "processed"),
            itemRefund("10000000-0000-4000-8000-000000000003", status: "pending")
        ])
        let client = StorefrontClient(
            baseURL: staging, key: "sb_publishable_fixture", stagingOrderCancellationOptIn: true,
            stagingItemRefundsOptIn: true
        ) { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.path, "/rest/v1/rpc/customer_orders_v5")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer customer-session")
            return (Data("[\(payload)]".utf8), self.response(url, status: 200))
        }

        let orders = try await client.orders(accessToken: "customer-session")
        let order = try XCTUnwrap(orders.first)
        XCTAssertEqual(order.status, .delivered)
        XCTAssertEqual(order.itemRefunds.map(\.status), [.failed, .processed, .pending])
        XCTAssertEqual(order.itemRefunds.map(\.amountPaise), [2800, 2800, 2800])
        XCTAssertNil(order.refund)
        XCTAssertFalse(order.canCancel)
    }

    func testItemRefundProjectionRejectsMalformedAndUnmatchedClaims() throws {
        let one = "10000000-0000-4000-8000-000000000001"
        let two = "10000000-0000-4000-8000-000000000002"
        let three = "10000000-0000-4000-8000-000000000003"
        let processed = itemRefund(one, status: "processed")
        let invalidOrders = [
            orderWithItemRefunds([processed], status: "out_for_delivery"),
            orderWithItemRefunds([processed, processed]),
            orderWithItemRefunds([itemRefund(one, status: "not_required")]),
            orderWithItemRefunds([itemRefund(one, status: "processed", amount: 2799)]),
            orderWithItemRefunds([itemRefund(one, status: "processed", quantity: 2, amount: 5600)]),
            orderWithItemRefunds([itemRefund(one, status: "processed", product: two)]),
            orderWithItemRefunds([itemRefund(one, status: "pending"), itemRefund(two, status: "pending")]),
            orderWithItemRefunds([processed, itemRefund(two, status: "processed"), itemRefund(three, status: "pending")]),
            orderJSON(status: "delivered", extra: #","item_refunds":null"#)
        ]
        for payload in invalidOrders {
            XCTAssertThrowsError(try JSONDecoder().decode(CustomerOrder.self, from: Data(payload.utf8)))
        }
        XCTAssertTrue(try JSONDecoder().decode(CustomerOrder.self, from: Data(orderRow.utf8)).itemRefunds.isEmpty)
    }

    func testItemRefundFlagPreservesLegacyOrderHistoryOnAnUnapprovedOrigin() async throws {
        let client = StorefrontClient(
            baseURL: origin, key: "sb_publishable_fixture", stagingItemRefundsOptIn: true
        ) { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.path, "/rest/v1/rpc/customer_orders_v2")
            return (Data("[\(self.orderRow)]".utf8), self.response(url, status: 200))
        }
        XCTAssertFalse(client.allowsStagingItemRefunds)
        let orders = try await client.orders(accessToken: "customer-session")
        XCTAssertTrue(orders.first?.itemRefunds.isEmpty == true)
    }

    func testStagingAftercareUsesOnlyOwnerCredentialsAndOpaqueOrderReferences() async throws {
        let staging = URL(string: "https://ylmsejecbgavymaqscjt.supabase.co")!
        let requestID = UUID(uuidString: "D0973337-353A-4981-B77E-C88E1CE47982")!
        let client = StorefrontClient(
            baseURL: staging, key: "sb_publishable_fixture", stagingOrderAftercareOptIn: true
        ) { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer customer-session")
            XCTAssertEqual(request.value(forHTTPHeaderField: "apikey"), "sb_publishable_fixture")
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.host, staging.host)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: String])
            switch url.path {
            case "/rest/v1/rpc/customer_order_receipt_v1":
                XCTAssertEqual(Set(body.keys), ["p_order_id"])
                XCTAssertEqual(body["p_order_id"]?.uppercased(), self.orderID.uuidString)
                return (Data(self.receiptJSON().utf8), self.response(url, status: 200))
            case "/rest/v1/rpc/customer_open_order_support_v1":
                XCTAssertEqual(body, [
                    "p_order_id": self.orderID.uuidString.lowercased(),
                    "p_category": "delivery",
                    "p_request_id": requestID.uuidString.lowercased()
                ])
                return (Data("[\(self.supportJSON())]".utf8), self.response(url, status: 200))
            default:
                XCTFail("Unexpected aftercare request")
                throw URLError(.badURL)
            }
        }
        let receipt = try await client.receipt(for: orderID, accessToken: "customer-session")
        XCTAssertEqual(receipt?.status, .delivered)
        XCTAssertEqual(receipt?.kind, .razorpayTest)
        XCTAssertEqual(receipt?.subtotalPaise, 5600)
        XCTAssertEqual(receipt?.processedRefundPaise, 2800)
        XCTAssertEqual(receipt?.tickets.first?.orderID, orderID)
        let ticket = try await client.openSupport(for: orderID, category: .delivery, requestID: requestID, accessToken: "customer-session")
        XCTAssertEqual(ticket.status, .open)
        XCTAssertEqual(ticket.id, receipt?.tickets.first?.id)
    }

    func testStagingAftercareRequiresAnOptInAndRejectsInvalidOrForeignReceiptEvidence() async throws {
        let staging = URL(string: "https://ylmsejecbgavymaqscjt.supabase.co")!
        for (baseURL, key, optedIn) in [
            (origin, "sb_publishable_fixture", true),
            (staging, "test-key", true),
            (staging, "sb_publishable_fixture", false)
        ] {
            let client = StorefrontClient(baseURL: baseURL, key: key, stagingOrderAftercareOptIn: optedIn) { _ in
                XCTFail("Disabled aftercare cannot reach the network")
                throw URLError(.badURL)
            }
            do {
                _ = try await client.receipt(for: orderID, accessToken: "customer-session")
                XCTFail("Disabled aftercare was accepted")
            } catch CustomerOrderAftercareError.unavailable {}
        }
        for payload in [
            receiptJSON().replacingOccurrences(of: "5600", with: "5601"),
            receiptJSON().replacingOccurrences(of: "razorpay_test", with: "sandbox"),
            receiptJSON().replacingOccurrences(of: orderID.uuidString, with: UUID().uuidString),
            receiptJSON().replacingOccurrences(of: #""resolved_at":null"#, with: #""resolved_at":"2026-12-13T06:00:00Z""#)
        ] {
            let client = StorefrontClient(
                baseURL: staging, key: "sb_publishable_fixture", stagingOrderAftercareOptIn: true
            ) { request in
                let url = try XCTUnwrap(request.url)
                return (Data(payload.utf8), self.response(url, status: 200))
            }
            do {
                _ = try await client.receipt(for: orderID, accessToken: "customer-session")
                XCTFail("Invalid receipt was accepted")
            } catch {}
        }
        let unavailable = StorefrontClient(
            baseURL: staging, key: "sb_publishable_fixture", stagingOrderAftercareOptIn: true
        ) { request in
            let url = try XCTUnwrap(request.url)
            return (Data("null".utf8), self.response(url, status: 200))
        }
        let receipt = try await unavailable.receipt(for: orderID, accessToken: "customer-session")
        XCTAssertNil(receipt)
    }

    func testPilotAftercareLoadsTheVerifiedPayableAndUsesSeparateOwnerRPCs() async throws {
        let origin = URL(string: "https://abcdefghijklmnopqrst.supabase.co")!
        let requestID = UUID()
        let client = StorefrontClient(
            baseURL: origin, key: "sb_publishable_fixture", stagingOrderCancellationOptIn: true,
            stagingItemRefundsOptIn: true, stagingOrderAftercareOptIn: true,
            pilotQuoteProjectURL: origin.absoluteString, pilotOrderAftercareOptIn: true
        ) { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer customer-session")
            XCTAssertEqual(request.value(forHTTPHeaderField: "apikey"), "sb_publishable_fixture")
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.host, origin.host)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: String])
            switch url.path {
            case "/rest/v1/rpc/customer_pilot_order_receipt_v1":
                XCTAssertEqual(Set(body.keys), ["p_order_id"])
                XCTAssertEqual(body["p_order_id"]?.uppercased(), self.orderID.uuidString)
                return (Data(self.pilotReceiptJSON().utf8), self.response(url, status: 200))
            case "/rest/v1/rpc/customer_open_pilot_order_support_v1":
                XCTAssertEqual(body, [
                    "p_order_id": self.orderID.uuidString.lowercased(), "p_category": "delivery",
                    "p_request_id": requestID.uuidString.lowercased()
                ])
                return (Data("[\(self.supportJSON())]".utf8), self.response(url, status: 200))
            default:
                XCTFail("Unexpected pilot aftercare request")
                throw URLError(.badURL)
            }
        }
        XCTAssertTrue(client.allowsOrderAftercare)
        XCTAssertFalse(client.allowsStagingOrderCancellation)
        XCTAssertFalse(client.allowsStagingItemRefunds)
        XCTAssertFalse(client.allowsStagingOrderAftercare)
        let receipt = try await client.receipt(for: orderID, accessToken: "customer-session")
        XCTAssertEqual(receipt?.kind, .razorpayLive)
        XCTAssertEqual(receipt?.pilotPayment?.paidTotalPaise, 3325)
        XCTAssertEqual(receipt?.pilotPayment?.deliveryFeePaise, 400)
        XCTAssertEqual(receipt?.pilotPayment?.includedTaxPaise, 90)
        XCTAssertEqual(receipt?.pilotPayment?.additionalTaxPaise, 125)
        XCTAssertEqual(receipt?.processedRefundPaise, 0)
        let ticket = try await client.openSupport(for: orderID, category: .delivery, requestID: requestID, accessToken: "customer-session")
        XCTAssertEqual(ticket.id, receipt?.tickets.first?.id)
    }

    func testPilotAftercareFailsClosedForUnapprovedOriginsAndInconsistentReceipts() async throws {
        let approved = URL(string: "https://abcdefghijklmnopqrst.supabase.co")!
        let staging = URL(string: "https://ylmsejecbgavymaqscjt.supabase.co")!
        for (url, key, quoteURL, optedIn) in [
            (approved, "sb_publishable_fixture", approved.absoluteString, false),
            (approved, "fixture-key", approved.absoluteString, true),
            (approved, "sb_publishable_fixture", staging.absoluteString, true),
            (staging, "sb_publishable_fixture", staging.absoluteString, true),
            (origin, "sb_publishable_fixture", origin.absoluteString, true)
        ] {
            let client = StorefrontClient(
                baseURL: url, key: key, pilotQuoteProjectURL: quoteURL, pilotOrderAftercareOptIn: optedIn
            ) { _ in
                XCTFail("Disabled pilot aftercare cannot reach the network")
                throw URLError(.badURL)
            }
            XCTAssertFalse(client.allowsOrderAftercare)
            do {
                _ = try await client.receipt(for: orderID, accessToken: "customer-session")
                XCTFail("Unapproved pilot aftercare was accepted")
            } catch CustomerOrderAftercareError.unavailable {}
        }

        for payload in [
            receiptJSON(),
            pilotReceiptJSON().replacingOccurrences(of: "3325", with: "3415"),
            pilotReceiptJSON().replacingOccurrences(of: #""included_tax_paise":90"#, with: #""included_tax_paise":3326"#),
            pilotReceiptJSON().replacingOccurrences(of: #""currency":"INR""#, with: #""currency":"USD""#),
            pilotReceiptJSON().replacingOccurrences(of: #""pending_refund_paise":0"#, with: #""pending_refund_paise":3326"#),
            pilotReceiptJSON().replacingOccurrences(of: orderID.uuidString, with: UUID().uuidString)
        ] {
            let client = StorefrontClient(
                baseURL: approved, key: "sb_publishable_fixture", pilotQuoteProjectURL: approved.absoluteString,
                pilotOrderAftercareOptIn: true
            ) { request in
                let url = try XCTUnwrap(request.url)
                return (Data(payload.utf8), self.response(url, status: 200))
            }
            do {
                _ = try await client.receipt(for: orderID, accessToken: "customer-session")
                XCTFail("Invalid pilot receipt was accepted")
            } catch {}
        }
    }

    func testPaidReceiptSeparatesFulfillmentNoticesFromVerifiedRefunds() throws {
        let source = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(pilotReceiptJSON().utf8)) as? [String: Any])
        func decode(_ fields: [String: Any]) throws -> CustomerOrderReceipt {
            try JSONDecoder().decode(CustomerOrderReceipt.self, from: JSONSerialization.data(withJSONObject: fields))
        }

        let older = try decode(source)
        XCTAssertNil(older.fulfillmentNotice)
        XCTAssertEqual(older.reviewRefundPaise, 0)

        for notice in [CustomerOrderReceipt.FulfillmentNotice.stockReview, .recallHold, .recallNotice, .lotDateHold] {
            var fields = source
            fields["fulfillment_notice"] = notice.rawValue
            let receipt = try decode(fields)
            XCTAssertEqual(receipt.fulfillmentNotice, notice)
            XCTAssertEqual(receipt.processedRefundPaise, 0)
            XCTAssertEqual(receipt.reviewRefundPaise, 0)
        }
        var fields = source
        fields["fulfillment_notice"] = "new_notice"
        XCTAssertNil(try decode(fields).fulfillmentNotice)

        fields["status"] = "cancelled"
        fields["processed_refund_paise"] = 3325
        XCTAssertEqual(try decode(fields).processedRefundPaise, 3325)

        fields = source
        fields["fulfillment_notice"] = "recall_notice"
        fields["processed_refund_paise"] = 400
        fields["pending_refund_paise"] = 100
        fields["review_refund_paise"] = 2800
        let reviewed = try decode(fields)
        XCTAssertEqual(reviewed.fulfillmentNotice, .recallNotice)
        XCTAssertEqual(reviewed.processedRefundPaise, 400)
        XCTAssertEqual(reviewed.pendingRefundPaise, 100)
        XCTAssertEqual(reviewed.reviewRefundPaise, 2800)

        fields["review_refund_paise"] = 2826
        XCTAssertThrowsError(try decode(fields))
        fields["review_refund_paise"] = 2800
        fields["failed_refund_paise"] = 3326
        XCTAssertThrowsError(try decode(fields))
    }

    @MainActor
    func testStagingDateHoldClearsAnAlreadyRevealedPinAndPreventsAnotherRequest() async throws {
        let staging = try XCTUnwrap(URL(string: "https://ylmsejecbgavymaqscjt.supabase.co"))
        let key = "sb_publishable_fixture"
        let store = PhoneSessionStore(baseURL: staging, service: "ZooGetCustomerOrderTests.\(UUID())")
        defer { try? store.clear() }
        try store.save(PhoneSession(phone: "", accessToken: "owner-token", refreshToken: "fixture-refresh",
                                    expiresAt: Date().addingTimeInterval(3600), email: "fixture@example.invalid", userID: UUID()))
        let account = PhoneAccountModel(client: PhoneAuthClient(baseURL: staging, key: key, stagingEmailOptIn: true), store: store)
        await account.restoreSession()
        var receiptFields = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(receiptJSON().utf8)) as? [String: Any])
        receiptFields["status"] = "out_for_delivery"
        var pinRequests = 0
        let client = StorefrontClient(baseURL: staging, key: key, stagingOrderAftercareOptIn: true) { request in
            let url = try XCTUnwrap(request.url)
            let data: Data
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer owner-token")
            switch url.lastPathComponent {
            case "customer_orders_v2": data = Data("[\(self.orderRow)]".utf8)
            case "customer_order_receipt_v1": data = try JSONSerialization.data(withJSONObject: receiptFields)
            case "get_order_delivery_pin_v1":
                pinRequests += 1
                data = Data(#""041592""#.utf8)
            default:
                XCTFail("Unexpected order endpoint")
                throw URLError(.badURL)
            }
            return (data, self.response(url, status: 200))
        }
        let model = CustomerOrdersModel(source: .connected(client, account))
        await model.refresh()
        await model.showPIN(for: orderID)
        guard case let .revealed(pin) = model.deliveryPIN(for: orderID) else { return XCTFail("Expected the initial PIN") }
        XCTAssertEqual(pin, "041592")
        receiptFields["fulfillment_notice"] = "lot_date_hold"
        _ = try await model.receipt(for: orderID)
        XCTAssertEqual(model.fulfillmentNotice(for: orderID), .lotDateHold)
        XCTAssertNil(model.deliveryPIN(for: orderID))
        XCTAssertFalse(model.canShowPIN(for: orderID))
        await model.showPIN(for: orderID)
        XCTAssertEqual(pinRequests, 1)
        XCTAssertTrue(CustomerOrderReceipt.FulfillmentNotice.recallHold.blocksDeliveryPIN)
        XCTAssertFalse(CustomerOrderReceipt.FulfillmentNotice.recallNotice.blocksDeliveryPIN)
    }

    private func pilotReceiptJSON() -> String {
        """
        {"order_id":"\(orderID)","status":"delivered","created_at":"2026-12-13T05:30:00Z","kind":"razorpay_live",
        "subtotal_paise":2800,"delivery_fee_paise":400,"included_tax_paise":90,"additional_tax_paise":125,
        "paid_total_paise":3325,"currency":"INR","processed_refund_paise":0,"pending_refund_paise":0,"failed_refund_paise":0,
        "tickets":[\(supportJSON())],
        "items":[{"product_id":"4edfe3f1-846c-42a3-9028-a47cedf373f0","name_en":"Tomatoes","name_ta":"தக்காளி","quantity":1,"unit_price_paise":2800}]}
        """
    }

    private func receiptJSON() -> String {
        """
        {"order_id":"\(orderID)","status":"delivered","created_at":"2026-12-13T05:30:00.123456+00:00","kind":"razorpay_test",
        "subtotal_paise":5600,"processed_refund_paise":2800,"pending_refund_paise":0,"failed_refund_paise":0,"tickets":[\(supportJSON())],
        "items":[{"product_id":"4edfe3f1-846c-42a3-9028-a47cedf373f0","name_en":"Tomatoes","name_ta":"தக்காளி","quantity":2,"unit_price_paise":2800}]}
        """
    }

    private func supportJSON() -> String {
        """
        {"ticket_id":"6a67a5be-1ef2-430e-819c-ef38bd0a3b61","order_id":"\(orderID)","category":"delivery",
        "status":"open","created_at":"2026-12-13T05:45:22Z","resolved_at":null}
        """
    }

    private func orderWithItemRefunds(_ refunds: [String], status: String = "delivered") -> String {
        orderJSON(status: status, extra: ",\"item_refunds\":[\(refunds.joined(separator: ","))]")
    }

    private func itemRefund(
        _ id: String, status: String, quantity: Int = 1, amount: Int = 2800,
        product: String = "4edfe3f1-846c-42a3-9028-a47cedf373f0"
    ) -> String {
        """
        {"refund_id":"\(id)","product_id":"\(product)","quantity":\(quantity),"status":"\(status)","amount_paise":\(amount)}
        """
    }

    private func orderJSON(status: String, extra: String) -> String {
        String(orderRow.dropLast()).replacingOccurrences(of: "out_for_delivery", with: status) + extra + "}"
    }

    private func response(_ url: URL, status: Int) -> HTTPURLResponse {
        HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
    }
}
