import AVFoundation
import CoreVideo
import Foundation
import Libavcodec
import Libavutil
import Testing
@testable import VPStudio

@Suite("Native AV1 conversion preserves actual pictures and depth", .serialized)
struct NativeAV1ConversionTests {
    enum Profile: String, CaseIterable, Sendable { case SDR8, SDR10, HDR10, HLG, Grain }

    @Test(arguments: Profile.allCases)
    func admitsMainProfileWithoutRelabellingTenBitSDRAsHDR(_ profile: Profile) {
        let source = Self.parameters(profile)
        #expect(NativeVideoRendition.supports(source))
        for codec in [AV_CODEC_ID_AV1, AV_CODEC_ID_HEVC] {
            var candidate = source
            candidate.codec_id = codec
            if codec == AV_CODEC_ID_HEVC {
                candidate.profile = Self.tenBit(profile) ? FF_PROFILE_HEVC_MAIN_10 : FF_PROFILE_HEVC_MAIN
            }
            #expect(NativeVideoRendition.supports(candidate))
        }
    }

    @Test func unsupportedProfilesPrecisionChromaAndColourRemainRejected() {
        let source = Self.parameters(.SDR10)
        for format in [AV_PIX_FMT_YUV420P12LE, AV_PIX_FMT_YUV422P10LE, AV_PIX_FMT_YUV444P10LE] {
            var changed = source; changed.format = format.rawValue
            #expect(!NativeVideoRendition.supports(changed))
        }
        for profile in [FF_PROFILE_AV1_HIGH, FF_PROFILE_AV1_PROFESSIONAL, FF_PROFILE_UNKNOWN] {
            var changed = source; changed.profile = profile
            #expect(!NativeVideoRendition.supports(changed))
        }
        for range in [AVCOL_RANGE_JPEG, AVCOL_RANGE_UNSPECIFIED] {
            var changed = source; changed.color_range = range
            #expect(!NativeVideoRendition.supports(changed))
        }
        var partial = source; partial.color_trc = AVCOL_TRC_SMPTE2084
        #expect(!NativeVideoRendition.supports(partial))
        var unknown = source; unknown.color_trc = AVCOL_TRC_UNSPECIFIED
        #expect(!NativeVideoRendition.supports(unknown))
        unknown.color_primaries = AVCOL_PRI_UNSPECIFIED; unknown.color_space = AVCOL_SPC_UNSPECIFIED
        #expect(NativeVideoRendition.supports(unknown))
        for width: Int32 in [0, 1_281, 8_192] {
            var changed = source; changed.width = width
            #expect(!NativeVideoRendition.supports(changed))
        }
    }

    @Test func tenBitQueueCapacityRetainsTheByteBudgetRatherThanAUniversal4KCount() throws {
        #expect(try NativeVideoRendition.maximumPendingHDRPictures(width: 1_280, height: 720) == 96)
        for width in [3_840, 4_096] {
            #expect(try NativeVideoRendition.maximumPendingHDRPictures(width: width, height: 2_160) == 9)
        }
    }

