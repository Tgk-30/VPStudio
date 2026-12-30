import CoreMedia
import CoreVideo
import Foundation
import Libavcodec
import Libavformat
import Libavutil

/// Keep the source signal, not a display transform. Compressed pictures keep
/// their in-band SEI. Only a decoded picture needs a separate T.35 attachment.
struct NativeEngineFrameMetadata {
    private var defaults = AVCodecParameters()
    private var fixed: [CFString: Any] = [:]
    private let hevc: Bool
    private var sets: NativeHEVCParameterSets?

    init(stream: UnsafeMutablePointer<AVStream>, isoAmbient: Data? = nil) {
        let parameters = stream.pointee.codecpar.pointee
        // Do not retain the demuxer's extradata or side-data pointers.
        defaults.height = parameters.height
        defaults.color_primaries = parameters.color_primaries
        defaults.color_trc = parameters.color_trc
        defaults.color_space = parameters.color_space
        defaults.color_range = parameters.color_range
        defaults.chroma_location = parameters.chroma_location
        hevc = parameters.codec_id == AV_CODEC_ID_HEVC
        if hevc, let bytes = parameters.extradata, (23...1_048_576).contains(parameters.extradata_size), bytes[0] == 1 {
            sets = try? NativeHEVCParameterSets(configuration: Data(bytes: bytes, count: Int(parameters.extradata_size)),
                                                checksAmbientEnvironment: true)
            fixed[kCVImageBufferAmbientViewingEnvironmentKey] = sets?.ambientEnvironment
        }
        if let isoAmbient, NativeHEVCParameterSets.isValidAmbientEnvironment(isoAmbient) {
            fixed[kCVImageBufferAmbientViewingEnvironmentKey] = isoAmbient
        }
        if let aspect = NativeEngineVideoFormat.pixelAspect(stream) {
            fixed[kCVImageBufferPixelAspectRatioKey] = [kCVImageBufferPixelAspectRatioHorizontalSpacingKey: aspect.horizontal,
                                                       kCVImageBufferPixelAspectRatioVerticalSpacingKey: aspect.vertical]
        }
        if let hdr = try? NativeVideoHDRMetadata(stream: stream) {
            fixed[kCVImageBufferMasteringDisplayColorVolumeKey] = hdr.mastering.flatMap(NativeEngineVideoFormat.masteringDisplayColourVolume)
            fixed[kCVImageBufferContentLightLevelInfoKey] = hdr.light.flatMap(NativeEngineVideoFormat.contentLightLevel)
        }
    }

    func fullRange(_ frame: AVFrame) -> Bool {
        frame.color_range == AVCOL_RANGE_JPEG
            || (frame.color_range == AVCOL_RANGE_UNSPECIFIED && defaults.color_range == AVCOL_RANGE_JPEG)
    }

