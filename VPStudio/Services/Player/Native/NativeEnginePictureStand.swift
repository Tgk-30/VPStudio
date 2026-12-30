import Foundation

/// Trace only: how close the pictures come to being late while a film plays. The system's own count says that a picture
/// was dropped, not why. This tells the reasons apart: the renderer had its picture in good time (then its decoder or the
/// display was slow), the picture came to it too late, or the film itself had not been read.
struct NativeEnginePictureStand {
    /// Film time until the first picture still waiting is due (seconds). Below zero it is late already.
    private(set) var leastMargin = Double.infinity
    /// Pictures read and not handed over.
    private(set) var fewestWaiting = Int.max
    /// Film read and not played (seconds).
    private(set) var leastInHand = Double.infinity
    /// Looks at which nothing waited though the film goes on, and at which a waiting picture was late.
    private(set) var empty = 0, late = 0, looks = 0

    /// - Parameters:
    ///   - next: when the first waiting picture is due. Nil: none waits.
    ///   - readTo: how far the film was read. Nil: not known yet.
    ///   - ended: nothing more is to come.
    mutating func look(now: Double, next: Double?, waiting: Int, readTo: Double?, ended: Bool) {
        guard now.isFinite, !ended else { return }
        looks += 1
        fewestWaiting = min(fewestWaiting, waiting)
        if waiting == 0 { empty += 1 }
        if let next, next.isFinite {
            leastMargin = min(leastMargin, next - now)
            if next < now { late += 1 }
        }
        if let readTo, readTo.isFinite { leastInHand = min(leastInHand, max(0, readTo - now)) }
    }

    /// Nil when nothing was looked at. Starts anew. Short words only: the log sanitizer hides long unbroken tokens.
    mutating func takeLine(heat: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState) -> String? {
        guard looks > 0 else { return nil }
        defer { self = Self() }
        func seconds(_ value: Double) -> String { value.isFinite ? String(format: "%.2fs", value) : "none" }
        return "picture stand looks=\(looks) margin=\(seconds(leastMargin)) waiting=\(fewestWaiting) hand=\(seconds(leastInHand)) "
            + "empty=\(empty) late=\(late) heat=\(heat.rawValue)"
    }
}
