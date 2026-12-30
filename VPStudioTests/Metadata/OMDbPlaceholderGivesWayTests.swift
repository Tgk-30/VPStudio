#if os(visionOS)
import Foundation
import Testing
@testable import VPStudio

/// With both keys, OMDb's stand-in rows ("Episode #S.E") never sit beside or
/// in place of a real episode, and a real row is never dropped. The guide is
/// read the way the title page reads it: the rows, then the TMDB fill.
/// HELD: the tree keeps OMDb's placeholder title when TMDB lists the real episode.
@Suite("OMDb placeholder gives way to the real episode")
struct OMDbPlaceholderGivesWayTests {
    private static let tmdbRows: [[String: Any]] = [
        ["id": 63056, "season_number": 1, "show_id": 1399, "episode_number": 1, "name": "Winter Is Coming",
         "air_date": "2011-04-17", "still_path": "/s1e1.jpg", "runtime": 62, "overview": "One."],
        ["id": 63057, "season_number": 1, "show_id": 1399, "episode_number": 2, "name": "The Kingsroad",
         "air_date": "2011-04-24", "still_path": "/s1e2.jpg", "runtime": 56, "overview": "Two."],
        ["id": 63058, "season_number": 1, "show_id": 1399, "episode_number": 3, "name": "Lord Snow",
         "air_date": "2011-05-01", "still_path": "/s1e3.jpg", "runtime": 58, "overview": "Three."]
    ]

    private static func harness(omdbEpisodes: [[String: String]]) -> LiveCatalogHarness {
        LiveCatalogHarness(
            tmdb: [
                "/3/find/tt0944947": ["movie_results": [], "tv_results": [[
                    "id": 1399, "name": "Game of Thrones", "first_air_date": "2011-04-17", "media_type": "tv"]]],
                "/3/tv/1399": ["id": 1399, "name": "Game of Thrones", "first_air_date": "2011-04-17",
                               "external_ids": ["imdb_id": "tt0944947"],
                               "seasons": [["id": 3624, "season_number": 1, "name": "Season 1", "episode_count": 3]]],
                "/3/tv/1399/external_ids": ["id": 1399, "imdb_id": "tt0944947"],
                "/3/tv/1399/season/1": ["id": 3624, "season_number": 1, "episodes": tmdbRows]
            ],
            omdb: [
                "tt0944947": ["Title": "Game of Thrones", "Year": "2011–2019", "Type": "series",
                              "imdbID": "tt0944947", "totalSeasons": "1", "Response": "True"],
                "tt0944947/season/1": ["Title": "Game of Thrones", "Season": "1", "totalSeasons": "1",
                                       "Episodes": omdbEpisodes, "Response": "True"]
            ])
    }

    private static func guide(_ omdbEpisodes: [[String: String]]) async throws -> (listed: [Episode], filled: [Episode]) {
        let provider = harness(omdbEpisodes: omdbEpisodes).composite()
        let listed = try await provider.getEpisodes(id: "series-omdb-tt0944947", type: .series, season: 1)
        let filled = await provider.fillEpisodeDetails(listed, id: "series-omdb-tt0944947", type: .series, season: 1)
        return (listed, filled)
    }

    /// OMDb has only a placeholder for number 2, and TMDB has the real
    /// episode 2: the guide lists the real episode, not "Episode #1.2".
    @Test func aPlaceholderGivesWayToTMDBsRealEpisodeWithTheSameNumber() async throws {
        let (_, filled) = try await Self.guide([
            ["Title": "Winter Is Coming", "Released": "2011-04-17", "Episode": "1", "imdbID": "tt1480055"],
            ["Title": "Episode #1.2", "Released": "N/A", "Episode": "2", "imdbID": "tt9900002"]
        ])
        #expect(filled.map(\.episodeNumber) == [1, 2, 3])
        #expect(!filled.contains { MetadataEpisodeDetailPolicy.isPlaceholderTitle($0.title) },
                "\(filled.map { $0.title ?? "nil" })")
        #expect(filled[1].title == "The Kingsroad" && filled[1].stillPath == "/s1e2.jpg" && filled[1].id == "episode-omdb-tt9900002")
    }
}
#endif
