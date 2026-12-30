import Foundation

/// A work item can become foreground demand without replacing its decoder.
final class NativeVideoGenerationPriority: @unchecked Sendable {
    private let lock = NSLock()
    private var speculative: Bool
    private var preempted = false

    init(speculative: Bool) { self.speculative = speculative }
    var isSpeculative: Bool { lock.withLock { speculative } }
    var wasPreempted: Bool { lock.withLock { preempted } }
    func promote() { lock.withLock { speculative = false } }
    func preempt() -> Bool {
        lock.withLock {
            guard speculative, !preempted else { return false }
            preempted = true
            return true
        }
    }
}

/// One encoder, at most two future intervals, and no source work on cache hits.
/// Generations are drained before a seek replacement or shutdown can publish.
actor NativeVideoLookahead {
    typealias Resource = NativeMediaLoopbackResource
    typealias Payload = [Resource: Data]
    enum Failure: Error, Equatable { case stopped, unavailable }
    struct Snapshot: Sendable {
        let activeSequence: Int?
        let draining: Bool
        let stopped: Bool
        let waiters: Int
    }

    private struct Entry {
        let id: UUID
        let sequence: Int
        let epoch: UInt64
        let priority: NativeVideoGenerationPriority
        let task: Task<Data, Error>
        var waiters: Set<UUID> = []
    }

    private let videoTrack: Int32
    private let sequenceCount: Int
    private let depth: Int
    private let cached: @Sendable (Int) -> Data?
    private let mayPrefetch: @Sendable (Int) -> Bool
    private let generate: @Sendable (Int, NativeVideoGenerationPriority) async throws -> Payload
    private let publish: @Sendable (Payload) throws -> Void
    private let isTransient: @Sendable (Error) -> Bool
    private var active: Entry?
    private var drain: (id: UUID, task: Task<Void, Never>)?
    private var epoch: UInt64 = 0
    private var currentDemand: Int?
    private var prefetched: Set<Int> = []
    private var waitingDemand: Set<UUID> = []
    private var suspended = false
    private var stopped = false

    init(videoTrack: Int32, sequenceCount: Int, depth: Int,
         cached: @escaping @Sendable (Int) -> Data?,
         mayPrefetch: @escaping @Sendable (Int) -> Bool,
         generate: @escaping @Sendable (Int, NativeVideoGenerationPriority) async throws -> Payload,
         publish: @escaping @Sendable (Payload) throws -> Void,
         isTransient: @escaping @Sendable (Error) -> Bool = { _ in false }) {
        precondition(sequenceCount > 0 && (1...2).contains(depth))
        self.videoTrack = videoTrack; self.sequenceCount = sequenceCount; self.depth = depth
        self.cached = cached; self.mayPrefetch = mayPrefetch
        self.generate = generate; self.publish = publish; self.isTransient = isTransient
    }

    var snapshot: Snapshot { Snapshot(activeSequence: active?.sequence, draining: drain != nil, stopped: stopped, waiters: active?.waiters.count ?? 0) }

    func resource(sequence: Int) async throws -> Data {
        try Task.checkCancellation()
        guard !stopped else { throw Failure.stopped }
        guard (0..<sequenceCount).contains(sequence) else { throw Failure.unavailable }
        if let previous = currentDemand, sequence < previous - 1 || sequence > previous + depth {
            // Rereading bytes outside the current window is not evidence of a
            // seek. Serve a cache hit without retiring an active encode; an
            // uncached request still advances the epoch and drains old work.
            if let bytes = cached(sequence) { return bytes }
            epoch &+= 1
            cancelActive()
            currentDemand = sequence
            prefetched.removeAll()
        } else {
            currentDemand = max(currentDemand ?? sequence, sequence)
        }
        if let demand = currentDemand { prefetched = prefetched.filter { $0 > demand && $0 <= demand + depth } }
        suspended = false
        let requestEpoch = epoch, waiter = UUID()
        waitingDemand.insert(waiter)
        defer { waitingDemand.remove(waiter); fillAhead() }

        for attempt in 0..<2 {
            if let bytes = cached(sequence) { return bytes }
            try await waitForDrain(epoch: requestEpoch)
            if let bytes = cached(sequence) { return bytes }
            while let entry = active, entry.sequence != sequence {
                if entry.priority.isSpeculative { cancelActive() }
                try await Task.sleep(for: .milliseconds(10))
                try check(epoch: requestEpoch)
                try await waitForDrain(epoch: requestEpoch)
            }
            try check(epoch: requestEpoch)
            if let bytes = cached(sequence) { return bytes }
            if active == nil { launch(sequence: sequence, speculative: false) }
            guard var entry = active, entry.sequence == sequence else { throw Failure.unavailable }
            suspended = false
            entry.priority.promote()
            entry.waiters.insert(waiter); active = entry
            let shared = entry
            do {
                return try await withTaskCancellationHandler {
                    let bytes = try await shared.task.value
                    try Task.checkCancellation()
                    try check(epoch: requestEpoch)
                    return bytes
                } onCancel: {
                    Task { await self.cancelWaiter(waiter, entryID: shared.id) }
                }
            } catch {
                try Task.checkCancellation()
                try check(epoch: requestEpoch)
                guard attempt == 0, entry.priority.wasPreempted || error is CancellationError || isTransient(error) else { throw error }
            }
        }
        throw Failure.unavailable
    }

    func shutdown() async {
        stopped = true; epoch &+= 1
        cancelActive()
        let pending = drain?.task
        await pending?.value
    }

    private func check(epoch expected: UInt64) throws {
        try Task.checkCancellation()
        guard !stopped else { throw Failure.stopped }
        guard epoch == expected else { throw CancellationError() }
    }

    private func waitForDrain(epoch expected: UInt64) async throws {
        while drain != nil {
            try check(epoch: expected)
            try await Task.sleep(for: .milliseconds(10))
        }
        try check(epoch: expected)
    }

    private func launch(sequence: Int, speculative: Bool) {
        precondition(active == nil && drain == nil)
        let id = UUID(), generation = epoch
        let priority = NativeVideoGenerationPriority(speculative: speculative)
        let operation = generate
        let task = Task<Data, Error> { [weak self] in
            let result: Result<Payload, Error>
            do { try Task.checkCancellation(); result = .success(try await operation(sequence, priority)) }
            catch { result = .failure(error) }
            guard let self else { throw CancellationError() }
            return try await self.finish(id: id, generation: generation, result: result)
        }
        active = Entry(id: id, sequence: sequence, epoch: generation, priority: priority, task: task)
    }

    private func finish(id: UUID, generation: UInt64, result: Result<Payload, Error>) throws -> Data {
        guard !stopped, epoch == generation, let entry = active, entry.id == id else { throw CancellationError() }
        active = nil
        do {
            let group = try result.get()
            guard !entry.priority.wasPreempted,
                  let bytes = group[.segment(track: videoTrack, sequence: entry.sequence)],
                  !bytes.isEmpty, bytes.count <= Resource.segment(track: videoTrack, sequence: entry.sequence).maximumBytes else {
                throw CancellationError()
            }
            try publish(group)
            fillAhead()
            return bytes
        } catch {
            if entry.priority.isSpeculative { prefetched.remove(entry.sequence) }
            suspended = true
            throw error
        }
    }

    private func fillAhead() {
        guard !stopped, !suspended, active == nil, drain == nil, waitingDemand.isEmpty, let demand = currentDemand else { return }
        for sequence in (demand + 1)...(demand + depth) where sequence < sequenceCount {
            // Audio shares the bounded cache. Eviction is not new video demand:
            // do not alternate re-encoding two groups that cannot coexist.
            if prefetched.contains(sequence) { continue }
            if cached(sequence) != nil { prefetched.insert(sequence); continue }
            guard mayPrefetch(sequence) else { return }
            prefetched.insert(sequence)
            launch(sequence: sequence, speculative: true)
            return
        }
    }

    private func cancelWaiter(_ id: UUID, entryID: UUID) {
        guard var entry = active, entry.id == entryID else { return }
        entry.waiters.remove(id); active = entry
        if entry.waiters.isEmpty, !entry.priority.isSpeculative {
            suspended = true
            cancelActive()
        }
    }

    private func cancelActive() {
        guard let entry = active else { return }
        active = nil
        entry.task.cancel()
        let previous = drain?.task, id = UUID()
        let task = Task<Void, Never> { [weak self] in
            await previous?.value
            _ = await entry.task.result
            await self?.drained(id)
        }
        drain = (id, task)
    }

    private func drained(_ id: UUID) { if drain?.id == id { drain = nil } }
}
