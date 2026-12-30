import Testing
import Foundation
import Observation
@testable import VPStudio

/// Tests the user-rating lookup logic used by Library, Discover, and Search to
/// pass `userRating` into `MediaCardView`.
@Suite("Library User Ratings Lookup")
struct LibraryUserRatingsLookupTests {

    // MARK: - Dictionary keying

    @Test func ratingsKeyedByMediaId() {
        let events = [
            TasteEvent(mediaId: "media-001", eventType: .rated, feedbackScale: .oneToTen, feedbackValue: 8),
            TasteEvent(mediaId: "media-002", eventType: .rated, feedbackScale: .oneToTen, feedbackValue: 3),
        ]
        let dict = TasteRatingLookupPolicy.lookup(from: events)
        #expect(dict.count == 2)
        #expect(dict["media-001"]?.feedbackValue == 8)
        #expect(dict["media-002"]?.feedbackValue == 3)
    }

    @Test func nilMediaIdEventsAreSkipped() {
        let event = TasteEvent(mediaId: nil, eventType: .rated, feedbackScale: .oneToTen, feedbackValue: 7)
        let dict = TasteRatingLookupPolicy.lookup(from: [event])
        #expect(dict.isEmpty)
    }

    @Test func latestEventWinsRegardlessOfFetchOrder() {
        let early = TasteEvent(
            id: "e1", mediaId: "tt001", eventType: .rated,
            feedbackScale: .oneToTen, feedbackValue: 5,
            createdAt: Date(timeIntervalSince1970: 1000)
        )
        let late = TasteEvent(
            id: "e2", mediaId: "tt001", eventType: .rated,
            feedbackScale: .oneToTen, feedbackValue: 9,
            createdAt: Date(timeIntervalSince1970: 2000)
        )
        let chronological = TasteRatingLookupPolicy.lookup(from: [early, late])
        let newestFirst = TasteRatingLookupPolicy.lookup(from: [late, early])
        #expect(chronological["tt001"]?.feedbackValue == 9, "Latest rating should win")
        #expect(newestFirst["tt001"]?.feedbackValue == 9, "Latest rating should win")
    }

    @Test func imdbCompositeRatingsAreAvailableByBareIMDbID() {
        let event = TasteEvent(
            mediaId: "movie-imdb-tt1160419",
            eventType: .rated,
            feedbackScale: .oneToTen,
            feedbackValue: 8
        )
        let dict = TasteRatingLookupPolicy.lookup(from: [event])
        #expect(dict["movie-imdb-tt1160419"]?.feedbackValue == 8)
        #expect(dict["tt1160419"]?.feedbackValue == 8)
        #expect(dict["imdb-tt1160419"]?.feedbackValue == 8)
        #expect(dict["omdb-tt1160419"]?.feedbackValue == 8)
        #expect(dict["movie-omdb-tt1160419"]?.feedbackValue == 8)
        #expect(dict["series-imdb-tt1160419"] == nil)
        #expect(dict["series-omdb-tt1160419"] == nil)
    }

    @Test func bareIMDbRatingsAreAvailableByCompositeIDs() {
        let event = TasteEvent(
            mediaId: "tt1160419",
            eventType: .rated,
            feedbackScale: .oneToHundred,
            feedbackValue: 82
        )
        let dict = TasteRatingLookupPolicy.lookup(from: [event])
        #expect(dict["tt1160419"]?.feedbackValue == 82)
        #expect(dict["imdb-tt1160419"]?.feedbackValue == 82)
        #expect(dict["omdb-tt1160419"]?.feedbackValue == 82)
        #expect(dict["movie-imdb-tt1160419"]?.feedbackValue == 82)
        #expect(dict["series-imdb-tt1160419"]?.feedbackValue == 82)
        #expect(dict["movie-omdb-tt1160419"]?.feedbackValue == 82)
        #expect(dict["series-omdb-tt1160419"]?.feedbackValue == 82)
    }

