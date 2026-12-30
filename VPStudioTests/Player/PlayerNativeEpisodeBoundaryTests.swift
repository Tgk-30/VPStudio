import AVFoundation
import Testing
@testable import VPStudio

@Suite("Native combined episode completion")
@MainActor
struct PlayerNativeEpisodeBoundaryTests {
    private var chapters: [VPPlayerEngine.ChapterInfo] {
        [.init(id: 1, title: "S02E01", startTime: 0, endTime: 6.125),
         .init(id: 4, title: "S02E04", startTime: 6.125, endTime: 12),
         .init(id: 6, title: "S02E06", startTime: 12, endTime: 18)]
    }

    @Test func configuredEndpointSurvivesReentryButNotAJumpIntoAnotherEpisode() throws {
        let coordinate = try #require(EpisodePlaybackCoordinate(season: 2, episode: 4))
        let boundary = try #require(PlayerNativeEpisodeBoundary(coordinate: coordinate, fileName: "Show.S02E01E04E06.mkv",
            chapters: chapters, duration: 18))
        #expect(boundary.interval == 6.125..<12)
        let item = AVPlayerItem(asset: AVMutableComposition())
        boundary.configure(item, forPosition: 6.125)
        #expect(boundary.isInstalled(on: item) && item.forwardPlaybackEndTime.seconds == 12)
        boundary.configure(item, forPosition: 12)
        #expect(!boundary.isInstalled(on: item) && !item.forwardPlaybackEndTime.isValid)
        boundary.configure(item, forPosition: 5)
        #expect(!item.forwardPlaybackEndTime.isValid)
        boundary.configure(item, forPosition: 8)
        #expect(boundary.isInstalled(on: item))
    }

    @Test func aChapterLabelAloneCannotTrimAStandaloneOrAmbiguousSource() throws {
        let first = try #require(EpisodePlaybackCoordinate(season: 2, episode: 1))
        let later = try #require(EpisodePlaybackCoordinate(season: 2, episode: 4))
        let bundle = "Show.S02E01E04E06.mkv"
        #expect(PlayerNativeEpisodeBoundary(coordinate: first, fileName: "Show.S02E01.mkv",
            chapters: chapters, duration: 18) == nil)
        #expect(PlayerNativeEpisodeBoundary(coordinate: later, fileName: bundle,
            chapters: Array(chapters.dropFirst()), duration: 18) == nil)
        let duplicate = chapters + [.init(id: 9, title: "S02E04", startTime: 8, endTime: 10)]
        #expect(PlayerNativeEpisodeBoundary(coordinate: first, fileName: bundle, chapters: duplicate, duration: 18) == nil)
    }

    @Test func actualTerminalOffsetUsesTheEpisodeClockWithoutClippingTheSourceClock() throws {
        let coordinate = try #require(EpisodePlaybackCoordinate(season: 2, episode: 1))
        let boundary = try #require(PlayerNativeEpisodeBoundary(coordinate: coordinate, fileName: "Show.S02E01E04E06.mkv",
            chapters: chapters, duration: 18))
        #expect(boundary.completedEndpoint(reported: 4) == nil)
        #expect(boundary.completedEndpoint(reported: 6.15) == nil)
        let exact = try #require(boundary.completedEndpoint(reported: 6.1257))
        let engine = VPPlayerEngine()
        engine.currentTime = 6.1257
        engine.duration = 18
        engine.markPlaybackEnded(at: exact, episodeBoundary: exact)
        let timeline = PlayerEpisodeTimeline(sourceDuration: engine.duration, sourceTime: engine.currentTime,
            episodeInterval: boundary.interval, completedEpisodeBoundary: engine.completedEpisodeBoundary)
        #expect(timeline.duration == 6.125 && timeline.elapsed(at: engine.currentTime) == 6.125)
        #expect(engine.currentTime == 6.1257 && engine.duration == 18)
        #expect(!boundary.interval.contains(exact) && boundary.interval.contains(exact.nextDown))
        engine.hasPlaybackEnded = false
        #expect(engine.completedEpisodeBoundary == nil)
        let deliberateJump = PlayerEpisodeTimeline(sourceDuration: engine.duration, sourceTime: engine.currentTime,
            episodeInterval: boundary.interval)
        #expect(deliberateJump.duration == 18)
    }

    @Test func delayedEndCannotCompleteTheSameItemAfterLeavingItsEpisode() throws {
        let coordinate = try #require(EpisodePlaybackCoordinate(season: 2, episode: 1))
        let boundary = try #require(PlayerNativeEpisodeBoundary(coordinate: coordinate, fileName: "Show.S02E01E04E06.mkv",
            chapters: chapters, duration: 18))
        let item = AVPlayerItem(asset: AVMutableComposition())
        boundary.configure(item, forPosition: 5)
        let event = PlayerAVPlaybackEndEvent(item: item, stoppedAt: 6.125, forwardEndpoint: item.forwardPlaybackEndTime.seconds)
        #expect(event.shouldApply(to: item, currentTime: 6.125, playbackIsPaused: true, hasStarted: true, acceptsCallbacks: true))
        boundary.configure(item, forPosition: 7)
        #expect(!event.shouldApply(to: item, currentTime: 7, playbackIsPaused: true, hasStarted: true, acceptsCallbacks: true))
    }
}

