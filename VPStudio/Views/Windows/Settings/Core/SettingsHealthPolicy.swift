import Foundation

enum SettingsHealthPolicy {
    static func configurationProgress(configured: Int, total: Int) -> Double {
        guard total > 0 else { return 0.0 }
        return Double(configured) / Double(total)
    }

    static func warningCount(statuses: [SettingsRowIndicatorPolicy.StatusKind]) -> Int {
        statuses.filter { $0 == .warning }.count
    }

    static func progressLabel(configured: Int, total: Int) -> String {
        "\(configured)/\(total) configured"
    }

    static func essentialProgressLabel(configured: Int) -> String {
        "\(configured)/\(essentialTotal) essentials configured"
    }

    static func sectionReadinessLabel(configured: Int, total: Int) -> String {
        "\(configured)/\(total) ready"
    }

    static func shouldShowWarningBadge(warningCount: Int) -> Bool {
        warningCount > 0
    }

    /// Returns the number of essential destinations that have a `.positive` status.
    static func essentialConfiguredCount(
        statuses: [SettingsDestination: SettingsDestinationStatus]
    ) -> Int {
        SettingsNavigationCatalog.essentialDestinations
            .filter { statuses[$0]?.kind == .positive }
            .count
    }

    /// Returns the total number of essential destinations (the denominator for health).
    static var essentialTotal: Int {
        SettingsNavigationCatalog.essentialDestinations.count
    }
}

/// Project the full status set through the same visibility rules as the
/// destinations. Searching or pinning a row must not change the badge.
struct SettingsServiceReview: Equatable {
    let warnings: [SettingsDestination]
    let configured: Int
    let total: Int

    init(statuses: [SettingsDestination: SettingsDestinationStatus], experience: BrowsingExperience) {
        let essentials = SettingsNavigationCatalog.essentialDestinations.filter(experience.allows)
        configured = essentials.filter { statuses[$0]?.kind == .positive }.count
        total = essentials.count
        warnings = SettingsNavigationCatalog.orderedDestinations.filter {
            experience.allows($0) && statuses[$0]?.kind == .warning
        }
    }

    init(snapshot: SettingsStatusSnapshot, experience: BrowsingExperience) {
        self.init(statuses: Self.statuses(snapshot, experience: experience), experience: experience)
    }

    static func statuses(_ snapshot: SettingsStatusSnapshot,
                         experience: BrowsingExperience) -> [SettingsDestination: SettingsDestinationStatus] {
        let visible = SettingsNavigationCatalog.orderedDestinations.filter(experience.allows)
        return Dictionary(uniqueKeysWithValues: visible.map { ($0, SettingsStatusFormatter.status(for: $0, snapshot: snapshot)) })
    }

    var progressLabel: String {
        "\(configured)/\(total) essentials configured"
    }
}
