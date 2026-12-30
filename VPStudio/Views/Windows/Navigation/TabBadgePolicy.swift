import SwiftUI

/// Kept by the application rather than a transient browser scene. A refresh
/// invalidated by another notification is never allowed to publish.
@MainActor
@Observable
final class RootNavigationBadgeCount {
    private(set) var value = 0
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var pendingRead: (@MainActor () async throws -> Int)?

    @discardableResult
    func request(_ read: @escaping @MainActor () async throws -> Int) -> Task<Void, Never> {
        pendingRead = read
        if let worker { return worker }
        let worker = Task { [weak self] in
            while let read = self?.pendingRead, !Task.isCancelled {
                self?.pendingRead = nil
                let count = try? await read()
                guard !Task.isCancelled, let self else { return }
                if self.pendingRead == nil, let count, count != self.value { self.value = count }
            }
            // Reset cancels a worker before allowing its replacement to start.
            if !Task.isCancelled { self?.worker = nil }
        }
        self.worker = worker
        return worker
    }

    func reset() {
        worker?.cancel()
        worker = nil
        pendingRead = nil
        value = 0
    }
}

/// Pure-logic policy determining when tab badge indicators should appear and their colors.
///
/// Each badge is a small dot overlaid on the tab icon to draw attention to actionable state:
/// - **Downloads**: red badge when active downloads are in progress.
/// - **Settings**: orange badge when configuration warnings require attention.
enum TabBadgePolicy {

    /// Returns `true` when a badge dot should be visible on the given tab.
    static func shouldShowBadge(
        for tab: SidebarTab,
        activeDownloadCount: Int,
        settingsWarningCount: Int,
        calendarNewEpisodeCount: Int = 0
    ) -> Bool {
        switch tab {
        case .downloads:
            return activeDownloadCount > 0
        case .settings:
            return settingsWarningCount > 0
        case .calendar:
            return calendarNewEpisodeCount > 0
        default:
            return false
        }
    }

    /// The accent color of the badge dot for a given tab.
    static func badgeColor(for tab: SidebarTab) -> Color {
        switch tab {
        case .downloads: return .red
        case .settings: return .orange
        case .calendar: return .blue
        default: return .clear
        }
    }

    static func countLabel(_ count: Int) -> String { count > 99 ? "99+" : String(max(0, count)) }

    static func accessibilityValue(for tab: SidebarTab, calendarNewEpisodeCount: Int,
                                   activeDownloadCount: Int = 0, settingsWarningCount: Int = 0,
                                   language: NavigationLanguage = .english) -> String {
        let count: Int
        let label: String
        switch tab {
        case .downloads: (count, label) = (activeDownloadCount, "active download")
        case .settings: (count, label) = (settingsWarningCount, "configuration warning")
        case .calendar: (count, label) = (calendarNewEpisodeCount, "new episode")
        default: return ""
        }
        guard count > 0 else { return "" }
        if language != .english { return language.badge(tab, count: count) }
        return "\(count) \(label)\(count == 1 ? "" : "s")"
    }
}
