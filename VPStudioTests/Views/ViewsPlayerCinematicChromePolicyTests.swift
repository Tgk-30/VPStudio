import Testing
import CoreGraphics
@testable import VPStudio

@Suite("PlayerCinematicChromePolicy Constants")
struct PlayerCinematicChromePolicyTestsViewsViewsplayercinematicchromepolicytests {
    @Test("Transport card corner radius")
    func transportCardCornerRadius() {
        #expect(PlayerCinematicChromePolicy.transportCardCornerRadius == 22)
    }

    @Test("Top scrim height")
    func topScrimHeight() {
        #expect(PlayerCinematicChromePolicy.topScrimHeight == 96)
    }

    @Test("Bottom scrim height")
    func bottomScrimHeight() {
        #expect(PlayerCinematicChromePolicy.bottomScrimHeight == 132)
    }

    @Test("Quick actions corner radius")
    func quickActionsCornerRadius() {
        #expect(PlayerCinematicChromePolicy.quickActionsCornerRadius == 20)
    }

    @Test("Top bar button size")
    func topBarButtonSize() {
        #expect(PlayerCinematicChromePolicy.topBarButtonSize == 46)
        #expect(PlayerCinematicChromePolicy.compactControlHitTargetDiameter >= VPSpace.minTapTarget)
    }

    @Test("Primary transport button size")
    func primaryTransportButtonSize() {
        #expect(PlayerCinematicChromePolicy.primaryTransportButtonSize == 72)
    }

    @Test("Secondary transport button size")
    func secondaryTransportButtonSize() {
        #expect(PlayerCinematicChromePolicy.secondaryTransportButtonSize == 46)
        #expect(PlayerCinematicChromePolicy.compactControlHitTargetDiameter >= VPSpace.minTapTarget)
    }

    @Test("Controls dock max width")
    func controlsDockMaxWidth() {
        #expect(PlayerCinematicChromePolicy.controlsDockMaxWidth == 960)
    }

    @Test("Quick actions max width")
    func quickActionsMaxWidth() {
        #expect(PlayerCinematicChromePolicy.quickActionsMaxWidth == 700)
    }

    @Test("Transport card max width")
    func transportCardMaxWidth() {
        #expect(PlayerCinematicChromePolicy.transportCardMinWidth == 660)
        #expect(PlayerCinematicChromePolicy.transportCardMaxWidth == 840)
        #expect(PlayerCinematicChromePolicy.transportCardMinWidth < PlayerCinematicChromePolicy.transportCardMaxWidth)
    }

    @Test("Bound menu height supports compact scrollable options")
    func boundMenuHeight() {
        #expect(PlayerCinematicChromePolicy.boundMenuMinHeight >= 480)
        #expect(PlayerCinematicChromePolicy.boundMenuMaxHeight >= PlayerCinematicChromePolicy.boundMenuMinHeight)
    }

    @Test func windowedToolsReservesRoomForTheMovieAndGrowsForAccessibleText() {
        let wide = CGSize(width: 960, height: 760)
        let standard = PlayerToolsMenuSize(container: wide, usesAccessibilityText: false)
        let accessible = PlayerToolsMenuSize(container: wide, usesAccessibilityText: true)
        #expect(standard.maxHeight == 440 && standard.maxWidth == 436)
        #expect(accessible.maxHeight == 560 && accessible.maxWidth == 530)
        #expect(standard.minHeight < standard.maxHeight && standard.minWidth < standard.maxWidth)
        #expect(accessible.minHeight < accessible.maxHeight && accessible.minWidth < accessible.maxWidth)

        for usesAccessibilityText in [false, true] {
            let window = CGSize(width: 420, height: 380)
            let compact = PlayerToolsMenuSize(container: window, usesAccessibilityText: usesAccessibilityText)
            #expect(compact.maxHeight <= window.height - 72 && compact.maxWidth <= window.width - 40)
            #expect(compact.minHeight <= compact.maxHeight && compact.minWidth <= compact.maxWidth)
            let notMeasured = PlayerToolsMenuSize(container: .zero, usesAccessibilityText: usesAccessibilityText)
            let invalid = PlayerToolsMenuSize(container: CGSize(width: CGFloat.nan, height: CGFloat.infinity),
                usesAccessibilityText: usesAccessibilityText)
            #expect(invalid == notMeasured)
            #expect(notMeasured.minHeight > 0 && notMeasured.minWidth > 0)
        }
    }

