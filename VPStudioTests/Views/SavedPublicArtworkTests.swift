import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
#if os(visionOS)
import SwiftUI
import UIKit
#endif
@testable import VPStudio

@Suite("Saved public artwork without network access")
struct SavedPublicArtworkTests {
    @MainActor
    @Test func coldOfflineReadRestoresDecodedArtAcrossTMDBSizeVariants() async throws {
        let root = try makeScratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = artworkDirectory(in: root)
        let online = SecureArtworkMemoryCache()
        let writer = SecurePublicArtworkDiskCache(directory: folder, memory: online)
        let incoming = Self.tmdb("Cover.png", size: "w342")
        let requested = Self.tmdb("Cover.png")
        let image = try picture()
        let networkResponse = try response(for: incoming)
        #expect(SecurePublicArtworkDiskCache.permitsRetention(of: incoming, response: networkResponse))
        await writer.rememberDecodedBody(image, for: incoming, generation: online.generation)

        let cold = SecureArtworkMemoryCache()
        let reader = SecurePublicArtworkDiskCache(directory: folder, memory: cold)
        let request = SecureArtworkRequestPool.Request(url: requested, maximumPixelSize: 180)
        #expect(cold.image(for: requested, maximumPixelSize: 180) == nil)
        cold.rememberMissing(requested, ifGeneration: cold.generation)
        let presentation = SecureArtworkPresentation()
        let identity = SecureArtworkPresentation.Identity(url: requested, maximumPixelSize: 180, generation: cold.generation)
        #expect(presentation.paint(for: identity, cache: cold, alternateSizes: []).followUp == .none)
        #expect(presentation.paint(for: identity, cache: cold, alternateSizes: [], respectsKnownMissing: false).followUp == .load)
        let saved = SecureArtworkRequestPool.makeSavedPublicArtworkPool(cache: cold, disk: reader)
        let loaded = try await saved.image(for: request, generation: cold.generation)
        #expect(loaded.width == 20 && loaded.height == 30)
        #expect(await reader.data(for: requested, generation: cold.generation) == image)

        let unknown = Self.tmdb("Unknown.png")
        let missing = SecureArtworkRequestPool.Request(url: unknown, maximumPixelSize: 180)
        await #expect(throws: SecureArtworkLoadingError.self) {
            try await saved.image(for: missing, generation: cold.generation)
        }
        #expect(!cold.isKnownMissing(unknown, ifGeneration: cold.generation))
    }

    #if os(visionOS)
    @MainActor
    @Test func savedDecodedPosterReachesTheProductionDeviceRow() async throws {
        guard let output = ProcessInfo.processInfo.environment["VPSTUDIO_DEVICE_CATALOG_ORIGINAL_RENDER"] else { return }
        let root = try makeScratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let cold = SecureArtworkMemoryCache.shared
        let disk = SecurePublicArtworkDiskCache(directory: artworkDirectory(in: root), memory: cold)
        let image = try picture()
        let file = "fixture-\(UUID()).png"
        let item = MediaItem(id: "fixture", type: .movie, title: "A Poster Saved for Later",
                             year: 2025, posterPath: "/\(file)")
        let url = try #require(item.posterURL)
        let width = 380.0
        func render(_ name: String) throws {
            let view = DeviceCatalogResultRow(item: item, matchedOriginalTitle: false)
                .environment(\.dynamicTypeSize, .accessibility5)
                .frame(width: width)
                .background(.black)
                .environment(\.colorScheme, .dark)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let png = try #require(renderer.uiImage?.pngData())
            try png.write(to: URL(fileURLWithPath: output).appendingPathComponent("offline-\(name).png"))
        }
        let generation = cold.generation
        await disk.rememberDecodedBody(image, for: Self.tmdb(file, size: "w342"), generation: generation)
        #expect(cold.image(for: url, maximumPixelSize: 180) == nil)
        try render("cold")
        let loader = SecureArtworkRequestPool.makeSavedPublicArtworkPool(cache: cold, disk: disk)
        let decoded = try await loader.image(for: .init(url: url, maximumPixelSize: 180), generation: generation)
        #expect(decoded.width == 20 && decoded.height == 30)
        try render("restored")
    }

    @MainActor
    @Test func savedTitleHeaderUsesFittedOfflineArtworkWithoutMovingTheDownloadsSection() async throws {
        let root = try makeScratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let memory = SecureArtworkMemoryCache.shared
        let disk = SecurePublicArtworkDiskCache(directory: artworkDirectory(in: root), memory: memory)
        let loader = SecureArtworkRequestPool.makeSavedPublicArtworkPool(cache: memory, disk: disk)
        let token = UUID().uuidString
        let portrait = "saved-cover-\(token).png"
        let landscape = "saved-landscape-\(token).png"
        let item = MediaItem(id: "fixture-series", type: .series, title: "The Midnight Train Beyond the Harbour",
            year: 2025, posterPath: "/\(portrait)", backdropPath: "/\(landscape)", runtime: 48)
        let posterURL = try #require(item.posterURL)
        let backdropURL = try #require(item.backdropURL)
        let generation = memory.generation
        var actions = 0

        func render(_ name: String, width: CGFloat = 580, size: DynamicTypeSize = .large) throws -> CGImage {
            let content = VStack(alignment: .leading, spacing: 18) {
                DeviceCatalogSavedTitleHeader(item: item)
                DeviceCatalogDownloadShelf(title: item,
                    library: .init(files: [], resume: nil, requestedSeason: 2), isOpening: false,
                    openDownload: { _, _ in actions += 1 }, openNext: { _ in actions += 1 },
                    checkPositions: { actions += 1 }, openDownloads: { actions += 1 })
            }
            .padding(VPSpace.roomy)
            .frame(width: width, alignment: .leading)
            .background(VPColor.abyss)
            .environment(\.artworkDemandSuspended, true)
            .environment(\.colorScheme, .dark)
            .environment(\.dynamicTypeSize, size)
            let renderer = ImageRenderer(content: content)
            renderer.scale = 2
            let image = try #require(renderer.cgImage)
            if let output = ProcessInfo.processInfo.environment["VPSTUDIO_SAVED_TITLE_HEADER_RENDER"] {
                let file = URL(fileURLWithPath: output).appendingPathComponent("\(name).png")
                try #require(renderer.uiImage?.pngData()).write(to: file)
            }
            return image
        }

        let cold = try render("saved-title-cold")
        #expect(try artworkBounds(in: cold).isNull)
        await disk.rememberDecodedBody(try picture(width: 160, height: 90),
            for: Self.tmdb(landscape, size: "w780"), generation: generation)
        let banner = try await loader.image(for: .init(url: backdropURL, maximumPixelSize: 180), generation: generation)
        #expect(banner.width == 160 && banner.height == 90)
        let withBanner = try render("saved-title-landscape")
        let bannerBounds = try artworkBounds(in: withBanner)
        #expect(abs(bannerBounds.width - 288) <= 2 && abs(bannerBounds.height - 162) <= 2)

        await disk.rememberDecodedBody(try picture(width: 120, height: 180),
            for: Self.tmdb(portrait, size: "w342"), generation: generation)
        let cover = try await loader.image(for: .init(url: posterURL, maximumPixelSize: 180), generation: generation)
        #expect(cover.width == 120 && cover.height == 180)
        let withCover = try render("saved-title-portrait")
        let coverBounds = try artworkBounds(in: withCover)
        #expect(abs(coverBounds.width - 192) <= 2 && abs(coverBounds.height - 288) <= 2)
        #expect(cold.height == withBanner.height && cold.height == withCover.height)
        #expect(try artworkBounds(in: render("saved-title-narrow", width: 320)).isNull)
        #expect(try artworkBounds(in: render("saved-title-largest", width: 410, size: .accessibility5)).isNull)
        #expect(actions == 0)
    }

    private func artworkBounds(in image: CGImage) throws -> CGRect {
        let stride = image.width * 4
        let rgb = try #require(CGContext(data: nil, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: stride, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        rgb.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let pixels = try #require(rgb.data).assumingMemoryBound(to: UInt8.self)
        var left = image.width, right = -1, first = image.height, last = -1
        for y in 0..<image.height {
            for x in 0..<image.width {
                let i = y * stride + x * 4
                if pixels[i] < 80, pixels[i + 1] > 145, (55...125).contains(pixels[i + 2]) {
                    left = min(left, x); right = max(right, x)
                    first = min(first, y); last = max(last, y)
                }
            }
        }
        guard left <= right && first <= last else { return .null }
        return CGRect(x: left, y: first, width: right - left + 1, height: last - first + 1)
    }
    #endif

    @Test func credentialsAndPrivateOrRedirectedResponsesAreExcluded() throws {
        let url = Self.tmdb("Cover.png")
        for headers in [
            ["Cache-Control": "public, no-store, max-age=0"],
            ["Cache-Control": "Private=\"ETag\""],
            ["Cache-Control": "no-cache"],
            ["Vary": "Accept-Encoding, Authorization"],
            ["Set-Cookie": "fixture=1"],
        ] {
            let rejected = try response(for: url, headers: headers)
            #expect(!SecurePublicArtworkDiskCache.permitsRetention(of: url, response: rejected))
        }
        let redirected = try response(for: Self.tmdb("Different.png"))
        #expect(!SecurePublicArtworkDiskCache.permitsRetention(of: url, response: redirected))
        for raw in [
            "https://user:pass@image.tmdb.org/t/p/w500/Cover.png",
            "https://image.tmdb.org/t/p/w500/Cover.png?token=fixture",
            "https://image.tmdb.org/t/p/w500/Cover.png#version",
            "https://image.tmdb.org/t/p/w500/subdir%2fCover.png",
            "https://m.media-amazon.com/t/p/w500/Cover.png",
        ] {
            let rejected = try #require(URL(string: raw))
            let fixture = try response(for: rejected)
            #expect(!SecurePublicArtworkDiskCache.permitsRetention(of: rejected, response: fixture))
        }
    }

    @Test func boundedSlotsNeverServeAnUnrelatedPosterOrFollowASymlink() async throws {
        let root = try makeScratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let memory = SecureArtworkMemoryCache()
        let folder = artworkDirectory(in: root)
        let disk = SecurePublicArtworkDiskCache(directory: folder, memory: memory)
        let image = try picture()
        let original = "Cover.png"
        let digest = Data(SHA256.hash(data: Data(original.utf8)))
        let collision = try #require((0..<4_096).lazy.map { "Collision\($0).png" }.first {
            Data(SHA256.hash(data: Data($0.utf8))).first == digest.first
        })
        let a = Self.tmdb(original), b = Self.tmdb(collision)
        let generation = memory.generation
        await disk.rememberDecodedBody(image, for: a, generation: generation)
        #expect(await disk.data(for: b, generation: generation) == nil)
        await disk.rememberDecodedBody(image, for: b, generation: generation)
        #expect(await disk.data(for: a, generation: generation) == nil)
        #expect(await disk.data(for: b, generation: generation) == image)
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        let slot = try #require(files.first)
        #expect(files.count == 1)
        let outside = root.appendingPathComponent("not-a-cache-file")
        let originalBytes = digest + image
        try originalBytes.write(to: outside)
        try FileManager.default.removeItem(at: slot)
        try FileManager.default.createSymbolicLink(at: slot, withDestinationURL: outside)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: slot.path) == outside.path)
        #expect(await disk.data(for: a, generation: generation) == nil)
        await disk.rememberDecodedBody(image, for: a, generation: generation)
        #expect(try Data(contentsOf: outside) == originalBytes)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: slot.path) == outside.path)
        await disk.rememberDecodedBody(Data(count: SecurePublicArtworkDiskCache.maximumImageBytes + 1),
                                       for: Self.tmdb("TooLarge.png"), generation: generation)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 1)
    }

    @Test func stagedResetBlocksWritersAndRollbackPreservesSavedArt() async throws {
        let root = try makeScratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let memory = SecureArtworkMemoryCache()
        let folder = artworkDirectory(in: root)
        let disk = SecurePublicArtworkDiskCache(directory: folder, memory: memory)
        let image = try picture()
        let url = Self.tmdb("Cover.png")
        let previous = memory.generation
        await disk.rememberDecodedBody(image, for: url, generation: previous)

        let lease = await disk.beginDataReset()
        var transaction = ReversibleFileDeletionTransaction(targets: [
            .init(url: folder.deletingLastPathComponent(), label: "VPStudio caches"),
        ])
        try transaction.stage()
        await disk.rememberDecodedBody(image, for: url, generation: previous)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(await disk.data(for: url, generation: previous) == nil)
        try transaction.rollback()
        await disk.finishDataReset(lease)
        #expect(await disk.data(for: url, generation: previous) == image)

        let finalLease = await disk.beginDataReset()
        var final = ReversibleFileDeletionTransaction(targets: [
            .init(url: folder.deletingLastPathComponent(), label: "VPStudio caches"),
        ])
        try final.stage()
        #expect(final.commit().isEmpty)
        memory.removeAll()
        await disk.finishDataReset(finalLease)
        await disk.rememberDecodedBody(image, for: url, generation: previous)
        #expect(await disk.data(for: url, generation: memory.generation) == nil)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    private static func tmdb(_ file: String, size: String = "w500") -> URL {
        URL(string: "https://image.tmdb.org/t/p/\(size)/\(file)")!
    }

    private func response(for url: URL, headers: [String: String] = ["Cache-Control": "public, max-age=86400"]) throws -> HTTPURLResponse {
        try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/2", headerFields: headers))
    }

    private func artworkDirectory(in root: URL) -> URL {
        root.appendingPathComponent("VPStudio", isDirectory: true)
            .appendingPathComponent("PublicArtwork-v1", isDirectory: true)
    }

    private func makeScratch() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("saved-artwork-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func picture(width: Int = 20, height: Int = 30) throws -> Data {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.1, green: 0.65, blue: 0.35, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = try #require(context.makeImage())
        let encoded = NSMutableData()
        let target = try #require(CGImageDestinationCreateWithData(encoded, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(target, pixels, nil)
        try #require(CGImageDestinationFinalize(target))
        return Data(referencing: encoded)
    }
}
