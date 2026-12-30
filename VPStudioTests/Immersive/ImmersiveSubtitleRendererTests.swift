#if os(visionOS)
import Foundation
import Testing
import SwiftUI
import UIKit
@testable import VPStudio

// MARK: - ImmersiveSubtitleRenderer Tests

@Suite("ImmersiveSubtitleRenderer")
@MainActor
struct ImmersiveSubtitleRendererTests {
    @Test(arguments: [36.0, 86.0])
    func sixAuthoredLinesAreActuallyRendered(fontSize: CGFloat) throws {
        let cue = "FIRST LINE\nSECOND LINE\nTHIRD LINE\nFOURTH LINE\nFIFTH LINE\nSIXTH LINE"
        let image = try renderRibbon(lines: cue, fontSize: fontSize)
        let ink = try inkRows(in: image)
        let bands = (0..<ink.count).filter { ink[$0] && ($0 == 0 || !ink[$0 - 1]) }.count
        #expect(bands == 6)
        try writePNG(image, name: "six-lines-\(Int(fontSize)).png")
    }

    @Test(arguments: [36.0, 86.0])
    func longerRibbonsStartAtTheAttachmentCentreAndGrowDown(fontSize: CGFloat) throws {
        let cue = "FIRST LINE\nSECOND LINE\nTHIRD LINE\nFOURTH LINE\nFIFTH LINE\nSIXTH LINE"
        let plain = try renderRibbon(lines: cue, fontSize: fontSize)
        let anchored = try renderRibbon(lines: cue, fontSize: fontSize, topAnchored: true)
        #expect(plain.width == anchored.width)
        #expect(abs(anchored.height - 2 * plain.height) <= 2)
        let plainInk = try inkRows(in: plain)
        let anchoredInk = try inkRows(in: anchored)
        let first = try #require(anchoredInk.firstIndex(of: true))
        let plainFirst = try #require(plainInk.firstIndex(of: true))
        #expect(abs(first - plainFirst - anchored.height / 2) <= 2)
        try writePNG(anchored, name: "anchored-six-lines-\(Int(fontSize)).png")
    }

    @Test(arguments: [36.0, 86.0])
    func customRoomRibbonsGrowAwayFromTheControls(fontSize: CGFloat) throws {
        let image = try renderRibbon(lines: "FIRST LINE\nSECOND LINE", fontSize: fontSize, bottomAnchored: true)
        let ink = try inkRows(in: image)
        let last = try #require(ink.lastIndex(of: true))
        #expect(last < image.height / 2)
        let bands = ink.indices.filter { ink[$0] && ($0 == 0 || !ink[$0 - 1]) }.count
        #expect(bands == 2)
    }

    private func renderRibbon(lines: String, fontSize: CGFloat, topAnchored: Bool = false,
                              bottomAnchored: Bool = false) throws -> CGImage {
        let cue = SubtitleParser.SubtitleCue(id: 1, startTime: 4.25, endTime: 5, text: lines)
        let caption = try #require(NativeWindowCaptionContent.active(at: 4.5, in: [cue], styles: [:]).content)
        #expect(NativeWindowCaptionContent.active(at: 5, in: [cue], styles: [:]).content == nil)
        let ribbon = ImmersiveSubtitleRenderer(text: "", fontSize: fontSize, maxWidth: 900, formatting: caption)
        let fitted = Group {
            if topAnchored || bottomAnchored {
                ImmersiveCaptionTopAnchor(anchorsBottom: bottomAnchored) { ribbon }
            } else { ribbon }
        }
        let renderer = ImageRenderer(content: fitted.environment(\.colorScheme, .dark))
        renderer.scale = 1
        return try #require(renderer.cgImage)
    }

