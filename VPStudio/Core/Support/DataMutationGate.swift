import Foundation

/// A synchronous, thread-safe generation snapshot for code that performs a
/// database transaction in a synchronous closure and therefore cannot await the
/// actor-backed mutation gate. Reset advances this clock before cancellation or
/// cleanup begins; long-running parsers re-check it inside their transaction.
final class DataMutationGenerationClock: @unchecked Sendable {
    private let lock = NSLock()
    private var generation: UInt64

    init(generation: UInt64 = 0) {
        self.generation = generation
    }

    func current() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return generation
    }

    func advance(to nextGeneration: UInt64) {
        lock.lock()
        generation = nextGeneration
        lock.unlock()
    }
}

enum DataMutationGateError: LocalizedError, Equatable {
    case staleGeneration
    case resetInProgress

    var errorDescription: String? {
        switch self {
        case .staleGeneration:
            return "This operation belongs to state that has already been reset."
        case .resetInProgress:
            return "Data reset is still in progress."
        }
    }
}

/// Serializes the short, durable mutation boundary against Reset All Data.
///
/// Network requests, file parsing, and native validation intentionally happen
/// outside this gate. Callers acquire a permit only for their final Keychain,
/// database, or managed-file commit. Reset advances the generation first, then
/// waits for already-admitted commits to drain. This gives both orderings safe
/// semantics:
///
/// - a commit admitted before reset finishes before the wipe, and is erased;
/// - a stale commit arriving after reset is rejected before it can resurrect data.
actor DataMutationGate {
    private var generation: UInt64
    private var resetInProgress = false
    private var activePermitCount = 0
    private var drainWaiters: [CheckedContinuation<Void, Never>] = []

    init(generation: UInt64 = 0) {
        self.generation = generation
    }

    func withPermit<T: Sendable>(
        generation expectedGeneration: UInt64,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        guard expectedGeneration == generation else {
            throw DataMutationGateError.staleGeneration
        }
        guard !resetInProgress else {
            throw DataMutationGateError.resetInProgress
        }

        activePermitCount += 1
        defer { releasePermit() }
        return try await operation()
    }

    /// Advances the generation immediately and waits for commits that were
    /// already admitted under the prior generation to finish.
    func beginReset(nextGeneration: UInt64) async {
        resetInProgress = true
        generation = nextGeneration
        guard activePermitCount > 0 else { return }

        await withCheckedContinuation { continuation in
            drainWaiters.append(continuation)
        }
    }

    func finishReset() {
        resetInProgress = false
    }

    func isCurrent(generation expectedGeneration: UInt64) -> Bool {
        expectedGeneration == generation && !resetInProgress
    }

    private func releasePermit() {
        activePermitCount = max(0, activePermitCount - 1)
        guard activePermitCount == 0, !drainWaiters.isEmpty else { return }
        let waiters = drainWaiters
        drainWaiters.removeAll(keepingCapacity: false)
        for waiter in waiters {
            waiter.resume()
        }
    }
}
