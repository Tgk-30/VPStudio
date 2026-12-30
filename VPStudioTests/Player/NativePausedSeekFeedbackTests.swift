import Foundation
import SwiftUI
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import VPStudio

@Suite("Native paused seek feedback")
struct NativePausedSeekFeedbackTests {
    @Test func theSeekMessageUsesTheEpisodeClockButRetryKeepsTheSourcePosition() throws {
        let source: TimeInterval = 1_274.5
        let timeline = PlayerEpisodeTimeline(sourceDuration: 3_600, sourceTime: source, episodeInterval: 1_200..<1_800)
        let readout = try #require(PlayerPausedSeekStatusReadout(sourceTarget: source, timeline: timeline))
        let rail = PlayerTimelineReadout(displayTime: timeline.elapsed(at: source), duration: timeline.duration)
        #expect(readout.isEpisodeTime && readout.timeLabel == rail.elapsed && rail.elapsed == "1:14")

        let player = NSObject(), item = NSObject()
        let scope = PlayerNativePausedSeekFeedback.Scope(sourceRevision: UUID(), playerID: ObjectIdentifier(player),
            itemID: ObjectIdentifier(item))
        let pending = PlayerNativePausedSeekFeedback(requestID: UUID(), scope: scope, target: source)
        let failed = try #require(pending.finished(.timedOut, position: 1_223, in: scope))
        #expect(failed.retryTarget(in: scope, currentRequest: failed, isSeeking: false) == source)
        #expect(PlayerPausedSeekStatusReadout(sourceTarget: source, timeline: nil)?.timeLabel == "21:14")
    }

    @Test func unknownAndAdjacentTargetsAreNeverMisrepresentedAsThisEpisode() throws {
        let timeline = PlayerEpisodeTimeline(sourceDuration: 3_600, sourceTime: 1_274.5, episodeInterval: 1_200..<1_800)
        for time in [1_199.99, 1_800, 2_000] {
            let readout = try #require(PlayerPausedSeekStatusReadout(sourceTarget: time, timeline: timeline))
            #expect(!readout.isEpisodeTime && readout.elapsed == time)
        }
        for time in [-1.0, .nan, .infinity, Double(Int.max)] {
            #expect(PlayerPausedSeekStatusReadout(sourceTarget: time, timeline: timeline) == nil)
        }
        let finalTimeline = PlayerEpisodeTimeline(sourceDuration: 3_600, sourceTime: 3_600,
            episodeInterval: 3_000..<3_600)
        let end = try #require(PlayerPausedSeekStatusReadout(sourceTarget: 3_600, timeline: finalTimeline))
        #expect(end.isEpisodeTime && end.timeLabel == "10:00")
    }

    @Test(arguments: [AVPlayerSeekRequest.Outcome.interrupted, .timedOut, .invalidTarget, .completed])
    func failedOrWrongNativeLandingOffersTheOriginalTarget(outcome: AVPlayerSeekRequest.Outcome) throws {
        let player = NSObject(), item = NSObject()
        let scope = PlayerNativePausedSeekFeedback.Scope(sourceRevision: UUID(), playerID: ObjectIdentifier(player),
                                                        itemID: ObjectIdentifier(item))
        let request = PlayerNativePausedSeekFeedback(requestID: UUID(), scope: scope, target: 74.5)
        #expect(request.state(in: scope) == .waiting(74.5))
        #expect(request.retryTarget(in: scope, currentRequest: request, isSeeking: false) == nil)
        let failed = try #require(request.finished(outcome, position: 29.25, in: scope))
        #expect(failed.state(in: scope) == .failed(74.5))
        #expect(failed.retryTarget(in: scope, currentRequest: failed, isSeeking: false) == 74.5)
        #expect(failed.retryTarget(in: scope, currentRequest: failed, isSeeking: true) == nil)
        let retry = PlayerNativePausedSeekFeedback(requestID: UUID(), scope: scope, target: 74.5)
        #expect(failed.retryTarget(in: scope, currentRequest: retry, isSeeking: false) == nil)
        #expect(retry.finished(.completed, position: 74.5, in: scope) == nil)
    }

    @Test func changingPlayerItemSourceOrTransportRetiresTheCallback() throws {
        let player = NSObject(), item = NSObject(), replacement = NSObject()
        let revision = UUID()
        let scope = PlayerNativePausedSeekFeedback.Scope(sourceRevision: revision, playerID: ObjectIdentifier(player),
                                                        itemID: ObjectIdentifier(item))
        let request = PlayerNativePausedSeekFeedback(requestID: UUID(), scope: scope, target: 74.5)
        let failed = try #require(request.finished(.timedOut, position: 29.25, in: scope))
        let stale: [PlayerNativePausedSeekFeedback.Scope?] = [
            nil, // Play, Close, or profile reset.
            .init(sourceRevision: UUID(), playerID: scope.playerID, itemID: scope.itemID),
            .init(sourceRevision: revision, playerID: ObjectIdentifier(replacement), itemID: scope.itemID),
            .init(sourceRevision: revision, playerID: scope.playerID, itemID: ObjectIdentifier(replacement)),
        ]
        for current in stale {
            #expect(failed.state(in: current) == .idle)
            #expect(failed.retryTarget(in: current, currentRequest: failed, isSeeking: false) == nil)
            #expect(request.finished(.timedOut, position: 29.25, in: current) == nil)
        }
        #expect(request.finished(.cancelled, position: 29.25, in: scope) == nil)
    }

