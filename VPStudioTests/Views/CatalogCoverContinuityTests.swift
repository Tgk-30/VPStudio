import CoreGraphics
import Foundation
import SwiftUI
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import VPStudio

@MainActor
@Suite("Catalog cover continuity", .serialized)
struct CatalogCoverContinuityTests {
    @Test(arguments: [512, 1_024])
    func shelfPaintsTheWholeWarmBackdropBeforeAndAfterAPosterMiss(backdropSize: Int) throws {
        let fixture = try Fixture(backdropSize: backdropSize)
        let pending = try render(shelf(fixture.item), name: "shelf-pending-\(backdropSize)")
        #expect(pending.green > 8_000 && pending.copper > 1_000)

        fixture.markPosterMissing()
        let missing = try render(shelf(fixture.item), name: "shelf-missing-\(backdropSize)")
        #expect(missing == pending)
    }

    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func exactMatchKeepsArtworkWhilePortraitLoads(size: DynamicTypeSize) throws {
        let fixture = try Fixture(backdropSize: 1_024)
        let screen = spotlight(fixture.item).environment(\.dynamicTypeSize, size)
        let pending = try render(screen, name: "spotlight-pending-\(size)")
        #expect(pending.green > 2_000 && pending.copper > 220)

        fixture.markPosterMissing()
        let missing = try render(screen, name: "spotlight-missing-\(size)")
        #expect(missing == pending)

        try fixture.warmPortrait(size: 360)
        let ready = try render(screen, name: "spotlight-ready-\(size)")
        #expect(ready.blue > 8_000)
        if size.isAccessibilitySize {
            #expect(ready.green == 0 && ready.copper == 0)
        } else {
            #expect(ready.green > 2_000 && ready.copper > 220)
        }
        #expect(ready.width == pending.width && ready.height == pending.height)
    }

    @Test(arguments: [CGFloat(420), 880])
    func aBrightLateBackdropDoesNotRepaintTheTitleArea(width: CGFloat) throws {
        var item = MediaPreview(id: "bright-spotlight", type: .series,
            title: "The Northern Lighthouse and the Long Journey Home", year: 2022, posterPath: "/portrait-\(UUID()).jpg")
        let poster = try #require(item.posterURL)
        let portraitContext = try Fixture.context(width: 120, height: 180)
        portraitContext.setFillColor(red: 0.04, green: 0.20, blue: 0.70, alpha: 1)
        portraitContext.fill(CGRect(x: 0, y: 0, width: 120, height: 180))
        SecureArtworkMemoryCache.shared.store(try #require(portraitContext.makeImage()), for: poster, maximumPixelSize: 360)

        let idle = try renderImage(spotlight(item, width: width), name: "bright-\(Int(width))-before")
        item.backdropPath = "/bright-\(UUID()).jpg"
        let backdrop = try #require(item.backdropURL)
        let banner = try Fixture.context(width: 320, height: 180)
        banner.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        banner.fill(CGRect(x: 0, y: 0, width: 320, height: 180))
        banner.setFillColor(red: 0.22, green: 0.67, blue: 0.99, alpha: 1)
        banner.fill(CGRect(x: 208, y: 0, width: 36, height: 180))
        SecureArtworkMemoryCache.shared.store(try #require(banner.makeImage()), for: backdrop, maximumPixelSize: 1_024)
        let ready = try renderImage(spotlight(item, width: width), name: "bright-\(Int(width))-after")
        try #require(ready.width == idle.width && ready.height == idle.height)

        let lower = 150
        let upper = width > 500 ? 590 : 398
        let before = try pixels(in: idle, columns: lower..<upper)
        let after = try pixels(in: ready, columns: lower..<upper)
        let changed = zip(before, after).reduce(0) { $0 + ($1.0 == $1.1 ? 0 : 1) }
        #expect(changed == 0)
        if width > 500 {
            let art = try pixels(in: ready, columns: 630..<840)
            let white = stride(from: 0, to: art.count, by: 4).count { offset in
                art[offset] >= 245 && art[offset + 1] >= 245 && art[offset + 2] >= 245
            }
            #expect(white >= 12_000)
        }
    }

    @Test func realPortraitWinsOnTheShelfAndReusedRowsDoNotBorrowThePreviousImage() throws {
        let fixture = try Fixture(backdropSize: 768)
        try fixture.warmPortrait(size: 512)
        let ready = try render(shelf(fixture.item), name: "shelf-ready")
        #expect(ready.blue > 30_000 && ready.green == 0 && ready.copper == 0)

        var nextTitle = fixture.item
        nextTitle.posterPath = "https://127.0.0.1/portrait.jpg"
        nextTitle.backdropPath = "/other-\(UUID()).jpg"
        let other = try render(shelf(nextTitle), name: "shelf-other")
        #expect(other.blue == 0 && other.green == 0 && other.copper == 0)
        #expect(other.width == ready.width && other.height == ready.height)
    }

    @Test(arguments: [DynamicTypeSize.large, .accessibility5], [CGFloat(420), 880])
    func lateArtworkKeepsTheExactMatchFootprintOnceAdvertised(size: DynamicTypeSize, width: CGFloat) throws {
        let fixture = try Fixture(backdropSize: 1_024, warmsBackdrop: false)
        var item = fixture.item
        item.title = "The Last Signal from the Northern Lighthouse"
        item.posterPath = nil
        item.backdropPath = nil
        func frame(_ stage: String) throws -> Pixels {
            try render(spotlight(item, width: width).environment(\.dynamicTypeSize, size),
                       name: "late-art-\(size)-\(Int(width))-\(stage)")
        }
        let empty = try frame("original")
        item.backdropPath = fixture.item.backdropPath
        let pending = try frame("advertised")
        try fixture.warmBackdrop(size: 1_024)
        let landscape = try frame("landscape")
        item.posterPath = fixture.item.posterPath
        try fixture.warmPortrait(size: 360)
        let portrait = try frame("portrait")
        #expect(empty.blue == 0 && empty.green == 0)
        #expect(landscape.green > 2_000 && landscape.copper > 220)
        #expect(portrait.blue > 8_000)
        #expect(empty.width == pending.width && pending.width == landscape.width && pending.width == portrait.width)
        #expect(pending.height == landscape.height && pending.height == portrait.height)
        if size.isAccessibilitySize && width < 500 {
            // An artless large-text card intentionally has no decorative slot.
            // Discovery of a URL can grow it once; decoding that URL must not.
            #expect(empty.height < pending.height)
        } else {
            #expect(abs(empty.height - pending.height) <= 8)
        }
    }

    private func shelf(_ item: MediaPreview) -> some View {
        MediaCardView(item: item, posterWidth: 170)
            .environment(\.dynamicTypeSize, .large)
    }

    private func spotlight(_ item: MediaPreview, width: CGFloat = 880) -> some View {
        SearchResultStage(spotlight: item, hasOtherResults: true, onSpotlightSelect: { _ in }) { EmptyView() }
            .frame(width: width)
    }

    private struct Fixture {
        let item: MediaPreview
        let poster: URL

        init(backdropSize: Int, warmsBackdrop: Bool = true) throws {
            item = MediaPreview(id: "cover-fixture", type: .series, title: "Harbor at Dusk", year: 2026,
                                posterPath: "/cover-\(UUID()).jpg", backdropPath: "/landscape-\(UUID()).jpg")
            poster = try #require(item.posterURL)
            if warmsBackdrop { try warmBackdrop(size: backdropSize) }
        }

        func warmBackdrop(size: Int) throws {
            let url = try #require(item.backdropURL)
            let context = try Self.context(width: 320, height: 180)
            context.setFillColor(red: 0.05, green: 0.90, blue: 0.15, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 320, height: 180))
            context.setFillColor(red: 0.95, green: 0.43, blue: 0.12, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 38, height: 180))
            context.fill(CGRect(x: 276, y: 0, width: 44, height: 180))
            let bitmap = try #require(context.makeImage())
            SecureArtworkMemoryCache.shared.store(bitmap, for: url, maximumPixelSize: size)
        }

        func markPosterMissing() {
            let cache = SecureArtworkMemoryCache.shared
            cache.rememberMissing(poster, ifGeneration: cache.generation)
        }

        func warmPortrait(size: Int) throws {
            let context = try Self.context(width: 120, height: 180)
            context.setFillColor(red: 0.06, green: 0.12, blue: 0.96, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 120, height: 180))
            let bitmap = try #require(context.makeImage())
            SecureArtworkMemoryCache.shared.store(bitmap, for: poster, maximumPixelSize: size)
        }

