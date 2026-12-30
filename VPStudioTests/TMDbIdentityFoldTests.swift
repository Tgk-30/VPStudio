import Testing
import Foundation
import GRDB
@testable import VPStudio

// MARK: - Helpers

private struct FoldLogRecord: Sendable {
    let fromID: String
    let toID: String
    let watchHistoryCount: Int
    let libraryCount: Int
    let tasteCount: Int
    let downloadCount: Int
    let episodeCount: Int
}

private func makeFoldDatabase(_ label: String) async throws -> DatabaseManager {
    let database = try DatabaseManager(inMemoryNamed: "tmdb-fold-\(label)-\(UUID().uuidString)")
    try await database.migrate()
    return database
}

private extension DatabaseManager {
    /// Test-only raw read against the forensic fold log.
    func foldLogRows() async throws -> [FoldLogRecord] {
        try await writeInTransaction { db in
            try Row.fetchAll(db, sql: "SELECT * FROM identity_fold_log ORDER BY id ASC").map { row in
                FoldLogRecord(
                    fromID: row["from_id"],
                    toID: row["to_id"],
                    watchHistoryCount: row["watch_history_count"],
                    libraryCount: row["library_count"],
                    tasteCount: row["taste_count"],
                    downloadCount: row["download_count"],
                    episodeCount: row["episode_count"]
                )
            }
        }
    }

    func rawCount(_ sql: String, _ args: StatementArguments = []) async throws -> Int {
        try await writeInTransaction { db in
            try Int.fetchOne(db, sql: sql, arguments: args) ?? 0
        }
    }
}

// MARK: - Runtime fold: convergence + child rekey + log

@Suite(.serialized)
struct TMDbIdentityFoldRuntimeTests {

    @Test func foldConvergesStubIntoCanonicalRekeyingChildrenAndLogging() async throws {
        let db = try await makeFoldDatabase("converge")
        let canonicalID = "movie-omdb-tt1160419"
        let stubID = "movie-tmdb-438631"
        let now = Date()

        // Canonical row (IMDb-shaped) that just gained a trusted tmdbId.
        try await db.saveMediaItem(MediaItem(
            id: canonicalID, type: .movie, title: "Dune", year: 2021, tmdbId: 438_631, lastFetched: now
        ))

        // Stub row + child references across all five rekeyed tables.
        try await db.writeInTransaction { rawDB in
            try MediaItem(
                id: stubID, type: .movie, title: "Dune", year: 2021,
                posterPath: "/stub-poster.jpg", tmdbId: 438_631, lastFetched: now
            ).save(rawDB)
            try UserLibraryEntry(
                id: "lib-1", mediaId: stubID, folderId: "watchlist-root",
                listType: .watchlist, addedAt: now
            ).save(rawDB)
            try WatchHistory(
                id: "wh-1", mediaId: stubID, title: "Dune",
                progress: 10, duration: 100, watchedAt: now, isCompleted: false
            ).save(rawDB)
            try TasteEvent(
                id: "te-1", mediaId: stubID, eventType: .rated,
                feedbackScale: .oneToTen, feedbackValue: 8, createdAt: now
            ).save(rawDB)
            try Episode(
                id: "ep-1", mediaId: stubID, seasonNumber: 1, episodeNumber: 1, title: "e"
            ).save(rawDB)
            try rawDB.execute(
                sql: """
                INSERT INTO download_tasks (id, mediaId, streamURL, fileName, status, progress, bytesWritten, createdAt, updatedAt)
                VALUES ('dl-1', ?, 'http://x', 'f', 'queued', 0, 0, ?, ?)
                """,
                arguments: [stubID, now, now]
            )
        }

        let folded = try await db.foldTMDbStub(intoCanonicalID: canonicalID, tmdbID: 438_631, type: .movie)
        #expect(folded == 1)

        // Stub cache row gone; canonical still present and merged.
        #expect(try await db.fetchMediaItem(id: stubID) == nil)
        let canonical = try #require(try await db.fetchMediaItem(id: canonicalID))
        #expect(canonical.posterPath == "/stub-poster.jpg")   // fill NULL from stub
        #expect(canonical.tmdbId == 438_631)

        // Every child reference rekeyed to the canonical id.
        #expect(try await db.rawCount("SELECT COUNT(*) FROM user_library WHERE mediaId = ?", [stubID]) == 0)
        #expect(try await db.rawCount("SELECT COUNT(*) FROM user_library WHERE mediaId = ?", [canonicalID]) == 1)
        #expect(try await db.rawCount("SELECT COUNT(*) FROM watch_history WHERE mediaId = ?", [canonicalID]) == 1)
        #expect(try await db.rawCount("SELECT COUNT(*) FROM taste_events WHERE mediaId = ?", [canonicalID]) == 1)
        #expect(try await db.rawCount("SELECT COUNT(*) FROM episodes WHERE mediaId = ?", [canonicalID]) == 1)
        #expect(try await db.rawCount("SELECT COUNT(*) FROM download_tasks WHERE mediaId = ?", [canonicalID]) == 1)

        // Fold log records the correct per-table child counts.
        let logRows = try await db.foldLogRows()
        #expect(logRows.count == 1)
        let logRow = try #require(logRows.first)
        #expect(logRow.fromID == stubID)
        #expect(logRow.toID == canonicalID)
        #expect(logRow.watchHistoryCount == 1)
        #expect(logRow.libraryCount == 1)
        #expect(logRow.tasteCount == 1)
        #expect(logRow.downloadCount == 1)
        #expect(logRow.episodeCount == 1)
    }

