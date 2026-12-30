#if os(visionOS)
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

/// VPStudio Player's embedded captions, drawn by the shared overlay from
/// `VPSubtitlePart`s: stacking, budgets, title clearance and the viewer's
/// dialogue position.
@Suite("Compatibility caption overlap", .serialized)
@MainActor
struct KSEmbeddedCaptionOverlapTests {
    private func text(_ string: String, _ position: VPTextPosition? = nil, start: TimeInterval = 0,
                      end: TimeInterval = 3) -> VPSubtitlePart {
        VPSubtitlePart(start: start, end: end, text: NSAttributedString(string: string), textPosition: position)
    }

    @Test func stackingKeepsDecoderOrderAndTheLargerInsetWithoutAbsorbingBitmapParts() throws {
        var first = VPSubtitlePart(start: 0, end: 3, text: NSAttributedString(
            string: "First voice", attributes: [.underlineStyle: NSUnderlineStyle.single.rawValue]))
        var firstPosition = VPTextPosition.standard
        firstPosition.verticalMargin = 4
        first.textPosition = firstPosition
        let image = try #require(UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { context in
            UIColor.white.setFill()
            context.cgContext.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }.cgImage)
        var bitmap = text("Not part of the dialogue")
        bitmap.image = image
        var nextPosition = VPTextPosition.standard
        nextPosition.verticalMargin = 16
        let next = text("Second voice", nextPosition)
        var signPosition = VPTextPosition.standard
        signPosition.vertical = .top
        signPosition.horizontal = .leading
        signPosition.leftMargin = .infinity
        let sign = text("Independent sign", signPosition)

        let groups = KSEmbeddedCaptionPolicy.groupedText([first, bitmap, next, sign])
        try #require(groups.count == 2)
        #expect(groups[0].text.string == "First voice\nSecond voice")
        #expect(groups[0].text.attribute(.underlineStyle, at: 0, effectiveRange: nil) as? Int == 1)
        #expect(groups[0].position.edgeInsets.bottom == 16)
        #expect(groups[1].text.string == "Independent sign")
        #expect(groups[1].position.edgeInsets.leading == 0)
        #expect(bitmap.image === image)
    }

    @Test func sharedTextBudgetDoesNotLeaveHalfOfAComposedCharacter() throws {
        let limit = SubtitleParser.maximumActiveTextCharacters
        let long = String(repeating: "a", count: limit - 3)
        let groups = KSEmbeddedCaptionPolicy.groupedText([text(long), text("👩🏽‍🚀"), text("OK")])
        let group = try #require(groups.first)
        #expect(groups.count == 1)
        #expect(group.text.string == long + "\nOK")
        #expect(group.text.length == limit)
    }

    @Test func positionedTextClearsTheTitleWithoutMovingDialogue() throws {
        var signPosition = VPTextPosition.standard
        signPosition.vertical = .top
        signPosition.horizontal = .leading
        signPosition.leftMargin = 20
        signPosition.verticalMargin = 12
        let sign = text("NORTH PLATFORM", signPosition, start: 1, end: 6)
        let dialogue = text("FOLLOW ME", start: 1.5, end: 4)
        let titleHeight: CGFloat = 78
        for (name, time, fontSize, size, count) in [
            ("mixed", 2.0, 34.0, CGSize(width: 720, height: 405), 2),
            ("large-mixed", 2.0, 46.0, CGSize(width: 568, height: 412), 2),
            ("large-sign", 5.0, 46.0, CGSize(width: 568, height: 412), 1)
        ] {
            let parts = [sign, dialogue].filter { $0.isActive(at: time) }
            try #require(parts.count == count)
            let hidden = try renderImage(parts, name: "\(name)-title-hidden", size: size, fontSize: fontSize)
            let shown = try renderImage(parts, name: "\(name)-title-shown", size: size, fontSize: fontSize,
                topInset: titleHeight)
            let hiddenBands = try captionInkRows(in: hidden)
            let shownBands = try captionInkRows(in: shown)
            try #require(hiddenBands.count == count)
            try #require(shownBands.count == count)
            #expect(hiddenBands[0].lowerBound < Int(titleHeight), "\(name) needs an authored top cue")
            #expect(shownBands[0] == (hiddenBands[0].lowerBound + Int(titleHeight))..<(hiddenBands[0].upperBound + Int(titleHeight)),
                "\(name) must keep the full sign below Close and the title")
            if count == 2 {
                #expect(shownBands[1] == hiddenBands[1], "\(name) should not move ordinary dialogue")
            }
        }
    }

    @Test func authoredBitmapClearsOnlyAnOverlappingTitleAndIgnoresDialoguePosition() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = try #require(UIGraphicsImageRenderer(size: CGSize(width: 68, height: 28), format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 68, height: 28))
        }.cgImage)
        let bitmap = VPSubtitlePart(start: 1, end: 4, image: image, origin: CGPoint(x: 110, y: 42),
                                    bitmapCanvasSize: CGSize(width: 720, height: 405))
        let parts = [bitmap]
        let size = CGSize(width: 720, height: 405)
        let hidden = try renderImage(parts, name: "bitmap-title-hidden", size: size, fontSize: 34)
        let shown = try renderImage(parts, name: "bitmap-title-shown", size: size, fontSize: 34, topInset: 78)
        let adjusted = try renderImage(parts, name: "bitmap-dialogue-low", size: size, fontSize: 34,
            topInset: 78, position: 90)
        let clear = try renderImage(parts, name: "bitmap-title-clear", size: size, fontSize: 34,
            topInset: 40, position: 90)
        let restored = try renderImage(parts, name: "bitmap-title-restored", size: size, fontSize: 34,
            position: 15)
        #expect(try captionInkRows(in: hidden) == [42..<70])
        #expect(try captionInkRows(in: shown) == [78..<106])
        #expect(try captionInkRows(in: adjusted) == [78..<106])
        #expect(try captionInkRows(in: clear) == [42..<70])
        #expect(try captionInkRows(in: restored) == [42..<70])
    }

    @Test func onlyUnpositionedCompatibilityDialogueFollowsTheViewer() throws {
        let stage = CGSize(width: 640, height: 360)
        for authored in [false, true] {
            var position: VPTextPosition?
            if authored {
                var top = VPTextPosition.standard
                top.vertical = .top
                position = top
            }
            let parts = [text("Follow the lanterns.", position, end: 4)]
            let upper = try renderImage(parts, name: "high-\(authored)", size: stage, fontSize: 26, topInset: 42, position: 15)
            let lower = try renderImage(parts, name: "low-\(authored)", size: stage, fontSize: 26, topInset: 42, position: 90)
            let first = try #require(captionInkRows(in: upper).first)
            let last = try #require(captionInkRows(in: lower).last)
            #expect(first.lowerBound >= 42 && last.upperBound <= 274)
            #expect(authored ? first == last : first.upperBound < last.lowerBound)
        }
    }

    private func renderImage(_ parts: [VPSubtitlePart], name: String, size: CGSize, fontSize: Double,
                             topInset: CGFloat = 0, position: Int? = nil) throws -> CGImage {
        let stage = EmbeddedSubtitleOverlay(parts: parts, fontSize: fontSize, appearance: .default,
            topInset: topInset, bottomInset: 86, videoAspectRatio: 16 / 9, fillsVideoSurface: false,
            dialoguePosition: position)
            .frame(width: size.width, height: size.height)
            .background(Color(white: 0.24))
        let renderer = ImageRenderer(content: stage)
        renderer.scale = 1
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_CAPTION_OVERLAP_OUTPUT"] {
            let data = try #require(renderer.uiImage?.pngData())
            try data.write(to: URL(fileURLWithPath: output).appendingPathComponent(name + ".png"))
        }
        return try #require(renderer.cgImage)
    }

    private func captionInkRows(in image: CGImage) throws -> [Range<Int>] {
        let context = try #require(CGContext(data: nil, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: image.width, space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        var bands: [Range<Int>] = []
        var first: Int?
        for row in 0...image.height {
            let white = row < image.height && (0..<image.width).contains {
                pixels[row * context.bytesPerRow + $0] >= 225
            }
            if white {
                first = first ?? row
            } else if let start = first {
                bands.append(start..<row)
                first = nil
            }
        }
        return bands
    }
}
#endif
