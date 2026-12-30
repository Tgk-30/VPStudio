import AVFoundation
import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@Suite("Combined-file episode bookmark admission")
@MainActor
struct PlayerEpisodeBookmarkAdmissionTests {
    @Test func staleHistoryCannotOpenTheWrongEpisodeOnEitherEngine() async throws {
        let stream = try fixture()
        let database = try DatabaseManager(inMemoryNamed: "admission-\(UUID().uuidString)")
        try await database.migrate()
        let media = "series-tmdb-4442"
        let episode = "\(media)-s2e1"
        try await database.saveMediaItem(.init(id: media, type: .series, title: "Fixture", tmdbId: 4442))
        let stale = WatchHistory(id: "bookmark", mediaId: media, episodeId: episode, title: "Fixture",
            progress: 7, duration: 12, watchedAt: Date(), isCompleted: false)
        try await database.saveWatchHistory(stale)
        let history = try #require(try await database.fetchWatchHistory(mediaId: media, episodeId: episode))
        let position = try #require(WatchProgressResumePolicy.resumeTime(for: history))
        let bookmark = try #require(PlayerEpisodeBookmarkCheck(position: position,
            coordinate: EpisodePlaybackCoordinate(episodeID: episode), fileName: stream.fileName))
        let native = try await AVPlayerEngine(resolveStream: { $0 }).prepare(stream: stream, remuxMatroska: true, sourceTime: position)
        let player = try #require(native.avPlayer)
        let item = try #require(player.currentItem as? NativeMediaVODPlayerItem)
        defer { player.replaceCurrentItem(with: nil); item.nativeMediaSession.stop() }
        try #require(item.nativeMediaSession.authoredRenditionCounts?.audio == 0)
        let duration = try #require(item.nativeMediaSession.authoredSourceDuration)
        let expected = PlayerSourcePositionMismatch(requested: 7, duration: duration, authoredEpisodeStart: 0)
        #expect(throws: expected) { try AVPlayerEngine.validateEpisodeBookmark(bookmark, for: item) }
        let laterBookmark = try #require(PlayerEpisodeBookmarkCheck(position: 4,
            coordinate: EpisodePlaybackCoordinate(season: 2, episode: 4), fileName: stream.fileName))
        #expect(throws: PlayerSourcePositionMismatch(requested: 4, duration: duration, authoredEpisodeStart: 6.125)) {
            try AVPlayerEngine.validateEpisodeBookmark(laterBookmark, for: item)
        }
        #expect(player.rate == 0)
        await AVPlayerEngine.discardPreparedSession(native)
        #expect(item.nativeMediaSession.snapshot.stopped && item.nativeMediaSession.snapshot.activeJobs == 0)

        for (check, start) in [(bookmark, 0.0), (laterBookmark, 6.125)] {
            var request = VPPlaybackSession.Request(stream: stream)
            KSPlayerEngine.configureInitialPosition(request: &request, resumeTarget: check.position, episodeBookmark: check)
            let rejected = VPPlaybackSession(muted: true)
            defer { rejected.shutdown() }
            rejected.prepare(request)
            let limit = ContinuousClock.now + .seconds(5)
            while rejected.startRefusal == nil, ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(15)) }
            let failure = try #require(KSPlayerEngine.initialPositionMismatch(in: rejected))
            #expect(failure.authoredEpisodeStart == start && failure.requested == check.position)
            #expect(!rejected.hasDisplayedPicture && !rejected.hasStartedPlaying)
        }
        let recovery = PlayerSourcePositionRecovery(
            owner: .init(streamID: stream.id, episodeID: episode, preparationID: UUID()),
            mismatch: expected, requestsPlayback: true)
        #expect(recovery.handoff(to: "replacement") == nil)
        #expect(try await database.fetchWatchHistory(mediaId: media, episodeId: episode) == history)
    }

    @Test func ownedChapterStartAndUnknownChaptersStayPlayable() async throws {
        let stream = try fixture()
        let coordinate = try #require(EpisodePlaybackCoordinate(season: 2, episode: 4))
        let valid = try #require(PlayerEpisodeBookmarkCheck(position: 6.125, coordinate: coordinate, fileName: stream.fileName))
        #expect(PlayerEpisodeBookmarkCheck(position: 7, coordinate: coordinate, fileName: "Only.S02E04.mkv") == nil)
        #expect(PlayerEpisodeBookmarkCheck(position: nil, coordinate: coordinate, fileName: stream.fileName) == nil)
        #expect(valid.mismatch(chapters: [], duration: 12) == nil)

        var sessionRequest = VPPlaybackSession.Request(stream: stream)
        KSPlayerEngine.configureInitialPosition(request: &sessionRequest, resumeTarget: 6.125, episodeBookmark: valid)
        let opened = try await VPSessionFixture.openPaused(sessionRequest)
        #expect(opened.session.currentTime == 6.125 && opened.session.audioTracks.isEmpty)
        #expect(opened.session.startRefusal == nil)
        opened.close()

        let native = try await AVPlayerEngine(resolveStream: { $0 }).prepare(stream: stream, remuxMatroska: true, sourceTime: 6.125)
        let player = try #require(native.avPlayer)
        let item = try #require(player.currentItem as? NativeMediaVODPlayerItem)
        defer { player.replaceCurrentItem(with: nil); item.nativeMediaSession.stop() }
        try AVPlayerEngine.validateEpisodeBookmark(valid, for: item)
        try AVPlayerEngine.validateEpisodeBookmark(nil, for: item)
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        item.add(output)
        defer { item.remove(output) }
        try await AVPlayerEngine.waitUntilItemReady(player: player, timeout: 7)
        let request = AVPlayerSeekRequest(player: player, to: 6.125)
        try #require(await request.wait(timeout: .seconds(6)) == .completed)
        let limit = ContinuousClock.now + .seconds(4)
        var pts = CMTime.invalid
        var picture: CVPixelBuffer?
        while picture == nil, ContinuousClock.now < limit {
            picture = output.copyPixelBuffer(forItemTime: player.currentTime(), itemTimeForDisplay: &pts)
            if picture == nil { try await Task.sleep(for: .milliseconds(15)) }
        }
        #expect(picture != nil && pts.seconds == 6.125 && player.rate == 0)
        await AVPlayerEngine.discardPreparedSession(native)
    }

    @Test func followingChapterProofDoesNotDependOnAnUnrelatedOpeningHeader() throws {
        let target = try #require(EpisodePlaybackCoordinate(season: 2, episode: 4))
        let chapters: [VPPlayerEngine.ChapterInfo] = [
            .init(id: 1, title: "Opening Titles", startTime: 0, endTime: 4),
            .init(id: 2, title: "S02E04", startTime: 4, endTime: 8),
            .init(id: 3, title: "S02E06", startTime: 8, endTime: 12)
        ]
        let file = "Fixture.S02E01E04E06.mkv"
        let check = try #require(PlayerEpisodeBookmarkCheck(position: 9, coordinate: target, fileName: file))
        #expect(check.mismatch(chapters: chapters, duration: 12)?.authoredEpisodeStart == 4)
        let before = try #require(PlayerEpisodeBookmarkCheck(position: 2, coordinate: target, fileName: file))
        #expect(before.mismatch(chapters: chapters, duration: 12) == nil)
    }

    @Test func freshLaterEpisodeDecodesItsFirstPictureOnNativeAndDirect() async throws {
        let stream = try fixture()
        let start = try #require(PlayerAuthoredEpisodeStart(position: nil,
            coordinate: EpisodePlaybackCoordinate(season: 2, episode: 4), fileName: stream.fileName))
        var request = VPPlaybackSession.Request(stream: stream)
        KSPlayerEngine.configureInitialPosition(request: &request, resumeTarget: nil, episodeStart: start)
        let opened = try await VPSessionFixture.openPaused(request)
        #expect(opened.session.currentTime == 6.125 && opened.session.initialPosition == 6.125 && request.start == 0)
        #expect(try greenEpisodePicture(opened.picture))
        opened.close()

        let native = try await AVPlayerEngine(resolveStream: { $0 }).prepare(
            stream: stream, remuxMatroska: true, episodeStart: start)
        let player = try #require(native.avPlayer)
        let item = try #require(player.currentItem as? NativeMediaVODPlayerItem)
        defer { player.replaceCurrentItem(with: nil); item.nativeMediaSession.stop() }
        try #require(item.nativeMediaSession.authoredRenditionCounts?.audio == 0)
        let position = try #require(AVPlayerEngine.authoredEpisodeStart(start, for: item))
        #expect(position == 6.125)
        try await requireNativeEpisodePicture(player: player, item: item, position: position)
        await AVPlayerEngine.discardPreparedSession(native)
    }

    @Test func progressiveLaterEpisodeUsesTheActualNativeItemsChapters() async throws {
        let fixture = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_AUTHORED_PROGRESSIVE_FIXTURE"]
        // The regression runner exports the video-only MP4 generated from the
        // checked-in combined fixture. Ordinary unit runs also exercise policy
        // and the two real media adapters with the checked-in Matroska copy.
        guard let fixture else { return }
        let url = URL(fileURLWithPath: fixture)
        try #require(FileManager.default.fileExists(atPath: url.path))
        let item = AVPlayerItem(url: url)
        let player = AVPlayer(playerItem: item)
        defer { player.replaceCurrentItem(with: nil) }
        try #require(try await item.asset.loadTracks(withMediaType: .audio).isEmpty)
        try await AVPlayerEngine.waitUntilItemReady(player: player, timeout: 5)
        let locales = try await item.asset.load(.availableChapterLocales)
        let locale = try #require(locales.first)
        let groups = try await item.asset.loadChapterMetadataGroups(bestMatchingPreferredLanguages: [locale.identifier])
        var chapters: [VPPlayerEngine.ChapterInfo] = []
        for (id, group) in groups.enumerated() {
            let titleItem = try #require(group.items.first)
            let title = try #require(try await titleItem.load(.stringValue))
            chapters.append(.init(id: id, title: title, startTime: group.timeRange.start.seconds,
                                  endTime: (group.timeRange.start + group.timeRange.duration).seconds))
        }
        #expect(chapters.map(\.title) == ["S02E01", "S02E04"])
        let start = try #require(PlayerAuthoredEpisodeStart(position: nil,
            coordinate: EpisodePlaybackCoordinate(season: 2, episode: 4), fileName: "Fixture.S02E01E04.mp4"))
        #expect(AVPlayerEngine.authoredEpisodeStart(start, for: item) == nil)
        let position = try #require(AVPlayerEngine.authoredEpisodeStart(start, for: item, loadedChapters: chapters))
        #expect(position == 6.125)
        try await requireNativeEpisodePicture(player: player, item: item, position: position)
    }

    @Test func authoredEpisodeStartNeverOverridesResumeOrGuessesUnprovenOffsets() throws {
        let later = EpisodePlaybackCoordinate(season: 2, episode: 4)
        let file = "Fixture.S02E01E04.H264.mkv"
        #expect(PlayerAuthoredEpisodeStart(position: 0, coordinate: later, fileName: file) == nil)
        #expect(PlayerAuthoredEpisodeStart(position: 9, coordinate: later, fileName: file) == nil)
        #expect(PlayerAuthoredEpisodeStart(position: nil, coordinate: later, fileName: "Only.S02E04.mkv") == nil)
        #expect(PlayerAuthoredEpisodeStart(position: nil, coordinate: EpisodePlaybackCoordinate(season: 2, episode: 1),
                                           fileName: file) == nil)
        #expect(PlayerAuthoredEpisodeStart(position: nil, coordinate: EpisodePlaybackCoordinate(season: 2, episode: 3),
                                           fileName: file) == nil)
        let start = try #require(PlayerAuthoredEpisodeStart(position: nil, coordinate: later, fileName: file))
        let target = VPPlayerEngine.ChapterInfo(id: 2, title: "S02E04", startTime: 6.125, endTime: 12)
        let opening = VPPlayerEngine.ChapterInfo(id: 1, title: "S02E01", startTime: 0, endTime: 6.125)
        #expect(start.position(chapters: [opening, target], duration: 12) == 6.125)
        #expect(start.position(chapters: [], duration: 12) == nil)
        #expect(start.position(chapters: [target], duration: 12) == nil)
        #expect(start.position(chapters: [opening, target, target], duration: 12) == nil)
        let overlap = VPPlayerEngine.ChapterInfo(id: 1, title: "S02E01", startTime: 0, endTime: 7)
        #expect(start.position(chapters: [overlap, target], duration: 12) == nil)
        var request = VPPlaybackSession.Request(stream: .nativeLocal(URL(fileURLWithPath: "/tmp/\(file)")))
        KSPlayerEngine.configureInitialPosition(request: &request, resumeTarget: nil, episodeStart: start)
        #expect(request.rules.start != nil)
        KSPlayerEngine.configureInitialPosition(request: &request, resumeTarget: 9, episodeStart: start)
        #expect(request.rules.start == nil && request.start == 9)
    }

    @Test func savedBookmarkChecksPrecedeAttachmentAndSeekWithoutOverridingUserIntent() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"),
                                encoding: .utf8)
        let bookmark = try #require(source.range(of: "let episodeBookmark = recoveryContext == nil"))
        let native = try #require(source.range(of: "try AVPlayerEngine.validateEpisodeBookmark(episodeBookmark, for: item)",
                                                range: bookmark.upperBound..<source.endIndex))
        let attach = try #require(source.range(of: "appState.activeAVPlayer = player", range: native.upperBound..<source.endIndex))
        let initialSeek = try #require(source.range(of: "let initialResumeSeek", range: attach.upperBound..<source.endIndex))
        #expect(source[bookmark.lowerBound..<native.lowerBound].contains("episodeBookmark: episodeBookmark"))
        #expect(source[native.lowerBound..<attach.lowerBound].contains("await AVPlayerEngine.discardPreparedSession(prepared)"))
        #expect(source[attach.lowerBound..<initialSeek.lowerBound].contains("player.currentItem === item"))
        #expect(source[attach.lowerBound..<initialSeek.lowerBound].contains("ContinuousClock.now + .milliseconds(600)"))
        let startSeek = try #require(source.range(of: "let episodeLanding = AVPlayerSeekRequest(player: player, to: authoredStart)",
                                                 range: initialSeek.upperBound..<source.endIndex))
        let play = try #require(source.range(of: "startAVPlayerPlayback(player)", range: startSeek.upperBound..<source.endIndex))
        #expect(source[startSeek.lowerBound..<play.lowerBound].contains("await episodeLanding.wait(until: readinessDeadline)"))
        #expect(source[startSeek.lowerBound..<play.lowerBound].contains("activePreparePlaybackID == preparationID"))
        #expect(source.contains("startsFromBeginning: episodeStart != nil"))
        #expect(source.contains("return recovery.handoff(to: streamID)"))
        #expect(source.contains("let start = recovery.mismatch.authoredEpisodeStart ?? 0"))
    }

    #if os(visionOS)
    @Test func episodeRecoveryRendersAnExplicitStartAndKeepsTheBookmark() throws {
        let mismatch = PlayerSourcePositionMismatch(requested: 7, duration: 12, authoredEpisodeStart: 6.125)
        var actions = 0
        let output = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_PROGRESSIVE_OUTPUT"]
        let sizes: [(String, DynamicTypeSize, CGFloat, CGFloat?)] = [
            ("standard", .large, 440, nil), ("largest", .accessibility5, 360, nil),
            ("constrained", .accessibility5, 360, 480)
        ]
        for (label, type, width, height) in sizes {
            let stage = PlayerStartupStateOverlayView(playbackState: .failed, title: mismatch.title,
                message: mismatch.errorDescription, hasPlayedOnce: false, hasNextStream: false,
                onRetry: { actions += 1 }, onTryNextStream: { actions += 1 }, onClose: { actions += 1 },
                onPlayFromBeginning: { actions += 1 }, startsAtAuthoredEpisode: true)
                .padding(12).frame(width: width, height: height).background(.black)
                .environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, type)
            let renderer = ImageRenderer(content: stage)
            renderer.scale = 2
            let image = try #require(renderer.uiImage)
            #expect(image.size.height > 150)
            if let output {
                try #require(image.pngData()).write(to: URL(fileURLWithPath: output)
                    .appendingPathComponent("episode-bookmark-\(label).png"))
            }
        }
        #expect(actions == 0)
    }
    #endif

    private func fixture() throws -> StreamInfo {
        let source = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/NativeMedia/NativeMediaCombinedEpisodeChapters.mkv")
        try #require(FileManager.default.fileExists(atPath: source.path))
        return .init(streamURL: source, quality: .hd1080p, codec: .h264, audio: .aac, source: .webDL, hdr: .sdr,
            fileName: "Fixture.S02E01E04.H264.mkv", sizeBytes: nil, debridService: "local")
    }

    private func requireNativeEpisodePicture(player: AVPlayer, item: AVPlayerItem, position: TimeInterval) async throws {
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        item.add(output)
        defer { item.remove(output) }
        try await AVPlayerEngine.waitUntilItemReady(player: player, timeout: 6)
        let seek = AVPlayerSeekRequest(player: player, to: position)
        try #require(await seek.wait(timeout: .seconds(6)) == .completed)
        let limit = ContinuousClock.now + .seconds(4)
        var pts = CMTime.invalid
        var picture: CVPixelBuffer?
        while picture == nil, ContinuousClock.now < limit {
            picture = output.copyPixelBuffer(forItemTime: player.currentTime(), itemTimeForDisplay: &pts)
            if picture == nil { try await Task.sleep(for: .milliseconds(15)) }
        }
        let buffer = try #require(picture)
        #expect(pts.seconds == 6.125 && player.rate == 0)
        #expect(try greenEpisodePicture(try #require(buffer.cgImage())))
    }

    private func greenEpisodePicture(_ image: CGImage) throws -> Bool {
        let context = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let pixel = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        return Int(pixel[1]) > Int(pixel[0]) + 32 && Int(pixel[1]) > Int(pixel[2]) + 32
    }
}

