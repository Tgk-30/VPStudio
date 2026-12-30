import CoreMedia
import CoreVideo
import Foundation
import Libavcodec
import Libavformat
import Libavutil
import Testing
@testable import VPStudio

/// Demux or decode to memory only. No player, renderer or speaker.
@Suite("Native HDR picture routing", .serialized)
struct NativeEngineHDRRoutingTests {
    private static let firstSignal = Data([0xb5, 0, 0x3c, 0, 1, 4, 1, 0x40, 0, 0x1f, 0x40, 0x5d, 0xc0, 0x32,
                                          0xc8, 0x1b, 0x58, 4, 0xe2, 9, 0x90, 0x3e, 0x83, 0x18, 0x9c, 0x40, 10, 0])
    private static let ambient = Data([0, 0, 1, 58, 61, 19, 64, 66])

    private static func payload(_ sample: CMSampleBuffer) -> Data? {
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
        return attachments?.first?[kCMSampleAttachmentKey_HDR10PlusPerFrameData] as? Data
    }

    @Test func isoAmbientSkipsMediaPayloadAndRestoresTheReader() throws {
        final class Cursor: NativeMediaByteReader, @unchecked Sendable {
            let data: Data
            var offset = 7, bytes = 0
            init(_ data: Data) { self.data = data }
            func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
                let n = min(count, data.count - offset, 3072)
                data.copyBytes(to: buffer, from: offset..<(offset + n))
                bytes += n; offset += n
                return n
            }
            func seek(to position: Int64, relativeTo origin: Int32) throws -> Int64 {
                let destination = (origin == SEEK_CUR ? Int64(offset) : 0) + position
                guard (0...Int64(data.count)).contains(destination) else { throw NativeSourceFailure.invalidSeek }
                offset = Int(destination)
                return destination
            }
            func size() throws -> Int64 { Int64(data.count) }
            func cancel() {}
        }

