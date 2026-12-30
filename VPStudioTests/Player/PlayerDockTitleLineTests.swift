import Testing
@testable import VPStudio

/// Candidate 68: with a series the dock's title block was four cramped lines ("Severance /
/// S01E02 / 2022 · 8.6 IMDb · Episode · 3m / Opening"). It is two now: this line, then the
/// chapter; the facts are in the ⓘ Details panel. This checks the first line's words only (not
/// mounted: the block is part of the player's dock).
@Suite("Dock title line")
struct PlayerDockTitleLineTests {
    @Test func aSeriesEpisodeIsOneLineWithTheCodeAndItsName() throws {
        let coordinate = try #require(EpisodePlaybackCoordinate(season: 1, episode: 2))
        #expect(PlayerDockTitleLine.text(title: "Severance", coordinate: coordinate, episodeTitle: "Half Loop")
                == "Severance · S1 E2 · Half Loop")
    }

    @Test func anEpisodeNamedOnlyByItsCodeIsNotRepeated() throws {
        let coordinate = try #require(EpisodePlaybackCoordinate(season: 1, episode: 2))
        #expect(PlayerDockTitleLine.text(title: "Severance", coordinate: coordinate, episodeTitle: "S01E02")
                == "Severance · S1 E2")
        #expect(PlayerDockTitleLine.isCodeOnly("s1 e2") && !PlayerDockTitleLine.isCodeOnly("Half Loop"))
    }

    /// What the title page really hands over (candidate 95: "Severance · S1 E4 · S01E04 - The You You Are").
    @Test func aNameSavedWithItsCodeSaysTheCodeOnce() throws {
        let coordinate = try #require(EpisodePlaybackCoordinate(season: 1, episode: 4))
        let saved = try #require(PlayerEpisodeDisplayPolicy.label(season: 1, episode: 4, title: "The You You Are"))
        #expect(PlayerDockTitleLine.text(title: "Severance", coordinate: coordinate, episodeTitle: saved)
                == "Severance · S1 E4 · The You You Are")
        #expect(PlayerPauseScreenContent.episodeLine(coordinate: coordinate, episodeTitle: saved, seriesTitle: "Severance")
                == "S1 · E4 · The You You Are")
        // The code is the only number when no episode is known, and a name may begin like one.
        #expect(PlayerDockTitleLine.text(title: "Severance", coordinate: nil, episodeTitle: saved)
                == "Severance · S01E04 - The You You Are")
        #expect(PlayerDockTitleLine.nameWithoutCode("S1E1000 Miles") == "S1E1000 Miles")
        #expect(PlayerDockTitleLine.nameWithoutCode("S01E04") == nil)
    }

    @Test func aMovieIsJustItsTitle() {
        #expect(PlayerDockTitleLine.text(title: "Harbor", coordinate: nil, episodeTitle: nil) == "Harbor")
        #expect(PlayerDockTitleLine.text(title: "Harbor", coordinate: nil, episodeTitle: "Harbor") == "Harbor")
    }
}
