#if DEBUG
import CoreLocation
import Foundation

enum StorefrontFixture {
    private static let process = ProcessInfo.processInfo
    private static let restockingCatalog = process.arguments.contains("--uitest-catalog-refresh")
    private static let packDetails = process.arguments.contains("--uitest-pack-details")
    private static let testCheckout = process.arguments.contains("--uitest-staging-checkout")
    private static let outsideAddress = process.arguments.contains("--uitest-outside-address")
    private static let deliveryAddress = outsideAddress || process.arguments.contains("--uitest-delivery-address")
    private static let orderCancellation = process.arguments.contains("--uitest-order-cancellation")
    private static let tracking = process.arguments.contains("--uitest-delivery-target")
    private static let orderAftercare = tracking || process.arguments.contains("--uitest-order-aftercare")
    private static let pilotOrderCancellation = process.arguments.contains("--uitest-pilot-order-cancellation")
    private static let pilotOrderAftercare = pilotOrderCancellation || process.arguments.contains("--uitest-pilot-order-aftercare")
    private static let itemRefunds = orderAftercare || process.arguments.contains("--uitest-item-refunds")
    private static let razorpay = deliveryAddress || process.arguments.contains("--uitest-razorpay-checkout")
    private static let checkoutFixture = testCheckout || razorpay
    private static let staging = itemRefunds || orderCancellation || checkoutFixture || restockingCatalog || packDetails ||
        process.arguments.contains("--uitest-staging-auth")
    private static let enabled = staging || pilotOrderAftercare || process.arguments.contains("--uitest-auth")
    private static let isolatedOrigin = URL(string: "https://\(process.environment["ZOOGET_TEST_DEFAULTS"] ?? UUID().uuidString).fixture.invalid")!
    private static let pilotOrigin = URL(string: "https://abcdefghijklmnopqrst.supabase.co")!
    private static let origin = staging ? URL(string: "https://ylmsejecbgavymaqscjt.supabase.co")!
        : (pilotOrderAftercare ? pilotOrigin : isolatedOrigin)
    private static let key = "sb_publishable_ui_test"
    @MainActor private static var didReadCatalog = false
    @MainActor private static var didPlaceTestOrder = false
    @MainActor private static var cancellationRefundStatus: CustomerOrderRefund.Status?
    @MainActor private static var didReadItemRefunds = false
    @MainActor private static var supportRequestID: UUID?
    private static let checkoutProductID = "FCDE58FE-BB86-4E1C-A30C-C2C23FCA4873"
    private static let checkoutReservationID = "ACDE6395-F5FC-4284-9887-CE888691271A"
    private static let checkoutOrderID = "A5416653-5459-4809-A15C-ADCD058C2330"
    private static let itemRefundID = "14742CAB-96B5-4F27-81E8-692B26E7DBF1"
    private static let supportTicketID = "6A67A5BE-1EF2-430E-819C-EF38BD0A3B61"
    private static let aftercareDate = "2026-12-13T05:35:22.590+00:00"
    private static let providerOrderID = "order_ZooGetFixture"
    private static let providerPaymentID = "pay_ZooGetFixture"
    private static let providerSignature = String(repeating: "a", count: 64)
    private static let addressSnapshot = #"{"address_line":"12 Market Street","landmark":"Clock tower"}"#
    private static let checkoutItems = """
    [{"product_id":"\(checkoutProductID)","name_en":"Tomatoes","name_ta":"தக்காளி","quantity":1,"unit_price_paise":2800}]
    """

    static var checkoutCoordinate: CLLocationCoordinate2D? {
        checkoutFixture ? .init(latitude: outsideAddress ? 9.55 : 9.37, longitude: 78.83) : nil
    }

