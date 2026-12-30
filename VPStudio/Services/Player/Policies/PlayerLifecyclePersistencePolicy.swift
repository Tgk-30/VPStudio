import SwiftUI

/// Pure mapping from a `ScenePhase` (or transition between phases) to the
/// watch-progress lifecycle action the player should take.
///
/// Keeping this logic free of view/engine state lets the headset
/// doff/don, sleep/wake, and backgrounding behavior be exhaustively unit
/// tested without spinning up SwiftUI or AVKit. `PlayerView` owns the side
/// effects (persisting to the database, stopping the periodic timer, and
/// re-seeking the engine); this policy only decides *what* should happen.
enum PlayerLifecyclePersistencePolicy {
    enum Action: Equatable {
        case none
        case persistProgress
        case persistAndStopTimer
        case reanchorResume
    }

    /// What to do when the scene settles into a given phase.
    ///
    /// - `.background` (full suspend, e.g. doff or app backgrounded): persist
    ///   the current progress and stop the periodic persistence timer so no
    ///   work runs while suspended.
    /// - `.inactive` (transient, e.g. sleep/wake or control-center pull-down):
    ///   persist progress but keep the timer alive.
    /// - `.active`: no persistence action is required on settle.
    static func persistenceAction(for phase: ScenePhase) -> Action {
        switch phase {
        case .background:
            return .persistAndStopTimer
        case .inactive:
            return .persistProgress
        case .active:
            return .none
        @unknown default:
            return .none
        }
    }

    /// What to do on the transition into a new phase. Returning to `.active`
    /// from a suspended/inactive phase means the engine may have been torn
    /// down or reset, so the resume point should be re-anchored.
    static func reanchorAction(previous: ScenePhase, current: ScenePhase) -> Action {
        guard current == .active else { return .none }
        switch previous {
        case .background, .inactive:
            return .reanchorResume
        case .active:
            return .none
        @unknown default:
            return .none
        }
    }
}

/// Recover a still-open preparation, not a new playback session. The
/// departure position stays in memory even when history is unavailable.
enum PlayerForegroundResumeRecovery {
    struct Departure: Equatable {
        let checkpoint: PlaybackCheckpointIdentity
        let source: UUID
        let positionRevision: UUID
        let time: TimeInterval

        func belongs(to checkpoint: PlaybackCheckpointIdentity?, source: UUID, positionRevision: UUID) -> Bool {
            self.checkpoint == checkpoint && self.source == source && self.positionRevision == positionRevision
        }
    }

    static func captureDeparture(previous: Departure?, wasActive: Bool, checkpoint: PlaybackCheckpointIdentity,
                                 source: UUID, positionRevision: UUID, time: TimeInterval) -> Departure? {
        if !wasActive, previous?.checkpoint != checkpoint || previous?.source != source { return nil }
        guard time.isFinite, time >= 0 else {
            return !wasActive && previous?.positionRevision == positionRevision ? previous : nil
        }
        let sample = Departure(checkpoint: checkpoint, source: source, positionRevision: positionRevision, time: time)
        guard !wasActive, let previous else { return sample }
        // A second away phase can see a reset decoder. Keep the last confirmed
        // clock unless a newer transport action intentionally changed it.
        return previous.positionRevision != positionRevision || time > previous.time ? sample : previous
    }

    @MainActor
    static func restoreIfNeeded(
        ownsRequest: () -> Bool,
        departureTime: TimeInterval,
        consultHistory: Bool = true,
        drainCheckpoint: () async -> Void,
        savedPosition: () async -> TimeInterval?,
        currentPosition: () -> TimeInterval,
        apply: (TimeInterval) -> Void
    ) async {
        guard !Task.isCancelled, ownsRequest(), departureTime.isFinite, departureTime >= 0 else { return }
        var target = departureTime
        if consultHistory {
            await drainCheckpoint()
            guard !Task.isCancelled, ownsRequest() else { return }
            let saved = await savedPosition()
            guard !Task.isCancelled, ownsRequest() else { return }
            if let saved, saved.isFinite, saved > 0 {
                target = min(saved, target)
            }
        }
        // A rewind before suspension may be too early to replace the saved
        // history row. The in-memory position is still the ceiling.
        guard target > 0,
              WatchProgressResumePolicy.shouldReseek(persistedResume: target, engineCurrentTime: currentPosition()) else { return }
        apply(target)
    }
}

/// Only the transport that we paused can be started on return. A new
/// preparation or transport action while away retires the old request.
struct PlayerWindowSuspension {
    private let source: UUID
    private let position: UUID

    static func capture(phase: ScenePhase, windowed: Bool, requestsPlayback: Bool,
                        source: UUID, pause: () -> UUID) -> Self? {
        guard phase == .background, windowed, requestsPlayback else { return nil }
        return Self(source: source, position: pause())
    }

    func owns(source: UUID, position: UUID) -> Bool {
        self.source == source && self.position == position
    }
}
