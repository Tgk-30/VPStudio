import Foundation
import Libavutil
import Testing
@testable import VPStudio

/// The AV1 fields VideoToolbox must be told. Bytes are from real encodes
/// (SVT-AV1, aomenc); no decoder and no fixture file.
@Suite("AV1 stream reader")
struct NativeAV1StreamTests {
    private static func data(_ hex: String) -> Data {
        var bytes: [UInt8] = [], digits = Array(hex)
        while digits.count >= 2 { bytes.append(UInt8(String(digits.prefix(2)), radix: 16)!); digits.removeFirst(2) }
        return Data(bytes)
    }

    private static func header(_ hex: String) throws -> NativeAV1Stream.SequenceHeader {
        try #require(data(hex).withUnsafeBytes { NativeAV1Stream.sequenceHeader(in: $0) }).header
    }

    private static let hdr10 = "0a0f0200002d2a67fd9e017c2848804820"
    private static let small = "0a0b0000000cc5016836be4010"

    @Test func filmsReportTheirDepthColourAndRange() throws {
        let hdr10 = try Self.header(Self.hdr10)
        #expect((hdr10.width, hdr10.height, hdr10.bitDepth) == (1_280, 720, 10))
        #expect((hdr10.primaries, hdr10.transfer, hdr10.matrix) == (9, 16, 9))
        #expect(!hdr10.fullRange && hdr10.spatialLayers == 1 && hdr10.softwareReason == nil)
        let hlg = try Self.header("0a0f0200002d2a67fd9e017c2848904820")
        #expect((hlg.primaries, hlg.transfer, hlg.matrix) == (9, 18, 9))
        let sdr = try Self.header("0a0f0200002d2a67fd9e017c0808080820")
        #expect((sdr.bitDepth, sdr.primaries, sdr.transfer, sdr.matrix) == (8, 1, 1, 1))
        let odd = try Self.header(Self.small)
        #expect((odd.width, odd.height, odd.bitDepth, odd.primaries) == (641, 361, 8, 2))
        #expect(try Self.header("0a0c0200002d6a67fd9e357ce420").fullRange, "a full-range film says so")
    }

    @Test func filmsTheHardwareCannotShowSayWhy() throws {
        let layout = try Self.header("0a0b2000000cc4ff6736be4080")
        #expect(layout.profile == 1 && !layout.subsamplingX && layout.softwareReason == "full colour resolution")
        #expect(try Self.header("0a0b4000000cc4ff6736be58c2").softwareReason == "twelve bit")
        #expect(try Self.header("0a0b0000000cc4ff6736be4880").softwareReason == "monochrome picture")
    }

    /// A header written bit by bit: 640x360, no optional tools.
    private struct Writer {
        var bits = ""
        mutating func add(_ value: Int, _ count: Int) {
            let digits = String(value, radix: 2)
            bits += String(repeating: "0", count: count - digits.count) + digits
        }

        /// Everything after the operating points.
        func finished() throws -> NativeAV1Stream.SequenceHeader {
            var all = self
            all.add(9, 4); all.add(8, 4); all.add(639, 10); all.add(359, 9)
            all.add(0, 1); all.add(0, 3); all.add(0, 4); all.add(0, 1); all.add(1, 1); all.add(1, 1); all.add(0, 3)
            all.add(0, 1); all.add(0, 1); all.add(0, 1); all.add(0, 1); all.add(0, 2); all.add(0, 1); all.add(0, 1); all.add(1, 1)
            while all.bits.count % 8 != 0 { all.bits += "0" }
            let payload = stride(from: 0, to: all.bits.count, by: 8).map { UInt8(all.bits.dropFirst($0).prefix(8), radix: 2)! }
            let unit = Data([0x0a, UInt8(payload.count)] + payload)
            return try #require(unit.withUnsafeBytes { NativeAV1Stream.sequenceHeader(in: $0) }).header
        }
    }

    /// Two spatial layers in the first operating point (0x301), one in the second.
    @Test func layeredFilmsStayOnSoftware() throws {
        var writer = Writer()
        writer.add(0, 3); writer.add(0, 1); writer.add(0, 1)       // profile, still, reduced
        writer.add(0, 1); writer.add(0, 1); writer.add(1, 5)       // no timing, no delays, two operating points
        writer.add(0x301, 12); writer.add(5, 5); writer.add(0x101, 12); writer.add(5, 5)
        let header = try writer.finished()
        #expect((header.width, header.height, header.spatialLayers) == (640, 360, 2))
        #expect(header.softwareReason == "several spatial layers")
    }

