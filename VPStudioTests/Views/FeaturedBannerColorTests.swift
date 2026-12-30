import Foundation
import SwiftUI
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import VPStudio

@MainActor @Suite("Featured artwork color and readability")
struct FeaturedBannerColorTests {
    private let size = DiscoverFeaturedArtwork.backdropSize

    private func image(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, fraction: CGFloat = 1,
                       alpha: CGFloat = 1, width: Int = 320) throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: width, height: 180, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: r, green: g, blue: b, alpha: alpha)
        context.fill(CGRect(x: 0, y: 0, width: CGFloat(width) * fraction, height: 180))
        return try #require(context.makeImage())
    }

    @Test func protectsTheCopyRatherThanAFixedFractionOfTheWindow() {
        for width in [800, 960, 1440, 2000] as [CGFloat] {
            let edge = DiscoverFeaturedStageLayout.copyEdge(width: width)
            #expect(abs(edge * width - (DiscoverFeaturedStageLayout.overlayCopyWidth + VPSpace.section)) < 0.01)
            #expect(edge < 0.70)
        }
        for width in [CGFloat.zero, -1, 200, .infinity, .nan] {
            #expect(DiscoverFeaturedStageLayout.copyEdge(width: width) == 1)
        }
    }

    @Test func grayBlackTransparentSparseAndPortraitImagesStayNeutral() throws {
        for bitmap in try [image(1, 1, 1), image(0.4, 0.4, 0.4), image(0, 0, 0.16), image(1, 0, 0, alpha: 0.25),
                           image(0, 1, 0, fraction: 0.02), image(1, 0, 0, width: 120)] {
            #expect(FeaturedBannerTint.sample(bitmap) == nil)
        }
        for bitmap in try [image(1, 0, 0), image(0, 1, 0), image(0, 0, 1), image(1, 1, 0)] {
            let color = try #require(FeaturedBannerTint.sample(bitmap))
            #expect(min(color.red, color.green, color.blue) >= 0.67)
            #expect(max(color.red, color.green, color.blue) == 1)
        }
    }

    @Test func tintIsOwnedByTheExactDecodedBackdropAndClearedWithIt() throws {
        let cache = SecureArtworkMemoryCache()
        let item = MediaPreview(id: "one", type: .series, title: "First", backdropPath: "/one.jpg")
        let url = try #require(DiscoverFeaturedArtwork.backdrop(item))
        let generation = cache.generation
        let sea = try image(0.1, 0.6, 0.9)
        cache.store(sea, for: url, maximumPixelSize: 512)
        #expect(cache.featuredTint(for: url) == nil)
        cache.store(sea, for: url, maximumPixelSize: size)
        let cool = try #require(cache.featuredTint(for: url))
        #expect(cool.blue > cool.green && cool.green > cool.red)
        var changed = item
        changed.backdropPath = "/changed.jpg"
        #expect(DiscoverFeaturedArtwork.tint(for: changed, appearance: .init(), increasedContrast: false, cache: cache) == nil)
        cache.store(try image(0.9, 0.3, 0.2), for: url, maximumPixelSize: size)
        let warm = try #require(cache.featuredTint(for: url))
        #expect(warm.red > warm.blue)
        cache.store(try image(0.6, 0.6, 0.6), for: url, maximumPixelSize: size)
        #expect(cache.featuredTint(for: url) == nil)
        cache.store(sea, for: url, maximumPixelSize: size)
        cache.removeAll()
        cache.store(sea, for: url, maximumPixelSize: size, ifGeneration: generation)
        #expect(cache.featuredTint(for: url) == nil)
    }

    @Test func largeArtworkMakesRoomForTheIncomingBannerWithoutGrowingTheBudget() throws {
        let cache = SecureArtworkMemoryCache()
        let context = try #require(CGContext(data: nil, width: 1536, height: 864, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 0.08, green: 0.35, blue: 0.9, alpha: 1)
        context.fill(.init(x: 0, y: 0, width: 1536, height: 864))
        let banner = try #require(context.makeImage())
        let urls = (0..<12).map { URL(string: "https://image.tmdb.org/t/p/w1280/featured-\($0).jpg")! }
        let poster = try image(0.7, 0.1, 0.2, width: 120)
        cache.store(poster, for: urls[0], maximumPixelSize: 512)
        for url in urls {
            cache.store(banner, for: url, maximumPixelSize: size)
            #expect(cache.image(for: url, maximumPixelSize: size) === banner)
            #expect(cache.featuredTint(for: url) != nil)
            let retained = urls.filter { cache.image(for: $0, maximumPixelSize: size) != nil }
            #expect(retained.count * banner.bytesPerRow * banner.height <= 32 * 1_024 * 1_024)
        }
        #expect(cache.image(for: urls[0], maximumPixelSize: 512) === poster)
        #expect(cache.featuredTint(for: urls[0]) == nil)
        for _ in 0..<10 { cache.store(banner, for: urls[11], maximumPixelSize: size) }
        #expect(cache.featuredTint(for: urls[10]) != nil)
        cache.removeAll()
        #expect(cache.featuredTint(for: urls[11]) == nil)
    }

    @Test func contrastAndExplicitThemeChoicesTakePrecedenceOverArt() throws {
        let cache = SecureArtworkMemoryCache()
        let item = MediaPreview(id: "one", type: .series, title: "First", backdropPath: "/one.jpg")
        let url = try #require(DiscoverFeaturedArtwork.backdrop(item))
        cache.store(try image(1, 0, 0), for: url, maximumPixelSize: size)
        var preferences = VPAppearancePreferences()
        func tint(_ increased: Bool = false) -> FeaturedBannerTint? {
            DiscoverFeaturedArtwork.tint(for: item, appearance: preferences, increasedContrast: increased, cache: cache)
        }
        #expect(tint() != nil)
        #expect(tint(true) == nil)
        preferences.contrast = .high
        #expect(tint() == nil)
        preferences.contrast = .standard
        for accent in VPInterfaceAccent.allCases where accent != .theme {
            preferences.accent = accent
            #expect(tint() == nil)
        }
    }

    #if canImport(UIKit)
    private func render(_ image: CGImage, name: String, stacked: Bool) async throws -> CGImage {
        let item = MediaPreview(id: name, type: .series, title: "Tides of Winter", year: 2026,
                                backdropPath: "/\(UUID()).jpg", imdbRating: 8.7)
        let cache = SecureArtworkMemoryCache.shared
        let pool = SecureArtworkRequestPool(cache: cache) { _ in image }
        let request = try #require(DiscoverFeaturedArtwork.primary(item))
        #expect(await pool.preloadIfIdle(request, generation: cache.generation) == .ready)
        let view = FeaturedHeroView(item: item, height: 340, stacksInformation: stacked,
                                    onPlay: { Issue.record("Unexpected opening") }, onShowInfo: {})
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: stacked ? 470 : 800).background(.black)
            .environment(\.dynamicTypeSize, stacked ? .accessibility5 : .large)
            .environment(\.artworkDemandSuspended, true)
            .environment(\.colorScheme, .dark)
        let output = try #require(ImageRenderer(content: view).cgImage)
        if let path = ProcessInfo.processInfo.environment["VPSTUDIO_FEATURED_COLORS"] {
            let data = try #require(UIImage(cgImage: output).pngData())
            try data.write(to: URL(fileURLWithPath: path).appending(path: name + ".png"))
        }
        return output
    }

    @Test func preparedBannerChangesThePrimaryFillWithoutShiftingControls() async throws {
        let cool = try await render(image(0.02, 0.5, 0.91), name: "cool", stacked: false)
        let warm = try await render(image(0.92, 0.24, 0.18), name: "warm", stacked: false)
        let neutral = try await render(image(0.5, 0.5, 0.5), name: "neutral", stacked: false)
        let large = try await render(image(0.1, 0.72, 0.48), name: "large", stacked: true)
        #expect(cool.height == 340 && warm.height == 340 && neutral.height == 340)
        #expect(large.width == 470 && large.height > 340)
        func fill(_ image: CGImage) throws -> [Int] {
            let region = try #require(image.cropping(to: .init(x: 47, y: image.height - 50, width: 3, height: 3)))
            let context = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(region, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            let bytes = try #require(context.data?.assumingMemoryBound(to: UInt8.self))
            return [Int(bytes[0]), Int(bytes[1]), Int(bytes[2])]
        }
        let c = try fill(cool), w = try fill(warm), n = try fill(neutral)
        #expect(c[2] > c[0] + 25)
        #expect(w[0] > w[2] + 25)
        #expect(n.allSatisfy { $0 >= 245 })
    }
    #endif
}
