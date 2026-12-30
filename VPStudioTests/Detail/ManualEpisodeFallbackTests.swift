import Foundation
import Testing
@testable import VPStudio

@MainActor
@Suite("Manual episode source finder")
struct ManualEpisodeFallbackTests {
    private let seriesID = "series-omdb-tt1550001"
    private let preview = MediaPreview(id: "tt1550001", type: .series, title: "Night Shift", year: 2022)

    @Test func typedCoordinatesIncludeSpecialsAndRejectInvalidEntries() {
        #expect(ManualEpisodeFallbackPolicy.coordinate(season: " 00 ", episode: "002") ==
            EpisodePlaybackCoordinate(season: 0, episode: 2))
        #expect(ManualEpisodeFallbackPolicy.coordinate(season: "999", episode: "10000") ==
            EpisodePlaybackCoordinate(season: 999, episode: 10_000))
        for (season, episode) in [("", "1"), ("0", "0"), ("-1", "2"), ("1000", "1"), ("1", "10001"),
                                  ("1", "2e3"), ("1", "1.1"), ("2", "1 2"), ("²", "1")] {
            #expect(ManualEpisodeFallbackPolicy.coordinate(season: season, episode: episode) == nil)
        }
        #expect(!ManualEpisodeFallbackPolicy.supports(MediaItem(id: "movie-omdb-tt1550001", type: .series, title: "Other")))
        #expect(!ManualEpisodeFallbackPolicy.supports(MediaItem(id: "tmdb-episode-49", type: .series, title: "Other")))
    }

    @Test func seasonSteppingResetsTheEpisodeAndNeverWrapsAtTheBounds() throws {
        let current = try #require(EpisodePlaybackCoordinate(season: 1, episode: 20))
        #expect(ManualEpisodeFallbackPolicy.step(current, field: .season, forward: false) ==
            EpisodePlaybackCoordinate(season: 0, episode: 1))
        #expect(ManualEpisodeFallbackPolicy.step(current, field: .episode, forward: true) ==
            EpisodePlaybackCoordinate(season: 1, episode: 21))
        let first = try #require(EpisodePlaybackCoordinate(season: 0, episode: 1))
        let last = try #require(EpisodePlaybackCoordinate(season: 999, episode: 10_000))
        for field in [ManualEpisodeFallbackPolicy.Field.season, .episode] {
            #expect(ManualEpisodeFallbackPolicy.step(first, field: field, forward: false) == nil)
            #expect(ManualEpisodeFallbackPolicy.step(last, field: field, forward: true) == nil)
        }
    }

    @Test(arguments: [false, true])
    func coldReopenOffersTheSavedManualEpisodeWithoutSearching(usesFailingProvider: Bool) async throws {
        let (vm, database, backend, app) = try await fixture(guide: .unavailable)
        try await database.saveMediaItem(MediaItem(id: seriesID, type: .series, title: preview.title))
        let checkpoint = try await writeCheckpoint(in: database, season: 2, episode: 3, seconds: 317.5, date: 400)
        _ = try await writeCheckpoint(in: database, season: 1, episode: 3, seconds: 92, date: 300)
        await vm.loadDetail(preview: preview,
                            configuration: usesFailingProvider ? .init(omdbApiKey: "fixture") : .init())
        #expect(vm.selectedSeason == 2)
        #expect(vm.selectedEpisode?.id == checkpoint.episodeId)
        #expect(vm.manualEpisodeID == checkpoint.episodeId)
        #expect(vm.primaryPlaybackResumeTime == 317.5)
        #expect(vm.episodes.isEmpty && vm.offersManualEpisodeSearch)
        #expect(vm.nextPlaybackAction == nil)
        #expect(try await database.fetchSeriesViewingPosition(mediaId: seriesID) == nil)
        #expect(try await database.fetchWatchHistory().count == 2)
        #expect(await backend.reads.isEmpty)
        #expect(await backend.resolutions.isEmpty)
        #expect(app.activePlayerSession == nil)
    }

    @Test func exactHistoryRouteUsesItsOwnCheckpointInsteadOfTheLatestEpisode() async throws {
        let (vm, database, backend, _) = try await fixture(guide: .unavailable)
        try await database.saveMediaItem(MediaItem(id: seriesID, type: .series, title: preview.title))
        _ = try await writeCheckpoint(in: database, season: 2, episode: 3, seconds: 317.5, date: 400)
        let older = try await writeCheckpoint(in: database, season: 1, episode: 3, seconds: 92, date: 300)
        var target = preview
        target.episodeId = older.episodeId
        target.seasonNumber = 1
        target.episodeNumber = 3
        await vm.loadDetail(preview: target, configuration: .init())
        #expect(vm.selectedEpisode?.id == older.episodeId)
        #expect(vm.primaryPlaybackResumeTime == 92)
        #expect(await backend.reads.isEmpty)

        // A foreign or mistyped ID with the same numbers cannot use that checkpoint.
        target.episodeId = "series-omdb-tt1550002-s1e3"
        await vm.loadDetail(preview: target, configuration: .init())
        #expect(vm.selectedEpisode == nil && vm.primaryPlaybackResumeTime == nil)
    }

    @Test func returnFromPlaybackReconcilesTheNewManualCheckpointWithoutLoadingGuide() async throws {
        let (vm, database, backend, _) = try await fixture(guide: .unavailable)
        try await database.saveMediaItem(MediaItem(id: seriesID, type: .series, title: preview.title))
        await vm.loadDetail(preview: preview, configuration: .init())
        #expect(vm.selectedEpisode == nil)
        let checkpoint = try await writeCheckpoint(in: database, season: 2, episode: 3, seconds: 38.25, date: 401)
        await vm.restoreSeriesPositionAfterPlayback(for: seriesID)
        #expect(vm.selectedSeason == 2 && vm.selectedEpisode?.id == checkpoint.episodeId)
        #expect(vm.primaryPlaybackResumeTime == 38.25)
        #expect(await backend.reads.isEmpty)
    }

    @Test func manualRestoreRequiresActualProgressAndDoesNotOverrideANewerChoice() async throws {
        let (vm, database, backend, _) = try await fixture(guide: .unavailable)
        try await database.saveMediaItem(MediaItem(id: seriesID, type: .series, title: preview.title))
        _ = try await writeCheckpoint(in: database, season: 2, episode: 3, seconds: 317.5, date: 400)
        let newer = SeriesViewingPosition(seasonNumber: 3, episodeNumber: 2, episodeID: "\(seriesID)-s3e2",
                                          updatedAt: Date(timeIntervalSince1970: 500))
        try await database.saveSeriesViewingPosition(newer, mediaId: seriesID)
        await vm.loadDetail(preview: preview, configuration: .init())
        #expect(vm.selectedSeason == 3)
        #expect(vm.selectedEpisode == nil && vm.primaryPlaybackResumeTime == nil)
        #expect(try await database.fetchSeriesViewingPosition(mediaId: seriesID) == newer)

        var unplayed = preview
        unplayed.episodeId = "\(seriesID)-s3e2"
        try await database.markEpisodeWatched(mediaId: seriesID, episodeId: try #require(unplayed.episodeId), title: preview.title)
        await vm.loadDetail(preview: unplayed, configuration: .init())
        #expect(vm.selectedEpisode == nil && vm.primaryPlaybackResumeTime == nil)
        #expect(await backend.reads.isEmpty)
    }

    @Test func cachedSeriesWithoutAKeyFindsTheExactEpisodeWithoutChangingHistoryOrStartingPlayback() async throws {
        let (vm, database, backend, app) = try await fixture(guide: .unavailable)
        try await database.saveMediaItem(MediaItem(id: seriesID, type: .series, title: preview.title, year: 2022))
        let previous = SeriesViewingPosition(seasonNumber: 2, episodeNumber: 2, episodeID: "\(seriesID)-s2e2",
                                              updatedAt: Date(timeIntervalSince1970: 200))
        try await database.saveSeriesViewingPosition(previous, mediaId: seriesID)
        let episodeID = "\(seriesID)-s2e3"
        try await database.saveWatchHistory(WatchHistory(id: "exact", mediaId: seriesID, episodeId: episodeID,
            title: preview.title, progress: 317.5, duration: 1200, watchedAt: Date(timeIntervalSince1970: 400),
            isCompleted: false))
        try await database.saveWatchHistory(WatchHistory(id: "other", mediaId: seriesID, episodeId: "\(seriesID)-s1e3",
            title: preview.title, progress: 92, duration: 1200, watchedAt: Date(timeIntervalSince1970: 300),
            isCompleted: false))

        await vm.loadDetail(preview: preview, configuration: .init())
        #expect(vm.error == nil && vm.offersManualEpisodeSearch)
        #expect(vm.manualEpisodeDefault == EpisodePlaybackCoordinate(season: 2, episode: 3))
        #expect(vm.selectedEpisode?.id == episodeID && vm.episodes.isEmpty)
        // Looking at an unplayed coordinate still doesn't overwrite the saved choice.
        #expect(await vm.selectManualEpisode(try #require(EpisodePlaybackCoordinate(season: 2, episode: 2))))
        #expect(vm.primaryPlaybackResumeTime == nil)
        #expect(await vm.selectManualEpisode(try #require(EpisodePlaybackCoordinate(season: 2, episode: 3))))
        #expect(vm.selectedEpisode?.id == episodeID && vm.episodes.isEmpty)
        #expect(vm.primaryPlaybackResumeTime == 317.5)
        #expect(await backend.reads.isEmpty)

        // The panel's production source-discovery path; it reveals files,
        // neither enqueuing a transfer nor resolving one on the viewer's behalf.
        await vm.prepareEpisodeSourceSelection()
        #expect(await backend.reads == [.init(imdb: "tt1550001", season: 2, episode: 3)])
        #expect(await backend.serverCalls == 0)
        let ready = try #require(vm.torrentSearch.results.first)
        #expect(ready.title.contains("S02E03") && ready.isInstantPlaybackCandidate)
        #expect(vm.torrentSearch.lastSearchEpisodeId == episodeID)
        #expect(await backend.resolutions.isEmpty)
        let stream = try #require(await vm.resolveStream(torrent: ready, intent: .readyOnly))
        let request = vm.makePlayerSessionRequest(stream: stream, preview: preview)
        #expect(await backend.resolutions == [.init(imdb: "", season: 2, episode: 3)])
        #expect(request.episodeId == episodeID && request.episodeDisplayTitle == "S02E03")
        #expect(request.stream.fileName == "Night.Shift.S02E03.mp4")
        #expect(request.nextEpisode == nil)
        #expect(try await database.fetchSeriesViewingPosition(mediaId: seriesID) == previous)
        #expect(try await database.fetchCachedEpisode(mediaId: seriesID, episodeId: episodeID) == nil)
        #expect(try await database.fetchWatchHistory().count == 2)
        #expect(app.activePlayerSession == nil)
    }

    @Test func unavailableLocalGuideIsRecoverableButAHealthyGuideOwnsEpisodeSelection() async throws {
        let (failed, _, _, _) = try await fixture(guide: .unavailable)
        await failed.loadDetail(preview: preview, configuration: .init(omdbApiKey: "fixture"))
        #expect(failed.offersManualEpisodeSearch && failed.error == nil)
        let (healthy, _, _, _) = try await fixture(guide: .available)
        await healthy.loadDetail(preview: preview, configuration: .init(omdbApiKey: "fixture"))
        #expect(healthy.episodes.count == 1)
        #expect(!healthy.offersManualEpisodeSearch)
        #expect(!(await healthy.selectManualEpisode(try #require(EpisodePlaybackCoordinate(season: 2, episode: 3)))))
    }

    @Test func unrelatedPreviewAndDeniedServerCatalogCannotUseTheFinder() async throws {
        let (vm, database, backend, app) = try await fixture(guide: .denied)
        try await database.saveMediaItem(MediaItem(id: seriesID, type: .series, title: preview.title))
        let unrelated = MediaPreview(id: "uncatalogued-name", type: .series, title: preview.title)
        await vm.loadDetail(preview: unrelated, configuration: .init())
        #expect(!vm.offersManualEpisodeSearch && vm.mediaItem == nil)
        var configuration = MetadataProviderConfiguration()
        configuration.yawfCatalog = YAWFCatalogAccess(client: app.yawfStreamClient, generation: UUID())
        await vm.loadDetail(preview: preview, configuration: configuration)
        #expect(!vm.offersManualEpisodeSearch && vm.mediaItem == nil && vm.error != nil)
        #expect(!(await vm.selectManualEpisode(try #require(EpisodePlaybackCoordinate(season: 2, episode: 3)))))
        #expect(await backend.reads.isEmpty)
        #expect(await backend.serverCalls == 0)
    }

    private func fixture(guide: ManualGuideFixture) async throws -> (DetailViewModel, DatabaseManager, ManualEpisodeIndex, AppState) {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let secrets = TestSecretStore()
        let app = AppState(database: database, secretStore: secrets)
        let backend = ManualEpisodeIndex()
        let vm = DetailViewModel(appState: app, metadataConfigurationProviderFactory: { _ in guide },
            indexerManager: backend, debridManager: backend, yawfStreamProvider: backend,
            downloadManager: StubDownloadManager())
        return (vm, database, backend, app)
    }

    private func writeCheckpoint(in database: DatabaseManager, season: Int, episode: Int,
                                 seconds: TimeInterval, date: TimeInterval) async throws -> WatchHistory {
        let history = WatchHistory(id: "watched-s\(season)e\(episode)", mediaId: seriesID,
            episodeId: "\(seriesID)-s\(season)e\(episode)", title: preview.title, progress: seconds,
            duration: 1_200, watchedAt: Date(timeIntervalSince1970: date), isCompleted: false)
        try await database.saveWatchHistory(history)
        return history
    }
}

