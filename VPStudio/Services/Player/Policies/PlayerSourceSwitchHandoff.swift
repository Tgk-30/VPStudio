import Foundation

/// Changing or retrying the source within one movie or episode isn't a new Resume decision.
/// Keep this in the player only; it must never become a durable checkpoint.
struct PlayerSourceSwitchHandoff: Sendable, Equatable {
    let destinationStreamID: String
    let episodeID: String?
    let position: TimeInterval
    let requestsPlayback: Bool

    func matches(streamID: String, episodeID: String?) -> Bool {
        destinationStreamID == streamID && self.episodeID == episodeID
    }

    func retargeted(to streamID: String, position: TimeInterval? = nil, requestsPlayback: Bool? = nil) -> Self? {
        let position = position ?? self.position
        guard position.isFinite, position >= 0 else { return nil }
        return .init(destinationStreamID: streamID, episodeID: episodeID, position: position,
                     requestsPlayback: requestsPlayback ?? self.requestsPlayback)
    }

    static func pendingOpening(_ pending: Self?, streamID: String, episodeID: String?, hasEnded: Bool) -> Self? {
        guard !hasEnded, let pending, pending.matches(streamID: streamID, episodeID: episodeID),
              pending.position.isFinite, pending.position >= 0 else { return nil }
        return pending
    }

    static func retry(streamID: String, episodeID: String?, position: TimeInterval?,
                      pending: Self?, hasEnded: Bool) -> Self? {
        guard !hasEnded else { return nil }
        if let owned = pendingOpening(pending, streamID: streamID, episodeID: episodeID, hasEnded: hasEnded) {
            return owned
        }
        guard let position, position.isFinite, position >= 0 else { return nil }
        return .init(destinationStreamID: streamID, episodeID: episodeID, position: position, requestsPlayback: true)
    }

    static func ownedClock(livePosition: TimeInterval?, timelinePosition: TimeInterval) -> TimeInterval {
        guard let livePosition, livePosition.isFinite, livePosition >= 0 else { return timelinePosition }
        return livePosition
    }

    static func capture(
        from streamID: String,
        to destinationStreamID: String,
        episodeID: String?,
        ownedPosition: TimeInterval?,
        preparedStartPosition: TimeInterval? = nil,
        pending: Self?,
        hasEnded: Bool,
        requestsPlayback: Bool
    ) -> Self? {
        guard streamID != destinationStreamID,
              let position = continuationPosition(streamID: streamID, episodeID: episodeID,
                ownedPosition: ownedPosition, preparedStartPosition: preparedStartPosition,
                pending: pending, hasEnded: hasEnded) else { return nil }
        return Self(destinationStreamID: destinationStreamID, episodeID: episodeID,
                    position: position, requestsPlayback: requestsPlayback)
    }

    static func continuationPosition(
        streamID: String, episodeID: String?, ownedPosition: TimeInterval?,
        preparedStartPosition: TimeInterval?, pending: Self?, hasEnded: Bool
    ) -> TimeInterval? {
        guard !hasEnded else { return nil }
        if let ownedPosition, ownedPosition.isFinite, ownedPosition >= 0 { return ownedPosition }
        // A decoder that never displayed video may still have an accepted
        // Resume/Start Over decision. Its temporary clock isn't that decision.
        if let preparedStartPosition, preparedStartPosition.isFinite, preparedStartPosition >= 0 {
            return preparedStartPosition
        }
        // A choice can arrive before the replacement preparation resolves.
        if let pending, pending.matches(streamID: streamID, episodeID: episodeID),
           pending.position.isFinite, pending.position >= 0 { return pending.position }
        return nil
    }
}
