import Testing
@testable import VPStudio

@Suite("PlayerControlVisibilityPolicy Timing Constants")
struct PlayerControlVisibilityPolicyTimingTestsViewsViewsplayercontrolvisibilitypolicytests {
    @Test("Fade out duration")
    func fadeOutDuration() {
        #expect(PlayerControlVisibilityPolicy.fadeOutDuration == 0.35)
    }

    @Test("Fade in duration")
    func fadeInDuration() {
        #expect(PlayerControlVisibilityPolicy.fadeInDuration == 0.22)
    }

    @Test("Fade out is longer than fade in")
    func fadeOutLongerThanFadeIn() {
        #expect(PlayerControlVisibilityPolicy.fadeOutDuration > PlayerControlVisibilityPolicy.fadeInDuration)
    }
}

@Suite("PlayerControlVisibilityPolicy Should Auto Hide")
struct PlayerControlVisibilityPolicyAutoHideTests {
    @Test("Playing state allows auto hide")
    func playingState() {
        #expect(PlayerControlVisibilityPolicy.shouldAutoHide(
            playbackState: .playing,
            isPlaying: true,
            isScrubbing: false,
            isShowingSubtitlePicker: false,
            isShowingAudioPicker: false,
            isControlsLocked: false
        ))
    }

    @Test("Paused state prevents auto hide")
    func pausedState() {
        #expect(!PlayerControlVisibilityPolicy.shouldAutoHide(
            playbackState: .buffering,
            isPlaying: true,
            isScrubbing: false,
            isShowingSubtitlePicker: false,
            isShowingAudioPicker: false,
            isControlsLocked: false
        ))
    }

    @Test("Stopped state prevents auto hide")
    func stoppedState() {
        #expect(!PlayerControlVisibilityPolicy.shouldAutoHide(
            playbackState: .failed,
            isPlaying: true,
            isScrubbing: false,
            isShowingSubtitlePicker: false,
            isShowingAudioPicker: false,
            isControlsLocked: false
        ))
    }

    @Test("Not playing prevents auto hide")
    func notPlaying() {
        #expect(!PlayerControlVisibilityPolicy.shouldAutoHide(
            playbackState: .playing,
            isPlaying: false,
            isScrubbing: false,
            isShowingSubtitlePicker: false,
            isShowingAudioPicker: false,
            isControlsLocked: false
        ))
    }

    @Test("Scrubbing prevents auto hide")
    func scrubbingPreventsAutoHide() {
        #expect(!PlayerControlVisibilityPolicy.shouldAutoHide(
            playbackState: .playing,
            isPlaying: true,
            isScrubbing: true,
            isShowingSubtitlePicker: false,
            isShowingAudioPicker: false,
            isControlsLocked: false
        ))
    }

    @Test("Subtitle picker prevents auto hide")
    func subtitlePickerPreventsAutoHide() {
        #expect(!PlayerControlVisibilityPolicy.shouldAutoHide(
            playbackState: .playing,
            isPlaying: true,
            isScrubbing: false,
            isShowingSubtitlePicker: true,
            isShowingAudioPicker: false,
            isControlsLocked: false
        ))
    }

    @Test("Audio picker prevents auto hide")
    func audioPickerPreventsAutoHide() {
        #expect(!PlayerControlVisibilityPolicy.shouldAutoHide(
            playbackState: .playing,
            isPlaying: true,
            isScrubbing: false,
            isShowingSubtitlePicker: false,
            isShowingAudioPicker: true,
            isControlsLocked: false
        ))
    }

    @Test("Controls locked prevents auto hide")
    func controlsLockedPreventsAutoHide() {
        #expect(!PlayerControlVisibilityPolicy.shouldAutoHide(
            playbackState: .playing,
            isPlaying: true,
            isScrubbing: false,
            isShowingSubtitlePicker: false,
            isShowingAudioPicker: false,
            isControlsLocked: true
        ))
    }

    @Test("All guards pass allows auto hide")
    func allGuardsPass() {
        #expect(PlayerControlVisibilityPolicy.shouldAutoHide(
            playbackState: .playing,
            isPlaying: true,
            isScrubbing: false,
            isShowingSubtitlePicker: false,
            isShowingAudioPicker: false,
            isControlsLocked: false
        ))
    }
}

@Suite("PlayerControlVisibilityPolicy Reappear Trigger")
struct PlayerControlVisibilityPolicyReappearTriggerTestsViewsViewsplayercontrolvisibilitypolicytests {
    @Test("All triggers return true")
    func allTriggersEnabled() {
        for trigger in PlayerControlVisibilityPolicy.ReappearTrigger.allCases {
            #expect(PlayerControlVisibilityPolicy.shouldReappear(for: trigger) == true)
        }
    }

    @Test("All triggers are case iterable")
    func caseIterable() {
        let triggers = PlayerControlVisibilityPolicy.ReappearTrigger.allCases
        #expect(triggers.count == 4)
    }
}

@Suite("Dock on returning to the window")
struct PlayerDockReturnToWindowTests {
    @Test func leavingARoomShowsTheDockForOneInterval() {
        #expect(PlayerControlVisibilityPolicy.showsDockOnReturnToWindow(wasAway: true, isAway: false,
                                                                        isClosing: false, isLocked: false))
    }

    @Test func nothingChangesUnlessTheViewerIsBackInTheWindow() {
        // Entering a room, staying in one, or never having left.
        #expect(!PlayerControlVisibilityPolicy.showsDockOnReturnToWindow(wasAway: false, isAway: true, isClosing: false, isLocked: false))
        #expect(!PlayerControlVisibilityPolicy.showsDockOnReturnToWindow(wasAway: true, isAway: true, isClosing: false, isLocked: false))
        #expect(!PlayerControlVisibilityPolicy.showsDockOnReturnToWindow(wasAway: false, isAway: false, isClosing: false, isLocked: false))
        // A closing player and locked controls stay as they are.
        #expect(!PlayerControlVisibilityPolicy.showsDockOnReturnToWindow(wasAway: true, isAway: false, isClosing: true, isLocked: false))
        #expect(!PlayerControlVisibilityPolicy.showsDockOnReturnToWindow(wasAway: true, isAway: false, isClosing: false, isLocked: true))
    }
}