private enum ManualGuideFixture: DetailMetadataProviding {
    case available, unavailable, denied

    func getDetail(id: String, type: MediaType) async throws -> MediaItem {
        MediaItem(id: "series-omdb-tt1550001", type: .series, title: "Night Shift", year: 2022)
    }
    func getSeasons(id: String, type: MediaType) async throws -> [Season] {
        if self == .denied { throw YAWFCatalogError.accessDenied }
        return [Season(id: 1, seasonNumber: 1, name: "Season 1", episodeCount: 1)]
    }
    func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] {
        if self == .unavailable { throw URLError(.notConnectedToInternet) }
        return [Episode(id: "series-omdb-tt1550001-s1e1", mediaId: "series-omdb-tt1550001",
            seasonNumber: 1, episodeNumber: 1, title: "The Arrival")]
    }
    func getRecommendations(tmdbId: Int, type: MediaType, page: Int) async throws -> MetadataSearchResult {
        MetadataSearchResult(items: [], page: page, totalPages: 1, totalResults: 0)
    }
}

private actor ManualEpisodeIndex: DetailIndexerManaging, DetailDebridManaging, DetailYAWFStreamProviding {
    struct Read: Equatable, Sendable { let imdb: String; let season: Int?; let episode: Int? }
    private(set) var reads: [Read] = []
    private(set) var serverCalls = 0
    private(set) var resolutions: [Read] = []
    func initialize() async throws {}
    func search(imdbId: String, type: MediaType, season: Int?, episode: Int?) async throws -> [TorrentResult] {
        reads.append(.init(imdb: imdbId, season: season, episode: episode))
        guard type == .series, season == 2, episode == 3 else { return [] }
        return [Fixtures.torrent(hash: String(repeating: "1", count: 40), title: "Night Shift S02E03 1080p", cached: true)]
    }
    func searchByQuery(query: String, type: MediaType) async throws -> [TorrentResult] { [] }
    func checkCacheAcrossServices(hashes: [String]) async throws -> PlaybackSourceCacheResults { [:] }
    func resolveInstantStream(hash: String, preferredService: DebridServiceType?, magnetURI: String?,
                              seasonNumber: Int?, episodeNumber: Int?) async throws -> StreamInfo {
        resolutions.append(.init(imdb: "", season: seasonNumber, episode: episodeNumber))
        return Fixtures.stream(url: "https://8.8.8.8/fixture", fileName: "Night.Shift.S02E03.mp4")
    }
    func resolveStream(hash: String, preferredService: DebridServiceType?, magnetURI: String?,
                       seasonNumber: Int?, episodeNumber: Int?) async throws -> StreamInfo {
        Issue.record("The manual finder tried to wait on a transfer")
        throw DebridError.fileNotReady("Unexpected transfer")
    }
    func search(imdbID: String, type: MediaType, season: Int?, episode: Int?, title: String?, year: Int?) async throws -> [TorrentResult] {
        serverCalls += 1
        return []
    }
    func resolveStream(infoHash: String, preferredService: DebridServiceType?, mediaID: String?, mediaType: MediaType?,
                       seasonNumber: Int?, episodeNumber: Int?) async throws -> StreamInfo {
        throw DebridError.fileNotReady("Manual finder must not resolve a server stream")
    }
}
