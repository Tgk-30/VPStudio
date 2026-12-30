import AVFoundation
import Foundation
import Testing
@testable import VPStudio

@Suite("Native startup readiness lifetime", .serialized)
struct AVPlayerStartupReadinessTests {
    @Test @MainActor func cancellationWinsOverAnAlreadyReadySurface() async {
        let player = AVPlayer(playerItem: AVPlayerItem(asset: AVMutableComposition()))
        var callbacks = 0
        let waiter = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            do {
                try await AVPlayerEngine.waitUntilReady(player: player, isMountedSurfaceReady: { true },
                    onState: { _, _ in callbacks += 1 })
                return false
            } catch is CancellationError { return true }
            catch { return false }
        }
        #expect(await waiter.value)
        #expect(callbacks == 0 && player.rate == 0)
        player.replaceCurrentItem(with: nil)
    }

    @Test @MainActor func removedItemCannotPublishReadinessOnTheNextPoll() async {
        let player = AVPlayer(playerItem: AVPlayerItem(asset: AVMutableComposition()))
        var reportedPlaying = false
        do {
            try await AVPlayerEngine.waitUntilReady(player: player,
                isMountedSurfaceReady: { player.currentItem == nil }, timeout: 1, pollInterval: .milliseconds(5),
                onState: { state, _ in
                    if state == .playing { reportedPlaying = true }
                    player.replaceCurrentItem(with: nil)
                })
            Issue.record("An item removed during startup must not be accepted as ready")
        } catch {}
        #expect(!reportedPlaying && player.currentItem == nil && player.rate == 0)
    }

    @Test @MainActor func invalidBudgetsCannotAcceptSurfaceReadiness() async {
        let player = AVPlayer(playerItem: AVPlayerItem(asset: AVMutableComposition()))
        var callbacks = 0
        for timeout in [Double.nan, .infinity, -1, 0] {
            await #expect(throws: PlayerEngineError.self) {
                try await AVPlayerEngine.waitUntilReady(player: player, isMountedSurfaceReady: { true }, timeout: timeout,
                    onState: { _, _ in callbacks += 1 })
            }
        }
        #expect(callbacks == 0 && player.rate == 0)
        player.replaceCurrentItem(with: nil)
    }

    @Test @MainActor func longPollDoesNotExtendTheStartupBudgetAndAcceptALateFrame() async {
        let player = AVPlayer(playerItem: AVPlayerItem(asset: AVMutableComposition()))
        let start = ContinuousClock.now
        var reportedPlaying = false
        do {
            try await AVPlayerEngine.waitUntilReady(player: player,
                isMountedSurfaceReady: { start.duration(to: .now) >= .milliseconds(300) },
                timeout: 0.01, pollInterval: .milliseconds(500),
                onState: { state, _ in if state == .playing { reportedPlaying = true } })
            Issue.record("A frame arriving long after the startup budget must not extend it")
        } catch {}
        #expect(start.duration(to: .now) < .milliseconds(300))
        #expect(!reportedPlaying && player.rate == 0)
        player.replaceCurrentItem(with: nil)
    }

    @Test @MainActor func nonpositivePollingCannotCreateABusyStartupLoop() async {
        let player = AVPlayer(playerItem: AVPlayerItem(asset: AVMutableComposition()))
        for interval in [Duration.zero, .milliseconds(-1)] {
            await #expect(throws: PlayerEngineError.self) {
                try await AVPlayerEngine.waitUntilReady(player: player, isMountedSurfaceReady: { true },
                    pollInterval: interval)
            }
        }
        #expect(player.rate == 0)
        player.replaceCurrentItem(with: nil)
    }

    @Test @MainActor func currentMountedSurfaceStillAcknowledgesWithoutStartingTransport() async throws {
        let item = AVPlayerItem(asset: AVMutableComposition())
        let player = AVPlayer(playerItem: item)
        var reportedPlaying = false
        try await AVPlayerEngine.waitUntilReady(player: player, isMountedSurfaceReady: { true },
            onState: { state, _ in reportedPlaying = state == .playing })
        #expect(reportedPlaying && player.currentItem === item && player.rate == 0)
        player.replaceCurrentItem(with: nil)
    }
}
