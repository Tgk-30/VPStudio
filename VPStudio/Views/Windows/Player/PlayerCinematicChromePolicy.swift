import SwiftUI

enum PlayerCinematicChromePolicy {
    static let transportCardCornerRadius: CGFloat = 22
    static let topScrimHeight: CGFloat = 96
    static let bottomScrimHeight: CGFloat = 132
    static let quickActionsCornerRadius: CGFloat = 20

    // Compact controls render as restrained circles while retaining a separate
    // 60pt gaze/touch target. Keeping these metrics distinct prevents large
    // windows from turning utility actions into oversized primary controls.
    static let compactControlMinVisualDiameter: CGFloat = 44
    static let compactControlMaxVisualDiameter: CGFloat = 48
    static let compactControlHitTargetDiameter: CGFloat = VPSpace.minTapTarget
    static let topBarButtonSize: CGFloat = 46
    static let topBarMaxWidth: CGFloat = 980
    static let topBarHorizontalPadding: CGFloat = 52
    // Center transport = WHITE primary action; the dominant control, kept clearly larger than the
    // secondary transport buttons (well above the 60pt minimum tap target).
    static let primaryTransportButtonSize: CGFloat = 72
    // Secondary transport (skip / chapter) = compact glass inside the same
    // accessible 60pt target, clearly subordinate to the primary action.
    static let secondaryTransportButtonSize: CGFloat = 46

    static let controlsDockMaxWidth: CGFloat = 960
    static let quickActionsMaxWidth: CGFloat = 700
    static let transportCardMinWidth: CGFloat = 660
    /// Conservative first-layout width used before GeometryReader publishes the
    /// real window size. This must fit inside the supported 640pt window after
    /// dock insets; the previous 660pt fallback overflowed before the first pass.
    static let unmeasuredTransportCardMinWidth: CGFloat = 520
    static let transportCardMaxWidth: CGFloat = 840
    static let controlsDockSpacing: CGFloat = 8
    static let controlsDockHorizontalPadding: CGFloat = 18
    static let controlsDockBottomPadding: CGFloat = 56
    static let appleEnvironmentControlsDockBottomPadding: CGFloat = 14
    static let transportCardHorizontalPadding: CGFloat = 24
    static let transportCardVerticalPadding: CGFloat = 12
    static let transportObsidianScrimOpacity: Double = 0.18
    static let appleEnvironmentTransportCardMinWidth: CGFloat = 540
    static let appleEnvironmentTransportCardMaxWidth: CGFloat = 660
    static let appleEnvironmentTransportCardVerticalPadding: CGFloat = 6
    static let appleEnvironmentTransportInternalSpacing: CGFloat = 7
    static let appleEnvironmentTransportControlSpacing: CGFloat = 18
    static let appleEnvironmentTransportGlassTintOpacity: Double = 0.035
    static let appleEnvironmentTransportObsidianScrimOpacity: Double = 0.12
    static let appleEnvironmentTransportShadowOpacity: Double = 0.06
    static let appleEnvironmentTransportShadowRadius: CGFloat = 8
    static let appleEnvironmentTransportShadowY: CGFloat = 2
    static let topBarButtonObsidianScrimOpacity: Double = 0.26
    static let topBarMetadataOpacity: Double = 0.96
    static let topBarTextShadowOpacity: Double = 0.58
    static let topBarTextShadowRadius: CGFloat = 9
    static let topBarTextShadowY: CGFloat = 1
    static let stageStatusBadgeCornerRadius: CGFloat = 22
    static let stageStatusBadgeBackgroundOpacity: Double = 0.28
    static let stageStatusBadgeBorderOpacity: Double = 0.10
    static let stageStatusBadgeElevatedFallbackBackgroundOpacity: Double = 0.46
    static let stageStatusBadgeElevatedFallbackBorderOpacity: Double = 0.18

