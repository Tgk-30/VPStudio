import Foundation
import Testing
import AVFoundation
@testable import VPStudio

// MARK: - Timeout Edge Cases

@Suite("KSPlayerEngine - Timeout Edge Cases")
struct KSPlayerEngineTimeoutEdgeCaseTests {

    @Test func uppercaseExtensionGetsContainerTimeout() {
        let stream = Fixtures.stream(
            url: "https://cdn.example.com/movie.MKV",
            fileName: "Movie.1080p.MKV"
        )
        #expect(KSPlayerEngine.timeout(for: stream) == 18)
    }

    @Test func mixedCaseExtensionGetsContainerTimeout() {
        let stream = Fixtures.stream(
            url: "https://cdn.example.com/movie.Mkv",
            fileName: "Movie.1080p.Mkv"
        )
        #expect(KSPlayerEngine.timeout(for: stream) == 18)
    }

    @Test func urlWithQueryStringUsesPathExtension() {
        let stream = Fixtures.stream(
            url: "https://cdn.example.com/movie.mkv?token=abc123",
            fileName: "Movie.1080p.mkv"
        )
        #expect(KSPlayerEngine.timeout(for: stream) == 18)
    }

    @Test func urlWithFragmentUsesPathExtension() {
        let stream = Fixtures.stream(
            url: "https://cdn.example.com/movie.mkv#segment",
            fileName: "Movie.1080p.mkv"
        )
        #expect(KSPlayerEngine.timeout(for: stream) == 18)
    }

    @Test func urlWithoutExtensionGetsDefaultTimeout() {
        let stream = Fixtures.stream(
            url: "https://cdn.example.com/movie",
            fileName: "movie"
        )
        #expect(KSPlayerEngine.timeout(for: stream) == 12)
    }

    @Test func highDemandWithQueryStringStillReturns24s() {
        let stream = Fixtures.stream(
            url: "https://cdn.example.com/movie.mkv?token=abc",
            quality: .uhd4k,
            fileName: "Movie.4K.UHD.mkv"
        )
        #expect(KSPlayerEngine.timeout(for: stream) == 24)
    }
}

// MARK: - Tuning Profile Edge Cases

@Suite("KSPlayerEngine - Demanding streams open without the default subtitle")
struct KSPlayerEngineTuningProfileEdgeCaseTests {
    @Test(arguments: [
        Fixtures.stream(codec: .av1, fileName: "Movie.AV1.1080p.mkv"),
        Fixtures.stream(hdr: .dolbyVision, fileName: "Movie.DV.1080p.mkv"),
        Fixtures.stream(hdr: .hdr10Plus, fileName: "Movie.HDR10Plus.1080p.mkv"),
        Fixtures.stream(audio: .atmos, fileName: "Movie.Atmos.1080p.mkv"),
        Fixtures.stream(audio: .trueHD, fileName: "Movie.TrueHD.1080p.mkv"),
        Fixtures.stream(audio: .dtsHDMA, fileName: "Movie.DTS-HDMA.1080p.mkv"),
        Fixtures.stream(url: "https://cdn.example.com/movie.mp4", fileName: "Movie.2025.BDRemux.1080p.mp4"),
    ])
    func highDemandStreamsSkipTheContainerDefault(_ stream: StreamInfo) {
        #expect(!KSPlayerEngine.selectsDefaultSubtitle(for: stream))
        #expect(KSPlayerEngine.timeout(for: stream) == 24)
    }

    @Test func anOrdinaryStreamShowsTheContainerDefault() {
        let stream = Fixtures.stream(url: "https://cdn.example.com/movie.mp4", quality: .hd1080p, hdr: .sdr,
                                     fileName: "Movie.1080p.WEBDL.mp4")
        #expect(KSPlayerEngine.selectsDefaultSubtitle(for: stream))
    }

    @MainActor @Test func aSavedChoiceOrOffNeverTakesTheContainerDefault() async throws {
        let stream = Fixtures.stream(url: "https://cdn.example.com/movie.mp4", quality: .hd1080p, hdr: .sdr,
                                     fileName: "Movie.1080p.WEBDL.mp4")
        let engine = KSPlayerEngine(resolveStream: { $0 })
        let automatic = try await engine.prepare(stream: stream, initialSubtitle: .init())
        #expect(automatic.playbackRequest?.selectsDefaultSubtitle == true)
        let off = try await engine.prepare(stream: stream, initialSubtitle: .init(isOff: true))
        #expect(off.playbackRequest?.selectsDefaultSubtitle == false)
        let saved = try await engine.prepare(stream: stream, initialSubtitle: .init(
            track: .init(name: "English", language: "en")))
        #expect(saved.playbackRequest?.selectsDefaultSubtitle == false)
        #expect(automatic.playbackSession != nil && automatic.playbackSession !== off.playbackSession)
    }
}

