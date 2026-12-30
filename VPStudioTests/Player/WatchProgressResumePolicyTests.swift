import Foundation
import Testing
@testable import VPStudio

@Suite("Watch Progress Resume Policy")
struct WatchProgressResumePolicyTests {
    @Test func returnsNilWhenNoHistoryExists() {
        #expect(WatchProgressResumePolicy.resumeTime(for: nil) == nil)
    }

    @Test func returnsNilForVeryShortProgress() {
        let history = WatchHistory(
            id: "movie-progress",
            mediaId: "movie",
            episodeId: nil,
            title: "Movie",
            progress: 8,
            duration: 7_200,
            quality: "1080p",
            debridService: "rd",
            streamURL: nil,
            watchedAt: Date(),
            isCompleted: false
        )
        #expect(WatchProgressResumePolicy.resumeTime(for: history) == nil)
    }

    @Test func returnsNilWhenTitleIsEssentiallyCompleted() {
        let history = WatchHistory(
            id: "movie-progress",
            mediaId: "movie",
            episodeId: nil,
            title: "Movie",
            progress: 6_900,
            duration: 7_000,
            quality: "1080p",
            debridService: "rd",
            streamURL: nil,
            watchedAt: Date(),
            isCompleted: true
        )
        #expect(WatchProgressResumePolicy.resumeTime(for: history) == nil)
    }

    @Test func episodesHaveAnEarlyCheckpointButAJustOpenedEpisodeDoesNotResume() {
        let blank = Fixtures.watchHistory(episodeId: "s01e01", progress: 0.999, duration: 2_700)
        let episode = Fixtures.watchHistory(episodeId: "s01e01", progress: 1, duration: 2_700)
        let shortEpisode = Fixtures.watchHistory(episodeId: "s01e01", progress: 1, duration: 4)
        let finished = Fixtures.watchHistory(episodeId: "s01e01", progress: 3.6, duration: 4)
        let movie = Fixtures.watchHistory(progress: 1, duration: 2_700)
        #expect(WatchProgressResumePolicy.resumeTime(for: blank) == nil)
        #expect(WatchProgressResumePolicy.resumeTime(for: episode) == 1)
        #expect(WatchProgressResumePolicy.resumeTime(for: shortEpisode) == 1)
        #expect(WatchProgressResumePolicy.resumeTime(for: finished) == nil)
        #expect(WatchProgressResumePolicy.resumeTime(for: movie) == nil)
    }

    @Test func returnsMidPlaybackProgressForResume() {
        let history = WatchHistory(
            id: "episode-progress",
            mediaId: "show",
            episodeId: "s01e03",
            title: "Episode",
            progress: 1_425,
            duration: 3_600,
            quality: "1080p",
            debridService: "rd",
            streamURL: nil,
            watchedAt: Date(),
            isCompleted: false
        )

        let resume = WatchProgressResumePolicy.resumeTime(for: history)
        #expect(resume == 1_425)
    }

    @Test func returnsProgressWhenDurationIsUnavailable() {
        let history = WatchHistory(
            id: "live-progress",
            mediaId: "live",
            episodeId: nil,
            title: "Unknown Duration",
            progress: 120,
            duration: 0,
            quality: "1080p",
            debridService: "rd",
            streamURL: nil,
            watchedAt: Date(),
            isCompleted: false
        )

        #expect(WatchProgressResumePolicy.resumeTime(for: history) == 120)
    }

    @Test func rejectsMutatedNonFiniteProgressValues() {
        var history = WatchHistory(
            id: "movie-progress",
            mediaId: "movie",
            episodeId: nil,
            title: "Movie",
            progress: 120,
            duration: 3_600,
            quality: "1080p",
            debridService: "rd",
            streamURL: nil,
            watchedAt: Date(),
            isCompleted: false
        )
        history.progress = .infinity
        #expect(WatchProgressResumePolicy.resumeTime(for: history) == nil)
    }
}