        static func context(width: Int, height: Int) throws -> CGContext {
            try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue))
        }
    }

    private struct Pixels: Equatable {
        let width: Int
        let height: Int
        var green = 0
        var copper = 0
        var blue = 0
    }

    private func render(_ view: some View, name: String) throws -> Pixels {
        let image = try renderImage(view, name: name)
        let bytes = try pixels(in: image, columns: 0..<image.width)
        var result = Pixels(width: image.width, height: image.height)
        for offset in stride(from: 0, to: bytes.count, by: 4) {
            let r = bytes[offset], g = bytes[offset + 1], b = bytes[offset + 2]
            if r < 55 && g > 185 && b < 75 { result.green += 1 }
            if r > 218 && (86...137).contains(g) && b < 57 { result.copper += 1 }
            if r < 55 && g < 66 && b > 208 { result.blue += 1 }
        }
        return result
    }

    private func renderImage(_ view: some View, name: String) throws -> CGImage {
        let renderer = ImageRenderer(content: view
            .padding(8)
            .background(.black)
            .environment(\.colorScheme, .dark)
            .environment(\.artworkDemandSuspended, true))
        let image = try #require(renderer.cgImage)
        #if canImport(UIKit)
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_PROGRESSIVE_OUTPUT"] {
            let folder = URL(fileURLWithPath: output, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try #require(UIImage(cgImage: image).pngData()).write(to: folder.appending(path: name + ".png"))
        }
        #endif
        return image
    }

    private func pixels(in image: CGImage, columns: Range<Int>) throws -> [UInt8] {
        let context = try Fixture.context(width: image.width, height: image.height)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        if columns == 0..<image.width {
            return Array(UnsafeBufferPointer(start: bytes, count: image.width * image.height * 4))
        }
        return (0..<image.height).flatMap { row in
            UnsafeBufferPointer(start: bytes + (row * image.width + columns.lowerBound) * 4, count: columns.count * 4)
        }
    }
}
