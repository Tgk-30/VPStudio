import AVFoundation
import Foundation
import MediaPlayer

/// The system's view of a window session: Now Playing elapsed time, the
/// remote Play/Pause commands, and pausing for an audio interruption (and
/// resuming when the system says to). The player window observes the
/// session's state, so these changes reach its controls like any other.
@MainActor
final class VPPlaybackSystemControls {
    private weak var session: VPPlaybackSession?
    private var targets: [(MPRemoteCommand, Any)] = []
    private var interruption: NSObjectProtocol?
    private var lastPublished: (time: TimeInterval, duration: TimeInterval, rate: Float)?

    enum Command: Sendable { case play, pause, toggle }

    init(session: VPPlaybackSession) {
        self.session = session
        let center = MPRemoteCommandCenter.shared()
        for (command, kind) in [(center.playCommand, Command.play), (center.pauseCommand, .pause),
                                (center.togglePlayPauseCommand, .toggle)] {
            let target = command.addTarget { [weak self] _ in
                MainActor.assumeIsolated { self?.perform(kind) ?? .commandFailed }
            }
            targets.append((command, target))
        }
        interruption = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification,
                                                              object: nil, queue: .main) { [weak self] note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
                .flatMap { AVAudioSession.InterruptionType(rawValue: $0) }
            let options = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt)
                .map { AVAudioSession.InterruptionOptions(rawValue: $0) } ?? []
            MainActor.assumeIsolated {
                guard let session = self?.session, session.isReadyToPlay else { return }
                switch type {
                case .began: session.interruptionBegan()
                // Not a press: it never starts an ended film over.
                case .ended: session.interruptionEnded(shouldResume: options.contains(.shouldResume))
                default: break
                }
            }
        }
    }

    func perform(_ command: Command) -> MPRemoteCommandHandlerStatus {
        guard let session, session.isReadyToPlay else { return .commandFailed }
        // Nothing is left to play. Starting the film over is the page's Replay; if the page declines, "success" would be untrue.
        if session.state == .ended, command != .pause {
            return session.onReplayAsked?() == true ? .success : .noActionableNowPlayingItem
        }
        switch command {
        case .play: session.play()
        case .pause: session.pause()
        case .toggle: session.isPlaying ? session.pause() : session.play()
        }
        return .success
    }

    /// Publishes the clock to Now Playing when it changed meaningfully.
    func update() {
        guard let session, session.isReadyToPlay else { return }
        let time = session.currentTime, duration = session.duration
        let rate: Float = session.isPlaying ? session.rate : 0
        if let last = lastPublished, abs(last.time - time) < 1, last.duration == duration, last.rate == rate { return }
        lastPublished = (time, duration, rate)
        var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = time
        if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        info[MPNowPlayingInfoPropertyPlaybackRate] = rate
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    func invalidate() {
        for (command, target) in targets { command.removeTarget(target) }
        targets = []
        if let interruption { NotificationCenter.default.removeObserver(interruption) }
        interruption = nil
        if lastPublished != nil { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil }
        lastPublished = nil
    }
}
