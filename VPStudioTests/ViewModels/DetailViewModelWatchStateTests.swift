import Foundation
import Testing
@testable import VPStudio

@Suite(.serialized)
struct DetailViewModelWatchStateTests {
    struct StateExpectation: Sendable {
        let state: DetailWatchStatusState
        let label: String
        let toggleButtonTitle: String?
        let isWatched: Bool
    }

    @Test(arguments: [
        StateExpectation(state: .watched, label: "Watched", toggleButtonTitle: "Mark Unwatched", isWatched: true),
        StateExpectation(state: .inProgress, label: "In Progress", toggleButtonTitle: "Mark Watched", isWatched: false),
        StateExpectation(state: .notWatched, label: "Not watched", toggleButtonTitle: "Mark Watched", isWatched: false),
        StateExpectation(state: .selectionRequired, label: "Select an episode", toggleButtonTitle: nil, isWatched: false),
    ])
    func watchStatusStateExposesExpectedPresentation(data: StateExpectation) {
        #expect(data.state.label == data.label)
        #expect(data.state.toggleButtonTitle == data.toggleButtonTitle)
        #expect(data.state.isWatched == data.isWatched)
    }

    @Test
    @MainActor
    func currentWatchStatusStateFallsBackToPreviewContextWhenDetailNotLoaded() throws {
        let viewModel = try makeViewModel()
        viewModel.setPreviewContext(MediaPreview(id: "series-preview", type: .series, title: "Preview"))

        #expect(viewModel.currentWatchStatusState == .selectionRequired)
    }

    @Test
    @MainActor
    func currentWatchStatusStateForSeriesReflectsEpisodeCompletion() throws {
        let viewModel = try makeViewModel()
        let episode = Episode(
            id: "ep-1-2",
            mediaId: "series-1",
            seasonNumber: 1,
            episodeNumber: 2,
            title: "Episode 2",
            overview: nil,
            airDate: nil,
            stillPath: nil,
            runtime: nil
        )

        viewModel.mediaItem = MediaItem(id: "series-1", type: .series, title: "Series")
        viewModel.selectedEpisode = episode
        viewModel.episodeWatchStates[episode.id] = WatchHistory(
            id: "history-1",
            mediaId: "series-1",
            episodeId: episode.id,
            title: episode.title ?? "Episode 2",
            progress: 2400,
            duration: 2400,
            watchedAt: Date(),
            isCompleted: true
        )

        #expect(viewModel.currentWatchStatusState == .watched)

        viewModel.episodeWatchStates[episode.id]?.isCompleted = false
        #expect(viewModel.currentWatchStatusState == .notWatched)
    }

    @Test
    @MainActor
    func currentWatchStatusStateForMovieDistinguishesCompletedProgressAndThreshold() throws {
        let viewModel = try makeViewModel()
        viewModel.mediaItem = MediaItem(id: "movie-1", type: .movie, title: "Movie")

        #expect(viewModel.currentWatchStatusState == .notWatched)

        viewModel.watchHistory = WatchHistory(
            id: "history-2",
            mediaId: "movie-1",
            title: "Movie",
            progress: 30,
            duration: 100,
            watchedAt: Date(),
            isCompleted: false
        )
        #expect(viewModel.currentWatchStatusState == .inProgress)

        // Journey J75: three seconds in, the main button says Play (too short to resume),
        // so the status doesn't say In Progress.
        viewModel.watchHistory = WatchHistory(id: "history-quick", mediaId: "movie-1", title: "Movie",
                                              progress: 3, duration: 100, watchedAt: Date(), isCompleted: false)
        #expect(WatchProgressResumePolicy.resumeTime(for: viewModel.watchHistory) == nil)
        #expect(viewModel.currentWatchStatusState == .notWatched)

        // Ninety seconds into a two-hour film: Resume is offered, so it is in progress.
        viewModel.watchHistory = WatchHistory(id: "history-long", mediaId: "movie-1", title: "Movie",
                                              progress: 90, duration: 7200, watchedAt: Date(), isCompleted: false)
        #expect(WatchProgressResumePolicy.resumeTime(for: viewModel.watchHistory) == 90)
        #expect(viewModel.currentWatchStatusState == .inProgress)

        viewModel.watchHistory = WatchHistory(
            id: "history-3",
            mediaId: "movie-1",
            title: "Movie",
            progress: 2,
            duration: 100,
            watchedAt: Date(),
            isCompleted: false
        )
        #expect(viewModel.currentWatchStatusState == .notWatched)

        viewModel.watchHistory = WatchHistory(
            id: "history-4",
            mediaId: "movie-1",
            title: "Movie",
            progress: 100,
            duration: 100,
            watchedAt: Date(),
            isCompleted: true
        )
        #expect(viewModel.currentWatchStatusState == .watched)
    }

