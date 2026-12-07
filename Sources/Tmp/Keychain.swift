import Foundation
import Security

/// The tunnel token lives in the login Keychain, never in a file.
enum Keychain {
    private static let service = "dev.mthan.tmp"
    private static let account = "tunnel-token"

    private static var base: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    static func token() -> String? {
        var query = base
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data
        else { return nil }
        let token = String(decoding: data, as: UTF8.self)
        return token.isEmpty ? nil : token
    }

    /// Saves the token, or deletes it when nil/empty.
    @discardableResult
    static func setToken(_ token: String?) -> Bool {
        SecItemDelete(base as CFDictionary)
        guard let token, !token.isEmpty else { return true }
        var item = base
        item[kSecValueData as String] = Data(token.utf8)
        item[kSecAttrLabel as String] = "tmp tunnel token"
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }
}
