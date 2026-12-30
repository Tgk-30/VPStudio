import Foundation

#if os(visionOS)
import CoreGraphics
#if canImport(UIKit)
import UIKit
#endif

/// Value-type fingerprint identifying a decoded panorama in ``HDRIDecodedImageCache``.
///
/// Equality/hash intentionally include all three fields so that a same-`assetID`
/// re-import with different bytes (new modification date and/or file size) MISSES
/// the cache and re-decodes. A failed `stat` yields nil `modificationDate` /
/// `fileSizeBytes`, which is still a valid (cacheable) key — but any later change
/// to the file changes the stat and therefore the key, so stale content is never
/// served.
struct HDRICacheKey: Hashable, Sendable {
    let assetID: String
    let modificationDate: Date?
    let fileSizeBytes: Int?

    init(assetID: String, modificationDate: Date?, fileSizeBytes: Int?) {
        self.assetID = assetID
        self.modificationDate = modificationDate
        self.fileSizeBytes = fileSizeBytes
    }
}

/// Memory budget for ``HDRIDecodedImageCache``.
///
/// A count-only bound (capacity 2) let each entry pin a decoded pair of up to a
/// ~128 MiB sky plus a ~16 MiB IBL image — ~288 MiB resident indefinitely, which
/// pushed the device toward jetsam. The cache is now additionally byte-costed:
/// the aggregate decoded-image footprint is capped so at most roughly one
/// full-budget panorama pair stays resident.
enum HDRIDecodedImageCachePolicy {
    /// Upper bound on the total decoded-image bytes retained across all entries.
    /// 160 MiB comfortably holds one full-budget pair (128 MiB sky + 16 MiB IBL =
    /// 144 MiB) while forcing eviction before a second large pair can double the
    /// footprint.
    static let totalCostLimit = 160 * 1_024 * 1_024

    /// Estimated resident byte cost of a decoded pair: the backing-store size of
    /// both `CGImage`s (`bytesPerRow * height`), which is what actually pins RAM.
    static func cost(of images: HDRISkyboxDecodedImages) -> Int {
        imageCost(images.sky) + imageCost(images.imageBasedLighting)
    }

    /// Backing-store byte cost of a single decoded image.
    static func imageCost(_ image: CGImage) -> Int {
        max(0, image.bytesPerRow) &* max(0, image.height)
    }
}

/// Thread-safe, bounded LRU cache of decoded HDRI panoramas.
///
/// Re-entering the same immersive environment can reuse an already-decoded
/// panorama instead of reading + thumbnailing a file (up to 512MB) from disk on
/// every entry. The cache is a pure fast-path in front of the decode: it never
/// changes failure or staleness semantics — the caller keeps every existing
/// liveness/cancellation guard.
///
/// Eviction honors both a count bound (``capacity``) and an aggregate byte
/// budget (``totalCostLimit``); the least-recently-used entries are dropped until
/// both are satisfied (never evicting the single most-recently-stored entry).
///
/// Thread-safety: an `NSLock`-guarded `final class`. `CGImage` is immutable and
/// safe to read concurrently, and every mutation of the maps happens under the
/// lock, so the class is `@unchecked Sendable`.
final class HDRIDecodedImageCache: @unchecked Sendable {
    /// Shared singleton used by the immersive load path. Registers a process-
    /// lifetime memory-warning purge so decoded panoramas are reclaimed under
    /// pressure even when no immersive view is currently mounted.
    static let shared: HDRIDecodedImageCache = {
        let cache = HDRIDecodedImageCache()
        cache.installProcessMemoryWarningObserver()
        return cache
    }()

    /// Maximum number of decoded panoramas held at once. Two is deliberate: it
    /// covers the common "toggle back to the previous environment" pattern while
    /// keeping the worst-case resident footprint bounded (each entry is a pair of
    /// bounded thumbnails, not the raw 512MB source). The byte budget below
    /// bounds the aggregate independently of this count.
    static let defaultCapacity = 2

    private let capacity: Int
    private let totalCostLimit: Int
    private let lock = NSLock()
    /// Stored decoded images keyed by fingerprint.
    private var entries: [HDRICacheKey: HDRISkyboxDecodedImages] = [:]
    /// Per-entry byte cost, mirrored so eviction can subtract without recomputing.
    private var costs: [HDRICacheKey: Int] = [:]
    /// Running sum of `costs.values`, maintained incrementally.
    private var totalCostValue = 0
    /// Access order, least-recently-used first, most-recently-used last.
    private var recency: [HDRICacheKey] = []
    /// Monotonic invalidation counter. `removeAll()` bumps it; a `store` that
    /// began decoding before an intervening `removeAll()` is rejected so an
    /// in-flight decode cannot repopulate the cache after a data reset.
    private var generation: UInt64 = 0
    #if canImport(UIKit)
    private var memoryWarningObserver: NSObjectProtocol?
    #endif

