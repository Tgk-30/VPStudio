import Foundation
import os
import Testing
@testable import VPStudio

@Suite("QA responsiveness trace")
struct QAResponsivenessTraceTests {
    // MARK: Stall watchdog

    /// Mutating calls are bound to a local first: `#expect` takes its subject by value.
    private func events(_ watch: inout QAHangWatch, now: Double, answeredAt: Double? = nil) -> [QAHangWatch.Event] {
        watch.check(now: now, answeredAt: answeredAt)
    }

    @Test
    func aPingAnsweredInTimeReportsNothing() {
        var watch = QAHangWatch()
        let sent = watch.needsPing(now: 10)
        #expect(sent)
        let waiting = events(&watch, now: 10.05)
        #expect(waiting.isEmpty)
        let answered = events(&watch, now: 10.10, answeredAt: 10.08)
        #expect(answered.isEmpty)
        // The answered ping is spent: the next one may go out.
        let next = watch.needsPing(now: 10.10)
        #expect(next)
    }

    @Test
    func aStallIsSampledBeforeTheThresholdAndReportedWithItsLength() {
        var watch = QAHangWatch()
        _ = watch.needsPing(now: 0)
        let early = events(&watch, now: 0.15)
        #expect(early.isEmpty)
        // 200 ms: the stack is taken now, so a stall ending at 251 ms has one.
        let sampled = events(&watch, now: 0.20)
        #expect(sampled == [.capture])
        // Only one sample per stall, and no second ping while one is out.
        let later = events(&watch, now: 0.30)
        #expect(later.isEmpty)
        let second = watch.needsPing(now: 0.30)
        #expect(!second)
        let ended = events(&watch, now: 0.80, answeredAt: 0.78)
        #expect(ended == [.stalled(seconds: 0.78)])
    }

    @Test
    func aStallJustUnderTheThresholdIsNotReported() {
        var watch = QAHangWatch()
        _ = watch.needsPing(now: 0)
        let sampled = events(&watch, now: 0.22)
        #expect(sampled == [.capture])
        let ended = events(&watch, now: 0.26, answeredAt: 0.24)
        #expect(ended.isEmpty)
    }

    @Test
    func aMainThreadThatNeverAnswersIsReportedOnceWithAFreshSample() {
        var watch = QAHangWatch()
        _ = watch.needsPing(now: 0)
        let sampled = events(&watch, now: 0.25)
        #expect(sampled == [.capture])
        let long = events(&watch, now: 5.0)
        #expect(long == [.capture, .stillStalled(seconds: 5.0)])
        let quiet = events(&watch, now: 9.0)
        #expect(quiet.isEmpty)
        // If it does come back, the whole stall is still reported.
        let ended = events(&watch, now: 12.0, answeredAt: 11.5)
        #expect(ended == [.stalled(seconds: 11.5)])
    }

    /// The watchdog wakes every 50 ms; the tests step it twice a second.
    private func silence(_ watch: inout QAHangWatch, from start: Double, to end: Double) -> [QAHangWatch.Event] {
        stride(from: start, through: end, by: 0.5).flatMap { watch.check(now: $0, answeredAt: nil) }
    }

    @Test
    func aWatchdogThatWasNotGivenALimitNeverGivesUp() {
        var watch = QAHangWatch()
        #expect(watch.abortAfter == nil)
        _ = watch.needsPing(now: 0)
        let hour = silence(&watch, from: 0.5, to: 3_600)
        #expect(hour == [.capture, .capture, .stillStalled(seconds: 5)])
    }

    @Test
    func theLimitIsReportedOnceWithAFreshSampleAndAnAnswerStartsTheCountAgain() {
        var watch = QAHangWatch()
        watch.abortAfter = 60
        _ = watch.needsPing(now: 0)
        let before = silence(&watch, from: 0.5, to: 59.5)
        #expect(before == [.capture, .capture, .stillStalled(seconds: 5)])
        // It answers just in time; the next silence is counted from nothing.
        let ended = events(&watch, now: 59.9, answeredAt: 59.8)
        #expect(ended == [.stalled(seconds: 59.8)])
        _ = watch.needsPing(now: 100)
        let next = silence(&watch, from: 100.5, to: 159.5)
        #expect(!next.contains { if case .giveUp = $0 { true } else { false } })
        let limit = silence(&watch, from: 160, to: 170)
        #expect(limit == [.capture, .giveUp(seconds: 60)])
    }

