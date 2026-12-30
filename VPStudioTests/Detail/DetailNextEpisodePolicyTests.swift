import Testing
@testable import VPStudio

@Suite("DetailNextEpisodePolicy")
struct DetailNextEpisodePolicyTests {
    private func episode(_ season: Int, _ number: Int, id: String? = nil) -> Episode {
        Episode(
            id: id ?? "s\(season)e\(number)",
            mediaId: "show-1",
            seasonNumber: season,
            episodeNumber: number,
            title: "Episode \(number)"
        )
    }

    private func season(_ number: Int, count: Int = 10) -> Season {
        Season(
            id: number,
            seasonNumber: number,
            name: "Season \(number)",
            overview: nil,
            posterPath: nil,
            episodeCount: count,
            airDate: nil
        )
    }

    @Test("Next episode within the loaded season is preferred")
    func nextWithinSeason() {
        let episodes = [episode(1, 1), episode(1, 2), episode(1, 3)]
        let candidate = DetailNextEpisodePolicy.nextCandidate(
            selectedEpisode: episodes[1],
            currentEpisodes: episodes,
            seasons: [], nextSeasonEpisodes: [], mediaIDs: ["show-1"]
        )
        #expect(candidate?.seasonNumber == 1)
        #expect(candidate?.episodeNumber == 3)
        #expect(candidate?.episodeId == "s1e3")
    }

    @Test("Season finale falls back to the prefetched next season's first episode")
    func crossesSeasonBoundary() {
        let episodes = [episode(1, 1), episode(1, 2)] // E2 is the loaded finale
        let candidate = DetailNextEpisodePolicy.nextCandidate(
            selectedEpisode: episodes[1],
            currentEpisodes: episodes,
            seasons: [season(1, count: 2), season(2)], nextSeasonEpisodes: [episode(2, 1)], mediaIDs: ["show-1"]
        )
        #expect(candidate?.seasonNumber == 2)
        #expect(candidate?.episodeNumber == 1)
        #expect(candidate?.episodeId == "s2e1")
    }

    @Test("Season finale with no prefetched next season returns nil")
    func finaleWithoutPrefetchStops() {
        let episodes = [episode(1, 1), episode(1, 2)]
        let candidate = DetailNextEpisodePolicy.nextCandidate(
            selectedEpisode: episodes[1],
            currentEpisodes: episodes,
            seasons: [season(1, count: 2), season(2)], nextSeasonEpisodes: [], mediaIDs: ["show-1"]
        )
        #expect(candidate == nil)
    }

    @Test("Prefetched episode from a non-adjacent season is ignored")
    func ignoresNonAdjacentSeason() {
        let episodes = [episode(1, 1), episode(1, 2)]
        // A stale prefetch pointing two seasons ahead must not be treated as the successor.
        let candidate = DetailNextEpisodePolicy.nextCandidate(
            selectedEpisode: episodes[1],
            currentEpisodes: episodes,
            seasons: [season(1, count: 2), season(2), season(3)], nextSeasonEpisodes: [episode(3, 1)], mediaIDs: ["show-1"]
        )
        #expect(candidate == nil)
    }

    @Test("Mid-season selection ignores any prefetched next season")
    func midSeasonIgnoresPrefetch() {
        let episodes = [episode(1, 1), episode(1, 2), episode(1, 3)]
        let candidate = DetailNextEpisodePolicy.nextCandidate(
            selectedEpisode: episodes[0],
            currentEpisodes: episodes,
            seasons: [season(1), season(2)], nextSeasonEpisodes: [episode(2, 1)], mediaIDs: ["show-1"]
        )
        #expect(candidate?.seasonNumber == 1)
        #expect(candidate?.episodeNumber == 2)
    }

    @Test("prefetchSeasonNumber returns the immediately following season when present")
    func prefetchSeasonResolution() {
        let seasons = [season(1), season(2), season(3)]
        #expect(DetailNextEpisodePolicy.prefetchSeasonNumber(after: 1, seasons: seasons) == 2)
        #expect(DetailNextEpisodePolicy.prefetchSeasonNumber(after: 2, seasons: seasons) == 3)
        #expect(DetailNextEpisodePolicy.prefetchSeasonNumber(after: 3, seasons: seasons) == nil)
    }

    @Test("prefetchSeasonNumber returns nil when the next season is missing (e.g. specials gap)")
    func prefetchSeasonGap() {
        let seasons = [season(1), season(3)] // no season 2
        #expect(DetailNextEpisodePolicy.prefetchSeasonNumber(after: 1, seasons: seasons) == nil)
    }

    @Test func missingSecondEpisodeDoesNotSeedAutoplay() {
        let first = episode(1, 1)
        #expect(DetailNextEpisodePolicy.nextCandidate(selectedEpisode: first,
            currentEpisodes: [first, episode(1, 3)], seasons: [season(1, count: 3), season(2)],
            nextSeasonEpisodes: [episode(2, 1)], mediaIDs: ["show-1"]) == nil)
    }

    @Test("maximum season numbers do not overflow successor checks")
    func maximumSeasonDoesNotOverflow() {
        let finale = episode(Int.max, 1)
        #expect(DetailNextEpisodePolicy.nextCandidate(
            selectedEpisode: finale,
            currentEpisodes: [finale],
            seasons: [season(Int.min)], nextSeasonEpisodes: [episode(Int.min, 1)], mediaIDs: ["show-1"]
        ) == nil)
        #expect(DetailNextEpisodePolicy.prefetchSeasonNumber(
            after: Int.max,
            seasons: [season(Int.min)]
        ) == nil)
    }

    @Test func browserRequiresConsecutiveUnambiguousEpisodeFromTheSameSeries() {
        let current = episode(1, 1)
        let correct = episode(1, 2)
        var wrongSeries = episode(1, 2, id: "wrong-series")
        wrongSeries.mediaId = "show-2"
        let conflicting = episode(1, 2, id: "also-s1e2")
        func successor(_ episodes: [Episode]) -> Episode? {
            DetailNextEpisodePolicy.browserSuccessor(after: current, currentEpisodes: episodes,
                seasons: [season(1), season(2)], nextSeasonEpisodes: [episode(2, 1)], mediaIDs: ["show-1"])
        }
        #expect(successor([episode(1, 3), correct, current, wrongSeries]) == correct)
        #expect(successor([current, episode(1, 3), wrongSeries]) == nil)
        #expect(successor([current, correct, conflicting]) == nil)
        #expect(successor([correct]) == nil)
    }

    @Test func browserCrossesOnlyVerifiedFinaleToNextSeasonsFirstEpisode() {
        let current = episode(1, 2)
        let firstNext = episode(2, 1)
        var count = season(1)
        count.episodeCount = 2
        func successor(_ seasonInfo: Season, _ currentEpisodes: [Episode], _ next: [Episode]) -> Episode? {
            DetailNextEpisodePolicy.browserSuccessor(after: current, currentEpisodes: currentEpisodes,
                seasons: [seasonInfo, season(2)], nextSeasonEpisodes: next, mediaIDs: ["show-1"])
        }
        #expect(successor(count, [current], [episode(2, 2), firstNext]) == firstNext)
        #expect(successor(count, [current], [episode(2, 2)]) == nil)
        #expect(successor(season(1), [current], [firstNext]) == nil)
        #expect(successor(count, [episode(1, 4), current], [firstNext]) == nil)
        count.episodeCount = 0
        #expect(successor(count, [episode(1, 1), current], [firstNext]) == firstNext)
        #expect(successor(count, [current], [firstNext]) == nil)
    }
}
