import Foundation
import Observation

struct CustomerOrder: Decodable, Identifiable {
    enum Status: String, Decodable, CaseIterable, Identifiable {
        case confirmed, picking, packed, outForDelivery = "out_for_delivery", delivered

        var id: String { rawValue }
    }

    let id: UUID
    let reservationID: UUID
    let status: Status
    let subtotalPaise: Int
    let createdAt: Date
    let items: [CheckoutReservation.Item]
    let deliveryAddress: DeliveryAddressDetails?

    enum CodingKeys: String, CodingKey {
        case id = "order_id"
        case reservationID = "reservation_id"
        case status
        case subtotalPaise = "subtotal_paise"
        case createdAt = "created_at"
        case items
        case deliveryAddress = "delivery_address"
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let timestamp = try fields.decode(String.self, forKey: .createdAt)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let fractionalDate = formatter.date(from: timestamp)
        formatter.formatOptions = [.withInternetDateTime]
        guard let date = fractionalDate ?? formatter.date(from: timestamp) else {
            throw DecodingError.dataCorruptedError(forKey: .createdAt, in: fields, debugDescription: "Invalid order date")
        }
        let subtotal = try fields.decode(Int.self, forKey: .subtotalPaise)
        let lines = try fields.decode([CheckoutReservation.Item].self, forKey: .items)
        guard (1...50).contains(lines.count), Set(lines.map(\.id)).count == lines.count,
              lines.allSatisfy({ (1...99).contains($0.quantity) && (1...Int(Int32.max)).contains($0.unitPricePaise) }),
              lines.reduce(0, { $0 + $1.quantity * $1.unitPricePaise }) == subtotal else {
            throw DecodingError.dataCorruptedError(forKey: .items, in: fields, debugDescription: "Invalid order item totals")
        }
        id = try fields.decode(UUID.self, forKey: .id)
        reservationID = try fields.decode(UUID.self, forKey: .reservationID)
        status = try fields.decode(Status.self, forKey: .status)
        subtotalPaise = subtotal
        createdAt = date
        items = lines
        deliveryAddress = try fields.decodeIfPresent(DeliveryAddressDetails.self, forKey: .deliveryAddress)
    }

    private init(id: UUID, reservationID: UUID, status: Status, items: [CheckoutReservation.Item], createdAt: Date) {
        self.id = id
        self.reservationID = reservationID
        self.status = status
        subtotalPaise = items.reduce(0) { $0 + $1.quantity * $1.unitPricePaise }
        self.items = items
        self.createdAt = createdAt
        deliveryAddress = nil
    }

    static var samples: [CustomerOrder] {
        let now = Date.now
        return [
            CustomerOrder(
                id: UUID(uuidString: "9D34D7A1-4C90-480F-9528-0468BB0E3221")!,
                reservationID: UUID(uuidString: "ACDE6395-F5FC-4284-9887-CE888691271A")!,
                status: .outForDelivery,
                items: [
                    .init(id: UUID(uuidString: "FCDE58FE-BB86-4E1C-A30C-C2C23FCA4873")!, nameEn: "Ponni rice", nameTa: "பொன்னி அரிசி", quantity: 1, unitPricePaise: 7_900),
                    .init(id: UUID(uuidString: "4EDFE3F1-846C-42A3-9028-A47CEDF373F0")!, nameEn: "Tomatoes", nameTa: "தக்காளி", quantity: 2, unitPricePaise: 2_800)
                ],
                createdAt: now.addingTimeInterval(-3_600)
            ),
            CustomerOrder(
                id: UUID(uuidString: "411DE0EA-5935-4843-B915-33B9B8B6606F")!,
                reservationID: UUID(uuidString: "12CBA48D-7D72-4F6B-8F23-B49BA3C61E53")!,
                status: .delivered,
                items: [
                    .init(id: UUID(uuidString: "E0CD90FF-ED4D-4115-A975-F74E3CB7F2B7")!, nameEn: "Toor dal", nameTa: "துவரம் பருப்பு", quantity: 2, unitPricePaise: 8_900)
                ],
                createdAt: now.addingTimeInterval(-172_800)
            )
        ]
    }
}

enum CustomerOrdersError: Error {
    case unavailable
}

@MainActor
@Observable
final class CustomerOrdersModel {
    enum Source {
        case sample
        case connected(StorefrontClient, PhoneAccountModel)
    }

    enum State {
        case loading
        case loaded([CustomerOrder])
        case unavailable
        case failed
    }

    enum DeliveryPIN {
        case loading
        case revealed(String)
        case unavailable
        case failed
    }

    private let source: Source
    private let sessionID: UUID?
    private(set) var state: State = .loading
    private(set) var isRefreshing = false
    private var pinOrderID: UUID?
    private var pinRequestID: UUID?
    private var pin: DeliveryPIN?

    init(source: Source) {
        self.source = source
        switch source {
        case .sample:
            sessionID = nil
            state = .loaded(CustomerOrder.samples)
        case let .connected(_, account):
            sessionID = account.sessionID
        }
    }

    var isSample: Bool {
        if case .sample = source { return true }
        return false
    }

    var canTrySample: Bool {
        if case let .connected(_, account) = source {
            return canAccess && account.allowsStagingEmailSignIn
        }
        return false
    }

    var canAccess: Bool {
        if case let .connected(_, account) = source {
            return account.sessionID == sessionID && account.activeSession != nil
        }
        return true
    }

    func order(_ id: UUID) -> CustomerOrder? {
        guard canAccess, case let .loaded(orders) = state else { return nil }
        return orders.first { $0.id == id }
    }

    func refresh() async {
        guard case let .connected(client, account) = source, canAccess, !isRefreshing,
              let session = account.activeSession else { return }
        hidePIN()
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            let orders = try await client.orders(accessToken: session.accessToken)
            guard !Task.isCancelled, canAccess else { return }
            state = .loaded(orders)
        } catch CustomerOrdersError.unavailable {
            if !Task.isCancelled, canAccess { state = .unavailable }
        } catch {
            if !Task.isCancelled, canAccess { state = .failed }
        }
    }

    func deliveryPIN(for orderID: UUID) -> DeliveryPIN? {
        guard pinOrderID == orderID, order(orderID)?.status == .outForDelivery else { return nil }
        return pin
    }

    func showPIN(for orderID: UUID) async {
        guard order(orderID)?.status == .outForDelivery, !isRefreshing else { return }
        if case .loading = deliveryPIN(for: orderID) { return }
        hidePIN()
        let requestID = UUID()
        pinRequestID = requestID
        pinOrderID = orderID
        pin = .loading
        do {
            let code: String?
            switch source {
            case .sample:
                code = "041592"
            case let .connected(client, account):
                guard let session = account.activeSession else {
                    hidePIN()
                    return
                }
                code = try await client.deliveryPIN(for: orderID, accessToken: session.accessToken)
            }
            guard !Task.isCancelled, pinRequestID == requestID, order(orderID)?.status == .outForDelivery else { return }
            pin = code.map(DeliveryPIN.revealed) ?? .unavailable
        } catch {
            guard !Task.isCancelled, pinRequestID == requestID, order(orderID)?.status == .outForDelivery else { return }
            pin = .failed
        }
    }

    func hidePIN() {
        pinRequestID = nil
        pinOrderID = nil
        pin = nil
    }
}