    static let transportInternalSpacing: CGFloat = 12
    static let progressTimeLabelSpacing: CGFloat = 6
    static let transportControlSpacing: CGFloat = 28
    static let transportControlDividerHeight: CGFloat = 28
    static let transportControlDividerOpacity: Double = 0.18
    /// Visual capsule height. The interaction frame is deliberately larger on
    /// visionOS so gaze targets stay forgiving without making the pills look
    /// like primary controls.
    static let quickActionPillMinHeight: CGFloat = 42
    static let quickActionPillInteractionMinHeight: CGFloat = VPSpace.minTapTarget
    static let quickActionPillHorizontalPadding: CGFloat = 14
    static let quickActionPillVerticalPadding: CGFloat = 9
    static let closeMenuTitle = "Close Menu"
    static let closeMenuIconName = "xmark"
    static let boundMenuMinWidth: CGFloat = 340
    static let boundMenuMaxWidth: CGFloat = 460
    static let boundMenuMinHeight: CGFloat = 480
    static let boundMenuMaxHeight: CGFloat = 620
    static let quickActionsEstimatedHeight: CGFloat = quickActionPillInteractionMinHeight
    static let progressHitHeight: CGFloat = 22
    static let timeLabelsMinHeight: CGFloat = 18
    static let subtitleHiddenControlsBottomPadding: CGFloat = 90
    static let autoPlayHiddenControlsBottomPadding: CGFloat = 150
    static let autoPlayHiddenControlsWithSubtitlesBottomPadding: CGFloat = 224
    static let overlayDockClearance: CGFloat = 32
    static let autoPlaySubtitleSeparation: CGFloat = 94
    static let autoPlayPromptZIndex: Double = 1
    static let skipBackInterval: Int = 10
    static let skipForwardInterval: Int = 10

    static let progressBarIdleHeight: CGFloat = 5
    static let progressBarScrubbingHeight: CGFloat = 9
    static let progressBarIdleKnobSize: CGFloat = 12
    static let progressBarScrubbingKnobSize: CGFloat = 18
    /// Under the gaze the track doubles in thickness and the knob grows, so the eye has a
    /// target to land on before the pinch (a hover effect: nothing seeks or plays).
    static let progressBarHoverScale: CGFloat = 2
    static let progressKnobHoverScale: CGFloat = 1.4
    /// The loaded range's middle line, as a share of the track's thickness: the loaded part
    /// differs from the rest in shape, not only in brightness.
    static let progressBufferedCoreFraction: CGFloat = 0.34

    // MARK: - Scrubber Interaction Target
    //
    // The scrubber is the most-used control in the player, but its drawn strip
    // is only `progressHitHeight` (22pt) tall — well under the design system's
    // `VPSpace.minTapTarget` (60pt). Rather than inflate the transport card, the
    // hit area is grown past the drawn strip with padding that is immediately
    // undone by matching negative padding, so the gaze/pinch target grows while
    // the layout footprint stays exactly `progressHitHeight`.
    //
    // The insets are deliberately asymmetric: the expanded region may only cover
    // *non-interactive* chrome. Below the strip sit the time labels and their
    // spacing (`progressTimeLabelSpacing` + `timeLabelsMinHeight` +
    // `transportInternalSpacing` = 36pt); above it sits only the
    // `transportInternalSpacing` gap (12pt) before the interactive quick-action
    // pills. Overrunning that gap would let the scrubber steal pill taps.
    static let progressHitInsetTop: CGFloat = 10
    static let progressHitInsetBottom: CGFloat = 30

    /// Effective interactive height of the scrubber strip. Kept at or above
    /// `VPSpace.minTapTarget` without changing the transport card's layout.
    static var progressInteractiveHeight: CGFloat {
        progressHitHeight + progressHitInsetTop + progressHitInsetBottom
    }

    /// Width of the notch punched through the track at each chapter boundary.
    /// Drawn as a destination-out gap so it reads against both the white played
    /// fill and the dim unplayed track.
    static let progressChapterTickWidth: CGFloat = 2

