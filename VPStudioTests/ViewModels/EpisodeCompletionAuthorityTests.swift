import Foundation
import Testing
@testable import VPStudio

@MainActor
@Suite("Episode completion identity", .serialized)
struct EpisodeCompletionAuthorityTests {
    private let series = "series-omdb-tt1254432"
    private let otherSeries = "series-omdb-tt8336844"

    @Test func markingAnEpisodeWatchedClearsOnlyItsProvenResumeCard() async throws {
        let db = try await makeDatabase()
        let shown = episode("catalog-finale", season: 2, number: 5)
        let model = makeDetail(database: db, episodes: [shown])
        let intended = try await db.saveWatchHistory(history("resume-target", episode: "s02e05", progress: 177,
            watchedAt: Date(timeIntervalSince1970: 1000)))
        let earlierSeason = try await db.saveWatchHistory(history("resume-other-season", episode: "s01e05", progress: 222,
            watchedAt: Date(timeIntervalSince1970: 2000)))
        let anotherSeries = try await db.saveWatchHistory(history("resume-other-series", media: otherSeries,
                                                                 episode: "s02e05", progress: 208))
        let home = DiscoverViewModel(database: db)
        await home.loadContinueWatching()
        // Only the most recent episode represents this show, even on a rewatch.
        #expect(Set(home.continueWatching.map(\.history.id)) == Set([earlierSeason.id, anotherSeries.id]))
        #expect(try await db.fetchWatchHistory().contains(intended))
        await model.loadEpisodeWatchStates()
        #expect(model.primaryPlaybackResumeTime == 177)

        // Exercise the actual Detail action, where this provider episode has
        // not yet been written to the local episode catalog.
        await model.toggleEpisodeWatched(shown)
        #expect(model.currentWatchStatusState == .watched)
        await home.loadContinueWatching()
        #expect(Set(home.continueWatching.map(\.history.id)) == Set([earlierSeason.id, anotherSeries.id]))
        let remaining = try await db.fetchWatchHistory()
        #expect(!remaining.contains { $0.id == intended.id })
        #expect(remaining.contains(earlierSeason))
        let cached = try await db.fetchCachedEpisode(mediaId: series, episodeId: shown.id)
        #expect(cached?.seasonNumber == 2 && cached?.episodeNumber == 5)
    }

    @Test func markingASeasonWatchedReconcilesItsOtherProviderIDsButKeepsANewerRewatch() async throws {
        let db = try await makeDatabase()
        let first = episode("visible-opening", season: 2, number: 1)
        let second = episode("visible-second", season: 2, number: 2)
        let third = episode("visible-third", season: 2, number: 3)
        try await db.saveEpisodes([episode("alternate-opening", season: 2, number: 1)])
        _ = try await db.saveWatchHistory(history("old-opaque", episode: "alternate-opening", progress: 87))
        _ = try await db.saveWatchHistory(history("old-coordinate", episode: "s2e2", progress: 89))
        let later = try await db.saveWatchHistory(history("newer-rewatch", episode: "s2e3", progress: 95,
            watchedAt: Date().addingTimeInterval(3_600)))
        let otherSeason = try await db.saveWatchHistory(history("next-season", episode: "s3e2", progress: 96))
        let model = makeDetail(database: db, episodes: [first, second, third])
        await model.loadEpisodeWatchStates()
        #expect(model.primaryPlaybackResumeTime == 87)

        await model.markSeasonWatched()
        let watchRows = try await db.fetchWatchHistory()
        #expect(Set(watchRows.filter(\.isCompleted).compactMap(\.episodeId)) == Set([first.id, second.id, third.id]))
        #expect(try await db.fetchCachedEpisode(mediaId: series, episodeId: second.id)?.seasonNumber == 2)
        let home = DiscoverViewModel(database: db)
        await home.loadContinueWatching()
        #expect(home.continueWatching.map(\.history.id) == [later.id])
        #expect(watchRows.first { $0.id == otherSeason.id }?.progress == 96)
        #expect(model.isEpisodeWatched(first))
    }

    @Test func anImportedCompletionUsesCachedEpisodeProofAndActualWatchTime() async throws {
        let db = try await makeDatabase()
        let fixture = episode("provider-opaque-5", season: 2, number: 5)
        try await db.saveEpisodes([fixture])
        let time = Date(timeIntervalSince1970: 1_792_600_000)
        let resume = try await db.saveWatchHistory(history("resume-mapped", episode: fixture.id, progress: 144, watchedAt: time))
        let old = try await db.saveWatchHistory(history("trakt-old", episode: "s02e05", progress: 0,
            watchedAt: time.addingTimeInterval(-300), complete: true))
        let home = DiscoverViewModel(database: db)
        await home.loadContinueWatching()
        #expect(home.continueWatching.map(\.history.id) == [resume.id])
        let recent = try await db.saveWatchHistory(history("trakt-recent", episode: "s02e05", progress: 0,
            watchedAt: time.addingTimeInterval(300), complete: true))
        await home.loadContinueWatching()
        #expect(home.continueWatching.isEmpty)
        #expect(Set(try await db.fetchWatchHistory().map(\.id)) == [recent.id, old.id])
    }

    @Test func mismatchedCatalogDataCannotClearTheCheckpointOfAnotherEpisode() async throws {
        let db = try await makeDatabase()
        let target = episode("provider-shared-id", season: 2, number: 5)
        try await db.saveEpisodes([target])
        let saved = try await db.saveWatchHistory(history("resume-target", episode: "s2e5", progress: 150))
        let inconsistent = episode(target.id, season: 3, number: 5)
        _ = try await db.saveWatchHistory(history("already-watched", episode: target.id, progress: 0, complete: true),
                                          catalogEpisode: inconsistent)
        #expect(try await db.fetchWatchHistory().contains { $0.id == saved.id && !$0.isCompleted })
        #expect(try await db.fetchCachedEpisode(mediaId: series, episodeId: target.id)?.seasonNumber == 2)
    }

    private func makeDatabase() async throws -> DatabaseManager {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        try await db.saveMediaItem(MediaItem(id: series, type: .series, title: "Tide Country"))
        try await db.saveMediaItem(MediaItem(id: otherSeries, type: .series, title: "Second Series"))
        return db
    }

    private func makeDetail(database: DatabaseManager, episodes: [Episode]) -> DetailViewModel {
        let app = AppState(database: database, secretStore: TestSecretStore())
        let viewModel = DetailViewModel(appState: app,
            metadataProviderFactory: { _ in StubMetadataProvider() },
            indexerManager: StubIndexerManager(), debridManager: StubDebridManager(),
            downloadManager: StubDownloadManager())
        viewModel.mediaItem = MediaItem(id: series, type: .series, title: "Tide Country")
        viewModel.episodes = episodes
        viewModel.selectedSeason = episodes.first?.seasonNumber ?? 1
        viewModel.selectedEpisode = episodes.first
        return viewModel
    }

    private func episode(_ id: String, season: Int, number: Int) -> Episode {
        Episode(id: id, mediaId: series, seasonNumber: season, episodeNumber: number, title: "Episode \(number)")
    }

    private func history(_ id: String, media: String? = nil, episode: String, progress: Double,
                         watchedAt: Date = Date().addingTimeInterval(-120), complete: Bool = false) -> WatchHistory {
        WatchHistory(id: id, mediaId: media ?? series, episodeId: episode, title: "Tide Country",
            progress: progress, duration: complete ? 0 : 2_400, watchedAt: watchedAt, isCompleted: complete)
    }
}
