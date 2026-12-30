import Foundation
import Observation
import Synchronization
import Testing
@testable import VPStudio

@Suite("Discover workspace across browser windows", .serialized)
@MainActor
struct DiscoverWorkspaceRetentionTests {
    @Test func unchangedReturnUsesTheAlreadyReadShelfInsteadOfProjectingItAgain() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        try await saveWatchCheckpoint(in: db, progress: 77)
        let passes = Mutex(0)
        let model = DiscoverViewModel(database: db, continueWatchingRowsLoader: { database in
            passes.withLock { $0 += 1 }
            return try await database.fetchUnfinishedWatchHistoryBatch(after: nil).records.map { record in
                (record, MediaPreview(id: record.mediaId, type: .movie, title: record.title))
            }
        })
        let attempt = try #require(model.beginInitialLoadAttempt())
        model.finishInitialLoadAttempt(attempt, completed: true)
        #if VPSTUDIO_DISCOVER_RETURN_SHELF_BASELINE
        await model.loadContinueWatching()
        #else
        await model.preloadContinueWatchingForBrowserReturn(canPublish: { true })
        #endif
        let published = observeContinueWatching(model)
        await model.refreshAfterBrowserReturn(configuration: nil)
        #expect(passes.withLock { $0 } == 1)
        #expect(!published.invalidated && model.continueWatching.first?.history.progress == 77)
        #if !VPSTUDIO_DISCOVER_RETURN_SHELF_BASELINE
        // The receipt is one-shot and cannot suppress later browser refreshes.
        await model.refreshAfterBrowserReturn(configuration: nil)
        #expect(passes.withLock { $0 } == 2)
        #endif
    }

    #if !VPSTUDIO_DISCOVER_RETURN_SHELF_BASELINE
    @Test(arguments: ["same-writer", "other-writer", "artwork", "removal", "schema"])
    func aChangedStoreAfterPreloadStillRefreshesTheShelf(change: String) async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "discover-return-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appending(path: "fixture.sqlite").path
        let db = try DatabaseManager(path: path)
        try await db.migrate()
        try await saveWatchCheckpoint(in: db, progress: 77)
        let model = DiscoverViewModel(database: db)
        let attempt = try #require(model.beginInitialLoadAttempt())
        model.finishInitialLoadAttempt(attempt, completed: true)
        await model.preloadContinueWatchingForBrowserReturn(canPublish: { true })
        let original = try #require(model.continueWatching.first)
        let version = try await db.discoverShelfReadVersion()
        switch change {
        case "other-writer":
            let editor = try DatabaseManager(path: path)
            try await saveWatchCheckpoint(in: editor, progress: 142)
        case "same-writer":
            try await saveWatchCheckpoint(in: db, progress: 142)
        case "artwork":
            try await db.saveMediaItem(MediaItem(id: original.history.mediaId, type: .movie,
                title: original.history.title, posterPath: "/new-poster.jpg"))
        case "removal":
            _ = try await db.removeFromContinueWatching(original.history)
        default:
            try await db.writeInTransaction { try $0.execute(sql: "ALTER TABLE watch_history RENAME TO held_watch_history") }
        }
        let changed = try await db.discoverShelfReadVersion()
        #expect(changed != version)
        if change == "other-writer" {
            #expect(changed.writerChanges == version.writerChanges && changed.externalChanges != version.externalChanges)
        } else if change == "same-writer" {
            #expect(changed.externalChanges == version.externalChanges && changed.writerChanges != version.writerChanges)
        } else if change == "schema" {
            #expect(changed.schema != version.schema)
        }
        await model.refreshAfterBrowserReturn(configuration: nil)
        switch change {
        case "same-writer", "other-writer": #expect(model.continueWatching.first?.history.progress == 142)
        case "artwork": #expect(model.continueWatching.first?.preview.posterPath == "/new-poster.jpg")
        case "removal": #expect(model.continueWatching.isEmpty)
        default:
            #expect(model.continueWatchingReadIssue == .history)
            #expect(model.continueWatching.first?.history == original.history)
        }
    }

    @Test func aFailedPreloadWithoutAStoreWriteRetriesOnReturn() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        try await saveWatchCheckpoint(in: db, progress: 77)
        let calls = Mutex(0)
        let model = DiscoverViewModel(database: db, continueWatchingRowsLoader: { database in
            let attempt = calls.withLock { $0 += 1; return $0 }
            if attempt == 1 { throw CocoaError(.fileReadUnknown) }
            return try await database.fetchUnfinishedWatchHistoryBatch(after: nil).records.map { record in
                (record, MediaPreview(id: record.mediaId, type: .movie, title: record.title))
            }
        })
        let attempt = try #require(model.beginInitialLoadAttempt())
        model.finishInitialLoadAttempt(attempt, completed: true)
        await model.preloadContinueWatchingForBrowserReturn(canPublish: { true })
        #expect(model.continueWatchingReadIssue == .history)
        await model.refreshAfterBrowserReturn(configuration: nil)
        #expect(calls.withLock { $0 } == 2 && model.continueWatchingReadIssue == nil)
        #expect(model.continueWatching.first?.history.progress == 77)
    }

    @Test func aCheckpointWrittenDuringPreloadIsNotHiddenByAReceiptForOlderRows() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        try await saveWatchCheckpoint(in: db, progress: 77)
        let model = DiscoverViewModel(database: db, continueWatchingRowsLoader: { database in
            let records = try await database.fetchUnfinishedWatchHistoryBatch(after: nil).records
            if var newer = records.first, newer.progress == 77 {
                newer.progress = 142
                newer.watchedAt = Date(timeIntervalSince1970: 142)
                try await database.saveWatchHistory(newer)
            }
            return records.map { ($0, MediaPreview(id: $0.mediaId, type: .movie, title: $0.title)) }
        })
        let attempt = try #require(model.beginInitialLoadAttempt())
        model.finishInitialLoadAttempt(attempt, completed: true)
        await model.preloadContinueWatchingForBrowserReturn(canPublish: { true })
        #expect(model.continueWatching.first?.history.progress == 77)
        await model.refreshAfterBrowserReturn(configuration: nil)
        #expect(model.continueWatching.first?.history.progress == 142)
    }
    #endif

    @Test func returningRefreshesWatchProgressWithoutRepeatCatalogRequests() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let catalog = RetainedDiscoverCatalog(title: "Original catalog")
        let vm = DiscoverViewModel(metadataService: catalog, database: db)
        let preferences = MetadataProviderConfiguration(omdbApiKey: "fixture catalog")
        try #require(preferences.isConfigured)
        let attempt = try #require(vm.beginInitialLoadAttempt())
        await vm.load(configuration: preferences)
        vm.finishInitialLoadAttempt(attempt, completed: true)
        let countBeforeReturn = await catalog.calls
        let originalRows = vm.trendingMovies
        #expect(countBeforeReturn > 0)
        #expect(originalRows.first?.title == "Original catalog")

        try await saveWatchCheckpoint(in: db, progress: 77)
        await vm.refreshAfterBrowserReturn(configuration: preferences)
        #expect(vm.continueWatching.first?.history.progress == 77)
        #expect(vm.trendingMovies == originalRows)
        #expect(await catalog.calls == countBeforeReturn)

        try await saveWatchCheckpoint(in: db, progress: 142)
        await vm.refreshAfterBrowserReturn(configuration: nil)
        #expect(vm.continueWatching.first?.history.progress == 142)
        #expect(vm.trendingMovies == originalRows)
        #expect(await catalog.calls == countBeforeReturn)
    }

    @Test func unchangedReopenDoesNotInvalidatePreloadedContinueWatching() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let app = AppState(database: db)
        let model = app.discoverViewModel
        model.configure(database: db)
        let attempt = try #require(model.beginInitialLoadAttempt())
        model.finishInitialLoadAttempt(attempt, completed: true)
        let player = UUID()
        app.selectedTab = .discover
        app.beginMainWindowSuppressionForPlayer(sessionID: player)
        app.beginClosingPlayerSession(player)
        try await saveWatchCheckpoint(in: db, progress: 77)
        let preload = try #require(app.preloadDiscoverHistoryForPlayerReturn(sessionID: player, after: nil))
        await preload.value
        app.clearMainWindowSuppressionForPlayer()
        let retained = try #require(model.continueWatching.first)
        #expect(retained.history.progress == 77)

        let unchanged = observeContinueWatching(model)
        await model.refreshAfterBrowserReturn(configuration: nil)
        #expect(!unchanged.invalidated)

        let newCheckpoint = observeContinueWatching(model)
        try await saveWatchCheckpoint(in: db, progress: 142)
        await model.refreshAfterBrowserReturn(configuration: nil)
        #expect(newCheckpoint.invalidated)
        #expect(model.continueWatching.first?.preview.continueWatchingRowID == retained.preview.continueWatchingRowID)
        #expect(model.continueWatching.first?.history.progress == 142)

        let newArtwork = observeContinueWatching(model)
        let artwork = "/fixture/new-poster.jpg"
        try await db.saveMediaItem(MediaItem(id: retained.history.mediaId, type: .movie,
            title: retained.history.title, posterPath: artwork))
        await model.refreshAfterBrowserReturn(configuration: nil)
        #expect(newArtwork.invalidated)
        #expect(model.continueWatching.first?.preview.posterPath == artwork)
        #expect(model.continueWatching.first?.history.progress == 142)
    }

    @Test func browserReturnFiltersRecommendationsWithoutLookingThemUpAgain() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let catalog = RetainedDiscoverCatalog(title: "Fixture", detailTitles: [
            "tt9301200": "Local watch",
            "tt9301201": "Unwatched title",
        ])
        let model = DiscoverViewModel(metadataService: catalog, database: db)
        let attempt = try #require(model.beginInitialLoadAttempt())
        model.finishInitialLoadAttempt(attempt, completed: true)
        await model.updateAIRecommendations([
            AIMovieRecommendation(title: "Local watch", year: 2024, type: .movie, reason: "First",
                                  imdbId: "tt9301200"),
            AIMovieRecommendation(title: "Unwatched title", year: 2024, type: .movie, reason: "Second",
                                  imdbId: "tt9301201"),
        ])
        let survivor = try #require(model.aiRecommendations.last)
        let artwork = model.aiPreview(for: survivor)
        #expect(artwork.posterPath == "/fixture-poster.jpg")
        #expect(model.aiHeroPreview?.id == "movie-omdb-tt9301200")
        let beforeReturn = await catalog.totalRequests
        #expect(beforeReturn == 2)
        await catalog.stopServingDetails()

        await model.refreshAfterBrowserReturn(configuration: nil)
        #expect(await catalog.totalRequests == beforeReturn)
        #expect(model.aiPreview(for: survivor) == artwork)

        try await saveWatchCheckpoint(in: db, progress: 77)
        await model.refreshAfterBrowserReturn(configuration: nil)
        #expect(await catalog.totalRequests == beforeReturn)
        #expect(model.aiRecommendations == [survivor])
        #expect(model.aiHeroPreview == artwork)
    }

    @Test func realConfigurationChangeReloadsAndRemovalKeepsLocalWatching() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        try await saveWatchCheckpoint(in: db, progress: 77)
        let first = RetainedDiscoverCatalog(title: "First catalog")
        let replacement = RetainedDiscoverCatalog(title: "Replacement catalog")
        let initial = MetadataProviderConfiguration(omdbApiKey: "fixture first")
        let updated = MetadataProviderConfiguration(omdbApiKey: "fixture second")
        try #require(initial.isConfigured && updated.isConfigured)
        let vm = DiscoverViewModel(database: db, metadataConfigurationServiceFactory: { settings in
            settings == initial ? first : replacement
        })
        let attempt = try #require(vm.beginInitialLoadAttempt())
        await vm.load(configuration: initial)
        vm.finishInitialLoadAttempt(attempt, completed: true)
        #expect(vm.trendingMovies.first?.title == "First catalog")

        await vm.refreshAfterBrowserReturn(configuration: updated)
        #expect(vm.trendingMovies.first?.title == "Replacement catalog")
        #expect(await replacement.calls > 0)
        await vm.refreshAfterBrowserReturn(configuration: MetadataProviderConfiguration())
        #expect(vm.trendingMovies.isEmpty)
        #expect(vm.continueWatching.first?.history.progress == 77)
        #expect(vm.error != nil) // Setup is still needed for remote catalog browsing.
    }

    @Test func coldOfflineDiscoverStillShowsAResumableCheckpoint() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        try await saveWatchCheckpoint(in: db, progress: 77)
        let catalog = RetainedDiscoverCatalog(title: "Must not fetch")
        let vm = DiscoverViewModel(database: db, metadataConfigurationServiceFactory: { _ in catalog })
        await vm.load(configuration: MetadataProviderConfiguration())
        #expect(vm.continueWatching.first?.history.progress == 77)
        #expect(await catalog.calls == 0)
        #expect(!vm.isLoading)
    }

    @Test func nearestShelfRestorationSurvivesOwnerRolloverAndReset() {
        let vm = DiscoverViewModel()
        let viewport = vm.homeViewport
        let popular = DiscoverHomeSection.catalog("popular")
        let old = viewport.attach()
        viewport.remember(.continueWatching, in: [.heading, .featured, .continueWatching, popular], owner: old)
        let fresh = viewport.attach()
        viewport.detach(old)
        viewport.remember(.heading, in: [.heading], owner: old)
        #expect(viewport.target(in: [.heading, popular], owner: old) == nil)
        #expect(viewport.target(in: [.heading, .continueWatching, popular], owner: fresh) == .continueWatching)
        #expect(viewport.target(in: [.heading, .featured, popular], owner: fresh) == popular)

        vm.handleSensitiveDataReset()
        #expect(viewport.target(in: [.heading, popular], owner: viewport.attach()) == nil)
    }

    @Test func restorePathChangesForNewWatchShelfButNotRowsBelowTheBookmark() {
        let viewport = DiscoverHomeViewport()
        let owner = viewport.attach()
        let popular = DiscoverHomeSection.catalog("popular")
        let favorites = DiscoverHomeSection.catalog("favorites")
        let before = [DiscoverHomeSection.heading, .featured, popular]
        viewport.remember(popular, in: before + [favorites], owner: owner)
        #expect(viewport.restorationPath(in: before, owner: owner, keeping: nil) == before)
        #expect(viewport.restorationPath(in: before + [favorites], owner: owner, keeping: popular) == before)

        let updated = [DiscoverHomeSection.heading, .featured, .continueWatching, popular]
        #expect(viewport.restorationPath(in: updated + [favorites], owner: owner, keeping: popular) == updated)
        let removed = [DiscoverHomeSection.heading, .featured, .continueWatching, favorites]
        #expect(viewport.restorationPath(in: removed, owner: owner, keeping: popular) == removed)
        #expect(viewport.restorationPath(in: updated + [favorites], owner: owner, keeping: favorites)
            == updated + [favorites])
        let current = viewport.attach()
        #expect(viewport.restorationPath(in: updated, owner: owner, keeping: popular) == nil)
        #expect(viewport.restorationPath(in: updated, owner: current, keeping: nil) == updated)
    }

    @Test func hiddenDiscoverPreloadsTheCommittedCheckpointDuringPlayerClose() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let app = AppState(database: db)
        let model = app.discoverViewModel
        model.configure(database: db)
        let attempt = try #require(model.beginInitialLoadAttempt())
        model.finishInitialLoadAttempt(attempt, completed: true)
        let player = UUID()
        app.selectedTab = .discover
        app.beginMainWindowSuppressionForPlayer(sessionID: player)
        app.beginClosingPlayerSession(player)

        let (writes, trigger) = AsyncStream<Void>.makeStream()
        let checkpoint = Task {
            for await _ in writes { try? await saveWatchCheckpoint(in: db, progress: 77) }
        }
        defer { trigger.finish() }
        let preload = try #require(app.preloadDiscoverHistoryForPlayerReturn(sessionID: player, after: checkpoint))
        #expect(model.continueWatching.isEmpty)
        trigger.yield()
        trigger.finish()
        await preload.value

        #expect(app.isMainWindowSuppressedForPlayer)
        #expect(model.continueWatching.first?.history.progress == 77)
    }

    @Test func delayedPreloadDoesNotPublishWhenCloseNoLongerOwnsTheBrowser() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let app = AppState(database: db)
        let model = app.discoverViewModel
        model.configure(database: db)
        let attempt = try #require(model.beginInitialLoadAttempt())
        model.finishInitialLoadAttempt(attempt, completed: true)
        let player = UUID()
        app.beginMainWindowSuppressionForPlayer(sessionID: player)
        app.beginClosingPlayerSession(player)
        app.selectedTab = .library
        #expect(app.preloadDiscoverHistoryForPlayerReturn(sessionID: player, after: nil) == nil)
        app.selectedTab = .discover

        let (writes, trigger) = AsyncStream<Void>.makeStream()
        let checkpoint = Task {
            for await _ in writes { try? await saveWatchCheckpoint(in: db, progress: 142) }
        }
        defer { trigger.finish() }
        let preload = try #require(app.preloadDiscoverHistoryForPlayerReturn(sessionID: player, after: checkpoint))
        app.clearMainWindowSuppressionForPlayer(sessionID: player)
        app.beginMainWindowSuppressionForPlayer(sessionID: UUID())
        trigger.yield()
        trigger.finish()
        await preload.value

        #expect(model.continueWatching.isEmpty)
        await model.loadContinueWatching()
        #expect(model.continueWatching.first?.history.progress == 142)
    }

    private func saveWatchCheckpoint(in db: DatabaseManager, progress: TimeInterval) async throws {
        try await db.saveWatchHistory(WatchHistory(id: "watch", mediaId: "movie-omdb-tt9301200",
            title: "Local watch", progress: progress, duration: 1000,
            watchedAt: Date(timeIntervalSince1970: progress), isCompleted: false))
    }

    private func observeContinueWatching(_ model: DiscoverViewModel) -> InvalidationProbe {
        let probe = InvalidationProbe()
        withObservationTracking { _ = model.continueWatching } onChange: { probe.mark() }
        return probe
    }

    private final class InvalidationProbe: Sendable {
        private let state = Mutex(false)
        var invalidated: Bool { state.withLock { $0 } }
        func mark() { state.withLock { $0 = true } }
    }
}

