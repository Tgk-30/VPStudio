import Foundation
import simd
import Testing
@testable import VPStudio

@Suite("ImmersiveControlsPolicy - Positioning Constants")
struct ImmersiveControlsPolicyPositioningTests {

    @Test
    func controlsAnchorSmoothingValue() {
        #expect(ImmersiveControlsPolicy.controlsAnchorSmoothing == 0.18)
    }

    @Test
    func controlsForwardOffset() {
        #expect(ImmersiveControlsPolicy.controlsForwardOffset == 1.5)
    }

    @Test
    func controlsForwardOffsetScalesForLargeScreensWithoutMovingTooFarAway() {
        #expect(ImmersiveControlsPolicy.controlsForwardOffset(forScreenDistance: 10) == 1.5)
        #expect(ImmersiveControlsPolicy.controlsForwardOffset(forScreenDistance: 20) == 2.0)
        #expect(ImmersiveControlsPolicy.controlsForwardOffset(forScreenDistance: 35) == 3.2)
        #expect(ImmersiveControlsPolicy.controlsForwardOffset(forScreenDistance: -1) == 1.5)
    }

    @Test
    func tapCatcherGeometryStaysBehindAndNearTheScreenPlane() {
        let size = ImmersiveControlsPolicy.tapCatcherSize(screenWidth: 10, screenHeight: 5.625)
        #expect(size.x == 12.4)
        #expect(size.y == 8.025)
        #expect(size.z == ImmersiveControlsPolicy.tapCatcherDepth)

        let position = ImmersiveControlsPolicy.tapCatcherPosition(
            forScreenPosition: SIMD3<Float>(0, 1.6, -20)
        )
        #expect(position.x == 0)
        #expect(position.y == 1.6)
        #expect(position.z == -20.12)

        let rotatedPosition = ImmersiveControlsPolicy.tapCatcherPosition(
            forScreenPosition: SIMD3<Float>(0, 1.6, -20),
            screenOrientation: simd_quatf(angle: .pi / 2, axis: SIMD3<Float>(0, 1, 0))
        )
        #expect(abs(rotatedPosition.x - -0.12) <= 1e-5)
        #expect(rotatedPosition.y == 1.6)
        #expect(abs(rotatedPosition.z - -20) <= 1e-5)
    }

    @Test
    func controlsVerticalOffset() {
        #expect(ImmersiveControlsPolicy.controlsVerticalOffset == -0.15)
    }

    @Test
    func autoDismissIntervalIsTenSeconds() {
        #expect(ImmersiveControlsPolicy.autoDismissInterval == .seconds(10))
    }

    @Test
    func fallbackControlsPosition() {
        #expect(ImmersiveControlsPolicy.fallbackControlsPosition == SIMD3<Float>(0, 1.3, -1.5))
    }

    @Test
    func fallbackEyeHeight() {
        #expect(ImmersiveControlsPolicy.fallbackEyeHeight == 1.6)
    }
}

@Suite("ImmersiveControlsPolicy - Smoothed Position")
struct ImmersiveControlsPolicySmoothedPositionTests {

    @Test
    func smoothedPositionWhenCurrentEqualsTargetReturnsTarget() {
        let position = SIMD3<Float>(1.0, 1.5, -1.0)
        let result = ImmersiveControlsPolicy.smoothedPosition(current: position, target: position)
        #expect(result == position)
    }

    @Test
    func smoothedPositionMovesTowardTarget() {
        let current = SIMD3<Float>(0, 0, 0)
        let target = SIMD3<Float>(1, 1, 1)
        let result = ImmersiveControlsPolicy.smoothedPosition(current: current, target: target)
        #expect(result.x > current.x)
        #expect(result.y > current.y)
        #expect(result.z > current.z)
    }

    @Test
    func smoothedPositionUsesSmoothingFactor() {
        let current = SIMD3<Float>(0, 0, 0)
        let target = SIMD3<Float>(1, 1, 1)
        let result = ImmersiveControlsPolicy.smoothedPosition(current: current, target: target)
        let smoothing = ImmersiveControlsPolicy.controlsAnchorSmoothing
        let expected = current + (target - current) * smoothing
        #expect(result.x == expected.x)
        #expect(result.y == expected.y)
        #expect(result.z == expected.z)
    }

    @Test
    func smoothedPositionAtHalfwayPoint() {
        let smoothing = ImmersiveControlsPolicy.controlsAnchorSmoothing
        let current = SIMD3<Float>(0, 0, 0)
        let target = SIMD3<Float>(1, 1, 1)
        let result = ImmersiveControlsPolicy.smoothedPosition(current: current, target: target)
        #expect(abs(result.x - (1.0 * smoothing)) < 0.001)
    }
}

