import SwiftUI
import Testing
import UIKit
@testable import VPStudio

#if os(visionOS)
/// Optical alignment on the Settings page (owner, 2026-12-22). On the baseline its cards put
/// their rows at three different insets (24, 32 and 36 pt), the Experience heading at 40 pt and
/// the section headings at 60 pt, so icons sat in four columns and text in five. The real page
/// is mounted at the standard and the largest text size; every row must start on one line and
/// every heading and every line that hangs under a row's title must start in the rows' text
/// column. Where a row's own icon and title sit inside it is `VPRow`'s, measured on a render.
@MainActor
@Suite("Settings root columns", .serialized)
struct SettingsRootColumnsTests {
    private func mount(_ size: DynamicTypeSize) async throws -> SwiftUIViewDiagnosticHost.LiveHost {
        let state = IsolatedAppState.make()
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack { SettingsView() }
            .environment(state).environment(\.browsingExperience, .advanced).environment(\.dynamicTypeSize, size),
            width: 1_280, height: size.isAccessibilitySize ? 9_000 : 3_200)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(8)) {
            SwiftUIViewDiagnosticHost.elements(host.rootView).contains { ($0.accessibilityLabel ?? "").hasPrefix("Playback") }
        }, "Settings never listed its pages: \(host.accessibleText())")
        try await Task.sleep(for: .milliseconds(500))
        return host
    }

    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func everyCardSharesOneRowEdgeAndOneTextColumn(size: DynamicTypeSize) async throws {
        let host = try await mount(size)
        defer { host.close() }
        let origin = host.rootView.accessibilityFrame.origin
        let elements = SwiftUIViewDiagnosticHost.elements(host.rootView)
        func minX(_ what: String, _ match: (NSObject) -> Bool) throws -> CGFloat {
            // Found first: #require evaluates its arguments in a closure of its own.
            let found = elements.first(where: match)
            let element = try #require(found, "\(size): no \(what) on the page: \(host.accessibleText().prefix(40))")
            return element.accessibilityFrame.minX - origin.x
        }
        func button(_ prefix: String) -> (NSObject) -> Bool {
            { ($0.accessibilityLabel ?? "").hasPrefix(prefix) && $0.accessibilityTraits.contains(.button) }
        }
        func header(_ title: String) -> (NSObject) -> Bool {
            { $0.accessibilityLabel == title && $0.accessibilityTraits.contains(.header) }
        }
        func text(_ match: @escaping (String) -> Bool) -> (NSObject) -> Bool {
            { match($0.accessibilityLabel ?? "") && !$0.accessibilityTraits.contains(.button) && !$0.accessibilityTraits.contains(.header) }
        }

        // A section's row is the reference: every other card's row starts where it starts.
        let row = try minX("Playback row", button("Playback,"))
        let rows = [("Subtitles", try minX("Subtitles row", button("Subtitles,"))),
                    ("Appearance", try minX("Appearance row", button("Appearance,"))),
                    ("Service setup", try minX("Service setup row", button("Service setup")))]
        for (name, x) in rows {
            #expect(abs(x - row) <= 0.5, "\(size): the \(name) row starts at \(x), the section rows at \(row)")
        }
        // The Navigation Language card is one button: the row inside it has the cards' padding.
        let language = try minX("Navigation Language", button("Navigation Language"))
        #expect(abs(language + VPSpace.tight - row) <= 0.5, "\(size): Navigation Language starts at \(language), rows at \(row)")

        // The text column: a row's title, by the row's own metrics.
        let column = row + VPRowMetrics.textLeading
        var lines = [("Experience", try minX("Experience heading", text { $0 == "Experience" })),
                     ("Run Setup", try minX("Run Setup", button("Run Setup")))]
        for title in ["Watch", "Connect", "About"] {
            lines.append((title + " heading", try minX("\(title) heading", header(title))))
        }
        if let count = elements.first(where: text { $0.hasSuffix("set up") && $0.contains(" of ") }) {
            lines.append(("setup count", count.accessibilityFrame.minX - origin.x))
        }
        print("SETTINGS_COLUMNS \(size) row=\(row) column=\(column) \(rows) language=\(language) \(lines)")
        for (name, x) in lines {
            #expect(abs(x - column) <= 1, "\(size): \(name) starts at \(x); the rows' titles start at \(column)")
        }
    }

    /// Inside a row: the glyph is centred in the icon column and the title starts in the text
    /// column, whatever the glyph. Measured on the rendered row, in points from its leading edge.
    @Test(arguments: ["play.circle", "globe", "slider.horizontal.3", "paintpalette"])
    func aRowCentresItsGlyphInTheIconColumnAndStartsItsTitleInTheTextColumn(symbol: String) throws {
        let view = VPRow("Hill", systemImage: symbol, iconTint: .white)
            .frame(width: 400)
            .background(Color.black)
            .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        var data = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = try #require(CGContext(data: &data, width: image.width, height: image.height, bitsPerComponent: 8,
            bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        // Columns that hold any bright pixel, as runs.
        var runs: [ClosedRange<Int>] = []
        var start: Int?
        for x in 0..<image.width {
            var lit = false
            for y in 0..<image.height where data[(y * image.width + x) * 4] > 110 { lit = true; break }
            if lit, start == nil { start = x }
            if !lit, let s = start { runs.append(s...(x - 1)); start = nil }
        }
        if let s = start { runs.append(s...(image.width - 1)) }
        // The glyph is everything before the text column; the title is what starts at or after it.
        let columnStart = Int(VPRowMetrics.textLeading * 2) - 4
        let glyph = runs.filter { $0.upperBound < columnStart }
        let title = runs.filter { $0.lowerBound >= columnStart }
        let glyphStart = try #require(glyph.first?.lowerBound, "\(symbol): no glyph found in \(runs)")
        let glyphEnd = try #require(glyph.last?.upperBound)
        let centre = Double(glyphStart + glyphEnd + 1) / 4
        let expected = Double(VPRowMetrics.horizontalPadding + VPRowMetrics.iconSide / 2)
        let titleStart = Double(try #require(title.first?.lowerBound, "\(symbol): no title found in \(runs)")) / 2
        print("SETTINGS_ROW \(symbol) glyph centre=\(centre) expected=\(expected) title starts=\(titleStart)")
        #expect(abs(centre - expected) <= 2, "\(symbol): glyph centred at \(centre), column centre \(expected)")
        // "H" has a side bearing of about a point.
        #expect(titleStart >= Double(VPRowMetrics.textLeading) && titleStart <= Double(VPRowMetrics.textLeading) + 2.5,
                "\(symbol): the title starts at \(titleStart), the text column at \(VPRowMetrics.textLeading)")
    }
}
#endif
