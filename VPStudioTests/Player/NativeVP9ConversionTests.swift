import AVFoundation
import AudioToolbox
import CoreVideo
import Foundation
import Libavcodec
import Libavformat
import Libavutil
import Testing
@testable import VPStudio

@Suite("Native VP9 source validation")
struct NativeVP9PolicyTests {
    static let sdr = Data([1, 0, 0, 0, 0, 31, 128, 1, 1, 1, 0, 0])

    @Test func sourceRecordAndOptionalContainerFeaturesRetainRealValues() throws {
        let sdr = try NativeVP9Configuration(Self.sdr)
        #expect(sdr.codec == "vp09.00.31.08.00.01.01.01.00")
        try sdr.validateMatroska(Data())
        try sdr.validateMatroska(Data([1, 1, 0, 2, 1, 51, 3, 1, 8, 4, 1, 0]))
        let hdr = try NativeVP9Configuration(Data([1, 0, 0, 0, 2, 51, 160, 9, 16, 9, 0, 0]))
        #expect(hdr.profile == 2 && hdr.bitDepth == 10 && hdr.transfer == 16)
        try hdr.validateMatroska(Data([3, 1, 10]))
    }

    @Test func invalidDepthChromaRangeProfilesAndPayloadsAreNotNativeAdmission() {
        for (index, value): (Int, UInt8) in [(0, 0), (1, 1), (4, 1), (4, 3), (5, 99), (6, 129), (6, 132), (6, 192), (10, 1)] {
            var bytes = Self.sdr; bytes[index] = value
            #expect(throws: (any Error).self) { try NativeVP9Configuration(bytes) }
        }
        for bytes in [Data(), Data(Self.sdr.prefix(11)), Self.sdr + Data([0])] {
            #expect(throws: (any Error).self) { try NativeVP9Configuration(bytes) }
        }
    }

    @Test func malformedDuplicateAndContradictoryContainerFeaturesFailClosed() throws {
        let record = try NativeVP9Configuration(Self.sdr)
        for bytes in [Data([1]), Data([1, 2, 0]), Data([1, 1, 2]), Data([3, 1, 10]), Data([4, 1, 1]),
                      Data([1, 1, 0, 1, 1, 0]), Data([2, 1, 0]), Data([2, 1, 99]), Data([128, 1, 0]), Data(repeating: 0, count: 1_025)] {
            #expect(throws: (any Error).self) { try record.validateMatroska(bytes) }
        }
    }

    @Test func actualSourceAdmissionRequiresSupportedPrecisionAndColour() {
        var source = AVCodecParameters()
        source.codec_type = AVMEDIA_TYPE_VIDEO; source.codec_id = AV_CODEC_ID_VP9
        source.width = 1_280; source.height = 720; source.profile = FF_PROFILE_VP9_0
        source.format = AV_PIX_FMT_YUV420P.rawValue; source.color_range = AVCOL_RANGE_MPEG
        source.color_primaries = AVCOL_PRI_BT709; source.color_trc = AVCOL_TRC_BT709; source.color_space = AVCOL_SPC_BT709
        #expect(NativeVideoRendition.supports(source))
        source.profile = FF_PROFILE_VP9_2
        #expect(!NativeVideoRendition.supports(source))
        source.format = AV_PIX_FMT_YUV420P10LE.rawValue
        #expect(NativeVideoRendition.supports(source))
        source.color_trc = AVCOL_TRC_SMPTE2084
        #expect(!NativeVideoRendition.supports(source))
        source.color_primaries = AVCOL_PRI_BT2020; source.color_space = AVCOL_SPC_BT2020_NCL
        #expect(NativeMediaVODSession.supportsNativeVideo(source, hasHDRMetadata: true, hasUnsupportedHDR: false))
        #expect(!NativeMediaVODSession.supportsNativeVideo(source, hasHDRMetadata: true, hasUnsupportedHDR: true))
        source.format = AV_PIX_FMT_YUV420P12LE.rawValue
        #expect(!NativeVideoRendition.supports(source))
        source.format = AV_PIX_FMT_YUV420P10LE.rawValue; source.color_range = AVCOL_RANGE_JPEG
        #expect(!NativeVideoRendition.supports(source))
    }

