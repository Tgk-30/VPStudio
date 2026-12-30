import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@Suite("Source switch playhead handoff")
struct PlayerSourceSwitchHandoffTests {
    @Test func liveNativeClockWinsOverTheOlderTimelineTick() {
        let selection = 20.701534583
        #expect(PlayerSourceSwitchHandoff.ownedClock(livePosition: selection, timelinePosition: 20.502444541) == selection)
        #expect(PlayerSourceSwitchHandoff.ownedClock(livePosition: 0, timelinePosition: 20.5) == 0)
    }

    @Test(arguments: [nil as Double?, -1, .nan, .infinity])
    func unavailableLiveClockKeepsTheCurrentTimelineTarget(_ unavailable: Double?) {
        #expect(PlayerSourceSwitchHandoff.ownedClock(livePosition: unavailable, timelinePosition: 20.5) == 20.5)
    }

    @Test func sourceChangeRestartAndCheckpointShareTheOwnedPlaybackClock() throws {
        let root = TestSourceTree.url(#filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"),
                                encoding: .utf8)
        func section(_ start: String, before end: String) throws -> Substring {
            let first = try #require(source.range(of: start))
            let last = try #require(source.range(of: end, range: first.upperBound..<source.endIndex))
            return source[first.lowerBound..<last.lowerBound]
        }
        let handoff = try section("private func sourceSwitchHandoff(", before: "private func handlePlaybackProgressForAutoplay(")
        let sampler = try section("private var ownedSourceContinuationPosition:", before: "private var sourcePositionRestartAction:")
        let restart = try section("private func applySavedAVPlayerMode(", before: "private func restartInSavedAVPlayerAfterMenuDismissal(")
        let checkpoint = try section("private var stablePlaybackCheckpointTime:", before: "private var ownedKSPlaybackPosition:")
        #expect(handoff.contains("ownedPosition: ownedSourceContinuationPosition"))
        #expect(handoff.contains("requestsPlayback: isPlaybackRequestedByUser || playbackState == .failed"))
        let blocked = try #require(handoff.range(of: "if let recovery = currentSourcePositionRecovery {\n            return recovery.handoff(to: streamID)"))
        let capture = try #require(handoff.range(of: "return PlayerSourceSwitchHandoff.capture("))
        #expect(blocked.lowerBound < capture.lowerBound)
        #expect(sampler.contains("ownedKSPlaybackPosition"))
        #expect(restart.contains("ownedSourceContinuationPosition ?? engine.currentTime"))
        #expect(checkpoint.contains("ownedSourceContinuationPosition ?? engine.currentTime"))
    }

