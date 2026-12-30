import Foundation
import Testing
@testable import VPStudio

/// Covers the scrub-resolution surface the transport scrubber drives directly:
/// snapping, incremental fine-scrub accumulation, and commit conversion.
///
/// These were the pieces that made `PlayerScrubPolicy` reachable from the UI —
/// the policy was fully implemented and unit-tested but had no app callers, so
/// chapter snapping and fine scrubbing never reached the player.
@Suite("PlayerScrubPolicy Scrub Resolution")
struct PlayerScrubPolicyScrubResolutionTests {

    private static let duration: TimeInterval = 3600

    private static let chapters: [PlayerScrubPolicy.ChapterBoundary] = [
        .init(startTime: 0, title: "Opening"),
        .init(startTime: 600, title: "The Fremen"),
        .init(startTime: 1800, title: "Arrakis"),
        .init(startTime: 3000, title: "Finale")
    ]

    @Test("Resolves to the raw time when no chapter is nearby")
    func resolvesRawTimeAwayFromChapters() {
        // 0.25 * 3600 = 900s, which is 300s from the nearest boundary.
        let resolution = PlayerScrubPolicy.resolveScrub(
            percent: 0.25,
            chapters: Self.chapters,
            duration: Self.duration
        )
        #expect(resolution.time == 900)
        #expect(resolution.snappedChapterTime == nil)
        #expect(resolution.isSnapped == false)
    }

    @Test("Snaps to a chapter boundary within the snap distance")
    func snapsToNearbyChapter() {
        // Snap distance for a 3600s title is 3600 * 0.008 = 28.8s, clamped to
        // the 12s maximum. Land 5s before the 1800s boundary.
        let percent = 1795.0 / Self.duration
        let resolution = PlayerScrubPolicy.resolveScrub(
            percent: percent,
            chapters: Self.chapters,
            duration: Self.duration
        )
        #expect(resolution.snappedChapterTime == 1800)
        #expect(resolution.time == 1800)
        #expect(resolution.isSnapped)
    }

    @Test("Does not snap just outside the snap distance")
    func doesNotSnapOutsideDistance() {
        // 12s max snap distance; land 20s short of the boundary.
        let percent = 1780.0 / Self.duration
        let resolution = PlayerScrubPolicy.resolveScrub(
            percent: percent,
            chapters: Self.chapters,
            duration: Self.duration
        )
        #expect(resolution.snappedChapterTime == nil)
        #expect(resolution.time == 1780)
    }

    @Test("Never snaps to a chapter that starts at zero")
    func doesNotSnapToZeroChapter() {
        let resolution = PlayerScrubPolicy.resolveScrub(
            percent: 0,
            chapters: Self.chapters,
            duration: Self.duration
        )
        #expect(resolution.snappedChapterTime == nil)
        #expect(resolution.time == 0)
    }

    @Test("Clamps out-of-range percentages")
    func clampsPercent() {
        #expect(PlayerScrubPolicy.resolveScrub(
            percent: -3,
            chapters: [],
            duration: Self.duration
        ).time == 0)

        #expect(PlayerScrubPolicy.resolveScrub(
            percent: 4,
            chapters: [],
            duration: Self.duration
        ).time == Self.duration)
    }

    @Test("Returns a zero resolution for a non-positive or non-finite duration")
    func guardsInvalidDuration() {
        #expect(PlayerScrubPolicy.resolveScrub(
            percent: 0.5,
            chapters: Self.chapters,
            duration: 0
        ) == PlayerScrubPolicy.ScrubResolution(time: 0, snappedChapterTime: nil))

        #expect(PlayerScrubPolicy.resolveScrub(
            percent: 0.5,
            chapters: Self.chapters,
            duration: .nan
        ) == PlayerScrubPolicy.ScrubResolution(time: 0, snappedChapterTime: nil))

        #expect(PlayerScrubPolicy.resolveScrub(
            percent: .nan,
            chapters: Self.chapters,
            duration: Self.duration
        ) == PlayerScrubPolicy.ScrubResolution(time: 0, snappedChapterTime: nil))
    }
}

@Suite("PlayerScrubPolicy Incremental Scrub Advance")
struct PlayerScrubPolicyAdvanceTests {

