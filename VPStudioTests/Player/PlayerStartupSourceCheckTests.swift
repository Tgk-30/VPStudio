import SwiftUI
import Testing
@testable import VPStudio

@Suite("Cancellable startup source check")
@MainActor
struct PlayerStartupSourceCheckTests {
    @Test func staleStartupActionsAndDuplicateChecksDoNotOwnRecovery() {
        let scope = PlayerStartupRecoveryScope(sourceID: "failed", episodeID: "s2e4",
            sourceRevision: UUID(), dataGeneration: 0)
        var gate = PlayerStartupRecoveryGate()
        #expect(gate.admitsAction(from: scope, in: scope))
        #expect(!gate.admitsAction(from: nil, in: nil))
        let id = UUID()
        let started = gate.begin(id, in: scope)
        let duplicate = gate.begin(UUID(), in: scope)
        #expect(started)
        #expect(!duplicate)
        #expect(!gate.admitsAction(from: scope, in: scope))
        #expect(gate.owns(id, in: scope) && !gate.owns(id, in: nil))
        let unrelated = gate.retire(UUID())
        #expect(unrelated == nil)
        let changed = PlayerStartupRecoveryScope(sourceID: scope.sourceID, episodeID: scope.episodeID,
            sourceRevision: UUID(), dataGeneration: 0)
        #expect(!gate.owns(id, in: changed))
        #expect(gate.admitsAction(from: changed, in: changed))
        let retired = gate.retire(id)
        #expect(retired?.scope == scope)
        #expect(!gate.admitsAction(from: scope, in: changed))
        #expect(gate.admitsAction(from: changed, in: changed))
    }

    @Test(arguments: ["cancel", "retry", "episode", "reset"])
    func aHeldRealNextSourceDecisionCannotPublishForANewerFailure(change: String) async throws {
        let failed = stream("original")
        let alternative = stream("ready-alternate")
        let initial = PlayerStartupRecoveryScope(sourceID: failed.id, episodeID: "s2e4",
            sourceRevision: UUID(), dataGeneration: 0)
        var scope = initial
        var gate = PlayerStartupRecoveryGate()
        let oldID = UUID()
        let replacementID = UUID()
        let started = gate.begin(oldID, in: scope)
        try #require(started)
        let held = ModeRead()
        let old = Task {
            try await PlayerSourceChoicePolicy.recoverySelection(after: failed.id, excluding: { _ in [] },
                scope: .standard, isCurrent: { gate.owns(oldID, in: scope) },
                currentQueue: { [failed, alternative] }, readMode: { await held.wait() })
        }
        defer { Task { await held.release() } }
        let deadline = ContinuousClock.now + .seconds(2)
        while await !held.isWaiting, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(await held.isWaiting)
        let duplicate = gate.begin(replacementID, in: scope)
        #expect(!duplicate)
        switch change {
        case "cancel":
            let cancelled = gate.retire(oldID)
            #expect(cancelled?.id == oldID)
        default:
            scope = .init(sourceID: failed.id, episodeID: change == "episode" ? "s2e5" : initial.episodeID,
                sourceRevision: change == "retry" ? UUID() : initial.sourceRevision, dataGeneration: change == "reset" ? 1 : 0)
            #expect(!gate.owns(oldID, in: scope))
            gate.retire()
        }
        let replacement = gate.begin(replacementID, in: scope)
        #expect(replacement)
        await held.release()
        let retired = try await old.value
        #expect(retired.selection == .obsolete)
        let lateRetirement = gate.retire(oldID)
        #expect(lateRetirement == nil)
        let current = try await PlayerSourceChoicePolicy.recoverySelection(after: failed.id, excluding: { _ in [] },
            scope: .standard, isCurrent: { gate.owns(replacementID, in: scope) },
            currentQueue: { [failed, alternative] }, readMode: { .apple })
        #expect(current.selection == .switchTo(alternative))
        let finished = gate.retire(replacementID)
        #expect(finished?.id == replacementID)
        #expect(gate.admitsAction(from: scope, in: scope))
    }

