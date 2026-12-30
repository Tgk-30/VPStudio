import CoreGraphics
import Foundation
import Testing
@testable import VPStudio

@Suite("Confirmed missing artwork")
struct SecureArtworkMissingPolicyTests {
    private let url = URL(string: "https://image.tmdb.org/t/p/w500/missing.jpg")!

    @Test(arguments: [404, 410])
    func onlyConfirmedMissingResponsesUseTheMissingError(_ status: Int) throws {
        let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "text/html"]))
        #expect(throws: URLError(.fileDoesNotExist)) { try SecureArtworkLoadingError.validate(response) }
    }

    @Test(arguments: [401, 403, 429, 500, 503, 200])
    func transientOrInvalidResponsesDoNotBecomeMissingArtwork(_ status: Int) throws {
        let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "text/html"]))
        #expect(throws: SecureArtworkLoadingError.invalidResponse) { try SecureArtworkLoadingError.validate(response) }
    }

    @Test func anExpiredMissCanLoadAndReplaceTheFallback() async throws {
        let clock = ArtworkTestClock()
        let cache = SecureArtworkMemoryCache(now: clock.read)
        let fixture = try image()
        let fetch = RecoveringSource(image: fixture)
        let pool = SecureArtworkRequestPool(cache: cache) { _ in try await fetch.load() }
        let request = SecureArtworkRequestPool.Request(url: url, maximumPixelSize: 128)
        let generation = cache.generation

        await #expect(throws: URLError(.fileDoesNotExist)) {
            _ = try await pool.image(for: request, generation: generation)
        }
        clock.advance(by: .seconds(59))
        await #expect(throws: URLError(.fileDoesNotExist)) {
            _ = try await pool.image(for: request, generation: generation)
        }
        #expect(await fetch.attempts == 1)
        clock.advance(by: .seconds(1))
        #expect(try await pool.image(for: request, generation: generation).width == fixture.width)
        #expect(await fetch.attempts == 2)
        #expect(!cache.isKnownMissing(url, ifGeneration: generation))
    }

    @Test func successfulArtworkAndResetClearMissesWithoutAcceptingOldGeneration() throws {
        let cache = SecureArtworkMemoryCache()
        let original = cache.generation
        cache.rememberMissing(url, ifGeneration: original)
        #expect(cache.isKnownMissing(url, ifGeneration: original))
        cache.store(try image(), for: url, maximumPixelSize: 256, ifGeneration: original)
        #expect(!cache.isKnownMissing(url, ifGeneration: original))

        cache.rememberMissing(url, ifGeneration: original)
        cache.removeAll()
        let current = cache.generation
        cache.rememberMissing(url, ifGeneration: original)
        #expect(!cache.isKnownMissing(url, ifGeneration: current))
    }

    @Test func queuedSizeVariantDoesNotConsumeAWorkerAfterTheFirstMiss() async throws {
        let source = HeldMissingSource()
        defer { Task { await source.release() } }
        let cache = SecureArtworkMemoryCache()
        let generation = cache.generation
        let pool = SecureArtworkRequestPool(cache: cache, maximumConcurrentRequests: 1) { _ in try await source.load() }
        let poster = SecureArtworkRequestPool.Request(url: url, maximumPixelSize: 128)
        let banner = SecureArtworkRequestPool.Request(url: url, maximumPixelSize: 512)
        let a = Task { try await pool.image(for: poster, generation: generation) }
        try await wait { await source.attempts == 1 }
        let b = Task { try await pool.image(for: banner, generation: generation) }
        try await wait { await pool.waiterCount(for: banner) == 1 }
        await source.release()
        await #expect(throws: URLError(.fileDoesNotExist)) { _ = try await a.value }
        await #expect(throws: URLError(.fileDoesNotExist)) { _ = try await b.value }
        #expect(await source.attempts == 1)
    }

    private func image() throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: 9, height: 7, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        return try #require(context.makeImage())
    }

    private func wait(_ until: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while !(await until()), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(await until())
    }
}

private final class ArtworkTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var instant = ContinuousClock.now

    func read() -> ContinuousClock.Instant { lock.withLock { instant } }
    func advance(by duration: Duration) { lock.withLock { instant = instant.advanced(by: duration) } }
}

private actor RecoveringSource {
    let image: CGImage
    private(set) var attempts = 0

    init(image: CGImage) { self.image = image }
    func load() throws -> CGImage {
        attempts += 1
        if attempts == 1 { throw URLError(.fileDoesNotExist) }
        return image
    }
}

private actor HeldMissingSource {
    private(set) var attempts = 0
    private var held: CheckedContinuation<Void, Never>?
    private var released = false

    func load() async throws -> CGImage {
        attempts += 1
        if !released { await withCheckedContinuation { held = $0 } }
        throw URLError(.fileDoesNotExist)
    }

    func release() {
        released = true
        held?.resume()
        held = nil
    }
}