    @Test("A fast drag increment applies the full translation")
    func fastDragAppliesFullDelta() {
        // 200pt of a 1000pt bar at coarse velocity == +0.2.
        let advanced = PlayerScrubPolicy.advanceScrubPercent(
            current: 0.5,
            incrementX: 200,
            velocityX: 900,
            barWidth: 1000
        )
        #expect(abs(advanced - 0.7) < 0.0001)
    }

    @Test("A slow drag increment is scaled down for precision")
    func slowDragAppliesFineScale() {
        // Below the 80pt/s threshold the delta is scaled by 0.25.
        let advanced = PlayerScrubPolicy.advanceScrubPercent(
            current: 0.5,
            incrementX: 200,
            velocityX: 20,
            barWidth: 1000
        )
        #expect(abs(advanced - 0.55) < 0.0001)
    }

    @Test("Accumulating increments matches a single equivalent increment")
    func incrementsAccumulateLinearly() {
        // The whole point of accumulating per-increment rather than rescaling
        // the cumulative translation: two 100pt steps must equal one 200pt step
        // at the same velocity, with no mid-drag jump.
        var stepwise = 0.2
        for _ in 0..<2 {
            stepwise = PlayerScrubPolicy.advanceScrubPercent(
                current: stepwise,
                incrementX: 100,
                velocityX: 900,
                barWidth: 1000
            )
        }
        let single = PlayerScrubPolicy.advanceScrubPercent(
            current: 0.2,
            incrementX: 200,
            velocityX: 900,
            barWidth: 1000
        )
        #expect(abs(stepwise - single) < 0.0001)
    }

    @Test("A speed change mid-drag only rescales the new increment")
    func speedChangeDoesNotRescaleTravelledDistance() {
        // Fast for 300pt, then slow for 100pt. The fast portion keeps its full
        // weight; only the slow increment is scaled.
        let afterFast = PlayerScrubPolicy.advanceScrubPercent(
            current: 0,
            incrementX: 300,
            velocityX: 900,
            barWidth: 1000
        )
        let afterSlow = PlayerScrubPolicy.advanceScrubPercent(
            current: afterFast,
            incrementX: 100,
            velocityX: 10,
            barWidth: 1000
        )
        #expect(abs(afterFast - 0.3) < 0.0001)
        #expect(abs(afterSlow - 0.325) < 0.0001)
    }

    @Test("Advance clamps to the 0...1 range")
    func advanceClamps() {
        #expect(PlayerScrubPolicy.advanceScrubPercent(
            current: 0.95,
            incrementX: 900,
            velocityX: 900,
            barWidth: 1000
        ) == 1)

        #expect(PlayerScrubPolicy.advanceScrubPercent(
            current: 0.05,
            incrementX: -900,
            velocityX: -900,
            barWidth: 1000
        ) == 0)
    }

    @Test("A non-finite current position resets rather than propagating NaN")
    func advanceGuardsNonFiniteCurrent() {
        #expect(PlayerScrubPolicy.advanceScrubPercent(
            current: .nan,
            incrementX: 100,
            velocityX: 900,
            barWidth: 1000
        ) == 0)
    }

    @Test("A zero-width bar contributes no movement")
    func advanceGuardsZeroBarWidth() {
        #expect(PlayerScrubPolicy.advanceScrubPercent(
            current: 0.4,
            incrementX: 100,
            velocityX: 900,
            barWidth: 0
        ) == 0.4)
    }
}

@Suite("PlayerScrubPolicy Commit Percent")
struct PlayerScrubPolicyCommitPercentTests {

    @Test("Converts a resolved time back into a commit fraction")
    func convertsTimeToPercent() {
        #expect(PlayerScrubPolicy.commitPercent(for: 900, duration: 3600) == 0.25)
    }

    @Test("A snapped chapter commits the boundary, not the finger position")
    func snappedSeekCommitsBoundary() {
        let duration: TimeInterval = 3600
        let chapters: [PlayerScrubPolicy.ChapterBoundary] = [
            .init(startTime: 1800, title: "Arrakis")
        ]
        // Finger lands at 1794s; the snap pulls it to 1800s.
        let resolution = PlayerScrubPolicy.resolveScrub(
            percent: 1794.0 / duration,
            chapters: chapters,
            duration: duration
        )
        let committed = PlayerScrubPolicy.commitPercent(
            for: resolution.time,
            duration: duration
        )
        #expect(resolution.snappedChapterTime == 1800)
        #expect(abs(committed - (1800.0 / duration)) < 0.0001)
    }