    /// Upper bound for a thumbnail; the card can shrink to a narrow rail.
    static let scrubPreviewThumbnailWidth: CGFloat = 168
    static let scrubPreviewLargeTextThumbnailWidth: CGFloat = 72
    static let scrubPreviewThumbnailCornerRadius: CGFloat = 8

    static let scrubPreviewChipCornerRadius: CGFloat = 14
    static let scrubPreviewMaximumWidth: CGFloat = 272
    static let scrubPreviewKnobGap: CGFloat = 8

    /// Opacity of the quick-action pills while a scrub is in progress. The
    /// preview chip floats into the band the pills occupy, so they are faded out
    /// (keeping their layout, so nothing shifts) rather than left to collide
    /// with it. Dropping them also stops a drag that strays upward from landing
    /// on a pill.
    static let quickActionsScrubbingOpacity: Double = 0

    static let windowCornerRadius: CGFloat = 46
    static let appleEnvironmentSurfaceRimLineWidth: CGFloat = 1.0
    static let appleEnvironmentSurfaceRimOpacity: Double = 0.24
    static let appleEnvironmentSurfaceInnerShadeLineWidth: CGFloat = 1.0
    static let appleEnvironmentSurfaceInnerShadeOpacity: Double = 0.10
    static let appleEnvironmentWindowContactShadowOpacity: Double = 0.10
    static let appleEnvironmentWindowContactShadowRadius: CGFloat = 28
    static let appleEnvironmentWindowContactShadowY: CGFloat = 14
    static let appleEnvironmentWindowMinimumSize = CGSize(width: 640, height: 360)
    static let appleEnvironmentWindowMaximumSize = CGSize(width: 3840, height: 3840)
    static let appleEnvironmentExpandedWindowSize = CGSize(width: 2400, height: 1350)

    static var estimatedTransportDockHeight: CGFloat {
        controlsDockBottomPadding
            + (transportCardVerticalPadding * 2)
            + quickActionsEstimatedHeight
            + progressHitHeight
            + timeLabelsMinHeight
            + primaryTransportButtonSize
            + (transportInternalSpacing * 2)
            + progressTimeLabelSpacing
    }

    static var overlayBottomPaddingAboveTransportDock: CGFloat {
        estimatedTransportDockHeight + overlayDockClearance
    }

    static func resolvedControlsDockBottomPadding(usesAppleEnvironmentMode: Bool) -> CGFloat {
        usesAppleEnvironmentMode ? appleEnvironmentControlsDockBottomPadding : controlsDockBottomPadding
    }

    static func resolvedTransportCardMinWidth(usesAppleEnvironmentMode: Bool) -> CGFloat {
        usesAppleEnvironmentMode ? appleEnvironmentTransportCardMinWidth : transportCardMinWidth
    }

    static func resolvedTransportCardMaxWidth(usesAppleEnvironmentMode: Bool) -> CGFloat {
        usesAppleEnvironmentMode ? appleEnvironmentTransportCardMaxWidth : transportCardMaxWidth
    }

    static func resolvedTransportObsidianScrimOpacity(usesAppleEnvironmentMode: Bool) -> Double {
        usesAppleEnvironmentMode ? appleEnvironmentTransportObsidianScrimOpacity : transportObsidianScrimOpacity
    }

    static func resolvedTransportCardVerticalPadding(usesAppleEnvironmentMode: Bool) -> CGFloat {
        usesAppleEnvironmentMode ? appleEnvironmentTransportCardVerticalPadding : transportCardVerticalPadding
    }

    static func resolvedTransportInternalSpacing(usesAppleEnvironmentMode: Bool) -> CGFloat {
        usesAppleEnvironmentMode ? appleEnvironmentTransportInternalSpacing : transportInternalSpacing
    }

    static func resolvedTransportControlSpacing(usesAppleEnvironmentMode: Bool) -> CGFloat {
        usesAppleEnvironmentMode ? appleEnvironmentTransportControlSpacing : transportControlSpacing
    }

    static func resolvedTransportGlassTintOpacity(usesAppleEnvironmentMode: Bool) -> Double {
        usesAppleEnvironmentMode ? appleEnvironmentTransportGlassTintOpacity : 0.11
    }

