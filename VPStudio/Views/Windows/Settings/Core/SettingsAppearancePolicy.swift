import Foundation

enum SettingsAppearancePolicy {
    static func showsRecentDestinationShortcut(_ destination: SettingsDestination, query: String, pinsAppearance: Bool) -> Bool {
        destination.matches(query) && (!pinsAppearance || destination != .appearance)
    }

    static func normalizedMenuBackgroundIntensity(_ rawValue: Double) -> Double {
        VPMenuBackgroundIntensityPolicy.clamped(rawValue)
    }

    static func menuBackgroundIntensityLabel(for rawValue: Double) -> String {
        VPMenuBackgroundIntensityPolicy.percentageLabel(for: normalizedMenuBackgroundIntensity(rawValue))
    }
}
