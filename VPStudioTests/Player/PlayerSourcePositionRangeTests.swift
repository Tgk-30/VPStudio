import AVFoundation
import Foundation
import Testing
@testable import VPStudio

@Suite("Finite source resume recovery", .serialized)
struct PlayerSourcePositionRangeTests {
    @Test func downloadedSwitchesCheckTheOwnedPositionBeforeRetiringTheCurrentVideo() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appending(path: "VPStudio/Views/Windows/Player/PlayerView.swift"),
                                encoding: .utf8)
        func body(from start: String, to end: String) throws -> Substring {
            let lower = try #require(source.range(of: start)).lowerBound
            let upper = try #require(source.range(of: end, range: lower..<source.endIndex)).lowerBound
            return source[lower..<upper]
        }
        let windowed = try body(from: "private func confirmWindowedSource", to: "private func acceptWindowedSource")
        let expanded = try body(from: "private func selectExpandedSource", to: "private var expandedEpisodeBrowserContext")
        let rooms = try body(from: "private func requestPlayerSourceSelection", to: "private func switchToStream")
        let adoption = try body(from: "private func switchToStream", to: "private func handlePlaybackProgressForAutoplay")
        #expect(windowed.contains("await checkDownloadedSourcePosition"))
        #expect(expanded.contains("await checkDownloadedSourcePosition"))
        #expect(rooms.contains("await checkDownloadedSourcePosition"))
        let finalCheck = try #require(adoption.range(of: "localSourcePositionMismatch"))
        let persistence = try #require(adoption.range(of: "persistCurrentWatchProgress()"))
        let replacement = try #require(adoption.range(of: "currentStream = plan.stream"))
        #expect(finalCheck.lowerBound < persistence.lowerBound && finalCheck.lowerBound < replacement.lowerBound)
    }

    @Test func validatesOnlyFinitePositiveRequestsAgainstKnownEnds() throws {
        for requested: Double? in [nil, 0, -1, .nan, .infinity, 11.999] {
            try PlayerSourcePositionMismatch.validate(requested, duration: 12)
        }
        for unknown: Double in [0, -1, .nan, .infinity] {
            try PlayerSourcePositionMismatch.validate(95, duration: unknown)
        }
        for requested: Double in [12, 95.5] {
            #expect(throws: PlayerSourcePositionMismatch(requested: requested, duration: 12)) {
                try PlayerSourcePositionMismatch.validate(requested, duration: 12)
            }
        }
        #expect(PlayerSourcePositionMismatch(requested: 95.5, duration: 12).localizedDescription
            == "Saved at 1:35. This copy ends at 0:12.")
    }

    @MainActor @Test func nativeBridgePreservesTheErrorAndCanStillPrepareTheSameCopyAtTheBeginning() async throws {
        let stream = try fixture("NativeMediaSeekableAVC.mkv")
        let engine = AVPlayerEngine(resolveStream: { $0 })
        let requested = 95.5
        await #expect(throws: PlayerSourcePositionMismatch(requested: requested, duration: 12.021)) {
            let unexpected = try await engine.prepare(stream: stream, remuxMatroska: true, sourceTime: requested)
            await AVPlayerEngine.discardPreparedSession(unexpected)
        }
        let restart = try await engine.prepare(stream: stream, remuxMatroska: true, sourceTime: 0)
        defer { (restart.avPlayer?.currentItem as? NativeMediaVODPlayerItem)?.nativeMediaSession.stop() }
        let player = try #require(restart.avPlayer)
        let owner = try #require((player.currentItem as? NativeMediaVODPlayerItem)?.nativeMediaSession)
        #expect(player.rate == 0)
        #expect(player.currentTime() == .zero)
        let first = try await owner.resource(.segment(track: 0, sequence: 0))
        #expect(try NativeFragmentTiming(fragment: first).sampleCount > 1)
        await AVPlayerEngine.discardPreparedSession(restart)
        #expect(owner.snapshot.stopped && owner.snapshot.activeJobs == 0)
    }

    @MainActor @Test func shorterCopyDoesNotDiscardThePositionWhenChoosingALongerCopy() async throws {
        let short = try fixture("NativeAVCHigh10Movie.mkv")
        let long = try fixture("NativeMediaSeekableAVC.mkv")
        let position = 9.25
        let owner = try NativeMediaVODSession(stream: short)
        defer { owner.stop() }
        await #expect(throws: PlayerSourcePositionMismatch(requested: position, duration: 8.021)) {
            _ = try await owner.start(preparingSourceTime: position)
        }
        #expect(owner.snapshot.videoEncodingAttempts == 0 && owner.snapshot.generations == 0)
        await owner.shutdown()
        #expect(owner.snapshot.stopped && owner.snapshot.activeJobs == 0)

        let recovery = PlayerSourcePositionRecovery(
            owner: .init(streamID: short.id, episodeID: "s1e4", preparationID: UUID()),
            mismatch: .init(requested: position, duration: 8.021), requestsPlayback: true)
        let choice = try #require(recovery.handoff(to: long.id))
        #expect(choice.matches(streamID: long.id, episodeID: "s1e4") && choice.position == position && choice.requestsPlayback)
        let engine = AVPlayerEngine(resolveStream: { $0 })
        let prepared = try await engine.prepare(stream: long, remuxMatroska: true, sourceTime: choice.position)
        defer { (prepared.avPlayer?.currentItem as? NativeMediaVODPlayerItem)?.nativeMediaSession.stop() }
        let longer = try #require((prepared.avPlayer?.currentItem as? NativeMediaVODPlayerItem)?.nativeMediaSession)
        #expect(String(decoding: try await longer.resource(.master), as: UTF8.self).contains("TIME-OFFSET=9.250000"))
        #expect(try await longer.resource(.segment(track: 0, sequence: 9)).count > 0)
        await AVPlayerEngine.discardPreparedSession(prepared)
    }

    @Test func aPausedReplacementKeepsItsIntentButCannotRetryTheSameCopy() throws {
        let owner = PlaybackCheckpointIdentity(streamID: "short", episodeID: "s1e4", preparationID: UUID())
        let recovery = PlayerSourcePositionRecovery(owner: owner,
            mismatch: .init(requested: 95.5, duration: 12), requestsPlayback: false)
        #expect(recovery.handoff(to: owner.streamID) == nil)
        let alternate = try #require(recovery.handoff(to: "long"))
        #expect(!alternate.requestsPlayback && alternate.position == 95.5)
        #expect(!alternate.matches(streamID: "long", episodeID: "s1e5"))
    }

    @MainActor @Test func optionalProgressiveCaptionBridgeDoesNotTurnTheMismatchIntoDirectRetry() async throws {
        let stream = try fixture("NativeFileCaptionMultilingual.mp4")
        let sourceTime = 95.5
        try #require(NativeMediaVODSession.canAttemptProgressiveCaptionResume(stream, sourceTime: sourceTime))
        let engine = AVPlayerEngine(resolveStream: { $0 })
        await #expect(throws: PlayerSourcePositionMismatch.self) {
            let unexpected = try await engine.prepare(stream: stream, remuxMatroska: false, sourceTime: sourceTime,
                adaptsProgressiveCaptionResume: true)
            await AVPlayerEngine.discardPreparedSession(unexpected)
        }
    }

    @MainActor @Test func directSilentMovieUsesItemDurationBeforeTransport() async throws {
        let movie = try fixture("WatchTogetherSilent.mp4")
        let engine = AVPlayerEngine(resolveStream: { $0 })
        let direct = try await engine.prepare(stream: movie)
        let player = try #require(direct.avPlayer)
        defer { player.replaceCurrentItem(with: nil) }
        let item = try #require(player.currentItem)
        #expect(!(item is NativeMediaVODPlayerItem))
        #expect(try await item.asset.loadTracks(withMediaType: .audio).isEmpty)
        let duration = try await item.asset.load(.duration)
        #expect(duration.seconds == 12)
        // The local item's duration becomes available asynchronously without
        // transport; the app uses the same ready-item boundary.
        try await AVPlayerEngine.waitUntilItemReady(player: player, timeout: 4)
        #expect(throws: PlayerSourcePositionMismatch(requested: 12, duration: 12)) {
            try AVPlayerEngine.validateInitialPosition(12, for: item)
        }
        try AVPlayerEngine.validateInitialPosition(11.999, for: item)
        try AVPlayerEngine.validateInitialPosition(nil, for: item)
        #expect(player.rate == 0 && player.currentTime() == .zero)
    }

    @MainActor @Test func preflightChecksTheExactManagedCopyWithoutOpeningItsTransport() async throws {
        let source = try fixture("WatchTogetherSilent.mp4")
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "Broadcast.Cut.mp4")
        try FileManager.default.copyItem(at: source.streamURL, to: url)
        let bytes = Int64(try #require(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize))
        let download = DownloadTask(id: "exact-cut", mediaId: "movie-tmdb-14", fileName: url.lastPathComponent,
            status: .completed, bytesWritten: bytes, totalBytes: bytes, destinationPath: url.path,
            mediaTitle: "Test", mediaType: MediaType.movie.rawValue)
        let stream = try #require(DownloadPlaybackPolicy.sessionRequest(for: download)?.stream)
        let probe = try #require(await PlayerSourcePositionMismatch.CheckedLocalDuration.read(for: stream))
        #expect(probe.mismatch(position: 11.999, destination: stream) == nil)
        #expect(probe.mismatch(position: 12, destination: stream) == .init(requested: 12, duration: 12))
        let remote = stream.withStreamURL(URL(string: "https://fixture.invalid/extensionless")!)
        #expect(await PlayerSourcePositionMismatch.CheckedLocalDuration.read(for: remote, loadDuration: { _ in
            Issue.record("Selecting a remote source must not start an extra request.")
            return 12
        }) == nil)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000)], ofItemAtPath: url.path)
        #expect(probe.mismatch(position: 18.5, destination: stream) == nil)
    }

    private func fixture(_ name: String) throws -> StreamInfo {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let path = root.appendingPathComponent("VPStudioTests/Fixtures/NativeMedia/\(name)")
        let url = Bundle(for: SourcePositionFixtureMarker.self).url(forResource: name, withExtension: nil)
            ?? path
        try #require(FileManager.default.fileExists(atPath: url.path))
        return Fixtures.stream(url: url.absoluteString, codec: .h264, fileName: name)
    }
}

private final class SourcePositionFixtureMarker {}