    static func resolvedTransportUsesLightweightMaterial(usesAppleEnvironmentMode: Bool) -> Bool {
        usesAppleEnvironmentMode
    }

    static func resolvedStageStatusBadgeBackgroundOpacity(isElevatedFallback: Bool) -> Double {
        isElevatedFallback ? stageStatusBadgeElevatedFallbackBackgroundOpacity : stageStatusBadgeBackgroundOpacity
    }

    static func resolvedStageStatusBadgeBorderOpacity(isElevatedFallback: Bool) -> Double {
        isElevatedFallback ? stageStatusBadgeElevatedFallbackBorderOpacity : stageStatusBadgeBorderOpacity
    }

    static func resolvedTransportShadowOpacity(usesAppleEnvironmentMode: Bool) -> Double {
        usesAppleEnvironmentMode ? appleEnvironmentTransportShadowOpacity : 0.24
    }

    static func resolvedTransportShadowRadius(usesAppleEnvironmentMode: Bool) -> CGFloat {
        usesAppleEnvironmentMode ? appleEnvironmentTransportShadowRadius : 24
    }

    static func resolvedTransportShadowY(usesAppleEnvironmentMode: Bool) -> CGFloat {
        usesAppleEnvironmentMode ? appleEnvironmentTransportShadowY : 10
    }

    static func subtitleDynamicBottomPaddingExtra(fontSize: CGFloat) -> CGFloat {
        guard fontSize.isFinite else { return 0 }
        return max(0, fontSize - 24) * 1.4
    }

    // MARK: - Letterbox-Aware Subtitle Placement
    //
    // With an aspect-fit video (freeform / Apple Environment gravity) whose
    // ratio is wider than the window's, the picture is letterboxed between
    // horizontal bars. Subtitles must sit inside the picture rather than
    // float in the bottom bar, so their bottom padding is floored at the bar
    // height plus a small clearance. Window-docked chrome (transport dock,
    // title bar) intentionally ignores this floor.

    /// Clearance between the bottom edge of the displayed video and the
    /// subtitle card when the letterbox floor is the binding constraint.
    static let subtitleLetterboxClearance: CGFloat = 20

    /// Height of one horizontal letterbox bar for an aspect-fit video
    /// centered in `containerSize`. Zero when unmeasured, when the video
    /// ratio is unknown or degenerate, or when the fitted video fills the
    /// container height (matching or pillarboxed aspect).
    static func letterboxBarHeight(
        containerSize: CGSize,
        videoAspectRatio: CGFloat?
    ) -> CGFloat {
        guard let videoAspectRatio, videoAspectRatio.isFinite, videoAspectRatio > 0,
              containerSize.width.isFinite, containerSize.height.isFinite,
              containerSize.width > 0, containerSize.height > 0 else {
            return 0
        }
        let fitted = VideoFittingPolicy.fittedSize(for: containerSize, ratio: videoAspectRatio)
        return max(0, (containerSize.height - fitted.height) / 2)
    }

    // MARK: - Size-Aware Chrome Scaling
    //
    // The fixed constants above were tuned against a 1280x720 window (standard
    // chrome) and the 2400x1350 expanded window (Apple Environment chrome).
    // These resolvers derive live metrics from the measured window size so the
    // chrome tracks aspect-ratio presets, freeform resizes, and the expanded
    // Apple Environment window. A non-positive `containerSize` (first layout,
    // before measurement) always reproduces the fixed base values exactly.

    /// Reference window the standard chrome constants were designed against.
    static let standardChromeReferenceSize = CGSize(width: 1280, height: 720)
    /// Chrome shrinks to at most 72% of its tuned metrics in small windows…
    static let chromeScaleLowerBound: CGFloat = 0.72
    /// …and grows to at most 170% in very large ones.
    static let chromeScaleUpperBound: CGFloat = 1.7
    /// Top bar tracks the window width in large windows instead of floating in
    /// a fixed 980pt centered island.
    static let topBarWidthFraction: CGFloat = 0.94
    /// Fixed glyph sizes the transport buttons were tuned with.
    static let primaryTransportGlyphSize: CGFloat = 24
    static let secondaryTransportGlyphSize: CGFloat = 20
    static let secondaryTransportGlyphMaxSize: CGFloat = 22