        func box(_ name: String, _ body: Data) -> Data {
            withUnsafeBytes(of: UInt32(8 + body.count).bigEndian) { Data($0) } + Data(name.utf8) + body
        }
        func movie(_ metadata: Data) -> Data {
            let entry = box("hvc1", Data(count: 78) + box("amve", metadata))
            let description = box("stsd", Data([0, 0, 0, 0, 0, 0, 0, 1]) + entry)
            let track = box("tkhd", Data(count: 15) + Data([3])) + box("mdia", box("minf", box("stbl", description)))
            return box("mdat", Data(count: 512 * 1024)) + box("moov", box("trak", track))
        }
        let reader = Cursor(movie(Self.ambient))
        let found = try NativeEngineISOAmbient.read(trackID: 3, from: reader)
        #expect(found == Self.ambient)
        #expect(reader.offset == 7 && reader.bytes < 64 * 1024)
        let missing = try NativeEngineISOAmbient.read(trackID: 2, from: reader)
        #expect(missing == nil && reader.offset == 7)
        let malformed = Cursor(movie(Data(count: 8)))
        let invalid = try NativeEngineISOAmbient.read(trackID: 3, from: malformed)
        #expect(invalid == nil && malformed.offset == 7)
    }

    @Test func compressedAndDecodedPicturesRetainOnlyTheirOwnSignals() async throws {
        for (file, expected) in [("NativeHDR10PlusHEVC", [0x5d, 0x65, 0x6d]),
                                 ("NativeHDR10PlusMissingLater", [0x5d, 0x6d]), ("NativeHDR10PlusNameOnly", [])] {
            let input = try await NativeEngineFixtures.input(file + ".mkv")
            defer { input.close() }
            try await Task.detached {
                try input.withContext { context in
                    let video = try #require(context.pointee.streams?[0])
                    let compressed = try NativeEngineVideoFormat.compressedDescription(for: video)
                    let format = try #require(compressed)
                    #expect(CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_BitsPerComponent) as? Int == 10)
                    let decoder = try NativeEngineVideoDecoder(stream: video, hardwareDecodingEnabled: false)
                    var owned = av_packet_alloc()
                    defer { av_packet_free(&owned) }
                    let packet = try #require(owned)
                    var signatures: [Int] = [], frames = 0, packets = 0
                    func observe(_ pictures: [CMSampleBuffer]) throws {
                        for picture in pictures {
                            if frames == 0 {
                                let buffer = try #require(CMSampleBufferGetImageBuffer(picture))
                                #expect(CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
                                #expect(CVBufferCopyAttachment(buffer, kCVImageBufferTransferFunctionKey, nil) as? String
                                    == kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String)
                                #expect((CVBufferCopyAttachment(buffer, kCVImageBufferMasteringDisplayColorVolumeKey, nil) as? Data)?.count == 24)
                                #expect((CVBufferCopyAttachment(buffer, kCVImageBufferContentLightLevelInfoKey, nil) as? Data)?.count == 4)
                                #expect(Self.payload(picture) == (expected.isEmpty ? nil : Self.firstSignal))
                            }
                            if let bytes = Self.payload(picture), bytes.count > 11 { signatures.append(Int(bytes[11])) }
                            frames += 1
                        }
                    }
                    while av_read_frame(context, packet) >= 0 {
                        defer { av_packet_unref(packet) }
                        if packets == 0 {
                            let sample = try NativeEngineSamples.compressedVideo(packet, timeBase: video.pointee.time_base,
                                                                               description: format, hiddenBefore: nil)
                            let block = try #require(CMSampleBufferGetDataBuffer(sample))
                            var copy = Data(count: CMBlockBufferGetDataLength(block))
                            let status = copy.withUnsafeMutableBytes { data in
                                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: data.count, destination: data.baseAddress!)
                            }
                            #expect(status == noErr)
                            #expect(copy == Data(bytes: packet.pointee.data, count: Int(packet.pointee.size)))
                            #expect(Self.payload(sample) == nil) // don't override in-band data
                        }
                        try observe(decoder.decode(packet))
                        packets += 1
                    }
                    try observe(decoder.decode(nil))
                    #expect(frames == 144)
                    #expect(signatures == expected)
                }
            }.value
        }
    }

    @Test func systemSurfaceKeepsItsRangeAndFrameOverridesWithoutStaleDynamicData() throws {
        let context = try #require(avformat_alloc_context())
        defer { avformat_free_context(context) }
        let stream = try #require(avformat_new_stream(context, nil))
        let parameters = try #require(stream.pointee.codecpar)
        parameters.pointee.codec_id = AV_CODEC_ID_HEVC
        parameters.pointee.color_range = AVCOL_RANGE_JPEG
        parameters.pointee.color_trc = AVCOL_TRC_BT709
        let metadata = NativeEngineFrameMetadata(stream: stream)
        var owned = av_frame_alloc()
        defer { av_frame_free(&owned) }
        let frame = try #require(owned)
        frame.pointee.format = AV_PIX_FMT_VIDEOTOOLBOX.rawValue
        frame.pointee.color_trc = AVCOL_TRC_ARIB_STD_B67
        #expect(metadata.fullRange(frame.pointee))
        let ambient = av_ambient_viewing_environment_create_side_data(frame)
        let values = try #require(ambient)
        values.pointee.ambient_illuminance = .init(num: 314, den: 10_000)
        values.pointee.ambient_light_x = .init(num: 15_635, den: 50_000)
        values.pointee.ambient_light_y = .init(num: 16_450, den: 50_000)
        var surface: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, 64, 32, kCVPixelFormatType_420YpCbCr10BiPlanarFullRange, nil, &surface)
        try #require(status == kCVReturnSuccess)
        let buffer = try #require(surface)
        CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCMSampleAttachmentKey_HDR10PlusPerFrameData, Self.firstSignal as CFData, .shouldPropagate)
        metadata.attach(frame, to: buffer)
        #expect(CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange)
        #expect(CVBufferCopyAttachment(buffer, kCVImageBufferTransferFunctionKey, nil) as? String
            == kCVImageBufferTransferFunction_ITU_R_2100_HLG as String)
        #expect(CVBufferCopyAttachment(buffer, kCVImageBufferAmbientViewingEnvironmentKey, nil) as? Data == Self.ambient)
        #expect(!CVBufferHasAttachment(buffer, kCMSampleAttachmentKey_HDR10PlusPerFrameData))
    }

    @Test func prefixSEIInTransportStreamUsesTheOriginalT35Payload() {
        let prefix = Data([0, 0, 0, 1, 78, 1, 4, UInt8(Self.firstSignal.count)]) + Self.firstSignal + Data([0x80])
        let picture = Data([0, 0, 1, 38, 1, 7])
        let positive = (prefix + picture).withUnsafeBytes { NativeEngineFrameMetadata.annexBMetadata(in: $0) }
        let late = (picture + prefix).withUnsafeBytes { NativeEngineFrameMetadata.annexBMetadata(in: $0) }
        #expect(positive == Self.firstSignal)
        #expect(late == nil)
    }

    @Test func authoredHLGEnvironmentReachesTheSystemDescription() async throws {
        let input = try await NativeEngineFixtures.input("NativeMediaDolby84.mkv")
        defer { input.close() }
        try await Task.detached {
            try input.withContext { context in
                let video = try #require(context.pointee.streams?[0])
                let compressed = try NativeEngineVideoFormat.compressedDescription(for: video)
                var format = try #require(compressed)
                if let sets = NativeEngineFrameMetadata.openingHLG(format) {
                    var owned = av_packet_alloc()
                    defer { av_packet_free(&owned) }
                    let packet = try #require(owned)
                    while av_read_frame(context, packet) >= 0 {
                        defer { av_packet_unref(packet) }
                        guard packet.pointee.stream_index == video.pointee.index else { continue }
                        format = NativeEngineFrameMetadata.addingAmbientEnvironment(to: format, sets: sets, packet: packet.pointee)
                        break
                    }
                }
                #expect(CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_AmbientViewingEnvironment)
                    as? Data == Self.ambient)
                #expect(CMFormatDescriptionGetMediaSubType(format) == kCMVideoCodecType_HEVC)
                let atoms = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms)
                #expect((atoms as? [String: Data])?["dvvC"]?.count == 24)
            }
        }.value
    }

    @Test func profileFiveCannotFallThroughToPlainSoftwareDecode() async throws {
        let input = try await NativeEngineFixtures.input("NativeHDR10PlusNameOnly.mkv")
        defer { input.close() }
        try await Task.detached {
            try input.withContext { context in
                let stream = try #require(context.pointee.streams?[0])
                let p = try #require(stream.pointee.codecpar)
                var record = AVDOVIDecoderConfigurationRecord()
                record.dv_version_major = 1; record.dv_level = 6
                record.rpu_present_flag = 1; record.bl_present_flag = 1
                let size = MemoryLayout<AVDOVIDecoderConfigurationRecord>.size
                let side = av_packet_side_data_new(&p.pointee.coded_side_data, &p.pointee.nb_coded_side_data, AV_PKT_DATA_DOVI_CONF, size, 0)
                let storage = try #require(side?.pointee.data)
                for profile: UInt8 in [7, 5] {
                    record.dv_profile = profile
                    record.el_present_flag = profile == 7 ? 1 : 0
                    withUnsafeBytes(of: record) { UnsafeMutableRawPointer(storage).copyMemory(from: $0.baseAddress!, byteCount: size) }
                    let compressed = try NativeEngineVideoFormat.compressedDescription(for: stream)
                    let description = try #require(compressed)
                    let atoms = CMFormatDescriptionGetExtension(description,
                        extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? [String: Data]
                    #expect((atoms?["dvcC"] != nil) == (profile == 5))
                    #expect(CMFormatDescriptionGetMediaSubType(description)
                        == (profile == 5 ? kCMVideoCodecType_DolbyVisionHEVC : kCMVideoCodecType_HEVC))
                }
                p.pointee.extradata_size = 0
                #expect(throws: NativeEngineVideoFormat.Failure.systemHDRRequired) {
                    _ = try NativeEngineVideoDecoder(stream: stream, hardwareDecodingEnabled: false)
                }
            }
            let pipeline = NativeEnginePipeline(input: input, hardwareDecodingEnabled: false)
            #expect(throws: NativeEngineVideoFormat.Failure.systemHDRRequired) { _ = try pipeline.open() }
        }.value
    }

    #if os(visionOS)
    @Test func sameSizeColourChangesAndRotationReachAllRoomPackings() throws {
        func frame(pq: Bool) throws -> CVPixelBuffer {
            var created: CVPixelBuffer?
            let props = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
            let status = CVPixelBufferCreate(nil, 64, 32, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, props, &created)
            try #require(status == kCVReturnSuccess)
            let image = try #require(created)
            CVBufferSetAttachment(image, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020, .shouldPropagate)
            CVBufferSetAttachment(image, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020, .shouldPropagate)
            let transfer = pq ? kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ : kCVImageBufferTransferFunction_ITU_R_2100_HLG
            CVBufferSetAttachment(image, kCVImageBufferTransferFunctionKey, transfer, .shouldPropagate)
            if pq {
                CVBufferSetAttachment(image, kCMSampleAttachmentKey_HDR10PlusPerFrameData, Self.firstSignal as CFData, .shouldPropagate)
            } else {
                CVBufferSetAttachment(image, kCVImageBufferAmbientViewingEnvironmentKey, Self.ambient as CFData, .shouldPropagate)
            }
            return image
        }
        let rotator = NativePictureRotator()
        let rotated = try #require(rotator.rotate(try frame(pq: true), clockwise: 90))
        let pq = try #require(rotator.swapEyes(rotated, sideBySide: true))
        let hlg = try #require(rotator.rotate(try frame(pq: false), clockwise: 90))
        #expect(CVPixelBufferGetWidth(pq) == 32 && CVPixelBufferGetPixelFormatType(pq) == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
        for packing: StereoFramePacking? in [nil, .init(.sideBySide), .init(.overUnder)] {
            var cache: CMVideoFormatDescription?
            let first = KSCinemaFrameBridge.sampleBuffer(pq, time: .zero, packing: packing, cache: &cache)
            let sample = try #require(first)
            #expect(Self.payload(sample) == Self.firstSignal)
            let old = try #require(cache)
            #expect(CMFormatDescriptionGetExtension(old, extensionKey: kCMSampleAttachmentKey_HDR10PlusPerFrameData) == nil)
            let second = KSCinemaFrameBridge.sampleBuffer(hlg, time: .zero, packing: packing, cache: &cache)
            let replacement = try #require(second)
            #expect(Self.payload(replacement) == nil)
            let fresh = try #require(cache)
            #expect(fresh !== old)
            #expect(CMFormatDescriptionGetExtension(fresh, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
                == kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String)
            #expect(CMFormatDescriptionGetExtension(fresh, extensionKey: kCMFormatDescriptionExtension_AmbientViewingEnvironment) as? Data == Self.ambient)
        }
    }
    #endif
}
