#if DEBUG
import SwiftUI

/// Tests only (batch 42, the coarse form): what a closing player still holds,
/// read from its existing state at four points (end of `cleanupPlayback`, end
/// of `closePlayer`, entry and end of `onDisappear`), plus the surfaces that
/// were dismantled. A mounted test injects one through the environment; the
/// app never does, and none of this is compiled into release.
///
/// It proves that a step happened (a task is gone, the observer removed, the
/// player paused and released). It can't prove order, such as a cancel
/// before a nil: those checks stay where they are.
@MainActor
final class PlayerTeardownRecorder {
    struct Snapshot: Equatable, Sendable {
        let label: String
        /// Names of the player's tasks that are still set.
        let tasksHeld: [String]
        let holdsTimeObserver: Bool
        let holdsAVPlayer: Bool
        /// Nil without a player.
        let avPlayerRate: Float?
        let holdsPlaybackSession: Bool
        let holdsSubtitleService: Bool
        let sharedAVPlayerReleased: Bool
        let sharedVideoRendererReleased: Bool
    }

    private(set) var snapshots: [Snapshot] = []
    private(set) var dismantled: [String] = []

    func record(_ snapshot: Snapshot) { snapshots.append(snapshot) }
    func recordDismantle(_ surface: String) { dismantled.append(surface) }

    func last(_ label: String) -> Snapshot? { snapshots.last { $0.label == label } }
}

extension EnvironmentValues {
    /// Nil in the app.
    @Entry var playerTeardownRecorder: PlayerTeardownRecorder? = nil
}
#endif
