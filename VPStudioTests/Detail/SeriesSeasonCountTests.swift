#if os(visionOS)
import Foundation
import SwiftUI
import Testing
@testable import VPStudio

/// From a live-data review; recorded-shape OMDb and TMDB replies through
/// LiveCatalogHarness, no network, no keys.
@MainActor
@Suite("Series season count", .serialized)
struct SeriesSeasonCountTests {
    // MARK: (2) Specials are not a season

    /// TMDB lists Specials as season 0. The title page counts only real
    /// seasons and their episodes, while the guide may still offer Specials.
    @Test func specialsAreNotCountedAsASeasonOrInTheEpisodeTotal() async throws {
        let catalog = LiveCatalogHarness(tmdb: ["/3/tv/1399": [
            "id": 1399, "name": "Game of Thrones", "first_air_date": "2011-04-17",
            "external_ids": ["imdb_id": "tt0944947"],
            "seasons": [
                ["id": 3627, "season_number": 0, "name": "Specials", "episode_count": 5, "air_date": "2010-12-05"],
                ["id": 3624, "season_number": 1, "name": "Season 1", "episode_count": 10, "air_date": "2011-04-17"],
                ["id": 3625, "season_number": 2, "name": "Season 2", "episode_count": 8, "air_date": "2012-04-01"]
            ]
        ]])
        let seasons = try await catalog.tmdbService().getSeasons(id: "series-tmdb-1399", type: .series)
        try #require(seasons.map(\.seasonNumber).sorted() == [0, 1, 2], "fixture: \(seasons)")
        let item = MediaItem(id: "series-tmdb-1399", type: .series, title: "Game of Thrones", year: 2011, tmdbId: 1399)
        let text = SwiftUIViewDiagnosticHost.accessibleText(
            DetailFactsRow(mediaType: .series, item: item, seasons: seasons, contentRating: nil) { EmptyView() },
            width: 900, height: 200)
        #expect(text.contains("2 Seasons"), "\(text)")
        #expect(text.contains("18 Episodes"), "\(text)")
        #expect(!text.contains("3 Seasons") && !text.contains("23 Episodes"), "\(text)")
    }

    /// A guide where one numbered season does not state its episode count
    /// shows the season count but no episode total, rather than a short one.
    @Test func aPartialGuideShowsTheSeasonCountButNoEpisodeTotal() async throws {
        let catalog = LiveCatalogHarness(tmdb: ["/3/tv/1399": [
            "id": 1399, "name": "Game of Thrones", "first_air_date": "2011-04-17",
            "external_ids": ["imdb_id": "tt0944947"],
            "seasons": [
                ["id": 3627, "season_number": 0, "name": "Specials", "episode_count": 5],
                ["id": 3624, "season_number": 1, "name": "Season 1", "episode_count": 10],
                ["id": 3625, "season_number": 2, "name": "Season 2", "episode_count": 0]
            ]
        ]])
        let seasons = try await catalog.tmdbService().getSeasons(id: "series-tmdb-1399", type: .series)
        try #require(seasons.map(\.seasonNumber).sorted() == [0, 1, 2], "fixture: \(seasons)")
        let item = MediaItem(id: "series-tmdb-1399", type: .series, title: "Game of Thrones", year: 2011, tmdbId: 1399)
        let text = SwiftUIViewDiagnosticHost.accessibleText(
            DetailFactsRow(mediaType: .series, item: item, seasons: seasons, contentRating: nil) { EmptyView() },
            width: 900, height: 200)
        #expect(text.contains("2 Seasons"), "\(text)")
        #expect(!text.contains { $0.hasSuffix(" Episodes") || $0.hasSuffix(" Episode") }, "\(text)")
    }
}
#endif
