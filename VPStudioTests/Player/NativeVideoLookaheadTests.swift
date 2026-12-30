import Foundation
import Testing
@testable import VPStudio

@Suite("Native single-encoder lookahead", .serialized)
struct NativeVideoLookaheadTests {
    @Test func cacheHitsDoNotWaitForEncodingAndOnlyTwoFutureIntervalsAreProduced() async throws {
        let fixture = LookaheadFixture(cached: [0]), scheduler = LookaheadFixture.scheduler(fixture)
        defer { fixture.releaseAll(); Task { await scheduler.shutdown() } }
        #expect(try await scheduler.resource(sequence: 0) == Data([0]))
        try await lookaheadWait { fixture.sequences == [1] }
        #expect(try await scheduler.resource(sequence: 0) == Data([0]))
        fixture.complete(1)
        try await lookaheadWait { fixture.sequences == [1, 2] }
        fixture.complete(2)
        try await lookaheadWait { fixture.cached(2) != nil }
        #expect(fixture.sequences == [1, 2] && fixture.peakActive == 1)
        #expect(try await scheduler.resource(sequence: 1) == Data([1]))
        try await lookaheadWait { fixture.sequences == [1, 2, 3] }
        fixture.releaseAll(); await scheduler.shutdown()
    }

    @Test func demandPromotesTheInFlightEncoderInsteadOfStartingAnother() async throws {
        let fixture = LookaheadFixture(cached: [0]), scheduler = LookaheadFixture.scheduler(fixture)
        defer { fixture.releaseAll(); Task { await scheduler.shutdown() } }
        _ = try await scheduler.resource(sequence: 0)
        try await lookaheadWait { fixture.sequences == [1] }
        let first = Task { try await scheduler.resource(sequence: 1) }
        let second = Task { try await scheduler.resource(sequence: 1) }
        try await lookaheadWait { fixture.priority(1)?.isSpeculative == false }
        #expect(fixture.sequences == [1])
        fixture.complete(1)
        #expect(try await first.value == Data([1]))
        #expect(try await second.value == Data([1]))
        #expect(fixture.sequences.filter { $0 == 1 }.count == 1 && fixture.peakActive == 1)
        fixture.releaseAll(); await scheduler.shutdown()
    }

    @Test func cachedLoopbackReadsOutsideTheWindowDoNotInterruptAnUncachedPicture() async throws {
        let fixture = LookaheadFixture(cached: [1, 8])
        let scheduler = LookaheadFixture.scheduler(fixture, prefetch: false)
        let server = try NativeMediaLoopbackServer { resource in
            guard case .segment(track: 0, sequence: let sequence) = resource else {
                throw NativeMediaLoopbackServer.Failure.resourceUnavailable
            }
            return try await scheduler.resource(sequence: sequence)
        }
        let base = try await server.start()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 6
        configuration.timeoutIntervalForResource = 6
        let client = URLSession(configuration: configuration)
        defer {
            fixture.releaseAll()
            server.stop()
            client.invalidateAndCancel()
            Task { await scheduler.shutdown() }
        }
        func segmentURL(_ sequence: Int) throws -> URL {
            let resource = NativeMediaLoopbackResource.segment(track: 0, sequence: sequence)
            return try #require(URL(string: resource.path, relativeTo: base)?.absoluteURL)
        }

        let pendingURL = try segmentURL(4)
        let pending = Task { try await client.data(from: pendingURL) }
        defer { pending.cancel() }
        try await lookaheadWait { fixture.sequences == [4] }
        for sequence in [1, 8] {
            let (bytes, response) = try await client.data(from: segmentURL(sequence))
            #expect((response as? HTTPURLResponse)?.statusCode == 200)
            #expect(bytes == Data([UInt8(sequence)]))
            let snapshot = await scheduler.snapshot
            #expect(snapshot.activeSequence == 4 && !snapshot.draining && snapshot.waiters == 1)
            #expect(fixture.cancelledSequences.isEmpty && fixture.cached(4) == nil)
        }
        fixture.complete(4)
        let (bytes, response) = try await pending.value
        let status = (response as? HTTPURLResponse)?.statusCode
        #expect(status == 200 && bytes == Data([4]))
        #expect(fixture.sequences == [4] && fixture.peakActive == 1)
        print("NATIVE_CACHE_READS cached=1,8 foreground=4 status=\(status ?? -1) encodes=\(fixture.sequences) cancelled=\(fixture.cancelledSequences)")
    }