@Suite("Expanded combined episode admission")
@MainActor
struct PlayerExpandedEpisodeAdmissionTests {
    @Test func requiredChaptersCanOutliveTheOptionalBudgetAndWaitForAValidClock() async throws {
        var reads = 0
        let (chapters, duration) = try await AVPlayerEngine.expandedChapterProof(required: true,
            deadline: .now + .seconds(5), inventory: {
                try await Task.sleep(for: .milliseconds(700))
                return [.init(id: 0, title: "Episode 1", startTime: 0, endTime: 6.125),
                        .init(id: 1, title: "Episode 4", startTime: 6.125, endTime: 12)]
            }, duration: {
                reads += 1
                return reads == 1 ? .nan : 12
            })
        let coordinate = try #require(EpisodePlaybackCoordinate(season: 2, episode: 4))
        let bounds = PlayerEpisodeChapterBounds.resolve(coordinate: coordinate, fileName: "Fixture.S02E01E04.H264.mp4",
            chapters: chapters, duration: duration)
        #expect(bounds?.start == 6.125)
    }

    @Test(arguments: [false, true])
    func aLaterEpisodeIsCheckedOnItsOwnPausedPictureBeforeCommit(bridged: Bool) async throws {
        let stream = fixture(bridged: bridged)
        let coordinate = try #require(EpisodePlaybackCoordinate(season: 2, episode: 4))
        let start = PlayerAuthoredEpisodeStart(position: nil, coordinate: coordinate, fileName: stream.fileName)
        var session = try await AVPlayerEngine(resolveStream: { $0 }).prepare(
            stream: stream, remuxMatroska: bridged, episodeStart: start)
        let player = try #require(session.avPlayer)
        let item = try #require(player.currentItem)
        defer { (item as? NativeMediaVODPlayerItem)?.nativeMediaSession.stop(); player.replaceCurrentItem(with: nil) }
        try #require(try await item.asset.loadTracks(withMediaType: .audio).isEmpty)
        player.isMuted = true
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        item.add(output)
        defer { item.remove(output) }

        let landing = try await AVPlayerEngine.checkExpandedCandidate(session, stream: stream, resumeAt: 0, episode: coordinate)
        session.expandedLanding = landing
        #expect(landing.position == 6.125 && player.rate == 0 && player.isMuted)
        let chapters = try #require(landing.authoredChapterInventory(for: item, episode: coordinate))
        #expect(chapters.map(\.startTime) == [0, 6.125])
        #expect(landing.authoredChapterInventory(for: item, episode: .init(season: 2, episode: 1)) == nil)
        try AVPlayerEngine.validateExpandedEpisodeLanding(session)

        let deadline = ContinuousClock.now + .seconds(5)
        var pixels: CVPixelBuffer?
        var pts = CMTime.invalid
        while pixels == nil, ContinuousClock.now < deadline {
            pixels = output.copyPixelBuffer(forItemTime: player.currentTime(), itemTimeForDisplay: &pts)
            if pixels == nil { try await Task.sleep(for: .milliseconds(15)) }
        }
        let image = try #require(pixels?.cgImage())
        let ctx = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let rgb = try #require(ctx.data).assumingMemoryBound(to: UInt8.self)
        #expect(pts.seconds >= 6.124 && pts.seconds < 6.135)
        #expect(Int(rgb[1]) > Int(rgb[2]) + 40 && Int(rgb[1]) > Int(rgb[0]) + 40)

        let resume = try await AVPlayerEngine.checkExpandedCandidate(session, stream: stream, resumeAt: 8, episode: coordinate)
        #expect(resume.position == 8 && player.rate == 0)
        // The preflight receipt belongs to both its item and its paused clock.
        #expect(throws: NativeExpandedSourcePreparation.Failure.resumeUnavailable) {
            try AVPlayerEngine.validateExpandedEpisodeLanding(session)
        }
        session.expandedLanding = resume
        try AVPlayerEngine.validateExpandedEpisodeLanding(session)
        player.replaceCurrentItem(with: AVPlayerItem(asset: AVMutableComposition()))
        #expect(throws: NativeExpandedSourcePreparation.Failure.unavailable) {
            try AVPlayerEngine.validateExpandedEpisodeLanding(session)
        }
    }

    @Test func anUnprovedLaterStartAndAConfirmedWrongEpisodeBookmarkCannotPassTheCheck() async throws {
        let first = try #require(EpisodePlaybackCoordinate(season: 2, episode: 1))
        let later = try #require(EpisodePlaybackCoordinate(season: 2, episode: 4))
        let stream = fixture(bridged: false)
        let prepared = try await AVPlayerEngine(resolveStream: { $0 }).prepare(stream: stream, remuxMatroska: false)
        defer { prepared.avPlayer?.replaceCurrentItem(with: nil) }
        await #expect(throws: PlayerSourcePositionMismatch(requested: 8, duration: 12, authoredEpisodeStart: 0)) {
            _ = try await AVPlayerEngine.checkExpandedCandidate(prepared, stream: stream, resumeAt: 8, episode: first)
        }
        await #expect(throws: PlayerSourcePositionMismatch(requested: 3, duration: 12, authoredEpisodeStart: 6.125)) {
            _ = try await AVPlayerEngine.checkExpandedCandidate(prepared, stream: stream, resumeAt: 3, episode: later)
        }

        let generic = fixture(bridged: false, genericChapters: true)
        let unchecked = try await AVPlayerEngine(resolveStream: { $0 }).prepare(stream: generic, remuxMatroska: false)
        defer { unchecked.avPlayer?.replaceCurrentItem(with: nil) }
        await #expect(throws: NativeExpandedSourcePreparation.Failure.episodeStartUnavailable) {
            _ = try await AVPlayerEngine.checkExpandedCandidate(unchecked, stream: generic, resumeAt: 0, episode: later)
        }
        // No change to ordinary non-combined sources or a first episode at zero.
        var standalone = generic
        standalone.fileName = "Fixture.S02E04.H264.mp4"
        let beginning = try await AVPlayerEngine.checkExpandedCandidate(unchecked, stream: standalone, resumeAt: 0, episode: later)
        #expect(beginning.position == 0)
        let firstEpisode = try await AVPlayerEngine.checkExpandedCandidate(prepared, stream: stream, resumeAt: 0, episode: first)
        #expect(firstEpisode.position == 0)
    }

    @Test func theDetachedBridgeCanLandAndDoesNotRetainItsTemporaryOutput() async throws {
        let stream = fixture(bridged: true)
        let episode = try #require(EpisodePlaybackCoordinate(season: 2, episode: 4))
        let start = PlayerAuthoredEpisodeStart(position: nil, coordinate: episode, fileName: stream.fileName)
        var session = try await AVPlayerEngine(resolveStream: { $0 }).prepare(stream: stream, remuxMatroska: true, episodeStart: start)
        let player = try #require(session.avPlayer)
        let item = try #require(player.currentItem as? NativeMediaVODPlayerItem)
        defer { item.nativeMediaSession.stop(); player.replaceCurrentItem(with: nil) }
        try #require(item.nativeMediaSession.authoredRenditionCounts?.audio == 0)
        player.isMuted = true
        #expect(item.outputs.isEmpty)
        session.expandedLanding = try await AVPlayerEngine.checkExpandedCandidate(session, stream: stream, resumeAt: 0, episode: episode)
        #expect(item.outputs.isEmpty && player.rate == 0 && player.isMuted)
        #expect(session.expandedLanding?.position == 6.125)
        try AVPlayerEngine.validateExpandedEpisodeLanding(session)
    }

    private func fixture(bridged: Bool, genericChapters: Bool = false) -> StreamInfo {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/NativeMedia")
        let ext = bridged ? "mkv" : "mp4"
        let name = genericChapters ? "NativeMediaISOChapterTrackVideoOnly.mp4" : "NativeMediaCombinedEpisodeChapters.\(ext)"
        return StreamInfo(streamURL: root.appendingPathComponent(name), quality: .hd1080p, codec: .h264,
            audio: .aac, source: .webDL, hdr: .sdr, fileName: "Fixture.S02E01E04.H264.\(ext)",
            sizeBytes: nil, debridService: "local")
    }
}

