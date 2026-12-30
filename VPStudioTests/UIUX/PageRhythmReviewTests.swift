import CoreGraphics
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

/// B7 and B8 as adopted (2026-12-21): Home, the title page and the service
/// pages share Home's window background; the title page's artwork fades into
/// it with no edge where the art ends (with or without a backdrop); Home's
/// sections and rows use the tighter spacing.
@MainActor
@Suite("Shared page background", .serialized)
struct SharedPageBackgroundTests {
    private func render(_ view: some View, width: CGFloat) throws -> CGImage {
        let content = view.frame(width: width)
            .environment(\.colorScheme, .dark)
            .environment(\.secureArtworkRequestPool, NoNetworkHarness.artworkPool())
        let renderer = ImageRenderer(content: content)
        renderer.scale = 1
        return try #require(renderer.cgImage)
    }

    private func pixel(_ image: CGImage, x: Int, y: Int) -> (r: Int, g: Int, b: Int, a: Int) {
        var bytes = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
        return (Int(bytes[0]), Int(bytes[1]), Int(bytes[2]), Int(bytes[3]))
    }

    private func luminance(_ p: (r: Int, g: Int, b: Int, a: Int)) -> Double {
        0.2126 * Double(p.r) + 0.7152 * Double(p.g) + 0.0722 * Double(p.b)
    }

    /// The largest change between neighbouring rows down one column.
    private func largestStep(_ image: CGImage, x: Int, rows: Range<Int>) -> (step: Double, at: Int) {
        var worst = (step: 0.0, at: rows.lowerBound)
        var previous = luminance(pixel(image, x: x, y: rows.lowerBound))
        for y in rows.dropFirst() {
            let value = luminance(pixel(image, x: x, y: y))
            if abs(value - previous) > worst.step { worst = (abs(value - previous), y) }
            previous = value
        }
        return worst
    }

    private func titlePage(backdrop: Bool) throws -> some View {
        let preview = MediaPreview(id: "movie-tmdb-7798", type: .movie, title: "The Fixture Observatory", year: 2026,
                                   backdropPath: backdrop ? "/shared-background-backdrop.jpg" : nil, tmdbId: 7_798)
        if backdrop {
            let url = try #require(preview.backdropURL)
            let size = CGSize(width: 1_280, height: 720)
            let art = try #require(UIGraphicsImageRenderer(size: size, format: {
                let format = UIGraphicsImageRendererFormat(); format.scale = 1; return format
            }()).image { context in
                let colors = [UIColor(red: 0.95, green: 0.62, blue: 0.30, alpha: 1).cgColor,
                              UIColor(red: 0.20, green: 0.36, blue: 0.70, alpha: 1).cgColor]
                let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: nil)!
                context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
            }.cgImage)
            SecureArtworkMemoryCache.shared.store(art, for: url, maximumPixelSize: SecureArtworkImagePolicy.thumbnailDimension)
        }
        return VStack(alignment: .leading, spacing: 24) {
            DetailHeroHeader(artwork: DetailHeroArtworkSources(detail: nil, preview: preview),
                             title: preview.title, mediaType: .movie)
            Color.clear.frame(height: 300)
        }
        .background { DetailPageBackground() }
    }

    @Test func homeUsesTheTighterSpacing() {
        #expect(DiscoverLayoutPolicy.homeColumnSpacing == 20)
        #expect(MediaRowScrollCuePolicy.verticalEffectMargin == 4)
    }

    @Test func titleAndServicePagesShareHomesBackground() throws {
        let reference = try render(Color.clear.frame(height: 360).background { VPBackground(suppressesMaterial: true) }, width: 900)
        let service = try render(Color.clear.frame(height: 360).background { ServicePageBackground() }, width: 900)
        let title = try render(Color.clear.frame(height: 360).background { DetailPageBackground() }, width: 900)
        for (x, y) in [(20, 20), (450, 180), (880, 340)] {
            let ref = pixel(reference, x: x, y: y)
            for (name, image) in [("service", service), ("title", title)] {
                let p = pixel(image, x: x, y: y)
                #expect(abs(p.r - ref.r) <= 2 && abs(p.g - ref.g) <= 2 && abs(p.b - ref.b) <= 2 && abs(p.a - ref.a) <= 2,
                        "\(name) at (\(x), \(y)): \(p) vs Home \(ref)")
            }
        }
        // At rest the bar shows the page's own background (no band); scrolled, it gets its surface.
        #expect(DetailNavigationBackdropPolicy.surface(headingIsVisible: true) == .clear)
        #expect(DetailNavigationBackdropPolicy.surface(headingIsVisible: false) != .clear)
    }

    /// Candidate 46's render showed a line at y ≈ 243 where the art ended in a
    /// fixed dark colour. Down a column through the art and past its end, no
    /// step may exceed the gradients' own (a pixel or two per row).
    @Test(arguments: [true, false])
    func noEdgeWhereTheArtworkEnds(backdrop: Bool) throws {
        let image = try render(try titlePage(backdrop: backdrop), width: 1_280)
        let bottom = min(image.height - 4, Int(SeriesDetailPresentationPolicy.heroHeight) + 200)
        let worst = largestStep(image, x: 1_250, rows: 8..<bottom)
        #expect(worst.step <= 3, "backdrop \(backdrop): a \(worst.step) step at y = \(worst.at)")
    }
}
