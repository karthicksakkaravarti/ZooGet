import Foundation

struct StagingTestOrderAttempt: Codable {
    let reservationID: UUID
    let amountPaise: Int
    let productIDs: [String]

    init(reservation: CheckoutReservation) {
        reservationID = reservation.id
        amountPaise = reservation.subtotalPaise
        productIDs = reservation.items.map { $0.id.uuidString.lowercased() }
    }
}

struct StagingTestOrder: Decodable {
    let reservationId: UUID
    let orderId: UUID
    let amountPaise: Int
    let currency: String
    let test: Bool

    func matches(_ attempt: StagingTestOrderAttempt) -> Bool {
        test && currency == "INR" && reservationId == attempt.reservationID &&
            amountPaise == attempt.amountPaise && amountPaise >= 100
    }
}

enum StagingTestOrderNotice: String, Error {
    case expired = "reservation_expired"
    case stockUnavailable = "stock_unavailable"
    case outsideZone = "outside_zone"
    case checkoutClosed = "checkout_closed"
    case conflict = "payment_conflict"
    case belowMinimum = "payment_amount_below_minimum"
    case invalidRequest = "invalid_request"
    case forbidden
}

enum StagingTestCheckoutState {
    case idle, placing, retry, confirmed(UUID), rejected(StagingTestOrderNotice)
}

struct StagingTestCheckoutCopy {
    let label: String
    let place: String
    let placing: String
    let retry: String
    let retryNotice: String
    let confirmed: String
    let order: String
    let openOrders: String
}

extension Language {
    var stagingTestCheckoutCopy: StagingTestCheckoutCopy {
        switch self {
        case .english:
            StagingTestCheckoutCopy(
                label: "Test checkout · ₹0 charged", place: "Place test order", placing: "Placing your test order…",
                retry: "Retry test order", retryNotice: "Retry to check the same test order, or view Orders for confirmation.",
                confirmed: "Test order placed", order: "Order", openOrders: "View Orders"
            )
        case .tamil:
            StagingTestCheckoutCopy(
                label: "சோதனை ஆர்டர் · கட்டணம் ₹0", place: "சோதனை ஆர்டரைச் செய்யுங்கள்", placing: "சோதனை ஆர்டர் செய்யப்படுகிறது…",
                retry: "சோதனை ஆர்டரை மீண்டும் சரிபார்", retryNotice: "இதே சோதனை ஆர்டரை மீண்டும் சரிபார்க்கவும் அல்லது ஆர்டர்கள் பகுதியில் உறுதியைப் பார்க்கவும்.",
                confirmed: "சோதனை ஆர்டர் உறுதியானது", order: "ஆர்டர்", openOrders: "ஆர்டர்களைப் பார்க்கவும்"
            )
        }
    }

    func stagingTestOrderNotice(_ notice: StagingTestOrderNotice) -> String {
        switch notice {
        case .expired: checkoutNotice(.reservationExpired)
        case .stockUnavailable: checkoutNotice(.stockUnavailable)
        case .outsideZone: checkoutNotice(.outsideZone)
        case .checkoutClosed: checkoutNotice(.checkoutClosed)
        case .forbidden:
            self == .tamil ? "சோதனை ஆர்டருக்கு உங்கள் சோதனைக் கணக்கில் உள்நுழையுங்கள்."
                : "Sign in with your staging test account to place a test order."
        case .conflict, .belowMinimum, .invalidRequest:
            self == .tamil ? "சோதனை ஆர்டரைச் செய்ய முடியவில்லை. உங்கள் கூடை சேமிக்கப்பட்டுள்ளது."
                : "Couldn’t place the test order. Your basket is still saved."
        }
    }
}