@Suite("ImmersiveControlsPolicy - Scrubber Geometry")
struct ImmersiveControlsPolicyScrubberGeometryTests {
    @Test
    func scrubberThumbSizesAndHitTargetMeetVisionInteractionMinimums() {
        #expect(PlayerCinematicChromePolicy.progressBarIdleKnobSize == 12)
        #expect(PlayerCinematicChromePolicy.progressBarScrubbingKnobSize == 18)
        // The thumb must visibly grow while dragging for gaze confirmation.
        #expect(PlayerCinematicChromePolicy.progressBarScrubbingKnobSize > PlayerCinematicChromePolicy.progressBarIdleKnobSize)
        // visionOS gaze+pinch needs the same forgiving target as the circular
        // controls; 44pt is too easy to miss at immersive viewing distance.
        #expect(ImmersiveControlsPolicy.controlButtonDiameter >= 60)
        #expect(ImmersiveControlsPolicy.scrubberHitTargetHeight >= 60)
        #expect(ImmersiveControlsPolicy.scrubberHitTargetHeight >= ImmersiveControlsPolicy.controlButtonDiameter)
        #expect(ImmersiveControlsPolicy.bufferingIndicatorTransitionDuration > 0)
        #expect(ImmersiveControlsPolicy.bufferingIndicatorTransitionDuration <= 0.18)
    }

    @Test
    func scrubberMarkerXStaysInsideTrackEdges() {
        #expect(PlayerViewPolicy.progressBarMarkerX(percent: 0, barWidth: 100, markerWidth: 10) == 5)
        #expect(PlayerViewPolicy.progressBarMarkerX(percent: 0.5, barWidth: 100, markerWidth: 10) == 50)
        #expect(PlayerViewPolicy.progressBarMarkerX(percent: 1, barWidth: 100, markerWidth: 10) == 95)
        #expect(PlayerViewPolicy.progressBarMarkerX(percent: 1.5, barWidth: 100, markerWidth: 10) == 95)
        #expect(PlayerViewPolicy.progressBarMarkerX(percent: -0.5, barWidth: 100, markerWidth: 10) == 5)
    }

    @Test
    func scrubberMarkerXHandlesInvalidAndNarrowTracks() {
        #expect(PlayerViewPolicy.progressBarMarkerX(percent: .nan, barWidth: 100, markerWidth: 10) == 0)
        #expect(PlayerViewPolicy.progressBarMarkerX(percent: 0.5, barWidth: .nan, markerWidth: 10) == 0)
        #expect(PlayerViewPolicy.progressBarMarkerX(percent: 0.5, barWidth: 8, markerWidth: 10) == 4)
    }

    @Test(arguments: [0.0, -1, .nan, .infinity, Double(Int.max)])
    func unavailableDurationDoesNotOfferAnImmersiveSeek(_ duration: TimeInterval) {
        #expect(ImmersiveControlsPolicy.seekableDuration(duration, state: .playing, hasError: false) == 0)
        let request = ImmersiveTimelineSeek(sourceRevision: UUID(), time: 75)
        #expect(request.resolvedTime(sourceRevision: request.sourceRevision, seekableDuration: duration) == nil)
    }

    @Test
    func onlyTheCurrentPlayableTimelineAcceptsAnExactTime() {
        for phase in [PlayerPlaybackState.playing, .buffering] {
            #expect(ImmersiveControlsPolicy.seekableDuration(120, state: phase, hasError: false) == 120)
        }
        for phase in [PlayerPlaybackState.preparing, .failed] {
            #expect(ImmersiveControlsPolicy.seekableDuration(120, state: phase, hasError: false) == 0)
        }
        #expect(ImmersiveControlsPolicy.seekableDuration(120, state: .playing, hasError: true) == 0)
        let source = UUID()
        let request = ImmersiveTimelineSeek(sourceRevision: source, time: 40.375)
        // A new duration does not scale the time the viewer selected.
        #expect(request.resolvedTime(sourceRevision: source, seekableDuration: 240) == 40.375)
        #expect(request.resolvedTime(sourceRevision: UUID(), seekableDuration: 120) == nil)
        #expect(request.resolvedTime(sourceRevision: source, seekableDuration: 20) == 20)
        #expect(ImmersiveTimelineSeek(sourceRevision: source, time: .nan)
            .resolvedTime(sourceRevision: source, seekableDuration: 120) == nil)
    }

    #if os(visionOS)
    @MainActor
    @Test
    func bothSourceChangeAndEngineResetRetirePreviousCommits() {
        let engine = VPPlayerEngine()
        let original = ImmersiveTimelineSeek(sourceRevision: engine.immersiveTimelineRevision, time: 20)
        engine.invalidateImmersiveTimeline()
        #expect(original.resolvedTime(sourceRevision: engine.immersiveTimelineRevision, seekableDuration: 120) == nil)
        let replacement = ImmersiveTimelineSeek(sourceRevision: engine.immersiveTimelineRevision, time: 40)
        engine.resetSessionState()
        #expect(replacement.resolvedTime(sourceRevision: engine.immersiveTimelineRevision, seekableDuration: 120) == nil)
    }
    #endif

}
