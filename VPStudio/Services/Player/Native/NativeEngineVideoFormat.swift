import CoreMedia
import Foundation
import Libavcodec
import Libavformat
import Libavutil

/// Builds the CoreMedia description the system video renderer needs for a
/// compressed H.264 or HEVC track, including every calibration signal the
/// source carries: colour primaries, transfer, matrix, range, chroma siting,
/// pixel aspect, HDR10 static metadata and Dolby Vision configuration.
///
/// Returns `nil` for anything the compressed path can't represent faithfully
/// (Annex-B parameter sets, other codecs, Dolby Vision dual layer with an
/// enhancement layer the system can't decode). Those use the decode path.
enum NativeEngineVideoFormat {
    struct Colour: Equatable, Sendable {
        var primaries: CFString?
        var transfer: CFString?
        var matrix: CFString?
        var fullRange: Bool
        var chromaLocation: CFString?
    }

    struct DolbyVision: Equatable, Sendable {
        let profile: UInt8
        let level: UInt8
        let rpuPresent: Bool
        let enhancementLayerPresent: Bool
        let baseLayerPresent: Bool
        let compatibilityID: UInt8
        let versionMajor: UInt8
        let versionMinor: UInt8

        /// The ISO/IEC 14496-15 record (dvcC for profiles ≤ 7, dvvC above).
        var configurationRecord: Data {
            var bytes = [UInt8](repeating: 0, count: 24)
            bytes[0] = versionMajor
            bytes[1] = versionMinor
            bytes[2] = (profile << 1) | (level >> 5)
            bytes[3] = ((level & 0x1F) << 3) | (rpuPresent ? 0x04 : 0) | (enhancementLayerPresent ? 0x02 : 0)
                | (baseLayerPresent ? 0x01 : 0)
            bytes[4] = compatibilityID << 4
            return Data(bytes)
        }

        var atomName: String { profile > 7 ? "dvvC" : "dvcC" }

        /// Profile 5 has no backward-compatible base layer: it must be
        /// presented as Dolby Vision or not at all. Profile 7 carries a second
        /// (enhancement) layer the system can't decode; its base layer is a
        /// normal HDR10 stream, so it's described without Dolby Vision.
        var keepsDolbyVision: Bool { profile != 7 }

        var requiresSystemRenderer: Bool {
            profile == 5 || (profile == 8 && compatibilityID != 1)
        }
    }

    enum Failure: LocalizedError, Equatable {
        case unsupported(String), systemHDRRequired

        var errorDescription: String? {
            switch self {
            case .systemHDRRequired: "This HDR version needs system playback. Try another copy of the video."
            case .unsupported: "The system can’t display this video format. Try another copy."
            }
        }
    }

