import Testing
@testable import VPStudio

@Suite("Native remux leading decode timestamps")
struct NativeRemuxTimestampBootstrapTests {
    private typealias Bootstrap = NativeRemuxTimestampBootstrap
    private let timeBase = Bootstrap.Rational(numerator: 1, denominator: 1_000)
    private let frameRate = Bootstrap.Rational(numerator: 24, denominator: 1)

    private func fixture() -> [Bootstrap.Timing] {
        let presentation: [Int64] = [0, 125, 83, 42, 250, 208, 167, 375, 333, 292]
        let decode: [Int64?] = [nil, nil, 0, 42, 83, 125, 167, 208, 250, 292]
        return zip(presentation, decode).map { .init(presentation: $0, decode: $1) }
    }

    @Test func fillsOnlyTheMissingPrefixAndKeepsEveryKnownDTSAndPTS() throws {
        let timings = fixture()
        let result = try Bootstrap.resolve(timings, timeBase: timeBase, frameRate: frameRate)
        #expect(result == [-83, -42, 0, 42, 83, 125, 167, 208, 250, 292])
        #expect(timings == fixture())
    }

    @Test func aKnownVariableRateClockIsNotRewritten() throws {
        let timings: [Bootstrap.Timing] = [.init(presentation: 10, decode: -10), .init(presentation: 100, decode: 10), .init(presentation: 500, decode: 100)]
        #expect(try Bootstrap.resolve(timings, timeBase: timeBase, frameRate: .init(numerator: 0, denominator: 0)) == [-10, 10, 100])
    }

    @Test func doesNotGuessThroughVariableCadenceOrMidstreamMissingDTS() {
        var timings = fixture()
        timings[5] = .init(presentation: 208, decode: 130)
        #expect(throws: Bootstrap.Failure.unsupportedDecodeClock) { try Bootstrap.resolve(timings, timeBase: timeBase, frameRate: frameRate) }
        timings = fixture()
        timings[5] = .init(presentation: 208, decode: nil)
        #expect(throws: Bootstrap.Failure.unsupportedDecodeClock) { try Bootstrap.resolve(timings, timeBase: timeBase, frameRate: frameRate) }
    }

    @Test func rejectsMissingPresentationOrTimestampSentinel() {
        for invalid: Bootstrap.Timing in [.init(presentation: nil, decode: 0), .init(presentation: Int64.min, decode: 0), .init(presentation: 0, decode: Int64.min)] {
            #expect(throws: Bootstrap.Failure.invalidTimestamp) { try Bootstrap.resolve([invalid], timeBase: timeBase, frameRate: frameRate) }
        }
    }

    @Test func requiresBoundedActualDecodeEvidence() {
        let timings = fixture()
        let cases: [[Bootstrap.Timing]] = [[], Array(timings.prefix(9)), Array(repeating: .init(presentation: 0, decode: nil), count: 64), Array(repeating: .init(presentation: 0, decode: 0), count: 65)]
        for invalid in cases {
            #expect(throws: Bootstrap.Failure.insufficientEvidence) { try Bootstrap.resolve(invalid, timeBase: timeBase, frameRate: frameRate) }
        }
    }

    @Test func refusesAnExcessivePrefixEvenWithKnownClocks() {
        let timings = (0..<26).map { index -> Bootstrap.Timing in
            let decode: Int64? = index < 17 ? nil : Int64((index - 17) * 42)
            return .init(presentation: Int64(index * 42), decode: decode)
        }
        #expect(throws: Bootstrap.Failure.insufficientEvidence) { try Bootstrap.resolve(timings, timeBase: timeBase, frameRate: frameRate) }
    }

    @Test func handlesFractionalFrameRatesWithoutAccumulatedIntegerFrameRounding() throws {
        let rate = Bootstrap.Rational(numerator: 30_000, denominator: 1_001)
        let timings = (0..<12).map { index -> Bootstrap.Timing in
            let decode = Int64((Double(index - 2) * 1_001 / 30).rounded())
            return .init(presentation: decode + 100, decode: index < 2 ? nil : decode)
        }
        let result = try Bootstrap.resolve(timings, timeBase: timeBase, frameRate: rate)
        #expect(result.prefix(3) == [-67, -33, 0])
        #expect(Array(result.dropFirst(2)) == timings.dropFirst(2).compactMap(\.decode))
    }

    @Test func rejectsNonIncreasingOrImpossibleLeadingDecodeClocks() {
        var timings = fixture()
        timings[3] = .init(presentation: 42, decode: 0)
        #expect(throws: Bootstrap.Failure.unsupportedDecodeClock) { try Bootstrap.resolve(timings, timeBase: timeBase, frameRate: frameRate) }
        timings = fixture()
        timings[0] = .init(presentation: -100, decode: nil)
        #expect(throws: Bootstrap.Failure.unsupportedDecodeClock) { try Bootstrap.resolve(timings, timeBase: timeBase, frameRate: frameRate) }
    }

    @Test func invalidOrUnresolvableRationalsFailClosed() {
        #expect(throws: Bootstrap.Failure.invalidTimeBase) { try Bootstrap.resolve(fixture(), timeBase: .init(numerator: 0, denominator: 1), frameRate: frameRate) }
        #expect(throws: Bootstrap.Failure.invalidFrameRate) { try Bootstrap.resolve(fixture(), timeBase: timeBase, frameRate: .init(numerator: 24, denominator: 0)) }
        #expect(throws: Bootstrap.Failure.unsupportedDecodeClock) { try Bootstrap.resolve(fixture(), timeBase: .init(numerator: 1, denominator: 24), frameRate: frameRate) }
    }

    @Test func arithmeticDoesNotWrapNearInt64Limits() {
        let timings = (0..<10).map { Bootstrap.Timing(presentation: Int64.max, decode: $0 < 2 ? nil : Int64.max - 7 + Int64($0 - 2)) }
        #expect(throws: Bootstrap.Failure.overflow) { try Bootstrap.resolve(timings, timeBase: timeBase, frameRate: frameRate) }
    }
}
