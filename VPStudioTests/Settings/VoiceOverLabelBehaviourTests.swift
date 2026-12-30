import SwiftUI
import Testing
@testable import VPStudio

/// Controls that carry only an icon or a slider must still say what they do
/// to VoiceOver. Read from the hosted screens, not from the source.
@MainActor
@Suite("VoiceOver labels on key screens", .serialized)
struct VoiceOverLabelBehaviourTests {
    private func appState() async throws -> AppState {
        let database = try DatabaseManager(inMemoryNamed: "voiceover-\(UUID().uuidString)")
        try await database.migrate()
        return AppState(database: database, secretStore: TestSecretStore())
    }

    @Test func recentSearchesNameEachTermAndTheClearAction() {
        let text = SwiftUIViewDiagnosticHost.accessibleText(
            RecentSearchesSection(searches: ["Dune", "Severance"], onSelect: { _ in }, onRemove: { _ in }, onClear: {}))
        for expected in ["Clear recent searches", "Search for Dune again", "Remove Dune from recent searches",
                         "Search for Severance again", "Remove Severance from recent searches"] {
            #expect(text.contains(expected), "\(expected) missing from \(text)")
        }
    }

    @Test func subtitleSettingsReadOutTheirCurrentValues() async throws {
        let state = try await appState()
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack { SubtitleSettingsView() }.environment(state), height: 2_600)
        defer { host.close() }
        try? await Task.sleep(for: .milliseconds(700))
        let text = host.accessibleText()
        #expect(text.contains { $0.hasPrefix("Subtitle Languages: ") }, "\(text)")
        #expect(text.contains { $0.hasPrefix("Audio Language: ") }, "\(text)")
        #expect(text.contains("Subtitle size: 100%"), "\(text)")
        #expect(text.contains { $0.hasPrefix("Auto-Search Subtitles") }, "\(text)")
        #expect(text.contains { $0.hasPrefix("Subtitle sync offset: ") }, "\(text)")
        #expect(text.contains("Smaller subtitles") && text.contains("Larger subtitles"), "\(text)")
    }

    /// Recommendations is named when an AI provider is configured and absent when not.
    @Test(arguments: [false, true])
    func searchFieldFiltersAndRecommendationsAreNamed(withAI: Bool) async throws {
        let state = try await appState()
        try await state.settingsManager.setString(key: SettingsKeys.omdbApiKey, value: "qa-fixture-not-a-key")
        if withAI {
            try await state.settingsManager.setString(key: SettingsKeys.openAIApiKey, value: "qa-fixture-not-a-key")
            try await state.settingsManager.setString(key: SettingsKeys.defaultAIProvider, value: AIProviderKind.openAI.rawValue)
        }
        // What launch does; nothing here contacts a provider.
        await state.configureAIProviders()
        // A live stub catalog (no network) with trending titles and genre
        // browsing, so the start page shows starter titles and categories.
        let model = SearchViewModel(metadataService: TrendingCatalogStub(
            movies: (1...3).map { MediaPreview(id: "movie-tmdb-\(7_100 + $0)", type: .movie, title: "Starter Movie \($0)") },
            series: (1...3).map { MediaPreview(id: "series-tmdb-\(7_200 + $0)", type: .series, title: "Starter Show \($0)") }))
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack { SearchView(initialViewModel: model) }
            .environment(state).environment(\.secureArtworkRequestPool, NoNetworkHarness.artworkPool()), height: 1_400)
        defer { host.close() }
        _ = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) {
            host.accessibleText().filter { $0.hasPrefix("Search for ") }.count >= 3
        }
        let text = host.accessibleText()
        #expect(text.contains("Search movies and TV shows"), "\(text)")
        #expect(text.contains { $0.hasPrefix("Search filters: ") }, "\(text)")
        #expect(text.contains("Recommendations") == withAI, "\(text)")
        #expect(text.filter { $0.hasPrefix("Search for ") }.count >= 3, "starter titles say what they do: \(text)")
        // Category tiles carry their name and what they hold; grouped under headings.
        #expect(text.contains("Sci-Fi, FUTURISTIC"), "\(text)")
        #expect(["Genres", "Moods", "Lists"].allSatisfy(text.contains), "\(text)")
    }
}

@MainActor
@Suite("Simkl disconnect confirmation", .serialized)
struct SimklDisconnectConfirmationTests {
    @Test func disconnectAsksFirst() async throws {
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            SimklSettingsView(initialHasSavedAuthorization: true, disablesAutomaticTasks: true)
        }.environment(IsolatedAppState.make()))
        defer { host.close() }
        try? await Task.sleep(for: .milliseconds(500))
        #expect(host.activate("Disconnect"), "\(host.accessibleText())")
        try? await Task.sleep(for: .milliseconds(600))
        let dialog = host.presentedText()
        #expect(dialog.contains { $0.contains("Disconnect Simkl?") }, "\(dialog)")
        #expect(dialog.contains { $0.contains("removes the Simkl sign-in saved on this device") }, "\(dialog)")
    }
}

@Suite("Setup wizard error presentation")
struct SetupWizardErrorPresentationTests {
    struct Failure: LocalizedError { let errorDescription: String? }

    @Test func secretsAreRedactedFromSetupErrors() {
        let shown = SetupWizardErrorPresentationPolicy.displayMessage(for: Failure(errorDescription:
            "Debrid validation failed: https://api.real-debrid.com/rest/1.0/user?auth_token=setup-secret-token-123456"))
        #expect(!shown.contains("setup-secret-token-123456"), "\(shown)")
        #expect(shown.contains("Debrid validation failed"))
    }
}
