import Foundation
import Libavcodec

/// One MPEG audio frame per demuxed packet. Validate the layer, version,
/// frame length and authored track before reconstructing the source clock.
enum NativeMPEGAudioSourceFormat: UInt8 {
    case layerI = 3
    case layerII = 2
    case layerIII = 1

    init?(codec: AVCodecID) {
        switch codec {
        case AV_CODEC_ID_MP1: self = .layerI
        case AV_CODEC_ID_MP2: self = .layerII
        case AV_CODEC_ID_MP3: self = .layerIII
        default: return nil
        }
    }

    var matroskaID: String {
        switch self {
        case .layerI: "A_MPEG/L1"
        case .layerII: "A_MPEG/L2"
        case .layerIII: "A_MPEG/L3"
        }
    }

    static func containsMatroskaID(_ id: String) -> Bool {
        id == Self.layerI.matroskaID || id == Self.layerII.matroskaID || id == Self.layerIII.matroskaID
    }

    static let fullFrameSamples: Int32 = 1_152
    private static let shortFrameSamples: Int32 = 576
    private static let sampleRates: [Int32] = [44_100, 48_000, 32_000]
    private static let layerIMPEG1 = [0, 32, 64, 96, 128, 160, 192, 224, 256, 288, 320, 352, 384, 416, 448]
    private static let layerIMPEG2 = [0, 32, 48, 56, 64, 80, 96, 112, 128, 144, 160, 176, 192, 224, 256]
    private static let layerIIMPEG1 = [0, 32, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384]
    private static let layerIIMPEG2 = [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160]
    private static let layerIIIMPEG1 = [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320]

    func samplesPerFrame(at sampleRate: Int32) -> Int32? {
        if self == .layerI {
            return Self.sampleRates.contains(where: { $0 == sampleRate || $0 / 2 == sampleRate }) ? 384 : nil
        }
        if Self.sampleRates.contains(sampleRate) { return Self.fullFrameSamples }
        if Self.sampleRates.contains(where: { $0 / 2 == sampleRate }) {
            return self == .layerIII ? Self.shortFrameSamples : Self.fullFrameSamples
        }
        if self == .layerIII, Self.sampleRates.contains(where: { $0 / 4 == sampleRate }) {
            return Self.shortFrameSamples
        }
        return nil
    }

    func supports(sampleRate: Int32, channels: Int32) -> Bool {
        (1...2).contains(channels) && samplesPerFrame(at: sampleRate) != nil
    }

    func validateMatroska(_ track: NativeMatroskaCueCatalog.Track, sampleRate: Int32, channels: Int32) throws -> Int32 {
        guard supports(sampleRate: sampleRate, channels: channels),
              track.type == 2, track.codecID == matroskaID, track.codecPrivate.isEmpty,
              track.audioSampleRate == Double(sampleRate), track.audioChannels == Int(channels),
              track.seekPreRollNanoseconds == 0,
              (0...100_000_000).contains(track.codecDelayNanoseconds) else {
            throw NativeAudioSourceClock.Failure.unsupported
        }
        if track.codecDelayNanoseconds == 0 { return 0 }
        // Matroska stores whole nanoseconds; accept rounding of a real sample
        // count, not an arbitrary time offset or a whole discarded packet.
        let rate = Int64(sampleRate)
        let scaled = track.codecDelayNanoseconds * rate
        let delay = (scaled + 500_000_000) / 1_000_000_000
        guard self == .layerII, (1..<Int64(Self.fullFrameSamples)).contains(delay),
              abs(scaled - delay * 1_000_000_000) <= rate else { throw NativeAudioSourceClock.Failure.unsupported }
        return Int32(delay)
    }

    func validatePacket(prefix: Data, packetBytes: Int, sampleRate: Int32, channels: Int32) throws {
        let b = Array(prefix.prefix(4))
        guard b.count == 4, b[0] == 0xff, b[1] & 0xe0 == 0xe0,
              (b[1] >> 1) & 3 == rawValue, b[3] & 3 != 2 else {
            throw NativeAudioSourceClock.Failure.unsupported
        }
        let version = (b[1] >> 3) & 3
        let divisor: Int32
        let bitrates: [Int]
        switch (self, version) {
        case (.layerI, 3): divisor = 1; bitrates = Self.layerIMPEG1
        case (.layerI, 2): divisor = 2; bitrates = Self.layerIMPEG2
        case (.layerII, 3): divisor = 1; bitrates = Self.layerIIMPEG1
        case (.layerII, 2): divisor = 2; bitrates = Self.layerIIMPEG2
        case (.layerIII, 3): divisor = 1; bitrates = Self.layerIIIMPEG1
        case (.layerIII, 2): divisor = 2; bitrates = Self.layerIIMPEG2
        case (.layerIII, 0): divisor = 4; bitrates = Self.layerIIMPEG2
        default: throw NativeAudioSourceClock.Failure.unsupported
        }
        let rate = Int((b[2] >> 2) & 3)
        let bitrate = Int(b[2] >> 4)
        guard rate < Self.sampleRates.count, Self.sampleRates[rate] / divisor == sampleRate,
              bitrate > 0, bitrate < bitrates.count,
              (b[3] >> 6 == 3 ? 1 : 2) == channels else {
            throw NativeAudioSourceClock.Failure.unsupported
        }
        let padded = Int((b[2] >> 1) & 1)
        let expectedBytes: Int
        if self == .layerI {
            // Layer I uses four-byte slots, including padding.
            expectedBytes = (12_000 * bitrates[bitrate] / Int(sampleRate) + padded) * 4
        } else {
            let coefficient = self == .layerIII && divisor > 1 ? 72_000 : 144_000
            expectedBytes = coefficient * bitrates[bitrate] / Int(sampleRate) + padded
        }
        guard packetBytes == expectedBytes else {
            throw NativeAudioSourceClock.Failure.invalidTiming
        }
    }
}
