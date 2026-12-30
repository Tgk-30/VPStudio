import Foundation
import Libavcodec

/// Vorbis overlap lengths are exact; container timestamps are not. A cold
/// decoder discards its first window, then resolves a bounded set of possible
/// sample positions against subsequent packets before releasing any audio.
final class NativeVorbisPacketClock {
    enum Failure: Error { case unsupported, invalidTiming }
    struct Timing { let sample: Int64; let duration: Int64 }
    private var parser: OpaquePointer?
    private let sampleRate: Int32
    private let quantum: Int64
    var initialPadding: Int32 { Int32(quantum * 2) }
    private let tolerance: Int64
    private let halfTick: Int64
    private let preservesAnchor: Bool
    private var bias: ClosedRange<Int64>
    private(set) var anchor: NativeAudioSourceClock.Anchor?
    private var first: Timing?
    private var pending: [(approximate: Int64, duration: Int64, offset: Int64)] = []
    private var candidates: [(base: Int64, bias: ClosedRange<Int64>)] = []
    private var offset: Int64 = 0
    private var nextSample: Int64?

    init(codecPrivate: Data, sampleRate: Int32, channels: Int32, timestampTolerance: Int64,
         anchor: NativeAudioSourceClock.Anchor?) throws {
        guard (8_000...192_000).contains(sampleRate), (1...8).contains(channels),
              timestampTolerance > 0, timestampTolerance <= sampleRate / 10 else { throw Failure.unsupported }
        quantum = try Self.quantum(codecPrivate, sampleRate: sampleRate, channels: channels)
        halfTick = (timestampTolerance + 1) / 2
        if let anchor {
            guard anchor.kind == .vorbis, anchor.sampleRate == sampleRate,
                  anchor.codedSample == nil, anchor.frameSamples == Int32(quantum),
                  anchor.sourceSample > -Int64.max / 4, anchor.sourceSample < Int64.max / 4,
                  let bias = anchor.vorbisTimestampBias,
                  bias.lowerBound >= -halfTick, bias.upperBound <= halfTick else { throw Failure.invalidTiming }
        }
        self.sampleRate = sampleRate; tolerance = timestampTolerance; self.anchor = anchor
        preservesAnchor = anchor != nil; bias = anchor?.vorbisTimestampBias ?? (-halfTick...halfTick)
        parser = codecPrivate.withUnsafeBytes {
            av_vorbis_parse_init($0.bindMemory(to: UInt8.self).baseAddress, Int32($0.count))
        }
        guard parser != nil else { throw Failure.unsupported }
    }

    deinit { av_vorbis_parse_free(&parser) }

    func accept(_ data: UnsafePointer<UInt8>, count: Int32, approximateSample: Int64) throws -> [Timing]? {
        guard count > 0, count <= 1_024 * 1_024,
              approximateSample > -Int64.max / 4, approximateSample < Int64.max / 4 else { throw Failure.invalidTiming }
        let duration = Int64(av_vorbis_parse_frame(parser, data, count))
        guard duration > 0, duration <= 8_192, duration % quantum == 0 else { throw Failure.unsupported }
        if let nextSample {
            guard let narrowed = intersection(bias, error: approximateSample - nextSample) else { throw Failure.invalidTiming }
            bias = narrowed
            if !preservesAnchor { anchor?.vorbisTimestampBias = narrowed }
            self.nextSample = nextSample + duration
            return [Timing(sample: nextSample, duration: duration)]
        }
        guard let first else {
            self.first = Timing(sample: approximateSample, duration: duration)
            return nil
        }
        guard pending.count < 31 else { throw Failure.invalidTiming }
        if pending.isEmpty {
            if let anchor {
                let delta = approximateSample - anchor.sourceSample
                let lower = delta / quantum - (delta < 0 && delta % quantum != 0 ? 1 : 0)
                let radius = tolerance / quantum + 2
                guard radius <= 16 else { throw Failure.unsupported }
                candidates = ((lower - radius)...(lower + radius)).map { (anchor.sourceSample + $0 * quantum, bias) }
            } else {
                // The first decoded window defines the original source epoch.
                // The preceding packet only primes the overlap decoder.
                anchor = .init(kind: .vorbis, sampleRate: sampleRate, sourceSample: approximateSample,
                               codedSample: nil, frameSamples: Int32(quantum), vorbisTimestampBias: bias)
                candidates = [(approximateSample, bias)]
            }
        }
        candidates = candidates.compactMap { candidate in
            guard let narrowed = intersection(candidate.bias, error: approximateSample - candidate.base - offset) else { return nil }
            return (candidate.base, narrowed)
        }
        guard !candidates.isEmpty else { throw Failure.invalidTiming }
        pending.append((approximateSample, duration, offset)); offset += duration
        guard candidates.count == 1, let candidate = candidates.first else { return nil }
        let base = candidate.base; bias = candidate.bias
        let result = [first] + pending.map { Timing(sample: base + $0.offset, duration: $0.duration) }
        nextSample = base + offset
        pending.removeAll(); candidates.removeAll(); self.first = nil
        return result
    }

