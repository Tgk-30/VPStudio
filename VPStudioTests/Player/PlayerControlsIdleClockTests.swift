import Foundation
import Testing
@testable import VPStudio

/// Headset report: the dock hid a few seconds after the first tap revealed it,
/// even when a control was used just before it hid.
@Suite("Player controls idle clock")
@MainActor
struct PlayerControlsIdleClockTests {
    @Test func everyControlExtendsTheExistingDeadline() {
        for control in PlayerControlsIdleClock.Control.allCases {
            let clock = PlayerControlsIdleClock()
            clock.noteInteraction(at: 10)
            clock.used(control, at: 14)
            #expect(clock.lastControl == control)
            #expect(clock.remainingIdle(5, at: 15) == 4, "Control: \(control)")
        }
    }

    @Test func roomActionsRearmDismissalIncludingExpansionAndSelection() {
        let expected: Set<Notification.Name> = [
            .immersiveControlTogglePlayPause, .immersiveControlSeekBack, .immersiveControlSeekForward,
            .immersiveControlSeekToTime, .immersiveControlPreviousChapter, .immersiveControlNextChapter,
            .immersiveControlSkipChapter, .immersiveControlNextEpisode, .immersiveControlEpisodeLink,
            .immersiveControlCycleRate, .immersiveControlChooseSpeed, .immersiveControlShowAbout,
            .immersiveControlBrowseEpisodes, .immersiveControlChooseSource, .immersiveControlSelectSource,
            .immersiveControlChooseCinemaSeat, .immersiveControlToggleSubtitles, .immersiveControlToggleAudio,
            .immersiveControlChangeOutput, .immersiveControlExpandPlayer, .immersiveControlRequestEnvironmentSwitch,
            .immersiveControlRecoverSource, .immersiveControlDismiss, .immersiveControlClosePlayer
        ]
        #expect(expected.isSubset(of: Set(ImmersiveControlsPolicy.autoDismissResetNotifications)))
    }

    @Test func aControlUsedJustBeforeTheDeadlineKeepsTheDockForAFullIdleInterval() {
        let clock = PlayerControlsIdleClock()
        let idle: TimeInterval = 5
        clock.noteInteraction(at: 100)                    // the reveal
        clock.noteInteraction(at: 104.8)                  // a control, 0.2 s before the old deadline
        #expect(clock.remainingIdle(idle, at: 105) > 0, "survives the reveal's deadline")
        #expect(abs(clock.remainingIdle(idle, at: 105) - 4.8) < 0.001)
        #expect(clock.remainingIdle(idle, at: 109.7) > 0, "still within a full interval of the last use")
        #expect(clock.remainingIdle(idle, at: 109.8) == 0, "hides a full idle interval after the last use")
    }

    @Test func withoutFurtherUseTheDockHidesOnTheRevealsDeadline() {
        let clock = PlayerControlsIdleClock()
        clock.noteInteraction(at: 50)
        #expect(clock.remainingIdle(5, at: 54.9) > 0)
        #expect(clock.remainingIdle(5, at: 55) == 0)
    }

    @Test func anOlderReportNeverShortensTheInterval() {
        let clock = PlayerControlsIdleClock()
        clock.noteInteraction(at: 20)
        clock.noteInteraction(at: 10)
        #expect(clock.lastInteraction == 20)
        #expect(PlayerControlsIdleClock().remainingIdle(5) == 0, "never revealed: nothing to wait for")
        #expect(Duration.milliseconds(2_500).playerSeconds == 2.5)
    }

    // MARK: Decoded-frame stamp

    /// The player stamps a time on every decoded-frame poll. Only the first
    /// picture, and losing it, change what the view shows; every later stamp
    /// must leave the view alone (each one used to redraw the whole player).
    @Test func onlyTheFirstPictureAndItsLossAskTheViewToRedraw() {
        let stamp = PlayerDecodedFrameStamp()
        #expect(!stamp.hasFrame)
        let first = Date(timeIntervalSinceReferenceDate: 1_000)
        #expect(stamp.note(first))
        #expect(stamp.hasFrame && stamp.lastFrameAt == first)
        for offset in 1...40 {
            #expect(!stamp.note(first.addingTimeInterval(Double(offset) * 0.25)))
        }
        #expect(stamp.lastFrameAt == first.addingTimeInterval(10))
        #expect(stamp.note(nil))
        #expect(!stamp.hasFrame)
        #expect(!stamp.note(nil))
    }
}
