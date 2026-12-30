import Testing
import Foundation
@testable import VPStudio

@Suite("EpisodeTokenMatcher")
struct EpisodeTokenMatcherTests {

    @Test func contextFromQueryParsesSEFormat() {
        let context = EpisodeTokenMatcher.context(fromQuery: "The.Show.S02E05.1080p")
        #expect(context?.season == 2)
        #expect(context?.episode == 5)
    }

    @Test func contextFromQueryParsesLowercaseSE() {
        let context = EpisodeTokenMatcher.context(fromQuery: "the.show.s12e99.webdl")
        #expect(context?.season == 12)
        #expect(context?.episode == 99)
    }

    @Test func contextFromQueryParsesXFormat() {
        let context = EpisodeTokenMatcher.context(fromQuery: "Show.Name.3x04.HDTV")
        #expect(context?.season == 3)
        #expect(context?.episode == 4)
    }

    @Test func contextFromQueryParsesWordFormat() {
        let context = EpisodeTokenMatcher.context(fromQuery: "Show Name Season 1 Episode 7")
        #expect(context?.season == 1)
        #expect(context?.episode == 7)
    }

    @Test func contextFromQueryReturnsNilForNoMatch() {
        let context = EpisodeTokenMatcher.context(fromQuery: "A.Movie.2024.1080p")
        #expect(context == nil)
    }

    @Test func contextFromQueryReturnsNilForEmptyString() {
        let context = EpisodeTokenMatcher.context(fromQuery: "")
        #expect(context == nil)
    }

    @Test func matchesReturnsTrueForExactMatch() {
        #expect(EpisodeTokenMatcher.matches(title: "Show.S01E05", season: 1, episode: 5))
    }

    @Test func matchesReturnsFalseForWrongSeason() {
        #expect(!EpisodeTokenMatcher.matches(title: "Show.S01E05", season: 2, episode: 5))
    }

    @Test func matchesReturnsFalseForWrongEpisode() {
        #expect(!EpisodeTokenMatcher.matches(title: "Show.S01E05", season: 1, episode: 6))
    }

    @Test func matchesReturnsFalseForNoTokens() {
        #expect(!EpisodeTokenMatcher.matches(title: "A.Movie.2024", season: 1, episode: 1))
    }

    @Test func matchesIfPresentReturnsTrueWhenNoTokens() {
        #expect(EpisodeTokenMatcher.matchesIfPresent(title: "A.Movie.2024", season: 1, episode: 1))
    }

    @Test func matchesIfPresentReturnsTrueForExactMatch() {
        #expect(EpisodeTokenMatcher.matchesIfPresent(title: "Show.S01E05", season: 1, episode: 5))
    }

    @Test func matchesIfPresentReturnsFalseForMismatch() {
        #expect(!EpisodeTokenMatcher.matchesIfPresent(title: "Show.S01E05", season: 2, episode: 5))
    }

    @Test func handlesSingleDigitSeason() {
        let context = EpisodeTokenMatcher.context(fromQuery: "S1E1")
        #expect(context?.season == 1)
        #expect(context?.episode == 1)
    }

    @Test func handlesDoubleDigitSeason() {
        let context = EpisodeTokenMatcher.context(fromQuery: "S99E123")
        #expect(context?.season == 99)
        #expect(context?.episode == 123)
    }

    @Test func doesNotMatchStandaloneNumbersAsSeasonEpisode() {
        // "1080p" should not be parsed as season 10 episode 80
        let context = EpisodeTokenMatcher.context(fromQuery: "Movie.1080p.BluRay")
        #expect(context == nil)
    }

    // MARK: - Non-whitespace SxxExx separators

    @Test func matchesWithDotSeparatorBetweenSeasonAndEpisode() {
        #expect(EpisodeTokenMatcher.matches(title: "Show.S01.E05.1080p", season: 1, episode: 5))
    }

    @Test func matchesWithHyphenSeparatorBetweenSeasonAndEpisode() {
        #expect(EpisodeTokenMatcher.matches(title: "Show.S01-E05", season: 1, episode: 5))
    }

