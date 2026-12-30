import Foundation
import Testing
@testable import VPStudio

@Suite("Native video access-point signaling")
struct NativeVideoAccessPointTests {
    typealias Point = NativeVideoAccessPoint
    typealias Codec = Point.Format.Codec

    @Test(arguments: [1, 2, 4])
    func allSupportedLengthWidthsDistinguishAVCIDRFromOrdinarySlices(width: Int) throws {
        let format = try configured(.h264, width: width)
        #expect(classify(packet([[0x65, 0x80]], width: width), format) == .idr)
        for type in 1...4 {
            #expect(classify(packet([[0x60 | UInt8(type), 0x80]], width: width), format) == .other)
        }
    }

    @Test(arguments: [1, 2, 4])
    func HEVCCRANeverBecomesIDRJustBecauseItIsARandomAccessPoint(width: Int) throws {
        let format = try configured(.hevc, width: width)
        for type in [19, 20] { #expect(classify(packet([hevc(type)], width: width), format) == .idr) }
        #expect(classify(packet([hevc(21)], width: width), format) == .cra)
        for type in [0, 1, 6, 8, 16, 17, 18] {
            #expect(classify(packet([hevc(type)], width: width), format) == .other)
        }
    }

    @Test func parameterSetsSEIAndSeveralSamePictureSlicesDoNotHideTheCodedAccessType() throws {
        let avc = try configured(.h264)
        #expect(classify(packet([[0x67, 0x80], [0x68, 0x80], [0x06, 0x80], [0x65, 0x80], [0x65, 0x40]]), avc) == .idr)
        #expect(classify(packet([[0x67, 0x80], [0x68, 0x80]]), avc) == .unknown)
        let hevc = try configured(.hevc)
        #expect(classify(packet([Self.hevc(32), Self.hevc(33), Self.hevc(34), Self.hevc(39), Self.hevc(21), Self.hevc(21)]), hevc) == .cra)
    }

    @Test func aLateMalformedUnitCannotRetainAnEarlierIDRClassification() throws {
        for codec in [Codec.h264, .hevc] {
            let format = try configured(codec)
            let first = packet([codec == .h264 ? [0x65, 0x80] : hevc(20)])
            for tail in [[UInt8(0)], [0, 0, 0, 0], [0, 0, 0, 50, 1], [255, 255, 255, 255]] {
                #expect(classify(first + Data(tail), format) == .unknown)
            }
            #expect(classify(Data(), format) == .unknown)
            #expect(classify(packet([[0x65]]), format) == .unknown)
        }
    }

    @Test func mixedAccessUnitsReservedHeadersAndUnsupportedLayersFailClosed() throws {
        let avc = try configured(.h264)
        #expect(classify(packet([[0x65, 0x80], [0x61, 0x80]]), avc) == .unknown)
        #expect(classify(packet([[0x61, 0x80], [0x65, 0x80]]), avc) == .unknown)
        for header in [UInt8(0xE5), 0x05, 0x60, 0x71, 0x74, 0x7F] {
            #expect(classify(packet([[header, 0x80]]), avc) == .unknown)
        }
        let hevc = try configured(.hevc)
        #expect(classify(packet([Self.hevc(19), Self.hevc(20)]), hevc) == .unknown)
        #expect(classify(packet([Self.hevc(21), Self.hevc(20)]), hevc) == .unknown)
        for unit in [[UInt8(40), 0, 0x80], [40, 2, 0x80], [41, 1, 0x80], [40, 9, 0x80], [0xA8, 1, 0x80], Self.hevc(22), Self.hevc(63)] {
            #expect(classify(packet([unit]), hevc) == .unknown)
        }
    }

    @Test func aValidatedDolbyVisionTrackStillNeedsAnIDRAndExactlyOneRPU() throws {
        let metadata: [UInt8] = [0x7c, 1, 0x19, 0, 0, 0, 0, 0, 0x80]
        let format = try #require(configuration(.hevc, width: 4).withUnsafeBytes {
            Point.Format(codec: .hevc, configuration: $0, requiresDolbyVisionRPU: true)
        })
        #expect(classify(packet([hevc(20), metadata]), format) == .idr)
        #expect(classify(packet([hevc(21), metadata]), format) == .cra)
        #expect(classify(packet([hevc(20)]), format) == .unknown)
        #expect(classify(packet([hevc(20), metadata, metadata]), format) == .unknown)
        #expect(classify(packet([hevc(20), metadata, hevc(63)]), format) == .unknown)
        #expect(classify(packet([hevc(20), metadata]), try configured(.hevc)) == .unknown)
    }

    @Test func configurationAndUnitCountLimitsDoNotInventAnAccessPoint() throws {
        for codec in [Codec.h264, .hevc] {
            for size in 0..<(codec == .h264 ? 7 : 23) {
                #expect(format(codec, configuration: Data(repeating: 1, count: size)) == nil)
            }
            var invalid = configuration(codec, width: 4); invalid[0] = 0
            #expect(format(codec, configuration: invalid) == nil)
            #expect(format(codec, configuration: configuration(codec, width: 3)) == nil)
            let value = try configured(codec)
            let unit = codec == .h264 ? [UInt8(0x65), 0x80] : hevc(20)
            #expect(classify(packet(Array(repeating: unit, count: 1_024)), value) == .idr)
            #expect(classify(packet(Array(repeating: unit, count: 1_025)), value) == .unknown)
        }
    }

    @Test func arbitrarySmallPacketsHaveOnlyBoundedOutcomes() throws {
        let avc = try configured(.h264), hevc = try configured(.hevc)
        var seed: UInt64 = 0x6E61_7469_7665
        for length in 0...256 {
            var bytes = Data()
            for _ in 0..<length { seed = seed &* 6_364_136_223_846_793_005 &+ 1; bytes.append(UInt8(truncatingIfNeeded: seed >> 32)) }
            #expect(classify(bytes, avc) == .unknown)
            #expect(classify(bytes, hevc) == .unknown)
        }
    }

    private func configured(_ codec: Codec, width: Int = 4) throws -> Point.Format {
        try #require(format(codec, configuration: configuration(codec, width: width)))
    }
    private func format(_ codec: Codec, configuration: Data) -> Point.Format? {
        configuration.withUnsafeBytes { Point.Format(codec: codec, configuration: $0) }
    }
    private func configuration(_ codec: Codec, width: Int) -> Data {
        var bytes = Data(repeating: 0, count: codec == .h264 ? 7 : 23)
        bytes[0] = 1; bytes[codec == .h264 ? 4 : 21] = UInt8(width - 1)
        return bytes
    }
    private func classify(_ packet: Data, _ format: Point.Format) -> Point {
        packet.withUnsafeBytes { format.classify($0) }
    }
    private func hevc(_ type: Int) -> [UInt8] { Self.hevc(type) }
    private static func hevc(_ type: Int) -> [UInt8] { [UInt8(type << 1), 1, 0x80] }
    private func packet(_ units: [[UInt8]], width: Int = 4) -> Data {
        var result = Data()
        for unit in units {
            for shift in (0..<width).reversed() { result.append(UInt8(truncatingIfNeeded: unit.count >> (shift * 8))) }
            result.append(contentsOf: unit)
        }
        return result
    }
}