    @Test func typedOMDbLookupChecksBareIMDbFallbackKeys() {
        let event = TasteEvent(
            mediaId: "tt1160419",
            eventType: .rated,
            feedbackScale: .oneToTen,
            feedbackValue: 8
        )
        let rating = TasteRatingLookupPolicy.rating(
            in: ["tt1160419": event],
            mediaId: "movie-omdb-tt1160419",
            type: .movie,
            tmdbId: nil
        )

        #expect(rating?.feedbackValue == 8)
    }

    @Test func omdbCompositeRatingsAreAvailableByIMDbAliases() {
        let event = TasteEvent(
            mediaId: "movie-omdb-tt1160419",
            eventType: .rated,
            feedbackScale: .oneToTen,
            feedbackValue: 7
        )
        let dict = TasteRatingLookupPolicy.lookup(from: [event])
        #expect(dict["movie-omdb-tt1160419"]?.feedbackValue == 7)
        #expect(dict["tt1160419"]?.feedbackValue == 7)
        #expect(dict["omdb-tt1160419"]?.feedbackValue == 7)
        #expect(dict["imdb-tt1160419"]?.feedbackValue == 7)
        #expect(dict["movie-imdb-tt1160419"]?.feedbackValue == 7)
        #expect(dict["series-imdb-tt1160419"] == nil)
        #expect(dict["series-omdb-tt1160419"] == nil)
    }

    @Test func bareProviderPrefixedRatingsAreAvailableByCompositeAliases() {
        let event = TasteEvent(
            mediaId: "omdb-TT1160419",
            eventType: .rated,
            feedbackScale: .oneToTen,
            feedbackValue: 9
        )
        let dict = TasteRatingLookupPolicy.lookup(from: [event])
        #expect(dict["omdb-tt1160419"]?.feedbackValue == 9)
        #expect(dict["imdb-tt1160419"]?.feedbackValue == 9)
        #expect(dict["tt1160419"]?.feedbackValue == 9)
        #expect(dict["movie-imdb-tt1160419"]?.feedbackValue == 9)
        #expect(dict["movie-omdb-tt1160419"]?.feedbackValue == 9)
    }

    @Test func tmdbCompositeRatingsStayInDeclaredNamespace() {
        let event = TasteEvent(
            mediaId: "movie-tmdb-438631",
            eventType: .rated,
            feedbackScale: .oneToTen,
            feedbackValue: 6
        )
        let dict = TasteRatingLookupPolicy.lookup(from: [event])
        #expect(dict["movie-tmdb-438631"]?.feedbackValue == 6)
        #expect(dict["tmdb-438631"] == nil)
        #expect(dict["series-tmdb-438631"] == nil)

        let movieRating = TasteRatingLookupPolicy.rating(
            in: dict,
            mediaId: "movie-tmdb-438631",
            type: .movie,
            tmdbId: 438631
        )
        let seriesRating = TasteRatingLookupPolicy.rating(
            in: dict,
            mediaId: "series-tmdb-438631",
            type: .series,
            tmdbId: 438631
        )

        #expect(movieRating?.feedbackValue == 6)
        #expect(seriesRating == nil)
    }

    @Test func untypedTMDBRatingsRemainBackwardCompatibleAcrossNamespaces() {
        let event = TasteEvent(
            mediaId: "tmdb-438631",
            eventType: .rated,
            feedbackScale: .oneToHundred,
            feedbackValue: 88
        )
        let dict = TasteRatingLookupPolicy.lookup(from: [event])

        let movieRating = TasteRatingLookupPolicy.rating(
            in: dict,
            mediaId: "movie-tmdb-438631",
            type: .movie,
            tmdbId: 438631
        )
        let seriesRating = TasteRatingLookupPolicy.rating(
            in: dict,
            mediaId: "series-tmdb-438631",
            type: .series,
            tmdbId: 438631
        )

        #expect(movieRating?.feedbackValue == 88)
        #expect(seriesRating?.feedbackValue == 88)
    }

    @Test func typedTMDBAliasExpansionDoesNotBridgeToCachedItemOfOtherType() {
        let event = TasteEvent(
            mediaId: "movie-tmdb-438631",
            eventType: .rated,
            feedbackScale: .oneToTen,
            feedbackValue: 6
        )
        let collidingSeriesItem = MediaItem(
            id: "series-omdb-tt9999999",
            type: .series,
            title: "Different Series",
            year: 2024,
            tmdbId: 438631
        )

        let dict = TasteRatingLookupPolicy.lookup(from: [event], mediaItems: [collidingSeriesItem])
        let rating = TasteRatingLookupPolicy.rating(
            in: dict,
            mediaId: "series-omdb-tt9999999",
            type: .series,
            tmdbId: 438631
        )

        #expect(rating == nil)
    }