    @Test func foldFillsNullFieldsFromStubButNeverCopiesRating() async throws {
        let db = try await makeFoldDatabase("merge")
        let canonicalID = "movie-omdb-tt0000001"

        // Canonical: nil poster, nil imdbRating.
        try await db.saveMediaItem(MediaItem(
            id: canonicalID, type: .movie, title: "Film", year: 2000, imdbRating: nil, tmdbId: 55, lastFetched: Date()
        ))
        // Stub: has poster AND a (TMDb-sourced) rating.
        try await db.writeInTransaction { rawDB in
            try MediaItem(
                id: "movie-tmdb-55", type: .movie, title: "Film", year: 2000,
                posterPath: "/from-stub.jpg", imdbRating: 6.6, tmdbId: 55, lastFetched: Date()
            ).save(rawDB)
        }

        #expect(try await db.foldTMDbStub(intoCanonicalID: canonicalID, tmdbID: 55, type: .movie) == 1)
        let canonical = try #require(try await db.fetchMediaItem(id: canonicalID))
        #expect(canonical.posterPath == "/from-stub.jpg")   // filled from stub
        #expect(canonical.imdbRating == nil)                 // rating NEVER copied from stub
    }

    @Test func foldPreservesNonNullCanonicalFields() async throws {
        let db = try await makeFoldDatabase("canonical-wins")
        let canonicalID = "movie-omdb-tt0000002"
        try await db.saveMediaItem(MediaItem(
            id: canonicalID, type: .movie, title: "Real", year: 2001,
            posterPath: "/canonical.jpg", tmdbId: 77, lastFetched: Date()
        ))
        try await db.writeInTransaction { rawDB in
            try MediaItem(
                id: "movie-tmdb-77", type: .movie, title: "Real", year: 2001,
                posterPath: "/stub.jpg", backdropPath: "/stub-backdrop.jpg", tmdbId: 77, lastFetched: Date()
            ).save(rawDB)
        }
        #expect(try await db.foldTMDbStub(intoCanonicalID: canonicalID, tmdbID: 77, type: .movie) == 1)
        let canonical = try #require(try await db.fetchMediaItem(id: canonicalID))
        #expect(canonical.posterPath == "/canonical.jpg")        // non-null canonical field wins
        #expect(canonical.backdropPath == "/stub-backdrop.jpg")   // null canonical field filled from stub
        #expect(canonical.title == "Real")
    }

