import AVFoundation
import CoreMedia

/// Compressed pictures go to the system's renderer in the order they are decoded, which is not the order they are shown
/// in. Where the pictures between two others build on one another in layers (usual in streaming HEVC, and in H.264 as
/// "b-pyramid"), two or more later pictures come before an earlier one. In runs of five or more the simulator's renderer
/// then shows one of them too soon and drops those that belonged before it: about a third of the film (measured in the
/// YAWF Player, December 24, 2026). Runs of three or four, as x264 and x265 make them by default, lost nothing.
///
/// The remedy is the renderer's `presentationTimeExpectation`: a promise that nothing still to come is shown before a
/// given time. A promise that is too high loses pictures as well, so it is taken from pictures that are really waiting,
/// and only when so many of them are that none can be missing. One of these for each feed: it starts knowing nothing.
struct NativeEnginePictureOrder {
    enum Promise: Equatable {
        case nothingBefore(CMTime)
        /// The last picture has been handed over.
        case nothingMore
    }

    /// In H.264 and HEVC no picture can be overtaken by more than 16 others: among this many waiting is the earliest of
    /// all that are still to come. (Interlaced films, whose pictures can be two packets each, are decoded by the app.)
    static let window = 17
    /// A picture due sooner than this goes to the renderer whatever is known (seconds).
    static let margin = 0.3
    /// How long a picture is kept back at most while the clock stands: at the start, after a jump, in a stop (seconds).
    static let patience = 0.25

    /// What the trace says about this feed.
    struct Report: Equatable {
        /// So many pictures are handed over ahead of one that is shown before them, at most: 0 for a film in order, 1 for
        /// plain runs, 2 and more for layered ones. Seen only while enough pictures were waiting.
        var ahead = 0
        /// And the last of them so long before its turn: the length of a run.
        var span = 0.0
        /// Promises given, and pictures handed over while it was not known what else was coming.
        var promises = 0, unsure = 0

        /// Short words only: the log sanitizer hides long unbroken tokens.
        var line: String {
            "picture order ahead=\(ahead) span=\(Int((span * 1_000).rounded()))ms promises=\(promises) unsure=\(unsure) since the last jump"
        }
    }
    private(set) var report = Report()
    private var ahead: [CMTime] = []
    private var standing: Promise?
    private var uncertainSince: TimeInterval?

    /// What the renderer is to be told before the next picture is handed over. Nil: the last promise stands.
    mutating func promise(_ toCome: NativeEngineSampleQueue.ToCome) -> Promise? {
        guard toCome.isCertain else { return nil }
        let promise: Promise
        if let earliest = toCome.earliest {
            ahead.removeAll { $0 <= earliest }
            report.ahead = max(report.ahead, ahead.count)
            report.span = max(report.span, ahead.max().map { ($0 - earliest).seconds } ?? 0)
            if case .nothingBefore(let before) = standing, earliest <= before { return nil }
            promise = .nothingBefore(earliest)
        } else {
            promise = .nothingMore
        }
        guard promise != standing else { return nil }
        standing = promise
        report.promises += 1
        return promise
    }

    /// Whether the next picture is kept back until it is known what else is coming. At the start and after a jump the
    /// renderer takes some 36 pictures as fast as they are read, and lost up to half of them that way. From a file it is
    /// a matter of milliseconds; over a slow link, a picture that comes too late is worse than one out of its turn.
    mutating func waits(_ toCome: NativeEngineSampleQueue.ToCome, clock: CMTimebase) -> Bool {
        waits(toCome, time: CMTimebaseGetTime(clock).seconds, rate: CMTimebaseGetRate(clock), now: ProcessInfo.processInfo.systemUptime)
    }

    /// - Parameter time: the renderer's clock. While it stands it can be far from the pictures (see `flushThenRefill`).
    mutating func waits(_ toCome: NativeEngineSampleQueue.ToCome, time: Double, rate: Double, now: TimeInterval) -> Bool {
        guard !toCome.isCertain, let earliest = toCome.earliest else { uncertainSince = nil; return false }
        let since = uncertainSince ?? now
        uncertainSince = since
        return rate == 0 ? now - since < Self.patience : earliest.seconds - time > Self.margin * rate
    }

    /// `known`: what was still to come was certain.
    mutating func handedOver(_ time: CMTime, known: Bool) {
        if !known { report.unsure += 1 }
        if ahead.count == Self.window { ahead.removeFirst() }
        ahead.append(time)
    }
}

extension AVSampleBufferVideoRenderer {
    func expect(_ promise: NativeEnginePictureOrder.Promise) {
        switch promise {
        case .nothingBefore(let time): presentationTimeExpectation = .minimumUpcoming(time)
        case .nothingMore: presentationTimeExpectation = .monotonicallyIncreasing
        }
    }
}