    /// The picture interval is a number of its own length: 1, 4, and the
    /// largest, which is 32 zeros and a one. What follows must still line up.
    @Test(arguments: ["1", "00100", String(repeating: "0", count: 32) + "1"])
    func aFilmWithATimingIntervalIsReadInFull(interval: String) throws {
        var writer = Writer()
        writer.add(0, 3); writer.add(0, 1); writer.add(0, 1)       // profile, still, reduced
        writer.add(1, 1); writer.add(1, 32); writer.add(24, 32); writer.add(1, 1) // timing, equal intervals
        writer.bits += interval
        writer.add(0, 1); writer.add(0, 1); writer.add(0, 5)       // no decoder model, no delays, one operating point
        writer.add(0x101, 12); writer.add(5, 5)
        let header = try writer.finished()
        #expect((header.width, header.height, header.level) == (640, 360, 5))
        #expect((header.spatialLayers, header.bitDepth, header.softwareReason) == (1, 8, nil))
    }

    /// Zeros to the end of the data end the reading; nothing loops or traps.
    @Test func anIntervalThatNeverEndsGivesNoHeader() {
        // Timing present, equal intervals, then zeros only.
        let payload = Data([0x04, 0, 0, 0, 0x04, 0, 0, 0, 0x62, 0, 0, 0, 0, 0, 0, 0])
        #expect(payload.withUnsafeBytes { NativeAV1Stream.SequenceHeader($0) } == nil)
    }

    /// Every record starts with the four bytes the encoder's own `av1C` has.
    @Test(arguments: ["81054c00" + hdr10, "81050c00" + "0a0f0200002d2a67fd9e017c0808080820",
                      "810c4c00" + "0a0f02000062977dff0de017c284880482", "81000d00" + "0a0e0200000521e7f66017c080808092"])
    func aRecordIsRebuiltFromItsSequenceHeader(record: String) throws {
        let whole = Self.data(record)
        let packet = Data([0x12, 0x00]) + whole.dropFirst(4) + Data([0x32, 0x02, 0xff, 0xff])
        // Whole in the container; its first four bytes only (aomenc's WebM); a bare header (AVI); nothing.
        for extradata in [whole, whole.prefix(4), whole.dropFirst(4), Data()] {
            let built = try #require(packet.withUnsafeBytes { NativeAV1Stream.record(extradata: Data(extradata), packet: $0) })
            #expect(built.record == whole)
            _ = try NativeAV1Configuration(built.record)
        }
    }

    @Test func damagedOrMissingHeadersGiveNoRecord() {
        let header = Self.data(Self.hdr10)
        for bytes in [Data(), Data([0x0a]), Data([0x0a, 0x0f]) + header.dropFirst(2).prefix(5), Data([0x8a, 0x00]), Data([0x0a, 0x02, 0, 0]),
                      Data([0x0a, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff])] {
            #expect(bytes.withUnsafeBytes { NativeAV1Stream.record(extradata: Data(), packet: $0) } == nil)
        }
        let start = Data([0x81, 0x05, 0x4c, 0x00])
        #expect(Data().withUnsafeBytes { NativeAV1Stream.record(extradata: start, packet: $0) } == nil)
    }

    /// The film's own mastering and light level units, in dav1d's scales.
    @Test func hdrMetadataInTheFilmReachesTheSameBytesAsTheContainers() throws {
        var hdr = NativeAV1Stream.HDRMetadata()
        Data([1, 0x03, 0xe8, 0x01, 0x90]).withUnsafeBytes { hdr.read($0) }
        let light = try #require(hdr.light)
        #expect((light.MaxCLL, light.MaxFALL) == (1_000, 400))
        // P3 primaries (R, G, B), D65, 1000 nits (24.8), 0.0001 nits (18.14, rounds to 2 of 16384).
        func fixed(_ value: Double, _ scale: Double, _ count: Int) -> [UInt8] {
            let whole = UInt32((value * scale).rounded())
            return (0..<count).map { UInt8(whole >> (8 * UInt32(count - 1 - $0)) & 255) }
        }
        let chromaticities = [0.68, 0.32, 0.265, 0.69, 0.15, 0.06, 0.3127, 0.329]
        let payload = [2] + chromaticities.flatMap { fixed($0, 65_536, 2) } + fixed(1_000, 256, 4) + fixed(0.0001, 16_384, 4)
        Data(payload).withUnsafeBytes { hdr.read($0) }
        var mastering = try #require(hdr.mastering)
        let raw = withUnsafeBytes(of: &mastering) { Data($0) }
        let volume = try #require(NativeEngineVideoFormat.masteringDisplayColourVolume(raw))
        // Green first, in units of 0.00002.
        #expect([UInt8](volume.prefix(4)) == [0x33, 0xc2, 0x86, 0xc4])
        #expect([UInt8](volume[16..<20]) == [0x00, 0x98, 0x96, 0x80])
        Data([2, 1, 2, 3]).withUnsafeBytes { hdr.read($0) }
        #expect(hdr.mastering?.max_luminance.num == 256_000, "a cut-off unit changes nothing")
    }
}
