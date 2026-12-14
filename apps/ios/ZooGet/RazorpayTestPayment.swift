import Foundation
import Observation

enum RazorpayPaymentMode: String {
    case stagingTest = "test"
    case pilotLive = "live"

    func acceptsKey(_ key: String) -> Bool {
        key.range(of: "\\Arzp_\(rawValue)_[A-Za-z0-9]+\\z", options: .regularExpression) != nil
    }
}

struct RazorpayPaymentAttempt: Codable, Equatable {
    let reservationID: UUID
    let amountPaise: Int
    let expiresAt: Date
    let productIDs: [String]
    var quoteID: UUID?
    var providerOrderID: String?
    var productQuantities: [String: Int]?
    var checkoutWasIssued = false

    init(reservation: CheckoutReservation) {
        reservationID = reservation.id
        amountPaise = reservation.subtotalPaise
        expiresAt = reservation.expiresAt
        productIDs = reservation.items.map { $0.id.uuidString.lowercased() }
    }

    init?(reservation: CheckoutReservation, quote: PilotCheckoutQuote, now: Date) {
        guard quote.acceptedAt != nil, quote.matches(reservation, at: now),
              Set(reservation.items.map(\.id)).count == reservation.items.count else { return nil }
        reservationID = reservation.id
        amountPaise = quote.payablePaise
        expiresAt = quote.expiresAt
        productIDs = reservation.items.map { $0.id.uuidString.lowercased() }
        productQuantities = Dictionary(uniqueKeysWithValues: reservation.items.map {
            ($0.id.uuidString.lowercased(), $0.quantity)
        })
        quoteID = quote.id
    }
}

struct RazorpayPaymentPresentation: Identifiable, Equatable {
    let id = UUID()
    let keyID: String
    let providerOrderID: String
    let amountPaise: Int
    let expiresAt: Date
    var mode: RazorpayPaymentMode = .stagingTest
}

struct RazorpayPaymentReceipt {
    let providerOrderID: String
    let providerPaymentID: String
    let signature: String
}

enum RazorpayPaymentError: Error, Equatable {
    case disabled, forbidden, unauthorized, expired, unbound, paymentPending, invalidResponse, requestFailed
}

struct RazorpayPaymentClient {
    struct Gateway: Equatable {
        let keyID: String
        let providerOrderID: String
    }

    enum Status: Equatable {
        case pending(Gateway?)
        case confirmed(UUID)
        case refundRequired
    }

    private struct Response: Decodable {
        struct GatewayFields: Decodable {
            let keyId: String
            let orderId: String
        }

        enum StatusField: String, Decodable {
            case pending, confirmed, refundRequired = "refund_required"
        }

        let reservationId: UUID
        let status: StatusField
        let orderId: UUID?
        let amountPaise: Int
        let currency: String
        let gateway: GatewayFields?
        let mode: String?
        let quoteId: UUID?
    }

    private struct ServerError: Decodable {
        let code: String
    }

    private enum Action: String {
        case start, status, confirm
    }

    private let baseURL: URL
    private let key: String
    private let transport: (URLRequest) async throws -> (Data, URLResponse)
    let enabled: Bool
    let mode: RazorpayPaymentMode

