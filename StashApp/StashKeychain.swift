import Foundation
import Security

/// The Stash API key lives in the Keychain, not in UserDefaults.
enum StashKeychain {
    private static let service = "com.crazyp83.stash4ios"
    private static let account = "apiKey"
    private static let cacheLock = NSLock()
    private enum Cache {
        case unknown
        case loaded(String?)
    }
    private static var cache = Cache.unknown

    static func read(ignoringCache: Bool = false) -> String? {
        if !ignoringCache {
            cacheLock.lock()
            if case .loaded(let value) = cache {
                cacheLock.unlock()
                return value
            }
            cacheLock.unlock()
        }
        let value = readKeychain()
        cacheLock.lock()
        cache = .loaded(value)
        cacheLock.unlock()
        return value
    }

    static func invalidate() {
        cacheLock.lock()
        cache = .unknown
        cacheLock.unlock()
    }

    private static func readKeychain() -> String? {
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
        invalidate()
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
            if added == errSecSuccess {
                cacheLock.lock()
                cache = .loaded(trimmed)
                cacheLock.unlock()
            }
            return
        }
        if updated == errSecSuccess {
            cacheLock.lock()
            cache = .loaded(trimmed)
            cacheLock.unlock()
        }
    }

    static func delete() {
        invalidate()
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let status = SecItemDelete(query as CFDictionary)
        cacheLock.lock()
        cache = .loaded(nil)
        cacheLock.unlock()
        StashDebugLog.shared.log(.info, "keychain", "delete status \(status)", force: true)
    }
}