    /// Describes a compressed track, or nil when it needs the decode path.
    static func compressedDescription(for stream: UnsafeMutablePointer<AVStream>, isoAmbient: Data? = nil) throws -> CMVideoFormatDescription? {
        guard let parameters = stream.pointee.codecpar else { return nil }
        let codec = parameters.pointee.codec_id
        let vision = dolbyVision(stream)
        if let vision, vision.requiresSystemRenderer {
            guard codec == AV_CODEC_ID_HEVC, vision.rpuPresent, vision.baseLayerPresent,
                  !vision.enhancementLayerPresent else { throw Failure.systemHDRRequired }
        }
        let width = parameters.pointee.width, height = parameters.pointee.height
        guard width > 0, height > 0, width <= 16_384, height <= 16_384 else { return nil }
        // Interlaced pictures need deinterlacing, which the system renderer doesn't do.
        guard !isInterlaced(parameters.pointee) else { return nil }
        guard let extradata = parameters.pointee.extradata, parameters.pointee.extradata_size > 4 else { return nil }
        let config = Data(bytes: extradata, count: Int(parameters.pointee.extradata_size))
        // ISO configuration records start with version 1. Annex-B starts with a
        // start code (0x00 0x00 …) and isn't valid in avcC/hvcC.
        guard config.first == 1 else { return nil }

        var codecType: CMVideoCodecType
        var atoms: [String: Any] = [:]
        switch codec {
        case AV_CODEC_ID_H264:
            codecType = kCMVideoCodecType_H264
            atoms["avcC"] = config
        case AV_CODEC_ID_HEVC:
            codecType = kCMVideoCodecType_HEVC
            atoms["hvcC"] = config
            if let vision, vision.keepsDolbyVision {
                atoms[vision.atomName] = vision.configurationRecord
                if vision.profile == 5 { codecType = kCMVideoCodecType_DolbyVisionHEVC }
            }
        default:
            return nil
        }

        var extensions: [CFString: Any] = [kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms: atoms]
        if let depth = av_pix_fmt_desc_get(AVPixelFormat(rawValue: parameters.pointee.format))?.pointee.comp.0.depth,
           depth > 0 {
            extensions[kCMFormatDescriptionExtension_BitsPerComponent] = depth
        }
        if let isoAmbient, NativeHEVCParameterSets.isValidAmbientEnvironment(isoAmbient) {
            extensions[kCMFormatDescriptionExtension_AmbientViewingEnvironment] = isoAmbient
        } else if codec == AV_CODEC_ID_HEVC,
                  let ambient = try? NativeHEVCParameterSets(configuration: config, checksAmbientEnvironment: true).ambientEnvironment {
            extensions[kCMFormatDescriptionExtension_AmbientViewingEnvironment] = ambient
        }
        let colour = colour(parameters.pointee)
        if let value = colour.primaries { extensions[kCMFormatDescriptionExtension_ColorPrimaries] = value }
        if let value = colour.transfer { extensions[kCMFormatDescriptionExtension_TransferFunction] = value }
        if let value = colour.matrix { extensions[kCMFormatDescriptionExtension_YCbCrMatrix] = value }
        if let value = colour.chromaLocation {
            extensions[kCMFormatDescriptionExtension_ChromaLocationTopField] = value
            extensions[kCMFormatDescriptionExtension_ChromaLocationBottomField] = value
        }
        extensions[kCMFormatDescriptionExtension_FullRangeVideo] = colour.fullRange
        if let aspect = pixelAspect(stream) {
            extensions[kCMFormatDescriptionExtension_PixelAspectRatio] = [
                kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing: aspect.horizontal,
                kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing: aspect.vertical,
            ]
        }
        if let hdr = try? NativeVideoHDRMetadata(stream: stream) {
            if let mastering = hdr.mastering.flatMap(masteringDisplayColourVolume) {
                extensions[kCMFormatDescriptionExtension_MasteringDisplayColorVolume] = mastering
            }
            if let light = hdr.light.flatMap(contentLightLevel) {
                extensions[kCMFormatDescriptionExtension_ContentLightLevelInfo] = light
            }
        }

        var description: CMVideoFormatDescription?
        let status = CMVideoFormatDescriptionCreate(allocator: kCFAllocatorDefault, codecType: codecType,
                                                    width: width, height: height,
                                                    extensions: extensions as CFDictionary,
                                                    formatDescriptionOut: &description)
        guard status == noErr, let description else {
            throw Failure.unsupported("format description \(status)")
        }
        return description
    }

    // MARK: Colour

