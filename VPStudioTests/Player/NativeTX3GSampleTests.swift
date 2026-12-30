import Foundation
import Testing
@testable import VPStudio

@Suite("Native tx3g sample decoding")
struct NativeTX3GSampleTests {
    private let defaults = NativeTX3GSample.Style(start: 0, end: 0, fontID: 1, flags: 0, fontSize: 16, color: 0xffffffff)

    @Test func textLengthIsBytesAndLiteralMarkupIsNotExecutable() throws {
        let text = "Français 日本語 😀 <b>literal</b> &amp;"
        let value = try NativeTX3GSample(data: sample(Array(text.utf8)))
        #expect(value.text == text)
        #expect(try value.nativeMarkup(defaultStyle: defaults) == "Français 日本語 😀 &lt;b&gt;literal&lt;/b&gt; &amp;amp;")
    }

    @Test func emphasisRangesCountUnicodeScalarsNotUTF8BytesOrGraphemes() throws {
        let text = "Aé😀e\u{301}Z"
        let records = [style(1, 3, flags: 2), style(3, 5, flags: 5)]
        let combined = box(type: 0x7374796c, payload: [0, 2] + records.flatMap { Array($0.dropFirst(10)) })
        let value = try NativeTX3GSample(data: sample(Array(text.utf8), boxes: [combined]))
        #expect(try value.nativeMarkup(defaultStyle: defaults) == "A<i>é😀</i><b><u>e\u{301}</u></b>Z")
    }

    @Test func explicitNormalRunOverridesDefaultEmphasisAndThenRestoresIt() throws {
        let bold = NativeTX3GSample.Style(start: 0, end: 0, fontID: 1, flags: 1, fontSize: 16, color: 0xffffffff)
        let value = try NativeTX3GSample(data: sample(Array("abc".utf8), boxes: [style(1, 2, flags: 0)]))
        #expect(try value.nativeMarkup(defaultStyle: bold) == "<b>a</b>b<b>c</b>")
    }

    @Test(arguments: [true, false])
    func utf16BOMsDecodeStrictlyWithoutReplacementCharacters(_ big: Bool) throws {
        let text = "Café 😀"
        let bytes = text.utf16.flatMap { unit in big ? [UInt8(unit >> 8), UInt8(unit & 255)] : [UInt8(unit & 255), UInt8(unit >> 8)] }
        let value = try NativeTX3GSample(data: sample((big ? [0xfe, 0xff] : [0xff, 0xfe]) + bytes))
        #expect(value.text == text)
        #expect(try value.nativeMarkup(defaultStyle: defaults) == text)
    }

    @Test func emptyClearingSampleDoesNotCreateAnActiveCue() throws {
        #expect(try NativeTX3GSample(data: Data([0, 0])).nativeMarkup(defaultStyle: defaults) == nil)
    }

    @Test func unknownModifiersRemainAvailableButAreNotSilentlyDropped() throws {
        let modifier = box(type: 0x686c6974, payload: [0, 0, 0, 1])
        let value = try NativeTX3GSample(data: sample(Array("a".utf8), boxes: [modifier]))
        #expect(value.text == "a" && value.modifiers.count == 1 && value.modifiers[0].type == 0x686c6974)
        #expect(throws: NativeTX3GSample.Failure.unsupportedPresentation) { try value.nativeMarkup(defaultStyle: defaults) }
    }

