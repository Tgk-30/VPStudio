import Foundation

/// AudioSpecificConfig for the packet-copy AAC path. SBR doubles the
/// presentation samples per access unit. Parametric stereo also reconstructs a
/// stereo presentation from a mono AAC-LC core.
enum NativeAACAudioConfiguration: Equatable, Sendable {
    case lowComplexity
    case highEfficiency(outputSampleRate: Int)
    case highEfficiencyV2(outputSampleRate: Int)

    enum Profile: Int, Sendable {
        case lowComplexity = 2
        case highEfficiency = 5
        case highEfficiencyV2 = 29

        var samplesPerPacket: Int { self == .lowComplexity ? 1_024 : 2_048 }
        var hlsCodec: String { "mp4a.40.\(rawValue)" }
    }

    func profile(sampleRate: Int?, channels: Int?) -> Profile? {
        switch self {
        case .lowComplexity: return .lowComplexity
        case .highEfficiency(let outputSampleRate), .highEfficiencyV2(let outputSampleRate):
            guard channels == 2, [44_100, 48_000].contains(outputSampleRate),
                  outputSampleRate == sampleRate else { return nil }
            if case .highEfficiencyV2 = self { return .highEfficiencyV2 }
            return .highEfficiency
        }
    }

    init?(_ bytes: Data) {
        guard (2...64).contains(bytes.count) else { return nil }
        var bits = Bits(bytes: Array(bytes))
        guard let objectType = bits.read(5), let core = bits.readSampleRate(),
              let channels = bits.read(4) else { return nil }
        switch objectType {
        case 5, 29: // Explicit SBR (and PS in object type 29), with an AAC-LC core.
            guard let output = bits.readSampleRate(), bits.read(5) == 2, bits.read(3) == 0,
                  output == 2 * core, let stereo = bits.parametricStereo(defaultValue: objectType == 29),
                  objectType != 29 || stereo, channels == (stereo ? 1 : 2) else { return nil }
            self = stereo ? .highEfficiencyV2(outputSampleRate: output) : .highEfficiency(outputSampleRate: output)
        case 2:
            guard let gaFlags = bits.read(3) else { return nil }
            // Preserve the legacy LC inventory (including program-config
            // elements). Admit SBR only with ordinary 1024-sample GA frames;
            // the demuxer profile must independently agree at the call site.
            guard gaFlags == 0, channels != 0 else { self = .lowComplexity; return }
            if bits.remaining < 11 || bits.peek(11) != 0x2B7 {
                guard bits.isZeroPadding else { return nil }
                self = .lowComplexity
                return
            }
            _ = bits.read(11)
            guard bits.read(5) == 5, let sbr = bits.read(1) else { return nil }
            if sbr == 0 {
                guard bits.parametricStereo(defaultValue: false) == false else { return nil }
                self = .lowComplexity
            } else {
                guard let output = bits.readSampleRate(), output == 2 * core,
                      let stereo = bits.parametricStereo(defaultValue: false),
                      channels == (stereo ? 1 : 2) else { return nil }
                self = stereo ? .highEfficiencyV2(outputSampleRate: output) : .highEfficiency(outputSampleRate: output)
            }
        default: return nil
        }
    }

    private struct Bits {
        private static let rates = [96_000, 88_200, 64_000, 48_000, 44_100, 32_000, 24_000,
                                    22_050, 16_000, 12_000, 11_025, 8_000, 7_350]
        let bytes: [UInt8]
        var offset = 0
        var remaining: Int { bytes.count * 8 - offset }
        var isZeroPadding: Bool { (offset..<bytes.count * 8).allSatisfy { bit(at: $0) == 0 } }

        private func bit(at offset: Int) -> Int {
            Int(bytes[offset / 8] >> (7 - offset % 8) & 1)
        }

        func peek(_ count: Int) -> Int? {
            guard remaining >= count else { return nil }
            return (offset..<offset + count).reduce(0) { ($0 << 1) | bit(at: $1) }
        }

        mutating func read(_ count: Int) -> Int? {
            guard let value = peek(count) else { return nil }
            offset += count
            return value
        }

        mutating func readSampleRate() -> Int? {
            guard let index = read(4) else { return nil }
            if index == 15, let rate = read(24), (7_350...192_000).contains(rate) { return rate }
            return Self.rates.indices.contains(index) ? Self.rates[index] : nil
        }

        mutating func parametricStereo(defaultValue: Bool) -> Bool? {
            var present = defaultValue
            if peek(11) == 0x548 {
                _ = read(11)
                guard let flag = read(1) else { return nil }
                present = flag == 1
            }
            return isZeroPadding ? present : nil
        }
    }
}
