import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import VPStudio

/// Pins the decode-off-main-actor policy for artwork: the expensive ImageIO thumbnail synthesis is
/// `nonisolated` (so `SecureAsyncArtworkImage` / `MediaCardView` can run it off the main actor) and
/// honors the size/downsample budget.
@Suite("Secure Artwork Decode Policy", .serialized)
struct SecureArtworkDecodePolicyTests {
    @Test func decodedThumbnailProducesBitmapForValidImage() throws {
        let data = try Self.pngData(width: 96, height: 96)
        let cgImage = SecureArtworkImagePolicy.decodedThumbnail(from: data)
        #expect(cgImage != nil)
        if let cgImage {
            #expect(max(cgImage.width, cgImage.height) <= SecureArtworkImagePolicy.thumbnailDimension)
        }
    }

    @Test func decodedThumbnailDownsamplesOversizedSourceToBudget() throws {
        let data = try Self.pngData(width: 4_000, height: 3_000)
        let cgImage = SecureArtworkImagePolicy.decodedThumbnail(from: data)
        #expect(cgImage != nil)
        if let cgImage {
            // The whole point of the off-main step: a large source is reduced to the ≤2048px budget.
            #expect(max(cgImage.width, cgImage.height) <= SecureArtworkImagePolicy.thumbnailDimension)
        }
    }

    @Test func decodedThumbnailRejectsNonImageData() {
        #expect(SecureArtworkImagePolicy.decodedThumbnail(from: Data([0x00, 0x01, 0x02, 0x03])) == nil)
    }

    @Test func decodedImageConvenienceStillWrapsValidSource() throws {
        let data = try Self.pngData(width: 64, height: 64)
        #expect(SecureArtworkImagePolicy.decodedImage(from: data) != nil)
    }

    @Test func decodedCacheRejectsInFlightStoreAfterDataReset() throws {
        let data = try Self.pngData(width: 32, height: 32)
        let image = try #require(SecureArtworkImagePolicy.decodedThumbnail(from: data))
        let url = URL(string: "https://image.tmdb.org/t/p/w500/cache-reset-race.png")!

        let cache = SecureArtworkMemoryCache()
        let staleGeneration = cache.generation
        cache.removeAll()
        cache.store(image, for: url, ifGeneration: staleGeneration)

        #expect(cache.image(for: url) == nil)
    }

    @Test func retiredReadersCannotAdoptAThumbnailFromTheNewGeneration() throws {
        let image = try #require(SecureArtworkImagePolicy.decodedThumbnail(from: Self.pngData(width: 32, height: 32)))
        let url = URL(string: "https://image.tmdb.org/t/p/w500/retired-reader.jpg")!
        let cache = SecureArtworkMemoryCache()
        let retired = cache.generation
        cache.removeAll()
        cache.store(image, for: url, maximumPixelSize: 512, ifGeneration: cache.generation)

        #expect(cache.image(for: url, maximumPixelSize: 512, ifGeneration: retired) == nil)
        #expect(cache.image(for: url, maximumPixelSize: 768, ifGeneration: cache.generation) == nil)
        #expect(cache.image(for: url, maximumPixelSize: 512, ifGeneration: cache.generation) === image)
    }

    @Test @MainActor func recreatedArtworkUsesTheExactWarmCacheWithoutAnAsyncHandoff() throws {
        let url = URL(string: "https://image.tmdb.org/t/p/w500/first-render-\(UUID()).jpg")!
        let bitmap = try #require(SecureArtworkImagePolicy.decodedThumbnail(from: Self.pngData(width: 32, height: 32)))
        SecureArtworkMemoryCache.shared.store(bitmap, for: url, maximumPixelSize: 512)

        #expect(try Self.isWarmRender(url: url, maximumPixelSize: 512))
    }

    @Test @MainActor func disallowedArtworkNeverPaintsEvenIfItsBitmapIsCached() throws {
        let url = URL(string: "https://127.0.0.1/first-render-\(UUID()).jpg")!
        let bitmap = try #require(SecureArtworkImagePolicy.decodedThumbnail(from: Self.pngData(width: 32, height: 32)))
        SecureArtworkMemoryCache.shared.store(bitmap, for: url, maximumPixelSize: 512)

        #expect(try !Self.isWarmRender(url: url, maximumPixelSize: 512))
    }

