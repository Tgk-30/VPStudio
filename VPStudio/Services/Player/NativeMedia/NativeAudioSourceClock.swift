import Foundation

/// Container milliseconds are not a sample clock. Preserve a coded stream's
/// original anchor when a new decoder starts at a later access point.
struct NativeAudioSourceClock {
    enum Kind: Equatable, Sendable {
        case dts, trueHD, flac, alac, opus, vorbis, mp1, mp2, mp3, pcmLittleEndian, pcmBigEndian, pcmFloatLittleEndian
        var isPCM: Bool { self == .pcmLittleEndian || self == .pcmBigEndian || self == .pcmFloatLittleEndian }
        var mpegAudio: NativeMPEGAudioSourceFormat? {
            switch self {
            case .mp1: .layerI
            case .mp2: .layerII
            case .mp3: .layerIII
            default: nil
            }
        }
    }
    enum Failure: Error { case unsupported, invalidTiming }
    struct Anchor: Equatable, Sendable {
        let kind: Kind
        let sampleRate: Int32
        let sourceSample: Int64
        let codedSample: Int64?
        var frameSamples: Int32?
        var vorbisTimestampBias: ClosedRange<Int64>? = nil
        var pcmBytesPerFrame: Int? = nil
    }

    private(set) var anchor: Anchor?
    private let kind: Kind
    private let sampleRate: Int32
    private let tolerance: Int64
    private let flacBlockSamples: Int64?
    private let flacMinimumBlockSamples: Int64?
    private let alac: NativeALACConfiguration?
    private let opusPreSkip: Int64?
    private let initialPacketCorrection: Int64
    private let pcmBytesPerFrame: Int?
    private let mpegAudioChannels: Int32?
    private let mpegFrameSamples: Int32?
    private let mpegDelaySamples: Int32
    private var layerIIFrame: (time: Int64, count: Int32)?
    private(set) var layerIITailSeen = false
    private(set) var pcmPacketSamples: Int32?
    private var sawPCMPartialTail = false
    private var alacFrame: (time: Int64, count: Int32)?
    private(set) var alacTailSeen = false