    @Test("Commit percent clamps and guards invalid input")
    func commitPercentGuards() {
        #expect(PlayerScrubPolicy.commitPercent(for: 7200, duration: 3600) == 1)
        #expect(PlayerScrubPolicy.commitPercent(for: -60, duration: 3600) == 0)
        #expect(PlayerScrubPolicy.commitPercent(for: 900, duration: 0) == 0)
        #expect(PlayerScrubPolicy.commitPercent(for: .nan, duration: 3600) == 0)
    }
}

@Suite("PlayerGesturePolicy Seek Feedback")
struct PlayerGesturePolicySeekFeedbackTests {

    @Test("Seek direction maps to the matching symbol and anchor edge")
    func directionPresentation() {
        #expect(PlayerGesturePolicy.SeekDirection.backward.symbolName == "gobackward")
        #expect(PlayerGesturePolicy.SeekDirection.forward.symbolName == "goforward")
        #expect(PlayerGesturePolicy.SeekDirection.backward.anchorsToLeadingEdge)
        #expect(PlayerGesturePolicy.SeekDirection.forward.anchorsToLeadingEdge == false)
    }

    @Test("The feedback badge stays up long enough to read but not linger")
    func feedbackDuration() {
        #expect(PlayerGesturePolicy.seekFeedbackDuration == 0.9)
    }

    @Test("Accessibility label names the direction and interval")
    func accessibilityLabels() {
        #expect(PlayerGesturePolicy.seekFeedbackAccessibilityLabel(
            direction: .backward,
            seconds: 10
        ) == "Skipped back 10 seconds")

        #expect(PlayerGesturePolicy.seekFeedbackAccessibilityLabel(
            direction: .forward,
            seconds: 10
        ) == "Skipped forward 10 seconds")
    }

    @Test("Double-tap seek is allowed only when the surface is the user's to seek on")
    func doubleTapSeekGuards() {
        #expect(PlayerGesturePolicy.allowsSurfaceDoubleTapSeek(
            isControlsLocked: false,
            isControlModalPresented: false,
            duration: 3600
        ))

        // Locked controls: the lock exists precisely to stop stray surface input.
        #expect(PlayerGesturePolicy.allowsSurfaceDoubleTapSeek(
            isControlsLocked: true,
            isControlModalPresented: false,
            duration: 3600
        ) == false)

        // A presented modal owns the surface — a tap there is a dismissal.
        #expect(PlayerGesturePolicy.allowsSurfaceDoubleTapSeek(
            isControlsLocked: false,
            isControlModalPresented: true,
            duration: 3600
        ) == false)

        // A still-preparing stream reports a zero duration; nothing to seek in.
        #expect(PlayerGesturePolicy.allowsSurfaceDoubleTapSeek(
            isControlsLocked: false,
            isControlModalPresented: false,
            duration: 0
        ) == false)

        #expect(PlayerGesturePolicy.allowsSurfaceDoubleTapSeek(
            isControlsLocked: false,
            isControlModalPresented: false,
            duration: .infinity
        ) == false)

        #expect(PlayerGesturePolicy.allowsSurfaceDoubleTapSeek(
            isControlsLocked: false,
            isControlModalPresented: false,
            duration: .nan
        ) == false)
    }

    @Test("The badge sits at the centre of the zone that produced it")
    func badgeAnchorsToZoneCentre() {
        let leading = PlayerGesturePolicy.seekZoneCenterFraction(anchorsToLeadingEdge: true)
        let trailing = PlayerGesturePolicy.seekZoneCenterFraction(anchorsToLeadingEdge: false)

        #expect(leading == PlayerGesturePolicy.doubleTapZoneFraction / 2)
        #expect(trailing == 1 - (PlayerGesturePolicy.doubleTapZoneFraction / 2))
        // Mirrored about the centre line.
        #expect(abs((leading + trailing) - 1) < 0.0001)

        // Both centres must fall inside their own tap zone, or the badge would
        // point at a region that does not produce that seek.
        #expect(PlayerGesturePolicy.doubleTapSeekOffset(
            tapX: leading * 1000,
            surfaceWidth: 1000
        ) == -TimeInterval(PlayerCinematicChromePolicy.skipBackInterval))
        #expect(PlayerGesturePolicy.doubleTapSeekOffset(
            tapX: trailing * 1000,
            surfaceWidth: 1000
        ) == TimeInterval(PlayerCinematicChromePolicy.skipForwardInterval))
    }

    @Test("Double-tap zones map to the transport's skip intervals")
    func doubleTapZonesMatchTransport() {
        let width: Double = 1000
        // Left zone (<= 35%) seeks back, right zone (>= 65%) seeks forward,
        // and the centre is a deliberate dead zone.
        #expect(PlayerGesturePolicy.doubleTapSeekOffset(tapX: 100, surfaceWidth: width)
            == -TimeInterval(PlayerCinematicChromePolicy.skipBackInterval))
        #expect(PlayerGesturePolicy.doubleTapSeekOffset(tapX: 900, surfaceWidth: width)
            == TimeInterval(PlayerCinematicChromePolicy.skipForwardInterval))
        #expect(PlayerGesturePolicy.doubleTapSeekOffset(tapX: 500, surfaceWidth: width) == nil)
    }
}

