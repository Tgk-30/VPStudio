import Foundation

/// What the player window needs from a decoding engine beyond transport:
/// audio timing and proof of a rendered picture.
@MainActor
protocol PlayerDecoderSurface: AnyObject {
    var supportsAudioTiming: Bool { get }
    /// Positive seconds play sound later. Returns false if not applied.
    func setAudioDelay(_ seconds: TimeInterval) -> Bool
    /// Presentation time of the picture currently on screen, if any.
    var renderedVideoFrameTime: TimeInterval? { get }
    /// Changes whenever a different picture reaches the screen.
    var renderedVideoFrameGeneration: UInt64 { get }
}

extension VPPlaybackSession: PlayerDecoderSurface {}
