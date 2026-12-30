import Foundation
import GRDB
import SwiftUI
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import VPStudio

@MainActor
@Suite("Movie Details saved position", .serialized)
struct MovieDetailsSavedPositionTests {
    @Test(arguments: [false, true])
    func unreadableHistoryKeepsDetailsVisibleAndDoesNotBecomePlayFromZero(cachedOnly: Bool) async throws {
        let fixture = try await MovieSavedPositionFixture()
        try await fixture.parkHistory()
        await fixture.open(cachedOnly: cachedOnly)

        #expect(fixture.model.mediaItem?.title == fixture.movie.title)
        #expect(fixture.model.movieSavedPositionRecovery == .retryAvailable)
        #expect(fixture.model.primaryPlaybackIdentity == nil && fixture.model.primaryPlaybackResumeTime == nil)
        guard case .superseded = await fixture.model.resolvePrimaryPlaybackSource(isExplicitResume: true) else {
            Issue.record("An unread checkpoint must not start source resolution")
            return
        }
        await fixture.model.retryMovieSavedPosition()
        #expect(fixture.model.movieSavedPositionRecovery == .retryAvailable)

        try await fixture.restoreHistory()
        await fixture.model.retryMovieSavedPosition()
        #expect(fixture.model.movieSavedPositionRecovery == nil)
        #expect(fixture.model.primaryPlaybackResumeTime == 153.75)
        #expect(fixture.model.primaryPlaybackIdentity?.checkpointID == fixture.saved.id)
        #expect(try await fixture.db.fetchMoviePlaybackCheckpoint(mediaID: fixture.movie.id) == fixture.saved)
        #expect(fixture.app.activePlayerSession == nil)
    }

    @Test func aWarmFailureKeepsTheSavedRowButDoesNotOfferItForADifferentMovie() async throws {
        let fixture = try await MovieSavedPositionFixture()
        await fixture.open(cachedOnly: true)
        #expect(fixture.model.primaryPlaybackResumeTime == 153.75)
        try await fixture.parkHistory()
        await fixture.model.reloadWatchHistoryState()
        #expect(fixture.model.watchHistory == fixture.saved)
        #expect(fixture.model.movieSavedPositionRecovery == .retryAvailable)
        #expect(fixture.model.primaryPlaybackIdentity == nil)

        await fixture.open(cachedOnly: true, other: true)
        #expect(fixture.model.mediaItem?.id == fixture.other.id && fixture.model.watchHistory == nil)
        #expect(fixture.model.primaryPlaybackIdentity == nil)
        try await fixture.restoreHistory()
        await fixture.model.retryMovieSavedPosition()
        #expect(fixture.model.movieSavedPositionRecovery == nil && fixture.model.primaryPlaybackResumeTime == nil)
        #expect(fixture.model.primaryPlaybackIdentity?.mediaID == fixture.other.id)
        #expect(try await fixture.db.fetchMoviePlaybackCheckpoint(mediaID: fixture.movie.id) == fixture.saved)
        #expect(fixture.app.activePlayerSession == nil)
    }

    @Test func theOpeningReadWaitsForTheSameMoviesAlreadySubmittedCheckpoint() async throws {
        let fixture = try await MovieSavedPositionFixture()
        let hold = MoviePositionWriteHold()
        defer { Task { await hold.release() } }
        let newer = WatchHistory(id: "recent-position", mediaId: fixture.movie.id, title: fixture.movie.title,
            progress: 241.5, duration: 3_600, watchedAt: fixture.saved.watchedAt.addingTimeInterval(90), isCompleted: false)
        let write = fixture.app.playbackCheckpointQueue.enqueue(checkpoint: .init(mediaID: fixture.movie.id, episodeID: nil)) {
            await hold.wait()
            do { try await fixture.db.saveWatchHistory(newer) }
            catch { Issue.record("Could not save the fixture checkpoint: \(error)") }
        }
        let open = Task { await fixture.open(cachedOnly: true) }
        defer { open.cancel() }
        let deadline = ContinuousClock.now + .seconds(3)
        while fixture.model.mediaItem == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(fixture.model.mediaItem?.id == fixture.movie.id)
        #expect(fixture.model.movieSavedPositionRecovery == .checking)
        #expect(fixture.model.primaryPlaybackIdentity == nil)
        await hold.release()
        await write.value
        await open.value
        #expect(fixture.model.movieSavedPositionRecovery == nil)
        #expect(fixture.model.primaryPlaybackResumeTime == 241.5)
        #expect(fixture.app.activePlayerSession == nil)
    }

