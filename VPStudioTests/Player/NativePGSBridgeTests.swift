import AVFoundation
import CoreVideo
import Foundation
import Testing
@testable import VPStudio

@Suite("Native HLS with preserved bitmap captions", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct NativePGSBridgeTests {
    @Test func aCallerWithoutAnOverlayCannotOpenTheMovieWithItsBitmapTracksMissing() async throws {
        let session = try NativeMediaVODSession(stream: Self.stream(Self.fixture))
        await #expect(throws: NativeMatroskaCueCatalog.Failure.unsupported) {
            _ = try await session.start(preparingSourceTime: 0)
        }
        #expect(session.transportSnapshot == nil)
        #expect(session.bitmapSubtitleTracks.isEmpty)
        await session.shutdown()
    }

    @Test(arguments: [19, 20], [false, true])
    func coldSeekKeepsLateInterleavedAudioOnBothPictureRenditions(sequence: Int, composited: Bool) async throws {
        // This is the original stall fixture, not the canonically reinterleaved
        // control. The 40s keyframe precedes 72 video packets before 40s audio.
        let source = Self.fixture.deletingLastPathComponent().appending(path: "NativeMediaSkewedInterleave.mkv")
        let pin = NativeMediaFileReader.RepresentationPin()
        let original = try NativeMediaVODSession(maximumVideoLookahead: 0, consumesBitmapSubtitles: true) { _ in
            try NativeMediaFileReader(url: source, representationPin: pin)
        }
        defer { original.stop() }
        let boundary = Double(sequence * 2)
        _ = try await original.start(preparingSourceTime: composited ? 5 : boundary + 0.5)
        let session = composited ? try original.makeBitmapVideoRendition(track: 3) : original
        defer { session.stop() }
        if composited { _ = try await session.start(preparingSourceTime: 5) }
        #expect(session.compositedBitmapTrack == (composited ? 3 : nil))
        #expect(session.authoredRenditionCounts?.audio == 2)
        for track: Int32 in [0, 1, 2] {
            let data = try await session.resource(.segment(track: track, sequence: sequence))
            let timing = try NativeFragmentTiming(fragment: data)
            #expect(timing.sequenceNumber == UInt32(sequence + 1))
            #expect(timing.duration > 0)
        }
        #expect((session.snapshot.videoEncodingAttempts > 0) == composited)
    }

    @Test(arguments: [false, true])
    func finalIntervalKeepsBothSoundtracksThatEndJustBeforePicture(composited: Bool) async throws {
        // The real picture extends 32 ms beyond two whole AAC streams.
        let source = Self.fixture.deletingLastPathComponent().appending(path: "NativeMediaSkewedInterleave.mkv")
        let original = try NativeMediaVODSession(stream: Self.stream(source), consumesBitmapSubtitles: true)
        defer { original.stop() }
        _ = try await original.start(preparingSourceTime: 5)
        let owner = composited ? try original.makeBitmapVideoRendition(track: 3) : original
        defer { owner.stop() }
        if composited { _ = try await owner.start(preparingSourceTime: 5) }

        let video = try NativeFragmentTiming(fragment: await owner.resource(.segment(track: 0, sequence: 29)))
        #expect(video.sequenceNumber == 30 && video.sampleCount == 24)
        for index: Int32 in [1, 2] {
            let data = try await owner.resource(.segment(track: index, sequence: 29))
            let timing = try NativeFragmentTiming(fragment: data)
            #expect(timing.sequenceNumber == 30 && timing.sampleCount == 92)
            #expect(timing.decodeTime + timing.duration == 2_879_472) // 59.989s, with the common epoch
        }
        #expect((owner.snapshot.videoEncodingAttempts > 0) == composited)
    }

    @Test func actualLoopbackPictureClockKeepsBothTracksAndTheUnindexedClear() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "pgs-hls-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appending(path: "pgs-unindexed-clear.mkv")
        var bytes = try Data(contentsOf: Self.fixture)
        try #require(bytes[36700] == 0xb7)
        bytes[36700] = 0xec // remove only the English 11-second index entry
        try bytes.write(to: source)

        let session = try NativeMediaVODSession(stream: Self.stream(source), consumesBitmapSubtitles: true)
        let url = try await session.start(preparingSourceTime: 39)
        defer { session.stop() }
        #expect(url.isFileURL == false)
        #expect(session.bitmapSubtitleTracks.map(\.index) == [1, 2])
        #expect(session.bitmapSubtitleTracks.map(\.title) == ["English PGS", "French PGS"])
        #expect(session.bitmapSubtitleTracks.map(\.language) == ["eng", "fra"])
        #expect(session.authoredRenditionCounts?.text == 0 && session.authoredRenditionCounts?.audio == 0)
        #expect(session.authoredCaptionTrack(names: ["English PGS"], language: "eng") == nil)
        let manifest = String(decoding: try await session.resource(.master), as: UTF8.self)
        #expect(!manifest.contains("SUBTITLES") && !manifest.contains("wvtt"))
        await #expect(throws: NativeMediaVODPlan.Failure.resourceUnavailable) {
            _ = try await session.resource(.subtitle(track: 1, sequence: 0))
        }
        await #expect(throws: NativeMediaVODPlan.Failure.resourceUnavailable) {
            _ = try await session.resource(.playlist(track: 2))
        }

        let item = NativeMediaVODPlayerItem(url: url, session: session)
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ])
        item.add(output)
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        defer {
            player.pause()
            item.remove(output)
            player.replaceCurrentItem(with: nil)
        }
        try await AVPlayerEngine.waitUntilItemReady(player: player, timeout: 8)
        let sequence: [(Double, Int, Double)] = [(39, 2, 39), (10.75, 2, 4), (11, 0, 11), (5, 2, 4)]
        for (target, regionCount, start) in sequence {
            let request = AVPlayerSeekRequest(player: player, to: target)
            try #require(await request.wait(timeout: .seconds(6)) == .completed)
            var picture = CMTime.invalid
            var pixels: CVPixelBuffer?
            let deadline = ContinuousClock.now + .seconds(3)
            while pixels == nil, ContinuousClock.now < deadline {
                let candidate = output.copyPixelBuffer(forItemTime: player.currentTime(), itemTimeForDisplay: &picture)
                if abs(picture.seconds - target) <= 0.001 { pixels = candidate }
                if pixels == nil { try await Task.sleep(for: .milliseconds(20)) }
            }
            let decoded = try #require(pixels, "No loopback picture at \(target); last displayed clock = \(picture.seconds)")
            #expect(CVPixelBufferGetWidth(decoded) == 320 && CVPixelBufferGetHeight(decoded) == 180)
            let clock = player.currentTime()
            var origins: [[CGPoint]] = []
            for track: Int32 in [1, 2] {
                let window = try #require(session.bitmapSubtitleWindow(track: track, at: picture.seconds))
                let loaded = try await session.loadBitmapSubtitle(window)
                let bitmap = try #require(loaded)
                #expect(window.startTime == start && bitmap.regions.count == regionCount)
                origins.append(bitmap.regions.map(\.origin))
            }
            if regionCount > 0 { #expect(origins[0] != origins[1]) }
            #expect(CMTimeCompare(clock, player.currentTime()) == 0 && player.rate == 0)
            print("PGS HLS picture=\(picture.seconds) displayStart=\(start) regions=\(regionCount) playbackRate=\(player.rate)")
        }
        #expect(session.snapshot.videoEncodingAttempts == 0)
        #if os(visionOS)
        let overlay = NativeBitmapSubtitlePresentation()
        let tracks = session.bitmapSubtitleTracks
        try #require(tracks.count == 2)
        overlay.select(tracks[0], item: item)
        overlay.refresh(player: player)
        overlay.select(tracks[1], item: item)
        overlay.refresh(player: player)
        let deadline = ContinuousClock.now + .seconds(2)
        while overlay.display == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(15)) }
        let visible = try #require(overlay.display)
        #expect(visible.regions.map(\.origin) == [CGPoint(x: 900, y: 180), CGPoint(x: 970, y: 282)])
        #expect(overlay.selectedTrack(in: item) == tracks[1])
        #expect(overlay.selectedTrack(in: AVPlayerItem(url: url)) == nil)
        overlay.select(tracks[0], item: item)
        overlay.refresh(player: player)
        overlay.reset()
        try await Task.sleep(for: .milliseconds(100))
        #expect(overlay.display == nil && overlay.selectedTrack(in: item) == nil)
        #expect(player.rate == 0 && abs(player.currentTime().seconds - 5) < 0.001)
        let reason = PlayerSubtitleExpansionRecovery.Reason.bitmapInVideoWindow
        #expect(reason.action == .openSubtitles && reason.actionTitle == "Subtitles")
        #endif
        let oldWindow = try #require(session.bitmapSubtitleWindow(track: 1, at: 5))
        await session.shutdown()
        #expect(session.bitmapSubtitleTracks.isEmpty)
        await #expect(throws: NativeMediaVODSession.Failure.unavailable) {
            _ = try await session.loadBitmapSubtitle(oldWindow)
        }
    }

    private static var fixture: URL {
        TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Fixtures/NativeMedia/PGSTrackSwitch.mkv")
    }

    private static func stream(_ url: URL) -> StreamInfo {
        Fixtures.stream(url: url.absoluteString, codec: .h264, fileName: url.lastPathComponent, debridService: "local")
    }
}
