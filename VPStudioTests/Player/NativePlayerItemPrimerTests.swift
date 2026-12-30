import Foundation
import Testing
@testable import VPStudio

@MainActor
@Suite
struct NativePlayerItemPrimerTests {
    @Test func aRetiredPreparationReturnsWhileTheSharedInitializerIsStillHeld() async throws {
        let initializer = HeldInitializer()
        let primer = NativePlayerItemPrimer()
        defer { Task { await initializer.release() } }
        let warmUp = try #require(primer.start(priority: .utility) { await initializer.run() })

        let retired = Attempt()
        let live = Attempt()
        let first = Task { await retired.wait(for: primer) }
        try await until { retired.state == .waiting }
        try await until { await initializer.started }
        #expect(primer.start(priority: .userInitiated) { await initializer.recordDuplicate() } != nil)
        let second = Task { await live.wait(for: primer) }
        try await until { live.state == .waiting }
        first.cancel()

        // The work is deliberately non-cooperative. Its release must not
        // be needed to retire the first movie's preparation.
        try await until { retired.state == .cancelled }
        #expect(live.state == .waiting)
        #expect(await initializer.finished == false)
        await initializer.release()
        await warmUp.value
        await first.value
        await second.value
        #expect(retired.state == .cancelled && live.state == .ready)
        let starts = await initializer.starts
        let finished = await initializer.finished
        #expect(starts == 1 && finished)
        #expect(primer.start(priority: .utility) { await initializer.recordDuplicate() } == nil)

        let later = Attempt()
        await later.wait(for: primer)
        #expect(later.state == .ready)
    }

    @Test func cancellationBeforeWaitingAndAfterInitializationIsNotReportedAsReady() async {
        let primer = NativePlayerItemPrimer()
        for alreadyInitialized in [false, true] {
            if alreadyInitialized { primer.markInitialized() }
            let attempt = Attempt()
            let task = Task { await attempt.wait(for: primer) }
            task.cancel()
            await task.value
            #expect(attempt.state == .cancelled)
        }
    }

    @Test func browserAndBridgeUseOneMediaFreePrimerAndBridgeStopsOnCancellation() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let url = root.appending(path: "VPStudio/Services/Player/Engines/AVPlayerEngine.swift")
        let source = try String(contentsOf: url, encoding: .utf8)
        let prepareStart = try #require(source.range(of: "enum AVPlayerItemPreparation"))
        let prepareEnd = try #require(source.range(of: "struct AVPlayerEngine: PlayerEngine"))
        let prepare = source[prepareStart.lowerBound..<prepareEnd.lowerBound]
        #expect(prepare.contains("guard playbackMode == .apple else { return nil }"))
        #expect(prepare.contains("AVPlayerItem(asset: AVMutableComposition()"))

        let bridgeStart = try #require(prepare.range(of: "static func makeBridge("))
        let direct = prepare[..<bridgeStart.lowerBound]
        #expect(direct.contains("try await primer.waitUntilReady()"))
        let bridge = prepare[bridgeStart.upperBound...]
        let wait = try #require(bridge.range(of: "try await primer.waitUntilReady()"))
        let asset = try #require(bridge.range(of: "let asset = AVURLAsset(url: url)"))
        #expect(wait.lowerBound < asset.lowerBound)
        #expect(bridge.contains("onCancel: { session.stop() }"))
        #expect(!prepare.contains("await primer.value"))
    }

    private func until(_ predicate: () async -> Bool) async throws {
        let stop = ContinuousClock.now + .seconds(1)
        while ContinuousClock.now < stop {
            if await predicate() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(await predicate())
    }

    private final class Attempt {
        enum State { case idle, waiting, ready, cancelled }
        private(set) var state = State.idle

        @MainActor
        func wait(for primer: NativePlayerItemPrimer) async {
            state = .waiting
            do {
                try await primer.waitUntilReady()
                state = .ready
            } catch is CancellationError {
                state = .cancelled
            } catch {
                Issue.record("Unexpected primer error: \(error)")
            }
        }
    }

    private actor HeldInitializer {
        private(set) var starts = 0
        var started: Bool { starts > 0 }
        private(set) var finished = false
        private var released = false
        private var waiter: CheckedContinuation<Void, Never>?

        func run() async {
            starts += 1
            if !released { await withCheckedContinuation { waiter = $0 } }
            finished = true
        }

        func recordDuplicate() { starts += 1 }

        func release() {
            released = true
            waiter?.resume()
            waiter = nil
        }
    }
}
