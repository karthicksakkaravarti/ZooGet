import Foundation
import Observation

struct CustomerOrderRefund: Equatable {
    enum Status: String, Decodable {
        case pending, processed, failed, notRequired = "not_required"
        case needsReview = "needs_review"
    }

    let status: Status
    let amountPaise: Int

    init?(status: Status, amountPaise: Int, subtotalPaise: Int) {
        guard status != .needsReview,
              status == .notRequired ? amountPaise == 0 : amountPaise >= 100 && amountPaise == subtotalPaise
        else { return nil }
        self.status = status
        self.amountPaise = amountPaise
    }

    init?(pilotStatus: Status, amountPaise: Int, merchandisePaise: Int, expectedAmount: Int? = nil) {
        guard pilotStatus != .notRequired, amountPaise >= max(100, merchandisePaise),
              amountPaise <= 9_007_199_254_740_991,
              expectedAmount == nil || expectedAmount == amountPaise else { return nil }
        status = pilotStatus
        self.amountPaise = amountPaise
    }
}

struct CustomerOrderItemRefund: Decodable, Identifiable {
    enum Status: String, Decodable {
        case pending, processed, failed
    }

    let id: UUID
    let productID: UUID
    let quantity: Int
    let status: Status
    let amountPaise: Int

    enum CodingKeys: String, CodingKey {
        case id = "refund_id"
        case productID = "product_id"
        case quantity, status
        case amountPaise = "amount_paise"
    }
}

enum CustomerCancellationAction: String, Encodable {
    case cancel, status
}

enum CustomerCancellationError: String, Error {
    case orderNotFound = "order_not_found"
    case notCancellable = "not_cancellable"
    case notCancelled = "not_cancelled"
    case forbidden
    case unauthorized
    case disabled = "cancellation_disabled"
    case refundConflict = "refund_conflict"
    case refundPending = "refund_pending"
}

struct CustomerOrder: Decodable, Identifiable {
    enum Status: String, Decodable, CaseIterable, Identifiable {
        case confirmed, picking, packed, outForDelivery = "out_for_delivery", delivered, cancelled

        var id: String { rawValue }
    }

    let id: UUID
    let reservationID: UUID
    let status: Status
    let subtotalPaise: Int
    let createdAt: Date
    let items: [CheckoutReservation.Item]
    let deliveryAddress: DeliveryAddressDetails?
    let canCancel: Bool
    let refund: CustomerOrderRefund?
    let usesPilotCancellation: Bool
    let fullRefundAmountPaise: Int?
    let itemRefunds: [CustomerOrderItemRefund]

    enum CodingKeys: String, CodingKey {
        case id = "order_id"
        case reservationID = "reservation_id"
        case status
        case subtotalPaise = "subtotal_paise"
        case createdAt = "created_at"
        case items
        case deliveryAddress = "delivery_address"
        case canCancel = "can_cancel"
        case refundStatus = "refund_status"
        case refundAmount = "refund_amount_paise"
        case fullRefundAmount = "full_refund_amount_paise"
        case itemRefunds = "item_refunds"
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let date = try fields.decodeOrderTimestamp(forKey: .createdAt)
        let subtotal = try fields.decode(Int.self, forKey: .subtotalPaise)
        let lines = try fields.decode([CheckoutReservation.Item].self, forKey: .items)
        guard Self.hasValidItemTotals(lines, subtotal: subtotal) else {
            throw DecodingError.dataCorruptedError(forKey: .items, in: fields, debugDescription: "Invalid order item totals")
        }
        id = try fields.decode(UUID.self, forKey: .id)
        reservationID = try fields.decode(UUID.self, forKey: .reservationID)
        status = try fields.decode(Status.self, forKey: .status)
        subtotalPaise = subtotal
        createdAt = date
        items = lines
        deliveryAddress = try fields.decodeIfPresent(DeliveryAddressDetails.self, forKey: .deliveryAddress)
        canCancel = try fields.decodeIfPresent(Bool.self, forKey: .canCancel) ?? false
        usesPilotCancellation = fields.contains(.fullRefundAmount)
        fullRefundAmountPaise = try fields.decodeIfPresent(Int.self, forKey: .fullRefundAmount)
        if usesPilotCancellation {
            let validAmount = fullRefundAmountPaise.map { (max(100, subtotal)...9_007_199_254_740_991).contains($0) }
            guard canCancel ? validAmount == true : fullRefundAmountPaise == nil else {
                throw DecodingError.dataCorruptedError(forKey: .fullRefundAmount, in: fields, debugDescription: "Invalid cancellation amount")
            }
        }
        let refundStatus = try fields.decodeIfPresent(CustomerOrderRefund.Status.self, forKey: .refundStatus)
        let refundAmount = try fields.decodeIfPresent(Int.self, forKey: .refundAmount)
        if status == .cancelled {
            guard !canCancel, let refundStatus, let refundAmount else {
                throw DecodingError.dataCorruptedError(forKey: .refundStatus, in: fields, debugDescription: "Missing cancellation")
            }
            let parsed = usesPilotCancellation
                ? CustomerOrderRefund(pilotStatus: refundStatus, amountPaise: refundAmount, merchandisePaise: subtotal)
                : CustomerOrderRefund(status: refundStatus, amountPaise: refundAmount, subtotalPaise: subtotal)
            guard let parsed else {
                throw DecodingError.dataCorruptedError(forKey: .refundStatus, in: fields, debugDescription: "Invalid refund")
            }
            self.refund = parsed
        } else {
            guard refundStatus == nil, refundAmount == nil, !canCancel || status == .confirmed else {
                throw DecodingError.dataCorruptedError(forKey: .refundStatus, in: fields, debugDescription: "Unexpected cancellation data")
            }
            refund = nil
        }

