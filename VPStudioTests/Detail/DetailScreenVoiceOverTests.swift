import SwiftUI
import Testing
@testable import VPStudio

/// The title page's icon actions say what they do to VoiceOver.
@MainActor
@Suite("Detail screen VoiceOver labels", .serialized)
struct DetailScreenVoiceOverTests {
    private func hostedMovie(withAI: Bool = false, yawf: Bool = false, action: DetailInitialAction = .none,
                             history: WatchHistory? = nil) async throws -> (SwiftUIViewDiagnosticHost.LiveHost, DetailViewModel) {
        let database = try DatabaseManager(inMemoryNamed: "detail-voiceover-\(UUID().uuidString)")
        try await database.migrate()
        let state = AppState(database: database, secretStore: TestSecretStore(), testHooks: .init())
        try await state.settingsManager.setString(key: SettingsKeys.omdbApiKey, value: "qa-fixture-not-a-key")
        if withAI {
            try await state.settingsManager.setString(key: SettingsKeys.openAIApiKey, value: "qa-fixture-not-a-key")
            try await state.settingsManager.setString(key: SettingsKeys.defaultAIProvider, value: AIProviderKind.openAI.rawValue)
        }
        try await state.settingsManager.setBool(key: SettingsKeys.yawfStreamEnabled, value: yawf)
        if let history { try await database.saveWatchHistory(history) }
        // What launch does; nothing here contacts a provider.
        await state.configureAIProviders()
        let metadata = StubMetadataProvider()
        await metadata.setDetailResult(MediaItem(id: "tt-voiceover", type: .movie, title: "VoiceOver Fixture", tmdbId: 4242))
        let viewModel = DetailViewModel(appState: state, metadataProviderFactory: { _ in metadata },
                                        indexerManager: StubIndexerManager(), debridManager: StubDebridManager(),
                                        downloadManager: StubDownloadManager())
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            DetailView(preview: MediaPreview(id: "tt-voiceover", type: .movie, title: "VoiceOver Fixture", tmdbId: 4242),
                       initialAction: action, initialViewModel: viewModel)
        }.environment(state), width: 980, height: 1_600)
        for _ in 0..<40 where viewModel.mediaItem == nil { try? await Task.sleep(for: .milliseconds(100)) }
        try? await Task.sleep(for: .milliseconds(400))
        return (host, viewModel)
    }

    /// The AI action is named when a provider is configured and absent when not.
    @Test(arguments: [false, true])
    func everyIconActionIsNamed(withAI: Bool) async throws {
        let (host, _) = try await hostedMovie(withAI: withAI)
        defer { host.close() }
        let text = host.accessibleText()
        for label in ["Play", "Add to Watchlist", "Sources", "Rate title", "Add to Favorites", "Mark Watched",
                      "Share title"] {
            #expect(text.contains(label), "\(label) missing from \(text)")
        }
        #expect(text.contains("Analyze with AI") == withAI, "\(text)")
    }

    /// U63: with YAWF on, the page says which history it read, on a page opened to choose a version too.
    @Test(arguments: [(true, DetailInitialAction.none), (false, .none), (true, .chooseSources)])
    func theWordsBesidePlayNameTheHistoryWhenYAWFIsOn(yawf: Bool, action: DetailInitialAction) async throws {
        let (host, _) = try await hostedMovie(yawf: yawf, action: action)
        defer { host.close() }
        let wanted = yawf ? "Not in this device’s history" : "Not watched", other = yawf ? "Not watched" : "Not in this device’s history"
        let shown = await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains { $0.contains(wanted) } }
        let text = host.accessibleText()
        #expect(shown, "\(text)")
        #expect(!text.contains { $0.contains(other) }, "\(text)")
    }

    /// A film closed after ten seconds is "not watched" here, but Library's history lists it.
    @Test func aStartOfAFewSecondsIsNotCalledMissingFromTheHistory() async throws {
        let (host, viewModel) = try await hostedMovie(yawf: true, history: WatchHistory(id: "short-start", mediaId: "tt-voiceover",
            episodeId: nil, title: "VoiceOver Fixture", progress: 10, duration: 6_000, watchedAt: Date(), isCompleted: false))
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { viewModel.watchHistory != nil }, "the page did not read the short start")
        let shown = await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains { $0.contains("Not watched") } }
        let text = host.accessibleText()
        #expect(shown, "\(text)")
        #expect(!text.contains { $0.contains("Not in this device’s history") }, "\(text)")
    }

    /// The badge of the chosen episode is a second place with the same words.
    @Test func theBadgeOfAChosenEpisodeNamesTheHistoryToo() async throws {
        let database = try DatabaseManager(inMemoryNamed: "detail-badge-\(UUID().uuidString)")
        try await database.migrate()
        let state = IsolatedAppState.make(database: database)
        try await state.settingsManager.setString(key: SettingsKeys.omdbApiKey, value: "qa-fixture-not-a-key")
        try await state.settingsManager.setBool(key: SettingsKeys.yawfStreamEnabled, value: true)
        let metadata = StubMetadataProvider()
        await metadata.setDetailResult(MediaItem(id: "tt-badge", type: .series, title: "Badge Fixture", tmdbId: 4243))
        await metadata.setSeasonsResult([Season(id: 1, seasonNumber: 1, name: "Season 1", overview: nil, posterPath: nil,
                                                episodeCount: 1, airDate: nil)])
        await metadata.setEpisodesResult([Episode(id: "tt-badge-s1e1", mediaId: "tt-badge", seasonNumber: 1, episodeNumber: 1,
                                                  title: "Harbor", overview: nil, airDate: nil, stillPath: nil, runtime: 28)])
        let viewModel = DetailViewModel(appState: state, metadataProviderFactory: { _ in metadata },
                                        indexerManager: StubIndexerManager(), debridManager: StubDebridManager(),
                                        downloadManager: StubDownloadManager())
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            DetailView(preview: MediaPreview(id: "tt-badge", type: .series, title: "Badge Fixture", tmdbId: 4243),
                       initialAction: .none, initialViewModel: viewModel)
        }.environment(state), width: 1_200, height: 1_600)
        defer { host.close(); viewModel.cancelInFlightWork() }
        // A series that was never started chooses no episode: the page asks for one ("Select Episode"). So one is chosen here, by
        // the call an episode's card makes. It answers false until the season is loaded.
        let episode = Episode(id: "tt-badge-s1e1", mediaId: "tt-badge", seasonNumber: 1, episodeNumber: 1,
                              title: "Harbor", overview: nil, airDate: nil, stillPath: nil, runtime: 28)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(6)) {
            !viewModel.isLoading(.detail) && viewModel.selectEpisodeFromVisibleGuide(episode)
        }, "the episode cannot be chosen: \(host.accessibleText())")
        // The cards below say "Not watched" to VoiceOver themselves, so only the new words can be asked for here.
        let shown = await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains { $0.contains("Not in this device’s history") } }
        #expect(shown, "\(host.accessibleText())")
    }

    @Test func theWatchlistLabelSaysWhatTheNextTapWillDo() async throws {
        let (host, viewModel) = try await hostedMovie()
        defer { host.close() }
        #expect(host.activate("Add to Watchlist"))
        for _ in 0..<30 where !viewModel.isInWatchlist { try? await Task.sleep(for: .milliseconds(100)) }
        try? await Task.sleep(for: .milliseconds(300))
        let text = host.accessibleText()
        #expect(viewModel.isInWatchlist)
        #expect(text.contains("Remove from Watchlist"), "\(text)")
        #expect(!text.contains("Add to Watchlist"), "\(text)")
    }
}
