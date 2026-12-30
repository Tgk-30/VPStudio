import Foundation
import Libavcodec
import Libavformat
import Libavutil

/// Single-layer Dolby Vision with an HDR10 or HLG base layer. Never discard
/// an enhancement layer or relabel the base as a different transfer function.
struct NativeDolbyVisionProfile8: Sendable, Equatable {
    enum Failure: Error { case unsupportedConfiguration }
    enum Compatibility: UInt8, Sendable {
        case hdr10 = 1, hlg = 4

        var videoRange: String { self == .hlg ? "HLG" : "PQ" }
        var brand: String { self == .hlg ? "db4h" : "db1p" }
        var transfer: AVColorTransferCharacteristic { self == .hlg ? AVCOL_TRC_ARIB_STD_B67 : AVCOL_TRC_SMPTE2084 }
    }

    let level: UInt8
    let compatibility: Compatibility
    var supplementalCodec: String {
        String(format: "dvh1.08.%02d", Int(level)) + "/" + compatibility.brand
    }

    private init(major: UInt8, minor: UInt8, profile: UInt8, level: UInt8,
                 rpu: UInt8, enhancement: UInt8, base: UInt8, compatibility: UInt8) throws {
        guard major == 1, minor == 0, profile == 8, (1...13).contains(level),
              rpu == 1, enhancement == 0, base == 1,
              let compatibleBase = Compatibility(rawValue: compatibility) else {
            throw Failure.unsupportedConfiguration
        }
        self.level = level
        self.compatibility = compatibleBase
    }

    init(boxPayload: Data) throws {
        let bytes = Array(boxPayload)
        guard bytes.count == 24, bytes[4] & 15 == 0, bytes.dropFirst(5).allSatisfy({ $0 == 0 }) else {
            throw Failure.unsupportedConfiguration
        }
        let profileAndFlags = UInt16(bytes[2]) << 8 | UInt16(bytes[3])
        try self.init(major: bytes[0], minor: bytes[1], profile: UInt8(profileAndFlags >> 9),
                      level: UInt8(profileAndFlags >> 3 & 63), rpu: bytes[3] >> 2 & 1,
                      enhancement: bytes[3] >> 1 & 1, base: bytes[3] & 1, compatibility: bytes[4] >> 4)
    }

    static func read(from stream: UnsafeMutablePointer<AVStream>) throws -> Self? {
        guard let pointer = stream.pointee.codecpar else { throw Failure.unsupportedConfiguration }
        let parameters = pointer.pointee
        let sideCount = Int(parameters.nb_coded_side_data)
        guard (0...64).contains(sideCount),
              sideCount == 0 || parameters.coded_side_data != nil else { throw Failure.unsupportedConfiguration }

        func decode(_ bytes: UnsafeMutablePointer<UInt8>?, count: Int) throws -> Self {
            guard let bytes, count == MemoryLayout<AVDOVIDecoderConfigurationRecord>.size else {
                throw Failure.unsupportedConfiguration
            }
            let config = UnsafeRawPointer(bytes).loadUnaligned(as: AVDOVIDecoderConfigurationRecord.self)
            return try Self(major: config.dv_version_major, minor: config.dv_version_minor, profile: config.dv_profile,
                level: config.dv_level, rpu: config.rpu_present_flag, enhancement: config.el_present_flag,
                base: config.bl_present_flag, compatibility: config.dv_bl_signal_compatibility_id)
        }
        var record: Self?
        for index in 0..<sideCount where parameters.coded_side_data![index].type == AV_PKT_DATA_DOVI_CONF {
            guard record == nil else { throw Failure.unsupportedConfiguration }
            let side = parameters.coded_side_data![index]
            record = try decode(side.data, count: side.size)
        }
        var size = 0
        if let bytes = av_stream_get_side_data(stream, AV_PKT_DATA_DOVI_CONF, &size) {
            let legacy = try decode(bytes, count: size)
            guard record == nil || record == legacy else { throw Failure.unsupportedConfiguration }
            record = legacy
        }
        guard let record else { return nil }
        guard parameters.codec_id == AV_CODEC_ID_HEVC, parameters.profile == FF_PROFILE_HEVC_MAIN_10,
              parameters.format == AV_PIX_FMT_YUV420P10LE.rawValue, parameters.color_range == AVCOL_RANGE_MPEG,
              parameters.color_trc == record.compatibility.transfer, parameters.color_primaries == AVCOL_PRI_BT2020,
              parameters.color_space == AVCOL_SPC_BT2020_NCL else { throw Failure.unsupportedConfiguration }
        return record
    }
}