    func attach(_ frame: UnsafeMutablePointer<AVFrame>, to buffer: CVPixelBuffer) {
        let value = frame.pointee
        var tags = defaults
        if value.color_primaries != AVCOL_PRI_UNSPECIFIED { tags.color_primaries = value.color_primaries }
        if value.color_trc != AVCOL_TRC_UNSPECIFIED { tags.color_trc = value.color_trc }
        if value.colorspace != AVCOL_SPC_UNSPECIFIED { tags.color_space = value.colorspace }
        if value.chroma_location != AVCHROMA_LOC_UNSPECIFIED { tags.chroma_location = value.chroma_location }
        let colour = NativeEngineVideoFormat.colour(tags)
        let hardware = value.format == AV_PIX_FMT_VIDEOTOOLBOX.rawValue
        if !hardware { CVBufferRemoveAllAttachments(buffer) }

        func set(_ key: CFString, _ data: Any?, explicit: Bool) {
            guard let data else { return }
            // A system value is better than an inferred or container default.
            if hardware, !explicit, CVBufferHasAttachment(buffer, key) { return }
            CVBufferSetAttachment(buffer, key, data as CFTypeRef, .shouldPropagate)
        }
        for (key, data) in fixed { set(key, data, explicit: false) }
        set(kCVImageBufferColorPrimariesKey, colour.primaries, explicit: value.color_primaries != AVCOL_PRI_UNSPECIFIED)
        set(kCVImageBufferTransferFunctionKey, colour.transfer, explicit: value.color_trc != AVCOL_TRC_UNSPECIFIED)
        set(kCVImageBufferYCbCrMatrixKey, colour.matrix, explicit: value.colorspace != AVCOL_SPC_UNSPECIFIED)
        for key in [kCVImageBufferChromaLocationTopFieldKey, kCVImageBufferChromaLocationBottomFieldKey] {
            set(key, colour.chromaLocation, explicit: value.chroma_location != AVCHROMA_LOC_UNSPECIFIED)
        }
        func side(_ type: AVFrameSideDataType, size: Int) -> Data? {
            guard let item = av_frame_get_side_data(frame, type)?.pointee, item.size == size, let bytes = item.data else { return nil }
            return Data(bytes: bytes, count: size)
        }
        let mastering = side(AV_FRAME_DATA_MASTERING_DISPLAY_METADATA, size: MemoryLayout<AVMasteringDisplayMetadata>.size)
        let light = side(AV_FRAME_DATA_CONTENT_LIGHT_LEVEL, size: MemoryLayout<AVContentLightMetadata>.size)
        let ambient = side(AV_FRAME_DATA_AMBIENT_VIEWING_ENVIRONMENT, size: MemoryLayout<AVAmbientViewingEnvironment>.size)
        set(kCVImageBufferMasteringDisplayColorVolumeKey, mastering.flatMap(NativeEngineVideoFormat.masteringDisplayColourVolume), explicit: true)
        set(kCVImageBufferContentLightLevelInfoKey, light.flatMap(NativeEngineVideoFormat.contentLightLevel), explicit: true)
        set(kCVImageBufferAmbientViewingEnvironmentKey, ambient.flatMap(Self.ambientData), explicit: true)
        // This custom bridge key is ours; a recycled surface must not carry
        // the preceding access unit's dynamic data.
        if hardware { CVBufferRemoveAttachment(buffer, kCMSampleAttachmentKey_HDR10PlusPerFrameData) }
        if hevc, let payload = frame.pointee.opaque_ref?.pointee, let bytes = payload.data,
           (7...913).contains(payload.size), bytes[0] == 0xb5 {
            set(kCMSampleAttachmentKey_HDR10PlusPerFrameData, Data(bytes: bytes, count: payload.size), explicit: true)
        }
    }

    /// FFmpeg can retain parsed HDR10+ side data across a missing SEI. Pass
    /// only this access unit's original payload through decoder reordering.
    func send(_ packet: UnsafeMutablePointer<AVPacket>?, to context: UnsafeMutablePointer<AVCodecContext>) -> Int32 {
        guard hevc, let packet, packet.pointee.opaque_ref == nil,
              packet.pointee.size > 0, let bytes = packet.pointee.data else { return avcodec_send_packet(context, packet) }
        let raw = UnsafeRawBufferPointer(start: bytes, count: Int(packet.pointee.size))
        let data: Data?
        if let sets { data = try? sets.hdr10PlusData(in: raw) }
        else { data = Self.annexBMetadata(in: raw) }
        guard let data, let ref = av_buffer_alloc(data.count), let dest = ref.pointee.data else {
            return avcodec_send_packet(context, packet)
        }
        data.copyBytes(to: dest, count: data.count)
        packet.pointee.opaque_ref = ref
        defer { av_buffer_unref(&packet.pointee.opaque_ref) }
        return avcodec_send_packet(context, packet)
    }

    /// Transport streams have start codes rather than length fields. Never
    /// scan picture data; stop at the first VCL header or a large prefix.
    static func annexBMetadata(in bytes: UnsafeRawBufferPointer) -> Data? {
        let limit = min(bytes.count, 1_048_576)
        var cursor = 0, found: Data?
        func nextStart() -> Int? {
            while cursor + 3 <= limit {
                if bytes[cursor] == 0, bytes[cursor + 1] == 0, bytes[cursor + 2] == 1 { return cursor }
                cursor += 1
            }
            return nil
        }
        guard var start = nextStart(), start <= 1 else { return nil }
        while start + 5 <= limit {
            let offset = start + 3
            let type = bytes[offset] >> 1 & 63
            if type < 32 { return found }
            cursor = offset + 2
            guard let next = nextStart() else { return nil }
            if type == 39, bytes[offset] & 0x81 == 0, bytes[offset + 1] >> 3 == 0,
               let data = try? NativeHDR10PlusHEVC.registeredData(in: bytes, payload: offset..<next) {
                guard found == nil else { return nil }
                found = data
            }
            start = next
        }
        return nil
    }

