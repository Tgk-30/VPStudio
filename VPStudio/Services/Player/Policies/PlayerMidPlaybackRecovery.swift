import Foundation

/// When a stream fails after the film has been playing (the connection
/// dropped, a CDN node went away), the player reconnects at the position it
/// stopped instead of failing back to the opening. Bounded so a link that
/// keeps dying ends in the normal failure screen rather than a loop.
enum PlayerMidPlaybackRecovery {
    /// A slow buffer mid-film is not an opening timeout, nor evidence
    /// that a provider link expired.
    struct RebufferTimeout: Error {
        let engine: PlayerEngineKind
    }

    static func watchdogFailure(for engine: PlayerEngineKind) -> Error {
        RebufferTimeout(engine: engine)
    }

    /// Silent reconnects per stream before the failure is shown.
    static let maximumRecoveries = 2
    /// Played seconds that count as "it was playing", not a startup failure.
    static let minimumPlayedSeconds: TimeInterval = 5
    /// Resume this far before the last frame shown, so nothing is skipped.
    static let rewind: TimeInterval = 2

    /// Where the opening is when the film stops.
    enum Opening: Equatable, CaseIterable {
        /// Waiting for the film, or for proof that its pictures progress. It
        /// sees a failure itself: it goes on to its next engine, or shows the
        /// failure. (Another source is tried only if no picture has played.)
        case running
        /// Reported ready; only the viewer's room is still opening. Nothing in
        /// it handles a failure any more.
        case ready
        /// Waiting for the picture of a paused film's failed skip. Its wait
        /// ends when the failure is shown.
        case resumingPaused
        case ended
    }

    /// How the film stopped: a failed read or decoder, or an end long before
    /// the full runtime (a truncated copy).
    enum Stop: Equatable, CaseIterable { case failed, endedEarly }

    /// The one owner of a stop. All but `leaveToOpening` retire a running
    /// opening first.
    enum Response: Equatable, Sendable {
        case leaveToOpening
        case reconnect(TimeInterval)
        case showFailure
    }

    /// - Parameter skipTarget: where the viewer skipped to from a picture, not
    ///   yet reached. A running opening gives the failure up then: another
    ///   copy from the start is not what they asked for.
    static func response(to stop: Stop, opening: Opening, skipTarget: TimeInterval?, lastPlayed: TimeInterval,
                         duration: TimeInterval, priorRecoveries: Int, sourceWasRemoved: Bool = false) -> Response {
        if opening == .running, skipTarget == nil { return .leaveToOpening }
        // An early end never reconnects: the same copy would end at the same
        // place again. The failure screen offers another one.
        guard stop == .failed, opening != .resumingPaused, !sourceWasRemoved,
              let position = resumePosition(lastPlayed: lastPlayed, duration: duration, priorRecoveries: priorRecoveries,
                                            unreachedSeekTarget: skipTarget) else { return .showFailure }
        return .reconnect(position)
    }

    /// The position to reconnect at, or nil to show the failure.
    /// - Parameter unreachedSeekTarget: where the viewer last skipped to, if
    ///   the picture never got there. The reconnect goes there, not back to
    ///   where the film was before the skip.
    static func resumePosition(lastPlayed: TimeInterval, duration: TimeInterval, priorRecoveries: Int,
                               unreachedSeekTarget: TimeInterval? = nil) -> TimeInterval? {
        guard priorRecoveries < maximumRecoveries, lastPlayed.isFinite else { return nil }
        if let target = unreachedSeekTarget, target.isFinite, target >= 0 {
            // The viewer skipped, so the film had started, however briefly it
            // played first. Nothing was shown at the target yet, so there is
            // nothing to rewind over.
            guard duration.isFinite, duration > 0 else { return target }
            return min(target, max(0, duration - rewind))
        }
        guard lastPlayed >= minimumPlayedSeconds else { return nil }
        // Ending within the last few seconds is a finish, not a dropped connection.
        if duration.isFinite, duration > 0, lastPlayed >= duration - rewind { return nil }
        return max(0, lastPlayed - rewind)
    }
}
