import Foundation
import Testing
@testable import VPStudio

@Suite("PlayerBufferingPolicy - Buffering Text")
struct PlayerBufferingPolicyBufferingTextTests {

    @Test(arguments: [0.0, 0.004, 0.42, 1.0, 1.999, -0.2, .nan, .infinity])
    func outOfPlayableDataShowsAnIndeterminateStatus(bufferedAhead: TimeInterval) {
        #expect(PlayerBufferingPolicy.surfaceFeedbackText(
            playbackState: .buffering,
            hasPlayedOnce: true,
            bufferedSecondsAhead: bufferedAhead
        ) == "Buffering…")
    }

    @Test
    func surfaceFeedbackAppearsOnlyForMidPlaybackRebuffering() {
        for state in [PlayerPlaybackState.preparing, .playing, .failed] {
            #expect(PlayerBufferingPolicy.surfaceFeedbackText(
                playbackState: state, hasPlayedOnce: true, bufferedSecondsAhead: 0
            ) == nil)
        }
        #expect(PlayerBufferingPolicy.surfaceFeedbackText(
            playbackState: .buffering, hasPlayedOnce: false, bufferedSecondsAhead: 0
        ) == nil)
    }

    @Test(arguments: [2.0, 2.1, 60.0])
    func playableDataAheadDoesNotPromiseAReadyPicture(bufferedAhead: TimeInterval) throws {
        let status = try #require(PlayerBufferingPolicy.surfaceFeedbackText(
            playbackState: .buffering,
            hasPlayedOnce: true,
            bufferedSecondsAhead: bufferedAhead
        ))
        #expect(status == "Resuming playback…")
        #expect(!status.localizedCaseInsensitiveContains("ready"))
        #expect(!status.contains("%"))
    }

    @Test
    func queuedBytesAloneCannotExitBuffering() {
        #expect(!PlayerBufferingPolicy.canExitBuffering(
            didAdvancePlaybackTime: false,
            didDecodeNewVideoFrame: false
        ))
        #expect(PlayerBufferingPolicy.canExitBuffering(
            didAdvancePlaybackTime: true,
            didDecodeNewVideoFrame: false
        ))
        #expect(PlayerBufferingPolicy.canExitBuffering(
            didAdvancePlaybackTime: false,
            didDecodeNewVideoFrame: true
        ))
    }
}

@Suite("PlayerBufferingPolicy - Quality Change Toast")
struct PlayerBufferingPolicyQualityChangeToastTests {

    @Test
    func qualityChangeMessageWithDifferentQualitiesReturnsFormattedString() {
        let message = PlayerBufferingPolicy.qualityChangeMessage(from: "1080p", to: "4K")
        #expect(message == "Quality: 1080p \u{2192} 4K")
    }

    @Test
    func qualityChangeMessageWithSameQualitiesReturnsNil() {
        let message = PlayerBufferingPolicy.qualityChangeMessage(from: "1080p", to: "1080p")
        #expect(message == nil)
    }

    @Test
    func qualityChangeMessageFromHDRToSDR() {
        let message = PlayerBufferingPolicy.qualityChangeMessage(from: "HDR", to: "SDR")
        #expect(message == "Quality: HDR \u{2192} SDR")
    }

    @Test
    func qualityChangeMessageDurationIsThreeSeconds() {
        #expect(PlayerBufferingPolicy.qualityToastDuration == 3.0)
    }
}

@Suite("PlayerBufferingPolicy - Controls Lock")
struct PlayerBufferingPolicyControlsLockTests {

    @Test
    func showsControlsLockAlwaysTrue() {
        #expect(PlayerBufferingPolicy.showsControlsLock == true)
    }
}

@MainActor
@Suite("Windowed buffering recovery")
struct PlayerBufferingRecoveryTests {
    private typealias Offer = PlayerBufferingPolicy.Recovery
    private typealias Context = PlayerSourceChoicePolicy.WindowedContext

