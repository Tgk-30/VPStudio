import Foundation
import AVFoundation

enum PlayerEngineKind: String, Sendable, CaseIterable {
    case ksPlayer
    case avPlayer

    var displayName: String {
        switch self {
        case .ksPlayer:
            return "VPStudio Player"
        case .avPlayer:
            // The name a person reads (journey J47).
            return "Apple's player"
        }
    }
}

enum PlayerPlaybackState: String, Sendable, Equatable {
    case preparing
    case buffering
    case playing
    case failed
}

/// A delivery label can be absent or wrong. Use the selected picture, not
/// the window size or the largest advertised variant, to raise read-ahead.
enum PlayerPictureBufferPolicy {
    nonisolated static func isUltraHD(_ size: CGSize) -> Bool {
        guard (1...65_536).contains(size.width), (1...65_536).contains(size.height) else { return false }
        return max(size.width, size.height) >= 3840 || min(size.width, size.height) >= 2160
    }
}

enum PlayerStallPhase: Sendable, Equatable {
    case startup
    case continuousPlayback
}

enum PlayerStallRecoveryAction: Sendable, Equatable {
    case none
    case markBuffering
    case replay
    case rebuild
    case failover
}

/// Shared recovery timing for startup and mid-playback stalls.
///
/// The policy intentionally has no buffered-byte or audio-clock input. Those
/// signals are useful diagnostics, but neither proves that video is decoding.
/// Callers feed `didDecodeNewVideoFrame` from a real decoder/display signal and
/// reset `elapsedWithoutVideoFrame` whenever a new frame arrives.
enum PlayerVideoStallPolicy {
    static func action(
        phase: PlayerStallPhase,
        playbackRequested: Bool,
        userPaused: Bool,
        didDecodeNewVideoFrame: Bool,
        elapsedWithoutVideoFrame: TimeInterval,
        recoveryAttempts: Int
    ) -> PlayerStallRecoveryAction {
        guard playbackRequested, !userPaused else { return .none }
        guard !didDecodeNewVideoFrame else { return .none }
        guard elapsedWithoutVideoFrame.isFinite, elapsedWithoutVideoFrame >= 0 else {
            return .none
        }

        switch phase {
        case .startup:
            if elapsedWithoutVideoFrame >= 12 { return .failover }
            if recoveryAttempts == 0, elapsedWithoutVideoFrame >= 1.5 { return .replay }
            if recoveryAttempts == 1, elapsedWithoutVideoFrame >= 4 { return .rebuild }
            return .markBuffering

        case .continuousPlayback:
            if elapsedWithoutVideoFrame >= 30 { return .failover }
            if recoveryAttempts == 0, elapsedWithoutVideoFrame >= 8 { return .replay }
            if recoveryAttempts == 1, elapsedWithoutVideoFrame >= 15 { return .rebuild }
            return .markBuffering
        }
    }
}

/// A decoded-frame output is only a trustworthy stall detector after that exact
/// probe has emitted a frame. Some AVFoundation pipelines render normally while
/// AVPlayerItemVideoOutput remains unavailable, which must stay a no-op rather
/// than starting a replay/rebuild loop.
enum DecodedFrameProbeArmingPolicy {
    static func nextArmedState(
        isArmed: Bool,
        didDecodeNewVideoFrame: Bool
    ) -> Bool {
        isArmed || didDecodeNewVideoFrame
    }

    static func shouldEvaluateStall(
        isArmed: Bool,
        didDecodeNewVideoFrame: Bool
    ) -> Bool {
        isArmed && !didDecodeNewVideoFrame
    }
}

/// Corroborates the optional pixel probe with the live AVPlayer clock, not
/// requested rate or a queued periodic callback. This does not prove display.
struct NativeVideoProbeClockEvidence {
    private var previous: (mediaTime: TimeInterval, uptime: TimeInterval)?
    private var lastAdvance: TimeInterval?
    private var consecutiveAdvances = 0

    mutating func observe(
        transportIsPlaying: Bool,
        mediaTime: TimeInterval,
        uptime: TimeInterval,
        rate: Float
    ) -> Bool {
        guard transportIsPlaying, mediaTime.isFinite, mediaTime >= 0,
              uptime.isFinite, rate.isFinite else {
            self = Self()
            return false
        }
        let prior = previous
        previous = (mediaTime, uptime)
        guard let prior else { return false }
        let wallDelta = uptime - prior.uptime
        let mediaDelta = mediaTime - prior.mediaTime
        // A backwards correction, scheduling gap or forward seek is not
        // consecutive presentation progress.
        guard wallDelta >= 0, wallDelta <= 1.0, mediaDelta >= -0.05,
              mediaDelta <= wallDelta * max(1, Double(rate)) + 0.25 else {
            lastAdvance = nil
            consecutiveAdvances = 0
            return false
        }
        if let lastAdvance, uptime - lastAdvance > 0.75 {
            self.lastAdvance = nil
            consecutiveAdvances = 0
        }
        if mediaDelta > 0.005, wallDelta > 0 {
            lastAdvance = uptime
            consecutiveAdvances = min(2, consecutiveAdvances + 1)
        }
        return consecutiveAdvances >= 2
    }
}

enum PlayerEngineError: LocalizedError, Equatable {
    case invalidStreamURL(String)
    case startupTimeout(PlayerEngineKind)
    case initializationFailed(PlayerEngineKind, String)

    static func redactedInvalidStreamURL(_ url: URL) -> PlayerEngineError {
        let absoluteString = url.absoluteString
        guard !absoluteString.isEmpty else { return .invalidStreamURL("") }
        return .invalidStreamURL(IndexerLogSanitizer.redactedURLString(absoluteString))
    }

    var errorDescription: String? {
        switch self {
        case .invalidStreamURL(let value):
            return "Invalid stream URL: \(IndexerLogSanitizer.redactedMessage(value))"
        case .startupTimeout(let engine):
            return "\(engine.displayName) timed out before playback started."
        case .initializationFailed(let engine, let message):
            return "\(engine.displayName) failed: \(IndexerLogSanitizer.redactedMessage(message))"
        }
    }
}

struct PreparedPlaybackSession {
    let engineKind: PlayerEngineKind
    let streamURL: URL
    let avPlayer: AVPlayer?
    /// VPStudio Player's session and the request it opens with (`.ksPlayer`).
    let playbackSession: VPPlaybackSession?
    let playbackRequest: VPPlaybackSession.Request?
    // Only the optional caption adapter can be retried as the original item.
    var usesProgressiveCaptionAdapter = false
    var expandedLanding: AVPlayerEngine.ExpandedLanding? = nil
}

protocol PlayerEngine {
    var kind: PlayerEngineKind { get }
    func canHandle(stream: StreamInfo) -> Bool
    @MainActor func prepare(stream: StreamInfo) async throws -> PreparedPlaybackSession
}
