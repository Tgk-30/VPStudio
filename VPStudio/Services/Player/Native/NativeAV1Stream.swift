import Foundation
import Libavutil

/// Reads the few AV1 fields VideoToolbox needs told and dav1d finds by itself:
/// the sequence header (profile, depth, layers, colour, range) and the HDR
/// metadata units. Section numbers are the AV1 bitstream specification's.
/// Picture data is never read.
enum NativeAV1Stream {
    static let sequenceHeaderType: UInt8 = 1
    static let metadataType: UInt8 = 5

    struct Unit {
        let type: UInt8
        /// The whole unit with its header, as `av1C` stores it.
        let bytes: Range<Int>
        let payload: Range<Int>
    }

    /// The units of one packet (5.3.1), or nil when the packet isn't well formed.
    static func units(in data: UnsafeRawBufferPointer) -> [Unit]? {
        var units: [Unit] = [], cursor = 0
        while cursor < data.count {
            let start = cursor, header = data[cursor]
            guard header & 0x80 == 0 else { return nil }
            cursor += header & 4 != 0 ? 2 : 1
            var size = data.count - cursor
            if header & 2 != 0 {
                guard let value = leb128(data, &cursor) else { return nil }
                size = value
            }
            guard size >= 0, size <= data.count - cursor else { return nil }
            units.append(.init(type: header >> 3 & 15, bytes: start..<cursor + size, payload: cursor..<cursor + size))
            cursor += size
        }
        return units
    }

    private static func leb128(_ data: UnsafeRawBufferPointer, _ cursor: inout Int) -> Int? {
        var value = 0
        for index in 0..<8 {
            guard cursor < data.count else { return nil }
            let byte = data[cursor]
            cursor += 1
            value |= Int(byte & 0x7f) << (index * 7)
            if byte & 0x80 == 0 { return value <= Int(UInt32.max) ? value : nil }
        }
        return nil
    }

    // MARK: Sequence header

    struct SequenceHeader: Equatable, Sendable {
        var profile = 0, level = 0
        var highTier = false
        /// `initial_display_delay_minus_1` of the first operating point.
        var displayDelay: Int?
        /// Spatial layers the operating points use; 1 for an ordinary film.
        var spatialLayers = 1
        var width = 0, height = 0
        var bitDepth = 8
        var isMonochrome = false
        var subsamplingX = true, subsamplingY = true
        /// 0 unknown, 1 left, 2 top left.
        var chromaPosition = 0
        /// ISO/IEC 23091-2 code points; 2 is "unspecified".
        var primaries = 2, transfer = 2, matrix = 2
        var fullRange = false

        /// Parses a sequence header's payload (5.5).
        init?(_ payload: UnsafeRawBufferPointer) {
            var bits = Bits(payload)
            profile = bits.read(3)
            guard profile <= 2 else { return nil }
            _ = bits.read(1) // still_picture
            let reduced = bits.flag()
            if reduced {
                level = bits.read(5)
            } else {
                var decoderModel = false, delayLength = 0
                if bits.flag() { // timing_info
                    _ = bits.read(32); _ = bits.read(32)
                    if bits.flag() { bits.skipUVLC() }
                    decoderModel = bits.flag()
                    if decoderModel {
                        delayLength = bits.read(5) + 1
                        _ = bits.read(32); _ = bits.read(10)
                    }
                }
                let displayDelays = bits.flag()
                let points = bits.read(5) + 1
                for index in 0..<points {
                    let layers = bits.read(12)
                    spatialLayers = max(spatialLayers, (layers >> 8).nonzeroBitCount)
                    let pointLevel = bits.read(5), pointTier = pointLevel > 7 && bits.flag()
                    if index == 0 { level = pointLevel; highTier = pointTier }
                    if decoderModel, bits.flag() { _ = bits.read(delayLength); _ = bits.read(delayLength); _ = bits.read(1) }
                    if displayDelays, bits.flag() {
                        let delay = bits.read(4)
                        if index == 0 { displayDelay = delay }
                    }
                }
            }
            let widthBits = bits.read(4) + 1, heightBits = bits.read(4) + 1
            width = bits.read(widthBits) + 1
            height = bits.read(heightBits) + 1
            if !reduced, bits.flag() { _ = bits.read(7) } // frame ids
            _ = bits.read(3) // superblock size, filter intra, intra edge
            if !reduced {
                _ = bits.read(4) // interintra, masked compound, warped motion, dual filter
                let orderHint = bits.flag()
                if orderHint { _ = bits.read(2) }
                // Screen content tools: chosen per frame, or a fixed value.
                let screenContent = bits.flag() ? 2 : bits.read(1)
                if screenContent > 0, !bits.flag() { _ = bits.read(1) }
                if orderHint { _ = bits.read(3) }
            }
            _ = bits.read(3) // superres, cdef, restoration
            readColour(&bits)
            _ = bits.read(1) // film_grain_params_present
            guard !bits.overran else { return nil }
        }

        /// `color_config` (5.5.2).
        private mutating func readColour(_ bits: inout Bits) {
            let high = bits.flag()
            let twelve = profile == 2 && high && bits.flag()
            bitDepth = twelve ? 12 : high ? 10 : 8
            isMonochrome = profile != 1 && bits.flag()
            if bits.flag() { primaries = bits.read(8); transfer = bits.read(8); matrix = bits.read(8) }
            if isMonochrome { fullRange = bits.flag(); return }
            if primaries == 1, transfer == 13, matrix == 0 { // sRGB
                fullRange = true
                subsamplingX = false; subsamplingY = false
            } else {
                fullRange = bits.flag()
                switch profile {
                case 0: break
                case 1: subsamplingX = false; subsamplingY = false
                default:
                    if bitDepth == 12 {
                        subsamplingX = bits.flag()
                        subsamplingY = subsamplingX && bits.flag()
                    } else { subsamplingY = false }
                }
                if subsamplingX, subsamplingY { chromaPosition = bits.read(2) }
            }
            _ = bits.read(1) // separate_uv_delta_q
        }