    @Test func compatibilityUsesTheDecoderDecisionNotAStaleRange() {
        for seconds in [0.0, 2, 3.99, 4, 35] {
            for ready in [false, true] {
                let message = PlayerBufferingPolicy.surfaceFeedbackText(playbackState: .buffering, hasPlayedOnce: true,
                    bufferedSecondsAhead: seconds, decoderReady: ready)
                #expect(message == (ready ? "Resuming playback…" : "Buffering…"))
            }
        }
        let engine = VPPlayerEngine()
        engine.compatibilityBufferReady = true
        engine.resetSessionState()
        #expect(engine.compatibilityBufferReady == nil)
    }

    @Test func readySearchNeedsAnOwnedOnlineTargetAndNeverDisplacesQueuedChoices() throws {
        let stream = StreamInfo(streamURL: try #require(URL(string: "https://fixture.invalid/opaque")),
            quality: .uhd4k, codec: .h265, audio: .aac, source: .webDL, hdr: .hdr10,
            fileName: "North.2160p.HEVC.mkv", sizeBytes: nil, debridService: "fixture")
        let ambiguous = PlayerSessionRequest(stream: stream, mediaTitle: "North", mediaId: "tt1234567")
        #expect(PlayerInSessionSourceTarget(session: ambiguous, episodeID: nil) == nil)
        let session = PlayerSessionRequest(stream: stream, mediaTitle: "North", mediaId: "movie-tmdb-12")
        let target = try #require(PlayerInSessionSourceTarget(session: session, episodeID: nil))
        for scope: PlaybackSessionScope in [.downloadsOnly, .cloudTransfer, .serverHistory, .standard] {
            let context = Context(sourceID: stream.id, sourceRevision: UUID(), episodeID: nil, scope: scope)
            #expect(Offer(context: context, hasQueuedVersion: false, finder: nil) == nil)
            let search = Offer(context: context, hasQueuedVersion: false, finder: target)
            #expect((search?.finder == target) == (scope == .standard))
            let queue = try #require(Offer(context: context, hasQueuedVersion: true, finder: target))
            #expect(queue.finder == nil && queue.title == "Choose Version")
            let changed = Context(sourceID: stream.id, sourceRevision: UUID(), episodeID: nil, scope: scope)
            #expect(queue != Offer(context: changed, hasQueuedVersion: true, finder: nil))
        }
    }

    @Test func briefStallsCannotExposeTheDelayedOffer() async throws {
        let context = Context(sourceID: "file", sourceRevision: UUID(), episodeID: "s1e2", scope: .standard)
        let offer = try #require(Offer(context: context, hasQueuedVersion: true, finder: nil))
        let pending = Task { await offer.afterDelay() }
        await Task.yield()
        pending.cancel()
        #expect(await pending.value == nil)
    }

    @Test func theButtonRechecksTheLiveSourceAndOnlyOpensTheGuardedPicker() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let player = try String(contentsOf: root.appending(path: "VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        let start = try #require(player.range(of: "private var bufferingRecovery:"))
        let end = try #require(player.range(of: "private var playerSurfaceFeedbackOverlay:", range: start.upperBound..<player.endIndex))
        let route = player[start.lowerBound..<end.lowerBound]
        for check in ["playbackState == .buffering, hasPlayedOnce, isPlaybackRequestedByUser",
                      "engine.isBuffering, !engine.isPlaying", "!hasUnsettledSeekForAutomaticNext",
                      "showsTransportDeck", "isWindowedNextSourceRecoverySurface", "ownsWindowedSource(context",
                      "guard bufferingRecovery == offer", "dockPage = .versions(offer.context)",
                      "isShowingPlaybackOptionsPopover = true"] {
            #expect(route.contains(check))
        }
        #expect(!route.contains("switchToStream(") && !route.contains("startPlaybackPreparation("))
        #expect(player.contains("stalledFinderTarget == search?.target"))
        #expect(player.contains("isShowingPlaybackOptionsPopover, dockPage == .versions(windowedSourceContext)"))
        #expect(player.contains("let ready = layer.isReadyToPlay && [.playing, .paused, .ended].contains(layer.state)"))
        #expect(player.contains("decoderReady: usesCompatibility ? (engine.compatibilityBufferReady ?? false) : nil"))
    }
}
