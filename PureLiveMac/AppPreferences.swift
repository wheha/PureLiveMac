import Combine
import Foundation

@MainActor
final class AppPreferences: ObservableObject {
    static let shared = AppPreferences()

    private enum Keys {
        static let latencyProfile = "purelive.pref.latencyProfile"
        static let appearanceMode = "purelive.pref.appearanceMode"
        static let defaultVolume = "purelive.pref.defaultVolume"
        static let preferredAspectFill = "purelive.pref.preferredAspectFill"
        static let showStatsHUD = "purelive.pref.showStatsHUD"
    }

    private let defaults: UserDefaults

    @Published var latencyProfile: LatencyProfile {
        didSet { defaults.set(latencyProfile.rawValue, forKey: Keys.latencyProfile) }
    }

    @Published var appearanceMode: AppearanceMode {
        didSet { defaults.set(appearanceMode.rawValue, forKey: Keys.appearanceMode) }
    }

    @Published var defaultVolume: Float {
        didSet {
            let clamped = max(0, min(1, defaultVolume))
            if clamped != defaultVolume {
                defaultVolume = clamped
                return
            }
            defaults.set(clamped, forKey: Keys.defaultVolume)
        }
    }

    @Published var preferredAspectFill: Bool {
        didSet { defaults.set(preferredAspectFill, forKey: Keys.preferredAspectFill) }
    }

    @Published var showStatsHUD: Bool {
        didSet { defaults.set(showStatsHUD, forKey: Keys.showStatsHUD) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let raw = defaults.string(forKey: Keys.latencyProfile),
           let value = LatencyProfile(rawValue: raw) {
            self.latencyProfile = value
        } else {
            self.latencyProfile = .ultraLow
        }

        if let raw = defaults.string(forKey: Keys.appearanceMode),
           let value = AppearanceMode(rawValue: raw) {
            self.appearanceMode = value
        } else {
            self.appearanceMode = .system
        }

        if defaults.object(forKey: Keys.defaultVolume) != nil {
            self.defaultVolume = max(0, min(1, defaults.float(forKey: Keys.defaultVolume)))
        } else {
            self.defaultVolume = 1.0
        }

        self.preferredAspectFill = defaults.bool(forKey: Keys.preferredAspectFill)
        self.showStatsHUD = defaults.bool(forKey: Keys.showStatsHUD)
    }
}
