import Foundation
import Testing
import UIKit
@testable import VPStudio

/// A refused or dropped connection can be recorded before the readiness wait
/// starts: the session begins reading as soon as it is prepared. The wait must
/// count from the caller's mark, or the failure reads as a decode error and
/// startup never earns a renewed link.
///
/// The failing sessions open a file that isn't media, so they fail on the
/// file itself ("unsupported format"); the delivery failure is recorded the
/// way VPStudio Player records a refused connection.
@Suite("VPStudio Player readiness after a failed delivery", .serialized)
@MainActor
struct KSDeliveryFailureReadinessTests {
    @Test func aConnectionRefusedBeforeTheWaitIsReportedAsDeliveryNotDecoding() async throws {
        let mark = NativeEngineFallback.recordedCount
        refuseConnection()
        let session = try await failedSession()
        defer { session.shutdown() }

        await #expect(throws: NativeStreamDeliveryIssue.interrupted) {
            try await KSPlayerEngine.waitUntilReady(session: session, timeout: 2,
                pollInterval: .milliseconds(20), fallbackMark: mark, failureMessage: { "couldn't be opened" })
        }
    }

    /// The film can show a picture and fail before the wait looks. The latched
    /// start must not report that film ready: nobody would handle the failure.
    @Test func aFilmThatStartedAndThenFailedIsNotReady() async throws {
        let session = try await failedSession()
        defer { session.shutdown() }
        var states: [PlayerPlaybackState] = []
        await #expect(throws: PlayerEngineError.self) {
            try await KSPlayerEngine.waitUntilReady(session: session, timeout: 2, pollInterval: .milliseconds(20),
                hasStartedSignal: { true }, onState: { state, _ in states.append(state) }, failureMessage: { "stopped" })
        }
        #expect(!states.contains(.playing))
    }

    @Test func withoutTheCallersMarkTheSameRefusalReadsAsADecodeError() async throws {
        // The headset's "decode error" for a server refusing connections: the
        // wait took its own mark after the failure had been recorded.
        refuseConnection()
        let session = try await failedSession()
        defer { session.shutdown() }

        do {
            try await KSPlayerEngine.waitUntilReady(session: session, timeout: 2,
                pollInterval: .milliseconds(20), failureMessage: { "couldn't be opened" })
            Issue.record("A failed session must not report ready.")
        } catch let PlayerEngineError.initializationFailed(kind, message) {
            #expect(kind == .ksPlayer && message.contains("decode error"))
        }
    }

    @Test func anOlderDeliveryFailureDoesNotRelabelThisFilesOwnError() async throws {
        refuseConnection()
        let mark = NativeEngineFallback.recordedCount
        // This attempt fails on the file itself, after the older refusal.
        let session = try await failedSession()
        defer { session.shutdown() }
        let event = try #require(NativeEngineFallback.events.last)
        #expect(!event.reason.isTemporary, "\(event.reason)")

        do {
            try await KSPlayerEngine.waitUntilReady(session: session, timeout: 2,
                pollInterval: .milliseconds(20), fallbackMark: mark, failureMessage: { "bad frame" })
            Issue.record("A failed session must not report ready.")
        } catch let PlayerEngineError.initializationFailed(kind, message) {
            #expect(kind == .ksPlayer && message.contains("decode error"))
        }
    }

    @Test func aStartWithNothingBufferedIsTheServersFaultNotTheDecoders() async throws {
        // On the headset a slow CDN node read as "did not produce progressing
        // video frames": a decoder failure, which never earns a renewed link.
        let body = try Data(contentsOf: try NativeEngineFixtures.url("WatchTogetherSilent.mp4"))
        let server = try NativeMediaMultiFixtureServer(resources: ["/dld/clip": body])
        let origin = try server.start()
        defer { server.stop() }
        let remote = Fixtures.stream(url: origin.appendingPathComponent("dld/clip").absoluteString,
                                     fileName: "Remote.Clip.mp4").markingTrustedConfiguredServerURL()
        let session = VPPlaybackSession(muted: true)
        defer { session.shutdown() }
        #expect(!KSPlayerEngine.startupWasStarved(nil))
        session.prepare(.init(stream: remote))
        #expect(KSPlayerEngine.startupWasStarved(session), "a network source with nothing read yet")

        let deadline = Date().addingTimeInterval(8)
        while KSPlayerEngine.startupWasStarved(session), Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(!KSPlayerEngine.startupWasStarved(session),
                "once video is read ahead (or the file is read to its end), a missing picture is the decoder's")
    }

    @Test func aLocalFileIsNeverCalledStarved() async throws {
        let session = VPPlaybackSession(muted: true)
        defer { session.shutdown() }
        session.prepare(.init(stream: .nativeLocal(try NativeEngineFixtures.url("NativeMediaTwoEpisodes.mkv"))))
        #expect(!KSPlayerEngine.startupWasStarved(session), "no server to wait on")
    }

    private var refusedStream: StreamInfo {
        StreamInfo(streamURL: URL(string: "https://1.1.1.1/x")!, quality: .hd1080p, codec: .h264, audio: .unknown,
            source: .unknown, hdr: .sdr, fileName: "Fixture.mkv", sizeBytes: nil, debridService: "torbox")
    }

    /// What VPStudio Player records when the server refuses the connection.
    private func refuseConnection() {
        NativeEngineFallback.record(stream: refusedStream, error: NativeMediaInput.Failure.streamDelivery(.interrupted))
    }

    /// A session that failed to open a file that isn't media.
    private func failedSession() async throws -> VPPlaybackSession {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ks-delivery-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("NotMedia.mkv")
        try Data(repeating: 0x5A, count: 256 * 1024).write(to: file)
        let session = VPPlaybackSession(muted: true)
        session.prepare(.init(stream: .nativeLocal(file)))
        #expect(await NativeEngineFixtures.wait(10) { session.decoderState == .error }, "\(session.state)")
        return session
    }
}

