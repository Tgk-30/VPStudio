import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@MainActor
@Suite("Home episode guide entry")
struct DiscoverEpisodeGuideRouteTests {
    @Test func onlySeriesOfferTheGuideAndItCannotClaimAnAutomaticPlayRequest() throws {
        let title = MediaPreview(id: "series-omdb-tt14986406", type: .series, title: "BLEACH: Thousand-Year Blood War",
            episodeId: "catalog-opaque", seasonNumber: 2, episodeNumber: 4, episodeTitle: "The Selected Episode",
            episodeStillPath: "/selected.jpg")
        let guide = try #require(DiscoverNavigationPolicy.episodeGuideRoute(for: title))
        #expect(guide.initialAction == .browseEpisodes && guide.preview == title)
        #expect(guide.playbackRequest == nil)
        #expect(guide.id != DiscoverNavigationPolicy.continueWatchingRoute(for: title).id)
        #expect(DetailInitialActionPolicy.resumePlaybackOutcome(action: guide.initialAction, hasMediaItem: true,
            previewType: .series, hasSelectedEpisode: true, hasActivePlayerSession: false) == .ignore)
        #expect(!DetailInitialActionPolicy.mayDefaultToFirstEpisode(guide.initialAction, preview: title))
        let movie = MediaPreview(id: "movie-omdb-tt2704998", type: .movie, title: "Movie")
        #expect(DiscoverNavigationPolicy.episodeGuideRoute(for: movie) == nil)
    }

    @Test(arguments: [UserLibraryEntry.ListType.watchlist, .favorites])
    func savedPosterOpensTheCheckpointButRetainsSubsequentBrowsing(_ list: UserLibraryEntry.ListType) async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let secrets = TestSecretStore()
        let app = AppState(database: db, secretStore: secrets, settingsManager: SettingsManager(database: db, secretStore: secrets))
        let show = MediaItem(id: "series-tmdb-420", type: .series, title: "Orbit")
        let title = MediaPreview(id: show.id, type: .series, title: show.title)
        let saved = Episode(id: "opening", mediaId: show.id, seasonNumber: 2, episodeNumber: 6)
        let other = Episode(id: "another", mediaId: show.id, seasonNumber: 3, episodeNumber: 1)
        let catalog = GuideEntryCatalog(item: show, episodes: [saved, other])
        try await db.saveMediaItem(show)
        try await db.saveWatchHistory(.init(id: "earlier", mediaId: show.id, episodeId: saved.id, title: show.title,
            progress: 327, duration: 1200, watchedAt: Date(timeIntervalSince1970: 1_750_000_000),
            isCompleted: false), catalogEpisode: saved)
        let posters = try await db.fetchLibraryPosterActivity(savedIDs: [show.id], metadata: [show.id: show])
        let episode = try #require(posters[show.id]?.episode)
        let configuration = MetadataProviderConfiguration(omdbApiKey: "fixture")
        app.selectedTab = .library
        app.libraryActiveList = list
        app.openLibraryEpisodeGuide(episode, for: title)
        func open() async throws -> DetailViewModel {
            let vm = DetailViewModel(appState: app, metadataProviderFactory: { _ in catalog },
                indexerManager: StubIndexerManager(), debridManager: StubDebridManager(), downloadManager: StubDownloadManager())
            let route = try #require(app.libraryDetailSelection)
            let origin = DetailBrowserOrigin(context: app.relatedTitleNavigation.context(for: .library), entryID: nil)
            #expect(app.libraryDetailInitialAction == .browseEpisodes)
            await vm.loadBrowserDetail(preview: route, action: app.libraryDetailInitialAction,
                origin: origin, returningFromPlayback: false, configuration: configuration)
            #expect(!vm.torrentSearch.didSearch && app.activePlayerSession == nil)
            return vm
        }

        let original = try await open()
        #expect(original.selectedEpisode?.id == saved.id && original.primaryPlaybackResumeTime == 327)
        await original.loadSeason(3, configuration: configuration)
        try #require(original.selectEpisodeFromVisibleGuide(other))
        original.cancelInFlightWork()
        app.selectedTab = .downloads
        app.selectedTab = .library
        let returned = try await open()
        #expect(returned.selectedSeason == 3 && returned.episodeRailRestorationID == other.id)
        #expect(app.libraryActiveList == list)

        let stale = app.retainedBrowserDestination(.library, \.libraryDetailSelection)
        app.openLibraryEpisodeGuide(episode, for: title)
        stale.wrappedValue = nil
        let reopened = try await open()
        #expect(reopened.selectedEpisode?.id == saved.id && reopened.primaryPlaybackResumeTime == 327)
        app.popRetainedBrowserDetail(in: app.relatedTitleNavigation.context(for: .library))
        #expect(app.libraryDetailSelection == nil && app.libraryDetailInitialAction == .none)
        app.libraryDetailSelection = title
        #expect(app.libraryDetailInitialAction == .none && app.libraryDetailSelection?.episodeId == nil)
        #expect(try await db.fetchWatchHistory().map(\.episodeId) == [saved.id])
    }

    #if os(visionOS)
    private struct RetainedGuide: View {
        let app: AppState
        let route: MediaPreview
        let origin: DetailBrowserOrigin
        let model: DetailViewModel

        var body: some View {
            let covered = app.activePlayerSession != nil
            VStack {
                Text(covered ? "Player above guide" : "Guide uncovered")
                NavigationStack {
                    DetailView(preview: route, initialAction: app.libraryDetailInitialAction,
                               showsRelatedTitles: false, browserOrigin: origin,
                               initialViewModel: model, disablesAutomaticLoading: true)
                }
                .environment(\.browserCoveredByHostedPlayback, covered)
            }
            .environment(app)
        }
    }

    @Test(arguments: [UserLibraryEntry.ListType.watchlist, .favorites])
    func theRetainedGuideUpdatesTheSameEpisodeOnPlayerClose(_ list: UserLibraryEntry.ListType) async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let app = AppState(database: db, secretStore: TestSecretStore(), testHooks: .init())
        let show = MediaItem(id: "series-tmdb-420", type: .series, title: "Orbit")
        let title = MediaPreview(id: show.id, type: .series, title: show.title)
        let episode = Episode(id: "opening", mediaId: show.id, seasonNumber: 2, episodeNumber: 6)
        let catalog = GuideEntryCatalog(item: show, episodes: [episode])
        try await db.saveMediaItem(show)
        func checkpoint(_ progress: Double) async throws {
            try await db.saveWatchHistory(.init(id: "same", mediaId: show.id, episodeId: episode.id, title: show.title,
                progress: progress, duration: 1200, watchedAt: Date(timeIntervalSince1970: 1_750_000_000 + progress),
                isCompleted: false), catalogEpisode: episode)
        }
        try await checkpoint(327)
        let posters = try await db.fetchLibraryPosterActivity(savedIDs: [show.id], metadata: [show.id: show])
        let saved = try #require(posters[show.id]?.episode)
        app.selectedTab = .library
        app.libraryActiveList = list
        app.openLibraryEpisodeGuide(saved, for: title)
        let route = try #require(app.libraryDetailSelection)
        let origin = DetailBrowserOrigin(context: app.relatedTitleNavigation.context(for: .library), entryID: nil)
        let model = DetailViewModel(appState: app, metadataProviderFactory: { _ in catalog },
            indexerManager: StubIndexerManager(), debridManager: StubDebridManager(), downloadManager: StubDownloadManager())
        await model.loadBrowserDetail(preview: route, action: app.libraryDetailInitialAction,
            origin: origin, returningFromPlayback: false, configuration: .init(omdbApiKey: "fixture"))
        let domain = "cover-guide-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let guide = RetainedGuide(app: app, route: route, origin: origin, model: model)
            .defaultAppStorage(defaults).environment(\.artworkDemandSuspended, true)
        let host = SwiftUIViewDiagnosticHost.LiveHost(guide, width: 1100, height: 1600)
        defer { host.close() }
        // The guide's row says how much of the episode is left ("15m left"), not the saved time.
        func left(_ time: TimeInterval) -> String {
            ContinueWatchingCardPolicy.remainingLabel(seconds: 1200 - time) ?? "no label"
        }
        func showing(_ time: TimeInterval) -> Bool {
            model.primaryPlaybackResumeTime == time && model.playbackHistory(for: episode)?.progress == time &&
                host.accessibleText().contains { $0.contains(left(time)) }
        }
        #expect(left(327) == "15m left" && left(462) == "13m left", "the two saved times must read differently")
        let opened = await SwiftUIViewDiagnosticHost.waitUntil { showing(327) }
        try #require(opened, """
            resume \(String(describing: model.primaryPlaybackResumeTime)), \
            saved \(String(describing: model.playbackHistory(for: episode)?.progress)), \
            selected \(String(describing: model.selectedEpisode?.id)), shown \(host.accessibleText())
            """)
        let stream = StreamInfo.nativeLocal(URL(fileURLWithPath: "/not-played.mp4"))
        app.activePlayerSession = PlayerSessionRequest(stream: stream, availableStreams: [stream],
            mediaTitle: show.title, mediaId: show.id, episodeId: episode.id)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil {
            host.accessibleText().contains("Player above guide")
        })
        try await checkpoint(462)
        // No explicit model reload: the same retained guide must notice this
        // session going away even without a separate history notification.
        app.activePlayerSession = nil
        try #require(await SwiftUIViewDiagnosticHost.waitUntil {
            host.accessibleText().contains("Guide uncovered") && showing(462)
        })
        #expect(!host.accessibleText().contains { $0.contains(left(327)) })
        #expect(model.selectedEpisode?.id == episode.id && model.selectedSeason == 2)
        #expect(app.libraryActiveList == list && app.libraryDetailSelection == route)
        #expect(app.activePlayerSession == nil && !model.torrentSearch.didSearch)
    }
    #endif

    @Test func aSavedSeriesGuideIsUsableBeforeTheGridReadsHistory() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let secrets = TestSecretStore()
        let app = AppState(database: db, secretStore: secrets, settingsManager: SettingsManager(database: db, secretStore: secrets))
        let show = MediaItem(id: "series-tmdb-420", type: .series, title: "Orbit")
        let saved = Episode(id: "420-s2e6", mediaId: show.id, seasonNumber: 2, episodeNumber: 6)
        let catalog = GuideEntryCatalog(item: show, episodes: [
            Episode(id: "420-s1e1", mediaId: show.id, seasonNumber: 1, episodeNumber: 1), saved
        ])
        try await db.saveMediaItem(show)
        try await db.saveSeriesViewingPosition(.init(seasonNumber: 2, episodeNumber: 6, episodeID: saved.id,
                                                     updatedAt: Date()), mediaId: show.id)
        let title = MediaPreview(id: show.id, type: .series, title: show.title)
        app.selectedTab = .library
        app.openLibraryEpisodeGuide(nil, for: MediaPreview(id: "movie-tmdb-420", type: .movie, title: show.title))
        #expect(app.libraryDetailSelection == nil)
        app.openLibraryEpisodeGuide(nil, for: title)
        let route = try #require(app.libraryDetailSelection)
        #expect(route == title && app.libraryDetailInitialAction == .browseEpisodes)
        let vm = DetailViewModel(appState: app, metadataProviderFactory: { _ in catalog },
            indexerManager: StubIndexerManager(), debridManager: StubDebridManager(), downloadManager: StubDownloadManager())
        let origin = DetailBrowserOrigin(context: app.relatedTitleNavigation.context(for: .library), entryID: nil)
        await vm.loadBrowserDetail(preview: route, action: app.libraryDetailInitialAction, origin: origin,
            returningFromPlayback: false, configuration: MetadataProviderConfiguration(omdbApiKey: "fixture"))
        #expect(vm.selectedSeason == 2 && vm.selectedEpisode?.id == saved.id)
        #expect(vm.primaryPlaybackResumeTime == nil && !vm.torrentSearch.didSearch && app.activePlayerSession == nil)
        #expect(try await db.fetchWatchHistory().isEmpty)
        app.libraryDetailSelection = title
        #expect(app.libraryDetailInitialAction == .none)
        #expect(app.relatedTitleNavigation.context(for: .library) != origin.context)
    }

    @Test(arguments: ["same", "another", "season", "untouched", "seasonQuery", "guest", "newerHistory"])
    func retainedSearchGuideHonorsBrowsingUntilExplicitlyReopened(_ choice: String) async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let secrets = TestSecretStore()
        let app = AppState(database: db, secretStore: secrets, settingsManager: SettingsManager(database: db, secretStore: secrets))
        let show = MediaItem(id: "series-omdb-tt14986406", type: .series, title: "BLEACH: Thousand-Year Blood War")
        let card = Episode(id: "opening", mediaId: show.id, seasonNumber: 2, episodeNumber: 4)
        let chosen = Episode(id: "chosen", mediaId: show.id, seasonNumber: choice == "same" ? 2 : 3, episodeNumber: 1)
        let next = Episode(id: "next", mediaId: show.id, seasonNumber: 3, episodeNumber: 2)
        let catalog = GuideEntryCatalog(item: show, episodes: [card, chosen, next])
        var preview = MediaPreview(id: show.id, type: .series, title: show.title, episodeId: card.id,
            seasonNumber: card.seasonNumber, episodeNumber: card.episodeNumber)
        if choice == "seasonQuery" {
            preview.episodeId = nil
            preview.episodeNumber = nil
            preview.requestsExactGuideSeason = true
        }
        if choice == "guest" || choice == "untouched" {
            try await db.saveSeriesViewingPosition(.init(seasonNumber: 3, episodeNumber: 2,
                episodeID: next.id, updatedAt: .distantPast), mediaId: show.id)
        }
        if choice == "guest" { _ = try await db.setGuestModeAndUpdateSearchHistoryAuthority("true") }
        app.selectedTab = .search
        app.openSearchDetail(preview, initialAction: .browseEpisodes)
        let configuration = MetadataProviderConfiguration(omdbApiKey: "fixture")
        func open() async throws -> DetailViewModel {
            let vm = DetailViewModel(appState: app, metadataProviderFactory: { _ in catalog },
                indexerManager: StubIndexerManager(), debridManager: StubDebridManager(), downloadManager: StubDownloadManager())
            let route = try #require(app.searchDetailSelection)
            let origin = DetailBrowserOrigin(context: app.relatedTitleNavigation.context(for: .search), entryID: nil)
            await vm.loadBrowserDetail(preview: route, action: app.searchDetailInitialAction,
                origin: origin, returningFromPlayback: false, configuration: configuration)
            #expect(!vm.torrentSearch.didSearch && app.activePlayerSession == nil)
            return vm
        }

        let original = try await open()
        #expect(original.selectedSeason == 2 && original.selectedEpisode?.id == preview.episodeId)
        if choice != "untouched" {
            if chosen.seasonNumber != 2 { await original.loadSeason(3, configuration: configuration) }
            if choice != "season" { try #require(original.selectEpisodeFromVisibleGuide(chosen)) }
        }
        original.cancelInFlightWork()
        app.selectedTab = .downloads
        if choice == "newerHistory" {
            try await db.saveWatchHistory(.init(id: "newer", mediaId: show.id, episodeId: next.id, title: show.title,
                progress: 115, duration: 1440, watchedAt: Date().addingTimeInterval(10), isCompleted: false), catalogEpisode: next)
        }
        // No polling for the final write. An immediate tab return must see it.
        app.selectedTab = .search
        let returned = try await open()
        let expected: Episode? = switch choice {
        case "guest", "untouched": card
        case "season": nil
        case "newerHistory": next
        default: chosen
        }
        #expect(returned.selectedSeason == (expected?.seasonNumber ?? 3))
        #expect(returned.selectedEpisode?.id == expected?.id)
        #expect(returned.episodeRailRestorationID == expected?.id)
        if choice == "newerHistory" { #expect(returned.primaryPlaybackResumeTime == 115) }
        if choice == "guest" { #expect(try await db.fetchSeriesViewingPosition(mediaId: show.id)?.episodeID == next.id) }

        app.openSearchDetail(preview, initialAction: .browseEpisodes)
        let reopened = try await open()
        #expect(reopened.selectedSeason == 2 && reopened.selectedEpisode?.id == preview.episodeId)
        #expect(try await db.fetchWatchHistory().count == (choice == "newerHistory" ? 1 : 0))
    }

    @Test func aGuideVisitBelongsOnlyToTheCurrentRootAndCannotChangeOtherLaunchActions() {
        var navigation = RelatedTitleNavigation()
        navigation.reset(.discover)
        let root = navigation.context(for: .discover)
        let browse = RelatedTitleNavigation.GuideBrowse(mediaID: "series", updatedAt: Date(), save: Task {})
        let preview = MediaPreview(id: "series", type: .series, title: "Series", seasonNumber: 2, episodeNumber: 4)
        navigation.rememberGuideBrowse(browse, in: root)
        #expect(navigation.guideBrowse(in: navigation.context(for: .search)) == nil)
        let pushed = navigation.push(preview, in: root, after: nil)
        #expect(pushed)
        navigation.rememberGuideBrowse(.init(mediaID: "other", updatedAt: Date(), save: Task {}), in: root)
        #expect(navigation.guideBrowse(in: root)?.mediaID == "series")
        navigation.reset(.discover)
        navigation.rememberGuideBrowse(browse, in: root)
        #expect(navigation.guideBrowse(in: root) == nil)
        #expect(navigation.guideBrowse(in: navigation.context(for: .discover)) == nil)
        for action in [DetailInitialAction.none, .chooseSources, .resumePlayback, .playBestCached] {
            #expect(DetailInitialActionPolicy.episodeGuideOpeningPreview(preview, action: action,
                returningFromPlayback: false, restoringBrowse: true) == preview)
        }
    }

    @Test func guideEntrySelectsTheCardEpisodeButItsPlaybackReturnRestoresTheNewCheckpoint() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let show = MediaItem(id: "series-omdb-tt14986406", type: .series, title: "BLEACH: Thousand-Year Blood War")
        let card = Episode(id: "catalog-opaque-card", mediaId: show.id, seasonNumber: 2, episodeNumber: 4, title: "The Selected Episode")
        let next = Episode(id: "catalog-opaque-next", mediaId: show.id, seasonNumber: 3, episodeNumber: 4, title: "The New Checkpoint")
        let openingDate = Date(timeIntervalSince1970: 100)
        let nextDate = Date(timeIntervalSince1970: 200)
        try await database.saveMediaItem(show)
        try await database.saveEpisodes([card, next])
        let origin = WatchHistory(id: "before", mediaId: show.id, episodeId: card.id, title: show.title,
            progress: 118, duration: 1_458, watchedAt: openingDate, isCompleted: false)
        let writtenOnClose = WatchHistory(id: "after", mediaId: show.id, episodeId: next.id, title: show.title,
            progress: 156.75, duration: 1_440, watchedAt: nextDate, isCompleted: false)
        try await database.saveWatchHistory(origin, catalogEpisode: card)
        try await database.saveWatchHistory(writtenOnClose, catalogEpisode: next)
        let before = try await database.fetchWatchHistory()
        let position = try await database.fetchSeriesViewingPosition(mediaId: show.id)
        let secrets = TestSecretStore()
        let app = AppState(database: database, secretStore: secrets,
                           settingsManager: SettingsManager(database: database, secretStore: secrets))
        let service = GuideEntryCatalog(item: show, episodes: [card, next])
        func viewModel() -> DetailViewModel {
            DetailViewModel(appState: app, metadataProviderFactory: { _ in service },
                indexerManager: StubIndexerManager(), debridManager: StubDebridManager(), downloadManager: StubDownloadManager())
        }
        let preview = MediaPreview(id: show.id, type: .series, title: show.title, episodeId: card.id,
            seasonNumber: card.seasonNumber, episodeNumber: card.episodeNumber, episodeTitle: card.title,
            episodeStillPath: "/card.jpg")
        let route = try #require(DiscoverNavigationPolicy.episodeGuideRoute(for: preview))
        let exact = DetailInitialActionPolicy.episodeGuideOpeningPreview(route.preview, action: route.initialAction,
                                                                         returningFromPlayback: false)
        let initial = viewModel()
        initial.setPreviewContext(exact)
        await initial.loadDetail(preview: exact, apiKey: "fixture")
        #expect(initial.selectedSeason == 2 && initial.selectedEpisode?.id == card.id)
        #expect(initial.primaryPlaybackResumeTime == 118)
        #expect(!initial.torrentSearch.didSearch)

        let returned = DetailInitialActionPolicy.episodeGuideOpeningPreview(route.preview, action: route.initialAction,
                                                                            returningFromPlayback: true)
        #expect(returned.id == route.preview.id && returned.title == route.preview.title)
        #expect(returned.episodeId == nil && returned.seasonNumber == nil && returned.episodeNumber == nil)
        #expect(returned.episodeTitle == nil && returned.episodeStillPath == nil)
        let restored = viewModel()
        restored.setPreviewContext(returned)
        await restored.loadDetail(preview: returned, apiKey: "fixture")
        #expect(restored.selectedSeason == 3 && restored.selectedEpisode?.id == next.id)
        #expect(restored.primaryPlaybackResumeTime == 156.75)
        #expect(restored.episodeRailRestorationID == next.id)
        #expect(!restored.torrentSearch.didSearch && app.activePlayerSession == nil)
        #expect(try await database.fetchSeriesViewingPosition(mediaId: show.id) == position)
        #expect(try await database.fetchWatchHistory() == before)
    }

    #if os(visionOS)
    @Test func selectedGuideEpisodeUsesOneRowOnlyWhenTheWholeTitleAndControlsFit() throws {
        func height(_ title: String, context: Bool = true, size: DynamicTypeSize = .large) throws -> CGFloat {
            let row = Episode(id: "guide", mediaId: "series", seasonNumber: 3, episodeNumber: 2, title: title)
            let view = DetailEpisodeGuideActions(episode: row, resumeTime: nil, isWatched: false,
                isDownloaded: false, isOpening: false, showsEpisodeContext: context,
                onPlay: { Issue.record("Unexpected Play") }, onSources: { Issue.record("Unexpected Sources") })
                .frame(width: 642, alignment: .leading)
                .environment(\.dynamicTypeSize, size)
            let image = try #require(ImageRenderer(content: view).uiImage)
            #expect(image.size.width == 642)
            return image.size.height
        }
        let controls = try height("Morning", context: false)
        #expect(try height("Morning") == controls)
        #expect(try height("An Unexpected Visit to the Observatory on the Longest Night of the Year") > controls)
        let largeControls = try height("Morning", context: false, size: .accessibility5)
        #expect(try height("Morning", size: .accessibility5) > largeControls)
    }

    @Test(arguments: [false, true])
    func episodeFirstHeadingAndImmediateActionsRenderAtBothSizes(largest: Bool) throws {
        let width: CGFloat = largest ? 410 : 690
        var actions = 0
        let destination = VStack(alignment: .leading, spacing: VPSpace.normal) {
            DetailEpisodeGuideHeading(title: "BLEACH: Thousand-Year Blood War")
            DetailEpisodeGuideActions(episode: .init(id: "guide-preview", mediaId: "show", seasonNumber: 2,
                episodeNumber: 4, title: "The Selected Episode"), resumeTime: 118, isWatched: false,
                isDownloaded: false, isOpening: false, showsEpisodeContext: true,
                onPlay: { actions += 1 }, onSources: { actions += 1 })
        }
        .padding(24).frame(width: width, alignment: .leading)
        .background(VPColor.abyss)
        .environment(\.colorScheme, .dark)
        .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
        let renderer = ImageRenderer(content: destination)
        renderer.scale = 2
        let image = try #require(renderer.uiImage)
        #expect(image.size.width == width && image.size.height > 155 && actions == 0)
        if let out = ProcessInfo.processInfo.environment["VPSTUDIO_HOME_EPISODE_GUIDE_RENDER"] {
            try #require(image.pngData()).write(to: URL(fileURLWithPath: out)
                .appendingPathComponent(largest ? "guide-largest.png" : "guide-standard.png"))
        }
    }
    #endif
}

private struct GuideEntryCatalog: DetailMetadataProviding {
    let item: MediaItem
    let episodes: [Episode]

    func getDetail(id: String, type: MediaType) async throws -> MediaItem { item }

    func getSeasons(id: String, type: MediaType) async throws -> [Season] {
        Set(episodes.map(\.seasonNumber)).sorted().map { season in
            Season(id: season, seasonNumber: season, name: "Season \(season)", episodeCount: 4)
        }
    }

    func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] {
        episodes.filter { $0.seasonNumber == season }
    }

    func getRecommendations(tmdbId: Int, type: MediaType, page: Int) async throws -> MetadataSearchResult {
        MetadataSearchResult(items: [], page: page, totalPages: 1, totalResults: 0)
    }
}
