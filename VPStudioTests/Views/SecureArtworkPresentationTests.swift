import Combine
import CoreGraphics
import Foundation
import ImageIO
import os
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import VPStudio

@Suite("Secure artwork presentation")
@MainActor
struct SecureArtworkPresentationTests {
    @Test func retainingPaintedViewportDoesNotPublishASecondImage() {
        var updates = 0
        let presenters = (0..<36).map { _ in SecureArtworkPresentation() }
        let subscriptions = presenters.map { $0.objectWillChange.sink { updates += 1 } }

        for (index, presentation) in presenters.enumerated() {
            let identity = key(path: "\(index).jpg")
            let painted = Image(systemName: "photo")
            #expect(presentation.phase(for: identity) == nil)
            presentation.retainPaintedPhase(.success(painted), for: identity)
            #expect(presentation.phase(for: identity)?.image == painted)
        }

        withExtendedLifetime(subscriptions) {
            #expect(updates == 0)
        }
    }

    @Test func retainedPixelsDoNotCarryAcrossResourcesSizesOrCacheReset() {
        let presentation = SecureArtworkPresentation()
        let identity = key()
        let painted = Image(systemName: "photo")
        presentation.retainPaintedPhase(.success(painted), for: identity)

        // The mounted card can still draw without consulting the shared cache.
        #expect(presentation.phase(for: identity)?.image == painted)
        #expect(presentation.phase(for: key(path: "other.jpg")) == nil)
        #expect(presentation.phase(for: key(size: 1024)) == nil)
        #expect(presentation.phase(for: key(generation: 2)) == nil)
        #expect(presentation.phase(for: key(path: nil)) == nil)
    }

    @Test func retainingAnEarlierPaintDoesNotReplaceACompletedLoad() {
        let presentation = SecureArtworkPresentation()
        let identity = key()
        var updates = 0
        let subscription = presentation.objectWillChange.sink { updates += 1 }
        let decoded = Image(systemName: "star.fill")
        presentation.publish(.success(decoded), for: identity)
        presentation.retainPaintedPhase(.success(Image(systemName: "star")), for: identity)
        presentation.retainPaintedPhase(.failure(URLError(.fileDoesNotExist)), for: identity)

        withExtendedLifetime(subscription) {
            #expect(updates == 1)
            #expect(presentation.phase(for: identity)?.image == decoded)
        }
    }

    @Test func realLoadFailureAndSuccessfulRetryBothPublish() {
        let presentation = SecureArtworkPresentation()
        let identity = key()
        var updates = 0
        let subscription = presentation.objectWillChange.sink { updates += 1 }

        presentation.retainPaintedPhase(.failure(URLError(.fileDoesNotExist)), for: identity)
        #expect(presentation.phase(for: identity)?.error != nil)
        #expect(updates == 0)
        presentation.publish(.failure(URLError(.timedOut)), for: identity)
        #expect((presentation.phase(for: identity)?.error as? URLError)?.code == .timedOut)
        let decoded = Image(systemName: "photo")
        presentation.publish(.success(decoded), for: identity)

        withExtendedLifetime(subscription) {
            #expect(updates == 2)
            #expect(presentation.phase(for: identity)?.image == decoded)
        }
    }

    @Test func confirmedMissSuppressesRepeatedWorkButExpiryCanRetryTheSameCard() throws {
        let instant = OSAllocatedUnfairLock(initialState: ContinuousClock.now)
        let cache = SecureArtworkMemoryCache(now: { instant.withLock { $0 } })
        let identity = key(generation: cache.generation)
        let url = try #require(identity.url)
        let presentation = SecureArtworkPresentation()
        presentation.publish(.failure(URLError(.fileDoesNotExist)), for: identity)
        cache.rememberMissing(url, ifGeneration: identity.generation)

        for _ in 0..<3 {
            let paint = presentation.paint(for: identity, cache: cache, alternateSizes: [])
            #expect(paint.followUp == .none)
            #expect((paint.phase.error as? URLError)?.code == .fileDoesNotExist)
        }
        instant.withLock { $0 = $0.advanced(by: .seconds(61)) }
        let retry = presentation.paint(for: identity, cache: cache, alternateSizes: [])
        #expect(retry.followUp == .load)
        #expect(retry.phase.error != nil)
    }

