import Testing
import Foundation
@testable import VPStudio

// MARK: - Database Layer Tests

@Suite("Episode Watch Tracking - Database", .serialized)
struct EpisodeWatchTrackingDatabaseTests {

    private func makeDatabase() async throws -> DatabaseManager {
        let rootDir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        let database = try DatabaseManager(inMemoryNamed: "episode-watch-test-\(UUID().uuidString)")
        try await database.migrate()
        return database
    }

    // MARK: - fetchEpisodeWatchStates

    @Test func fetchEpisodeWatchStatesReturnsEmptyForNewMedia() async throws {
        let db = try await makeDatabase()
        let states = try await db.fetchEpisodeWatchStates(mediaId: "tt999999")
        #expect(states.isEmpty)
    }

    @Test func fetchEpisodeWatchStatesReturnsSavedEntries() async throws {
        let db = try await makeDatabase()
        let mediaId = "tt100001"

        try await db.markEpisodeWatched(mediaId: mediaId, episodeId: "ep-s01e01", title: "S01E01 - Pilot")
        try await db.markEpisodeWatched(mediaId: mediaId, episodeId: "ep-s01e02", title: "S01E02 - Second")

        let states = try await db.fetchEpisodeWatchStates(mediaId: mediaId)
        #expect(states.count == 2)
        #expect(states["ep-s01e01"]?.isCompleted == true)
        #expect(states["ep-s01e02"]?.isCompleted == true)
    }

    @Test func fetchEpisodeWatchStatesIgnoresEntriesWithoutEpisodeId() async throws {
        let db = try await makeDatabase()
        let mediaId = "tt100002"

        // Save a movie-level watch history (no episodeId)
        let movieHistory = WatchHistory(
            id: "\(mediaId)-watched",
            mediaId: mediaId,
            title: "Some Movie",
            progress: 1.0,
            duration: 1.0,
            watchedAt: Date(),
            isCompleted: true
        )
        try await db.saveWatchHistory(movieHistory)

        let states = try await db.fetchEpisodeWatchStates(mediaId: mediaId)
        #expect(states.isEmpty)
    }

    @Test func fetchEpisodeWatchStatesKeepsMostRecentPerEpisode() async throws {
        let db = try await makeDatabase()
        let mediaId = "tt100003"
        let episodeId = "ep-s01e01"

        // Save an older entry (incomplete)
        let older = WatchHistory(
            id: "\(mediaId)-\(episodeId)-old",
            mediaId: mediaId,
            episodeId: episodeId,
            title: "S01E01 - Pilot",
            progress: 0.5,
            duration: 1.0,
            watchedAt: Date().addingTimeInterval(-3600),
            isCompleted: false
        )
        try await db.saveWatchHistory(older)

        // Save a newer entry (completed)
        try await db.markEpisodeWatched(mediaId: mediaId, episodeId: episodeId, title: "S01E01 - Pilot")

        let states = try await db.fetchEpisodeWatchStates(mediaId: mediaId)
        #expect(states.count == 1)
        // Most recent should be the completed one
        #expect(states[episodeId]?.isCompleted == true)
    }

    @Test func fetchEpisodeWatchStatesDoesNotLeakAcrossMedia() async throws {
        let db = try await makeDatabase()

        try await db.markEpisodeWatched(mediaId: "tt111", episodeId: "ep-1", title: "Ep 1")
        try await db.markEpisodeWatched(mediaId: "tt222", episodeId: "ep-2", title: "Ep 2")

        let states111 = try await db.fetchEpisodeWatchStates(mediaId: "tt111")
        let states222 = try await db.fetchEpisodeWatchStates(mediaId: "tt222")

        #expect(states111.count == 1)
        #expect(states111["ep-1"] != nil)
        #expect(states222.count == 1)
        #expect(states222["ep-2"] != nil)
    }

    // MARK: - markEpisodeWatched

    @Test func markEpisodeWatchedCreatesCompletedEntry() async throws {
        let db = try await makeDatabase()
        let mediaId = "tt200001"
        let episodeId = "ep-s02e05"

        try await db.markEpisodeWatched(mediaId: mediaId, episodeId: episodeId, title: "S02E05 - Title")

        let history = try await db.fetchWatchHistory(mediaId: mediaId, episodeId: episodeId)
        #expect(history != nil)
        #expect(history?.isCompleted == true)
        #expect(history?.progress == 1.0)
        #expect(history?.duration == 1.0)
        #expect(history?.episodeId == episodeId)
        #expect(history?.title == "S02E05 - Title")
    }

    @Test func markEpisodeWatchedAppendsRewatchButKeepsSingleLatestState() async throws {
        let db = try await makeDatabase()
        let mediaId = "tt200002"
        let episodeId = "ep-s01e01"

        try await db.markEpisodeWatched(mediaId: mediaId, episodeId: episodeId, title: "Pilot")
        try await db.markEpisodeWatched(mediaId: mediaId, episodeId: episodeId, title: "Pilot")

        let states = try await db.fetchEpisodeWatchStates(mediaId: mediaId)
        let completedEntries = try await db.fetchCompletedWatchHistory(limit: 10)
            .filter { $0.mediaId == mediaId && $0.episodeId == episodeId }
        #expect(states.count == 1)
        #expect(completedEntries.count == 2)
    }

