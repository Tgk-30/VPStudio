import SwiftUI
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import VPStudio

@MainActor
@Suite("Browsing experience")
struct BrowsingExperienceTests {
    private func isolatedSettings() async throws -> SettingsManager {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        return SettingsManager(database: database, secretStore: TestSecretStore())
    }

    @Test func oldInstallKeepsFullInterfaceAndSimpleSurvivesRecreation() async throws {
        let settings = try await isolatedSettings()
        let client = YAWFStreamClient(settingsManager: settings)
        let store = BrowsingExperienceStore()
        let key = BrowsingExperienceStore.storageKey
        await store.load(settings, client: client)
        #expect(store.source == .local(.advanced))
        #expect(try await settings.getString(key: key) == nil)
        await store.select(.simple, from: store.source, settings: settings, client: client)
        #expect(store.source == .local(.simple))
        let next = BrowsingExperienceStore()
        await next.load(settings, client: client)
        #expect(next.source == .local(.simple))
        await next.select(.advanced, from: next.source, settings: settings, client: client)
        #expect(try await settings.getString(key: key) == "advanced")
        next.invalidate()
        #expect(next.source == .loading)
    }

    @Test func staleActionCannotOverwriteAnUnknownNewerPreference() async throws {
        let settings = try await isolatedSettings()
        let client = YAWFStreamClient(settingsManager: settings)
        let store = BrowsingExperienceStore()
        await store.load(settings, client: client)
        let displayed = store.source
        try await settings.setString(key: BrowsingExperienceStore.storageKey, value: "future")
        await store.select(.simple, from: displayed, settings: settings, client: client)
        #expect(store.source == .unavailable)
        #expect(!store.source.editable)
        #expect(try await settings.getString(key: BrowsingExperienceStore.storageKey) == "future")
    }

    @Test func temporaryCalendarOmissionDoesNotChangeTheSavedStartOrOtherHiddenTabs() {
        var saved = VPNavigationPreferences()
        saved.start = SidebarTab.calendar.navigationKey
        saved.setVisible(false, for: .library)
        let simple = BrowsingExperience.simple.navigation(saved)
        #expect(!simple.isVisible(.calendar))
        #expect(!simple.isVisible(.library))
        #expect(simple.startupTab(lastSelected: .calendar) != .calendar)
        #expect(simple.isVisible(.downloads))
        #expect(simple.isVisible(.settings))
        #expect(BrowsingExperience.advanced.navigation(saved).startupTab(lastSelected: nil) == .calendar)
    }

