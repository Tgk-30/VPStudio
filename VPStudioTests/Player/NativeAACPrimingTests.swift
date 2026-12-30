import Foundation
import Testing
@testable import VPStudio

@Suite("Explicit AAC fragmented decoder preroll")
struct NativeAACPrimingTests {
    @Test func preservesActualClockAndPayloadWhileUpdatingTheMediaOffset() throws {
        let source = fragment()
        let result = try NativeAACPriming.addingDecoderPreroll(to: source, maximumBytes: source.count + 54)
        #expect(result.count == source.count + 54)
        #expect(try NativeFragmentTiming(fragment: result) == NativeFragmentTiming(fragment: source))
        #expect(result.suffix(24) == source.suffix(24))
        let run = try #require(result.range(of: Data("trun".utf8)))
        let offset = result[(run.upperBound + 8)..<(run.upperBound + 12)].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        #expect(offset == 108 + 54)
        #expect(result.range(of: Data("sgpd".utf8)) != nil && result.range(of: Data("sbgp".utf8)) != nil)
        let padded = Data([1, 2, 3]) + source
        #expect(try NativeAACPriming.addingDecoderPreroll(to: padded.dropFirst(3), maximumBytes: source.count + 54) == result)
    }

    @Test func malformedOffsetsDuplicateGroupsAndAmbiguousStructuresFailClosed() throws {
        let valid = fragment()
        let converted = try NativeAACPriming.addingDecoderPreroll(to: valid, maximumBytes: 4_096)
        for source in [fragment(offset: 0), fragment(offset: UInt32.max), fragment(offset: 124),
                       fragment(headerFlags: 8), converted, valid + box("free", Data()), valid + valid] {
            expectFailure { try NativeAACPriming.addingDecoderPreroll(to: source, maximumBytes: 4_096) }
        }
        for count in 0..<valid.count {
            expectFailure { try NativeAACPriming.addingDecoderPreroll(to: Data(valid.prefix(count)), maximumBytes: 4_096) }
        }
    }

    @Test func metadataGrowthIsPartOfTheConfiguredFragmentBudget() {
        let source = fragment()
        for limit in [Int.min, -1, 0, 53, source.count, source.count + 53] {
            #expect(throws: NativeAACPriming.Failure.tooLarge) {
                try NativeAACPriming.addingDecoderPreroll(to: source, maximumBytes: limit)
            }
        }
    }

    private func expectFailure(_ operation: () throws -> Data) {
        do { _ = try operation(); Issue.record("Invalid AAC fragment accepted") } catch {}
    }

    private func fragment(offset: UInt32 = 108, headerFlags: UInt32 = 0x020008) -> Data {
        let header = box("tfhd", integer(headerFlags) + integer(1) + integer(1_024))
        let clock = box("tfdt", integer(0x0100_0000) + integer(0) + integer(0))
        let run = box("trun", integer(0x201) + integer(2) + integer(offset) + integer(8) + integer(8))
        return box("moof", box("mfhd", integer(0) + integer(1)) + box("traf", header + clock + run))
            + box("mdat", Data(repeating: 12, count: 16))
    }

    private func integer(_ value: UInt32) -> Data { Data((0..<4).map { UInt8((value >> ((3 - $0) * 8)) & 255) }) }
    private func box(_ type: String, _ content: Data) -> Data { integer(UInt32(content.count + 8)) + Data(type.utf8) + content }
}
