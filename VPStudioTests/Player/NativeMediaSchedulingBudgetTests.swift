import Foundation
import Testing
@testable import VPStudio

@Suite("Native video shared reservations", .serialized)
struct NativeVideoFrameBudgetTests {
    @Test func oneLeaseCountsCurrentAndSubmittedPicturesAndFinishesOnce() throws {
        let budget = NativeVideoFrameBudget(maximumBytes: 32)
        let lease = try budget.lease(frameBytes: 8, isCancelled: { false })
        #expect(budget.snapshot.reservedBytes == 8)
        try lease.submitPicture(isCancelled: { false })
        try lease.submitPicture(isCancelled: { false })
        #expect(budget.snapshot.reservedBytes == 24)
        try lease.completePicture()
        #expect(budget.snapshot.reservedBytes == 16)
        lease.finish(); lease.finish()
        #expect(budget.snapshot.reservedBytes == 0 && budget.snapshot.peakBytes == 24)
        #expect(throws: NativeVideoFrameBudget.Failure.invalidReservation) { try lease.completePicture() }
        #expect(throws: NativeVideoFrameBudget.Failure.cancelled) { try lease.submitPicture(isCancelled: { false }) }
        #expect(budget.snapshot.reservedBytes == 0)
    }

    @Test func anEncoderCanDrainItsOwnOutputWhileWaitingForSpace() throws {
        let budget = NativeVideoFrameBudget(maximumBytes: 16)
        let lease = try budget.lease(frameBytes: 8, isCancelled: { false })
        defer { lease.finish() }
        try lease.submitPicture(isCancelled: { false })
        var pumped = 0
        try lease.submitPicture(isCancelled: { false }) {
            pumped += 1
            try lease.completePicture()
        }
        #expect(pumped == 1 && budget.snapshot.reservedBytes == 16 && budget.snapshot.peakBytes == 16)
    }

    @Test func concurrentLeasesShareOneLimitInsteadOfMultiplyingIt() async throws {
        let budget = NativeVideoFrameBudget(maximumBytes: 48), release = DispatchSemaphore(value: 0)
        let state = SchedulingTestState()
        defer { for _ in 0..<3 { release.signal() } }
        let work = (0..<3).map { index in
            Task { try await schedulingWorker {
                let lease = try budget.lease(frameBytes: 8, isCancelled: { false })
                defer { lease.finish() }
                try lease.submitPicture(isCancelled: { false })
                state.append("\(index)")
                _ = release.wait(timeout: .now() + 3)
                try lease.completePicture()
            } }
        }
        try await schedulingWait { state.events.count == 3 }
        #expect(budget.snapshot.reservedBytes == 48 && budget.snapshot.peakBytes == 48)
        for _ in 0..<3 { release.signal() }
        for task in work { try await task.value }
        #expect(budget.snapshot.reservedBytes == 0)
    }

    @Test func blockedReservationsAreCancellableWithoutLeakingSpace() async throws {
        let budget = NativeVideoFrameBudget(maximumBytes: 16), state = SchedulingTestState()
        let lease = try budget.lease(frameBytes: 16, isCancelled: { false })
        defer { lease.finish() }
        let waiting = Task { try await schedulingWorker {
            let unused = try budget.lease(frameBytes: 8, isCancelled: { state.cancelled })
            unused.finish()
        } }
        try await schedulingWait { budget.snapshot.waiting == 1 }
        state.cancel()
        await #expect(throws: NativeVideoFrameBudget.Failure.cancelled) { try await waiting.value }
        #expect(budget.snapshot.reservedBytes == 16 && budget.snapshot.waiting == 0)
        lease.finish()
        #expect(budget.snapshot.reservedBytes == 0)
    }

    @Test func invalidOrUnproductiveReservationsFailBoundedly() throws {
        let budget = NativeVideoFrameBudget(maximumBytes: 16, waitTimeout: 0.04)
        for bytes in [0, -1, 17] {
            #expect(throws: NativeVideoFrameBudget.Failure.invalidReservation) {
                _ = try budget.lease(frameBytes: bytes, isCancelled: { false })
            }
        }
        let lease = try budget.lease(frameBytes: 8, isCancelled: { false })
        defer { lease.finish() }
        try lease.submitPicture(isCancelled: { false })
        #expect(throws: NativeVideoFrameBudget.Failure.exhausted) { try lease.submitPicture(isCancelled: { false }) }
        #expect(budget.snapshot.reservedBytes == 16 && budget.snapshot.waiting == 0)
    }
}

