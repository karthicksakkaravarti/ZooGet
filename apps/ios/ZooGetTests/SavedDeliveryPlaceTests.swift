import CoreLocation
import CryptoKit
import Security
import XCTest
@testable import ZooGet

final class SavedDeliveryPlaceTests: XCTestCase {
    @MainActor
    func testLegacyAddressMovesToDeviceOnlyKeychainAndRequiresFreshCoverage() async throws {
        let fixture = try PlaceFixture()
        defer { fixture.cleanUp() }
        let legacyKey = fixture.scope + ".delivery-address"
        fixture.defaults.set(try JSONEncoder().encode(fixture.first), forKey: legacyKey)
        let model = try await fixture.open()
        let place = try XCTUnwrap(model.selectedDeliveryPlace)
        XCTAssertEqual(place.destination, fixture.first)
        XCTAssertEqual(place.label, .other)
        XCTAssertNil(fixture.defaults.object(forKey: legacyKey))
        XCTAssertNil(model.locationStatus)
        XCTAssertFalse(model.canReserve)

        var query = fixture.keychainQuery
        query[kSecReturnAttributes as String] = true
        var attributes: CFTypeRef?
        XCTAssertEqual(SecItemCopyMatching(query as CFDictionary, &attributes), errSecSuccess)
        let item = try XCTUnwrap(attributes as? [String: Any])
        XCTAssertEqual(item[kSecAttrAccessible as String] as? String, kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
        XCTAssertNotEqual(item[kSecAttrSynchronizable as String] as? Bool, true)
        await model.validateDeliveryAddress(fixture.first)
        XCTAssertTrue(model.canReserve)
        XCTAssertEqual(model.savedDeliveryPlaces, [place])

        // A leftover preference after an interrupted migration cannot replace newer protected data.
        fixture.defaults.set(try JSONEncoder().encode(fixture.second), forKey: legacyKey)
        let reopened = try await fixture.open()
        XCTAssertEqual(reopened.selectedDeliveryPlace, place)
        XCTAssertNil(fixture.defaults.object(forKey: legacyKey))
        XCTAssertFalse(reopened.canReserve)
    }

    @MainActor
    func testSavePinEditReselectAndDeletePreserveIdentityAcrossWindows() async throws {
        let fixture = try PlaceFixture()
        defer { fixture.cleanUp() }
        let model = try await fixture.open()
        await model.saveDeliveryPlace(fixture.first, label: .home)
        let home = try XCTUnwrap(model.selectedDeliveryPlace)
        await model.saveDeliveryPlace(fixture.second, label: .work)
        let work = try XCTUnwrap(model.selectedDeliveryPlace)
        XCTAssertNotEqual(work.id, home.id)
        XCTAssertTrue(model.toggleDeliveryPlacePin(work.id))
        XCTAssertEqual(model.savedDeliveryPlaces.map(\.id), [work.id, home.id])
        let secondWindow = try await fixture.open()
        XCTAssertTrue(secondWindow.selectedDeliveryPlace?.isPinned == true)
        await secondWindow.saveDeliveryPlace(fixture.third, label: .other, editing: work.id)
        XCTAssertTrue(model.selectedDeliveryPlace?.isPinned == true)
        XCTAssertEqual(model.selectedDeliveryPlace?.id, work.id)
        XCTAssertEqual(model.selectedDeliveryPlace?.label, .other)
        XCTAssertEqual(model.selectedDeliveryAddress, fixture.third)
        XCTAssertFalse(model.canReserve, "Coverage for a different coordinate cannot be reused")
        await model.selectDeliveryPlace(home.id)
        XCTAssertTrue(model.canReserve)
        XCTAssertEqual(model.selectedDeliveryPlace, home)
        XCTAssertTrue(model.deleteDeliveryPlace(work.id))
        XCTAssertTrue(model.canReserve)
        XCTAssertTrue(model.deleteDeliveryPlace(home.id))
        XCTAssertFalse(model.canReserve)
        XCTAssertNil(secondWindow.selectedDeliveryPlace)
        XCTAssertTrue(secondWindow.savedDeliveryPlaces.isEmpty)
        XCTAssertFalse(model.toggleDeliveryPlacePin(home.id))
    }

    @MainActor
    func testCoverageBeforeHouseDetailsCannotReserveAndFailuresPreservePreviousPlace() async throws {
        let fixture = try PlaceFixture()
        defer { fixture.cleanUp() }
        let model = try await fixture.open()
        let initial = await model.checkDeliveryCoverage(at: fixture.first.coordinate)
        XCTAssertEqual(initial, .inside)
        XCTAssertTrue(model.savedDeliveryPlaces.isEmpty)
        XCTAssertFalse(model.canReserve)
        await model.saveDeliveryPlace(fixture.first, label: .home)
        let home = try XCTUnwrap(model.selectedDeliveryPlace)
        XCTAssertTrue(model.canReserve)
        let preview = await model.checkDeliveryCoverage(at: fixture.second.coordinate)
        XCTAssertEqual(preview, .inside)
        XCTAssertFalse(model.canReserve)
        fixture.coverage = .outside
        let outside = await model.saveDeliveryPlace(fixture.second, label: .work, editing: home.id)
        XCTAssertEqual(outside, .outside)
        XCTAssertEqual(model.locationStatus, .outside)
        XCTAssertEqual(model.savedDeliveryPlaces, [home])
        await model.reserveBasket()
        XCTAssertEqual(fixture.reservations, 0)
        fixture.coverage = .offline
        await model.selectDeliveryPlace(home.id)
        XCTAssertEqual(model.locationStatus, .failed)
        XCTAssertEqual(model.selectedDeliveryPlace, home)
        XCTAssertFalse(model.canReserve)
        fixture.coverage = .inside
        let checks = fixture.checked.count
        let invalid = await model.checkDeliveryCoverage(at: .init(latitude: .nan, longitude: 0))
        XCTAssertEqual(invalid, .failed)
        XCTAssertEqual(fixture.checked.count, checks)
        await model.selectDeliveryPlace(home.id)
        XCTAssertTrue(model.canReserve)
        XCTAssertEqual(fixture.checked.last?.latitude, home.destination.coordinate.latitude)
        XCTAssertEqual(fixture.checked.last?.longitude, home.destination.coordinate.longitude)
    }

    @MainActor
    func testFailedNewDestinationRequiresExplicitReselectionAfterRelaunch() async throws {
        let fixture = try PlaceFixture()
        defer { fixture.cleanUp() }
        let first = try await fixture.open()
        await first.saveDeliveryPlace(fixture.first, label: .home)
        let home = try XCTUnwrap(first.selectedDeliveryPlace)
        for failure in [PlaceFixture.Coverage.outside, .offline] {
            let normal = try await fixture.open()
            XCTAssertEqual(normal.selectedDeliveryPlace, home)
            await normal.validateDeliveryAddress(home.destination)
            XCTAssertTrue(normal.canReserve)
            fixture.coverage = failure
            await normal.saveDeliveryPlace(fixture.second, label: .work)
            XCTAssertEqual(normal.locationStatus, failure == .outside ? .outside : .failed)
            fixture.coverage = .inside

            let restarted = try await fixture.open()
            XCTAssertNil(restarted.selectedDeliveryAddress)
            XCTAssertEqual(restarted.savedDeliveryPlaces, [home])
            let checks = fixture.checked.count
            await restarted.validateDeliveryAddress(home.destination)
            XCTAssertEqual(fixture.checked.count, checks, "A stale foreground task must not restore Home")
            XCTAssertFalse(restarted.canReserve)
            await restarted.selectDeliveryPlace(home.id)
            XCTAssertTrue(restarted.canReserve)
            XCTAssertEqual(restarted.selectedDeliveryPlace, home)
        }
    }

    @MainActor
    func testGPSAndMapPreviewsSurviveRelaunchWithoutFallingBackToOldPin() async throws {
        let fixture = try PlaceFixture()
        defer { fixture.cleanUp() }
        let model = try await fixture.open(location: { fixture.second.coordinate })
        await model.saveDeliveryPlace(fixture.first, label: .home)
        let home = try XCTUnwrap(model.selectedDeliveryPlace)
        _ = await model.suggestedDeliveryCoordinate()
        let afterGPS = try await fixture.open()
        XCTAssertNil(afterGPS.selectedDeliveryAddress)
        XCTAssertEqual(afterGPS.savedDeliveryPlaces, [home])
        await afterGPS.selectDeliveryPlace(home.id)
        XCTAssertTrue(afterGPS.canReserve)
        await afterGPS.checkDeliveryCoverage(at: fixture.second.coordinate)
        let afterMap = try await fixture.open()
        XCTAssertNil(afterMap.selectedDeliveryAddress)
        XCTAssertFalse(afterMap.canReserve)
        XCTAssertEqual(afterMap.savedDeliveryPlaces, [home])
    }

    @MainActor
    func testSuspendedRequestCannotOverwriteNewerWindowSelection() async throws {
        let fixture = try PlaceFixture()
        defer { fixture.cleanUp() }
        let first = try await fixture.open()
        await first.saveDeliveryPlace(fixture.first, label: .home)
        let home = try XCTUnwrap(first.selectedDeliveryPlace)
        let second = try await fixture.open()
        fixture.onCheck = {
            // The marker must already be durable before the first response arrives.
            let interrupted = try? await fixture.open()
            XCTAssertNil(interrupted?.selectedDeliveryAddress)
            XCTAssertEqual(interrupted?.savedDeliveryPlaces, [home])
            await second.saveDeliveryPlace(fixture.third, label: .other)
        }
        let result = await first.saveDeliveryPlace(fixture.second, label: .work)
        XCTAssertEqual(result, .failed)
        XCTAssertFalse(first.canReserve)
        XCTAssertTrue(second.canReserve)
        let latest = try await fixture.open()
        XCTAssertEqual(latest.selectedDeliveryAddress, fixture.third)
        XCTAssertEqual(latest.savedDeliveryPlaces.map(\.destination), [fixture.first, fixture.third])
    }

    @MainActor
    func testExactFlatAndLandmarkBindCheckoutWhileLabelAndPinDoNot() async throws {
        let fixture = try PlaceFixture()
        defer { fixture.cleanUp() }
        let first = try await fixture.open()
        await first.saveDeliveryPlace(fixture.first, label: .home)
        let home = try XCTUnwrap(first.selectedDeliveryPlace)
        let second = try await fixture.open()
        XCTAssertTrue(second.toggleDeliveryPlacePin(home.id))
        XCTAssertTrue(first.canReserve)
        await second.saveDeliveryPlace(home.destination, label: .work, editing: home.id)
        XCTAssertTrue(first.canReserve)

        let moved = try XCTUnwrap(DeliveryDestination(addressLine: "Fixture C", landmark: home.destination.landmark,
                                                     coordinate: home.destination.coordinate))
        await second.saveDeliveryPlace(moved, label: .work, editing: home.id)
        XCTAssertTrue(second.canReserve)
        XCTAssertFalse(first.canReserve)
        XCTAssertNil(first.locationStatus)
        await first.reserveBasket()
        XCTAssertEqual(fixture.reservations, 0)
        await first.selectDeliveryPlace(home.id)
        XCTAssertTrue(first.canReserve)
        let changed = try XCTUnwrap(DeliveryDestination(addressLine: moved.addressLine, landmark: "New test marker",
                                                       coordinate: moved.coordinate))
        await second.saveDeliveryPlace(changed, label: .work, editing: home.id)
        XCTAssertFalse(first.canReserve)
        XCTAssertTrue(second.canReserve)
    }

    @MainActor
    func testDeniedGPSIsDistinctFromNetworkOrOutsideAndManualPinStillWorks() async throws {
        let fixture = try PlaceFixture()
        defer { fixture.cleanUp() }
        let model = try await fixture.open(location: { throw CLError(.denied) })
        await model.saveDeliveryPlace(fixture.first, label: .home)
        let coordinate = await model.suggestedDeliveryCoordinate()
        XCTAssertNil(coordinate)
        XCTAssertEqual(model.locationStatus, .permissionDenied)
        XCTAssertFalse(model.canReserve)
        XCTAssertEqual(model.selectedDeliveryAddress, fixture.first)
        let manual = await model.checkDeliveryCoverage(at: fixture.second.coordinate)
        XCTAssertEqual(manual, .inside)
        XCTAssertFalse(model.canReserve)
        let offline = try await fixture.open(location: { throw URLError(.notConnectedToInternet) })
        _ = await offline.suggestedDeliveryCoordinate()
        XCTAssertEqual(offline.locationStatus, .failed)
        XCTAssertEqual(offline.savedDeliveryPlaces.count, 1)
    }

    @MainActor
    func testServerOutsideResponseAndHeldBasketLockAddressChanges() async throws {
        let fixture = try PlaceFixture()
        defer { fixture.cleanUp() }
        let model = try await fixture.open()
        await model.saveDeliveryPlace(fixture.first, label: .home)
        let home = try XCTUnwrap(model.selectedDeliveryPlace)
        fixture.rejectReservation = true
        await model.reserveBasket()
        XCTAssertEqual(model.locationStatus, .outside)
        XCTAssertEqual(model.selectedDeliveryPlace, home)
        XCTAssertFalse(model.canReserve)
        let reopened = try await fixture.open()
        XCTAssertNil(reopened.selectedDeliveryAddress)
        XCTAssertEqual(reopened.savedDeliveryPlaces, [home])
        fixture.rejectReservation = false
        await model.selectDeliveryPlace(home.id)
        await model.reserveBasket()
        XCTAssertEqual(model.reservation?.deliveryAddress, home.destination.details)
        XCTAssertTrue(model.checkoutLocked)
        XCTAssertFalse(model.canEditDeliveryAddress)
        let before = fixture.checked.count
        await model.saveDeliveryPlace(fixture.second, label: .work, editing: home.id)
        await model.checkDeliveryCoverage(at: fixture.second.coordinate)
        XCTAssertFalse(model.deleteDeliveryPlace(home.id))
        XCTAssertFalse(model.toggleDeliveryPlacePin(home.id))
        XCTAssertEqual(fixture.checked.count, before)
        XCTAssertEqual(model.selectedDeliveryPlace, home)
    }

    @MainActor
    func testRevocationWhileCheckingCannotRestoreDeletedPlacesOrAffectOtherOwnersOrProjects() async throws {
        let fixture = try PlaceFixture()
        let other = try PlaceFixture(origin: fixture.origin)
        let elsewhere = try PlaceFixture(owner: fixture.owner)
        defer { fixture.cleanUp(); other.cleanUp(); elsewhere.cleanUp() }
        let model = try await fixture.open()
        await model.saveDeliveryPlace(fixture.first, label: .home)
        let otherAccount = try await other.open()
        let otherProject = try await elsewhere.open()
        XCTAssertTrue(otherAccount.savedDeliveryPlaces.isEmpty)
        XCTAssertTrue(otherProject.savedDeliveryPlaces.isEmpty)
        await otherAccount.saveDeliveryPlace(other.second, label: .work)
        await otherProject.saveDeliveryPlace(elsewhere.third, label: .other)
        let revoke = try XCTUnwrap(model.account?.onRevokedStagingDeletionReturn)
        fixture.onCheck = { revoke(fixture.owner.uuidString.lowercased()) }
        let late = await model.saveDeliveryPlace(fixture.second, label: .work)
        XCTAssertNil(late)
        XCTAssertFalse(model.canEditDeliveryAddress)
        XCTAssertFalse(model.canReserve)
        XCTAssertTrue(model.savedDeliveryPlaces.isEmpty)
        let reopened = try await fixture.open()
        XCTAssertTrue(reopened.savedDeliveryPlaces.isEmpty)
        XCTAssertEqual(otherAccount.selectedDeliveryAddress, other.second)
        XCTAssertEqual(otherProject.selectedDeliveryAddress, elsewhere.third)
    }

    @MainActor
    func testInterleavedDeletionAndUnreadableStorageNeverGetOverwritten() async throws {
        let fixture = try PlaceFixture()
        defer { fixture.cleanUp() }
        let model = try await fixture.open()
        await model.saveDeliveryPlace(fixture.first, label: .home)
        let home = try XCTUnwrap(model.selectedDeliveryPlace)
        let other = try await fixture.open()
        fixture.onCheck = { XCTAssertTrue(other.deleteDeliveryPlace(home.id)) }
        let stale = await model.saveDeliveryPlace(fixture.second, label: .work, editing: home.id)
        XCTAssertEqual(stale, .failed)
        XCTAssertTrue(model.savedDeliveryPlaces.isEmpty)
        XCTAssertFalse(model.canReserve)

        let data = [kSecValueData as String: Data("invalid".utf8)]
        XCTAssertEqual(SecItemUpdate(fixture.keychainQuery as CFDictionary, data as CFDictionary), errSecSuccess)
        let reopened = try await fixture.open()
        XCTAssertTrue(reopened.deliveryPlaceStorageFailed)
        let save = await reopened.saveDeliveryPlace(fixture.third, label: .other)
        XCTAssertEqual(save, .failed)
        XCTAssertFalse(reopened.canReserve)
        XCTAssertTrue(reopened.deliveryPlaceStorageFailed)
        let repaired = [kSecValueData as String: try JSONEncoder().encode(SavedDeliveryPlaces())]
        XCTAssertEqual(SecItemUpdate(fixture.keychainQuery as CFDictionary, repaired as CFDictionary), errSecSuccess)
        XCTAssertTrue(reopened.retryDeliveryPlaceStorage())
        XCTAssertFalse(reopened.deliveryPlaceStorageFailed)
        XCTAssertNil(reopened.selectedDeliveryPlace)
    }
}

@MainActor
private final class PlaceFixture {
    enum Coverage { case inside, outside, offline }
    let owner: UUID
    let origin: URL
    let defaults: UserDefaults
    let suite = "ZooGet.saved-places.\(UUID())"
    let product = UUID()
    let first = DeliveryDestination(addressLine: "Fixture A", landmark: "Test A", coordinate: .init(latitude: 9, longitude: 78))!
    let second = DeliveryDestination(addressLine: "Fixture B", landmark: "Test B", coordinate: .init(latitude: 10, longitude: 79))!
    let third = DeliveryDestination(addressLine: "Fixture C", landmark: "Test C", coordinate: .init(latitude: 11, longitude: 80))!
    var scope: String { "zooget.basket.v1.\(origin.absoluteString).\(owner.uuidString.lowercased())" }
    var coverage = Coverage.inside
    var rejectReservation = false
    var checked: [CLLocationCoordinate2D] = []
    var reservations = 0
    var onCheck: (() async -> Void)?