private actor RetainedDiscoverCatalog: MetadataProvider {
    var calls = 0
    let title: String
    private let detailTitles: [String: String]
    private var detailCalls = 0
    private var servesDetails = true

    init(title: String, detailTitles: [String: String] = [:]) {
        self.title = title
        self.detailTitles = detailTitles
    }

    var totalRequests: Int { calls + detailCalls }
    func stopServingDetails() { servesDetails = false }

    private func result(_ type: MediaType, page: Int) -> MetadataSearchResult {
        calls += 1
        let item = MediaPreview(id: type == .movie ? "tt9912001" : "tt9912002", type: type, title: title)
        return MetadataSearchResult(items: [item], page: page, totalPages: 1, totalResults: 1)
    }
    func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult { result(type ?? .movie, page: page) }
    func getDetail(id: String, type: MediaType) async throws -> MediaItem {
        detailCalls += 1
        guard servesDetails else { throw URLError(.notConnectedToInternet) }
        return MediaItem(id: id, type: type, title: detailTitles[id] ?? title, year: 2024,
                         posterPath: "/fixture-poster.jpg")
    }
    func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult { result(type, page: page) }
    func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult { result(type, page: page) }
    func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult { result(type, page: filters.page) }
    func getGenres(type: MediaType) async throws -> [Genre] { [] }
    func getSeasons(id: String, type: MediaType) async throws -> [Season] { [] }
    func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] { [] }
    func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds { ExternalIds(imdbId: nil, tvdbId: nil) }
}
