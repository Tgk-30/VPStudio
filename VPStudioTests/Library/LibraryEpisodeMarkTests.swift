import Foundation
import GRDB
import Testing
@testable import VPStudio

@Suite("Library after episode edits")
struct LibraryEpisodeMarkTests {
    private let series = "series-tmdb-420"
    private let day = Date(timeIntervalSince1970: 1_750_000_000)
    private let query = LibraryTextFilter.Query("")

    private func fixture(cached: Bool = true) async throws -> DatabaseManager {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        if cached { try await db.saveMediaItem(MediaItem(id: series, type: .series, title: "Orbit")) }
        let playing = Episode(id: "420-s2e6", mediaId: series, seasonNumber: 2, episodeNumber: 6,
                              title: "Second Signal", stillPath: "/signal.jpg")
        try await db.saveWatchHistory(.init(id: "saved", mediaId: series, episodeId: playing.id, title: "Orbit",
            progress: 327, duration: 1200, watchedAt: day, isCompleted: false), catalogEpisode: playing)
        return db
    }

    private func mark(_ count: Int, in db: DatabaseManager) async throws {
        let edits = (1...count).map { n in
            let episode = Episode(id: "420-s1e\(n)", mediaId: series, seasonNumber: 1, episodeNumber: n, title: "Part \(n)")
            return WatchEpisodeCompletion(episodeId: episode.id, title: "Orbit", catalogEpisode: episode)
        }
        try await db.markEpisodesWatched(mediaId: series, episodes: edits, reviewedAt: day.addingTimeInterval(86400))
    }

    @Test(arguments: [1, 47, 48, 64, 95, 120, 143], [true, false])
    func seasonEditsKeepResumeOnTheFirstPageAndEveryEpisodeReachable(count: Int, cached: Bool) async throws {
        let db = try await fixture(cached: cached)
        try await mark(count, in: db)
        let first = try await db.libraryHistoryReturn(matching: query, count: 48, restoring: nil)
        let saved = try #require(first.presentation.unfinished.first)
        #expect(first.rows.count == min(48, count + 1))
        #expect(first.presentation.unfinished.count == 1)
        #expect(saved.history.id == "saved" && saved.preview.episodeTitle == "Second Signal" && saved.resume == 327)
        #expect(first.presentation.recent.allSatisfy { $0.status == "Marked as watched" && $0.resume == nil })
        var page = first
        while page.hasMore {
            let prior = page.rows.count
            page = try await db.extendLibraryHistory(page, matching: query)
            try #require(page.rows.count > prior && page.rows.count <= count + 1)
        }
        let history = try await db.fetchWatchHistory(limit: count + 2)
        #expect(page.presentation.recent.map(\.history.id) == history.filter(\.isCompleted).map(\.id))
        #expect(Set(page.rows.map(\.id)).count == count + 1 && page.rows.count == count + 1)
        try await db.setSetting(key: SettingsKeys.lastSelectedTab, value: SidebarTab.search.rawValue)
        let returned = try await db.libraryHistoryReturn(matching: query, count: count + 1, restoring: saved.id)
        #expect(returned.presentation.unfinished.map(\.history.id) == ["saved"])
        #expect(returned.presentation.viewportRevision == page.presentation.viewportRevision)
    }

    @Test func longRunningShowsKeepAllEpisodeDigitsInHistorySearchAndLabels() async throws {
        let db = try await fixture()
        let numbers = [100, 1000, 1001, 10_000]
        for number in numbers {
            let episode = Episode(id: "420-s1e\(number)", mediaId: series, seasonNumber: 1, episodeNumber: number,
                                  title: "Part \(number)", stillPath: "/scene-\(number).jpg")
            try await db.saveWatchHistory(.init(id: "row-\(number)", mediaId: series, episodeId: episode.id, title: "Orbit",
                progress: 140, duration: 600, watchedAt: day.addingTimeInterval(Double(number)), isCompleted: false),
                catalogEpisode: episode)
        }
        let all = try await db.libraryHistoryReturn(matching: query, count: 48, restoring: nil)
        #expect(all.rows.compactMap(\.preview.episodeNumber) == [10_000, 1001, 1000, 100, 6])
        for number in numbers {
            let label = "S01E\(number)"
            let result = try await db.libraryHistoryReturn(matching: .init("Orbit \(label)", acceptsEpisodeLabels: true),
                                                           count: 48, restoring: nil)
            #expect(result.rows.map(\.history.id) == ["row-\(number)"])
            #expect(result.rows.first?.cachedEpisode?.stillPath == "/scene-\(number).jpg")
            #expect(TraktEpisodeIdentifierPolicy.canonicalID(from: "420-\(label)") == label.lowercased())
        }
        #expect(TraktEpisodeIdentifierPolicy.seasonEpisode(from: "s1e10001") == nil)
        #expect(TraktEpisodeIdentifierPolicy.seasonEpisode(from: "prefixS00E00suffix")?.episode == 0)
    }