    init(kind: Kind, sampleRate: Int32, timestampTolerance: Int64, codecPrivate: Data, anchor: Anchor? = nil,
         initialPacketCorrection: Int64 = 0, pcmBytesPerFrame: Int? = nil, mpegAudioChannels: Int32? = nil,
         mpegDelaySamples: Int32 = 0) throws {
        guard kind != .vorbis, (8_000...192_000).contains(sampleRate), timestampTolerance > 0,
              timestampTolerance <= sampleRate / 10 else { throw Failure.unsupported }
        if let anchor {
            guard anchor.kind == kind, anchor.sampleRate == sampleRate,
                  anchor.vorbisTimestampBias == nil,
                  anchor.sourceSample > -Int64.max / 4, anchor.sourceSample < Int64.max / 4,
                  anchor.codedSample.map({ $0 >= 0 && $0 < Int64.max / 4 }) ?? true,
                  anchor.frameSamples.map({ $0 > 0 && $0 <= 65_536 }) ?? true else { throw Failure.invalidTiming }
        }
        if let anchor, kind == .trueHD {
            guard let coded = anchor.codedSample, (0...65_535).contains(coded) else { throw Failure.invalidTiming }
        }
        if kind.isPCM {
            guard let pcmBytesPerFrame, NativePCMSourceFormat.supportsFrameBytes(pcmBytesPerFrame, kind: kind),
                  codecPrivate.isEmpty else { throw Failure.unsupported }
            if let anchor {
                guard anchor.pcmBytesPerFrame == pcmBytesPerFrame, anchor.codedSample == nil,
                      let samples = anchor.frameSamples, Int64(samples) > 2 * timestampTolerance else { throw Failure.invalidTiming }
            }
        } else {
            guard pcmBytesPerFrame == nil, anchor?.pcmBytesPerFrame == nil else { throw Failure.invalidTiming }
        }
        guard mpegDelaySamples == 0 || (kind == .mp2 && (1..<NativeMPEGAudioSourceFormat.fullFrameSamples).contains(mpegDelaySamples))
        else { throw Failure.unsupported }
        if let mpeg = kind.mpegAudio {
            guard let mpegAudioChannels, mpeg.supports(sampleRate: sampleRate, channels: mpegAudioChannels),
                  let frameSamples = mpeg.samplesPerFrame(at: sampleRate),
                  codecPrivate.isEmpty, 2 * timestampTolerance < Int64(frameSamples) else { throw Failure.unsupported }
            if let anchor {
                guard anchor.codedSample == (mpegDelaySamples == 0 ? nil : Int64(mpegDelaySamples)),
                      anchor.frameSamples == frameSamples else { throw Failure.invalidTiming }
            }
            mpegFrameSamples = frameSamples
        } else {
            guard mpegAudioChannels == nil else { throw Failure.invalidTiming }
            mpegFrameSamples = nil
        }
        self.mpegAudioChannels = mpegAudioChannels
        self.mpegDelaySamples = mpegDelaySamples
        self.pcmBytesPerFrame = pcmBytesPerFrame
        self.kind = kind; self.sampleRate = sampleRate; tolerance = timestampTolerance; self.anchor = anchor
        guard initialPacketCorrection >= -timestampTolerance, initialPacketCorrection <= timestampTolerance,
              kind == .opus || mpegDelaySamples > 0 || initialPacketCorrection == 0 else { throw Failure.invalidTiming }
        self.initialPacketCorrection = initialPacketCorrection
        if kind == .opus {
            guard sampleRate == 48_000, 2 * timestampTolerance < 120 else { throw Failure.unsupported }
            opusPreSkip = Int64(try NativeOpusConfiguration(codecPrivate).preSkip)
            if let anchor {
                guard anchor.codedSample == opusPreSkip, anchor.frameSamples == 120 else { throw Failure.invalidTiming }
            }
        } else { opusPreSkip = nil }
        if kind == .flac {
            let bytes = Array(codecPrivate.prefix(42))
            let offset = bytes.count == 34 ? 0 : (bytes.count >= 42 && bytes.prefix(4) == [102, 76, 97, 67] ? 8 : -1)
            guard offset >= 0 else { throw Failure.unsupported }
            let maximum = Int64(bytes[offset + 2]) << 8 | Int64(bytes[offset + 3])
            let minimum = Int64(bytes[offset]) << 8 | Int64(bytes[offset + 1])
            guard minimum >= 16, maximum >= minimum else { throw Failure.unsupported }
            flacBlockSamples = maximum; flacMinimumBlockSamples = minimum
        } else { flacBlockSamples = nil; flacMinimumBlockSamples = nil }
        if kind == .alac {
            let configuration = try NativeALACConfiguration(codecPrivate)
            guard configuration.sampleRate == sampleRate,
                  Int64(configuration.frameSamples) > 2 * timestampTolerance else { throw Failure.unsupported }
            if let anchor {
                guard anchor.codedSample == nil, anchor.frameSamples == configuration.frameSamples else { throw Failure.invalidTiming }
            }
            alac = configuration
        } else { alac = nil }
    }

    var alacPacketSamples: Int32? { alacFrame?.count }

