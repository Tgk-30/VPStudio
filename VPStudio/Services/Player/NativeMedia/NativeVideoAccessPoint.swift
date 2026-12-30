import Foundation

/// Coded NAL signaling, not proof of standalone decoding or HLS conformance.
/// In particular, FFmpeg's key-packet flag also covers open-GOP HEVC CRA.
enum NativeVideoAccessPoint: String, Equatable, Sendable {
    case idr, cra, other, unknown

    struct Format: Equatable, Sendable {
        enum Codec: Equatable, Sendable { case h264, hevc }
        private let codec: Codec
        private let lengthBytes: Int
        private let requiresDolbyVisionRPU: Bool

        /// Read only the length-prefix layout. The muxer/decoder separately
        /// validates parameter sets; these bytes are not a complete codec proof.
        init?(codec: Codec, configuration: UnsafeRawBufferPointer, requiresDolbyVisionRPU: Bool = false) {
            let index = codec == .h264 ? 4 : 21
            guard configuration.count >= (codec == .h264 ? 7 : 23), configuration[0] == 1 else { return nil }
            let width = Int(configuration[index] & 3) + 1
            guard [1, 2, 4].contains(width), !requiresDolbyVisionRPU || codec == .hevc else { return nil }
            self.codec = codec
            self.lengthBytes = width
            self.requiresDolbyVisionRPU = requiresDolbyVisionRPU
        }

        /// Inspect bounded headers in-place, without copying coded payloads.
        /// A malformed tail invalidates an earlier IDR; never stop at its flag.
        func classify(_ packet: UnsafeRawBufferPointer) -> NativeVideoAccessPoint {
            guard !packet.isEmpty, packet.count <= 64 * 1_024 * 1_024 else { return .unknown }
            var offset = 0, units = 0, rpuCount = 0
            var result: NativeVideoAccessPoint?, firstVCLType: Int?
            while offset < packet.count {
                guard units < 1_024, lengthBytes <= packet.count - offset else { return .unknown }
                var length = 0
                for index in 0..<lengthBytes { length = (length << 8) | Int(packet[offset + index]) }
                offset += lengthBytes
                let minimumUnitBytes = codec == .h264 ? 2 : 3
                guard length >= minimumUnitBytes, length <= packet.count - offset,
                      packet[offset] & 0x80 == 0 else { return .unknown }
                let type: Int
                let kind: NativeVideoAccessPoint?
                switch codec {
                case .h264:
                    type = Int(packet[offset] & 31)
                    guard (1...13).contains(type) else { return .unknown }
                    if type == 5 {
                        guard packet[offset] & 0x60 != 0 else { return .unknown }
                        kind = .idr
                    } else if (1...4).contains(type) { kind = .other }
                    else { kind = nil }
                case .hevc:
                    guard packet[offset + 1] & 7 != 0 else { return .unknown }
                    let layer = Int(packet[offset] & 1) * 32 + Int(packet[offset + 1] >> 3)
                    guard layer == 0 else { return .unknown }
                    type = Int((packet[offset] >> 1) & 63)
                    if (16...23).contains(type), packet[offset + 1] & 7 != 1 { return .unknown }
                    if type == 19 || type == 20 { kind = .idr }
                    else if type == 21 { kind = .cra }
                    else if type < 22 { kind = .other }
                    else if type < 32 { return .unknown }
                    else if type <= 40 { kind = nil }
                    else if type == 62, requiresDolbyVisionRPU, length >= 9, packet[offset + 2] == 0x19 {
                        // A checked single-layer RPU is metadata, not a second
                        // coded picture or an enhancement layer.
                        rpuCount += 1
                        kind = nil
                    }
                    else { return .unknown }
                }
                if let kind {
                    if let result, result != kind { return .unknown }
                    if kind == .idr || kind == .cra, let firstVCLType, firstVCLType != type { return .unknown }
                    result = kind
                    firstVCLType = firstVCLType ?? type
                }
                offset += length
                units += 1
            }
            guard !requiresDolbyVisionRPU || rpuCount == 1 else { return .unknown }
            return result ?? .unknown
        }
    }
}