    @Test func thePlayerRetiresTheCheckAtSourceCommitAndCancelsItAtTeardown() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appending(path: "VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        let start = try #require(source.range(of: "private func requestPlayerSourceSelection("))
        let end = try #require(source.range(of: "private func checkDownloadedSourcePosition(", range: start.upperBound..<source.endIndex))
        let next = source[start.lowerBound..<end.lowerBound]
        #expect(next.contains("startupRecoveryGate.begin(requestID, in: scope, roomRevision: recoveryRoom?.roomRevision)"))
        #expect(next.contains("startupRecoveryGate.owns(requestID, in: startupFailureActionScope,"))
        #expect(next.contains("defer { finishStartupNextSourceCheck(requestID) }"))
        #expect(next.contains("if cancelling { startupNextSourceTask?.cancel() }"))
        let complete = try #require(next.range(of: "finishStartupNextSourceCheck(requestID)\n                keepControlsVisible"))
        let commit = try #require(next.range(of: "switchToStream(live, confirmedPlaybackMode: confirmedMode"))
        #expect(complete.lowerBound < commit.lowerBound)
        for function in ["resetTransientPlayerUIForClose", "startPlaybackPreparation", "cleanupPlayback"] {
            let marker = try #require(source.range(of: "private func \(function)("))
            #expect(source[marker.upperBound...].prefix(2_500).contains("finishStartupNextSourceCheck(cancelling: true)"))
        }
        #expect(source.contains("startupRecoveryGate.admitsAction(from: failureScope, in: startupFailureActionScope)"))
    }

    #if os(visionOS)
    @Test func roomRecoveryOnlyOffersCurrentActionsAndCannotCancelANewerCheck() {
        let failure = PlayerStartupRecoveryScope(sourceID: "failed", episodeID: "s2e4",
            sourceRevision: UUID(), dataGeneration: 0)
        let owner = ImmersiveStartupRecovery.Owner(failure: failure, roomRevision: 10)
        let otherVisit = ImmersiveStartupRecovery.Owner(failure: failure, roomRevision: 11)
        let firstID = UUID()
        let nextID = UUID()
        func recovery(owner: ImmersiveStartupRecovery.Owner, canCheck: Bool, canRetry: Bool, id: UUID? = nil)
            -> ImmersiveStartupRecovery {
            .init(owner: owner, title: "Can’t play this copy", message: "The copy is unavailable.",
                  canCheckNextSource: canCheck, canRetry: canRetry, checkingID: id)
        }
        let noCopy = recovery(owner: owner, canCheck: false, canRetry: false)
        #expect(!noCopy.admits(noCopy.request(.nextSource)))
        #expect(!noCopy.admits(noCopy.request(.retry)))
        #expect(noCopy.admits(noCopy.request(.exitRoom)))
        let waiting = recovery(owner: owner, canCheck: true, canRetry: true, id: firstID)
        #expect(!waiting.admits(waiting.request(.nextSource)))
        #expect(!waiting.admits(waiting.request(.retry)))
        #expect(waiting.admits(waiting.request(.cancelCheck(firstID))))
        #expect(waiting.admits(waiting.request(.exitRoom)))
        let replacement = recovery(owner: owner, canCheck: true, canRetry: true, id: nextID)
        #expect(!replacement.admits(waiting.request(.cancelCheck(firstID))))
        #expect(replacement.admits(replacement.request(.cancelCheck(nextID))))
        let reopened = recovery(owner: otherVisit, canCheck: true, canRetry: true)
        for action: ImmersiveStartupRecovery.Action in [.nextSource, .retry, .cancelCheck(firstID), .exitRoom] {
            #expect(!reopened.admits(waiting.request(action)))
        }
        #expect(reopened.admits(reopened.request(.nextSource)))
        #expect(reopened.admits(reopened.request(.retry)))
    }

    @Test(arguments: [true, false])
    func roomDepartureRetiresOnlyTheRoomOwnedCheck(initiatedInRoom: Bool) async throws {
        let failed = stream("original")
        let alternative = stream("ready-alternate")
        let scope = PlayerStartupRecoveryScope(sourceID: failed.id, episodeID: "s2e4",
            sourceRevision: UUID(), dataGeneration: 0)
        var revision: UInt64? = 10
        var gate = PlayerStartupRecoveryGate()
        let id = UUID()
        let started = gate.begin(id, in: scope, roomRevision: initiatedInRoom ? revision : nil)
        try #require(started)
        let held = ModeRead()
        let selection = Task {
            try await PlayerSourceChoicePolicy.recoverySelection(after: failed.id, excluding: { _ in [] },
                scope: .standard, isCurrent: { gate.owns(id, in: scope, currentRoomRevision: revision) },
                currentQueue: { [failed, alternative] }, readMode: { await held.wait() })
        }
        defer { Task { await held.release() } }
        let deadline = ContinuousClock.now + .seconds(2)
        while await !held.isWaiting, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(await held.isWaiting)
        revision = nil
        #expect(gate.owns(id, in: scope, currentRoomRevision: revision) == !initiatedInRoom)
        revision = 11
        await held.release()
        let result = try await selection.value
        #expect(result.selection == (initiatedInRoom ? .obsolete : .switchTo(alternative)))
    }

    @Test func roomRecoveryReusesTheWindowTransactionWithoutTakingOverNativeControls() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let player = try String(contentsOf: root.appending(path: "VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        let attachment = try String(contentsOf: root.appending(path: "VPStudio/Views/Immersive/ImmersivePlayerControlsView.swift"), encoding: .utf8)
        let engine = try String(contentsOf: root.appending(path: "VPStudio/Services/Player/State/VPPlayerEngine.swift"), encoding: .utf8)
        #expect(player.contains("canCheckNextSource: !startupResumeCheckpointUnavailable && hasNextStream"))
        #expect(player.contains("!nativeApplePlayer.isPresented, !nativeApplePlayer.isTransitioning"))
        #expect(player.contains("guard immersiveStartupRecovery?.admits(request) == true"))
        #expect(player.contains("requestPlayerSourceSelection(nil, recoveryRoom: request.owner)"))
        #expect(player.contains("roomStartupRecoveryFeedback = (recoveryRoom, message)"))
        #expect(engine.contains("immersiveStartupRecovery = nil"))
        #expect(!attachment.contains("Try Next Stream"))
    }

    @Test(arguments: ["checking", "refused", "ready"], [false, true])
    func detachedRoomRecoveryKeepsTheExitWithinReach(state: String, largest: Bool) throws {
        let scope = PlayerStartupRecoveryScope(sourceID: "failed", episodeID: "s2e4",
            sourceRevision: UUID(), dataGeneration: 0)
        let recovery = ImmersiveStartupRecovery(owner: .init(failure: scope, roomRevision: 10),
            title: "Can’t play this copy",
            message: state == "refused" ? "No other copy is ready for AVPlayer." : "The connection was interrupted.",
            canCheckNextSource: state != "refused", canRetry: state != "refused",
            checkingID: state == "checking" ? UUID() : nil)
        let view = ImmersiveStartupRecoveryCard(recovery: recovery) { _ in
            Issue.record("Detached rendering must not invoke recovery")
        }
        .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
        .environment(\.colorScheme, .dark)
        .frame(width: 520)
        let measured = try #require(ImageRenderer(content: view).uiImage?.size)
        #expect(measured.height <= 438)
        let viewport = view.frame(width: 540, height: 452)
            .background(Color(red: 0.045, green: 0.065, blue: 0.08)).clipped()
        let image = try #require(ImageRenderer(content: viewport).uiImage)
        #expect(image.size == CGSize(width: 540, height: 452))
        if let out = ProcessInfo.processInfo.environment["VPSTUDIO_SOURCE_CHECK_RENDER"] {
            try #require(image.pngData()).write(to: URL(fileURLWithPath: out)
                .appendingPathComponent("room-\(state)-\(largest ? "largest" : "standard").png"))
        }
    }

    @Test func theRoomAttachmentShowsFailureWithTransportHiddenAndRetiresItWithTheSource() throws {
        let engine = VPPlayerEngine()
        func render(visible: Bool = false) throws -> UIImage {
            let attachment = ImmersiveControlsAttachmentContent(isVisible: visible, allowsContextualControls: true)
                .environment(engine).background(.black)
            return try #require(ImageRenderer(content: attachment).uiImage)
        }
        let hidden = try render()
        let shown = try render(visible: true)
        #expect(hidden.size == shown.size)
        #expect(hidden.pngData() != shown.pngData())
        engine.immersiveStartupRecovery = .init(owner: .init(
            failure: .init(sourceID: "failed", episodeID: "s2e4", sourceRevision: UUID(), dataGeneration: 0),
            roomRevision: 10), title: "Can’t play this copy", message: "The connection was interrupted.",
            canCheckNextSource: true, canRetry: true, checkingID: nil)
        let failure = try render()
        #expect(failure.size.height > 60)
        #expect(failure.pngData() != hidden.pngData())
        #expect(try render(visible: true).pngData() == failure.pngData())
        engine.invalidateImmersiveTimeline()
        #expect(engine.immersiveStartupRecovery == nil)
        #expect(try render().pngData() == hidden.pngData())
    }

    @Test(arguments: [false, true])
    func checkingCardKeepsCancelAndCloseVisibleWithoutInvokingThem(largest: Bool) throws {
        let noop: () -> Void = { Issue.record("Rendering must not change source or close the player") }
        let width: CGFloat = largest ? 480 : 640
        let view = PlayerStartupStateOverlayView(playbackState: .failed, title: "Can’t play this copy",
            message: "Choose another source.", hasPlayedOnce: false, hasNextStream: true, onRetry: noop,
            onTryNextStream: noop, onClose: noop, refusedMode: .apple, onCancelSourceCheck: noop)
            .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
            .environment(\.colorScheme, .dark)
        let sizing = ImageRenderer(content: view)
        sizing.proposedSize = .init(width: width, height: 360)
        let size = try #require(sizing.uiImage?.size)
        #expect(size.width <= width && size.height <= 360)
        let stage = view.frame(width: width, height: 360)
            .background(Color(red: 0.045, green: 0.065, blue: 0.08)).clipped()
        let image = try #require(ImageRenderer(content: stage).uiImage)
        #expect(image.size == CGSize(width: width, height: 360))
        if let out = ProcessInfo.processInfo.environment["VPSTUDIO_SOURCE_CHECK_RENDER"] {
            try #require(image.pngData()).write(to: URL(fileURLWithPath: out)
                .appendingPathComponent(largest ? "largest.png" : "standard.png"))
        }
    }
    #endif

    private func stream(_ name: String) -> StreamInfo {
        .init(streamURL: URL(string: "https://cdn.example.com/\(name).mp4")!, quality: .hd1080p, codec: .h264,
            audio: .aac, source: .webDL, hdr: .sdr, fileName: "\(name).mp4", sizeBytes: nil, debridService: "torbox")
    }

    private actor ModeRead {
        var continuation: CheckedContinuation<PlayerPlaybackMode, Never>?
        var isWaiting: Bool { continuation != nil }

        func wait() async -> PlayerPlaybackMode { await withCheckedContinuation { continuation = $0 } }
        func release() {
            let waiting = continuation
            continuation = nil
            waiting?.resume(returning: .apple)
        }
    }
}
