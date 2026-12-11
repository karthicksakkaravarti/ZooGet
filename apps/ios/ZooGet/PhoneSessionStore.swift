import Foundation
import Security

struct PhoneSessionStore {
    private let origin: String
    private let service: String

    init(baseURL: URL, service: String = "app.zooget.customer.supabase.session") {
        let scheme = baseURL.scheme?.lowercased() ?? ""
        let host = baseURL.host()?.lowercased() ?? ""
        let port = baseURL.port ?? 443
        origin = "\(scheme)://\(host):\(port)"
        self.service = service
    }

    private var attributes: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: origin
        ]
    }

    func load() throws -> PhoneSession? {
        var query = attributes
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw StoreError.keychain }
        return try JSONDecoder().decode(PhoneSession.self, from: data)
    }

    func save(_ session: PhoneSession) throws {
        let data = try JSONEncoder().encode(session)
        let payload: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        var status = SecItemUpdate(attributes as CFDictionary, payload as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(attributes.merging(payload) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw StoreError.keychain }
    }

    func clear() throws {
        let status = SecItemDelete(attributes as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw StoreError.keychain }
    }

    private enum StoreError: Error { case keychain }
}
