import Foundation

/// Server address and API key stored on this device.
/// The UserDefaults keys are the ones already used by installed copies.
enum StashSettings {
    static let serverURLKey = "serverURL"
    static let apiKeyKey = "apiKey"

    static var serverURL: String? {
        get { trimmedValue(forKey: serverURLKey) }
        set { setTrimmed(newValue, forKey: serverURLKey) }
    }

    static var apiKey: String? {
        get { trimmedValue(forKey: apiKeyKey) }
        set { setTrimmed(newValue, forKey: apiKeyKey) }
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
