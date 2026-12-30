import CoreGraphics
import Foundation
import SwiftUI
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import VPStudio

@MainActor
@Suite("Detail banner and portrait presentation", .serialized)
struct DetailBannerShapeTests {
    @Test func catalogArtworkRoleIsDeterminedByDecodedPixels() {
        typealias Shape = DetailHeroArtworkPresentationPolicy
        #expect(Shape.isPortraitOrSquare(CGSize(width: 400, height: 600)))
        #expect(Shape.isPortraitOrSquare(CGSize(width: 400, height: 400)))
        #expect(!Shape.isPortraitOrSquare(CGSize(width: 1280, height: 720)))
        #expect(!Shape.isPortraitOrSquare(nil))
        #expect(!Shape.isPortraitOrSquare(CGSize(width: CGFloat.nan, height: 900)))
    }

    #if os(visionOS)
    @Test(arguments: [false, true])
    func aPortraitMisfiledAsABannerShowsBothEndsOfTheCover(largest: Bool) throws {
        let fixture = DetailBannerShapeFixture()
        let cover = try fixture.render(.portraitAsBackdrop, largest: largest)
        #expect(cover.orange > 2_000 && cover.cyan > 2_000)
        let bounds = try #require(cover.coverXRange)
        #expect(bounds.lowerBound >= 15 && bounds.upperBound < 140 && bounds.count < 108)
    }

    @Test func anAlreadyAvailableWidePreviewReplacesTheMisfiledBanner() throws {
        let fixture = DetailBannerShapeFixture()
        let selected = try fixture.render(.alternateLandscape, largest: false)
        #expect(selected.green > 15_000)
        #expect(selected.orange == 0 && selected.cyan == 0)
    }

    @Test func aSeparatePosterRemainsAuthoritativeAndNormalBannersStayWide() throws {
        let fixture = DetailBannerShapeFixture()
        let separate = try fixture.render(.portraitWithSeparatePoster, largest: false)
        #expect(separate.magenta > 3_000 && separate.orange == 0 && separate.cyan == 0)
        let wide = try fixture.render(.normalLandscape, largest: false)
        #expect(wide.green > 15_000 && wide.magenta > 3_000)
        #expect(wide.orange == 0 && wide.cyan == 0)
        let none = try fixture.render(.noArtwork, largest: false)
        #expect(none.magenta + none.green + none.orange + none.cyan == 0)
    }
    #endif
}

#if os(visionOS)
@MainActor
private struct DetailBannerShapeFixture {
    enum Variant: String {
        case portraitAsBackdrop = "portrait-as-backdrop"
        case alternateLandscape = "alternate-landscape"
        case portraitWithSeparatePoster = "separate-cover"
        case normalLandscape = "normal-landscape"
        case noArtwork = "no-artwork"
    }

    struct Pixels {
        var orange = 0
        var cyan = 0
        var green = 0
        var magenta = 0
        var coverXRange: ClosedRange<Int>?
    }

    func render(_ variant: Variant, largest: Bool) throws -> Pixels {
        let id = UUID().uuidString
        let title = "The Signal"
        let hasBackdrop = variant != .noArtwork
        let hasPoster = variant == .normalLandscape || variant == .portraitWithSeparatePoster
        let alternate = variant == .alternateLandscape ? "/\(id)-preview.jpg" : nil
        let item = MediaItem(id: "movie-omdb-tt1170440", type: .movie, title: title, year: 2024,
            posterPath: hasPoster ? "/\(id)-cover.jpg" : nil, backdropPath: hasBackdrop ? "/\(id)-backdrop.jpg" : nil)
        let preview = MediaPreview(id: item.id, type: item.type, title: item.title, year: item.year, backdropPath: alternate)
        let cache = SecureArtworkMemoryCache.shared
        let landscape = try artwork(width: 640, height: 360, first: [0.12, 0.83, 0.32])
        if let backdrop = item.backdropURL {
            let image = variant == .normalLandscape ? landscape : try artwork(width: 180, height: 270,
                first: [0.98, 0.45, 0.04], second: [0.04, 0.75, 0.90])
            cache.store(image, for: backdrop)
        }
        if let previewBackdrop = preview.backdropURL { cache.store(landscape, for: previewBackdrop) }
        if let poster = item.posterURL {
            cache.store(try artwork(width: 180, height: 270, first: [0.81, 0.12, 0.78]), for: poster,
                maximumPixelSize: MediaCardPresentation.poster.maximumPixelSize)
        }
        let view = DetailHeroHeader(artwork: .init(detail: item, preview: preview), title: title, mediaType: item.type)
            .environment(\.artworkDemandSuspended, true)
            .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
            .environment(\.colorScheme, .dark)
            .frame(width: largest ? 520 : 880, height: 660)
            .background(VPColor.abyss)
        let renderer = ImageRenderer(content: view)
        let image = try #require(renderer.cgImage)
        if let dir = ProcessInfo.processInfo.environment["VPSTUDIO_DETAIL_BANNER_SHAPE_RENDER"] {
            let url = URL(fileURLWithPath: dir).appendingPathComponent("\(variant.rawValue)-\(largest ? "largest" : "standard").png")
            try #require(UIImage(cgImage: image).pngData()).write(to: url)
        }
        return try inspect(image)
    }

    private func artwork(width: Int, height: Int, first: [CGFloat], second: [CGFloat]? = nil) throws -> CGImage {
        let context = try bitmap(width: width, height: height)
        func paint(_ color: [CGFloat], y: Int, height: Int) {
            context.setFillColor(red: color[0], green: color[1], blue: color[2], alpha: 1)
            context.fill(CGRect(x: 0, y: y, width: width, height: height))
        }
        if let second {
            paint(first, y: height / 2, height: height / 2)
            paint(second, y: 0, height: height / 2)
        } else {
            paint(first, y: 0, height: height)
        }
        return try #require(context.makeImage())
    }

    private func bitmap(width: Int, height: Int) throws -> CGContext {
        try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    }

    private func inspect(_ image: CGImage) throws -> Pixels {
        let ctx = try bitmap(width: image.width, height: image.height)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let bytes = try #require(ctx.data).assumingMemoryBound(to: UInt8.self)
        var result = Pixels()
        var minX = image.width, maxX = -1
        for y in 0..<image.height {
            for x in 0..<image.width {
                let i = y * ctx.bytesPerRow + x * 4
                let r = bytes[i], g = bytes[i + 1], b = bytes[i + 2]
                let orange = r > 170 && (62...162).contains(g) && b < 50
                let cyan = r < 45 && g > 120 && b > 140
                if orange { result.orange += 1 }
                if cyan { result.cyan += 1 }
                if r < 65 && g > 125 && (52...105).contains(b) { result.green += 1 }
                if r > 123 && g < 62 && b > 115 { result.magenta += 1 }
                if orange || cyan { minX = min(minX, x); maxX = max(maxX, x) }
            }
        }
        result.coverXRange = maxX >= minX ? minX...maxX : nil
        return result
    }
}
#endif