    static func chromeReferenceSize(usesAppleEnvironmentMode: Bool) -> CGSize {
        usesAppleEnvironmentMode ? appleEnvironmentExpandedWindowSize : standardChromeReferenceSize
    }

    /// Uniform chrome scale from the limiting window axis, so wide-short and
    /// tall-narrow windows never scale chrome past what fits.
    static func chromeScale(containerSize: CGSize, usesAppleEnvironmentMode: Bool) -> CGFloat {
        guard containerSize.width.isFinite, containerSize.height.isFinite,
              containerSize.width > 0, containerSize.height > 0 else {
            return 1
        }
        let reference = chromeReferenceSize(usesAppleEnvironmentMode: usesAppleEnvironmentMode)
        let limitingFactor = min(
            containerSize.width / reference.width,
            containerSize.height / reference.height
        )
        return min(max(limitingFactor, chromeScaleLowerBound), chromeScaleUpperBound)
    }

    /// Vertical-only scale for bottom insets that should track window height.
    static func chromeVerticalScale(containerSize: CGSize, usesAppleEnvironmentMode: Bool) -> CGFloat {
        guard containerSize.height.isFinite, containerSize.height > 0 else { return 1 }
        let reference = chromeReferenceSize(usesAppleEnvironmentMode: usesAppleEnvironmentMode)
        let factor = containerSize.height / reference.height
        return min(max(factor, chromeScaleLowerBound), chromeScaleUpperBound)
    }

    /// The transport card may never exceed the window minus the dock insets.
    private static func transportCardWidthCap(containerWidth: CGFloat) -> CGFloat {
        max(containerWidth - controlsDockHorizontalPadding * 2, 1)
    }

    static func resolvedControlsDockBottomPadding(
        usesAppleEnvironmentMode: Bool,
        containerSize: CGSize
    ) -> CGFloat {
        resolvedControlsDockBottomPadding(usesAppleEnvironmentMode: usesAppleEnvironmentMode)
            * chromeVerticalScale(containerSize: containerSize, usesAppleEnvironmentMode: usesAppleEnvironmentMode)
    }

    static func resolvedTransportCardMinWidth(
        usesAppleEnvironmentMode: Bool,
        containerSize: CGSize
    ) -> CGFloat {
        let base = resolvedTransportCardMinWidth(usesAppleEnvironmentMode: usesAppleEnvironmentMode)
        guard containerSize.width > 0 else {
            return min(base, unmeasuredTransportCardMinWidth)
        }
        let scaled = base * chromeScale(containerSize: containerSize, usesAppleEnvironmentMode: usesAppleEnvironmentMode)
        return min(scaled, transportCardWidthCap(containerWidth: containerSize.width))
    }

    static func resolvedTransportCardMaxWidth(
        usesAppleEnvironmentMode: Bool,
        containerSize: CGSize
    ) -> CGFloat {
        let base = resolvedTransportCardMaxWidth(usesAppleEnvironmentMode: usesAppleEnvironmentMode)
        guard containerSize.width > 0 else { return base }
        let scaled = base * chromeScale(containerSize: containerSize, usesAppleEnvironmentMode: usesAppleEnvironmentMode)
        return max(
            min(scaled, transportCardWidthCap(containerWidth: containerSize.width)),
            resolvedTransportCardMinWidth(usesAppleEnvironmentMode: usesAppleEnvironmentMode, containerSize: containerSize)
        )
    }

    static func resolvedTopBarMaxWidth(containerSize: CGSize) -> CGFloat {
        guard containerSize.width.isFinite, containerSize.width > 0 else { return topBarMaxWidth }
        return max(topBarMaxWidth, containerSize.width * topBarWidthFraction)
    }