    @Test func searchResumeWithoutAReadySavedCopyOpensMovieSources() async throws {
        let fixture = try await MovieSavedPositionFixture()
        let destination = MediaPreview(id: "tt1000231", type: .movie, title: fixture.movie.title)
        let fence = ResumeHistoryCommitFence()
        let request = try await fixture.app.resolveContinueWatchingSession(history: fixture.saved, preview: destination,
            requiresCurrentCheckpoint: true, historyCommitFence: fence)
        try #require(request == nil && fence.isConfirmed)
        await fixture.open(cachedOnly: true)
        #expect(fixture.model.openInitialSourceChoices(for: destination) == .openedMovie)
        try await fixture.waitForSourceChoices()
        #expect(fixture.model.torrentSearch.results.map(\.infoHash) == [MoviePositionSourceIndexer.ready.infoHash])
        #expect(fixture.model.torrentSearch.results.first?.isInstantPlaybackCandidate == true)
        #expect(fixture.model.openInitialSourceChoices(for: destination) == .openedMovie)
        #expect(await fixture.indexer.queries == [.init(imdbID: "tt1000231", type: .movie, season: nil, episode: nil)])
        #expect(fixture.model.primaryPlaybackResumeTime == 153.75)
        #expect(try await fixture.db.fetchMoviePlaybackCheckpoint(mediaID: fixture.movie.id) == fixture.saved)
        #expect(await fixture.debrid.instantResolutionCount == 0)
        #expect(await fixture.downloads.downloads.isEmpty)
        #expect(fixture.app.activePlayerSession == nil)
    }

    @Test func aDeferredMovieSourceHandoffSurvivesTheExactCheckpointRetry() async throws {
        let fixture = try await MovieSavedPositionFixture()
        let destination = MediaPreview(id: fixture.movie.id, type: .movie, title: fixture.movie.title)
        try await fixture.parkHistory()
        await fixture.open(cachedOnly: true)
        try #require(fixture.model.movieSavedPositionRecovery == .retryAvailable)
        #expect(fixture.model.openInitialSourceChoices(for: destination) == .deferred)
        #expect(!fixture.model.isLoading(.torrentSearch))
        #expect(await fixture.indexer.queries.isEmpty)

        try await fixture.restoreHistory()
        await fixture.model.retryMovieSavedPosition()
        #expect(!fixture.model.isLoading(.torrentSearch))
        #expect(await fixture.indexer.queries.isEmpty)
        #expect(fixture.model.primaryPlaybackResumeTime == 153.75)
        #expect(fixture.model.openInitialSourceChoices(for: destination) == .openedMovie)
        try await fixture.waitForSourceChoices()
        #expect(await fixture.indexer.queries.count == 1)
        #expect(await fixture.debrid.instantResolutionCount == 0)
        #expect(fixture.app.activePlayerSession == nil)
    }

    @Test func aDifferentMovieOrMalformedDestinationDoesNotSearch() async throws {
        let fixture = try await MovieSavedPositionFixture()
        await fixture.open(cachedOnly: true)
        for destination in [
            MediaPreview(id: fixture.other.id, type: .movie, title: fixture.movie.title),
            MediaPreview(id: fixture.movie.id, type: .series, title: fixture.movie.title),
            MediaPreview(id: fixture.movie.id, type: .movie, title: fixture.movie.title, episodeNumber: 1),
        ] {
            #expect(fixture.model.openInitialSourceChoices(for: destination) == .unavailable)
        }
        #expect(!fixture.model.isLoading(.torrentSearch))
        #expect(await fixture.indexer.queries.isEmpty)
        #expect(fixture.app.activePlayerSession == nil)
    }

