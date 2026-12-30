import Foundation
import Testing
@testable import VPStudio

@MainActor @Suite("Staged Expanded source changes")
struct NativeExpandedSourcePreparationTests {
    @Test(arguments: ["normal-progress", "app-seek", "native-jump", "still-seeking", "unconfirmed", "replaced-item"])
    func aPlayingVersionCheckCannotOverrunANewerPositionIntent(_ scenario: String) async {
        typealias Preparation = NativeExpandedSourcePreparation
        let held = ReadinessHold()
        let original = NSObject(), replacement = NSObject()
        let foreground = UUID(), jump = UUID()
        var position = 40.0
        var active = "original"
        var discarded: [String] = []
        #if !VPSTUDIO_EXPANDED_CHOICE_POSITION_BASELINE
        func proof() -> Preparation.SelectionPosition {
            .init(itemID: ObjectIdentifier(original), foregroundRevision: foreground, nativeJumpRevision: jump, readiness: .settled)
        }
        let selected = proof()
        var current = selected
        #endif
        func handoff() -> PlayerSourceSwitchHandoff {
            .init(destinationStreamID: "alternate", episodeID: nil, position: position, requestsPlayback: true)
        }
        let start = Preparation.SourceStart(handoff())
        let check = Task {
            do {
                try await Preparation.replace(ownsSelection: { true }, prepare: {
                    await held.waitForRelease()
                    return "alternate"
                }, commit: { resource in
                    #if !VPSTUDIO_EXPANDED_CHOICE_POSITION_BASELINE
                    try selected.validate(current: current)
                    #endif
                    try start.validate(current: handoff())
                    active = resource
                }, discard: { discarded.append($0) })
                return nil as Preparation.Failure?
            } catch let failure as Preparation.Failure {
                return failure
            } catch {
                Issue.record("Unexpected source check error: \(error)")
                return nil
            }
        }
        await held.waitUntilChecking()
        position = scenario == "normal-progress" ? 42.5 : 85.0
        #if !VPSTUDIO_EXPANDED_CHOICE_POSITION_BASELINE
        current = .init(itemID: ObjectIdentifier(scenario == "replaced-item" ? replacement : original),
            foregroundRevision: scenario == "app-seek" ? UUID() : foreground,
            nativeJumpRevision: scenario == "native-jump" ? UUID() : jump,
            readiness: scenario == "still-seeking" ? .seeking : scenario == "unconfirmed" ? .unconfirmed : .settled)
        #endif
        held.release()
        let failure = await check.value
        #expect(active == (scenario == "normal-progress" ? "alternate" : "original"))
        #expect(discarded == (scenario == "normal-progress" ? [] : ["alternate"]))
        #if VPSTUDIO_EXPANDED_CHOICE_POSITION_BASELINE
        #expect(failure == (scenario == "normal-progress" ? nil : .sourcePositionChanged))
        #else
        let expected: Preparation.Failure? = switch scenario {
        case "normal-progress": nil
        case "still-seeking", "unconfirmed": .positionUnconfirmed
        default: .sourcePositionChanged
        }
        #expect(failure == expected)
        #endif
    }

    #if !VPSTUDIO_EXPANDED_CHOICE_POSITION_BASELINE
    @Test func anUnconfirmedSelectionCannotBecomeValidWhenAResolverReturnsLate() throws {
        typealias Preparation = NativeExpandedSourcePreparation
        let item = NSObject(), revision = UUID(), jump = UUID()
        let waiting = Preparation.SelectionPosition(itemID: ObjectIdentifier(item), foregroundRevision: revision,
            nativeJumpRevision: jump, readiness: .seeking)
        let ready = Preparation.SelectionPosition(itemID: ObjectIdentifier(item), foregroundRevision: revision,
            nativeJumpRevision: jump, readiness: .settled)
        let missing = Preparation.SelectionPosition(itemID: nil, foregroundRevision: revision,
            nativeJumpRevision: jump, readiness: .settled)
        #expect(throws: Preparation.Failure.positionUnconfirmed) { try waiting.requireConfirmed() }
        #expect(throws: Preparation.Failure.positionUnconfirmed) { try missing.requireConfirmed() }
        #expect(throws: Preparation.Failure.positionUnconfirmed) { try waiting.validate(current: ready) }
        try ready.validate(current: ready)
    }
    #endif