    @Test func settingsAndJumpShareVisibilityWithoutHidingSetupOrRecovery() {
        let simple = BrowsingExperience.simple
        let rows = simple.groups(matching: "", pinsAppearance: true, recent: .player).flatMap(\.destinations)
        #expect(Set(rows).count == rows.count)
        for destination in [SettingsDestination.appearance, .player, .resetData, .indexers, .debridCloud, .ai, .testMode] {
            #expect(!rows.contains(destination))
        }
        for destination in [SettingsDestination.yawfStream, .metadata, .debrid, .subtitles] {
            #expect(rows.contains(destination))
        }
        // Journey J6: Library and Downloads repeat their tabs, so they aren't listed when
        // browsing, but Search settings still finds them.
        for (query, destination) in [("downloads", SettingsDestination.downloads), ("library", .library)] {
            #expect(!rows.contains(destination))
            #expect(simple.groups(matching: query, pinsAppearance: true, recent: nil).flatMap(\.destinations).contains(destination))
        }
        #expect(simple.groups(matching: "caption", pinsAppearance: false, recent: nil)
            .flatMap(\.destinations).contains(.subtitles))
        #expect(BrowsingExperience.matches("Simple mode"))
        #expect(!BrowsingExperience.matches("captions"))
        let quick = QuickJump.results("", preferences: .init(), canSaveTheme: true, experience: .simple)
        #expect(!quick.contains(.tab(.calendar)))
        #expect(quick.contains(.tab(.downloads)))
        #expect(quick.contains(.setting(.player)))
        #expect(!quick.contains(.setting(.indexers)))
        #expect(!quick.contains(.setting(.debridCloud)))
        #expect(!quick.contains(.setting(.ai)))
        let matches = QuickJump.results("simple mode", preferences: .init(), canSaveTheme: false, experience: .simple)
        #expect(matches.contains(.tab(.settings)))
        #expect(matches.contains(.catalog("simple mode")))
    }

    @Test func earlierJumpCannotEnterHiddenDestination() throws {
        let state = AppState(testHooks: .init())
        state.isBootstrapping = false
        let origin = try #require(QuickJumpOrigin(state))
        var navigated = false
        for command in [QuickJump.tab(.calendar), .setting(.indexers), .setting(.debridCloud), .setting(.ai)] {
            let accepted = origin.perform(command, in: state, preferences: .init(), experience: .simple) { _, _ in
                navigated = true
            }
            #expect(!accepted)
        }
        #expect(!navigated)
    }

    #if canImport(UIKit)
    @Test func bothNavigationSurfacesRespectTheSameModeWithoutWritingItBack() throws {
        guard let directory = ProcessInfo.processInfo.environment["VPSTUDIO_EXPERIENCE_OUTPUT"] else { return }
        let domain = "Experience.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = VPNavigationStore(defaults: defaults)
        let size = CGSize(width: 1400, height: 1100)
        let saved = store.update { $0.start = SidebarTab.calendar.navigationKey }
        #expect(saved)
        let initial = defaults.data(forKey: VPNavigationStore.storageKey)
        #expect(initial != nil)
        func capture(_ view: some View, _ mode: BrowsingExperience, _ name: String) throws -> CGSize {
            let content = view.padding(12).background(VPColor.abyss)
                .environment(\.colorScheme, .dark).environment(\.browsingExperience, mode)
            let image = try #require(ImageRenderer(content: content).uiImage)
            let file = mode.rawValue + "-" + name + ".png"
            try #require(image.pngData()).write(to: URL(fileURLWithPath: directory).appending(path: file))
            return image.size
        }
        let dock = VPBottomTabBar(selectedTab: .constant(.downloads), opensEnvironmentPicker: false,
            onOpenEnvironmentPicker: {}, onTabSelection: { _ in }, availableSize: size, navigationStore: store)
        let rail = VPSidebarView(selectedTab: .constant(.downloads), opensEnvironmentPicker: false,
            onOpenEnvironmentPicker: {}, onTabSelection: { _ in }, availableSize: size, navigationStore: store)
        let short = try capture(dock, .simple, "dock")
        let full = try capture(dock, .advanced, "dock")
        #expect(short.width < full.width)
        let small = try capture(rail, .simple, "sidebar")
        let tall = try capture(rail, .advanced, "sidebar")
        #expect(small.height < tall.height)
        #expect(defaults.data(forKey: VPNavigationStore.storageKey) == initial)
        #expect(store.preferences.startupTab(lastSelected: nil) == .calendar)
    }

    @Test func experienceControlAndVisibleRoutes() throws {
        guard let directory = ProcessInfo.processInfo.environment["VPSTUDIO_EXPERIENCE_OUTPUT"] else { return }
        let output = URL(fileURLWithPath: directory)
        for mode in BrowsingExperience.allCases {
            let settings = QuickJump.results("", preferences: .init(), canSaveTheme: false, experience: mode)
                .filter { if case .setting = $0 { return true }; return false }
            let view = QuickJumpRows(rows: settings, active: nil, appearance: .init(), choose: { _ in })
                .frame(width: 510).padding(12).background(VPColor.abyss).environment(\.colorScheme, .dark)
            let image = try #require(ImageRenderer(content: view).uiImage)
            try #require(image.pngData()).write(to: output.appending(path: mode.rawValue + "-routes.png"))
            for size in [DynamicTypeSize.large, .accessibility5] {
                let narrow = size.isAccessibilitySize
                let control = ExperiencePicker(source: .local(mode), busy: false, failed: false) { _ in }
                    .frame(width: narrow ? 440 : 710).background(VPColor.abyss)
                    .environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, size)
                let rendered = try #require(ImageRenderer(content: control).uiImage)
                let file = mode.rawValue + (narrow ? "-large.png" : "-standard.png")
                try #require(rendered.pngData()).write(to: output.appending(path: file))
            }
        }
    }
    #endif
}
