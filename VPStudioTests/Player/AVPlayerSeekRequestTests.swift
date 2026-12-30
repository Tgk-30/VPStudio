import AVFoundation
import CoreVideo
import Foundation
import Testing
@testable import VPStudio

@Suite("Native seek acknowledgement")
struct AVPlayerSeekRequestTests {
    @Test func nativeSeekTimeKeepsAnAuthoredBoundaryAtOrAfterItsSourceTime() {
        for target in [0, 6.083, 6.0834, 6.125, 1.0 / 24, 73_800.0 + 1.0 / 24] {
            let seek = AVPlayerSeekRequest.mediaTime(for: target)
            #expect(seek.isNumeric)
            #expect(seek.seconds >= target)
            #expect(seek.seconds - target < 2e-9)
        }
        #expect(AVPlayerSeekRequest.mediaTime(for: 2.25).timescale == 600)
        #expect(AVPlayerSeekRequest.mediaTime(for: 6.083).timescale == 1_000)
        for target in [Double.nan, .infinity, -.infinity, -1, .greatestFiniteMagnitude] {
            #expect(!AVPlayerSeekRequest.mediaTime(for: target).isNumeric)
        }
    }

    @Test @MainActor func fractionalMatroskaChapterSeekDecodesTheNextEpisodesFirstFrame() async throws {
        let fixture = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/NativeMedia/NativeMediaFractionalEpisodeChapter.mkv")
        let stream = StreamInfo(streamURL: fixture, quality: .hd1080p, codec: .h264, audio: .aac,
            source: .webDL, hdr: .sdr, fileName: "Fixture.S02E01E04.H264.mkv", sizeBytes: nil, debridService: "Local")
        let prepared = try await AVPlayerEngine(resolveStream: { $0 }).prepare(stream: stream, remuxMatroska: true, sourceTime: 6)
        let player = try #require(prepared.avPlayer)
        let item = try #require(player.currentItem as? NativeMediaVODPlayerItem)
        let native = item.nativeMediaSession
        defer { player.replaceCurrentItem(with: nil); native.stop() }
        try #require(native.authoredRenditionCounts?.audio == 0)
        player.isMuted = true
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        item.add(output)
        defer { item.remove(output) }
        try await AVPlayerEngine.waitUntilItemReady(player: player, timeout: 7)
        let chapters = try #require(item.authoredChapters)
        let coordinate = try #require(EpisodePlaybackCoordinate(season: 2, episode: 4))
        let shortcut = try #require(PlayerEpisodeChapterShortcut.resolve(episodeID: "fixture-s02e04",
            coordinate: coordinate, fileName: stream.fileName, chapters: chapters, duration: 12))
        let boundary = shortcut.chapter.startTime
        try #require(boundary == 6.083)

        func picture(at time: Double) async throws -> (pts: Double, blue: Int, green: Int) {
            let request = AVPlayerSeekRequest(player: player, to: time)
            try #require(await request.wait(timeout: .seconds(6)) == .completed)
            let deadline = ContinuousClock.now + .seconds(5)
            var pixels: CVPixelBuffer?
            var pts = CMTime.invalid
            while pixels == nil, ContinuousClock.now < deadline {
                pixels = output.copyPixelBuffer(forItemTime: player.currentTime(), itemTimeForDisplay: &pts)
                if pixels == nil { try await Task.sleep(for: .milliseconds(20)) }
            }
            let frame = try #require(pixels)
            try #require(CVPixelBufferGetPixelFormatType(frame) == kCVPixelFormatType_32BGRA)
            try #require(CVPixelBufferLockBaseAddress(frame, .readOnly) == kCVReturnSuccess)
            defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
            let base = try #require(CVPixelBufferGetBaseAddress(frame))
            let offset = CVPixelBufferGetBytesPerRow(frame) * (CVPixelBufferGetHeight(frame) / 2)
                + 4 * (CVPixelBufferGetWidth(frame) / 2)
            let pixel = base.advanced(by: offset).assumingMemoryBound(to: UInt8.self)
            return (pts.seconds, Int(pixel[0]), Int(pixel[1]))
        }

        let earlier = try await picture(at: 6)
        #expect(earlier.pts == 6 && earlier.blue > earlier.green + 40)
        let next = try await picture(at: boundary)
        #expect(next.pts == boundary && next.green > next.blue + 40)
        #expect(player.currentTime().seconds >= boundary && player.rate == 0 && player.currentItem === item)
        await native.shutdown()
    }

    @Test func aSuccessfulCallbackAtTheOldResumePointIsNotTheRequestedSeek() {
        #expect(AVPlayerSeekRequest.acceptsLanding(actual: 0, target: 0))
        #expect(AVPlayerSeekRequest.acceptsLanding(actual: 35.25, target: 35.25))
        #expect(AVPlayerSeekRequest.acceptsLanding(actual: 35.25 + 1.0 / 600, target: 35.25))
        #expect(!AVPlayerSeekRequest.acceptsLanding(actual: 35, target: 0))
        #expect(!AVPlayerSeekRequest.acceptsLanding(actual: 0, target: 35))
        #expect(!AVPlayerSeekRequest.acceptsLanding(actual: 35.26, target: 35.25))
        for invalid in [Double.nan, .infinity, -.infinity, -1] {
            #expect(!AVPlayerSeekRequest.acceptsLanding(actual: invalid, target: 0))
            #expect(!AVPlayerSeekRequest.acceptsLanding(actual: 0, target: invalid))
        }
    }

    @Test func pausedRendererRefreshIsRestrictedToEstablishedNativeHLSPauseIntent() {
        #expect(AVPlayerSeekRequest.refreshesPausedRendering(isNativeSurface: true,
            hasStarted: true, isPlaybackRequested: false, isHLS: true))
        for values in [(false, true, false, true), (true, false, false, true),
                       (true, true, true, true), (true, true, false, false)] {
            #expect(!AVPlayerSeekRequest.refreshesPausedRendering(isNativeSurface: values.0,
                hasStarted: values.1, isPlaybackRequested: values.2, isHLS: values.3))
        }
    }

    @Test func pausedTimeJumpRecoveryRejectsPendingAndRepeatedOwnNotifications() {
        #expect(AVPlayerSeekRequest.acceptsPausedTimeJump(target: 44.75, previousTarget: nil, isPending: false))
        #expect(!AVPlayerSeekRequest.acceptsPausedTimeJump(target: 44.75, previousTarget: nil, isPending: true))
        #expect(!AVPlayerSeekRequest.acceptsPausedTimeJump(target: 44.750002, previousTarget: 44.75, isPending: false))
        #expect(AVPlayerSeekRequest.acceptsPausedTimeJump(target: 43, previousTarget: 44.75, isPending: false))
        #expect(AVPlayerSeekRequest.acceptsPausedTimeJump(target: 44.75, previousTarget: .nan, isPending: false))
        for target in [Double.nan, .infinity, -.infinity, -1] {
            #expect(!AVPlayerSeekRequest.acceptsPausedTimeJump(target: target, previousTarget: nil, isPending: false))
        }
    }

    @Test @MainActor func invalidRefreshRequestsDoNotDetachTheCurrentMovie() async {
        let item = AVPlayerItem(asset: AVMutableComposition())
        let player = AVPlayer(playerItem: item)
        player.volume = 0.37
        for target in [Double.nan, .infinity, -.infinity, -1, .greatestFiniteMagnitude] {
            let request = AVPlayerSeekRequest(player: player, to: target, refreshesPausedRendering: true)
            #expect(await request.wait() == .invalidTarget)
            #expect(!request.didResetPausedRenderer(for: item))
            #expect(player.currentItem === item && player.rate == 0 && player.volume == 0.37)
        }
    }

    @Test func nativePausedSeekWiringGuardsSourceClockAndCleanup() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        #expect(source.contains("publisher(for: AVPlayerItem.timeJumpedNotification)"))
        #expect(source.contains("recoverNativePausedTimeJump("))
        #expect(source.contains("guard !Task.isCancelled, nativePausedSeekID == requestID, isCurrentAVPlayer(player)"))
        #expect(source.contains("guard self.isCurrentAVPlayer(player), nativePausedSeekID == nil, !nativePausedSeekNeedsRetry else { return }"))
        #expect(source.contains("? (explicitCurrentTime ?? player.currentTime().seconds) : engine.currentTime"))
        #expect(source.contains("let outcome = await request.wait(timeout: .seconds(35))"))
        #expect(source.contains("player.seek(to: AVPlayerSeekRequest.mediaTime(for: target),"))
        let watchdog = try #require(source.range(of: "private func schedulePostStartProgressWatchdog("))
        let watchdogEnd = try #require(source.range(of: "postStartProgressWatchdogTask = Task", range: watchdog.upperBound..<source.endIndex))
        #expect(source[watchdog.lowerBound..<watchdogEnd.lowerBound].contains("!(kind == .avPlayer && nativePausedSeekID != nil)"))
        let rebuffer = try #require(source.range(of: "private func updateMidPlaybackRebufferWatchdog("))
        let rebufferEnd = try #require(source.range(of: "private func cancelMidPlaybackRebufferWatchdog()", range: rebuffer.upperBound..<source.endIndex))
        #expect(source[rebuffer.lowerBound..<rebufferEnd.lowerBound].components(separatedBy: "!(kind == .avPlayer && nativePausedSeekID != nil)").count == 3)
        let nativeSeek = try #require(source.range(of: "private func beginNativePausedSeek("))
        let nativeSeekEnd = try #require(source.range(of: "private func cancelNativePausedSeek()", range: nativeSeek.upperBound..<source.endIndex))
        #expect(source[nativeSeek.lowerBound..<nativeSeekEnd.lowerBound].contains("schedulePostStartProgressWatchdog(for: .avPlayer, streamID: currentStream.id)"))
        #expect(source[nativeSeek.lowerBound..<nativeSeekEnd.lowerBound].contains("nativeApplePlayer.refreshCaptionsAfterRenderingReset(for: item)"))
        #expect(source[nativeSeek.lowerBound..<nativeSeekEnd.lowerBound].contains("request.didResetPausedRenderer(for: item)"))
        #expect(source.contains("guard pendingAppleTheaterHandoff == nil, !nativeApplePlayer.isTransitioning"))
        #expect(source.contains("guard !isAwaitingInitialAVResume, !nativePausedSeekNeedsRetry,"))
        #expect(source.contains("isCurrentAVPlayer(player), refreshesNativePausedSeek(for: player), player.rate == 0,"))
        let cleanup = try #require(source.range(of: "private func cleanupPlayback("))
        #expect(source[cleanup.lowerBound...].contains("cancelNativePausedSeek()"))
    }

    @Test func simulatorPendingSeekActionsRequireTheSameActiveRequest() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        let start = try #require(source.range(of: "private func runQADoubleTapSeekScriptIfRequested()"))
        let end = try #require(source.range(of: "private func runQASeekFeedbackScriptIfRequested()", range: start.upperBound..<source.endIndex))
        let script = source[start.lowerBound..<end.lowerBound]
        #expect(script.contains("#if DEBUG && targetEnvironment(simulator)\n            if FunctionalSimulatorQA.isEnabled,"))
        #expect(script.contains("VPSTUDIO_QA_PLAYER_PENDING_NATIVE_SEEK_ACTION"))
        #expect(script.contains("[\"play\", \"close\"].contains(action)"))
        #expect(script.contains("let requestID = nativePausedSeekID, let player = avPlayer"))
        #expect(script.contains("guard acceptsPlayerLifecycleCallbacks, isCurrentAVPlayer(player),\n                      nativePausedSeekID == requestID"))
        #expect(script.contains("togglePlayPause()"))
        #expect(script.contains("closePlayer()"))
    }

    @Test func aSubmittedSeekIsNotACompletedSeek() async {
        let request = AVPlayerSeekRequest { _ in }
        #expect(await request.wait(timeout: .milliseconds(5)) == .timedOut)
    }

    @Test func startsBeforeWaitingAndRetainsSynchronousCompletion() async {
        var starts = 0
        let request = AVPlayerSeekRequest { completion in starts += 1; completion(true) }
        #expect(starts == 1)
        #expect(await request.wait(timeout: .zero) == .completed)
        #expect(await request.wait(timeout: .zero) == .completed)
        #expect(starts == 1)
    }

    @Test func interruptionCannotCountAsRestoredPlayback() async {
        let request = AVPlayerSeekRequest { $0(false) }
        #expect(await request.wait() == .interrupted)
    }

    @Test func delayedCompletionIsObservedWithoutResubmittingOrPlaying() async {
        let request = AVPlayerSeekRequest { completion in
            Task { try? await Task.sleep(for: .milliseconds(30)); completion(true) }
        }
        #expect(await request.wait(timeout: .seconds(2)) == .completed)
    }

    @Test func firstTerminalResultWinsIncludingLateCompletionAfterTimeout() async {
        var callback: (@Sendable (Bool) -> Void)?
        let request = AVPlayerSeekRequest { callback = $0 }
        #expect(await request.wait(timeout: .zero) == .timedOut)
        callback?(true)
        #expect(await request.wait() == .timedOut)
        let interrupted = AVPlayerSeekRequest { completion in completion(false); completion(true) }
        #expect(await interrupted.wait() == .interrupted)
    }

    @Test func previousStartupWorkCanExhaustTheSeekDeadlineWithoutAnotherWait() async {
        let deadline = ContinuousClock.now - .milliseconds(1)
        var callback: (@Sendable (Bool) -> Void)?
        let request = AVPlayerSeekRequest { callback = $0 }
        let observed = await request.wait(until: deadline)
        #expect(observed == .timedOut)
        callback?(true)
        #expect(await request.wait(until: deadline) == .timedOut)
    }

    @Test @MainActor func aPausedNativeItemCanAcknowledgeWithinTheSharedDeadline() async throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let video = root.appendingPathComponent("VPStudioTests/Fixtures/NativeMedia/NativeFileCaptionPicture.mp4")
        let asset = AVURLAsset(url: video)
        #expect(try await asset.loadTracks(withMediaType: .audio).isEmpty)
        let item = AVPlayerItem(asset: asset)
        let player = AVPlayer(playerItem: item)
        defer { player.replaceCurrentItem(with: nil) }
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ])
        item.add(output)
        defer { item.remove(output) }
        let deadline = ContinuousClock.now + .seconds(8)
        try await AVPlayerEngine.waitUntilItemReady(player: player, timeout: 4)
        let request = AVPlayerSeekRequest(player: player, to: 2.25)
        #expect(await request.wait(until: deadline) == .completed)
        #expect(await request.wait(until: deadline) == .completed)
        #expect(AVPlayerSeekRequest.acceptsLanding(actual: player.currentTime().seconds, target: 2.25))
        var display = CMTime.invalid
        var frame: CVPixelBuffer?
        while frame == nil, ContinuousClock.now < deadline {
            frame = output.copyPixelBuffer(forItemTime: player.currentTime(), itemTimeForDisplay: &display)
            if frame == nil { try await Task.sleep(for: .milliseconds(20)) }
        }
        let pixels = try #require(frame)
        #expect(AVPlayerSeekRequest.acceptsLanding(actual: display.seconds, target: 2.25))
        #expect(CVPixelBufferGetWidth(pixels) == 96 && CVPixelBufferGetHeight(pixels) == 64)
        if let directory = ProcessInfo.processInfo.environment["VPSTUDIO_NATIVE_RESUME_DEADLINE_OUTPUT"] {
            CVPixelBufferLockBaseAddress(pixels, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
            let base = try #require(CVPixelBufferGetBaseAddressOfPlane(pixels, 0))
            let stride = CVPixelBufferGetBytesPerRowOfPlane(pixels, 0)
            var luma = Data()
            for row in 0..<64 { luma.append(Data(bytes: base.advanced(by: row * stride), count: 96)) }
            try luma.write(to: URL(fileURLWithPath: directory).appendingPathComponent("paused-2.250-luma.raw"))
        }
        #expect(player.currentItem === item && player.rate == 0)
    }

    @Test func cancellationStopsAnUnacknowledgedSeekWait() async {
        let request = AVPlayerSeekRequest { _ in }
        let waiter = Task { await request.wait() }
        waiter.cancel()
        #expect(await waiter.value == .cancelled)
    }

    @Test func cancellationStillWinsOverAnAlreadyCompletedRequest() async {
        let request = AVPlayerSeekRequest { $0(true) }
        let waiter = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await request.wait()
        }
        #expect(await waiter.value == .cancelled)
    }

    @Test func invalidatedContextWinsOverAnAlreadyCompletedRequest() async {
        let request = AVPlayerSeekRequest { $0(true) }
        #expect(await request.wait(isCurrent: { false }) == .cancelled)
        // Context invalidation belongs to the waiter, not the shared acknowledgement.
        #expect(await request.wait(isCurrent: { true }) == .completed)
    }

    @Test @MainActor func contextInvalidationReleasesAnUnacknowledgedWait() async {
        let request = AVPlayerSeekRequest { _ in }
        var isCurrent = true
        let task = Task { await request.wait(isCurrent: { @MainActor in isCurrent }) }
        isCurrent = false
        #expect(await task.value == .cancelled)
    }

    @Test func invalidTargetsNeverReachAVFoundation() async {
        var starts = 0
        let request = AVPlayerSeekRequest(validTarget: false) { _ in starts += 1 }
        #expect(starts == 0)
        #expect(await request.wait() == .invalidTarget)
    }

    @Test @MainActor func realEmptyPlayerSeekIsBoundedAndDoesNotStartPlayback() async {
        let player = AVPlayer()
        let request = AVPlayerSeekRequest(player: player, to: 39.5)
        let outcome = await request.wait(timeout: .milliseconds(50))
        #expect(outcome != .completed)
        #expect(player.rate == 0)
        player.cancelPendingPrerolls()
    }

    @Test @MainActor func nonfiniteAndNegativeTargetsAreRejected() async {
        let player = AVPlayer()
        for target in [Double.nan, .infinity, -.infinity, -1] {
            let request = AVPlayerSeekRequest(player: player, to: target)
            #expect(await request.wait() == .invalidTarget)
        }
        #expect(player.rate == 0)
    }

    @Test func nativeResumeHoldsTheSavedClockAndSharesOneStartupDeadline() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        let start = try #require(source.range(of: "let initialResumeSeek = ordinaryResumeTarget.map"))
        let mediaSelection = try #require(source.range(of: "startObservingAVPlayer(player)", options: .backwards,
                                                       range: source.startIndex..<start.lowerBound))
        let pending = try #require(source.range(of: "isAwaitingInitialAVResume = resumeTarget != nil || episodeStart != nil",
            options: .backwards, range: source.startIndex..<start.lowerBound))
        #expect(pending.lowerBound < mediaSelection.lowerBound)
        let ready = try #require(source.range(of: "try await AVPlayerEngine.waitUntilReady(", range: start.upperBound..<source.endIndex))
        let publish = try #require(source.range(of: "isAwaitingInitialAVResume = false", range: ready.upperBound..<source.endIndex))
        let startup = source[start.lowerBound..<publish.lowerBound]
        #expect(startup.components(separatedBy: "initialResumeSeek.wait(until: readinessDeadline)").count == 3)
        #expect(startup.contains("guard !isAwaitingInitialAVResume else { return }"))
        let observer = try #require(source.range(of: "private func startObservingAVPlayer("))
        let clockWrite = try #require(source.range(of: "engine.currentTime = newTime", range: observer.upperBound..<source.endIndex))
        #expect(source[observer.lowerBound..<clockWrite.lowerBound].contains("guard !isAwaitingInitialAVResume else { return }"))
        let status = try #require(source.range(of: "private func refreshAVPlayerPlaybackObservation("))
        let statusWrites = try #require(source.range(of: "playbackState = .playing", range: status.upperBound..<source.endIndex))
        #expect(source[status.lowerBound..<statusWrites.lowerBound].contains("guard !isAwaitingInitialAVResume else { return }"))
    }

    @Test func nativeStartupConfirmsResumeBeforeAcceptingReadinessAndTheater() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        let start = try #require(source.range(of: "let initialResumeSeek = ordinaryResumeTarget.map"))
        let itemReady = try #require(source.range(of: "try await AVPlayerEngine.waitUntilItemReady("))
        let selected = try #require(source.range(of: "try await initialMediaSelection.wait(timeout: .seconds(budget))"))
        #expect(itemReady.lowerBound < selected.lowerBound && selected.lowerBound < start.lowerBound)
        #expect(source[itemReady.lowerBound..<start.lowerBound].contains("min(1, remainingReadinessTimeout())"))
        let ready = try #require(source.range(of: "try await AVPlayerEngine.waitUntilReady(", range: start.upperBound..<source.endIndex))
        let confirmation = try #require(source.range(of: "let outcome = await initialResumeSeek.wait(until: readinessDeadline)", range: ready.upperBound..<source.endIndex))
        let theater = try #require(source.range(of: "expandPendingAppleEnvironmentWindowIfAvailable()", range: confirmation.upperBound..<source.endIndex))
        #expect(start.lowerBound < ready.lowerBound && ready.lowerBound < confirmation.lowerBound && confirmation.lowerBound < theater.lowerBound)
        let gate = source[confirmation.lowerBound..<theater.lowerBound]
        #expect(gate.contains("try Task.checkCancellation()"))
        #expect(gate.contains("isCurrentAVPlayer(player)"))
        #expect(gate.contains("guard outcome == .completed else"))
        #expect(gate.contains("throw PlayerEngineError.initializationFailed"))
        #expect(gate.contains("isAwaitingInitialAVResume = false"))
        #expect(!gate.contains("player.seek("))
        let progressStart = try #require(source.range(of: "private func markPlaybackStartedAfterProgressIfNeeded("))
        let progressEnd = try #require(source.range(of: "private func installContinuousDecodedFrameMonitor(", range: progressStart.upperBound..<source.endIndex))
        #expect(source[progressStart.lowerBound..<progressEnd.lowerBound].contains("!isAwaitingInitialAVResume"))
        let cleanup = try #require(source.range(of: "private func cleanupPlayback("))
        #expect(source[cleanup.lowerBound...].contains("isAwaitingInitialAVResume = false"))
        #expect(source.contains("AVPlayerSeekRequest(player: player, to: handoff.resumeTarget, refreshesPausedRendering: true)"))
        let handoffStart = try #require(source.range(of: "private func completeAppleTheaterHandoff("))
        let handoffEnd = try #require(source.range(of: "private func clearEnvironmentSelection()", range: handoffStart.upperBound..<source.endIndex))
        let handoff = source[handoffStart.lowerBound..<handoffEnd.lowerBound]
        let seek = try #require(handoff.range(of: "ready = await request.wait() == .completed"))
        #expect(handoff[seek.upperBound...].contains("pendingAppleTheaterHandoff == handoff"))
        #expect(handoff[seek.upperBound...].contains("guard ready"))
        #expect(handoff[seek.upperBound...].contains("player.pause()"))
        #expect(handoff[seek.upperBound...].contains("refreshCaptionsAfterRenderingReset(for: item)"))
        #expect(handoff.contains("if pendingAppleTheaterHandoff == handoff { pendingAppleTheaterHandoff = nil }"))
        let userSeek = try #require(source.range(of: "private func seek(to time: TimeInterval, showsNativeSeekFeedback:"))
        let userSeekEnd = try #require(source.range(of: "private func refreshKSSubtitlesAfterSeek", range: userSeek.upperBound..<source.endIndex))
        #expect(source[userSeek.lowerBound..<userSeekEnd.lowerBound].contains("pendingAppleTheaterHandoff = nil"))
    }

    @Test @MainActor func initialTrackPreparationCanFinishWithoutStartingTransport() async throws {
        let player = AVPlayer()
        var loaded = false
        let preparation = AVPlayerInitialMediaSelection { loaded = true }
        #expect(try await preparation.wait(timeout: .seconds(1)))
        #expect(loaded && player.rate == 0)
        #expect(try await preparation.wait(timeout: .zero))
    }

    @Test @MainActor func slowInitialTracksCannotHoldStartupIndefinitely() async throws {
        var finished = false
        let preparation = AVPlayerInitialMediaSelection {
            try? await Task.sleep(for: .seconds(60))
            guard !Task.isCancelled else { return }
            finished = true
        }
        #expect(try await !preparation.wait(timeout: .milliseconds(5)))
        await preparation.task?.value
        #expect(preparation.task?.isCancelled == true && !finished)
    }

    @Test @MainActor func cancellingStartupCancelsItsInitialTrackTask() async {
        let preparation = AVPlayerInitialMediaSelection { try? await Task.sleep(for: .seconds(60)) }
        let waiter = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            do { _ = try await preparation.wait(timeout: .seconds(1)); return false }
            catch is CancellationError { return true }
            catch { return false }
        }
        #expect(await waiter.value)
        await preparation.task?.value
        #expect(preparation.task?.isCancelled == true)
    }

    @Test @MainActor func itemReadinessRejectsMissingItemsAndInvalidBudgetsWithoutPlaying() async {
        let player = AVPlayer()
        for timeout in [Double.nan, .infinity, -1, 0, 0.01] {
            await #expect(throws: PlayerEngineError.self) {
                try await AVPlayerEngine.waitUntilItemReady(player: player, timeout: timeout)
            }
        }
        #expect(player.rate == 0)
    }

    @Test @MainActor func itemReadinessHonorsCancellationBeforeInspectingTheItem() async {
        let player = AVPlayer()
        let waiter = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            do { try await AVPlayerEngine.waitUntilItemReady(player: player, timeout: 1); return false }
            catch is CancellationError { return true }
            catch { return false }
        }
        #expect(await waiter.value && player.rate == 0)
    }
}