    @Test func releaseMetadataRecognizesTheCodecWithoutSubstringFalsePositives() throws {
        for title in ["Movie.2160p.VP9.mkv", "movie vp09 opus.mkv", "VP9", "film.Vp9.HDR10"] {
            #expect(VideoCodec.parse(from: title) == .vp9)
        }
        for title in ["VP90", "avp9title", "vp901", "évp9", "vp9Ж"] { #expect(VideoCodec.parse(from: title) == .unknown) }
        #expect(VideoCodec.allCases.count == 6)
        #expect(try JSONDecoder().decode(VideoCodec.self, from: JSONEncoder().encode(VideoCodec.vp9)) == .vp9)
    }
}

@Suite("Actual VP9 native conversion", .serialized)
struct NativeVP9ConversionTests {
    static let profiles = ["SDR8", "SDR10", "HDR10", "HLG", "AltRef"]

    @Test(arguments: profiles, [0, 2, 6])
    func decodedIntervalsRetainSourceTimeGeometryAndPrecision(profile: String, start: Int) async throws {
        let url = try Self.fixture(profile), budget = NativeVideoFrameBudget()
        let result = try await Task.detached {
            try NativeVideoRendition.produce(input: NativeMediaInput(reader: NativeMediaFileReader(url: url)), trackIndex: 0,
                interval: Double(start)..<Double(start + 2), fragmentIndex: Int32(start / 2 + 1),
                timestampShiftMicroseconds: 83_000, rawPictureBudget: budget)
        }.value
        let ten = profile != "SDR8" && profile != "AltRef"
        #expect(result.convertedFrames == 48 && result.fragment.timing.sampleCount == 48)
        #expect(result.fragment.timing.decodeTime == UInt64(start * 90_000 + 7_470))
        #expect(result.configuration.bitDepth == (ten ? 10 : 8))
        #expect(result.configuration.codec == (ten ? .hevc : .h264))
        #expect(result.configuration.videoRange == Self.range(profile))
        #expect(budget.snapshot.reservedBytes == 0 && budget.snapshot.peakBytes <= budget.maximumBytes)
        let file = try Self.output(profile + "-" + String(start) + ".mp4")
        try (result.initialization + result.fragment.bytes).write(to: file)
        try await Self.decodeVideo(file, ten: ten, expectedRange: Self.range(profile))
        print("VP9_INTERVAL profile=\(profile) start=\(start) frames=\(result.convertedFrames) seconds=\(result.elapsedSeconds) sourceDecode=\(result.fragment.timing.decodeTime)")
    }

