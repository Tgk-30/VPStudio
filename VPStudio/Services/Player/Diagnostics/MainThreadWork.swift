import AVFoundation
import os
import QuartzCore

/// Trace only: what the main thread was doing when it missed a refresh of the
/// display. Debug builds write one line every five seconds, right after the
/// `main pacing` line and for the same five seconds. Other builds do the work
/// and count nothing.
@MainActor
enum MainThreadWork {
    /// Work that comes round while a film plays. `picture` is asked from
    /// inside the others, so its time is part of theirs.
    enum Part: Int, CaseIterable {
        /// The native engine's look, every 50 ms.
        case engine
        /// The session's look, every 50 ms: captions, Now Playing, callbacks.
        case session
        /// The player view's look every 250 ms, and its answer to the session's clock.
        case view
        /// Asking the window's renderer which picture is on screen.
        case picture
    }

    /// Views worked out again. The timeline is `hiddenTimeline` while its dock
    /// is kept built but not shown.
    enum Drawn: Int, CaseIterable { case player, timeline, hiddenTimeline, skip, chapter }

    @discardableResult @inline(__always)
    static func timed<Result>(_ part: Part, _ work: () -> Result) -> Result {
        #if DEBUG
        guard isCounting else { return work() }
        let start = CACurrentMediaTime()
        defer { ledger.add(part, CACurrentMediaTime() - start) }
        #endif
        return work()
    }

    /// For work with several ways out: `let began = began(); defer { ended(.view, began) }`.
    @inline(__always)
    static func began() -> Double {
        #if DEBUG
        return isCounting ? CACurrentMediaTime() : 0
        #else
        return 0
        #endif
    }

    @inline(__always)
    static func ended(_ part: Part, _ began: Double) {
        #if DEBUG
        if isCounting, began > 0 { ledger.add(part, CACurrentMediaTime() - began) }
        #endif
    }

    @inline(__always)
    static func drew(_ view: Drawn) {
        #if DEBUG
        if isCounting { ledger.drew(view) }
        #endif
    }

    /// For a question to the renderer from another thread. It keeps nothing waiting here; its length says whether
    /// the renderer is slow to answer.
    @discardableResult
    nonisolated static func timedAway<Result>(_ work: () -> Result) -> Result {
        #if DEBUG
        let start = CACurrentMediaTime()
        defer {
            let seconds = CACurrentMediaTime() - start
            away.withLock { $0.times += 1; $0.sum += seconds; $0.most = max($0.most, seconds) }
        }
        #endif
        return work()
    }

    /// The picture on screen, with the question timed.
    static func shownPicture(_ renderer: AVSampleBufferVideoRenderer) -> CVPixelBuffer? {
        timed(.picture) { renderer.displayedPixelBuffer() }
    }

    #if DEBUG
    private static var isCounting = false
    private static var ledger = Ledger()
    private static var observers: [CFRunLoopObserver] = []

    /// Called once by the pacing probe. The two observers bracket everything
    /// the main run loop does between two rests, SwiftUI's drawing included.
    static func start() {
        guard !isCounting else { return }
        isCounting = true
        for (activity, order) in [(CFRunLoopActivity.afterWaiting, CFIndex.min), (.beforeWaiting, .max)] {
            let observer = CFRunLoopObserverCreateWithHandler(nil, activity.rawValue, true, order) { _, now in
                MainActor.assumeIsolated {
                    if now == .afterWaiting { ledger.woke(at: CACurrentMediaTime()) } else { ledger.rests(at: CACurrentMediaTime()) }
                }
            }
            guard let observer else { continue }
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
            observers.append(observer)
        }
    }

    static func refresh(_ link: CADisplayLink) {
        ledger.refresh(at: CACurrentMediaTime(), stamp: link.timestamp, length: link.duration)
    }

    static func takeLine() -> String {
        let asked = away.withLock { away in defer { away = .init() }; return away }
        let busy = ledger.takeBusy()
        return ledger.take() + String(format: "; away %dx sum=%.1fms most=%.1fms; busy sum=%.0fms most=%.1fms",
            asked.times, asked.sum * 1000, asked.most * 1000, busy.sum * 1000, busy.most * 1000)
    }

    private struct Away { var times = 0, sum = 0.0, most = 0.0 }
    nonisolated private static let away = OSAllocatedUnfairLock(initialState: Away())

