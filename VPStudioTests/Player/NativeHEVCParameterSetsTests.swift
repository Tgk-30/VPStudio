import Foundation
import Testing
@testable import VPStudio

@Suite("Native hvc1 exact parameter normalization", .serialized)
struct NativeHEVCParameterSetsTests {
    private static let vps = Data([64, 1, 12]), sps = Data([66, 1, 1]), pps = Data([68, 1, 128])
    private static let mastering = Data([78, 1, 137, 24] + Array(repeating: 1, count: 24) + [128])
    private static let light = Data([78, 1, 144, 4, 3, 232, 1, 144, 128])
    private static let user = Data([78, 1, 5, 1, 7, 128]), dynamic = Data([78, 1, 4, 1, 8, 128])
    private static let picture = Data([40, 1, 128, 31, 12])

    @Test func onlyExactConfiguredParametersAndStaticMetadataAreRemoved() throws {
        let value = try NativeHEVCParameterSets(configuration: Self.configuration())
        let original = Self.packet([Self.vps, Self.sps, Self.pps, Self.mastering, Self.light, Self.user, Self.dynamic, Self.picture])
        let result = try original.withUnsafeBytes { try value.normalized($0) }
        #expect(result == Self.packet([Self.user, Self.dynamic, Self.picture]))
        #expect(original == Self.packet([Self.vps, Self.sps, Self.pps, Self.mastering, Self.light, Self.user, Self.dynamic, Self.picture]))
    }

    @Test func ordinaryPicturesKeepTheirOriginalAllocationAndPayload() throws {
        let value = try NativeHEVCParameterSets(configuration: Self.configuration())
        for nals in [[Self.picture], [Self.user, Self.dynamic, Self.picture]] {
            #expect(try Self.packet(nals).withUnsafeBytes { try value.normalized($0) } == nil)
        }
    }

    @Test func ambientEnvironmentIsUnescapedAndConflictingUpdatesAreRefused() throws {
        let ambient = Data([78, 1, 148, 8, 0, 0, 3, 1, 58, 61, 19, 64, 66, 128])
        let identical = try NativeHEVCParameterSets(configuration: Self.configuration(extraSEI: [ambient, ambient]),
                                                    checksAmbientEnvironment: true)
        #expect(identical.ambientEnvironment == Data([0, 0, 1, 58, 61, 19, 64, 66]))
        #expect(try Self.packet([ambient, Self.picture]).withUnsafeBytes { try identical.normalized($0) } == nil)

        var changed = ambient; changed[8] = 59
        #expect(throws: NativeHEVCParameterSets.Failure.changedConfiguration) {
            try Self.packet([changed, Self.picture]).withUnsafeBytes { try identical.normalized($0) }
        }
        #expect(throws: NativeHEVCParameterSets.Failure.invalidConfiguration) {
            try NativeHEVCParameterSets(configuration: Self.configuration(extraSEI: [ambient, changed]), checksAmbientEnvironment: true)
        }
        var illegalEscape = ambient; illegalEscape[7] = 4
        var illegalChromaticity = ambient; illegalChromaticity[9] = 255
        for invalid in [Data(ambient.dropLast()), illegalEscape, illegalChromaticity] {
            #expect(throws: NativeHEVCParameterSets.Failure.invalidConfiguration) {
                try NativeHEVCParameterSets(configuration: Self.configuration(extraSEI: [invalid]), checksAmbientEnvironment: true)
            }
        }
    }

    @Test func changedParametersCannotReuseAnOldInitialization() throws {
        let value = try NativeHEVCParameterSets(configuration: Self.configuration())
        let changed = Self.packet([Data([66, 1, 2]), Self.picture])
        #expect(throws: NativeHEVCParameterSets.Failure.changedConfiguration) { try changed.withUnsafeBytes { try value.normalized($0) } }
        let metadata = Data([78, 1, 144, 4, 3, 231, 1, 144, 128])
        #expect(try Self.packet([metadata, Self.picture]).withUnsafeBytes { try value.normalized($0) } == nil)
    }

    @Test func malformedOrHeaderOnlyPacketsCannotPublishEmptySamples() throws {
        let value = try NativeHEVCParameterSets(configuration: Self.configuration())
        for bytes in [Data(), Data([0, 0, 0]), Data([255, 255, 255, 255, 40, 1]), Self.packet([Data([40, 0, 128])]),
                      Self.packet([Self.vps, Self.sps, Self.pps, Self.mastering, Self.light])] {
            #expect(throws: (any Error).self) { try bytes.withUnsafeBytes { try value.normalized($0) } }
        }
    }

    @Test func configurationAndLengthPrefixesAreBounded() throws {
        let bytes = Self.configuration()
        for end in 0..<bytes.count {
            #expect(throws: (any Error).self) { try NativeHEVCParameterSets(configuration: bytes.prefix(end)) }
        }
        var badVersion = bytes; badVersion[0] = 0
        var badWidth = bytes; badWidth[21] = 2
        for bad in [badVersion, badWidth, bytes + Data([0]), Data(repeating: 0, count: 1_024 * 1_024 + 1)] {
            #expect(throws: (any Error).self) { try NativeHEVCParameterSets(configuration: bad) }
        }
        for width in [1, 2, 4] {
            let value = try NativeHEVCParameterSets(configuration: Self.configuration(width: width))
            let actual = try Self.packet([Self.vps, Self.picture], width: width).withUnsafeBytes { try value.normalized($0) }
            #expect(actual == Self.packet([Self.picture], width: width))
        }
        let prefixed = Data([0, 0, 0]) + bytes
        #expect(throws: Never.self) { try NativeHEVCParameterSets(configuration: prefixed.dropFirst(3)) }
    }

    private static func packet(_ nals: [Data], width: Int = 4) -> Data {
        nals.reduce(into: Data()) { result, nal in
            for shift in (0..<width).reversed() { result.append(UInt8(truncatingIfNeeded: nal.count >> (shift * 8))) }
            result += nal
        }
    }

    private static func configuration(width: Int = 4, extraSEI: [Data] = []) -> Data {
        var bytes = Data(repeating: 0, count: 23)
        bytes[0] = 1; bytes[21] = UInt8(width - 1); bytes[22] = 4
        for nals in [[vps], [sps], [pps], [mastering, light, user] + extraSEI] {
            bytes.append(nals[0][0] >> 1 & 63); bytes.append(0); bytes.append(UInt8(nals.count))
            for nal in nals { bytes.append(UInt8(nal.count >> 8)); bytes.append(UInt8(nal.count & 255)); bytes += nal }
        }
        return bytes
    }
}