    @Test func typedOMDbRatingDoesNotMatchSeriesRequestWithSameIMDbID() {
        let event = TasteEvent(
            mediaId: "movie-omdb-tt1160419",
            eventType: .rated,
            feedbackScale: .oneToTen,
            feedbackValue: 8
        )
        let dict = TasteRatingLookupPolicy.lookup(from: [event])

        let movieRating = TasteRatingLookupPolicy.rating(
            in: dict,
            mediaId: "movie-omdb-tt1160419",
            type: .movie,
            tmdbId: nil
        )
        let seriesRating = TasteRatingLookupPolicy.rating(
            in: dict,
            mediaId: "series-omdb-tt1160419",
            type: .series,
            tmdbId: nil
        )
        let legacyBareRating = TasteRatingLookupPolicy.rating(
            in: dict,
            mediaId: "tt1160419",
            type: nil,
            tmdbId: nil
        )

        #expect(movieRating?.feedbackValue == 8)
        #expect(seriesRating == nil)
        #expect(legacyBareRating?.feedbackValue == 8)
    }

    @Test func newerTypedOMDbRatingDoesNotHideOlderLegacyRatingFromOtherType() {
        let legacy = TasteEvent(
            id: "legacy-untyped",
            mediaId: "tt1160419",
            eventType: .rated,
            feedbackScale: .oneToTen,
            feedbackValue: 6,
            createdAt: Date(timeIntervalSince1970: 1_000)
        )
        let newerMovie = TasteEvent(
            id: "newer-movie",
            mediaId: "movie-omdb-tt1160419",
            eventType: .rated,
            feedbackScale: .oneToTen,
            feedbackValue: 9,
            createdAt: Date(timeIntervalSince1970: 2_000)
        )
        let dict = TasteRatingLookupPolicy.lookup(from: [legacy, newerMovie])

        let movieRating = TasteRatingLookupPolicy.rating(
            in: dict,
            mediaId: "movie-omdb-tt1160419",
            type: .movie,
            tmdbId: nil
        )
        let seriesRating = TasteRatingLookupPolicy.rating(
            in: dict,
            mediaId: "series-omdb-tt1160419",
            type: .series,
            tmdbId: nil
        )

        #expect(movieRating?.id == newerMovie.id)
        #expect(seriesRating?.id == legacy.id)
    }

    @Test func ratingLookupUsesResolvedOMDbIDForLegacyTMDBLibraryRows() {
        let event = TasteEvent(
            mediaId: "movie-omdb-tt1160419",
            eventType: .rated,
            feedbackScale: .oneToTen,
            feedbackValue: 9
        )
        let dict = TasteRatingLookupPolicy.lookup(from: [event])

        let rating = TasteRatingLookupPolicy.rating(
            in: dict,
            mediaId: "movie-tmdb-438631",
            type: .movie,
            tmdbId: 438631,
            resolvedMediaId: "movie-omdb-tt1160419"
        )

        #expect(rating?.feedbackValue == 9)
    }

    @Test func ratingLookupUsesTMDBAliasWhenRatingWasStoredBeforeOMDbResolution() {
        let event = TasteEvent(
            mediaId: "tmdb-438631",
            eventType: .rated,
            feedbackScale: .oneToHundred,
            feedbackValue: 88
        )
        let dict = TasteRatingLookupPolicy.lookup(from: [event])

        let rating = TasteRatingLookupPolicy.rating(
            in: dict,
            mediaId: "movie-omdb-tt1160419",
            type: .movie,
            tmdbId: 438631,
            resolvedMediaId: "movie-omdb-tt1160419"
        )

        #expect(rating?.feedbackValue == 88)
    }