    @Test func foldRejectsTypeMismatch() async throws {
        let db = try await makeFoldDatabase("type-mismatch")
        let canonicalID = "series-omdb-tt0000003"
        try await db.saveMediaItem(MediaItem(
            id: canonicalID, type: .series, title: "Show", year: 2010, tmdbId: 99, lastFetched: Date()
        ))
        // Movie stub sharing numeric tmdbId 99 — different namespace.
        try await db.writeInTransaction { rawDB in
            try MediaItem(
                id: "movie-tmdb-99", type: .movie, title: "Show", year: 2010, tmdbId: 99, lastFetched: Date()
            ).save(rawDB)
        }
        #expect(try await db.foldTMDbStub(intoCanonicalID: canonicalID, tmdbID: 99, type: .series) == 0)
        #expect(try await db.fetchMediaItem(id: "movie-tmdb-99") != nil)
    }

    @Test func foldRejectsWhenEitherYearIsNil() async throws {
        let db = try await makeFoldDatabase("null-year")

        // Case 1: stub year nil.
        let canonicalA = "movie-omdb-tt0000004"
        try await db.saveMediaItem(MediaItem(id: canonicalA, type: .movie, title: "A", year: 2005, tmdbId: 111, lastFetched: Date()))
        try await db.writeInTransaction { rawDB in
            try MediaItem(id: "movie-tmdb-111", type: .movie, title: "A", year: nil, tmdbId: 111, lastFetched: Date()).save(rawDB)
        }
        #expect(try await db.foldTMDbStub(intoCanonicalID: canonicalA, tmdbID: 111, type: .movie) == 0)
        #expect(try await db.fetchMediaItem(id: "movie-tmdb-111") != nil)

        // Case 2: canonical year nil.
        let canonicalB = "movie-omdb-tt0000005"
        try await db.saveMediaItem(MediaItem(id: canonicalB, type: .movie, title: "B", year: nil, tmdbId: 222, lastFetched: Date()))
        try await db.writeInTransaction { rawDB in
            try MediaItem(id: "movie-tmdb-222", type: .movie, title: "B", year: 2005, tmdbId: 222, lastFetched: Date()).save(rawDB)
        }
        #expect(try await db.foldTMDbStub(intoCanonicalID: canonicalB, tmdbID: 222, type: .movie) == 0)
        #expect(try await db.fetchMediaItem(id: "movie-tmdb-222") != nil)
    }

    @Test func foldRejectsYearDeltaGreaterThanOne() async throws {
        let db = try await makeFoldDatabase("year-delta")
        let canonicalID = "movie-omdb-tt0000006"
        try await db.saveMediaItem(MediaItem(id: canonicalID, type: .movie, title: "C", year: 2000, tmdbId: 333, lastFetched: Date()))
        try await db.writeInTransaction { rawDB in
            try MediaItem(id: "movie-tmdb-333", type: .movie, title: "C", year: 2003, tmdbId: 333, lastFetched: Date()).save(rawDB)
        }
        #expect(try await db.foldTMDbStub(intoCanonicalID: canonicalID, tmdbID: 333, type: .movie) == 0)

        // Δ == 1 is allowed.
        let canonicalOK = "movie-omdb-tt0000007"
        try await db.saveMediaItem(MediaItem(id: canonicalOK, type: .movie, title: "D", year: 2000, tmdbId: 444, lastFetched: Date()))
        try await db.writeInTransaction { rawDB in
            try MediaItem(id: "movie-tmdb-444", type: .movie, title: "D", year: 2001, tmdbId: 444, lastFetched: Date()).save(rawDB)
        }
        #expect(try await db.foldTMDbStub(intoCanonicalID: canonicalOK, tmdbID: 444, type: .movie) == 1)
    }

    @Test func foldRejectsTitleMismatch() async throws {
        let db = try await makeFoldDatabase("title-mismatch")
        let canonicalID = "movie-omdb-tt0000008"
        try await db.saveMediaItem(MediaItem(id: canonicalID, type: .movie, title: "Interstellar", year: 2014, tmdbId: 555, lastFetched: Date()))
        try await db.writeInTransaction { rawDB in
            try MediaItem(id: "movie-tmdb-555", type: .movie, title: "Wrong Title", year: 2014, tmdbId: 555, lastFetched: Date()).save(rawDB)
        }
        #expect(try await db.foldTMDbStub(intoCanonicalID: canonicalID, tmdbID: 555, type: .movie) == 0)
        #expect(try await db.fetchMediaItem(id: "movie-tmdb-555") != nil)
    }

