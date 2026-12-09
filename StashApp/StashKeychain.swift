import Foundation
import Security

/// The Stash API key lives in the Keychain, not in UserDefaults.
enum StashKeychain {
    private static let service = "com.crazyp83.stash4ios"
    private static let account = "apiKey"

    static func read() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status != errSecSuccess {
            StashDebugLog.shared.log(.debug, "keychain", "load miss status \(status)")
            return nil
        }
        guard let data = item as? Data else {
            StashDebugLog.shared.log(.trace, "keychain", "read empty")
            return nil
        }
        let text = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let text, !text.isEmpty else {
            StashDebugLog.shared.log(.trace, "keychain", "read empty")
            return nil
        }
        StashDebugLog.shared.log(.debug, "keychain", "load hit length=\(text.count)")
        return text
    }

    static func save(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            delete()
            return
        }
        let data = Data(trimmed.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let updated = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        StashDebugLog.shared.log(.debug, "keychain", updated == errSecSuccess ? "save updated length=\(trimmed.count)" : "save status \(updated) length=\(trimmed.count)")
        StashDebugLog.shared.log(.info, "keychain", updated == errSecSuccess ? "write updated" : "write status \(updated)", force: true)
        if updated == errSecItemNotFound {
            var insert = query
            insert[kSecValueData as String] = data
            insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let added = SecItemAdd(insert as CFDictionary, nil)
            StashDebugLog.shared.log(.info, "keychain", added == errSecSuccess ? "write added" : "write add status \(added)", force: true)
        }
    }

    static func delete() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let status = SecItemDelete(query as CFDictionary)
        StashDebugLog.shared.log(.info, "keychain", "delete status \(status)", force: true)
    }
}
