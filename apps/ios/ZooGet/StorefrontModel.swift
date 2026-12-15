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
    private let razorpayCheckout: RazorpayPaymentFlow?
    private(set) var catalog: Catalog
    private var catalogSessionID: UUID?
    private var catalogRequestID: UUID?
    private(set) var catalogRefreshFailed = false
    var isRefreshingCatalog: Bool { catalogRequestID != nil }
    private var locationCheck: (sessionID: UUID, status: LocationStatus, coordinate: CLLocationCoordinate2D?)?
    private var addressValidation: (sessionID: UUID, requestID: UUID)?
    private var previewLocationChecked = false
    private var savedBaskets: [String: [String: Int]] = [:]
    private var readUpdateKeys: [String: Set<String>] = [:]
    private var savedFavourites: [String: Set<String>] = [:]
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
            razorpayCheckout = nil
        case .unavailable:
            catalog = .unavailable
            account = nil
            checkout = nil
            razorpayCheckout = nil
        case let .connected(client):
            catalog = .loading
#if DEBUG
            if let testAccount = StorefrontFixture.account {
                account = testAccount
            } else {
                account = PhoneAccountModel(client: PhoneAuthClient(baseURL: client.baseURL, key: client.key), defaults: defaults)
            }
#else
            account = PhoneAccountModel(client: PhoneAuthClient(baseURL: client.baseURL, key: client.key), defaults: defaults)