    @Test func completionRequiresAnActualValidLanding() {
        #expect(PlayerNativePausedSeekFeedback.confirmedLanding(.completed, position: 74.501, target: 74.5))
        for position in [29.25, 75, -1, Double.nan, .infinity] {
            #expect(!PlayerNativePausedSeekFeedback.confirmedLanding(.completed, position: position, target: 74.5))
        }
        #expect(!PlayerNativePausedSeekFeedback.confirmedLanding(.completed, position: 0, target: -0.01))
        #expect(!PlayerNativePausedSeekFeedback.confirmedLanding(.timedOut, position: 74.5, target: 74.5))
    }

    @Test func windowRetryUsesOnlyTheNativeTicketAndRegularSeekNotCompatibilityRecovery() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        let overlayStart = try #require(source.range(of: "private var playerSurfaceFeedbackOverlay:"))
        let retryStart = try #require(source.range(of: "private func pausedSeekRetryAction(", range: overlayStart.upperBound..<source.endIndex))
        let nativeRetry = try #require(source.range(of: "nativeFeedback.retryTarget(", range: retryStart.upperBound..<source.endIndex))
        let seek = try #require(source.range(of: "seek(to: target)", range: nativeRetry.upperBound..<source.endIndex))
        let fallback = try #require(source.range(of: "guard activeEngine == .ksPlayer,", range: seek.upperBound..<source.endIndex))
        let retry = source[nativeRetry.lowerBound..<fallback.lowerBound]
        let presentation = source[overlayStart.lowerBound..<retryStart.lowerBound]
        #expect(presentation.contains("if pausedSeekFeedbackPlacement == .overPicture"))
        #expect(presentation.contains("guard pausedSeekFeedbackPlacement == .belowPicture else { return nil }"))
        #expect(presentation.components(separatedBy: "episodeTimeline: episodePlaybackTimeline").count == 3)
        #expect(presentation.contains("pausedSeekRetryAction(state: shown, placement: .overPicture)"))
        #expect(presentation.contains("pausedSeekRetryAction(state: shown, placement: .belowPicture)"))
        let ownership = source[retryStart.lowerBound..<nativeRetry.lowerBound]
        #expect(ownership.contains("pausedSeekFeedbackPlacement == placement, foregroundPositionRevision == positionRevision"))
        #expect(ownership.contains("!isPlaybackRequestedByUser"))
        #expect(retry.contains("currentRequest: nativePausedSeekFeedback, isSeeking: nativePausedSeekID != nil"))
        #expect(retry.contains("seek(to: target)\n                return"))
        #expect(source.contains("if renewsCaptionRendering || reportsPausedSeek {"))
        #expect(source.contains("guard showsSharedPlayerChrome, !nativeApplePlayer.isTransitioning, !appState.isImmersiveSpaceOpen else { return nil }"))
        #expect(source.contains("if isOpen { nativePausedSeekFeedback = nil }"))
        #expect(source.contains("guard self.isCurrentAVPlayer(player), nativePausedSeekID == nil, !nativePausedSeekNeedsRetry"))
        #expect(source.contains("seek(to: player.currentTime().seconds, showsNativeSeekFeedback: false)"))
        #expect(source.contains("settleSeekCheckpoint(checkpoint, landedAt: landed ? time : nil)"))
    }

    @MainActor
    @Test func failedNativeSeekShowsTheRealTargetAndRetryInTheWindowedOverlay() throws {
        let player = NSObject(), item = NSObject()
        let scope = PlayerNativePausedSeekFeedback.Scope(sourceRevision: UUID(), playerID: ObjectIdentifier(player),
                                                        itemID: ObjectIdentifier(item))
        let request = PlayerNativePausedSeekFeedback(requestID: UUID(), scope: scope, target: 1_274.5)
        let failure = try #require(request.finished(.timedOut, position: 1_229.25, in: scope))
        let episode = PlayerEpisodeTimeline(sourceDuration: 3_600, sourceTime: 1_274.5,
            episodeInterval: 1_200..<1_800)
        let samples: [(String, CGFloat, DynamicTypeSize, PlayerPausedSeekFrameState, PlayerEpisodeTimeline?)] = [
            ("waiting", 928, .large, request.state(in: scope), nil),
            ("retry", 928, .large, failure.state(in: scope), nil),
            ("retry-largest", 384, .accessibility5, failure.state(in: scope), nil),
            ("episode-waiting", 928, .large, request.state(in: scope), episode),
            ("episode-retry", 928, .large, failure.state(in: scope), episode),
            ("episode-retry-largest", 384, .accessibility5, failure.state(in: scope), episode),
        ]
        var retryCount = 0
        for (name, width, size, state, timeline) in samples {
            let overlay = PlayerPausedSeekStatusOverlay(state: state, showsTopControls: true,
                topChromeHeight: 56, captionBottomInset: 64, episodeTimeline: timeline, onRetry: { retryCount += 1 })
            let renderer = ImageRenderer(content: overlay
                .frame(width: width, height: 390)
                .background(Color(red: 0.12, green: 0.22, blue: 0.3))
                .environment(\.colorScheme, .dark)
                .environment(\.dynamicTypeSize, size))
            renderer.scale = 2
            let image = try #require(renderer.cgImage)
            #expect(image.width == Int(width * 2))
            #if canImport(UIKit)
            if let root = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_NATIVE_SEEK_OUTPUT"] {
                let folder = URL(fileURLWithPath: root, isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let png = try #require(UIImage(cgImage: image).pngData())
                try png.write(to: folder.appending(path: name + ".png"))
            }
            #endif
        }
        #expect(retryCount == 0)
    }
}