    /// Maps FFmpeg's colour signalling to CoreMedia. Unspecified values are
    /// inferred the way broadcast decoders do: HD and larger is BT.709; SD
    /// is BT.601 with 625-line (EBU) or 525-line (SMPTE C) primaries.
    static func colour(_ parameters: AVCodecParameters) -> Colour {
        let height = Int(parameters.height)
        let isSD = height > 0 && height <= 576
        let pal = height == 576 || height == 288
        let hdr = parameters.color_trc == AVCOL_TRC_SMPTE2084 || parameters.color_trc == AVCOL_TRC_ARIB_STD_B67

        let primaries: CFString?
        switch parameters.color_primaries {
        case AVCOL_PRI_BT709: primaries = kCMFormatDescriptionColorPrimaries_ITU_R_709_2
        case AVCOL_PRI_BT470BG: primaries = kCMFormatDescriptionColorPrimaries_EBU_3213
        case AVCOL_PRI_SMPTE170M, AVCOL_PRI_SMPTE240M: primaries = kCMFormatDescriptionColorPrimaries_SMPTE_C
        case AVCOL_PRI_BT2020: primaries = kCMFormatDescriptionColorPrimaries_ITU_R_2020
        case AVCOL_PRI_SMPTE432: primaries = kCMFormatDescriptionColorPrimaries_P3_D65
        case AVCOL_PRI_SMPTE431: primaries = kCMFormatDescriptionColorPrimaries_DCI_P3
        default:
            primaries = hdr ? kCMFormatDescriptionColorPrimaries_ITU_R_2020
                : isSD ? (pal ? kCMFormatDescriptionColorPrimaries_EBU_3213 : kCMFormatDescriptionColorPrimaries_SMPTE_C)
                : kCMFormatDescriptionColorPrimaries_ITU_R_709_2
        }

        let transfer: CFString?
        switch parameters.color_trc {
        case AVCOL_TRC_BT709, AVCOL_TRC_SMPTE170M, AVCOL_TRC_BT2020_10, AVCOL_TRC_BT2020_12, AVCOL_TRC_GAMMA28, AVCOL_TRC_GAMMA22:
            // The SDR camera curves are display-equivalent; CoreMedia names them 709.
            transfer = parameters.color_trc == AVCOL_TRC_BT2020_10 || parameters.color_trc == AVCOL_TRC_BT2020_12
                ? kCMFormatDescriptionTransferFunction_ITU_R_2020 : kCMFormatDescriptionTransferFunction_ITU_R_709_2
        case AVCOL_TRC_SMPTE2084: transfer = kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ
        case AVCOL_TRC_ARIB_STD_B67: transfer = kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG
        case AVCOL_TRC_IEC61966_2_1: transfer = kCMFormatDescriptionTransferFunction_sRGB
        case AVCOL_TRC_LINEAR: transfer = kCMFormatDescriptionTransferFunction_Linear
        case AVCOL_TRC_SMPTE240M: transfer = kCMFormatDescriptionTransferFunction_SMPTE_240M_1995
        default: transfer = kCMFormatDescriptionTransferFunction_ITU_R_709_2
        }

        let matrix: CFString?
        switch parameters.color_space {
        case AVCOL_SPC_BT709: matrix = kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2
        case AVCOL_SPC_BT470BG, AVCOL_SPC_SMPTE170M: matrix = kCMFormatDescriptionYCbCrMatrix_ITU_R_601_4
        case AVCOL_SPC_BT2020_NCL, AVCOL_SPC_BT2020_CL: matrix = kCMFormatDescriptionYCbCrMatrix_ITU_R_2020
        case AVCOL_SPC_SMPTE240M: matrix = kCMFormatDescriptionYCbCrMatrix_SMPTE_240M_1995
        default:
            matrix = primaries == kCMFormatDescriptionColorPrimaries_ITU_R_2020 ? kCMFormatDescriptionYCbCrMatrix_ITU_R_2020
                : isSD ? kCMFormatDescriptionYCbCrMatrix_ITU_R_601_4 : kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2
        }

        let chroma: CFString?
        switch parameters.chroma_location {
        case AVCHROMA_LOC_LEFT: chroma = kCMFormatDescriptionChromaLocation_Left
        case AVCHROMA_LOC_CENTER: chroma = kCMFormatDescriptionChromaLocation_Center
        case AVCHROMA_LOC_TOPLEFT: chroma = kCMFormatDescriptionChromaLocation_TopLeft
        case AVCHROMA_LOC_TOP: chroma = kCMFormatDescriptionChromaLocation_Top
        case AVCHROMA_LOC_BOTTOMLEFT: chroma = kCMFormatDescriptionChromaLocation_BottomLeft
        case AVCHROMA_LOC_BOTTOM: chroma = kCMFormatDescriptionChromaLocation_Bottom
        default: chroma = nil
        }

        return Colour(primaries: primaries, transfer: transfer, matrix: matrix,
                      fullRange: parameters.color_range == AVCOL_RANGE_JPEG, chromaLocation: chroma)
    }

