import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@Suite("Shared accessible player timeline")
struct PlayerAccessibleSeekTests {
    @Test(arguments: PlayerControlPreferences.seekIntervals)
    func adjustmentRespectsEverySavedIntervalWithoutRoundingFrames(_ configured: Int) {
        var preferences = PlayerControlPreferences.standard
        preferences.seekInterval = configured
        let restored = PlayerControlPreferences.decode(preferences.encoded)
        let current = 57.375
        let forward = PlayerViewPolicy.scrubberAdjustmentTarget(.increment, currentTime: current,
            duration: 150, seekInterval: restored.seekInterval)
        let backward = PlayerViewPolicy.scrubberAdjustmentTarget(.decrement, currentTime: current,
            duration: 150, seekInterval: restored.seekInterval)
        #expect(forward == current + Double(configured))
        #expect(backward == current - Double(configured))
    }

    @Test func adjustmentClampsOnceAndDoesNotSeekAgainAtAnEndpoint() {
        func target(_ direction: AccessibilityAdjustmentDirection, from: Double) -> Double? {
            PlayerViewPolicy.scrubberAdjustmentTarget(direction, currentTime: from, duration: 100, seekInterval: 30)
        }
        #expect(target(.increment, from: 93.5) == 100)
        #expect(target(.increment, from: 100) == nil)
        #expect(target(.increment, from: 110) == nil)
        #expect(target(.decrement, from: 6.5) == 0)
        #expect(target(.decrement, from: 0) == nil)
        #expect(target(.decrement, from: -4) == nil)
        #expect(target(.increment, from: -4) == 30)
        #expect(target(.decrement, from: 110) == 70)
    }

    @Test(arguments: [Double.zero, -1, .infinity, .nan, Double(Int.max)])
    func unavailableDurationDoesNotCreateAnAccessibleSeek(_ duration: Double) {
        #expect(PlayerViewPolicy.scrubberAdjustmentTarget(.increment, currentTime: 30,
            duration: duration, seekInterval: 30) == nil)
    }

    @Test func invalidPlaybackTimeOrUnrecognizedIntervalDoesNotSeek() {
        #expect(PlayerViewPolicy.scrubberAdjustmentTarget(.decrement, currentTime: .nan,
            duration: 100, seekInterval: 5) == nil)
        #expect(PlayerViewPolicy.scrubberAdjustmentTarget(.increment, currentTime: 30,
            duration: 100, seekInterval: 0) == nil)
    }

    @Test func bothDocksUseTheSharedActionWithSourceOwnershipAndNoDragCollision() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        func source(_ path: String) throws -> String {
            try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
        }
        // The movie window's half is behavioural in PlayerWindowBehaviourTests
        // (anAccessibleTimelineAdjustmentSeeksOnlyFromAnIdleOwnedTimeline and
        // theMovieTimelineSkipsByTheSavedIntervals). The room controls have no behavioural
        // route yet (needs an app seam: ImmersivePlayerControlsView mountable outside an
        // immersive scene), so their wiring stays pinned here.
        let cinema = try source("VPStudio/Views/Immersive/ImmersivePlayerControlsView.swift")
        #expect(cinema.contains("seekInterval: controlPreferences.skipBackwardSeconds"))
        #expect(cinema.contains("forwardSeekInterval: controlPreferences.skipForwardSeconds"))
        #expect(cinema.contains("}, onSeek: submitSeek,"))
        #expect(cinema.contains("let request = ImmersiveTimelineSeek(sourceRevision: source, time: time, episodeInterval: interval)"))
    }
}
