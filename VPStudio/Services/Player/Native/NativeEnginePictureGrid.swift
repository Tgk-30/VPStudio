import CoreMedia
import Foundation

/// Matroska, FLV, Windows Media and RealMedia write picture times in whole
/// milliseconds, so a 23.976 film reads
/// 41 or 42 ms where its pictures are 41.708 ms apart. Where a file's times
/// are such a rounded even grid, this gives back the even grid; everywhere
/// else the file's own times go through untouched.
///
/// A point of the grid is always `start + n * spacing`, counted from the start
/// and never from the last picture: nothing adds up over a film, and pictures
/// may come in decode order. Used by one thread at a time.
struct NativeEnginePictureGrid {
    enum Source: String, Sendable { case track, stream, times, none }

    /// Milliseconds between pictures.
    static let usual: [Double] = ([24_000, 30_000, 48_000, 60_000, 120_000].map { 1_001_000 / $0 }
        + [24, 25, 30, 48, 50, 60, 100, 120].map { 1_000 / $0 }).sorted(by: >)

    /// 23.976 and 24 (29.97 and 30, 59.94 and 60) part by 1 ms per second of
    /// film, and rounding hides at most 1 ms: two seconds tell them apart.
    private static let window = 2_000.0
    private static let roundsToMilliseconds: Set<NativeMediaInput.Container> = [.matroska, .flv, .asf, .realMedia]
    /// How far old evidence may drift per millisecond of film: a spacing
    /// written in whole nanoseconds, no more.
    private static let drift = 0.000_002
    private static let dust = 0.000_001

    private let half: Double
    /// Not the whole half: two of the file's times stay apart, and the check
    /// at an episode's end can still tell them from each other.
    private let most: Double
    private let stated: [(spacing: Double, source: Source)]
    private var spacing: Double?
    private(set) var source = Source.none
    /// Three misfits and no rate that explains them: the times go through as
    /// they are until two seconds of them agree with one rate again.
    private var resting: Bool
    private var start = 0.0, phase = 0.0, low = 0.0, high = 0.0
    private var last: Double?
    private var recent: [Double] = []
    private var misfits: [Double] = []
    private var seen = 0
    private(set) var newGrids = 0, leftAlone = 0
    /// The first two seconds of film have been judged.
    private(set) var hasSettled = false

    /// `unit` is the file's own, in seconds. Nil when its times need no help,
    /// or are so coarse that a picture could move by more than half a millisecond.
    init?(container: NativeMediaInput.Container, unit: Double, trackRate: Double?, streamRate: Double?) {
        guard Self.roundsToMilliseconds.contains(container), unit.isFinite, unit >= 0.000_1, unit <= 0.001 else { return nil }
        half = unit * 500
        most = half * 0.998
        var stated: [(Double, Source)] = []
        for (rate, source) in [(trackRate, Source.track), (streamRate, .stream)] {
            guard let rate, rate.isFinite, rate >= 1, rate <= 1_000 else { continue }
            let exact = 1_000 / rate
            // 23.976 flat or 23.98 stand for the usual rate; 24 doesn't.
            if let usual = Self.usual.first(where: { abs($0 / exact - 1) < 0.000_5 }) { stated.append((usual, source)) }
            stated.append((exact, source))
        }
        self.stated = stated
        spacing = stated.first?.0
        source = stated.first?.1 ?? .none
        resting = stated.isEmpty
    }

    /// The rate in use, once there is one.
    var rate: Double? { resting ? nil : spacing.map { 1_000 / $0 } }

    /// The picture's time on the grid, or nil: leave it as the file says.
    mutating func place(_ time: CMTime) -> CMTime? {
        guard time.isNumeric else { return nil }
        let raw = Double(time.value) / Double(time.timescale) * 1_000
        guard let even = point(for: raw) else { return nil }
        // In whole microseconds.
        return CMTime(value: Int64((min(max(even, raw - most), raw + most) * 1_000).rounded()), timescale: 1_000_000)
    }

    /// Time and length for a picture. The length follows the grid where the
    /// file's own is the same length rounded; a picture held longer keeps it.
    mutating func place(_ time: CMTime, duration: CMTime) -> (time: CMTime, duration: CMTime)? {
        guard let placed = place(time), let spacing else { return nil }
        guard duration.isNumeric, abs(duration.seconds * 1_000 - spacing) <= half * 2 + Self.dust else { return (placed, duration) }
        return (placed, CMTime(value: Int64((spacing * 1_000_000).rounded()), timescale: 1_000_000_000))
    }