    @Test("Controls dock spacing")
    func controlsDockSpacing() {
        #expect(PlayerCinematicChromePolicy.controlsDockSpacing == 8)
    }

    @Test("Controls dock horizontal padding")
    func controlsDockHorizontalPadding() {
        #expect(PlayerCinematicChromePolicy.controlsDockHorizontalPadding == 18)
    }

    @Test("Controls dock bottom padding")
    func controlsDockBottomPadding() {
        #expect(PlayerCinematicChromePolicy.controlsDockBottomPadding == 56)
    }

    @Test("Transport card horizontal padding")
    func transportCardHorizontalPadding() {
        #expect(PlayerCinematicChromePolicy.transportCardHorizontalPadding == 24)
    }

    @Test("Transport card vertical padding")
    func transportCardVerticalPadding() {
        #expect(PlayerCinematicChromePolicy.transportCardVerticalPadding == 12)
    }

    @Test("Transport obsidian scrim opacity")
    func transportObsidianScrimOpacity() {
        #expect(PlayerCinematicChromePolicy.transportObsidianScrimOpacity == 0.18)
        #expect(PlayerCinematicChromePolicy.topBarButtonObsidianScrimOpacity == 0.26)
    }

    @Test("Stage status badge chrome")
    func stageStatusBadgeChrome() {
        #expect(PlayerCinematicChromePolicy.stageStatusBadgeCornerRadius == 22)
        #expect(PlayerCinematicChromePolicy.stageStatusBadgeBackgroundOpacity == 0.28)
        #expect(PlayerCinematicChromePolicy.stageStatusBadgeBorderOpacity == 0.10)
    }

    @Test("Transport internal spacing")
    func transportInternalSpacing() {
        #expect(PlayerCinematicChromePolicy.transportInternalSpacing == 12)
        #expect(PlayerCinematicChromePolicy.progressTimeLabelSpacing == 6)
        #expect(PlayerCinematicChromePolicy.transportControlSpacing == 28)
        #expect(PlayerCinematicChromePolicy.transportControlDividerHeight == 28)
        #expect(PlayerCinematicChromePolicy.transportControlDividerOpacity == 0.18)
    }

    @Test("Skip back interval")
    func skipBackInterval() {
        #expect(PlayerCinematicChromePolicy.skipBackInterval == 10)
    }

    @Test("Skip forward interval")
    func skipForwardInterval() {
        #expect(PlayerCinematicChromePolicy.skipForwardInterval == 10)
    }

    @Test("Progress bar idle height")
    func progressBarIdleHeight() {
        #expect(PlayerCinematicChromePolicy.progressBarIdleHeight == 5)
    }

    @Test("Progress bar scrubbing height")
    func progressBarScrubbingHeight() {
        #expect(PlayerCinematicChromePolicy.progressBarScrubbingHeight == 9)
    }

    @Test("Progress bar knob sizes")
    func progressBarKnobSizes() {
        #expect(PlayerCinematicChromePolicy.progressBarIdleKnobSize == 12)
        #expect(PlayerCinematicChromePolicy.progressBarScrubbingKnobSize == 18)
    }

    @Test("Window corner radius")
    func windowCornerRadius() {
        #expect(PlayerCinematicChromePolicy.windowCornerRadius == 46)
    }

    @Test("All size constants are positive")
    func positiveConstants() {
        #expect(PlayerCinematicChromePolicy.topBarButtonSize > 0)
        #expect(PlayerCinematicChromePolicy.primaryTransportButtonSize > 0)
        #expect(PlayerCinematicChromePolicy.secondaryTransportButtonSize > 0)
        #expect(PlayerCinematicChromePolicy.controlsDockMaxWidth > 0)
        #expect(PlayerCinematicChromePolicy.quickActionsMaxWidth > 0)
        #expect(PlayerCinematicChromePolicy.transportCardMinWidth > 0)
        #expect(PlayerCinematicChromePolicy.transportCardMaxWidth > 0)
    }

    @Test("Progress bar scrubbing height is greater than idle height")
    func progressBarHeightProgression() {
        #expect(PlayerCinematicChromePolicy.progressBarScrubbingHeight > PlayerCinematicChromePolicy.progressBarIdleHeight)
    }

    @Test("Primary button is larger than secondary")
    func buttonSizeProgression() {
        #expect(PlayerCinematicChromePolicy.primaryTransportButtonSize > PlayerCinematicChromePolicy.secondaryTransportButtonSize)
    }
}
