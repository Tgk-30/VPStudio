import Foundation
import Libavutil

/// Repairs only a bounded leading DTS gap. It never rewrites a known timestamp
/// or guesses through a mid-stream gap or variable-rate decode clock.
enum NativeRemuxTimestampBootstrap {
    struct Rational: Equatable, Sendable {
        let numerator: Int32
        let denominator: Int32

        var isPositive: Bool { numerator > 0 && denominator > 0 }
        var avValue: AVRational { AVRational(num: numerator, den: denominator) }
    }

    struct Timing: Equatable, Sendable {
        let presentation: Int64?
        let decode: Int64?
    }

    enum Failure: Error, Equatable {
        case invalidTimeBase
        case invalidFrameRate
        case invalidTimestamp
        case insufficientEvidence
        case unsupportedDecodeClock
        case overflow
    }

    static let maximumPacketCount = 64
    static let maximumLeadingGap = 16
    static let minimumKnownDecodeTimes = 8

    static func resolve(_ timings: [Timing], timeBase: Rational, frameRate: Rational) throws -> [Int64] {
        guard timeBase.isPositive else { throw Failure.invalidTimeBase }
        guard !timings.isEmpty, timings.count <= maximumPacketCount else { throw Failure.insufficientEvidence }
        guard timings.allSatisfy({ $0.presentation != nil && $0.presentation != Int64.min && $0.decode != Int64.min }) else {
            throw Failure.invalidTimestamp
        }
        guard let anchor = timings.firstIndex(where: { $0.decode != nil }) else { throw Failure.insufficientEvidence }
        guard timings[anchor...].allSatisfy({ $0.decode != nil }) else { throw Failure.unsupportedDecodeClock }
        let known = timings[anchor...].compactMap(\.decode)
        guard zip(known, known.dropFirst()).allSatisfy({ $0 < $1 }) else { throw Failure.unsupportedDecodeClock }
        if anchor == 0 { return known }

        guard anchor <= maximumLeadingGap, known.count >= minimumKnownDecodeTimes else { throw Failure.insufficientEvidence }
        guard frameRate.isPositive else { throw Failure.invalidFrameRate }
        let frameDuration = AVRational(num: frameRate.denominator, den: frameRate.numerator)
        let anchorTime = known[0]
        func extrapolated(_ index: Int) throws -> Int64 {
            let delta = av_rescale_q(Int64(index - anchor), frameDuration, timeBase.avValue)
            guard delta != Int64.min else { throw Failure.overflow }
            let (value, overflow) = anchorTime.addingReportingOverflow(delta)
            guard !overflow, value != Int64.min else { throw Failure.overflow }
            return value
        }
        // Matroska clocks are quantized. Permit at most one source tick of
        // rounding error, but require a resolvable, increasing frame cadence.
        guard av_rescale_q(1, frameDuration, timeBase.avValue) > 1 else { throw Failure.unsupportedDecodeClock }
        for index in anchor..<timings.count {
            let expected = try extrapolated(index)
            let (difference, overflow) = timings[index].decode!.subtractingReportingOverflow(expected)
            guard !overflow, (-1...1).contains(difference) else { throw Failure.unsupportedDecodeClock }
        }
        let leading = try (0..<anchor).map { index -> Int64 in
            let value = try extrapolated(index)
            guard value <= timings[index].presentation! else { throw Failure.unsupportedDecodeClock }
            return value
        }
        let result = leading + known
        guard zip(result, result.dropFirst()).allSatisfy({ $0 < $1 }) else { throw Failure.unsupportedDecodeClock }
        return result
    }
}