    @Test func queryAndSelectionUseOnlyTheActualEpisode() async throws {
        let db = try await fixture()
        try await mark(120, in: db)
        let filtered = try await db.libraryHistoryReturn(matching: .init("Part"), count: 48, restoring: nil)
        #expect(filtered.presentation.unfinished.isEmpty && filtered.presentation.recent.count == 48)
        let episode = try await db.libraryHistoryReturn(matching: .init("Orbit S2E6", acceptsEpisodeLabels: true),
                                                        count: 48, restoring: nil)
        #expect(episode.rows.map(\.history.id) == ["saved"])
        #expect(try await db.fetchTitlePlaybackCheckpoint(mediaID: series, type: .series)?.id == "saved")
        let activity = try await db.fetchLibraryPosterActivity(savedIDs: [series],
            metadata: [series: MediaItem(id: series, type: .series, title: "Orbit")])
        #expect(activity[series]?.status == .inProgress(fraction: 327.0 / 1200))
        #expect(activity[series]?.episode?.coordinate == EpisodePlaybackCoordinate(season: 2, episode: 6))
        #expect(activity[series]?.episode?.summary == "15m left")
    }

    @Test func paginatingPastAnEditRestoresTimelineOrderWithoutMovingTheCursor() async throws {
        let db = try await fixture()
        try await db.saveWatchHistory(.init(id: "movie", mediaId: "movie-tmdb-420", title: "A different story",
            progress: 190, duration: 600, watchedAt: day.addingTimeInterval(10), isCompleted: false))
        try await mark(60, in: db)
        let first = try await db.libraryHistoryReturn(matching: query, count: 48, restoring: nil)
        let saved = try #require(first.presentation.unfinished.first)
        #expect(saved.history.id == "saved")
        let second = try await db.extendLibraryHistory(first, matching: query)
        #expect(second.presentation.unfinished.map(\.history.id) == ["movie", "saved"])
        #expect(second.rows.count == 62 && !second.hasMore)
        let movie = try #require(second.presentation.unfinished.first)
        #expect(second.presentation.firstVisible([saved.id, movie.id]) == movie.id)
        #expect(first.presentation.firstVisible([movie.id, saved.id]) == saved.id)
    }

    @Test func markingTheCurrentEpisodeDoesNotPromoteAnOlderSaveOrCountAsWatchingToday() async throws {
        let db = try await fixture()
        try await db.saveWatchHistory(.init(id: "old", mediaId: series, episodeId: "420-s2e4", title: "Orbit",
            progress: 69, duration: 1200, watchedAt: day.addingTimeInterval(-10), isCompleted: false))
        try await mark(501, in: db)
        let today = day.addingTimeInterval(86400)
        let stats = try await db.fetchLibraryViewingStats(now: today)
        #expect(stats.entryCount == 2 && stats.estimatedSeconds == 396 && stats.completedCount == 0)
        #expect(!stats.watchedToday && !stats.isHistoryLimited)
        let before = try await db.libraryHistoryReturn(matching: query, count: 48, restoring: nil)
        #expect(before.presentation.unfinished.map(\.history.id) == ["saved"])
        try await db.markEpisodeWatched(mediaId: series, episodeId: "420-s2e6", title: "Orbit", reviewedAt: today.addingTimeInterval(10))
        let finished = try await db.libraryHistoryReturn(matching: query, count: 48, restoring: nil)
        #expect(finished.presentation.unfinished.isEmpty)
        let remaining = try await db.fetchLibraryViewingStats(now: today.addingTimeInterval(20))
        #expect(remaining.entryCount == 1 && remaining.estimatedSeconds == 69 && !remaining.watchedToday)
        #expect(try await db.fetchTitlePlaybackCheckpoint(mediaID: series, type: .series)?.isCompleted == true)
    }

    @Test func anAliasedPosterKeepsTheCurrentEpisodeAcrossAnEditAndABriefStart() async throws {
        let db = try await fixture()
        try await mark(1, in: db)
        try await db.saveWatchHistory(.init(id: "brief", mediaId: series, episodeId: "420-s2e9", title: "Orbit",
            progress: 0.25, duration: 1200, watchedAt: day.addingTimeInterval(86420), isCompleted: false))
        let poster = MediaItem(id: "series-omdb-tt1234567", type: .series, title: "Orbit", tmdbId: 420)
        let movie = MediaItem(id: "movie-tmdb-420", type: .movie, title: "Orbit")
        let activity = try await db.fetchLibraryPosterActivity(savedIDs: [poster.id, movie.id],
            metadata: [poster.id: poster, movie.id: movie])
        #expect(activity.mapValues(\.status) == [poster.id: .inProgress(fraction: 327.0 / 1200)])
        let episode = try #require(activity[poster.id]?.episode)
        #expect(episode.savedID == poster.id && episode.episodeID == "420-s2e6")
    }
}