    @Test func aliasExpandedLookupShowsLegacyTMDBRatingsOnOMDbResults() {
        let event = TasteEvent(
            mediaId: "tmdb-438631",
            eventType: .rated,
            feedbackScale: .oneToHundred,
            feedbackValue: 91
        )
        let cachedOMDbItem = MediaItem(
            id: "movie-omdb-tt1160419",
            type: .movie,
            title: "Dune",
            year: 2021,
            tmdbId: 438_631
        )

        let dict = TasteRatingLookupPolicy.lookup(from: [event], mediaItems: [cachedOMDbItem])
        let rating = TasteRatingLookupPolicy.rating(
            in: dict,
            mediaId: "movie-omdb-tt1160419",
            type: .movie,
            tmdbId: nil
        )

        #expect(rating?.feedbackValue == 91)
    }

    @Test func aliasExpandedLookupShowsOMDbRatingsOnLegacyTMDBResults() {
        let event = TasteEvent(
            mediaId: "movie-omdb-tt1160419",
            eventType: .rated,
            feedbackScale: .oneToTen,
            feedbackValue: 8
        )
        let cachedOMDbItem = MediaItem(
            id: "movie-omdb-tt1160419",
            type: .movie,
            title: "Dune",
            year: 2021,
            tmdbId: 438_631
        )

        let dict = TasteRatingLookupPolicy.lookup(from: [event], mediaItems: [cachedOMDbItem])
        let rating = TasteRatingLookupPolicy.rating(
            in: dict,
            mediaId: "tmdb-438631",
            type: .movie,
            tmdbId: nil
        )

        #expect(rating?.feedbackValue == 8)
    }

    @Test func lookupReturnsNilForUnratedMedia() {
        let dict = TasteRatingLookupPolicy.lookup(from: [
            TasteEvent(mediaId: "tt001", eventType: .rated, feedbackScale: .oneToTen, feedbackValue: 7),
        ])
        #expect(dict["tt999"] == nil)
    }

    @Test func onlyRatedEventsAreRelevant() {
        // Non-rated events (watched, browsed) should not appear in the ratings dict
        // The DB query filters by eventType: .rated, but verify the keying logic handles mixed input
        let events = [
            TasteEvent(mediaId: "media-001", eventType: .watched),
            TasteEvent(mediaId: "media-002", eventType: .rated, feedbackScale: .oneToTen, feedbackValue: 8),
            TasteEvent(mediaId: "media-003", eventType: .browsed),
        ]
        let dict = TasteRatingLookupPolicy.lookup(from: events)
        #expect(dict.count == 1)
        #expect(dict["media-002"]?.feedbackValue == 8)
    }

    // MARK: - Scale display consistency

    @Test func differentScalesPreservedInLookup() {
        let events = [
            TasteEvent(mediaId: "tt001", eventType: .rated, feedbackScale: .oneToTen, feedbackValue: 8),
            TasteEvent(mediaId: "tt002", eventType: .rated, feedbackScale: .likeDislike, feedbackValue: 1),
            TasteEvent(mediaId: "tt003", eventType: .rated, feedbackScale: .oneToHundred, feedbackValue: 75),
        ]
        let dict = TasteRatingLookupPolicy.lookup(from: events)
        #expect(dict["tt001"]?.feedbackScale == .oneToTen)
        #expect(dict["tt002"]?.feedbackScale == .likeDislike)
        #expect(dict["tt003"]?.feedbackScale == .oneToHundred)
    }

    @Test func emptyEventsListProducesEmptyDict() {
        let events: [TasteEvent] = []
        let dict = TasteRatingLookupPolicy.lookup(from: events)
        #expect(dict.isEmpty)
    }
}

@MainActor
@Suite("Retained browser rating badges")
struct BrowserTasteRatingStoreTests {
    @Test func returningBrowserShowsTheSavedBadgeWithoutPublishingAnIdenticalRead() async {
        let store = BrowserTasteRatingStore()
        let saved = badge(id: "saved")
        await store.request { saved }.value
        await confirmation(expectedCount: 0) {
            let unexpected = $0
            withObservationTracking {
                _ = store.ratings
            } onChange: {
                unexpected()
            }
            await store.request { saved }.value
            #expect(store.ratings == saved)
        }
    }

