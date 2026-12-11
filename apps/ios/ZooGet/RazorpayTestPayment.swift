import Foundation
import Observation

struct RazorpayTestPaymentAttempt: Codable, Equatable {
    let reservationID: UUID
    let amountPaise: Int
    let expiresAt: Date
    let productIDs: [String]
    var checkoutWasIssued = false

    init(reservation: CheckoutReservation) {
        reservationID = reservation.id
        amountPaise = reservation.subtotalPaise
        expiresAt = reservation.expiresAt
        productIDs = reservation.items.map { $0.id.uuidString.lowercased() }
    }
}

struct RazorpayTestPaymentPresentation: Identifiable, Equatable {
    let id = UUID()
    let keyID: String
    let providerOrderID: String
    let amountPaise: Int
    let expiresAt: Date
}

struct RazorpayTestPaymentReceipt {
    let providerOrderID: String
    let providerPaymentID: String
    let signature: String
}

enum RazorpayTestPaymentError: Error, Equatable {
    case disabled, forbidden, unauthorized, expired, paymentPending, invalidResponse, requestFailed
}

struct RazorpayTestPaymentClient {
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

    init(
        baseURL: URL,
        key: String,
        optedIn: Bool,
        transport: @escaping (URLRequest) async throws -> (Data, URLResponse) = {
            try await ZooGetHTTPTransport.session.data(for: $0)
        }
    ) {
        self.baseURL = baseURL
        self.key = key
        self.transport = transport
        enabled = optedIn && baseURL.absoluteString == "https://ylmsejecbgavymaqscjt.supabase.co" &&
            key.hasPrefix("sb_publishable_") && key.count > "sb_publishable_".count
    }

    func start(_ attempt: RazorpayTestPaymentAttempt, accessToken: String) async throws -> Status {
        try await request(.start, attempt: attempt, accessToken: accessToken)
    }

    func status(_ attempt: RazorpayTestPaymentAttempt, accessToken: String) async throws -> Status {
        try await request(.status, attempt: attempt, accessToken: accessToken)
    }