    init(
        capacity: Int = HDRIDecodedImageCache.defaultCapacity,
        totalCostLimit: Int = HDRIDecodedImageCachePolicy.totalCostLimit
    ) {
        self.capacity = max(1, capacity)
        self.totalCostLimit = max(1, totalCostLimit)
    }

    /// Snapshot of the current invalidation generation. Callers capture this
    /// before starting a decode and pass it back to `store`.
    var currentGeneration: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return generation
    }

    /// Returns the cached decoded images for `key`, refreshing its recency on hit.
    func entry(for key: HDRICacheKey) -> HDRISkyboxDecodedImages? {
        lock.lock()
        defer { lock.unlock() }
        guard let value = entries[key] else { return nil }
        touch(key)
        return value
    }

    /// Stores `images` for `key` (updating recency) and evicts the least-recently
    /// used entries until both the count and byte budgets are satisfied.
    ///
    /// Pass the `generation` captured before the decode began: if `removeAll()`
    /// ran in the meantime (e.g. Reset All Data cleared environment data), the
    /// store is dropped so the just-cleared cache is not repopulated by work that
    /// started under the old data.
    func store(_ images: HDRISkyboxDecodedImages, for key: HDRICacheKey, startedAtGeneration: UInt64? = nil) {
        lock.lock()
        defer { lock.unlock() }
        if let startedAtGeneration, startedAtGeneration != generation { return }
        // Replacing an existing key: reclaim its prior byte cost first.
        if let previousCost = costs[key] {
            totalCostValue -= previousCost
        }
        let cost = HDRIDecodedImageCachePolicy.cost(of: images)
        entries[key] = images
        costs[key] = cost
        totalCostValue += cost
        touch(key)
        evictIfNeeded()
    }

    /// Drops every entry and advances the invalidation generation. Called on
    /// memory pressure and on full data reset.
    func removeAll() {
        lock.lock()
        defer { lock.unlock() }
        entries.removeAll()
        costs.removeAll()
        recency.removeAll()
        totalCostValue = 0
        generation &+= 1
    }

    /// Test/inspection hook: current number of resident entries.
    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }

    /// Test/inspection hook: current aggregate byte cost of resident entries.
    var totalCost: Int {
        lock.lock()
        defer { lock.unlock() }
        return totalCostValue
    }

    // MARK: - Fingerprint

    /// Synthesizes a cache key by stat-ing the resolved file at `url`.
    ///
    /// ``EnvironmentAsset`` stores no mtime/size/hash, so the content fingerprint
    /// is read live from the filesystem (`.contentModificationDateKey` +
    /// `.fileSizeKey`). A failed/absent stat yields nil fields — still a usable
    /// key, but a changed file will stat differently and therefore miss.
    static func makeKey(assetID: String, url: URL) -> HDRICacheKey {
        let values = try? url.resourceValues(
            forKeys: [.contentModificationDateKey, .fileSizeKey]
        )
        return HDRICacheKey(
            assetID: assetID,
            modificationDate: values?.contentModificationDate,
            fileSizeBytes: values?.fileSize
        )
    }

    // MARK: - Memory pressure

    /// Installs a process-lifetime observer that purges the cache on a UIKit
    /// memory warning. Registered once for ``shared`` (which never deallocates),
    /// so decoded panoramas are reclaimed under pressure regardless of whether an
    /// immersive view is currently mounted. `removeAll()` is lock-guarded, so the
    /// notification block is safe on whatever thread posts the warning.
    private func installProcessMemoryWarningObserver() {
        #if canImport(UIKit)
        guard memoryWarningObserver == nil else { return }
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.removeAll()
        }
        #endif
    }

    // MARK: - LRU internals (call sites already hold `lock`)

    private func touch(_ key: HDRICacheKey) {
        if let index = recency.firstIndex(of: key) {
            recency.remove(at: index)
        }
        recency.append(key)
    }

    private func evictIfNeeded() {
        // Evict least-recently-used entries until both budgets are satisfied.
        // The just-stored entry is the most-recently-used (recency.last), and the
        // count guard `entries.count > 1` keeps it resident even if it alone
        // exceeds the byte budget — the cache always holds at least one decode.
        while let victim = recency.first,
              entries.count > capacity
                || (totalCostValue > totalCostLimit && entries.count > 1) {
            recency.removeFirst()
            entries.removeValue(forKey: victim)
            if let cost = costs.removeValue(forKey: victim) {
                totalCostValue -= cost
            }
        }
    }
}
#endif
