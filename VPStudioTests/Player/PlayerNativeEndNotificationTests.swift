import AVFoundation
import Foundation
import Testing
@testable import VPStudio

@Suite("Native playback completion notification contracts")
struct PlayerNativeEndNotificationContractTests {
    @Test
    func nativeCompletionDoesNotDependOnlyOnTheEstimatedDuration() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        #expect(source.contains("avPlaybackEndObserver = NotificationCenter.default.addObserver("))
        #expect(source.contains("forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: nil"))
        #expect(source.contains("handleAVPlayerPlaybackEnd(event)"))
        #expect(source.contains("NotificationCenter.default.removeObserver(observer)"))
        #expect(source.contains("avPlaybackEndObserver = nil"))
        let begin = try #require(source.range(of: "avPlaybackEndObserver = NotificationCenter.default.addObserver("))
        let end = try #require(source.range(of: "startAVPlayerStatusObservation(player)", range: begin.upperBound..<source.endIndex))
        let subscription = String(source[begin.lowerBound..<end.lowerBound])
        let capture = try #require(subscription.range(of: "PlayerAVPlaybackEndEvent(notification: notification)"))
        let delivery = try #require(subscription.range(of: "Task { @MainActor in"))
        #expect(capture.lowerBound < delivery.lowerBound)
        #expect(subscription.contains("guard self.isCurrentAVPlayer(player) else { return }"))
    }
}

@Suite("Native playback completion event ownership")
@MainActor
struct PlayerAVPlaybackEndEventTests {
    @Test
    func actualEndSignalWinsWhenTheDeclaredDurationIsSlightlyLonger() {
        let item = AVPlayerItem(asset: AVMutableComposition())
        let event = PlayerAVPlaybackEndEvent(item: item, stoppedAt: 39.948)
        #expect(!PlayerPlaybackEndPolicy.hasReachedEnd(currentTime: event.stoppedAt, duration: 40.165))
        #expect(event.shouldApply(to: item, currentTime: 39.948, playbackIsPaused: true,
                                  hasStarted: true, acceptsCallbacks: true))
    }

    @Test
    func onlyTheActualCompletionNotificationCreatesAnEvent() throws {
        let item = AVPlayerItem(asset: AVMutableComposition())
        let event = try #require(PlayerAVPlaybackEndEvent(notification:
            Notification(name: AVPlayerItem.didPlayToEndTimeNotification, object: item)))
        #expect(event.item === item)
        #expect(PlayerAVPlaybackEndEvent(notification: Notification(name: .init("unrelated"), object: item)) == nil)
        #expect(PlayerAVPlaybackEndEvent(notification:
            Notification(name: AVPlayerItem.didPlayToEndTimeNotification, object: "not an item")) == nil)
    }

    @Test
    func retiredItemsAndClosedSessionsCannotCompleteTheCurrentMovie() {
        let oldItem = AVPlayerItem(asset: AVMutableComposition())
        let newItem = AVPlayerItem(asset: AVMutableComposition())
        let event = PlayerAVPlaybackEndEvent(item: oldItem, stoppedAt: 40)
        #expect(!event.shouldApply(to: newItem, currentTime: 40, playbackIsPaused: true,
                                   hasStarted: true, acceptsCallbacks: true))
        #expect(!event.shouldApply(to: nil, currentTime: 40, playbackIsPaused: true,
                                   hasStarted: true, acceptsCallbacks: true))
        #expect(!event.shouldApply(to: oldItem, currentTime: 40, playbackIsPaused: true,
                                   hasStarted: true, acceptsCallbacks: false))
    }

    @Test(arguments: [0.0, 12.0, 39.9])
    func delayedEndAfterAReplayOrBackwardSeekIsRejected(currentTime: Double) {
        let item = AVPlayerItem(asset: AVMutableComposition())
        let event = PlayerAVPlaybackEndEvent(item: item, stoppedAt: 40)
        #expect(!event.shouldApply(to: item, currentTime: currentTime, playbackIsPaused: true,
                                   hasStarted: true, acceptsCallbacks: true))
    }

    @Test
    func activePlaybackAndPreparationAreNotEndedByAnOlderSignal() {
        let item = AVPlayerItem(asset: AVMutableComposition())
        let event = PlayerAVPlaybackEndEvent(item: item, stoppedAt: 40)
        #expect(!event.shouldApply(to: item, currentTime: 40, playbackIsPaused: false,
                                   hasStarted: true, acceptsCallbacks: true))
        #expect(!event.shouldApply(to: item, currentTime: 40, playbackIsPaused: true,
                                   hasStarted: false, acceptsCallbacks: true))
    }

    @Test
    func invalidClocksNeverCompletePlayback() {
        let item = AVPlayerItem(asset: AVMutableComposition())
        for value in [Double.nan, .infinity, -.infinity, -1] {
            let event = PlayerAVPlaybackEndEvent(item: item, stoppedAt: value)
            #expect(!event.shouldApply(to: item, currentTime: 40, playbackIsPaused: true,
                                       hasStarted: true, acceptsCallbacks: true))
            #expect(!PlayerAVPlaybackEndEvent(item: item, stoppedAt: 40).shouldApply(
                to: item, currentTime: value, playbackIsPaused: true, hasStarted: true, acceptsCallbacks: true))
        }
    }

    @Test
    func aFinishedItemOnlyLeavesItsCompletedStateAfterAnActualRewind() {
        #expect(!PlayerAVPlaybackEndEvent.hasRewound(completedAt: 39.948, currentTime: 39.948))
        #expect(!PlayerAVPlaybackEndEvent.hasRewound(completedAt: 39.948, currentTime: 40))
        #expect(PlayerAVPlaybackEndEvent.hasRewound(completedAt: 39.948, currentTime: 0))
        #expect(PlayerAVPlaybackEndEvent.hasRewound(completedAt: 39.948, currentTime: 27))
        #expect(!PlayerAVPlaybackEndEvent.hasRewound(completedAt: nil, currentTime: 0))
        #expect(!PlayerAVPlaybackEndEvent.hasRewound(completedAt: .nan, currentTime: 0))
        #expect(!PlayerAVPlaybackEndEvent.hasRewound(completedAt: 40, currentTime: .nan))
    }
}