    @Test func recoveryRetainsTheMatchingBitmapWithoutPublishingAnotherChange() throws {
        let cache = SecureArtworkMemoryCache()
        let identity = key(generation: cache.generation)
        let url = try #require(identity.url)
        let presentation = SecureArtworkPresentation()
        presentation.publish(.failure(URLError(.timedOut)), for: identity)
        var publishes = 0
        let subscription = presentation.objectWillChange.sink { publishes += 1 }
        let decoded = try bitmap()

        cache.store(decoded, for: url, maximumPixelSize: 768, ifGeneration: identity.generation)
        #expect(presentation.paint(for: identity, cache: cache, alternateSizes: []).phase.image == nil)
        let recovered = presentation.paint(for: identity, cache: cache, alternateSizes: [768])
        #expect(recovered.followUp == .retain && recovered.recoveredImage)
        #expect(recovered.phase.image != nil)
        presentation.retainPaintedPhase(recovered.phase, for: identity)
        #expect(presentation.paint(for: identity, cache: cache, alternateSizes: []).followUp == .none)
        #expect(presentation.phase(for: identity)?.image == recovered.phase.image)

        withExtendedLifetime(subscription) { #expect(publishes == 0) }
        cache.removeAll()
        let afterReset = presentation.paint(for: key(generation: cache.generation), cache: cache, alternateSizes: [768])
        #expect(afterReset.phase.image == nil && afterReset.followUp == .load)
    }

    @Test func sameCardPaintsRecoveredArtworkOnFirstRenderWithoutDemand() throws {
        let cache = SecureArtworkMemoryCache.shared
        let identity = key(path: "qa-(UUID().uuidString).jpg", generation: cache.generation)
        let url = try #require(identity.url)
        let presentation = SecureArtworkPresentation()
        presentation.publish(.failure(URLError(.timedOut)), for: identity)
        func render() throws -> CGImage {
            let content = SecureAsyncArtworkImage(url: url, maximumPixelSize: identity.maximumPixelSize,
                requestsEnabled: false, presentation: presentation) { phase in
                    if let image = phase.image { image.resizable() } else { Color.red }
                }
                .frame(width: 96, height: 144)
                .environment(\.artworkDemandSuspended, true)
            let renderer = ImageRenderer(content: content)
            return try #require(renderer.cgImage)
        }
        let unavailable = try render()
        let unavailablePixel = try centerColor(unavailable)
        #expect(unavailablePixel.red > unavailablePixel.green + 100)

        cache.store(try bitmap(), for: url, maximumPixelSize: identity.maximumPixelSize,
                    ifGeneration: identity.generation)
        let recovered = try render()
        let recoveredPixel = try centerColor(recovered)
        #expect(recoveredPixel.green > recoveredPixel.red + 60 && recoveredPixel.green > recoveredPixel.blue + 60)
        if let directory = ProcessInfo.processInfo.environment["VPSTUDIO_ARTWORK_PAINT_OUTPUT"] {
            try write(unavailable, name: "unavailable.png", directory: directory)
            try write(recovered, name: "cached-recovery.png", directory: directory)
        }
    }

    private func bitmap() throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: 96, height: 144, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 0.04, green: 0.82, blue: 0.24, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 96, height: 144))
        return try #require(context.makeImage())
    }

    private func centerColor(_ image: CGImage) throws -> (red: Int, green: Int, blue: Int) {
        let context = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                | CGBitmapInfo.byteOrder32Big.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let rgba = try #require(context.data?.assumingMemoryBound(to: UInt8.self))
        return (Int(rgba[0]), Int(rgba[1]), Int(rgba[2]))
    }

    private func write(_ image: CGImage, name: String, directory: String) throws {
        let url = URL(fileURLWithPath: directory, isDirectory: true).appendingPathComponent(name)
        let out = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(out, image, nil)
        try #require(CGImageDestinationFinalize(out))
    }

    private func key(path: String? = "poster.jpg", size: Int = 512, generation: Int = 1)
        -> SecureArtworkPresentation.Identity {
        .init(url: path.flatMap { URL(string: "https://image.tmdb.org/t/p/w500/\($0)") },
              maximumPixelSize: size, generation: generation)
    }
}
