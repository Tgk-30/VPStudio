import Foundation

/// Source configuration, not native Opus playback admission. Conversion retains
/// the decoder's channel mapping/gain and a 48 kHz source-global sample clock.
struct NativeOpusConfiguration: Equatable, Sendable {
    enum Failure: Error { case malformed, unsupported }
    let channels: Int
    let preSkip: Int32
    let outputGain: Int16
    let mappingFamily: UInt8

    init(_ data: Data) throws {
        guard (19...276).contains(data.count) else { throw Failure.malformed }
        let bytes = [UInt8](data)
        guard bytes.prefix(8).elementsEqual("OpusHead".utf8), bytes[8] == 1 else { throw Failure.unsupported }
        channels = Int(bytes[9]); preSkip = Int32(bytes[10]) | Int32(bytes[11]) << 8
        outputGain = Int16(bitPattern: UInt16(bytes[16]) | UInt16(bytes[17]) << 8)
        mappingFamily = bytes[18]
        guard (1...8).contains(channels) else { throw Failure.unsupported }
        switch mappingFamily {
        case 0: guard channels <= 2, bytes.count == 19 else { throw Failure.unsupported }
        case 1:
            guard bytes.count == 21 + channels else { throw Failure.malformed }
            let streams = Int(bytes[19]), coupled = Int(bytes[20]), coded = streams + coupled
            guard streams > 0, coupled <= streams, coded <= 255,
                  bytes.dropFirst(21).allSatisfy({ $0 == 255 || Int($0) < coded }) else { throw Failure.unsupported }
        default: throw Failure.unsupported
        }
    }

    func validateMatroska(delayNanoseconds: Int64, prerollNanoseconds: Int64, channels: Int?) throws {
        let expected = (Int64(preSkip) * 1_000_000_000 + 24_000) / 48_000
        guard channels == self.channels, delayNanoseconds >= 0,
              abs(delayNanoseconds - expected) <= 1,
              (0...2_000_000_000).contains(prerollNanoseconds) else { throw Failure.unsupported }
    }

    /// Every Opus packet spans a multiple of 120 samples at 48 kHz. Read its
    /// actual TOC duration, not a truncated Matroska millisecond duration.
    static func packetSamples(prefix: Data, packetBytes: Int) throws -> Int64 {
        guard let toc = prefix.first, packetBytes >= prefix.count, packetBytes <= 16 * 1_024 * 1_024 else {
            throw Failure.malformed
        }
        let configuration = Int(toc >> 3), count: Int
        switch toc & 3 {
        case 0: count = 1
        case 1, 2: count = 2
        default:
            guard prefix.count >= 2 else { throw Failure.malformed }
            count = Int(prefix[prefix.startIndex + 1] & 63)
        }
        let perFrame = configuration >= 16 ? 120 << (configuration & 3)
            : configuration >= 12 ? 480 << (configuration & 1) : [480, 960, 1_920, 2_880][configuration & 3]
        guard count > 0, count * perFrame <= 5_760 else { throw Failure.unsupported }
        return Int64(count * perFrame)
    }
}
