import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import VPStudio

@Suite("Shared artwork request budget")
struct SecureArtworkRequestPoolTests {
    private typealias Request = SecureArtworkRequestPool.Request

    @Test func repeatedCardsShareAFlightAndWarmCacheButNotDifferentPixelSizes() async throws {
        let fixture = try Fixture()
        defer { Task { await fixture.gate.releaseAll() } }
        let poster = request("shared")
        let hero = request("shared", size: 512)
        let cards = (0..<20).map { _ in fixture.request(poster) }
        try await eventually { await fixture.pool.waiterCount(for: poster) == 20 }
        try await eventually { await fixture.gate.started.count == 1 }
        #expect(await fixture.gate.started == [poster])
        let heroCard = fixture.request(hero)
        try await eventually { await fixture.gate.started.count == 2 }
        #expect(await fixture.gate.started == [poster, hero])

        await fixture.gate.releaseAll()
        for card in cards {
            #expect(try await card.value.width == fixture.image.width)
        }
        _ = try await heroCard.value
        _ = try await fixture.request(poster).value
        #expect(await fixture.gate.started.count == 2)
        #expect(await fixture.gate.loadedOnMainThread == false)
    }

    @Test func distinctWorkIsBoundedAndARecycledQueuedCardNeedsNoIO() async throws {
        let fixture = try Fixture(limit: 2)
        defer { Task { await fixture.gate.releaseAll() } }
        let first = request("first"), second = request("second")
        let a = fixture.request(first), b = fixture.request(second)
        try await eventually { await fixture.gate.started.count == 2 }
        let dropped = request("recycled"), next = request("visible")
        let c = fixture.request(dropped), d = fixture.request(next)
        try await eventually { await fixture.pool.waiterCount(for: dropped) == 1 }
        try await eventually { await fixture.pool.waiterCount(for: next) == 1 }
        c.cancel()
        await #expect(throws: CancellationError.self) { _ = try await c.value }
        #expect(await fixture.gate.started.count == 2)
        await fixture.gate.release(first)
        try await eventually { await fixture.gate.started.contains(next) }
        #expect(await fixture.gate.peak == 2)
        #expect(await !fixture.gate.started.contains(dropped))
        await fixture.gate.releaseAll()
        _ = try await (a.value, b.value, d.value)
    }

    @Test func anApprovedSizeThatFinishesWhileQueuedAvoidsASecondDecode() async throws {
        let fixture = try Fixture(limit: 1)
        defer { Task { await fixture.gate.releaseAll() } }
        let hero = request("shared-artwork", size: 1_024)
        let thumbnail = request("shared-artwork", size: 512)
        let large = fixture.request(hero)
        try await eventually { await fixture.gate.started == [hero] }
        let fitted = fixture.request(thumbnail, alternateSizes: ArtworkDecodeReuse.landscapeAlternates)
        try await eventually { await fixture.pool.waiterCount(for: thumbnail) == 1 }

        await fixture.gate.releaseAll()
        let (largeImage, fittedImage) = try await (large.value, fitted.value)
        #expect(largeImage === fittedImage)
        #expect(await fixture.gate.started == [hero])
        #expect(fixture.cache.image(for: thumbnail.url, maximumPixelSize: thumbnail.maximumPixelSize) == nil)
    }

    @Test func sharingAQueuedRequestDoesNotInheritAnotherViewersAllowedSizes() async throws {
        let fixture = try Fixture(limit: 1)
        defer { Task { await fixture.gate.releaseAll() } }
        let hero = request("two-sizes", size: 1_024)
        let thumbnail = request("two-sizes", size: 512)
        let large = fixture.request(hero)
        try await eventually { await fixture.gate.started == [hero] }
        let fitted = fixture.request(thumbnail, alternateSizes: ArtworkDecodeReuse.landscapeAlternates)
        let exact = fixture.request(thumbnail)
        try await eventually { await fixture.pool.waiterCount(for: thumbnail) == 2 }

        await fixture.gate.release(hero)
        try await eventually { await fixture.gate.started == [hero, thumbnail] }
        #expect(await fixture.pool.waiterCount(for: thumbnail) == 1)
        #expect(fixture.cache.image(for: thumbnail.url, maximumPixelSize: thumbnail.maximumPixelSize) == nil)
        await fixture.gate.releaseAll()
        _ = try await (large.value, fitted.value, exact.value)
        #expect(await fixture.gate.started == [hero, thumbnail])
    }

