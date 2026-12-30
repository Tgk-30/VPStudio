import AVFoundation
import CoreVideo
import Foundation
import Libavcodec
import Testing
@testable import VPStudio

@Suite("Indexed MPEG-4 Visual native playback", .serialized)
struct NativeMPEG4VisualTests {
    @Test func appleModeAdmitsIndexedSDRMatroskaWithoutChangingDirectMode() {
        let selector = PlayerEngineSelector()
        func source(_ name: String, hdr: HDRFormat = .sdr) -> StreamInfo {
            StreamInfo(streamURL: URL(string: "https://93.184.216.34/media")!, quality: .unknown,
                codec: .xvid, audio: .aac, source: .unknown, hdr: hdr, fileName: name, sizeBytes: nil, debridService: "fixture")
        }
        let indexed = source("Index.XviD.mkv")
        #expect(selector.supportsNativeBridge(for: indexed))
        #expect(selector.engineOrder(for: indexed, playbackMode: .apple) == [.avPlayer])
        #expect(selector.engineOrder(for: indexed, playbackMode: .ksPlayerDirect) == [.ksPlayer])
        #expect(selector.supportsNativeBridge(for: source("Index.XviD.avi")))
        #expect(!selector.supportsNativeBridge(for: source("Index.XviD.avi", hdr: .hdr10)))
        #expect(!selector.supportsNativeBridge(for: source("Index.XviD.webm")))
        #expect(!selector.supportsNativeBridge(for: source("Index.XviD.mkv", hdr: .hdr10)))
    }

    @Test func rejectsInterlacingAndNonVisualConfiguration() {
        var video = AVCodecParameters()
        video.codec_type = AVMEDIA_TYPE_VIDEO; video.codec_id = AV_CODEC_ID_MPEG4
        video.profile = FF_PROFILE_MPEG4_ADVANCED_SIMPLE
        video.field_order = AV_FIELD_PROGRESSIVE
        video.format = AV_PIX_FMT_YUV420P.rawValue
        video.color_range = AVCOL_RANGE_MPEG; video.color_space = AVCOL_SPC_BT709
        video.color_trc = AVCOL_TRC_UNSPECIFIED; video.color_primaries = AVCOL_PRI_UNSPECIFIED
        video.width = 240; video.height = 144
        #expect(NativeVideoRendition.supports(video))
        video.field_order = AV_FIELD_TT
        #expect(!NativeVideoRendition.supports(video))
        video.field_order = AV_FIELD_PROGRESSIVE
        video.color_space = AVCOL_SPC_BT2020_NCL
        #expect(!NativeVideoRendition.supports(video))
        let format = NativeLegacyVideoFormat.mpeg4Visual
        let header: [UInt8] = [0, 0, 1, 0xb0, 0xf1, 0, 0, 1, 0x20, 8, 0xd4, 0xf8]
        #expect(format.validatesConfiguration(header[...]))
        #expect(!format.validatesConfiguration((header + [0, 0, 1, 0xb6])[...]))
        #expect(!format.validatesConfiguration([0, 0, 1, 0xb3, 0, 0, 0, 0, 0, 0, 0, 0][...]))
        #expect(!format.matchesMatroskaID("V_MS/VFW/FOURCC"))
    }