// MARK: - Readiness Poll

@Suite("KSPlayerEngine - Readiness Poll")
@MainActor
struct KSPlayerEngineReadinessPollTests {

    @Test func waitUntilReadyRejectsZeroTimeout() async {
        let coordinator = VPPlaybackSession(muted: true)

        do {
            try await KSPlayerEngine.waitUntilReady(
                session: coordinator,
                timeout: 0,
                failureMessage: { nil }
            )
            Issue.record("Expected non-positive timeout to fail.")
        } catch PlayerEngineError.initializationFailed(let kind, let message) {
            #expect(kind == .ksPlayer)
            #expect(message.contains("Invalid readiness timeout"))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func waitUntilReadyRejectsNegativeTimeout() async {
        let coordinator = VPPlaybackSession(muted: true)

        do {
            try await KSPlayerEngine.waitUntilReady(
                session: coordinator,
                timeout: -1,
                failureMessage: { nil }
            )
            Issue.record("Expected non-positive timeout to fail.")
        } catch PlayerEngineError.initializationFailed(let kind, let message) {
            #expect(kind == .ksPlayer)
            #expect(message.contains("Invalid readiness timeout"))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func waitUntilReadyTimesOutForDefaultCoordinatorState() async {
        let coordinator = VPPlaybackSession(muted: true)

        do {
            try await KSPlayerEngine.waitUntilReady(
                session: coordinator,
                timeout: 0.01,
                pollInterval: .milliseconds(5),
                failureMessage: { nil }
            )
            Issue.record("Expected readiness wait to time out.")
        } catch PlayerEngineError.startupTimeout(let kind) {
            #expect(kind == .ksPlayer)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func waitUntilReadyReportsPreparingStateViaOnState() async {
        let coordinator = VPPlaybackSession(muted: true)
        var capturedStates: [PlayerPlaybackState] = []
        var capturedMessages: [String?] = []

        do {
            try await KSPlayerEngine.waitUntilReady(
                session: coordinator,
                timeout: 0.05,
                pollInterval: .milliseconds(10),
                onState: { state, message in
                    capturedStates.append(state)
                    capturedMessages.append(message)
                },
                failureMessage: { nil }
            )
            Issue.record("Expected readiness wait to time out.")
        } catch PlayerEngineError.startupTimeout(let kind) {
            #expect(kind == .ksPlayer)
            #expect(capturedStates.contains(.preparing))
            #expect(capturedMessages.contains("Initializing VPStudio Player."))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func waitUntilReadyHonorsCallbackStartupLatch() async throws {
        let coordinator = VPPlaybackSession(muted: true)
        var capturedStates: [PlayerPlaybackState] = []

        try await KSPlayerEngine.waitUntilReady(
            session: coordinator,
            timeout: 0.05,
            pollInterval: .milliseconds(10),
            hasStartedSignal: { true },
            onState: { state, _ in capturedStates.append(state) },
            failureMessage: { nil }
        )

        #expect(capturedStates == [.playing])
    }

    @Test func readinessObservationTreatsOnlyPlaybackStatesAsStarted() {
        let ready = KSPlayerEngine.readinessObservation(for: .readyToPlay)
        #expect(ready.playbackState == .buffering)
        #expect(ready.hasStartedPlayback == false)
        #expect(ready.terminalFailureMessage == nil)

        // .buffering fires on play() request before any frame renders, so it
        // must not satisfy startup readiness — otherwise startupTimeout never
        // fires for a stream stuck buffering forever.
        let buffering = KSPlayerEngine.readinessObservation(for: .buffering)
        #expect(buffering.playbackState == .buffering)
        #expect(buffering.hasStartedPlayback == false)
        #expect(buffering.terminalFailureMessage == nil)

        let finished = KSPlayerEngine.readinessObservation(for: .bufferFinished)
        #expect(finished.playbackState == .buffering)
        #expect(finished.hasStartedPlayback == false)
        #expect(finished.terminalFailureMessage == nil)

        // Paused after having played: the decoder is open and showing a
        // picture, so startup succeeded. (A file that opens paused reads
        // .readyToPlay until it first plays.)
        let paused = KSPlayerEngine.readinessObservation(for: .paused)
        #expect(paused.playbackState == .playing)
        #expect(paused.hasStartedPlayback)
        #expect(paused.terminalFailureMessage == nil)

        let ended = KSPlayerEngine.readinessObservation(for: .playedToTheEnd)
        #expect(ended.playbackState == .failed)
        #expect(ended.hasStartedPlayback == false)
        #expect(ended.terminalFailureMessage?.contains("before playback started") == true)
    }

    @Test func waitUntilReadyPropagatesCancellation() async {
        let coordinator = VPPlaybackSession(muted: true)

        let task = Task {
            try await KSPlayerEngine.waitUntilReady(
                session: coordinator,
                timeout: 10,
                pollInterval: .milliseconds(10),
                failureMessage: { nil }
            )
        }

        task.cancel()

        do {
            _ = try await task.value
            Issue.record("Expected cancellation to propagate.")
        } catch is CancellationError {
            // Expected
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }
}

// MARK: - Behavioral Recovery Policy

@Suite("KSPlayerEngine - Behavioral Recovery")
struct KSPlayerEngineBehavioralRecoveryTests {

    @Test func stalledStartupRecoveryReplaysThenRebuildsUntilVideoDecodes() {
        #expect(KSPlayerEngine.stalledStartupRecoveryAction(
            state: .readyToPlay,
            hasDecodedVideoFrame: false,
            elapsed: 1.49,
            attempts: 0
        ) == .none)
        #expect(KSPlayerEngine.stalledStartupRecoveryAction(
            state: .readyToPlay,
            hasDecodedVideoFrame: false,
            elapsed: 1.5,
            attempts: 0
        ) == .replay)
        #expect(KSPlayerEngine.stalledStartupRecoveryAction(
            state: .buffering,
            hasDecodedVideoFrame: false,
            elapsed: 4.0,
            attempts: 1
        ) == .rebuild)
        #expect(KSPlayerEngine.stalledStartupRecoveryAction(
            state: .bufferFinished,
            hasDecodedVideoFrame: true,
            elapsed: 4.0,
            attempts: 1
        ) == .none)
        #expect(KSPlayerEngine.stalledStartupRecoveryAction(
            state: .preparing,
            hasDecodedVideoFrame: false,
            elapsed: 4.0,
            attempts: 1
        ) == .none)
        #expect(KSPlayerEngine.stalledStartupRecoveryAction(
            state: .bufferFinished,
            hasDecodedVideoFrame: false,
            elapsed: 12,
            attempts: 2
        ) == .failover)
    }

    @Test func bufferingBytesNeverBecomePlaybackReadiness() {
        let buffered = KSPlayerEngine.readinessObservation(for: .bufferFinished)
        #expect(buffered.playbackState == .buffering)
        #expect(buffered.hasStartedPlayback == false)
    }

    @MainActor
    @Test func coordinatorWithoutVideoOutputIsNotReady() {
        let session = VPPlaybackSession(muted: true)
        #expect(KSPlayerEngine.bufferingSatisfiesReadiness(session: session) == false)
        #expect(session.decoderState == .initialized)
    }

    @MainActor
    @Test func decodedFrameMonitorReportsNothingWithoutAPictureAndDetachesCleanly() {
        let session = VPPlaybackSession(muted: true)
        let monitor = KSPlayerEngine.DecodedFrameMonitor(session: session)
        #expect(monitor.monitors(session))
        #expect(!monitor.pollForNewDecodedFrame())
        monitor.detach()
        #expect(!monitor.monitors(session))
        #expect(!monitor.pollForNewDecodedFrame())
    }

    @MainActor
    @Test func decoderRebuildDropsTheOldFrameMonitorBeforeRebinding() {
        let session = VPPlaybackSession(muted: true)
        var monitor: KSPlayerEngine.DecodedFrameMonitor? = .init(session: session)
        var progressCount = 2

        KSPlayerEngine.resetDecodedFrameObservationAfterRebuild(
            monitor: &monitor,
            progressCount: &progressCount
        )

        #expect(monitor == nil)
        #expect(progressCount == 0)
    }

    @Test func continuousStallPolicyEscalatesWithoutTreatingBytesAsFrames() {
        #expect(PlayerVideoStallPolicy.action(
            phase: .continuousPlayback,
            playbackRequested: true,
            userPaused: false,
            didDecodeNewVideoFrame: false,
            elapsedWithoutVideoFrame: 3,
            recoveryAttempts: 0
        ) == .markBuffering)
        #expect(PlayerVideoStallPolicy.action(
            phase: .continuousPlayback,
            playbackRequested: true,
            userPaused: false,
            didDecodeNewVideoFrame: false,
            elapsedWithoutVideoFrame: 8,
            recoveryAttempts: 0
        ) == .replay)
        #expect(PlayerVideoStallPolicy.action(
            phase: .continuousPlayback,
            playbackRequested: true,
            userPaused: false,
            didDecodeNewVideoFrame: false,
            elapsedWithoutVideoFrame: 15,
            recoveryAttempts: 1
        ) == .rebuild)
        #expect(PlayerVideoStallPolicy.action(
            phase: .continuousPlayback,
            playbackRequested: true,
            userPaused: false,
            didDecodeNewVideoFrame: false,
            elapsedWithoutVideoFrame: 30,
            recoveryAttempts: 2
        ) == .failover)
    }

    @Test func decodedFrameProbeCannotRecoverUntilItHasProducedAFrame() {
        var isArmed = false

        #expect(!DecodedFrameProbeArmingPolicy.shouldEvaluateStall(
            isArmed: isArmed,
            didDecodeNewVideoFrame: false
        ))
        isArmed = DecodedFrameProbeArmingPolicy.nextArmedState(
            isArmed: isArmed,
            didDecodeNewVideoFrame: false
        )
        #expect(!isArmed)

        isArmed = DecodedFrameProbeArmingPolicy.nextArmedState(
            isArmed: isArmed,
            didDecodeNewVideoFrame: true
        )
        #expect(isArmed)
        #expect(DecodedFrameProbeArmingPolicy.nextArmedState(
            isArmed: isArmed,
            didDecodeNewVideoFrame: false
        ))
        #expect(!DecodedFrameProbeArmingPolicy.shouldEvaluateStall(
            isArmed: isArmed,
            didDecodeNewVideoFrame: true
        ))
        #expect(DecodedFrameProbeArmingPolicy.shouldEvaluateStall(
            isArmed: isArmed,
            didDecodeNewVideoFrame: false
        ))
    }

    @Test func newVideoFrameOrUserPauseSuppressesRecovery() {
        #expect(PlayerVideoStallPolicy.action(
            phase: .continuousPlayback,
            playbackRequested: true,
            userPaused: false,
            didDecodeNewVideoFrame: true,
            elapsedWithoutVideoFrame: 60,
            recoveryAttempts: 2
        ) == .none)
        #expect(PlayerVideoStallPolicy.action(
            phase: .continuousPlayback,
            playbackRequested: true,
            userPaused: true,
            didDecodeNewVideoFrame: false,
            elapsedWithoutVideoFrame: 60,
            recoveryAttempts: 2
        ) == .none)
    }
}

