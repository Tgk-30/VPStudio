import AVFoundation
import CoreVideo
import Foundation
import Testing
@testable import VPStudio

@Suite("Progressive High 10 in AVPlayer", .serialized)
struct NativeProgressiveHigh10Tests {
    @Test func releaseNamingNominatesOnlyExplicitSDRAVCProgressiveCandidates() {
        let delivery = "https://fixture.invalid/opaque"
        for name in ["Film.x264.Hi10P.mp4", "Film.HIGH10.MOV", "Film.Hi10P.m4v",
                     "Film.[H.264 10-bit].MP4", "Film.[10bit AVC1].m4v"] {
            let stream = Fixtures.stream(url: delivery, codec: .h264, fileName: name)
            let selector = PlayerEngineSelector()
            #expect(selector.supportsNativeBridge(for: stream))
            #expect(selector.engineOrder(for: stream, playbackMode: .apple) == [.avPlayer])
            #expect(selector.engineOrder(for: stream, playbackMode: .ksPlayerDirect) == [.ksPlayer])
        }
        for stream in [
            Fixtures.stream(url: delivery, codec: .h264, fileName: "Ordinary.H264.mp4"),
            Fixtures.stream(url: delivery, codec: .h264, fileName: "Film.Hi10Place.mp4"),
            Fixtures.stream(url: delivery, codec: .h264, fileName: "Film.Hi10P.SBS.3D.mp4"),
            Fixtures.stream(url: delivery, codec: .h265, fileName: "Film.HEVC.Hi10P.mp4"),
            Fixtures.stream(url: delivery, codec: .h264, hdr: .hdr10, fileName: "Film.Hi10P.mp4"),
            Fixtures.stream(url: delivery, codec: .h264, fileName: "Film.Hi10P.m3u8"),
            Fixtures.stream(url: delivery, codec: .unknown, fileName: "Film.10bit.mp4"),
            Fixtures.stream(url: delivery, codec: .h264, fileName: "Film.AVC.10bit.H.265.mp4"),
            Fixtures.stream(url: delivery, codec: .h264, hdr: .hdr10, fileName: "Film.AVC.10bit.mp4"),
            Fixtures.stream(url: delivery, codec: .h264, fileName: "Film.AVC.10bit.SBS.3D.mp4"),
        ] {
            #expect(!PlayerEngineSelector().supportsNativeBridge(for: stream))
        }
    }