    @Test(arguments: profiles, [0.0, 6.25])
    func actualOwnerPublishesConvertedVideoWithAudioAndAuthoredCaptions(profile: String, start: Double) async throws {
        let url = try Self.fixture(profile)
        let owner = try NativeMediaVODSession(maximumVideoLookahead: 0, memoryHeadroom: { true }, readerFactory: { _ in try NativeMediaFileReader(url: url) })
        defer { owner.stop() }
        _ = try await owner.start(preparingSourceTime: start)
        let master = String(decoding: try await owner.resource(.master), as: UTF8.self)
        let ten = profile != "SDR8" && profile != "AltRef"
        #expect(master.contains(ten ? "hvc1.2." : "avc1.") && !master.contains("vp09"))
        #expect(master.contains("mp4a.40.2") && master.contains("SUBTITLES="))
        if let range = Self.range(profile) { #expect(master.contains("VIDEO-RANGE=" + range)) }
        else { #expect(!master.contains("VIDEO-RANGE=PQ") && !master.contains("VIDEO-RANGE=HLG")) }
        let initialization = try await owner.resource(.initialization(track: 0))
        for sequence in [3, 0, 1] {
            let fragment = try await owner.resource(.segment(track: 0, sequence: sequence))
            let file = try Self.output("owner-\(profile)-\(Int(start))-\(sequence).mp4")
            try (initialization + fragment).write(to: file)
            try await Self.decodeVideo(file, ten: ten, expectedRange: Self.range(profile))
            let caption = String(decoding: try await owner.resource(.subtitle(track: 2, sequence: sequence)), as: UTF8.self)
            #expect(caption.contains("VP9 English cue \(sequence + 1)"))
        }
        #expect(owner.snapshot.videoEncodingAttempts == 3)
        let audioInitialization = try await owner.resource(.initialization(track: 1))
        let audioFragment = try await owner.resource(.segment(track: 1, sequence: 3))
        let audioFile = try Self.output("audio-\(profile)-\(Int(start)).mp4")
        try (audioInitialization + audioFragment).write(to: audioFile)
        try await Self.decodeAudio(audioFile)
        await owner.shutdown()
        #expect(owner.snapshot.activeJobs == 0 && owner.snapshot.cacheBytes == 0 && owner.snapshot.stopped)
    }

    @Test func fourKTenBitConversionRetainsTheExistingRawMemoryBudget() async throws {
        let url = try Self.fixture("HDR10FourK"), budget = NativeVideoFrameBudget()
        let result = try await Task.detached {
            try NativeVideoRendition.produce(input: NativeMediaInput(reader: NativeMediaFileReader(url: url)), trackIndex: 0,
                interval: 0..<2, fragmentIndex: 1, timestampShiftMicroseconds: 0, rawPictureBudget: budget)
        }.value
        #expect(result.convertedFrames == 48 && result.configuration.bitDepth == 10 && result.configuration.videoRange == "PQ")
        #expect(result.peakPendingFrames <= 9 && budget.snapshot.reservedBytes == 0 && budget.snapshot.peakBytes <= budget.maximumBytes)
        let file = try Self.output("HDR10FourK-0.mp4")
        try (result.initialization + result.fragment.bytes).write(to: file)
        try await Self.decodeVideo(file, ten: true, width: 3_840, height: 2_160, expectedRange: "PQ")
        print("VP9_FOUR_K frames=48 seconds=\(result.elapsedSeconds) peakRawBytes=\(budget.snapshot.peakBytes)")
    }

    @Test func rawProducerAndWrongStagingOwnerRemainRejected() async throws {
        let url = try Self.fixture("SDR8")
        try await Task.detached {
            for wrong in [false, true] {
                let input = try NativeMediaInput(reader: NativeMediaFileReader(url: url))
                defer { input.cancel() }
                let producer = try NativeMediaRemuxProducer(input: input, convertedAudioTrackIndices: [1], stagedAV1VideoIndex: wrong ? 0 : nil)
                #expect(throws: NativeMediaRemuxProducer.Failure.unsupportedTracks) { try producer.run { _ in Issue.record("Unowned VP9 was published") } }
            }
            let input = try NativeMediaInput(reader: NativeMediaFileReader(url: url))
            defer { input.cancel() }
            #expect(throws: NativeMediaRemuxProducer.Failure.unsupportedTracks) {
                try NativeMediaRemuxProducer(input: input, stagedAV1VideoIndex: 0, stagedVP9VideoIndex: 0)
            }
        }.value
    }

    @Test func cancelledConversionNeverPublishesAPartialMovie() async throws {
        let url = try Self.fixture("SDR8"), budget = NativeVideoFrameBudget()
        try await Task.detached {
            let input = try NativeMediaInput(reader: NativeMediaFileReader(url: url))
            #expect(throws: NativeVideoRendition.Failure.cancelled) {
                try NativeVideoRendition.produce(input: input, trackIndex: 0, interval: 0..<2,
                    fragmentIndex: 1, timestampShiftMicroseconds: 0, rawPictureBudget: budget, isCancelled: { true })
            }
        }.value
        #expect(budget.snapshot.reservedBytes == 0 && budget.snapshot.peakBytes == 0)
    }

