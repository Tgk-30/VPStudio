import AVFoundation
import CoreVideo
import Foundation
import Libavcodec
import Libavutil
import Testing
@testable import VPStudio

@Suite("Indexed AVC High 10 native playback", .serialized)
struct NativeAVCHigh10Tests {
    @Test func privateConfigurationRequiresAllThreeHigh10FormatFields() throws {
        let bytes = try #require(Data(hexadecimalHigh10Fixture))
        #expect(try NativeAVCHigh10Configuration(bytes).bytes == bytes)
        for offset in [0, 1, 4, 5, 7, 8, 9, 39, 46, 47, 48] {
            var changed = bytes
            changed[offset] = 0
            #expect(throws: (any Error).self) { try NativeAVCHigh10Configuration(changed) }
        }
        for cut in [0, 7, 29, bytes.count - 1] {
            #expect(throws: (any Error).self) { try NativeAVCHigh10Configuration(Data(bytes.prefix(cut))) }
        }
    }

    @Test func sourceAdmissionDoesNotConfuseOrdinaryAVCAndOtherTenBitProfiles() {
        var format = AVCodecParameters()
        format.codec_type = AVMEDIA_TYPE_VIDEO; format.codec_id = AV_CODEC_ID_H264
        format.profile = FF_PROFILE_H264_HIGH_10; format.format = AV_PIX_FMT_YUV420P10LE.rawValue
        format.width = 320; format.height = 192; format.field_order = AV_FIELD_PROGRESSIVE
        format.color_range = AVCOL_RANGE_MPEG; format.color_trc = AVCOL_TRC_BT709
        format.color_primaries = AVCOL_PRI_BT709; format.color_space = AVCOL_SPC_BT709
        #expect(NativeVideoRendition.supports(format))
        #expect(NativeMediaVODSession.supportsNativeVideo(format, hasHDRMetadata: false, hasUnsupportedHDR: false))
        #expect(!NativeMediaVODSession.supportsNativeVideo(format, hasHDRMetadata: true, hasUnsupportedHDR: false))
        format.color_trc = AVCOL_TRC_UNSPECIFIED; format.color_primaries = AVCOL_PRI_UNSPECIFIED
        #expect(NativeVideoRendition.supports(format))
        for matrix in [AVCOL_SPC_SMPTE170M, AVCOL_SPC_BT470BG] {
            format.color_space = matrix
            #expect(NativeVideoRendition.supports(format))
            format.color_trc = AVCOL_TRC_SMPTE2084
            #expect(!NativeVideoRendition.supports(format))
            format.color_trc = AVCOL_TRC_BT709
            #expect(!NativeVideoRendition.supports(format))
            format.color_trc = AVCOL_TRC_UNSPECIFIED
        }
        format.color_space = AVCOL_SPC_BT2020_NCL
        #expect(!NativeVideoRendition.supports(format))
        format.color_space = AVCOL_SPC_BT709
        format.field_order = AV_FIELD_TT
        #expect(!NativeVideoRendition.supports(format))
        format.field_order = AV_FIELD_PROGRESSIVE; format.format = AV_PIX_FMT_YUV422P10LE.rawValue
        #expect(!NativeMediaVODSession.supportsNativeVideo(format, hasHDRMetadata: false, hasUnsupportedHDR: false))
        format.profile = FF_PROFILE_H264_HIGH; format.format = AV_PIX_FMT_YUV420P.rawValue
        #expect(!NativeVideoRendition.supports(format))
        #expect(NativeMediaVODSession.supportsNativeVideo(format, hasHDRMetadata: false, hasUnsupportedHDR: false))
    }

