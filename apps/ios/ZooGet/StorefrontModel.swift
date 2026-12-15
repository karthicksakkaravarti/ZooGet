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
    #if ZOOGET_HOME_LAYOUT
    private(set) var publishedHome = PublishedHome.bundled
    #endif
    private var catalogSessionID: UUID?
    private var catalogRequestID: UUID?
    private(set) var catalogRefreshFailed = false
    var isRefreshingCatalog: Bool { catalogRequestID != nil }
    private var locationCheck: (sessionID: UUID, status: LocationStatus, coordinate: CLLocationCoordinate2D?)?
    private var addressValidation: (sessionID: UUID, requestID: UUID)?
    private var checkedPlace: SavedDeliveryPlace?
    private var placeStorageFailure: String?
    private var revokedPlaceSession: UUID?
    private let placeStore = SavedDeliveryPlaceStore.shared
    @ObservationIgnored private var cachedPlaces: (scope: String, session: UUID, revision: Int, book: SavedDeliveryPlaces?)?
    private var previewLocationChecked = false
    private var savedBaskets: [String: [String: Int]] = [:]
    private var readUpdateKeys: [String: Set<String>] = [:]
    private var savedFavourites: [String: Set<String>] = [:]
    private var placingTestOrderFor: UUID?
    private var testOrderResult: (sessionID: UUID, state: StagingTestCheckoutState)?
    private let defaults: UserDefaults
    private var shoppingDefaults: UserDefaults?
    private let locationRequest = LocationRequest()
    private let locationProvider: (() async throws -> CLLocationCoordinate2D)?
    private static let basketKey = "zooget.basket.v1"

    init(
        defaults: UserDefaults = .standard, configuration: StorefrontConfiguration = .read(),
        locationProvider: (() async throws -> CLLocationCoordinate2D)? = nil
    ) {
        self.locationProvider = locationProvider
        self.defaults = defaults
        self.shoppingDefaults = defaults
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
        observePlaceSession()
    }

    #if ZOOGET_WINTER_CATALOG
    /// UI review only. No account, payment client, reservation client or saved shopping state.
    convenience init(winterSamples products: [Product]) {
        self.init(configuration: .preview)
        shoppingDefaults = nil
        catalog = .ready(products)
    }
    #endif

    // Sign-out can remove the entire storefront before the address views read their
    // next value. Release the in-memory copy even when no view is observing it.
    private func observePlaceSession() {
        guard let account else { return }
        withObservationTracking {
            _ = account.session
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                cachedPlaces = nil
                if activeSessionID == nil {
                    locationCheck = nil
                    checkedPlace = nil
                    addressValidation = nil
                }
                observePlaceSession()
            }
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
        cachedPlaces = nil
        try? placeStore.remove(scope: scope, defaults: defaults)
        defaults.removeObject(forKey: "\(scope).favourites")
        defaults.removeObject(forKey: "\(scope).read-updates")
        readUpdateKeys.removeValue(forKey: scope)
        savedFavourites.removeValue(forKey: scope)
        savedBaskets.removeValue(forKey: scope)
        locationCheck = nil
        checkedPlace = nil
        addressValidation = nil
        if account?.activeSession?.ownerID == ownerID { revokedPlaceSession = account?.sessionID }
        checkout?.clearLocalState(for: ownerID)
        // Revocation can also happen without deletion. Keep payment attempts available for reconciliation.
    }

    // Only IDs persist on this device. Prices and availability always come from the catalog.
    var favouriteIDs: Set<String> {
        guard let basketKey else { return [] }
        return savedFavourites[basketKey] ?? Set(shoppingDefaults?.stringArray(forKey: "\(basketKey).favourites") ?? [])
    }

    func toggleFavourite(_ product: Product) {
        guard let basketKey, products.contains(where: { $0.id == product.id }) else { return }
        var favourites = favouriteIDs
        if !favourites.insert(product.id).inserted { favourites.remove(product.id) }
        savedFavourites[basketKey] = favourites
        shoppingDefaults?.set(favourites.sorted(), forKey: "\(basketKey).favourites")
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
        return savedBaskets[basketKey] ?? shoppingDefaults?.dictionary(forKey: basketKey)?
            .compactMapValues { $0 as? Int }
            .filter { (1...99).contains($0.value) } ?? [:]
    }

    var locationStatus: LocationStatus? {
        if case .preview = configuration { return previewLocationChecked ? .preview : nil }
        if isCheckingDeliveryAddress { return .checking }
        if currentLocationCheck?.status == .inside && !hasVerifiedDeliveryLocation { return nil }
        return currentLocationCheck?.status
    }

    private var hasVerifiedDeliveryLocation: Bool {
        guard let check = currentLocationCheck, check.status == .inside, let coordinate = check.coordinate else { return false }
        if !addressEnabled { return true }
        guard let place = selectedDeliveryPlace, place.id == checkedPlace?.id,
              place.destination == checkedPlace?.destination else { return false }
        return place.destination.coordinate.latitude == coordinate.latitude &&
            place.destination.coordinate.longitude == coordinate.longitude
    }

    private var currentLocationCheck: (sessionID: UUID, status: LocationStatus, coordinate: CLLocationCoordinate2D?)? {
        guard let locationCheck, locationCheck.sessionID == activeSessionID else { return nil }
        return locationCheck
    }

    var addressEnabled: Bool {
        if case let .connected(client) = configuration { return client.allowsDeliveryAddress }
        return false
    }

    private var deliveryPlaceScope: String? {
        guard addressEnabled, let sessionID = activeSessionID, sessionID != revokedPlaceSession,
              account?.needsSessionRecovery == false else { return nil }
        return basketKey
    }

    private var deliveryPlaces: SavedDeliveryPlaces? {
        guard let scope = deliveryPlaceScope, let session = activeSessionID else {
            cachedPlaces = nil
            return nil
        }
        let revision = placeStore.revision
        if let cachedPlaces, cachedPlaces.session == session, cachedPlaces.scope == scope,
           cachedPlaces.revision == revision { return cachedPlaces.book }
        let book = try? placeStore.load(scope: scope, defaults: defaults)
        cachedPlaces = (scope, session, placeStore.revision, book)
        return book
    }

    private func readCurrentPlaces() -> SavedDeliveryPlaces? {
        cachedPlaces = nil
        return deliveryPlaces
    }

    var deliveryPlaceStorageFailed: Bool {
        guard let scope = deliveryPlaceScope else { return false }
        return placeStorageFailure == scope || deliveryPlaces == nil
    }

    @discardableResult
    func retryDeliveryPlaceStorage() -> Bool {
        guard canEditDeliveryAddress else { return false }
        placeStore.invalidateCache()
        guard deliveryPlaces != nil else { return false }
        placeStorageFailure = nil
        return true
    }

    var savedDeliveryPlaces: [SavedDeliveryPlace] { deliveryPlaces?.pinnedFirst ?? [] }
    var selectedDeliveryPlace: SavedDeliveryPlace? {
        guard let places = deliveryPlaces else { return nil }
        if places.pendingSelection != nil {
            // Only show the previous details as context for this session's error.
            // A fresh session or another window must ask the customer to choose.
            switch currentLocationCheck?.status {
            case .failed, .outside, .permissionDenied: break
            default: return nil
            }
        }
        return places.selected
    }
    var selectedDeliveryAddress: DeliveryDestination? { selectedDeliveryPlace?.destination }

    private var isCheckingDeliveryAddress: Bool {
        guard let activeSessionID else { return false }
        return addressValidation?.sessionID == activeSessionID
    }

    var canEditDeliveryAddress: Bool {
        deliveryPlaceScope != nil && !checkoutLocked && !isCheckingDeliveryAddress && account?.isBusy == false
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
        case .idle: return hasVerifiedDeliveryLocation && !basket.isEmpty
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

    // A relaunched payment can have a saved total without the original item snapshot.
    // The refreshed catalog cannot reconstruct the order being reconciled.
    var restoredCheckoutAmountPaise: Int? {
        guard reservation == nil else { return nil }
        return pendingRazorpayPayment?.amountPaise ?? pendingTestOrder?.amountPaise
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
        #if ZOOGET_HOME_LAYOUT
        // A slow or incompatible publication must never block the catalog or replace a good layout.
        async let publication = try? client.publishedHome(accessToken: session.accessToken)
        #endif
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
        #if ZOOGET_HOME_LAYOUT
        if let next = await publication, !Task.isCancelled, catalogRequestID == requestID,
           activeSessionID == sessionID, next.revision > (publishedHome?.revision ?? 0), next.valid {
            publishedHome = next
        }
        #endif
    }

    func changeQuantity(for product: Product, by delta: Int) {
        guard let basketKey, !checkoutLocked else { return }
        testOrderResult = nil
        razorpayCheckout?.resetResult(scope: basketKey)
        var quantities = quantities
        let quantity = min(99, max(0, (quantities[product.id] ?? 0) + delta))
        quantities[product.id] = quantity > 0 ? quantity : nil
        savedBaskets[basketKey] = quantities
        shoppingDefaults?.set(quantities, forKey: basketKey)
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
        guard canEditDeliveryAddress, let sessionID = activeSessionID, let scope = deliveryPlaceScope,
              !Task.isCancelled else { return nil }
        let requestID = UUID()
        guard beginPlaceChoice(scope: scope, sessionID: sessionID, requestID: requestID) != nil else { return nil }
        let revision = placeStore.revision
        addressValidation = (sessionID, requestID)
        defer { if addressValidation?.requestID == requestID { addressValidation = nil } }
        do {
            let coordinate = try await currentCoordinate()
            guard CLLocationCoordinate2DIsValid(coordinate) else { throw LocationRequest.Failure.unavailable }
            guard addressRequestIsCurrent(sessionID, requestID), revision == placeStore.revision else { return nil }
            return coordinate
        } catch {
            guard addressRequestIsCurrent(sessionID, requestID), revision == placeStore.revision else { return nil }
            let denied = (error as? LocationRequest.Failure) == .permissionDenied || (error as? CLError)?.code == .denied
            locationCheck = (sessionID, denied ? .permissionDenied : .failed, nil)
            return nil
        }
    }

    private func addressRequestIsCurrent(_ sessionID: UUID, _ requestID: UUID) -> Bool {
        !Task.isCancelled && activeSessionID == sessionID && addressValidation?.requestID == requestID &&
            deliveryPlaceScope != nil && !checkoutLocked && account?.isBusy == false
    }

    // Write the interruption marker before the first suspension, not after a
    // response. A later operation must not be overwritten by an older check.
    private func beginPlaceChoice(
        scope: String, sessionID: UUID, requestID: UUID, expected: SavedDeliveryPlaces? = nil
    ) -> SavedDeliveryPlaces? {
        checkedPlace = nil
        locationCheck = nil
        guard var current = readCurrentPlaces(), expected == nil || current == expected else {
            locationCheck = (sessionID, .failed, nil)
            return nil
        }
        if current.selectedID != nil {
            current.pendingSelection = requestID
            guard persist(current, scope: scope) else {
                locationCheck = (sessionID, .failed, nil)
                return nil
            }
        }
        return current
    }

    @discardableResult
    func checkDeliveryCoverage(at coordinate: CLLocationCoordinate2D) async -> LocationStatus? {
        await verifyDeliveryCoverage(at: coordinate, selection: nil)
    }

    @discardableResult
    func saveDeliveryPlace(
        _ destination: DeliveryDestination, label: SavedDeliveryPlace.Label, editing id: UUID? = nil
    ) async -> LocationStatus? {
        guard canEditDeliveryAddress else { return nil }
        guard var places = readCurrentPlaces() else { return .failed }
        let original = places
        guard places.save(destination, label: label, editing: id) else { return .failed }
        return await verifyDeliveryCoverage(at: destination.coordinate, selection: (original, places))
    }

    @discardableResult
    func selectDeliveryPlace(_ id: UUID) async -> LocationStatus? {
        guard canEditDeliveryAddress else { return nil }
        guard var places = readCurrentPlaces(), let place = places.places.first(where: { $0.id == id }) else { return .failed }
        let original = places
        places.selectedID = id
        return await verifyDeliveryCoverage(at: place.destination.coordinate, selection: (original, places))
    }

    @discardableResult
    func toggleDeliveryPlacePin(_ id: UUID) -> Bool {
        guard canEditDeliveryAddress, let scope = deliveryPlaceScope, var places = readCurrentPlaces(),
              let index = places.places.firstIndex(where: { $0.id == id }) else { return false }
        places.places[index].isPinned.toggle()
        return persist(places, scope: scope)
    }

    @discardableResult
    func deleteDeliveryPlace(_ id: UUID) -> Bool {
        guard canEditDeliveryAddress, let scope = deliveryPlaceScope, var places = readCurrentPlaces(),
              let index = places.places.firstIndex(where: { $0.id == id }) else { return false }
        places.places.remove(at: index)
        let wasSelected = places.selectedID == id
        if wasSelected {
            places.selectedID = nil
            places.pendingSelection = nil
        }
        guard persist(places, scope: scope) else { return false }
        if wasSelected {
            checkedPlace = nil
            locationCheck = nil
        }
        return true
    }

    private func persist(_ places: SavedDeliveryPlaces, scope: String) -> Bool {
        do {
            try placeStore.save(places, scope: scope)
            placeStorageFailure = nil
            return true
        } catch {
            cachedPlaces = nil
            placeStorageFailure = scope
            return false
        }
    }

    @discardableResult
    func validateDeliveryAddress(_ destination: DeliveryDestination) async -> LocationStatus? {
        // Automatic foreground revalidation must never recreate a deleted place
        // or override an interrupted explicit choice in this or another window.
        guard let current = deliveryPlaces, current.pendingSelection == nil,
              current.selected?.destination == destination else { return nil }
        return await verifyDeliveryCoverage(at: destination.coordinate, selection: (current, current))
    }

    private func verifyDeliveryCoverage(
        at coordinate: CLLocationCoordinate2D,
        selection: (before: SavedDeliveryPlaces, after: SavedDeliveryPlaces)?
    ) async -> LocationStatus? {
        guard canEditDeliveryAddress, let sessionID = activeSessionID, let scope = deliveryPlaceScope, let account,
              case let .connected(client) = configuration, !Task.isCancelled else { return nil }
        let requestID = UUID()
        guard let pending = beginPlaceChoice(scope: scope, sessionID: sessionID, requestID: requestID,
                                             expected: selection?.before) else { return .failed }
        let revision = placeStore.revision
        addressValidation = (sessionID, requestID)
        defer { if addressValidation?.requestID == requestID { addressValidation = nil } }

        await account.restoreSession()
        guard addressRequestIsCurrent(sessionID, requestID), deliveryPlaceScope == scope,
              let session = account.activeSession else { return nil }
        let status: LocationStatus
        do {
            guard CLLocationCoordinate2DIsValid(coordinate) else { throw LocationRequest.Failure.unavailable }
            let inside = try await client.isServiceable(at: coordinate, accessToken: session.accessToken)
            status = inside ? .inside : .outside
        } catch {
            status = .failed
        }
        guard addressRequestIsCurrent(sessionID, requestID), deliveryPlaceScope == scope else { return nil }
        guard revision == placeStore.revision else { return .failed }
        guard status == .inside else {
            // The wrong pin or an unavailable server must never silently fall back to another address.
            locationCheck = (sessionID, status, nil)
            return status
        }
        guard let selection else {
            // A map/search preview needs no house details. It cannot authorize a new destination.
            return .inside
        }
        var verified = selection.after
        verified.pendingSelection = nil
        guard readCurrentPlaces() == pending, let selected = verified.selected,
              persist(verified, scope: scope) else {
            locationCheck = (sessionID, .failed, nil)
            return .failed
        }
        checkedPlace = selected
        placeStorageFailure = nil
        locationCheck = (sessionID, .inside, coordinate)
        return .inside
    }

    func reserveBasket() async {
        guard canReserve, let sessionID = activeSessionID, let account, !account.isBusy else { return }
        testOrderResult = nil
        if let basketKey { razorpayCheckout?.resetResult(scope: basketKey) }
        await account.restoreSession()
        if addressEnabled { cachedPlaces = nil }
        guard canReserve, sessionID == activeSessionID, let session = account.activeSession else { return }
        let revision = placeStore.revision
        let items = basket.map { CheckoutAttempt.Item(productID: $0.product.id, quantity: $0.quantity) }
        await checkout?.reserve(
            for: session.ownerID, accessToken: session.accessToken, location: currentLocationCheck?.coordinate,
            items: items, deliveryAddress: selectedDeliveryAddress?.details
        )
        if sessionID == activeSessionID, case .idle(.outsideZone) = checkoutState {
            if let scope = deliveryPlaceScope, revision == placeStore.revision {
                _ = beginPlaceChoice(scope: scope, sessionID: sessionID, requestID: UUID())
            }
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
        if let locationProvider { return try await locationProvider() }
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
    enum Failure: Error, Equatable { case permissionDenied, unavailable }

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
        let failure = (error as? CLError)?.code == .denied ? Failure.permissionDenied : .unavailable
        Task { @MainActor in finish(.failure(failure)) }
    }
}
