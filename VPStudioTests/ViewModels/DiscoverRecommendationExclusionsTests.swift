import Foundation
import Testing
@testable import VPStudio

@Suite("Discover recommendation snapshot")
@MainActor
struct DiscoverRecommendationExclusionsTests {
    @Test func oneSnapshotRetainsTitlesAndTypeScopedCacheAliases() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let movie = MediaItem(id: "movie-omdb-tt1234567", type: .movie, title: "Cinema", tmdbId: 7)
        let series = MediaItem(id: "series-omdb-tt1234568", type: .series, title: "Episodes", tmdbId: 7)
        let saved = MediaItem(id: "tt1234569", type: .movie, title: "Saved elsewhere", tmdbId: 8)
        for title in [movie, series, saved] { try await db.saveMediaItem(title) }
        try await db.saveTasteEvent(.init(mediaId: "movie-tmdb-7", eventType: .rated, metadata: ["title": "Été"]))
        try await db.saveTasteEvent(.init(eventType: .rated, metadata: ["title": "Rating without an ID"]))
        try await db.saveTasteEvent(.init(userId: "alternate", mediaId: movie.id, eventType: .rated, metadata: ["title": "Other profile"]))
        try await db.saveTasteEvent(.init(mediaId: movie.id, eventType: .browsed, metadata: ["title": "No thumbs signal"]))
        try await db.saveWatchHistory(.init(id: "episode-resume", mediaId: "series-tmdb-7", episodeId: "s2e3",
            title: "Episode checkpoint", progress: 33, duration: 120, watchedAt: Date(), isCompleted: false))
        for list in UserLibraryEntry.ListType.allCases {
            try await db.addToLibrary(.init(id: "saved-\(list.rawValue)", mediaId: "movie-omdb-tt1234569",
                folderId: "", listType: list, addedAt: Date()))
        }

        let snapshot = try await db.fetchDiscoverRecommendationExclusions()
        #expect(snapshot.rated.titles == ["cinema", "été", "rating without an id"])
        #expect(snapshot.rated.mediaIDs.contains(movie.id) && !snapshot.rated.mediaIDs.contains(series.id))
        #expect(snapshot.watched.titles == ["episode checkpoint", "episodes"])
        #expect(snapshot.watched.mediaIDs.contains(series.id) && !snapshot.watched.mediaIDs.contains(movie.id))
        #expect(snapshot.library.mediaIDs.contains("movie-tmdb-8"))
        #expect(snapshot.library.titles == ["saved elsewhere"])

        let model = DiscoverViewModel(database: db)
        model.aiRecommendations = ["Cinema", "Été", "Rating without an ID", "Episodes", "Saved elsewhere", "Fresh"].map {
            AIMovieRecommendation(title: $0, type: .movie, reason: "")
        }
        await model.refreshLocalPersonalizationState()
        #expect(model.aiRecommendations.map(\.title) == ["Fresh"])
        #expect(model.continueWatching.first?.preview.id == series.id)
        #expect(model.continueWatching.first?.history.progress == 33)
    }

    @Test func unresolvedIdsStayEligibleForDirectExclusionWithoutInventingMetadata() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        try await db.saveTasteEvent(.init(mediaId: "movie-tmdb-684", eventType: .rated))
        try await db.addToLibrary(.init(id: "saved-unsupported-id", mediaId: "series-tmdb-13", folderId: "",
            listType: .favorites, addedAt: Date()))
        let snapshot = try await db.fetchDiscoverRecommendationExclusions()
        #expect(snapshot.rated.mediaIDs == ["movie-tmdb-684"] && snapshot.rated.titles.isEmpty)
        #expect(snapshot.library.mediaIDs == ["series-tmdb-13"] && snapshot.library.titles.isEmpty)
        #expect(snapshot.watched == .init())
    }
}
