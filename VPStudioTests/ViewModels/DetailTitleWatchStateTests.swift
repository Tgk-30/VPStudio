import Foundation
import GRDB
import Testing
@testable import VPStudio

@Suite("Details watch progress belongs to the current title", .serialized)
@MainActor
struct DetailTitleWatchStateTests {
    private let old = MediaItem(id: "series-omdb-tt1000214", type: .series, title: "Harbor Passage")
    private let next = MediaItem(id: "series-omdb-tt1000215", type: .series, title: "River Crossing")
    private var nextPilot: Episode {
        Episode(id: "river-pilot", mediaId: next.id, seasonNumber: 1, episodeNumber: 1, title: "The Ferry")
    }
    private let season = Season(id: 100, seasonNumber: 1, name: "Season 1", overview: nil, posterPath: nil,
                                episodeCount: 2, airDate: nil)

    @Test func anotherSeriesDoesNotInheritTheWatchedBadgeWhileItsGuideLoads() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let mark = try await seed(db)
        let catalog = HeldSeriesGuide(item: next, season: season, episode: nextPilot)
        let viewModel = makeModel(db, provider: catalog)
        await viewModel.loadEpisodeWatchStates()
        #expect(viewModel.seriesWatchTally.watched == 1)

        let load = Task {
            await viewModel.loadDetail(preview: preview(next, episode: nextPilot), apiKey: "local-fixture")
        }
        let deadline = ContinuousClock.now + .seconds(3)
        while await !catalog.isHoldingEpisodes && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let reachedGuide = await catalog.isHoldingEpisodes
        #expect(reachedGuide)
        #expect(viewModel.mediaItem?.id == next.id && viewModel.isLoading(.detail))
        #expect(viewModel.seriesWatchTally.total == 2)
        #expect(viewModel.seriesWatchTally.watched == 0)
        #expect(!viewModel.isEpisodeWatched(nextPilot))
        await catalog.release()
        await load.value

        #expect(viewModel.selectedEpisode == nextPilot)
        #expect(viewModel.currentWatchStatusState == .notWatched)
        #expect(viewModel.seriesWatchTally.watched == 0)
        #expect(try await db.fetchWatchHistory() == [mark])
    }

    @Test func unreadableHistoryRetainsSameTitleButNeverCarriesProgressIntoAnotherSeries() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("detail-watch-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("history.sqlite").path
        let db = try DatabaseManager(path: path)
        try await db.migrate()
        let mark = try await seed(db)
        try await db.saveEpisodes([nextPilot])
        let resume = try await db.saveWatchHistory(WatchHistory(id: "river-resume", mediaId: next.id,
            episodeId: nextPilot.id, title: next.title, progress: 137, duration: 600,
            watchedAt: Date(), isCompleted: false))
        let viewModel = makeModel(db, provider: StubMetadataProvider())
        await viewModel.reloadWatchHistoryState()
        #expect(viewModel.watchHistory == mark)
        #expect(viewModel.episodeWatchStates.values.contains(mark))

        let editor = try DatabaseQueue(path: path)
        try await editor.write { try $0.execute(sql: "ALTER TABLE watch_history RENAME TO held_watch_history") }
        await viewModel.loadDetail(preview: preview(old), apiKey: "")
        #expect(viewModel.seriesOpeningReadFailed)
        #expect(viewModel.watchHistory == mark)
        #expect(viewModel.episodeWatchStates.values.contains(mark))

        let destination = preview(next, episode: nextPilot)
        await viewModel.loadDetail(preview: destination, apiKey: "")
        #expect(viewModel.mediaItem?.id == next.id && viewModel.seriesOpeningReadFailed)
        #expect(viewModel.watchHistory == nil && viewModel.episodeWatchStates.isEmpty)
        #expect(!viewModel.isEpisodeWatched(nextPilot))

        try await editor.write { try $0.execute(sql: "ALTER TABLE held_watch_history RENAME TO watch_history") }
        await viewModel.retrySeriesOpeningCheckpoint()
        #expect(!viewModel.seriesOpeningReadFailed)
        #expect(viewModel.selectedEpisode?.id == nextPilot.id)
        #expect(viewModel.primaryPlaybackResumeTime == 137)
        #expect(viewModel.currentWatchStatusState == .inProgress)
        #expect(Set(try await db.fetchWatchHistory().map(\.id)) == Set([mark.id, resume.id]))
    }

    private func seed(_ db: DatabaseManager) async throws -> WatchHistory {
        try await db.setSetting(key: SettingsKeys.yawfStreamEnabled, value: "false")
        try await db.saveMediaItem(old)
        try await db.saveMediaItem(next)
        return try await db.saveWatchHistory(WatchHistory(id: "harbor-complete", mediaId: old.id,
            episodeId: "s01e01", title: old.title, progress: 600, duration: 600,
            watchedAt: Date().addingTimeInterval(-60), isCompleted: true))
    }

    private func makeModel(_ db: DatabaseManager, provider: any DetailMetadataProviding) -> DetailViewModel {
        let model = DetailViewModel(appState: AppState(database: db, secretStore: TestSecretStore()),
            metadataProviderFactory: { _ in provider }, indexerManager: StubIndexerManager(),
            debridManager: StubDebridManager(), downloadManager: StubDownloadManager())
        model.mediaItem = old
        model.seasons = [season]
        return model
    }

    private func preview(_ item: MediaItem, episode: Episode? = nil) -> MediaPreview {
        MediaPreview(id: item.id, type: .series, title: item.title, episodeId: episode?.id,
                     seasonNumber: episode?.seasonNumber, episodeNumber: episode?.episodeNumber)
    }
}

private actor HeldSeriesGuide: DetailMetadataProviding {
    let item: MediaItem
    let season: Season
    let episode: Episode
    private var gate: CheckedContinuation<Void, Never>?
    private var hasReleased = false
    var isHoldingEpisodes: Bool { gate != nil }

    init(item: MediaItem, season: Season, episode: Episode) {
        self.item = item
        self.season = season
        self.episode = episode
    }

    func release() {
        hasReleased = true
        gate?.resume()
        gate = nil
    }

    func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] {
        if !hasReleased { await withCheckedContinuation { gate = $0 } }
        return [episode]
    }

    func getSeasons(id: String, type: MediaType) async throws -> [Season] { [season] }
    func getDetail(id: String, type: MediaType) async throws -> MediaItem { item }
    func getRecommendations(tmdbId: Int, type: MediaType, page: Int) async throws -> MetadataSearchResult {
        .init(items: [], page: page, totalPages: 1, totalResults: 0)
    }
}
