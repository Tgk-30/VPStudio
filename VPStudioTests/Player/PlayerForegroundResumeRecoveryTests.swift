import AVFoundation
import Foundation
import Testing
@testable import VPStudio

@Suite("Foreground resume ownership", .serialized)
@MainActor
struct PlayerForegroundResumeRecoveryTests {
    @Test func anActualPausedBackwardSeekOutranksTheOlderCheckpointRead() async throws {
        let player = try await makePausedPlayer()
        defer { player.replaceCurrentItem(with: nil) }
        let database = try await makeCheckpointDatabase()
        try #require(await seek(player, 23.5))
        let departure = player.currentTime().seconds
        let gate = CheckpointGate()
        var currentIntent = UUID()
        let request = currentIntent
        var applied: [TimeInterval] = []
        let task = Task {
            await PlayerForegroundResumeRecovery.restoreIfNeeded(ownsRequest: { currentIntent == request }, departureTime: departure,
                drainCheckpoint: { }, savedPosition: {
                    let checkpoint = await readCheckpoint(database)
                    await gate.wait()
                    return checkpoint
                }, currentPosition: { player.currentTime().seconds }, apply: { applied.append($0) })
        }
        defer { task.cancel(); gate.release() }
        try await awaitEntry(gate)
        currentIntent = UUID()
        try #require(await seek(player, 2.25))
        #expect(WatchProgressResumePolicy.shouldReseek(persistedResume: await readCheckpoint(database),
            engineCurrentTime: player.currentTime().seconds), "The previous foreground rule would take this seek back to the saved clock.")
        gate.release()
        await task.value
        #expect(applied.isEmpty)
        #expect(abs(player.currentTime().seconds - 2.25) < 0.05 && player.rate == 0)
    }

    @Test func anEarlierRewindBeforeSuspensionCapsAnOlderDurableCheckpoint() async throws {
        let player = try await makePausedPlayer()
        defer { player.replaceCurrentItem(with: nil) }
        let database = try await makeCheckpointDatabase()
        try #require(await seek(player, 2.25))
        let departure = player.currentTime().seconds
        let saved = try #require(await readCheckpoint(database))
        #expect(saved == 23.5)
        var applied: [TimeInterval] = []
        func restore() async {
            await PlayerForegroundResumeRecovery.restoreIfNeeded(ownsRequest: { true }, departureTime: departure,
                drainCheckpoint: { }, savedPosition: { await readCheckpoint(database) },
                currentPosition: { player.currentTime().seconds }, apply: { applied.append($0) })
        }
        await restore()
        #expect(applied.isEmpty && player.rate == 0)
        try #require(await seek(player, 0))
        await restore()
        let target = try #require(applied.first)
        #expect(applied.count == 1 && abs(target - 2.25) < 0.05)
        try #require(await seek(player, target))
        #expect(abs(player.currentTime().seconds - 2.25) < 0.05 && player.rate == 0)
        #expect(await readCheckpoint(database) == 23.5)
    }

    @Test func aResetClockStillRecoversTheLatestPositionAfterDrainingTheSave() async throws {
        let player = try await makePausedPlayer()
        defer { player.replaceCurrentItem(with: nil) }
        try #require(await seek(player, 0))
        var checkpoint: TimeInterval = 20.5
        var target: TimeInterval?
        await PlayerForegroundResumeRecovery.restoreIfNeeded(ownsRequest: { true }, departureTime: 25,
            drainCheckpoint: { checkpoint = 23.75 }, savedPosition: { checkpoint },
            currentPosition: { player.currentTime().seconds }, apply: { target = $0 })
        let accepted = try #require(target)
        #expect(accepted == 23.75)
        try #require(await seek(player, accepted))
        #expect(abs(player.currentTime().seconds - 23.75) < 0.05 && player.rate == 0)
    }

    @Test func aNewPreparationDuringTheWriteDrainPreventsTheRead() async throws {
        let gate = CheckpointGate()
        var samePreparation = true
        var reads = 0
        var applied: [TimeInterval] = []
        let task = Task {
            await PlayerForegroundResumeRecovery.restoreIfNeeded(ownsRequest: { samePreparation }, departureTime: 25,
                drainCheckpoint: { await gate.wait() }, savedPosition: { reads += 1; return 5 },
                currentPosition: { 0 }, apply: { applied.append($0) })
        }
        defer { task.cancel(); gate.release() }
        try await awaitEntry(gate)
        samePreparation = false
        gate.release()
        await task.value
        #expect(reads == 0 && applied.isEmpty)
    }

    @Test func aCancelledActivationAndAnAlreadyAdvancedClockNeverSeek() async throws {
        let gate = CheckpointGate()
        var applied: [TimeInterval] = []
        let task = Task {
            await PlayerForegroundResumeRecovery.restoreIfNeeded(ownsRequest: { true }, departureTime: 25,
                drainCheckpoint: { }, savedPosition: { await gate.wait(); return 7.5 },
                currentPosition: { 0 }, apply: { applied.append($0) })
        }
        defer { task.cancel(); gate.release() }
        try await awaitEntry(gate)
        task.cancel()
        gate.release()
        await task.value
        await PlayerForegroundResumeRecovery.restoreIfNeeded(ownsRequest: { true }, departureTime: 25,
            drainCheckpoint: { }, savedPosition: { 7.5 }, currentPosition: { 8.5 }, apply: { applied.append($0) })
        #expect(applied.isEmpty)
    }

    private func makePausedPlayer() async throws -> AVPlayer {
        let fixture = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/NativeMedia/ForegroundResumeSilent.mp4")
        let item = AVPlayerItem(url: fixture)
        #expect(try await item.asset.loadTracks(withMediaType: .audio).isEmpty)
        let player = AVPlayer(playerItem: item)
        try await AVPlayerEngine.waitUntilItemReady(player: player, timeout: 4)
        #expect(player.rate == 0)
        return player
    }

    private func makeCheckpointDatabase() async throws -> DatabaseManager {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        try await database.saveWatchHistory(WatchHistory(id: "fixture-progress", mediaId: "movie-omdb-tt1234567",
            title: "Silent fixture", progress: 23.5, duration: 36, watchedAt: .now, isCompleted: false))
        return database
    }

    private func readCheckpoint(_ database: DatabaseManager) async -> TimeInterval? {
        let history = try? await database.fetchMoviePlaybackCheckpoint(mediaID: "movie-omdb-tt1234567")
        return WatchProgressResumePolicy.resumeTime(for: history)
    }

    private func seek(_ player: AVPlayer, _ time: TimeInterval) async -> Bool {
        await player.seek(to: CMTime(seconds: time, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func awaitEntry(_ gate: CheckpointGate) async throws {
        for _ in 0..<200 where !gate.entered { try await Task.sleep(for: .milliseconds(5)) }
        try #require(gate.entered)
    }

    private final class CheckpointGate {
        private var continuation: CheckedContinuation<Void, Never>?
        var entered: Bool { continuation != nil }
        func wait() async { await withCheckedContinuation { continuation = $0 } }
        func release() { continuation?.resume(); continuation = nil }
    }
}
