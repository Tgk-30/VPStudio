import Foundation

/// When the player's controls may auto-hide: a full idle interval after the
/// viewer's latest use of a control, not just after the reveal. On the
/// headset the dock hid a few seconds after it appeared while the skip
/// buttons were being used: they never moved the deadline.
///
/// A reference with no observation, so marking an interaction never
/// re-renders the player. Controls report their own use (no gesture is laid
/// over the dock, which could take the first pinch from a button or slider).
@MainActor
final class PlayerControlsIdleClock {
    enum Control: CaseIterable {
        case transport, menu, speed, subtitles, audio, timeline, volume, shortcut, picture, chapter, next, expand
    }

    func used(_ control: Control, at uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard uptime >= lastInteraction else { return }
        lastControl = control
        noteInteraction(at: uptime)
    }

    private(set) var lastControl: Control?
    private(set) var lastInteraction: TimeInterval = -.infinity

    /// The controls were revealed or used at `uptime`.
    func noteInteraction(at uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        lastInteraction = max(lastInteraction, uptime)
    }

    /// Seconds still to wait before hiding after `idle` seconds without use;
    /// zero once the controls have been idle that long.
    func remainingIdle(_ idle: TimeInterval, at uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) -> TimeInterval {
        guard lastInteraction.isFinite else { return 0 }
        return max(0, lastInteraction + idle - uptime)
    }
}

extension Duration {
    /// The duration in seconds, for comparisons with uptime clocks.
    var playerSeconds: TimeInterval {
        let parts = components
        return TimeInterval(parts.seconds) + TimeInterval(parts.attoseconds) / 1e18
    }
}

/// When the last decoded picture was seen. The player notes a time on every
/// decoded-frame poll, several times a second; held in `@State` as this
/// object, those writes are invisible to SwiftUI. The view only needs to know
/// whether there has been a picture at all, and `note` says when that changes.
final class PlayerDecodedFrameStamp {
    private(set) var lastFrameAt: Date?

    var hasFrame: Bool { lastFrameAt != nil }

    /// Records the time (nil when the picture is lost or reset). True only
    /// when `hasFrame` changed: the one moment the view has to redraw.
    @discardableResult
    func note(_ time: Date?) -> Bool {
        let had = hasFrame
        lastFrameAt = time
        return had != hasFrame
    }
}