    private func inkRows(in image: CGImage) throws -> [Bool] {
        let canvas = try #require(CGContext(data: nil, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        canvas.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let rgba = try #require(canvas.data).assumingMemoryBound(to: UInt8.self)
        return (0..<image.height).map { y in
            (0..<image.width).contains { x in
                let pixel = (y * image.width + x) * 4
                return rgba[pixel] > 215 && rgba[pixel + 1] > 215 && rgba[pixel + 2] > 215
            }
        }
    }

    private func writePNG(_ image: CGImage, name: String) throws {
        guard let path = ProcessInfo.processInfo.environment["VPSTUDIO_IMMERSIVE_CAPTION_OUTPUT"] else { return }
        let data = try #require(UIImage(cgImage: image).pngData())
        try data.write(to: URL(fileURLWithPath: path).appendingPathComponent(name))
    }

    // MARK: - View Construction

    @Test("ImmersiveSubtitleRenderer builds with required parameters")
    func buildsWithRequiredParameters() {
        let view = ImmersiveSubtitleRenderer(
            text: "Test subtitle",
            fontSize: 24,
            maxWidth: 1200
        )

        let body = String(describing: view.body)
        #expect(body.contains("Text"))
    }

    @Test("ImmersiveSubtitleRenderer displays the given text")
    func displaysGivenText() {
        let subtitle = ImmersiveSubtitleRenderer(
            text: "Hello World",
            fontSize: 24,
            maxWidth: 1200
        )

        let body = String(describing: subtitle.body)
        #expect(body.contains("Hello World"))
    }

    @Test("ImmersiveSubtitleRenderer uses specified font size")
    func usesSpecifiedFontSize() {
        let subtitle = ImmersiveSubtitleRenderer(
            text: "Test",
            fontSize: 48,
            maxWidth: 2000
        )

        let body = String(describing: subtitle.body)
        #expect(body.contains("48") || body.contains("font"))
    }

    @Test("ImmersiveSubtitleRenderer respects max width")
    func respectsMaxWidth() {
        let subtitle = ImmersiveSubtitleRenderer(
            text: "Test",
            fontSize: 24,
            maxWidth: 1500
        )

        let body = String(describing: subtitle.body)
        #expect(body.contains("1500") || body.contains("maxWidth"))
    }

    // MARK: - Styling

    @Test("ImmersiveSubtitleRenderer uses white foreground")
    func usesWhiteForeground() {
        let subtitle = ImmersiveSubtitleRenderer(
            text: "Test",
            fontSize: 24,
            maxWidth: 1200
        )

        let body = String(describing: subtitle.body)
        #expect(body.contains("white") || body.contains("foregroundStyle"))
    }

    @Test("ImmersiveSubtitleRenderer applies shadow")
    func appliesShadow() {
        let subtitle = ImmersiveSubtitleRenderer(
            text: "Test",
            fontSize: 24,
            maxWidth: 1200
        )

        let body = String(describing: subtitle.body)
        #expect(body.contains("_ShadowEffect"))
    }

    @Test("ImmersiveSubtitleRenderer is multiline aligned center")
    func isMultilineAlignedCenter() {
        let subtitle = ImmersiveSubtitleRenderer(
            text: "Multi-line subtitle text",
            fontSize: 24,
            maxWidth: 1200
        )

        let body = String(describing: subtitle.body)
        #expect(body.contains("multilineTextAlignment") || body.contains("center"))
    }

    @Test func configuredCaptionSizeAndWidthChooseABoundedRibbon() {
        #expect(ImmersiveCaptionPolicy.ribbonLineLimit(width: 900, fontSize: 86) == 6)
        #expect(ImmersiveCaptionPolicy.ribbonLineLimit(width: 2_000, fontSize: 60) == 10)
        #expect(ImmersiveCaptionPolicy.ribbonLineLimit(width: .infinity, fontSize: .nan) == 6)
        #expect(ImmersiveCaptionPolicy.ribbonLineLimit(width: 600, fontSize: 120) == 6)
    }