    mutating func sampleTime(prefix: Data, packetBytes: Int, approximateSample: Int64) throws -> Int64 {
        guard approximateSample > -Int64.max / 4, approximateSample < Int64.max / 4 else { throw Failure.invalidTiming }
        guard packetBytes > 0, packetBytes <= 16 * 1_024 * 1_024, prefix.count <= 32 else { throw Failure.unsupported }
        let coded: Int64?
        switch kind {
        case .vorbis: throw Failure.unsupported // Requires the bounded multi-packet resolver.
        case .dts: coded = nil
        case .alac:
            guard let alac, alacFrame == nil, !alacTailSeen else { throw Failure.invalidTiming }
            let samples = try alac.packetSamples(prefix: prefix, packetBytes: packetBytes)
            let time: Int64
            if let anchor {
                let quantum = Int64(alac.frameSamples)
                time = anchor.sourceSample + Self.nearest(approximateSample - anchor.sourceSample, divisor: quantum) * quantum
                guard time >= anchor.sourceSample, abs(time - approximateSample) <= tolerance else { throw Failure.invalidTiming }
            } else {
                time = approximateSample
                anchor = Anchor(kind: kind, sampleRate: sampleRate, sourceSample: time, codedSample: nil,
                                frameSamples: alac.frameSamples)
            }
            alacFrame = (time, samples)
            alacTailSeen = samples < alac.frameSamples
            return time
        case .mp1, .mp2, .mp3:
            guard let mpegAudioChannels, let mpeg = kind.mpegAudio else { throw Failure.unsupported }
            try mpeg.validatePacket(prefix: prefix, packetBytes: packetBytes, sampleRate: sampleRate, channels: mpegAudioChannels)
            coded = mpegDelaySamples == 0 ? nil : Int64(mpegDelaySamples)
        case .pcmLittleEndian, .pcmBigEndian, .pcmFloatLittleEndian:
            guard let width = pcmBytesPerFrame, packetBytes.isMultiple(of: width), !sawPCMPartialTail else { throw Failure.invalidTiming }
            let samples = packetBytes / width
            guard (1...65_536).contains(samples) else { throw Failure.unsupported }
            if let packetGrid = anchor?.frameSamples {
                // A short final packet has an ordinary start but a shorter
                // duration. An interior off-grid packet is not an exact seek.
                if samples < packetGrid { sawPCMPartialTail = true }
                else if !samples.isMultiple(of: Int(packetGrid)) { throw Failure.invalidTiming }
            } else {
                guard Int64(samples) > 2 * tolerance else { throw Failure.unsupported }
            }
            pcmPacketSamples = Int32(samples)
            coded = nil
        case .opus:
            _ = try NativeOpusConfiguration.packetSamples(prefix: prefix, packetBytes: packetBytes)
            coded = opusPreSkip
        case .trueHD:
            guard prefix.count >= 4, packetBytes >= 8, packetBytes <= 8_190,
                  ((Int(prefix[prefix.startIndex]) & 15) << 8 | Int(prefix[prefix.startIndex + 1])) * 2 == packetBytes else { throw Failure.unsupported }
            coded = Int64(prefix[prefix.startIndex + 2]) << 8 | Int64(prefix[prefix.startIndex + 3])
        case .flac:
            let bytes = Array(prefix)
            guard bytes.count >= 6, bytes[0] == 255, bytes[1] & 254 == 248 else { throw Failure.unsupported }
            let variable = bytes[1] & 1 != 0
            guard variable || flacMinimumBlockSamples == flacBlockSamples else { throw Failure.unsupported }
            let number = try Self.flacNumber(bytes, at: 4)
            guard number <= (variable ? 0xF_FFFF_FFFF : 0x7FFF_FFFF) else { throw Failure.invalidTiming }
            coded = variable ? number : number * flacBlockSamples!
        }
        guard let anchor else {
            let time = approximateSample + initialPacketCorrection
            let frameSamples: Int32?
            switch kind {
            case .opus: frameSamples = 120
            case .mp1, .mp2, .mp3: frameSamples = mpegFrameSamples
            default: frameSamples = pcmPacketSamples
            }
            self.anchor = Anchor(kind: kind, sampleRate: sampleRate, sourceSample: time, codedSample: coded,
                                 frameSamples: frameSamples, pcmBytesPerFrame: pcmBytesPerFrame)
            return time
        }
        let time: Int64
        switch kind {
        case .vorbis, .alac: throw Failure.unsupported
        case .dts, .opus, .mp1, .mp2, .mp3, .pcmLittleEndian, .pcmBigEndian, .pcmFloatLittleEndian:
            guard let quantum = anchor.frameSamples, Int64(quantum) > 2 * tolerance else { throw Failure.unsupported }
            let frames = Self.nearest(approximateSample - anchor.sourceSample, divisor: Int64(quantum))
            time = anchor.sourceSample + frames * Int64(quantum)
        case .trueHD:
            guard let origin = anchor.codedSample, let coded else { throw Failure.invalidTiming }
            let near = approximateSample - anchor.sourceSample + origin
            let wraps = Self.nearest(near - coded, divisor: 65_536)
            time = coded + wraps * 65_536 - origin + anchor.sourceSample
        case .flac:
            guard let origin = anchor.codedSample, let coded else { throw Failure.invalidTiming }
            time = coded - origin + anchor.sourceSample
        }
        guard abs(time - approximateSample) <= tolerance else { throw Failure.invalidTiming }
        return time
    }

