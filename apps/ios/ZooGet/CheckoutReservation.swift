import CoreLocation
import Foundation

enum CheckoutNotice: String, Error {
    case checkoutClosed = "checkout_closed"
    case outsideZone = "outside_zone"
    case invalidBasket = "invalid_basket"
    case invalidDeliveryAddress = "invalid_delivery_address"
    case stockUnavailable = "stock_unavailable"
    case requestConflict = "request_conflict"
    case reservationExpired = "reservation_expired"
    case holdExists = "hold_exists"
    case released
}

struct DeliveryAddressDetails: Codable, Equatable {
    let addressLine: String
    let landmark: String

    enum CodingKeys: String, CodingKey {
        case addressLine = "address_line"
        case landmark
    }

    init?(addressLine: String, landmark: String) {
        guard let addressLine = Self.checked(addressLine, limit: 160),
              let landmark = Self.checked(landmark, limit: 120) else { return nil }
        self.addressLine = addressLine
        self.landmark = landmark
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let addressLine = try fields.decode(String.self, forKey: .addressLine)
        let landmark = try fields.decode(String.self, forKey: .landmark)
        guard let details = Self(addressLine: addressLine, landmark: landmark) else {
            throw DecodingError.dataCorruptedError(
                forKey: .addressLine, in: fields, debugDescription: "Invalid delivery address"
            )
        }
        self = details
    }

    private static func checked(_ value: String, limit: Int) -> String? {
        let hasControl = value.unicodeScalars.contains { scalar in
            let point = scalar.value
            return point <= 0x1F || (0x7F...0x9F).contains(point) || point == 0x2028 || point == 0x2029
        }
        guard !hasControl else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        return (1...limit).contains(trimmed.unicodeScalars.count) ? trimmed : nil
    }
}

struct DeliveryDestination: Codable, Equatable {
    let details: DeliveryAddressDetails
    private let latitude: Double
    private let longitude: Double

    var addressLine: String { details.addressLine }
    var landmark: String { details.landmark }
    var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }

    init?(addressLine: String, landmark: String, coordinate: CLLocationCoordinate2D) {
        guard let details = DeliveryAddressDetails(addressLine: addressLine, landmark: landmark),
              CLLocationCoordinate2DIsValid(coordinate) else { return nil }
        self.details = details
        latitude = coordinate.latitude
        longitude = coordinate.longitude
    }

    enum CodingKeys: CodingKey {
        case details, latitude, longitude
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        details = try fields.decode(DeliveryAddressDetails.self, forKey: .details)
        latitude = try fields.decode(Double.self, forKey: .latitude)
        longitude = try fields.decode(Double.self, forKey: .longitude)
        guard CLLocationCoordinate2DIsValid(coordinate) else {
            throw DecodingError.dataCorruptedError(
                forKey: .latitude, in: fields, debugDescription: "Invalid delivery coordinate"
            )
        }
    }
}

struct CheckoutAttempt: Encodable {
    struct Item: Encodable {
        let productID: String
        let quantity: Int

        enum CodingKeys: String, CodingKey {
            case productID = "product_id"
            case quantity
        }
    }

    let latitude: Double
    let longitude: Double
    let items: [Item]
    let requestID: UUID
    let deliveryAddress: DeliveryAddressDetails?

    init(
        location: CLLocationCoordinate2D,
        items: [Item],
        requestID: UUID = UUID(),
        deliveryAddress: DeliveryAddressDetails? = nil
    ) {
        latitude = location.latitude
        longitude = location.longitude
        self.items = items
        self.requestID = requestID
        self.deliveryAddress = deliveryAddress
    }

    enum CodingKeys: String, CodingKey {
        case latitude = "p_latitude"
        case longitude = "p_longitude"
        case items = "p_items"
        case requestID = "p_request_id"
        case addressLine = "p_address_line"
        case landmark = "p_landmark"
    }

    func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(latitude, forKey: .latitude)
        try fields.encode(longitude, forKey: .longitude)
        try fields.encode(items, forKey: .items)
        try fields.encode(requestID, forKey: .requestID)
        try fields.encodeIfPresent(deliveryAddress?.addressLine, forKey: .addressLine)
        try fields.encodeIfPresent(deliveryAddress?.landmark, forKey: .landmark)
    }

    var validLocation: Bool {
        CLLocationCoordinate2DIsValid(.init(latitude: latitude, longitude: longitude))
    }

    var quantities: [UUID: Int]? {
        guard (1...50).contains(items.count) else { return nil }
        var result: [UUID: Int] = [:]
        for item in items {
            guard let productID = UUID(uuidString: item.productID),
                  (1...99).contains(item.quantity), result[productID] == nil else { return nil }
            result[productID] = item.quantity
        }
        return result
    }
}

struct CheckoutReservation: Decodable {
    struct Item: Decodable, Identifiable {
        let id: UUID
        let nameEn: String
        let nameTa: String
        let quantity: Int
        let unitPricePaise: Int

        enum CodingKeys: String, CodingKey {
            case id = "product_id"
            case nameEn = "name_en"
            case nameTa = "name_ta"
            case quantity
            case unitPricePaise = "unit_price_paise"
        }
    }

    let id: UUID
    let expiresAt: Date
    let subtotalPaise: Int
    let items: [Item]
    let deliveryAddress: DeliveryAddressDetails?

    enum CodingKeys: String, CodingKey {
        case id = "reservation_id"
        case expiresAt = "expires_at"
        case subtotalPaise = "subtotal_paise"
        case items
        case deliveryAddress = "delivery_address"
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decode(UUID.self, forKey: .id)
        let timestamp = try fields.decode(String.self, forKey: .expiresAt)
        guard let expiry = Self.parseTimestamp(timestamp) else {
            throw DecodingError.dataCorruptedError(forKey: .expiresAt, in: fields, debugDescription: "Invalid checkout expiry")
        }
        expiresAt = expiry
        subtotalPaise = try fields.decode(Int.self, forKey: .subtotalPaise)
        items = try fields.decode([Item].self, forKey: .items)
        deliveryAddress = try fields.decodeIfPresent(DeliveryAddressDetails.self, forKey: .deliveryAddress)
    }

    static func parseTimestamp(_ value: String) -> Date? {
        let style = Date.ISO8601FormatStyle()
        guard value.contains(".") else { return try? style.parse(value) }

        // Older Foundation versions discard sub-millisecond precision when parsing ISO 8601.
        let pattern = #/([0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2})\.([0-9]{1,9})([Zz]|[+-][0-9]{2}(?::?[0-9]{2})?)/#
        guard let parts = value.wholeMatch(of: pattern),
              let second = try? style.parse("\(parts.1)\(parts.3)"),
              let fraction = Double("0.\(parts.2)") else { return nil }
        return second.addingTimeInterval(fraction)
    }

    func matches(_ quantities: [UUID: Int]) -> Bool {
        guard !quantities.isEmpty, items.count == quantities.count,
              Set(items.map(\.id)).count == items.count,
              items.allSatisfy({ quantities[$0.id] == $0.quantity && (1...Int(Int32.max)).contains($0.unitPricePaise) }) else {
            return false
        }
        return items.reduce(0) { $0 + $1.quantity * $1.unitPricePaise } == subtotalPaise
    }
}