    @MainActor
    @Test(arguments: [0.0, 14.99, 15.0, 39.5, 114.0, 120.0, .nan])
    func primaryMovieResumeUsesThePlayersActualCheckpointPolicy(progress: Double) throws {
        let viewModel = try makeViewModel()
        viewModel.mediaItem = MediaItem(id: "movie-resume", type: .movie, title: "Movie")
        let history = WatchHistory(id: "resume", mediaId: "movie-resume", title: "Movie",
                                   progress: progress, duration: 120, watchedAt: Date(), isCompleted: false)
        viewModel.watchHistory = history
        #expect(viewModel.primaryPlaybackResumeTime == WatchProgressResumePolicy.resumeTime(for: history))
    }

    @Test @MainActor func primaryResumeNeverUsesAnotherTitleOrAnEpisodeForAMovie() throws {
        let viewModel = try makeViewModel()
        viewModel.mediaItem = MediaItem(id: "movie-resume", type: .movie, title: "Movie")
        viewModel.watchHistory = WatchHistory(id: "other", mediaId: "other-movie", title: "Other",
                                             progress: 39.5, duration: 120, watchedAt: Date(), isCompleted: false)
        #expect(viewModel.primaryPlaybackResumeTime == nil)
        viewModel.watchHistory = WatchHistory(id: "episode", mediaId: "movie-resume", episodeId: "s1e2", title: "Episode",
                                             progress: 39.5, duration: 120, watchedAt: Date(), isCompleted: false)
        #expect(viewModel.primaryPlaybackResumeTime == nil)
    }