    static func attachDynamicData(from buffer: CVPixelBuffer, to sample: CMSampleBuffer) {
        let key = kCMSampleAttachmentKey_HDR10PlusPerFrameData
        guard let payload = CVBufferCopyAttachment(buffer, key, nil), let data = payload as? Data, data.first == 0xb5,
              (7...913).contains(data.count),
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
              CFArrayGetCount(attachments) > 0 else { return }
        let dictionary = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
        withExtendedLifetime(payload) {
            CFDictionarySetValue(dictionary, Unmanaged.passUnretained(key).toOpaque(),
                                 Unmanaged.passUnretained(payload).toOpaque())
        }
    }

    static func matches(_ description: CMVideoFormatDescription, imageBuffer: CVPixelBuffer) -> Bool {
        CMVideoFormatDescriptionMatchesImageBuffer(description, imageBuffer: imageBuffer)
            && CMFormatDescriptionGetExtension(description, extensionKey: kCMFormatDescriptionExtension_AmbientViewingEnvironment)
                as? Data == CVBufferCopyAttachment(imageBuffer, kCVImageBufferAmbientViewingEnvironmentKey, nil) as? Data
    }

    private static func ambientData(_ data: Data) -> Data? {
        let value = data.withUnsafeBytes { $0.loadUnaligned(as: AVAmbientViewingEnvironment.self) }
        func scaled(_ q: AVRational, _ factor: Double) -> Double? {
            guard q.den > 0, q.num >= 0 else { return nil }
            return (Double(q.num) * factor / Double(q.den)).rounded()
        }
        guard let lux = scaled(value.ambient_illuminance, 10_000), lux > 0, lux <= Double(UInt32.max),
              let x = scaled(value.ambient_light_x, 50_000), x <= 50_000,
              let y = scaled(value.ambient_light_y, 50_000), y <= 50_000 else { return nil }
        var result = Data()
        withUnsafeBytes(of: UInt32(lux).bigEndian) { result.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(x).bigEndian) { result.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(y).bigEndian) { result.append(contentsOf: $0) }
        return result
    }

    /// Some HLG files carry amve only in the opening picture's prefix SEI.
    static func openingHLG(_ description: CMVideoFormatDescription) -> NativeHEVCParameterSets? {
        guard CMFormatDescriptionGetExtension(description, extensionKey: kCMFormatDescriptionExtension_AmbientViewingEnvironment) == nil,
              CMFormatDescriptionGetExtension(description, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
                == kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String,
              let atoms = CMFormatDescriptionGetExtension(description,
                extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? [String: Any],
              let config = atoms["hvcC"] as? Data else { return nil }
        return try? NativeHEVCParameterSets(configuration: config, checksAmbientEnvironment: true)
    }

    static func addingAmbientEnvironment(to description: CMVideoFormatDescription, sets: NativeHEVCParameterSets,
                                         packet: AVPacket) -> CMVideoFormatDescription {
        guard packet.size > 0, let bytes = packet.data,
              let ambient = try? sets.openingAmbientEnvironment(in: .init(start: bytes, count: Int(packet.size))),
              var fields = CMFormatDescriptionGetExtensions(description) as? [CFString: Any] else { return description }
        fields[kCMFormatDescriptionExtension_AmbientViewingEnvironment] = ambient
        let size = CMVideoFormatDescriptionGetDimensions(description)
        var created: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreate(allocator: kCFAllocatorDefault, codecType: CMFormatDescriptionGetMediaSubType(description),
            width: size.width, height: size.height, extensions: fields as CFDictionary, formatDescriptionOut: &created) == noErr,
            let created else { return description }
        return created
    }
}