    static var client: StorefrontClient? {
        guard enabled else { return nil }
        return StorefrontClient(
            baseURL: origin, key: key, stagingTestCheckoutOptIn: testCheckout,
            stagingRazorpayCheckoutOptIn: razorpay, deliveryAddressOptIn: deliveryAddress,
            stagingOrderCancellationOptIn: orderCancellation, stagingItemRefundsOptIn: itemRefunds,
            stagingOrderAftercareOptIn: orderAftercare,
            pilotQuoteProjectURL: pilotOrderAftercare ? pilotOrigin.absoluteString : nil,
            pilotOrderAftercareOptIn: pilotOrderAftercare, pilotOrderCancellationOptIn: pilotOrderCancellation, transport: send
        )
    }

    @MainActor static var razorpayOutcome: ((RazorpayPaymentPresentation) -> NativeRazorpayCheckout.Outcome)? {
        guard razorpay else { return nil }
        return { presentation in
            guard presentation.providerOrderID == providerOrderID, presentation.amountPaise == 2800 else { return .failed }
            return .completed(.init(orderID: providerOrderID, paymentID: providerPaymentID, signature: providerSignature))
        }
    }

    @MainActor static var account: PhoneAccountModel? {
        guard enabled else { return nil }
        return PhoneAccountModel(
            client: PhoneAuthClient(baseURL: origin, key: key, stagingEmailOptIn: staging, transport: send),
            store: PhoneSessionStore(baseURL: isolatedOrigin)
        )
    }