    mutating func registerLayerIIFrame(at sampleTime: Int64, leading: UInt32, trailing: UInt32) throws {
        let grid = NativeMPEGAudioSourceFormat.fullFrameSamples
        guard kind == .mp2, let anchor, sampleTime >= anchor.sourceSample,
              layerIIFrame == nil, !layerIITailSeen,
              leading == layerIILeadingSamples(at: sampleTime),
              UInt64(leading) + UInt64(trailing) < UInt64(grid) else { throw Failure.invalidTiming }
        layerIIFrame = (sampleTime + Int64(leading), grid - Int32(leading) - Int32(trailing))
        layerIITailSeen = trailing > 0
    }

    func layerIILeadingSamples(at sampleTime: Int64) -> UInt32 {
        kind == .mp2 && sampleTime == anchor?.sourceSample ? UInt32(mpegDelaySamples) : 0
    }

    mutating func observe(frameSamples: Int32, sampleTime: Int64? = nil) throws {
        guard frameSamples > 0, frameSamples <= 65_536, anchor != nil else { throw Failure.unsupported }
        if kind.isPCM, frameSamples != pcmPacketSamples { throw Failure.invalidTiming }
        if kind == .alac {
            guard let alacFrame, alacFrame.time == sampleTime, alacFrame.count == frameSamples else { throw Failure.invalidTiming }
            self.alacFrame = nil
        } else if kind == .mp2 {
            guard let layerIIFrame, layerIIFrame.time == sampleTime, layerIIFrame.count == frameSamples else { throw Failure.invalidTiming }
            self.layerIIFrame = nil
        } else if kind.mpegAudio != nil, frameSamples != mpegFrameSamples { throw Failure.invalidTiming }
        if kind == .dts {
            if let quantum = anchor?.frameSamples {
                guard frameSamples < quantum || frameSamples % quantum == 0 else { throw Failure.unsupported }
            } else {
                guard Int64(frameSamples) > 2 * tolerance else { throw Failure.unsupported }
                anchor?.frameSamples = frameSamples
            }
        }
    }

    var hasPendingVerifiedFrame: Bool { layerIIFrame != nil || alacFrame != nil }

    private static func nearest(_ value: Int64, divisor: Int64) -> Int64 {
        let quotient = value / divisor, remainder = value % divisor
        return quotient + (abs(remainder) * 2 >= divisor ? (remainder >= 0 ? 1 : -1) : 0)
    }

    private static func flacNumber(_ bytes: [UInt8], at start: Int) throws -> Int64 {
        let first = bytes[start]
        if first < 128 { return Int64(first) }
        var length = 0, mask: UInt8 = 128
        while first & mask != 0 { length += 1; mask >>= 1 }
        guard (2...7).contains(length), start + length <= bytes.count else { throw Failure.unsupported }
        var value = Int64(first & (mask - 1))
        for index in (start + 1)..<(start + length) {
            guard bytes[index] & 192 == 128 else { throw Failure.unsupported }
            value = (value << 6) | Int64(bytes[index] & 63)
        }
        let minimum: [Int64] = [0, 0, 128, 2_048, 65_536, 2_097_152, 67_108_864, 2_147_483_648]
        guard value >= minimum[length] else { throw Failure.unsupported }
        return value
    }
}
