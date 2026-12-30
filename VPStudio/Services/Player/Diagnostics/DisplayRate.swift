import Foundation
import QuartzCore

/// The rate the system calls the app at, read from the times of about a
/// quarter of a second of refreshes. The middle spacing counts, so a few
/// missed refreshes don't change it.
struct DisplayRate {
    static let count = 25
    private var times: [CFTimeInterval] = []
    private var said = false

    /// "display 90 Hz", once.
    mutating func note(_ time: CFTimeInterval) -> String? {
        guard !said else { return nil }
        times.append(time)
        guard times.count == Self.count else { return nil }
        said = true
        let spacings = zip(times, times.dropFirst()).map { $1 - $0 }.sorted()
        times = []
        let middle = spacings[spacings.count / 2]
        return middle > 0 ? "display \(Int((1 / middle).rounded())) Hz" : "display rate unknown"
    }
}

#if os(visionOS)
/// One such look from the main thread. Its display link ends with the answer.
@MainActor
final class DisplayRateLook: NSObject {
    private var rate = DisplayRate()
    private let say: (String) -> Void

    private init(say: @escaping (String) -> Void) { self.say = say }

    static func take(_ say: @escaping (String) -> Void) {
        // The link keeps its target until it is ended.
        CADisplayLink(target: DisplayRateLook(say: say), selector: #selector(tick(_:))).add(to: .main, forMode: .common)
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard let line = rate.note(link.timestamp) else { return }
        link.invalidate()
        say(line)
    }
}
#endif