    @Test func aRejectedCandidateDoesNotReplaceTheCurrentSource() async {
        var current = "working"
        var discarded: [String] = []
        await #expect(throws: NativeExpandedSourcePreparation.Failure.unavailable) {
            try await NativeExpandedSourcePreparation.replace(ownsSelection: { true }, prepare: {
                throw NativeExpandedSourcePreparation.Failure.unavailable
            }, commit: { (resource: String) in current = resource }, discard: { discarded.append($0) })
        }
        #expect(current == "working" && discarded.isEmpty)
    }

    @Test(arguments: ["cancel", "new-panel", "collapse"])
    func aLatePreparedResourceIsDiscardedWithoutChangingPlayback(reason: String) async {
        let hold = ReadinessHold()
        var ownsChoice = true
        var current = "working"
        var discarded: [String] = []
        let pending = Task {
            do {
                try await NativeExpandedSourcePreparation.replace(ownsSelection: { ownsChoice }, prepare: {
                    await hold.waitForRelease()
                    return "late"
                }, commit: { current = $0 }, discard: { discarded.append($0) })
                return false
            } catch is CancellationError {
                return true
            } catch { return false }
        }
        await hold.waitUntilChecking()
        #expect(current == "working" && discarded.isEmpty)
        if reason == "cancel" { pending.cancel() }
        else { ownsChoice = false }
        hold.release()
        #expect(await pending.value)
        #expect(current == "working" && discarded == ["late"])
    }

    @Test func commitChecksTheLivePositionAndDiscardsTheShorterCopy() async {
        let hold = ReadinessHold()
        var playhead = 20.0
        var current = "working"
        var discarded: [String] = []
        let pending = Task {
            do {
                try await NativeExpandedSourcePreparation.replace(ownsSelection: { true }, prepare: {
                    await hold.waitForRelease()
                    return "short copy"
                }, commit: { resource in
                    try PlayerSourcePositionMismatch.validate(playhead, duration: 24)
                    current = resource
                }, discard: { discarded.append($0) })
                return nil as PlayerSourcePositionMismatch?
            } catch {
                return error as? PlayerSourcePositionMismatch
            }
        }
        await hold.waitUntilChecking()
        playhead = 28
        hold.release()
        #expect(await pending.value == .init(requested: 28, duration: 24))
        #expect(current == "working" && discarded == ["short copy"])
    }

    @Test func theSameCheckedResourceCommitsOnce() async throws {
        var prepared = 0
        var consumed: [UUID] = []
        let resource = UUID()
        try await NativeExpandedSourcePreparation.replace(ownsSelection: { true }, prepare: {
            prepared += 1
            return resource
        }, commit: { consumed.append($0) }, discard: { _ in Issue.record("Discarded accepted resource") })
        #expect(prepared == 1 && consumed == [resource])
    }

    @Test(arguments: ["paused", "rounded", "paused-at-zero", "zero-to-positive", "scrubbed", "resumed",
                      "moving", "paused-while-checking", "candidate-lost-landing"])
    func pausedVersionChangeChecksBothClocksBeforeRetiringThePlayingSource(scenario: String) async {
        typealias Preparation = NativeExpandedSourcePreparation
        let hold = ReadinessHold()
        var playhead = ["paused-at-zero", "zero-to-positive"].contains(scenario) ? 0.0 : 425.321
        var requestsPlayback = ["moving", "paused-while-checking"].contains(scenario)
        func handoff() -> PlayerSourceSwitchHandoff {
            .init(destinationStreamID: "alternate", episodeID: "episode", position: playhead,
                  requestsPlayback: requestsPlayback)
        }
        let start = Preparation.SourceStart(handoff())
        var detachedClock = 0.0
        var seekTargets: [TimeInterval] = []
        var consumedStart: PlayerSourceSwitchHandoff?
        var discarded: [String] = []
        let check = Task { () -> Preparation.Failure? in
            do {
                try await Preparation.replace(ownsSelection: { true }, prepare: {
                    if let target = start.pausedPosition, target > 0 {
                        try await Preparation.checkResumeLanding(at: target, waitForSeek: {
                            seekTargets.append(target)
                            detachedClock = (target * 600).rounded() / 600
                            return .completed
                        }, pausedTime: { detachedClock })
                    }
                    await hold.waitForRelease()
                    return "alternate"
                }, commit: { _ in
                    let latest = handoff()
                    try start.validate(current: latest)
                    if let target = start.pausedPosition, target > 0 {
                        try Preparation.validateResumeLanding(at: target, pausedTime: detachedClock)
                    }
                    consumedStart = latest
                }, discard: { discarded.append($0) })
                return nil
            } catch let failure as Preparation.Failure {
                return failure
            } catch {
                Issue.record("Unexpected staged-source error: \(error)")
                return nil
            }
        }
        await hold.waitUntilChecking()
        #expect(consumedStart == nil && discarded.isEmpty)
        #expect(seekTargets == (start.pausedPosition == 425.321 ? [425.321] : []))
        switch scenario {
        case "rounded": playhead = (playhead * 600).rounded() / 600
        case "zero-to-positive": playhead = 0.001
        case "scrubbed", "moving": playhead += 30
        case "resumed", "paused-while-checking": requestsPlayback.toggle()
        case "candidate-lost-landing": detachedClock = 0
        default: break
        }
        hold.release()
        let failure = await check.value
        let expected: Preparation.Failure? = switch scenario {
        case "scrubbed", "resumed", "paused-while-checking", "zero-to-positive": .sourcePositionChanged
        case "candidate-lost-landing": .resumeUnavailable
        default: nil
        }
        #expect(failure == expected)
        #expect(consumedStart == (expected == nil ? handoff() : nil))
        #expect(discarded == (expected == nil ? [] : ["alternate"]))
    }

    @Test(arguments: ["stale-bookmark", "cancel", "collapse", "pause-autoplay"])
    func finalEpisodeChecksCanStillRejectANativeReadyResource(reason: String) async {
        let hold = ReadinessHold()
        var ownsPlayback = true
        var currentEpisode = 7
        var released: [Int] = []
        let check = Task {
            do {
                try await NativeExpandedSourcePreparation.replace(ownsSelection: { ownsPlayback },
                    prepare: { 8 }, revalidate: { _ in
                        await hold.waitForRelease()
                        if reason == "stale-bookmark" { throw ContinueWatchingResumeError.checkpointChanged }
                    }, commit: { currentEpisode = $0 }, discard: { released.append($0) })
                return false
            } catch { return true }
        }
        await hold.waitUntilChecking()
        #expect(currentEpisode == 7 && released.isEmpty)
        if reason == "cancel" { check.cancel() }
        if reason == "collapse" || reason == "pause-autoplay" { ownsPlayback = false }
        hold.release()
        #expect(await check.value)
        #expect(currentEpisode == 7 && released == [8])
    }

    @Test(arguments: ["exact", "rounded", "zero", "wrong-frame", "item-replaced", "interrupted", "timed-out", "invalid"])
    func episodeResumeRequiresSeekAcknowledgementAndARealPausedLanding(scenario: String) async throws {
        let target = 425.321
        let seek = AVPlayerSeekRequest(validTarget: scenario != "invalid") { finish in
            if scenario != "timed-out" { finish(scenario != "interrupted") }
        }
        let clock: TimeInterval? = switch scenario {
        case "rounded": (target * 600).rounded() / 600
        case "zero": 0
        case "wrong-frame": target - 1.0 / 24
        case "item-replaced": nil
        default: target
        }
        let check = {
            try await NativeExpandedSourcePreparation.checkResumeLanding(at: target, waitForSeek: {
                await seek.wait(timeout: .zero)
            }, pausedTime: { clock })
        }
        switch scenario {
        case "exact", "rounded": try await check()
        case "timed-out":
            await #expect(throws: NativeExpandedSourcePreparation.Failure.timedOut, performing: check)
        default:
            await #expect(throws: NativeExpandedSourcePreparation.Failure.resumeUnavailable, performing: check)
        }
    }

    @Test func aCancelledSeekDoesNotInspectTheClockOrUseALateAcknowledgement() async {
        let hold = ReadinessHold()
        let task = Task {
            do {
                try await NativeExpandedSourcePreparation.checkResumeLanding(at: 425, waitForSeek: {
                    await hold.waitForRelease()
                    return .completed
                }, pausedTime: {
                    Issue.record("Read a late landing after cancellation")
                    return 425
                })
                return false
            } catch is CancellationError { return true }
              catch { return false }
        }
        await hold.waitUntilChecking()
        task.cancel()
        hold.release()
        #expect(await task.value)
    }

    @Test(arguments: [false, true])
    func rechecksTheDetachedLandingAtAdoption(afterClockReset: Bool) async {
        var currentEpisode = 7
        var consumedOrReleased: [Int] = []
        var candidateClock = 425.0
        let preparation = {
            try await NativeExpandedSourcePreparation.replace(ownsSelection: { true }, prepare: {
                try await NativeExpandedSourcePreparation.checkResumeLanding(at: 425,
                    waitForSeek: { .completed }, pausedTime: { candidateClock })
                return 8
            }, revalidate: { _ in
                if afterClockReset { candidateClock = 0 }
            }, commit: {
                try NativeExpandedSourcePreparation.validateResumeLanding(at: 425, pausedTime: candidateClock)
                currentEpisode = $0
                consumedOrReleased.append($0)
            }, discard: { consumedOrReleased.append($0) })
        }
        if afterClockReset {
            await #expect(throws: NativeExpandedSourcePreparation.Failure.resumeUnavailable, performing: preparation)
        } else {
            await #expect(throws: Never.self, performing: preparation)
        }
        #expect(currentEpisode == (afterClockReset ? 7 : 8))
        #expect(consumedOrReleased == [8])
    }
}

@MainActor
private final class ReadinessHold {
    private var releaseWaiter: CheckedContinuation<Void, Never>?
    private var checkingWaiter: CheckedContinuation<Void, Never>?

    func waitForRelease() async {
        await withCheckedContinuation {
            releaseWaiter = $0
            checkingWaiter?.resume()
            checkingWaiter = nil
        }
    }

    func waitUntilChecking() async {
        if releaseWaiter == nil { await withCheckedContinuation { checkingWaiter = $0 } }
    }

    func release() {
        releaseWaiter?.resume()
        releaseWaiter = nil
    }
}
