import CoreVideo
import Foundation
import Testing
import UIKit
@testable import VPStudio

@Suite("Mid-film playback recovery", .serialized)
@MainActor
struct PlaybackRecoveryTests {
    @Test func replacingAHeldOpenCancelsItsReaderBeforeTheNextRead() async throws {
        HeldOpenProtocol.reset()
        let url = try #require(URL(string: "https://1.1.1.1/fixture.mp4"))
        let session = VPPlaybackSession(muted: true)
        let request = VPPlaybackSession.Request(stream: .nativeLocal(url))
        session.isMuted = true
        session.sourceConfiguration.protocolClasses = [HeldOpenProtocol.self]
        defer { session.shutdown() }
        session.prepare(request)
        try #require(await NativeEngineFixtures.wait(5) { HeldOpenProtocol.events == ["read"] })
        session.prepare(request)
        try #require(await NativeEngineFixtures.wait(5) { HeldOpenProtocol.events.filter { $0 == "read" }.count == 2 })
        #expect(HeldOpenProtocol.events == ["read", "cancel", "read"])
        session.shutdown()
        #expect(await NativeEngineFixtures.wait(3) { HeldOpenProtocol.events == ["read", "cancel", "read", "cancel"] })
    }

    private func mount(_ session: VPPlaybackSession) throws -> UIView {
        session.isMuted = true
        let window = try VPSessionFixture.requireDisplayWindow()
        let view = session.view
        view.frame = CGRect(x: 0, y: 0, width: 320, height: 180)
        window.addSubview(view)
        view.layoutIfNeeded()
        return view
    }

    @Test func eachPreparationForwardsTheSelectedHardwarePolicy() async throws {
        let session = VPPlaybackSession(muted: true)
        let url = try NativeEngineFixtures.url("NativeSeekM2TS.m2ts")
        let view = try mount(session)
        defer { session.shutdown(); view.removeFromSuperview() }
        for enabled in [false, true] {
            session.hardwareDecodingEnabled = enabled
            session.prepare(.init(stream: .nativeLocal(url)))
            try #require(await NativeEngineFixtures.wait(10) { session.isReadyToPlay })
            #expect(session.hardwareDecodingEnabled == enabled)
        }
    }

    @Test(arguments: [false, true])
    func pausedReconnectHonorsTheLatestTransportRequest(play: Bool) async throws {
        let url = try NativeEngineFixtures.url("NativeSeekM2TS.m2ts")
        let request = VPPlaybackSession.Request(stream: .nativeLocal(url), start: 6.7)
        let session = VPPlaybackSession(muted: true)
        let view = try mount(session)
        defer { session.shutdown(); view.removeFromSuperview() }
        var requested = false
        let result = await PlayerViewStatePolicy.preparePausedRecovery(player: session, target: 6.7,
            begin: { session.prepare(request); requested = play }, isCurrent: { true },
            playRequested: { requested })
        try #require(result.clearsPendingRecovery)
        if play {
            #expect(result == .play)
            #expect(!result.confirmsCheckpoint)
            session.play()
            #expect(await NativeEngineFixtures.wait(5) { session.isPlaying && session.currentTime > 6.85 })
        } else {
            #expect(result == .picture)
            #expect(result.confirmsCheckpoint)
            #expect(!session.isPlaying)
            #expect(session.displayedPicture().flatMap(ContainerFixtures.frameNumber) == 34)
        }
    }

    @Test func pausedRecoveryTimeoutDoesNotConfirmThePreviewClock() async throws {
        let session = VPPlaybackSession(muted: true)
        session.isMuted = true
        defer { session.shutdown() }
        let result = await PlayerViewStatePolicy.preparePausedRecovery(player: session, target: 6.7,
            maximumPollCount: 1, begin: {}, isCurrent: { true }, playRequested: { false })
        #expect(result == .timedOut)
        #expect(!result.clearsPendingRecovery)
        let owner = PlaybackCheckpointIdentity(streamID: "fixture", episodeID: nil, preparationID: UUID())
        var hold = PlayerSeekCheckpoint()
        let request = hold.begin(owner: owner, from: 2.4, to: 6.7)
        hold.resolve(request, owner: owner, acknowledgedPosition: result.confirmsCheckpoint ? 6.7 : nil, tolerance: 0.05)
        #expect(hold.heldPosition(for: owner) == 2.4)
        let superseded = await PlayerViewStatePolicy.preparePausedRecovery(player: session, target: 6.7,
            begin: {}, isCurrent: { false }, playRequested: { true })
        #expect(superseded == .superseded)
    }