    private func intersection(_ range: ClosedRange<Int64>, error: Int64) -> ClosedRange<Int64>? {
        let lower = max(range.lowerBound, error - halfTick), upper = min(range.upperBound, error + halfTick)
        return lower <= upper ? lower...upper : nil
    }

    static func validateMatroska(_ data: Data, sampleRate: Int32, channels: Int32,
                                delayNanoseconds: Int64, prerollNanoseconds: Int64, authoredChannels: Int?) throws {
        guard (8_000...192_000).contains(sampleRate), (1...8).contains(channels) else { throw Failure.unsupported }
        let padding = try quantum(data, sampleRate: sampleRate, channels: channels) * 2
        let expected = (padding * 1_000_000_000 + Int64(sampleRate) / 2) / Int64(sampleRate)
        guard authoredChannels == Int(channels), prerollNanoseconds == 0, delayNanoseconds >= 0,
              delayNanoseconds == 0 || abs(delayNanoseconds - expected) <= 1 else { throw Failure.unsupported }
    }

    /// The Xiph-laced headers and identification fields must agree with the
    /// demuxer. FFmpeg's parser validates the setup/mode table itself.
    private static func quantum(_ data: Data, sampleRate: Int32, channels: Int32) throws -> Int64 {
        guard data.count >= 3, data.count <= 4 * 1_024 * 1_024 else { throw Failure.unsupported }
        let bytes = [UInt8](data)
        guard bytes[0] == 2 else { throw Failure.unsupported }
        var cursor = 1, lengths: [Int] = []
        for _ in 0..<2 {
            var length = 0
            while true {
                guard cursor < bytes.count else { throw Failure.unsupported }
                let value = Int(bytes[cursor]); cursor += 1; length += value
                guard length <= bytes.count else { throw Failure.unsupported }
                if value != 255 { break }
            }
            lengths.append(length)
        }
        guard lengths[0] == 30, lengths[1] >= 8, lengths[0] + lengths[1] <= bytes.count - cursor - 8 else { throw Failure.unsupported }
        let id = Array(bytes[cursor..<(cursor + 30)])
        let signature: [UInt8] = [118, 111, 114, 98, 105, 115]
        guard id[0] == 1, Array(id[1..<7]) == signature, id[7..<11].allSatisfy({ $0 == 0 }),
              id[11] == channels, id[29] == 1 else { throw Failure.unsupported }
        let rate = UInt32(id[12]) | UInt32(id[13]) << 8 | UInt32(id[14]) << 16 | UInt32(id[15]) << 24
        let small = Int(id[28] & 15), large = Int(id[28] >> 4)
        guard rate == sampleRate, (6...13).contains(small), (small...13).contains(large) else { throw Failure.unsupported }
        cursor += 30
        guard bytes[cursor] == 3, Array(bytes[(cursor + 1)..<(cursor + 7)]) == signature else { throw Failure.unsupported }
        cursor += lengths[1]
        guard bytes[cursor] == 5, Array(bytes[(cursor + 1)..<(cursor + 7)]) == signature else { throw Failure.unsupported }
        return Int64(1 << small) / 4
    }
}