    private static func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        guard let url = request.url else { throw URLError(.badURL) }
        let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let authenticated = request.value(forHTTPHeaderField: "Authorization") == "Bearer ui-test-access"
        let session = #"{"access_token":"ui-test-access","refresh_token":"ui-test-refresh","expires_in":3600,"user":{"id":"A5416653-5459-4809-A15C-ADCD058C23EF"}}"#
        let result: (Int, String)
        switch (url.path(), url.query()) {
        case ("/auth/v1/otp", nil) where body?["phone"] as? String == "+919876543210":
            result = (200, "{}")
        case ("/auth/v1/verify", nil) where body?["token"] as? String == "123456" && body?["phone"] as? String == "+919876543210":
            result = (200, session)
        case ("/auth/v1/token", "grant_type=password") where staging && body?["email"] as? String == "test@example.invalid" && body?["password"] as? String == "fixture-password":
            result = (200, session)
        case ("/auth/v1/token", "grant_type=refresh_token") where body?["refresh_token"] as? String == "ui-test-refresh":
            result = (200, session)
        case ("/auth/v1/logout", "scope=local") where authenticated:
            result = (204, "")
        #if ZOOGET_HOME_LAYOUT && targetEnvironment(simulator)
        case ("/rest/v1/rpc/storefront_home_v2", nil) where authenticated && body?["p_hub_slug"] as? String == "ramanathapuram-city-center":
            result = (200, await homeResponse())
        #endif
        case ("/rest/v1/rpc/storefront_catalog_v1", nil) where authenticated,
             ("/rest/v1/rpc/storefront_catalog_v2", nil) where authenticated,
             ("/rest/v1/rpc/storefront_catalog_v3", nil) where authenticated,
             ("/rest/v1/rpc/storefront_catalog_v4", nil) where authenticated,
             ("/rest/v1/rpc/storefront_catalog_v5", nil) where authenticated:
            result = (200, await catalogResponse(version: url.lastPathComponent))
        case ("/rest/v1/rpc/check_serviceability_v1", nil) where authenticated && checkoutFixture:
            let outside = outsideAddress && (body?["p_latitude"] as? Double ?? 0) > 9.5
            result = (200, outside ? #"[{"serviceable":false}]"# : #"[{"serviceable":true}]"#)
        case ("/rest/v1/rpc/reserve_checkout_v1", nil) where authenticated && checkoutFixture && !deliveryAddress,
             ("/rest/v1/rpc/reserve_checkout_v2", nil) where authenticated && deliveryAddress:
            guard let items = body?["p_items"] as? [[String: Any]], items.count == 1,
                  items[0]["product_id"] as? String == checkoutProductID,
                  items[0]["quantity"] as? Int == 1 else { throw URLError(.badServerResponse) }
            if deliveryAddress {
                guard body?["p_address_line"] as? String == "12 Market Street",
                      body?["p_landmark"] as? String == "Clock tower",
                      let latitude = body?["p_latitude"] as? Double, (9.36...9.38).contains(latitude),
                      let longitude = body?["p_longitude"] as? Double, (78.82...78.84).contains(longitude)
                else { throw URLError(.badServerResponse) }
            }
            let expiry = ISO8601DateFormatter().string(from: Date.now.addingTimeInterval(600))
            let addressField = deliveryAddress ? ",\"delivery_address\":\(addressSnapshot)" : ""
            result = (200, """
            [{"reservation_id":"\(checkoutReservationID)","expires_at":"\(expiry)","subtotal_paise":2800,"items":\(checkoutItems)\(addressField)}]
            """)
        case ("/functions/v1/staging-test-checkout", nil)
            where authenticated && testCheckout && body?["reservationId"] as? String == checkoutReservationID:
            result = await placeTestOrder()
        case ("/functions/v1/checkout-payment", nil)
            where authenticated && razorpay && body?["reservationId"] as? String == checkoutReservationID.lowercased():
            result = await razorpayPayment(body ?? [:])
        case ("/rest/v1/rpc/customer_orders_v2", nil) where authenticated && !deliveryAddress && !orderCancellation && !itemRefunds,
             ("/rest/v1/rpc/customer_orders_v3", nil) where authenticated && deliveryAddress,
             ("/rest/v1/rpc/customer_orders_v4", nil) where authenticated && orderCancellation:
            result = (200, await ordersResponse())
        case ("/rest/v1/rpc/customer_orders_v5", nil) where authenticated && tracking:
            result = (200, """
            [{"order_id":"\(checkoutOrderID)","reservation_id":"\(checkoutReservationID)","status":"picking",
             "created_at":"\(aftercareDate)","subtotal_paise":2800,"can_cancel":false,
             "items":\(checkoutItems),"item_refunds":[]}]
            """)
        case ("/rest/v1/rpc/customer_order_receipt_v1", nil)
            where authenticated && tracking && (body?["p_order_id"] as? String)?.uppercased() == checkoutOrderID:
            result = (200, """
            {"order_id":"\(checkoutOrderID)","status":"picking","kind":"razorpay_test","created_at":"\(aftercareDate)",
             "subtotal_paise":2800,"processed_refund_paise":0,"pending_refund_paise":0,
             "failed_refund_paise":0,"tickets":[],"items":\(checkoutItems)}
            """)
        case ("/rest/v1/rpc/customer_delivery_target_v1", nil)
            where authenticated && tracking && (body?["p_order_id"] as? String)?.uppercased() == checkoutOrderID:
            result = (200, """
            {"order_id":"\(checkoutOrderID)","status":"picking","mode":"razorpay_test",
             "observed_at":"2026-12-13T05:56:22Z","target_at":"2026-12-13T05:55:22Z"}
            """)
        case ("/rest/v1/rpc/customer_orders_v5", nil) where authenticated && itemRefunds:
            result = (200, await itemRefundOrderResponse())
        case ("/rest/v1/rpc/customer_pilot_orders_v1", nil) where authenticated && pilotOrderCancellation:
            result = (200, await pilotCancellationOrders())
        case ("/rest/v1/rpc/customer_orders_v3", nil) where authenticated && pilotOrderAftercare:
            result = (200, """
            [{"order_id":"\(checkoutOrderID)","reservation_id":"\(checkoutReservationID)","status":"delivered",
              "created_at":"\(aftercareDate)","subtotal_paise":2800,"items":\(checkoutItems),"delivery_address":\(addressSnapshot)}]
            """)
        case ("/rest/v1/rpc/customer_order_receipt_v1", nil)
            where authenticated && orderAftercare && (body?["p_order_id"] as? String)?.uppercased() == checkoutOrderID:
            result = (200, await receiptResponse())
        case ("/rest/v1/rpc/customer_pilot_order_receipt_v1", nil)
            where authenticated && pilotOrderAftercare && (body?["p_order_id"] as? String)?.uppercased() == checkoutOrderID:
            result = (200, await pilotReceiptResponse())
        case ("/rest/v1/rpc/customer_open_order_support_v1", nil)
            where authenticated && orderAftercare && (body?["p_order_id"] as? String)?.uppercased() == checkoutOrderID,
             ("/rest/v1/rpc/customer_open_pilot_order_support_v1", nil)
            where authenticated && pilotOrderAftercare && (body?["p_order_id"] as? String)?.uppercased() == checkoutOrderID:
            guard body?["p_category"] as? String == "delivery",
                  let request = (body?["p_request_id"] as? String).flatMap(UUID.init(uuidString:)) else {
                throw URLError(.badServerResponse)
            }
            result = await openSupport(request)
        case ("/functions/v1/staging-order-cancellation", nil)
            where authenticated && orderCancellation && body?["orderId"] as? String == checkoutOrderID:
            result = await updateOrderCancellation(body?["action"] as? String)
        case ("/functions/v1/pilot-order-cancellation", nil)
            where authenticated && pilotOrderCancellation && body?["orderId"] as? String == checkoutOrderID:
            result = await updatePilotCancellation(body?["action"] as? String)
        default:
            result = (400, #"{"error_code":"invalid_credentials"}"#)
        }
        guard let response = HTTPURLResponse(url: url, statusCode: result.0, httpVersion: nil, headerFields: nil) else {
            throw URLError(.badServerResponse)
        }
        return (Data(result.1.utf8), response)
    }

    #if ZOOGET_HOME_LAYOUT && targetEnvironment(simulator)
    @MainActor private static var homeReads = 0
    @MainActor private static func homeResponse() -> String {
        homeReads += 1
        let sequence = process.environment["ZOOGET_TEST_PUBLICATIONS"]?.components(separatedBy: "\n") ?? []
        guard !sequence.isEmpty else { return "{}" }
        return sequence[min(homeReads - 1, sequence.count - 1)]
    }
    #endif

    @MainActor private static func catalogResponse(version: String) -> String {
        #if ZOOGET_WINTER_PREVIEW && targetEnvironment(simulator)
        return WinterPreview.catalog
        #else
        #if ZOOGET_HOME_LAYOUT && targetEnvironment(simulator)
        if let catalog = process.environment["ZOOGET_TEST_CATALOG"] { return catalog }
        #endif
        if checkoutFixture || process.arguments.contains("--uitest-item-refunds") {
            return tomatoCatalogRow(id: checkoutProductID, version: version)
        }
        if restockingCatalog, !didReadCatalog {
            didReadCatalog = true
            return "[]"
        }
        return tomatoCatalogRow(id: "tomatoes", version: version)
        #endif
    }

    private static func tomatoCatalogRow(id: String, version: String) -> String {
        let includesAliases = ["storefront_catalog_v3", "storefront_catalog_v4", "storefront_catalog_v5"].contains(version)
        let includesDetails = ["storefront_catalog_v4", "storefront_catalog_v5"].contains(version)
        let aliases = includesAliases ? #", "aliases_en":["garden tomato"], "aliases_ta":["நாட்டுத் தக்காளி"]"# : ""
        let details = packDetails
            ? #", "printed_mrp_paise":3000, "label_en":"Wash before use.", "label_ta":"பயன்படுத்தும் முன் கழுவவும்.""#
            : #", "printed_mrp_paise":null, "label_en":null, "label_ta":null"#
        let dates = packDetails
            ? #", "expiry_kind":"use_by", "printed_expiry":"2028-02-29", "printed_best_before":"2028-02""#
            : #", "expiry_kind":null, "printed_expiry":null, "printed_best_before":null"#
        let price = process.arguments.contains("--uitest-repriced") ? 4200 : 2800
        return """
        [{"id":"\(id)","slug":"tomatoes","name_en":"Tomatoes","name_ta":"தக்காளி","pack_size":"500 g","price_paise":\(price),"category":"produce"\(aliases)\(includesDetails ? details : "")\(version == "storefront_catalog_v5" ? dates : "")}]
        """
    }

    @MainActor private static func placeTestOrder() -> (Int, String) {
        if !didPlaceTestOrder {
            didPlaceTestOrder = true
            // The first request placed the order, but its confirmation didn't reach the client.
            return (503, #"{"code":"payment_pending"}"#)
        }
        return (200, """
        {"reservationId":"\(checkoutReservationID)","orderId":"\(checkoutOrderID)","amountPaise":2800,"currency":"INR","test":true}
        """)
    }

    @MainActor private static func ordersResponse() -> String {
        guard orderCancellation || (checkoutFixture && didPlaceTestOrder) else { return "[]" }
        let createdAt = ISO8601DateFormatter().string(from: .now)
        let addressField = deliveryAddress ? ",\"delivery_address\":\(addressSnapshot)" : ""
        let orderStatus = cancellationRefundStatus == nil ? "confirmed" : "cancelled"
        let cancellationFields: String
        if let refundStatus = cancellationRefundStatus {
            cancellationFields = ",\"can_cancel\":false,\"refund_status\":\"\(refundStatus.rawValue)\",\"refund_amount_paise\":2800"
        } else {
            cancellationFields = orderCancellation ? ",\"can_cancel\":true" : ""
        }
        return """
        [{"order_id":"\(checkoutOrderID)","reservation_id":"\(checkoutReservationID)","status":"\(orderStatus)","created_at":"\(createdAt)","subtotal_paise":2800,"items":\(checkoutItems)\(addressField)\(cancellationFields)}]
        """
    }

    @MainActor private static func itemRefundOrderResponse() -> String {
        let createdAt = ISO8601DateFormatter().string(from: .now)
        let status = didReadItemRefunds || orderAftercare ? "processed" : "pending"
        didReadItemRefunds = true
        return """
        [{"order_id":"\(checkoutOrderID)","reservation_id":"\(checkoutReservationID)","status":"delivered",
        "created_at":"\(createdAt)","subtotal_paise":5600,"can_cancel":false,
        "items":[{"product_id":"\(checkoutProductID)","name_en":"Tomatoes","name_ta":"தக்காளி","quantity":2,"unit_price_paise":2800}],
        "item_refunds":[{"refund_id":"\(itemRefundID)","product_id":"\(checkoutProductID)","quantity":1,
        "status":"\(status)","amount_paise":2800}]}]
        """
    }

    @MainActor private static func receiptResponse() -> String {
        let tickets = supportRequestID == nil ? "[]" : "[\(supportTicket)]"
        return """
        {"order_id":"\(checkoutOrderID)","status":"delivered","created_at":"\(aftercareDate)","kind":"razorpay_test",
        "subtotal_paise":5600,"processed_refund_paise":2800,"pending_refund_paise":0,"failed_refund_paise":0,"tickets":\(tickets),
        "items":[{"product_id":"\(checkoutProductID)","name_en":"Tomatoes","name_ta":"தக்காளி","quantity":2,"unit_price_paise":2800}]}
        """
    }

    @MainActor private static func pilotReceiptResponse() -> String {
        let tickets = supportRequestID == nil ? "[]" : "[\(supportTicket)]"
        return """
        {"order_id":"\(checkoutOrderID)","status":"delivered","created_at":"\(aftercareDate)","kind":"razorpay_live",
        "subtotal_paise":2800,"delivery_fee_paise":400,"included_tax_paise":90,"additional_tax_paise":125,
        "paid_total_paise":3325,"currency":"INR","processed_refund_paise":0,"pending_refund_paise":0,
        "failed_refund_paise":0,"review_refund_paise":2800,"fulfillment_notice":"recall_notice",
        "tickets":\(tickets),"items":\(checkoutItems)}
        """
    }

    private static var supportTicket: String {
        """
        {"ticket_id":"\(supportTicketID)","order_id":"\(checkoutOrderID)","category":"delivery",
        "status":"open","created_at":"\(aftercareDate)","resolved_at":null}
        """
    }

    @MainActor private static func openSupport(_ requestID: UUID) -> (Int, String) {
        if let supportRequestID {
            return supportRequestID == requestID ? (200, "[\(supportTicket)]") :
                (400, #"{"code":"P0001","message":"ticket_already_open"}"#)
        }
        supportRequestID = requestID
        // The ticket committed, but the first response was lost.
        return (503, #"{"code":"temporarily_unavailable"}"#)
    }

    @MainActor private static func updateOrderCancellation(_ action: String?) -> (Int, String) {
        switch action {
        case "cancel" where cancellationRefundStatus == nil:
            cancellationRefundStatus = .pending
            // Exercise a lost response after cancellation was committed on the server.
            return (503, #"{"code":"cancellation_pending"}"#)
        case "status" where cancellationRefundStatus == .pending:
            cancellationRefundStatus = .processed
        default:
            return (409, #"{"code":"not_cancellable"}"#)
        }
        return (200, """
        {"orderId":"\(checkoutOrderID)","status":"cancelled","refundStatus":"processed","refundAmountPaise":2800}
        """)
    }

    @MainActor private static func pilotCancellationOrders() -> String {
        let status = cancellationRefundStatus == nil ? "confirmed" : "cancelled"
        let fields = cancellationRefundStatus.map {
            """
            "can_cancel":false,"full_refund_amount_paise":null,"refund_status":"\($0.rawValue)","refund_amount_paise":3325
            """
        } ?? #""can_cancel":true,"full_refund_amount_paise":3325,"refund_status":null,"refund_amount_paise":null"#
        return """
        [{"order_id":"\(checkoutOrderID)","reservation_id":"\(checkoutReservationID)","status":"\(status)",
          "created_at":"\(aftercareDate)","subtotal_paise":2800,"items":\(checkoutItems),
          "delivery_address":\(addressSnapshot),\(fields)}]
        """
    }

    @MainActor private static func updatePilotCancellation(_ action: String?) -> (Int, String) {
        if action == "cancel" && cancellationRefundStatus == nil {
            cancellationRefundStatus = .pending
            return (503, #"{"code":"refund_pending"}"#)
        }
        guard let status = cancellationRefundStatus, action == "status" || action == "cancel" else {
            return (409, #"{"code":"not_cancelled"}"#)
        }
        let next: CustomerOrderRefund.Status = action == "cancel" ? .processed : status
        cancellationRefundStatus = next
        return (200, """
        {"orderId":"\(checkoutOrderID)","status":"cancelled","cancelledAt":"2026-12-13T05:36:22Z",
          "refundStatus":"\(next.rawValue)","refundAmountPaise":3325}
        """)
    }

    @MainActor private static func razorpayPayment(_ request: [String: Any]) -> (Int, String) {
        switch request["action"] as? String {
        case "start":
            return (200, """
            {"reservationId":"\(checkoutReservationID)","orderId":null,"status":"pending","amountPaise":2800,"currency":"INR",
             "gateway":{"keyId":"rzp_test_ZooGetFixture","orderId":"\(providerOrderID)"}}
            """)
        case "confirm" where request["providerOrderId"] as? String == providerOrderID &&
                             request["providerPaymentId"] as? String == providerPaymentID &&
                             request["providerSignature"] as? String == providerSignature:
            didPlaceTestOrder = true
            return (503, #"{"code":"payment_pending"}"#)
        case "status" where didPlaceTestOrder:
            return (200, """
            {"reservationId":"\(checkoutReservationID)","orderId":"\(checkoutOrderID)","status":"confirmed",
             "amountPaise":2800,"currency":"INR","gateway":null}
            """)
        case "status" where process.arguments.contains("--uitest-repriced"):
            return (200, """
            {"reservationId":"\(checkoutReservationID)","orderId":null,"status":"pending",
             "amountPaise":2800,"currency":"INR","gateway":null}
            """)
        default:
            return (404, #"{"code":"reservation_expired"}"#)
        }
    }
}
#endif
