import Foundation

enum PlayerKeyboardAction: Equatable, Sendable {
    case togglePlayback
    case seekRelative(TimeInterval)
    case seekToFraction(Double)
    case changeVolume(Float)
    case toggleMute
    case expandViewing
    case showHelp

    var allowsRepeat: Bool {
        switch self {
        case .seekRelative, .changeVolume: return true
        default: return false
        }
    }
}

struct PlayerKeyboardConfiguration: Equatable, Sendable {
    enum Mode: String, CaseIterable, Identifiable, Sendable {
        case classic, matchSkipButtons, off

        var id: Self { self }
        var title: String {
            switch self {
            case .classic: "Classic"
            case .matchSkipButtons: "Match Skip Buttons"
            case .off: "Off"
            }
        }
    }

    var mode: Mode = .classic
    var buttonSkipSeconds = 10
    var forwardButtonSeconds: Int?
    var isEnabled: Bool { mode != .off }
    var letterSeekSeconds: Int { 10 }
    var arrowSeekSeconds: Int {
        arrowSeconds(buttonSkipSeconds)
    }
    var forwardArrowSeekSeconds: Int {
        arrowSeconds(forwardButtonSeconds ?? buttonSkipSeconds)
    }

    private func arrowSeconds(_ seconds: Int) -> Int {
        guard mode == .matchSkipButtons else { return 5 }
        return PlayerControlPreferences.seekIntervals.contains(seconds) ? seconds : 10
    }
}

/// Window-scoped shortcuts. Sheets, native theater and editing controls own
/// their keyboard input; this policy never overrides those responders.
enum PlayerKeyboardPolicy {
    static func action(
        key: String,
        hasCommandModifier: Bool = false,
        isRepeat: Bool = false,
        isEnabled: Bool = true,
        configuration: PlayerKeyboardConfiguration = .init()
    ) -> PlayerKeyboardAction? {
        guard isEnabled, configuration.isEnabled, !hasCommandModifier else { return nil }
        let action: PlayerKeyboardAction
        switch key.lowercased() {
        case " ", "k": action = .togglePlayback
        case "left": action = .seekRelative(-Double(configuration.arrowSeekSeconds))
        case "right": action = .seekRelative(Double(configuration.forwardArrowSeekSeconds))
        case "j": action = .seekRelative(-Double(configuration.letterSeekSeconds))
        case "l": action = .seekRelative(Double(configuration.letterSeekSeconds))
        case "up": action = .changeVolume(0.1)
        case "down": action = .changeVolume(-0.1)
        case "m": action = .toggleMute
        case "f": action = .expandViewing
        case "home": action = .seekToFraction(0)
        case "end": action = .seekToFraction(1)
        case "?": action = .showHelp
        case "0"..."9" where key.count == 1:
            guard let digit = Int(key) else { return nil }
            action = .seekToFraction(Double(digit) / 10)
        default: return nil
        }
        return isRepeat && !action.allowsRepeat ? nil : action
    }

    static func canSeek(duration: TimeInterval) -> Bool {
        PlayerTimelineReadout.hasUsableDuration(duration)
    }

    static func fractionalSeekTarget(_ fraction: Double, in timeline: PlayerEpisodeTimeline,
                                     playbackState: PlayerPlaybackState, hasOwnedTransport: Bool) -> TimeInterval? {
        guard hasOwnedTransport, playbackState == .playing || playbackState == .buffering,
              canSeek(duration: timeline.duration), fraction.isFinite, (0...1).contains(fraction) else { return nil }
        // Use the same clock and next-episode margin as the visible rail.
        return timeline.seekTarget(at: timeline.duration * fraction)
    }
}