    @Test func aForcedMarkerIsRedundantOnlyInAnEntirelyForcedTrack() throws {
        let marker = box(type: 0x66726364, payload: [])
        let value = try NativeTX3GSample(data: sample(Array("Translated sign".utf8), boxes: [marker]))
        #expect(try value.nativeMarkup(defaultStyle: defaults, trackIsForced: true) == "Translated sign")
        #expect(throws: NativeTX3GSample.Failure.unsupportedPresentation) { try value.nativeMarkup(defaultStyle: defaults) }
        for boxes in [[marker, marker], [box(type: 0x66726364, payload: [1])],
                      [marker, box(type: 0x686c6974, payload: [0, 0, 0, 1])]] {
            let sampleWithModifier = try NativeTX3GSample(data: sample(Array("sign".utf8), boxes: boxes))
            #expect(throws: NativeTX3GSample.Failure.unsupportedPresentation) {
                try sampleWithModifier.nativeMarkup(defaultStyle: defaults, trackIsForced: true)
            }
        }
    }

    @Test func fontSizeColorAndUnknownFaceChangesAreNotRemoved() throws {
        for record in [style(0, 1, flags: 8), style(0, 1, flags: 0, font: 2),
                       style(0, 1, flags: 0, size: 20), style(0, 1, flags: 0, color: 0xff0000ff)] {
            let value = try NativeTX3GSample(data: sample(Array("a".utf8), boxes: [record]))
            #expect(throws: NativeTX3GSample.Failure.unsupportedPresentation) { try value.nativeMarkup(defaultStyle: defaults) }
        }
    }

    @Test func malformedLengthsUnicodeBoxesAndStyleRangesFailClosed() {
        let bad: [Data] = [Data(), Data([0]), Data([0, 2, 65]), sample([0xc0, 0xaf]), sample([0]),
            sample([0xfe, 0xff, 0xd8, 0]), sample([0xff, 0xfe, 0, 0xdc]), sample([0xfe, 0xff, 0]),
            sample([65], boxes: [Data([0, 0, 0, 7, 0, 0, 0, 0])]),
            sample([65], boxes: [style(0, 2, flags: 1)]),
            sample([65], boxes: [style(0, 1, flags: 1), style(0, 1, flags: 2)])]
        for data in bad { #expect(throws: NativeTX3GSample.Failure.malformed) { try NativeTX3GSample(data: data) } }
    }

    @Test func utf16StyledOffsetsAreNotGuessed() throws {
        let value = try NativeTX3GSample(data: sample([0xfe, 0xff, 0, 65], boxes: [style(0, 1, flags: 1)]))
        #expect(throws: NativeTX3GSample.Failure.unsupportedPresentation) { try value.nativeMarkup(defaultStyle: defaults) }
    }

    @Test func CRLFAndCarriageReturnsBecomeOneLineBreak() throws {
        let value = try NativeTX3GSample(data: sample(Array("a\r\nb\rc".utf8)))
        #expect(try value.nativeMarkup(defaultStyle: defaults) == "a\nb\nc")
    }

    @Test func packetAndEscapedOutputBudgetsAreNotTruncatedIntoPartialText() throws {
        #expect(throws: NativeTX3GSample.Failure.limitExceeded) { try NativeTX3GSample(data: sample([UInt8](repeating: 65, count: 32_767))) }
        let value = try NativeTX3GSample(data: sample([UInt8](repeating: 38, count: 8_000)))
        #expect(throws: NativeTX3GSample.Failure.limitExceeded) { try value.nativeMarkup(defaultStyle: defaults) }
    }

    private func sample(_ bytes: [UInt8], boxes: [Data] = []) -> Data {
        var result = Data([UInt8(bytes.count >> 8), UInt8(bytes.count & 255)])
        result.append(contentsOf: bytes)
        for item in boxes { result.append(item) }
        return result
    }

    private func box(type: UInt32, payload: [UInt8]) -> Data {
        let size = UInt32(payload.count + 8)
        return Data([UInt8(size >> 24), UInt8(size >> 16 & 255), UInt8(size >> 8 & 255), UInt8(size & 255),
                     UInt8(type >> 24), UInt8(type >> 16 & 255), UInt8(type >> 8 & 255), UInt8(type & 255)] + payload)
    }

    private func style(_ start: UInt16, _ end: UInt16, flags: UInt8, font: UInt16 = 1, size: UInt8 = 16,
                       color: UInt32 = 0xffffffff) -> Data {
        box(type: 0x7374796c, payload: [0, 1, UInt8(start >> 8), UInt8(start & 255), UInt8(end >> 8), UInt8(end & 255),
            UInt8(font >> 8), UInt8(font & 255), flags, size,
            UInt8(color >> 24), UInt8(color >> 16 & 255), UInt8(color >> 8 & 255), UInt8(color & 255)])
    }
}
