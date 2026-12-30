import Foundation
import Testing
@testable import VPStudio

@Suite("Durable watch checkpoint chronology", .serialized)
@MainActor
struct WatchCheckpointChronologyTests {
    private let movie = "movie-omdb-tt0133093"
    private let now = Date(timeIntervalSince1970: 1_792_600_000)

    @Test func aLateImportedWatchDoesNotRemoveTheNewerLocalRewatch() async throws {
        let db = try await fixture()
        let current = try await db.saveWatchHistory(history("resume::\(movie)::movie", media: movie, progress: 358, watchedAt: now))
        // This is the same completion shape the Trakt pull uses: a distinct
        // event ID, actual old watch time, no source or duration.
        let oldEvent = try await db.saveWatchHistory(history("trakt-old", media: "tt0133093",
            progress: 0, watchedAt: now.addingTimeInterval(-86_400), complete: true))
        let latest = try await db.fetchMoviePlaybackCheckpoint(mediaID: movie)
        #expect(latest?.id == current.id && latest?.progress == 358)
        #expect(try await db.fetchWatchHistory().contains { $0.id == oldEvent.id && $0.isCompleted })

        let discover = DiscoverViewModel(database: db)
        await discover.loadContinueWatching()
        #expect(discover.continueWatching.map(\.history.id) == [current.id])
    }

    @Test func completionUsingTheLegacyStableIDStillPreservesANewerResumeRow() async throws {
        let db = try await fixture()
        let id = "resume::\(movie)::movie"
        _ = try await db.saveWatchHistory(history(id, media: movie, progress: 301, watchedAt: now))
        let completion = try await db.saveWatchHistory(history(id, media: movie,
            progress: 0, watchedAt: now.addingTimeInterval(-5), complete: true))
        #expect(completion.isCompleted && completion.id != id)
        let latest = try await db.fetchMoviePlaybackCheckpoint(mediaID: movie)
        #expect(latest?.id == id && latest?.progress == 301)
    }

    @Test func aDelayedCheckpointCannotResurrectAnEpisodeAfterCompletion() async throws {
        let db = try await fixture()
        let series = "series-omdb-tt14986406"
        try await db.saveMediaItem(item(id: series, type: .series, title: "Fixture Series"))
        let episode = "opaque-episode-5"
        let coordinate = Episode(id: episode, mediaId: series, seasonNumber: 2, episodeNumber: 5, title: "Exact Episode")
        let watched = try await db.saveWatchHistory(history("watched", media: series, episode: "s2e5",
            progress: 0, watchedAt: now, complete: true))
        let stale = history("late-close", media: series, episode: episode, progress: 200, watchedAt: now.addingTimeInterval(-1))
        let result = try await db.saveWatchHistory(stale, catalogEpisode: coordinate)
        #expect(result.id == watched.id)
        let discover = DiscoverViewModel(database: db)
        await discover.loadContinueWatching()
        #expect(discover.continueWatching.isEmpty)
        #expect(try await db.fetchWatchHistory().allSatisfy(\.isCompleted))
        // An actual replay, even with a lower clock, is newer and should resume.
        let replay = try await db.saveWatchHistory(history("fresh-rewatch", media: series, episode: episode,
            progress: 42, watchedAt: now.addingTimeInterval(1)), catalogEpisode: coordinate)
        let resolved = try await db.fetchEpisodePlaybackStates(mediaId: series, episodeIDs: ["s2e5"], catalogEpisodes: [coordinate])
        #expect(resolved["s2e5"]?.id == replay.id && resolved["s2e5"]?.progress == 42)
    }

    @Test func staleWritesCannotTakeOverTheSameResumeIDButANewerRewindCan() async throws {
        let db = try await fixture()
        let id = "resume::\(movie)::movie"
        _ = try await db.saveWatchHistory(history(id, media: movie, progress: 500, watchedAt: now))
        let stale = try await db.saveWatchHistory(history(id, media: movie, progress: 700, watchedAt: now.addingTimeInterval(-1)))
        #expect(stale.progress == 500)
        let rewind = try await db.saveWatchHistory(history(id, media: movie, progress: 40, watchedAt: now.addingTimeInterval(1)))
        #expect(rewind.progress == 40)
        #expect(try await db.fetchMoviePlaybackCheckpoint(mediaID: movie)?.progress == 40)
    }

    private func fixture() async throws -> DatabaseManager {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        try await db.saveMediaItem(item(id: movie, type: .movie, title: "Fixture Film"))
        return db
    }

    private func item(id: String, type: MediaType, title: String) -> MediaItem {
        MediaItem(id: id, type: type, title: title, posterPath: "/fixture.jpg", genres: [], lastFetched: now)
    }

    private func history(_ id: String, media: String, episode: String? = nil, progress: Double,
                         watchedAt: Date, complete: Bool = false) -> WatchHistory {
        WatchHistory(id: id, mediaId: media, episodeId: episode, title: episode == nil ? "Fixture Film" : "Fixture Series",
            progress: progress, duration: complete ? 0 : 2_400, watchedAt: watchedAt, isCompleted: complete)
    }
}
