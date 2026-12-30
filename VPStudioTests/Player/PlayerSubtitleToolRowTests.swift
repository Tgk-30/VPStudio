#if os(visionOS)
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

/// The rows of Subtitle Tools (walk of candidate 97, U68): names at 140, 116 and 131 pixels, grey text at 3.1 to 1.
@MainActor
@Suite("Rows of Subtitle Tools", .serialized, .timeLimit(.minutes(1)))
struct PlayerSubtitleToolRowTests {
    /// Every kind of row the page has. The same words in all, so that only the row can move them.
    private func rows() -> [(name: String, row: PlayerSubtitleToolRow)] {
        [("action", .init("Harbor", symbol: "character.bubble", detail: "Harbor")),
         ("page", .init("Harbor", symbol: "clock.arrow.2.circlepath", detail: "Harbor", opensPage: true)),
         ("no line below", .init("Harbor", symbol: "list.bullet", opensPage: true)),
         ("caption style", .init("Harbor", symbol: "textformat", detail: "Harbor", opensPage: true, sample: .init()))]
    }

    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func everyNameBeginsAtTheSameEdgeAndEveryChevronEndsAtOne(_ size: DynamicTypeSize) throws {
        var names: Set<Int> = [], ends: Set<Int> = [], chevrons: Set<Int> = []
        // The column at the size body text really has here: 34 points at the standard size, about 49 at the largest on a Vision Pro.
        let text = UIFontMetrics(forTextStyle: .body).scaledValue(
            for: 17, compatibleWith: UITraitCollection(preferredContentSizeCategory:
                size == .large ? .large : .accessibilityExtraExtraExtraLarge))
        let column = Int(PlayerSubtitleToolRow.column(textSize: text))
        for (name, row) in rows() {
            let ink = try Ink(row.environment(\.dynamicTypeSize, size))
            let end = try #require(ink.last, "\(name): nothing drawn")
            let mark = row.opensPage ? ink.width(ofTheMarkEndingAt: end) : 0
            // Found from their end, so that a wrong idea of the column cannot make every row look alike.
            let words = try #require(ink.beginningOfTheWords(before: end - mark), "\(name): no words")
            // Without its column a symbol is 21 to 25 points wide at the standard size, and the words begin at 30 to 34, not 43.
            #expect(words >= column + 8, "\(size), \(name): the words begin at \(words), beside a column of \(column)")
            names.insert(words)
            print("U68_ROW \(size) \(name) column=\(column) words=\(words) end=\(end)")
            guard row.opensPage else { continue }
            ends.insert(end)
            chevrons.insert(mark)
        }
        // One pixel: the smaller letters of the line below begin a hair earlier.
        #expect((names.max() ?? 0) - (names.min() ?? 0) <= 1, "\(size): names begin at \(names.sorted())")
        #expect(ends.count == 1, "\(size): chevrons end at \(ends.sorted())")
        #expect(chevrons.count == 1, "\(size): chevrons are \(chevrons.sorted()) wide")
    }

    /// Over a white picture, where the page behind the words is lightest, and in every theme.
    @Test func theLineBelowTheNameIsReadable() throws {
        for theme in VPInterfaceTheme.allCases {
            let ratio = try VPColor.$themeOverride.withValue(theme) {
                // Solid blocks: the colour itself, without the softened edges of letters.
                let line = String(repeating: "\u{2588}", count: 6)
                return try Ink(PlayerSubtitleToolRow("", symbol: "circle", detail: line)).contrast(from: 34 + 6)
            }
            print("U68_CONTRAST \(theme) \(ratio)")
            #expect(ratio >= 4.5, "\(theme): \(ratio) to 1")
        }
    }

    /// The row on the page's own surface over white, as columns of light.
    @MainActor private struct Ink {
        static let width = 520
        /// The lightest pixel of each column, and the page itself, as relative luminance.
        let columns: [Double]
        let page: Double

        init(_ row: some View) throws {
            let renderer = ImageRenderer(content: row.frame(width: CGFloat(Self.width))
                .modifier(PlayerSubtitleSheetPage.second).background(.white).environment(\.colorScheme, .dark))
            renderer.scale = 1
            let image = try #require(renderer.cgImage)
            let height = image.height
            var pixels = [UInt8](repeating: 0, count: Self.width * height * 4)
            try pixels.withUnsafeMutableBytes { buffer in
                let context = try #require(CGContext(data: buffer.baseAddress, width: Self.width, height: height,
                    bitsPerComponent: 8, bytesPerRow: Self.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
                context.draw(image, in: CGRect(x: 0, y: 0, width: Self.width, height: height))
            }
            func light(_ x: Int, _ y: Int) -> Double {
                let at = (y * Self.width + x) * 4
                return VPContrast.relativeLuminance(r: Double(pixels[at]) / 255, g: Double(pixels[at + 1]) / 255,
                                                    b: Double(pixels[at + 2]) / 255)
            }
            columns = (0..<Self.width).map { x in (0..<height).map { light(x, $0) }.max() ?? 0 }
            page = light(0, 0)
        }

        private func isInk(_ x: Int) -> Bool { columns[x] > page + 0.1 }
        /// Where the ink after the last blank of eight columns begins. The gap behind the symbol is nine or more; between the
        /// letters of the test's word it is six at most.
        func beginningOfTheWords(before end: Int) -> Int? {
            var blank = 0, beginning: Int?
            for x in 0...max(0, end) {
                guard isInk(x) else { blank += 1; continue }
                if blank >= 8 { beginning = x }
                blank = 0
            }
            return beginning
        }
        var last: Int? { (0..<Self.width).last(where: isInk) }

        func width(ofTheMarkEndingAt end: Int) -> Int {
            end - ((0...end).last { !isInk($0) } ?? -1)
        }

        func contrast(from x: Int) -> Double {
            VPContrast.ratio(columns[x...].max() ?? 0, page)
        }
    }
}
#endif
