import CoreLocation
import Observation
import SwiftUI

enum LocationStatus {
    case checking, preview, permissionDenied, inside, outside, failed
}

@MainActor
@Observable
final class StorefrontModel {
    enum Catalog {
        case loading, unavailable, failed, ready([Product])
    }

    let configuration: StorefrontConfiguration
    let account: PhoneAccountModel?
    private let checkout: BasketReservation?
    private(set) var catalog: Catalog
    private var catalogSessionID: UUID?
    private var catalogRequestID: UUID?
    private(set) var catalogRefreshFailed = false
    var isRefreshingCatalog: Bool { catalogRequestID != nil }
    private var locationCheck: (sessionID: UUID, status: LocationStatus, coordinate: CLLocationCoordinate2D?)?
    private var previewLocationChecked = false
    private var savedBaskets: [String: [String: Int]] = [:]
    private var placingTestOrderFor: UUID?
    private var testOrderResult: (sessionID: UUID, state: StagingTestCheckoutState)?
    private let defaults: UserDefaults
    private let locationRequest = LocationRequest()
    private static let basketKey = "zooget.basket.v1"

    init(defaults: UserDefaults = .standard, configuration: StorefrontConfiguration = .read()) {
        self.defaults = defaults
        self.configuration = configuration
        switch configuration {
        case .preview:
            catalog = .ready(Product.samples)
            account = nil
            checkout = nil
        case .unavailable:
            catalog = .unavailable
            account = nil
            checkout = nil
        case let .connected(client):
            catalog = .loading
#if DEBUG
            if let testAccount = StorefrontFixture.account {
                account = testAccount
            } else {
                account = PhoneAccountModel(client: PhoneAuthClient(baseURL: client.baseURL, key: client.key))
            }
#else
            account = PhoneAccountModel(client: PhoneAuthClient(baseURL: client.baseURL, key: client.key))
#endif
            checkout = BasketReservation(client: client)
        }
    }

    private var activeSessionID: UUID? {
        guard let account, account.activeSession != nil else { return nil }
        return account.sessionID
    }

    private func isCurrentSession(_ id: UUID) -> Bool {
        account?.session != nil && account?.sessionID == id
    }

    private var basketKey: String? {
        switch configuration {
        case .preview: Self.basketKey
        case .unavailable: nil
        case let .connected(client): account?.activeSession.map { "\(Self.basketKey).\(client.baseURL.absoluteString).\($0.ownerID)" }
        }
    }

    var quantities: [String: Int] {
        guard let basketKey else { return [:] }
        return savedBaskets[basketKey] ?? defaults.dictionary(forKey: basketKey)?
            .compactMapValues { $0 as? Int }
            .filter { (1...99).contains($0.value) } ?? [:]
    }

    var locationStatus: LocationStatus? {
        if case .preview = configuration { return previewLocationChecked ? .preview : nil }
        return currentLocationCheck?.status
    }

    private var currentLocationCheck: (sessionID: UUID, status: LocationStatus, coordinate: CLLocationCoordinate2D?)? {
        guard let locationCheck, locationCheck.sessionID == activeSessionID else { return nil }
        return locationCheck
    }

    var products: [Product] {
        if case .connected = configuration {
            guard let activeSessionID, activeSessionID == catalogSessionID else { return [] }
        }
        if case let .ready(products) = catalog { return products }
        return []
    }

    var basket: [BasketLine] {
        let quantities = quantities
        return products.compactMap { product in
            guard let quantity = quantities[product.id] else { return nil }
            return BasketLine(product: product, quantity: quantity)
        }
    }

    var checkoutState: BasketReservation.State { checkout?.state(for: account?.activeSession?.ownerID) ?? .idle() }
    var reservation: CheckoutReservation? { checkoutState.reservation }
    var checkoutLocked: Bool { checkoutState.locked || checkout?.inFlight == true || pendingTestOrder != nil }
    var itemCount: Int { reservation?.items.reduce(0) { $0 + $1.quantity } ?? basket.reduce(0) { $0 + $1.quantity } }
    var subtotal: Int { basket.reduce(0) { $0 + $1.product.pricePaise * $1.quantity } }
    var canReserve: Bool {
        guard account?.activeSession != nil, checkout?.inFlight == false, pendingTestOrder == nil else { return false }
        switch checkoutState {
        case .retry: return true
        case .idle: return currentLocationCheck?.coordinate != nil && !basket.isEmpty
        default: return false
        }
    }
    var canCheckLocation: Bool {
        if case .unavailable = configuration { return false }
        return true
    }

