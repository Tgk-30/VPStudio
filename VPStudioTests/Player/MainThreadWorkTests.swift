#if DEBUG
import Foundation
import Testing
@testable import VPStudio

/// The trace's answer to "what held the main thread when it missed a refresh".
@Suite("Main thread work trace")
@MainActor
struct MainThreadWorkTests {
    private typealias Ledger = MainThreadWork.Ledger
    private static let refresh = 1.0 / 90

    /// Plays refreshes to a ledger. In each round the thread wakes, does `work`
    /// for `busy` seconds, rests, and is called by the display `every` refreshes.
    private func play(_ ledger: inout Ledger, rounds: Int, from start: Double, every: Double, busy: Double,
                      work: (inout Ledger) -> Void) -> Double {
        var now = start
        for _ in 0..<rounds {
            ledger.woke(at: now)
            work(&ledger)
            ledger.rests(at: now + busy)
            now += Self.refresh * every
            ledger.woke(at: now)
            ledger.refresh(at: now, stamp: now, length: Self.refresh)
            ledger.rests(at: now + 0.000_1)
        }
        return now
    }

    private func number(_ word: String, in line: String) -> Int? {
        line.components(separatedBy: CharacterSet(charactersIn: " ;,:")).first { $0.hasPrefix(word + "=") }
            .flatMap { Int($0.dropFirst(word.count + 1)) }
    }

    @Test func refreshesInTimeHaveNoCause() {
        var ledger = Ledger()
        _ = play(&ledger, rounds: 50, from: 10, every: 1, busy: 0.009) { $0.add(.picture, 0.009) }
        let line = ledger.take()
        #expect(line.hasPrefix("main work late=0: free=0 picture=0 looks=0 player=0 timeline=0 other=0 longest=0.0ms;"), "\(line)")
        #expect(line.contains("picture 50x sum=450.0ms most=9.0ms"), "what was asked is still counted: \(line)")
    }

    /// Each late refresh is put down to what filled the longest piece of work before it.
    @Test func aLateRefreshNamesWhatHeldTheThread() {
        var ledger = Ledger()
        var now = play(&ledger, rounds: 1, from: 10, every: 1, busy: 0) { _ in }
        func late(_ rounds: Int, busy: Double, _ work: (inout Ledger) -> Void) {
            now = play(&ledger, rounds: rounds, from: now, every: 2, busy: busy, work: work)
        }
        late(7, busy: 0.012) { $0.add(.picture, 0.010); $0.add(.view, 0.011) }
        late(6, busy: 0.012) { $0.add(.picture, 0.001); $0.add(.view, 0.009); $0.drew(.hiddenTimeline) }
        late(5, busy: 0.012) { $0.add(.view, 0.001); $0.drew(.player); $0.drew(.hiddenTimeline) }
        late(4, busy: 0.012) { $0.add(.view, 0.001); $0.drew(.hiddenTimeline) }
        late(3, busy: 0.015) { $0.add(.engine, 0.001) }
        late(2, busy: 0.000_5) { $0.add(.picture, 0.000_4); $0.drew(.skip) }
        let line = ledger.take()
        #expect(line.hasPrefix("main work late=27: free=2 picture=7 looks=6 player=5 timeline=4 other=3 longest=15.0ms;"), "\(line)")
        #expect(line.hasSuffix("drawn player=5 timeline=15 hidden=15 skips=2 chapter=0"), "\(line)")
        #expect(!IndexerLogSanitizer.redactedMessage(line).contains("REDACTED"), "the trace must survive the log's cleaner")
    }

    /// A long piece before an earlier refresh must not be blamed for a later one.
    @Test func onlyWorkSinceTheLastRefreshCounts() {
        var ledger = Ledger()
        var now = play(&ledger, rounds: 1, from: 10, every: 1, busy: 0) { _ in }
        now = play(&ledger, rounds: 1, from: now, every: 1, busy: 0.010) { $0.add(.picture, 0.010) }
        _ = play(&ledger, rounds: 1, from: now, every: 3, busy: 0.000_2) { _ in }
        let line = ledger.take()
        #expect(number("late", in: line) == 1 && number("free", in: line) == 1 && number("picture", in: line) == 0, "\(line)")
    }

    /// Work that goes straight on through the display's call is one piece up to it.
    @Test func workWithoutARestIsJudgedAtTheRefresh() {
        var ledger = Ledger()
        ledger.woke(at: 10)
        ledger.refresh(at: 10, stamp: 10, length: Self.refresh)
        ledger.add(.engine, 0.020)
        ledger.refresh(at: 10.022, stamp: 10.022, length: Self.refresh)
        ledger.refresh(at: 10.033, stamp: 10.033, length: Self.refresh)
        let line = ledger.take()
        #expect(number("late", in: line) == 1 && number("looks", in: line) == 1, "\(line)")
        #expect(line.contains("longest=22.0ms"), "\(line)")
    }

    @Test func everyLineStartsFromNothing() {
        var ledger = Ledger()
        _ = play(&ledger, rounds: 5, from: 10, every: 2, busy: 0.012) { $0.add(.session, 0.012); $0.drew(.timeline) }
        _ = ledger.take()
        let line = ledger.take()
        #expect(line == "main work late=0: free=0 picture=0 looks=0 player=0 timeline=0 other=0 longest=0.0ms; "
            + "engine 0x sum=0.0ms most=0.0ms, session 0x sum=0.0ms most=0.0ms, view 0x sum=0.0ms most=0.0ms, "
            + "picture 0x sum=0.0ms most=0.0ms; drawn player=0 timeline=0 hidden=0 skips=0 chapter=0", "\(line)")
    }

    /// The sum of all work and its longest piece, counted whether or not a refresh came late.
    @Test func allWorkIsAddedUp() {
        var ledger = Ledger()
        _ = play(&ledger, rounds: 10, from: 10, every: 1, busy: 0.005) { _ in }
        ledger.woke(at: 20)
        ledger.rests(at: 20.009)
        let busy = ledger.takeBusy()
        #expect(abs(busy.sum - 0.060) < 0.000_1 && abs(busy.most - 0.009) < 0.000_1, "\(busy)")
        #expect(ledger.takeBusy().times == 0)
    }

    /// The work itself is done, and its answer handed back, whether or not anything counts.
    @Test func timedWorkIsDoneOnce() {
        var done = 0
        #expect(MainThreadWork.timed(.view) { done += 1; return done } == 1)
        #expect(done == 1)
    }
}
#endif