@Suite("Native representation request priority", .serialized)
struct NativeMediaRequestGateTests {
    @Test func promotingAQueuedRequestReordersItWithoutReplacingThePermit() async throws {
        let gate = NativeMediaRequestGate(), state = SchedulingTestState(), release = DispatchSemaphore(value: 0)
        let priority = NativeVideoGenerationPriority(speculative: true)
        defer { release.signal() }
        let first = Task { try await schedulingWorker {
            try gate.withPermit(timeout: 3, checkCancellation: {}) {
                state.append("first"); _ = release.wait(timeout: .now() + 3)
            }
        } }
        try await schedulingWait { gate.snapshot.active }
        let ahead = Task { try await schedulingWorker {
            try gate.withPermit(priority: .lookahead, timeout: 3, checkCancellation: {}) { state.append("ahead") }
        } }
        try await schedulingWait { gate.snapshot.waiting == 1 }
        let promoted = Task { try await schedulingWorker {
            try gate.withPermit(priorityProvider: { priority.isSpeculative ? .lookahead : .demand }, timeout: 3,
                               checkCancellation: {}) { state.append("promoted") }
        } }
        try await schedulingWait { gate.snapshot.waiting == 2 }
        let needed = Task { try await schedulingWorker {
            try gate.withPermit(timeout: 3, checkCancellation: {}) { state.append("demand") }
        } }
        try await schedulingWait { gate.snapshot.waiting == 3 }
        priority.promote()
        #expect(!priority.preempt(), "Foreground video must not be preempted as background work")
        release.signal()
        try await first.value; try await promoted.value; try await needed.value; try await ahead.value
        #expect(state.events == ["first", "promoted", "demand", "ahead"])
        #expect(!gate.snapshot.active && gate.snapshot.waiting == 0)
    }

    @Test func demandRunsBeforeQueuedLookaheadWithoutOverlappingBodies() async throws {
        let gate = NativeMediaRequestGate(), state = SchedulingTestState(), release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let first = Task { try await schedulingWorker {
            try gate.withPermit(timeout: 3, checkCancellation: {}) {
                state.append("first")
                _ = release.wait(timeout: .now() + 3)
            }
        } }
        try await schedulingWait { gate.snapshot.active && state.events == ["first"] }
        let ahead = Task { try await schedulingWorker {
            try gate.withPermit(priority: .lookahead, timeout: 3, checkCancellation: {}) { state.append("ahead") }
        } }
        try await schedulingWait { gate.snapshot.waiting == 1 }
        let demand = Task { try await schedulingWorker {
            try gate.withPermit(timeout: 3, checkCancellation: {}) { state.append("demand") }
        } }
        try await schedulingWait { gate.snapshot.waiting == 2 }
        #expect(state.events == ["first"])
        release.signal()
        try await first.value; try await demand.value; try await ahead.value
        #expect(state.events == ["first", "demand", "ahead"])
        #expect(!gate.snapshot.active && gate.snapshot.waiting == 0)
    }

    @Test func cancellingAQueuedReaderDoesNotCancelTheActiveReader() async throws {
        let gate = NativeMediaRequestGate(), state = SchedulingTestState(), release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let first = Task { try await schedulingWorker {
            try gate.withPermit(timeout: 3, checkCancellation: {}) {
                state.append("first")
                _ = release.wait(timeout: .now() + 3)
            }
        } }
        try await schedulingWait { gate.snapshot.active }
        let queued = Task { try await schedulingWorker {
            try gate.withPermit(timeout: 3, checkCancellation: {
                if state.cancelled { throw CancellationError() }
            }) { state.append("unexpected") }
        } }
        try await schedulingWait { gate.snapshot.waiting == 1 }
        state.cancel()
        await #expect(throws: CancellationError.self) { try await queued.value }
        #expect(gate.snapshot.active && gate.snapshot.waiting == 0 && state.events == ["first"])
        release.signal(); try await first.value
    }

    @Test func timeoutAndOperationFailureReleaseOnlyTheirOwnPermit() async throws {
        let gate = NativeMediaRequestGate(), state = SchedulingTestState(), release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let first = Task { try await schedulingWorker {
            try gate.withPermit(timeout: 3, checkCancellation: {}) {
                state.append("first")
                _ = release.wait(timeout: .now() + 3)
            }
        } }
        try await schedulingWait { gate.snapshot.active }
        try await schedulingWorker {
            #expect(throws: NativeMediaRequestGate.Failure.timedOut) {
                try gate.withPermit(timeout: 0.04, checkCancellation: {}) { state.append("unexpected") }
            }
        }
        #expect(gate.snapshot.active && gate.snapshot.waiting == 0)
        release.signal(); try await first.value
        #expect(throws: CancellationError.self) {
            try gate.withPermit(timeout: 3, checkCancellation: {}) { throw CancellationError() }
        }
        #expect(!gate.snapshot.active)
        try gate.withPermit(timeout: 3, checkCancellation: {}) { state.append("after") }
        #expect(state.events == ["first", "after"])
    }
}

private final class SchedulingTestState: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []
    private var isCancelled = false
    var events: [String] { lock.withLock { values } }
    var cancelled: Bool { lock.withLock { isCancelled } }
    func append(_ value: String) { lock.withLock { values.append(value) } }
    func cancel() { lock.withLock { isCancelled = true } }
}

private func schedulingWorker<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async { continuation.resume(with: Result(catching: body)) }
    }
}

private func schedulingWait(_ predicate: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(2)
    while !predicate() {
        guard ContinuousClock.now < deadline else { throw SchedulingTestTimeout() }
        try await Task.sleep(for: .milliseconds(5))
    }
}

private struct SchedulingTestTimeout: Error {}