    @Test func nextEpisodeSourcesStillRequireTheSelectedSeasonAndExactEpisode() async throws {
        let fixture = try await MovieSavedPositionFixture()
        let series = MediaItem(id: "series-omdb-tt1000233", type: .series, title: "Harbor Patrol")
        let episode = Episode(id: "catalog-opaque", mediaId: series.id, seasonNumber: 2, episodeNumber: 4)
        let destination = MediaPreview(id: series.id, type: .series, title: series.title,
                                       episodeId: episode.id, seasonNumber: 2, episodeNumber: 4)
        fixture.model.setPreviewContext(destination)
        fixture.model.mediaItem = series
        fixture.model.selectedEpisode = episode
        fixture.model.selectedSeason = 1
        #expect(fixture.model.openInitialSourceChoices(for: destination) == .unavailable)
        fixture.model.selectedSeason = 2
        var differentEpisode = destination
        differentEpisode.episodeNumber = 3
        #expect(fixture.model.openInitialSourceChoices(for: differentEpisode) == .unavailable)
        #expect(!fixture.model.isLoading(.torrentSearch))
        let coordinate = try #require(EpisodePlaybackCoordinate(season: 2, episode: 4))
        #expect(fixture.model.openInitialSourceChoices(for: destination) == .openedEpisode(coordinate))
        try await fixture.waitForSourceChoices()
        #expect(await fixture.indexer.queries == [.init(imdbID: "tt1000233", type: .series, season: 2, episode: 4)])
        #expect(await fixture.debrid.instantResolutionCount == 0)
        #expect(fixture.app.activePlayerSession == nil)
    }

    @Test func retryNeverReplaysTheRetiredAutomaticOpeningIntent() throws {
        let repo = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: repo.appendingPathComponent(
            "VPStudio/Views/Windows/Detail/DetailView.swift"), encoding: .utf8)
        let request = try #require(source.range(of: "initialPlaybackRequest.claim(isCurrent:"))
        let dispatch = try #require(source.range(of: "await runInitialStreamResolution(vm", range: request.upperBound..<source.endIndex))
        #expect(source[request.lowerBound..<dispatch.lowerBound].contains("guard vm.movieSavedPositionRecovery == nil"))
        let recovery = try #require(source.range(of: "MovieSavedPositionNotice(state: recovery)"))
        let end = try #require(source.range(of: "else if vm.seriesOpeningReadFailed",
            range: recovery.upperBound..<source.endIndex))
        let retry = source[recovery.lowerBound..<end.lowerBound]
        #expect(retry.contains("await vm.retryMovieSavedPosition()"))
        let sourcesOnly = try #require(retry.range(of: "if initialAction == .chooseSources, vm.movieSavedPositionRecovery == nil"))
        let handoff = try #require(retry.range(of: "await runInitialActionIfNeeded(vm)"))
        #expect(sourcesOnly.lowerBound < handoff.lowerBound)
        let route = try #require(source.range(of: "switch vm.openInitialSourceChoices(for: preview)"))
        let movie = try #require(source.range(of: "case .openedMovie:", range: route.upperBound..<source.endIndex))
        let episode = try #require(source.range(of: "case .openedEpisode", range: movie.upperBound..<source.endIndex))
        #expect(source[movie.upperBound..<episode.lowerBound].contains("sourceScrollRequest += 1"))
        let search = try String(contentsOf: repo.appendingPathComponent(
            "VPStudio/Views/Windows/Search/SearchView.swift"), encoding: .utf8)
        #expect(search.contains("openDetail(for: selection.destination, action: .chooseSources)"))
        #expect(source.contains("return canOpen() && vm.movieSavedPositionRecovery == nil"))
    }

    #if os(visionOS)
    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func theRecoveryNoticeRendersRetryAndCheckingAtBothTextSizes(size: DynamicTypeSize) throws {
        let width: CGFloat = size.isAccessibilitySize ? 360 : 680
        for state: DetailViewModel.MovieSavedPositionRecovery in [.checking, .retryAvailable] {
            let content = MovieSavedPositionNotice(state: state) { Issue.record("Rendering invoked Retry") }
                .frame(width: width)
                .padding(16)
                .environment(\.dynamicTypeSize, size)
                .environment(\.colorScheme, .dark)
                .background(VPColor.abyss)
            let renderer = ImageRenderer(content: content)
            renderer.scale = 2
            let image = try #require(renderer.uiImage)
            #expect(image.size.width == width + 32 && image.size.height > 80)
            if let directory = ProcessInfo.processInfo.environment["VPSTUDIO_MOVIE_POSITION_RENDER"] {
                let url = URL(fileURLWithPath: directory)
                    .appendingPathComponent("\(state == .checking ? "checking" : "retry")-\(size.isAccessibilitySize ? "largest" : "standard").png")
                try #require(image.pngData()).write(to: url)
            }
        }
    }
    #endif
}