    @Test func high10MovieProducesTenBitNativePicturesAndLeavesBothSoundtracksAndCaptionOnTheSourceClock() async throws {
        let file = try fixtureURL()
        let owner = try NativeMediaVODSession(maximumVideoLookahead: 0, memoryHeadroom: { true },
            readerFactory: { _ in try NativeMediaFileReader(url: file) })
        defer { owner.stop() }
        _ = try await owner.start(preparingSourceTime: 4.2)
        #expect(owner.snapshot.videoEncodingAttempts == 1)
        let master = String(decoding: try await owner.resource(.master), as: UTF8.self)
        for value in ["hvc1.2.", "mp4a.40.2", "wvtt", "LANGUAGE=\"en\"", "LANGUAGE=\"ja\"",
                      "TIME-OFFSET=4.200000", "FRAME-RATE=25.000", "RESOLUTION=320x192"] {
            #expect(master.contains(value), "Expected \(value) in the published master")
        }
        #expect(!master.contains("avc1.") && !master.contains("VIDEO-RANGE=PQ") && !master.contains("VIDEO-RANGE=HLG"))
        let captions = try await owner.resource(.subtitle(track: 3, sequence: 2))
        #expect(String(decoding: captions, as: UTF8.self).contains("Keep this caption at the saved position."))
        #expect(owner.captionPresentation(track: 3, at: 4.2)?.text == "Keep this caption at the saved position.")
        #expect(try #require(owner.captionPresentation(track: 3, at: 4.9)).text == nil)

        let initialization = try await owner.resource(.initialization(track: 0))
        let description = try NativeMediaHLSVideoDescription(initialization: initialization)
        #expect(description.bitDepth == 10 && description.videoRange == nil && description.resolution == "320x192")
        var picture: [Int: Data] = [:]
        for sequence in [2, 0, 3, 1] {
            let frame = try await owner.resource(.segment(track: 0, sequence: sequence))
            let timing = try NativeFragmentTiming(fragment: frame)
            #expect(timing.sequenceNumber == UInt32(sequence + 1))
            #expect(timing.sampleCount == 50 && timing.duration == 180_000)
            picture[sequence] = frame
        }
        var movie = initialization, end: Int64?
        for sequence in 0..<4 {
            let frame = try #require(picture[sequence])
            let timing = try NativeFragmentTiming(fragment: frame)
            if let end { #expect(timing.decodeTime == end) }
            end = timing.decodeTime + timing.duration
            movie.append(frame)
        }
        let directory = ProcessInfo.processInfo.environment["VPSTUDIO_HIGH10_EXPORT"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        let output = (directory ?? FileManager.default.temporaryDirectory).appendingPathComponent(directory == nil ? "\(UUID()).mp4" : "high10-video.mp4")
        defer { if directory == nil { try? FileManager.default.removeItem(at: output) } }
        try movie.write(to: output)
        try await verifyPictures(output)

        for track: Int32 in [1, 2] {
            var audio = try await owner.resource(.initialization(track: track))
            for sequence in 0..<4 {
                let chunk = try await owner.resource(.segment(track: track, sequence: sequence))
                #expect(try NativeFragmentTiming(fragment: chunk).sampleCount >= 90)
                audio.append(chunk)
            }
            if let directory { try audio.write(to: directory.appendingPathComponent("high10-audio\(track).mp4")) }
        }
        if let directory { try captions.write(to: directory.appendingPathComponent("high10-captions.vtt")) }
        await owner.shutdown()
        #expect(owner.snapshot.activeJobs == 0 && owner.snapshot.stopped)
    }

    @Test(arguments: ["NativeAVCHigh10NTSC", "NativeAVCHigh10PALMatrix"])
    func rec601High10KeepsItsAuthoredMatrixAndCaptionClock(_ base: String) async throws {
        let matrix: UInt8 = base == "NativeAVCHigh10NTSC" ? 6 : 5
        let file = try fixtureURL(base)
        let stream = StreamInfo(streamURL: file, quality: .sd, codec: .h264, audio: .unknown,
            source: .unknown, hdr: .sdr, fileName: file.lastPathComponent,
            sizeBytes: nil, debridService: "local")
        #expect(NativeMediaVODSession.canAttempt(stream))
        #expect(PlayerEngineSelector().engineOrder(for: stream, playbackMode: .apple) == [.avPlayer])
        let owner = try NativeMediaVODSession(maximumVideoLookahead: 0, memoryHeadroom: { true },
            readerFactory: { _ in try NativeMediaFileReader(url: file) })
        defer { owner.stop() }
        _ = try await owner.start(preparingSourceTime: 4.2)
        #expect(owner.snapshot.videoEncodingAttempts == 1)
        let master = String(decoding: try await owner.resource(.master), as: UTF8.self)
        #expect(master.contains("hvc1.2.") && master.contains("wvtt") && !master.contains("avc1."))
        #expect(!master.contains("VIDEO-RANGE=PQ") && !master.contains("VIDEO-RANGE=HLG"))
        #expect(master.contains("TIME-OFFSET=4.200000") && master.contains("FRAME-RATE=25.000"))
        let authoredCue = "Colour and captions at the saved position."
        let captions = try await owner.resource(.subtitle(track: 1, sequence: 2))
        #expect(String(decoding: captions, as: UTF8.self).contains(authoredCue))
        #expect(owner.captionPresentation(track: 1, at: 4.2)?.text == authoredCue)
        #expect(try #require(owner.captionPresentation(track: 1, at: 4.9)).text == nil)

        let initBytes = try await owner.resource(.initialization(track: 0))
        let format = try NativeMediaHLSVideoDescription(initialization: initBytes)
        #expect(format.bitDepth == 10 && format.resolution == "320x192" && format.videoRange == nil)
        // nclx retains unspecified primaries/transfer and the exact matrix;
        // neither 601 spelling should be rewritten to BT.709.
        let colorBox = Data("colrnclx".utf8) + Data([0, 2, 0, 2, 0, matrix, 0])
        #expect(initBytes.range(of: colorBox) != nil)
        var saved: [Int: Data] = [:]
        for index in [2, 0, 3, 1] {
            let bytes = try await owner.resource(.segment(track: 0, sequence: index))
            let timing = try NativeFragmentTiming(fragment: bytes)
            #expect(timing.sequenceNumber == UInt32(index + 1) && timing.sampleCount == 50 && timing.duration == 180_000)
            saved[index] = bytes
        }
        var movie = initBytes
        for index in 0..<4 { movie.append(try #require(saved[index])) }
        let directory = ProcessInfo.processInfo.environment["VPSTUDIO_HIGH10_EXPORT"].map { URL(fileURLWithPath: $0) }
        let output = (directory ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent(directory == nil ? "\(UUID()).mp4" : "\(base).mp4")
        defer { if directory == nil { try? FileManager.default.removeItem(at: output) } }
        try movie.write(to: output)
        try await verifyPictures(output)
        await owner.shutdown()
        #expect(owner.snapshot.activeJobs == 0 && owner.snapshot.stopped)
    }

    private func fixtureURL(_ base: String = "NativeAVCHigh10Movie") throws -> URL {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let url = Bundle(for: AVCHigh10FixtureMarker.self).url(forResource: base, withExtension: "mkv")
            ?? root.appendingPathComponent("VPStudioTests/Fixtures/NativeMedia/\(base).mkv")
        return try #require(FileManager.default.fileExists(atPath: url.path) ? url : nil)
    }

    private func verifyPictures(_ url: URL) async throws {
        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        ])
        reader.add(output)
        try #require(reader.startReading())
        var frames = 0, last: Double?
        while let sample = output.copyNextSampleBuffer() {
            let picture = try #require(CMSampleBufferGetImageBuffer(sample))
            #expect(CVPixelBufferGetPixelFormatType(picture) == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
            #expect(CVPixelBufferGetWidth(picture) == 320 && CVPixelBufferGetHeight(picture) == 192)
            let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            if let last { #expect(abs(time - last - 0.04) < 0.00004) }
            last = time
            frames += 1
        }
        #expect(frames == 200 && reader.status == .completed)
    }

    private let hexadecimalHigh10Fixture = "016e000cffe1001d676e000ca6cd941419b016a04040280000030008000003019078a14cb001000668ebe3cb22c0fdfafa00"
}

private extension Data {
    init?(_ high10FixtureHex: String) {
        let characters = Array(high10FixtureHex)
        let bytes = stride(from: 0, to: characters.count, by: 2).compactMap {
            UInt8(String(characters[$0...].prefix(2)), radix: 16)
        }
        guard bytes.count * 2 == characters.count else { return nil }
        self.init(bytes)
    }
}

private final class AVCHigh10FixtureMarker {}
