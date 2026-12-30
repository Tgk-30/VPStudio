import Foundation
import GRDB
import Testing
@testable import VPStudio

@Suite("Library viewing stats")
struct LibraryViewingStatsTests {
    @Test func readsActualHistoryAndCachedRatingGenresWithoutChangingTheHistory() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let now = Date()
        let date = now.addingTimeInterval(-0.1)
        let media = MediaItem(id: "movie-omdb-tt1234567", type: .movie, title: "Fixture", genres: ["Drama", "Science Fiction"], tmdbId: 15)
        try await database.saveMediaItem(media)
        try await database.saveWatchHistory(.init(id: "movie-history", mediaId: media.id, title: media.title, progress: 120, duration: 900,
                                                   watchedAt: date, isCompleted: true))
        try await database.saveWatchHistory(.init(id: "episode-history", mediaId: "fixture-series", episodeId: "s02e03", title: "Episode",
                                                   progress: 40, duration: 300, watchedAt: date, isCompleted: false))
        try await database.saveTasteEvent(.init(mediaId: "movie-tmdb-15", eventType: .rated, feedbackScale: .oneToHundred,
                                                feedbackValue: 76, createdAt: date))
        let before = try await database.fetchWatchHistory()
        let stats = try await database.fetchLibraryViewingStats(now: now)
        #expect(stats.estimatedSeconds == 940)
        #expect(stats.entryCount == 2 && stats.completedCount == 1 && stats.completionRate == 0.5)
        #expect(!stats.isHistoryLimited && stats.activeDays == 1)
        #expect(stats.topGenres.map(\.name) == ["Drama", "Science Fiction"])
        #expect(try await database.fetchWatchHistory() == before)

