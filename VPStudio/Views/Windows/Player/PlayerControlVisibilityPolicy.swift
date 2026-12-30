import Foundation

/// Presentation only: don't publish engine intent until the saved route
/// admits the request. The room shares the window's decision, not its clock.
struct PlayerPendingPlay: Equatable {
    static let changed = Notification.Name("VPStudio.PendingPlayChanged")

    let action: PlayerPlayPauseControlAction
    let position: UUID
    let source: UUID

    func owns(position: UUID, source: UUID) -> Bool {
        self.position == position && self.source == source
    }

    func presentation(for state: PlayerPlayPauseControlState) -> PlayerPlayPauseControlState {
        state.action == action ? .preparing : state
    }

    func accepts(_ requested: PlayerPlayPauseControlAction) -> Bool {
        requested == .pause
    }
}

/// Pure-value policy governing when transport controls auto-hide and reappear.
///
/// All timing and decision logic is testable through static functions.
enum PlayerControlVisibilityPolicy {

    // MARK: - Timing

    /// How long after the last interaction before controls auto-hide, in seconds.
    static let autoHideDelay: TimeInterval = 10.0

    /// The opacity-fade animation duration when controls hide, in seconds.
    static let fadeOutDuration: Double = 0.35

    /// The opacity-fade animation duration when controls reappear, in seconds.
    static let fadeInDuration: Double = 0.22

    // MARK: - Auto-Hide Guards

    /// Determines whether controls should auto-hide given the current state.
    ///
    /// Returns `true` only when playback is active, the player is actively
    /// playing (not paused), and no modal interactions (scrubbing, pickers,
    /// cinema/environment sheets, lock) are already controlling presentation.
    static func shouldAutoHide(
        playbackState: PlayerPlaybackState,
        isPlaying: Bool,
        isScrubbing: Bool,
        isShowingSubtitlePicker: Bool,
        isShowingAudioPicker: Bool,
        isControlsLocked: Bool,
        isShowingEnvironmentPicker: Bool = false,
        isShowingCinemaSettings: Bool = false,
        isVoiceOverRunning: Bool = false
    ) -> Bool {
        // Auto-hide is a one-way door under VoiceOver. The only affordance that
        // brings the chrome back is a tap on the video surface, and that surface
        // is `accessibilityHidden` — so once the controls hid themselves, a
        // VoiceOver user had no reachable element to restore them and lost the
        // player for the rest of the session.
        guard !isVoiceOverRunning else { return false }
        guard playbackState == .playing else { return false }
        guard isPlaying else { return false }
        guard !isScrubbing else { return false }
        guard !isShowingSubtitlePicker && !isShowingAudioPicker else { return false }
        guard !isShowingEnvironmentPicker && !isShowingCinemaSettings else { return false }
        guard !isControlsLocked else { return false }
        return true
    }

    // MARK: - Reappear Triggers

    /// VoiceOver can turn on after the dock has already hidden. The hidden
    /// video surface isn't a VoiceOver control, so reveal the dock unless
    /// another visible surface (a sheet, player lock or AVKit) owns input.
    static func shouldRevealWindowedControlsForVoiceOver(
        isVoiceOverRunning: Bool,
        isShowingControls: Bool,
        isLocked: Bool,
        isCovered: Bool
    ) -> Bool {
        isVoiceOverRunning && !isShowingControls && !isLocked && !isCovered
    }

    /// Coming back to the window from a room shows the dock for one idle
    /// interval, as starting playback (and leaving Apple's expanded player)
    /// does; otherwise the viewer's first act is a tap to find the controls.
    /// Not while the player closes, the controls are locked, or the movie
    /// goes on somewhere other than the window.
    static func showsDockOnReturnToWindow(wasAway: Bool, isAway: Bool, isClosing: Bool, isLocked: Bool) -> Bool {
        wasAway && !isAway && !isClosing && !isLocked
    }

    /// The set of events that should cause controls to reappear.
    enum ReappearTrigger: String, CaseIterable, Sendable {
        case tap
        case pointerMovement
        case keyboardShortcut
        case seekAction
    }

    /// Returns whether a given trigger should cause controls to show.
    /// Currently all triggers are valid; this exists to let us selectively
    /// disable triggers in the future (e.g., during a cinematic intro).
    static func shouldReappear(for trigger: ReappearTrigger) -> Bool {
        true
    }
}