    static func isInterlaced(_ parameters: AVCodecParameters) -> Bool {
        [AV_FIELD_TT, AV_FIELD_BB, AV_FIELD_TB, AV_FIELD_BT].contains(parameters.field_order)
            || keepsBothFieldsInAPacket(parameters)
    }

    /// H.264 that stores each field as a picture, both in one packet, in a
    /// container that doesn't say so. FFmpeg's parser stops at a packet's first
    /// slice, a lone top field, and leaves the order unknown. Any whole frame
    /// it had seen would have given one, so a sequence that allows fields and
    /// has no known order is made of fields.
    private static func keepsBothFieldsInAPacket(_ parameters: AVCodecParameters) -> Bool {
        guard parameters.codec_id == AV_CODEC_ID_H264, parameters.field_order == AV_FIELD_UNKNOWN,
              let extradata = parameters.extradata, parameters.extradata_size > 8 else { return false }
        return h264AllowsFields(configuration: Data(bytes: extradata, count: Int(parameters.extradata_size)))
    }

    /// `frame_mbs_only_flag == 0` in an avcC record's first sequence
    /// parameter set; false for anything that can't be read to there.
    static func h264AllowsFields(configuration: Data) -> Bool {
        let record = [UInt8](configuration)
        guard record.count > 8, record[0] == 1, record[5] & 31 > 0 else { return false }
        let end = 8 + (Int(record[6]) << 8 | Int(record[7]))
        guard end > 12, record.count >= end, record[8] & 31 == 7 else { return false }
        var bytes: [UInt8] = [], zeros = 0
        for byte in record[9..<end] {
            // The third byte of 0 0 3 only keeps start codes out.
            if zeros >= 2, byte == 3 { zeros = 0; continue }
            zeros = byte == 0 ? zeros + 1 : 0
            bytes.append(byte)
        }
        var place = 0, failed = false
        func bit() -> Int {
            guard place < bytes.count * 8 else { failed = true; return 1 }
            defer { place += 1 }
            return Int(bytes[place / 8] >> (7 - place % 8)) & 1
        }
        /// Exp-Golomb. A signed value's size is all a list needs, and its sign is worked out there.
        func number() -> Int {
            var length = 0
            while bit() == 0, length < 32 { length += 1 }
            return (0..<length).reduce(1) { value, _ in value << 1 | bit() } - 1
        }
        place = 24 // profile, constraints, level
        _ = number()
        if [100, 110, 122, 244, 44, 83, 86, 118, 128, 138, 139, 134, 135].contains(bytes[0]) {
            let chroma = number()
            if chroma == 3 { _ = bit() }
            _ = number(); _ = number(); _ = bit()
            if bit() == 1 {
                for list in 0..<(chroma == 3 ? 12 : 8) where bit() == 1 {
                    var last = 8, next = 8
                    for _ in 0..<(list < 6 ? 16 : 64) where next != 0 {
                        let value = number()
                        next = (last + (value % 2 == 1 ? (value + 1) / 2 : -value / 2) + 256) % 256
                        if next != 0 { last = next }
                    }
                }
            }
        }
        _ = number() // frame numbers
        switch number() { // picture order
        case 0: _ = number()
        case 1:
            _ = bit(); _ = number(); _ = number()
            for _ in 0..<min(number(), 255) { _ = number() }
        default: break
        }
        _ = number(); _ = bit() // reference frames, gaps
        _ = number(); _ = number() // width, height
        return bit() == 0 && !failed
    }

    // MARK: Geometry

    /// Clockwise degrees (0, 90, 180 or 270) to turn the picture for display,
    /// from the stream's display matrix (phone recordings carry one).
    static func rotation(_ stream: UnsafeMutablePointer<AVStream>) -> Int {
        guard let parameters = stream.pointee.codecpar,
              let side = av_packet_side_data_get(parameters.pointee.coded_side_data,
                                                 parameters.pointee.nb_coded_side_data, AV_PKT_DATA_DISPLAYMATRIX),
              side.pointee.size >= 36, let bytes = side.pointee.data else { return 0 }
        let matrix = UnsafeRawPointer(bytes).assumingMemoryBound(to: Int32.self)
        return clockwiseRotation(matrix: (0..<9).map { matrix[$0] })
    }