    @Test func sourceConfigurationRejectsUnsupportedAndContradictoryHeaderFields() throws {
        let eight = try NativeAV1Configuration(Data([0x81, 4, 0x0c, 0]))
        let ten = try NativeAV1Configuration(Data([0x81, 4, 0x4c, 0]))
        #expect(eight.bitDepth == 8 && ten.bitDepth == 10)
        #expect(ten.codec(primaries: 9, transfer: 16, matrix: 9, fullRange: false)
            == "av01.0.04M.10.0.110.09.16.09.0")
        for bytes: [UInt8] in [[], [0x81, 4, 0x0c], [1, 4, 0x0c, 0], [0x82, 4, 0x0c, 0],
            [0x81, 0x24, 0x0c, 0], [0x81, 4, 0x6c, 0], [0x81, 4, 0x1c, 0],
            [0x81, 4, 0x08, 0], [0x81, 4, 0x0f, 0], [0x81, 4, 0x8c, 0],
            [0x81, 4, 0x0c, 0x80], [0x81, 4, 0x0c, 1]] {
            #expect(throws: (any Error).self) { try NativeAV1Configuration(Data(bytes)) }
        }
        #expect(throws: (any Error).self) { try NativeAV1Configuration(Data(repeating: 0, count: 65_537)) }
    }

    #if targetEnvironment(simulator) || os(macOS)
    @Test func rawAV1NeedsAnExplicitConversionOwner() async throws {
        let url = try Self.fixture(.SDR10)
        try await Task.detached {
            let producer = try NativeMediaRemuxProducer(input: NativeMediaInput(reader: NativeMediaFileReader(url: url)))
            #expect(throws: NativeMediaRemuxProducer.Failure.unsupportedTracks) { try producer.run { _ in } }
            let wrongOwner = try NativeMediaRemuxProducer(input: NativeMediaInput(reader: NativeMediaFileReader(url: url)),
                stagedAV1VideoIndex: 1)
            #expect(throws: NativeMediaRemuxProducer.Failure.unsupportedTracks) { try wrongOwner.run { _ in } }
        }.value
    }

    @Test(arguments: Profile.allCases, [false, true])
    func movieSessionPublishesConvertedNativeBytesNotAV1(_ profile: Profile, preparingResume: Bool) async throws {
        let url = try Self.fixture(profile)
        let pin = NativeMediaFileReader.RepresentationPin()
        let owner = try NativeMediaVODSession { _ in try NativeMediaFileReader(url: url, representationPin: pin) }
        do {
            let masterURL = try await owner.start(preparingSourceTime: preparingResume ? 2 : nil)
            let (masterBytes, masterResponse) = try await URLSession.shared.data(from: masterURL)
            #expect((masterResponse as? HTTPURLResponse)?.statusCode == 200)
            let master = String(decoding: masterBytes, as: UTF8.self)
            #expect(!master.contains("av01"))
            #expect(master.contains(Self.tenBit(profile) ? "hvc1.2." : "avc1."))
            if let range = Self.videoRange(profile) { #expect(master.contains("VIDEO-RANGE=\(range)")) }
            else { #expect(!master.contains("VIDEO-RANGE=")) }
            let mediaPath = try #require(master.components(separatedBy: .newlines).first { !$0.isEmpty && !$0.hasPrefix("#") })
            let mediaURL = try #require(URL(string: mediaPath, relativeTo: masterURL)?.absoluteURL)
            let (mediaBytes, _) = try await URLSession.shared.data(from: mediaURL)
            let media = String(decoding: mediaBytes, as: UTF8.self)
            let map = try #require(media.components(separatedBy: .newlines).first { $0.hasPrefix("#EXT-X-MAP:") })
            let initPath = try #require(map.components(separatedBy: "\"").dropFirst().first)
            let initURL = try #require(URL(string: initPath, relativeTo: mediaURL)?.absoluteURL)
            let (initialization, _) = try await URLSession.shared.data(from: initURL)
            let description = try NativeMediaHLSVideoDescription(initialization: initialization)
            #expect(description.av1Configuration == nil && description.bitDepth == (Self.tenBit(profile) ? 10 : 8))
            let segments = media.components(separatedBy: .newlines).filter { !$0.isEmpty && !$0.hasPrefix("#") }
            #expect(segments.count == 3)
            let root = try Self.outputRoot()
            for (sequence, path) in segments.enumerated() {
                let segmentURL = try #require(URL(string: path, relativeTo: mediaURL)?.absoluteURL)
                let (bytes, response) = try await URLSession.shared.data(from: segmentURL)
                #expect((response as? HTTPURLResponse)?.statusCode == 200)
                let timing = try NativeFragmentTiming(fragment: bytes)
                #expect(timing.decodeTime == UInt64(sequence * 180_000) && timing.duration == 180_000)
                #expect(timing.sampleCount == 48)
                let file = root.appendingPathComponent("session-\(profile.rawValue)-\(sequence).mp4")
                try (initialization + bytes).write(to: file)
                let asset = AVURLAsset(url: file)
                let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
                let frames = try await Task.detached {
                    let reader = try AVAssetReader(asset: asset)
                    let output = AVAssetReaderTrackOutput(track: track,
                        outputSettings: [kCVPixelBufferPixelFormatTypeKey as String:
                            Self.tenBit(profile) ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
                                : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
                    reader.add(output); try #require(reader.startReading())
                    defer { reader.cancelReading() }
                    var count = 0
                    while let sample = output.copyNextSampleBuffer() {
                        try #require(count < 49)
                        let picture = try #require(CMSampleBufferGetImageBuffer(sample))
                        #expect(CVPixelBufferGetWidth(picture) == 1_280 && CVPixelBufferGetHeight(picture) == 720)
                        count += 1
                    }
                    try #require(reader.status == .completed)
                    return count
                }.value
                #expect(frames == 48)
            }
            #expect(owner.snapshot.videoEncodingAttempts == 3)
            await owner.shutdown()
            #expect(owner.snapshot.stopped && owner.snapshot.activeJobs == 0 && owner.snapshot.cacheBytes == 0)
        } catch {
            await owner.shutdown()
            throw error
        }
    }

    @Test func fourKAV1RetainsNativeTenBitPicturesAndTheSameRawByteBudget() async throws {
        let url = try Self.fixture(named: "NativeMediaAV1HDR10FourKClock")
        let budget = NativeVideoFrameBudget()
        let result = try await Task.detached {
            try NativeVideoRendition.produce(input: NativeMediaInput(reader: NativeMediaFileReader(url: url)),
                trackIndex: 0, interval: 0..<2, fragmentIndex: 1, timestampShiftMicroseconds: 0,
                rawPictureBudget: budget)
        }.value
        #expect(result.convertedFrames == 48 && result.fragment.timing.sampleCount == 48)
        #expect(result.configuration.width == 3_840 && result.configuration.height == 2_160)
        #expect(result.configuration.bitDepth == 10 && result.configuration.videoRange == "PQ")
        #expect(result.peakPendingFrames <= 9)
        #expect(budget.snapshot.reservedBytes == 0 && budget.snapshot.peakBytes <= budget.maximumBytes)
        let file = try Self.outputRoot().appendingPathComponent("fourK-PQ.mp4")
        try (result.initialization + result.fragment.bytes).write(to: file)
        let asset = AVURLAsset(url: file)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let count = try await Task.detached {
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String:
                kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange])
            reader.add(output); try #require(reader.startReading())
            defer { reader.cancelReading() }
            var count = 0
            while let sample = output.copyNextSampleBuffer() {
                try #require(count < 49)
                let picture = try #require(CMSampleBufferGetImageBuffer(sample))
                #expect(CVPixelBufferGetWidth(picture) == 3_840 && CVPixelBufferGetHeight(picture) == 2_160)
                #expect(CVPixelBufferGetPixelFormatType(picture) == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
                count += 1
            }
            try #require(reader.status == .completed)
            return count
        }.value
        #expect(count == 48)
    }

    @Test func convertedAV1KeepsActualAudioAndTimedCaptions() async throws {
        let url = try Self.fixture(named: "NativeMediaAV1MultitrackClock")
        let pin = NativeMediaFileReader.RepresentationPin()
        let owner = try NativeMediaVODSession { _ in try NativeMediaFileReader(url: url, representationPin: pin) }
        do {
            _ = try await owner.start(preparingSourceTime: 2)
            let master = String(decoding: try await owner.resource(.master), as: UTF8.self)
            #expect(master.contains("hvc1.2.") && master.contains("mp4a.40.2"))
            #expect(master.contains("TYPE=AUDIO") && master.contains("TYPE=SUBTITLES"))
            #expect(!master.contains("av01"))
            let caption = String(decoding: try await owner.resource(.subtitle(track: 2, sequence: 1)), as: UTF8.self)
            #expect(caption.contains("AV1 English cue 2") && !caption.contains("AV1 English cue 1"))
            let audio = try await owner.resource(.initialization(track: 1))
                + owner.resource(.segment(track: 1, sequence: 1))
            let file = try Self.outputRoot().appendingPathComponent("AV1-session-AAC.mp4")
            try audio.write(to: file)
            let asset = AVURLAsset(url: file)
            let track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
            let samples = try await Task.detached {
                let reader = try AVAssetReader(asset: asset)
                let output = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM,
                    AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true])
                reader.add(output); try #require(reader.startReading())
                defer { reader.cancelReading() }
                var count = 0
                while let sample = output.copyNextSampleBuffer() {
                    count += CMSampleBufferGetNumSamples(sample)
                    try #require(count < 100_000)
                }
                try #require(reader.status == .completed)
                return count
            }.value
            #expect(samples > 90_000 && samples < 100_000)
            await owner.shutdown()
            #expect(owner.snapshot.activeJobs == 0 && owner.snapshot.cacheBytes == 0)
        } catch {
            await owner.shutdown()
            throw error
        }
    }

    @Test(arguments: Profile.allCases, [0.0, 2.0, 4.0])
    func actualAV1DecodesIntoNativeIntervals(_ profile: Profile, start: Double) async throws {
        let url = try Self.fixture(profile)
        let budget = NativeVideoFrameBudget()
        let result = try await Task.detached {
            try NativeVideoRendition.produce(input: NativeMediaInput(reader: NativeMediaFileReader(url: url)),
                trackIndex: 0, interval: start..<(start + 2), fragmentIndex: Int32(start / 2 + 1),
                timestampShiftMicroseconds: 83_000, rawPictureBudget: budget)
        }.value
        let tenBit = Self.tenBit(profile)
        #expect(result.convertedFrames == 48 && result.fragment.timing.sampleCount == 48)
        #expect(result.configuration.width == 1_280 && result.configuration.height == 720)
        #expect(result.configuration.frameRate == .init(numerator: 24, denominator: 1))
        #expect(result.configuration.bitDepth == (tenBit ? 10 : 8))
        #expect(result.configuration.codec == (tenBit ? .hevc : .h264))
        #expect(result.configuration.videoRange == Self.videoRange(profile))
        #expect(result.fragment.timing.decodeTime == UInt64(start * 90_000) + 7_470)
        #expect(result.fragment.timing.duration == 180_000)
        let maximumPending = tenBit
            ? try NativeVideoRendition.maximumPendingHDRPictures(width: 1_280, height: 720) : 120
        #expect(result.peakPendingFrames <= maximumPending)
        #expect(budget.snapshot.reservedBytes == 0 && budget.snapshot.peakBytes <= budget.maximumBytes)
        let description = try NativeMediaHLSVideoDescription(initialization: result.initialization)
        #expect(description.width == 1_280 && description.height == 720)
        #expect(description.codec.hasPrefix(tenBit ? "hvc1.2." : "avc1."))
        #expect(description.videoRange == Self.videoRange(profile))

        let root = try Self.outputRoot(), name = "\(profile.rawValue)-\(Int(start))"
        let outputURL = root.appendingPathComponent(name + ".mp4")
        try (result.initialization + result.fragment.bytes).write(to: outputURL)
        let asset = AVURLAsset(url: outputURL)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let decoded = try await Task.detached {
            let reader = try AVAssetReader(asset: asset)
            let pixelFormat = tenBit ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
                : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            let output = AVAssetReaderTrackOutput(track: track,
                outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: pixelFormat])
            reader.add(output); try #require(reader.startReading())
            defer { reader.cancelReading() }
            var count = 0, first = 0.0, last = 0.0, levels = 0
            var primaries = "", transfer = ""
            while let sample = output.copyNextSampleBuffer() {
                try #require(count < 49)
                let picture = try #require(CMSampleBufferGetImageBuffer(sample))
                #expect(CVPixelBufferGetWidth(picture) == 1_280 && CVPixelBufferGetHeight(picture) == 720)
                #expect(CVPixelBufferGetPixelFormatType(picture) == pixelFormat)
                let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                if count == 0 {
                    first = time
                    CVPixelBufferLockBaseAddress(picture, .readOnly)
                    defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
                    let bytes = try #require(CVPixelBufferGetBaseAddressOfPlane(picture, 0))
                        .advanced(by: 360 * CVPixelBufferGetBytesPerRowOfPlane(picture, 0))
                    if tenBit {
                        let row = (0..<1_280).map { bytes.assumingMemoryBound(to: UInt16.self)[$0] >> 6 }
                        levels = Set(row).count
                        try row.withUnsafeBytes { try Data($0).write(to: root.appendingPathComponent(name + "-row.u16le")) }
                    } else {
                        let row = Data(bytes: bytes, count: 1_280)
                        levels = Set(row).count
                        try row.write(to: root.appendingPathComponent(name + "-row.u8"))
                    }
                    let format = try #require(CMSampleBufferGetFormatDescription(sample))
                    primaries = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_ColorPrimaries)
                        .map { String(describing: $0) } ?? "none"
                    transfer = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_TransferFunction)
                        .map { String(describing: $0) } ?? "none"
                } else {
                    #expect(abs(time - last - 1.0 / 24) < 0.001)
                }
                last = time; count += 1
            }
            try #require(reader.status == .completed)
            return ["frames": String(count), "first": String(first), "last": String(last),
                "levels": String(levels), "primaries": primaries, "transfer": transfer]
        }.value
        #expect(decoded["frames"] == "48")
        #expect((Int(decoded["levels"] ?? "0") ?? 0) > (tenBit ? 256 : 128))
        let hdr = profile == .HDR10 || profile == .HLG
        #expect(decoded["primaries"] == (hdr ? "ITU_R_2020" : "ITU_R_709_2"))
        #expect(decoded["transfer"] == (profile == .HDR10 ? "SMPTE_ST_2084_PQ"
            : (profile == .HLG ? "ITU_R_2100_HLG" : "ITU_R_709_2")))
        try JSONSerialization.data(withJSONObject: decoded, options: [.sortedKeys])
            .write(to: root.appendingPathComponent(name + ".json"))
        print("NATIVE_AV1 kind=\(profile.rawValue) start=\(start) frames=\(result.convertedFrames) depth=\(result.configuration.bitDepth) elapsed=\(result.elapsedSeconds)")
    }

    @Test func cancelledAV1ConversionDoesNotBeginEncoding() async throws {
        let url = try Self.fixture(.SDR10)
        try await Task.detached {
            let input = try NativeMediaInput(reader: NativeMediaFileReader(url: url))
            #expect(throws: NativeVideoRendition.Failure.cancelled) {
                try NativeVideoRendition.produce(input: input, trackIndex: 0, interval: 0..<2,
                    fragmentIndex: 1, timestampShiftMicroseconds: 83_000, isCancelled: { true })
            }
        }.value
    }

    private static func fixture(_ profile: Profile) throws -> URL {
        try fixture(named: "NativeMediaAV1\(profile.rawValue)Clock")
    }

    private static func fixture(named name: String) throws -> URL {
        if let root = ProcessInfo.processInfo.environment["VPSTUDIO_NATIVE_AV1_FIXTURE_ROOT"] {
            let url = URL(fileURLWithPath: root, isDirectory: true).appendingPathComponent(name + ".mkv")
            try #require(FileManager.default.fileExists(atPath: url.path))
            return url
        }
        return try #require(Bundle(for: NativeAV1BundleMarker.self).url(forResource: name, withExtension: "mkv"))
    }

    private static func outputRoot() throws -> URL {
        let root: URL
        if let path = ProcessInfo.processInfo.environment["VPSTUDIO_NATIVE_AV1_OUTPUT_ROOT"] {
            root = URL(fileURLWithPath: path, isDirectory: true)
        } else {
            root = try #require(FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first)
                .appendingPathComponent("NativeAV1ConversionQA", isDirectory: true)
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
    #endif

    private static func tenBit(_ profile: Profile) -> Bool {
        profile == .SDR10 || profile == .HDR10 || profile == .HLG
    }

    private static func videoRange(_ profile: Profile) -> String? {
        profile == .HDR10 ? "PQ" : (profile == .HLG ? "HLG" : nil)
    }

    private static func parameters(_ profile: Profile) -> AVCodecParameters {
        var value = AVCodecParameters()
        value.codec_type = AVMEDIA_TYPE_VIDEO; value.codec_id = AV_CODEC_ID_AV1
        value.profile = FF_PROFILE_AV1_MAIN; value.width = 1_280; value.height = 720
        value.format = tenBit(profile) ? AV_PIX_FMT_YUV420P10LE.rawValue : AV_PIX_FMT_YUV420P.rawValue
        value.color_range = AVCOL_RANGE_MPEG
        let hdr = profile == .HDR10 || profile == .HLG
        value.color_primaries = hdr ? AVCOL_PRI_BT2020 : AVCOL_PRI_BT709
        value.color_space = hdr ? AVCOL_SPC_BT2020_NCL : AVCOL_SPC_BT709
        value.color_trc = profile == .HDR10 ? AVCOL_TRC_SMPTE2084
            : (profile == .HLG ? AVCOL_TRC_ARIB_STD_B67 : AVCOL_TRC_BT709)
        return value
    }
}

private final class NativeAV1BundleMarker: NSObject {}