    init(
        baseURL: URL,
        key: String,
        optedIn: Bool,
        pilotProjectURL: String? = nil,
        transport: @escaping (URLRequest) async throws -> (Data, URLResponse) = {
            try await ZooGetHTTPTransport.session.data(for: $0)
        }
    ) {
        self.baseURL = baseURL
        self.key = key
        self.transport = transport
        let project = baseURL.absoluteString
        let staging = project == "https://ylmsejecbgavymaqscjt.supabase.co"
        let pilot = !staging && pilotProjectURL?.trimmingCharacters(in: .whitespacesAndNewlines) == project &&
            project.range(of: #"\Ahttps://[a-z0-9]{20}\.supabase\.co\z"#, options: .regularExpression) != nil
        mode = pilot ? .pilotLive : .stagingTest
        enabled = optedIn && (staging || pilot) &&
            key.hasPrefix("sb_publishable_") && key.count > "sb_publishable_".count
    }

    func start(_ attempt: RazorpayPaymentAttempt, accessToken: String) async throws -> Status {
        try await request(.start, attempt: attempt, accessToken: accessToken)
    }

    func status(_ attempt: RazorpayPaymentAttempt, accessToken: String) async throws -> Status {
        try await request(.status, attempt: attempt, accessToken: accessToken)
    }

    func confirm(
        _ attempt: RazorpayPaymentAttempt,
        receipt: RazorpayPaymentReceipt,
        accessToken: String
    ) async throws -> Status {
        guard receipt.providerOrderID.range(of: #"\Aorder_[A-Za-z0-9]{1,64}\z"#, options: .regularExpression) != nil,
              mode == .stagingTest || receipt.providerOrderID == attempt.providerOrderID,
              receipt.providerPaymentID.range(of: #"\Apay_[A-Za-z0-9]{1,64}\z"#, options: .regularExpression) != nil,
              receipt.signature.range(of: #"\A[A-Fa-f0-9]{64}\z"#, options: .regularExpression) != nil else {
            throw RazorpayPaymentError.invalidResponse
        }
        return try await request(.confirm, attempt: attempt, receipt: receipt, accessToken: accessToken)
    }

    private func request(
        _ action: Action,
        attempt: RazorpayPaymentAttempt,
        receipt: RazorpayPaymentReceipt? = nil,
        accessToken: String
    ) async throws -> Status {
        guard enabled else { throw RazorpayPaymentError.disabled }
        guard !accessToken.isEmpty else { throw RazorpayPaymentError.unauthorized }
        guard attempt.amountPaise >= 100, (attempt.quoteID != nil) == (mode == .pilotLive) else {
            throw RazorpayPaymentError.invalidResponse
        }

        let name = mode == .pilotLive ? "pilot-checkout-payment" : "checkout-payment"
        let endpoint = baseURL.appending(path: "functions/v1/\(name)")
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(key, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        var body = ["action": action.rawValue, "reservationId": attempt.reservationID.uuidString.lowercased()]
        if let quoteID = attempt.quoteID { body["quoteId"] = quoteID.uuidString.lowercased() }
        if let receipt {
            body["providerOrderId"] = receipt.providerOrderID
            body["providerPaymentId"] = receipt.providerPaymentID
            body["providerSignature"] = receipt.signature
        }
        request.httpBody = try JSONEncoder().encode(body)

        let (data, response) = try await transport(request)
        guard let http = response as? HTTPURLResponse else { throw RazorpayPaymentError.requestFailed }
        guard http.statusCode == 200 else {
            let code = (try? JSONDecoder().decode(ServerError.self, from: data))?.code
            switch (http.statusCode, code) {
            case (401, _): throw RazorpayPaymentError.unauthorized
            case (403, "forbidden"): throw RazorpayPaymentError.forbidden
            case (404, "reservation_expired") where mode == .pilotLive && action == .status:
                throw RazorpayPaymentError.unbound
            case (404, "reservation_expired"), (409, "reservation_expired"): throw RazorpayPaymentError.expired
            case (_, "payment_disabled"), (_, "checkout_closed"): throw RazorpayPaymentError.disabled
            case (503, "payment_pending"): throw RazorpayPaymentError.paymentPending
            default: throw RazorpayPaymentError.requestFailed
            }
        }

        guard let result = try? JSONDecoder().decode(Response.self, from: data),
              result.reservationId == attempt.reservationID, result.amountPaise == attempt.amountPaise,
              result.currency == "INR" else { throw RazorpayPaymentError.invalidResponse }
        if mode == .pilotLive {
            guard result.mode == mode.rawValue, result.quoteId == attempt.quoteID else {
                throw RazorpayPaymentError.invalidResponse
            }
        }
        switch result.status {
        case .confirmed:
            guard let orderID = result.orderId, result.gateway == nil else { throw RazorpayPaymentError.invalidResponse }
            return .confirmed(orderID)
        case .refundRequired:
            guard result.orderId == nil, result.gateway == nil else { throw RazorpayPaymentError.invalidResponse }
            return .refundRequired
        case .pending:
            guard result.orderId == nil else { throw RazorpayPaymentError.invalidResponse }
            if action == .start {
                guard let gateway = result.gateway,
                      mode.acceptsKey(gateway.keyId),
                      attempt.providerOrderID == nil || gateway.orderId == attempt.providerOrderID,
                      gateway.orderId.range(of: #"\Aorder_[A-Za-z0-9]{1,64}\z"#, options: .regularExpression) != nil else {
                    throw RazorpayPaymentError.invalidResponse
                }
                return .pending(Gateway(keyID: gateway.keyId, providerOrderID: gateway.orderId))
            }
            guard result.gateway == nil else { throw RazorpayPaymentError.invalidResponse }
            return .pending(nil)
        }
    }
}

@MainActor
@Observable
final class RazorpayPaymentFlow {
    enum State: Equatable {
        case idle, working, presenting(RazorpayPaymentPresentation), pending, expiredUnpaid
        case confirmed(UUID), refundRequired, failed(RazorpayPaymentError)
    }

    struct Confirmation {
        let orderID: UUID
        let attempt: RazorpayPaymentAttempt
    }

    private struct PilotJournal: Codable {
        var current: RazorpayPaymentAttempt?
        var previous: [RazorpayPaymentAttempt] = []
    }

    private let client: RazorpayPaymentClient
    private let defaults: UserDefaults
    private let now: () -> Date
    private var currentScope: String?
    private var currentState = State.idle
    private var attempts: [String: RazorpayPaymentAttempt] = [:]
    private var pilotJournals: [String: PilotJournal] = [:]
    private var previousResults: [String: [UUID: State]] = [:]
    private(set) var checkingPrevious = false

    init(client: RazorpayPaymentClient, defaults: UserDefaults, now: @escaping () -> Date = Date.init) {
        self.client = client
        self.defaults = defaults
        self.now = now
    }

    func state(for scope: String?) -> State {
        guard let scope, client.enabled else { return .idle }
        if scope == currentScope { return currentState }
        return pending(for: scope) == nil ? .idle : .pending
    }

    func pending(for scope: String?) -> RazorpayPaymentAttempt? {
        guard let scope, client.enabled else { return nil }
        if client.mode == .pilotLive { return pilotJournal(scope).current }
        if let attempt = attempts[scope] { return attempt }
        guard let data = defaults.data(forKey: storageKey(scope)) else { return nil }
        return try? JSONDecoder().decode(RazorpayPaymentAttempt.self, from: data)
    }

    func previous(for scope: String?) -> [RazorpayPaymentAttempt] {
        guard let scope, client.enabled, client.mode == .pilotLive else { return [] }
        return pilotJournal(scope).previous
    }

    func previousState(for reservationID: UUID, scope: String?) -> State {
        guard let scope else { return .idle }
        return previousResults[scope]?[reservationID] ?? .pending
    }

    func continueShopping(scope: String) {
        guard client.mode == .pilotLive, canBegin, let attempt = pending(for: scope), attempt.expiresAt <= now() else {
            return
        }
        var journal = pilotJournal(scope)
        journal.previous.append(attempt)
        journal.current = nil
        if savePilotJournal(journal, scope: scope) { update(.idle, scope: scope) }
    }

    func reconcilePrevious(reservationID: UUID, scope: String, accessToken: String) async {
        guard canBegin, let attempt = previous(for: scope).first(where: { $0.reservationID == reservationID }) else {
            return
        }
        checkingPrevious = true
        previousResults[scope, default: [:]][reservationID] = .working
        defer { checkingPrevious = false }
        let result: State
        do {
            switch try await client.status(attempt, accessToken: accessToken) {
            case let .confirmed(orderID):
                result = .confirmed(orderID)
            case .refundRequired:
                result = .refundRequired
            case .pending:
                result = .pending
            }
        } catch {
            let failure = error as? RazorpayPaymentError ?? .requestFailed
            result = failure == .unbound && !attempt.checkoutWasIssued && attempt.expiresAt <= now()
                ? .expiredUnpaid : .failed(failure)
        }
        previousResults[scope, default: [:]][reservationID] = result
    }

    func acknowledgePrevious(reservationID: UUID, scope: String) {
        switch previousState(for: reservationID, scope: scope) {
        case .confirmed, .refundRequired, .expiredUnpaid:
            var journal = pilotJournal(scope)
            journal.previous.removeAll { $0.reservationID == reservationID }
            if savePilotJournal(journal, scope: scope) { previousResults[scope]?[reservationID] = nil }
        default:
            break
        }
    }

    func start(
        _ reservation: CheckoutReservation?, acceptedQuote: PilotCheckoutQuote? = nil, scope: String, accessToken: String
    ) async -> Confirmation? {
        let newAttempt = reservation.flatMap { hold -> RazorpayPaymentAttempt? in
            if client.mode == .stagingTest { return RazorpayPaymentAttempt(reservation: hold) }
            guard let acceptedQuote else { return nil }
            return RazorpayPaymentAttempt(reservation: hold, quote: acceptedQuote, now: now())
        }
        guard client.enabled, canBegin,
              let attempt = pending(for: scope) ?? newAttempt,
              reservation == nil || reservation?.id == attempt.reservationID,
              acceptedQuote == nil || acceptedQuote?.id == attempt.quoteID else { return nil }
        guard attempt.expiresAt > now() else {
            update(.failed(.expired), scope: scope)
            return nil
        }

        update(.working, scope: scope)
        guard save(attempt, scope: scope) else {
            update(.failed(.requestFailed), scope: scope)
            return nil
        }
        do {
            let status = try await client.start(attempt, accessToken: accessToken)
            if case let .pending(gateway?) = status, attempt.expiresAt > now() {
                var issuedAttempt = attempt
                issuedAttempt.checkoutWasIssued = true
                if client.mode == .pilotLive { issuedAttempt.providerOrderID = gateway.providerOrderID }
                guard save(issuedAttempt, scope: scope) else {
                    update(.failed(.requestFailed), scope: scope)
                    return nil
                }
                update(.presenting(RazorpayPaymentPresentation(
                    keyID: gateway.keyID, providerOrderID: gateway.providerOrderID,
                    amountPaise: attempt.amountPaise, expiresAt: attempt.expiresAt, mode: client.mode
                )), scope: scope)
                return nil
            }
            return finish(status, attempt: attempt, scope: scope)
        } catch {
            let failure = error as? RazorpayPaymentError ?? .requestFailed
            if client.mode == .stagingTest && !attempt.checkoutWasIssued && [.disabled, .forbidden, .expired].contains(failure) {
                clear(scope)
            }
            update(.failed(failure), scope: scope)
            return nil
        }
    }

    func reconcile(scope: String, accessToken: String) async -> Confirmation? {
        guard canBegin, let attempt = pending(for: scope) else { return nil }
        update(.working, scope: scope)
        do {
            let status = try await client.status(attempt, accessToken: accessToken)
            return finish(status, attempt: attempt, scope: scope, checkedStatus: true)
        } catch {
            let failure = error as? RazorpayPaymentError ?? .requestFailed
            if client.mode == .pilotLive {
                if failure == .unbound, !attempt.checkoutWasIssued, attempt.expiresAt <= now() { clear(scope) }
            } else if failure == .expired || (!attempt.checkoutWasIssued && [.disabled, .forbidden].contains(failure)) {
                clear(scope)
            }
            update(.failed(failure), scope: scope)
            return nil
        }
    }

    func confirm(
        _ receipt: RazorpayPaymentReceipt,
        presentation: RazorpayPaymentPresentation,
        scope: String,
        accessToken: String
    ) async -> Confirmation? {
        guard state(for: scope) == .presenting(presentation), let attempt = pending(for: scope) else { return nil }
        guard receipt.providerOrderID == presentation.providerOrderID else {
            update(.failed(.invalidResponse), scope: scope)
            return nil
        }
        update(.working, scope: scope)
        do {
            let status = try await client.confirm(attempt, receipt: receipt, accessToken: accessToken)
            return finish(status, attempt: attempt, scope: scope)
        } catch {
            update(.failed(error as? RazorpayPaymentError ?? .requestFailed), scope: scope)
            return nil
        }
    }

    func dismiss(_ presentation: RazorpayPaymentPresentation, scope: String) {
        guard state(for: scope) == .presenting(presentation) else { return }
        update(.pending, scope: scope)
    }

    func acknowledgeConfirmation(_ confirmation: Confirmation, scope: String) {
        guard state(for: scope) == .confirmed(confirmation.orderID),
              pending(for: scope)?.reservationID == confirmation.attempt.reservationID else { return }
        clear(scope)
    }

    func discardExpired(scope: String) {
        guard state(for: scope) == .expiredUnpaid else { return }
        clear(scope)
        update(.idle, scope: scope)
    }

    func resetResult(scope: String) {
        guard canBegin, pending(for: scope) == nil else { return }
        update(.idle, scope: scope)
    }

    private var canBegin: Bool {
        if checkingPrevious { return false }
        return switch currentState {
        case .working, .presenting: false
        default: true
        }
    }

    private func finish(
        _ status: RazorpayPaymentClient.Status,
        attempt: RazorpayPaymentAttempt,
        scope: String,
        checkedStatus: Bool = false
    ) -> Confirmation? {
        switch status {
        case .confirmed(let orderID):
            update(.confirmed(orderID), scope: scope)
            return Confirmation(orderID: orderID, attempt: attempt)
        case .refundRequired:
            clear(scope)
            update(.refundRequired, scope: scope)
        case .pending:
            let testHoldExpired = client.mode == .stagingTest && checkedStatus && attempt.expiresAt <= now()
            update(testHoldExpired ? .expiredUnpaid : .pending, scope: scope)
        }
        return nil
    }

    private func update(_ state: State, scope: String) {
        currentScope = scope
        currentState = state
    }

    private func storageKey(_ scope: String) -> String {
        client.mode == .pilotLive ? "\(scope).razorpay-pilot-payment" : "\(scope).razorpay-test-payment"
    }

    private func pilotJournal(_ scope: String) -> PilotJournal {
        if let journal = pilotJournals[scope] { return journal }
        guard let data = defaults.data(forKey: storageKey(scope)) else { return PilotJournal() }
        if let journal = try? JSONDecoder().decode(PilotJournal.self, from: data) { return journal }
        return PilotJournal(current: try? JSONDecoder().decode(RazorpayPaymentAttempt.self, from: data))
    }

    @discardableResult
    private func savePilotJournal(_ journal: PilotJournal, scope: String) -> Bool {
        guard let data = try? JSONEncoder().encode(journal) else { return false }
        defaults.set(data, forKey: storageKey(scope))
        pilotJournals[scope] = journal
        return true
    }

    private func save(_ attempt: RazorpayPaymentAttempt, scope: String) -> Bool {
        if client.mode == .pilotLive {
            var journal = pilotJournal(scope)
            journal.current = attempt
            return savePilotJournal(journal, scope: scope)
        }
        guard let data = try? JSONEncoder().encode(attempt) else { return false }
        attempts[scope] = attempt
        defaults.set(data, forKey: storageKey(scope))
        return true
    }

    private func clear(_ scope: String) {
        if client.mode == .pilotLive {
            var journal = pilotJournal(scope)
            journal.current = nil
            savePilotJournal(journal, scope: scope)
            return
        }
        attempts.removeValue(forKey: scope)
        defaults.removeObject(forKey: storageKey(scope))
    }
}