        let itemRefunds = fields.contains(.itemRefunds)
            ? try fields.decode([CustomerOrderItemRefund].self, forKey: .itemRefunds)
            : []
        guard Self.validItemRefunds(itemRefunds, status: status, items: lines, subtotal: subtotal) else {
            throw DecodingError.dataCorruptedError(forKey: .itemRefunds, in: fields, debugDescription: "Invalid item refunds")
        }
        self.itemRefunds = itemRefunds
    }

    static func hasValidItemTotals(_ items: [CheckoutReservation.Item], subtotal: Int) -> Bool {
        (1...50).contains(items.count) && Set(items.map(\.id)).count == items.count &&
            items.allSatisfy { (1...99).contains($0.quantity) && (1...Int(Int32.max)).contains($0.unitPricePaise) } &&
            items.reduce(0) { $0 + $1.quantity * $1.unitPricePaise } == subtotal
    }

    private static func validItemRefunds(
        _ refunds: [CustomerOrderItemRefund], status: Status, items: [CheckoutReservation.Item], subtotal: Int
    ) -> Bool {
        if refunds.isEmpty { return true }
        guard status == .delivered, Set(refunds.map(\.id)).count == refunds.count,
              refunds.lazy.filter({ $0.status == .pending }).prefix(2).count <= 1 else { return false }

        let itemsByID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        var claimedUnits: [UUID: Int] = [:]
        for refund in refunds {
            guard let item = itemsByID[refund.productID], (1...item.quantity).contains(refund.quantity),
                  refund.amountPaise == refund.quantity * item.unitPricePaise,
                  refund.amountPaise >= 100, refund.amountPaise < subtotal else { return false }
            if refund.status != .failed {
                claimedUnits[item.id, default: 0] += refund.quantity
                guard claimedUnits[item.id, default: 0] <= item.quantity else { return false }
            }
        }
        return true
    }

    private init(id: UUID, reservationID: UUID, status: Status, items: [CheckoutReservation.Item], createdAt: Date) {
        self.id = id
        self.reservationID = reservationID
        self.status = status
        subtotalPaise = items.reduce(0) { $0 + $1.quantity * $1.unitPricePaise }
        self.items = items
        self.createdAt = createdAt
        deliveryAddress = nil
        canCancel = false
        refund = nil
        usesPilotCancellation = false
        fullRefundAmountPaise = nil
        itemRefunds = []
    }