    @Test func scrollingAwayCancelsOnlyThatSubscriberOfSharedArtwork() async throws {
        let fixture = try Fixture(limit: 1)
        defer { Task { await fixture.gate.releaseAll() } }
        let shared = request("two-rails")
        let a = fixture.request(shared), b = fixture.request(shared)
        try await eventually { await fixture.pool.waiterCount(for: shared) == 2 }
        a.cancel()
        await #expect(throws: CancellationError.self) { _ = try await a.value }
        #expect(await fixture.pool.waiterCount(for: shared) == 1)
        await fixture.gate.releaseAll()
        _ = try await b.value
        #expect(await fixture.gate.started == [shared])
        #expect(await fixture.gate.cancelled.isEmpty)
    }

    @Test func aCancelledLastWaiterDoesNotFreeCapacityUntilTheWorkerExits() async throws {
        let fixture = try Fixture(limit: 1)
        defer { Task { await fixture.gate.releaseAll() } }
        let poster = request("same-key")
        let a = fixture.request(poster)
        try await eventually { await fixture.gate.started == [poster] }
        a.cancel()
        await #expect(throws: CancellationError.self) { _ = try await a.value }
        let replacement = fixture.request(poster)
        try await eventually { await fixture.pool.waiterCount(for: poster) == 1 }
        #expect(await fixture.gate.started == [poster])
        await fixture.gate.release(poster)
        try await eventually { await fixture.gate.started == [poster, poster] }
        #expect(fixture.cache.image(for: poster.url, maximumPixelSize: poster.maximumPixelSize) == nil)
        #expect(await fixture.gate.cancelled == [poster])
        #expect(await fixture.gate.peak == 1)
        await fixture.gate.releaseAll()
        _ = try await replacement.value
    }