/// The capability-warning overlay rendered `ForEach(capabilityWarnings)` with no
/// truncation while `PlayerCapabilityWarningPolicy` — which exists to bound it to
/// one line plus a count — had no callers. These tests pin the real-stream case
/// that made it visible.
@Suite("Capability Warning Bounding")
struct CapabilityWarningBoundingTests {

    @Test("A 4K HDR Atmos stream really does produce three warnings")
    func realStreamProducesThreeWarnings() {
        let warnings = PlayerCapabilityEvaluator.warnings(for: PlayerPreviewSeed.stream)
        #expect(warnings.count == 3)
    }

    @Test("Unbounded, those warnings are a wall of text over the picture")
    func unboundedWarningsAreLarge() {
        let warnings = PlayerCapabilityEvaluator.warnings(for: PlayerPreviewSeed.stream)
        let combined = warnings.joined(separator: " ")
        // This is what used to be stacked across the top of the video.
        #expect(combined.count > 200)
    }

    @Test("The policy bounds them to one truncated line plus an overflow count")
    func policyBoundsWarnings() {
        let warnings = PlayerCapabilityEvaluator.warnings(for: PlayerPreviewSeed.stream)

        let inline = PlayerCapabilityWarningPolicy.inlineMessage(for: warnings)
        #expect(inline != nil)
        #expect((inline?.count ?? .max) <= PlayerCapabilityWarningPolicy.maxInlineCharacters)

        #expect(PlayerCapabilityWarningPolicy.overflowCount(for: warnings) == 2)
    }

    @Test("A single short warning shows no overflow badge and is not truncated")
    func singleWarningIsUntouched() {
        let short = ["HDR source (HDR10) detected."]
        #expect(PlayerCapabilityWarningPolicy.inlineMessage(for: short) == short[0])
        #expect(PlayerCapabilityWarningPolicy.overflowCount(for: short) == 0)
    }

    @Test("No warnings yields no inline message")
    func noWarnings() {
        #expect(PlayerCapabilityWarningPolicy.inlineMessage(for: []) == nil)
        #expect(PlayerCapabilityWarningPolicy.overflowCount(for: []) == 0)
    }

    @Test("Truncation never exceeds the character budget for any real warning")
    func everyRealWarningFitsTheBudget() {
        // Guards against a future evaluator string that the truncator mishandles.
        let warnings = PlayerCapabilityEvaluator.warnings(for: PlayerPreviewSeed.stream)
        for warning in warnings {
            let inline = PlayerCapabilityWarningPolicy.inlineMessage(for: [warning])
            #expect(inline != nil)
            #expect((inline?.count ?? .max) <= PlayerCapabilityWarningPolicy.maxInlineCharacters)
        }
    }
}

/// Auto-hide was a one-way door under VoiceOver: the only affordance restoring
/// hidden chrome is a tap on the video surface, and that surface is
/// `accessibilityHidden`, so a VoiceOver user lost the player permanently.
@Suite("Controls Auto-Hide Under VoiceOver")
struct ControlsAutoHideVoiceOverTests {

    private func hideableState(isVoiceOverRunning: Bool) -> Bool {
        PlayerControlVisibilityPolicy.shouldAutoHide(
            playbackState: .playing,
            isPlaying: true,
            isScrubbing: false,
            isShowingSubtitlePicker: false,
            isShowingAudioPicker: false,
            isControlsLocked: false,
            isVoiceOverRunning: isVoiceOverRunning
        )
    }

