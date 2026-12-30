import Foundation
import GRDB
import Testing
@testable import VPStudio

@Suite("Browser rating alias coverage")
struct BrowserTasteRatingAliasTests {
    @Test func olderRatedTitlesKeepBothProviderBadgesAfterTheCatalogGrows() async throws {
        let database = try await Self.catalog(unrelatedCount: 4_800, targetsAreRecent: false)
        let badges = try await database.fetchBrowserTasteRatings()

        #expect(badges["movie-omdb-tt1234551"]?.id == "imdb-rating")
        #expect(badges["movie-tmdb-810041"]?.id == "imdb-rating")
        #expect(badges["movie-tmdb-810042"]?.id == "tmdb-rating")
        #expect(badges["movie-omdb-tt1234552"]?.id == "tmdb-rating")
        #expect(badges["series-omdb-tt1234553"] == nil)
        #expect(TasteRatingLookupPolicy.rating(in: badges, mediaId: "series-tmdb-810042",
                                              type: .series, tmdbId: 810_042) == nil)
    }

    @Test func batchedAliasesKeepAllOfTheRetainedRatingWindow() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        try await database.writeInTransaction { db in
            for index in 0..<500 {
                let id = "movie-omdb-tt\(6_000_000 + index)"
                try MediaItem(id: id, type: .movie, title: "Rated title \(index)",
                              tmdbId: 900_000 + index).insert(db)
                try TasteEvent(id: "rated-\(index)", mediaId: id, eventType: .rated,
                               feedbackScale: .oneToTen, feedbackValue: 8).insert(db)
            }
        }
        let badges = try await database.fetchBrowserTasteRatings()
        #expect((0..<500).allSatisfy { badges["movie-tmdb-\(900_000 + $0)"]?.id == "rated-\($0)" })
    }

    static func catalog(unrelatedCount: Int, targetsAreRecent: Bool) async throws -> DatabaseManager {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        try await database.writeInTransaction { db in
            try db.execute(sql: """
                WITH RECURSIVE fixture(i) AS (SELECT 1 WHERE ? > 0 UNION ALL SELECT i + 1 FROM fixture WHERE i < ?)
                INSERT INTO media_cache (id, type, title, tmdbId, lastFetched)
                SELECT 'movie-omdb-tt' || (4000000 + i), 'movie', 'Unrated fixture', i,
                       '2024-10-01 00:00:00' FROM fixture
                """, arguments: [unrelatedCount, unrelatedCount])
            let timestamp = Date(timeIntervalSince1970: targetsAreRecent ? 1_761_000_000 : 1_231_000_000)
            try MediaItem(id: "movie-omdb-tt1234551", type: .movie, title: "Rated through IMDb",
                          tmdbId: 810_041, lastFetched: timestamp).insert(db)
            try MediaItem(id: "movie-omdb-tt1234552", type: .movie, title: "Rated through TMDb",
                          tmdbId: 810_042, lastFetched: timestamp).insert(db)
            try MediaItem(id: "series-omdb-tt1234553", type: .series, title: "Different TV series",
                          tmdbId: 810_042, lastFetched: timestamp).insert(db)
            // Seed the legacy persisted form directly; today's write path can
            // canonicalize the TMDb rating before it reaches the database.
            try TasteEvent(id: "imdb-rating", mediaId: "movie-imdb-tt1234551", eventType: .rated,
                           feedbackScale: .oneToTen, feedbackValue: 7).insert(db)
            try TasteEvent(id: "tmdb-rating", mediaId: "movie-tmdb-810042", eventType: .rated,
                           feedbackScale: .oneToTen, feedbackValue: 9).insert(db)
        }
        return database
    }
}
