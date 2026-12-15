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
    private var assignedOrders: [DeliveryOrder] = []
    private(set) var hasLoaded = false
    private(set) var refreshFailure: DeliveryClient.Failure?
    private(set) var isRefreshing = false
    private(set) var isConfirming = false
    private(set) var pending: Handoff?
    private(set) var notice: Notice?
    private var assignmentAlerts: Set<UUID> = []
    private var currentActivity: DeliveryActivity?
    private(set) var activityFailure: DeliveryClient.Failure?
    private(set) var isUpdatingActivity = false
    private(set) var pendingActivity: DeliveryActivityChange?
    private var activityHolds: Set<UUID> = []

    var isPaidPilot: Bool { client.isPaidPilot }

    // A view or request may outlive sign-out. Never expose the previous session's
    // destinations, alerts or delivery history through a retained model.
    var orders: [DeliveryOrder] { stillSignedIn ? assignedOrders : [] }
    var newAssignmentIDs: Set<UUID> { stillSignedIn ? assignmentAlerts : [] }
    var activity: DeliveryActivity? { stillSignedIn ? currentActivity : nil }

    func dismissAssignmentAlerts() {
        assignmentAlerts.removeAll()
    }

    private var handoffKey: String {
        let project = client.handoffNamespace.map { "\($0)." } ?? ""
        return "delivery.handoff.v1.\(project)\(ownerID.uuidString)"
    }

    private var activityKey: String { "delivery.staging.activity.v1.\(ownerID.uuidString)" }

    init(client: DeliveryClient, account: PhoneAccountModel, ownerID: UUID, defaults: UserDefaults = .standard) {
        self.client = client
        self.account = account
        self.ownerID = ownerID
        self.sessionID = account.sessionID
        self.defaults = defaults
        if let data = defaults.data(forKey: handoffKey) {
            pending = try? JSONDecoder().decode(Handoff.self, from: data)
        }
        if client.mode == .staging, let data = defaults.data(forKey: activityKey) {
            pendingActivity = try? JSONDecoder().decode(DeliveryActivityChange.self, from: data)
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

    func isDeliveryHeld(_ orderID: UUID) -> Bool {
        isRecallHeld(orderID) || isLotDateHeld(orderID) || activityHolds.contains(orderID) ||
            orders.contains { $0.id == orderID && $0.stockHold }
    }

    func canSubmitHandoff(_ orderID: UUID) -> Bool {
        guard stillSignedIn, !requiresReauthorization, !isDeliveryHeld(orderID),
              pending == nil || pending?.orderID == orderID else { return false }
        if client.isPaidPilot {
            guard hasLoaded, refreshFailure == nil else { return false }
        } else if pending != nil {
            // A lost response may already have removed this parcel from the queue.
            // Replay only the original request, with current access to both reads.
            return hasLoaded && refreshFailure == nil && activity != nil
        }
        return orders.contains { $0.id == orderID && $0.canConfirmDelivery }
    }

    func refresh() async {
        guard !isRefreshing, !isConfirming, !isUpdatingActivity else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        do {
            let session = try await currentSession()
            let orders = try await client.orders(accessToken: session.accessToken, riderID: ownerID)
            try Task.checkCancellation()
            guard stillSignedIn else { return }
            // Check workspace access before publishing the queue, including on a refresh
            // after a previously revoked session. No staging calls in the paid client.
            let snapshot = client.mode == .staging ? await readActivity(accessToken: session.accessToken) : nil
            if case let .failure(failure) = snapshot,
               requiresReauthorization || pending != nil || failure == .forbidden || failure == .sessionExpired {
                throw failure
            }
            try Task.checkCancellation()
            guard stillSignedIn else { return }
            let assigned = Set(orders.map(\.id))
            if hasLoaded && client.mode == .staging {
                assignmentAlerts.formUnion(assigned.subtracting(assignedOrders.map(\.id)))
            }
            assignmentAlerts.formIntersection(assigned)
            assignedOrders = orders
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
            if let snapshot { applyActivity(snapshot) }
        } catch {
            guard account.sessionID == sessionID else { return }
            let failure = error as? DeliveryClient.Failure ?? .requestFailed
            if failure == .forbidden || failure == .sessionExpired {
                invalidateAccess(failure)
                return
            }
            // A timeout or malformed response is not evidence of renewed access.
            guard !Task.isCancelled, !requiresReauthorization else { return }
            if client.mode == .staging {
                currentActivity = nil
                activityFailure = failure
            }
            refreshFailure = failure
        }
    }

    private var stillSignedIn: Bool {
        guard account.sessionID == sessionID, let session = account.activeSession,
              client.accepts(session, riderID: ownerID) else { return false }
        return true
    }

    private var requiresReauthorization: Bool {
        refreshFailure == .forbidden || refreshFailure == .sessionExpired
    }

    private func invalidateAccess(_ failure: DeliveryClient.Failure) {
        assignedOrders.removeAll()
        assignmentAlerts.removeAll()
        activityHolds.removeAll()
        notice = nil
        hasLoaded = false
        currentActivity = nil
        activityFailure = failure
        refreshFailure = failure
    }

    private var canStartChange: Bool {
        client.mode == .staging && stillSignedIn && hasLoaded && refreshFailure == nil &&
            activity != nil && pendingActivity == nil && !isUpdatingActivity && !isConfirming && !isRefreshing
    }

    func canAcknowledgePickup(_ orderID: UUID) -> Bool {
        guard canStartChange, let assignment = activity?.assignments[orderID],
              orders.contains(where: assignment.matches) else { return false }
        return assignment.pickedUpAt == nil && !isDeliveryHeld(orderID) && pending?.orderID != orderID
    }

    func canReportIssue(_ orderID: UUID) -> Bool {
        guard canStartChange, let assignment = activity?.assignments[orderID],
              orders.contains(where: assignment.matches) else { return false }
        return assignment.issues.count < DeliveryIssueCategory.allCases.count
    }

    func setAvailable(_ available: Bool) async {
        guard canStartChange, activity?.isAvailable != available else { return }
        await submit(DeliveryActivityChange(.availability(available)))
    }

    func acknowledgePickup(_ orderID: UUID) async {
        guard canAcknowledgePickup(orderID), let assignment = activity?.assignments[orderID] else { return }
        await submit(DeliveryActivityChange(.pickup(orderID, assignment.revision)))
    }

    func reportIssue(_ orderID: UUID, category: DeliveryIssueCategory) async {
        guard canReportIssue(orderID), let assignment = activity?.assignments[orderID],
              !assignment.issues.contains(where: { $0.category == category }) else { return }
        await submit(DeliveryActivityChange(.report(orderID, assignment.revision, category)))
    }

    func retryActivity() async {
        guard let change = pendingActivity, !isRefreshing, !isConfirming, !isUpdatingActivity else { return }
        // Reconcile a possible commit or reassignment before replaying the same request.
        await refresh()
        guard pendingActivity == change, activity != nil, refreshFailure == nil, !Task.isCancelled else { return }
        await submit(change)
    }

    private func submit(_ change: DeliveryActivityChange) async {
        isUpdatingActivity = true
        defer { isUpdatingActivity = false }
        do {
            let session = try await currentSession()
            defaults.set(try JSONEncoder().encode(change), forKey: activityKey)
            pendingActivity = change
            try await client.submit(change, accessToken: session.accessToken)
            guard stillSignedIn else { return }
            clearActivityChange()
            applyActivity(await readActivity(accessToken: session.accessToken))
        } catch {
            guard account.sessionID == sessionID else { return }
            let failure = error as? DeliveryClient.Failure ?? .requestFailed
            if failure != .requestFailed && failure != .sessionExpired { clearActivityChange() }
            currentActivity = nil
            activityFailure = failure
            if failure == .forbidden || failure == .sessionExpired { invalidateAccess(failure) }
            if failure == .staleOrder, let orderID = change.orderID {
                // A changed assignment or hold requires new queue evidence before navigation.
                assignedOrders.removeAll { $0.id == orderID }
                assignmentAlerts.remove(orderID)
                refreshFailure = failure
            }
        }
    }

    private func clearActivityChange() {
        defaults.removeObject(forKey: activityKey)
        pendingActivity = nil
    }

    private func readActivity(accessToken: String) async -> Result<DeliveryActivity, DeliveryClient.Failure> {
        do {
            return .success(try await client.activity(accessToken: accessToken))
        } catch {
            return .failure(error as? DeliveryClient.Failure ?? .requestFailed)
        }
    }

    private func applyActivity(_ snapshot: Result<DeliveryActivity, DeliveryClient.Failure>) {
        guard stillSignedIn else { return }
        do {
            let latest = try snapshot.get()
            try Task.checkCancellation()
            // The queue and workspace are separate snapshots. Never bind a pickup or issue
            // to a previous assignment, even if the parcel has returned to the same rider.
            let active = orders.filter(\.isTestOrder)
            let mismatches = active.filter { latest.assignments[$0.id]?.matches($0) != true }
            guard mismatches.isEmpty else {
                let ids = Set(mismatches.map(\.id))
                assignedOrders.removeAll { ids.contains($0.id) }
                assignmentAlerts.subtract(ids)
                refreshFailure = .staleOrder
                throw DeliveryClient.Failure.staleOrder
            }
            guard latest.assignments.count == active.count else { throw DeliveryClient.Failure.staleOrder }
            activityHolds = Set(latest.assignments.values.filter(\.onHold).map(\.orderID))
            currentActivity = latest
            activityFailure = nil
            if let change = pendingActivity {
                switch change.action {
                case let .availability(value):
                    if latest.isAvailable == value { clearActivityChange() }
                case let .pickup(id, revision):
                    let assignment = latest.assignments[id]
                    if assignment?.revision != revision || assignment?.pickedUpAt != nil || isDeliveryHeld(id) {
                        clearActivityChange()
                    }
                case let .report(id, revision, category):
                    if latest.assignments[id]?.revision != revision || latest.reportedIssues[id]?.contains(category) == true {
                        clearActivityChange()
                    }
                }
            }
        } catch {
            guard account.sessionID == sessionID else { return }
            let failure = error as? DeliveryClient.Failure ?? .requestFailed
            currentActivity = nil
            activityFailure = failure
            if failure == .forbidden || failure == .sessionExpired { invalidateAccess(failure) }
        }
    }

    func confirm(_ orderID: UUID, pin: String) async {
        guard !isConfirming, !isRefreshing, !isUpdatingActivity, DeliveryClient.isValidPIN(pin) else { return }
        if client.mode == .staging, pending?.orderID == orderID, !hasLoaded, !requiresReauthorization {
            // A restored idempotency key is not proof that this session still has access.
            await refresh()
        }
        guard !Task.isCancelled, !isConfirming, !isRefreshing, !isUpdatingActivity,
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
            guard stillSignedIn else { return }
            clearHandoff()
            assignedOrders.removeAll { $0.id == orderID }
            assignmentAlerts.remove(orderID)
            notice = .finished(orderID)
            if client.mode == .staging {
                applyActivity(await readActivity(accessToken: session.accessToken))
            }
        } catch {
            guard account.sessionID == sessionID else { return }
            let failure = error as? DeliveryClient.Failure ?? .requestFailed
            switch failure {
            case .requestFailed:
                if pending == nil { notice = .handoff(orderID, failure) }
            case .forbidden, .sessionExpired:
                // A denied handoff can signal revocation across the entire hub.
                // On expiry retain only the existing idempotent retry metadata.
                if failure == .forbidden { clearHandoff() }
                invalidateAccess(failure)
            case .recallHold:
                updateHolds(recall: true)
            case .lotDateHold:
                updateHolds(lotDate: true)
            case .staleOrder:
                clearHandoff()
                assignedOrders.removeAll { $0.id == orderID }
                assignmentAlerts.remove(orderID)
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