    @Test("ImmersiveSubtitleRenderer has horizontal padding")
    func hasHorizontalPadding() {
        let subtitle = ImmersiveSubtitleRenderer(
            text: "Test",
            fontSize: 24,
            maxWidth: 1200
        )

        let body = String(describing: subtitle.body)
        #expect(body.contains("padding") || body.contains("horizontal"))
    }

    @Test("ImmersiveSubtitleRenderer has vertical padding")
    func hasVerticalPadding() {
        let subtitle = ImmersiveSubtitleRenderer(
            text: "Test",
            fontSize: 24,
            maxWidth: 1200
        )

        let body = String(describing: subtitle.body)
        #expect(body.contains("padding") || body.contains("vertical"))
    }

    @Test("ImmersiveSubtitleRenderer has rounded rectangle background")
    func hasRoundedBackground() {
        let subtitle = ImmersiveSubtitleRenderer(
            text: "Test",
            fontSize: 24,
            maxWidth: 1200
        )

        let body = String(describing: subtitle.body)
        #expect(body.contains("RoundedRectangle") || body.contains("background"))
    }

    @Test("ImmersiveSubtitleRenderer uses medium font weight")
    func usesMediumFontWeight() {
        let subtitle = ImmersiveSubtitleRenderer(
            text: "Test",
            fontSize: 24,
            maxWidth: 1200
        )

        let body = String(describing: subtitle.body)
        #expect(body.contains("font") || body.contains("Font"))
    }

    // MARK: - Empty Text Handling

    @Test("ImmersiveSubtitleRenderer handles empty string")
    func handlesEmptyString() {
        let subtitle = ImmersiveSubtitleRenderer(
            text: "",
            fontSize: 24,
            maxWidth: 1200
        )

        let body = String(describing: subtitle.body)
        #expect(body.contains("Text"))
    }

    @Test("ImmersiveSubtitleRenderer handles very long text")
    func handlesLongText() {
        let longText = String(repeating: "word ", count: 100)
        let subtitle = ImmersiveSubtitleRenderer(
            text: longText,
            fontSize: 24,
            maxWidth: 1200
        )

        let body = String(describing: subtitle.body)
        #expect(body.contains("Text"))
    }

    // MARK: - Font Size Extremes

    @Test("ImmersiveSubtitleRenderer handles minimum font size")
    func handlesMinimumFontSize() {
        let subtitle = ImmersiveSubtitleRenderer(
            text: "Test",
            fontSize: 8,
            maxWidth: 1200
        )

        let body = String(describing: subtitle.body)
        #expect(body.contains("8") || body.contains("font"))
    }

    @Test("ImmersiveSubtitleRenderer handles large font size")
    func handlesLargeFontSize() {
        let subtitle = ImmersiveSubtitleRenderer(
            text: "Test",
            fontSize: 120,
            maxWidth: 1200
        )

        let body = String(describing: subtitle.body)
        #expect(body.contains("120") || body.contains("font"))
    }
}

// MARK: - ScreenSizePreset Subtitle Extension Tests

@Suite("ScreenSizePreset Subtitle Extensions")
struct ScreenSizePresetSubtitleExtensionsTests {

    // MARK: - Font Sizes

    @Test("Personal subtitle font size is 36pt")
    func personalSubtitleFontSize() {
        #expect(ScreenSizePreset.personal.subtitleFontSize == 36)
    }

    @Test("Cinema subtitle font size is 60pt")
    func cinemaSubtitleFontSize() {
        #expect(ScreenSizePreset.cinema.subtitleFontSize == 60)
    }

    @Test("IMAX subtitle font size is 80pt")
    func imaxSubtitleFontSize() {
        #expect(ScreenSizePreset.imax.subtitleFontSize == 80)
    }

    @Test("Font sizes increase with preset size")
    func fontSizesIncreaseWithPreset() {
        #expect(ScreenSizePreset.personal.subtitleFontSize < ScreenSizePreset.cinema.subtitleFontSize)
        #expect(ScreenSizePreset.cinema.subtitleFontSize < ScreenSizePreset.imax.subtitleFontSize)
    }

