import Foundation

enum CustomerOrderAftercareError: String, Error {
    case forbidden, unavailable
    case disabled = "aftercare_disabled"
    case invalidRequest = "invalid_request"
    case requestConflict = "request_conflict"
    case ticketAlreadyOpen = "ticket_already_open"
}

enum CustomerOrderSupportCategory: String, Codable, CaseIterable {
    case missingOrDamaged = "missing_or_damaged"
    case delivery, payment, other
}

struct CustomerOrderSupportTicket: Decodable, Identifiable {
    enum Status: String, Decodable {
        case open, resolved
    }

    let id: UUID
    let orderID: UUID
    let category: CustomerOrderSupportCategory
    let status: Status
    let createdAt: Date
    let resolvedAt: Date?

    enum CodingKeys: String, CodingKey {
        case id = "ticket_id"
        case orderID = "order_id"
        case category, status
        case createdAt = "created_at"
        case resolvedAt = "resolved_at"
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decode(UUID.self, forKey: .id)
        orderID = try fields.decode(UUID.self, forKey: .orderID)
        category = try fields.decode(CustomerOrderSupportCategory.self, forKey: .category)
        status = try fields.decode(Status.self, forKey: .status)
        createdAt = try fields.decodeOrderTimestamp(forKey: .createdAt)
        resolvedAt = try fields.decodeNil(forKey: .resolvedAt) ? nil : fields.decodeOrderTimestamp(forKey: .resolvedAt)
        switch status {
        case .open where resolvedAt == nil: break
        case .resolved where resolvedAt.map({ $0 >= createdAt }) == true: break
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .resolvedAt, in: fields, debugDescription: "Invalid support resolution date"
            )
        }
    }
}

struct CustomerOrderReceipt: Decodable {
    enum Kind: String, Decodable {
        case sandbox
        case razorpayTest = "razorpay_test"
        case razorpayLive = "razorpay_live"
    }

    enum FulfillmentNotice: String {
        case stockReview = "stock_review"
        case recallHold = "recall_hold"
        case recallNotice = "recall_notice"
        case lotDateHold = "lot_date_hold"

        var blocksDeliveryPIN: Bool { self == .recallHold || self == .lotDateHold }
    }

    struct PilotPayment {
        let deliveryFeePaise: Int
        let includedTaxPaise: Int
        let additionalTaxPaise: Int
        let paidTotalPaise: Int
    }

    let orderID: UUID
    let createdAt: Date
    let status: CustomerOrder.Status
    let kind: Kind
    let subtotalPaise: Int
    let items: [CheckoutReservation.Item]
    let pilotPayment: PilotPayment?
    let fulfillmentNotice: FulfillmentNotice?
    let processedRefundPaise: Int
    let pendingRefundPaise: Int
    let failedRefundPaise: Int
    let reviewRefundPaise: Int
    var tickets: [CustomerOrderSupportTicket]

    enum CodingKeys: String, CodingKey {
        case orderID = "order_id"
        case createdAt = "created_at"
        case status, kind, items, tickets
        case subtotalPaise = "subtotal_paise"
        case deliveryFeePaise = "delivery_fee_paise"
        case includedTaxPaise = "included_tax_paise"
        case additionalTaxPaise = "additional_tax_paise"
        case paidTotalPaise = "paid_total_paise"
        case currency
        case processedRefundPaise = "processed_refund_paise"
        case pendingRefundPaise = "pending_refund_paise"
        case failedRefundPaise = "failed_refund_paise"
        case reviewRefundPaise = "review_refund_paise"
        case fulfillmentNotice = "fulfillment_notice"
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let id = try fields.decode(UUID.self, forKey: .orderID)
        let kind = try fields.decode(Kind.self, forKey: .kind)
        let subtotal = try fields.decode(Int.self, forKey: .subtotalPaise)
        let lines = try fields.decode([CheckoutReservation.Item].self, forKey: .items)
        guard subtotal >= (kind == .razorpayLive ? 1 : 100),
              CustomerOrder.hasValidItemTotals(lines, subtotal: subtotal) else {
            throw DecodingError.dataCorruptedError(forKey: .items, in: fields, debugDescription: "Invalid receipt totals")
        }

        if kind == .razorpayLive {
            let payment = try PilotPayment(
                deliveryFeePaise: fields.decode(Int.self, forKey: .deliveryFeePaise),
                includedTaxPaise: fields.decode(Int.self, forKey: .includedTaxPaise),
                additionalTaxPaise: fields.decode(Int.self, forKey: .additionalTaxPaise),
                paidTotalPaise: fields.decode(Int.self, forKey: .paidTotalPaise)
            )
            let currency = try fields.decode(String.self, forKey: .currency)
            guard PilotCheckoutQuote.hasValidPricing(
                merchandisePaise: subtotal, deliveryFeePaise: payment.deliveryFeePaise,
                includedTaxPaise: payment.includedTaxPaise, additionalTaxPaise: payment.additionalTaxPaise,
                payablePaise: payment.paidTotalPaise, currency: currency
            ) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .paidTotalPaise, in: fields, debugDescription: "Invalid pilot receipt payment"
                )
            }
            pilotPayment = payment
        } else {
            pilotPayment = nil
        }
        let processed = try fields.decode(Int.self, forKey: .processedRefundPaise)
        let pending = try fields.decode(Int.self, forKey: .pendingRefundPaise)
        let failed = try fields.decode(Int.self, forKey: .failedRefundPaise)
        let review = try kind == .razorpayLive ? fields.decodeIfPresent(Int.self, forKey: .reviewRefundPaise) ?? 0 : 0
        let refundableTotal = pilotPayment?.paidTotalPaise ?? subtotal
        guard (0...refundableTotal).contains(processed),
              (0...(refundableTotal - processed)).contains(pending),
              (0...(refundableTotal - processed - pending)).contains(review), failed >= 0,
              kind != .sandbox || (processed == 0 && pending == 0 && failed == 0),
              kind != .razorpayLive || failed <= refundableTotal else {
            throw DecodingError.dataCorruptedError(
                forKey: .processedRefundPaise, in: fields, debugDescription: "Invalid receipt refund totals"
            )
        }
        let tickets = try fields.decode([CustomerOrderSupportTicket].self, forKey: .tickets)
        guard Set(tickets.map(\.id)).count == tickets.count, tickets.allSatisfy({ $0.orderID == id }) else {
            throw DecodingError.dataCorruptedError(forKey: .tickets, in: fields, debugDescription: "Invalid support tickets")
        }

        orderID = id
        createdAt = try fields.decodeOrderTimestamp(forKey: .createdAt)
        status = try fields.decode(CustomerOrder.Status.self, forKey: .status)
        self.kind = kind
        subtotalPaise = subtotal
        items = lines
        let notice = (try? fields.decode(String.self, forKey: .fulfillmentNotice)).flatMap(FulfillmentNotice.init(rawValue:))
        fulfillmentNotice = kind == .razorpayLive || notice == .lotDateHold ? notice : nil
        processedRefundPaise = processed
        pendingRefundPaise = pending
        failedRefundPaise = failed
        reviewRefundPaise = review
        self.tickets = tickets
    }
}

extension KeyedDecodingContainer {
    func decodeOrderTimestamp(forKey key: Key) throws -> Date {
        let timestamp = try decode(String.self, forKey: key)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: timestamp) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        guard let date = formatter.date(from: timestamp) else {
            throw DecodingError.dataCorruptedError(forKey: key, in: self, debugDescription: "Invalid order date")
        }
        return date
    }
}
