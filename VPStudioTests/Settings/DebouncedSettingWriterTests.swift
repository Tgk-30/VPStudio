import Foundation
import Testing
@testable import VPStudio

/// Behaviour of the shared debounced save used by settings screens
/// (AI keys and model presets, Trakt, Simkl, OpenSubtitles).
@MainActor
@Suite("Debounced setting writer")
struct DebouncedSettingWriterTests {
    @MainActor final class Store {
        var writes: [(String, String)] = []
        var errors: [Error] = []
        var delayFirstWrite: Duration?
        var failing: Set<String> = []
        var values: [String: String] { Dictionary(writes, uniquingKeysWith: { _, last in last }) }
    }

    struct Boom: Error {}

    private func writer(_ store: Store, delay: Duration = .milliseconds(20), suspended: @escaping @MainActor () -> Bool = { false })
        -> DebouncedSettingWriter {
        DebouncedSettingWriter(delay: delay, isSuspended: suspended, onError: { store.errors.append($0) }) { key, value in
            if let pause = store.delayFirstWrite {
                // Like a real database write: once started, cancellation doesn't stop it.
                store.delayFirstWrite = nil
                let nanoseconds = UInt64(pause.components.attoseconds / 1_000_000_000) + UInt64(pause.components.seconds) * 1_000_000_000
                await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                    DispatchQueue.main.asyncAfter(deadline: .now() + .nanoseconds(Int(nanoseconds))) { done.resume() }
                }
            }
            if store.failing.contains(key) { throw Boom() }
            store.writes.append((key, value))
        }
    }

    /// After the page emptied a field, a character typed and removed there deletes nothing, until the text is read again.
    @Test func aFieldThePageEmptiedCountsAsUnread() async {
        let store = Store(), w = writer(store), values = SavedSettingValues()
        _ = values.take("saved", "openai", shown: "")
        values.emptied("openai")
        #expect(!values.isViewersChange("", "openai"))
        for value in ["s", ""] where values.isViewersChange(value, "openai") { values.schedule(value, "openai", with: w) }
        await w.waitUntilIdle()
        #expect(store.writes.isEmpty)
        _ = values.take("saved", "openai", shown: "")
        values.schedule("", "openai", with: w)
        await w.waitUntilIdle()
        #expect(store.values["openai"] == "")
    }

    @Test func typingWritesOnlyTheLatestValueOnce() async {
        let store = Store(), w = writer(store)
        for value in ["s", "sk", "sk-1", "sk-12"] { w.schedule("openai", value) }
        await w.waitUntilIdle()
        #expect(store.writes.count == 1)
        #expect(store.values["openai"] == "sk-12")
        #expect(w.pendingKeys.isEmpty)
    }

    @Test func leavingTheScreenWritesPendingValuesImmediatelyAndOnlyThose() async {
        let store = Store(), w = writer(store, delay: .seconds(30))
        w.schedule("anthropic", "a-key")
        w.schedule("gemini", "g-key")
        #expect(w.pendingKeys == ["anthropic", "gemini"])
        w.flush()
        await w.waitUntilIdle()
        #expect(store.values == ["anthropic": "a-key", "gemini": "g-key"])
        #expect(store.writes.count == 2, "a key that wasn't edited is never written")
    }

    @Test func aSlowEarlierWriteCanNeverOverwriteANewerValue() async {
        let store = Store(), w = writer(store, delay: .milliseconds(5))
        store.delayFirstWrite = .milliseconds(150)
        w.schedule("preset", "old")
        try? await Task.sleep(for: .milliseconds(30))   // first write is now in flight
        w.schedule("preset", "new")
        await w.waitUntilIdle()
        #expect(store.writes.last?.1 == "new")
        #expect(store.values["preset"] == "new")
    }

    @Test func flushAfterAnInFlightWriteStillEndsOnTheLatestValue() async {
        let store = Store(), w = writer(store, delay: .milliseconds(5))
        store.delayFirstWrite = .milliseconds(100)
        w.schedule("trakt", "first")
        try? await Task.sleep(for: .milliseconds(20))
        w.schedule("trakt", "second")
        w.flush()
        await w.waitUntilIdle()
        #expect(store.values["trakt"] == "second")
    }

    @Test func realSaveErrorsAreReportedButCancellationIsNot() async {
        let store = Store(), w = writer(store)
        store.failing = ["simkl"]
        w.schedule("simkl", "x")
        w.schedule("subtitles", "first")
        w.schedule("subtitles", "second")   // cancels the first: not an error
        await w.waitUntilIdle()
        #expect(store.errors.count == 1)
        #expect(store.errors.first is Boom)
        #expect(store.values["subtitles"] == "second")
        #expect(w.pendingKeys == ["simkl"], "a failed save stays pending")
    }

    @Test func nothingIsWrittenWhileAllDataIsBeingReset() async {
        let store = Store()
        var resetting = false
        let w = writer(store, suspended: { resetting })
        w.schedule("openai", "sk")
        resetting = true
        w.flush()
        await w.waitUntilIdle()
        #expect(store.writes.isEmpty)
        #expect(w.pendingKeys.isEmpty)
    }

    @Test func cancelAllDropsPendingValues() async {
        let store = Store(), w = writer(store)
        w.schedule("a", "1"); w.schedule("b", "2")
        w.cancelAll()
        await w.waitUntilIdle()
        try? await Task.sleep(for: .milliseconds(40))
        #expect(store.writes.isEmpty && w.pendingKeys.isEmpty)
    }
}

@MainActor
@Suite("Latest-only task")
struct LatestOnlyTaskTests {
    @Test func aSupersededSlowResultIsNeverApplied() async {
        let runner = LatestOnlyTask()
        var applied: [String] = []
        runner.run({ try? await Task.sleep(for: .milliseconds(120)); return "anthropic models" }) { applied.append($0) }
        runner.run({ "openai models" }) { applied.append($0) }
        await runner.waitUntilIdle()
        try? await Task.sleep(for: .milliseconds(160))
        #expect(applied == ["openai models"])
    }

    @Test func cancelPreventsTheResultFromLanding() async {
        let runner = LatestOnlyTask()
        var applied = 0
        runner.run({ try? await Task.sleep(for: .milliseconds(50)); return 1 }) { applied += $0 }
        runner.cancel()
        try? await Task.sleep(for: .milliseconds(90))
        #expect(applied == 0)
    }

    @Test func nilResultsAreNotApplied() async {
        let runner = LatestOnlyTask()
        var applied = 0
        runner.run({ Optional<Int>.none }) { applied += $0 }
        await runner.waitUntilIdle()
        #expect(applied == 0)
    }
}

@MainActor
@Suite("Superseding task")
struct SupersedingTaskTests {
    @Test func startingANewJobCancelsThePreviousOneSoItsResultIsSkipped() async {
        let jobs = SupersedingTask()
        var applied: [String] = []
        jobs.start {
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled else { return }
            applied.append("old")
        }
        jobs.start { applied.append("new") }
        await jobs.waitUntilIdle()
        try? await Task.sleep(for: .milliseconds(120))
        #expect(applied == ["new"])
    }

    @Test func cancelStopsTheRunningJob() async {
        let jobs = SupersedingTask()
        var applied = false
        jobs.start {
            try? await Task.sleep(for: .milliseconds(50))
            guard !Task.isCancelled else { return }
            applied = true
        }
        jobs.cancel()
        try? await Task.sleep(for: .milliseconds(90))
        #expect(!applied)
    }
}