    @Test("Controls still auto-hide normally")
    func hidesWhenVoiceOverIsOff() {
        #expect(hideableState(isVoiceOverRunning: false))
    }

    @Test("Controls never auto-hide while VoiceOver is running")
    func neverHidesUnderVoiceOver() {
        #expect(hideableState(isVoiceOverRunning: true) == false)
    }

    @Test("The default keeps existing callers unchanged")
    func defaultsToHidingAllowed() {
        #expect(PlayerControlVisibilityPolicy.shouldAutoHide(
            playbackState: .playing,
            isPlaying: true,
            isScrubbing: false,
            isShowingSubtitlePicker: false,
            isShowingAudioPicker: false,
            isControlsLocked: false
        ))
    }

    @Test("The state policy forwards the VoiceOver flag")
    func statePolicyForwardsFlag() {
        func hide(_ voiceOver: Bool) -> Bool {
            PlayerViewStatePolicy.shouldAutoHideControls(
                playbackState: .playing,
                isPlaying: true,
                isScrubbing: false,
                isShowingSubtitlePicker: false,
                isShowingAudioPicker: false,
                isControlsLocked: false,
                isShowingEnvironmentPicker: false,
                isShowingCinemaSettings: false,
                isVoiceOverRunning: voiceOver
            )
        }
        #expect(hide(false))
        #expect(hide(true) == false)
    }

    @Test("VoiceOver suppression outranks every other hideable condition")
    func voiceOverOutranksOtherConditions() {
        // Whatever else is true, a VoiceOver session must keep the chrome up.
        #expect(PlayerControlVisibilityPolicy.shouldAutoHide(
            playbackState: .playing,
            isPlaying: true,
            isScrubbing: false,
            isShowingSubtitlePicker: false,
            isShowingAudioPicker: false,
            isControlsLocked: false,
            isShowingEnvironmentPicker: false,
            isShowingCinemaSettings: false,
            isVoiceOverRunning: true
        ) == false)
    }
}

@Suite("PlayerBoundMenu Scroll Cue")
struct PlayerBoundMenuScrollCuePolicyTests {

    @Test("No cue when the menu's content fits")
    func noCueWhenContentFits() {
        #expect(PlayerBoundMenuScrollCuePolicy.showsBottomCue(
            contentHeight: 400,
            viewportHeight: 620,
            visibleBottomEdge: 400
        ) == false)
    }

    @Test("Cue appears when content overflows and more sits below")
    func cueWhenOverflowing() {
        // The playback-options menu came to rest with its "Environment" header
        // flush against the bottom edge, which reads as an empty section rather
        // than as more content below.
        #expect(PlayerBoundMenuScrollCuePolicy.showsBottomCue(
            contentHeight: 900,
            viewportHeight: 620,
            visibleBottomEdge: 620
        ))
    }

    @Test("No cue once scrolled to the end")
    func noCueAtTheEnd() {
        #expect(PlayerBoundMenuScrollCuePolicy.showsBottomCue(
            contentHeight: 900,
            viewportHeight: 620,
            visibleBottomEdge: 900
        ) == false)
    }

    @Test("A hairline overflow does not trigger the cue")
    func toleranceAbsorbsHairlineOverflow() {
        #expect(PlayerBoundMenuScrollCuePolicy.showsBottomCue(
            contentHeight: 620.5,
            viewportHeight: 620,
            visibleBottomEdge: 620
        ) == false)
    }

    @Test("Degenerate geometry never shows a cue")
    func guardsInvalidGeometry() {
        #expect(PlayerBoundMenuScrollCuePolicy.showsBottomCue(
            contentHeight: 0, viewportHeight: 620, visibleBottomEdge: 0
        ) == false)
        #expect(PlayerBoundMenuScrollCuePolicy.showsBottomCue(
            contentHeight: 900, viewportHeight: 0, visibleBottomEdge: 620
        ) == false)
        #expect(PlayerBoundMenuScrollCuePolicy.showsBottomCue(
            contentHeight: .nan, viewportHeight: 620, visibleBottomEdge: 620
        ) == false)
        #expect(PlayerBoundMenuScrollCuePolicy.showsBottomCue(
            contentHeight: 900, viewportHeight: 620, visibleBottomEdge: .infinity
        ) == false)
    }

    @Test("Mirrors the horizontal pill cue's behaviour")
    func mirrorsHorizontalPolicy() {
        // Same shape of decision, so the two cues cannot drift apart.
        let vertical = PlayerBoundMenuScrollCuePolicy.showsBottomCue(
            contentHeight: 900, viewportHeight: 620, visibleBottomEdge: 620
        )
        let horizontal = PlayerInfoPillScrollCuePolicy.showsTrailingCue(
            contentWidth: 900, viewportWidth: 620, visibleTrailingEdge: 620
        )
        #expect(vertical == horizontal)
        #expect(PlayerBoundMenuScrollCuePolicy.overflowTolerance
            == PlayerInfoPillScrollCuePolicy.overflowTolerance)
    }
}

