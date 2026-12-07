import Foundation

/// Server address and API key stored on this device.
/// The UserDefaults keys are the ones already used by installed copies.
enum StashSettings {
    static let serverURLKey = "serverURL"
    static let apiKeyKey = "apiKey"
    static let trustServerCertificateKey = "trustServerCertificate"
    static let bypassProxyKey = "debugBypassProxy"
    static let apiKeyOriginKey = "apiKeyOrigin"
    static let hasSessionCookieKey = "hasSessionCookie"

    /// `manual` is a key typed in Settings. `account` is a key read from the signed-in Stash page.
    enum APIKeyOrigin: String {
        case manual
        case account
    }

    static var serverURL: String? {
        get { trimmedValue(forKey: serverURLKey) }
        set { setTrimmed(newValue, forKey: serverURLKey) }
    }

    static var apiKey: String? {
        get { trimmedValue(forKey: apiKeyKey) }
        set { setTrimmed(newValue, forKey: apiKeyKey) }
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

    /// True when this server has Stash's `session` cookie. Updated when the page loads.
    static var hasSessionCookie: Bool {
        get { UserDefaults.standard.bool(forKey: hasSessionCookieKey) }
        set { UserDefaults.standard.set(newValue, forKey: hasSessionCookieKey) }
    }

    /// Off unless someone turns it on. A missing value stays off, so an existing install keeps the normal certificate check.
    static var trustServerCertificate: Bool {
        get { UserDefaults.standard.bool(forKey: trustServerCertificateKey) }
        set { UserDefaults.standard.set(newValue, forKey: trustServerCertificateKey) }
    }

    /// Debug switch. When on, the page opens the server address directly.
    static var bypassProxy: Bool {
        get { UserDefaults.standard.bool(forKey: bypassProxyKey) }
        set { UserDefaults.standard.set(newValue, forKey: bypassProxyKey) }
    }

    /// An http or https address with a host, or nil when the text cannot be loaded.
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