    @Test(arguments: ["Simple", "Advanced", "VFW"])
    func coldIndexedSourcesProduceNativePicturesAndTimedCaptions(profile: String) async throws {
        let base = "NativeMediaMPEG4Visual" + profile
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = Bundle(for: MPEG4VisualFixtureMarker.self).url(forResource: base, withExtension: "mkv")
            ?? root.appendingPathComponent("VPStudioTests/Fixtures/NativeMedia/\(base).mkv")
        let player = try NativeMediaVODSession(maximumVideoLookahead: 0, memoryHeadroom: { true },
            readerFactory: { _ in try NativeMediaFileReader(url: source) })
        defer { player.stop() }
        _ = try await player.start(preparingSourceTime: 4.2)
        #expect(player.snapshot.videoEncodingAttempts == 1)
        let advanced = profile == "Advanced"
        let countBySequence = advanced ? [49, 49, 49, 49, 4] : [50, 50, 50, 50]
        let master = String(decoding: try await player.resource(.master), as: UTF8.self)
        for value in ["avc1.", "mp4a.40.2", "wvtt", "TIME-OFFSET=4.200000", "FRAME-RATE=25.000",
                      advanced ? "RESOLUTION=192x144" : "RESOLUTION=240x144"] {
            #expect(master.contains(value))
        }
        #expect(!master.contains("mp4v"))
        _ = try await player.resource(.subtitle(track: 2, sequence: 2))
        #expect(player.captionPresentation(track: 2, at: 4.2)?.text == "Cold MPEG-4 caption.")
        #expect(try #require(player.captionPresentation(track: 2, at: 4.8)).text == nil)

        let initialization = try await player.resource(.initialization(track: 0))
        var parts: [Int: Data] = [:]
        for sequence in advanced ? [2, 0, 4, 3, 1] : [2, 0, 3, 1] {
            let data = try await player.resource(.segment(track: 0, sequence: sequence))
            let timing = try NativeFragmentTiming(fragment: data)
            #expect(timing.sequenceNumber == UInt32(sequence + 1))
            #expect(timing.sampleCount == countBySequence[sequence])
            #expect(timing.duration == Int64(countBySequence[sequence]) * 3_600)
            parts[sequence] = data
        }
        let audio = try await player.resource(.segment(track: 1, sequence: 2))
        #expect(try NativeFragmentTiming(fragment: audio).sampleCount > 30)
        let folder = ProcessInfo.processInfo.environment["VPSTUDIO_NATIVE_MPEG4_VISUAL_OUTPUT_ROOT"]
        let output = (folder.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent(folder == nil ? "vpstudio-mpeg4-\(UUID()).mp4" : "\(profile).mp4")
        defer { if folder == nil { try? FileManager.default.removeItem(at: output) } }
        var movie = initialization
        var end: Int64?
        for sequence in countBySequence.indices {
            let data = try #require(parts[sequence])
            let timing = try NativeFragmentTiming(fragment: data)
            if let end { #expect(timing.decodeTime == end) }
            end = timing.decodeTime + timing.duration
            movie.append(data)
        }
        try movie.write(to: output)
        try await verifyNativePictures(output)
        await player.shutdown()
        #expect(player.snapshot.activeJobs == 0 && player.snapshot.stopped)
    }

    @Test func VFWWithContradictoryBitmapWidthDoesNotPublish() async throws {
        let base = "NativeMediaMPEG4VisualVFW"
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = Bundle(for: MPEG4VisualFixtureMarker.self).url(forResource: base, withExtension: "mkv")
            ?? root.appendingPathComponent("VPStudioTests/Fixtures/NativeMedia/\(base).mkv")
        var bytes = try Data(contentsOf: source)
        let tag = try #require(bytes.range(of: Data("XVID".utf8)))
        let bitmap = tag.lowerBound - 16
        try #require(bitmap >= 0 && bytes[bitmap..<bitmap + 8].elementsEqual([40, 0, 0, 0, 240, 0, 0, 0]))
        bytes[bitmap + 4] = 242
        let invalid = FileManager.default.temporaryDirectory.appendingPathComponent("legacy-vfw-\(UUID()).mkv")
        defer { try? FileManager.default.removeItem(at: invalid) }
        try bytes.write(to: invalid)
        let player = try NativeMediaVODSession(maximumVideoLookahead: 0) { _ in try NativeMediaFileReader(url: invalid) }
        defer { player.stop() }
        await #expect(throws: NativeMediaVODSession.Failure.unsupported) {
            _ = try await player.start(preparingSourceTime: 4.2)
        }
        #expect(player.snapshot.videoEncodingAttempts == 0)
        await player.shutdown()
    }

    private func verifyNativePictures(_ url: URL) async throws {
        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let reader = try AVAssetReader(asset: asset)
        let sink = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ])
        reader.add(sink)
        try #require(reader.startReading())
        var frames = 0, last: Double?
        while let next = sink.copyNextSampleBuffer() {
            let picture = try #require(CMSampleBufferGetImageBuffer(next))
            #expect(CVPixelBufferGetWidth(picture) == 240 && CVPixelBufferGetHeight(picture) == 144)
            let time = CMSampleBufferGetPresentationTimeStamp(next).seconds
            if let last { #expect(abs(time - last - 0.04) < 0.00004) }
            last = time
            frames += 1
        }
        #expect(frames == 200 && reader.status == .completed)
    }
}

private final class MPEG4VisualFixtureMarker {}