#endif
            checkout = BasketReservation(client: client)
            let payments = client.razorpayPaymentClient
            razorpayCheckout = payments.enabled ? RazorpayPaymentFlow(client: payments, defaults: defaults) : nil
        }
        account?.onRevokedStagingDeletionReturn = { [weak self] ownerID in
            self?.clearRevokedCheckoutData(for: ownerID)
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
        case let .connected(client): account?.activeSession.map { Self.basketKey(for: $0.ownerID, baseURL: client.baseURL) }
        }
    }

    private static func basketKey(for ownerID: String, baseURL: URL) -> String {
        "\(basketKey).\(baseURL.absoluteString).\(ownerID)"
    }

    private func clearRevokedCheckoutData(for ownerID: String) {
        guard case let .connected(client) = configuration else { return }
        let scope = Self.basketKey(for: ownerID, baseURL: client.baseURL)
        defaults.removeObject(forKey: scope)
        defaults.removeObject(forKey: "\(scope).delivery-address")
        defaults.removeObject(forKey: "\(scope).favourites")
        defaults.removeObject(forKey: "\(scope).read-updates")
        readUpdateKeys.removeValue(forKey: scope)
        savedFavourites.removeValue(forKey: scope)
        savedBaskets.removeValue(forKey: scope)
        locationCheck = nil
        addressValidation = nil
        checkout?.clearLocalState(for: ownerID)
        // Revocation can also happen without deletion. Keep payment attempts available for reconciliation.
    }

    // Only IDs persist on this device. Prices and availability always come from the catalog.
    var favouriteIDs: Set<String> {
        guard let basketKey else { return [] }
        return savedFavourites[basketKey] ?? Set(defaults.stringArray(forKey: "\(basketKey).favourites") ?? [])
    }

    func toggleFavourite(_ product: Product) {
        guard let basketKey, products.contains(where: { $0.id == product.id }) else { return }
        var favourites = favouriteIDs
        if !favourites.insert(product.id).inserted { favourites.remove(product.id) }
        savedFavourites[basketKey] = favourites
        defaults.set(favourites.sorted(), forKey: "\(basketKey).favourites")
    }

    // Only opaque fingerprints for the current set of updates are persisted, never message content.
    var readOrderUpdates: Set<String> {
        guard let basketKey else { return [] }
        return readUpdateKeys[basketKey] ?? Set(defaults.stringArray(forKey: "\(basketKey).read-updates") ?? [])
    }

    func markOrderUpdatesRead(_ keys: Set<String>, visible: Set<String>) {
        guard let basketKey, !keys.isEmpty else { return }
        let read = readOrderUpdates.union(keys).intersection(visible)
        guard read != readOrderUpdates else { return }
        readUpdateKeys[basketKey] = read
        defaults.set(read.sorted(), forKey: "\(basketKey).read-updates")
    }

    var quantities: [String: Int] {
        guard let basketKey else { return [:] }
        return savedBaskets[basketKey] ?? defaults.dictionary(forKey: basketKey)?
            .compactMapValues { $0 as? Int }
            .filter { (1...99).contains($0.value) } ?? [:]
    }

    var locationStatus: LocationStatus? {
        if case .preview = configuration { return previewLocationChecked ? .preview : nil }
        if isCheckingDeliveryAddress { return .checking }
        return currentLocationCheck?.status
    }

    private var currentLocationCheck: (sessionID: UUID, status: LocationStatus, coordinate: CLLocationCoordinate2D?)? {
        guard let locationCheck, locationCheck.sessionID == activeSessionID else { return nil }
        return locationCheck
    }

    var addressEnabled: Bool {
        if case let .connected(client) = configuration { return client.allowsDeliveryAddress }
        return false
    }

    private var deliveryAddressKey: String? {
        guard addressEnabled, let basketKey else { return nil }
        return "\(basketKey).delivery-address"
    }

    var selectedDeliveryAddress: DeliveryDestination? {
        guard let deliveryAddressKey, let data = defaults.data(forKey: deliveryAddressKey) else { return nil }
        return try? JSONDecoder().decode(DeliveryDestination.self, from: data)
    }

    private var isCheckingDeliveryAddress: Bool {
        guard let activeSessionID else { return false }
        return addressValidation?.sessionID == activeSessionID
    }

    var canEditDeliveryAddress: Bool {
        deliveryAddressKey != nil && !checkoutLocked && !isCheckingDeliveryAddress && account?.isBusy == false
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
    var pilotQuoteEnabled: Bool {
        if case let .connected(client) = configuration { return client.allowsPilotQuote }
        return false
    }

    var pilotQuoteScope: PilotCheckoutQuoteScope? {
        guard pilotQuoteEnabled, let sessionID = activeSessionID,
              case let .held(reservation, _) = checkoutState, reservation.deliveryAddress != nil else { return nil }
        return PilotCheckoutQuoteScope(sessionID: sessionID, reservationID: reservation.id)
    }

    func reviewPilotQuote(for scope: PilotCheckoutQuoteScope, accepting offer: PilotCheckoutQuote? = nil) async throws -> PilotCheckoutQuote {
        guard pilotQuoteScope == scope, let account, case let .connected(client) = configuration else {
            throw PilotCheckoutQuoteError.unavailable
        }
        await account.restoreSession()
        guard !Task.isCancelled, pilotQuoteScope == scope, let reservation, let session = account.activeSession else {
            throw CancellationError()
        }
        let quote = try await client.reviewPilotQuote(for: reservation, accepting: offer, accessToken: session.accessToken)
        guard !Task.isCancelled, pilotQuoteScope == scope else { throw CancellationError() }
        return quote
    }

    var checkoutLocked: Bool {
        checkoutState.locked || checkout?.inFlight == true || pendingTestOrder != nil ||
            pendingRazorpayPayment != nil || razorpayPaymentBusy
    }
    var itemCount: Int { reservation?.items.reduce(0) { $0 + $1.quantity } ?? basket.reduce(0) { $0 + $1.quantity } }
    var subtotal: Int { basket.reduce(0) { $0 + $1.product.pricePaise * $1.quantity } }
    var canReserve: Bool {
        guard account?.activeSession != nil, checkout?.inFlight == false, pendingTestOrder == nil,
              pendingRazorpayPayment == nil, !razorpayPaymentBusy, !isCheckingDeliveryAddress else { return false }
        switch checkoutState {
        case .retry: return true
        case .idle:
            return currentLocationCheck?.coordinate != nil && !basket.isEmpty &&
                (!addressEnabled || selectedDeliveryAddress != nil)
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

    var usesRazorpayCheckout: Bool {
        if pilotPaymentConfigured { return account?.activeSession != nil }
        guard razorpayCheckout != nil, account?.allowsStagingEmailSignIn == true,
              account?.activeSession?.email != nil else { return false }
        switch testCheckoutState {
        case .placing, .retry, .confirmed: return false
        case .idle, .rejected: return true
        }
    }

    var pilotPaymentConfigured: Bool {
        guard case let .connected(client) = configuration else { return false }
        return client.razorpayPaymentClient.enabled && client.razorpayPaymentClient.mode == .pilotLive
    }

    private var pendingRazorpayPayment: RazorpayPaymentAttempt? {
        razorpayCheckout?.pending(for: basketKey)
    }

    var razorpayPaymentState: RazorpayPaymentFlow.State {
        razorpayCheckout?.state(for: basketKey) ?? .idle
    }

    var razorpayPaymentBusy: Bool {
        if razorpayCheckout?.checkingPrevious == true { return true }
        switch razorpayPaymentState {
        case .working, .presenting: return true
        default: return false
        }
    }

    var razorpayAmountPaise: Int? {
        pendingRazorpayPayment?.amountPaise ?? reservation?.subtotalPaise
    }

    var canStartRazorpayPayment: Bool {
        guard usesRazorpayCheckout, !razorpayPaymentBusy, checkout?.inFlight == false,
              account?.isBusy == false else { return false }
        switch razorpayPaymentState {
        case .confirmed, .refundRequired, .expiredUnpaid: return false
        default: break
        }
        if let pendingRazorpayPayment { return pendingRazorpayPayment.expiresAt > .now }
        if pilotPaymentConfigured { return false }
        if case let .held(reservation, _) = checkoutState { return reservation.expiresAt > .now }
        return false
    }

    func canPayPilotQuote(_ quote: PilotCheckoutQuote) -> Bool {
        guard pilotPaymentConfigured, usesRazorpayCheckout, !razorpayPaymentBusy,
              account?.isBusy == false, pendingRazorpayPayment == nil,
              case let .held(hold, _) = checkoutState, quote.acceptedAt != nil else { return false }
        return quote.matches(hold)
    }

    var canReconcileRazorpayPayment: Bool {
        usesRazorpayCheckout && pendingRazorpayPayment != nil && !razorpayPaymentBusy && account?.isBusy == false
    }

    var pilotPaymentExpiry: Date? {
        pilotPaymentConfigured ? pendingRazorpayPayment?.expiresAt : nil
    }

    var previousPilotPayments: [RazorpayPaymentAttempt] {
        razorpayCheckout?.previous(for: basketKey) ?? []
    }

    func previousPilotPaymentState(_ reservationID: UUID) -> RazorpayPaymentFlow.State {
        razorpayCheckout?.previousState(for: reservationID, scope: basketKey) ?? .idle
    }

    func continuePilotShopping() {
        guard let basketKey, account?.isBusy == false else { return }
        razorpayCheckout?.continueShopping(scope: basketKey)
        checkout?.expireIfNeeded()
    }

    func checkPreviousPilotPayment(_ reservationID: UUID) async {
        guard let scope = basketKey, let account, let sessionID = activeSessionID,
              !razorpayPaymentBusy, account.isBusy == false else { return }
        await account.restoreSession()
        guard activeSessionID == sessionID, basketKey == scope, let session = account.activeSession else { return }
        await razorpayCheckout?.reconcilePrevious(reservationID: reservationID, scope: scope, accessToken: session.accessToken)
    }

    func acknowledgePreviousPilotPayment(_ reservationID: UUID) {
        guard let basketKey, !razorpayPaymentBusy else { return }
        razorpayCheckout?.acknowledgePrevious(reservationID: reservationID, scope: basketKey)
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
            return pendingTestOrder == nil && placingTestOrderFor == nil && pendingRazorpayPayment == nil &&
                !razorpayPaymentBusy && account?.isBusy == false
        }
        return false
    }

    var canPlaceTestOrder: Bool {
        guard stagingTestCheckoutEnabled, !usesRazorpayCheckout, pendingRazorpayPayment == nil, placingTestOrderFor == nil,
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
        razorpayCheckout?.resetResult(scope: basketKey)
        var quantities = quantities
        let quantity = min(99, max(0, (quantities[product.id] ?? 0) + delta))
        quantities[product.id] = quantity > 0 ? quantity : nil
        savedBaskets[basketKey] = quantities
        defaults.set(quantities, forKey: basketKey)
    }

    func checkLocation() async {
        guard !addressEnabled, locationStatus != .checking, !checkoutLocked else { return }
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

    func suggestedDeliveryCoordinate() async -> CLLocationCoordinate2D? {
        guard canEditDeliveryAddress, let sessionID = activeSessionID else { return nil }
        let coordinate = try? await currentCoordinate()
        guard activeSessionID == sessionID, !checkoutLocked, !Task.isCancelled else { return nil }
        return coordinate
    }

    @discardableResult
    func validateDeliveryAddress(_ destination: DeliveryDestination) async -> LocationStatus? {
        guard canEditDeliveryAddress, let sessionID = activeSessionID, let deliveryAddressKey, let account,
              case let .connected(client) = configuration,
              let data = try? JSONEncoder().encode(destination), !Task.isCancelled else { return nil }
        let requestID = UUID()
        addressValidation = (sessionID, requestID)
        defer {
            if addressValidation?.requestID == requestID { addressValidation = nil }
        }

        await account.restoreSession()
        guard activeSessionID == sessionID, let session = account.activeSession, !Task.isCancelled else { return nil }
        let status: LocationStatus
        do {
            let inside = try await client.isServiceable(at: destination.coordinate, accessToken: session.accessToken)
            status = inside ? .inside : .outside
        } catch {
            status = .failed
        }
        guard activeSessionID == sessionID, !checkoutLocked, !Task.isCancelled else { return nil }
        if status == .inside {
            defaults.set(data, forKey: deliveryAddressKey)
            locationCheck = (sessionID, .inside, destination.coordinate)
        }
        return status
    }

    func reserveBasket() async {
        guard canReserve, let sessionID = activeSessionID, let account, !account.isBusy else { return }
        testOrderResult = nil
        if let basketKey { razorpayCheckout?.resetResult(scope: basketKey) }
        await account.restoreSession()
        guard canReserve, sessionID == activeSessionID, let session = account.activeSession else { return }
        let items = basket.map { CheckoutAttempt.Item(productID: $0.product.id, quantity: $0.quantity) }
        await checkout?.reserve(
            for: session.ownerID, accessToken: session.accessToken, location: currentLocationCheck?.coordinate,
            items: items, deliveryAddress: selectedDeliveryAddress?.details
        )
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
            finishPaidBasket(
                reservationID: attempt.reservationID, productIDs: attempt.productIDs, scope: basketKey, ownerID: session.ownerID
            )
            defaults.removeObject(forKey: attemptKey)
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

    func payWithRazorpay(acceptedQuote: PilotCheckoutQuote? = nil) async {
        guard acceptedQuote.map(canPayPilotQuote) ?? canStartRazorpayPayment,
              let razorpayCheckout, let scope = basketKey,
              let account, let sessionID = activeSessionID else { return }
        await account.restoreSession()
        guard acceptedQuote.map(canPayPilotQuote) ?? canStartRazorpayPayment,
              activeSessionID == sessionID, basketKey == scope,
              let session = account.activeSession else { return }

        let result = await razorpayCheckout.start(
            reservation, acceptedQuote: acceptedQuote, scope: scope, accessToken: session.accessToken
        )
        if let result {
            acceptRazorpayConfirmation(result, scope: scope, sessionID: sessionID)
            return
        }
        guard case let .presenting(presentation) = razorpayCheckout.state(for: scope) else { return }
        guard activeSessionID == sessionID, basketKey == scope else {
            razorpayCheckout.dismiss(presentation, scope: scope)
            return
        }

        let outcome: NativeRazorpayCheckout.Outcome
#if DEBUG
        if let fixture = StorefrontFixture.razorpayOutcome {
            outcome = fixture(presentation)
        } else {
            outcome = await presentRazorpay(presentation)
        }
#else
        outcome = await presentRazorpay(presentation)
#endif
        await account.restoreSession()
        guard activeSessionID == sessionID, basketKey == scope,
              let current = account.activeSession else {
            razorpayCheckout.dismiss(presentation, scope: scope)
            return
        }
        if case let .completed(receipt) = outcome {
            let result = await razorpayCheckout.confirm(
                RazorpayPaymentReceipt(
                    providerOrderID: receipt.orderID, providerPaymentID: receipt.paymentID, signature: receipt.signature
                ), presentation: presentation, scope: scope, accessToken: current.accessToken
            )
            if let result { acceptRazorpayConfirmation(result, scope: scope, sessionID: sessionID) }
        } else {
            razorpayCheckout.dismiss(presentation, scope: scope)
            await reconcileRazorpayPayment()
        }
    }

    func reconcileRazorpayPayment() async {
        guard canReconcileRazorpayPayment, let razorpayCheckout, let scope = basketKey,
              let account, let sessionID = activeSessionID else { return }
        await account.restoreSession()
        guard canReconcileRazorpayPayment, activeSessionID == sessionID, basketKey == scope,
              let session = account.activeSession else { return }
        if let result = await razorpayCheckout.reconcile(scope: scope, accessToken: session.accessToken) {
            acceptRazorpayConfirmation(result, scope: scope, sessionID: sessionID)
        }
    }

    func discardExpiredRazorpayHold() {
        guard let basketKey, case .expiredUnpaid = razorpayPaymentState else { return }
        razorpayCheckout?.discardExpired(scope: basketKey)
        checkout?.expireIfNeeded()
    }

    private func presentRazorpay(_ presentation: RazorpayPaymentPresentation) async -> NativeRazorpayCheckout.Outcome {
        await NativeRazorpayCheckout.present(
            keyID: presentation.keyID, orderID: presentation.providerOrderID,
            amountPaise: presentation.amountPaise, expiresAt: presentation.expiresAt, mode: presentation.mode
        )
    }

    private func acceptRazorpayConfirmation(_ result: RazorpayPaymentFlow.Confirmation, scope: String, sessionID: UUID) {
        guard activeSessionID == sessionID, basketKey == scope, let session = account?.activeSession else { return }
        if let purchased = result.attempt.productQuantities {
            if reservation?.id == result.attempt.reservationID ||
                (reservation == nil && result.attempt.expiresAt > .now) {
                let remaining = quantities.filter { purchased[$0.key.lowercased()] != $0.value }
                defaults.set(remaining, forKey: scope)
                savedBaskets[scope] = remaining
                checkout?.finishTestOrder(for: session.ownerID, reservationID: result.attempt.reservationID)
            }
        } else {
            finishPaidBasket(
                reservationID: result.attempt.reservationID, productIDs: result.attempt.productIDs,
                scope: scope, ownerID: session.ownerID
            )
        }
        razorpayCheckout?.acknowledgeConfirmation(result, scope: scope)
    }

    private func finishPaidBasket(reservationID: UUID, productIDs: [String], scope: String, ownerID: String) {
        let remaining = quantities.filter { !productIDs.contains($0.key.lowercased()) }
        defaults.set(remaining, forKey: scope)
        savedBaskets[scope] = remaining
        checkout?.finishTestOrder(for: ownerID, reservationID: reservationID)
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