    /// The same for a decoded picture.
    mutating func place(_ sample: CMSampleBuffer) -> CMSampleBuffer {
        var timing = CMSampleTimingInfo()
        guard CMSampleBufferGetSampleTimingInfo(sample, at: 0, timingInfoOut: &timing) == noErr,
              let even = place(timing.presentationTimeStamp, duration: timing.duration) else { return sample }
        timing.presentationTimeStamp = even.time
        timing.duration = even.duration
        var copy: CMSampleBuffer?
        guard CMSampleBufferCreateCopyWithNewTiming(allocator: kCFAllocatorDefault, sampleBuffer: sample,
                                                    sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                                    sampleBufferOut: &copy) == noErr, let copy else { return sample }
        return copy
    }

    /// Nil where the file's own time stays, also at the start of a new grid.
    private mutating func point(for raw: Double) -> Double? {
        recent.removeAll { abs(raw - $0) > Self.window }
        recent.append(raw)
        seen += 1
        if !hasSettled, filmInView > Self.window * 0.95 { hasSettled = true }
        guard !resting, let spacing else {
            if seen.isMultiple(of: 12), filmInView > Self.window * 0.95, let found = judged() {
                (self.spacing, source) = found
                resting = false
                misfits.removeAll()
                begin(at: raw)
            }
            leftAlone += 1
            return nil
        }
        guard let last else { begin(at: raw); return nil }
        let n = ((raw - start - phase) / spacing).rounded()
        let needed = raw - start - n * spacing
        let slack = Self.drift * abs(raw - last)
        let lowest = max(low - slack, needed - half), highest = min(high + slack, needed + half)
        guard lowest <= highest + Self.dust else {
            misfit(at: raw)
            return nil
        }
        (low, high, self.last) = (lowest, highest, raw)
        phase = min(max(phase, lowest), highest)
        return start + phase + n * spacing
    }

    private mutating func misfit(at raw: Double) {
        newGrids += 1
        misfits.removeAll { abs(raw - $0) >= 10_000 }
        misfits.append(raw)
        if filmInView > Self.window * 0.45, let found = judged() { (spacing, source) = found }
        else if misfits.count >= 3 { resting = true; source = .none }
        begin(at: raw)
    }

    private mutating func begin(at raw: Double) {
        (start, phase, low, high, last) = (raw, 0, -half, half, raw)
    }

    private var filmInView: Double { (recent.max() ?? 0) - (recent.min() ?? 0) }

    /// The first rate that explains the last two seconds: the stated ones,
    /// then the usual ones, longest spacing first.
    private func judged() -> (Double, Source)? {
        if let own = stated.first(where: { fits($0.spacing) }) { return (own.spacing, own.source) }
        return Self.usual.first { fits($0) }.map { ($0, .times) }
    }

    private func fits(_ spacing: Double) -> Bool {
        guard let first = recent.first else { return false }
        var lowest = -half - Self.dust, highest = half + Self.dust
        var points: [Double] = []
        points.reserveCapacity(recent.count)
        for time in recent {
            let n = ((time - first) / spacing).rounded(), off = time - first - n * spacing
            lowest = max(lowest, off - half)
            highest = min(highest, off + half)
            guard lowest <= highest + Self.dust else { return false }
            points.append(n)
        }
        // Lengths that alternate by design (soft telecine, repeated fields)
        // would also fit a finer grid with holes in it. That isn't this film.
        points.sort()
        let steps = zip(points, points.dropFirst()).map { $1 - $0 }
        return Double(steps.filter { $0 == 1 }.count) >= 0.9 * Double(steps.count)
    }
}

/// What the grid did, for the trace: written by the thread that places the
/// pictures, read by the player.
final class NativeEnginePictureGridReport: @unchecked Sendable {
    private let lock = NSLock()
    private var state: (rate: Double?, source: NativeEnginePictureGrid.Source, newGrids: Int, leftAlone: Int)?
    private var settled = false, isOff = false, said = false
    private var before = (newGrids: 0, leftAlone: 0)

    func note(_ grid: NativeEnginePictureGrid) {
        lock.withLock {
            state = (grid.rate, grid.source, grid.newGrids, grid.leftAlone)
            if grid.hasSettled { settled = true }
        }
    }

    /// This film's times are used as they are.
    func noteOff() { lock.withLock { isOff = true } }

    /// Once per film: the rate and where it came from.
    func openingLine() -> String? {
        lock.withLock {
            guard !said, isOff || settled else { return nil }
            said = true
            guard !isOff, let state else { return "picture grid off" }
            let rate = state.rate.map { String(format: "%.3f", $0) } ?? "none"
            return "picture grid rate=\(rate) from=\(state.source.rawValue)"
        }
    }

    /// New grids and pictures left alone since the last call.
    func counts() -> String? {
        lock.withLock {
            guard !isOff, let state else { return nil }
            defer { before = (state.newGrids, state.leftAlone) }
            return "grids=\(state.newGrids - before.newGrids) alone=\(state.leftAlone - before.leftAlone)"
        }
    }
}