    @Test func heldReadCoalescesConsumersAndPreMutationReplyCannotFlashOnReturn() async throws {
        let store = BrowserTasteRatingStore()
        let old = Gate(), current = Gate()
        defer { old.release(); current.release() }
        let saved = badge(id: "saved"), retired = badge(id: "retired"), updated = badge(id: "new")
        await store.request { saved }.value
        var reads = 0
        let check = store.request {
            reads += 1
            if reads == 1 { await old.wait(); return retired }
            await current.wait()
            return updated
        }
        try await old.waitForEntry()
        let visible = store.request { Issue.record("Joined a window-local reload instead of the shared check"); return [:] }
        #expect(store.ratings == saved)
        let revised = store.request(invalidatePending: true) {
            Issue.record("A second worker should not race the first")
            return [:]
        }
        old.release()
        try await current.waitForEntry()
        #expect(reads == 2 && store.ratings == saved)
        current.release()
        await check.value
        await visible.value
        await revised.value
        #expect(store.ratings == updated && reads == 2)
        await store.request { throw URLError(.cannotLoadFromNetwork) }.value
        #expect(store.ratings == updated)
        await store.request { [:] }.value
        #expect(store.ratings.isEmpty)
    }

    @Test func resetPreventsAnOldReadFromRestoringRatingsOrRetiringTheNewCheck() async throws {
        let store = BrowserTasteRatingStore()
        let held = Gate(), replacement = Gate()
        defer { held.release(); replacement.release() }
        let saved = badge(id: "private"), new = badge(id: "fresh")
        await store.request { saved }.value
        let old = store.request { await held.wait(); return saved }
        try await held.waitForEntry()
        store.reset()
        #expect(store.ratings.isEmpty && old.isCancelled)
        let newer = store.request { await replacement.wait(); return new }
        try await replacement.waitForEntry()
        held.release()
        await old.value
        #expect(store.ratings.isEmpty)
        let joined = store.request { Issue.record("Old reset-era read retired the new check"); return [:] }
        replacement.release()
        await newer.value
        await joined.value
        #expect(store.ratings == new)
    }

    @Test func sqliteProjectionPreservesMovieSeriesSeparationAndUpdatedAliases() async throws {
        let database = try DatabaseManager(inMemoryNamed: "BrowserRatings-\(UUID())")
        try await database.migrate()
        let movie = "movie-omdb-tt1223344"
        let series = "series-omdb-tt2233445"
        #expect(try await database.fetchBrowserTasteRatings() == [:])
        try await database.saveTasteEvent(event(id: "r1", mediaId: movie))
        try await database.saveMediaItem(MediaItem(id: movie, type: .movie, title: "Northern Pass", tmdbId: 42))
        try await database.saveMediaItem(MediaItem(id: series, type: .series, title: "Another Show", tmdbId: 42))
        let badges = try await database.fetchBrowserTasteRatings()
        #expect(TasteRatingLookupPolicy.rating(in: badges, mediaId: "movie-tmdb-42", type: .movie, tmdbId: 42)?.id == "r1")
        #expect(TasteRatingLookupPolicy.rating(in: badges, mediaId: "series-tmdb-42", type: .series, tmdbId: 42) == nil)
        _ = try await database.deleteTasteRatings(mediaId: movie)
        #expect(try await database.fetchBrowserTasteRatings() == [:])
    }

    private func event(id: String, mediaId: String) -> TasteEvent {
        TasteEvent(id: id, userId: "default", mediaId: mediaId, eventType: .rated, signalStrength: 0.8)
    }

    private func badge(id: String) -> [String: TasteEvent] {
        ["movie-tmdb-42": event(id: id, mediaId: "movie-tmdb-42")]
    }

    @MainActor
    private final class Gate {
        private var released = false
        private var waiter: CheckedContinuation<Void, Never>?

        func wait() async {
            if !released { await withCheckedContinuation { waiter = $0 } }
        }

        func waitForEntry() async throws {
            for _ in 0..<300 {
                if waiter != nil { return }
                try await Task.sleep(for: .milliseconds(5))
            }
            throw URLError(.timedOut)
        }

        func release() {
            released = true
            waiter?.resume()
            waiter = nil
        }
    }
}
