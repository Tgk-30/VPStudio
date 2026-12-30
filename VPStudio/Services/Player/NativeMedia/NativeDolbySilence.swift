import Foundation

/// A silent AC-3 or E-AC-3 frame for a film's own soundtrack: as long as its frames and with their opening fields bit
/// for bit, so that rate, layout and level stay what the film says. No channel has any coefficient, nor the noise a
/// decoder may put in their place. The bytes are written here; nothing recorded or encoded elsewhere is embedded.
///
/// Refused, not guessed: a frame with additional information in its opening fields, which is how Dolby Atmos is marked
/// (silence without its objects would not be what the mark says); more than one frame in a packet, as in 7.1, which
/// has a second one for the rear pair; two separate mono programmes; frames shorter than 1,536 samples.
enum NativeDolbySilence {
    static func unit(like packet: Data) -> Data? {
        let packet = Data(packet)
        guard let opening = Opening(packet), opening.frameBytes == packet.count else { return nil }
        let channels = [2, 1, 2, 3, 3, 4, 4, 5][opening.layout], isEnhanced = opening.isEnhanced
        var fields = Reader(packet), frame = Writer(count: packet.count)
        for _ in 0..<opening.bits { frame.put(fields.take(1) ?? 0, 1) }
        if isEnhanced {
            frame.put(0b10, 2)                              // exponents said per block; no hybrid transform
            frame.put(0b000, 3)                             // one noise level per frame; no transient processing
            frame.put(0b01, 2)                              // no block switching; dither said per block
            frame.put(0, 5)                                 // default allocation, nothing else in the blocks
            if opening.layout > 1 { frame.put(0, 6) }       // no coupling
            for block in 0..<6 { for _ in 0..<channels { frame.put(block == 0 ? 3 : 0, 2) } }
            if opening.hasLowFrequencies { frame.put(0b100000, 6) }
            frame.put(0, 5 * channels)                      // exponents for a converter to AC-3
            frame.put(0, 10)                                // noise level zero: no coefficients at all
            frame.put(0, 1)                                 // no table of block starts
        }
        for block in 0..<6 {
            let isFirst = block == 0
            if !isEnhanced { frame.put(0, channels) }       // no block switching
            frame.put(0, channels)                          // no dither
            frame.put(0, 1)                                 // no range control
            if isEnhanced { frame.put(0, 1) }               // no spectral extension
            else if isFirst { frame.put(0b10, 2) }          // coupling: said, not in use
            else { frame.put(0, 1) }
            if opening.layout == 2 {                        // left and right as they are
                if !isFirst { frame.put(0, 1) } else if isEnhanced { frame.put(0, 4) } else { frame.put(0b10000, 5) }
            }
            if !isEnhanced {
                for _ in 0..<channels { frame.put(isFirst ? 3 : 0, 2) }
                if opening.hasLowFrequencies { frame.put(isFirst ? 1 : 0, 1) }
            }
            if isFirst {
                frame.put(0, 6 * channels)                  // the narrowest band, 73 lines
                for _ in 0..<channels {                     // level exponents: one value and six groups without a change
                    frame.put(15, 4)
                    for _ in 0..<6 { frame.put(62, 7) }
                    frame.put(0, 2)
                }
                if opening.hasLowFrequencies { frame.put(15, 4); frame.put(62, 7); frame.put(62, 7) }
            }
            if isEnhanced { frame.put(0, 1) } else {        // no noise level for a converter
                frame.put(isFirst ? 1 : 0, 1)               // allocation, all zero
                if isFirst { frame.put(0, 11) }
                frame.put(isFirst ? 1 : 0, 1)               // noise level zero: no coefficients at all
                if isFirst { frame.put(0, 6 + 7 * (channels + (opening.hasLowFrequencies ? 1 : 0))) }
                frame.put(0, 2)                             // no change to the allocation, no skipped bytes
            }
        }
        // The rest is unused. The last 18 bits say so and hold the check.
        guard frame.position <= packet.count * 8 - 18 else { return nil }
        var bytes = frame.bytes
        let end = bytes.count - 2
        var checked = 2
        if !isEnhanced {
            // AC-3 checks its first five eighths by themselves, with a value that stands in front.
            checked = ((bytes.count >> 2) + (bytes.count >> 4)) << 1
            let value = leadingCheck(bytes[4..<checked])
            bytes[2] = UInt8(value >> 8); bytes[3] = UInt8(value & 0xff)
        }
        let value = check(bytes[checked..<end])
        bytes[end] = UInt8(value >> 8); bytes[end + 1] = UInt8(value & 0xff)
        return Data(bytes)
    }

    /// The fields before the first block, as far as they have to be read to know where they end.
    private struct Opening {
        let isEnhanced: Bool, layout: Int, hasLowFrequencies: Bool, bits: Int, frameBytes: Int

