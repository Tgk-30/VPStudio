import Foundation
import Testing
@testable import VPStudio

@Suite("Native foreground work preempts lookahead", .serialized)
struct NativeMediaForegroundPriorityTests {
    enum Outcome: String, CaseIterable { case complete, cancel, stop, timeout }

    @Test(.serialized, arguments: Outcome.allCases)
    func captionPreemptionAndFullAdmissionDrain(outcome: Outcome) async throws {
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle(for: ForegroundBundleMarker.self)
        #endif
        let url = try #require(bundle.url(forResource: "NativeMediaOpenGOPHEVCClock", withExtension: "mkv"))
        let control = ForegroundReadControl(), pin = NativeMediaFileReader.RepresentationPin()
        let session = try NativeMediaVODSession(memoryHeadroom: { true }, copiesOpenGOPs: false) { _ in
            try ForegroundControlledReader(url: url, pin: pin, control: control)
        }
        var captions: [Task<Data, Error>] = []
        var audio: Task<Data, Error>?
        do {
            _ = try await session.start(preparingSourceTime: 34)
            let encodings = session.snapshot.videoEncodingAttempts
            control.arm(["background", "caption"])
            _ = try await session.resource(.segment(track: 0, sequence: 17))
            try await foregroundWait("background input") { control.isHeld("background") }
            captions.append(Task { try await session.resource(.subtitle(track: 3, sequence: 1)) })
            try await foregroundWait("caption input") { control.isHeld("caption") }
            #expect(control.wasCancelled("background"), "A caption request must preempt a speculative source reader")
            captions.append(Task { try await session.resource(.subtitle(track: 4, sequence: 1)) })
            try await foregroundWait("third job") { session.snapshot.activeJobs == 3 }
            captions.append(Task { try await session.resource(.subtitle(track: 3, sequence: 2)) })
            try await foregroundWait("fourth job") { session.snapshot.activeJobs == 4 }
            let readers = control.createdReaders
            audio = Task { try await session.resource(.segment(track: 1, sequence: 16)) }
            try await foregroundWait("foreground admission") { session.snapshot.waitingForegroundJobs == 1 }
            #expect(session.snapshot.activeJobs == 4 && control.createdReaders == readers)
            let pending = try #require(audio)
            switch outcome {
            case .complete:
                control.release("background")
                #expect(try await pending.value.count > 0)
                #expect(session.snapshot.waitingForegroundJobs == 0 && session.snapshot.activeJobs == 3)
                #expect(session.snapshot.videoEncodingAttempts == encodings, "Foreground audio must not encode another picture interval")
            case .cancel:
                pending.cancel()
                await #expect(throws: CancellationError.self) { try await pending.value }
                #expect(session.snapshot.waitingForegroundJobs == 0 && session.snapshot.activeJobs == 4)
                #expect(control.createdReaders == readers)
            case .stop:
                session.stop()
                await #expect(throws: NativeMediaVODSession.Failure.stopped) { try await pending.value }
                #expect(session.snapshot.waitingForegroundJobs == 0 && control.createdReaders == readers)
            case .timeout:
                let began = ProcessInfo.processInfo.systemUptime
                await #expect(throws: NativeMediaVODSession.Failure.busy) { try await pending.value }
                let elapsed = ProcessInfo.processInfo.systemUptime - began
                #expect(elapsed >= 2.8 && elapsed < 5)
                #expect(session.snapshot.waitingForegroundJobs == 0 && session.snapshot.activeJobs == 4)
                #expect(control.createdReaders == readers)
            }
            control.releaseAll()
            for caption in captions {
                if outcome == .stop { _ = await caption.result }
                else { #expect(String(decoding: try await caption.value, as: UTF8.self).hasPrefix("WEBVTT\n")) }
            }
            await session.shutdown()
            #expect(session.snapshot.stopped && session.snapshot.activeJobs == 0 && session.snapshot.waitingForegroundJobs == 0)
            #expect(session.snapshot.cacheBytes == 0 && session.snapshot.sourceCacheBytes == 0)
        } catch {
            control.releaseAll(); audio?.cancel(); session.stop()
            _ = await audio?.result
            for caption in captions { _ = await caption.result }
            await session.shutdown()
            throw error
        }
    }
}

private final class ForegroundReadControl: @unchecked Sendable {
    private let condition = NSCondition()
    private var roles: [String] = []
    private var owners: [String: UUID] = [:]
    private var entered: Set<UUID> = [], cancelled: Set<UUID> = []
    private var released: Set<String> = []
    private var allReleased = false, readers = 0
    var createdReaders: Int { condition.withLock { readers } }
    func createdReader() { condition.withLock { readers += 1 } }
    func arm(_ roles: [String]) { condition.withLock { self.roles = roles } }
    func isHeld(_ role: String) -> Bool { condition.withLock { owners[role] != nil } }
    func wasCancelled(_ role: String) -> Bool { condition.withLock { owners[role].map { cancelled.contains($0) } ?? false } }
    func wait(_ id: UUID, isCancelled: () -> Bool) throws {
        condition.lock(); defer { condition.unlock() }
        guard entered.insert(id).inserted, !allReleased, !roles.isEmpty else { return }
        let role = roles.removeFirst(), deadline = Date(timeIntervalSinceNow: 10)
        owners[role] = id
        while !allReleased && !released.contains(role) {
            guard Date() < deadline else { throw ForegroundWaitFailure(phase: "held reader") }
            _ = condition.wait(until: min(deadline, Date(timeIntervalSinceNow: 0.02)))
        }
        if isCancelled() { throw CancellationError() }
    }
    // Deliberately do not release a held read: admission must await its actual
    // drain, not treat a cancellation request as an already-free worker slot.
    func cancel(_ id: UUID) { condition.withLock { _ = cancelled.insert(id) } }
    func release(_ role: String) { condition.withLock { released.insert(role); condition.broadcast() } }
    func releaseAll() { condition.withLock { allReleased = true; condition.broadcast() } }
}

private final class ForegroundControlledReader: NativeMediaByteReader, @unchecked Sendable {
    private let reader: NativeMediaFileReader, control: ForegroundReadControl
    private let id = UUID(), lock = NSLock()
    private var cancelled = false
    init(url: URL, pin: NativeMediaFileReader.RepresentationPin, control: ForegroundReadControl) throws {
        reader = try NativeMediaFileReader(url: url, representationPin: pin)
        self.control = control; control.createdReader()
    }
    func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
        try control.wait(id) { self.lock.withLock { self.cancelled } }
        return try reader.read(into: buffer, count: count)
    }
    func seek(to offset: Int64, relativeTo origin: Int32) throws -> Int64 { try reader.seek(to: offset, relativeTo: origin) }
    func size() throws -> Int64 { try reader.size() }
    func cancel() { lock.withLock { cancelled = true }; reader.cancel(); control.cancel(id) }
}

private func foregroundWait(_ phase: String, _ predicate: () -> Bool) async throws {
    let deadline = ProcessInfo.processInfo.systemUptime + 3
    while !predicate() {
        guard ProcessInfo.processInfo.systemUptime < deadline else { throw ForegroundWaitFailure(phase: phase) }
        try await Task.sleep(for: .milliseconds(5))
    }
}
private struct ForegroundWaitFailure: Error { let phase: String }
private final class ForegroundBundleMarker: NSObject {}