    static func resolvedTopBarButtonSize(
        containerSize: CGSize,
        usesAppleEnvironmentMode: Bool
    ) -> CGFloat {
        resolvedCompactControlVisualDiameter(
            base: topBarButtonSize,
            containerSize: containerSize,
            usesAppleEnvironmentMode: usesAppleEnvironmentMode
        )
    }

    static func resolvedTopBarButtonHitTargetSize(
        containerSize: CGSize,
        usesAppleEnvironmentMode: Bool
    ) -> CGFloat {
        resolvedCompactControlHitTargetDiameter(
            visualDiameter: resolvedTopBarButtonSize(
                containerSize: containerSize,
                usesAppleEnvironmentMode: usesAppleEnvironmentMode
            )
        )
    }

    static func resolvedPrimaryTransportButtonSize(
        containerSize: CGSize,
        usesAppleEnvironmentMode: Bool
    ) -> CGFloat {
        max(
            primaryTransportButtonSize,
            primaryTransportButtonSize * chromeScale(containerSize: containerSize, usesAppleEnvironmentMode: usesAppleEnvironmentMode)
        )
    }

    static func resolvedSecondaryTransportButtonSize(
        containerSize: CGSize,
        usesAppleEnvironmentMode: Bool
    ) -> CGFloat {
        resolvedCompactControlVisualDiameter(
            base: secondaryTransportButtonSize,
            containerSize: containerSize,
            usesAppleEnvironmentMode: usesAppleEnvironmentMode
        )
    }

    static func resolvedSecondaryTransportButtonHitTargetSize(
        containerSize: CGSize,
        usesAppleEnvironmentMode: Bool
    ) -> CGFloat {
        resolvedCompactControlHitTargetDiameter(
            visualDiameter: resolvedSecondaryTransportButtonSize(
                containerSize: containerSize,
                usesAppleEnvironmentMode: usesAppleEnvironmentMode
            )
        )
    }

    static func resolvedPrimaryTransportGlyphSize(
        containerSize: CGSize,
        usesAppleEnvironmentMode: Bool
    ) -> CGFloat {
        max(
            primaryTransportGlyphSize,
            primaryTransportGlyphSize * chromeScale(containerSize: containerSize, usesAppleEnvironmentMode: usesAppleEnvironmentMode)
        )
    }

    static func resolvedSecondaryTransportGlyphSize(
        containerSize: CGSize,
        usesAppleEnvironmentMode: Bool
    ) -> CGFloat {
        min(
            secondaryTransportGlyphMaxSize,
            max(
                secondaryTransportGlyphSize,
                secondaryTransportGlyphSize * chromeScale(
                    containerSize: containerSize,
                    usesAppleEnvironmentMode: usesAppleEnvironmentMode
                )
            )
        )
    }

    private static func resolvedCompactControlVisualDiameter(
        base: CGFloat,
        containerSize: CGSize,
        usesAppleEnvironmentMode: Bool
    ) -> CGFloat {
        min(
            compactControlMaxVisualDiameter,
            max(
                compactControlMinVisualDiameter,
                base * chromeScale(
                    containerSize: containerSize,
                    usesAppleEnvironmentMode: usesAppleEnvironmentMode
                )
            )
        )
    }

    private static func resolvedCompactControlHitTargetDiameter(
        visualDiameter: CGFloat
    ) -> CGFloat {
        max(compactControlHitTargetDiameter, visualDiameter)
    }

    static func resolvedSubtitleHiddenControlsBottomPadding(
        containerSize: CGSize,
        usesAppleEnvironmentMode: Bool = false
    ) -> CGFloat {
        subtitleHiddenControlsBottomPadding
            * chromeVerticalScale(containerSize: containerSize, usesAppleEnvironmentMode: usesAppleEnvironmentMode)
    }