        init?(_ packet: Data) {
            guard packet.count >= 8 else { return nil }
            var reader = Reader(packet)
            guard reader.take(16) == 0x0B77 else { return nil }
            let version = packet[5] >> 3
            if version <= 8 {
                reader.skip(16)
                guard let rate = reader.take(2), rate < 3, let size = reader.take(6), size < 38 else { return nil }
                let kilobits = [32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384, 448, 512, 576, 640][size >> 1]
                frameBytes = 2 * [2 * kilobits, 320 * kilobits / 147 + (size & 1), 3 * kilobits][rate]
                reader.skip(8)
                guard let layout = reader.take(3), layout > 0 else { return nil }
                if layout & 1 != 0, layout != 1 { reader.skip(2) }
                if layout & 4 != 0 { reader.skip(2) }
                if layout == 2 { reader.skip(2) }
                self.layout = layout; isEnhanced = false
                hasLowFrequencies = reader.take(1) == 1
                reader.skip(5)
                reader.skipOptional(8); reader.skipOptional(8); reader.skipOptional(7)
                reader.skip(2)
                reader.skipOptional(14); reader.skipOptional(14)
            } else {
                // One independent frame of six blocks and nothing beside it.
                guard version == 16, reader.take(5) == 0, let words = reader.take(11),
                      let rate = reader.take(2), rate < 3, reader.take(2) == 3,
                      let layout = reader.take(3), layout > 0 else { return nil }
                frameBytes = 2 * (words + 1)
                self.layout = layout; isEnhanced = true
                hasLowFrequencies = reader.take(1) == 1
                reader.skip(10)
                reader.skipOptional(8)
                if reader.take(1) == 1 {                    // how to mix it down
                    if layout > 2 { reader.skip(2) }
                    if layout & 1 != 0, layout > 2 { reader.skip(6) }
                    if layout & 4 != 0 { reader.skip(6) }
                    if hasLowFrequencies { reader.skipOptional(5) }
                    reader.skipOptional(6); reader.skipOptional(6)
                    switch reader.take(2) {
                    case 0: break
                    case 1: reader.skip(5)
                    case 2: reader.skip(12)
                    default: return nil
                    }
                    if layout < 2 { reader.skipOptional(14) }
                    if reader.take(1) == 1 { for _ in 0..<6 { reader.skipOptional(5) } }
                }
                if reader.take(1) == 1 {                    // what it is
                    reader.skip(5)
                    if layout == 2 { reader.skip(4) }
                    if layout >= 6 { reader.skip(2) }
                    reader.skipOptional(8)
                    reader.skip(1)
                }
            }
            guard reader.take(1) == 0 else { return nil }   // additional information, Dolby Atmos among it
            bits = reader.position
        }
    }

    private struct Reader {
        private let bytes: [UInt8]
        private(set) var position = 0
        init(_ data: Data) { bytes = Array(data) }
        mutating func take(_ count: Int) -> Int? {
            guard position + count <= bytes.count * 8 else { position = bytes.count * 8; return nil }
            var value = 0
            for _ in 0..<count {
                value = value << 1 | Int(bytes[position >> 3] >> UInt8(7 - (position & 7)) & 1)
                position += 1
            }
            return value
        }
        mutating func skip(_ count: Int) { _ = take(count) }
        mutating func skipOptional(_ count: Int) { if take(1) == 1 { skip(count) } }
    }

    private struct Writer {
        private(set) var bytes: [UInt8]
        private(set) var position = 0
        init(count: Int) { bytes = Array(repeating: 0, count: count) }
        mutating func put(_ value: Int, _ count: Int) {
            for bit in stride(from: count - 1, through: 0, by: -1) {
                if bit < Int.bitWidth, value >> bit & 1 == 1, position < bytes.count * 8 { bytes[position >> 3] |= 0x80 >> UInt8(position & 7) }
                position += 1
            }
        }
    }

    /// x^16 + x^15 + x^2 + 1, from zero.
    private static func check(_ bytes: ArraySlice<UInt8>) -> UInt16 {
        var state: UInt16 = 0
        for byte in bytes {
            for bit in stride(from: 7, through: 0, by: -1) {
                let carry = state >> 15 ^ UInt16(byte >> UInt8(bit) & 1)
                state = state << 1 ^ (carry == 1 ? 0x8005 : 0)
            }
        }
        return state
    }

    /// The value that stands in front of `bytes` and makes the check over both come out as zero: the same steps backwards.
    private static func leadingCheck(_ bytes: ArraySlice<UInt8>) -> UInt16 {
        var state: UInt16 = 0
        for byte in Array(bytes.reversed()) + [0, 0] {
            for bit in 0..<8 {
                let carry = state & 1
                state = (state ^ (carry == 1 ? 0x8005 : 0)) >> 1 | (carry ^ UInt16(byte >> UInt8(bit) & 1)) << 15
            }
        }
        return state
    }
}
