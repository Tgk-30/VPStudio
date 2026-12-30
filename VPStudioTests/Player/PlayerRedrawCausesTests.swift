#if DEBUG
import Foundation
import Testing
@testable import VPStudio

/// The trace's answer to "what had the whole player worked out again".
@Suite("Player redraw causes", .serialized)
@MainActor
struct PlayerRedrawCausesTests {
    @Test func everyChangedValueIsCountedUnderItsOwnName() {
        var tally = PlayerRedrawCauses.Tally()
        for _ in 0..<3 { tally.add("PlayerView: _playbackState, \\VPPlayerEngine.currentTime changed.\n") }
        tally.add("PlayerView: \\VPPlayerEngine.currentTime changed.\nOther: _secret changed.\n")
        tally.add("PlayerView: @self changed.\n")
        tally.add("PlayerView: unchanged.\n")
        #expect(tally.take() == "main redraws 6: vpplayer engine current time 4x, playback state 3x, self 1x, unchanged 1x")
        #expect(tally.take() == nil, "every line starts from nothing")
    }

    @Test func aLongNameSurvivesTheLogsCleaner() throws {
        var tally = PlayerRedrawCauses.Tally()
        tally.add("PlayerView: _lastProvenDecodedVideoMediaTime, _didExhaustKSVideoRatioRetry, \\AppState.isImmersiveTransitionInFlight changed.\n")
        let taken = tally.take()
        let line = try #require(taken)
        #expect(line.contains("last proven decoded video media time 1x"), "\(line)")
        #expect(IndexerLogSanitizer.redactedMessage(line) == line)
    }

    /// The sentence is caught where SwiftUI says it, and the output is given back.
    @Test func theSentenceIsCaughtOnItsWayOut() {
        _ = PlayerRedrawCauses.takeLine()
        let before = fcntl(STDOUT_FILENO, F_GETFL)
        for _ in 0..<200 { PlayerRedrawCauses.note { print("PlayerView: _isScrubbing changed.") } }
        #expect(PlayerRedrawCauses.takeLine() == "main redraws 200: is scrubbing 200x")
        #expect(fcntl(STDOUT_FILENO, F_GETFL) == before, "the standard output is not the one it was")
        PlayerRedrawCauses.note {}
        #expect(PlayerRedrawCauses.takeLine() == nil)
    }
}
#endif