    static func resolvedAutoPlayHiddenControlsBottomPadding(
        containerSize: CGSize,
        hasVisibleSubtitles: Bool,
        usesAppleEnvironmentMode: Bool = false
    ) -> CGFloat {
        let base = hasVisibleSubtitles
            ? autoPlayHiddenControlsWithSubtitlesBottomPadding
            : autoPlayHiddenControlsBottomPadding
        return base * chromeVerticalScale(containerSize: containerSize, usesAppleEnvironmentMode: usesAppleEnvironmentMode)
    }

    /// Size-aware companion to `overlayBottomPaddingAboveTransportDock`.
    /// Reproduces the fixed 298pt value exactly at the standard reference size
    /// and when unmeasured; otherwise tracks the scaled dock metrics so
    /// subtitles and the auto-play prompt stay just above the live dock.
    static func resolvedOverlayBottomPaddingAboveTransportDock(
        containerSize: CGSize,
        usesAppleEnvironmentMode: Bool
    ) -> CGFloat {
        guard containerSize.height > 0 else { return overlayBottomPaddingAboveTransportDock }
        let scale = chromeScale(containerSize: containerSize, usesAppleEnvironmentMode: usesAppleEnvironmentMode)
        let dockContentHeight = (resolvedTransportCardVerticalPadding(usesAppleEnvironmentMode: usesAppleEnvironmentMode) * 2)
            + quickActionsEstimatedHeight
            + progressHitHeight
            + timeLabelsMinHeight
            + (resolvedTransportInternalSpacing(usesAppleEnvironmentMode: usesAppleEnvironmentMode) * 2)
            + progressTimeLabelSpacing
        return resolvedControlsDockBottomPadding(usesAppleEnvironmentMode: usesAppleEnvironmentMode, containerSize: containerSize)
            + dockContentHeight * scale
            + resolvedPrimaryTransportButtonSize(containerSize: containerSize, usesAppleEnvironmentMode: usesAppleEnvironmentMode)
            + overlayDockClearance * scale
    }
}

enum PlayerInfoPillScrollCuePolicy {
    static let effectMargin: CGFloat = 10
    static let trailingCueDiameter: CGFloat = 26
    static let trailingCueInset: CGFloat = 2
    static let overflowTolerance: CGFloat = 1

    static func showsTrailingCue(
        contentWidth: CGFloat,
        viewportWidth: CGFloat,
        visibleTrailingEdge: CGFloat
    ) -> Bool {
        guard contentWidth.isFinite,
              viewportWidth.isFinite,
              visibleTrailingEdge.isFinite,
              contentWidth > 0,
              viewportWidth > 0 else {
            return false
        }

        guard contentWidth > viewportWidth + overflowTolerance else {
            return false
        }
        return visibleTrailingEdge < contentWidth - overflowTolerance
    }
}

/// Vertical counterpart to `PlayerInfoPillScrollCuePolicy`, for the bound
/// player menus (subtitles, audio, playback options, environment).
///
/// Those menus are `List`s inside a height-bounded popover, so long content
/// scrolls — but nothing said so. The playback-options menu in particular came
/// to rest with its "Environment" section header flush against the bottom edge,
/// which reads as an empty section rather than as more content below; the
/// environment menu clipped a row mid-height. Both are scrollable and neither
/// looked it.
enum PlayerBoundMenuScrollCuePolicy {
    static let bottomCueDiameter: CGFloat = 26
    static let bottomCueInset: CGFloat = 8
    static let overflowTolerance: CGFloat = 1

    /// Whether the menu should show its "more below" cue.
    ///
    /// Mirrors the horizontal policy exactly: the content must genuinely
    /// overflow, and the viewport must not already be scrolled to the end.
    static func showsBottomCue(
        contentHeight: CGFloat,
        viewportHeight: CGFloat,
        visibleBottomEdge: CGFloat
    ) -> Bool {
        guard contentHeight.isFinite,
              viewportHeight.isFinite,
              visibleBottomEdge.isFinite,
              contentHeight > 0,
              viewportHeight > 0 else {
            return false
        }

        guard contentHeight > viewportHeight + overflowTolerance else {
            return false
        }
        return visibleBottomEdge < contentHeight - overflowTolerance
    }
}