    @Test func foldRejectsWhenCanonicalTmdbIdDoesNotMatchRequestedPair() async throws {
        let db = try await makeFoldDatabase("forged-pair")
        // Canonical row's own persisted tmdbId is 777. A remote response
        // claiming (imdb: this row, tmdb: 888) must not steer a merge, even
        // when a same-title/type/year stub exists under 888.
        let canonicalID = "movie-omdb-tt0000020"
        try await db.saveMediaItem(MediaItem(id: canonicalID, type: .movie, title: "Remake", year: 2020, tmdbId: 777, lastFetched: Date()))
        try await db.writeInTransaction { rawDB in
            try MediaItem(id: "movie-tmdb-888", type: .movie, title: "Remake", year: 2020, tmdbId: 888, lastFetched: Date()).save(rawDB)
        }
        #expect(try await db.foldTMDbStub(intoCanonicalID: canonicalID, tmdbID: 888, type: .movie) == 0)
        #expect(try await db.fetchMediaItem(id: "movie-tmdb-888") != nil)

        // A canonical row with NO persisted tmdbId is equally non-foldable —
        // the pair alone is a claim, not identity proof.
        let canonicalNil = "movie-omdb-tt0000021"
        try await db.saveMediaItem(MediaItem(id: canonicalNil, type: .movie, title: "Nils", year: 2021, tmdbId: nil, lastFetched: Date()))
        try await db.writeInTransaction { rawDB in
            try MediaItem(id: "movie-tmdb-889", type: .movie, title: "Nils", year: 2021, tmdbId: 889, lastFetched: Date()).save(rawDB)
        }
        #expect(try await db.foldTMDbStub(intoCanonicalID: canonicalNil, tmdbID: 889, type: .movie) == 0)
        #expect(try await db.fetchMediaItem(id: "movie-tmdb-889") != nil)
    }

    @Test func foldRejectsImplausibleYearsWithoutTrapping() async throws {
        let db = try await makeFoldDatabase("hostile-year")
        // Int.min from an unvalidated remote payload must not reach trapping
        // arithmetic (abs(Int.min) / overflowing subtraction) — the fold
        // refuses implausible years outright.
        let canonicalID = "movie-omdb-tt0000022"
        try await db.saveMediaItem(MediaItem(id: canonicalID, type: .movie, title: "Trap", year: 2020, tmdbId: 900, lastFetched: Date()))
        try await db.writeInTransaction { rawDB in
            try MediaItem(id: "movie-tmdb-900", type: .movie, title: "Trap", year: Int.min, tmdbId: 900, lastFetched: Date()).save(rawDB)
        }
        #expect(try await db.foldTMDbStub(intoCanonicalID: canonicalID, tmdbID: 900, type: .movie) == 0)
        #expect(try await db.fetchMediaItem(id: "movie-tmdb-900") != nil)

        // Out-of-range but non-trapping years are rejected the same way.
        let canonicalFar = "movie-omdb-tt0000023"
        try await db.saveMediaItem(MediaItem(id: canonicalFar, type: .movie, title: "Far", year: 9998, tmdbId: 901, lastFetched: Date()))
        try await db.writeInTransaction { rawDB in
            try MediaItem(id: "movie-tmdb-901", type: .movie, title: "Far", year: 9999, tmdbId: 901, lastFetched: Date()).save(rawDB)
        }
        #expect(try await db.foldTMDbStub(intoCanonicalID: canonicalFar, tmdbID: 901, type: .movie) == 0)
    }

    @Test func resetAllDataClearsIdentityFoldLog() async throws {
        let db = try await makeFoldDatabase("reset-clears-log")
        let canonicalID = "movie-omdb-tt0000024"
        try await db.saveMediaItem(MediaItem(id: canonicalID, type: .movie, title: "Wipe", year: 2019, tmdbId: 910, lastFetched: Date()))
        try await db.writeInTransaction { rawDB in
            try MediaItem(id: "movie-tmdb-910", type: .movie, title: "Wipe", year: 2019, tmdbId: 910, lastFetched: Date()).save(rawDB)
        }
        #expect(try await db.foldTMDbStub(intoCanonicalID: canonicalID, tmdbID: 910, type: .movie) == 1)
        #expect(try await db.foldLogRows().count == 1)

        try await db.resetAllData()
        // Fold history maps media IDs to user activity — it must not survive
        // "Reset All Data".
        #expect(try await db.foldLogRows().isEmpty)
    }

