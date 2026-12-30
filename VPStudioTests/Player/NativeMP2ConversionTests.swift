import AVFoundation
import AudioToolbox
import Foundation
import Testing
@testable import VPStudio

@Suite("Native Layer II Matroska", .serialized)
struct NativeMP2ConversionTests {
    @Test func validatesBothLayerIIVersionsAndRejectsTheWrongFrameGrid() throws {
        let format = NativeMPEGAudioSourceFormat.layerII
        let mpeg1 = Data([0xff, 0xfd, 0xa2, 0x00]) // 192 kb/s, 44.1 kHz stereo, padded
        let mpeg2 = Data([0xff, 0xf5, 0xa4, 0xc0]) // 96 kb/s, 24 kHz mono
        try format.validatePacket(prefix: mpeg1, packetBytes: 627, sampleRate: 44_100, channels: 2)
        try format.validatePacket(prefix: mpeg2, packetBytes: 576, sampleRate: 24_000, channels: 1)
        for (header, length, rate, channels) in [
            (mpeg1, 626, 44_100, 2), (mpeg1, 1254, 44_100, 2),
            (mpeg2, 576, 48_000, 1), (mpeg2, 576, 24_000, 2),
            (Data([0xff, 0xfb, 0xa2, 0]), 523, 44_100, 2),
            (Data([0xff, 0xe5, 0xa4, 0xc0]), 576, 24_000, 1),
            (Data([0xff, 0xf5, 0x04, 0xc0]), 576, 24_000, 1)
        ] as [(Data, Int, Int32, Int32)] {
            #expect(throws: NativeAudioSourceClock.Failure.self) {
                try format.validatePacket(prefix: header, packetBytes: length, sampleRate: rate, channels: channels)
            }
        }
        let invalidTrim = NativeMatroskaCueCatalog.Track(number: 2, type: 2, codecID: "A_MPEG/L2",
            codecPrivate: Data(), seekPreRollNanoseconds: 1, audioChannels: 1, audioSampleRate: 24_000)
        #expect(throws: NativeAudioSourceClock.Failure.self) {
            try format.validateMatroska(invalidTrim, sampleRate: 24_000, channels: 1)
        }

        var first = try NativeAudioSourceClock(kind: .mp2, sampleRate: 24_000, timestampTolerance: 25,
            codecPrivate: Data(), mpegAudioChannels: 1)
        #expect(try first.sampleTime(prefix: mpeg2, packetBytes: 576, approximateSample: 0) == 0)
        try first.registerLayerIIFrame(at: 0, leading: 0, trailing: 0)
        try first.observe(frameSamples: 1_152, sampleTime: 0)
        let anchor = try #require(first.anchor)
        var cold = try NativeAudioSourceClock(kind: .mp2, sampleRate: 24_000, timestampTolerance: 25,
            codecPrivate: Data(), anchor: anchor, mpegAudioChannels: 1)
        #expect(try cold.sampleTime(prefix: mpeg2, packetBytes: 576, approximateSample: 103_693) == 103_680)
        try cold.registerLayerIIFrame(at: 103_680, leading: 0, trailing: 0)
        #expect(throws: NativeAudioSourceClock.Failure.self) {
            try cold.observe(frameSamples: 576, sampleTime: 103_680)
        }
    }

    @Test func validatesTheExactLeadingTrimAndOnlyAllowsDiscardPaddingAtTheTail() throws {
        func track(delay: Int64, codec: String = "A_MPEG/L2") -> NativeMatroskaCueCatalog.Track {
            .init(number: 2, type: 2, codecID: codec, codecPrivate: Data(), codecDelayNanoseconds: delay,
                  audioChannels: 2, audioSampleRate: 44_100)
        }
        let format = NativeMPEGAudioSourceFormat.layerII
        #expect(try format.validateMatroska(track(delay: 10_907_029), sampleRate: 44_100, channels: 2) == 481)
        for invalid in [-1, 10_900_000, 100_000_001] as [Int64] {
            #expect(throws: NativeAudioSourceClock.Failure.self) {
                try format.validateMatroska(track(delay: invalid), sampleRate: 44_100, channels: 2)
            }
        }
        #expect(throws: NativeAudioSourceClock.Failure.self) {
            try NativeMPEGAudioSourceFormat.layerIII.validateMatroska(track(delay: 10_907_029, codec: "A_MPEG/L3"),
                sampleRate: 44_100, channels: 2)
        }
        let header = Data([0xff, 0xfd, 0xa2, 0])
        var first = try NativeAudioSourceClock(kind: .mp2, sampleRate: 44_100, timestampTolerance: 46,
            codecPrivate: Data(), initialPacketCorrection: 4, mpegAudioChannels: 2, mpegDelaySamples: 481)
        #expect(try first.sampleTime(prefix: header, packetBytes: 627, approximateSample: -485) == -481)
        #expect(throws: NativeAudioSourceClock.Failure.self) {
            try first.registerLayerIIFrame(at: -481, leading: 0, trailing: 0)
        }
        try first.registerLayerIIFrame(at: -481, leading: 481, trailing: 0)
        #expect(throws: NativeAudioSourceClock.Failure.self) {
            try first.observe(frameSamples: 671, sampleTime: -481)
        }
        try first.observe(frameSamples: 671, sampleTime: 0)
        let anchor = try #require(first.anchor)
        #expect(throws: NativeAudioSourceClock.Failure.self) {
            try NativeAudioSourceClock(kind: .mp2, sampleRate: 44_100, timestampTolerance: 46,
                codecPrivate: Data(), anchor: anchor, mpegAudioChannels: 2, mpegDelaySamples: 480)
        }
        var cold = try NativeAudioSourceClock(kind: .mp2, sampleRate: 44_100, timestampTolerance: 46,
            codecPrivate: Data(), anchor: anchor, mpegAudioChannels: 2, mpegDelaySamples: 481)
        #expect(try cold.sampleTime(prefix: header, packetBytes: 627, approximateSample: 665) == 671)
        #expect(throws: NativeAudioSourceClock.Failure.self) {
            try cold.registerLayerIIFrame(at: 671, leading: 481, trailing: 0)
        }
        #expect(throws: NativeAudioSourceClock.Failure.self) {
            try cold.registerLayerIIFrame(at: 671, leading: 0, trailing: 1_152)
        }
        try cold.registerLayerIIFrame(at: 671, leading: 0, trailing: 383)
        try cold.observe(frameSamples: 769, sampleTime: 671)
        #expect(cold.layerIITailSeen)
        #expect(throws: NativeAudioSourceClock.Failure.self) {
            try cold.registerLayerIIFrame(at: 1_823, leading: 0, trailing: 0)
        }
    }

    @Test(arguments: ["Stereo44", "Mono24"])
    func coldIndexedMoviePublishesOriginalPictureConvertedSoundAndCaptions(profile: String) async throws {
        let env = ProcessInfo.processInfo.environment
        let file = "NativeMediaMP2\(profile)"
        let url: URL
        if let root = env["VPSTUDIO_NATIVE_MP2_FIXTURE_ROOT"] {
            url = URL(fileURLWithPath: root, isDirectory: true).appendingPathComponent(file + ".mkv")
        } else {
            url = try #require(Bundle(for: NativeMP2FixtureBundle.self).url(forResource: file, withExtension: "mkv"))
        }
        let stereo = profile == "Stereo44"
        let channels = stereo ? 2 : 1
        let deliveryRate = stereo ? 48_000 : 24_000
        let source = StreamInfo(streamURL: url, quality: .unknown, codec: .h264, audio: .unknown,
            source: .unknown, hdr: .sdr, fileName: file + ".mkv", sizeBytes: nil, debridService: "local")
        #if os(visionOS)
        #expect(PlayerEngineSelector().engineOrder(for: source, playbackMode: .apple) == [.avPlayer])
        #endif
        let catalog = try NativeMatroskaCueCatalog.read(from: NativeMediaFileReader(url: url))
        #expect(catalog.tracks[1].codecID == "A_MPEG/L2")
        let owner = try NativeMediaVODSession(maximumVideoLookahead: 0, memoryHeadroom: { true },
            readerFactory: { _ in try NativeMediaFileReader(url: url) })
        defer { owner.stop() }
        _ = try await owner.start(preparingSourceTime: 4.2)
        let master = String(decoding: try await owner.resource(.master), as: UTF8.self)
        for marker in ["avc1.", "mp4a.40.2", "wvtt", "CHANNELS=\"\(channels)\"", "Original", "TIME-OFFSET=4.200000"] {
            #expect(master.contains(marker))
        }
        _ = try await owner.resource(.subtitle(track: 2, sequence: 2))
        #expect(owner.captionPresentation(track: 2, at: 4.2)?.text == "Saved-position caption crosses the boundary.")
        #expect(try #require(owner.captionPresentation(track: 2, at: 4.8)).text == nil)

        var fragments: [Int: (audio: Data, video: Data)] = [:]
        for sequence in [2, 0, 3, 1] {
            fragments[sequence] = try await (owner.resource(.segment(track: 1, sequence: sequence)),
                                              owner.resource(.segment(track: 0, sequence: sequence)))
        }
        var audio = try await owner.resource(.initialization(track: 1))
        var video = try await owner.resource(.initialization(track: 0))
        var end: Int64?
        for sequence in 0..<4 {
            let part = try #require(fragments[sequence])
            let timing = try NativeFragmentTiming(fragment: part.audio)
            if let end { #expect(timing.decodeTime == end) }
            end = timing.decodeTime + timing.duration
            audio.append(part.audio)
            video.append(part.video)
        }
        #expect(owner.snapshot.videoEncodingAttempts == 0)
        let capture = env["VPSTUDIO_NATIVE_MP2_OUTPUT_ROOT"]
        let folder = capture.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? FileManager.default.temporaryDirectory
        let output = folder.appendingPathComponent(capture == nil ? "vpstudio-mp2-\(UUID()).m4a" : profile + ".m4a")
        defer { if capture == nil { try? FileManager.default.removeItem(at: output) } }
        try audio.write(to: output)
        if capture != nil {
            try video.write(to: folder.appendingPathComponent(profile + ".mp4"))
            try Data(master.utf8).write(to: folder.appendingPathComponent(profile + ".m3u8"))
        }
        let asset = AVURLAsset(url: output)
        let track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        let header = try #require(try await track.load(.formatDescriptions).first)
        let asbd = try #require(CMAudioFormatDescriptionGetStreamBasicDescription(header)).pointee
        #expect(asbd.mSampleRate == Double(deliveryRate) && asbd.mChannelsPerFrame == UInt32(channels))
        let reader = try AVAssetReader(asset: asset)
        let sink = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false
        ])
        reader.add(sink)
        try #require(reader.startReading())
        var frames = 0
        while let buffer = sink.copyNextSampleBuffer() { frames += CMSampleBufferGetNumSamples(buffer) }
        #expect(reader.status == .completed)
        // Independently decoded source lengths after trim, on the delivery
        // clock. The mono fixture is 97 samples shorter than eight seconds.
        let expectedSourceSamples = stereo ? 384_000 : 191_903
        #expect(abs(frames - expectedSourceSamples) <= 1)
        await owner.shutdown()
        #expect(owner.snapshot.activeJobs == 0 && owner.snapshot.stopped)
    }
}

private final class NativeMP2FixtureBundle {}
