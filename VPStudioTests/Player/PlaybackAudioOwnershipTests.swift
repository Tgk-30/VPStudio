import Foundation
import Testing
@testable import VPStudio

@Suite("Playback audio ownership")
struct PlaybackAudioOwnershipTests {
    @MainActor
    @Test func theLastStageWinsBeforeTheFirstQueueHop() async {
        var requests = SpatialStageRequests()
        var applied: [AudioSessionPlaybackPolicy] = []
        let expanded = requests.submit(.expanded) { applied.append($0) }
        let room = requests.submit(.immersive) { applied.append($0) }
        let returned = requests.submit(.expanded) { applied.append($0) }
        await expanded.value
        await room.value
        await returned.value
        #expect(applied == [.expanded])
        let reentry = requests.submit(.immersive) { applied.append($0) }
        await reentry.value
        #expect(applied == [.expanded, .immersive])
    }

    @Test func browserInitializationDoesNotActivateTheAudioSession() throws {
        let app = try source("VPStudio/App/VPStudioApp.swift")
        #expect(!app.contains("AudioSessionConfigurator."))
    }

    @Test func startupWaitsForAnAdmittedEngineAndRechecksOwnershipBeforeOpeningIt() throws {
        let player = try source("VPStudio/Views/Windows/Player/PlayerView.swift")
        let prepare = try #require(player.range(of: "private func preparePlayback("))
        let body = player[prepare.lowerBound...]
        let activation = try #require(body.range(of: "await AudioSessionConfigurator.activatePlaybackForStartup("))
        let finalizedRoute = try #require(body.range(of: "guard !orderedEngines.isEmpty else"))
        let oldSourceDrain = try #require(body.range(of: "await nativeMediaTeardownTask?.value"))
        let open = try #require(body.range(of: "switch kind {"))
        try #require(finalizedRoute.lowerBound < oldSourceDrain.lowerBound
            && oldSourceDrain.lowerBound < activation.lowerBound && activation.lowerBound < open.lowerBound)
        let beforeActivation = body[oldSourceDrain.upperBound..<activation.lowerBound]
        let afterActivation = body[activation.upperBound..<open.lowerBound]
        for section in [beforeActivation, afterActivation] {
            #expect(section.contains("activePreparationID: activePreparePlaybackID"))
            #expect(section.contains("acceptsPlayerLifecycleCallbacks, !Task.isCancelled"))
        }
        #expect(beforeActivation.contains("if !didActivateAudioSession"))
        #expect(afterActivation.contains("didActivateAudioSession = true"))
    }

    @Test func cancelledStartupDoesNotRunItsQueuedActivationOrBlockTheNextRequest() async {
        let queue = AudioSessionTransitionQueue()
        let first = HeldAudioTransition()
        let work = Task { await queue.perform { await first.hold() } }
        await first.waitUntilHeld()

        let enqueued = AsyncStream<Void>.makeStream()
        let obsolete = Task {
            await queue.submitSignaled(enqueued.continuation) {
                await first.record("obsolete")
            }
        }
        for await _ in enqueued.stream {}
        await queue.finishEnqueueTurn()
        obsolete.cancel()

        let nextEnqueued = AsyncStream<Void>.makeStream()
        let next = Task {
            await queue.submitSignaled(nextEnqueued.continuation) {
                await first.record("next")
            }
        }
        for await _ in nextEnqueued.stream {}
        await queue.finishEnqueueTurn()
        #expect(await first.events == ["first started"])
        await first.release()
        await work.value
        await obsolete.value
        await next.value
        #expect(await first.events == ["first started", "first finished", "next"])
    }

    private func source(_ relativePath: String) throws -> String {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(relativePath), encoding: .utf8)
    }
}

private extension AudioSessionTransitionQueue {
    func submitSignaled(_ signal: AsyncStream<Void>.Continuation,
                        _ operation: @escaping @Sendable () async -> Void) async {
        signal.finish()
        await perform(operation)
    }

    // Actor hop after the signal: the submission can already have suspended
    // behind the first activation, but it cannot have executed its operation.
    func finishEnqueueTurn() {}
}

private actor HeldAudioTransition {
    private(set) var events: [String] = []
    private var running: CheckedContinuation<Void, Never>?
    private var awaitingStart: CheckedContinuation<Void, Never>?

    func hold() async {
        await withCheckedContinuation { continuation in
            running = continuation
            events.append("first started")
            awaitingStart?.resume()
            awaitingStart = nil
        }
        events.append("first finished")
    }

    func waitUntilHeld() async {
        guard running == nil else { return }
        await withCheckedContinuation { awaitingStart = $0 }
    }

    func release() {
        running?.resume()
        running = nil
    }

    func record(_ event: String) { events.append(event) }
}