    @Test func aDistantCachedReadDoesNotDiscardOrMoveTheNextSpeculativeEncode() async throws {
        let fixture = LookaheadFixture(cached: [0, 8])
        let scheduler = LookaheadFixture.scheduler(fixture)
        defer { fixture.releaseAll(); Task { await scheduler.shutdown() } }
        #expect(try await scheduler.resource(sequence: 0) == Data([0]))
        try await lookaheadWait { fixture.sequences == [1] }
        #expect(try await scheduler.resource(sequence: 8) == Data([8]))
        let active = await scheduler.snapshot
        try #require(active.activeSequence == 1 && !active.draining)
        #expect(fixture.cancelledSequences.isEmpty)
        let next = Task { try await scheduler.resource(sequence: 1) }
        defer { next.cancel() }
        try await lookaheadWait { fixture.priority(1)?.isSpeculative == false }
        fixture.complete(1)
        #expect(try await next.value == Data([1]))
        try await lookaheadWait { fixture.sequences == [1, 2] }
        #expect(fixture.peakActive == 1)
        fixture.releaseAll(); await scheduler.shutdown()
    }

    @Test(arguments: [false, true]) func sharedCacheEvictionCannotCauseAnEndlessRegenerationLoop(preexisting: Bool) async throws {
        let fixture = LookaheadFixture(cached: preexisting ? [0, 1] : [0], evictOnPublish: true), scheduler = LookaheadFixture.scheduler(fixture)
        defer { fixture.releaseAll(); Task { await scheduler.shutdown() } }
        _ = try await scheduler.resource(sequence: 0)
        if !preexisting {
            try await lookaheadWait { fixture.sequences == [1] }
            fixture.complete(1)
        }
        let expected = preexisting ? [2] : [1, 2]
        try await lookaheadWait { fixture.sequences == expected }
        fixture.complete(2)
        try await lookaheadWait { fixture.cached(2) != nil }
        #expect(fixture.cached(1) == nil)
        #expect(await scheduler.snapshot.activeSequence == nil)
        #expect(fixture.sequences == expected)
        // Eviction does not make the missing interval unavailable to real demand.
        let demand = Task { try await scheduler.resource(sequence: 1) }
        try await lookaheadWait { fixture.sequences == expected + [1] }
        fixture.complete(1)
        #expect(try await demand.value == Data([1]))
        fixture.releaseAll(); await scheduler.shutdown()
    }

    @Test func aSeekDrainsTheOldEncoderAndRejectsItsLateResult() async throws {
        let fixture = LookaheadFixture(cached: [0]), scheduler = LookaheadFixture.scheduler(fixture)
        defer { fixture.releaseAll(); Task { await scheduler.shutdown() } }
        _ = try await scheduler.resource(sequence: 0)
        try await lookaheadWait { fixture.sequences == [1] }
        let seek = Task { try await scheduler.resource(sequence: 8) }
        try await lookaheadWait { fixture.cancelledSequences.contains(1) }
        #expect(fixture.sequences == [1])
        #expect(await scheduler.snapshot.draining)
        fixture.complete(1) // Intentionally returns bytes despite cancellation.
        try await lookaheadWait { fixture.sequences == [1, 8] }
        #expect(fixture.cached(1) == nil && fixture.peakActive == 1)
        fixture.complete(8)
        #expect(try await seek.value == Data([8]))
        let backwards = Task { try await scheduler.resource(sequence: 2) }
        try await lookaheadWait { fixture.cancelledSequences.contains(9) || fixture.sequences.contains(2) }
        if fixture.sequences.contains(9) { fixture.complete(9) }
        try await lookaheadWait { fixture.sequences.contains(2) }
        fixture.complete(2)
        #expect(try await backwards.value == Data([2]))
        #expect(fixture.cached(9) == nil && fixture.peakActive == 1)
        fixture.releaseAll(); await scheduler.shutdown()
    }

    @Test func cancellingOneCoalescedClientDoesNotCancelTheOther() async throws {
        let fixture = LookaheadFixture(), scheduler = LookaheadFixture.scheduler(fixture, prefetch: false)
        defer { fixture.releaseAll(); Task { await scheduler.shutdown() } }
        let first = Task { try await scheduler.resource(sequence: 4) }
        let second = Task { try await scheduler.resource(sequence: 4) }
        try await lookaheadWait { fixture.sequences == [4] }
        // Observe both registered waiters, not a guessed scheduling delay.
        try await lookaheadWaitAsync { await scheduler.snapshot.waiters == 2 }
        first.cancel()
        try await lookaheadWaitAsync { await scheduler.snapshot.waiters == 1 }
        #expect(fixture.cancelledSequences.isEmpty)
        fixture.complete(4)
        await #expect(throws: CancellationError.self) { try await first.value }
        #expect(try await second.value == Data([4]))
        await scheduler.shutdown()
    }

