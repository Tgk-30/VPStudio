import SwiftUI
import Testing
import UIKit
@testable import VPStudio

/// Live-data review, batch 1 (2026-12-20): one setup wording, no generic tail,
/// a setup card instead of an alert, AI offered only when set up, TMDB
/// attribution, and the Featured banner meeting the window's top edge.
@MainActor
@Suite("Live UI batch 1", .serialized)
struct LiveUIBatch1Tests {
    private func appState(omdbKey: String? = nil, openAIKey: String? = nil,
                          ollamaEndpoint: String? = nil) async throws -> AppState {
        let database = try DatabaseManager(inMemoryNamed: "live-ui-1-\(UUID().uuidString)")
        try await database.migrate()
        let state = AppState(database: database, secretStore: TestSecretStore())
        if let omdbKey { try await state.settingsManager.setString(key: SettingsKeys.omdbApiKey, value: omdbKey) }
        if let openAIKey { try await state.settingsManager.setString(key: SettingsKeys.openAIApiKey, value: openAIKey) }
        if let ollamaEndpoint {
            try await state.settingsManager.setString(key: SettingsKeys.ollamaEndpoint, value: ollamaEndpoint)
        }
        await state.configureAIProviders()
        return state
    }

    // MARK: Setup wording (A1, A3)

