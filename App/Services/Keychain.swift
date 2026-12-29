import Foundation
import Security

/// The Gemini API key lives in the iOS Keychain, readable only by this app
/// on this device, and is left out of device backups to other devices.
enum Keychain {
    private static var service: String { Bundle.main.bundleIdentifier ?? "saylah" }
    private static let account = "gemini-api-key"

    static func readKey() -> String {
        if TestSupport.fake { return "test-key" }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    @discardableResult
    static func saveKey(_ key: String) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        if trimmed.isEmpty {
            let gone = SecItemDelete(base as CFDictionary)
            return gone == errSecSuccess || gone == errSecItemNotFound
        }
        // A key already stored is changed in place, never deleted first: if the
        // new one cannot be written, the old one is still there.
        let change: [String: Any] = [
            kSecValueData as String: Data(trimmed.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let updated = SecItemUpdate(base as CFDictionary, change as CFDictionary)
        if updated == errSecSuccess { return true }
        guard updated == errSecItemNotFound else { return false }
        var add = base
        add.merge(change) { _, new in new }
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }
}
