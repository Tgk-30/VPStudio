import Foundation
import Testing
@testable import VPStudio

/// Live-data review, batch 4: series counts and episode details.
@Suite("Live data batch 4")
struct LiveDataBatch4Tests {
    private func season(_ number: Int, episodes: Int) -> Season {
        Season(id: 100 + number, seasonNumber: number, name: number == 0 ? "Specials" : "Season \(number)",
               overview: nil, posterPath: nil, episodeCount: episodes, airDate: nil)
    }

    @Test func specialsAreNotASeasonAndAPartialGuideClaimsNoTotal() {
        let complete = SeriesDetailPresentationPolicy.seriesCounts([season(0, episodes: 5), season(1, episodes: 10),
                                                                    season(2, episodes: 8)])
        #expect(complete.seasons == "2 Seasons" && complete.episodes == "18 Episodes")
        let partial = SeriesDetailPresentationPolicy.seriesCounts([season(0, episodes: 1), season(1, episodes: 1),
                                                                   season(2, episodes: 0)])
        #expect(partial.seasons == "2 Seasons" && partial.episodes == nil)
        let specialsOnly = SeriesDetailPresentationPolicy.seriesCounts([season(0, episodes: 3)])
        #expect(specialsOnly.seasons == nil && specialsOnly.episodes == nil)
    }

    @Test func episodeDetailsFillOnlyWhatThePrimaryGuideLeftEmpty() {
        let primary = [
            Episode(id: "omdb-1", mediaId: "series-omdb-tt1", seasonNumber: 1, episodeNumber: 1, title: "Pilot",
                    overview: nil, airDate: "2020-01-01", stillPath: nil, runtime: nil),
            Episode(id: "omdb-2", mediaId: "series-omdb-tt1", seasonNumber: 1, episodeNumber: 2, title: "Two",
                    overview: "Own synopsis", airDate: nil, stillPath: "/own.jpg", runtime: 40),
        ]
        let tmdb = [
            Episode(id: "t-1", mediaId: "series-tmdb-9", seasonNumber: 1, episodeNumber: 1, title: "Other title",
                    overview: "TMDB synopsis", airDate: "2020-02-02", stillPath: "/s1.jpg", runtime: 50),
            Episode(id: "t-2", mediaId: "series-tmdb-9", seasonNumber: 1, episodeNumber: 2, title: "Other",
                    overview: "TMDB two", airDate: "2020-02-09", stillPath: "/s2.jpg", runtime: 55),
        ]
        let merged = MetadataEpisodeDetailPolicy.merge(primary: primary, details: tmdb)
        #expect(merged.map(\.id) == ["omdb-1", "omdb-2"])
        #expect(merged.map(\.title) == ["Pilot", "Two"])
        #expect(merged[0].stillPath == "/s1.jpg" && merged[0].runtime == 50 && merged[0].overview == "TMDB synopsis")
        #expect(merged[0].airDate == "2020-01-01")
        #expect(merged[1].stillPath == "/own.jpg" && merged[1].runtime == 40 && merged[1].overview == "Own synopsis")
        #expect(merged[1].airDate == "2020-02-09")
        // Another season's row with the same number is not this episode.
        let wrongSeason = tmdb.map { var row = $0; row.seasonNumber = 2; return row }
        #expect(MetadataEpisodeDetailPolicy.merge(primary: primary, details: wrongSeason) == primary)
    }
}