    /// How the container says the picture packs two eye views (Matroska
    /// StereoMode, MP4 st3d), when it is a layout VPStudio can present.
    /// Frame-sequential, checkerboard and interleaved-line 3D are not.
    static func stereo(_ stream: UnsafeMutablePointer<AVStream>) -> NativeStereoLayout? {
        guard let parameters = stream.pointee.codecpar,
              let side = av_packet_side_data_get(parameters.pointee.coded_side_data,
                                                 parameters.pointee.nb_coded_side_data, AV_PKT_DATA_STEREO3D),
              side.pointee.size >= MemoryLayout<AVStereo3D>.size, let bytes = side.pointee.data else { return nil }
        let info = UnsafeRawPointer(bytes).assumingMemoryBound(to: AVStereo3D.self).pointee
        return NativeStereoLayout(type: info.type.rawValue, flags: info.flags)
    }

    /// FFmpeg's av_display_rotation_get gives the counterclockwise angle; display
    /// needs the clockwise turn, snapped to a quarter turn.
    static func clockwiseRotation(matrix m: [Int32]) -> Int {
        guard m.count >= 5 else { return 0 }
        let scale0 = hypot(Double(m[0]), Double(m[3])), scale1 = hypot(Double(m[1]), Double(m[4]))
        guard scale0 > 0, scale1 > 0 else { return 0 }
        let counterclockwise = -atan2(Double(m[1]) / scale1, Double(m[0]) / scale0) * 180 / .pi
        let quarter = Int((-counterclockwise / 90).rounded()) * 90
        return ((quarter % 360) + 360) % 360
    }

    static func pixelAspect(_ stream: UnsafeMutablePointer<AVStream>) -> (horizontal: Int32, vertical: Int32)? {
        var ratio = stream.pointee.sample_aspect_ratio
        if ratio.num <= 0 || ratio.den <= 0 { ratio = stream.pointee.codecpar.pointee.sample_aspect_ratio }
        guard ratio.num > 0, ratio.den > 0, ratio.num != ratio.den else { return nil }
        var num: Int32 = 0, den: Int32 = 0
        av_reduce(&num, &den, Int64(ratio.num), Int64(ratio.den), 65_535)
        guard num > 0, den > 0 else { return nil }
        return (num, den)
    }

    // MARK: HDR

    /// SMPTE ST 2086 as carried in an 'mdcv' box: G, B, R primaries then the
    /// white point (units of 0.00002), then max and min luminance (0.0001 cd/m²),
    /// all big-endian. FFmpeg stores the primaries in R, G, B order.
    static func masteringDisplayColourVolume(_ data: Data) -> Data? {
        guard data.count == MemoryLayout<AVMasteringDisplayMetadata>.size else { return nil }
        let value = data.withUnsafeBytes { $0.loadUnaligned(as: AVMasteringDisplayMetadata.self) }
        guard value.has_primaries == 1, value.has_luminance == 1 else { return nil }
        func scaled(_ rational: AVRational, _ factor: Double, max: Double) -> Double? {
            guard rational.den > 0, rational.num >= 0 else { return nil }
            let result = (Double(rational.num) / Double(rational.den) * factor).rounded()
            return result.isFinite && result <= max ? result : nil
        }
        let order = [value.display_primaries.1, value.display_primaries.2, value.display_primaries.0]
        var out = Data()
        func append16(_ v: Double) { var be = UInt16(v).bigEndian; withUnsafeBytes(of: &be) { out.append(contentsOf: $0) } }
        func append32(_ v: Double) { var be = UInt32(v).bigEndian; withUnsafeBytes(of: &be) { out.append(contentsOf: $0) } }
        for primary in order {
            guard let x = scaled(primary.0, 50_000, max: 50_000), let y = scaled(primary.1, 50_000, max: 50_000) else { return nil }
            append16(x); append16(y)
        }
        guard let wx = scaled(value.white_point.0, 50_000, max: 50_000),
              let wy = scaled(value.white_point.1, 50_000, max: 50_000),
              let maxL = scaled(value.max_luminance, 10_000, max: Double(UInt32.max)),
              let minL = scaled(value.min_luminance, 10_000, max: Double(UInt32.max)),
              maxL > minL else { return nil }
        append16(wx); append16(wy); append32(maxL); append32(minL)
        return out
    }