        /// The four bytes an `av1C` record starts with (AV1 in ISOBMFF, 2.3.3).
        /// The last says no display delay is given: the record counts it in
        /// samples and the sequence header in frames, so `displayDelay` can't
        /// be copied there.
        var recordPrefix: [UInt8] {
            var formats = highTier ? 0x80 : 0
            if bitDepth > 8 { formats |= 0x40 }
            if bitDepth == 12 { formats |= 0x20 }
            if isMonochrome { formats |= 0x10 }
            if subsamplingX { formats |= 8 }
            if subsamplingY { formats |= 4 }
            return [0x81, UInt8(profile << 5 | level), UInt8(formats | chromaPosition), 0]
        }

        /// Why a film stays with dav1d whatever the headset can do, or nil.
        /// Monochrome: the hardware took it but drew every sample too bright.
        var softwareReason: String? {
            if isMonochrome { return "monochrome picture" }
            if spatialLayers > 1 { return "several spatial layers" }
            if bitDepth == 12 { return "twelve bit" }
            if !subsamplingX { return "full colour resolution" }
            if !subsamplingY { return "half colour resolution" }
            return nil
        }
    }

    /// The first sequence header in `data`, with the bytes `av1C` stores.
    static func sequenceHeader(in data: UnsafeRawBufferPointer) -> (header: SequenceHeader, unit: Data)? {
        guard let unit = units(in: data)?.first(where: { $0.type == sequenceHeaderType }),
              let header = SequenceHeader(UnsafeRawBufferPointer(rebasing: data[unit.payload])) else { return nil }
        return (header, Data(data[unit.bytes]))
    }

    // MARK: av1C

    /// A complete `av1C` record. Containers may hold only its first four bytes
    /// (legal, and refused by VideoToolbox) or a bare sequence header (AVI);
    /// `packet` is then the first key packet, which carries the header.
    static func record(extradata: Data, packet: UnsafeRawBufferPointer) -> (record: Data, header: SequenceHeader)? {
        if extradata.count > 4, extradata.first == 0x81 {
            let found = extradata.withUnsafeBytes { sequenceHeader(in: UnsafeRawBufferPointer(rebasing: $0[4...])) }
            if let found { return (extradata, found.header) }
        }
        guard let found = sequenceHeader(in: packet) ?? extradata.withUnsafeBytes({ sequenceHeader(in: $0) }) else { return nil }
        return (Data(found.header.recordPrefix) + found.unit, found.header)
    }

    // MARK: HDR metadata

    /// Static HDR metadata carried in the film itself (5.8.3, 5.8.4), in
    /// FFmpeg's structures and dav1d's scales, so both paths attach the same.
    struct HDRMetadata {
        var mastering: AVMasteringDisplayMetadata?
        var light: AVContentLightMetadata?

        mutating func read(_ payload: UnsafeRawBufferPointer) {
            var cursor = 0
            guard let type = leb128(payload, &cursor) else { return }
            var bits = Bits(UnsafeRawBufferPointer(rebasing: payload[cursor...]))
            if type == 1 {
                let level = bits.read(16), average = bits.read(16)
                guard !bits.overran else { return }
                light = AVContentLightMetadata(MaxCLL: UInt32(level), MaxFALL: UInt32(average))
            } else if type == 2 {
                func chromaticity() -> AVRational { AVRational(num: Int32(bits.read(16)), den: 1 << 16) }
                var value = AVMasteringDisplayMetadata()
                value.display_primaries.0 = (chromaticity(), chromaticity())
                value.display_primaries.1 = (chromaticity(), chromaticity())
                value.display_primaries.2 = (chromaticity(), chromaticity())
                value.white_point = (chromaticity(), chromaticity())
                value.max_luminance = AVRational(num: Int32(truncatingIfNeeded: bits.read(32)), den: 1 << 8)
                value.min_luminance = AVRational(num: Int32(truncatingIfNeeded: bits.read(32)), den: 1 << 14)
                value.has_primaries = 1
                value.has_luminance = 1
                guard !bits.overran else { return }
                mastering = value
            }
        }
    }

    /// Most significant bit first; reads past the end give zeros and `overran`.
    struct Bits {
        private let data: UnsafeRawBufferPointer
        private var position = 0
        private(set) var overran = false

        init(_ data: UnsafeRawBufferPointer) { self.data = data }

        mutating func read(_ count: Int) -> Int {
            var value = 0
            for _ in 0..<count {
                guard position < data.count * 8 else { overran = true; return 0 }
                value = value << 1 | Int(data[position >> 3] >> (7 - UInt8(position & 7)) & 1)
                position += 1
            }
            return value
        }

        mutating func flag() -> Bool { read(1) == 1 }

        /// `uvlc` (4.10.3). 32 zeros or more stand for the largest value: the
        /// one bit that ends them is still there, but no value bits follow.
        mutating func skipUVLC() {
            var zeros = 0
            while !flag() {
                if overran { return }
                zeros += 1
            }
            if zeros < 32 { _ = read(zeros) }
        }
    }
}