    @Test func foldMatchesTitleIgnoringCaseDiacriticsPunctuation() async throws {
        let db = try await makeFoldDatabase("title-normalize")
        let canonicalID = "movie-omdb-tt0000009"
        try await db.saveMediaItem(MediaItem(id: canonicalID, type: .movie, title: "Amélie", year: 2001, tmdbId: 666, lastFetched: Date()))
        try await db.writeInTransaction { rawDB in
            try MediaItem(id: "movie-tmdb-666", type: .movie, title: "amelie!", year: 2001, tmdbId: 666, lastFetched: Date()).save(rawDB)
        }
        #expect(try await db.foldTMDbStub(intoCanonicalID: canonicalID, tmdbID: 666, type: .movie) == 1)
    }

    @Test func foldExcludesCanonicalItselfAndIsRacerSafe() async throws {
        let db = try await makeFoldDatabase("racer")
        let canonicalID = "movie-omdb-tt0000010"
        try await db.saveMediaItem(MediaItem(id: canonicalID, type: .movie, title: "E", year: 2018, tmdbId: 777, lastFetched: Date()))
        try await db.writeInTransaction { rawDB in
            try MediaItem(id: "movie-tmdb-777", type: .movie, title: "E", year: 2018, tmdbId: 777, lastFetched: Date()).save(rawDB)
        }
        // First fold converges; second fold (the racer) finds no stub → clean no-op.
        #expect(try await db.foldTMDbStub(intoCanonicalID: canonicalID, tmdbID: 777, type: .movie) == 1)
        #expect(try await db.foldTMDbStub(intoCanonicalID: canonicalID, tmdbID: 777, type: .movie) == 0)
        // Canonical (which itself carries tmdbId 777) is never folded into itself.
        #expect(try await db.fetchMediaItem(id: canonicalID) != nil)
    }

    @Test func foldLogCapEnforcedAt500() async throws {
        let db = try await makeFoldDatabase("log-cap")
        for i in 1...520 {
            let imdb = String(format: "tt9%06d", i)
            let canonicalID = "movie-omdb-\(imdb)"
            let stubID = "movie-tmdb-\(i)"
            try await db.saveMediaItem(MediaItem(id: canonicalID, type: .movie, title: "T", year: 2000, tmdbId: i, lastFetched: Date()))
            try await db.writeInTransaction { rawDB in
                try MediaItem(id: stubID, type: .movie, title: "T", year: 2000, tmdbId: i, lastFetched: Date()).save(rawDB)
            }
            #expect(try await db.foldTMDbStub(intoCanonicalID: canonicalID, tmdbID: i, type: .movie) == 1)
        }
        #expect(try await db.rawCount("SELECT COUNT(*) FROM identity_fold_log") == 500)
    }
}

// MARK: - Migration v21

@Suite(.serialized)
struct TMDbIdentityFoldMigrationTests {

    @Test func v21CreatesTmdbIndexAndFoldLogTable() async throws {
        let db = try await makeFoldDatabase("v21")
        #expect(try await db.rawCount(
            "SELECT COUNT(*) FROM grdb_migrations WHERE identifier = ?",
            ["v21_identity_fold_index_and_log"]
        ) == 1)
        #expect(try await db.rawCount(
            "SELECT COUNT(*) FROM sqlite_master WHERE type = 'index' AND name = 'idx_media_cache_tmdb_id'"
        ) == 1)
        #expect(try await db.rawCount(
            "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = 'identity_fold_log'"
        ) == 1)
    }
}

// MARK: - Background maintenance (backlog fold + dedup)

@Suite(.serialized)
struct TMDbIdentityFoldMaintenanceTests {