    @Test func takesLiveClockAndPauseIntentWithoutDurableResumeDecision() throws {
        let handoff = try #require(PlayerSourceSwitchHandoff.capture(
            from: "720p", to: "1080p", episodeID: "s1e18", ownedPosition: 452.75,
            pending: nil, hasEnded: false, requestsPlayback: false
        ))
        #expect(handoff.position == 452.75)
        #expect(!handoff.requestsPlayback)
        #expect(handoff.matches(streamID: "1080p", episodeID: "s1e18"))
        #expect(!handoff.matches(streamID: "720p", episodeID: "s1e18"))
        #expect(!handoff.matches(streamID: "1080p", episodeID: "s1e19"))
    }

    @Test func rapidChoiceUsesPreviousTargetButOnlyForTheSamePlayback() throws {
        let pending = try #require(PlayerSourceSwitchHandoff.capture(
            from: "A", to: "B", episodeID: "s2e4", ownedPosition: 87.25,
            pending: nil, hasEnded: false, requestsPlayback: false
        ))
        let rapid = PlayerSourceSwitchHandoff.capture(
            from: "B", to: "C", episodeID: "s2e4", ownedPosition: nil,
            pending: pending, hasEnded: false, requestsPlayback: true
        )
        #expect(rapid?.position == 87.25)
        #expect(rapid?.requestsPlayback == true)
        #expect(rapid?.matches(streamID: "C", episodeID: "s2e4") == true)
        #expect(PlayerSourceSwitchHandoff.capture(
            from: "B", to: "C", episodeID: "s2e5", ownedPosition: nil,
            pending: pending, hasEnded: false, requestsPlayback: true
        ) == nil)
        #expect(PlayerSourceSwitchHandoff.capture(
            from: "X", to: "C", episodeID: "s2e4", ownedPosition: nil,
            pending: pending, hasEnded: false, requestsPlayback: true
        ) == nil)
    }

    @Test func zeroAfterIntentionalSeekOverridesAnOlderPosition() {
        let pending = PlayerSourceSwitchHandoff.capture(
            from: "A", to: "B", episodeID: nil, ownedPosition: 400, pending: nil,
            hasEnded: false, requestsPlayback: true
        )
        let afterSeek = PlayerSourceSwitchHandoff.capture(
            from: "B", to: "C", episodeID: nil, ownedPosition: 0, pending: pending,
            hasEnded: false, requestsPlayback: false
        )
        #expect(afterSeek?.position == 0)
        #expect(afterSeek?.requestsPlayback == false)
    }

    @Test(arguments: [0.0, 84.5])
    func settledStartupDecisionSurvivesAnEngineThatNeverDecodes(_ start: Double) throws {
        let waiting = PlayerSourceSwitchHandoff(destinationStreamID: "A", episodeID: "s2e4",
            position: 87.25, requestsPlayback: false)
        let next = try #require(PlayerSourceSwitchHandoff.capture(
            from: "A", to: "B", episodeID: "s2e4",
            ownedPosition: nil, preparedStartPosition: start, pending: waiting,
            hasEnded: false, requestsPlayback: true
        ))
        #expect(next.position == start)
        #expect(next.requestsPlayback && next.matches(streamID: "B", episodeID: "s2e4"))
    }

    @Test func recoveryDoesNotTreatAnUnresolvedOrForeignClockAsZero() {
        let waiting = PlayerSourceSwitchHandoff(destinationStreamID: "A", episodeID: "s2e4",
            position: 87.25, requestsPlayback: false)
        func position(episode: String, start: Double?, hasEnded: Bool = false) -> Double? {
            PlayerSourceSwitchHandoff.continuationPosition(streamID: "A", episodeID: episode,
                ownedPosition: nil, preparedStartPosition: start, pending: waiting, hasEnded: hasEnded)
        }
        #expect(position(episode: "s2e4", start: nil) == 87.25)
        #expect(position(episode: "s2e5", start: nil) == nil)
        #expect(position(episode: "s2e4", start: .nan) == 87.25)
        #expect(position(episode: "s2e4", start: 84.5, hasEnded: true) == nil)
    }

    @Test(arguments: [-Double.infinity, -1, Double.nan, Double.infinity])
    func nonphysicalClockDoesNotBecomeASeekTarget(_ clock: Double) {
        #expect(PlayerSourceSwitchHandoff.capture(
            from: "A", to: "B", episodeID: nil, ownedPosition: clock, pending: nil,
            hasEnded: false, requestsPlayback: true
        ) == nil)
    }

    @Test func endedPlaybackAndNoOpDoNotCarryAnOldClock() {
        #expect(PlayerSourceSwitchHandoff.capture(
            from: "A", to: "A", episodeID: nil, ownedPosition: 120, pending: nil,
            hasEnded: false, requestsPlayback: false
        ) == nil)
        #expect(PlayerSourceSwitchHandoff.capture(
            from: "A", to: "B", episodeID: nil, ownedPosition: 1_800, pending: nil,
            hasEnded: true, requestsPlayback: false
        ) == nil)
    }

    @Test func failedOpeningCarriesTheOwnedPositionAndRequestedStateIntoRetry() throws {
        let original = try #require(PlayerSourceSwitchHandoff.capture(
            from: "1080", to: "720", episodeID: "s4e1", ownedPosition: 427.375,
            pending: nil, hasEnded: false, requestsPlayback: false))
        let retry: PlayerSourceSwitchHandoff?
        #if VPSTUDIO_PAUSED_SOURCE_RETRY_BASELINE
        // The prior PlayerView constructed Retry this way. Its source
        // contract is checked independently against the exact preimage.
        retry = PlayerSourceSwitchHandoff.continuationPosition(streamID: "720", episodeID: "s4e1",
            ownedPosition: nil, preparedStartPosition: 0, pending: original, hasEnded: false).map {
                .init(destinationStreamID: "720", episodeID: "s4e1", position: $0, requestsPlayback: true)
            }
        #else
        retry = PlayerSourceSwitchHandoff.retry(streamID: "720", episodeID: "s4e1", position: 0,
            pending: original, hasEnded: false)
        #endif
        #expect(retry == original)
    }

    #if !VPSTUDIO_PAUSED_SOURCE_RETRY_BASELINE
    @Test func laterPlayPauseAndLinkRenewalKeepTheExactPendingOpening() throws {
        let paused = PlayerSourceSwitchHandoff(destinationStreamID: "old-link", episodeID: "s2e3",
            position: 170.625, requestsPlayback: false)
        let renewed = try #require(paused.retargeted(to: "renewed-link"))
        let play = try #require(renewed.retargeted(to: "renewed-link", requestsPlayback: true))
        #expect(PlayerSourceSwitchHandoff.retry(streamID: "renewed-link", episodeID: "s2e3",
            position: nil, pending: play, hasEnded: false) == play)
        #expect(play.position == 170.625 && play.requestsPlayback)
        let newerSeek = try #require(play.retargeted(to: "renewed-link", position: 93.5, requestsPlayback: false))
        let alternate = try #require(newerSeek.retargeted(to: "alternate-link"))
        #expect(alternate.position == 93.5 && !alternate.requestsPlayback)
        #expect(PlayerSourceSwitchHandoff.retry(streamID: "alternate-link", episodeID: "s2e3",
            position: 0, pending: alternate, hasEnded: false) == alternate)
        #expect(renewed.retargeted(to: "renewed-link", position: .nan) == nil)
    }

    @Test func aForeignOrFinishedOpeningCannotReplaceTheNormalRetry() {
        let foreign = PlayerSourceSwitchHandoff(destinationStreamID: "file", episodeID: "s1e1",
            position: 90, requestsPlayback: false)
        let active = PlayerSourceSwitchHandoff.retry(streamID: "file", episodeID: "s1e2",
            position: 0, pending: foreign, hasEnded: false)
        #expect(active?.position == 0 && active?.requestsPlayback == true)
        #expect(PlayerSourceSwitchHandoff.retry(streamID: "different-file", episodeID: "s1e1",
            position: nil, pending: foreign, hasEnded: false) == nil)
        #expect(PlayerSourceSwitchHandoff.retry(streamID: "file", episodeID: "s1e1",
            position: 90, pending: foreign, hasEnded: true) == nil)
        #expect(PlayerSourceSwitchHandoff.retry(streamID: "file", episodeID: "s1e1",
            position: .infinity, pending: nil, hasEnded: false) == nil)
    }
    #endif

    @Test func windowedRetryAndAlternateSourceKeepTheOwnedOpeningRequest() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        #if VPSTUDIO_PAUSED_SOURCE_RETRY_BASELINE
        let path = try #require(ProcessInfo.processInfo.environment["VPSTUDIO_SOURCE_RETRY_PREIMAGE"])
        let view = URL(fileURLWithPath: path)
        #else
        let view = root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift")
        #endif
        let source = try String(contentsOf: view, encoding: .utf8)
        func section(_ start: String, _ end: String) throws -> Substring {
            let lower = try #require(source.range(of: start))
            let upper = try #require(source.range(of: end, range: lower.upperBound..<source.endIndex))
            return source[lower.lowerBound..<upper.lowerBound]
        }
        let retry = try section("private func retryPlayback(", "private func toggleControlsVisibility(")
        let alternate = try section("private func sourceSwitchHandoff(", "private func switchToStream(")
        let resume = try section("private func resumePlaybackFromUser(", "private func cyclePlaybackRate(")
        let pause = try section("private func pausePlaybackFromUser(", "private func resumePlaybackFromUser(")
        let failure = try section(".onChange(of: playbackState) {", ".onChange(of: engine.hasPlaybackEnded)")
        let renew = try section("private func adoptRefreshedStream(", "private func applyInitialDimDefaultIfNeeded(")
        #expect(retry.contains("pending: currentSourceOpeningHandoff")
            && !retry.contains("setPlaybackRequestedByUser(true)")
            && alternate.contains("opening.retargeted(to: streamID)")
            && resume.contains("recordSourceOpeningPlaybackRequest(true)")
            && pause.contains("recordSourceOpeningPlaybackRequest(false)")
            && !failure.contains("recordSourceOpeningPlaybackRequest")
            && renew.contains("sourceHandoff: renewedOpening"))
    }

    #if os(visionOS)
    @Test @MainActor func pausedSourceRetryCardRendersAtBothTextSizes() throws {
        let directory = ProcessInfo.processInfo.environment["VPSTUDIO_PAUSED_SOURCE_RETRY_RENDER"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
        var actions = 0
        for (size, width, height, name) in [(DynamicTypeSize.large, CGFloat(470), CGFloat(260), "regular"),
                                           (.accessibility5, 600, 350, "largest")] {
            var card = PlayerStartupStateOverlayView(playbackState: .failed, title: "Couldn’t open this copy",
                message: "Your position is saved.", hasPlayedOnce: false, hasNextStream: true,
                onRetry: { actions += 1 }, onTryNextStream: { actions += 1 }, onClose: { actions += 1 })
            #if !VPSTUDIO_PAUSED_SOURCE_RETRY_BASELINE
            card.keepsPausedOnRetry = true
            #endif
            let stage = card.frame(width: width, height: height)
                .background(Color(red: 0.24, green: 0.34, blue: 0.45))
                .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
            let renderer = ImageRenderer(content: stage)
            renderer.scale = 2
            let image = try #require(renderer.uiImage)
            #expect(image.cgImage?.width == Int(width * 2) && image.cgImage?.height == Int(height * 2))
            if let directory { try #require(image.pngData()).write(to: directory.appendingPathComponent("\(name).png")) }
        }
        #expect(actions == 0)
    }
    #endif
}
