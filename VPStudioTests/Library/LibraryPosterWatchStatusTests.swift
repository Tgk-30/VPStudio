import Foundation
import GRDB
import SwiftUI
import Testing
@testable import VPStudio

@Suite("Saved title poster watch status")
struct LibraryPosterWatchStatusTests {
    @Test func aliasesResolveWithinMediaTypeAndNeverAcceptABareTMDBHistoryFromAnotherTitle() throws {
        let movie = MediaItem(id: "movie-omdb-tt1234001", type: .movie, title: "Film", tmdbId: 42)
        let series = MediaItem(id: "series-omdb-tt1234002", type: .series, title: "Show", tmdbId: 42)
        let db = try makeDatabase()
        try db.write { db in
            try history("older-movie", "movie-tmdb-42", progress: 44, at: 1).insert(db)
            try history("newer-movie", "imdb-tt1234001", progress: 100, at: 2, completed: true).insert(db)
            try history("episode", "series-tmdb-42", episode: "s2e3", progress: 42, at: 3).insert(db)
            try history("ambiguous", "tmdb-42", progress: 91, at: 4).insert(db)
            try history("movie-wrong-kind", "movie-tmdb-42", episode: "s2e3", progress: 19, at: 5).insert(db)
            try history("series-wrong-kind", series.id, progress: 97, at: 6).insert(db)
        }
        let statuses = try db.read { db in
            try LibraryPosterWatchRead.fetch(in: db, savedIDs: [movie.id, series.id, "series-imdb-tt1234001"],
                                             metadata: [movie.id: movie, series.id: series, "series-imdb-tt1234001": movie])
        }
        #expect(statuses.mapValues(\.status) == [movie.id: .watched(isEpisode: false), series.id: .inProgress(fraction: 0.42)])
        #expect(statuses[movie.id]?.episode == nil)
        #expect(statuses[series.id]?.episode?.coordinate == EpisodePlaybackCoordinate(season: 2, episode: 3))
    }

    @Test func olderSavedProgressSurvivesTheGlobalHistoryCapAndMultipleParameterBatches() throws {
        let db = try makeDatabase()
        let metadata = Dictionary(uniqueKeysWithValues: (0..<140).map { index in
            let id = "movie-omdb-tt\(2_000_000 + index)"
            return (id, MediaItem(id: id, type: .movie, title: "Film \(index)"))
        })
        let wanted = "movie-omdb-tt2000139"
        try db.write { db in
            try history("old-but-saved", wanted, progress: 40, at: 0).insert(db)
            for i in 0..<330 {
                try history("other-\(i)", "movie-other", progress: 80, at: TimeInterval(i + 1)).insert(db)
            }
        }
        let fetched = try db.read { db in
            let latest = try LibraryPosterWatchRead.fetch(in: db, savedIDs: Array(metadata.keys) + [wanted], metadata: metadata)
            return (latest, try WatchHistory.fetchCount(db))
        }
        #expect(fetched.0.mapValues(\.status) == [wanted: .inProgress(fraction: 0.4)])
        #expect(fetched.1 == 331)
    }

    @Test func aLargeMixedShelfReadsHistoryOnceAndRechecksItOnReturn() throws {
        let db = try makeDatabase()
        var metadata = Dictionary(uniqueKeysWithValues: (0..<2_500).map { index in
            let id = "movie-omdb-tt\(9_900_000 + index)"
            return (id, MediaItem(id: id, type: .movie, title: "Film \(index)"))
        })
        let movie = "movie-omdb-tt9902499"
        let series = "series-omdb-tt9902499"
        metadata[series] = MediaItem(id: series, type: .series, title: "Show")
        let ids = Array(metadata.keys) + [movie, series]
        try db.write { db in
            try history("movie", "tt9902499", progress: 40, at: 1).insert(db)
            try history("episode", "tt9902499", episode: "s1e3", progress: 55, at: 2).insert(db)
        }
        func read() throws -> [String: String] {
            try db.read { db in
                var reads = 0
                db.trace { if $0.description.contains("SELECT") { reads += 1 } }
                defer { db.trace() }
                let latest = try LibraryPosterWatchRead.latestRecords(in: db, savedIDs: ids, metadata: metadata)
                #expect(reads == 1)
                return latest.mapValues(\.id)
            }
        }
        let initial = try read()
        #expect(initial == [movie: "movie", series: "episode"])
        try db.write { db in
            try history("newer", movie, progress: 70, at: 3).insert(db)
        }
        let refreshed = try read()
        #expect(refreshed == [movie: "newer", series: "episode"])
    }