    @Test func maintenanceFoldsBacklogAndLeavesStubOnlyUntouched() async throws {
        let db = try await makeFoldDatabase("backlog")
        let now = Date()

        // Pair 1: stub + canonical present (no runtime fold was fired).
        let canonicalID = "movie-omdb-tt2000001"
        try await db.saveMediaItem(MediaItem(id: canonicalID, type: .movie, title: "Paired", year: 2019, tmdbId: 1001, lastFetched: now))
        try await db.writeInTransaction { rawDB in
            try MediaItem(id: "movie-tmdb-1001", type: .movie, title: "Paired", year: 2019, tmdbId: 1001, lastFetched: now).save(rawDB)
            try UserLibraryEntry(id: "lib-p", mediaId: "movie-tmdb-1001", folderId: "watchlist-root", listType: .watchlist, addedAt: now).save(rawDB)
            // Pair 2: stub-only, no canonical anywhere.
            try MediaItem(id: "movie-tmdb-2002", type: .movie, title: "Orphan", year: 2020, tmdbId: 2002, lastFetched: now).save(rawDB)
            try UserLibraryEntry(id: "lib-o", mediaId: "movie-tmdb-2002", folderId: "watchlist-root", listType: .watchlist, addedAt: now).save(rawDB)
        }

        let result = try await db.runIdentityFoldMaintenance()
        #expect(result.stubsFolded == 1)

        // Paired stub folded into canonical.
        #expect(try await db.fetchMediaItem(id: "movie-tmdb-1001") == nil)
        #expect(try await db.rawCount("SELECT COUNT(*) FROM user_library WHERE mediaId = ?", [canonicalID]) == 1)
        // Orphan stub + its child untouched (zero data loss).
        #expect(try await db.fetchMediaItem(id: "movie-tmdb-2002") != nil)
        #expect(try await db.rawCount("SELECT COUNT(*) FROM user_library WHERE mediaId = ?", ["movie-tmdb-2002"]) == 1)
    }

    @Test func maintenanceIsIdempotentAndResumable() async throws {
        let db = try await makeFoldDatabase("resumable")
        let canonicalID = "movie-omdb-tt2000003"
        try await db.saveMediaItem(MediaItem(id: canonicalID, type: .movie, title: "R", year: 2015, tmdbId: 3003, lastFetched: Date()))
        try await db.writeInTransaction { rawDB in
            try MediaItem(id: "movie-tmdb-3003", type: .movie, title: "R", year: 2015, tmdbId: 3003, lastFetched: Date()).save(rawDB)
        }
        let first = try await db.runIdentityFoldMaintenance()
        #expect(first.stubsFolded == 1)
        // A rerun (as after a mid-run kill) finds fewer stubs and completes cleanly.
        let second = try await db.runIdentityFoldMaintenance()
        #expect(second.stubsFolded == 0)
        #expect(try await db.fetchMediaItem(id: "movie-tmdb-3003") == nil)
    }

    @Test func maintenanceDedupsLibraryKeepingEarliestAddedAt() async throws {
        let db = try await makeFoldDatabase("dedup-lib")
        let mediaID = "movie-omdb-tt2000004"
        let early = Date(timeIntervalSince1970: 1_000)
        let late = Date(timeIntervalSince1970: 5_000)
        try await db.saveMediaItem(MediaItem(id: mediaID, type: .movie, title: "L", year: 2000, tmdbId: 4004, lastFetched: Date()))
        try await db.writeInTransaction { rawDB in
            // Two identical memberships differing only in addedAt.
            try UserLibraryEntry(id: "dup-early", mediaId: mediaID, folderId: "watchlist-root", listType: .watchlist, addedAt: early).save(rawDB)
            try UserLibraryEntry(id: "dup-late", mediaId: mediaID, folderId: "watchlist-root", listType: .watchlist, addedAt: late).save(rawDB)
            // A membership in a different folder is NOT a duplicate.
            try UserLibraryEntry(id: "keep-fav", mediaId: mediaID, folderId: "favorites-root", listType: .favorites, addedAt: late).save(rawDB)
        }
        _ = try await db.runIdentityFoldMaintenance()
        #expect(try await db.rawCount("SELECT COUNT(*) FROM user_library WHERE mediaId = ? AND listType = 'watchlist'", [mediaID]) == 1)
        // The kept watchlist row is the earliest addedAt.
        let survivingID = try await db.writeInTransaction { rawDB in
            try String.fetchOne(rawDB, sql: "SELECT id FROM user_library WHERE mediaId = ? AND listType = 'watchlist'", arguments: [mediaID])
        }
        #expect(survivingID == "dup-early")
        // Distinct-folder membership preserved.
        #expect(try await db.rawCount("SELECT COUNT(*) FROM user_library WHERE mediaId = ? AND listType = 'favorites'", [mediaID]) == 1)
    }

