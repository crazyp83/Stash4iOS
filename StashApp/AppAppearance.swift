import UIKit

/// Saved values match the Settings control: 0 system, 1 light, 2 dark.
enum AppAppearance: Int {
    case system = 0
    case light = 1
    case dark = 2

    /// Existing installs already store the choice under this key.
    static let storageKey = "appearanceMode"

    var interfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .system: return .unspecified
        case .light: return .light
        case .dark: return .dark
        }
    }

    static var saved: AppAppearance {
        AppAppearance(rawValue: UserDefaults.standard.integer(forKey: storageKey)) ?? .system
    }

    func save() {
        UserDefaults.standard.set(rawValue, forKey: Self.storageKey)
    }

    func apply(to window: UIWindow?) {
        window?.overrideUserInterfaceStyle = interfaceStyle
    }
}
