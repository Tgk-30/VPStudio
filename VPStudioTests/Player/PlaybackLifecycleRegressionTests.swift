import Foundation
import AVFoundation
import CoreMedia
import SwiftUI
import Testing
@testable import VPStudio

@Suite("Playback lifecycle regressions")
@MainActor
struct PlaybackLifecycleRegressionTests {
    #if DEBUG && targetEnvironment(simulator)
    @Test func coldResumePauseHarnessWaitsForDecodedPlaybackAndDoesNotSeek() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        let start = try #require(source.range(of: "ProcessInfo.processInfo.environment[\"VPSTUDIO_QA_PLAYER_PAUSE_AFTER_FIRST_FRAME\"]"))
        let end = try #require(source.range(of: "QA paused decoded startup rejected: no decoded playback", range: start.upperBound..<source.endIndex))
        let body = source[start.lowerBound..<end.lowerBound]
        #expect(body.contains("hasPlayedOnce"))
        #expect(body.contains("player.renderedVideoFrameTime != nil"))
        #expect(body.contains("acceptsPlayerLifecycleCallbacks"))
        #expect(body.contains("pausePlaybackFromUser()"))
        #expect(body.contains("for _ in 0..<400"))
        #expect(!body.contains("seek("))
    }

    @Test func loopbackMediaRequiresTheExplicitOwnedFixtureAndDoesNotRelaxPublicURLs() {
        let url = "http://127.0.0.1:51234/native"
        #expect(QARuntimeOptions.publicMediaURL(from: url) == nil)
        #expect(QARuntimeOptions.sampleURLs(from: .init(["VPSTUDIO_QA_SAMPLE_URL": url])).isEmpty)
        let flags = ["VPSTUDIO_QA_FUNCTIONAL_FIXTURE": "1", "VPSTUDIO_QA_LOCAL_HTTP_MEDIA": "1", "VPSTUDIO_QA_SAMPLE_URL": url]
        #expect(QARuntimeOptions.sampleURLs(from: .init(flags)).first?.absoluteString == url)
        for invalid in ["http://127.0.0.1:51234/private", "http://127.0.0.1:51234/native?secret=value", "http://169.254.169.254:51234/native"] {
            var bad = flags
            bad["VPSTUDIO_QA_SAMPLE_URL"] = invalid
            #expect(QARuntimeOptions.sampleURLs(from: .init(bad)).isEmpty)
        }
    }
    #endif

    @Test func pausedFrameRefreshWaitsForADecodedFrameWithoutPlaying() async {
        var reads = 0
        var sleeps = 0
        let refreshed = await KSPlayerPausedFrameWaiter.refresh(isCurrent: { true }, hasNewFrame: { reads == 3 },
            requestFrame: { reads += 1 }, sleep: { sleeps += 1 })
        #expect(refreshed)
        #expect(reads == 3)
        #expect(sleeps == 2)
    }

    @Test func pausedSeekKeepsRequestingTheFrameThroughALegitimateSlowMediaRead() async {
        var reads = 0
        // 240 polls model the controlled 12-second delayed range response that left the
        // old picture forever with the former 120-poll budget. No wall-clock wait in tests.
        let refreshed = await KSPlayerPausedFrameWaiter.refresh(isCurrent: { true }, hasNewFrame: { reads >= 240 },
            requestFrame: { reads += 1 }, sleep: {})
        #expect(refreshed)
        #expect(reads == 240)
        #expect(Double(KSPlayerPausedFrameWaiter.maximumPollCount) * 0.05 > 30)
        #expect(KSPlayerPausedFrameWaiter.recoveryTimeoutSeconds > PlayerViewStatePolicy.postStartProgressTimeoutSeconds)
    }

    @Test func pausedSeekStillHasAFiniteDeadlineWhenNoFrameCanArrive() async {
        var reads = 0
        let refreshed = await KSPlayerPausedFrameWaiter.refresh(isCurrent: { true }, hasNewFrame: { false },
            requestFrame: { reads += 1 }, sleep: {})
        #expect(!refreshed)
        #expect(reads == KSPlayerPausedFrameWaiter.maximumPollCount)
        #expect(PlayerPausedSeekFrameState.waiting(29.57).target == 29.57)
        #expect(PlayerPausedSeekFrameState.failed(29.57).target == 29.57)
        #expect(PlayerPausedSeekFrameState.idle.target == nil)
    }

    @Test func pausedSeekPresentationIsClearedByResumeAndOffersARealRetry() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        #expect(source.contains("if ksPausedSeekRequestID == nil {\n                cancelPausedKSSeekFrameRefresh()"))
        #expect(source.contains("pausedSeekFrameState = finished || isPlaybackRequestedByUser ? .idle : .failed(target)"))
        #expect(source.contains("retryPausedSeek(to: target)"))
        #expect(source.contains("startsPaused: true"))
        #expect(source.contains("request.autoplay = false"))
        #expect(source.contains("coordinator.volume = engine.volume\n        coordinator.play()"))
        #expect(source.contains(".id(ObjectIdentifier(coordinator))"))
        #expect(source.contains("resetSharedEngineState: !isPausedSeekRecovery"))
        #expect(source.contains("topChromeHeight: showsWindowedChrome ? measuredTopChromeHeight : 0"))
        #expect(source.contains("captionBottomInset: sharedCaptionBottomInset"))
        #expect(source.contains("trackSourceRevision == revision, pausedSeekFrameState == shown"))
        #expect(source.contains("activePreparePlaybackID == preparationID && acceptsPlayerLifecycleCallbacks\n                    && currentStream.id == streamID && isCurrentPlaybackSession(coordinator) && playbackState != .failed"))
    }

    @Test func seekRecoveryOwnsOneStatusCardAndRetainsTransport() throws {
        for playbackState: PlayerPlaybackState in [.preparing, .buffering, .playing, .failed] {
            #expect(!PlayerViewPolicy.showsPausedSeekStatus(.idle, playbackState: playbackState))
            for state: PlayerPausedSeekFrameState in [.waiting(39.5), .failed(39.5)] {
                #expect(PlayerViewPolicy.showsPausedSeekStatus(state, playbackState: playbackState) == (playbackState != .failed))
            }
        }
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        let normalized = source.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        #expect(normalized.contains("if !showsPausedSeekStatus, !PlayerStartupStateOverlayPolicy.isVisible(for: playbackState, hasPlayedOnce: hasPlayedOnce, isPlaybackRequested: isPlaybackRequestedByUser, isPreparingPausedSource: isPreparingPausedSource), PlayerArtworkPresentationPolicy.showsStageStatusBadge("))
        let startup = try #require(source.range(of: "private var startupStateOverlay:"))
        let resume = try #require(source.range(of: "private var resumeChoiceOverlay:", range: startup.upperBound..<source.endIndex))
        #expect(source[startup.lowerBound..<resume.lowerBound].contains("if !showsPausedSeekStatus {"))
        #expect(source.contains("showsPausedSeekStatus || PlayerViewStatePolicy.shouldShowTransportDock("))
    }

    @MainActor
    @Test func seekFeedbackClearsMeasuredTitleControlsAndOnlyFailureOffersRetry() {
        #expect(!PlayerPausedSeekFrameState.idle.offersRetry)
        #expect(!PlayerPausedSeekFrameState.waiting(39.5).offersRetry)
        #expect(PlayerPausedSeekFrameState.failed(39.5).offersRetry)
        #expect(PlayerPausedSeekStatusOverlay.topInset(showsTopControls: false, measuredHeight: 150) == 18)
        #expect(PlayerPausedSeekStatusOverlay.topInset(showsTopControls: true, measuredHeight: 120) == 128)
        #expect(PlayerPausedSeekStatusOverlay.topInset(showsTopControls: true, measuredHeight: .nan)
            == PlayerCinematicChromePolicy.topScrimHeight)
    }

    @Test func replayActivityRefreshDoesNotDependOnAPhaseChangeOrPublishUnchangedTicks() {
        #expect(PlayerViewPolicy.ksPlaybackActivityUpdate(playbackState: .playing,
            isEnginePlaying: true, currentValue: false) == true)
        #expect(PlayerViewPolicy.ksPlaybackActivityUpdate(playbackState: .playing,
            isEnginePlaying: true, currentValue: true) == nil)
        #expect(PlayerViewPolicy.ksPlaybackActivityUpdate(playbackState: .playing,
            isEnginePlaying: false, currentValue: true) == false)
        #expect(PlayerViewPolicy.ksPlaybackActivityUpdate(playbackState: .playing,
            isEnginePlaying: false, currentValue: false) == nil)
        for state: PlayerPlaybackState in [.preparing, .buffering, .failed] {
            for raw in [false, true] {
                #expect(PlayerViewPolicy.ksPlaybackActivityUpdate(playbackState: state,
                    isEnginePlaying: raw, currentValue: true) == false)
                #expect(PlayerViewPolicy.ksPlaybackActivityUpdate(playbackState: state,
                    isEnginePlaying: raw, currentValue: false) == nil)
            }
        }
    }

    @Test func bufferedAndSeekClockCallbacksCannotInventPlayingTransport() throws {
        for state: PlayerPlaybackState in [.preparing, .buffering, .playing, .failed] {
            #expect(!PlayerViewPolicy.ksObservedIsPlaying(playbackState: state, isEnginePlaying: false))
            #expect(PlayerViewPolicy.ksObservedIsPlaying(playbackState: state, isEnginePlaying: true) == (state == .playing))
        }
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        #expect(source.contains("private func syncKSPlaybackActivity(from layer: VPPlaybackSession)"))
        #expect(source.components(separatedBy: "syncKSPlaybackActivity(from:").count == 4)
        #expect(source.contains("guard let observed = PlayerViewPolicy.ksPlaybackActivityUpdate("))
        #expect(!source.contains("engine.isPlaying = observedPlaybackState == .playing"))
    }

    @Test func playFromAFailedPausedSeekUsesTheFreshRecoveryBeforeStartingTheOldLayer() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        let start = try #require(source.range(of: "private func resumePlaybackFromUser() {"))
        let next = try #require(source.range(of: "private func cyclePlaybackRate()", range: start.upperBound..<source.endIndex))
        let handler = String(source[start.upperBound..<next.lowerBound])
        let recovery = try #require(handler.range(of: "if case let .failed(target) = pausedSeekFrameState {"))
        let transport = try #require(handler.range(of: "switch activeEngine {"))
        try #require(recovery.lowerBound < transport.lowerBound)
        #expect(handler[recovery.lowerBound..<transport.lowerBound]
            .contains("retryPausedSeek(to: target, resumeWhenReady: true)\n            return"))
    }

    @Test func pausedRecoverySurfaceDoesNotInheritGlobalAutoplay() async throws {
        #if !os(macOS)
        await AudioSessionConfigurator.activatePlaybackForStartup(policy: .longFormVideo)
        #endif
        let prepared = try await KSPlayerEngine(resolveStream: { $0 }).prepare(
            stream: Fixtures.stream(url: "https://8.8.8.8/source.mkv")
        )
        let session = try #require(prepared.playbackSession)
        let request = try #require(prepared.playbackRequest)
        // Nothing opens or plays until PlayerView prepares the request.
        #expect(!request.autoplay)
        #expect(session.decoderState == .initialized)
        #expect(!session.isReadyToPlay && !session.isPlaying)
        session.shutdown()
    }

    @Test func pausedSeekDeadlineIncludesAMissingDemuxCompletion() async {
        var reads = 0
        let refreshed = await KSPlayerPausedFrameWaiter.refresh(maximumPollCount: 3, seekResult: { nil },
            isCurrent: { true }, hasNewFrame: { true }, requestFrame: { reads += 1 }, sleep: {})
        #expect(!refreshed)
        #expect(reads == 0)
    }

    @Test func pausedSeekWaitsForCompletionBeforePullingDecodedFrames() async {
        var sleeps = 0
        var reads = 0
        let refreshed = await KSPlayerPausedFrameWaiter.refresh(maximumPollCount: 5,
            seekResult: { sleeps < 2 ? nil : true }, isCurrent: { true }, hasNewFrame: { reads == 1 },
            requestFrame: { reads += 1 }, sleep: { sleeps += 1 })
        #expect(refreshed)
        #expect(sleeps == 2)
        #expect(reads == 1)
        let failed = await KSPlayerPausedFrameWaiter.refresh(seekResult: { false }, isCurrent: { true },
            hasNewFrame: { true }, requestFrame: { Issue.record("Failed seek must not consume a frame") }, sleep: {})
        #expect(!failed)
    }

    @Test func pendingResumeKeepsItsRequestedCheckpointUntilARealFrameExists() {
        #expect(KSPlayerPausedFrameAccuracyPolicy.pendingClockTarget(recoveryTarget: 39.64, startupBaselineTime: 0, hasRenderedFrame: false) == 39.64)
        #expect(KSPlayerPausedFrameAccuracyPolicy.pendingClockTarget(recoveryTarget: nil, startupBaselineTime: 39.64, hasRenderedFrame: false) == 39.64)
        #expect(KSPlayerPausedFrameAccuracyPolicy.pendingClockTarget(recoveryTarget: 0, startupBaselineTime: 39.64, hasRenderedFrame: false) == 0)
        #expect(KSPlayerPausedFrameAccuracyPolicy.pendingClockTarget(recoveryTarget: 39.64, startupBaselineTime: 39.64, hasRenderedFrame: true) == nil)
        #expect(KSPlayerPausedFrameAccuracyPolicy.pendingClockTarget(recoveryTarget: .nan, startupBaselineTime: .infinity, hasRenderedFrame: false) == nil)
    }

    @Test func pausedSeekAcceptanceUsesTheDecodedPictureNotTheRequestedClock() {
        #expect(KSPlayerPausedFrameAccuracyPolicy.matches(target: 49.860117, frameTime: 49.854, frameDuration: 1 / 24))
        #expect(!KSPlayerPausedFrameAccuracyPolicy.matches(target: 39.640121, frameTime: 40.021, frameDuration: 1 / 24))
        #expect(!KSPlayerPausedFrameAccuracyPolicy.matches(target: 39.640121, frameTime: 29.604, frameDuration: 1 / 24))
    }

    @Test func pausedPictureValidationRetainsVariableDurationAndPrimingFrames() {
        #expect(KSPlayerPausedFrameAccuracyPolicy.matches(target: 10.45, frameTime: 10, frameDuration: 0.5))
        #expect(!KSPlayerPausedFrameAccuracyPolicy.matches(target: 10.45, frameTime: 11, frameDuration: 0.5))
        #expect(KSPlayerPausedFrameAccuracyPolicy.matches(target: 0, frameTime: -0.021, frameDuration: 1 / 24))
    }

    @Test func pausedPictureValidationRejectsNonfiniteOrMissingTiming() {
        for invalid: TimeInterval in [.nan, .infinity, -.infinity] {
            #expect(!KSPlayerPausedFrameAccuracyPolicy.matches(target: invalid, frameTime: 10, frameDuration: 1 / 24))
            #expect(!KSPlayerPausedFrameAccuracyPolicy.matches(target: 10, frameTime: invalid, frameDuration: 1 / 24))
            #expect(!KSPlayerPausedFrameAccuracyPolicy.matches(target: 10, frameTime: 10, frameDuration: invalid))
        }
        #expect(!KSPlayerPausedFrameAccuracyPolicy.matches(target: 10, frameTime: 10, frameDuration: 0))
    }

    @Test func pausedFrameRefreshDoesNotReadFromAnInvalidatedSeek() async {
        var reads = 0
        let refreshed = await KSPlayerPausedFrameWaiter.refresh(isCurrent: { reads == 0 }, hasNewFrame: { false },
            requestFrame: { reads += 1 }, sleep: { Issue.record("Invalidated seek must not sleep") })
        #expect(!refreshed)
        #expect(reads == 1)
    }

    @Test func pausedFrameRefreshIsBoundedAndCancellable() async {
        var reads = 0
        let timedOut = await KSPlayerPausedFrameWaiter.refresh(maximumPollCount: 2, isCurrent: { true }, hasNewFrame: { false },
            requestFrame: { reads += 1 }, sleep: {})
        #expect(!timedOut)
        #expect(reads == 2)
        let cancelled = await KSPlayerPausedFrameWaiter.refresh(isCurrent: { true }, hasNewFrame: { false },
            requestFrame: {}, sleep: { throw CancellationError() })
        #expect(!cancelled)
    }

    @Test func compatibilityCaptionTextIsBoundedAndUsesTheSavedFontSize() {
        let input = NSAttributedString(string: String(repeating: "x", count: 20_000), attributes: [.font: UIFont.systemFont(ofSize: 58), .underlineStyle: 1])
        let result = KSEmbeddedCaptionPolicy.displayText(input)
        #expect(result.length == 8_192)
        #expect(result.attribute(.font, at: 0, effectiveRange: nil) == nil)
        #expect(result.attribute(.underlineStyle, at: 0, effectiveRange: nil) as? Int == 1)
        #expect(KSEmbeddedCaptionPolicy.displayText(NSAttributedString(string: "")).length == 0)
    }

    @Test func surfaceMountsCompatibilityCaptionsAndDoesNotSaveAnUnstartedClock() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        #expect(source.contains("SessionSubtitleOverlay(model: coordinator.subtitles"))
        #expect(source.contains("engine.subtitlesEnabled, engine.selectedSubtitleTrack < 0"))
        let policy = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerViewStatePolicy.swift"), encoding: .utf8)
        #expect(source.contains("PlayerViewStatePolicy.preparePausedRecovery(player: coordinator"))
        #expect(policy.contains("KSPlayerPausedFrameWaiter.refresh("))
        #expect(source.contains("if pausedSeekFrameState == .idle { coordinator.subtitles.update(at: newTime) }"))
        #expect(source.contains("ksPausedSeekRequestID == requestID"))
        #expect(source.contains("ksPausedSeekFrameTask?.cancel()"))
        let snapshot = try #require(source.range(of: "private func makeWatchProgressSnapshot(at position: TimeInterval)"))
        #expect(source[snapshot.lowerBound...].prefix(180).contains("guard playbackCheckpointIdentity != nil else { return nil }"))
        let identityStart = try #require(source.range(of: "private var playbackCheckpointIdentity:"))
        let identityEnd = try #require(source.range(of: "/// Captures the current video frame", range: identityStart.upperBound..<source.endIndex))
        let identity = source[identityStart.lowerBound..<identityEnd.lowerBound]
        #expect(identity.contains("hasPlayedOnce ? currentPreparedCheckpointIdentity : nil"))
        #expect(identity.contains("guard canMutateSharedPlayerState else { return nil }"))
        #expect(identity.contains("preparedCheckpointIdentity == selected ? selected : nil"))
        let configure = try #require(source.range(of: "KSPlayerEngine.configureInitialPosition(request: &request"))
        let mount = try #require(source.range(of: "coordinator.prepare(request)", range: configure.upperBound..<source.endIndex))
        #expect(configure.lowerBound < mount.lowerBound)
        let phaseStart = try #require(source.range(of: "private func handleScenePhaseChange("))
        let phaseEnd = try #require(source.range(of: "private func handleMemoryPressureWarning()", range: phaseStart.upperBound..<source.endIndex))
        let phase = source[phaseStart.lowerBound..<phaseEnd.lowerBound]
        #expect(phase.contains("if !didInitiateClose {"))
        #expect(phase.contains("case .persistAndStopTimer:\n                    persistCurrentWatchProgress(at: suspensionPosition)"))
        #expect(phase.contains("await terminalProgressPersistTask?.value"))
        #expect(phase.contains("startProgressPersistence()"))
    }
}