    @Test func mountedPausedRendererDoesNotAdvanceUntilTheSeekPictureArrives() async throws {
        let session = VPPlaybackSession(muted: true)
        let view = try mount(session)
        defer { session.shutdown(); view.removeFromSuperview() }
        session.prepare(.init(stream: .nativeLocal(try NativeEngineFixtures.url("NativeSeekM2TS.m2ts"))))
        try #require(await NativeEngineFixtures.wait(10) { session.isReadyToPlay && session.hasDisplayedPicture })
        let first = try #require(session.displayedPicture())
        let generation = session.renderedVideoFrameGeneration
        #expect(session.pollNewDisplayedFrame())
        #expect(!session.pollNewDisplayedFrame())
        #expect(session.renderedVideoFrameGeneration == generation)
        #expect(!DisplayedPictureProbe.changed(from: first, to: session.displayedPicture()))

        var result: Bool?
        var frameAtCompletion: Double?
        session.seek(to: 6.7) { success in
            frameAtCompletion = session.displayedPicture().flatMap(ContainerFixtures.frameNumber)
            result = success
        }
        try #require(await NativeEngineFixtures.wait(5) { result != nil })
        #expect(result == true)
        #expect(frameAtCompletion == 34)
        #expect(session.pollNewDisplayedFrame())
        #expect(!session.pollNewDisplayedFrame())
        #expect(session.renderedVideoFrameGeneration == generation + 1)
        #expect(DisplayedPictureProbe.changed(from: first, to: session.displayedPicture()))
    }

    private func picture() throws -> CVPixelBuffer {
        var picture: CVPixelBuffer?
        let result = CVPixelBufferCreate(nil, 16, 16, kCVPixelFormatType_32BGRA, nil, &picture)
        try #require(result == kCVReturnSuccess)
        return try #require(picture)
    }