    init(cancelled order: CustomerOrder, refund: CustomerOrderRefund) {
        id = order.id
        reservationID = order.reservationID
        status = .cancelled
        subtotalPaise = order.subtotalPaise
        items = order.items
        createdAt = order.createdAt
        deliveryAddress = order.deliveryAddress
        canCancel = false
        self.refund = refund
        usesPilotCancellation = order.usesPilotCancellation
        fullRefundAmountPaise = nil
        itemRefunds = []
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

    enum CancellationFeedback {
        case cancelling, checking, noLongerAvailable, unavailable, uncertain
    }

    private let source: Source
    private let sessionID: UUID?
    private let ownerID: String?
    private(set) var state: State = .loading
    private(set) var isRefreshing = false
    private(set) var isUpdatingCancellation = false
    private var cancellation: (orderID: UUID, feedback: CancellationFeedback)?
    private var pinOrderID: UUID?
    private var pinRequestID: UUID?
    private var pin: DeliveryPIN?
    private var targetRequestID: UUID?
    private var displayedTarget: CustomerDeliveryTarget?
    private var fulfillmentNotices: [UUID: CustomerOrderReceipt.FulfillmentNotice] = [:]
    private var supportRequests: [UUID: [CustomerOrderSupportCategory: UUID]] = [:]
    private var isSubmittingSupport = false

    init(source: Source) {
        self.source = source
        switch source {
        case .sample:
            sessionID = nil
            ownerID = nil
            state = .loaded(CustomerOrder.samples)
        case let .connected(_, account):
            sessionID = account.sessionID
            ownerID = account.activeSession?.ownerID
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
            guard let ownerID, let session = account.activeSession else { return false }
            return account.sessionID == sessionID && session.ownerID == ownerID
        }
        return true
    }

    func order(_ id: UUID) -> CustomerOrder? {
        guard canAccess, case let .loaded(orders) = state else { return nil }
        return orders.first { $0.id == id }
    }

    func refresh() async {
        guard case let .connected(client, account) = source, canAccess, !isRefreshing,
              !isUpdatingCancellation, let session = account.activeSession else { return }
        hidePIN()
        hideDeliveryTarget()
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            let orders = try await client.orders(accessToken: session.accessToken)
            guard !Task.isCancelled, canAccess else { return }
            state = .loaded(orders)
            cancellation = nil
        } catch CustomerOrdersError.unavailable {
            if !Task.isCancelled, canAccess { state = .unavailable }
        } catch {
            if !Task.isCancelled, canAccess { state = .failed }
        }
    }

    func canCancel(_ order: CustomerOrder) -> Bool {
        if case let .connected(client, _) = source {
            return client.allowsOrderCancellation && canAccess && order.status == .confirmed && order.canCancel
        }
        return false
    }

    func cancellationFeedback(for orderID: UUID) -> CancellationFeedback? {
        guard cancellation?.orderID == orderID else { return nil }
        return cancellation?.feedback
    }

    func updateCancellation(for orderID: UUID, action: CustomerCancellationAction) async {
        guard case let .connected(client, account) = source, client.allowsOrderCancellation,
              !isUpdatingCancellation, !isRefreshing, let order = order(orderID) else { return }
        let pending = order.refund?.status == .pending
        let canCheck = pending || (order.usesPilotCancellation && order.refund?.status == .needsReview)
        let canRequest = action == .cancel ? canCancel(order) || (order.usesPilotCancellation && pending) : canCheck
        guard canRequest else { return }

        hideDeliveryTarget()
        isUpdatingCancellation = true
        cancellation = (orderID, action == .cancel && !pending ? .cancelling : .checking)
        defer { isUpdatingCancellation = false }
        await account.restoreSession()
        guard !Task.isCancelled, canAccess, let session = account.activeSession else {
            cancellation = nil
            return
        }

        do {
            let refund = try await client.updateCancellation(action, for: order, accessToken: session.accessToken)
            guard !Task.isCancelled, canAccess, case let .loaded(orders) = state else { return }
            state = .loaded(orders.map { $0.id == orderID ? CustomerOrder(cancelled: $0, refund: refund) : $0 })
            cancellation = nil
        } catch {
            let feedback: CancellationFeedback
            switch error as? CustomerCancellationError {
            case .orderNotFound, .notCancellable, .notCancelled: feedback = .noLongerAvailable
            case .disabled, .forbidden, .unauthorized: feedback = .unavailable
            case .refundConflict, .refundPending, nil: feedback = .uncertain
            }
            // A response can be lost after the order was cancelled. Refresh the owner-scoped
            // order before asking them to try again, without hiding the old details on network failure.
            let latest = try? await client.orders(accessToken: session.accessToken)
            guard !Task.isCancelled, canAccess else { return }
            if let latest { state = .loaded(latest) }
            cancellation = latest?.first(where: { $0.id == orderID })?.status == .cancelled && action == .cancel && !pending
                ? nil
                : (orderID, feedback)
        }
    }

    func fulfillmentNotice(for orderID: UUID) -> CustomerOrderReceipt.FulfillmentNotice? {
        guard let order = order(orderID), order.status != .cancelled else { return nil }
        let notice = fulfillmentNotices[orderID]
        return order.status == .delivered && notice?.blocksDeliveryPIN == true ? nil : notice
    }

    func canShowPIN(for orderID: UUID) -> Bool {
        order(orderID)?.status == .outForDelivery && fulfillmentNotice(for: orderID)?.blocksDeliveryPIN != true
    }