@Suite("Immersive Scrubber Parity")
struct ImmersiveScrubberParityTests {

    @Test("The immersive scrubber already met the tap-target minimum")
    func immersiveHitTargetMeetsMinimum() {
        #expect(ImmersiveControlsPolicy.scrubberHitTargetHeight >= VPSpace.minTapTarget)
    }

    @Test("Both scrubbers resolve a drag through the same policy")
    func bothScrubbersShareResolution() {
        // Both layouts use the same scrubber, including chapter snapping.
        let duration: TimeInterval = 3600
        let chapters: [PlayerScrubPolicy.ChapterBoundary] = [
            .init(startTime: 1800, title: "Arrakis")
        ]
        let resolution = PlayerScrubPolicy.resolveScrub(
            percent: 1796.0 / duration,
            chapters: chapters,
            duration: duration
        )
        #expect(resolution.snappedChapterTime == 1800)
        #expect(PlayerScrubPolicy.commitPercent(for: resolution.time, duration: duration)
            == 1800.0 / duration)
    }

    @Test("Normalized landing points commit the same seconds at each layout width")
    func landingPointsAgree() throws {
        let revision = UUID()
        for fraction in stride(from: 0.0, through: 1.0, by: 0.125) {
            for width in [360.0, 820.0] {
                let start = fraction * width
                var session = try #require(PlayerScrubPolicy.DragSession(source: revision, startX: start, width: width, duration: 120))
                let result = session.finish(source: revision, startX: start, translationX: 0, velocityX: 0, chapters: [])
                #expect(result?.time == 120 * fraction)
            }
        }
    }
}

@Suite("Player Scrubber Interaction Target")
struct PlayerScrubberInteractionTargetTests {

    @Test("The scrubber's interactive height meets the design system minimum")
    func interactiveHeightMeetsTapTarget() {
        // The drawn strip is only 22pt; the padded hit area is what the user
        // actually has to hit with gaze + pinch.
        #expect(PlayerCinematicChromePolicy.progressHitHeight < VPSpace.minTapTarget)
        #expect(PlayerCinematicChromePolicy.progressInteractiveHeight >= VPSpace.minTapTarget)
    }

    @Test("Hit insets stay inside the surrounding non-interactive chrome")
    func hitInsetsDoNotOverlapInteractiveChrome() {
        // Above the strip sits only the internal spacing before the quick-action
        // pills, which ARE interactive — overrunning it would let the scrubber
        // swallow pill taps.
        #expect(PlayerCinematicChromePolicy.progressHitInsetTop
            <= PlayerCinematicChromePolicy.transportInternalSpacing)

        // Below sit the time labels and their spacing, which are not interactive.
        let nonInteractiveBelow = PlayerCinematicChromePolicy.progressTimeLabelSpacing
            + PlayerCinematicChromePolicy.timeLabelsMinHeight
            + PlayerCinematicChromePolicy.transportInternalSpacing
        #expect(PlayerCinematicChromePolicy.progressHitInsetBottom <= nonInteractiveBelow)
    }

    @Test("Chapter notches deepen while scrubbing")
    func chapterTickOpacities() {
        #expect(PlayerCinematicVisualPolicy.progressChapterTickScrubbingOpacity
            > PlayerCinematicVisualPolicy.progressChapterTickIdleOpacity)
        #expect(PlayerCinematicVisualPolicy.progressChapterTickIdleOpacity > 0)
        #expect(PlayerCinematicVisualPolicy.progressChapterTickScrubbingOpacity <= 1)
    }
}