    @Test func extensionlessReadyAVC10BitRetainsTheExactRangeCapability() throws {
        let name = "Series.S02E03.[AVC.10-bit].mp4"
        let length: Int64 = 542_798
        let context = try #require(StreamRecoveryContext(infoHash: String(repeating: "a", count: 40),
            seasonNumber: 2, episodeNumber: 3, mediaID: "tmdb-100", mediaType: .series,
            resolvedFileName: name, resolvedFileSizeBytes: length, resolutionAuthority: .yawfStream,
            reuseExistingTransferOnly: true))
        let stream = Fixtures.stream(url: "https://fixture.invalid/api/external-stream/fixture/opaque",
                                     codec: .unknown, fileName: name, sizeBytes: length,
                                     debridService: "yawfStream", recoveryContext: context)
        let ready = stream.markingTrustedConfiguredServerURL(issuedReadyFile: true)
        #expect(ready.streamURL.pathExtension.isEmpty)
        #expect(PlayerEngineSelector().supportsNativeBridge(for: ready))
        #expect(NativeMediaVODSession.readyNativeRangeLength(ready) == length)
        #expect(NativeMediaVODSession.readyNativeRangeLength(stream) == nil)
    }

    @Test func packetPreservingCaptionOwnerDoesNotConvertHigh10() async throws {
        let session = try NativeMediaVODSession(stream: Self.source())
        defer { session.stop() }
        await #expect(throws: NativeMediaVODSession.Failure.unsupported) {
            try await session.start(preparingSourceTime: 4.2, requiresPacketPreservation: true)
        }
        await session.shutdown()
        #expect(session.snapshot.videoEncodingAttempts == 0 && session.snapshot.activeJobs == 0)
    }

    @Test func authoredISOIndexProducesValidatedMain10AndTimedTextAtTheSavedPosition() async throws {
        let stream = try Self.source()
        let session = try NativeMediaVODSession(stream: stream)
        defer { session.stop() }
        _ = try await session.start(preparingSourceTime: 4.2)
        let master = String(decoding: try await session.resource(.master), as: UTF8.self)
        #expect(master.contains("hvc1.2.") && master.contains("wvtt") && !master.contains("avc1."))
        #expect(master.contains("RESOLUTION=320x192") && master.contains("TIME-OFFSET=4.200000"))
        let initialization = try await session.resource(.initialization(track: 0))
        let description = try NativeMediaHLSVideoDescription(initialization: initialization)
        #expect(description.bitDepth == 10 && description.videoRange == nil)
        #expect(initialization.range(of: Data("colrnclx".utf8) + Data([0, 2, 0, 2, 0, 6, 0])) != nil)
        let caption = try await session.resource(.subtitle(track: 1, sequence: 2))
        #expect(String(decoding: caption, as: UTF8.self).contains("Colour and captions at the saved position."))
        #expect(session.captionPresentation(track: 1, at: 4.2)?.text == "Colour and captions at the saved position.")
        #expect(try #require(session.captionPresentation(track: 1, at: 4.9)).text == nil)
        var converted: [Int: Data] = [:]
        for sequence in [2, 0, 3, 1] {
            let data = try await session.resource(.segment(track: 0, sequence: sequence))
            let timing = try NativeFragmentTiming(fragment: data)
            #expect(timing.sequenceNumber == UInt32(sequence + 1) && timing.sampleCount == 50 && timing.duration == 180_000)
            converted[sequence] = data
        }
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_PROGRESSIVE_HIGH10_EXPORT"] {
            var movie = initialization
            for sequence in 0..<4 { movie.append(try #require(converted[sequence])) }
            try movie.write(to: URL(fileURLWithPath: output).appendingPathComponent("converted-high10.mp4"))
        }
        await session.shutdown()
        #expect(session.snapshot.stopped && session.snapshot.activeJobs == 0)
    }

    @MainActor @Test func defaultEngineDecodesChangingPicturesAndSubtitleThroughColdResume() async throws {
        let stream = try Self.source()
        let selector = PlayerEngineSelector()
        try #require(selector.supportsNativeBridge(for: stream))
        let prepared = try await AVPlayerEngine(resolveStream: { $0 }).prepare(stream: stream,
            remuxMatroska: selector.supportsNativeBridge(for: stream), sourceTime: 4.2)
        let player = try #require(prepared.avPlayer)
        let item = try #require(player.currentItem as? NativeMediaVODPlayerItem)
        let session = item.nativeMediaSession
        let frames = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        ])
        let captions = AVPlayerItemLegibleOutput()
        let events = ProgressiveHigh10CaptionLog()
        captions.setDelegate(events, queue: .main)
        item.add(frames)
        item.add(captions)
        player.isMuted = true
        player.volume = 0
        player.appliesMediaSelectionCriteriaAutomatically = false
        defer {
            player.pause()
            item.remove(frames)
            item.remove(captions)
            player.replaceCurrentItem(with: nil)
            session.stop()
        }
        try await AVPlayerEngine.waitUntilItemReady(player: player, timeout: 18)
        let group = try #require(try await item.asset.loadMediaSelectionGroup(for: .legible))
        item.select(try #require(group.options.first), in: group)
        let seek = AVPlayerSeekRequest(player: player, to: 4.2)
        try #require(await seek.wait(timeout: .seconds(12)) == .completed)
        try #require(abs(player.currentTime().seconds - 4.2) < 0.05 && player.rate == 0)
        player.playImmediately(atRate: 1)
        let deadline = ContinuousClock.now + .seconds(12)
        var first: Double?, last = -1.0, count = 0
        while ContinuousClock.now < deadline {
            let clock = player.currentTime()
            var pts = CMTime.invalid
            if frames.hasNewPixelBuffer(forItemTime: clock),
               let picture = frames.copyPixelBuffer(forItemTime: clock, itemTimeForDisplay: &pts),
               pts.seconds > last {
                #expect(CVPixelBufferGetWidth(picture) == 320 && CVPixelBufferGetHeight(picture) == 192)
                #expect(CVPixelBufferGetPixelFormatType(picture) == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
                first = first ?? pts.seconds
                last = pts.seconds
                count += 1
            }
            if clock.seconds >= 7 && last > 6.5 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        print("PROGRESSIVE_HIGH10 frames=\(count) first=\(first ?? -1) last=\(last) rate=\(player.rate)")
        for (time, text) in events.samples { print("PROGRESSIVE_HIGH10_LEGIBLE \(time) \(text)") }
        #expect((4.18...4.35).contains(first ?? -1) && count > 20 && last > 6.5)
        #expect(events.samples.contains { $0.time < 4.72 && $0.text.contains("Colour and captions at the saved position.") })
        #expect(events.samples.contains { (4.70...5.0).contains($0.time) && $0.text.isEmpty })
        #expect(player.isMuted && player.volume == 0 && prepared.streamURL == stream.streamURL)
        await AVPlayerEngine.discardPreparedSession(prepared)
        await session.shutdown()
    }

    private static func source() throws -> StreamInfo {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let url = root.appendingPathComponent("VPStudioTests/Fixtures/NativeMedia/NativeProgressive.Hi10P.mp4")
        try #require(FileManager.default.fileExists(atPath: url.path))
        return StreamInfo(streamURL: url, quality: .sd, codec: .h264, audio: .unknown,
            source: .unknown, hdr: .sdr, fileName: url.lastPathComponent, sizeBytes: nil, debridService: "local")
    }
}

private final class ProgressiveHigh10CaptionLog: NSObject, AVPlayerItemLegibleOutputPushDelegate {
    private(set) var samples: [(time: Double, text: String)] = []

    func legibleOutput(_ output: AVPlayerItemLegibleOutput, didOutputAttributedStrings strings: [NSAttributedString],
                       nativeSampleBuffers: [Any], forItemTime itemTime: CMTime) {
        dispatchPrecondition(condition: .onQueue(.main))
        samples.append((itemTime.seconds, strings.map(\.string).joined(separator: " ")))
    }
}