    /// Plain values, so that a test can play any five seconds to it.
    struct Ledger {
        struct Share {
            var times = 0, sum = 0.0, most = 0.0
            mutating func add(_ seconds: Double) { times += 1; sum += seconds; most = max(most, seconds) }
        }

        /// What kept the main thread before a refresh that came late.
        enum Cause: Int, CaseIterable {
            /// Nothing: it had time. The delay is the system's.
            case free
            /// At least half of the longest piece of work was that part.
            case picture, looks
            /// Neither, but that view was worked out in it. Its drawing has no
            /// time of its own, so this is what happened together, not proof.
            case player, timeline
            case other
        }

        private var shares = [Share](repeating: .init(), count: Part.allCases.count)
        private var drawn = [Int](repeating: 0, count: Drawn.allCases.count)
        private var causes = [Int](repeating: 0, count: Cause.allCases.count)
        private var longest = 0.0
        /// Every piece of work, late refresh or not.
        private var busy = Share()

        /// One stretch of work between two rests of the run loop.
        private struct Piece {
            var began: Double
            var looks = 0.0, picture = 0.0
            var player = false, timeline = false
            var length = 0.0
        }
        private var current: Piece?
        /// The longest piece since the last refresh.
        private var worst: Piece?
        private var lastStamp = 0.0

        mutating func add(_ part: Part, _ seconds: Double) {
            shares[part.rawValue].add(seconds)
            if part == .picture { current?.picture += seconds } else { current?.looks += seconds }
        }

        mutating func drew(_ view: Drawn) {
            drawn[view.rawValue] += 1
            switch view {
            case .player: current?.player = true
            case .timeline, .hiddenTimeline, .skip, .chapter: current?.timeline = true
            }
        }

        mutating func woke(at now: Double) { if current == nil { current = .init(began: now) } }

        mutating func rests(at now: Double) {
            guard var piece = current else { return }
            current = nil
            piece.length = now - piece.began
            busy.add(piece.length)
            if piece.length > worst?.length ?? 0 { worst = piece }
        }

        /// The display's callback. Late by the pacing line's own rule: more
        /// than one and a half refreshes since the last one.
        mutating func refresh(at now: Double, stamp: Double, length: Double) {
            // Work in progress ends here for this refresh and goes on for the next.
            rests(at: now)
            current = .init(began: now)
            defer { worst = nil; lastStamp = stamp }
            guard lastStamp > 0, length > 0, stamp - lastStamp > length * 1.5 else { return }
            causes[Self.cause(of: worst, refresh: length).rawValue] += 1
            longest = max(longest, worst?.length ?? 0)
        }

        private static func cause(of piece: Piece?, refresh: Double) -> Cause {
            guard let piece, piece.length >= refresh / 2 else { return .free }
            if piece.picture >= piece.length / 2 { return .picture }
            if piece.looks >= piece.length / 2 { return .looks }
            if piece.player { return .player }
            return piece.timeline ? .timeline : .other
        }

        mutating func takeBusy() -> Share { defer { busy = .init() }; return busy }

        /// Words and numbers only: the log's cleaner hides long tokens.
        mutating func take() -> String {
            defer {
                shares = .init(repeating: .init(), count: shares.count)
                drawn = .init(repeating: 0, count: drawn.count)
                causes = .init(repeating: 0, count: causes.count)
                longest = 0
            }
            let why = Cause.allCases.map { "\($0)=\(causes[$0.rawValue])" }.joined(separator: " ")
            let parts = Part.allCases.map { part in
                let share = shares[part.rawValue]
                return "\(part) \(share.times)x sum=\(Self.ms(share.sum)) most=\(Self.ms(share.most))"
            }.joined(separator: ", ")
            func count(_ view: Drawn) -> Int { drawn[view.rawValue] }
            return "main work late=\(causes.reduce(0, +)): \(why) longest=\(Self.ms(longest)); \(parts); "
                + "drawn player=\(count(.player)) timeline=\(count(.timeline) + count(.hiddenTimeline)) "
                + "hidden=\(count(.hiddenTimeline)) skips=\(count(.skip)) chapter=\(count(.chapter))"
        }

        private static func ms(_ seconds: Double) -> String { String(format: "%.1fms", seconds * 1000) }
    }
    #endif
}