    @Test func alternateReferenceFixtureContainsActualInvisibleCodedPictures() async throws {
        let url = try Self.fixture("AltRef")
        try await Task.detached {
            let input = try NativeMediaInput(reader: NativeMediaFileReader(url: url))
            defer { input.cancel() }
            try input.withContext { context in
                var allocated = av_packet_alloc()
                defer { av_packet_free(&allocated) }
                let packet = try #require(allocated)
                var invisible = 0, superframes = 0, reads = 0
                while av_read_frame(context, packet) >= 0 {
                    defer { av_packet_unref(packet) }
                    reads += 1; try #require(reads < 10_000)
                    guard packet.pointee.stream_index == 0 else { continue }
                    let data = Data(bytes: packet.pointee.data!, count: Int(packet.pointee.size))
                    let marker = try #require(data.last), frames = Int(marker & 7) + 1, width = Int(marker >> 3 & 3) + 1
                    let indexLength = 2 + frames * width
                    guard marker & 224 == 192, indexLength < data.count, data[data.count - indexLength] == marker else { continue }
                    superframes += 1
                    var cursor = 0
                    for index in 0..<frames {
                        let start = data.count - indexLength + 1 + index * width
                        let size = (0..<width).reduce(0) { $0 | Int(data[start + $1]) << (8 * $1) }
                        try #require(size > 0 && size <= data.count - indexLength - cursor)
                        let header = data[cursor]
                        // This fixture is profile 0: show_existing is bit 3;
                        // a non-existing picture's show_frame flag is bit 1.
                        #expect(header >> 6 == 2 && header & 48 == 0)
                        if header & 8 == 0 && header & 2 == 0 { invisible += 1 }
                        cursor += size
                    }
                    #expect(cursor == data.count - indexLength)
                }
                #expect(superframes > 0 && invisible > 0)
                print("VP9_ALTREF actualSuperframes=\(superframes) invisiblePictures=\(invisible)")
            }
        }.value
    }

    @Test func controlledRangeOriginCanPrepareColdVideoAndReuseItsCachedSegment() async throws {
        let bytes = try Data(contentsOf: Self.fixture("AltRef"))
        let server = try NativeMediaRangeFixtureServer(media: bytes)
        defer { server.stop() }
        let url = try server.start()
        let stream = Fixtures.stream(url: url.absoluteString, codec: .vp9, fileName: "Source.VP9.mkv").markingTrustedConfiguredServerURL()
        let owner = try NativeMediaVODSession(maximumVideoLookahead: 0, memoryHeadroom: { true }, readerFactory: { pin in
            try NativeMediaHTTPRangeReader(stream: stream, chunkBytes: 65_536, representationPin: pin)
        })
        defer { owner.stop() }
        _ = try await owner.start(preparingSourceTime: 6.25)
        let initialization = try await owner.resource(.initialization(track: 0))
        let fragment = try await owner.resource(.segment(track: 0, sequence: 3))
        let file = try Self.output("http-AltRef-6.mp4")
        try (initialization + fragment).write(to: file)
        try await Self.decodeVideo(file, ten: false, expectedRange: nil)
        let before = server.responseBodyByteCount, generations = owner.snapshot.generations
        _ = try await owner.resource(.segment(track: 0, sequence: 3))
        #expect(owner.snapshot.generations == generations && server.responseBodyByteCount == before)
        let caption = String(decoding: try await owner.resource(.subtitle(track: 2, sequence: 3)), as: UTF8.self)
        #expect(caption.contains("VP9 English cue 4"))
        #expect(server.receivedRequests.count > 1 && server.receivedRequests.allSatisfy { $0.lowercased().contains("range: bytes=") })
        print("VP9_HTTP requests=\(server.receivedRequests.count) bytesRead=\(server.responseBodyByteCount) sourceBytes=\(bytes.count)")
        await owner.shutdown()
        #expect(owner.snapshot.activeJobs == 0 && owner.snapshot.stopped && owner.snapshot.sourceCacheBytes == 0)
    }

    static func fixture(_ profile: String) throws -> URL {
        if let path = ProcessInfo.processInfo.environment["VPSTUDIO_NATIVE_VP9_FIXTURE_ROOT"] {
            return URL(fileURLWithPath: path).appendingPathComponent("NativeMediaVP9\(profile)Clock.mkv")
        }
        return try #require(Bundle(for: VP9FixtureMarker.self).url(forResource: "NativeMediaVP9\(profile)Clock", withExtension: "mkv"))
    }

