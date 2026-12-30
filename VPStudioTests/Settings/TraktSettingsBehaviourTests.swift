import SwiftUI
import Testing
@testable import VPStudio

/// Trakt settings follow changes saved elsewhere (another window, a reset),
/// unless automatic reload is turned off for previews and hosting.
@MainActor
@Suite("Trakt settings behaviour", .serialized)
struct TraktSettingsBehaviourTests {
    private func appState() async throws -> AppState {
        let database = try DatabaseManager(inMemoryNamed: "trakt-settings-\(UUID().uuidString)")
        try await database.migrate()
        return AppState(database: database, secretStore: TestSecretStore())
    }

    private func foldersToggle(_ text: [String]) -> String? {
        text.first { $0.hasPrefix("Sync Folders as Trakt Lists") }
    }

    /// Suspends (rather than spinning the run loop) so the page's own
    /// main-actor reload tasks get to run.
    private func settle(_ seconds: Double = 0.3) async {
        try? await Task.sleep(for: .seconds(seconds))
    }

    @Test func aSettingChangedElsewhereShowsUpAfterTheChangeNotification() async throws {
        let state = try await appState()
        try await state.settingsManager.setBool(key: SettingsKeys.traktSyncFolders, value: false)
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            NavigationStack { TraktSettingsView() }.environment(state))
        defer { host.close() }
        await settle(0.6)
        let before = try #require(foldersToggle(host.accessibleText()), "\(host.accessibleText())")

        try await state.settingsManager.setBool(key: SettingsKeys.traktSyncFolders, value: true)
        NotificationCenter.default.post(name: .settingsDidChange, object: nil)
        await settle(0.6)
        let after = try #require(foldersToggle(host.accessibleText()))
        #expect(before != after, "before \(before) after \(after)")
    }

    @Test func withAutomaticReloadOffTheShownValuesStayPut() async throws {
        let state = try await appState()
        try await state.settingsManager.setBool(key: SettingsKeys.traktSyncFolders, value: true)
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            NavigationStack { TraktSettingsView(initialSyncFolders: false, disablesAutomaticReload: true) }.environment(state))
        defer { host.close() }
        await settle(0.6)
        let before = try #require(foldersToggle(host.accessibleText()))
        NotificationCenter.default.post(name: .settingsDidChange, object: nil)
        await settle(0.6)
        #expect(foldersToggle(host.accessibleText()) == before)
    }
}