    /// The simulator suspends a whole process and wakes it later. The main thread had no
    /// chance to answer meanwhile, so that time must not end the process.
    @Test
    func timeInWhichTheWatchdogItselfDidNotRunIsNotCounted() {
        var watch = QAHangWatch()
        watch.abortAfter = 60
        _ = watch.needsPing(now: 0)
        _ = silence(&watch, from: 0.5, to: 1)
        let woken = events(&watch, now: 1_000)
        #expect(!woken.contains { if case .giveUp = $0 { true } else { false } })
        let after = silence(&watch, from: 1_000.5, to: 1_050)
        #expect(after.isEmpty)
        let limit = silence(&watch, from: 1_050.5, to: 1_060)
        #expect(limit.count == 2, "a main thread that stays silent afterwards is still caught: \(limit)")
    }

    @Test
    func onlyItsOwnVariableArmsTheLimit() {
        func limit(_ value: String?) -> Double? {
            QAResponsivenessTrace.hangAbortLimit(in: value.map { [QAResponsivenessTrace.hangAbortVariable: $0] } ?? [:])
        }
        #expect(QAResponsivenessTrace.hangAbortLimit(in: [QAResponsivenessTrace.hangVariable: "1"]) == nil)
        #expect(limit(nil) == nil)
        for refused in ["", "0", "1", "9.9", "-60", "yes", "nan", "inf"] { #expect(limit(refused) == nil, "\(refused)") }
        #expect(limit("60") == 60)
    }

    /// This very process: whatever else a test command asked for, it can only end itself
    /// if the command set the limit.
    @Test @MainActor
    func thisProcessIsUnarmedUnlessItsCommandSetTheLimit() {
        let live = ProcessInfo.processInfo.environment
        #expect(QAHangTrace.shared.abortAfter == QAResponsivenessTrace.hangAbortLimit(in: live))
        if live[QAResponsivenessTrace.hangAbortVariable] == nil { #expect(QAHangTrace.shared.abortAfter == nil) }
    }

    // MARK: The watchdog itself, on this process's main thread

    private final class Reports: Sendable {
        private let all = OSAllocatedUnfairLock(initialState: [(kind: String, seconds: Double)]())
        func add(_ kind: String, _ seconds: Double) { all.withLock { $0.append((kind, seconds)) } }
        var seen: [(kind: String, seconds: Double)] { all.withLock { $0 } }
    }

    /// Synchronous on purpose. A test like this holds the main queue for its whole length
    /// and turns the run loop itself (`ComponentConstructionVisionTests` does, for up to
    /// 14 s). The main thread is working, so it must not be called silent: with a limit set
    /// that would end a healthy test. Red with a watchdog that asks through the queue alone.
    @Test @MainActor
    func aMainThreadThatTurnsItsRunLoopIsNotSilentThoughItsQueueWaits() {
        let reports = Reports()
        let watchdog = QAHangTrace { reports.add($0, $1) }
        watchdog.start(longStall: 2)
        defer { watchdog.stop() }
        var longestTurn = 0.0
        let end = Date().addingTimeInterval(5)
        while Date() < end {
            let turn = Date()
            RunLoop.main.run(until: turn.addingTimeInterval(0.1))
            longestTurn = max(longestTurn, Date().timeIntervalSince(turn))
        }
        let silent = reports.seen.filter { $0.kind == "still-stalled" }
        // One turn that itself took this long is a real silence (another page's work on a
        // loaded machine), and the watchdog is right to report it.
        #expect(silent.isEmpty || longestTurn > 1.5, "\(silent.count) reports; the longest turn took \(longestTurn) s")
    }

    @Test @MainActor
    func aBlockedMainThreadIsReportedAsAStallWithItsLength() {
        let reports = Reports()
        let watchdog = QAHangTrace { reports.add($0, $1) }
        watchdog.start()
        defer { watchdog.stop() }
        func turn(_ seconds: Double, until done: () -> Bool = { false }) {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end, !done() { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        }
        turn(0.4)
        Thread.sleep(forTimeInterval: 1)
        turn(10) { reports.seen.contains { $0.kind == "stall" && $0.seconds >= 0.8 } }
        let stalls = reports.seen.filter { $0.kind == "stall" && $0.seconds >= 0.8 }
        #expect(!stalls.isEmpty, "one second without an answer was not reported: \(reports.seen)")
    }

    // MARK: Frame pacing

    @Test
    func steadyRefreshesCountNoMissedFrames() {
        var pacing = QAFramePacing()
        let refresh = 1.0 / 90
        for index in 0...90 { pacing.record(timestamp: Double(index) * refresh, refresh: refresh) }
        #expect(pacing.frames == 90)
        #expect(pacing.missed == 0)
        #expect(pacing.hitchRatio == 0)
        #expect(abs(pacing.worstInterval - refresh) < 1e-9)
        #expect(abs(pacing.seconds - 1) < 1e-9)
    }

    @Test
    func aBusyMainThreadShowsAsMissedRefreshesAndHitchTime() {
        var pacing = QAFramePacing()
        let refresh = 0.010
        // Refreshes at 0, 10 and 20 ms, then nothing until 60 ms (three missed), then 70 … 1000 ms.
        for time in [0.0, 0.010, 0.020, 0.060] { pacing.record(timestamp: time, refresh: refresh) }
        for step in 7...100 { pacing.record(timestamp: Double(step) * refresh, refresh: refresh) }
        #expect(pacing.missed == 3)
        #expect(abs(pacing.worstInterval - 0.040) < 1e-9)
        // 30 ms late in a one-second window: 30 ms of hitch per second.
        #expect(abs(pacing.hitchRatio - 30) < 0.01)
        let line = pacing.line(journey: "tab.Search", at: 12.5)
        #expect(line.hasPrefix("VPSTUDIO_QA_FRAMES journey=tab.Search t=12.500 "))
        #expect(line.contains(" missed=3 "))
        #expect(line.contains(" hitch_ms_per_s=30.0 "))
        #expect(line.hasSuffix(" worst_ms=40.0"))
    }

    @Test
    func aChangedRefreshRateIsJudgedAgainstItsOwnInterval() {
        var pacing = QAFramePacing()
        // 90 Hz, then the display drops to 45 Hz: longer intervals, but none missed.
        pacing.record(timestamp: 0, refresh: 1.0 / 90)
        pacing.record(timestamp: 1.0 / 90, refresh: 1.0 / 90)
        pacing.record(timestamp: 1.0 / 90 + 1.0 / 45, refresh: 1.0 / 45)
        #expect(pacing.frames == 2)
        #expect(pacing.missed == 0)
    }

    @Test
    func aJourneyNameCanCarryNothingButLettersDigitsDotsAndDashes() {
        #expect(QAFrameTrace.journeyName("tab.Search-1") == "tab.Search-1")
        #expect(QAFrameTrace.journeyName("https://example.invalid/a?token=abc def") == "httpsexample.invalidatokenabcdef")
        #expect(QAFrameTrace.journeyName(" /?&= ") == "mark")
        #expect(QAFrameTrace.journeyName(String(repeating: "a", count: 200)).count == 40)
    }

    // MARK: Launch steps

    @Test
    func launchStepsAreTimedFromProcessStartAndFromTheStepBefore() {
        var clock = QALaunchClock()
        let first = clock.line(step: "database-open", now: 101.5, processStart: 100)
        #expect(first == "VPSTUDIO_QA_LAUNCH step=database-open ms=1500 step_ms=1500")
        // The process start is asked for once; later steps count from the step before.
        let second = clock.line(step: "migrate", now: 101.52, processStart: 0)
        #expect(second == "VPSTUDIO_QA_LAUNCH step=migrate ms=1520 step_ms=20")
        let third = clock.line(step: "bootstrap-done", now: 101.52, processStart: 0)
        #expect(third == "VPSTUDIO_QA_LAUNCH step=bootstrap-done ms=1520 step_ms=0")
    }

    @Test
    func theProcessStartIsInThePastOnTheTraceClock() {
        let start = QAResponsivenessTrace.processStartUptime()
        let now = QAResponsivenessTrace.uptime()
        #expect(start <= now)
        #expect(now - start < 24 * 3600, "a test process is younger than a day")
    }

    // MARK: Off unless asked

    @Test @MainActor
    func nothingStartsWithoutItsLaunchVariable() {
        // Skip on a run that asked for the traces: they cannot be stopped again.
        let live = ProcessInfo.processInfo.environment
        guard live[QAResponsivenessTrace.hangVariable] != "1", live[QAResponsivenessTrace.frameVariable] != "1",
              QAResponsivenessTrace.hangAbortLimit(in: live) == nil else { return }
        QAResponsivenessTrace.startIfRequested(environment: [:])
        QAResponsivenessTrace.startIfRequested(environment: [
            QAResponsivenessTrace.hangVariable: "0", QAResponsivenessTrace.frameVariable: "true",
            "VPSTUDIO_QA_FUNCTIONAL_FIXTURE": "1",
        ])
        #expect(!QAHangTrace.shared.isWatching)
        #expect(!QAFrameTrace.shared.isWatching)
    }
}
