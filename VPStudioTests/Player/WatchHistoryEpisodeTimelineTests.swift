import AVFoundation
import Foundation
import GRDB
import SwiftUI
import Testing
@testable import VPStudio

@Suite("Combined-file episode history timeline")
@MainActor
struct WatchHistoryEpisodeTimelineTests {
    private static let mediaID = "series-tmdb-4442"

    @Test func shelfAndResumeUseTheEpisodeClockButKeepTheExactSeek() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("timeline.sqlite").path
        let expected = try history(episode: 4, at: 3_360, start: 3_300, duration: 3_600, date: 100)
        let opening = try history(episode: 5, at: 3_400, start: 3_400, duration: 3_600, date: 200)
        do {
            let db = try DatabaseManager(path: path)
            try await db.migrate()
            try await seedSeries(in: db)
            try await db.saveWatchHistory(expected)
            try await db.saveWatchHistory(opening)
        }
        let cold = try DatabaseManager(path: path)
        let row = try #require(try await cold.fetchWatchHistory(mediaId: Self.mediaID, episodeId: expected.episodeId))
        #expect(row.episodeInterval == 3_300..<3_600)
        #expect(row.progress == 3_360 && row.duration == 3_600)
        #expect(!row.isCompleted && WatchProgressResumePolicy.resumeTime(for: row) == 3_360)
        let shelf = try await cold.fetchUnfinishedWatchHistoryBatch(after: nil)
        #expect(shelf.records.map(\.episodeId) == [expected.episodeId])
        #expect(try await cold.fetchSeriesNavigationCheckpoint(mediaID: Self.mediaID)?.episodeId == expected.episodeId)
        #expect(row.viewedSeconds == 60 && row.viewingDuration == 300 && row.progressPercent == 0.2)
        #expect(ContinueWatchingCardPolicy.remainingLabel(seconds: ContinueWatchingCardPolicy.remainingSeconds(for: row)) == "4m left")
        #expect(ContinueWatchingCardPolicy.progress(for: row) == 0.2)
        let detail = SeriesDetailPresentationPolicy.episodePlayback(history: row, isWatched: false)
        #expect(detail.resume == 3_360 && detail.progress == 0.2 && detail.timingText(catalogRuntime: 50) == "4m left")
        let series = MediaItem(id: Self.mediaID, type: .series, title: "Fixture", tmdbId: 4442)
        let historyRow = LibraryHistoryPolicy.row(for: row, metadata: [Self.mediaID: series], cachedEpisodes: [:])
        #expect(historyRow.resume == 3_360 && historyRow.progress == 0.2 && historyRow.status == "4m left")
        let search = SearchSpotlightResume(history: row, destination: historyRow.preview, position: 3_360)
        #expect(search.positionLabel == "Resume from 1:00" && search.progressFraction == 0.2)
        let poster = LibraryPosterWatchStatus.latest(for: row, type: .series)
        #expect(poster == .inProgress(fraction: 0.2))
        if let folder = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_PROGRESSIVE_OUTPUT"] {
            for (label, size) in [("standard", DynamicTypeSize.large), ("largest", .accessibility5)] {
                let view = MediaCardView(item: historyRow.preview, progressPercent: ContinueWatchingCardPolicy.progress(for: row),
                    presentation: .continueWatching, remainingSeconds: ContinueWatchingCardPolicy.remainingSeconds(for: row))
                    .padding(16).background(.black)
                    .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
                    .environment(\.artworkDemandSuspended, true)
                let render = ImageRenderer(content: view)
                render.scale = 2
                let image = try #require(render.uiImage)
                try #require(image.pngData()).write(to: URL(fileURLWithPath: folder)
                    .appendingPathComponent("late-episode-resume-\(label).png"))
            }
        }
    }

    @Test func earlyEpisodesShowTheirOwnRemainingTimeAndCannotResumeIntoTheNext() throws {
        let row = try history(episode: 1, at: 80, start: nil, following: 200, duration: 3_600)
        #expect(row.episodeInterval == 0..<200)
        #expect(row.progressPercent == 0.4 && row.remainingSeconds(at: 80) == 120)
        #expect(WatchProgressResumePolicy.resumeTime(for: row) == 80)
        var moved = row
        moved.progress = 200
        #expect(WatchProgressResumePolicy.resumeTime(for: moved) == nil)
        moved.progress = 180
        #expect(WatchProgressResumePolicy.resumeTime(for: moved) == nil)

        let legacy = try history(episode: 1, at: 80, start: nil, duration: 3_600)
        #expect(legacy.episodeInterval == nil && legacy.remainingSeconds(at: 80) == 3_520)
        #expect(WatchProgressResumePolicy.resumeTime(for: legacy) == 80)
        let short = try history(episode: 4, at: 11.125, start: 6.125, duration: 12)
        #expect(WatchProgressResumePolicy.resumeTime(for: short) == 11.125)
        #expect(short.remainingSeconds(at: 11.125) == 0.875)
        let brief = try history(episode: 4, at: 7, start: 6.125, duration: 12)
        #expect(brief.viewedSeconds == 0.875 && WatchProgressResumePolicy.resumeTime(for: brief) == nil)
        let firstResumable = try history(episode: 4, at: 7.125, start: 6.125, duration: 12)
        #expect(WatchProgressResumePolicy.resumeTime(for: firstResumable) == 7.125)
        var invalid = short
        invalid.progress = 6
        #expect(WatchProgressResumePolicy.resumeTime(for: invalid) == nil)
    }

    @Test func additiveMigrationPreservesPreviousRowsAndOldBackups() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("previous.sqlite").path
        let legacy = try history(episode: 1, at: 200, start: nil, duration: 1_200)
        do {
            let db = try DatabaseManager(path: path)
            try await db.migrate()
            try await seedSeries(in: db)
            try await db.saveWatchHistory(legacy)
        }
        let raw = try DatabaseQueue(path: path)
        // Recreate the immediately preceding schema in this disposable copy.
        try await raw.write { db in
            try db.execute(sql: "ALTER TABLE watch_history DROP COLUMN episodeStartTime")
            try db.execute(sql: "ALTER TABLE watch_history DROP COLUMN episodeEndTime")
            try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'v27_watch_history_episode_interval'")
        }
        let original = try await raw.read { db in
            try Row.fetchOne(db, sql: "SELECT * FROM watch_history").map(WatchHistory.init(row:))
        }
        let migrated = try DatabaseManager(path: path)
        try await migrated.migrate()
        try await migrated.migrate()
        let after = try #require(try await migrated.fetchWatchHistory(mediaId: Self.mediaID, episodeId: legacy.episodeId))
        #expect(after == original && after.episodeInterval == nil)
        #expect(WatchProgressResumePolicy.resumeTime(for: after) == 200)
        let columns = try await raw.read { db in try db.columns(in: "watch_history").map(\.name) }
        #expect(columns.suffix(2) == ["episodeStartTime", "episodeEndTime"])

        let annotated = try history(episode: 4, at: 3_360, start: 3_300, duration: 3_600)
        let encoded = try JSONEncoder().encode(annotated)
        #expect(try JSONDecoder().decode(WatchHistory.self, from: encoded) == annotated)
        var previousBackup = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        previousBackup.removeValue(forKey: "episodeStartTime")
        previousBackup.removeValue(forKey: "episodeEndTime")
        let restored = try JSONDecoder().decode(WatchHistory.self, from: JSONSerialization.data(withJSONObject: previousBackup))
        #expect(restored.episodeInterval == nil && restored.progress == 3_360 && restored.duration == 3_600)
    }

    @Test func reloadedLateFileCheckpointDecodesTheExactPictureOnBothEngines() async throws {
        let stream = fixture()
        let db = try DatabaseManager(inMemoryNamed: "episode-source-clock-\(UUID().uuidString)")
        try await db.migrate()
        try await seedSeries(in: db)
        let saved = try history(episode: 4, at: 11.125, start: 6.125, duration: 12)
        try await db.saveWatchHistory(saved)
        let row = try #require(try await db.fetchWatchHistory(mediaId: Self.mediaID, episodeId: saved.episodeId))
        let position = try #require(WatchProgressResumePolicy.resumeTime(for: row))
        #expect(position == 11.125)
        let check = try #require(PlayerEpisodeBookmarkCheck(position: position,
            coordinate: EpisodePlaybackCoordinate(season: 2, episode: 4), fileName: stream.fileName))
        var request = VPPlaybackSession.Request(stream: stream)
        KSPlayerEngine.configureInitialPosition(request: &request, resumeTarget: position, episodeBookmark: check)
        let opened = try await VPSessionFixture.openPaused(request)
        defer { opened.close() }
        let directIsGreen = try isGreen(opened.picture)
        #expect(opened.session.startRefusal == nil)
        #expect(opened.session.currentTime == position && directIsGreen)

        let native = try await AVPlayerEngine(resolveStream: { $0 }).prepare(stream: stream, remuxMatroska: true, sourceTime: position)
        let player = try #require(native.avPlayer)
        let item = try #require(player.currentItem as? NativeMediaVODPlayerItem)
        defer { player.replaceCurrentItem(with: nil); item.nativeMediaSession.stop() }
        try #require(item.nativeMediaSession.authoredRenditionCounts?.audio == 0)
        try AVPlayerEngine.validateEpisodeBookmark(check, for: item)
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        item.add(output)
        defer { item.remove(output) }
        try await AVPlayerEngine.waitUntilItemReady(player: player, timeout: 6)
        let seek = AVPlayerSeekRequest(player: player, to: position)
        try #require(await seek.wait(timeout: .seconds(6)) == .completed)
        let nativeDeadline = ContinuousClock.now + .seconds(4)
        var pts = CMTime.invalid
        var result: CVPixelBuffer?
        while result == nil, ContinuousClock.now < nativeDeadline {
            result = output.copyPixelBuffer(forItemTime: player.currentTime(), itemTimeForDisplay: &pts)
            if result == nil { try await Task.sleep(for: .milliseconds(15)) }
        }
        let buffer = try #require(result)
        let picture = try #require(buffer.cgImage())
        let nativeIsGreen = try isGreen(picture)
        #expect(pts.seconds == position && player.rate == 0 && nativeIsGreen)
        await AVPlayerEngine.discardPreparedSession(native)
        #expect(try await db.fetchWatchHistory(mediaId: Self.mediaID, episodeId: saved.episodeId) == row)
    }

    private func seedSeries(in db: DatabaseManager) async throws {
        try await db.saveMediaItem(.init(id: Self.mediaID, type: .series, title: "Fixture", tmdbId: 4442))
    }

    private func history(episode: Int, at position: TimeInterval, start: TimeInterval?, following: TimeInterval? = nil,
                         duration: TimeInterval, date: TimeInterval = 100) throws -> WatchHistory {
        try #require(PlayerWatchProgressPolicy.makeSnapshot(mediaId: Self.mediaID, episodeId: "\(Self.mediaID)-s2e\(episode)",
            mediaTitle: "Fixture", stream: fixture(), currentTime: position, duration: duration,
            authoredEpisodeStart: start, followingEpisodeStart: following, watchedAt: Date(timeIntervalSince1970: date)))
    }

    private func fixture() -> StreamInfo {
        let url = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/NativeMedia/NativeMediaCombinedEpisodeChapters.mkv")
        return .init(streamURL: url, quality: .hd1080p, codec: .h264, audio: .aac, source: .webDL, hdr: .sdr,
                     fileName: "Fixture.S02E01E04.H264.mkv", sizeBytes: nil, debridService: "local")
    }

    private func temporaryDirectory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("episode-timeline-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func isGreen(_ image: CGImage) throws -> Bool {
        let context = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        return Int(bytes[1]) > Int(bytes[0]) + 32 && Int(bytes[1]) > Int(bytes[2]) + 32
    }
}