    @Test func resetDropsRunningAndQueuedSubscribersAndCannotRestoreOldCache() async throws {
        let fixture = try Fixture(limit: 1)
        defer { Task { await fixture.gate.releaseAll() } }
        let first = request("reset-key"), queued = request("old-queued")
        let old = fixture.request(first)
        try await eventually { await fixture.gate.started == [first] }
        let next = fixture.request(queued)
        try await eventually { await fixture.pool.waiterCount(for: queued) == 1 }
        let generation = fixture.cache.generation
        await fixture.pool.removeAll()
        await #expect(throws: CancellationError.self) { _ = try await old.value }
        await #expect(throws: CancellationError.self) { _ = try await next.value }
        await #expect(throws: CancellationError.self) {
            _ = try await fixture.pool.image(for: first, generation: generation)
        }
        let refreshed = fixture.request(first)
        await fixture.gate.release(first)
        try await eventually { await fixture.gate.started == [first, first] }
        #expect(fixture.cache.image(for: first.url, maximumPixelSize: first.maximumPixelSize) == nil)
        await fixture.gate.releaseAll()
        _ = try await refreshed.value
        #expect(fixture.cache.image(for: first.url, maximumPixelSize: first.maximumPixelSize) != nil)
    }

    @Test func resetRetiresQueuedArtworkBeforeTheSameURLIsSeenAgain() async throws {
        let fixture = try Fixture(limit: 2)
        defer { Task { await fixture.gate.releaseAll() } }
        let first = request("running-first"), second = request("running-second")
        let oldQueued = request("reused-queue-entry"), visible = request("new-visible")
        let firstTask = fixture.request(first)
        try await eventually { await fixture.gate.started == [first] }
        let secondTask = fixture.request(second)
        try await eventually { await fixture.gate.started == [first, second] }
        let abandoned = fixture.request(oldQueued)
        try await eventually { await fixture.pool.waiterCount(for: oldQueued) == 1 }
        await fixture.pool.removeAll()
        for task in [firstTask, secondTask, abandoned] {
            await #expect(throws: CancellationError.self) { _ = try await task.value }
        }

        let visibleTask = fixture.request(visible)
        try await eventually { await fixture.pool.waiterCount(for: visible) == 1 }
        let remounted = fixture.request(oldQueued)
        try await eventually { await fixture.pool.waiterCount(for: oldQueued) == 1 }
        await fixture.gate.release(first)
        try await eventually { await fixture.gate.started.count >= 3 }
        #expect(await fixture.gate.started == [first, second, visible])
        await fixture.gate.release(second)
        try await eventually { await fixture.gate.started.count >= 4 }
        #expect(await fixture.gate.started == [first, second, visible, oldQueued])
        await fixture.gate.releaseAll()
        _ = try await (visibleTask.value, remounted.value)
        #expect(await fixture.gate.started.count == 4)
    }

    @Test func aCurrentRequestCannotJoinAnOldDecodeInTheOtherArtworkPool() async throws {
        let cache = SecureArtworkMemoryCache()
        let oldGeneration = cache.generation
        func bitmap(width: Int) throws -> CGImage {
            let context = try #require(CGContext(data: nil, width: width, height: 16, bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            return try #require(context.makeImage())
        }
        let oldImage = try bitmap(width: 16), currentImage = try bitmap(width: 32)
        let gate = LoadGate(image: oldImage, failFirst: false)
        let saved = SecureArtworkRequestPool(cache: cache, maximumConcurrentRequests: 1, respectsKnownMissing: false,
            loadWithGeneration: { request, generation in
                _ = try await gate.load(request, onMain: false)
                return generation == oldGeneration ? oldImage : currentImage
            })
        let online = SecureArtworkRequestPool(cache: cache) { _ in
            Issue.record("A cache reset must not fetch artwork")
            throw ArtworkProbeError.badPicture
        }
        let sameURL = request("shared-reset-image"), obsolete = request("obsolete-queued-image")
        let old = Task { try await saved.image(for: sameURL, generation: oldGeneration) }
        defer { old.cancel(); Task { await gate.releaseAll() } }
        try await eventually { await gate.started == [sameURL] }
        let queued = Task { try await saved.image(for: obsolete, generation: oldGeneration) }
        defer { queued.cancel() }
        try await eventually { await saved.waiterCount(for: obsolete) == 1 }

        await online.removeAll()
        let newGeneration = cache.generation
        let refreshed = Task { try await saved.image(for: sameURL, generation: newGeneration) }
        defer { refreshed.cancel() }
        try await eventually {
            let currentWaiters = await saved.waiterCount(for: sameURL)
            let oldWaiters = await saved.waiterCount(for: obsolete)
            return currentWaiters == 2 || (currentWaiters == 1 && oldWaiters == 0)
        }
        #expect(await saved.waiterCount(for: sameURL) == 1)
        #expect(await saved.waiterCount(for: obsolete) == 0)
        #expect(await gate.started == [sameURL])
        // The explicit reset cleanup can arrive after a new card has already
        // entered the current generation. It must not cancel that card.
        await saved.retireObsoleteRequests()
        #expect(await saved.waiterCount(for: sameURL) == 1)
        await gate.releaseAll()
        await #expect(throws: CancellationError.self) { _ = try await old.value }
        await #expect(throws: CancellationError.self) { _ = try await queued.value }
        #expect(try await refreshed.value === currentImage)
        #expect(await gate.started == [sameURL, sameURL])
        #expect(await gate.peak == 1)
        #expect(cache.image(for: sameURL.url, maximumPixelSize: sameURL.maximumPixelSize) === currentImage)
    }

    @Test func drainingAWorkerAfterAnExternalResetDoesNotRunItsObsoleteQueue() async throws {
        let fixture = try Fixture(limit: 1)
        defer { Task { await fixture.gate.releaseAll() } }
        let held = request("held-on-reset"), waiting = request("no-longer-visible")
        let active = fixture.request(held)
        try await eventually { await fixture.gate.started == [held] }
        let queued = fixture.request(waiting)
        try await eventually { await fixture.pool.waiterCount(for: waiting) == 1 }

        fixture.cache.removeAll()
        await fixture.gate.releaseAll()
        await #expect(throws: CancellationError.self) { _ = try await active.value }
        await #expect(throws: CancellationError.self) { _ = try await queued.value }
        #expect(await fixture.gate.started == [held])
        #expect(fixture.cache.image(for: waiting.url, maximumPixelSize: waiting.maximumPixelSize) == nil)
    }

    @Test func overlappingThumbnailSizesShareTheSourceBodyButNotTheirBitmap() async throws {
        let bytes = try Self.markedArtwork()
        let cache = SecureArtworkMemoryCache()
        let origin = BodyGate(bytes: bytes)
        #if !VPSTUDIO_ARTWORK_BODY_BEFORE
        let bodies = SecureArtworkBodyPool(cache: cache) { try await origin.read($0) }
        let pool = SecureArtworkRequestPool(cache: cache, loadWithGeneration: { request, generation in
            let bytes = try await bodies.data(for: request.url, generation: generation)
            return try #require(SecureArtworkImagePolicy.decodedThumbnail(from: bytes, maximumPixelSize: request.maximumPixelSize))
        })
        #else
        let pool = SecureArtworkRequestPool(cache: cache) { request in
            let bytes = try await origin.read(request.url)
            return try #require(SecureArtworkImagePolicy.decodedThumbnail(from: bytes, maximumPixelSize: request.maximumPixelSize))
        }
        #endif
        defer { Task { await origin.release() } }
        let small = request("same-image", size: 96), large = request("same-image", size: 240)
        let generation = cache.generation
        let thumbnail = Task { try await pool.image(for: small, generation: generation) }
        let cover = Task { try await pool.image(for: large, generation: generation) }
        #if !VPSTUDIO_ARTWORK_BODY_BEFORE
        try await eventually { await bodies.waiterCount(for: small.url, generation: generation) == 2 }
        try await eventually { await origin.started.count == 1 }
        #else
        try await eventually { await origin.started.count == 2 }
        #endif
        await origin.release()
        let (thumb, hero) = try await (thumbnail.value, cover.value)
        #expect(thumb.height == 96 && hero.height == 240)
        #expect(thumb !== hero)
        #expect(await origin.started == [small.url])
        #expect(cache.image(for: small.url, maximumPixelSize: 96) === thumb)
        #expect(cache.image(for: large.url, maximumPixelSize: 240) === hero)
    }

    #if !VPSTUDIO_ARTWORK_BODY_BEFORE
    @Test func scrollingAwayFromOneSizeKeepsTheOtherSizeDownloading() async throws {
        let bytes = try Self.markedArtwork()
        let cache = SecureArtworkMemoryCache()
        let origin = BodyGate(bytes: bytes)
        defer { Task { await origin.release() } }
        let bodies = SecureArtworkBodyPool(cache: cache) { try await origin.read($0) }
        let url = request("still-visible").url
        let generation = cache.generation
        let leaving = Task { try await bodies.data(for: url, generation: generation) }
        let remaining = Task { try await bodies.data(for: url, generation: generation) }
        try await eventually { await bodies.waiterCount(for: url, generation: generation) == 2 }
        leaving.cancel()
        await #expect(throws: CancellationError.self) { _ = try await leaving.value }
        #expect(await bodies.waiterCount(for: url, generation: generation) == 1)
        await origin.release()
        #expect(try await remaining.value == bytes)
        #expect(await origin.started == [url])
        #expect(await origin.cancelled.isEmpty)
    }

    @Test func aCanceledBodyRetainsItsLastSlotAndCannotFinishIntoANewCacheGeneration() async throws {
        let bytes = try Self.markedArtwork()
        let cache = SecureArtworkMemoryCache()
        let origin = BodyGate(bytes: bytes)
        defer { Task { await origin.release() } }
        let bodies = SecureArtworkBodyPool(cache: cache) { try await origin.read($0) }
        let pool = SecureArtworkRequestPool(cache: cache, maximumConcurrentRequests: 1, loadWithGeneration: { request, generation in
            let data = try await bodies.data(for: request.url, generation: generation)
            return try #require(SecureArtworkImagePolicy.decodedThumbnail(from: data, maximumPixelSize: request.maximumPixelSize))
        })
        let poster = request("cache-reset-body", size: 128)
        let earlier = cache.generation
        let old = Task { try await pool.image(for: poster, generation: earlier) }
        try await eventually { await origin.started == [poster.url] }
        await pool.removeAll()
        await #expect(throws: CancellationError.self) { _ = try await old.value }
        let current = cache.generation
        let new = Task { try await pool.image(for: poster, generation: current) }
        try await eventually { await pool.waiterCount(for: poster) == 1 }
        try await eventually { await bodies.waiterCount(for: poster.url, generation: earlier) == 0 }
        #expect(await origin.started == [poster.url])
        #expect(await bodies.waiterCount(for: poster.url, generation: current) == 0)
        #expect(cache.image(for: poster.url, maximumPixelSize: 128) == nil)
        await origin.release()
        let refreshed = try await new.value
        #expect(await origin.started == [poster.url, poster.url])
        #expect(await origin.cancelled == [poster.url])
        #expect(cache.image(for: poster.url, maximumPixelSize: 128) === refreshed)
    }
    #endif

    private static func markedArtwork() throws -> Data {
        let context = try #require(CGContext(data: nil, width: 240, height: 360, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 0.1, green: 0.65, blue: 0.7, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 240, height: 360))
        context.setFillColor(red: 0.92, green: 0.3, blue: 0.2, alpha: 1)
        context.fill(CGRect(x: 45, y: 85, width: 100, height: 150))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let encoder = try #require(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(encoder, image, nil)
        try #require(CGImageDestinationFinalize(encoder))
        return data as Data
    }

    private actor BodyGate {
        let bytes: Data
        private var isReleased = false
        private var waiters: [CheckedContinuation<Void, Never>] = []
        private(set) var started: [URL] = []
        private(set) var cancelled: [URL] = []

        init(bytes: Data) { self.bytes = bytes }

        func read(_ url: URL) async throws -> Data {
            started.append(url)
            if !isReleased { await withCheckedContinuation { waiters.append($0) } }
            if Task.isCancelled { cancelled.append(url) }
            try Task.checkCancellation()
            return bytes
        }

        func release() {
            isReleased = true
            let readers = waiters
            waiters.removeAll()
            for reader in readers { reader.resume() }
        }
    }

    @Test func failedLoadIsNotCachedAndCanBeRetried() async throws {
        let fixture = try Fixture(failFirst: true)
        defer { Task { await fixture.gate.releaseAll() } }
        let poster = request("retry")
        let failed = fixture.request(poster)
        await #expect(throws: ArtworkProbeError.badPicture.self) { _ = try await failed.value }
        await fixture.gate.releaseAll()
        _ = try await fixture.request(poster).value
        #expect(await fixture.gate.started == [poster, poster])
    }

    @Test func missingArtworkDoesNotRestartWhenCardsRemountAtAnotherSize() async throws {
        let cache = SecureArtworkMemoryCache()
        let missing = MissingArtworkProbe()
        let pool = SecureArtworkRequestPool(cache: cache) { try await missing.load($0) }
        let poster = request("known-missing")
        let larger = request("known-missing", size: 512)
        let other = request("different-artwork")
        for card in [poster, poster, larger, other] {
            await #expect(throws: URLError(.fileDoesNotExist)) {
                _ = try await pool.image(for: card, generation: cache.generation)
            }
        }
        #expect(await missing.requests == [poster, other])
    }

    private func request(_ name: String, size: Int = 128) -> Request {
        .init(url: URL(string: "https://image.tmdb.org/t/p/w500/\(name).png")!, maximumPixelSize: size)
    }

    private func eventually(_ condition: () async -> Bool) async throws {
        for _ in 0..<240 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw ArtworkProbeError.timedOut
    }

    private enum ArtworkProbeError: Error {
        case timedOut, badPicture
    }

    private actor MissingArtworkProbe {
        private(set) var requests: [Request] = []

        func load(_ request: Request) throws -> CGImage {
            requests.append(request)
            throw URLError(.fileDoesNotExist)
        }
    }

    private struct Fixture: Sendable {
        let cache = SecureArtworkMemoryCache()
        let gate: LoadGate
        let pool: SecureArtworkRequestPool
        let image: CGImage

        init(limit: Int = 4, failFirst: Bool = false) throws {
            let context = try #require(CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            image = try #require(context.makeImage())
            let gate = LoadGate(image: image, failFirst: failFirst)
            self.gate = gate
            pool = SecureArtworkRequestPool(cache: cache, maximumConcurrentRequests: limit) { request in
                try await gate.load(request, onMain: Self.onMainThread())
            }
        }

        func request(_ request: Request, alternateSizes: [Int] = []) -> Task<CGImage, any Error> {
            let generation = cache.generation
            return Task { try await pool.image(for: request, generation: generation, cachedAlternateSizes: alternateSizes) }
        }

        private static func onMainThread() -> Bool { Thread.isMainThread }
    }

    private actor LoadGate {
        let image: CGImage
        let failFirst: Bool
        private var open = false
        private var waiting: [Request: [CheckedContinuation<Void, Never>]] = [:]
        private var active = 0
        private(set) var peak = 0
        private(set) var started: [Request] = []
        private(set) var cancelled: [Request] = []
        private(set) var loadedOnMainThread = false

        init(image: CGImage, failFirst: Bool) {
            self.image = image
            self.failFirst = failFirst
        }

        func load(_ request: Request, onMain: Bool) async throws -> CGImage {
            started.append(request)
            loadedOnMainThread = loadedOnMainThread || onMain
            if failFirst, started.count == 1 { throw ArtworkProbeError.badPicture }
            active += 1
            peak = max(peak, active)
            defer { active -= 1 }
            if !open {
                // Intentionally does not respond to cancellation until released;
                // synchronous ImageIO has the same lifetime boundary.
                await withCheckedContinuation { waiting[request, default: []].append($0) }
            }
            if Task.isCancelled { cancelled.append(request) }
            return image
        }

        func release(_ request: Request) {
            for continuation in waiting.removeValue(forKey: request) ?? [] { continuation.resume() }
        }

        func releaseAll() {
            open = true
            let held = waiting.values
            waiting.removeAll()
            for continuation in held.joined() { continuation.resume() }
        }
    }
}