    @Test func maintenanceDedupsExactWatchHistoryButKeepsDistinctProgress() async throws {
        let db = try await makeFoldDatabase("dedup-wh")
        let mediaID = "movie-omdb-tt2000005"
        let watchedAt = Date(timeIntervalSince1970: 2_000)
        try await db.saveMediaItem(MediaItem(id: mediaID, type: .movie, title: "W", year: 2000, tmdbId: 5005, lastFetched: Date()))
        try await db.writeInTransaction { rawDB in
            // Two byte-identical completed rows.
            try WatchHistory(id: "wh-a", mediaId: mediaID, title: "W", progress: 1, duration: 1, watchedAt: watchedAt, isCompleted: true).save(rawDB)
            try WatchHistory(id: "wh-b", mediaId: mediaID, title: "W", progress: 1, duration: 1, watchedAt: watchedAt, isCompleted: true).save(rawDB)
            // A row differing in progress is NOT a duplicate.
            try WatchHistory(id: "wh-c", mediaId: mediaID, title: "W", progress: 0.5, duration: 1, watchedAt: watchedAt, isCompleted: false).save(rawDB)
        }
        _ = try await db.runIdentityFoldMaintenance()
        // Exact duplicate collapsed to one; the differing-progress row survives.
        #expect(try await db.rawCount("SELECT COUNT(*) FROM watch_history WHERE mediaId = ?", [mediaID]) == 2)
    }

    @Test func maintenanceLeavesTasteEventsUntouched() async throws {
        let db = try await makeFoldDatabase("taste-untouched")
        let mediaID = "movie-omdb-tt2000006"
        let createdAt = Date(timeIntervalSince1970: 3_000)
        try await db.saveMediaItem(MediaItem(id: mediaID, type: .movie, title: "T", year: 2000, tmdbId: 6006, lastFetched: Date()))
        try await db.writeInTransaction { rawDB in
            try TasteEvent(id: "te-a", mediaId: mediaID, eventType: .rated, feedbackScale: .oneToTen, feedbackValue: 8, createdAt: createdAt).save(rawDB)
            try TasteEvent(id: "te-b", mediaId: mediaID, eventType: .rated, feedbackScale: .oneToTen, feedbackValue: 8, createdAt: createdAt).save(rawDB)
        }
        _ = try await db.runIdentityFoldMaintenance()
        #expect(try await db.rawCount("SELECT COUNT(*) FROM taste_events WHERE mediaId = ?", [mediaID]) == 2)
    }

    @Test func maintenanceSkipsOrphanStubsAndSkipsDedupWhenNothingFolds() async throws {
        let db = try await makeFoldDatabase("orphan-skip")
        // Orphan tmdb-only stubs (no canonical partner anywhere) — a remote
        // party can seed these without limit; maintenance must not treat them
        // as standing per-launch work, and the global dedup pass must not run
        // when no fold happened.
        try await db.writeInTransaction { rawDB in
            for i in 1...25 {
                try MediaItem(id: "movie-tmdb-\(7000 + i)", type: .movie, title: "Orphan \(i)", year: 2010, tmdbId: 7000 + i, lastFetched: Date()).save(rawDB)
            }
        }
        let result = try await db.runIdentityFoldMaintenance()
        #expect(result.stubsFolded == 0)
        #expect(result.libraryDuplicatesRemoved == 0)
        #expect(result.watchHistoryDuplicatesRemoved == 0)
        // Orphans stay untouched for later organic convergence.
        #expect(try await db.rawCount("SELECT COUNT(*) FROM media_cache WHERE id LIKE 'movie-tmdb-70%'") == 25)
    }
}
