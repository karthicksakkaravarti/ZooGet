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
    private(set) var locationStatus: LocationStatus?
    private var verifiedLocation: CLLocationCoordinate2D?
    private(set) var quantities: [String: Int]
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
            account = PhoneAccountModel(client: PhoneAuthClient(baseURL: client.baseURL, key: client.key))
            checkout = BasketReservation(client: client)
        }
        self.quantities = defaults.dictionary(forKey: Self.basketKey)?
            .compactMapValues { $0 as? Int }
            .filter { (1...99).contains($0.value) } ?? [:]
    }

    var products: [Product] {
        if case let .ready(products) = catalog { return products }
        return []
    }

    var basket: [BasketLine] {
        products.compactMap { product in
            guard let quantity = quantities[product.id] else { return nil }
            return BasketLine(product: product, quantity: quantity)
        }
    }

    var checkoutState: BasketReservation.State { checkout?.state(for: account?.session?.ownerID) ?? .idle() }
    var reservation: CheckoutReservation? { checkoutState.reservation }
    var checkoutLocked: Bool { checkoutState.locked || checkout?.inFlight == true }
    var itemCount: Int { reservation?.items.reduce(0) { $0 + $1.quantity } ?? basket.reduce(0) { $0 + $1.quantity } }
    var subtotal: Int { basket.reduce(0) { $0 + $1.product.pricePaise * $1.quantity } }
    var canReserve: Bool {
        guard account?.session != nil, checkout?.inFlight == false else { return false }
        switch checkoutState {
        case .retry: return true
        case .idle: return verifiedLocation != nil && !basket.isEmpty
        default: return false
        }
    }
    var canCheckLocation: Bool {
        if case .unavailable = configuration { return false }
        return true
    }

    func loadCatalog() async {
        guard case let .connected(client) = configuration else { return }
        catalog = .loading
        do {
            let products = try await client.catalog()
            if !Task.isCancelled { catalog = .ready(products) }
        } catch {
            if !Task.isCancelled { catalog = .failed }
        }
    }

    func changeQuantity(for product: Product, by delta: Int) {
        guard !checkoutLocked else { return }
        let quantity = min(99, max(0, (quantities[product.id] ?? 0) + delta))
        quantities[product.id] = quantity > 0 ? quantity : nil
        defaults.set(quantities, forKey: Self.basketKey)
    }

    func checkLocation() async {
        guard locationStatus != .checking, !checkoutLocked else { return }
        verifiedLocation = nil
        switch configuration {
        case .preview:
            locationStatus = .preview
        case .unavailable:
            break
        case let .connected(client):
            locationStatus = .checking
            do {
                let coordinate = try await locationRequest.coordinate()
                let inside = try await client.isServiceable(at: coordinate)
                if inside { verifiedLocation = coordinate }
                locationStatus = inside ? .inside : .outside
            } catch LocationRequest.Failure.permissionDenied {
                locationStatus = .permissionDenied
            } catch {
                locationStatus = .failed
            }
        }
    }

    func reserveBasket() async {
        guard canReserve, let account, !account.isBusy else { return }
        await account.restoreSession()
        guard let session = account.activeSession else { return }
        let items = basket.map { CheckoutAttempt.Item(productID: $0.product.id, quantity: $0.quantity) }
        await checkout?.reserve(for: session.ownerID, accessToken: session.accessToken, location: verifiedLocation, items: items)
        if case .idle(.outsideZone) = checkoutState {
            verifiedLocation = nil
            locationStatus = .outside
        }
    }

    func releaseBasket() async {
        guard reservation != nil, let account, !account.isBusy else { return }
        await account.restoreSession()
        guard let session = account.activeSession else { return }
        await checkout?.release(for: session.ownerID, accessToken: session.accessToken)
    }

    func expireReservation() { checkout?.expireIfNeeded() }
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