    @Test func lastClientCancellationAndShutdownWaitForActualDrain() async throws {
        let fixture = LookaheadFixture(), scheduler = LookaheadFixture.scheduler(fixture, prefetch: false)
        defer { fixture.releaseAll(); Task { await scheduler.shutdown() } }
        let request = Task { try await scheduler.resource(sequence: 3) }
        try await lookaheadWait { fixture.sequences == [3] }
        request.cancel()
        try await lookaheadWait { fixture.cancelledSequences == [3] }
        let stopped = LookaheadCompletion()
        let shutdown = Task { await scheduler.shutdown(); stopped.set() }
        try await lookaheadWaitAsync { await scheduler.snapshot.stopped }
        #expect(!stopped.value)
        fixture.complete(3)
        await shutdown.value
        await #expect(throws: CancellationError.self) { try await request.value }
        #expect(stopped.value && fixture.cached(3) == nil && fixture.peakActive == 1)
        await #expect(throws: NativeVideoLookahead.Failure.stopped) { try await scheduler.resource(sequence: 3) }
    }

    @Test func sourcePreemptionDoesNotImmediatelyRestartBackgroundWork() async throws {
        let fixture = LookaheadFixture(cached: [0]), scheduler = LookaheadFixture.scheduler(fixture)
        defer { fixture.releaseAll(); Task { await scheduler.shutdown() } }
        _ = try await scheduler.resource(sequence: 0)
        try await lookaheadWait { fixture.sequences == [1] }
        #expect(fixture.priority(1)?.preempt() == true)
        fixture.complete(1)
        try await lookaheadWaitAsync { await scheduler.snapshot.activeSequence == nil }
        #expect(fixture.cached(1) == nil && fixture.sequences == [1])
        let demand = Task { try await scheduler.resource(sequence: 1) }
        try await lookaheadWait { fixture.sequences == [1, 1] }
        fixture.complete(1)
        #expect(try await demand.value == Data([1]))
        fixture.releaseAll(); await scheduler.shutdown()
    }

    @Test func aPromotedPreemptedGenerationRetriesOnlyOnce() async throws {
        let fixture = LookaheadFixture(cached: [0]), scheduler = LookaheadFixture.scheduler(fixture)
        defer { fixture.releaseAll(); Task { await scheduler.shutdown() } }
        _ = try await scheduler.resource(sequence: 0)
        try await lookaheadWait { fixture.sequences == [1] }
        #expect(fixture.priority(1)?.preempt() == true)
        let demand = Task { try await scheduler.resource(sequence: 1) }
        try await lookaheadWait { fixture.priority(1)?.isSpeculative == false }
        fixture.complete(1)
        try await lookaheadWait { fixture.sequences == [1, 1] }
        fixture.complete(1, failure: LookaheadFixture.Failure.source)
        await #expect(throws: LookaheadFixture.Failure.source) { try await demand.value }
        #expect(fixture.cached(1) == nil && fixture.sequences == [1, 1])
        fixture.releaseAll(); await scheduler.shutdown()
    }

    @Test func endOfMovieAndRefusedMemoryDoNotStartSpeculativeWork() async throws {
        let fixture = LookaheadFixture(cached: [9]), scheduler = LookaheadFixture.scheduler(fixture)
        #expect(try await scheduler.resource(sequence: 9) == Data([9]))
        #expect(fixture.sequences.isEmpty)
        await #expect(throws: NativeVideoLookahead.Failure.unavailable) { try await scheduler.resource(sequence: 10) }
        await scheduler.shutdown()
        let lowMemory = LookaheadFixture(cached: [0]), noAhead = LookaheadFixture.scheduler(lowMemory, prefetch: false)
        #expect(try await noAhead.resource(sequence: 0) == Data([0]))
        #expect(lowMemory.sequences.isEmpty)
        await noAhead.shutdown()
    }