    @Test func matchesWithUnderscoreSeparatorBetweenSeasonAndEpisode() {
        #expect(EpisodeTokenMatcher.matches(title: "Show_S01_E05", season: 1, episode: 5))
    }

    // MARK: - Multi-episode ranges

    @Test func longSeriesUseTheWholeEpisodeInFileSubtitleAndChapterClaims() {
        let name = "Orbit.S01E1001.1080p"
        #expect(EpisodeTokenMatcher.fileClaim(title: name, season: 1, episode: 1001) == .standalone)
        #expect(EpisodeTokenMatcher.fileClaim(title: name, season: 1, episode: 100) == .conflicts)
        #expect(EpisodeTokenMatcher.hasStandaloneClockClaim(name, season: 1, episode: 1001))
        #expect(!EpisodeTokenMatcher.hasStandaloneClockClaim(name + ".S01E100", season: 1, episode: 1001))
        #expect(EpisodeTokenMatcher.authoredEpisodeHeader("Episode 1001", season: 1) == 1001)
        #expect(EpisodeTokenMatcher.authoredEpisodeHeader("S01E10000", season: 1) == 10_000)
        #expect(EpisodeTokenMatcher.authoredEpisodeHeader("S01E10001", season: 1) == nil)
        #expect(EpisodeTokenMatcher.combinedEpisodeLabel(inFileName: "Orbit.S01E999-E1001.1080p.mkv")
                == "Season 1 · Episodes 999–1001")
        #expect(!EpisodeTokenMatcher.matches(title: "Orbit.S01E1079-1080p", season: 1, episode: 1080))
        #expect(EpisodeTokenMatcher.context(fromQuery: "Orbit.1920x1080") == nil)
        #expect(EpisodeTokenMatcher.context(fromQuery: "Orbit.S01E1080p") == nil)
    }

    @Test func combinedEpisodeLabelKeepsGapsAndUsesTheBasename() {
        #expect(EpisodeTokenMatcher.combinedEpisodeLabel(inFileName: "/Season.S03E01-E04/Show.S02E04.mkv") == nil)
        #expect(EpisodeTokenMatcher.combinedEpisodeLabel(inFileName: "Show.S02E01E04E07.mkv")
            == "Season 2 · Episodes 1, 4, 7")
        #expect(EpisodeTokenMatcher.combinedEpisodeLabel(inFileName: "Show.S02E01-E03E02E05.mkv")
            == "Season 2 · Episodes 1–3, 5")
        #expect(EpisodeTokenMatcher.combinedEpisodeLabel(inFileName: "Show.S02E01E03E05E07.mkv")
            == "Season 2 · Episodes 1, 3, 5 and more")
        #expect(EpisodeTokenMatcher.combinedEpisodeLabel(inFileName: "Show.S02E04E04.mkv") == nil)
        #expect(EpisodeTokenMatcher.combinedEpisodeLabel(inFileName: "Show.S02E04-720.mkv") == nil)
    }

    @Test func matchesBothEpisodesInGluedMultiEpisodeRelease() {
        // S01E01E02 covers episodes 1 and 2.
        #expect(EpisodeTokenMatcher.matches(title: "Show.S01E01E02.1080p", season: 1, episode: 1))
        #expect(EpisodeTokenMatcher.matches(title: "Show.S01E01E02.1080p", season: 1, episode: 2))
    }

    @Test func explicitEpisodeListsCoverAllNamedEpisodesButNeverFillAGap() {
        let title = "Show.S02E01.E04_E08.1080p"
        for episode in [1, 4, 8] {
            #expect(EpisodeTokenMatcher.matches(title: title, season: 2, episode: episode))
            #expect(EpisodeTokenMatcher.matchesLeadingToken(in: "S02E01.E04_E08.1080p"[...], season: 2, episode: episode))
        }
        for episode in [2, 3, 5, 6, 7, 9] {
            #expect(!EpisodeTokenMatcher.matchesIfPresent(title: title, season: 2, episode: episode))
        }
        #expect(EpisodeTokenMatcher.context(fromQuery: title) == .init(season: 2, episode: 1))
        #expect(!EpisodeTokenMatcher.matches(title: title, season: 4, episode: 8))
    }

    @Test func explicitListAndRealRangesCanCoexistWithoutCrossingAnotherSeason() {
        let title = "Show.S02E01E04-E06_E09.S03E10"
        for episode in [1, 4, 5, 6, 9] {
            #expect(EpisodeTokenMatcher.matches(title: title, season: 2, episode: episode))
        }
        for episode in [2, 3, 7, 8, 10] {
            #expect(!EpisodeTokenMatcher.matches(title: title, season: 2, episode: episode))
        }
        #expect(EpisodeTokenMatcher.matches(title: "Show.S02E01.to.E05", season: 2, episode: 3))
    }

    @Test func malformedOrOversizedContinuationCannotSmuggleInEpisodeNumbers() {
        let list = "Show.S02" + (1...70).map { "E\($0)" }.joined()
        #expect(EpisodeTokenMatcher.matches(title: list, season: 2, episode: 33))
        #expect(!EpisodeTokenMatcher.matchesIfPresent(title: list, season: 2, episode: 34))
        // Also bound a single range across repeated connectors.
        #expect(EpisodeTokenMatcher.matches(title: "Show.S02E01-20-40", season: 2, episode: 20))
        #expect(!EpisodeTokenMatcher.matches(title: "Show.S02E01-20-40", season: 2, episode: 21))
        #expect(!EpisodeTokenMatcher.matches(title: "Show.S02E01E0200", season: 2, episode: 20))
        #expect(!EpisodeTokenMatcher.matches(title: "Show.S02E01-480p", season: 2, episode: 4))
    }

    @Test func matchesHyphenatedMultiEpisodeRange() {
        #expect(EpisodeTokenMatcher.matches(title: "Show.S02E05-E07", season: 2, episode: 6))
        #expect(EpisodeTokenMatcher.matches(title: "Show.S02E05-07", season: 2, episode: 7))
    }

    @Test func doesNotExtendRangeIntoNextEpisode() {
        #expect(!EpisodeTokenMatcher.matches(title: "Show.S01E01E02", season: 1, episode: 3))
    }

    @Test func resolutionAfterEpisodeIsNotTreatedAsRange() {
        // "S01E02-480p": the 480 must not be read as an episode-range end.
        #expect(EpisodeTokenMatcher.matches(title: "Show.S01E02-480p", season: 1, episode: 2))
        #expect(!EpisodeTokenMatcher.matches(title: "Show.S01E02-480p", season: 1, episode: 5))
        #expect(!EpisodeTokenMatcher.matches(title: "Show.S01E02.1080p", season: 1, episode: 80))
    }

    @Test func releaseGroupSuffixIsNotTreatedAsRange() {
        #expect(EpisodeTokenMatcher.matches(title: "Show.S01E02-GRP", season: 1, episode: 2))
        #expect(!EpisodeTokenMatcher.matches(title: "Show.S01E02-GRP", season: 1, episode: 3))
    }

    @Test func bareResolutionAfterHyphenIsNotTreatedAsGiantRange() {
        // "S01E02-720" (a resolution written without the trailing "p") must not
        // be read as episodes 2...720.
        #expect(EpisodeTokenMatcher.matches(title: "Show.S01E02-720", season: 1, episode: 2))
        #expect(!EpisodeTokenMatcher.matches(title: "Show.S01E02-720", season: 1, episode: 400))
        #expect(!EpisodeTokenMatcher.matches(title: "Show.S01E02-480", season: 1, episode: 300))
    }

    @Test func plausibleMultiEpisodeSpanStillMatches() {
        // A genuine consecutive-episode file within the sane span is still honored.
        #expect(EpisodeTokenMatcher.matches(title: "Show.S01E01-E10", season: 1, episode: 7))
        #expect(EpisodeTokenMatcher.matches(title: "Show.S01E01-E24", season: 1, episode: 24))
    }
}
