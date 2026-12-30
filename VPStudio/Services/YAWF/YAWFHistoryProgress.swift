import Foundation

struct YAWFHistoryProgressSample: Equatable, Sendable {
    let position: Double
    let duration: Double

    init?(position: Double, duration: Double, startingAt: Double) {
        guard position.isFinite, duration.isFinite, startingAt.isFinite,
              position >= 0, duration > 0, duration <= 31_536_000 else { return nil }
        let boundedPosition = min(position, duration)
        // An immediate close while the initial seek settles is not a new checkpoint.
        guard abs(boundedPosition - startingAt) >= 0.75 else { return nil }
        self.position = boundedPosition
        self.duration = duration
    }
}

enum YAWFHistoryProgressFeedback: Equatable, Sendable {
    case saving, saved, conflict, runtimeMismatch, trackingDisabled, firstPlayUnavailable, unconfirmed

    var message: String {
        switch self {
        case .saving: "Saving your position to YAWF…"
        case .saved: "Progress saved to your YAWF profile."
        case .conflict: "The server kept its saved position because the position or profile changed."
        case .runtimeMismatch: "This release has a different runtime. The server kept its saved position."
        case .trackingDisabled: "Guest Mode kept the server’s saved position unchanged."
        case .firstPlayUnavailable: "This YAWF server can’t save a first-time position yet."
        case .unconfirmed: "Couldn’t confirm the YAWF save. Refresh server history before trying again."
        }
    }

    var symbol: String {
        switch self {
        case .saving: "clock"
        case .saved: "checkmark.circle"
        case .trackingDisabled: "person.crop.circle.badge.clock"
        default: "exclamationmark.circle"
        }
    }
}