    /// CEA-861.3 content light level: MaxCLL then MaxFALL, big-endian.
    static func contentLightLevel(_ data: Data) -> Data? {
        guard data.count == MemoryLayout<AVContentLightMetadata>.size else { return nil }
        let value = data.withUnsafeBytes { $0.loadUnaligned(as: AVContentLightMetadata.self) }
        guard value.MaxCLL <= 65_535, value.MaxFALL <= 65_535, value.MaxCLL > 0 || value.MaxFALL > 0 else { return nil }
        var cll = UInt16(value.MaxCLL).bigEndian, fall = UInt16(value.MaxFALL).bigEndian
        var out = Data()
        withUnsafeBytes(of: &cll) { out.append(contentsOf: $0) }
        withUnsafeBytes(of: &fall) { out.append(contentsOf: $0) }
        return out
    }

    // MARK: Dolby Vision

    static func dolbyVision(_ stream: UnsafeMutablePointer<AVStream>) -> DolbyVision? {
        guard let parameters = stream.pointee.codecpar else { return nil }
        var record: AVDOVIDecoderConfigurationRecord?
        let count = Int(parameters.pointee.nb_coded_side_data)
        if count > 0, count <= 64, let side = parameters.pointee.coded_side_data {
            for index in 0..<count where side[index].type == AV_PKT_DATA_DOVI_CONF {
                if side[index].size >= MemoryLayout<AVDOVIDecoderConfigurationRecord>.size, let bytes = side[index].data {
                    record = UnsafeRawPointer(bytes).loadUnaligned(as: AVDOVIDecoderConfigurationRecord.self)
                }
            }
        }
        if record == nil {
            var size = 0
            if let bytes = av_stream_get_side_data(stream, AV_PKT_DATA_DOVI_CONF, &size),
               size >= MemoryLayout<AVDOVIDecoderConfigurationRecord>.size {
                record = UnsafeRawPointer(bytes).loadUnaligned(as: AVDOVIDecoderConfigurationRecord.self)
            }
        }
        guard let record, record.dv_profile <= 10 else { return nil }
        return DolbyVision(profile: record.dv_profile, level: record.dv_level, rpuPresent: record.rpu_present_flag != 0,
                           enhancementLayerPresent: record.el_present_flag != 0, baseLayerPresent: record.bl_present_flag != 0,
                           compatibilityID: record.dv_bl_signal_compatibility_id,
                           versionMajor: record.dv_version_major, versionMinor: record.dv_version_minor)
    }
}

/// An explicit container declaration. No declaration is represented by nil,
/// not by mono: only an untagged video should inherit a release-name hint.
struct NativeStereoLayout: Equatable, Sendable {
    enum Packing: Equatable, Sendable { case mono, sideBySide, overUnder }
    let packing: Packing
    /// The right eye's view comes first (left/top half).
    let rightEyeFirst: Bool
    /// Known from decoded view dimensions; overrides half-frame filename hints.
    var fullResolutionPerEye = false

    var mode: VPPlayerEngine.StereoMode {
        switch packing {
        case .mono: .mono
        case .sideBySide: .sideBySide
        case .overUnder: .overUnder
        }
    }

    init(packing: Packing, rightEyeFirst: Bool = false, fullResolutionPerEye: Bool = false) {
        self.fullResolutionPerEye = fullResolutionPerEye
        self.packing = packing
        self.rightEyeFirst = rightEyeFirst
    }

    /// From FFmpeg's AVStereo3DType raw value and flags.
    init?(type: UInt32, flags: Int32) {
        switch type {
        case AV_STEREO3D_2D.rawValue: packing = .mono
        case AV_STEREO3D_SIDEBYSIDE.rawValue: packing = .sideBySide
        case AV_STEREO3D_TOPBOTTOM.rawValue: packing = .overUnder
        default: return nil
        }
        rightEyeFirst = flags & 1 != 0  // AV_STEREO3D_FLAG_INVERT
    }
}