    @Test func latestRestartReplacesWatchedAndAnEpisodeNeverMarksTheWholeSeriesWatched() throws {
        let db = try makeDatabase()
        let movie = MediaItem(id: "movie-omdb-tt1234101", type: .movie, title: "Restarted")
        let series = MediaItem(id: "series-omdb-tt1234102", type: .series, title: "Series")
        let metadata = [movie.id: movie, series.id: series]
        try db.write { db in
            try history("a-completed", movie.id, progress: 100, at: 1, completed: true).insert(db)
            try history("b-restart", "tt1234101", progress: 0, at: 1).insert(db)
            try history("season-one", series.id, episode: "s1e2", progress: 51, at: 2).insert(db)
            try history("season-two", series.id, episode: "s2e2", progress: 100, at: 3, completed: true).insert(db)
        }
        let states = try db.read { db in
            try LibraryPosterWatchRead.fetch(in: db, savedIDs: Array(metadata.keys), metadata: metadata)
        }
        #expect(states[movie.id] == nil)
        #expect(states[series.id]?.status == .watched(isEpisode: true))
        #expect(states[series.id]?.status.label == "Episode watched")
        #expect(states[series.id]?.episode?.episodeID == "s2e2")
        #expect(states[series.id]?.episode?.summary == "Watched")
    }

    @Test func unknownDurationDoesNotInventAPercentageAndTinyProgressIsNotAResume() {
        let unknown = history("unknown", "saved", progress: 75, duration: 0)
        let beforeResume = history("too-short", "saved", progress: 14)
        let progress = LibraryPosterWatchStatus.latest(for: unknown, type: .movie)
        #expect(progress == .inProgress(fraction: nil))
        #expect(progress?.label == "In progress" && progress?.fraction == nil)
        #expect(LibraryPosterWatchStatus.latest(for: beforeResume, type: .movie) == nil)
        #expect(LibraryPosterWatchStatus.inProgress(fraction: 0.42).label == "42% watched")
    }

    @Test func savedSeriesUsesItsOwnEpisodeClockAndOnlyDirectsItsOwnGuide() throws {
        let row = WatchHistory(id: "clock", mediaId: "series-tmdb-420", episodeId: "420-s2e6", title: "Orbit",
            progress: 3_360, duration: 3_600, watchedAt: Date(), isCompleted: false, episodeInterval: 3_300..<3_600)
        let activity = try #require(LibraryPosterActivity(savedID: row.mediaId, history: row, type: .series, cachedEpisode: nil))
        #expect(activity.status.fraction == 0.2)
        let episode = try #require(activity.episode)
        #expect(episode.summary == "4m left")
        var title = MediaPreview(id: row.mediaId, type: .series, title: row.title, year: 2026, tmdbId: 420)
        let destination = try #require(episode.destination(for: title))
        #expect(destination.episodeId == row.episodeId && destination.seasonNumber == 2 && destination.episodeNumber == 6)
        #expect(destination.id == row.mediaId && destination.tmdbId == 420 && destination.year == 2026)
        #expect(title.episodeId == nil && title.seasonNumber == nil)
        title.type = .movie
        #expect(episode.destination(for: title) == nil)
        title.type = .series
        title.id = "series-tmdb-421"
        #expect(episode.destination(for: title) == nil)
    }

    @Test func unknownRuntimeSpecialsAndVeryLongSeriesDoNotTruncateOrGuess() throws {
        let special = history("a", "series", episode: "s0e2", progress: 1, duration: 0)
        let long = history("b", "series", episode: "s01e10000", progress: 81)
        let ambiguous = history("c", "series", episode: "Film.S01E04.1080p", progress: 65)
        func activity(_ record: WatchHistory) -> LibraryPosterActivity? {
            LibraryPosterActivity(savedID: record.mediaId, history: record, type: .series, cachedEpisode: nil)
        }
        #expect(activity(special)?.episode?.coordinate == EpisodePlaybackCoordinate(season: 0, episode: 2))
        #expect(activity(special)?.episode?.summary == "In progress")
        #expect(activity(long)?.episode?.coordinate.episode == 10_000)
        #expect(activity(long)?.episode?.summary == "Less than a minute left")
        #expect(activity(long)?.episode?.shortSummary == "<1 min left")
        #expect(activity(ambiguous)?.episode == nil && activity(ambiguous)?.status.fraction == 0.65)
    }

