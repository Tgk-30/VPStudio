import Foundation
import AVFoundation
#if os(visionOS)
import simd
#endif
import Testing
@testable import VPStudio

@Suite("Stale player window recovery")
@MainActor
struct RestoredPlayerRecoveryTests {
    @Test func mountedSceneKeepsItsLiveTransportAfterGlobalCloseFinishes() throws {
        let stream = Fixtures.stream().withRequestHeaders(["User-Agent": "VPStudio-QA"])
        let headers = try #require(stream.requestHeaders)
        let live = PlayerSessionRequest(stream: stream, mediaTitle: "Mounted", mediaId: "mounted")
        let opaque = try JSONDecoder().decode(PlayerSessionRequest.self, from: JSONEncoder().encode(live))
        #expect(opaque.isTransportRedactedRestoration)
        let scene = PlayerSceneSessionState(requestID: opaque.id, activeSession: live)

        let retained = try #require(scene.resolve(activeSession: nil))
        #expect(retained.id == live.id)
        #expect(retained.stream.streamURL == stream.streamURL)
        #expect(retained.stream.requestHeaders == headers)
        #expect(!retained.isTransportRedactedRestoration)
        let archived = try JSONSerialization.jsonObject(with: JSONEncoder().encode(retained)) as? [String: Any]
        #expect(archived?.keys.sorted() == ["id"])
    }

    @Test func sceneNeverBorrowsAnotherMovieOrPlaysTheRedactedRestorationValue() throws {
        let live = PlayerSessionRequest(stream: Fixtures.stream(), mediaTitle: "Live", mediaId: "live")
        let other = PlayerSessionRequest(stream: Fixtures.stream(), mediaTitle: "Other", mediaId: "other")
        let opaque = try JSONDecoder().decode(PlayerSessionRequest.self, from: JSONEncoder().encode(live))
        var stale = PlayerSceneSessionState(requestID: live.id, activeSession: opaque)
        stale.retain(other)
        #expect(stale.resolve(activeSession: nil) == nil)
        #expect(stale.resolve(activeSession: other) == nil)
        #expect(stale.resolve(activeSession: opaque) == nil)

        let mounted = PlayerSceneSessionState(requestID: live.id, activeSession: live)
        #expect(mounted.resolve(activeSession: other)?.id == live.id)
    }

    @Test func aLateMatchingSessionCanBeRetainedButANewerSessionCannotReplaceIt() {
        let live = PlayerSessionRequest(stream: Fixtures.stream(), mediaTitle: "Live", mediaId: "live")
        let other = PlayerSessionRequest(stream: Fixtures.stream(), mediaTitle: "Other", mediaId: "other")
        var scene = PlayerSceneSessionState(requestID: live.id, activeSession: nil)
        #expect(scene.resolve(activeSession: nil) == nil)
        scene.retain(live)
        scene.retain(nil)
        scene.retain(other)
        #expect(scene.resolve(activeSession: nil)?.id == live.id)
        #expect(scene.retainedSession?.mediaId == live.mediaId)
    }