    @Test func markEpisodesWatchedCommitsOneBoundedDeduplicatedBatch() async throws {
        let db = try await makeDatabase()
        let mediaId = "tt-batch-series"

        try await db.markEpisodesWatched(
            mediaId: mediaId,
            episodes: [
                WatchEpisodeCompletion(episodeId: "s01e01", title: "Pilot"),
                WatchEpisodeCompletion(episodeId: "s01e02", title: "Second"),
                WatchEpisodeCompletion(episodeId: "s01e02", title: "Duplicate"),
            ]
        )

        let states = try await db.fetchEpisodeWatchStates(mediaId: mediaId)
        #expect(states.count == 2)
        #expect(states["s01e01"]?.title == "Pilot")
        #expect(states["s01e02"]?.title == "Second")
    }

    @Test func markEpisodesWatchedRejectsOversizedBatchWithoutPartialRows() async throws {
        let db = try await makeDatabase()
        let mediaId = "tt-oversized-batch"
        let oversized = (0...WatchHistoryBatchPolicy.maximumEpisodeCompletions).map {
            WatchEpisodeCompletion(episodeId: "episode-\($0)", title: "Episode \($0)")
        }

        await #expect(throws: (any Error).self) {
            try await db.markEpisodesWatched(mediaId: mediaId, episodes: oversized)
        }
        #expect(try await db.fetchEpisodeWatchStates(mediaId: mediaId).isEmpty)
    }

    @Test func markMovieWatchedCreatesCompletedMovieEntry() async throws {
        let db = try await makeDatabase()

        try await db.markMovieWatched(mediaId: "ttmovie1", title: "Movie One")

        let history = try await db.fetchWatchHistory(mediaId: "ttmovie1")
        #expect(history?.episodeId == nil)
        #expect(history?.isCompleted == true)
        #expect(history?.title == "Movie One")
    }

    @Test func markMovieUnwatchedDeletesAllMovieEntries() async throws {
        let db = try await makeDatabase()

        try await db.markMovieWatched(mediaId: "ttmovie2", title: "Movie Two")
        try await db.saveWatchHistory(
            WatchHistory(
                id: "ttmovie2-progress",
                mediaId: "ttmovie2",
                title: "Movie Two",
                progress: 120,
                duration: 7200,
                watchedAt: Date(),
                isCompleted: false
            )
        )

        try await db.markMovieUnwatched(mediaId: "ttmovie2")

        #expect(try await db.fetchWatchHistory(mediaId: "ttmovie2") == nil)
    }

    @Test func markSeriesUnwatchedDeletesOnlyEpisodeEntriesForMedia() async throws {
        let db = try await makeDatabase()

        try await db.markEpisodeWatched(mediaId: "ttseries1", episodeId: "s1e1", title: "S01E01")
        try await db.markEpisodeWatched(mediaId: "ttseries1", episodeId: "s1e2", title: "S01E02")
        try await db.markMovieWatched(mediaId: "ttseries1", title: "Series Summary Entry")
        try await db.markEpisodeWatched(mediaId: "ttseries2", episodeId: "s1e1", title: "Other Show Episode")

        try await db.markSeriesUnwatched(mediaId: "ttseries1")

        #expect(try await db.fetchEpisodeWatchStates(mediaId: "ttseries1").isEmpty)
        #expect(try await db.fetchWatchHistory(mediaId: "ttseries1")?.episodeId == nil)
        #expect(try await db.fetchEpisodeWatchStates(mediaId: "ttseries2")["s1e1"]?.isCompleted == true)
    }

    // MARK: - markEpisodeUnwatched

    @Test func markEpisodeUnwatchedDeletesAllEntriesForEpisode() async throws {
        let db = try await makeDatabase()
        let mediaId = "tt300001"
        let episodeId = "ep-s01e03"

        // Create multiple entries for the same episode
        let entry1 = WatchHistory(
            id: "\(mediaId)-\(episodeId)-partial",
            mediaId: mediaId,
            episodeId: episodeId,
            title: "S01E03",
            progress: 0.5,
            duration: 1.0,
            watchedAt: Date().addingTimeInterval(-3600),
            isCompleted: false
        )
        try await db.saveWatchHistory(entry1)
        try await db.markEpisodeWatched(mediaId: mediaId, episodeId: episodeId, title: "S01E03")

        // Verify entries exist
        let beforeStates = try await db.fetchEpisodeWatchStates(mediaId: mediaId)
        #expect(!beforeStates.isEmpty)

        // Delete
        try await db.markEpisodeUnwatched(mediaId: mediaId, episodeId: episodeId)

        let afterStates = try await db.fetchEpisodeWatchStates(mediaId: mediaId)
        #expect(afterStates.isEmpty)
    }

    @Test func markEpisodeUnwatchedDoesNotAffectOtherEpisodes() async throws {
        let db = try await makeDatabase()
        let mediaId = "tt300002"

        try await db.markEpisodeWatched(mediaId: mediaId, episodeId: "ep-1", title: "Ep 1")
        try await db.markEpisodeWatched(mediaId: mediaId, episodeId: "ep-2", title: "Ep 2")

        try await db.markEpisodeUnwatched(mediaId: mediaId, episodeId: "ep-1")

        let states = try await db.fetchEpisodeWatchStates(mediaId: mediaId)
        #expect(states.count == 1)
        #expect(states["ep-2"]?.isCompleted == true)
        #expect(states["ep-1"] == nil)
    }

    @Test func markEpisodeUnwatchedDoesNotAffectOtherMedia() async throws {
        let db = try await makeDatabase()

        try await db.markEpisodeWatched(mediaId: "tt-a", episodeId: "ep-1", title: "Ep 1 of A")
        try await db.markEpisodeWatched(mediaId: "tt-b", episodeId: "ep-1", title: "Ep 1 of B")

        try await db.markEpisodeUnwatched(mediaId: "tt-a", episodeId: "ep-1")

        let statesA = try await db.fetchEpisodeWatchStates(mediaId: "tt-a")
        let statesB = try await db.fetchEpisodeWatchStates(mediaId: "tt-b")
        #expect(statesA.isEmpty)
        #expect(statesB.count == 1)
    }

    @Test func markEpisodeUnwatchedNoOpForNonexistent() async throws {
        let db = try await makeDatabase()
        // Should not throw
        try await db.markEpisodeUnwatched(mediaId: "tt-nonexistent", episodeId: "ep-nonexistent")
    }

    // MARK: - Round-trip workflow

    @Test func watchUnwatchRewatchRoundTrip() async throws {
        let db = try await makeDatabase()
        let mediaId = "tt400001"
        let episodeId = "ep-s03e07"

        // 1. Mark watched
        try await db.markEpisodeWatched(mediaId: mediaId, episodeId: episodeId, title: "Episode 7")
        var states = try await db.fetchEpisodeWatchStates(mediaId: mediaId)
        #expect(states[episodeId]?.isCompleted == true)

        // 2. Mark unwatched
        try await db.markEpisodeUnwatched(mediaId: mediaId, episodeId: episodeId)
        states = try await db.fetchEpisodeWatchStates(mediaId: mediaId)
        #expect(states[episodeId] == nil)

        // 3. Mark watched again
        try await db.markEpisodeWatched(mediaId: mediaId, episodeId: episodeId, title: "Episode 7")
        states = try await db.fetchEpisodeWatchStates(mediaId: mediaId)
        #expect(states[episodeId]?.isCompleted == true)
    }

    @Test func bulkMarkAndUnmarkSeason() async throws {
        let db = try await makeDatabase()
        let mediaId = "tt500001"
        let episodeIds = (1...10).map { "ep-s01e\(String(format: "%02d", $0))" }

        // Mark all watched
        for (i, epId) in episodeIds.enumerated() {
            try await db.markEpisodeWatched(mediaId: mediaId, episodeId: epId, title: "Episode \(i + 1)")
        }

        var states = try await db.fetchEpisodeWatchStates(mediaId: mediaId)
        #expect(states.count == 10)
        for epId in episodeIds {
            #expect(states[epId]?.isCompleted == true)
        }

        // Unmark all
        for epId in episodeIds {
            try await db.markEpisodeUnwatched(mediaId: mediaId, episodeId: epId)
        }

        states = try await db.fetchEpisodeWatchStates(mediaId: mediaId)
        #expect(states.isEmpty)
    }
}