@MainActor
private struct MovieSavedPositionFixture {
    let movie = MediaItem(id: "movie-omdb-tt1000231", type: .movie, title: "Harbor at Dawn")
    let other = MediaItem(id: "movie-omdb-tt1000232", type: .movie, title: "A Better Day")
    let db: DatabaseManager
    let app: AppState
    let model: DetailViewModel
    let saved: WatchHistory
    let indexer = MoviePositionSourceIndexer()
    let debrid = StubDebridManager()
    let downloads = StubDownloadManager()

    init() async throws {
        let db = try DatabaseManager(inMemoryNamed: "movie-saved-position-\(UUID())")
        try await db.migrate()
        try await db.setSetting(key: SettingsKeys.yawfStreamEnabled, value: "false")
        try await db.saveMediaItem(movie)
        try await db.saveMediaItem(other)
        saved = try await db.saveWatchHistory(WatchHistory(id: "first-position", mediaId: movie.id,
            title: movie.title, progress: 153.75, duration: 3_600, watchedAt: Date(timeIntervalSince1970: 1_765_000_000),
            isCompleted: false))
        let app = AppState(database: db, secretStore: TestSecretStore())
        let catalog = StubMetadataProvider()
        await catalog.setDetailResult(movie)
        self.db = db
        self.app = app
        model = DetailViewModel(appState: app, metadataProviderFactory: { _ in catalog },
            indexerManager: indexer, debridManager: debrid, downloadManager: downloads)
    }

    func waitForSourceChoices() async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !model.torrentSearch.didSearch && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(model.torrentSearch.didSearch)
    }

    func open(cachedOnly: Bool, other: Bool = false) async {
        let item = other ? self.other : movie
        await model.loadDetail(preview: .init(id: item.id, type: .movie, title: item.title),
            configuration: .init(omdbApiKey: cachedOnly ? nil : "stub-catalog"))
    }

    func parkHistory() async throws {
        try await db.writeInTransaction { try $0.execute(sql: "ALTER TABLE watch_history RENAME TO parked_movie_position") }
    }

    func restoreHistory() async throws {
        try await db.writeInTransaction { try $0.execute(sql: "ALTER TABLE parked_movie_position RENAME TO watch_history") }
    }
}

private actor MoviePositionSourceIndexer: DetailIndexerManaging {
    struct Lookup: Equatable {
        let imdbID: String
        let type: MediaType
        let season: Int?
        let episode: Int?
    }

    static let ready = Fixtures.torrent(hash: "ad342072284cfc376a2036278b7f4f54c6ea5b6a",
                                        title: "Harbor at Dawn 1080p", cached: true)
    private(set) var queries: [Lookup] = []

    func initialize() async throws {}

    func search(imdbId: String, type: MediaType, season: Int?, episode: Int?) async throws -> [TorrentResult] {
        queries.append(.init(imdbID: imdbId, type: type, season: season, episode: episode))
        return [Self.ready]
    }

    func searchByQuery(query: String, type: MediaType) async throws -> [TorrentResult] {
        Issue.record("A fixture with a known catalog ID should not fall back to a title search")
        return []
    }
}

private actor MoviePositionWriteHold {
    private var released = false
    private var continuation: CheckedContinuation<Void, Never>?

    func wait() async {
        guard !released else { return }
        await withCheckedContinuation { continuation = $0 }
    }

    func release() {
        released = true
        continuation?.resume()
        continuation = nil
    }
}
