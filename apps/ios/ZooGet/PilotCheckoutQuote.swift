import Foundation

enum PilotCheckoutQuoteError: Error {
    case unavailable
    case expired
}

struct PilotCheckoutQuoteScope: Hashable {
    let sessionID: UUID
    let reservationID: UUID
}

struct PilotCheckoutQuote: Decodable, Equatable {
    let id: UUID
    let reservationID: UUID
    let pricingRevision: UUID
    let merchandisePaise: Int
    let deliveryFeePaise: Int
    let includedTaxPaise: Int
    let additionalTaxPaise: Int
    let payablePaise: Int
    let currency: String
    let expiresAt: Date
    private(set) var acceptedAt: Date?
    let cancellationPolicyRevision: UUID?

    private static let maximumPaise = 9_007_199_254_740_991

    enum CodingKeys: String, CodingKey {
        case id = "quote_id"
        case reservationID = "reservation_id"
        case pricingRevision = "pricing_revision"
        case merchandisePaise = "merchandise_paise"
        case deliveryFeePaise = "delivery_fee_paise"
        case includedTaxPaise = "included_tax_paise"
        case additionalTaxPaise = "additional_tax_paise"
        case payablePaise = "payable_paise"
        case currency
        case expiresAt = "expires_at"
        case acceptedAt = "accepted_at"
        case cancellationPolicyRevision = "cancellation_policy_revision"
        case fullCancellationBeforePicking = "full_cancellation_before_picking"
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decode(UUID.self, forKey: .id)
        reservationID = try fields.decode(UUID.self, forKey: .reservationID)
        pricingRevision = try fields.decode(UUID.self, forKey: .pricingRevision)
        merchandisePaise = try fields.decode(Int.self, forKey: .merchandisePaise)
        deliveryFeePaise = try fields.decode(Int.self, forKey: .deliveryFeePaise)
        includedTaxPaise = try fields.decode(Int.self, forKey: .includedTaxPaise)
        additionalTaxPaise = try fields.decode(Int.self, forKey: .additionalTaxPaise)
        payablePaise = try fields.decode(Int.self, forKey: .payablePaise)
        currency = try fields.decode(String.self, forKey: .currency)
        expiresAt = try Self.timestamp(from: fields, key: .expiresAt)
        acceptedAt = try fields.decodeNil(forKey: .acceptedAt) ? nil : Self.timestamp(from: fields, key: .acceptedAt)
        cancellationPolicyRevision = try fields.decodeIfPresent(UUID.self, forKey: .cancellationPolicyRevision)
        let fullCancellation = try fields.decodeIfPresent(Bool.self, forKey: .fullCancellationBeforePicking) ?? false

        guard Self.hasValidPricing(
            merchandisePaise: merchandisePaise, deliveryFeePaise: deliveryFeePaise, includedTaxPaise: includedTaxPaise,
            additionalTaxPaise: additionalTaxPaise, payablePaise: payablePaise, currency: currency
        ),
              acceptedAt.map({ $0 < expiresAt }) ?? true, fullCancellation == (cancellationPolicyRevision != nil) else {
            throw DecodingError.dataCorruptedError(forKey: .payablePaise, in: fields, debugDescription: "Invalid checkout quote")
        }
    }

    static func hasValidPricing(
        merchandisePaise: Int, deliveryFeePaise: Int, includedTaxPaise: Int,
        additionalTaxPaise: Int, payablePaise: Int, currency: String
    ) -> Bool {
        let amounts = [merchandisePaise, deliveryFeePaise, includedTaxPaise, additionalTaxPaise, payablePaise]
        return amounts.allSatisfy { (0...Self.maximumPaise).contains($0) } && merchandisePaise > 0 &&
            currency == "INR" && payablePaise >= 100 && includedTaxPaise <= merchandisePaise + deliveryFeePaise &&
            payablePaise == merchandisePaise + deliveryFeePaise + additionalTaxPaise
    }

    private static func timestamp(from fields: KeyedDecodingContainer<CodingKeys>, key: CodingKeys) throws -> Date {
        let value = try fields.decode(String.self, forKey: key)
        guard let date = CheckoutReservation.parseTimestamp(value) else {
            throw DecodingError.dataCorruptedError(forKey: key, in: fields, debugDescription: "Invalid quote timestamp")
        }
        return date
    }

    func matches(_ reservation: CheckoutReservation, at now: Date = .now) -> Bool {
        reservation.deliveryAddress != nil && reservationID == reservation.id && merchandisePaise == reservation.subtotalPaise &&
            expiresAt == reservation.expiresAt && now < expiresAt
    }

    func isAcceptance(of offer: PilotCheckoutQuote) -> Bool {
        guard let acceptedAt else { return false }
        var expected = offer
        expected.acceptedAt = acceptedAt
        return self == expected
    }
}