    @Test @MainActor func exactSearchKeepsBackdropOnlyArtworkAtLargestTextInBothLayouts() throws {
        let item = MediaPreview(id: "search-fixture", type: .movie,
            title: "The Wide Search Artwork", backdropPath: "/spotlight-\(UUID()).jpg")
        let url = try #require(item.backdropURL)
        let cache = SecureArtworkMemoryCache.shared
        try cache.store(Self.solidImage(width: 160, height: 90, green: true), for: url, maximumPixelSize: 1_024)

        let wide = try Self.spotlightPixels(for: item, width: 880, green: true)
        let narrow = try Self.spotlightPixels(for: item, width: 440, green: true)
        #expect(wide.count > 8_000 && narrow.count > 8_000)
        #expect(abs(wide.aspectRatio - 16.0 / 9.0) < 0.09)
        #expect(abs(narrow.aspectRatio - 16.0 / 9.0) < 0.09)
        #expect(wide.minX > 600 && narrow.minX < 100)
    }

    @Test @MainActor func exactSearchFitsAlternateAfterPosterMissButKeepsARealPortrait() throws {
        let item = MediaPreview(id: "search-fixture", type: .movie, title: "The Two Search Images",
            posterPath: "/poster-\(UUID()).jpg", backdropPath: "/backdrop-\(UUID()).jpg")
        let poster = try #require(item.posterURL)
        let backdrop = try #require(item.backdropURL)
        let cache = SecureArtworkMemoryCache.shared
        try cache.store(Self.solidImage(width: 160, height: 90, green: true), for: backdrop, maximumPixelSize: 1_024)
        cache.rememberMissing(poster, ifGeneration: cache.generation)
        let alternate = try Self.spotlightPixels(for: item, width: 880, green: true)
        #expect(alternate.count > 5_000)
        #expect(abs(alternate.aspectRatio - 16.0 / 9.0) < 0.09)

        try cache.store(Self.solidImage(width: 60, height: 90, green: false), for: poster, maximumPixelSize: 360)
        let portrait = try Self.spotlightPixels(for: item, width: 880, green: false)
        #expect(portrait.count > 5_000)
        #expect(abs(portrait.aspectRatio - 2.0 / 3.0) < 0.09)
        let suppressedAlternate = try Self.spotlightPixels(for: item, width: 880, green: true)
        #expect(suppressedAlternate.count == 0)
    }

    @Test func visibleArtworkDecodesAheadOfPreloads() {
        #expect(ArtworkLoadPurpose.display.priority == .userInitiated)
        #expect(ArtworkLoadPurpose.preload.priority == .utility)
    }

    @Test func browseThumbnailsUseTheirOwnPixelAndCacheBudget() throws {
        let data = try Self.pngData(width: 1800, height: 2700)
        let poster = try #require(SecureArtworkImagePolicy.decodedThumbnail(from: data, maximumPixelSize: 512))
        let hero = try #require(SecureArtworkImagePolicy.decodedThumbnail(from: data))
        #expect(max(poster.width, poster.height) <= 512)
        #expect(poster.bytesPerRow * poster.height < hero.bytesPerRow * hero.height / 8)
        #expect(SecureArtworkImagePolicy.decodedThumbnail(from: data, maximumPixelSize: 0) == nil)
        let url = URL(string: "https://image.tmdb.org/t/p/w500/size-aware-test.png")!
        let cache = SecureArtworkMemoryCache()
        cache.store(poster, for: url, maximumPixelSize: 512)
        #expect(cache.image(for: url, maximumPixelSize: 512)?.width == poster.width)
        #expect(cache.image(for: url, maximumPixelSize: 2048) == nil)
        cache.store(hero, for: url, maximumPixelSize: 2048)
        #expect(cache.image(for: url, maximumPixelSize: 2048)?.height == hero.height)
    }

    @Test func homeAndPreloadSurviveUniverseAndGuideBanners() throws {
        let cache = SecureArtworkMemoryCache()
        let banner = try Self.solidImage(width: 1536, height: 864, green: true)
        let logo = try Self.solidImage(width: 1000, height: 1000, green: false)
        let pages = ["home", "next", "universe", "guide"].map { URL(string: "https://image.tmdb.org/t/p/original/\($0).jpg")! }
        let logos = ["home", "next"].map { URL(string: "https://image.tmdb.org/t/p/original/\($0).png")! }
        for (index, url) in pages.enumerated() {
            cache.store(banner, for: url, maximumPixelSize: 1536)
            if index < logos.count { cache.store(logo, for: logos[index], maximumPixelSize: 1000) }
        }
        #expect(pages.allSatisfy { cache.image(for: $0, maximumPixelSize: 1536) === banner })
        #expect(logos.allSatisfy { cache.image(for: $0, maximumPixelSize: 1000) === logo })
    }