    var stagingTestCheckoutEnabled: Bool {
        guard case let .connected(client) = configuration,
              let account, account.allowsStagingEmailSignIn, account.activeSession?.email != nil else { return false }
        return client.allowsStagingTestCheckout
    }

    private var testOrderAttemptKey: String? {
        guard stagingTestCheckoutEnabled, let basketKey else { return nil }
        return "\(basketKey).test-order"
    }

    private var pendingTestOrder: StagingTestOrderAttempt? {
        guard let testOrderAttemptKey, let data = defaults.data(forKey: testOrderAttemptKey) else { return nil }
        return try? JSONDecoder().decode(StagingTestOrderAttempt.self, from: data)
    }

    var testCheckoutState: StagingTestCheckoutState {
        guard stagingTestCheckoutEnabled, let sessionID = activeSessionID else { return .idle }
        if placingTestOrderFor == sessionID { return .placing }
        if let testOrderResult, testOrderResult.sessionID == sessionID { return testOrderResult.state }
        return pendingTestOrder == nil ? .idle : .retry
    }

    var canReleaseBasket: Bool {
        if case .held = checkoutState {
            return pendingTestOrder == nil && placingTestOrderFor == nil && account?.isBusy == false
        }
        return false
    }

    var canPlaceTestOrder: Bool {
        guard stagingTestCheckoutEnabled, placingTestOrderFor == nil,
              checkout?.inFlight == false, account?.isBusy == false else { return false }
        if pendingTestOrder != nil { return true }
        if case let .held(reservation, _) = checkoutState { return reservation.expiresAt > .now }
        return false
    }

    func loadCatalog() async {
        guard !Task.isCancelled, case let .connected(client) = configuration,
              let account, let session = account.activeSession else { return }
        let sessionID = account.sessionID
        let requestID = UUID()
        let hasProducts = !products.isEmpty
        if catalogSessionID != sessionID {
            catalog = .loading
            catalogSessionID = nil
        }
        catalogRequestID = requestID
        catalogRefreshFailed = false
        defer {
            if catalogRequestID == requestID { catalogRequestID = nil }
        }
        do {
            let products = try await client.catalog(accessToken: session.accessToken)
            guard !Task.isCancelled, catalogRequestID == requestID, activeSessionID == sessionID else { return }
            catalogSessionID = sessionID
            catalog = .ready(products)
        } catch {
            guard !Task.isCancelled, catalogRequestID == requestID, activeSessionID == sessionID else { return }
            if hasProducts {
                catalogRefreshFailed = true
            } else {
                catalog = .failed
            }
        }
    }

    func changeQuantity(for product: Product, by delta: Int) {
        guard let basketKey, !checkoutLocked else { return }
        testOrderResult = nil
        var quantities = quantities
        let quantity = min(99, max(0, (quantities[product.id] ?? 0) + delta))
        quantities[product.id] = quantity > 0 ? quantity : nil
        savedBaskets[basketKey] = quantities
        defaults.set(quantities, forKey: basketKey)
    }

    func checkLocation() async {
        guard locationStatus != .checking, !checkoutLocked else { return }
        switch configuration {
        case .preview:
            previewLocationChecked = true
        case .unavailable:
            break
        case let .connected(client):
            guard let sessionID = activeSessionID else { return }
            locationCheck = (sessionID, .checking, nil)
            do {
                let coordinate = try await currentCoordinate()
                guard isCurrentSession(sessionID) else { return }
                guard let session = account?.activeSession else {
                    locationCheck = nil
                    return
                }
                let inside = try await client.isServiceable(at: coordinate, accessToken: session.accessToken)
                guard isCurrentSession(sessionID) else { return }
                locationCheck = (sessionID, inside ? .inside : .outside, inside ? coordinate : nil)
            } catch LocationRequest.Failure.permissionDenied {
                if isCurrentSession(sessionID) { locationCheck = (sessionID, .permissionDenied, nil) }
            } catch {
                if isCurrentSession(sessionID) { locationCheck = (sessionID, .failed, nil) }
            }
        }
    }

