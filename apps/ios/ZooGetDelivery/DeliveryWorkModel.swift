import Foundation
import Observation

@MainActor
@Observable
final class DeliveryWorkModel {
    struct Handoff: Codable {
        let orderID: UUID
        let requestID: UUID
        var recallHeld: Bool? = nil
        var lotDateHeld: Bool? = nil
    }

    enum Notice {
        case handoff(UUID, DeliveryClient.Failure)
        case finished(UUID)
        case assignmentEnded(UUID)
    }

    private let client: DeliveryClient
    let account: PhoneAccountModel
    private let ownerID: UUID
    private let sessionID: UUID
    private let defaults: UserDefaults
    private(set) var orders: [DeliveryOrder] = []
    private(set) var hasLoaded = false
    private(set) var refreshFailure: DeliveryClient.Failure?
    private(set) var isRefreshing = false
    private(set) var isConfirming = false
    private(set) var pending: Handoff?
    private(set) var notice: Notice?

    private var handoffKey: String {
        let project = client.handoffNamespace.map { "\($0)." } ?? ""
        return "delivery.handoff.v1.\(project)\(ownerID.uuidString)"
    }

    init(client: DeliveryClient, account: PhoneAccountModel, ownerID: UUID, defaults: UserDefaults = .standard) {
        self.client = client
        self.account = account
        self.ownerID = ownerID
        self.sessionID = account.sessionID
        self.defaults = defaults
        if let data = defaults.data(forKey: handoffKey) {
            pending = try? JSONDecoder().decode(Handoff.self, from: data)
        }
    }

    func isRecallHeld(_ orderID: UUID) -> Bool {
        orders.contains { $0.id == orderID && $0.recallHold } ||
            (pending?.orderID == orderID && pending?.recallHeld == true)
    }

    func isLotDateHeld(_ orderID: UUID) -> Bool {
        orders.contains { $0.id == orderID && $0.lotDateHold } ||
            (pending?.orderID == orderID && pending?.lotDateHeld == true)
    }

    func canSubmitHandoff(_ orderID: UUID) -> Bool {
        guard !isRecallHeld(orderID), !isLotDateHeld(orderID), pending == nil || pending?.orderID == orderID else { return false }
        if client.isPaidPilot {
            guard hasLoaded, refreshFailure == nil else { return false }
        } else if pending != nil {
            return true
        }
        return orders.contains { $0.id == orderID && $0.canConfirmDelivery }
    }

    func refresh() async {
        guard !isRefreshing, !isConfirming else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        do {
            let session = try await currentSession()
            let orders = try await client.orders(accessToken: session.accessToken, riderID: ownerID)
            try Task.checkCancellation()
            guard account.sessionID == sessionID else { return }
            self.orders = orders
            hasLoaded = true
            refreshFailure = nil
            if let handoff = pending {
                if let assignment = orders.first(where: { $0.id == handoff.orderID }) {
                    updateHolds(recall: assignment.recallHold, lotDate: assignment.lotDateHold)
                } else if client.isPaidPilot {
                    clearHandoff()
                    notice = .assignmentEnded(handoff.orderID)
                }
            }
        } catch {
            guard !Task.isCancelled, account.sessionID == sessionID else { return }
            let failure = error as? DeliveryClient.Failure ?? .requestFailed
            if failure == .forbidden || failure == .sessionExpired { orders = [] }
            refreshFailure = failure
        }
    }

    func confirm(_ orderID: UUID, pin: String) async {
        guard !isConfirming, !isRefreshing, DeliveryClient.isValidPIN(pin),
              canSubmitHandoff(orderID) else { return }
        isConfirming = true
        defer { isConfirming = false }
        if case .handoff = notice { notice = nil }

        do {
            let session = try await currentSession()
            let handoff = pending ?? Handoff(orderID: orderID, requestID: UUID())
            // Store the request ID before sending it so a lost response can be checked after a relaunch.
            try saveHandoff(handoff)
            try await client.confirmDelivery(
                orderID: orderID,
                pin: pin,
                requestID: handoff.requestID,
                accessToken: session.accessToken,
                riderID: ownerID
            )
            clearHandoff()
            guard account.sessionID == sessionID else { return }
            orders.removeAll { $0.id == orderID }
            notice = .finished(orderID)
        } catch {
            guard account.sessionID == sessionID else { return }
            let failure = error as? DeliveryClient.Failure ?? .requestFailed
            switch failure {
            case .requestFailed:
                if pending == nil { notice = .handoff(orderID, failure) }
            case .sessionExpired:
                notice = .handoff(orderID, failure)
            case .recallHold:
                updateHolds(recall: true)
            case .lotDateHold:
                updateHolds(lotDate: true)
            case .forbidden, .staleOrder:
                clearHandoff()
                orders.removeAll { $0.id == orderID }
                notice = .handoff(orderID, failure)
            case .invalidPIN, .lockedPIN, .invalidRequest:
                clearHandoff()
                notice = .handoff(orderID, failure)
            }
        }
    }

    func dismissHandoffNotice(for orderID: UUID) {
        if case let .handoff(noticeID, _) = notice, noticeID == orderID { notice = nil }
    }

    private func clearHandoff() {
        defaults.removeObject(forKey: handoffKey)
        pending = nil
    }

    private func saveHandoff(_ handoff: Handoff) throws {
        defaults.set(try JSONEncoder().encode(handoff), forKey: handoffKey)
        pending = handoff
    }

    private func updateHolds(recall: Bool? = nil, lotDate: Bool? = nil) {
        guard var handoff = pending else { return }
        if let recall { handoff.recallHeld = recall }
        if let lotDate { handoff.lotDateHeld = lotDate }
        guard handoff.recallHeld != pending?.recallHeld || handoff.lotDateHeld != pending?.lotDateHeld else { return }
        pending = handoff
        try? saveHandoff(handoff)
    }

    private func currentSession() async throws -> PhoneSession {
        await account.restoreSession()
        try Task.checkCancellation()
        guard account.sessionID == sessionID, let session = account.activeSession,
              client.accepts(session, riderID: ownerID) else {
            throw DeliveryClient.Failure.sessionExpired
        }
        return session
    }
}
