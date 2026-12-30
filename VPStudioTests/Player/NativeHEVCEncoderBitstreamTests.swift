import CoreMedia
import Foundation
import Libavcodec
import Testing
@testable import VPStudio

@Suite("Native encoded HEVC framing", .serialized)
struct NativeHEVCEncoderBitstreamTests {
    @Test func encoderStartCodesBecomeLengthsWithoutChangingCodedBytes() throws {
        let idr = Data([40, 1, 128, 7, 0, 0, 3, 1, 9]), user = Data([78, 1, 5, 1, 8, 128])
        let original = Self.annex([user, idr])
        let result = try NativeHEVCEncoderBitstream.sample(original)
        #expect(result == Self.lengths([user, idr]))
        #expect(original == Self.annex([user, idr]))
        let format = try #require(Self.configurationForLayout().withUnsafeBytes {
            NativeVideoAccessPoint.Format(codec: .hevc, configuration: $0)
        })
        #expect(result.withUnsafeBytes { format.classify($0) } == .idr)
    }

    @Test func malformedFramingLayersTemporalHeadersAndBoundsAreRejected() {
        let picture = Data([40, 1, 128])
        let inputs = [Data(), Data([0, 0, 1]) + picture, Data([1, 0, 0, 0, 1]) + picture,
            Self.annex([Data([38, 1, 128, 0, 0, 1, 128])]), Self.annex([Data([40, 0, 128])]), Self.annex([Data([41, 9, 128])]),
            Self.annex([Data([168, 1, 128])]), Self.annex([picture]) + Data([0, 0, 0, 1]),
            Self.annex(Array(repeating: picture, count: 1_025)), Data(repeating: 1, count: 16 * 1_024 * 1_024 + 1)]
        for input in inputs {
            #expect(throws: (any Error).self) { try NativeHEVCEncoderBitstream.sample(input) }
        }
        #expect(throws: (any Error).self) { try NativeHEVCEncoderBitstream.configuration(Self.annex([picture])) }
        #expect(throws: (any Error).self) { try NativeHEVCEncoderBitstream.configuration(Data(repeating: 0, count: 65_537)) }
    }

    @Test(arguments: ["NativeMediaOpenGOPHEVCClock", "NativeMedia4KHDR10Clock", "NativeMedia4KHLGClock"])
    func realParameterSetsProduceNativeConfigurationWithoutInventedProfile(resource: String) async throws {
        try await Task.detached {
            let url = try #require(Bundle(for: EncodedHEVCBundleMarker.self).url(forResource: resource, withExtension: "mkv"))
            let input = try NativeMediaInput(reader: NativeMediaFileReader(url: url))
            let original = try input.withContext { context -> Data in
                let parameters = try #require(context.pointee.streams[0]?.pointee.codecpar)
                let bytes = try #require(parameters.pointee.extradata)
                return Data(bytes: bytes, count: Int(parameters.pointee.extradata_size))
            }
            let sets = try Self.parameters(original)
            let result = try NativeHEVCEncoderBitstream.configuration(Self.annex(sets))
            let metadata = Data([124, 1, 128]), picture = Data([38, 1, 128])
            let actualSample = Self.annex(sets + [picture, metadata])
            #expect(try Self.parameters(NativeHEVCEncoderBitstream.configurationFromSample(actualSample)) == sets)
            let expected = try NativeHEVCEncoderBitstream.sample(Self.annex([picture, metadata]))
            let framed = try NativeHEVCEncoderBitstream.sample(actualSample)
            let policy = try NativeHEVCParameterSets(configuration: result)
            #expect(try framed.withUnsafeBytes { try policy.normalized($0) } == expected)

            #expect(result[1] & 31 == original[1] & 31)
            #expect(result[17] & 7 == original[17] & 7 && result[18] & 7 == original[18] & 7)
            #expect(try Self.parameters(result) == sets)
            let format = try #require(result.withUnsafeBytes { NativeVideoAccessPoint.Format(codec: .hevc, configuration: $0) })
            let packet = try NativeHEVCEncoderBitstream.sample(Self.annex([Data([40, 1, 128])]))
            #expect(packet.withUnsafeBytes { format.classify($0) } == .idr)
            #expect(expected.withUnsafeBytes { format.classify($0) } == .unknown)
            #expect(try NativeHEVCEncoderBitstream.accessPoint(Self.annex([picture, metadata]), format: format) == .idr)
            #expect(try NativeHEVCEncoderBitstream.accessPoint(Self.annex([Data([2, 1, 128]), metadata]), format: format) == .other)

        }.value
    }

    private static func configurationForLayout() throws -> Data {
        var data = Data(repeating: 0, count: 23)
        data[0] = 1; data[21] = 3
        return data
    }

    private static func parameters(_ configuration: Data) throws -> [Data] {
        try #require(configuration.count >= 23)
        var offset = 23, result: [Data] = []
        for _ in 0..<configuration[22] {
            try #require(offset + 3 <= configuration.count)
            let type = configuration[offset] & 63, count = Int(configuration[offset + 1]) * 256 + Int(configuration[offset + 2])
            offset += 3
            for _ in 0..<count {
                try #require(offset + 2 <= configuration.count)
                let size = Int(configuration[offset]) * 256 + Int(configuration[offset + 1]); offset += 2
                try #require(size >= 3 && size <= configuration.count - offset)
                if [32, 33, 34].contains(type) { result.append(configuration.subdata(in: offset..<(offset + size))) }
                offset += size
            }
        }
        return result
    }

    private static func annex(_ units: [Data]) -> Data { units.reduce(into: Data()) { $0 += Data([0, 0, 0, 1]) + $1 } }
    private static func lengths(_ units: [Data]) -> Data {
        units.reduce(into: Data()) { result, unit in
            for shift in [24, 16, 8, 0] { result.append(UInt8(truncatingIfNeeded: unit.count >> shift)) }
            result += unit
        }
    }
}

private final class EncodedHEVCBundleMarker: NSObject {}
