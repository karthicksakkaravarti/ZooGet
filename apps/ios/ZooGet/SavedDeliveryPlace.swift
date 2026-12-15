import CryptoKit
import Foundation
import Observation
import Security

struct SavedDeliveryPlace: Codable, Identifiable, Equatable {
    enum Label: String, Codable, CaseIterable {
        case home, work, other
    }

    let id: UUID
    var label: Label
    var destination: DeliveryDestination
    var isPinned: Bool
}

struct SavedDeliveryPlaces: Codable, Equatable {
    var places: [SavedDeliveryPlace] = []
    var selectedID: UUID?
    // The previous place remains saved while choosing a new one. A crash, an
    // unsuccessful check or a map preview must never silently reselect it.
    var pendingSelection: UUID?

    var selected: SavedDeliveryPlace? { places.first { $0.id == selectedID } }
    var pinnedFirst: [SavedDeliveryPlace] {
        places.filter(\.isPinned) + places.filter { !$0.isPinned }
    }

    mutating func save(_ destination: DeliveryDestination, label: SavedDeliveryPlace.Label, editing id: UUID?) -> Bool {
        if let id = id ?? places.first(where: { $0.destination == destination })?.id {
            guard let index = places.firstIndex(where: { $0.id == id }) else { return false }
            places[index].destination = destination
            places[index].label = label
            selectedID = id
        } else {
            let place = SavedDeliveryPlace(id: UUID(), label: label, destination: destination, isPinned: false)
            places.append(place)
            selectedID = place.id
        }
        return true
    }
}

/// One atomic document per project and customer. The Keychain account is opaque
/// even for legacy sessions whose owner identifier was a phone number.
@MainActor
@Observable
final class SavedDeliveryPlaceStore {
    static let shared = SavedDeliveryPlaceStore()
    private enum Failure: Error { case keychain, invalidData }
    private(set) var revision = 0

    func invalidateCache() { revision &+= 1 }

    private func account(_ scope: String) -> String {
        Data(SHA256.hash(data: Data(scope.utf8))).base64EncodedString()
    }

    private func attributes(_ scope: String) -> [String: Any] {
        var service = "app.zooget.customer.delivery-places.v1"
#if DEBUG
        if let suite = ProcessInfo.processInfo.environment["ZOOGET_TEST_DEFAULTS"] {
            service += ".\(suite)"
        }
#endif
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account(scope),
            kSecAttrSynchronizable as String: false
        ]
    }

    func load(scope: String, defaults: UserDefaults) throws -> SavedDeliveryPlaces {
        if defaults.bool(forKey: removalKey(scope)) {
            try finishRemoval(scope: scope, defaults: defaults)
            return SavedDeliveryPlaces()
        }
        let legacyKey = "\(scope).delivery-address"
        var query = attributes(scope)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess {
            guard let data = result as? Data else { throw Failure.keychain }
            let book = try JSONDecoder().decode(SavedDeliveryPlaces.self, from: data)
            guard Set(book.places.map(\.id)).count == book.places.count,
                  book.selectedID == nil || book.selected != nil else { throw Failure.invalidData }
            // Recover a migration interrupted after the protected write.
            if defaults.object(forKey: legacyKey) != nil { defaults.removeObject(forKey: legacyKey) }
            return book
        }
        guard status == errSecItemNotFound else { throw Failure.keychain }
        var book = SavedDeliveryPlaces()
        guard defaults.object(forKey: legacyKey) != nil else { return book }
        if let data = defaults.data(forKey: legacyKey),
           let destination = try? JSONDecoder().decode(DeliveryDestination.self, from: data) {
            _ = book.save(destination, label: .other, editing: nil)
            // Never discard a valid legacy address if the protected write failed.
            try write(book, scope: scope)
        }
        defaults.removeObject(forKey: legacyKey)
        return book
    }

    func save(_ book: SavedDeliveryPlaces, scope: String) throws {
        try write(book, scope: scope)
        invalidateCache()
    }

    private func write(_ book: SavedDeliveryPlaces, scope: String) throws {
        let attributes = attributes(scope)
        let data: [String: Any] = [
            kSecValueData as String: try JSONEncoder().encode(book),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        var status = SecItemUpdate(attributes as CFDictionary, data as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(attributes.merging(data) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure.keychain }
    }

    private func removalKey(_ scope: String) -> String { "zooget.delivery-places.removal.\(account(scope))" }

    func remove(scope: String, defaults: UserDefaults) throws {
        invalidateCache()
        defaults.removeObject(forKey: "\(scope).delivery-address")
        // If protected storage is locked during revocation, deny reads until deletion succeeds.
        defaults.set(true, forKey: removalKey(scope))
        try finishRemoval(scope: scope, defaults: defaults)
    }

    private func finishRemoval(scope: String, defaults: UserDefaults) throws {
        let status = SecItemDelete(attributes(scope) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.keychain }
        defaults.removeObject(forKey: removalKey(scope))
    }
}
