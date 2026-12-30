import Testing
@testable import VPStudio

/// An episode card speaks its number and title, then watched state, time and
/// selection; an OMDb placeholder title is not read out.
@Suite("Episode spoken label")
struct EpisodeSpokenLabelTests {
    @Test func numberTitleThenStateAndTime() {
        #expect(SeriesDetailPresentationPolicy.episodeAccessibilityLabel(episodeNumber: 1, title: "System")
            == "Episode 1, System")
        #expect(SeriesDetailPresentationPolicy.episodeAccessibilityLabel(episodeNumber: 2, title: "Episode #1.2")
            == "Episode 2")
        #expect(SeriesDetailPresentationPolicy.episodeAccessibilityLabel(episodeNumber: 3, title: nil) == "Episode 3")
        #expect(SeriesDetailPresentationPolicy.episodeAccessibilityValue(state: .notWatched, isSelected: true,
                                                                         remaining: "28m")
            == "\(DetailWatchStatusState.notWatched.label), 28m, selected")
    }
}
