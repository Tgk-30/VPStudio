import Foundation
import Observation

/// Per-open actions. Neither repeat points nor the momentary speed are title preferences.
@MainActor @Observable
final class PlayerTransportTools {
    enum RepeatMode: Equatable {
        case off, title, start(Double), section(Range<Double>)

        var a: Double? {
            switch self {
            case .start(let a): a
            case .section(let range): range.lowerBound
            default: nil
            }
        }

        var b: Double? {
            if case .section(let range) = self { return range.upperBound }
            return nil
        }

        var repeats: Bool { self == .title || b != nil }
    }

    private(set) var mode: RepeatMode = .off
    private(set) var holdOwner: UUID?
    private(set) var source = UUID()

    // An embedded controller may have presented a later picture than the
    // one covering its stopped clock. Only an explicit setup may align it.
    enum FramePreparation { case notPrepared, preparing, ready }
    private(set) var systemFrameRequest: UUID?
    private(set) var systemFramePreparationError: String?
    private var frameAnchor: (item: ObjectIdentifier, time: Double)?
    private var awaitingStepJump = false
    var aligningDecodedStep = false
    var aligningSystemStep: Bool { aligningDecodedStep || systemFrameRequest != nil }

    func preparation(for item: ObjectIdentifier, at time: Double) -> FramePreparation {
        if systemFrameRequest != nil { return .preparing }
        guard let frameAnchor, frameAnchor.item == item,
              awaitingStepJump || abs(frameAnchor.time - time) < 0.000_001 else { return .notPrepared }
        return .ready
    }

    func beginSystemFrameStep() -> UUID {
        endSystemFrameStep()
        let token = UUID()
        systemFrameRequest = token
        return token
    }

    func confirmSystemFrame(_ token: UUID, item: ObjectIdentifier, at time: Double) {
        guard systemFrameRequest == token else { return }
        systemFrameRequest = nil
        frameAnchor = (item, time)
    }

    func endSystemFrameStep(error: String? = nil) {
        guard systemFrameRequest != nil || frameAnchor != nil || systemFramePreparationError != error else { return }
        systemFrameRequest = nil
        frameAnchor = nil
        awaitingStepJump = false
        systemFramePreparationError = error
    }

    func steppingFromAnchor() { awaitingStepJump = true }

    func pausedJump(for item: ObjectIdentifier, to time: Double) {
        if let frameAnchor {
            if awaitingStepJump, frameAnchor.item == item {
                self.frameAnchor = (item, time)
                awaitingStepJump = false
            } else if frameAnchor.item != item || abs(frameAnchor.time - time) >= 0.000_001 {
                endSystemFrameStep()
            }
        }
        leaveLoopIfNeeded(at: time)
    }

    // After a return, require a new in-range clock before accepting another
    // boundary. Delayed end events and failed seeks must not start a seek storm.
    @ObservationIgnored private var waitingForLanding = false

    func reset() {
        source = UUID()
        aligningDecodedStep = false
        endSystemFrameStep()
        holdOwner = nil
        clear()
    }

    func clear() {
        mode = .off
        waitingForLanding = false
    }

    func repeatTitle() {
        clear()
        mode = .title
    }

    func markA(at time: Double, duration: Double) {
        guard time.isFinite, duration.isFinite, time >= 0, time + 1 <= duration else { return }
        waitingForLanding = false
        mode = .start(time)
    }

    func canMarkB(at time: Double, duration: Double) -> Bool {
        guard let a = mode.a else { return false }
        return time.isFinite && duration.isFinite && time >= a + 1 && time <= duration
    }

    func markB(at time: Double, duration: Double) {
        guard let a = mode.a, canMarkB(at: time, duration: duration) else { return }
        waitingForLanding = false
        mode = .section(a..<time)
    }

    /// Never dismiss or cancel an explicit Next request.
    func cancelsAutomaticNext(scheduled: Bool, resolution: UUID?, automatic: UUID?) -> Bool {
        mode.repeats && scheduled && (resolution == nil || resolution == automatic)
    }

    func willSeek(to target: Double) {
        endSystemFrameStep()
        leaveLoopIfNeeded(at: target)
    }

    private func leaveLoopIfNeeded(at target: Double) {
        if case .section(let range) = mode, !range.contains(target) { clear() }
    }

    /// Closing during an A–B loop resumes *after* the passage, never back at A.
    func bookmark(_ position: Double) -> Double {
        mode.b ?? position
    }

    /// Called on a real transport tick or an accepted end, never a scrub preview.
    func returnTarget(at time: Double, ended: Bool, requested: Bool, busy: Bool,
                      titleStart: Double, titleEnd: Double) -> Double? {
        guard mode.repeats, requested, !busy, time.isFinite,
              titleStart.isFinite, titleEnd.isFinite, titleStart >= 0, titleEnd > titleStart else { return nil }
        let start = mode.a ?? titleStart
        let end = mode.b ?? titleEnd
        guard start >= titleStart, end <= titleEnd else { clear(); return nil }
        if !ended, time >= start - 0.05, time < end {
            waitingForLanding = false
        }
        guard !waitingForLanding, ended || (mode.b != nil && time >= end) else { return nil }
        waitingForLanding = true
        return start
    }

    func hold(_ id: UUID, source: UUID, requested: Bool) -> Float? {
        guard self.source == source, requested, holdOwner == nil else { return nil }
        holdOwner = id
        return 2
    }

    func release(_ id: UUID, selectedRate: Float) -> Float? {
        guard holdOwner == id else { return nil }
        holdOwner = nil
        return selectedRate
    }
}

/// Bounded presentation timestamps, not retained pictures. Kept across refills
/// of this file so successive backward steps still have a known predecessor.
struct PlayerPictureTimes {
    enum Direction { case backward, forward }
    private var points: [Double] = []

    mutating func record(_ time: Double) {
        guard time.isFinite, time >= 0 else { return }
        // The same picture can come back up to a millisecond away, while
        // `NativeEnginePictureGrid` still finds its place. The newest counts.
        points.removeAll { abs($0 - time) < 0.001 }
        if points.count == 512 { points.removeFirst(128) }
        points.append(time)
    }

    func adjacent(_ direction: Direction, clock: Double, firstVisible: Double?,
                  rate: Double?, end: Double) -> Double? {
        guard clock.isFinite, clock >= 0, end.isFinite, clock < end else { return nil }
        // A seek can land between PTSs. The held picture is then the first
        // visible one *after* the request, not the frame immediately before.
        let time = max(clock, firstVisible ?? clock)
        guard let current = points.filter({ $0 <= time + 0.000_001 }).max() else { return nil }
        let candidate = direction == .forward
            ? points.filter { $0 > current }.min()
            : points.filter { $0 < current }.max()
        // A previous seek may have left a disjoint island of timestamps.
        let gap = max(0.1, 2 / max(1, rate ?? 24))
        guard let candidate, candidate < end, time - current < gap,
              abs(candidate - current) <= gap, direction == .backward || candidate > time else { return nil }
        return candidate
    }
}