/// Startup through VPStudio Player's session: readiness needs progressing
/// pictures, a refused bookmark surfaces as a position mismatch, Play can
/// arrive while the file opens, and a rebuild keeps the viewer's choices.
@Suite("VPStudio Player session startup", .serialized)
@MainActor
struct VPPlaybackSessionStartupTests {
    private func mounted(_ session: VPPlaybackSession) throws -> () -> Void {
        // Displayed-picture queries only answer for a layer that's on screen.
        let window = try VPSessionFixture.requireDisplayWindow()
        session.view.frame = CGRect(x: 0, y: 0, width: 320, height: 180)
        window.addSubview(session.view)
        return { session.shutdown(); session.view.removeFromSuperview() }
    }

    @Test func readinessNeedsProgressingPicturesAndThenReportsPlaying() async throws {
        let session = VPPlaybackSession(muted: true)
        let cleanup = try mounted(session)
        defer { cleanup() }
        var states: [PlayerPlaybackState] = []
        session.prepare(.init(stream: .nativeLocal(try NativeEngineFixtures.url("NativeMediaTwoEpisodes.mkv")),
                              autoplay: true))
        try await KSPlayerEngine.waitUntilReady(session: session, timeout: 12, pollInterval: .milliseconds(50),
            onState: { state, _ in states.append(state) }, failureMessage: { nil })
        #expect(states.last == .playing && states.first == .preparing, "\(states)")
        #expect(session.hasDisplayedPicture && session.decoderState == .bufferFinished)
        #expect(session.isReadyToPlay && session.hasStartedPlaying)
    }

