#if os(visionOS)
import Foundation
import SwiftUI
import Testing
@testable import VPStudio

/// From a live-data review; recorded-shape OMDb and TMDB replies through
/// LiveCatalogHarness, no network, no keys.
@MainActor
@Suite("No AI provider, no AI actions", .serialized)
struct AIActionAvailabilityTests {
    // MARK: (5) No AI provider, no AI actions

    private func appState(withAI: Bool) async throws -> AppState {
        let database = try DatabaseManager(inMemoryNamed: "no-ai-\(UUID().uuidString)")
        try await database.migrate()
        let state = AppState(database: database, secretStore: TestSecretStore(), testHooks: .init())
        try await state.settingsManager.setString(key: SettingsKeys.omdbApiKey, value: "qa-fixture-not-a-key")
        if withAI {
            try await state.settingsManager.setString(key: SettingsKeys.openAIApiKey, value: "qa-fixture-not-a-key")
            try await state.settingsManager.setString(key: SettingsKeys.defaultAIProvider, value: AIProviderKind.openAI.rawValue)
        }
        // What launch does; nothing here contacts a provider.
        await state.configureAIProviders()
        return state
    }

    /// A fresh install with no AI settings has no usable AI provider.
    @Test func aFreshInstallHasNoAIProviderUntilOneIsConfigured() async throws {
        let fresh = try await appState(withAI: false)
        #expect(await fresh.aiAssistantManager.hasConfiguredProvider == false)
        let configured = try await appState(withAI: true)
        #expect(await configured.aiAssistantManager.hasConfiguredProvider)
    }

    @Test(arguments: [false, true])
    func theTitlePageOffersAIAnalysisOnlyWithAProvider(withAI: Bool) async throws {
        let state = try await appState(withAI: withAI)
        let metadata = StubMetadataProvider()
        await metadata.setDetailResult(MediaItem(id: "tt-no-ai", type: .movie, title: "No AI Fixture", tmdbId: 4243))
        let viewModel = DetailViewModel(appState: state, metadataProviderFactory: { _ in metadata },
                                        indexerManager: StubIndexerManager(), debridManager: StubDebridManager(),
                                        downloadManager: StubDownloadManager())
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            DetailView(preview: MediaPreview(id: "tt-no-ai", type: .movie, title: "No AI Fixture", tmdbId: 4243),
                       initialAction: .none, initialViewModel: viewModel)
        }.environment(state), width: 980, height: 1_600)
        defer { host.close(); viewModel.cancelInFlightWork() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) {
            host.accessibleText().contains("Share title")
        }, "\(host.accessibleText())")
        let text = host.accessibleText()
        #expect(text.contains("Analyze with AI") == withAI, "\(text)")
    }

    @Test(arguments: [false, true])
    func searchOffersAIRecommendationsOnlyWithAProvider(withAI: Bool) async throws {
        let state = try await appState(withAI: withAI)
        // A stub catalog: mounting Search makes no catalog request.
        let model = SearchViewModel(metadataConfigurationServiceFactory: { _ in StubMetadataProvider() })
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack { SearchView(initialViewModel: model) }
            .environment(state).environment(\.browsingExperience, .advanced), height: 1_400)
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) {
            host.accessibleText().contains { $0.hasPrefix("Search filters: ") }
        }, "\(host.accessibleText())")
        let text = host.accessibleText()
        #expect(text.contains("Recommendations") == withAI, "\(text)")
    }
}
#endif
