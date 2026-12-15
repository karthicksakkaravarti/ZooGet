import Foundation
import SwiftUI

/// An order-specific service target supplied by the hub, never a device-generated ETA.
struct CustomerDeliveryTarget: Decodable {
    let orderID: UUID
    let status: CustomerOrder.Status
    let mode: CustomerOrderReceipt.Kind
    let observedAt: Date
    let targetAt: Date

    var isDelayed: Bool { observedAt > targetAt }

    private enum CodingKeys: String, CodingKey {
        case orderID = "order_id"
        case status, mode
        case observedAt = "observed_at"
        case targetAt = "target_at"
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        orderID = try fields.decode(UUID.self, forKey: .orderID)
        status = try fields.decode(CustomerOrder.Status.self, forKey: .status)
        mode = try fields.decode(CustomerOrderReceipt.Kind.self, forKey: .mode)
        observedAt = try Self.timestamp(fields, .observedAt)
        targetAt = try Self.timestamp(fields, .targetAt)
        // The v1 contract limits the forward window. A late capture can put the
        // target before the order's creation, so it has no matching lower bound.
        guard Self.isActive(status), targetAt <= observedAt.addingTimeInterval(20 * 60) else {
            throw DecodingError.dataCorruptedError(forKey: .targetAt, in: fields, debugDescription: "Invalid delivery target")
        }
    }

    static func isActive(_ status: CustomerOrder.Status) -> Bool {
        switch status {
        case .confirmed, .picking, .packed, .outForDelivery: true
        case .cancelled, .delivered: false
        }
    }

    private static func timestamp(_ fields: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) throws -> Date {
        let text = try fields.decode(String.self, forKey: key)
        // Reject partial dates, trailing characters and calendar normalization.
        // Preserve Postgres microseconds so a just-missed target remains late.
        let pattern = #/([0-9]{4}-[0-9]{2}-[0-9]{2})T(?:[01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9](?:\.[0-9]{1,6})?(?:Z|[+-](?:0[0-9]|1[0-4]):[0-5][0-9])/#
        let calendarDay = DateFormatter()
        calendarDay.locale = Locale(identifier: "en_US_POSIX")
        calendarDay.timeZone = TimeZone(secondsFromGMT: 0)
        calendarDay.dateFormat = "yyyy-MM-dd"
        calendarDay.isLenient = false
        guard let parts = text.wholeMatch(of: pattern),
              calendarDay.date(from: String(parts.1)) != nil,
              let date = CheckoutReservation.parseTimestamp(text) else {
            throw DecodingError.dataCorruptedError(forKey: key, in: fields, debugDescription: "Invalid target timestamp")
        }
        return date
    }

    func time(_ date: Date, language: Language) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: language == .tamil ? "ta_IN" : "en_IN")
        formatter.timeZone = TimeZone(identifier: "Asia/Kolkata")
        formatter.dateFormat = "d MMM, h:mm a"
        return "\(formatter.string(from: date)) IST"
    }
}

struct CustomerDeliveryTargetView: View {
    let target: CustomerDeliveryTarget
    let language: Language

    private var title: String {
        if target.mode != .razorpayLive {
            return language == .tamil ? "சோதனை விநியோக இலக்கு" : "Test delivery target"
        }
        return language == .tamil ? "விநியோக இலக்கு" : "Delivery target"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: "clock")
                .font(.subheadline.weight(.semibold))
            Text(target.time(target.targetAt, language: language))
                .font(.title3.bold())
                .monospacedDigit()
            if target.isDelayed {
                Label(language == .tamil ? "இலக்கு நேரம் கடந்துவிட்டது" : "Delivery is running late",
                      systemImage: "exclamationmark.circle.fill")
                    .font(.callout.weight(.semibold))
            }
            let checked = target.time(target.observedAt, language: language)
            Text(language == .tamil ? "சரிபார்த்த நேரம் \(checked)" : "Checked \(checked)")
                .font(.footnote)
                .foregroundStyle(Brand.muted)
        }
        .foregroundStyle(Brand.navy)
        .fixedSize(horizontal: false, vertical: true)
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(target.isDelayed ? Brand.goldWash : .white, in: .rect(cornerRadius: 18))
        .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(Brand.line) }
        .privacySensitive()
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("customer-delivery-target")
    }
}