    var keychainQuery: [String: Any] {
        var service = "app.zooget.customer.delivery-places.v1"
#if DEBUG
        if let suite = ProcessInfo.processInfo.environment["ZOOGET_TEST_DEFAULTS"] { service += ".\(suite)" }
#endif
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: Data(SHA256.hash(data: Data(scope.utf8))).base64EncodedString()
        ]
    }

    init(owner: UUID = UUID(), origin: URL? = nil) throws {
        self.owner = owner
        let project = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(20)
        self.origin = origin ?? URL(string: "https://\(project).supabase.co")!
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    func cleanUp() {
        onCheck = nil
        try? SavedDeliveryPlaceStore.shared.remove(scope: scope, defaults: defaults)
        try? PhoneSessionStore(baseURL: origin).clear()
        defaults.removePersistentDomain(forName: suite)
    }

    func open(location: (() async throws -> CLLocationCoordinate2D)? = nil) async throws -> StorefrontModel {
        let store = PhoneSessionStore(baseURL: origin)
        try store.save(PhoneSession(phone: "", accessToken: "fixture", refreshToken: "fixture",
                                    expiresAt: .distantFuture, userID: owner))
        let client = StorefrontClient(baseURL: origin, key: "sb_publishable_fixture",
                                      pilotQuoteProjectURL: origin.absoluteString, transport: respond)
        let model = StorefrontModel(defaults: defaults, configuration: .connected(client), locationProvider: location)
        XCTAssertTrue(model.savedDeliveryPlaces.isEmpty)
        await model.account?.restoreSession()
        await model.loadCatalog()
        if model.basket.isEmpty { model.changeQuantity(for: try XCTUnwrap(model.products.first), by: 1) }
        return model
    }

    func respond(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let url = try XCTUnwrap(request.url)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        let output: String
        var status = 200
        switch url.lastPathComponent {
        case "storefront_catalog_v5":
            output = """
            [{"id":"\(product)","name_en":"Fixture","name_ta":"சோதனை","pack_size":"1","price_paise":500,
              "category":"pantry","aliases_en":[],"aliases_ta":[],"label_en":null,"label_ta":null,"printed_mrp_paise":null,
              "expiry_kind":null,"printed_expiry":null,"printed_best_before":null}]
            """
        case "check_serviceability_v1":
            XCTAssertEqual(Set(body.keys), ["p_latitude", "p_longitude"])
            checked.append(.init(latitude: try XCTUnwrap(body["p_latitude"] as? Double),
                                 longitude: try XCTUnwrap(body["p_longitude"] as? Double)))
            let callback = onCheck
            onCheck = nil
            await callback?()
            if coverage == .offline { throw URLError(.notConnectedToInternet) }
            output = "[{\"serviceable\":\(coverage == .inside)}]"
        case "reserve_checkout_v2":
            reservations += 1
            XCTAssertEqual(body["p_address_line"] as? String, first.addressLine)
            XCTAssertEqual(body["p_landmark"] as? String, first.landmark)
            XCTAssertEqual(body["p_latitude"] as? Double, first.coordinate.latitude)
            XCTAssertEqual(body["p_longitude"] as? Double, first.coordinate.longitude)
            if rejectReservation {
                status = 400
                output = #"{"code":"P0001","message":"outside_zone"}"#
            } else {
                let expiry = ISO8601DateFormatter().string(from: Date.now.addingTimeInterval(300))
                output = """
                [{"reservation_id":"\(UUID())","expires_at":"\(expiry)","subtotal_paise":500,
                  "items":[{"product_id":"\(product)","name_en":"Fixture","name_ta":"சோதனை","quantity":1,"unit_price_paise":500}],
                  "delivery_address":{"address_line":"\(first.addressLine)","landmark":"\(first.landmark)"}}]
                """
            }
        default:
            XCTFail("Unexpected request")
            throw URLError(.badURL)
        }
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
        return (Data(output.utf8), response)
    }
}
