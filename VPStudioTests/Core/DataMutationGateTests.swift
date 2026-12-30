import Foundation
import Testing
@testable import VPStudio

@Suite("Data mutation reset gate")
struct DataMutationGateTests {
    @Test("reset waits for an admitted commit and rejects its old generation afterward")
    func resetDrainsThenInvalidatesOldGeneration() async throws {
        let gate = DataMutationGate()
        let entered = AsyncSignal()
        let release = AsyncSignal()

        let commit = Task {
            try await gate.withPermit(generation: 0) {
                await entered.signal()
                await release.wait()
                return "committed"
            }
        }

        await entered.wait()
        let reset = Task {
            await gate.beginReset(nextGeneration: 1)
            await gate.finishReset()
        }

        await Task.yield()
        #expect(!reset.isCancelled)
        await release.signal()
        #expect(try await commit.value == "committed")
        await reset.value

        await #expect(throws: DataMutationGateError.staleGeneration) {
            try await gate.withPermit(generation: 0) { "resurrected" }
        }
        #expect(try await gate.withPermit(generation: 1) { "fresh" } == "fresh")
    }

    @Test("new-generation commits stay closed until reset finishes")
    func resetRejectsFreshWritesUntilFinished() async throws {
        let gate = DataMutationGate()
        await gate.beginReset(nextGeneration: 1)

        await #expect(throws: DataMutationGateError.resetInProgress) {
            try await gate.withPermit(generation: 1) { "too early" }
        }

        await gate.finishReset()
        #expect(try await gate.withPermit(generation: 1) { "ready" } == "ready")
    }

    @Test("synchronous generation clock exposes reset invalidation to transaction closures")
    func synchronousGenerationClockAdvances() {
        let clock = DataMutationGenerationClock(generation: 7)
        let capturedGeneration = clock.current()

        clock.advance(to: 8)

        #expect(capturedGeneration == 7)
        #expect(clock.current() == 8)
        #expect(capturedGeneration != clock.current())
    }
}

private actor AsyncSignal {
    private var signaled = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func signal() {
        signaled = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending { waiter.resume() }
    }

    func wait() async {
        guard !signaled else { return }
        await withCheckedContinuation { waiters.append($0) }
    }
}
