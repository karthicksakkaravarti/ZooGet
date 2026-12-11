import CoreLocation
import Foundation

enum CheckoutNotice: String, Error {
    case checkoutClosed = "checkout_closed"
    case outsideZone = "outside_zone"
    case invalidBasket = "invalid_basket"
    case stockUnavailable = "stock_unavailable"
    case requestConflict = "request_conflict"
    case reservationExpired = "reservation_expired"
    case holdExists = "hold_exists"
    case released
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

    init(location: CLLocationCoordinate2D, items: [Item], requestID: UUID = UUID()) {
        latitude = location.latitude
        longitude = location.longitude
        self.items = items
        self.requestID = requestID
    }

    enum CodingKeys: String, CodingKey {
        case latitude = "p_latitude"
        case longitude = "p_longitude"
        case items = "p_items"
        case requestID = "p_request_id"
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

    enum CodingKeys: String, CodingKey {
        case id = "reservation_id"
        case expiresAt = "expires_at"
        case subtotalPaise = "subtotal_paise"
        case items
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decode(UUID.self, forKey: .id)
        let timestamp = try fields.decode(String.self, forKey: .expiresAt)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let fractionalDate = formatter.date(from: timestamp)
        formatter.formatOptions = [.withInternetDateTime]
        guard let expiry = fractionalDate ?? formatter.date(from: timestamp) else {
            throw DecodingError.dataCorruptedError(forKey: .expiresAt, in: fields, debugDescription: "Invalid checkout expiry")
        }
        expiresAt = expiry
        subtotalPaise = try fields.decode(Int.self, forKey: .subtotalPaise)
        items = try fields.decode([Item].self, forKey: .items)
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