// MARK: - ViewModel Layer Tests

@Suite("Episode Watch Tracking - ViewModel", .serialized)
struct EpisodeWatchTrackingViewModelTests {
    private struct StubDetailMetadataProvider: DetailMetadataProviding {
    // Detail rail is not under test here; an explicit empty keeps the protocol's
    // no-silent-default rule intact.
    func getRecommendations(tmdbId: Int, type: MediaType, page: Int) async throws -> MetadataSearchResult {
        MetadataSearchResult(items: [], page: page, totalPages: 1, totalResults: 0)
    }

        let seasons: [Season]
        let episodesBySeason: [Int: [Episode]]

        func getDetail(id: String, type: MediaType) async throws -> MediaItem {
            MediaItem(id: id, type: type, title: "Stub")
        }

        func getSeasons(id: String, type: MediaType) async throws -> [Season] {
            seasons
        }

        func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] {
            episodesBySeason[season] ?? []
        }

        func getSeasons(tmdbId: Int) async throws -> [Season] {
            seasons
        }

        func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] {
            episodesBySeason[season] ?? []
        }
    }

    private actor BlockingSeriesCatalogProvider: DetailMetadataProviding {
    // Detail rail is not under test here; an explicit empty keeps the protocol's
    // no-silent-default rule intact.
    func getRecommendations(tmdbId: Int, type: MediaType, page: Int) async throws -> MetadataSearchResult {
        MetadataSearchResult(items: [], page: page, totalPages: 1, totalResults: 0)
    }

        private let catalog: [Episode]
        private var didStart = false
        private var releaseRequested = false
        private var requestContinuation: CheckedContinuation<Void, Never>?
        private var startWaiters: [CheckedContinuation<Void, Never>] = []

        init(catalog: [Episode]) {
            self.catalog = catalog
        }

        func waitUntilStarted() async {
            guard !didStart else { return }
            await withCheckedContinuation { startWaiters.append($0) }
        }

        func release() {
            releaseRequested = true
            requestContinuation?.resume()
            requestContinuation = nil
        }

        func getDetail(id: String, type: MediaType) async throws -> MediaItem {
            MediaItem(id: id, type: type, title: "Blocking")
        }

        func getSeasons(id: String, type: MediaType) async throws -> [Season] { [] }

        func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] {
            didStart = true
            let waiters = startWaiters
            startWaiters.removeAll()
            waiters.forEach { $0.resume() }
            if !releaseRequested {
                await withCheckedContinuation { requestContinuation = $0 }
            }
            return catalog
        }

        func getSeasons(tmdbId: Int) async throws -> [Season] { [] }
        func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] { catalog }
    }

    private actor CountingSeriesCatalogProvider: DetailMetadataProviding {
    // Detail rail is not under test here; an explicit empty keeps the protocol's
    // no-silent-default rule intact.
    func getRecommendations(tmdbId: Int, type: MediaType, page: Int) async throws -> MetadataSearchResult {
        MetadataSearchResult(items: [], page: page, totalPages: 1, totalResults: 0)
    }

        private var episodeRequestCount = 0

        func requestCount() -> Int { episodeRequestCount }
        func getDetail(id: String, type: MediaType) async throws -> MediaItem {
            MediaItem(id: id, type: type, title: "Counting")
        }
        func getSeasons(id: String, type: MediaType) async throws -> [Season] { [] }
        func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] {
            episodeRequestCount += 1
            return []
        }
        func getSeasons(tmdbId: Int) async throws -> [Season] { [] }
        func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] {
            episodeRequestCount += 1
            return []
        }
    }

    private actor BlockingDetailDebridManager: DetailDebridManaging {
        private let stream: StreamInfo
        private var didStart = false
        private var releaseRequested = false
        private var requestContinuation: CheckedContinuation<Void, Never>?
        private var cleanupCount = 0

        init(stream: StreamInfo) {
            self.stream = stream
        }

        func waitUntilStarted() async throws -> Bool {
            let timeout = ContinuousClock.now.advanced(by: .seconds(2))
            while !didStart, ContinuousClock.now < timeout {
                try await Task.sleep(for: .milliseconds(10))
            }
            return didStart
        }

        func release() {
            releaseRequested = true
            requestContinuation?.resume()
            requestContinuation = nil
        }

        func recordedCleanupCount() -> Int { cleanupCount }

        func checkCacheAcrossServices(
            hashes: [String]
        ) async throws -> [String: (CacheStatus, DebridServiceType)] {
            [:]
        }

        func resolveStream(
            hash: String,
            preferredService: DebridServiceType?,
            magnetURI: String?,
            seasonNumber: Int?,
            episodeNumber: Int?
        ) async throws -> StreamInfo {
            Issue.record("A ready source must not use the transfer-wait resolver.")
            throw DebridError.fileNotReady("Unexpected transfer request.")
        }

        func resolveInstantStream(
            hash: String,
            preferredService: DebridServiceType?,
            magnetURI: String?,
            seasonNumber: Int?,
            episodeNumber: Int?
        ) async throws -> StreamInfo {
            didStart = true
            if !releaseRequested {
                await withCheckedContinuation { requestContinuation = $0 }
            }
            return stream
        }

        func cleanupRemoteTransfer(from context: StreamRecoveryContext) async {
            cleanupCount += 1
        }
    }

    private func makeDatabase() async throws -> DatabaseManager {
        let rootDir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        let database = try DatabaseManager(inMemoryNamed: "episode-vm-test-\(UUID().uuidString)")
        try await database.migrate()
        return database
    }

    private func makeSeriesItem(id: String, title: String) -> MediaItem {
        MediaItem(id: id, type: .series, title: title)
    }

    private func makeMovieItem(id: String, title: String) -> MediaItem {
        MediaItem(id: id, type: .movie, title: title)
    }

    private func makeEpisode(id: String, seasonNumber: Int, episodeNumber: Int, title: String? = nil,
                             mediaId: String = "tt-test") -> Episode {
        Episode(
            id: id,
            mediaId: mediaId,
            seasonNumber: seasonNumber,
            episodeNumber: episodeNumber,
            title: title
        )
    }

    private func makeTorrent() -> TorrentResult {
        TorrentResult(
            infoHash: String(repeating: "a", count: 40),
            title: "Show.S01E01.1080p.WEB-DL",
            sizeBytes: 1_000,
            seeders: 10,
            leechers: 1,
            quality: .hd1080p,
            codec: .h264,
            audio: .aac,
            source: .webDL,
            hdr: .sdr,
            indexerName: "Security Test",
            isCached: true,
            cachedOnService: DebridServiceType.realDebrid.rawValue
        )
    }

    private func makeResolvedStream(name: String) -> StreamInfo {
        StreamInfo(
            streamURL: URL(string: "https://cdn.example.com/\(name)")!,
            quality: .hd1080p,
            codec: .h264,
            audio: .aac,
            source: .webDL,
            hdr: .sdr,
            fileName: name,
            sizeBytes: 1_000,
            debridService: DebridServiceType.realDebrid.rawValue
        )
    }

    @MainActor
    @Test func loadEpisodeWatchStatesPopulatesDict() async throws {
        let db = try await makeDatabase()
        let appState = IsolatedAppState.make(database: db)
        let vm = DetailViewModel(appState: appState)

        vm.mediaItem = makeSeriesItem(id: "tt-test", title: "Test Show")

        // Pre-seed watch data
        try await db.markEpisodeWatched(mediaId: "tt-test", episodeId: "ep-1", title: "Ep 1")
        try await db.markEpisodeWatched(mediaId: "tt-test", episodeId: "ep-2", title: "Ep 2")

        await vm.loadEpisodeWatchStates()

        #expect(vm.episodeWatchStates.count == 2)
        #expect(vm.episodeWatchStates["ep-1"]?.isCompleted == true)
        #expect(vm.episodeWatchStates["ep-2"]?.isCompleted == true)
    }

    @MainActor
    @Test func loadEpisodeWatchStatesNoOpForMovies() async throws {
        let db = try await makeDatabase()
        let appState = IsolatedAppState.make(database: db)
        let vm = DetailViewModel(appState: appState)

        vm.mediaItem = makeMovieItem(id: "tt-movie", title: "Test Movie")

        try await db.markEpisodeWatched(mediaId: "tt-movie", episodeId: "ep-1", title: "Ep 1")

        await vm.loadEpisodeWatchStates()

        // Should remain empty since it's a movie
        #expect(vm.episodeWatchStates.isEmpty)
    }

    @MainActor
    @Test func toggleEpisodeWatchedMarksUnwatchedAsWatched() async throws {
        let db = try await makeDatabase()
        let appState = IsolatedAppState.make(database: db)
        let vm = DetailViewModel(appState: appState)

        vm.mediaItem = makeSeriesItem(id: "tt-toggle", title: "Toggle Show")

        let episode = makeEpisode(id: "ep-toggle-1", seasonNumber: 1, episodeNumber: 1, title: "Pilot")

        #expect(vm.episodeWatchStates["ep-toggle-1"] == nil)

        await vm.toggleEpisodeWatched(episode)

        #expect(vm.episodeWatchStates["ep-toggle-1"]?.isCompleted == true)
    }

    @MainActor
    @Test func toggleEpisodeWatchedMarksWatchedAsUnwatched() async throws {
        let db = try await makeDatabase()
        let appState = IsolatedAppState.make(database: db)
        let vm = DetailViewModel(appState: appState)

        vm.mediaItem = makeSeriesItem(id: "tt-toggle2", title: "Toggle Show 2")

        let episode = makeEpisode(id: "ep-toggle-2", seasonNumber: 1, episodeNumber: 1, title: "Pilot",
                                  mediaId: "tt-toggle2")

        // Pre-mark as watched
        try await db.markEpisodeWatched(mediaId: "tt-toggle2", episodeId: "ep-toggle-2", title: "S01E01 - Pilot")
        await vm.loadEpisodeWatchStates()
        #expect(vm.episodeWatchStates["ep-toggle-2"]?.isCompleted == true)

        // Toggle off
        await vm.toggleEpisodeWatched(episode)

        #expect(vm.episodeWatchStates["ep-toggle-2"] == nil)
    }

    @MainActor
    @Test func markSeasonWatchedMarksAllEpisodes() async throws {
        let db = try await makeDatabase()
        let appState = IsolatedAppState.make(database: db)
        let vm = DetailViewModel(appState: appState)

        vm.mediaItem = makeSeriesItem(id: "tt-season", title: "Season Show")

        let episodes = (1...5).map { makeEpisode(id: "ep-s1e\($0)", seasonNumber: 1, episodeNumber: $0, title: "Ep \($0)") }
        vm.episodes = episodes

        // Mark one as already watched
        try await db.markEpisodeWatched(mediaId: "tt-season", episodeId: "ep-s1e1", title: "S01E01 - Ep 1")
        await vm.loadEpisodeWatchStates()

        await vm.markSeasonWatched()

        #expect(vm.episodeWatchStates.count == 5)
        for ep in episodes {
            #expect(vm.episodeWatchStates[ep.id]?.isCompleted == true)
        }
    }

    @MainActor
    @Test func markSeasonUnwatchedClearsAllEpisodes() async throws {
        let db = try await makeDatabase()
        let appState = IsolatedAppState.make(database: db)
        let vm = DetailViewModel(appState: appState)

        vm.mediaItem = makeSeriesItem(id: "tt-unseason", title: "Unseason Show")

        let episodes = (1...3).map {
            Episode(id: "ep-us-e\($0)", mediaId: "tt-unseason", seasonNumber: 1, episodeNumber: $0, title: "Ep \($0)")
        }
        vm.episodes = episodes

        // Mark all as watched
        for ep in episodes {
            try await db.markEpisodeWatched(mediaId: "tt-unseason", episodeId: ep.id, title: ep.displayTitle)
        }
        await vm.loadEpisodeWatchStates()
        #expect(vm.episodeWatchStates.count == 3)

        await vm.markSeasonUnwatched()

        // All current season episodes should be cleared from the local state
        for ep in episodes {
            #expect(vm.episodeWatchStates[ep.id] == nil)
        }

        // Verify DB is also cleared
        let dbStates = try await db.fetchEpisodeWatchStates(mediaId: "tt-unseason")
        #expect(dbStates.isEmpty)
    }

    @MainActor
    @Test func markSeasonUnwatchedPreservesOtherSeasonData() async throws {
        let db = try await makeDatabase()
        let appState = IsolatedAppState.make(database: db)
        let vm = DetailViewModel(appState: appState)

        vm.mediaItem = makeSeriesItem(id: "tt-multi", title: "Multi Season")

        // Mark episodes from season 1 and season 2
        try await db.markEpisodeWatched(mediaId: "tt-multi", episodeId: "s1e1", title: "S1 E1")
        try await db.markEpisodeWatched(mediaId: "tt-multi", episodeId: "s2e1", title: "S2 E1")
        await vm.loadEpisodeWatchStates()
        #expect(vm.episodeWatchStates.count == 2)

        // Set current episodes to only season 1
        vm.episodes = [makeEpisode(id: "s1e1", seasonNumber: 1, episodeNumber: 1)]

        await vm.markSeasonUnwatched()

        // Season 2 data should still be in the local dict
        #expect(vm.episodeWatchStates["s1e1"] == nil)
        #expect(vm.episodeWatchStates["s2e1"]?.isCompleted == true)
    }

    @MainActor
    @Test func markSeriesWatchedLoadsEpisodesAcrossAllKnownSeasons() async throws {
        let db = try await makeDatabase()
        let provider = StubDetailMetadataProvider(
            seasons: [
                Season(id: 1, seasonNumber: 1, name: "Season 1", overview: nil, posterPath: nil, episodeCount: 2, airDate: nil),
                Season(id: 2, seasonNumber: 2, name: "Season 2", overview: nil, posterPath: nil, episodeCount: 2, airDate: nil),
            ],
            episodesBySeason: [
                1: [
                    makeEpisode(id: "s1e1", seasonNumber: 1, episodeNumber: 1, title: "One"),
                    makeEpisode(id: "s1e2", seasonNumber: 1, episodeNumber: 2, title: "Two"),
                ],
                2: [
                    makeEpisode(id: "s2e1", seasonNumber: 2, episodeNumber: 1, title: "Three"),
                    makeEpisode(id: "s2e2", seasonNumber: 2, episodeNumber: 2, title: "Four"),
                ],
            ]
        )
        let appState = IsolatedAppState.make(database: db)
        let vm = DetailViewModel(
            appState: appState,
            metadataProviderFactory: { _ in provider }
        )

        vm.mediaItem = MediaItem(id: "tt-series", type: .series, title: "Stub Show", tmdbId: 42)
        vm.seasons = provider.seasons
        vm.selectedSeason = 1
        vm.episodes = provider.episodesBySeason[1] ?? []

        await vm.markSeriesWatched()

        #expect(vm.episodeWatchStates.count == 4)
        #expect(vm.episodeWatchStates["s1e1"]?.isCompleted == true)
        #expect(vm.episodeWatchStates["s2e2"]?.isCompleted == true)
    }

    @MainActor
    @Test func markSeriesWatchedCannotResurrectHistoryAfterResetWhileCatalogIsSuspended() async throws {
        let sandbox = try ResetSandbox()
        defer { sandbox.close() }
        let db = try await makeDatabase()
        let episode = makeEpisode(
            id: "s1e1",
            seasonNumber: 1,
            episodeNumber: 1,
            title: "Pilot"
        )
        let provider = BlockingSeriesCatalogProvider(catalog: [episode])
        let appState = AppState(database: db, secretStore: TestSecretStore(),
                                testHooks: .init(cleanupPersistentArtifacts: { _ in }))
        let vm = DetailViewModel(
            appState: appState,
            metadataProviderFactory: { _ in provider }
        )
        vm.mediaItem = MediaItem(id: "tt-reset-series", type: .series, title: "Reset Show")
        vm.seasons = [
            Season(
                id: 1,
                seasonNumber: 1,
                name: "Season 1",
                overview: nil,
                posterPath: nil,
                episodeCount: 1,
                airDate: nil
            ),
        ]

        let mutation = Task { @MainActor in
            await vm.markSeriesWatched()
        }
        await provider.waitUntilStarted()
        appState.resetDependencies = sandbox.dependencies
        try await appState.resetAllData()
        await provider.release()
        await mutation.value

        #expect(try await db.fetchEpisodeWatchStates(mediaId: "tt-reset-series").isEmpty)
        #expect(vm.episodeWatchStates.isEmpty)
        #expect(vm.libraryStatusMessage != "Marked series as watched.")
    }

    @MainActor
    @Test func markSeriesWatchedRejectsOversizedSeasonCatalogBeforeRequestOrWrite() async throws {
        let db = try await makeDatabase()
        let provider = CountingSeriesCatalogProvider()
        let appState = IsolatedAppState.make(database: db)
        let vm = DetailViewModel(
            appState: appState,
            metadataProviderFactory: { _ in provider }
        )
        vm.mediaItem = MediaItem(id: "tt-budget-series", type: .series, title: "Budget Show")
        vm.seasons = (0...DetailSeriesCatalogBudgetPolicy.maximumSeasons).map { season in
            Season(
                id: season,
                seasonNumber: season,
                name: "Season \(season)",
                overview: nil,
                posterPath: nil,
                episodeCount: 1,
                airDate: nil
            )
        }

        await vm.markSeriesWatched()

        #expect(await provider.requestCount() == 0)
        #expect(try await db.fetchEpisodeWatchStates(mediaId: "tt-budget-series").isEmpty)
        #expect(vm.libraryStatusMessage?.contains("safe limit of 100 seasons") == true)
    }

    @MainActor
    @Test func staleEpisodeResolveIsRejectedCleanedUpAndNeverPublished() async throws {
        let db = try await makeDatabase()
        let output = makeResolvedStream(name: "stale-s1e1.mkv")
        let debrid = BlockingDetailDebridManager(stream: output)
        let appState = IsolatedAppState.make(database: db)
        let vm = DetailViewModel(appState: appState, debridManager: debrid)
        let seasonOne = makeEpisode(id: "s1e1", seasonNumber: 1, episodeNumber: 1)
        let seasonTwo = makeEpisode(id: "s2e1", seasonNumber: 2, episodeNumber: 1)
        vm.mediaItem = MediaItem(id: "tt-stream-series", type: .series, title: "Stream Show")
        vm.episodes = [seasonOne, seasonTwo]
        vm.selectedEpisode = seasonOne

        let resolution = Task { @MainActor in
            await vm.resolveStream(torrent: makeTorrent())
        }
        guard try await debrid.waitUntilStarted() else {
            resolution.cancel()
            await debrid.release()
            Issue.record("The ready request never entered its controlled resolver.")
            return
        }
        vm.selectEpisode(seasonTwo)
        await debrid.release()
        let resolved = await resolution.value

        #expect(resolved == nil)
        #expect(vm.streams.isEmpty)
        #expect(await debrid.recordedCleanupCount() == 1)
    }

    @MainActor
    @Test func currentEpisodeResolveStillPublishesWithoutCleanup() async throws {
        let db = try await makeDatabase()
        let output = makeResolvedStream(name: "current-s1e1.mkv")
        let debrid = BlockingDetailDebridManager(stream: output)
        await debrid.release()
        let appState = IsolatedAppState.make(database: db)
        let vm = DetailViewModel(appState: appState, debridManager: debrid)
        let episode = makeEpisode(id: "s1e1", seasonNumber: 1, episodeNumber: 1)
        vm.mediaItem = MediaItem(id: "tt-current-series", type: .series, title: "Current Show")
        vm.episodes = [episode]
        vm.selectedEpisode = episode

        let resolved = await vm.resolveStream(torrent: makeTorrent())

        #expect(resolved?.fileName == "current-s1e1.mkv")
        #expect(vm.streams.count == 1)
        #expect(await debrid.recordedCleanupCount() == 0)
    }

    @MainActor
    @Test func recoveryCoordinatesNeverFallBackToADifferentSelectedEpisode() throws {
        let appState = IsolatedAppState.make(testHooks: .init())
        let vm = DetailViewModel(appState: appState)
        let selected = makeEpisode(id: "s2e1", seasonNumber: 2, episodeNumber: 1)
        vm.mediaItem = MediaItem(id: "tt-session-series", type: .series, title: "Session Show")
        vm.episodes = [selected]
        vm.selectedEpisode = selected
        let staleContext = try #require(StreamRecoveryContext(
            infoHash: String(repeating: "a", count: 40),
            preferredService: .realDebrid,
            seasonNumber: 1,
            episodeNumber: 1
        ))
        let stream = makeResolvedStream(name: "season-one.mkv").withRecoveryContext(staleContext)
        let preview = MediaPreview(id: "tt-session-series", type: .series, title: "Session Show")

        let request = vm.makePlayerSessionRequest(stream: stream, preview: preview)

        #expect(request.episodeId == nil)
        #expect(request.nextEpisode == nil)
    }

    @MainActor
    @Test func markSeriesUnwatchedClearsCompletedEpisodesAcrossSeasons() async throws {
        let db = try await makeDatabase()
        let appState = IsolatedAppState.make(database: db)
        let vm = DetailViewModel(appState: appState)

        vm.mediaItem = MediaItem(id: "tt-series-clear", type: .series, title: "Clear Show")
        vm.seasons = [
            Season(id: 1, seasonNumber: 1, name: "Season 1", overview: nil, posterPath: nil, episodeCount: 2, airDate: nil),
            Season(id: 2, seasonNumber: 2, name: "Season 2", overview: nil, posterPath: nil, episodeCount: 1, airDate: nil),
        ]

        try await db.markEpisodeWatched(mediaId: "tt-series-clear", episodeId: "s1e1", title: "S01E01")
        try await db.markEpisodeWatched(mediaId: "tt-series-clear", episodeId: "s2e1", title: "S02E01")
        await vm.loadEpisodeWatchStates()

        await vm.markSeriesUnwatched()

        #expect(vm.episodeWatchStates.isEmpty)
        #expect(try await db.fetchEpisodeWatchStates(mediaId: "tt-series-clear").isEmpty)
    }

    @MainActor
    @Test func episodeWatchStatesStartsEmpty() async throws {
        let appState = IsolatedAppState.make(testHooks: .init())
        let vm = DetailViewModel(appState: appState)
        #expect(vm.episodeWatchStates.isEmpty)
    }

    @MainActor
    @Test func loadEpisodeWatchStatesNoOpWhenMediaItemNil() async throws {
        let db = try await makeDatabase()
        let appState = IsolatedAppState.make(database: db)
        let vm = DetailViewModel(appState: appState)

        // No mediaItem set
        await vm.loadEpisodeWatchStates()
        #expect(vm.episodeWatchStates.isEmpty)
    }

    @MainActor
    @Test func toggleEpisodeWatchedNoOpWhenMediaItemNil() async throws {
        let appState = IsolatedAppState.make(testHooks: .init())
        let vm = DetailViewModel(appState: appState)

        let episode = makeEpisode(id: "ep-1", seasonNumber: 1, episodeNumber: 1)
        await vm.toggleEpisodeWatched(episode)
        #expect(vm.episodeWatchStates.isEmpty)
    }

    @MainActor
    @Test func omdbEpisodeIMDbIDResolvesTraktSeasonEpisodeAliasForCurrentStateAndToggle() async throws {
        let db = try await makeDatabase()
        let appState = IsolatedAppState.make(database: db)
        let vm = DetailViewModel(appState: appState)
        let episode = makeEpisode(id: "tt9000002", seasonNumber: 1, episodeNumber: 2, title: "Second",
                                  mediaId: "tt7654321")

        vm.mediaItem = makeSeriesItem(id: "tt7654321", title: "OMDb Show")
        vm.episodes = [episode]
        vm.selectedEpisode = episode
        try await db.markEpisodeWatched(mediaId: "tt7654321", episodeId: "s01e02", title: "Second")

        await vm.loadEpisodeWatchStates()

        #expect(vm.watchHistory(for: episode)?.episodeId == "s01e02")
        #expect(vm.isEpisodeWatched(episode))
        #expect(vm.currentWatchStatusState == .watched)

        await vm.toggleCurrentWatchState()

        let states = try await db.fetchEpisodeWatchStates(mediaId: "tt7654321")
        #expect(states["s01e02"] == nil)
        #expect(states["tt9000002"] == nil)
        #expect(vm.currentWatchStatusState == .notWatched)
    }

    @MainActor
    @Test func markSeasonWatchedDoesNotDuplicateOMDbEpisodeWhenTraktAliasAlreadyWatched() async throws {
        let db = try await makeDatabase()
        let appState = IsolatedAppState.make(database: db)
        let vm = DetailViewModel(appState: appState)
        let episode = makeEpisode(id: "tt9000002", seasonNumber: 1, episodeNumber: 2, title: "Second",
                                  mediaId: "tt7654321")

        vm.mediaItem = makeSeriesItem(id: "tt7654321", title: "OMDb Show")
        vm.episodes = [episode]
        try await db.markEpisodeWatched(mediaId: "tt7654321", episodeId: "s01e02", title: "Second")

        await vm.loadEpisodeWatchStates()
        await vm.markSeasonWatched()

        let states = try await db.fetchEpisodeWatchStates(mediaId: "tt7654321")
        #expect(states.count == 1)
        #expect(states["s01e02"]?.isCompleted == true)
        #expect(states["tt9000002"] == nil)
    }

    @MainActor
    @Test func toggleCurrentWatchStateMarksMovieWatchedAndUnwatched() async throws {
        let db = try await makeDatabase()
        let appState = IsolatedAppState.make(database: db)
        let vm = DetailViewModel(appState: appState)

        vm.mediaItem = makeMovieItem(id: "tt-movie-toggle", title: "Toggle Movie")

        #expect(vm.currentWatchStatusState == .notWatched)

        await vm.toggleCurrentWatchState()
        #expect(vm.currentWatchStatusState == .watched)
        #expect(try await db.fetchWatchHistory(mediaId: "tt-movie-toggle")?.isCompleted == true)

        await vm.toggleCurrentWatchState()
        #expect(vm.currentWatchStatusState == .notWatched)
        #expect(try await db.fetchWatchHistory(mediaId: "tt-movie-toggle") == nil)
    }

    @MainActor
    @Test func seriesWatchStateRequiresSelectionBeforeManualToggle() async throws {
        let db = try await makeDatabase()
        let appState = IsolatedAppState.make(database: db)
        let vm = DetailViewModel(appState: appState)

        vm.mediaItem = makeSeriesItem(id: "tt-select", title: "Select Show")

        #expect(vm.currentWatchStatusState == .selectionRequired)

        await vm.toggleCurrentWatchState()

        #expect(vm.currentWatchStatusState == .selectionRequired)
        #expect(vm.mediaLibrary.statusMessage == "Select an episode first.")
    }

    @MainActor
    @Test func markSeasonWatchedNoOpWhenMediaItemNil() async throws {
        let appState = IsolatedAppState.make(testHooks: .init())
        let vm = DetailViewModel(appState: appState)

        vm.episodes = [makeEpisode(id: "ep-1", seasonNumber: 1, episodeNumber: 1)]
        await vm.markSeasonWatched()
        #expect(vm.episodeWatchStates.isEmpty)
    }

    @MainActor
    @Test func markSeasonUnwatchedNoOpWhenMediaItemNil() async throws {
        let appState = IsolatedAppState.make(testHooks: .init())
        let vm = DetailViewModel(appState: appState)

        vm.episodes = [makeEpisode(id: "ep-1", seasonNumber: 1, episodeNumber: 1)]
        await vm.markSeasonUnwatched()
        #expect(vm.episodeWatchStates.isEmpty)
    }
}