@Suite("Playback Service Concurrency")
struct PlaybackServiceConcurrencyTests {
    @Test @MainActor func audioSessionConfigurationLeavesMainBeforePerformingBlockingWork() async throws {
        let queue = AudioSessionWorkQueue()
        let probe = AudioSessionWorkProbe()
        try await queue.perform { complete in
            probe.append(Thread.isMainThread ? "main" : "worker")
            complete(.success(()))
        }
        #expect(probe.events == ["worker"])
    }

    @Test func audioSessionTransitionsWaitForActivationCompletionNotJustSubmission() async throws {
        let transitions = AudioSessionTransitionQueue()
        let work = AudioSessionWorkQueue()
        let probe = AudioSessionWorkProbe()
        let first = Task {
            await transitions.perform {
                do {
                    try await work.perform { complete in
                        probe.hold(complete)
                    }
                    probe.append("first-complete")
                } catch { probe.append("unexpected-error") }
            }
        }
        for _ in 0..<1_000 {
            if probe.hasPendingCompletion { break }
            try? await Task.sleep(for: .milliseconds(1))
        }
        // Always release a held continuation, even if a later assertion fails.
        defer { probe.finish(.success(())) }
        #expect(probe.hasPendingCompletion)
        let second = Task {
            await transitions.perform {
                do {
                    try await work.perform { complete in
                        probe.append("second-start")
                        complete(.success(()))
                    }
                    probe.append("second-complete")
                } catch { probe.append("unexpected-error") }
            }
        }
        try? await Task.sleep(for: .milliseconds(30))
        #expect(probe.events == ["first-start"])
        probe.finish(.success(()))
        await first.value
        await second.value
        #expect(probe.events == ["first-start", "first-complete", "second-start", "second-complete"])
    }

