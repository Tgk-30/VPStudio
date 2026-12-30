import Foundation
import Testing
@testable import VPStudio

/// Batch 50 (4b): "time left" on the Continue Watching card, the Home banner and
/// the episode row comes from the played file's saved duration, never from the
/// catalogue runtime the title page shows as a fact. Here the file is 10 minutes
/// and the catalogue says 2h 30m: every time-left label must read "3m left".
@Suite("Played-file time left")
struct PlayedFileTimeLeftTests {
    private let catalogRuntimeMinutes = 150

    /// A 10-minute file stopped at 7:00.
    private func history(episodeID: String? = nil) -> WatchHistory {
        WatchHistory(id: "h1", mediaId: "movie-tmdb-1", episodeId: episodeID, title: "Harbor",
                     progress: 420, duration: 600, watchedAt: Date(timeIntervalSince1970: 1_700_000_000),
                     isCompleted: false)
    }

    @Test func theContinueWatchingCardCountsFromThePlayedFile() {
        let remaining = ContinueWatchingCardPolicy.remainingSeconds(for: history())
        #expect(remaining == 180)
        #expect(ContinueWatchingCardPolicy.remainingLabel(seconds: remaining) == "3m left")
    }

    @Test func theHomeBannerCountsFromThePlayedFile() {
        let preview = MediaPreview(id: "movie-tmdb-1", type: .movie, title: "Harbor", year: 2009)
        let banner = DiscoverFeaturedPlaybackPresentation(continuation: (history: history(), preview: preview))
        #expect(banner.title == "Resume")
        #expect(banner.context == "3m left")
    }

    @Test func anInProgressEpisodeRowShowsTimeLeftNotTheCatalogueRuntime() {
        let playback = SeriesDetailPresentationPolicy.episodePlayback(history: history(episodeID: "tt1:1:1"), isWatched: false)
        #expect(playback.timingText(catalogRuntime: catalogRuntimeMinutes) == "3m left")
        // With nothing saved, the row states the catalogue runtime, and only that.
        let unwatched = SeriesDetailPresentationPolicy.episodePlayback(history: nil, isWatched: false)
        #expect(unwatched.timingText(catalogRuntime: catalogRuntimeMinutes) == "2h 30m")
    }
}
