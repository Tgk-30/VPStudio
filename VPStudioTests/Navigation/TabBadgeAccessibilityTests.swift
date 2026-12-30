import SwiftUI
import Testing
@testable import VPStudio

#if os(visionOS)
/// Both navigation layouts read the real new-episode, download and warning
/// counts to VoiceOver on their tabs. The visible marker shows a bounded
/// count ("99+") and is hidden from VoiceOver, so the count isn't read twice.
@MainActor
@Suite("Tab badge counts for VoiceOver", .serialized)
struct TabBadgeAccessibilityTests {
    private func shown(_ view: some View) -> [String] {
        SwiftUIViewDiagnosticHost.accessibleText(view.environment(\.browsingExperience, .advanced), width: 1_400, height: 900)
    }

    /// A navigation store on its own defaults suite; `remove` deletes the suite's
    /// plist so the test leaves nothing in the simulator's preferences.
    private func store() throws -> (store: VPNavigationStore, remove: () -> Void) {
        let name = "TabBadgeAccessibility.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        return (VPNavigationStore(defaults: defaults), {
            defaults.removePersistentDomain(forName: name)
            UserDefaults.standard.removeSuite(named: name)
        })
    }

    @Test(arguments: [false, true])
    func eachLayoutReadsTheActualCounts(sidebar: Bool) throws {
        let size = CGSize(width: 1_400, height: 900)
        let (navigationStore, removeSuite) = try store()
        defer { removeSuite() }
        let text: [String]
        if sidebar {
            text = shown(VPSidebarView(selectedTab: .constant(.discover), opensEnvironmentPicker: false,
                onOpenEnvironmentPicker: {}, onTabSelection: { _ in }, activeDownloadCount: 2, settingsWarningCount: 1,
                calendarNewEpisodeCount: 132, availableSize: size, navigationStore: navigationStore))
        } else {
            text = shown(VPBottomTabBar(selectedTab: .constant(.discover), opensEnvironmentPicker: false,
                onOpenEnvironmentPicker: {}, onTabSelection: { _ in }, activeDownloadCount: 2, settingsWarningCount: 1,
                calendarNewEpisodeCount: 132, availableSize: size, navigationStore: navigationStore))
        }
        for value in [TabBadgePolicy.accessibilityValue(for: .calendar, calendarNewEpisodeCount: 132),
                      TabBadgePolicy.accessibilityValue(for: .downloads, calendarNewEpisodeCount: 0, activeDownloadCount: 2),
                      TabBadgePolicy.accessibilityValue(for: .settings, calendarNewEpisodeCount: 0, settingsWarningCount: 1)] {
            #expect(!value.isEmpty)
            #expect(text.contains { $0.hasSuffix(": " + value) }, "\(value) not read in \(text)")
        }
        #expect(text.contains { $0.hasSuffix(": 132 new episodes") }, "\(text)")
        #expect(!text.contains { $0.contains("99+") }, "the visible marker is read as well: \(text)")
    }
}
#endif
