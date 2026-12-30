import Testing
@testable import VPStudio

/// OMDb's stand-in title ("Episode #1.2") takes TMDB's real title when the
/// same season and episode is known there; a real OMDb title is kept.
@Suite("Episode placeholder titles")
struct EpisodePlaceholderTitleTests {
    private func row(_ number: Int, _ title: String?, id: String, still: String? = nil) -> Episode {
        Episode(id: id, mediaId: "series-omdb-tt1", seasonNumber: 1, episodeNumber: number, title: title,
                overview: nil, airDate: nil, stillPath: still, runtime: 30)
    }

    @Test func aPlaceholderTakesTheRealTitleAndARealTitleStays() {
        let omdb = [row(1, "System", id: "o1"), row(2, "Episode #1.2", id: "o2")]
        let tmdb = [row(1, "Other", id: "t1", still: "/s1.jpg"), row(2, "Hands", id: "t2", still: "/s2.jpg")]
        #expect(MetadataEpisodeDetailPolicy.lacksDetails(row(2, "Episode #1.2", id: "x", still: "/a.jpg")))
        let merged = MetadataEpisodeDetailPolicy.merge(primary: omdb, details: tmdb)
        #expect(merged.map(\.title) == ["System", "Hands"])
        #expect(merged.map(\.id) == ["o1", "o2"])
    }
}
