import Foundation

/// Server address and certificate choice stored on this device.
/// The UserDefaults keys are the ones already used by installed copies.
/// The API key itself is kept in the Keychain.
enum StashSettings {
    static let serverURLKey = "serverURL"
    static let apiKeyKey = "apiKey"
    static let trustServerCertificateKey = "trustServerCertificate"
    static let apiKeyOriginKey = "apiKeyOrigin"
    static let hasSessionCookieKey = "hasSessionCookie"
    static let declinedGenerateKey = "declinedAPIKeyGenerate"
    static let debugLoggingKey = "debugLoggingEnabled"
    static let performerGenderKey = "performerGenderFilter"
    static let authModeKey = "authMode"
    static let faceIDLockKey = "faceIDLock"
    static let cellularResolutionKey = "cellularResolution"

    /// `apiKey` sends the Keychain key as the `ApiKey` header. `session` uses the password cookie and does not send the key.
    enum AuthMode: String {
        case session
        case apiKey
    }

    /// `manual` is a key typed in Settings. `account` is a key read from Stash.
    enum APIKeyOrigin: String {
        case manual
        case account
    }

    static var serverURL: String? {
        get { trimmedValue(forKey: serverURLKey) }
        set { setTrimmed(newValue, forKey: serverURLKey) }
    }

    static var apiKey: String? {
        get {
            if let key = StashKeychain.read() { return key }
            guard let legacy = trimmedValue(forKey: apiKeyKey) else { return nil }
            StashKeychain.save(legacy)
            UserDefaults.standard.removeObject(forKey: apiKeyKey)
            return legacy
        }
        set {
            UserDefaults.standard.removeObject(forKey: apiKeyKey)
            if let newValue = newValue?.trimmingCharacters(in: .whitespacesAndNewlines), !newValue.isEmpty {
                StashKeychain.save(newValue)
            } else {
                StashKeychain.delete()
            }
        }
    }

    /// A key saved before this flag existed was typed in Settings.
    static var apiKeyOrigin: APIKeyOrigin? {
        get {
            if let raw = UserDefaults.standard.string(forKey: apiKeyOriginKey) {
                return APIKeyOrigin(rawValue: raw)
            }
            return apiKey == nil ? nil : .manual
        }
        set {
            if let newValue {
                UserDefaults.standard.set(newValue.rawValue, forKey: apiKeyOriginKey)
            } else {
                UserDefaults.standard.removeObject(forKey: apiKeyOriginKey)
            }
        }
    }

    /// Live cookie check for the saved server. The stored flag is only a fallback when no server URL is set.
    static var hasSessionCookie: Bool {
        get {
            if let server = serverURL.flatMap({ validatedServerURL(from: $0) }) {
                return liveSessionCookie(for: server)
            }
            return UserDefaults.standard.bool(forKey: hasSessionCookieKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: hasSessionCookieKey) }
    }

    static func liveSessionCookie(for server: URL) -> Bool {
        let cookies = HTTPCookieStorage.shared.cookies ?? []
        return cookies.contains {
            StashHTTPFraming.isSessionCookie(name: $0.name, domain: $0.domain, server: server)
        }
    }

    /// Off unless someone turns it on. A missing value stays off, so an existing install keeps the normal certificate check.
    static var trustServerCertificate: Bool {
        get { UserDefaults.standard.bool(forKey: trustServerCertificateKey) }
        set { UserDefaults.standard.set(newValue, forKey: trustServerCertificateKey) }
    }

    /// Missing means Female. An empty string is the saved All choice.
    static var performerGender: String {
        get {
            if UserDefaults.standard.object(forKey: performerGenderKey) == nil { return "FEMALE" }
            return UserDefaults.standard.string(forKey: performerGenderKey) ?? ""
        }
        set { UserDefaults.standard.set(newValue, forKey: performerGenderKey) }
    }

    /// Missing means off. A saved true or false is kept for people who already chose.
    static var debugLogging: Bool {
        get {
            if UserDefaults.standard.object(forKey: debugLoggingKey) == nil { return false }
            return UserDefaults.standard.bool(forKey: debugLoggingKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: debugLoggingKey) }
    }

    static var declinedAPIKeyGenerate: Bool {
        get { UserDefaults.standard.bool(forKey: declinedGenerateKey) }
        set { UserDefaults.standard.set(newValue, forKey: declinedGenerateKey) }
    }

    /// Missing means: use a key already in the Keychain, otherwise the password session.
    static var authMode: AuthMode? {
        get {
            guard let raw = UserDefaults.standard.string(forKey: authModeKey) else { return nil }
            return AuthMode(rawValue: raw)
        }
        set {
            if let newValue {
                UserDefaults.standard.set(newValue.rawValue, forKey: authModeKey)
            } else {
                UserDefaults.standard.removeObject(forKey: authModeKey)
            }
        }
    }

    static var faceIDLock: Bool {
        get { UserDefaults.standard.bool(forKey: faceIDLockKey) }
        set { UserDefaults.standard.set(newValue, forKey: faceIDLockKey) }
    }

    /// HLS `resolution` value used when the network path is marked expensive. `ORIGINAL` means no cap.
    static var cellularResolution: String {
        get { UserDefaults.standard.string(forKey: cellularResolutionKey) ?? "STANDARD_HD" }
        set { UserDefaults.standard.set(newValue, forKey: cellularResolutionKey) }
    }

    static var usesAPIKey: Bool {
        let mode = authMode ?? ((apiKey?.isEmpty == false) ? .apiKey : .session)
        return mode == .apiKey && apiKey?.isEmpty == false
    }

    static func validatedServerURL(from raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty else {
            return nil
        }
        return url
    }

    static func rememberSessionCookie(for server: URL) {
        let cookies = HTTPCookieStorage.shared.cookies(for: server) ?? []
        hasSessionCookie = cookies.contains {
            StashHTTPFraming.isSessionCookie(name: $0.name, domain: $0.domain, server: server)
        }
    }

    static func clearCookies(for server: URL) {
        let cookies = HTTPCookieStorage.shared.cookies(for: server) ?? []
        for cookie in cookies {
            HTTPCookieStorage.shared.deleteCookie(cookie)
        }
        hasSessionCookie = false
    }

    private static func trimmedValue(forKey key: String) -> String? {
        let value = UserDefaults.standard.string(forKey: key)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    private static func setTrimmed(_ value: String?, forKey key: String) {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmed, !trimmed.isEmpty {
            UserDefaults.standard.set(trimmed, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }
}