    @Test func lookaheadPolicyNeverExtendsThePictureWatchdogOrUnknownMemory() {
        #expect(NativeVideoLookaheadPolicy.depth(cacheBytes: 48 * 1_024 * 1_024, requested: 8) == 2)
        #expect(NativeVideoLookaheadPolicy.depth(cacheBytes: 48 * 1_024 * 1_024 - 1, requested: 2) == 0)
        #expect(NativeVideoLookaheadPolicy.depth(cacheBytes: 64 * 1_024 * 1_024, requested: -1) == 0)
        for seconds in [0, -1, .nan, .infinity, 2.1001] { #expect(!NativeVideoLookaheadPolicy.permitsInterval(seconds: seconds)) }
        #expect(NativeVideoLookaheadPolicy.permitsInterval(seconds: 2.1))
        for video in [false, true] { for speculative in [false, true] { for cancelled in [false, true] {
            #expect(NativeVideoLookaheadPolicy.reportsVideoProgress(includingVideo: video, speculative: speculative, cancelled: cancelled)
                    == (video && !speculative && !cancelled))
        } } }
        #if !os(visionOS)
        #expect(!NativeVideoLookaheadPolicy.hasMemoryHeadroom())
        #endif
    }
}

private final class LookaheadFixture: @unchecked Sendable {
    enum Failure: Error { case source, timeout }
    private struct Pending { let sequence: Int; let continuation: CheckedContinuation<Void, Error> }
    private let lock = NSLock()
    private var bytes: [Int: Data]
    private var pending: [UUID: Pending] = [:]
    private var started: [Int] = [], cancelled: [Int] = []
    private var priorities: [Int: NativeVideoGenerationPriority] = [:]
    private var active = 0, peak = 0
    private var releasing = false
    private let evictOnPublish: Bool
    init(cached: [Int] = [], evictOnPublish: Bool = false) {
        bytes = Dictionary(uniqueKeysWithValues: cached.map { ($0, Data([UInt8($0)])) }); self.evictOnPublish = evictOnPublish
    }
    var sequences: [Int] { lock.withLock { started } }
    var cancelledSequences: [Int] { lock.withLock { cancelled } }
    var peakActive: Int { lock.withLock { peak } }
    func cached(_ sequence: Int) -> Data? { lock.withLock { bytes[sequence] } }
    func priority(_ sequence: Int) -> NativeVideoGenerationPriority? { lock.withLock { priorities[sequence] } }
    func publish(_ payload: NativeVideoLookahead.Payload) { lock.withLock {
        if evictOnPublish { bytes.removeAll() }
        for (resource, data) in payload { if case .segment(_, let sequence) = resource { bytes[sequence] = data } }
    } }
    func generate(_ sequence: Int, priority: NativeVideoGenerationPriority) async throws -> NativeVideoLookahead.Payload {
        let id = UUID()
        lock.withLock { active += 1; peak = max(peak, active); priorities[sequence] = priority }
        defer { lock.withLock { active -= 1 } }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let release = lock.withLock {
                    started.append(sequence)
                    if releasing { return true }
                    pending[id] = Pending(sequence: sequence, continuation: continuation); return false
                }
                if release { continuation.resume() }
            }
        } onCancel: { self.lock.withLock { self.cancelled.append(sequence) } }
        // Deliberately return late bytes when cancelled to test publication guards.
        return [.segment(track: 0, sequence: sequence): Data([UInt8(sequence)])]
    }
    func complete(_ sequence: Int, failure: Error? = nil) {
        let value = lock.withLock { () -> Pending? in
            guard let id = pending.first(where: { $0.value.sequence == sequence })?.key else { return nil }
            return pending.removeValue(forKey: id)
        }
        if let failure { value?.continuation.resume(throwing: failure) } else { value?.continuation.resume() }
    }
    func releaseAll() {
        let values = lock.withLock { releasing = true; let values = Array(pending.values); pending.removeAll(); return values }
        values.forEach { $0.continuation.resume() }
    }
    static func scheduler(_ fixture: LookaheadFixture, prefetch: Bool = true) -> NativeVideoLookahead {
        NativeVideoLookahead(videoTrack: 0, sequenceCount: 10, depth: 2,
            cached: { fixture.cached($0) }, mayPrefetch: { _ in prefetch },
            generate: { try await fixture.generate($0, priority: $1) }, publish: { fixture.publish($0) })
    }
}

private final class LookaheadCompletion: @unchecked Sendable {
    private let lock = NSLock(); private var completed = false
    var value: Bool { lock.withLock { completed } }
    func set() { lock.withLock { completed = true } }
}

private func lookaheadWait(_ condition: @escaping @Sendable () -> Bool) async throws {
    try await lookaheadWaitAsync { condition() }
}

private func lookaheadWaitAsync(_ condition: @escaping @Sendable () async -> Bool) async throws {
    let deadline = ProcessInfo.processInfo.systemUptime + 3
    while !(await condition()) {
        guard ProcessInfo.processInfo.systemUptime < deadline else { throw LookaheadFixture.Failure.timeout }
        try await Task.sleep(for: .milliseconds(5))
    }
}
