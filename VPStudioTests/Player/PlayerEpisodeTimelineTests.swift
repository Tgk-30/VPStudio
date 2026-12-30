import AVFoundation
import SwiftUI
import Testing
@testable import VPStudio

@Suite("Windowed episode transport clock")
@MainActor
struct PlayerEpisodeTimelineTests {
    @Test func aMidFileEpisodeNeedsBothProvenEdgesToOwnTheTimeline() throws {
        let chapters: [VPPlayerEngine.ChapterInfo] = [
            .init(id: 1, title: "S02E01", startTime: 0, endTime: 600),
            .init(id: 2, title: "S02E04", startTime: 600, endTime: 1_200),
            .init(id: 3, title: "S02E06", startTime: 1_200, endTime: 1_800),
        ]
        let coordinate = try #require(EpisodePlaybackCoordinate(season: 2, episode: 4))
        let episodeID = "fixture-s2e4"
        let combined = "Fixture.S02E01E04E06.mkv"
        func scope(_ chapterList: [VPPlayerEngine.ChapterInfo], fileName: String = combined) -> PlayerChapterBrowserScope {
            .resolve(episodeID: episodeID, coordinate: coordinate, fileName: fileName, chapters: chapterList, duration: 1_800)
        }
        #expect(scope(chapters).verifiedEpisodeInterval == 600..<1_200)
        let missingFollowing = Array(chapters.prefix(2))
        let restart = try #require(PlayerEpisodeChapterBounds.resolve(coordinate: coordinate, fileName: combined,
            chapters: missingFollowing, duration: 1_800))
        #expect(restart.start == 600 && restart.followingStart == nil)
        #expect(scope(missingFollowing) == .unverified(id: episodeID, coordinate: coordinate))
        #expect(scope(missingFollowing).verifiedEpisodeInterval == nil)
        #expect(scope(Array(chapters.suffix(2))).verifiedEpisodeInterval == nil)
        #expect(scope(chapters, fileName: "Fixture.S02E04.mkv") == .wholeFile)
        #expect(scope(missingFollowing, fileName: "Fixture.S02E01E04.mkv").verifiedEpisodeInterval == 600..<1_800)
    }

    @Test func theRailAndWindowedSeekStatusShareTheSameVerifiedEpisodeScope() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"),
            encoding: .utf8)
        let start = try #require(source.range(of: "private var episodeTransportInterval: Range<TimeInterval>?"))
        let end = try #require(source.range(of: "private var episodePlaybackTimeline:", range: start.upperBound..<source.endIndex))
        let interval = source[start.lowerBound..<end.lowerBound]
        #expect(interval.contains("PlayerChapterBrowserScope.resolve(") && interval.contains(".verifiedEpisodeInterval"))
        #expect(!interval.contains("bounds.followingStart ?? engine.duration"))
        // Check each consumer, without requiring the clock to be its last argument.
        let scrubber = try #require(source.range(of: "return PlayerProgressScrubberView("))
        let rail = source[scrubber.upperBound...]
        let endOfRail = try #require(rail.range(of: ".id(revision)"))
        #expect(rail[..<endOfRail.lowerBound].contains("episodeInterval: episodeTransportInterval"))
        for view in ["PlayerPausedSeekStatusOverlay", "PlayerPausedSeekStatusView"] {
            let status = try #require(source.range(of: "\(view)(state: shown,"))
            let arguments = source[status.upperBound...].prefix(while: { $0 != ")" })
            #expect(arguments.contains("episodeTimeline: episodePlaybackTimeline"))
        }
    }

    @Test func theRealScrubberShowsEpisodeTimeAndKeepsTheSourcePosition() throws {
        let timeline = PlayerEpisodeTimeline(sourceDuration: 3_600, sourceTime: 3_360, episodeInterval: 3_300..<3_600)
        #expect(timeline.duration == 300 && timeline.elapsed(at: 3_360) == 60)
        #expect(timeline.seekTarget(at: 60) == 3_360)
        #expect(timeline.bufferedFraction(0.9) == 0 && timeline.bufferedFraction(0.95) == 0.4)
        #expect(timeline.seekTarget(at: 300) == 3_600)
        #expect(!timeline.containsChapter(at: 3_299) && timeline.containsChapter(at: 3_300))

        let engine = VPPlayerEngine()
        engine.duration = 3_600
        engine.currentTime = 3_360
        engine.bufferedPercent = 0.95
        engine.loadChapters([
            .init(id: 0, title: "S02E01", startTime: 0, endTime: 3_300),
            .init(id: 1, title: "S02E04", startTime: 3_300, endTime: 3_600)
        ])
        let folder = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_PROGRESSIVE_OUTPUT"]
        var commits: [TimeInterval] = []
        for (label, size) in [("standard", DynamicTypeSize.large), ("largest", .accessibility5)] {
            let view = PlayerProgressScrubberView(
                engine: engine, isScrubbing: .constant(false), scrubTime: .constant(0),
                sourceRevision: UUID(), ownsSource: { true }, motionAnimationsEnabled: false,
                seekInterval: 10, seekPreviewImage: nil, onScrubBegin: {}, onPreviewRequest: { _ in },
                onSeek: { commits.append($0) }, onScrubEnd: {}, episodeInterval: 3_300..<3_600
            )
            .frame(width: 540)
            .padding(18)
            .background(.black)
            .environment(\.dynamicTypeSize, size)
            .environment(\.colorScheme, .dark)
            let render = ImageRenderer(content: view)
            render.scale = 2
            let image = try #require(render.uiImage)
            #expect(image.size.width == 576 && image.size.height > 40)
            if let folder {
                try #require(image.pngData()).write(to: URL(fileURLWithPath: folder)
                    .appendingPathComponent("episode-scrubber-\(label).png"))
            }
        }
        #expect(engine.currentTime == 3_360 && commits.isEmpty)
    }

    @Test func touchAndAccessibleTargetsMapToSourceTimeWithoutSeekingIntoANeighboringEpisode() throws {
        let clock = PlayerEpisodeTimeline(sourceDuration: 3_600, sourceTime: 1_260, episodeInterval: 1_200..<1_800)
        let source = UUID()
        var drag = try #require(PlayerScrubPolicy.DragSession(source: source, startX: 200,
            width: 400, duration: clock.duration))
        let finished = drag.finish(source: source, startX: 200, translationX: 0,
            velocityX: 0, chapters: [])
        let dragCommit = try #require(finished)
        #expect(clock.seekTarget(at: dragCommit.time) == 1_500)
        let adjustment = try #require(PlayerViewPolicy.scrubberAdjustmentTarget(.increment,
            currentTime: 90, duration: clock.duration, seekInterval: 10, forwardSeekInterval: 30))
        #expect(clock.seekTarget(at: adjustment) == 1_320)
        #expect(clock.seekTarget(at: -60) == 1_200)
        #expect(clock.seekTarget(at: clock.duration) == 1_799.75)
        #expect(!clock.containsChapter(at: 1_800))
    }

    @Test func anExplicitChapterOutsideTheEpisodeAndAnUnprovenSourceKeepAFileTimeline() {
        for time in [10.0, 2_100, .nan] {
            let clock = PlayerEpisodeTimeline(sourceDuration: 3_600, sourceTime: time, episodeInterval: 1_200..<1_800)
            #expect(clock.episodeInterval == nil && clock.duration == 3_600)
            #expect(clock.seekTarget(at: 900) == 900)
            #expect(clock.bufferedFraction(0.75) == 0.75)
        }
        let unknown = PlayerEpisodeTimeline(sourceDuration: 0, sourceTime: 50, episodeInterval: 1_200..<1_800)
        #expect(unknown.episodeInterval == nil && unknown.duration == 0 && unknown.elapsed(at: 50) == 50)
    }

    @Test func rightEdgeOfTheEpisodeKeepsTheDecodedPictureBeforeTheFollowingChapter() async throws {
        let url = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/NativeMedia/NativeMediaCombinedEpisodeChapters.mkv")
        let stream = StreamInfo(streamURL: url, quality: .hd1080p, codec: .h264, audio: .aac, source: .webDL, hdr: .sdr,
            fileName: "Fixture.S02E01E04.H264.mkv", sizeBytes: nil, debridService: "local")
        let native = try await AVPlayerEngine(resolveStream: { $0 }).prepare(stream: stream, remuxMatroska: true)
        let player = try #require(native.avPlayer)
        let item = try #require(player.currentItem as? NativeMediaVODPlayerItem)
        defer { player.replaceCurrentItem(with: nil); item.nativeMediaSession.stop() }
        try #require(item.nativeMediaSession.authoredRenditionCounts?.audio == 0)
        let chapters = try #require(item.authoredChapters)
        let coordinate = try #require(EpisodePlaybackCoordinate(season: 2, episode: 1))
        let bounds = try #require(PlayerEpisodeChapterBounds.resolve(coordinate: coordinate,
            fileName: stream.fileName, chapters: chapters, duration: 12))
        let end = try #require(bounds.followingStart)
        let clock = PlayerEpisodeTimeline(sourceDuration: 12, sourceTime: 2, episodeInterval: 0..<end)
        let target = clock.seekTarget(at: clock.duration)
        #expect(end == 6.125 && target == 5.875)

        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        item.add(output)
        defer { item.remove(output) }
        try await AVPlayerEngine.waitUntilItemReady(player: player, timeout: 6)
        let seek = AVPlayerSeekRequest(player: player, to: target)
        try #require(await seek.wait(timeout: .seconds(6)) == .completed)
        let deadline = ContinuousClock.now + .seconds(4)
        var frame: CVPixelBuffer?
        var pts = CMTime.invalid
        while frame == nil, ContinuousClock.now < deadline {
            frame = output.copyPixelBuffer(forItemTime: player.currentTime(), itemTimeForDisplay: &pts)
            if frame == nil { try await Task.sleep(for: .milliseconds(15)) }
        }
        let nativeFrame = try #require(frame)
        let nativePicture = try #require(nativeFrame.cgImage())
        #expect(pts.seconds == target && player.rate == 0)
        #expect(try isBlue(nativePicture))
        await AVPlayerEngine.discardPreparedSession(native)

        var request = VPPlaybackSession.Request(stream: .nativeLocal(url))
        KSPlayerEngine.configureInitialPosition(request: &request, resumeTarget: target)
        let opened = try await VPSessionFixture.openPaused(request)
        defer { opened.close() }
        #expect(opened.session.currentTime == target)
        #expect(try isBlue(opened.picture))
    }

    private func isBlue(_ image: CGImage) throws -> Bool {
        let context = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let pixel = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        return Int(pixel[2]) > Int(pixel[0]) + 40 && Int(pixel[2]) > Int(pixel[1]) + 40
    }
}