@Suite("VPStudio Player Direct authored episode completion")
@MainActor
struct KSAuthoredEpisodeBoundaryTests {
    @Test func decodedPicturesStopAtTheAuthoredBoundaryUntilAnExplicitChapterJump() async throws {
        let url = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/NativeMedia/NativeMediaCombinedEpisodeChapters.mkv")
        let coordinate = try #require(EpisodePlaybackCoordinate(season: 2, episode: 1))
        var request = VPPlaybackSession.Request(stream: .nativeLocal(url))
        KSPlayerEngine.configureInitialPosition(request: &request, resumeTarget: 5.75, episodeCoordinate: coordinate,
            fileName: "Fixture.S02E01E04.H264.mkv")
        let opened = try await VPSessionFixture.openPaused(request)
        defer { opened.close() }
        let session = opened.session
        #expect(session.authoredSection == 0..<6.125)
        #expect(session.activeAuthoredSection == 0..<6.125)
        #expect(session.currentTime == 5.75)
        #expect(try dominantChannel(opened.picture) == 2)
        #expect(session.completedSectionEnd == nil)

        session.play()
        let finishBy = ContinuousClock.now + .seconds(5)
        while session.completedSectionEnd == nil, ContinuousClock.now < finishBy {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(session.completedSectionEnd == 6.125)
        #expect(session.currentTime == 6.125 && session.duration == 12)
        #expect(session.decoderState == .playedToTheEnd)
        let last = try #require(session.thumbnail())
        #expect(try dominantChannel(last) == 2, "the last picture shown belongs to the episode")

        session.pause()
        #expect(await seek(session, to: 6.375))
        #expect(session.completedSectionEnd == nil)
        #expect(session.activeAuthoredSection == nil)
        #expect(try dominantChannel(try #require(session.thumbnail())) == 1)

        #expect(await seek(session, to: 5.75))
        #expect(session.activeAuthoredSection == 0..<6.125)
        #expect(try dominantChannel(try #require(session.thumbnail())) == 2)
        #expect(session.completedSectionEnd == nil)
    }

    private func seek(_ session: VPPlaybackSession, to time: TimeInterval) async -> Bool {
        await withCheckedContinuation { continuation in
            session.seek(to: time) { continuation.resume(returning: $0) }
        }
    }

    private func dominantChannel(_ image: CGImage) throws -> Int {
        let context = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let pixel = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        return (0..<3).max { pixel[$0] < pixel[$1] } ?? -1
    }
}