        _ = try await database.deleteTasteRatings(mediaId: media.id)
        let afterRemoval = try await database.fetchLibraryViewingStats()
        #expect(afterRemoval.topGenres.isEmpty)
        #expect(afterRemoval.estimatedSeconds == stats.estimatedSeconds)
    }

    @Test func streakUsesLocalDaysAcrossDaylightSavingAndDoesNotCountTomorrow() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Halifax"))
        let now = try date(9, hour: 0, minute: 15, calendar: calendar)
        let activity = try [date(7, calendar: calendar), date(8, calendar: calendar), date(8, hour: 23, calendar: calendar),
                            date(10, calendar: calendar)].map {
            LibraryViewingStats.Activity(progress: 10, duration: 500, watchedAt: $0, isCompleted: false)
        }
        let yesterday = stats(activity, now: now, calendar: calendar)
        #expect(yesterday.streakDays == 2 && yesterday.activeDays == 2 && !yesterday.watchedToday)
        let today = stats(activity + [.init(progress: 5, duration: nil, watchedAt: now, isCompleted: false)],
                          now: now, calendar: calendar)
        #expect(today.streakDays == 3 && today.activeDays == 3 && today.watchedToday)
        let afterGap = try date(9, calendar: calendar)
        let noToday = stats(activity, now: afterGap.addingTimeInterval(48 * 3_600), calendar: calendar)
        #expect(noToday.streakDays == 1)
        #expect(!noToday.watchedToday)
    }

    @Test func sampleIsBoundedStableAndReadsNoPlaybackLocators() throws {
        let queue = try DatabaseQueue()
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        let activity = try queue.write { db in
            try db.execute(sql: """
                CREATE TABLE watch_history (
                    id TEXT PRIMARY KEY, progress DOUBLE, duration DOUBLE, watchedAt DATETIME, isCompleted BOOLEAN,
                    isSiblingEpisodeMark BOOLEAN
                )
                """)
            for index in 0...LibraryViewingStats.entryLimit {
                try db.execute(sql: "INSERT INTO watch_history VALUES (?, ?, ?, ?, 0, NULL)",
                               arguments: [String(format: "%04d", index), index + 1, 5_000, now])
            }
            return try LibraryViewingStats.readActivity(in: db)
        }
        #expect(activity.count == 501 && activity.first?.progress == 501 && activity.last?.progress == 1)
        let summary = stats(activity, now: now, calendar: .current)
        #expect(summary.entryCount == 500 && summary.isHistoryLimited)
        #expect(summary.estimatedSeconds == Double((2 + 501) * 500 / 2))
        #expect(summary.streakDays == 1)
    }

    @Test func badTimesDoNotCreatePlayingTimeOrInventAnActivityDay() throws {
        let queue = try DatabaseQueue()
        let now = Date()
        let records = try queue.write { db in
            try db.execute(sql: """
                CREATE TABLE watch_history (
                    id TEXT PRIMARY KEY, progress DOUBLE, duration DOUBLE, watchedAt DATETIME, isCompleted BOOLEAN,
                    isSiblingEpisodeMark BOOLEAN
                );
                INSERT INTO watch_history VALUES ('a', 9e300, NULL, 'not a date', 0, NULL);
                INSERT INTO watch_history VALUES ('b', -720, -60, 'bad', 0, NULL);
                INSERT INTO watch_history VALUES ('c', 300, NULL, 'bad', 1, NULL);
                INSERT INTO watch_history VALUES ('d', 300, 100, 'bad', 0, NULL);
                """)
            return try LibraryViewingStats.readActivity(in: db)
        }
        let summary = stats(records, now: now, calendar: .current)
        #expect(summary.estimatedSeconds == 400)
        #expect(summary.activeDays == 0 && summary.streakDays == 0 && !summary.watchedToday)
        #expect(summary.completedCount == 1 && summary.completionRate == 0.25)
    }

    @Test func countsEachGenreOnceAndLatestRatingWinsAcrossTypedAliases() {
        let movie = MediaItem(id: "movie-omdb-tt1234567", type: .movie, title: "A", genres: ["Drama", " drama ", "History"], tmdbId: 15)
        let movieStub = MediaItem(id: "movie-tmdb-15", type: .movie, title: "A", genres: ["Drama"], tmdbId: 15)
        let series = MediaItem(id: "series-tmdb-15", type: .series, title: "B", genres: ["Drama", "Mystery"], tmdbId: 15)
        let other = MediaItem(id: "liked", type: .movie, title: "C", genres: [" drama ", " DRAMA ", " ", "Action", "Comedy", "Family", "Adventure"])
        let ratings: [LibraryViewingStats.RatingChange] = [
            .init(mediaID: movieStub.id, isPositive: false),
            .init(mediaID: series.id, isPositive: true),
            .init(mediaID: movie.id, isPositive: true),
            .init(mediaID: other.id, isPositive: true),
            .init(mediaID: "no-genre-metadata", isPositive: true),
        ]
        let summary = LibraryViewingStats.summarize(activity: [], ratingChanges: ratings,
            mediaByID: [movie.id: movie, movieStub.id: movieStub, series.id: series, other.id: other], now: .now, calendar: .current)
        #expect(summary.topGenres.map(\.name) == ["Drama", "Action", "Adventure", "Comedy", "Family"])
        #expect(summary.topGenres.map(\.count) == [2, 1, 1, 1, 1])
        #expect(summary.entryCount == 0 && summary.completionRate == 0)
    }

    @Test func ratingProjectionDistinguishesRemovalsScalesLegacyAndCorruptMetadata() throws {
        let queue = try DatabaseQueue()
        let output = try queue.write { db in
            try db.execute(sql: """
                CREATE TABLE taste_events (
                    id TEXT PRIMARY KEY, userId TEXT, mediaId TEXT, eventType TEXT, feedbackScale TEXT,
                    feedbackValue DOUBLE, signalStrength DOUBLE, metadata BLOB, createdAt DATETIME
                );
                INSERT INTO taste_events VALUES
                    ('r01','default','movie','rated','like_dislike',1,1,NULL,'2026-01-01'),
                    ('r02','default','movie','removed',NULL,NULL,0,CAST('{"sync_tombstone":"rating"}' AS BLOB),'2026-01-02'),
                    ('r03','default','watchlist','removed',NULL,NULL,0,CAST('{"sync_tombstone":"watchlist"}' AS BLOB),'2026-01-02'),
                    ('r04','default','malformed','removed',NULL,NULL,0,x'80','2026-01-03'),
                    ('r05','default','browsed','browsed',NULL,NULL,1,NULL,'2026-01-03'),
                    ('r06','someone','other user','rated','one_to_ten',10,1,NULL,'2026-01-03'),
                    ('r07','default','nine','rated','one_to_ten',9,0,NULL,'2026-01-03'),
                    ('r08','default','sixty','rated','one_to_hundred',60,1,NULL,'2026-01-03'),
                    ('r09','default','bad numeric','rated','one_to_ten',-500,1,NULL,'2026-01-03'),
                    ('r10','default','unknown scale','rated','not-a-scale',1,1,NULL,'2026-01-03'),
                    ('r11','default','legacy signal','rated',NULL,NULL,0.9,NULL,'2026-01-03'),
                    ('r12','default',' ','rated','one_to_ten',9,1,NULL,'2026-01-03');
                """)
            return try LibraryViewingStats.readRatingChanges(in: db)
        }
        #expect(output.map(\.mediaID) == ["legacy signal", "unknown scale", "bad numeric", "sixty", "nine", "movie", "movie"])
        #expect(output.map(\.isPositive) == [true, false, false, false, true, false, true])
    }

    private func stats(_ activity: [LibraryViewingStats.Activity], now: Date, calendar: Calendar) -> LibraryViewingStats {
        LibraryViewingStats.summarize(activity: activity, ratingChanges: [], mediaByID: [:], now: now, calendar: calendar)
    }

    private func date(_ day: Int, hour: Int = 12, minute: Int = 0, calendar: Calendar) throws -> Date {
        try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: day, hour: hour, minute: minute)))
    }
}