    @Test func audioSessionWorkPropagatesConfigurationAndActivationErrors() async {
        let queue = AudioSessionWorkQueue()
        await #expect(throws: AudioSessionActivationError.self) {
            try await queue.perform { complete in
                complete(.failure(AudioSessionActivationError.notActivated))
            }
        }
    }

    #if !os(macOS)
    @Test func audioSessionActivationRequiresSuccessAndPreservesTheSystemError() throws {
        try AudioSessionConfigurator.activationResult(activated: true, error: nil).get()
        #expect(throws: AudioSessionActivationError.self) {
            try AudioSessionConfigurator.activationResult(activated: false, error: nil).get()
        }
        let error = NSError(domain: "AudioSessionTest", code: 42)
        for activated in [false, true] {
            do {
                try AudioSessionConfigurator.activationResult(activated: activated, error: error).get()
                Issue.record("An activation error must not become success")
            } catch let received as NSError {
                #expect(received.domain == error.domain)
                #expect(received.code == error.code)
            }
        }
    }
    #endif

    @Test func audioSessionTransitionQueueDoesNotInterleaveSuspendingTransitions() async {
        let queue = AudioSessionTransitionQueue()
        let recorder = PlaybackTransitionRecorder()

        let first = Task {
            await queue.perform {
                await recorder.append("first-start")
                try? await Task.sleep(for: .milliseconds(30))
                await recorder.append("first-end")
            }
        }
        for _ in 0..<100 {
            if await recorder.contains("first-start") { break }
            try? await Task.sleep(for: .milliseconds(1))
        }
        let second = Task {
            await queue.perform {
                await recorder.append("second-start")
                await recorder.append("second-end")
            }
        }

        await first.value
        await second.value
        let events = await recorder.snapshot()
        #expect(events == [
            "first-start",
            "first-end",
            "second-start",
            "second-end",
        ])
    }

    @Test func frameCaptureNeverStartsAnImageGeneratorForRemotePlayback() async throws {
        let remoteAsset = AVURLAsset(url: try #require(URL(string: "https://cdn.example.com/movie.mp4")))
        let localAsset = AVURLAsset(url: URL(fileURLWithPath: "/tmp/vpstudio-frame-source.mp4"))

        #expect(FrameCaptureService.shouldUseImageGenerator(for: remoteAsset) == false)
        #expect(FrameCaptureService.shouldUseImageGenerator(for: localAsset))
        let capture = await FrameCaptureService.captureAVPlayerFrameJPEG(
            asset: remoteAsset,
            at: .zero
        )
        #expect(capture == nil)
    }
}

private final class AudioSessionWorkProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []
    private var completion: AudioSessionWorkQueue.Completion?
    private var finishedResult: Result<Void, Error>?

    var events: [String] {
        lock.lock(); defer { lock.unlock() }
        return values
    }

    var hasPendingCompletion: Bool {
        lock.lock(); defer { lock.unlock() }
        return completion != nil
    }

    func append(_ value: String) {
        lock.lock(); defer { lock.unlock() }
        values.append(value)
    }

    func hold(_ completion: @escaping AudioSessionWorkQueue.Completion) {
        lock.lock()
        values.append("first-start")
        let result = finishedResult
        if result == nil { self.completion = completion }
        lock.unlock()
        if let result { completion(result) }
    }

    func finish(_ result: Result<Void, Error>) {
        lock.lock()
        let pending = completion
        completion = nil
        finishedResult = result
        lock.unlock()
        pending?(result)
    }
}

private actor PlaybackTransitionRecorder {
    private var values: [String] = []

    func append(_ value: String) {
        values.append(value)
    }

    func contains(_ value: String) -> Bool {
        values.contains(value)
    }

    func snapshot() -> [String] {
        values
    }
}