    @Test func playerSceneRetainsItsResolvedViewOnlyInMemoryAndResetsForANewID() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
        let app = try String(contentsOf: root.appendingPathComponent("VPStudio/App/VPStudioApp.swift"), encoding: .utf8)
        #expect(app.contains("PlayerSessionWindowContent(request: request, activeSession: appState.activePlayerSession,"))
        #expect(app.contains("contentRevision: appState.playerSessionContentRevision"))
        #expect(app.contains(".id(request.id)"))
        // What the window shows (its resolved player kept in memory; another session's window
        // shows the ended page) is behavioural in PlayerSessionWindowContentTests
        // .aWindowKeepsItsResolvedPlayerAndAnotherSessionShowsTheEndedPage. The WindowGroup call
        // site and "nothing enters restoration storage" can't be mounted; they stay pinned.
        // Kept (restored after candidate 61's first run): a content revision re-retaining the newest
        // copy of the same session. The mounted player keeps its title as state, so the newest copy
        // is not visible in the window and PlayerSessionWindowContentTests cannot observe this line.
        // Kept: the resolved request lives only in view state (not observable from a mounted window).
        let start = try #require(app.range(of: "struct PlayerSessionWindowContent: View"))
        let scene = String(app[start.lowerBound...])
        #expect(scene.contains("@State private var sceneSession: PlayerSceneSessionState"))
        #expect(scene.contains(".onChange(of: contentRevision)"))
        #expect(!scene.contains("SceneStorage"))
        #expect(!scene.contains("AppStorage"))
    }

    @Test func normalNativeTeardownCannotTriggerStaleRecovery() {
        var events: [String] = []
        RestoredPlayerRecoveryPolicy.recover(hasActiveSession: false, isClosingSession: true,
            restoreBrowser: { events.append("restore") }, closeStaleWindow: { events.append("close") })
        #expect(events.isEmpty)
    }

    @Test func closingIdentityAndRecoverySuppressionHaveSeparateTeardownBoundaries() {
        let state = IsolatedAppState.make()
        let request = PlayerSessionRequest(stream: Fixtures.stream(), mediaTitle: "Closing", mediaId: "closing")
        state.beginEmbeddedPlayerSession(request)
        state.activeAVPlayer = AVPlayer()
        state.beginClosingPlayerSession(request.id)
        state.releasePlayerResources(clearSession: true, sessionID: request.id)
        #expect(state.activePlayerSession?.id == request.id)
        #expect(state.activeAVPlayer == nil)
        #expect(state.isPlayerSessionClosing(request.id))
        state.releaseClosingPlayerSessionIdentity(request.id)
        #expect(state.activePlayerSession == nil)
        #expect(state.isPlayerSessionClosing(request.id))
        state.finishClosingPlayerSession(request.id)
        #expect(state.activePlayerSession == nil)
        #expect(!state.isPlayerSessionClosing(request.id))
    }

    @Test func compatibilityCloseRetainsItsIdentityAcrossDeferredCleanup() {
        let state = IsolatedAppState.make()
        let request = PlayerSessionRequest(stream: Fixtures.stream(), mediaTitle: "Compatibility", mediaId: "compatibility")
        state.beginEmbeddedPlayerSession(request)
        #expect(state.activeAVPlayer == nil)

        state.beginClosingPlayerSession(request.id)
        // Explicit Close and onDisappear can both run cleanup while the scene
        // dismissal is pending. Neither may replace it with stale recovery.
        state.releasePlayerResources(clearSession: true, sessionID: request.id)
        state.releasePlayerResources(clearSession: true, sessionID: request.id)
        #expect(state.activePlayerSession?.id == request.id)
        #expect(state.isPlayerSessionClosing(request.id))
        var recovered = false
        RestoredPlayerRecoveryPolicy.recover(
            hasActiveSession: state.activePlayerSession != nil,
            isClosingSession: state.isPlayerSessionClosing(request.id),
            restoreBrowser: { recovered = true }, closeStaleWindow: { recovered = true })
        #expect(!recovered)

        state.finishClosingPlayerSession(request.id)
        #expect(state.activePlayerSession == nil)
        #expect(!state.isPlayerSessionClosing(request.id))
    }

    @Test func closeRegistersEveryOwnedEngineBeforeCallbacksAndDeferredTeardown() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
        let player = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        let start = try #require(player.range(of: "private func closePlayer(requiresImmediateClose:"))
        let end = try #require(player.range(of: "private func closePlayerForDataReset()", range: start.upperBound..<player.endIndex))
        let close = String(player[start.lowerBound..<end.lowerBound])
        let registration = try #require(close.range(of: "appState.beginClosingPlayerSession(sessionID)"))
        let callback = try #require(close.range(of: "onCloseRequested?()"))
        let nativeBranch = try #require(close.range(of: "if closesAfterNativeTeardown {"))
        let cleanup = try #require(close.range(of: "cleanupPlayback(clearSession: true)"))
        #expect(registration.lowerBound < callback.lowerBound)
        #expect(registration.lowerBound < nativeBranch.lowerBound)
        #expect(registration.lowerBound < cleanup.lowerBound)
        #expect(!close.contains("canMutateSharedPlayerState, closesAfterNativeTeardown"))
    }

    @Test func finishingAnOldClosingSessionDoesNotEndANewerMovie() {
        let state = IsolatedAppState.make()
        let old = UUID()
        state.beginClosingPlayerSession(old)
        let request = PlayerSessionRequest(stream: Fixtures.stream(), mediaTitle: "New", mediaId: "new")
        state.beginEmbeddedPlayerSession(request)
        state.finishClosingPlayerSession(old)
        #expect(state.activePlayerSession?.id == request.id)
        #expect(!state.isPlayerSessionClosing(old))
    }

    @Test func deadSessionRestoresTheBrowserBeforeClosingItsWindow() {
        var events: [String] = []
        RestoredPlayerRecoveryPolicy.recover(hasActiveSession: false,
            restoreBrowser: { events.append("restore") }, closeStaleWindow: { events.append("close") })
        #expect(events == ["restore", "close"])
    }

    @Test func staleWindowDoesNotInterruptANewerLiveSession() {
        var events: [String] = []
        RestoredPlayerRecoveryPolicy.recover(hasActiveSession: true,
            restoreBrowser: { events.append("restore") }, closeStaleWindow: { events.append("close") })
        #expect(events == ["close"])
    }

    @Test func visibleBrowserWindowsAreRegisteredIndividually() {
        let state = IsolatedAppState.make()
        let first = UUID(), second = UUID()
        state.markMainWindowDidReappearForPlayer(windowID: first)
        state.markMainWindowDidReappearForPlayer(windowID: second)
        state.markMainWindowDidReappearForPlayer(windowID: first)
        #expect(state.visibleMainWindowIDs.count == 2)
        state.markMainWindowDidDisappearForPlayer(windowID: first)
        #expect(state.visibleMainWindowIDs == [second])
        state.markMainWindowDidDisappearForPlayer(windowID: second)
        #expect(state.visibleMainWindowIDs.isEmpty)
    }

    @Test func qaSampleAutoPlayIsConsumedAcrossBrowserWindowRecreation() {
        let state = IsolatedAppState.make()
        #expect(state.claimQASamplePlayerLaunch())
        #expect(!state.claimQASamplePlayerLaunch())
        state.markMainWindowDidReappearForPlayer(windowID: UUID())
        #expect(!state.claimQASamplePlayerLaunch())
    }

    @Test func qaDownloadActionIsConsumedAcrossBrowserWindowRecreation() {
        let state = IsolatedAppState.make()
        #expect(state.claimQADownloadAction())
        #expect(!state.claimQADownloadAction())
        state.markMainWindowDidReappearForPlayer(windowID: UUID())
        #expect(!state.claimQADownloadAction())
        #expect(state.claimQASamplePlayerLaunch())
    }

    @Test func simulatorSentinelsAndUntrackedPosesCannotPutTheScreenOnTheFloor() {
        #if os(visionOS)
        var pose = matrix_identity_float4x4
        #expect(!HeadTracker.acceptsDevicePose(isTracked: false, transform: pose))
        #if targetEnvironment(simulator)
        #expect(!HeadTracker.acceptsDevicePose(isTracked: true, transform: pose))
        #endif
        pose.columns.3.y = 1.55
        #expect(HeadTracker.acceptsDevicePose(isTracked: true, transform: pose))
        pose.columns.3.x = .nan
        #expect(!HeadTracker.acceptsDevicePose(isTracked: true, transform: pose))
        #endif
    }

    @Test func playerScenesDoNotRestoreAndEveryMissingSessionHasAnEscapeRoute() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
        let app = try String(contentsOf: root.appendingPathComponent("VPStudio/App/VPStudioApp.swift"), encoding: .utf8)
        let recovery = try String(contentsOf: root.appendingPathComponent("VPStudio/App/RestoredPlayerUnavailableView.swift"), encoding: .utf8)
        #expect(app.contains(".restorationBehavior(.disabled)"))
        #expect(app.contains("RestoredPlayerUnavailableView(request: nil)"))
        #expect(recovery.contains("Button(\"Return to Library\")"))
        #expect(recovery.contains("openWindow(id: \"main\")"))
        #expect(recovery.contains("appState.clearMainWindowSuppressionForPlayer()"))
        #expect(recovery.contains("guard recoveryTask == nil else { return }"))
        #expect(recovery.contains(".disabled(recoveryTask != nil)"))
        #expect(!recovery.contains("For your privacy"))
    }
}