    @Test func everyScreenUsesTheSameSetupWordsAndNamesTheSameKey() {
        let home = DiscoverErrorPresentationPolicy.presentation(for: .metadataSetupRequired(feature: "Discover"))
        let search = ExploreSearchFailurePresentation(error: .metadataSetupRequired(feature: "Search"))
        #expect(home.isSetupError)
        #expect(home.headline == MetadataSetupCopy.title)
        #expect(search.title == MetadataSetupCopy.title)
        #expect(home.message == MetadataSetupCopy.message(for: .browse))
        for purpose in [MetadataSetupCopy.Purpose.browse, .search, .details] {
            #expect(MetadataSetupCopy.message(for: purpose).contains(MetadataSetupCopy.requiredKey))
            #expect(!MetadataSetupCopy.message(for: purpose).contains("metadata provider"))
        }
        #expect(AppError.metadataSetupRequired(feature: "Details").errorDescription?
            .contains(MetadataSetupCopy.requiredKey) == true)
    }

    @Test func aSetupErrorHasNoGenericTryAgainTail() {
        let setup = AppError.metadataSetupRequired(feature: "Details")
        #expect(setup.requiresMetadataSetupAction)
        #expect(setup.recoverySuggestion == nil)
        // Other unknown errors keep their guidance.
        #expect(AppError.unknown("Catalog unavailable").recoverySuggestion?.isEmpty == false)
    }

    @Test func theMetadataSheetNeverSaysBrowsingWorksWhileHomeAsksForSetup() {
        let tmdbOnly = MetadataProviderConfiguration(tmdbApiKey: "fixture-not-a-key")
        #expect(MetadataProviderFactory.mode(for: tmdbOnly) == .tmdbOnly)
        let message = MetadataSettingsPolicy.providerPrecedenceMessage(for: tmdbOnly)
        if tmdbOnly.isConfigured {
            #expect(!message.contains("need"))
        } else {
            // Home, Search and Details refuse this configuration, so the sheet
            // must say what is missing instead of claiming browsing works.
            #expect(!message.contains("work"))
            #expect(message.contains("OMDb"))
        }
    }

    // MARK: Title page without a catalog (A2)

    @Test func aTitleWithoutACatalogShowsOneSetupCardAndNoAlert() async throws {
        let state = try await appState()
        let viewModel = DetailViewModel(appState: state, indexerManager: StubIndexerManager(),
                                        debridManager: StubDebridManager(), downloadManager: StubDownloadManager())
        let preview = MediaPreview(id: "movie-tmdb-4243", type: .movie, title: "Setup Fixture", tmdbId: 4243)
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            DetailView(preview: preview, initialAction: .none, initialViewModel: viewModel)
        }.environment(state), width: 980, height: 1_200)
        defer { host.close(); viewModel.cancelInFlightWork() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) {
            host.accessibleText().contains(MetadataSetupCopy.title)
        }, "\(host.accessibleText())")
        #expect(DetailCatalogSetupPolicy.showsSetupCard(viewModel))
        let text = host.accessibleText()
        #expect(text.contains(MetadataSetupCopy.openSettingsTitle), "\(text)")
        #expect(text.contains(MetadataSetupCopy.message(for: .details)), "\(text)")
        #expect(!text.contains { $0.contains("Detail Error") }, "\(text)")
        #expect(!text.contains { $0.contains("Checking saved position") }, "\(text)")
    }

    // MARK: AI only when set up (B1, A5)

    @Test func theOllamaPlaceholderIsNotAProviderButASavedEndpointIs() async throws {
        #expect(!AIAvailabilityPolicy.isViewerConfiguredOllamaEndpoint(nil))
        #expect(!AIAvailabilityPolicy.isViewerConfiguredOllamaEndpoint("   "))
        #expect(AIAvailabilityPolicy.isViewerConfiguredOllamaEndpoint("https://ollama.example.net"))

        let fresh = try await appState()
        #expect(fresh.hasConfiguredAIProvider == false)
        #expect(await fresh.aiAssistantManager.hasConfiguredProvider == false)
        let ollama = try await appState(ollamaEndpoint: "https://ollama.example.net")
        #expect(ollama.hasConfiguredAIProvider)
        // A saved plain-HTTP network address is refused by the Ollama policy,
        // so it registers no provider and offers no AI actions.
        let refused = try await appState(ollamaEndpoint: "http://192.168.1.20:11434")
        #expect(refused.hasConfiguredAIProvider == false)
        let cloud = try await appState(openAIKey: "fixture-not-a-key")
        #expect(cloud.hasConfiguredAIProvider)
    }

    @Test func settingsDoesNotCountAnUnsetOptionalAIProviderAsAServiceToReview() async throws {
        let state = try await appState(omdbKey: "fixture-not-a-key")
        let snapshot = try await SettingsStatusReader.read(in: state, experience: .advanced, includingDetails: true)
        #expect(snapshot.hasOllamaEndpoint == false)
        let review = SettingsServiceReview(snapshot: snapshot, experience: .advanced)
        #expect(!review.warnings.contains(.ai), "\(review.warnings)")
        #expect(!review.warnings.contains(.metadata), "\(review.warnings)")
    }

    @Test(arguments: [false, true])
    func wouldILikeThisIsOfferedOnlyWithAnAIProvider(withAI: Bool) async throws {
        let state = try await appState(omdbKey: "fixture-not-a-key", openAIKey: withAI ? "fixture-not-a-key" : nil)
        let metadata = StubMetadataProvider()
        await metadata.setDetailResult(MediaItem(id: "tt-ai-gate", type: .movie, title: "AI Gate Fixture", tmdbId: 4244))
        let viewModel = DetailViewModel(appState: state, metadataProviderFactory: { _ in metadata },
                                        indexerManager: StubIndexerManager(), debridManager: StubDebridManager(),
                                        downloadManager: StubDownloadManager())
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            DetailView(preview: MediaPreview(id: "tt-ai-gate", type: .movie, title: "AI Gate Fixture", tmdbId: 4244),
                       initialAction: .none, initialViewModel: viewModel)
        }.environment(state), width: 980, height: 1_600)
        defer { host.close(); viewModel.cancelInFlightWork() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) {
            host.accessibleText().contains("Share title")
        }, "\(host.accessibleText())")
        let text = host.accessibleText()
        #expect(text.contains { $0.contains("Would I Like This?") } == withAI, "\(text)")
        #expect(text.contains("Analyze with AI") == withAI, "\(text)")
    }

    // MARK: TMDB attribution (A11)

    @Test func catalogDataNoticeAndLogoShipAndShowInLicences() async throws {
        #expect(UIImage(named: "TMDBAttributionLogo") != nil)
        let url = try #require(Bundle.main.url(forResource: "ThirdPartyNotices", withExtension: "txt"))
        let notices = try String(contentsOf: url, encoding: .utf8)
        #expect(notices.contains("This application uses TMDB and the TMDB APIs but is not endorsed, certified, or"))
        #expect(OpenSourceLicences.tmdbNotice
            == "This application uses TMDB and the TMDB APIs but is not endorsed, certified, or otherwise approved by TMDB.")
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack { OpenSourceLicensesView() }, height: 3_000)
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil {
            host.accessibleText().contains { $0.contains(OpenSourceLicences.tmdbNotice) }
        }, "\(host.accessibleText())")
        #expect(host.accessibleText().contains { $0.contains("Catalog data") || $0.contains("CATALOG DATA") })
    }

    // MARK: Featured banner top edge (C1)

    @Test func aLeadingBannerStartsAtTheTopOfHomesColumn() {
        // No row above it and no negative offset: see HomeTopEdgeMountedTests.
        #expect(DiscoverLayoutPolicy.topAnchorIsOverlay(bannerLeads: true))
    }
}