    @Test func advancingClockCannotDisguiseAFrozenPicture() throws {
        let first = try picture(), next = try picture()
        var probe = DisplayedPictureProbe()
        let initial = probe.poll(first)
        let repeated = probe.poll(first)
        #expect(initial)
        #expect(!repeated)
        #expect(PlayerVideoStallPolicy.action(phase: .continuousPlayback, playbackRequested: true,
            userPaused: false, didDecodeNewVideoFrame: repeated, elapsedWithoutVideoFrame: 15,
            recoveryAttempts: 1) == .rebuild)
        let unavailable = probe.poll(nil)
        let restored = probe.poll(first)
        let pausedSeek = probe.poll(next)
        #expect(!unavailable && !restored && pausedSeek)
    }

    @Test func refillAndSeekBelongToTheEngineNotTheVideoWatchdogs() {
        #expect(VPPlaybackSession.defersVideoRecovery(state: .buffering, seekPending: false))
        #expect(VPPlaybackSession.defersVideoRecovery(state: .playing, seekPending: true))
        #expect(!VPPlaybackSession.defersVideoRecovery(state: .playing, seekPending: false))
    }

    @Test func neitherPlayNorElapsedTimeProvesTheSkipLanded() {
        let owner = PlaybackCheckpointIdentity(streamID: "owned", episodeID: "s2e1", preparationID: UUID())
        for state in [NativeEnginePlayer.State.playing, .paused] {
            var hold = PlayerSeekCheckpoint()
            let request = hold.begin(owner: owner, from: 17, to: 95)
            #expect(VPPlaybackSession.seekResult(state: state, pictureChanged: false, elapsed: 0.2) == nil)
            let timeout = VPPlaybackSession.seekResult(state: state, pictureChanged: false, elapsed: 1.6)
            #expect(timeout == false)
            hold.resolve(request, owner: owner, acknowledgedPosition: timeout == true ? 95 : nil, tolerance: 0.05)
            #expect(hold.heldPosition(for: owner) == 17)
            #expect(hold.unreachedTarget(for: owner) == 95)
            #expect(VPPlaybackSession.seekResult(state: state, pictureChanged: true, elapsed: 0.2) == true)
        }
    }

    /// A frame step's paused seek always presents a new picture, so a slow
    /// presentation is not a failed step: candidate 37 showed "landed false"
    /// once in a loaded run when the ordinary 1.5 s grace ran out. Ordinary
    /// skips, and a step that is no longer paused, keep the short grace.
    @Test func aFrameStepWaitsForItsPictureUpToTheNoProgressLimit() {
        let limit = NativeEnginePlayer.noProgressTimeout
        let step = VPPlaybackSession.seekPictureWait(frameStep: true, state: .paused, noProgressLimit: limit)
        #expect(step == limit && step > VPPlaybackSession.seekPictureGrace)
        #expect(VPPlaybackSession.seekResult(state: .paused, pictureChanged: false, elapsed: 1.6, grace: step) == nil)
        #expect(VPPlaybackSession.seekResult(state: .paused, pictureChanged: false, elapsed: limit, grace: step) == false)
        #expect(VPPlaybackSession.seekResult(state: .paused, pictureChanged: true, elapsed: 1.6, grace: step) == true)
        for (frameStep, state) in [(false, NativeEnginePlayer.State.paused), (false, .playing), (true, .playing)] {
            #expect(VPPlaybackSession.seekPictureWait(frameStep: frameStep, state: state, noProgressLimit: limit)
                == VPPlaybackSession.seekPictureGrace)
        }
    }

    /// A slow link is not a failed skip. While the engine is still fetching
    /// the target there is no verdict, however long it takes: a paused +2:00
    /// skip on a link that took 3.5 s showed "Couldn't seek" after 1.5 s and
    /// kept the old saved position, although the target picture then arrived.
    @Test func aSkipStillBeingFetchedIsNeitherLandedNorFailed() {
        for state in [NativeEnginePlayer.State.buffering, .opening] {
            for waited in [0.2, 1.6, 20.0] {
                #expect(VPPlaybackSession.seekResult(state: state, pictureChanged: false, elapsed: waited) == nil)
                // A picture seen before the engine settles is not the verdict yet either.
                #expect(VPPlaybackSession.seekResult(state: state, pictureChanged: true, elapsed: waited) == nil)
            }
        }
        // The engine giving up is a failure at once.
        let dead = NativeEnginePlayer.State.failed("The stream stopped responding.")
        #expect(VPPlaybackSession.seekResult(state: dead, pictureChanged: false, elapsed: 0) == false)
        #expect(VPPlaybackSession.seekResult(state: dead, pictureChanged: true, elapsed: 0) == false)
        // Settled with no new picture: unconfirmed only after the grace
        // period, which is counted from settling, not from the request.
        let grace = VPPlaybackSession.seekPictureGrace
        #expect(VPPlaybackSession.seekResult(state: .paused, pictureChanged: false, elapsed: grace - 0.1) == nil)
        #expect(VPPlaybackSession.seekResult(state: .paused, pictureChanged: false, elapsed: grace) == false)
        #expect(VPPlaybackSession.seekResult(state: .paused, pictureChanged: true, elapsed: 30) == true)
    }

    @Test func deliveryErrorPreservesTheLastViewerRequestUntilReconnect() {
        let playing = PlayerViewStatePolicy.ksPlaybackIntent(after: .error, currentIntent: true)
        #expect(playing)
        let paused = PlayerViewStatePolicy.ksPlaybackIntent(after: .paused, currentIntent: playing)
        #expect(!paused)
        #expect(!PlayerViewStatePolicy.ksPlaybackIntent(after: .error, currentIntent: paused))
        #expect(PlayerMidPlaybackRecovery.resumePosition(lastPlayed: 180, duration: 720, priorRecoveries: 0) == 178)
    }

    @Test func nextEpisodeConsumesOneOutgoingScrobbleAtTheProtectedClock() {
        var session = PlayerScrobbleSession()
        let owner = PlaybackCheckpointIdentity(streamID: "owned", episodeID: "s2e1", preparationID: UUID())
        session.start(episodeID: owner.episodeID)
        var hold = PlayerSeekCheckpoint()
        _ = hold.begin(owner: owner, from: 174, to: 200)
        let lastPresented = hold.heldPosition(for: owner) ?? 200
        let stop = session.takeStop(for: owner.episodeID, advancingTo: "s2e2", at: lastPresented, duration: 200)
        #expect(stop == .init(episodeID: "s2e1", progress: 87))
        let duplicate = session.takeStop(for: owner.episodeID, at: 200, duration: 200)
        #expect(duplicate == nil)
        session.start(episodeID: "s2e2")
        let stale = session.takeStop(for: owner.episodeID, at: 200, duration: 200)
        let close = session.takeStop(for: "s2e2", at: 12, duration: 100)
        #expect(stale == nil)
        #expect(close == .init(episodeID: "s2e2", progress: 12))
    }
}

private final class HeldOpenProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var log = [String]()
    static var events: [String] { lock.withLock { log } }
    static func reset() { lock.withLock { log.removeAll() } }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { Self.lock.withLock { Self.log.append("read") } }
    override func stopLoading() { Self.lock.withLock { Self.log.append("cancel") } }
}