    /// The headset keeps the decoder during an opening, too. The opening ends sooner than the player's tries, and must not
    /// then speak of a slow source.
    @Test func anOpeningWithoutItsDecoderSaysSo() async throws {
        let session = VPPlaybackSession(muted: true)
        let cleanup = try mounted(session)
        defer { cleanup() }
        session.engine.mayDecode = { true }
        session.engine.rendererTrouble = { [weak engine = session.engine] _ in
            (engine?.enqueuedVideoFrames ?? 0) > 0 ? .needsFlush("Operation Interrupted") : .none
        }
        session.prepare(.init(stream: .nativeLocal(try NativeEngineFixtures.url("NativeMediaTwoEpisodes.mkv")), autoplay: true))
        do {
            try await KSPlayerEngine.waitUntilReady(session: session, timeout: 4, pollInterval: .milliseconds(50), failureMessage: { nil })
            Issue.record("A film without its picture must not report ready.")
        } catch let error as PlayerEngineError {
            #expect(session.isWaitingForDecoder, "\(session.diagnostics)")
            let line = PlayerViewErrorPresentationPolicy.displayMessage(for: error)
            #expect(PlayerViewStatePolicy.playbackFailureCopy(failures: [line]).summary == "The picture didn’t come back.", "\(line)")
        }
        // Without a loss the limit says what it always said.
        let idle = VPPlaybackSession(muted: true)
        defer { idle.shutdown() }
        await #expect(throws: PlayerEngineError.startupTimeout(.ksPlayer)) {
            try await KSPlayerEngine.waitUntilReady(session: idle, timeout: 0.3, pollInterval: .milliseconds(50), failureMessage: { nil })
        }
    }

    @Test func aFileThatOpensPausedIsReadyNotPausedByTheViewer() async throws {
        let session = VPPlaybackSession(muted: true)
        let cleanup = try mounted(session)
        defer { cleanup() }
        session.prepare(.init(stream: .nativeLocal(try NativeEngineFixtures.url("NativeMediaTwoEpisodes.mkv"))))
        #expect(await NativeEngineFixtures.wait(10) { session.state == .paused })
        #expect(session.decoderState == .readyToPlay)
        #expect(!KSPlayerEngine.readinessObservation(for: session.decoderState).hasStartedPlayback)
        session.play()
        #expect(await NativeEngineFixtures.wait(10) { session.decoderState == .bufferFinished })
        session.pause()
        #expect(await NativeEngineFixtures.wait(5) { session.decoderState == .paused })
    }

    @Test func playAskedForWhileTheFileOpensStartsPlayback() async throws {
        let session = VPPlaybackSession(muted: true)
        defer { session.shutdown() }
        session.prepare(.init(stream: .nativeLocal(try NativeEngineFixtures.url("NativeMediaTwoEpisodes.mkv"))))
        session.play()
        #expect(await NativeEngineFixtures.wait(10) { session.state == .playing }, "\(session.state)")
        #expect(await NativeEngineFixtures.wait(5) { session.currentTime > 0.3 })
    }

    @Test func aBookmarkFromAnotherEpisodeSurfacesAsAPositionMismatch() async throws {
        var request = VPPlaybackSession.Request(stream: .nativeLocal(try NativeEngineFixtures.url("NativeMediaTwoEpisodes.mkv")))
        request.start = 7
        request.rules.validate = { requested, chapters, duration in
            .outsideEpisode(requested: requested, duration: duration, episodeStart: chapters.first?.start ?? 0)
        }
        let session = VPPlaybackSession(muted: true)
        defer { session.shutdown() }
        session.prepare(request)
        do {
            try await KSPlayerEngine.waitUntilReady(session: session, timeout: 10, pollInterval: .milliseconds(50),
                                                    failureMessage: { nil })
            Issue.record("A refused bookmark must not start.")
        } catch let mismatch as PlayerSourcePositionMismatch {
            #expect(mismatch.requested == 7 && mismatch.authoredEpisodeStart == 0)
        }
        #expect(KSPlayerEngine.initialPositionMismatch(in: session) != nil)
    }

    @Test func aResumePastTheEndIsRefusedBeforeAnythingPlays() async throws {
        var request = VPPlaybackSession.Request(stream: .nativeLocal(try NativeEngineFixtures.url("NativeMediaTwoEpisodes.mkv")))
        KSPlayerEngine.configureInitialPosition(request: &request, resumeTarget: 3_600)
        #expect(request.start == 3_600 && request.rules.refusesStartAtEnd)
        let session = VPPlaybackSession(muted: true)
        defer { session.shutdown() }
        session.prepare(request)
        #expect(await NativeEngineFixtures.wait(10) { session.startRefusal != nil })
        let mismatch = try #require(KSPlayerEngine.initialPositionMismatch(in: session))
        #expect(mismatch.requested == 3_600 && mismatch.authoredEpisodeStart == nil)
        #expect(!session.hasStartedPlaying)
    }

    @Test func aRebuildReopensAtThePositionWithTheChosenSubtitle() async throws {
        let session = VPPlaybackSession(muted: true)
        defer { session.shutdown() }
        session.prepare(.init(stream: .nativeLocal(try NativeEngineFixtures.url("NativeMediaLateCaption.mkv")), start: 9))
        #expect(await NativeEngineFixtures.wait(10) { session.subtitles.tracks.count == 1 && session.isReadyToPlay })
        session.subtitles.select(session.subtitles.tracks.first)
        session.subtitles.delay = 0.25
        let chosen = try #require(session.subtitles.selected?.subtitleID)
        session.rebuild(at: 9)
        #expect(await NativeEngineFixtures.wait(10) { session.isReadyToPlay && session.subtitles.selected != nil })
        #expect(session.subtitles.selected?.subtitleID == chosen && session.subtitles.delay == 0.25)
        #expect(abs(session.currentTime - 9) < 0.5, "\(session.currentTime)")
        #expect(session.decoderState == .readyToPlay, "a paused session stays paused after a rebuild")
    }

    @Test func theContainersDefaultSubtitleShowsOnlyWhenAsked() async throws {
        let url = try NativeEngineFixtures.url("NativeMediaLateCaption.mkv")
        for asks in [false, true] {
            let session = VPPlaybackSession(muted: true)
            var request = VPPlaybackSession.Request(stream: .nativeLocal(url), start: 9)
            request.selectsDefaultSubtitle = asks
            session.prepare(request)
            #expect(await NativeEngineFixtures.wait(10) { session.isReadyToPlay })
            let track = try #require(session.subtitles.tracks.first as? NativeSubtitleTrack)
            #expect((session.subtitles.selected != nil) == (asks && track.isEnabled))
            session.shutdown()
        }
    }
}
