import CoreGraphics
import SwiftUI
import Testing
@testable import VPStudio

/// Live finding on candidate 44: the title page's black stopped above the
/// bottom inset (the page's 128 pt scrim inset plus the tab ornament's), so the
/// window's grey glass showed under a hard seam. This mounts the page's real
/// surface chain (DetailPageSurface) in a window-sized frame with both insets
/// and reads the whole window, down to its last row, not the safe area.
/// On the candidate 44 code (a view background with no ignoresSafeArea) every
/// row below y = 628 is transparent, so the bottom samples fail.
@MainActor
@Suite("Title page surface fills the window")
struct DetailPageSurfaceTests {
    private func pixel(_ image: CGImage, x: Int, y: Int) -> (r: Int, g: Int, b: Int, a: Int) {
        var bytes = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
        return (Int(bytes[0]), Int(bytes[1]), Int(bytes[2]), Int(bytes[3]))
    }

    private func render(_ view: some View) throws -> CGImage {
        let renderer = ImageRenderer(content: view.frame(width: 1_280, height: 780).environment(\.colorScheme, .dark))
        renderer.scale = 1
        return try #require(renderer.cgImage)
    }

    /// Home's background is translucent (window glass shows through it), so the
    /// page is compared with Home's own background at the same points rather
    /// than with full opacity (candidate 46).
    @Test func theBackgroundReachesTheWindowsBottomEdge() throws {
        let window = try render(ScrollView { Color.clear.frame(height: 2_000) }
            .modifier(DetailPageSurface())
            // The tab ornament's inset below the page's own scrim inset.
            .safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: 24) })
        let home = try render(Color.clear.background { VPBackground(suppressesMaterial: true) })
        #expect(window.height == 780)
        // The scrim band: rows 628 to 755 (the page's 128 pt inset above the
        // 24 pt ornament inset). Rows 756 to 779 sit under the ornament, below it.
        let band = (780 - 24 - Int(SeriesDetailPresentationPolicy.bottomViewportInset))..<(780 - 24)
        for y in [100, 600, 660, 720, 760, 779] {
            let row = pixel(window, x: 640, y: y), ref = pixel(home, x: 640, y: y)
            #expect(row.a > 0, "window row \(y) of 780 shows through: \(row)")
            if band.contains(y) {
                // The scrim may darken and thicken Home's background, never
                // lighten it or let more of the window through.
                #expect(row.a >= ref.a - 2, "row \(y): page alpha \(row.a) below Home \(ref.a)")
                #expect(row.r <= ref.r + 2 && row.g <= ref.g + 2 && row.b <= ref.b + 2, "row \(y): \(row) vs \(ref)")
            } else {
                #expect(abs(row.a - ref.a) <= 3, "row \(y): page alpha \(row.a) vs Home \(ref.a)")
                #expect(abs(row.r - ref.r) <= 2 && abs(row.g - ref.g) <= 2 && abs(row.b - ref.b) <= 2, "row \(y): \(row) vs \(ref)")
            }
        }
    }
}
