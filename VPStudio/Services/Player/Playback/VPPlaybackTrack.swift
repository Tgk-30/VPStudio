import AVFoundation
import Foundation

/// An audio or embedded subtitle track the player window lists. Tracks are
/// objects: PlayerView ties a menu row to one exact track of one open file
/// (`PlayerCompatibilityTrackChoice`), so a row can't select a track that a
/// reopen or another session replaced.
@MainActor
protocol VPPlaybackTrack: AnyObject {
    var trackID: Int32 { get }
    var name: String { get }
    var description: String { get }
    var languageCode: String? { get }
    var isEnabled: Bool { get set }
    var isImageSubtitle: Bool { get }
    var mediaType: AVMediaType { get }
    /// Channels in the source (audio only).
    var sourceChannelCount: Int? { get }
}

/// The window player's state machine, as PlayerView's readiness, progress and
/// recovery policies use it. `VPPlaybackSession.decoderState` derives it from
/// the session: a file that opened paused is `readyToPlay` until it first
/// plays, so it isn't mistaken for the viewer pressing Pause; `bufferFinished`
/// is playing with data in hand.
enum PlayerDecoderState: Equatable, Sendable, CustomStringConvertible {
    case initialized, preparing, readyToPlay, buffering, bufferFinished, paused, playedToTheEnd, error

    var description: String {
        switch self {
        case .initialized: "initialized"
        case .preparing: "preparing"
        case .readyToPlay: "readyToPlay"
        case .buffering: "buffering"
        case .bufferFinished: "bufferFinished"
        case .paused: "paused"
        case .playedToTheEnd: "playedToTheEnd"
        case .error: "error"
        }
    }
}
