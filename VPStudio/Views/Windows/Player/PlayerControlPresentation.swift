import Foundation

struct PlayerControlPresentation: Equatable {
    let symbolName: String
    let label: String
    let accessibilityValue: String
}

enum PlayerPlayPauseControlState: Equatable, Sendable {
    case playing
    case paused
    case buffering
    case preparing
    case ended
    case failed

    /// Compatibility entry point for callers that only have the observed
    /// engine flag. Loading states imply an outstanding play request, while a
    /// non-playing `.playing` snapshot is treated as an explicit pause.
    static func from(
        playbackState: PlayerPlaybackState,
        isCurrentlyPlaying: Bool
    ) -> PlayerPlayPauseControlState {
        let inferredPlaybackRequest = playbackState == .preparing
            || playbackState == .buffering
            || isCurrentlyPlaying
        return from(
            playbackState: playbackState,
            isPlaybackRequested: inferredPlaybackRequest,
            isCurrentlyPlaying: isCurrentlyPlaying,
            hasPlaybackEnded: false
        )
    }

    /// Resolves the transport action from durable user intent first, while
    /// still respecting terminal and actually-playing engine states.
    ///
    /// `AVPlayer.rate` and `timeControlStatus` legitimately report a temporary
    /// non-playing state while waiting to minimize stalls. In that window the
    /// outstanding request remains true, so the honest action is Pause — not a
    /// second Play request. Conversely, an explicit pause remains Play even if
    /// the coarse playback phase has not yet left `.buffering`/`.playing`.
    static func from(
        playbackState: PlayerPlaybackState,
        isPlaybackRequested: Bool,
        isCurrentlyPlaying: Bool,
        hasPlaybackEnded: Bool
    ) -> PlayerPlayPauseControlState {
        if playbackState == .failed {
            return .failed
        }
        if hasPlaybackEnded {
            return .ended
        }
        guard isPlaybackRequested else {
            // A lagging observed frame can still be actively playing after a
            // pause request; keep Pause available until the engine confirms it
            // stopped. Otherwise the explicit pause owns the presentation.
            return isCurrentlyPlaying ? .playing : .paused
        }

        switch playbackState {
        case .preparing:
            return .preparing
        case .buffering:
            return .buffering
        case .playing:
            // The coarse phase can remain `.playing` while the engine waits
            // for more media. The durable request makes this a cancellable
            // buffering state, not an apparent user pause.
            return isCurrentlyPlaying ? .playing : .buffering
        case .failed:
            return .failed
        }
    }
}

enum PlayerPlayPauseControlAction: Equatable, Sendable {
    case pause
    case play
    case replay
    case retry
}

extension PlayerPlayPauseControlState {
    var action: PlayerPlayPauseControlAction {
        switch self {
        case .playing, .buffering, .preparing:
            return .pause
        case .paused:
            return .play
        case .ended:
            return .replay
        case .failed:
            return .retry
        }
    }

    var showsPendingPlaybackProgress: Bool {
        self == .buffering || self == .preparing
    }
}

enum PlayerPlaybackEndPolicy {
    static let endTolerance: TimeInterval = 0.125

    static func hasReachedEnd(
        currentTime: TimeInterval,
        duration: TimeInterval,
        tolerance: TimeInterval = endTolerance
    ) -> Bool {
        guard currentTime.isFinite,
              duration.isFinite,
              tolerance.isFinite,
              duration > 0,
              tolerance >= 0 else {
            return false
        }
        return currentTime >= max(0, duration - tolerance)
    }
}

enum PlayerControlPresentationMapper {
    static func playPause(
        playbackState: PlayerPlaybackState,
        isCurrentlyPlaying: Bool
    ) -> PlayerControlPresentation {
        let state = PlayerPlayPauseControlState.from(
            playbackState: playbackState,
            isCurrentlyPlaying: isCurrentlyPlaying
        )
        return playPause(for: state)
    }

    static func playPause(
        playbackState: PlayerPlaybackState,
        isPlaybackRequested: Bool,
        isCurrentlyPlaying: Bool,
        hasPlaybackEnded: Bool
    ) -> PlayerControlPresentation {
        playPause(for: PlayerPlayPauseControlState.from(
            playbackState: playbackState,
            isPlaybackRequested: isPlaybackRequested,
            isCurrentlyPlaying: isCurrentlyPlaying,
            hasPlaybackEnded: hasPlaybackEnded
        ))
    }

    static func playPause(for state: PlayerPlayPauseControlState) -> PlayerControlPresentation {
        switch state {
        case .playing:
            return PlayerControlPresentation(
                symbolName: "pause.fill",
                label: "Pause",
                accessibilityValue: "Playing"
            )
        case .paused:
            return PlayerControlPresentation(
                symbolName: "play.fill",
                label: "Play",
                accessibilityValue: "Paused"
            )
        case .buffering:
            return PlayerControlPresentation(
                symbolName: "pause.fill",
                label: "Pause",
                accessibilityValue: "Buffering"
            )
        case .preparing:
            return PlayerControlPresentation(
                symbolName: "pause.fill",
                label: "Pause",
                accessibilityValue: "Preparing"
            )
        case .ended:
            return PlayerControlPresentation(
                symbolName: "arrow.counterclockwise",
                label: "Replay",
                accessibilityValue: "Ended"
            )
        case .failed:
            return PlayerControlPresentation(
                symbolName: "arrow.clockwise",
                label: "Retry",
                accessibilityValue: "Failed"
            )
        }
    }
}