    func reserveBasket() async {
        guard canReserve, let sessionID = activeSessionID, let account, !account.isBusy else { return }
        testOrderResult = nil
        await account.restoreSession()
        guard canReserve, sessionID == activeSessionID, let session = account.activeSession else { return }
        let items = basket.map { CheckoutAttempt.Item(productID: $0.product.id, quantity: $0.quantity) }
        await checkout?.reserve(for: session.ownerID, accessToken: session.accessToken, location: currentLocationCheck?.coordinate, items: items)
        if sessionID == activeSessionID, case .idle(.outsideZone) = checkoutState {
            locationCheck = (sessionID, .outside, nil)
        }
    }

    func releaseBasket() async {
        guard canReleaseBasket, let sessionID = activeSessionID, let account else { return }
        await account.restoreSession()
        guard canReleaseBasket, sessionID == activeSessionID, let session = account.activeSession else { return }
        await checkout?.release(for: session.ownerID, accessToken: session.accessToken)
    }

    func placeTestOrder() async {
        guard canPlaceTestOrder, let sessionID = activeSessionID, let account,
              let attemptKey = testOrderAttemptKey, let basketKey,
              case let .connected(client) = configuration else { return }
        guard let attempt = pendingTestOrder ?? reservation.map(StagingTestOrderAttempt.init(reservation:)),
              let data = try? JSONEncoder().encode(attempt) else { return }

        // Persist the hold identifier before sending so a relaunch can resolve the same order.
        defaults.set(data, forKey: attemptKey)
        testOrderResult = nil
        placingTestOrderFor = sessionID
        defer { placingTestOrderFor = nil }
        await account.restoreSession()
        guard sessionID == activeSessionID, let session = account.activeSession else { return }

        do {
            let order = try await client.placeStagingTestOrder(attempt, accessToken: session.accessToken)
            guard sessionID == activeSessionID else { return }
            let remaining = quantities.filter { !attempt.productIDs.contains($0.key.lowercased()) }
            defaults.set(remaining, forKey: basketKey)
            savedBaskets[basketKey] = remaining
            defaults.removeObject(forKey: attemptKey)
            checkout?.finishTestOrder(for: session.ownerID, reservationID: attempt.reservationID)
            testOrderResult = (sessionID, .confirmed(order.orderId))
        } catch let notice as StagingTestOrderNotice {
            guard sessionID == activeSessionID else { return }
            defaults.removeObject(forKey: attemptKey)
            checkout?.expireIfNeeded()
            testOrderResult = (sessionID, .rejected(notice))
        } catch {
            // An interrupted response may have followed confirmation. Leave the same attempt saved.
        }
    }

    func expireReservation() { checkout?.expireIfNeeded() }

    private func currentCoordinate() async throws -> CLLocationCoordinate2D {
#if DEBUG
        if let coordinate = StorefrontFixture.checkoutCoordinate { return coordinate }
#endif
        return try await locationRequest.coordinate()
    }
}

struct BasketLine: Identifiable {
    let product: Product
    let quantity: Int
    var id: Product.ID { product.id }
}

@MainActor
private final class LocationRequest: NSObject, CLLocationManagerDelegate {
    enum Failure: Error { case permissionDenied, unavailable }

    private let manager = CLLocationManager()
    private var pending: CheckedContinuation<CLLocationCoordinate2D, Error>?
    private var requestedLocation = false

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
    }

    func coordinate() async throws -> CLLocationCoordinate2D {
        try await withCheckedThrowingContinuation { continuation in
            guard pending == nil else {
                continuation.resume(throwing: Failure.unavailable)
                return
            }
            pending = continuation
            if manager.authorizationStatus == .notDetermined {
                manager.requestWhenInUseAuthorization()
            } else {
                continueAfterAuthorization()
            }
        }
    }

    private func continueAfterAuthorization() {
        guard pending != nil else { return }

        switch manager.authorizationStatus {
        case .notDetermined: break
        case .authorizedWhenInUse, .authorizedAlways:
            if !requestedLocation {
                requestedLocation = true
                manager.requestLocation()
            }
        case .denied, .restricted:
            finish(.failure(Failure.permissionDenied))
        @unknown default:
            finish(.failure(Failure.unavailable))
        }
    }

    private func finish(_ result: Result<CLLocationCoordinate2D, Error>) {
        let continuation = pending
        pending = nil
        requestedLocation = false
        continuation?.resume(with: result)
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in continueAfterAuthorization() }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let coordinate = locations.last?.coordinate
        Task { @MainActor in
            guard let coordinate else {
                finish(.failure(Failure.unavailable))
                return
            }
            finish(.success(coordinate))
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in finish(.failure(Failure.unavailable)) }
    }
}