    @MainActor @Test func recentlyReadLargeArtworkOutlivesColdEntries() throws {
        let cache = SecureArtworkMemoryCache()
        let banner = try Self.solidImage(width: 96, height: 54, green: true)
        let urls = (0..<33).map { URL(string: "https://image.tmdb.org/t/p/original/large-\($0).jpg")! }
        for url in urls.prefix(30) { cache.store(banner, for: url, maximumPixelSize: 1536) }
        #expect(cache.image(for: urls[0], maximumPixelSize: 1536) === banner)
        #expect(cache.featuredTint(for: urls[1]) != nil)
        let display = SecureArtworkPresentation()
        let hero = SecureArtworkPresentation.Identity(url: urls[2], maximumPixelSize: 1536, generation: cache.generation)
        display.retainPaintedPhase(.success(SecureArtworkImagePolicy.image(from: banner)), for: hero)
        #expect(display.paint(for: hero, cache: cache, alternateSizes: []).followUp == .none)
        for url in urls.suffix(3) { cache.store(banner, for: url, maximumPixelSize: 1536) }
        for url in urls.prefix(3) { #expect(cache.image(for: url, maximumPixelSize: 1536) === banner) }
        for url in urls[3...5] { #expect(cache.image(for: url, maximumPixelSize: 1536) == nil) }
    }

    @Test func visitingLargeArtworkDoesNotEvictWarmBrowserPosters() throws {
        let cache = SecureArtworkMemoryCache()
        let poster = try Self.solidImage(width: 342, height: 512, green: false)
        let backdrop = try Self.solidImage(width: 1920, height: 1080, green: true)
        let posters = (0..<36).map { URL(string: "https://image.tmdb.org/t/p/w342/poster-\($0).jpg")! }
        let backdrops = (0..<10).map { URL(string: "https://image.tmdb.org/t/p/original/backdrop-\($0).jpg")! }
        let generation = cache.generation
        for url in posters { cache.store(poster, for: url, maximumPixelSize: 512) }
        for url in backdrops { cache.store(backdrop, for: url, maximumPixelSize: 2048) }

        #expect(posters.allSatisfy { cache.image(for: $0, maximumPixelSize: 512) === poster })
        let latest = try #require(backdrops.last)
        #expect(cache.image(for: latest, maximumPixelSize: 2048) === backdrop)
        cache.removeAll()
        for (image, url, size) in [(poster, posters[0], 512), (backdrop, latest, 2048)] {
            cache.store(image, for: url, maximumPixelSize: size, ifGeneration: generation)
            #expect(cache.image(for: url, maximumPixelSize: size) == nil)
        }
    }

    // MARK: - Helpers

    private static func solidImage(width: Int, height: Int, green: Bool) throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 0.05, green: green ? 0.90 : 0.12, blue: green ? 0.15 : 0.96, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try #require(context.makeImage())
    }

    @MainActor private static func spotlightPixels(for item: MediaPreview, width: CGFloat, green: Bool) throws
        -> (count: Int, minX: Int, aspectRatio: Double) {
        let view = SearchResultStage(spotlight: item, hasOtherResults: true, onSpotlightSelect: { _ in }) { EmptyView() }
            .environment(\.dynamicTypeSize, .accessibility5)
            .environment(\.colorScheme, .dark)
            .frame(width: width)
        let image = try #require(ImageRenderer(content: view).cgImage)
        let stride = image.width * 4
        let context = try #require(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
            bytesPerRow: stride, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        var minX = image.width, maxX = 0, minY = image.height, maxY = 0, count = 0
        for y in 0..<image.height {
            for x in 0..<image.width {
                let i = stride * y + 4 * x
                guard bytes[i] < 55,
                      (green ? bytes[i + 1] > 180 && bytes[i + 2] < 70 : bytes[i + 2] > 190 && bytes[i + 1] < 65)
                else { continue }
                minX = min(minX, x)
                maxX = max(maxX, x)
                minY = min(minY, y)
                maxY = max(maxY, y)
                count += 1
            }
        }
        return (count, minX, count > 0 ? Double(maxX - minX + 1) / Double(maxY - minY + 1) : 0)
    }

    @MainActor private static func isWarmRender(url: URL, maximumPixelSize: Int) throws -> Bool {
        let view = SecureAsyncArtworkImage(url: url, maximumPixelSize: maximumPixelSize) { phase in
            if case .success = phase { Color.green } else { Color.red }
        }
        .frame(width: 12, height: 18)
        let bitmap = try #require(ImageRenderer(content: view).cgImage)
        let pixel = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        pixel.draw(bitmap, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let bytes = try #require(pixel.data).assumingMemoryBound(to: UInt8.self)
        return bytes[1] > bytes[0]
    }

    private static func pngData(width: Int, height: Int) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw DecodeTestError.contextCreationFailed
        }
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = context.makeImage() else {
            throw DecodeTestError.imageCreationFailed
        }
        let buffer = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            buffer as CFMutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw DecodeTestError.destinationCreationFailed
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw DecodeTestError.encodeFailed
        }
        return buffer as Data
    }


    private enum DecodeTestError: Error {
        case contextCreationFailed
        case imageCreationFailed
        case destinationCreationFailed
        case encodeFailed
    }
}
