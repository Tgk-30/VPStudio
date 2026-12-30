import Foundation
import Testing
@testable import VPStudio

@Suite("Native audio sample-clock anchors")
struct NativeAudioSourceClockPolicyTests {
    @Test func trueHDCodedTimingDistinguishesFramesSharingAContainerMillisecondAndUnwraps() throws {
        var clock = try NativeAudioSourceClock(kind: .trueHD, sampleRate: 48_000, timestampTolerance: 49, codecPrivate: Data())
        #expect(try clock.sampleTime(prefix: header(65_496), packetBytes: 8, approximateSample: 0) == 0)
        let anchor = try #require(clock.anchor)
        for sample: Int64 in [40, 80, 120, 160, 65_520, 65_560, 93_720, 93_760, 192_040, 172_800_040] {
            var cold = try NativeAudioSourceClock(kind: .trueHD, sampleRate: 48_000, timestampTolerance: 49, codecPrivate: Data(), anchor: anchor)
            let coarse = Int64((Double(sample) / 48).rounded()) * 48
            #expect(try cold.sampleTime(prefix: header(UInt16(truncatingIfNeeded: sample + 65_496)), packetBytes: 8, approximateSample: coarse) == sample)
        }
    }

    @Test func dtsUsesObservedCodedCadenceRatherThanRoundingEveryPacketIndependently() throws {
        var clock = try NativeAudioSourceClock(kind: .dts, sampleRate: 48_000, timestampTolerance: 49, codecPrivate: Data())
        #expect(try clock.sampleTime(prefix: Data(), packetBytes: 100, approximateSample: 0) == 0)
        try clock.observe(frameSamples: 512)
        let anchor = try #require(clock.anchor)
        var cold = try NativeAudioSourceClock(kind: .dts, sampleRate: 48_000, timestampTolerance: 49, codecPrivate: Data(), anchor: anchor)
        #expect(try cold.sampleTime(prefix: Data(), packetBytes: 100, approximateSample: 189_936) == 189_952)
    }

    @Test func flacUsesItsFrameOrSampleNumberIncludingMultiByteAndVariableBlocks() throws {
        let metadata = Data([4, 0, 4, 0] + [UInt8](repeating: 0, count: 30))
        var fixed = try NativeAudioSourceClock(kind: .flac, sampleRate: 96_000, timestampTolerance: 97, codecPrivate: metadata)
        #expect(try fixed.sampleTime(prefix: Data([255, 248, 0, 0, 0, 0]), packetBytes: 20, approximateSample: 0) == 0)
        #expect(try fixed.sampleTime(prefix: Data([255, 248, 0, 0, 194, 183, 0]), packetBytes: 20, approximateSample: 187_392) == 183 * 1_024)
        var variable = try NativeAudioSourceClock(kind: .flac, sampleRate: 96_000, timestampTolerance: 97, codecPrivate: metadata)
        _ = try variable.sampleTime(prefix: Data([255, 249, 0, 0, 0, 0]), packetBytes: 20, approximateSample: 0)
        #expect(try variable.sampleTime(prefix: Data([255, 249, 0, 0, 194, 183, 0]), packetBytes: 20, approximateSample: 192) == 183)
    }

    @Test func malformedHeadersUnboundedAnchorsAndClockDiscontinuitiesFailClosed() throws {
        var clock = try NativeAudioSourceClock(kind: .trueHD, sampleRate: 48_000, timestampTolerance: 49, codecPrivate: Data())
        _ = try clock.sampleTime(prefix: header(65_496), packetBytes: 8, approximateSample: 0)
        for value in [Int64.min, Int64.max, 2_000] {
            expectFailure { try clock.sampleTime(prefix: header(0), packetBytes: 8, approximateSample: value) }
        }
        expectFailure { try clock.sampleTime(prefix: Data(), packetBytes: 8, approximateSample: 0) }
        expectFailure { try clock.sampleTime(prefix: header(40), packetBytes: 9, approximateSample: 0) }
        let bad = NativeAudioSourceClock.Anchor(kind: .trueHD, sampleRate: 48_000, sourceSample: Int64.min, codedSample: 0)
        do { _ = try NativeAudioSourceClock(kind: .trueHD, sampleRate: 48_000, timestampTolerance: 49, codecPrivate: Data(), anchor: bad); Issue.record("Unbounded anchor accepted") } catch {}
    }

    private func header(_ timing: UInt16) -> Data { Data([0, 4, UInt8(timing >> 8), UInt8(timing & 255), 248, 114, 111, 186]) }
    private func expectFailure(_ operation: () throws -> Int64) { do { _ = try operation(); Issue.record("Invalid source clock accepted") } catch {} }
}
