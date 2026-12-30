import Foundation
import Testing
@testable import VPStudio

@Suite("Compatibility seek clock ownership")
struct KSPlayerSeekClockOwnershipTests {
    @Test func pendingSeekTargetsAreNotPlaybackProgressEvenAtTheWatchedThreshold() {
        // KSMEPlayer can return the pending target, not the last decoded PTS.
        // It can also still report the old PTS at the start of a seek.
        for clock in [19.25, 95.0] {
            #expect(PlayerViewPolicy.acceptedKSPlaybackTime(clock, isSeeking: true) == nil)
            #expect(PlayerViewPolicy.acceptedKSPlaybackTime(clock, reportedTime: clock, isSeeking: true) == nil)
        }
        #expect(PlayerViewPolicy.acceptedKSPlaybackTime(95.1, reportedTime: 95, isSeeking: false) == 95)
    }

    @Test func oldTicksAreDiscardedAfterForwardOrBackwardLanding() {
        #expect(PlayerViewPolicy.acceptedKSPlaybackTime(80, reportedTime: 60, isSeeking: false) == nil)
        #expect(PlayerViewPolicy.acceptedKSPlaybackTime(60, reportedTime: 80, isSeeking: false) == nil)
        #expect(PlayerViewPolicy.acceptedKSPlaybackTime(80.125, reportedTime: 80, isSeeking: false) == 80)
        #expect(PlayerViewPolicy.acceptedKSPlaybackTime(60.125, isSeeking: false) == 60.125)
    }

    @Test func invalidSamplesNeverReplaceThePresentedClock() {
        #expect(PlayerViewPolicy.acceptedKSPlaybackTime(.nan, reportedTime: 100, isSeeking: false) == nil)
        #expect(PlayerViewPolicy.acceptedKSPlaybackTime(98, reportedTime: .infinity, isSeeking: false) == nil)
        #expect(PlayerViewPolicy.acceptedKSPlaybackTime(-0.125, isSeeking: false) == nil)
    }

    @Test func terminalDurationCannotOverwriteTheLastRealSampleFromEitherClock() throws {
        for lastPresented in [12.0, 98.0] {
            let live = PlayerViewPolicy.acceptedKSPlaybackTime(lastPresented, duration: 100, isSeeking: false)
            let progress = try #require(live)
            let terminal = PlayerViewPolicy.acceptedKSPlaybackTime(lastPresented, reportedTime: 100,
                duration: 100, isSeeking: false)
            let polled = PlayerViewPolicy.acceptedKSPlaybackTime(100, duration: 100, isSeeking: false)
            #expect(terminal == nil)
            #expect(polled == nil)
            #expect(PlayerViewPolicy.acceptedKSPlaybackTime(101, duration: 100, isSeeking: false) == nil)
            let saved = try #require(PlayerWatchProgressPolicy.makeSnapshot(mediaId: "movie-tt1234567",
                episodeId: nil, mediaTitle: "Fixture", stream: Fixtures.stream(fileName: "Fixture.mkv"),
                currentTime: polled ?? terminal ?? progress, duration: 100))
            #expect(saved.progress == lastPresented)
            #expect(saved.isCompleted == (lastPresented == 98))
            #expect(PlayerViewStatePolicy.isPrematureKSPlayerFinish(
                lastObservedPlaybackTime: progress, duration: 100) == (lastPresented == 12))
        }
    }
}