    func confirm(
        _ attempt: RazorpayTestPaymentAttempt,
        receipt: RazorpayTestPaymentReceipt,
        accessToken: String
    ) async throws -> Status {
        guard receipt.providerOrderID.range(of: #"\Aorder_[A-Za-z0-9]{1,64}\z"#, options: .regularExpression) != nil,
              receipt.providerPaymentID.range(of: #"\Apay_[A-Za-z0-9]{1,64}\z"#, options: .regularExpression) != nil,
              receipt.signature.range(of: #"\A[A-Fa-f0-9]{64}\z"#, options: .regularExpression) != nil else {
            throw RazorpayTestPaymentError.invalidResponse
        }
        return try await request(.confirm, attempt: attempt, receipt: receipt, accessToken: accessToken)
    }

    private func request(
        _ action: Action,
        attempt: RazorpayTestPaymentAttempt,
        receipt: RazorpayTestPaymentReceipt? = nil,
        accessToken: String
    ) async throws -> Status {
        guard enabled else { throw RazorpayTestPaymentError.disabled }
        guard !accessToken.isEmpty else { throw RazorpayTestPaymentError.unauthorized }
        guard attempt.amountPaise >= 100 else { throw RazorpayTestPaymentError.invalidResponse }

        let endpoint = baseURL.appending(path: "functions/v1/checkout-payment")
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(key, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        var body = ["action": action.rawValue, "reservationId": attempt.reservationID.uuidString.lowercased()]
        if let receipt {
            body["providerOrderId"] = receipt.providerOrderID
            body["providerPaymentId"] = receipt.providerPaymentID
            body["providerSignature"] = receipt.signature
        }
        request.httpBody = try JSONEncoder().encode(body)

        let (data, response) = try await transport(request)
        guard let http = response as? HTTPURLResponse else { throw RazorpayTestPaymentError.requestFailed }
        guard http.statusCode == 200 else {
            let code = (try? JSONDecoder().decode(ServerError.self, from: data))?.code
            switch (http.statusCode, code) {
            case (401, _): throw RazorpayTestPaymentError.unauthorized
            case (403, "forbidden"): throw RazorpayTestPaymentError.forbidden
            case (404, "reservation_expired"), (409, "reservation_expired"): throw RazorpayTestPaymentError.expired
            case (409, "payment_disabled"), (503, "payment_disabled"): throw RazorpayTestPaymentError.disabled
            case (503, "payment_pending"): throw RazorpayTestPaymentError.paymentPending
            default: throw RazorpayTestPaymentError.requestFailed
            }
        }

        guard let result = try? JSONDecoder().decode(Response.self, from: data),
              result.reservationId == attempt.reservationID, result.amountPaise == attempt.amountPaise,
              result.currency == "INR" else { throw RazorpayTestPaymentError.invalidResponse }
        switch result.status {
        case .confirmed:
            guard let orderID = result.orderId, result.gateway == nil else { throw RazorpayTestPaymentError.invalidResponse }
            return .confirmed(orderID)
        case .refundRequired:
            guard result.orderId == nil, result.gateway == nil else { throw RazorpayTestPaymentError.invalidResponse }
            return .refundRequired
        case .pending:
            guard result.orderId == nil else { throw RazorpayTestPaymentError.invalidResponse }
            if action == .start {
                guard let gateway = result.gateway,
                      gateway.keyId.range(of: #"\Arzp_test_[A-Za-z0-9]+\z"#, options: .regularExpression) != nil,
                      gateway.orderId.range(of: #"\Aorder_[A-Za-z0-9]{1,64}\z"#, options: .regularExpression) != nil else {
                    throw RazorpayTestPaymentError.invalidResponse
                }
                return .pending(Gateway(keyID: gateway.keyId, providerOrderID: gateway.orderId))
            }
            guard result.gateway == nil else { throw RazorpayTestPaymentError.invalidResponse }
            return .pending(nil)
        }
    }
}

@MainActor
@Observable
final class RazorpayTestCheckout {
    enum State: Equatable {
        case idle, working, presenting(RazorpayTestPaymentPresentation), pending, expiredUnpaid
        case confirmed(UUID), refundRequired, failed(RazorpayTestPaymentError)
    }

    struct Confirmation {
        let orderID: UUID
        let attempt: RazorpayTestPaymentAttempt
    }

    private let client: RazorpayTestPaymentClient
    private let defaults: UserDefaults
    private let now: () -> Date
    private var currentScope: String?
    private var currentState = State.idle
    private var attempts: [String: RazorpayTestPaymentAttempt] = [:]

    init(client: RazorpayTestPaymentClient, defaults: UserDefaults, now: @escaping () -> Date = Date.init) {
        self.client = client
        self.defaults = defaults
        self.now = now
    }

    func state(for scope: String?) -> State {
        guard let scope, client.enabled else { return .idle }
        if scope == currentScope { return currentState }
        return pending(for: scope) == nil ? .idle : .pending
    }

    func pending(for scope: String?) -> RazorpayTestPaymentAttempt? {
        guard let scope, client.enabled else { return nil }
        if let attempt = attempts[scope] { return attempt }
        guard let data = defaults.data(forKey: storageKey(scope)) else { return nil }
        return try? JSONDecoder().decode(RazorpayTestPaymentAttempt.self, from: data)
    }

    func start(_ reservation: CheckoutReservation?, scope: String, accessToken: String) async -> Confirmation? {
        guard client.enabled, canBegin,
              let attempt = pending(for: scope) ?? reservation.map(RazorpayTestPaymentAttempt.init(reservation:)),
              reservation == nil || reservation?.id == attempt.reservationID else { return nil }
        guard attempt.expiresAt > now() else {
            update(.failed(.expired), scope: scope)
            return nil
        }

        update(.working, scope: scope)
        save(attempt, scope: scope)
        do {
            let status = try await client.start(attempt, accessToken: accessToken)
            if case let .pending(gateway?) = status, attempt.expiresAt > now() {
                var issuedAttempt = attempt
                issuedAttempt.checkoutWasIssued = true
                save(issuedAttempt, scope: scope)
                update(.presenting(RazorpayTestPaymentPresentation(
                    keyID: gateway.keyID, providerOrderID: gateway.providerOrderID,
                    amountPaise: attempt.amountPaise, expiresAt: attempt.expiresAt
                )), scope: scope)
                return nil
            }
            return finish(status, attempt: attempt, scope: scope)
        } catch {
            let failure = error as? RazorpayTestPaymentError ?? .requestFailed
            if !attempt.checkoutWasIssued && [.disabled, .forbidden, .expired].contains(failure) {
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
            let failure = error as? RazorpayTestPaymentError ?? .requestFailed
            if failure == .expired || (!attempt.checkoutWasIssued && [.disabled, .forbidden].contains(failure)) {
                clear(scope)
            }
            update(.failed(failure), scope: scope)
            return nil
        }
    }

    func confirm(
        _ receipt: RazorpayTestPaymentReceipt,
        presentation: RazorpayTestPaymentPresentation,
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
            update(.failed(error as? RazorpayTestPaymentError ?? .requestFailed), scope: scope)
            return nil
        }
    }

    func dismiss(_ presentation: RazorpayTestPaymentPresentation, scope: String) {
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
        switch currentState {
        case .working, .presenting: false
        default: true
        }
    }

    private func finish(
        _ status: RazorpayTestPaymentClient.Status,
        attempt: RazorpayTestPaymentAttempt,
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
            update(checkedStatus && attempt.expiresAt <= now() ? .expiredUnpaid : .pending, scope: scope)
        }
        return nil
    }

    private func update(_ state: State, scope: String) {
        currentScope = scope
        currentState = state
    }

    private func storageKey(_ scope: String) -> String { "\(scope).razorpay-test-payment" }

    private func save(_ attempt: RazorpayTestPaymentAttempt, scope: String) {
        attempts[scope] = attempt
        if let data = try? JSONEncoder().encode(attempt) {
            defaults.set(data, forKey: storageKey(scope))
        }
    }

    private func clear(_ scope: String) {
        attempts.removeValue(forKey: scope)
        defaults.removeObject(forKey: storageKey(scope))
    }
}
