import Foundation

enum PlayerAudioSyncPolicy {
    static let limit = 10_000

    static func bounded(_ milliseconds: Int) -> Int { max(-limit, min(limit, milliseconds)) }

    static func adjusted(_ current: Int, by delta: Int) -> Int {
        let (value, overflow) = bounded(current).addingReportingOverflow(delta)
        return overflow ? (delta > 0 ? limit : -limit) : bounded(value)
    }

    static func seconds(_ milliseconds: Int) -> TimeInterval { Double(bounded(milliseconds)) / 1_000 }

    static func effect(_ milliseconds: Int) -> String {
        let value = bounded(milliseconds)
        guard value != 0 else { return "Matching the video" }
        return String(format: "Playing audio %.1fs %@", Double(abs(value)) / 1_000, value > 0 ? "later" : "earlier")
    }
}

struct PlayerAudioTimingSliderEdit {
    private enum Phase {
        case idle
        case dragging(original: Int, draft: Int)
        case interrupted
    }

    private var phase = Phase.idle

    var preview: Int? {
        guard case let .dragging(_, draft) = phase else { return nil }
        return draft
    }

    mutating func begin(at applied: Int) {
        guard preview == nil else { return }
        phase = .dragging(original: applied, draft: applied)
    }

    mutating func setValue(_ rawValue: Double, applied: Int) -> Int? {
        guard rawValue.isFinite else { return nil }
        let limit = Double(PlayerAudioSyncPolicy.limit)
        let value = Int(min(limit, max(-limit, rawValue)).rounded())
        switch phase {
        case .idle:
            // A discrete adjustment does not have to start a drag.
            return value == applied ? nil : value
        case .dragging(let original, _):
            phase = .dragging(original: original, draft: value)
            return nil
        case .interrupted:
            return nil
        }
    }

    mutating func end(at applied: Int) -> Int? {
        defer { phase = .idle }
        guard case let .dragging(original, draft) = phase, original == applied, draft != applied else { return nil }
        return draft
    }

    mutating func interrupt() {
        guard preview != nil else { return }
        phase = .interrupted
    }
}
