import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@Suite("Navigation customization")
struct VPNavigationPreferencesTests {
    private func withStore(_ action: (VPNavigationStore, UserDefaults) throws -> Void) rethrows {
        let name = "VPNavigationTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        try action(VPNavigationStore(defaults: defaults), defaults)
    }

    @Test func existingInstallPreservesLastUsedAndWritesNothing() {
        withStore { store, defaults in
            #expect(store.preferences.startupTab(lastSelected: .search) == .search)
            #expect(store.preferences.startupTab(lastSelected: nil) == .discover)
            #expect(defaults.object(forKey: VPNavigationStore.storageKey) == nil)
            #expect(store.canSave)
        }
    }

    @Test func orderNormalizationDropsUnknownAndDuplicatesAndAppendsMissing() throws {
        let data = Data(#"{"version":1,"order":["downloads","settings","downloads","missing","search"],"hidden":["settings","library","library","unknown"]}"#.utf8)
        let value = try JSONDecoder().decode(VPNavigationPreferences.self, from: data)
        #expect(value.order == ["downloads", "search", "discover", "library", "calendar"])
        #expect(value.hidden == ["library"])
        #expect(value.isVisible(.settings))
        #expect(value.mainTabs.contains(.calendar))
    }

    @Test(arguments: SidebarTab.allCases)
    func startDestinationAndHiddenFallback(tab: SidebarTab) {
        var value = VPNavigationPreferences()
        value.start = tab.navigationKey
        #expect(value.startupTab(lastSelected: .library) == tab)
        value.setVisible(false, for: tab)
        #expect(value.isVisible(tab) == (tab == .settings))
        #expect(value.start == (tab == .settings ? "settings" : nil))
    }

    @Test func allHiddenStillLeavesSettingsReachable() {
        var value = VPNavigationPreferences()
        for tab in SidebarTab.allCases { value.setVisible(false, for: tab) }
        #expect(value.mainTabs.isEmpty)
        #expect(value.bottomTabs.isEmpty)
        #expect(value.startupTab(lastSelected: .search) == .settings)
        #expect(value.isVisible(.settings))
    }

    @Test func moveIsBoundedToMainGroupAndExactlyOneStep() {
        var value = VPNavigationPreferences()
        value.move(.discover, by: -1)
        value.move(.settings, by: -1)
        value.move(.environments, by: -1)
        value.move(.discover, by: 2)
        value.move(.discover, by: Int.min)
        #expect(value.order == VPNavigationPreferences.mainKeys)
        value.move(.search, by: -1)
        #expect(value.order == ["search", "discover", "library", "calendar", "downloads"])
        value.move(.downloads, by: 1)
        #expect(value.order.last == "downloads")
    }

    @Test func everyChoicePersistsTogetherAndRestoreIsNavigationOnly() {
        withStore { store, defaults in
            defaults.set("keep", forKey: "appearance-and-history")
            store.update {
                $0.labels = .labels; $0.surface = .solid; $0.start = "library"
                $0.move(.downloads, by: -1); $0.setVisible(false, for: .search)
            }
            let restored = VPNavigationStore(defaults: defaults)
            #expect(restored.preferences == store.preferences)
            #expect(restored.preferences.labels == .labels)
            #expect(restored.preferences.surface.glass == .solid)
            #expect(restored.preferences.startupTab(lastSelected: .search) == .library)
            store.restoreDefaults()
            #expect(store.preferences == VPNavigationPreferences())
            #expect(defaults.string(forKey: "appearance-and-history") == "keep")
            #expect(defaults.object(forKey: VPNavigationStore.storageKey) == nil)
        }
    }

    @Test(arguments: ["not json", #"{"version":99,"start":"library"}"#, #"{"version":1,"labels":"future"}"#, #"{"order":[]}"#])
    func unreadableDataIsProtectedUntilExplicitRestore(raw: String) {
        withStore { store, defaults in
            let data = Data(raw.utf8)
            defaults.set(data, forKey: VPNavigationStore.storageKey)
            store.reload()
            #expect(!store.canSave)
            #expect(!store.update { $0.start = "downloads" })
            #expect(defaults.data(forKey: VPNavigationStore.storageKey) == data)
            store.restoreDefaults()
            #expect(store.canSave)
            #expect(store.update { $0.start = "downloads" })
        }
    }

    @Test(arguments: VPNavigationLabels.allCases)
    func labelRulesKeepAutoAccessibleAndIconsExplicit(mode: VPNavigationLabels) {
        #expect(mode.showsLabels(sidebar: false, accessibility: false) == (mode != .icons))
        #expect(mode.showsLabels(sidebar: true, accessibility: false) == (mode == .labels))
        #expect(mode.showsLabels(sidebar: true, accessibility: true) == (mode != .icons))
    }

    @Test(arguments: [0, 1, 5])
    func constrainedSidebarReservesPinnedControls(tabCount: Int) {
        let height = SidebarLayoutPolicy.mainViewportHeight(tabCount: tabCount, rowHeight: 75, spacing: 5, availableHeight: 500, hasEnvironments: true, chromeScale: 1.25)
        #expect(height >= 0)
        #expect(height <= 212.5)
        if tabCount == 0 { #expect(height == 0) }
        let tiny = SidebarLayoutPolicy.mainViewportHeight(tabCount: tabCount, rowHeight: 180, spacing: 5, availableHeight: 400, hasEnvironments: true, chromeScale: 1.25)
        #expect(tiny == 0)
    }

    @Test @MainActor func navigationSurfacesRenderWithAccessibleTargets() {
        SwiftUIViewDiagnosticHost.render(VPBottomTabBar(selectedTab: .constant(.settings), opensEnvironmentPicker: false, onOpenEnvironmentPicker: {}, onTabSelection: { _ in }, availableSize: CGSize(width: 480, height: 500)))
        SwiftUIViewDiagnosticHost.render(VPSidebarView(selectedTab: .constant(.calendar), opensEnvironmentPicker: false, onOpenEnvironmentPicker: {}, onTabSelection: { _ in }, availableSize: CGSize(width: 480, height: 500)))
    }

    @Test(arguments: [DynamicTypeSize.large, .accessibility5], [CGFloat(320), 480, 1100])
    @MainActor func constrainedBottomDockRendersLastSelectionAndPinnedSettings(textSize: DynamicTypeSize, width: CGFloat) {
        withStore { store, _ in
            for labels in VPNavigationLabels.allCases {
                store.update { $0.labels = labels }
                SwiftUIViewDiagnosticHost.render(VPBottomTabBar(selectedTab: .constant(.environments),
                    opensEnvironmentPicker: false, onOpenEnvironmentPicker: {}, onTabSelection: { _ in },
                    availableSize: CGSize(width: width, height: 500), navigationStore: store)
                    .environment(\.dynamicTypeSize, textSize))
            }
            store.update { value in
                for tab in SidebarTab.allCases { value.setVisible(false, for: tab) }
            }
            #expect(store.preferences.bottomTabs.isEmpty)
            SwiftUIViewDiagnosticHost.render(VPBottomTabBar(selectedTab: .constant(.settings),
                opensEnvironmentPicker: false, onOpenEnvironmentPicker: {}, onTabSelection: { _ in },
                availableSize: CGSize(width: width, height: 500), navigationStore: store)
                .environment(\.dynamicTypeSize, textSize))
        }
    }
}
