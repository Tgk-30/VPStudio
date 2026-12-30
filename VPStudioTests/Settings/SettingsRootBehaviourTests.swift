import SwiftUI
import Testing
@testable import VPStudio

@MainActor
@Suite("Settings root behaviour", .serialized)
struct SettingsRootBehaviourTests {
    private func root() async throws -> (SwiftUIViewDiagnosticHost.LiveHost, DatabaseManager) {
        let database = try DatabaseManager(inMemoryNamed: "settings-root-\(UUID().uuidString)")
        try await database.migrate()
        let state = AppState(database: database, secretStore: TestSecretStore())
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack { SettingsView() }.environment(state), height: 2_600)
        return (host, database)
    }

    private func summary(_ host: SwiftUIViewDiagnosticHost.LiveHost) -> String? {
        host.accessibleText().first { $0.hasPrefix("Service setup:") }
    }

    @Test(arguments: [false, true])
    func quickJumpOnlyOffersTheCleanupRowThatSettingsShows(saved: Bool) async throws {
        let request = QuickJumpRequest()
        request.offersSimklCleanup = !saved
        var snapshot = SettingsStatusSnapshot()
        snapshot.hasSimklCredentials = saved
        let status = SettingsStatusFormatter.status(for: .simkl, snapshot: snapshot)
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            SettingsView(initialDestinationStatuses: [.simkl: status], disablesAutomaticTasks: true)
        }.environment(AppState(testHooks: .init())).environment(request), height: 3_600)
        defer { host.close() }
        let updated = await SwiftUIViewDiagnosticHost.waitUntil {
            request.offersSimklCleanup == saved && host.accessibleText().contains { $0.hasPrefix("Playback") }
        }
        try #require(updated)
        let visible = host.accessibleText().contains { $0.hasPrefix("Simkl") }
        let commands = QuickJump.results("", preferences: .init(), canSaveTheme: false,
                                         offersSimklCleanup: request.offersSimklCleanup)
        #expect(visible == saved)
        #expect(commands.contains(.setting(.simkl)) == visible)
    }

    /// Matrix row C07 (setup replay): Settings' Quick Actions "Run Setup" asks the app to
    /// show the setup wizard again; nothing else changes. (The wizard itself is presented by
    /// ContentView, which cannot be mounted here; seams-needed.md.)
    @Test func runSetupWizardAsksTheAppToShowSetupAgain() async throws {
        let database = try DatabaseManager(inMemoryNamed: "settings-setup-\(UUID().uuidString)")
        try await database.migrate()
        let state = IsolatedAppState.make(database: database)
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack { SettingsView() }.environment(state), height: 2_600)
        defer { host.close() }
        func button() -> NSObject? {
            SwiftUIViewDiagnosticHost.elements(host.rootView).first {
                // Quick Actions reads "Run Setup" (candidate 62 showed it; "Run Setup Wizard" is the
                // label of another layout's quick action).
                $0.accessibilityLabel == "Run Setup" && $0.accessibilityTraits.contains(.button)
                    && !$0.accessibilityTraits.contains(.notEnabled)
            }
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { button() != nil },
                     "no Run Setup in Settings: \(host.accessibleText())")
        #expect(!state.isShowingSetup)
        try #require(button()?.accessibilityActivate() == true)
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { state.isShowingSetup },
                "the setup wizard was not requested; Settings then showed: \(host.accessibleText())")
    }

    @Test func setupSummaryUpdatesWhenAProviderIsAddedElsewhere() async throws {
        let (host, database) = try await root()
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil {
            summary(host) != nil && host.accessibleText().contains("Review Search Providers")
        })
        let before = try #require(summary(host), "\(host.accessibleText())")
        #expect(host.accessibleText().contains("Review Search Providers"))
        try await database.saveIndexerConfig(IndexerConfig(id: "qa-root-indexer", name: "QA Root Indexer", indexerType: .torznab,
            baseURL: "https://indexer.example", apiKey: nil, isActive: true, priority: 0, apiKeyTransport: .header))
        NotificationCenter.default.post(name: .indexersDidChange, object: nil)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil {
            guard let current = summary(host) else { return false }
            return current != before && !host.accessibleText().contains("Review Search Providers")
        })
        let after = try #require(summary(host))
        #expect(after != before, "before \(before) after \(after)")
        #expect(!host.accessibleText().contains("Review Search Providers"), "\(host.accessibleText())")
    }

    @Test func theExperienceChoiceLoadsUnderTheAppHost() async throws {
        let database = try DatabaseManager(inMemoryNamed: "settings-root-experience-\(UUID().uuidString)")
        try await database.migrate()
        let state = AppState(database: database, secretStore: TestSecretStore())
        state.isBootstrapping = false   // as after app startup
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack { SettingsView() }
            .modifier(BrowsingExperienceHost(disablesAutomaticTasks: false))
            .environment(state), height: 2_600)
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) {
            let labels = host.accessibleText()
            return !labels.contains("Loading preferences…") && labels.contains { $0.contains("On this device") }
        })
        #expect(host.accessibleText().contains { $0.contains("On this device") }, "\(host.accessibleText())")
    }

    @Test func aRestoredSearchFiltersTheListAndResettingAllDataClearsIt() async throws {
        let domain = "settings-root-search-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set("trakt", forKey: "settings.search_query")
        let database = try DatabaseManager(inMemoryNamed: "settings-root-search-\(UUID().uuidString)")
        try await database.migrate()
        let state = AppState(database: database, secretStore: TestSecretStore())
        state.isBootstrapping = false
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack { SettingsView() }
            .environment(state).defaultAppStorage(defaults), height: 2_600)
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil {
            let labels = host.accessibleText()
            return labels.contains { $0.hasPrefix("Trakt") } && !labels.contains { $0.hasPrefix("Environments") }
        })
        let filtered = host.accessibleText()
        #expect(filtered.contains { $0.hasPrefix("Trakt") }, "\(filtered)")
        #expect(!filtered.contains { $0.hasPrefix("Environments") }, "\(filtered)")

        NotificationCenter.default.post(name: .appDidResetAllData, object: nil)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil {
            defaults.string(forKey: "settings.search_query") == ""
                && host.accessibleText().contains { $0.hasPrefix("Environments") }
        })
        let cleared = host.accessibleText()
        #expect(cleared.contains { $0.hasPrefix("Environments") }, "\(cleared)")
        #expect(defaults.string(forKey: "settings.search_query") == "")
    }
}
