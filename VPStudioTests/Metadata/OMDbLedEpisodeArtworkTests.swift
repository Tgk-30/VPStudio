#if os(visionOS)
import Foundation
import SwiftUI
import Testing
@testable import VPStudio

/// From a live-data review; recorded-shape OMDb and TMDB replies through
/// LiveCatalogHarness, no network, no keys.
@MainActor
@Suite("OMDb-led guide uses TMDB episode details", .serialized)
struct OMDbLedEpisodeArtworkTests {
    // MARK: (3) Episode cards describe the episode

    /// OMDb lists the season without stills, runtimes or synopses, and one
    /// episode without a date; TMDB has them for the same episodes. The OMDb-led
    /// guide fills only what OMDb left empty, from TMDB's same episode, and
    /// keeps OMDb's own title and date. A released episode only TMDB lists is added.
    @Test func anOMDbLedGuideFillsOnlyEmptyEpisodeDetailsFromTMDBsSameEpisode() async throws {
        let rows: [[String: Any]] = [
            ["id": 63056, "season_number": 1, "show_id": 1399, "episode_number": 1, "name": "Winter Is Coming",
             "overview": "TMDB synopsis one.", "air_date": "2011-04-17", "still_path": "/still-s1e1.jpg", "runtime": 62],
            ["id": 63057, "season_number": 1, "show_id": 1399, "episode_number": 2, "name": "The Kingsroad (TMDB)",
             "overview": "TMDB synopsis two.", "air_date": "2011-04-25", "still_path": "/still-s1e2.jpg", "runtime": 56],
            ["id": 63058, "season_number": 1, "show_id": 1399, "episode_number": 3, "name": "Lord Snow",
             "overview": "Not in OMDb's list.", "air_date": "2011-05-01", "still_path": "/still-s1e3.jpg", "runtime": 58]
        ]
        let series: [String: Any] = [
            "id": 1399, "name": "Game of Thrones", "first_air_date": "2011-04-17",
            "poster_path": "/series-poster.jpg", "external_ids": ["imdb_id": "tt0944947"],
            "seasons": [["id": 3624, "season_number": 1, "name": "Season 1", "episode_count": 2]]
        ]
        let catalog = LiveCatalogHarness(
            tmdb: [
                "/3/find/tt0944947": ["movie_results": [], "tv_results": [[
                    "id": 1399, "name": "Game of Thrones", "first_air_date": "2011-04-17", "media_type": "tv"]]],
                "/3/tv/1399": series,
                "/3/tv/1399/external_ids": ["id": 1399, "imdb_id": "tt0944947"],
                "/3/tv/1399/season/1": ["id": 3624, "season_number": 1, "episodes": rows]
            ],
            omdb: [
                "tt0944947": ["Title": "Game of Thrones", "Year": "2011–2019", "Type": "series", "imdbID": "tt0944947",
                              "totalSeasons": "1", "Poster": "https://m.media-amazon.com/images/M/series.jpg",
                              "Response": "True"],
                "tt0944947/season/1": ["Title": "Game of Thrones", "Season": "1", "totalSeasons": "1", "Response": "True",
                    "Episodes": [
                        ["Title": "Winter Is Coming", "Released": "N/A", "Episode": "1", "imdbRating": "8.9", "imdbID": "tt1480055"],
                        ["Title": "The Kingsroad", "Released": "2011-04-24", "Episode": "2", "imdbRating": "8.6", "imdbID": "tt1668746"]
                    ]]
            ])
        let provider = catalog.composite()
        // OMDb's rows come back exactly as OMDb gave them.
        let listed = try await provider.getEpisodes(id: "series-omdb-tt0944947", type: .series, season: 1)
        try #require(listed.map(\.episodeNumber) == [1, 2, 3], "\(listed)")
        #expect(listed.prefix(2).allSatisfy { $0.stillPath == nil && $0.runtime == nil })
        let episodes = await provider.fillEpisodeDetails(listed, id: "series-omdb-tt0944947", type: .series, season: 1)
        #expect(episodes.map(\.id) == listed.map(\.id) && episodes.map(\.mediaId) == listed.map(\.mediaId))
        #expect(episodes.map(\.episodeNumber) == [1, 2, 3])
        #expect(episodes.last?.id == "series-omdb-tt0944947-s01e03")
        #expect(episodes.map(\.stillPath) == ["/still-s1e1.jpg", "/still-s1e2.jpg", "/still-s1e3.jpg"], "reads: \(catalog.reads)")
        #expect(episodes.map(\.runtime) == [62, 56, 58])
        #expect(episodes.map(\.overview) == ["TMDB synopsis one.", "TMDB synopsis two.", "Not in OMDb's list."])
        // OMDb's own values stay: episode 1 had no date, episode 2 had one.
        #expect(episodes.map(\.airDate) == ["2011-04-17", "2011-04-24", "2011-05-01"])
        #expect(episodes.map(\.title) == ["Winter Is Coming", "The Kingsroad", "Lord Snow"])
    }

    /// When TMDB cannot supply the season, OMDb's rows stay exactly as they were.
    @Test func aFailedTMDBSeasonLeavesOMDbsRowsAsTheyWere() async throws {
        let catalog = LiveCatalogHarness(
            tmdb: ["/3/find/tt0944947": ["movie_results": [], "tv_results": [[
                "id": 1399, "name": "Game of Thrones", "first_air_date": "2011-04-17", "media_type": "tv"]]],
                   "/3/tv/1399": ["id": 1399, "name": "Game of Thrones", "external_ids": ["imdb_id": "tt0944947"]]],
            omdb: [
                "tt0944947": ["Title": "Game of Thrones", "Year": "2011–2019", "Type": "series", "imdbID": "tt0944947",
                              "totalSeasons": "1", "Response": "True"],
                "tt0944947/season/1": ["Title": "Game of Thrones", "Season": "1", "totalSeasons": "1", "Response": "True",
                    "Episodes": [["Title": "Winter Is Coming", "Released": "2011-04-17", "Episode": "1", "imdbID": "tt1480055"]]]
            ])
        let provider = catalog.composite()
        let rows = try await provider.getEpisodes(id: "series-omdb-tt0944947", type: .series, season: 1)
        try #require(rows.count == 1)
        let filled = await provider.fillEpisodeDetails(rows, id: "series-omdb-tt0944947", type: .series, season: 1)
        #expect(filled == rows, "reads: \(catalog.reads)")
    }
}
#endif