    func deliveryPIN(for orderID: UUID) -> DeliveryPIN? {
        guard pinOrderID == orderID, canShowPIN(for: orderID) else { return nil }
        return pin
    }

    func showPIN(for orderID: UUID) async {
        guard canShowPIN(for: orderID), !isRefreshing else { return }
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
            guard !Task.isCancelled, pinRequestID == requestID, canShowPIN(for: orderID) else { return }
            pin = code.map(DeliveryPIN.revealed) ?? .unavailable
        } catch {
            guard !Task.isCancelled, pinRequestID == requestID, canShowPIN(for: orderID) else { return }
            pin = .failed
        }
    }

    func hidePIN() {
        pinRequestID = nil
        pinOrderID = nil
        pin = nil
    }

    func clearPrivatePresentation() {
        hidePIN()
        hideDeliveryTarget()
        fulfillmentNotices.removeAll()
    }

    func hideDeliveryTarget() {
        targetRequestID = nil
        displayedTarget = nil
    }

    func deliveryTarget(for orderID: UUID) -> CustomerDeliveryTarget? {
        guard let target = displayedTarget, target.orderID == orderID,
              order(orderID)?.status == target.status, fulfillmentNotice(for: orderID) == nil else { return nil }
        return target
    }

    func refreshDeliveryTarget(for orderID: UUID, receipt: CustomerOrderReceipt) async {
        hideDeliveryTarget()
        guard !Task.isCancelled, !isUpdatingCancellation, !isRefreshing,
              case let .connected(client, account) = source, let order = order(orderID),
              let session = account.activeSession, fulfillmentNotice(for: orderID) == nil else { return }
        let requestID = UUID()
        targetRequestID = requestID
        defer {
            if targetRequestID == requestID { targetRequestID = nil }
        }
        // A missing RPC, stale receipt or interrupted request must not take down order tracking.
        guard let target = try? await client.deliveryTarget(for: order, receipt: receipt, accessToken: session.accessToken),
              !Task.isCancelled, targetRequestID == requestID, self.order(orderID)?.status == target.status,
              fulfillmentNotice(for: orderID) == nil else { return }
        displayedTarget = target
    }

    var allowsAftercare: Bool {
        guard case let .connected(client, _) = source else { return false }
        return canAccess && client.allowsOrderAftercare
    }

    func receipt(for orderID: UUID) async throws -> CustomerOrderReceipt? {
        guard allowsAftercare, order(orderID) != nil, case let .connected(client, account) = source else {
            throw CustomerOrderAftercareError.unavailable
        }
        await account.restoreSession()
        try Task.checkCancellation()
        guard canAccess, let session = account.activeSession else { throw CustomerOrderAftercareError.forbidden }
        let receipt = try await client.receipt(for: orderID, accessToken: session.accessToken)
        try Task.checkCancellation()
        guard canAccess else { throw CustomerOrderAftercareError.forbidden }
        if let receipt {
            fulfillmentNotices[orderID] = receipt.fulfillmentNotice
            if receipt.fulfillmentNotice != nil || receipt.status != order(orderID)?.status {
                hideDeliveryTarget()
            }
            if pinOrderID == orderID && receipt.fulfillmentNotice?.blocksDeliveryPIN == true {
                hidePIN()
            }
        }
        return receipt
    }

    func openSupport(for orderID: UUID, category: CustomerOrderSupportCategory) async throws -> CustomerOrderSupportTicket {
        guard allowsAftercare, !isSubmittingSupport, order(orderID) != nil, case let .connected(client, account) = source else {
            throw CustomerOrderAftercareError.unavailable
        }
        isSubmittingSupport = true
        defer { isSubmittingSupport = false }
        await account.restoreSession()
        try Task.checkCancellation()
        guard canAccess, let session = account.activeSession else { throw CustomerOrderAftercareError.forbidden }

        let requestID = supportRequests[orderID]?[category] ?? UUID()
        supportRequests[orderID, default: [:]][category] = requestID
        do {
            let ticket = try await client.openSupport(
                for: orderID, category: category, requestID: requestID, accessToken: session.accessToken
            )
            try Task.checkCancellation()
            guard canAccess else { throw CustomerOrderAftercareError.forbidden }
            supportRequests[orderID]?[category] = nil
            return ticket
        } catch let error as CustomerOrderAftercareError {
            // A definitive rejection can be corrected with a new request. Transport and decode
            // failures leave the original ID available because the ticket may have committed.
            if error != .unavailable { supportRequests[orderID]?[category] = nil }
            throw error
        }
    }
}