    @Test @MainActor func primarySeriesResumeUsesRealUnfinishedHistoryForTheSelectedEpisode() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let viewModel = try makeViewModel(database: database)
        viewModel.mediaItem = MediaItem(id: "series-resume", type: .series, title: "Series")
        let first = Episode(id: "first", mediaId: "series-resume", seasonNumber: 2, episodeNumber: 3,
                            title: "First", overview: nil, airDate: nil, stillPath: nil, runtime: nil)
        let other = Episode(id: "other", mediaId: "series-resume", seasonNumber: 2, episodeNumber: 4,
                            title: "Other", overview: nil, airDate: nil, stillPath: nil, runtime: nil)
        let history = WatchHistory(id: "episode-resume", mediaId: "series-resume", episodeId: "s02e03",
                                   title: "First", progress: 39.5, duration: 120, watchedAt: Date(), isCompleted: false)
        viewModel.episodes = [first, other]
        try await database.saveWatchHistory(history)
        await viewModel.loadEpisodeWatchStates()
        #expect(viewModel.primaryPlaybackResumeTime == nil)
        viewModel.selectedEpisode = other
        #expect(viewModel.primaryPlaybackResumeTime == nil)
        viewModel.selectedEpisode = first
        #expect(viewModel.primaryPlaybackResumeTime == 39.5)
        #expect(viewModel.currentWatchStatusState == .inProgress)
        #expect(viewModel.episodeWatchStates.isEmpty)
        try await database.markEpisodeWatched(mediaId: "series-resume", episodeId: first.id, title: "First")
        await viewModel.loadEpisodeWatchStates()
        #expect(viewModel.primaryPlaybackResumeTime == nil)
        #expect(viewModel.currentWatchStatusState == .watched)
    }

    @Test @MainActor func clearingAMovieWatchedMarkKeepsTheExactRewatchAndOtherTitle() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let viewModel = try makeViewModel(database: database)
        let movie = MediaItem(id: "movie-tmdb-717", type: .movie, title: "A movie")
        let earlier = Date().addingTimeInterval(-300)
        let movieMark = WatchHistory(id: "old-movie-watch", mediaId: movie.id, title: movie.title,
                                     progress: 6000, duration: 6000, watchedAt: earlier, isCompleted: true)
        let seriesMark = WatchHistory(id: "unrelated-series-mark", mediaId: "series-tmdb-717", title: "A show",
                                      progress: 1, duration: 1, watchedAt: earlier, isCompleted: true)
        try await database.saveWatchHistory(movieMark)
        try await database.saveWatchHistory(seriesMark)
        try await database.saveWatchHistory(WatchHistory(id: "new-movie-play", mediaId: movie.id,
            title: movie.title, progress: 142.25, duration: 6000, watchedAt: earlier.addingTimeInterval(60),
            isCompleted: false))
        let rewatch = try #require(await database.fetchMoviePlaybackCheckpoint(mediaID: movie.id))
        #expect(rewatch.id == "new-movie-play")
        viewModel.mediaItem = movie
        await viewModel.reloadWatchHistoryState()
        #expect(viewModel.currentWatchStatusState == .inProgress)
        #expect(viewModel.currentWatchMarkIsSet)
        #expect(viewModel.primaryPlaybackResumeTime == 142.25)

        await viewModel.toggleCurrentWatchState()
        #expect(!viewModel.currentWatchMarkIsSet)
        #expect(viewModel.primaryPlaybackResumeTime == 142.25)
        #expect(viewModel.watchHistory == rewatch)
        #expect(try await database.fetchWatchHistory(mediaId: seriesMark.mediaId)?.id == seriesMark.id)
        #expect(try await database.fetchCompletedWatchHistory().map(\.id) == [seriesMark.id])
    }

    struct MovieViewings: Sendable, CustomTestStringConvertible {
        let testDescription: String
        /// Seconds reached in each viewing of a 6,000-second film, oldest first.
        let reached: [Double]
        let state: DetailWatchStatusState
        let hasMark: Bool
        let mainButton: String
    }

    /// The status and the action beside it read the same facts. Restarting a
    /// watched film for a few seconds does not unwatch it.
    @Test(arguments: [
        MovieViewings(testDescription: "never opened", reached: [], state: .notWatched, hasMark: false, mainButton: "Play"),
        MovieViewings(testDescription: "watched, untouched since", reached: [6_000], state: .watched, hasMark: true,
                      mainButton: "Play Again"),
        MovieViewings(testDescription: "watched, restarted briefly", reached: [6_000, 4], state: .watched, hasMark: true,
                      mainButton: "Play Again"),
        MovieViewings(testDescription: "watched, rewatched to the end", reached: [6_000, 6_000], state: .watched, hasMark: true,
                      mainButton: "Play Again"),
        MovieViewings(testDescription: "watched, rewatch under way", reached: [6_000, 900], state: .inProgress, hasMark: true,
                      mainButton: "Resume"),
        MovieViewings(testDescription: "never watched, a few seconds", reached: [4], state: .notWatched, hasMark: false,
                      mainButton: "Play"),
    ])
    @MainActor func theMovieStatusAgreesWithItsActionAndMainButton(_ film: MovieViewings) async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let viewModel = try makeViewModel(database: database)
        let movie = MediaItem(id: "movie-tmdb-719", type: .movie, title: "Movie")
        let first = Date().addingTimeInterval(-3_600)
        for (index, seconds) in film.reached.enumerated() {
            try await database.saveWatchHistory(WatchHistory(id: "viewing-\(index)", mediaId: movie.id, title: movie.title,
                progress: seconds, duration: 6_000, watchedAt: first.addingTimeInterval(Double(index) * 60),
                isCompleted: seconds == 6_000))
        }
        viewModel.mediaItem = movie
        await viewModel.reloadWatchHistoryState()
        func mainButton() -> String {
            SeriesPrimaryPlayPolicy.title(mediaType: .movie, hasSelectedEpisode: false,
                hasResumePoint: viewModel.primaryPlaybackResumeTime != nil,
                isWatched: viewModel.currentWatchStatusState == .watched)
        }
        #expect(viewModel.currentWatchStatusState == film.state)
        #expect(viewModel.currentWatchMarkIsSet == film.hasMark)
        #expect(mainButton() == film.mainButton)

        // The action turns exactly that around, and says so afterwards.
        await viewModel.toggleCurrentWatchState()
        #expect(viewModel.currentWatchMarkIsSet == !film.hasMark)
        #expect(viewModel.currentWatchStatusState == (film.hasMark ? (film.state == .inProgress ? .inProgress : .notWatched) : .watched))
    }

    @Test @MainActor func aStaleUnwatchedMovieButtonCannotFinishANewerRewatch() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let viewModel = try makeViewModel(database: database)
        let item = MediaItem(id: "movie-stale-mark", type: .movie, title: "Movie")
        viewModel.mediaItem = item
        await viewModel.reloadWatchHistoryState()
        #expect(!viewModel.currentWatchMarkIsSet)
        let earlier = Date().addingTimeInterval(-120)
        try await database.saveWatchHistory(WatchHistory(id: "completion-in-other-window", mediaId: item.id,
            title: item.title, progress: 6000, duration: 6000, watchedAt: earlier, isCompleted: true))
        try await database.saveWatchHistory(WatchHistory(id: "rewatch-in-other-window", mediaId: item.id,
            title: item.title, progress: 180.5, duration: 6000, watchedAt: earlier.addingTimeInterval(60),
            isCompleted: false))
        let checkpoint = try #require(await database.fetchMoviePlaybackCheckpoint(mediaID: item.id))
        #expect(checkpoint.id == "rewatch-in-other-window")
        await viewModel.toggleCurrentWatchState()
        #expect(viewModel.currentWatchMarkIsSet)
        #expect(viewModel.primaryPlaybackResumeTime == 180.5)
        #expect(viewModel.watchHistory == checkpoint)
        #expect(try await database.fetchCompletedWatchHistory().map(\.id) == ["completion-in-other-window"])
    }

    @Test @MainActor func aFirstManualMovieMarkStillFinishesThatUnfinishedWatch() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let viewModel = try makeViewModel(database: database)
        let item = MediaItem(id: "movie-first-watch", type: .movie, title: "Movie")
        viewModel.mediaItem = item
        try await database.saveWatchHistory(WatchHistory(id: "first-watch", mediaId: item.id, title: item.title,
            progress: 180.5, duration: 6000, watchedAt: Date().addingTimeInterval(-20), isCompleted: false))
        await viewModel.reloadWatchHistoryState()
        #expect(viewModel.primaryPlaybackResumeTime == 180.5)
        await viewModel.toggleCurrentWatchState()
        #expect(viewModel.currentWatchMarkIsSet)
        #expect(viewModel.currentWatchStatusState == .watched)
        #expect(viewModel.primaryPlaybackResumeTime == nil)
        await viewModel.toggleCurrentWatchState()
        #expect(viewModel.currentWatchStatusState == .notWatched)
        #expect(viewModel.watchHistory == nil)
    }

    @Test func clearingAMovieMarkDoesNotEraseACompletionFromAfterTheTap() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let mediaID = "movie-tmdb-718"
        let reviewedAt = Date().addingTimeInterval(-20)
        let old = WatchHistory(id: "previous-viewing", mediaId: mediaID, title: "Same movie",
            progress: 6000, duration: 6000, watchedAt: reviewedAt.addingTimeInterval(-60), isCompleted: true)
        let new = WatchHistory(id: "newer-viewing", mediaId: mediaID, title: "Same movie",
            progress: 6000, duration: 6000, watchedAt: reviewedAt.addingTimeInterval(10), isCompleted: true)
        try await database.saveWatchHistory(old)
        try await database.saveWatchHistory(new)
        let cleared = try await database.setMovieWatchMark(mediaID: mediaID, title: new.title, marked: false, at: reviewedAt)
        #expect(cleared)
        #expect(try await database.fetchCompletedWatchHistory().map(\.id) == [new.id])
        let state = try await database.fetchMovieWatchState(mediaID: mediaID)
        #expect(state.hasMark && state.history?.id == new.id)
    }

    @MainActor
    private func makeViewModel(database: DatabaseManager? = nil) throws -> DetailViewModel {
        let database = try database ?? DatabaseManager(inMemoryNamed: "detail-watch-state-\(UUID().uuidString)")
        let appState = AppState(database: database, secretStore: TestSecretStore())
        return DetailViewModel(
            appState: appState,
            metadataProviderFactory: { _ in StubMetadataProvider() },
            indexerManager: StubIndexerManager(),
            debridManager: StubDebridManager(),
            downloadManager: StubDownloadManager()
        )
    }
}
