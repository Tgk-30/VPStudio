import Foundation
import Testing
@testable import VPStudio

#if os(visionOS)
import CoreGraphics

@Suite("HDRIDecodedImageCache — decoded panorama LRU")
struct HDRIDecodedImageCacheTests {

    // MARK: - Fixtures

    /// Builds a 1x1 opaque `CGImage` in-memory (no disk file needed for
    /// cache-logic tests). Distinct `gray` values yield distinct images so a
    /// test can assert it got back the exact value it stored.
    private static func makeImage(gray: UInt8) -> CGImage {
        let colorSpace = CGColorSpaceCreateDeviceGray()
        let context = CGContext(
            data: nil,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 1,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        )!
        context.setFillColor(gray: CGFloat(gray) / 255.0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        return context.makeImage()!
    }

    private static func makeImages(gray: UInt8) -> HDRISkyboxDecodedImages {
        let image = makeImage(gray: gray)
        return HDRISkyboxDecodedImages(sky: image, imageBasedLighting: image, isHDR: false)
    }

    /// Builds an opaque gray `CGImage` of the requested dimensions so tests can
    /// exercise byte-cost accounting/eviction with predictable `bytesPerRow`.
    private static func makeImage(width: Int, height: Int, gray: UInt8 = 128) -> CGImage {
        let colorSpace = CGColorSpaceCreateDeviceGray()
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        )!
        context.setFillColor(gray: CGFloat(gray) / 255.0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }

    private static func imagePair(width: Int, height: Int, gray: UInt8 = 128) -> HDRISkyboxDecodedImages {
        let image = makeImage(width: width, height: height, gray: gray)
        return HDRISkyboxDecodedImages(sky: image, imageBasedLighting: image, isHDR: false)
    }

    private static func key(
        _ id: String,
        date: Date? = Date(timeIntervalSince1970: 1_000),
        size: Int? = 100
    ) -> HDRICacheKey {
        HDRICacheKey(assetID: id, modificationDate: date, fileSizeBytes: size)
    }

    // MARK: - Key equality / hash

    @Test func keysWithIdenticalFieldsAreEqualAndHashEqual() {
        let date = Date(timeIntervalSince1970: 42)
        let a = HDRICacheKey(assetID: "env", modificationDate: date, fileSizeBytes: 512)
        let b = HDRICacheKey(assetID: "env", modificationDate: date, fileSizeBytes: 512)
        #expect(a == b)
        #expect(a.hashValue == b.hashValue)
    }

    @Test func differingAssetIDMakesKeysUnequal() {
        let date = Date(timeIntervalSince1970: 42)
        let a = HDRICacheKey(assetID: "env-1", modificationDate: date, fileSizeBytes: 512)
        let b = HDRICacheKey(assetID: "env-2", modificationDate: date, fileSizeBytes: 512)
        #expect(a != b)
    }

    @Test func differingModificationDateMakesKeysUnequal() {
        let a = HDRICacheKey(assetID: "env", modificationDate: Date(timeIntervalSince1970: 1), fileSizeBytes: 512)
        let b = HDRICacheKey(assetID: "env", modificationDate: Date(timeIntervalSince1970: 2), fileSizeBytes: 512)
        #expect(a != b)
    }

    @Test func differingFileSizeMakesKeysUnequal() {
        let date = Date(timeIntervalSince1970: 42)
        let a = HDRICacheKey(assetID: "env", modificationDate: date, fileSizeBytes: 512)
        let b = HDRICacheKey(assetID: "env", modificationDate: date, fileSizeBytes: 1024)
        #expect(a != b)
    }

    @Test func nilFieldsDifferFromPopulatedFields() {
        let populated = HDRICacheKey(assetID: "env", modificationDate: Date(timeIntervalSince1970: 1), fileSizeBytes: 512)
        let nilDate = HDRICacheKey(assetID: "env", modificationDate: nil, fileSizeBytes: 512)
        let nilSize = HDRICacheKey(assetID: "env", modificationDate: Date(timeIntervalSince1970: 1), fileSizeBytes: nil)
        #expect(populated != nilDate)
        #expect(populated != nilSize)
    }

    // MARK: - Hit / store

    @Test func storeThenEntryReturnsStoredValue() {
        let cache = HDRIDecodedImageCache(capacity: 2)
        let k = Self.key("a")
        let images = Self.makeImages(gray: 10)
        #expect(cache.entry(for: k) == nil)
        cache.store(images, for: k)
        let hit = cache.entry(for: k)
        #expect(hit != nil)
        #expect(hit?.sky === images.sky)
        #expect(hit?.imageBasedLighting === images.imageBasedLighting)
    }

    @Test func staleKeyMissesWhenModificationDateOrSizeChanges() {
        let cache = HDRIDecodedImageCache(capacity: 2)
        let stored = Self.key("a", date: Date(timeIntervalSince1970: 100), size: 500)
        cache.store(Self.makeImages(gray: 5), for: stored)

        // Same asset id, different mtime -> miss.
        let newerDate = Self.key("a", date: Date(timeIntervalSince1970: 200), size: 500)
        #expect(cache.entry(for: newerDate) == nil)

        // Same asset id, different size -> miss.
        let newerSize = Self.key("a", date: Date(timeIntervalSince1970: 100), size: 999)
        #expect(cache.entry(for: newerSize) == nil)

        // Original key still hits.
        #expect(cache.entry(for: stored) != nil)
    }

    // MARK: - LRU eviction

    @Test func evictsLeastRecentlyUsedAtCapacityTwo() {
        let cache = HDRIDecodedImageCache(capacity: 2)
        let a = Self.key("a"), b = Self.key("b"), c = Self.key("c")
        cache.store(Self.makeImages(gray: 1), for: a)
        cache.store(Self.makeImages(gray: 2), for: b)
        // Inserting a third evicts the least-recently-used (a).
        cache.store(Self.makeImages(gray: 3), for: c)

        #expect(cache.count == 2)
        #expect(cache.entry(for: a) == nil)
        #expect(cache.entry(for: b) != nil)
        #expect(cache.entry(for: c) != nil)
    }

    @Test func hitRefreshesRecencySoItSurvivesEviction() {
        let cache = HDRIDecodedImageCache(capacity: 2)
        let a = Self.key("a"), b = Self.key("b"), c = Self.key("c")
        cache.store(Self.makeImages(gray: 1), for: a)
        cache.store(Self.makeImages(gray: 2), for: b)
        // Touch `a` so it becomes most-recently-used; `b` is now the LRU.
        #expect(cache.entry(for: a) != nil)
        cache.store(Self.makeImages(gray: 3), for: c)

        #expect(cache.count == 2)
        #expect(cache.entry(for: a) != nil, "a was refreshed and must survive")
        #expect(cache.entry(for: b) == nil, "b was the LRU and must be evicted")
        #expect(cache.entry(for: c) != nil)
    }

    // MARK: - removeAll

    @Test func removeAllEmptiesTheCache() {
        let cache = HDRIDecodedImageCache(capacity: 2)
        cache.store(Self.makeImages(gray: 1), for: Self.key("a"))
        cache.store(Self.makeImages(gray: 2), for: Self.key("b"))
        #expect(cache.count == 2)
        cache.removeAll()
        #expect(cache.count == 0)
        #expect(cache.entry(for: Self.key("a")) == nil)
        #expect(cache.entry(for: Self.key("b")) == nil)
    }

    @Test func staleGenerationStoreIsRejectedAfterRemoveAll() {
        let cache = HDRIDecodedImageCache(capacity: 2)
        // Simulate an in-flight decode: capture the generation, then a reset
        // (removeAll) lands before the decode's store completes.
        let started = cache.currentGeneration
        cache.removeAll()
        cache.store(Self.makeImages(gray: 9), for: Self.key("late"), startedAtGeneration: started)
        // The store must be dropped — the just-cleared cache is not repopulated.
        #expect(cache.count == 0)
        #expect(cache.entry(for: Self.key("late")) == nil)

        // A store whose captured generation matches the current one still lands.
        let current = cache.currentGeneration
        cache.store(Self.makeImages(gray: 9), for: Self.key("fresh"), startedAtGeneration: current)
        #expect(cache.entry(for: Self.key("fresh")) != nil)
    }

    // MARK: - Byte-cost policy

    @Test func totalCostLimitMatchesPolicy() {
        #expect(HDRIDecodedImageCachePolicy.totalCostLimit == 160 * 1_024 * 1_024)
    }

    @Test func imageCostIsBytesPerRowTimesHeight() {
        let image = Self.makeImage(width: 100, height: 80)
        #expect(HDRIDecodedImageCachePolicy.imageCost(image) == image.bytesPerRow * image.height)
    }

    @Test func pairCostSumsBothImages() {
        let pair = Self.imagePair(width: 120, height: 64)
        let sky = HDRIDecodedImageCachePolicy.imageCost(pair.sky)
        let ibl = HDRIDecodedImageCachePolicy.imageCost(pair.imageBasedLighting)
        #expect(HDRIDecodedImageCachePolicy.cost(of: pair) == sky + ibl)
    }

    // MARK: - Byte-cost accounting

    @Test func totalCostTracksStoredEntries() {
        let cache = HDRIDecodedImageCache(capacity: 10, totalCostLimit: .max)
        #expect(cache.totalCost == 0)

        let a = Self.imagePair(width: 100, height: 100)
        cache.store(a, for: Self.key("a"))
        #expect(cache.totalCost == HDRIDecodedImageCachePolicy.cost(of: a))

        let b = Self.imagePair(width: 64, height: 64)
        cache.store(b, for: Self.key("b"))
        #expect(cache.totalCost == HDRIDecodedImageCachePolicy.cost(of: a) + HDRIDecodedImageCachePolicy.cost(of: b))
    }

    @Test func replacingSameKeyDoesNotDoubleCountCost() {
        let cache = HDRIDecodedImageCache(capacity: 10, totalCostLimit: .max)
        let first = Self.imagePair(width: 100, height: 100)
        cache.store(first, for: Self.key("a"))

        // Same fingerprint (default date/size) → replace, not a second entry.
        let second = Self.imagePair(width: 40, height: 40)
        cache.store(second, for: Self.key("a"))

        #expect(cache.count == 1)
        #expect(cache.totalCost == HDRIDecodedImageCachePolicy.cost(of: second))
    }

    @Test func removeAllResetsTotalCost() {
        let cache = HDRIDecodedImageCache(capacity: 10, totalCostLimit: .max)
        cache.store(Self.imagePair(width: 100, height: 100), for: Self.key("a"))
        cache.store(Self.imagePair(width: 100, height: 100), for: Self.key("b"))
        #expect(cache.totalCost > 0)
        cache.removeAll()
        #expect(cache.totalCost == 0)
    }

    // MARK: - Byte-cost eviction

    @Test func evictsLeastRecentlyUsedWhenByteBudgetExceeded() {
        let a = Self.imagePair(width: 128, height: 128)
        let costA = HDRIDecodedImageCachePolicy.cost(of: a)
        // Room for one full entry but not two. Count capacity is high so only the
        // byte budget can trigger eviction here.
        let cache = HDRIDecodedImageCache(capacity: 10, totalCostLimit: costA + costA / 2)

        cache.store(a, for: Self.key("a"))
        let b = Self.imagePair(width: 128, height: 128)
        cache.store(b, for: Self.key("b"))

        #expect(cache.count == 1)
        #expect(cache.entry(for: Self.key("a")) == nil, "LRU entry must be evicted under the byte budget")
        #expect(cache.entry(for: Self.key("b")) != nil)
        #expect(cache.totalCost == HDRIDecodedImageCachePolicy.cost(of: b))
    }

    @Test func recencyRefreshSurvivesByteEviction() {
        // Three equal-cost entries with a budget that holds exactly two: the
        // entry refreshed by a hit must outlive the untouched one.
        let unitCost = HDRIDecodedImageCachePolicy.cost(of: Self.imagePair(width: 96, height: 96))
        let cache = HDRIDecodedImageCache(capacity: 10, totalCostLimit: unitCost * 2 + unitCost / 2)

        cache.store(Self.imagePair(width: 96, height: 96), for: Self.key("a"))
        cache.store(Self.imagePair(width: 96, height: 96), for: Self.key("b"))
        // Touch `a` AFTER storing `b`, so `b` is now the least-recently-used.
        _ = cache.entry(for: Self.key("a"))
        cache.store(Self.imagePair(width: 96, height: 96), for: Self.key("c"))

        #expect(cache.count == 2)
        #expect(cache.entry(for: Self.key("a")) != nil, "refreshed entry must survive")
        #expect(cache.entry(for: Self.key("b")) == nil, "untouched LRU entry must be evicted")
        #expect(cache.entry(for: Self.key("c")) != nil)
        #expect(cache.totalCost <= unitCost * 2 + unitCost / 2)
    }

    @Test func soleEntryExceedingBudgetIsNotEvicted() {
        // A single entry larger than the whole budget must still be served — the
        // cache always holds at least the most-recently-stored decode.
        let cache = HDRIDecodedImageCache(capacity: 10, totalCostLimit: 1)
        let big = Self.imagePair(width: 256, height: 256)
        cache.store(big, for: Self.key("big"))
        #expect(cache.count == 1)
        #expect(cache.entry(for: Self.key("big")) != nil)
    }

    @Test func staleGenerationStoreDoesNotChangeTotalCost() {
        let cache = HDRIDecodedImageCache(capacity: 10, totalCostLimit: .max)
        let started = cache.currentGeneration
        cache.removeAll()
        cache.store(Self.imagePair(width: 100, height: 100), for: Self.key("late"), startedAtGeneration: started)
        #expect(cache.count == 0)
        #expect(cache.totalCost == 0)
    }

    @Test func countCapacityStillBoundsSmallEntries() {
        // Tiny entries never hit the byte budget, so the count bound still applies.
        let cache = HDRIDecodedImageCache(capacity: 2, totalCostLimit: .max)
        cache.store(Self.imagePair(width: 4, height: 4), for: Self.key("a"))
        cache.store(Self.imagePair(width: 4, height: 4), for: Self.key("b"))
        cache.store(Self.imagePair(width: 4, height: 4), for: Self.key("c"))
        #expect(cache.count == 2)
        #expect(cache.entry(for: Self.key("a")) == nil)
    }
}
#endif
