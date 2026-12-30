#if os(visionOS)
import SwiftUI
import Testing
@testable import VPStudio

/// U78: the words of a settings notice stood at 3.5 to 1 and those of the setup summary at 3.8; small text needs 4.5.
@MainActor
@Suite("Settings notice and setup summary contrast", .serialized)
struct SettingsNoticeContrastTests {
    /// Solid blocks: the colour itself, without the softened edges of letters.
    private static let words = String(repeating: "\u{2588}", count: 8)

    /// How much white the words add to the plate they stand on, 0 to 1. It does not depend on how this renderer draws the plate's
    /// material. Both are read on the middle row: the plate at 6 points, before the symbol, and the words past it.
    private func strength(_ view: some View) throws -> Double {
        let renderer = ImageRenderer(content: view.frame(width: 240).background(.black).environment(\.colorScheme, .dark))
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        let pixels = [UInt8](try TestBitmap.rgba(image))
        func green(_ x: Int) -> Double { Double(pixels[(image.height / 2 * image.width + x) * 4 + 1]) / 255 }
        let plate = green(6), words = (60..<90).map(green).max() ?? 0
        try #require(plate < 0.6, "the plate is drawn as \(plate)")
        return (words - plate) / (1 - plate)
    }

    /// The app's own grey for small text is white at 0.76. The system's, which was here, comes out near 0.6.
    @Test func bothUseTheReadableGrey() throws {
        let measured = try VPColor.$themeOverride.withValue(.midnight) {
            (notice: try strength(SettingsNoticeBanner(notice: .warning(Self.words))),
             summary: try strength(WizardSummaryRow(icon: "film", text: Self.words)))
        }
        print("U78 notice=\(measured.notice) summary=\(measured.summary)")
        #expect(measured.notice >= 0.7, "\(measured.notice)")
        #expect(measured.summary >= 0.7, "\(measured.summary)")
    }
}
#endif