    static func output(_ name: String) throws -> URL {
        let root = ProcessInfo.processInfo.environment["VPSTUDIO_NATIVE_VP9_OUTPUT_ROOT"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("VP9NativeConversionQA")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root.appendingPathComponent(name)
    }

    static func range(_ profile: String) -> String? { profile == "HDR10" ? "PQ" : profile == "HLG" ? "HLG" : nil }

    static func decodeAudio(_ file: URL) async throws {
        let asset = AVURLAsset(url: file)
        let track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        let description = try #require(try await track.load(.formatDescriptions).first)
        let format = try #require(CMAudioFormatDescriptionGetStreamBasicDescription(description)).pointee
        #expect(format.mSampleRate == 48_000 && format.mChannelsPerFrame == 2)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMIsFloatKey: true, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsNonInterleaved: false])
        reader.add(output); try #require(reader.startReading())
        defer { reader.cancelReading() }
        var frames = 0, energy = [0.0, 0.0]
        while let sample = output.copyNextSampleBuffer() {
            frames += CMSampleBufferGetNumSamples(sample); try #require(frames < 100_000)
            let block = try #require(CMSampleBufferGetDataBuffer(sample)), length = CMBlockBufferGetDataLength(block)
            var bytes = Data(count: length)
            try #require(bytes.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!) } == noErr)
            bytes.withUnsafeBytes { data in
                for (index, value) in data.bindMemory(to: Float.self).enumerated() { energy[index % 2] += Double(value) * Double(value) }
            }
        }
        #expect(reader.status == .completed && frames > 90_000 && energy.allSatisfy { $0.isFinite && $0 > 1 })
    }

    static func decodeVideo(_ file: URL, ten: Bool, width: Int = 1_280, height: Int = 720, expectedRange: String?) async throws {
        let asset = AVURLAsset(url: file)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        try await Task.detached {
            let reader = try AVAssetReader(asset: asset)
            let format = ten ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: format])
            reader.add(output); try #require(reader.startReading())
            defer { reader.cancelReading() }
            var count = 0, previous: Double?
            while let sample = output.copyNextSampleBuffer() {
                let picture = try #require(CMSampleBufferGetImageBuffer(sample))
                #expect(CVPixelBufferGetWidth(picture) == width && CVPixelBufferGetHeight(picture) == height)
                #expect(CVPixelBufferGetPixelFormatType(picture) == format)
                if count == 0 {
                    let description = try #require(CMSampleBufferGetFormatDescription(sample))
                    let primaries = CMFormatDescriptionGetExtension(description, extensionKey: kCMFormatDescriptionExtension_ColorPrimaries).map { String(describing: $0) }
                    let transfer = CMFormatDescriptionGetExtension(description, extensionKey: kCMFormatDescriptionExtension_TransferFunction).map { String(describing: $0) }
                    #expect(primaries == (expectedRange == nil ? "ITU_R_709_2" : "ITU_R_2020"))
                    #expect(transfer == (expectedRange == "PQ" ? "SMPTE_ST_2084_PQ" : expectedRange == "HLG" ? "ITU_R_2100_HLG" : "ITU_R_709_2"))
                    if ten {
                        CVPixelBufferLockBaseAddress(picture, .readOnly)
                        defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
                        let row = try #require(CVPixelBufferGetBaseAddressOfPlane(picture, 0))
                            .advanced(by: height / 2 * CVPixelBufferGetBytesPerRowOfPlane(picture, 0)).assumingMemoryBound(to: UInt16.self)
                        let values = (0..<width).map { row[$0] >> 6 }
                        #expect(Set(values).count > 256)
                        try values.withUnsafeBytes { try Data($0).write(to: file.deletingPathExtension().appendingPathExtension("row.u16le")) }
                    }
                }
                let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                if let previous { #expect(abs(time - previous - 1 / 24.0) < 0.001) }
                previous = time; count += 1
                try #require(count <= 48)
            }
            #expect(reader.status == .completed && count == 48)
        }.value
    }
}

private final class VP9FixtureMarker {}
