import AVFoundation
import Foundation
import Libavcodec
import Libavutil
import Testing
@testable import VPStudio

@Suite("Indexed MPEG-2 Matroska native playback", .serialized)
struct NativeMPEG2RenditionTests {
    @Test func conversionOnlyAdmitsProgressiveMainProfileAndVerifiedSDR() {
        var video = AVCodecParameters()
        video.codec_type = AVMEDIA_TYPE_VIDEO
        video.codec_id = AV_CODEC_ID_MPEG2VIDEO
        video.profile = FF_PROFILE_MPEG2_MAIN
        video.field_order = AV_FIELD_PROGRESSIVE
        video.format = AV_PIX_FMT_YUV420P.rawValue
        video.width = 480; video.height = 270
        video.color_range = AVCOL_RANGE_MPEG
        video.color_trc = AVCOL_TRC_BT709
        video.color_primaries = AVCOL_PRI_BT709
        video.color_space = AVCOL_SPC_BT709
        #expect(NativeVideoRendition.supports(video))
        #expect(NativeMediaVODSession.supportsNativeVideo(video, hasHDRMetadata: false, hasUnsupportedHDR: false))
        #expect(!NativeMediaVODSession.supportsNativeVideo(video, hasHDRMetadata: true, hasUnsupportedHDR: false))
        for order in [AV_FIELD_UNKNOWN, AV_FIELD_TT, AV_FIELD_BB] {
            var changed = video; changed.field_order = order
            #expect(!NativeVideoRendition.supports(changed))
        }
        var changed = video; changed.format = AV_PIX_FMT_YUV422P.rawValue
        #expect(!NativeVideoRendition.supports(changed))
        changed = video; changed.color_range = AVCOL_RANGE_JPEG
        #expect(!NativeVideoRendition.supports(changed))
        changed = video; changed.color_trc = AVCOL_TRC_SMPTE2084
        #expect(!NativeVideoRendition.supports(changed))

        var ntsc = video
        ntsc.color_primaries = AVCOL_PRI_SMPTE170M
        ntsc.color_space = AVCOL_SPC_SMPTE170M
        ntsc.color_trc = AVCOL_TRC_SMPTE170M
        #expect(NativeVideoRendition.supports(ntsc))
    }

    @Test func extensionlessIndexedFilesRetainAppleAndExplicitDirectModeChoices() {
        let stream = Fixtures.stream(url: "https://cdn.example.com/media", codec: .unknown, fileName: "MPEG2.Main.mkv")
        #expect(NativeMediaVODSession.canAttempt(stream))
        let selector = PlayerEngineSelector()
        #expect(selector.engineOrder(for: stream, playbackMode: .apple, nativeBridgeSupported: true) == [.avPlayer])
        #expect(selector.engineOrder(for: stream, playbackMode: .ksPlayerDirect, nativeBridgeSupported: true) == [.ksPlayer])
        let unindexed = Fixtures.stream(url: "https://cdn.example.com/media", codec: .unknown, fileName: "MPEG2.Main.mpg")
        #expect(!NativeMediaVODSession.canAttempt(unindexed))
    }

