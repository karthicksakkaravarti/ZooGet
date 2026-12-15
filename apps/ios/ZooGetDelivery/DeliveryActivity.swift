import Foundation

enum DeliveryIssueCategory: String, Codable, CaseIterable, Identifiable {
    case pickupDelay = "pickup_delay"
    case addressIssue = "address_issue"
    case customerUnreachable = "customer_unreachable"
    case vehicleIssue = "vehicle_issue"
    case safetyConcern = "safety_concern"

    var id: String { rawValue }
}

/// History deliberately has no link to the order detail or customer destination.
struct DeliveryHistoryEntry: Decodable, Identifiable {
    private let orderReference: String
    let deliveredAt: Date

    var reference: String { "#" + orderReference }
    var id: String { "\(orderReference)-\(deliveredAt.timeIntervalSinceReferenceDate)" }

    private enum CodingKeys: String, CodingKey {
        case orderReference = "order_reference"
        case deliveredAt = "delivered_at"
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        orderReference = try fields.decode(String.self, forKey: .orderReference)
        guard orderReference.wholeMatch(of: #/[A-F0-9]{8}/#) != nil else {
            throw DecodingError.dataCorruptedError(forKey: .orderReference, in: fields, debugDescription: "Invalid short reference")
        }
        deliveredAt = try fields.decode(Date.self, forKey: .deliveredAt)
    }
}

struct DeliveryActivity: Decodable {
    struct Assignment: Decodable {
        struct Issue: Decodable {
            let category: DeliveryIssueCategory
            let reportedAt: Date

            private enum CodingKeys: String, CodingKey {
                case category
                case reportedAt = "reported_at"
            }
        }

        let orderID: UUID
        let revision: String
        let status: DeliveryOrder.Status
        let updatedAt: Date
        let onHold: Bool
        let pickedUpAt: Date?
        let issues: [Issue]

        private enum CodingKeys: String, CodingKey {
            case orderID = "order_id"
            case revision, status, issues
            case updatedAt = "updated_at"
            case onHold = "on_hold"
            case pickedUpAt = "picked_up_at"
        }

        func matches(_ order: DeliveryOrder) -> Bool {
            order.id == orderID && order.isTestOrder && order.status == status && order.updatedAt == updatedAt
        }
    }

    let isAvailable: Bool
    let availabilityUpdatedAt: Date?
    let history: [DeliveryHistoryEntry]
    let assignments: [UUID: Assignment]

    var pickedUpIDs: Set<UUID> {
        Set(assignments.values.filter { $0.pickedUpAt != nil }.map(\.orderID))
    }

    var reportedIssues: [UUID: Set<DeliveryIssueCategory>] {
        assignments.mapValues { Set($0.issues.map(\.category)) }
    }

    private enum CodingKeys: String, CodingKey {
        case isAvailable = "available"
        case availabilityUpdatedAt = "availability_updated_at"
        case assignments, history
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        isAvailable = try fields.decode(Bool.self, forKey: .isAvailable)
        availabilityUpdatedAt = try fields.decode(Date?.self, forKey: .availabilityUpdatedAt)
        history = try fields.decode([DeliveryHistoryEntry].self, forKey: .history)
        let rows = try fields.decode([Assignment].self, forKey: .assignments)
        guard history.count <= 25, Set(history.map(\.id)).count == history.count,
              !isAvailable || availabilityUpdatedAt != nil else {
            throw DecodingError.dataCorruptedError(forKey: .history, in: fields, debugDescription: "Invalid partner activity")
        }
        var byOrder: [UUID: Assignment] = [:]
        for row in rows {
            guard row.status == .packed || row.status == .outForDelivery,
                  row.revision.wholeMatch(of: #/[0-9a-f]{32}/#) != nil,
                  Set(row.issues.map(\.category)).count == row.issues.count,
                  byOrder[row.orderID] == nil else {
                throw DecodingError.dataCorruptedError(forKey: .assignments, in: fields, debugDescription: "Invalid assignment")
            }
            byOrder[row.orderID] = row
        }
        assignments = byOrder
    }
}

/// Only the action and idempotency key survive a lost response. No destination,
/// PIN, personal profile, notification text or history is written to defaults.
struct DeliveryActivityChange: Codable, Equatable {
    enum Action: Codable, Equatable {
        case availability(Bool)
        case pickup(UUID, String)
        case report(UUID, String, DeliveryIssueCategory)
    }

    let action: Action
    let requestID: UUID

    init(_ action: Action) {
        self.action = action
        requestID = UUID()
    }

    var orderID: UUID? {
        switch action {
        case .availability: nil
        case let .pickup(id, _), let .report(id, _, _): id
        }
    }

    var available: Bool? {
        if case let .availability(value) = action { return value }
        return nil
    }

    var category: DeliveryIssueCategory? {
        if case let .report(_, _, category) = action { return category }
        return nil
    }
}