    @Test func opaqueEpisodesRequireAConfirmedSeriesMatchInTheSameRead() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let show = MediaItem(id: "series-tmdb-440", type: .series, title: "Orbit")
        let other = MediaItem(id: "series-tmdb-441", type: .series, title: "Another")
        for item in [show, other] { try await db.saveMediaItem(item) }
        let row = history("a", show.id, episode: "opaque", progress: 30, duration: 600)
        try await db.saveWatchHistory(row)
        func read() async throws -> LibraryPosterActivity? {
            try await db.fetchLibraryPosterActivity(savedIDs: [show.id], metadata: [show.id: show])[show.id]
        }
        let unknown = try await read()
        #expect(unknown?.status.fraction == 0.05 && unknown?.episode == nil)
        var entry = Episode(id: "opaque", mediaId: other.id, seasonNumber: 5, episodeNumber: 4)
        try await db.saveEpisodes([entry])
        let foreign = try await read()
        #expect(foreign?.status == unknown?.status && foreign?.episode == nil)
        entry.mediaId = show.id
        try await db.saveEpisodes([entry])
        let matched = try await read()
        #expect(matched?.episode?.coordinate == EpisodePlaybackCoordinate(season: 5, episode: 4))
        #expect(matched?.episode?.summary == "10m left")
    }

    @Test func aFullGridBatchesEpisodeLookupsAndSeriesOwnershipChecks() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appending(path: "saved.sqlite").path
        let manager = try DatabaseManager(path: path)
        try await manager.migrate()
        let queue = try DatabaseQueue(path: path)
        let items = (0..<257).map { index in
            MediaItem(id: "series-tmdb-\(901000 + index)", type: .series, title: "Show \(index)", tmdbId: 901000 + index)
        }
        try await queue.write { db in
            for item in items {
                try item.insert(db)
                let id = item.id + "-opaque"
                try Episode(id: id, mediaId: item.id, seasonNumber: 2, episodeNumber: 6).insert(db)
                try WatchHistory(id: item.id, mediaId: item.id, episodeId: id, title: item.title,
                                 progress: 327, duration: 1200, watchedAt: Date(), isCompleted: false).insert(db)
            }
        }
        let (result, reads) = try await queue.read { db in
            var statements: [String] = []
            db.trace { statements.append($0.description) }
            defer { db.trace() }
            let result = try LibraryPosterWatchRead.fetch(in: db, savedIDs: items.map(\.id),
                metadata: Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) }))
            return (result, statements.filter { $0.contains("SELECT") })
        }
        #expect(result.count == items.count)
        #expect(result.allSatisfy { $0.value.episode?.episodeID == $0.key + "-opaque" })
        #expect(reads.filter { $0.contains("\"episodes\"") }.count == 2)
        #expect(reads.count < 20)
    }

    #if os(visionOS)
    @Test @MainActor func aLateEpisodeReadDoesNotChangeTheSeriesTileHeight() throws {
        let title = MediaPreview(id: "series-tmdb-420", type: .series, title: "Orbit", year: 2026)
        let row = history("earlier", title.id, episode: "420-s2e6", progress: 327, duration: 1200)
        let saved = try #require(LibraryPosterActivity(savedID: title.id, history: row, type: .series, cachedEpisode: nil))
        for (size, text) in [(VPInterfacePosterSize.compact, DynamicTypeSize.large), (.standard, .accessibility5)] {
            let width = size.width(accessibilitySize: text.isAccessibilitySize)
            var heights: [Int] = []
            for activity in [nil, saved] {
                let card = LibraryPosterTile(title: title, activity: activity, isOrganizing: false,
                                             posterSize: size, openGuide: { _ in }) { progress, label in
                    MediaCardView(item: title, progressPercent: progress, posterWidth: width, libraryWatchStatus: label)
                }
                .buttonStyle(.plain)
                .fixedSize()
                .environment(\.dynamicTypeSize, text)
                let image = try #require(ImageRenderer(content: card).cgImage)
                heights.append(image.height)
            }
            #expect(heights[0] == heights[1])
        }
    }
    #endif

    private func history(_ id: String, _ mediaID: String, episode: String? = nil, progress: Double,
                         duration: Double = 100, at: TimeInterval = 0, completed: Bool = false) -> WatchHistory {
        .init(id: id, mediaId: mediaID, episodeId: episode, title: "Fixture", progress: progress,
              duration: duration, watchedAt: Date(timeIntervalSince1970: 1_700_000_000 + at), isCompleted: completed)
    }

    private func makeDatabase() throws -> DatabaseQueue {
        let db = try DatabaseQueue()
        try db.write { db in
            try db.execute(sql: """
                CREATE TABLE watch_history (
                    id TEXT PRIMARY KEY, mediaId TEXT NOT NULL, episodeId TEXT, title TEXT NOT NULL,
                    progress REAL NOT NULL, duration REAL NOT NULL, quality TEXT, debridService TEXT,
                    streamURL TEXT, watchedAt DATETIME NOT NULL, isCompleted INTEGER NOT NULL,
                    lastFrameImagePath TEXT, recoveryContextJSON TEXT, downloadedCopyFingerprint TEXT,
                    episodeStartTime DOUBLE, episodeEndTime DOUBLE, isSiblingEpisodeMark BOOLEAN
                );
                CREATE INDEX idx_watch_history_media_episode_watched_at
                ON watch_history(mediaId, episodeId, watchedAt);
                """)
        }
        return db
    }
}