    @Test func rawMPEG2InitializationIsPrivateAndMustIdentifyTheMainProfile() async throws {
        let source = try fixture()
        try await Task.detached {
            let makeInput = { try NativeMediaInput(reader: NativeMediaFileReader(url: source)) }
            let ordinary = try NativeMediaRemuxProducer(input: makeInput())
            #expect(throws: NativeMediaRemuxProducer.Failure.unsupportedTracks) { try ordinary.run { _ in } }
            let privateSource = try NativeMediaRemuxProducer(input: makeInput(), stagedLegacyVideo: (0, .mpeg2Main))
            var initial: Data?
            var sourceVideoFragments = 0
            try privateSource.run { event in
                if case .initialization(let track) = event, track.trackIndex == 0 { initial = track.bytes }
                if case .fragment(let fragment) = event, fragment.trackIndex == 0 { sourceVideoFragments += 1 }
            }
            #expect(sourceVideoFragments == 0)
            let bytes = try #require(initial)
            #expect(throws: NativeMediaHLSVideoDescription.Failure.self) {
                _ = try NativeMediaHLSVideoDescription(initialization: bytes)
            }
            let staged = try NativeMediaHLSVideoDescription(initialization: bytes, legacySource: .mpeg2Main)
            #expect(staged.codec == "mp4v.61" && staged.bitDepth == 8 && staged.resolution == "480x270")
            #expect(staged.legacyConfiguration?.prefix(4) == Data([0, 0, 1, 0xb3]))
            let esds = try #require(bytes.range(of: Data("esds".utf8)))
            let config = try #require(bytes.range(of: Data([0x61, 0x11]), in: esds.upperBound..<bytes.endIndex))
            var wrongProfile = bytes
            wrongProfile[config.lowerBound] = 0x20
            #expect(throws: NativeMediaHLSVideoDescription.Failure.self) {
                _ = try NativeMediaHLSVideoDescription(initialization: wrongProfile, legacySource: .mpeg2Main)
            }
        }.value
    }

    @Test func coldResumePublishesOnlyNativeRenditionsAndKeepsAll192SourcePictures() async throws {
        let source = try fixture()
        let owner = try NativeMediaVODSession(maximumVideoLookahead: 0, memoryHeadroom: { true },
            readerFactory: { _ in try NativeMediaFileReader(url: source) })
        defer { owner.stop() }
        _ = try await owner.start(preparingSourceTime: 4.2)
        #expect(owner.snapshot.videoEncodingAttempts == 1)
        let master = String(decoding: try await owner.resource(.master), as: UTF8.self)
        #expect(master.contains("avc1.") && master.contains("mp4a.40.2") && master.contains("wvtt"))
        #expect(master.contains("RESOLUTION=480x270") && master.contains("FRAME-RATE=24.000"))
        #expect(!master.contains("mp4v"))
        let videoInit = try await owner.resource(.initialization(track: 0))
        let description = try NativeMediaHLSVideoDescription(initialization: videoInit)
        #expect(description.codec.hasPrefix("avc1.") && description.videoRange == nil)
        var frames = 0
        // Exercise cold non-linear segment requests, and the short tail where
        // audio extends slightly past the last source picture.
        for (sequence, count) in [(2, 46), (0, 46), (4, 8), (3, 46), (1, 46)] {
            let bytes = try await owner.resource(.segment(track: 0, sequence: sequence))
            let timing = try NativeFragmentTiming(fragment: bytes)
            #expect(timing.sequenceNumber == UInt32(sequence + 1) && timing.sampleCount == count)
            try await verifyPictures(videoInit + bytes, count: count)
            frames += count
        }
        #expect(frames == 192)
        let audio = try await owner.resource(.segment(track: 1, sequence: 2))
        #expect(!audio.isEmpty)
        let cue = String(decoding: try await owner.resource(.subtitle(track: 2, sequence: 2)), as: UTF8.self)
        #expect(cue.contains("Indexed subtitle survives cold resume."))
        #expect(owner.captionPresentation(track: 2, at: 4.2)?.text == "Indexed subtitle survives cold resume.")
        #expect(owner.captionPresentation(track: 2, at: 4.55)?.text == nil)
        await owner.shutdown()
        #expect(owner.snapshot.activeJobs == 0 && owner.snapshot.stopped)
    }

    private func fixture() throws -> URL {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let working = root.appendingPathComponent("VPStudioTests/Fixtures/NativeMedia/NativeMediaMPEG2Clock.mkv")
        let bundled = Bundle(for: FixtureMarker.self).url(forResource: "NativeMediaMPEG2Clock", withExtension: "mkv")
        let file = bundled ?? working
        #expect(FileManager.default.fileExists(atPath: file.path))
        return file
    }

    private func verifyPictures(_ data: Data, count: Int) async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("vpstudio-mpeg2-\(UUID()).mp4")
        defer { try? FileManager.default.removeItem(at: path) }
        try data.write(to: path)
        let asset = AVURLAsset(url: path)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        ])
        reader.add(output)
        try #require(reader.startReading())
        var frames = 0, last: Double?
        while let next = output.copyNextSampleBuffer() {
            let buffer = try #require(CMSampleBufferGetImageBuffer(next))
            #expect(CVPixelBufferGetWidth(buffer) == 480 && CVPixelBufferGetHeight(buffer) == 270)
            let time = CMSampleBufferGetPresentationTimeStamp(next).seconds
            if let last { #expect(abs(time - last - 1.0 / 24) < 0.00004) }
            last = time
            frames += 1
        }
        #expect(frames == count && reader.status == .completed)
    }
}

private final class FixtureMarker {}