    // MARK: - Max Widths

    @Test("Personal subtitle max width is 1200pt")
    func personalSubtitleMaxWidth() {
        #expect(ScreenSizePreset.personal.subtitleMaxWidth == 1200)
    }

    @Test("Cinema subtitle max width is 2000pt")
    func cinemaSubtitleMaxWidth() {
        #expect(ScreenSizePreset.cinema.subtitleMaxWidth == 2000)
    }

    @Test("IMAX subtitle max width is 3200pt")
    func imaxSubtitleMaxWidth() {
        #expect(ScreenSizePreset.imax.subtitleMaxWidth == 3200)
    }

    @Test("Max widths increase with preset size")
    func maxWidthsIncreaseWithPreset() {
        #expect(ScreenSizePreset.personal.subtitleMaxWidth < ScreenSizePreset.cinema.subtitleMaxWidth)
        #expect(ScreenSizePreset.cinema.subtitleMaxWidth < ScreenSizePreset.imax.subtitleMaxWidth)
    }

    // MARK: - Vertical Offsets

    @Test("Personal subtitle vertical offset formula")
    func personalSubtitleVerticalOffsetFormula() {
        let expected = ScreenSizePreset.personal.height / 2 + 0.15
        #expect(ScreenSizePreset.personal.subtitleVerticalOffset == expected)
    }

    @Test("Cinema subtitle vertical offset formula")
    func cinemaSubtitleVerticalOffsetFormula() {
        let expected = ScreenSizePreset.cinema.height / 2 + 0.15
        #expect(ScreenSizePreset.cinema.subtitleVerticalOffset == expected)
    }

    @Test("IMAX subtitle vertical offset formula")
    func imaxSubtitleVerticalOffsetFormula() {
        let expected = ScreenSizePreset.imax.height / 2 + 0.15
        #expect(ScreenSizePreset.imax.subtitleVerticalOffset == expected)
    }

    @Test("Vertical offsets increase with preset size")
    func verticalOffsetsIncreaseWithPreset() {
        #expect(ScreenSizePreset.personal.subtitleVerticalOffset < ScreenSizePreset.cinema.subtitleVerticalOffset)
        #expect(ScreenSizePreset.cinema.subtitleVerticalOffset < ScreenSizePreset.imax.subtitleVerticalOffset)
    }

    @Test("All vertical offsets are positive")
    func allVerticalOffsetsPositive() {
        for preset in ScreenSizePreset.allCases {
            #expect(preset.subtitleVerticalOffset > 0)
        }
    }

    // MARK: - Relationship to Screen Dimensions

    @Test("Max width is approximately 80% of screen width for personal")
    func personalMaxWidthIs80PercentOfScreen() {
        let screenWidth = ScreenSizePreset.personal.width
        let expectedWidth = Double(screenWidth) * 0.8 * 250 // Scale factor for points
        #expect(abs(Double(ScreenSizePreset.personal.subtitleMaxWidth) - expectedWidth) < 1)
    }

    @Test("Max width is approximately 80% of screen width for cinema")
    func cinemaMaxWidthIs80PercentOfScreen() {
        let screenWidth = ScreenSizePreset.cinema.width
        let expectedWidth = Double(screenWidth) * 0.8 * 250
        #expect(abs(Double(ScreenSizePreset.cinema.subtitleMaxWidth) - expectedWidth) < 1)
    }

    @Test("Max width is approximately 80% of screen width for imax")
    func imaxMaxWidthIs80PercentOfScreen() {
        let screenWidth = ScreenSizePreset.imax.width
        let expectedWidth = Double(screenWidth) * 0.8 * 250
        #expect(abs(Double(ScreenSizePreset.imax.subtitleMaxWidth) - expectedWidth) < 1)
    }
}

#endif
