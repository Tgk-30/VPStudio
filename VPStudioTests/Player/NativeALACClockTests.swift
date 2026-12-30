import Foundation
import Testing
@testable import VPStudio

@Suite("Native ALAC source clock")
struct NativeALACClockTests {
    private let cookie = Data([
        0, 0, 0, 36, 0x61, 0x6C, 0x61, 0x63, 0, 0, 0, 0,
        0, 0, 0x10, 0, 0, 24, 40, 10, 14, 2, 0, 0,
        0, 0, 0x60, 4, 0, 0x20, 0x4C, 0xC0, 0, 0, 0xAC, 0x44,
    ])

    @Test func coldReadsUseTheOriginalSampleGridAndVerifyTheExplicitShortTail() throws {
        let full = Data([0x20, 0, 0])
        let tail = Data([0x20, 0, 0x10, 0, 0, 6, 0xE0]) // Explicit 880 samples.
        var initial = try NativeAudioSourceClock(kind: .alac, sampleRate: 44_100, timestampTolerance: 46, codecPrivate: cookie)
        #expect(try initial.sampleTime(prefix: full, packetBytes: 400, approximateSample: 0) == 0)
        #expect(initial.hasPendingVerifiedFrame && initial.alacPacketSamples == 4_096)
        #expect(throws: (any Error).self) { try initial.observe(frameSamples: 4_095, sampleTime: 0) }
        try initial.observe(frameSamples: 4_096, sampleTime: 0)
        #expect(!initial.hasPendingVerifiedFrame)
        let anchor = try #require(initial.anchor)
        #expect(anchor.frameSamples == 4_096 && anchor.codedSample == nil)
        var cold = try NativeAudioSourceClock(kind: .alac, sampleRate: 44_100, timestampTolerance: 46,
                                             codecPrivate: cookie, anchor: anchor)
        #expect(throws: (any Error).self) {
            _ = try cold.sampleTime(prefix: full, packetBytes: 400, approximateSample: 409_660)
        }
        #expect(try cold.sampleTime(prefix: full, packetBytes: 400, approximateSample: 409_620) == 409_600)
        try cold.observe(frameSamples: 4_096, sampleTime: 409_600)
        #expect(try cold.sampleTime(prefix: tail, packetBytes: 100, approximateSample: 413_700) == 413_696)
        #expect(cold.alacPacketSamples == 880 && cold.alacTailSeen)
        try cold.observe(frameSamples: 880, sampleTime: 413_696)
        #expect(throws: (any Error).self) {
            _ = try cold.sampleTime(prefix: full, packetBytes: 400, approximateSample: 417_792)
        }
    }

    @Test func malformedCookiesPacketHeadersAndMismatchedTrackMetadataAreRejected() throws {
        let header = try NativeALACConfiguration(Data(cookie.suffix(24)))
        #expect(header.matchesDemuxCookie(cookie))
        var changed = cookie
        changed[18] ^= 1
        #expect(!header.matchesDemuxCookie(changed))
        for (index, value): (Int, UInt8) in [(3, 35), (4, 0), (8, 1), (12, 1), (16, 1), (17, 32), (21, 4), (24, 1), (35, 0)] {
            var malformed = cookie
            malformed[index] = value
            #expect(throws: NativeALACConfiguration.Failure.self) { _ = try NativeALACConfiguration(malformed) }
        }
        for (prefix, size) in [(Data([0, 0, 0]), 20), (Data([0x20, 0, 0x10]), 6),
                               (Data([0x20, 0, 0x10, 0, 0, 0, 0]), 7), (Data([0x20, 0, 0]), 25_000)] {
            #expect(throws: NativeALACConfiguration.Failure.self) { _ = try header.packetSamples(prefix: prefix, packetBytes: size) }
        }
        func track(channels: Int = 2, depth: Int? = 24, rate: Double = 44_100,
                   output: Double? = nil, delay: Int64 = 0, preroll: Int64 = 0) -> NativeMatroskaCueCatalog.Track {
            .init(number: 2, type: 2, codecID: "A_ALAC", codecPrivate: cookie, codecDelayNanoseconds: delay,
                  seekPreRollNanoseconds: preroll, audioChannels: channels, audioBitDepth: depth,
                  audioSampleRate: rate, audioOutputSampleRate: output)
        }
        try header.validateMatroska(track(), sampleRate: 44_100, channels: 2)
        try header.validateMatroska(track(depth: nil, output: 44_100), sampleRate: 44_100, channels: 2)
        for invalid in [track(channels: 1), track(depth: 16), track(rate: 48_000),
                        track(output: 48_000), track(delay: 1), track(preroll: 1)] {
            #expect(throws: NativeALACConfiguration.Failure.self) {
                try header.validateMatroska(invalid, sampleRate: 44_100, channels: 2)
            }
        }
    }

    @Test(arguments: [88_200, 96_000, 176_400, 192_000])
    func highRateCookiesRetainTheCodedClockAndRejectADeclaredOutputOverride(rate: Int32) throws {
        var coded = cookie
        withUnsafeBytes(of: rate.bigEndian) { coded.replaceSubrange(32..<36, with: $0) }
        let header = try NativeALACConfiguration(coded)
        #expect(header.sampleRate == rate)
        let tolerance = Int64((rate + 999) / 1_000) + 1
        var clock = try NativeAudioSourceClock(kind: .alac, sampleRate: rate, timestampTolerance: tolerance, codecPrivate: coded)
        let packet = Data([0x20, 0, 0])
        #expect(try clock.sampleTime(prefix: packet, packetBytes: 400, approximateSample: 0) == 0)
        try clock.observe(frameSamples: 4_096, sampleTime: 0)
        let anchor = try #require(clock.anchor)
        var later = try NativeAudioSourceClock(kind: .alac, sampleRate: rate, timestampTolerance: tolerance,
                                              codecPrivate: coded, anchor: anchor)
        #expect(try later.sampleTime(prefix: packet, packetBytes: 400, approximateSample: 409_600 + tolerance) == 409_600)
        try later.observe(frameSamples: 4_096, sampleTime: 409_600)
        let track = NativeMatroskaCueCatalog.Track(
            number: 2, type: 2, codecID: "A_ALAC", codecPrivate: Data(coded.suffix(24)),
            audioChannels: 2, audioBitDepth: 24, audioSampleRate: Double(rate), audioOutputSampleRate: 48_000
        )
        #expect(throws: NativeALACConfiguration.Failure.self) {
            try header.validateMatroska(track, sampleRate: rate, channels: 2)
        }
    }

    @Test(arguments: [UInt32(176_399), 192_001, 384_000])
    func unsupportedRatesAreNotCoercedIntoTheNativeClock(rate: UInt32) {
        var coded = cookie
        withUnsafeBytes(of: rate.bigEndian) { coded.replaceSubrange(32..<36, with: $0) }
        #expect(throws: NativeALACConfiguration.Failure.self) { _ = try NativeALACConfiguration(coded) }
    }
}
