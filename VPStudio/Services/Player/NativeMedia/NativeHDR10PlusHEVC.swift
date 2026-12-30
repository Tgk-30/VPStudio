import Foundation
import Libavcodec
import Libavutil

/// HDR10+ is carried in the coded picture's T.35 prefix SEI. A release
/// label or FFmpeg side-data structure alone does not prove those bytes.
enum NativeHDR10PlusHEVC {
    static func supports(_ parameters: AVCodecParameters) -> Bool {
        parameters.codec_id == AV_CODEC_ID_HEVC && parameters.profile == FF_PROFILE_HEVC_MAIN_10
            && parameters.format == AV_PIX_FMT_YUV420P10LE.rawValue && parameters.color_range == AVCOL_RANGE_MPEG
            && parameters.color_trc == AVCOL_TRC_SMPTE2084 && parameters.color_primaries == AVCOL_PRI_BT2020
            && parameters.color_space == AVCOL_SPC_BT2020_NCL
    }

    static func containsMetadata(in packet: UnsafeRawBufferPointer, payload: Range<Int>) throws -> Bool {
        try registeredData(in: packet, payload: payload) != nil
    }

    /// The exact registered payload, without emulation-prevention bytes.
    /// A decoded picture no longer has its original in-band SEI.
    static func registeredData(in packet: UnsafeRawBufferPointer, payload: Range<Int>) throws -> Data? {
        typealias Failure = NativeHEVCParameterSets.Failure
        guard (2...1_048_576).contains(payload.count) else { throw Failure.invalidPacket }
        var rbsp: [UInt8] = [], zeros = 0
        var bytes = packet[payload].dropFirst(2).makeIterator()
        while let byte = bytes.next() {
            if zeros == 2 && byte <= 3 {
                guard byte == 3, let escaped = bytes.next(), escaped <= 3 else { throw Failure.invalidPacket }
                rbsp.append(escaped); zeros = escaped == 0 ? 1 : 0
            } else {
                rbsp.append(byte); zeros = byte == 0 ? zeros + 1 : 0
            }
        }
        var offset = 0, found: Data?
        func extendedValue() throws -> Int {
            var value = 0
            while offset < rbsp.count {
                let byte = rbsp[offset]; offset += 1
                value += Int(byte)
                if byte != 255 { return value }
            }
            throw Failure.invalidPacket
        }
        let registration: [UInt8] = [0xb5, 0x00, 0x3c, 0x00, 0x01, 0x04]
        while offset < rbsp.count {
            if rbsp[offset] == 0x80, rbsp[(offset + 1)...].allSatisfy({ $0 == 0 }) { return found }
            let type = try extendedValue(), length = try extendedValue()
            guard length <= rbsp.count - offset else { throw Failure.invalidPacket }
            if type == 4, length >= registration.count,
               rbsp[offset..<(offset + registration.count)].elementsEqual(registration) {
                let payloadLength = length - registration.count
                guard found == nil, (1...907).contains(payloadLength),
                      let metadata = av_dynamic_hdr_plus_alloc(nil) else { throw Failure.invalidPacket }
                defer { av_free(metadata) }
                let status = rbsp.withUnsafeBufferPointer { buffer in
                    av_dynamic_hdr_plus_from_t35(metadata, buffer.baseAddress!.advanced(by: offset + registration.count), payloadLength)
                }
                guard status >= 0, metadata.pointee.application_version == 1 else { throw Failure.invalidPacket }
                found = Data(rbsp[offset..<(offset + length)])
            }
            offset += length
        }
        throw Failure.invalidPacket
    }
}
