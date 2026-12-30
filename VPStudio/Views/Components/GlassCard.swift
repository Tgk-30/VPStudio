import SwiftUI
import Combine
import ImageIO
import os

#if os(macOS)
import AppKit
#else
import UIKit
#endif

enum SecureArtworkLoadingError: LocalizedError {
    case invalidURL
    case invalidResponse
    case invalidImage

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "Artwork URL was not approved."
        case .invalidResponse: return "Artwork server returned an invalid response."
        case .invalidImage: return "Artwork data could not be decoded safely."
        }
    }

    nonisolated static func validate(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw Self.invalidResponse }
        if http.statusCode == 404 || http.statusCode == 410 {
            throw URLError(.fileDoesNotExist)
        }
        guard (200...299).contains(http.statusCode),
              http.mimeType?.lowercased().hasPrefix("image/") == true else {
            throw Self.invalidResponse
        }
    }
}

enum SecureArtworkImagePolicy {
    static let maximumDimension = 8_192
    static let maximumPixels = 40_000_000
    static let thumbnailDimension = 2_048
    static let featuredBackdropDimension = 1_536

    static func permitsDimensions(width: Int, height: Int) -> Bool {
        guard width > 0, height > 0,
              width <= maximumDimension,
              height <= maximumDimension,
              width <= maximumPixels / height else {
            return false
        }
        return true
    }

    /// Validates the source dimensions and synthesizes the downsampled thumbnail bitmap.
    ///
    /// This is the expensive step — `CGImageSourceCreateThumbnailAtIndex` decodes and rescales
    /// up-to-12MB payloads into ≤2048px thumbnails — so it is `nonisolated` and returns a raw
    /// `CGImage`. Callers must run it OFF the main actor (see `SecureArtworkRequestPool`) and
    /// only hop back to the main actor to wrap the result via `image(from:)`.
    nonisolated static func decodedThumbnail(
        from data: Data,
        maximumPixelSize: Int = thumbnailDimension
    ) -> CGImage? {
        guard maximumPixelSize > 0 else { return nil }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              permitsDimensions(width: width, height: height) else {
            return nil
        }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: min(maximumPixelSize, thumbnailDimension),
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// Wraps an already-decoded bitmap in a SwiftUI `Image`. Cheap — safe to call on the main actor.
    static func image(from cgImage: CGImage) -> Image {
        #if os(macOS)
        return Image(nsImage: NSImage(cgImage: cgImage, size: .zero))
        #else
        return Image(uiImage: UIImage(cgImage: cgImage))
        #endif
    }

    /// Convenience one-shot decode. Retained for callers/tests that want the SwiftUI image
    /// directly; prefer `decodedThumbnail` + `image(from:)` to keep the heavy decode off the
    /// main actor.
    static func decodedImage(from data: Data) -> Image? {
        guard let cgImage = decodedThumbnail(from: data) else { return nil }
        return image(from: cgImage)
    }
}

/// A light tint for dark-on-light controls, never a foreground color chosen
/// directly from an untrusted image. Sample only the decoded Home backdrop.
struct FeaturedBannerTint: Equatable, Sendable {
    let red: Double
    let green: Double
    let blue: Double

    var color: Color { Color(red: red, green: green, blue: blue) }

    nonisolated static func sample(_ image: CGImage) -> Self? {
        let width = 20, height = 12
        guard image.width > image.height, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue),
              let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        context.interpolationQuality = .low
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var r = 0, g = 0, b = 0, count = 0
        for i in stride(from: 0, to: width * height * 4, by: 4) {
            guard bytes[i + 3] > 240 else { continue }
            let x = Int(bytes[i]), y = Int(bytes[i + 1]), z = Int(bytes[i + 2])
            let peak = max(x, y, z)
            guard peak >= 72, peak - min(x, y, z) >= 48 else { continue }
            r += x
            g += y
            b += z
            count += 1
        }
        let peak = max(r, g, b)
        guard count >= 12, peak - min(r, g, b) >= 32 * count else { return nil }
        func lighten(_ channel: Int) -> Double { 0.67 + 0.33 * Double(channel) / Double(peak) }
        return Self(red: lighten(r), green: lighten(g), blue: lighten(b))
    }
}

final class SecureArtworkPresentation: ObservableObject {
    struct Identity: Hashable {
        let url: URL?
        let maximumPixelSize: Int
        let generation: Int
    }

    struct Paint {
        enum FollowUp: Equatable { case none, retain, load, borrowedPoster }
        let phase: AsyncImagePhase
        let followUp: FollowUp
        var pixelSize: CGSize? = nil
        var recoveredImage = false
    }

    let objectWillChange = ObservableObjectPublisher()
    @MainActor
    private var resolved: (identity: Identity, phase: AsyncImagePhase, pixelSize: CGSize?)?

    @MainActor
    func phase(for identity: Identity) -> AsyncImagePhase? {
        guard resolved?.identity == identity else { return nil }
        return resolved?.phase
    }

    @MainActor
    func paint(for identity: Identity, cache: SecureArtworkMemoryCache, alternateSizes: [Int],
               respectsKnownMissing: Bool = true, reuseDetailPoster: Bool = false) -> Paint {
        let current = phase(for: identity)
        if let current, current.image != nil {
            // A retained hero still counts as used. Don't add a cache
            // lookup to each thumbnail in a scrolling grid.
            if identity.maximumPixelSize > MediaCardPresentation.continueWatching.maximumPixelSize,
               let url = identity.url {
                _ = cache.image(for: url, maximumPixelSize: identity.maximumPixelSize,
                                alternateSizes: alternateSizes, ifGeneration: identity.generation)
            }
            return .init(phase: current, followUp: .none, pixelSize: resolved?.pixelSize)
        }
        if let url = identity.url {
            // A different visible card may have loaded this URL successfully
            // since our failure. Paint its decoded bitmap without a task hop.
            if let image = cache.image(for: url, maximumPixelSize: identity.maximumPixelSize,
                                       alternateSizes: alternateSizes, ifGeneration: identity.generation) {
                return .init(phase: .success(SecureArtworkImagePolicy.image(from: image)), followUp: .retain,
                             pixelSize: CGSize(width: image.width, height: image.height),
                             recoveredImage: current?.error != nil)
            }
            if reuseDetailPoster, identity.maximumPixelSize == MediaCardPresentation.poster.maximumPixelSize,
               let image = ArtworkDecodeReuse.detailPoster(for: url, in: cache, generation: identity.generation) {
                // Never publish a different URL's image under this identity. An
                // exact hit on a later render must still take precedence.
                return .init(phase: .success(SecureArtworkImagePolicy.image(from: image)), followUp: .borrowedPoster,
                             pixelSize: CGSize(width: image.width, height: image.height))
            }
            if respectsKnownMissing, cache.isKnownMissing(url, ifGeneration: identity.generation) {
                // The negative cache already owns expiry. Don't republish a
                // failure every time a still-missing card becomes visible.
                return .init(phase: current ?? .failure(URLError(.fileDoesNotExist)), followUp: .none)
            }
        }
        return .init(phase: current ?? .empty, followUp: .load)
    }

    /// The body has already painted this cache hit. Keep it across eviction
    /// without invalidating the card or overwriting a completed load.
    @MainActor
    func retainPaintedPhase(_ phase: AsyncImagePhase, for identity: Identity, pixelSize: CGSize? = nil) {
        let current = self.phase(for: identity)
        guard current == nil || (current?.error != nil && phase.image != nil) else { return }
        resolved = (identity, phase, phase.image != nil ? pixelSize : nil)
    }

    @MainActor
    func publish(_ phase: AsyncImagePhase, for identity: Identity, pixelSize: CGSize? = nil) {
        objectWillChange.send()
        resolved = (identity, phase, phase.image != nil ? pixelSize : nil)
    }
}

/// AsyncImage-compatible artwork surface with transport and decode budgets.
/// Redirects must stay on the approved artwork origin, and large/pixel-bomb
/// payloads are rejected before SwiftUI receives an image tree.
extension EnvironmentValues {
    /// Tests serve artwork bytes through their own pool; the app uses `.shared`.
    @Entry var secureArtworkRequestPool: SecureArtworkRequestPool? = nil
}

struct SecureAsyncArtworkImage<Content: View>: View {
    @Environment(\.secureArtworkRequestPool) private var injectedPool
    let url: URL?
    let transaction: Transaction
    let maximumPixelSize: Int
    let cachedAlternateSizes: [Int]
    let requestsEnabled: Bool
    let readsSavedPublicArtworkOnly: Bool
    private var reuseDetailPoster = false
    private let content: (AsyncImagePhase, CGSize?) -> Content

    private struct LoadIdentity: Hashable {
        let artwork: SecureArtworkPresentation.Identity
        let requestsEnabled: Bool
        let readsSavedPublicArtworkOnly: Bool
        let recoveredImage: Bool
    }

    private let cache = SecureArtworkMemoryCache.shared
    @StateObject private var presentation: SecureArtworkPresentation

    init(
        url: URL?,
        transaction: Transaction = Transaction(),
        maximumPixelSize: Int = SecureArtworkImagePolicy.thumbnailDimension,
        cachedAlternateSizes: [Int] = [],
        reuseDetailPoster: Bool = false,
        requestsEnabled: Bool = true,
        readsSavedPublicArtworkOnly: Bool = false,
        presentation: @autoclosure @escaping () -> SecureArtworkPresentation = SecureArtworkPresentation(),
        @ViewBuilder content: @escaping (AsyncImagePhase) -> Content
    ) {
        self.init(url: url, transaction: transaction, maximumPixelSize: maximumPixelSize,
                  cachedAlternateSizes: cachedAlternateSizes, requestsEnabled: requestsEnabled,
                  readsSavedPublicArtworkOnly: readsSavedPublicArtworkOnly, presentation: presentation(),
                  measuredContent: { phase, _ in content(phase) })
        self.reuseDetailPoster = reuseDetailPoster
    }

    init(
        url: URL?,
        transaction: Transaction = Transaction(),
        maximumPixelSize: Int = SecureArtworkImagePolicy.thumbnailDimension,
        cachedAlternateSizes: [Int] = [],
        requestsEnabled: Bool = true,
        readsSavedPublicArtworkOnly: Bool = false,
        presentation: @autoclosure @escaping () -> SecureArtworkPresentation = SecureArtworkPresentation(),
        @ViewBuilder measuredContent: @escaping (AsyncImagePhase, CGSize?) -> Content
    ) {
        self.url = MediaArtworkURLPolicy.url(for: url?.absoluteString, legacyTMDBSizePath: "w500")
        self.transaction = transaction
        self.maximumPixelSize = max(1, min(maximumPixelSize, SecureArtworkImagePolicy.thumbnailDimension))
        self.cachedAlternateSizes = cachedAlternateSizes
        self.requestsEnabled = requestsEnabled
        self.readsSavedPublicArtworkOnly = readsSavedPublicArtworkOnly
        _presentation = StateObject(wrappedValue: presentation())
        content = measuredContent
    }

    var body: some View {
        let artwork = SecureArtworkPresentation.Identity(url: url, maximumPixelSize: maximumPixelSize, generation: cache.generation)
        let paint = presentation.paint(for: artwork, cache: cache, alternateSizes: cachedAlternateSizes,
                                       respectsKnownMissing: !readsSavedPublicArtworkOnly, reuseDetailPoster: reuseDetailPoster)
        // If the borrowed bitmap is evicted, enable the original request again.
        let identity = LoadIdentity(artwork: artwork, requestsEnabled: requestsEnabled && paint.followUp != .borrowedPoster,
                                    readsSavedPublicArtworkOnly: readsSavedPublicArtworkOnly, recoveredImage: paint.recoveredImage)
        // A caller's content may draw nothing until an image exists
        // (`if let image { … }`), and a task on a view that renders nothing
        // never starts, so the image would never be requested. Anchor the
        // load to a zero-size view that is always present; layout unchanged.
        return ZStack {
            Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
            content(paint.phase, paint.pixelSize)
        }
            .artworkTask(id: identity) {
                switch paint.followUp {
                case .none, .borrowedPoster:
                    break
                case .retain:
                    guard !Task.isCancelled, cache.generation == artwork.generation else { return }
                    presentation.retainPaintedPhase(paint.phase, for: artwork, pixelSize: paint.pixelSize)
                case .load:
                    guard identity.requestsEnabled else { return }
                    await load(artwork)
                }
            }
    }

    @MainActor
    private func load(_ identity: SecureArtworkPresentation.Identity) async {
        guard let approvedURL = identity.url else {
            if !Task.isCancelled {
                presentation.publish(.failure(SecureArtworkLoadingError.invalidURL), for: identity)
            }
            return
        }
        let request = SecureArtworkRequestPool.Request(url: approvedURL, maximumPixelSize: identity.maximumPixelSize)
        ArtworkQALog.request("start", url: approvedURL, pixels: identity.maximumPixelSize)
        do {
            let pool = readsSavedPublicArtworkOnly ? SecureArtworkRequestPool.savedPublicArtwork : (injectedPool ?? .shared)
            let cgImage = try await pool.image(for: request, generation: identity.generation,
                                               cachedAlternateSizes: cachedAlternateSizes)
            guard !Task.isCancelled, cache.generation == identity.generation else { return }
            let image = SecureArtworkImagePolicy.image(from: cgImage)
            let pixelSize = CGSize(width: cgImage.width, height: cgImage.height)
            withTransaction(transaction) { presentation.publish(.success(image), for: identity, pixelSize: pixelSize) }
            ArtworkQALog.request("ok", url: approvedURL, pixels: identity.maximumPixelSize,
                                 detail: "\(cgImage.width)x\(cgImage.height)")
        } catch is CancellationError {
            ArtworkQALog.request("cancelled", url: approvedURL, pixels: identity.maximumPixelSize)
            return
        } catch {
            ArtworkQALog.request("failed", url: approvedURL, pixels: identity.maximumPixelSize,
                                 detail: String(describing: type(of: error)))
            guard !Task.isCancelled, cache.generation == identity.generation else { return }
            withTransaction(transaction) { presentation.publish(.failure(error), for: identity) }
        }
    }
}

/// On This Device can decode a saved cover without ever joining a network flight.
struct SavedPublicArtworkImage<Content: View>: View {
    let url: URL?
    @ViewBuilder let content: (Image?) -> Content

    var body: some View {
        SecureAsyncArtworkImage(url: url, maximumPixelSize: 180, cachedAlternateSizes: [512, 2_048],
                                readsSavedPublicArtworkOnly: true) { content($0.image) }
    }
}

/// Until the portrait resolves, fallback consumers may paint an existing
/// backdrop but must not start a second request on every visible card.
struct CatalogCoverArtwork<Portrait: View, Fallback: View>: View {
    let posterURL: URL?
    let maximumPixelSize: Int
    @ViewBuilder let portrait: (Image) -> Portrait
    @ViewBuilder let fallback: (_ mayRequestBackdrop: Bool) -> Fallback

    var body: some View {
        if let posterURL {
            let shelf = maximumPixelSize == MediaCardPresentation.poster.maximumPixelSize
            SecureAsyncArtworkImage(url: posterURL, maximumPixelSize: maximumPixelSize,
                                    cachedAlternateSizes: shelf ? ArtworkDecodeReuse.fittedPortraitAlternates : [],
                                    reuseDetailPoster: shelf) { phase in
                if case .success(let image) = phase {
                    portrait(image)
                } else {
                    fallback(mayRequestBackdrop(after: phase))
                }
            }
        } else {
            fallback(true)
        }
    }

    private func mayRequestBackdrop(after phase: AsyncImagePhase) -> Bool {
        // Keep the same fallback view mounted as pending becomes failed.
        if case .empty = phase { return false }
        return true
    }
}

enum ArtworkDecodeReuse {
    // Larger decode sizes already used by banner and detail surfaces. A
    // smaller shelf image must not satisfy a full-bleed landscape request.
    static let landscapeAlternates = [1_024, 1_536, SecureArtworkImagePolicy.thumbnailDimension]
    static let fittedPortraitAlternates = [MediaCardPresentation.continueWatching.maximumPixelSize] + landscapeAlternates

    /// Detail uses w500 for the same public poster that a preview asks for at w342.
    /// This is a memory lookup only, never a request or a new cache entry.
    static func detailPoster(for preview: URL, in cache: SecureArtworkMemoryCache, generation: Int) -> CGImage? {
        guard preview.absoluteString.hasPrefix("https://image.tmdb.org/t/p/w342/"),
              let asset = PublicTMDBArtwork.asset(for: preview), asset.size == "w342",
              let detail = MediaArtworkURLPolicy.url(for: String(asset.name), legacyTMDBSizePath: "w500"),
              let image = cache.image(for: detail, maximumPixelSize: MediaCardPresentation.poster.maximumPixelSize,
                                      alternateSizes: fittedPortraitAlternates, ifGeneration: generation),
              image.height > image.width else { return nil }
        return image
    }
}

struct CatalogBackdropArtwork<Content: View>: View {
    let url: URL
    let maximumPixelSize: Int
    let requestsEnabled: Bool
    @ViewBuilder let content: (Image?) -> Content

    /// These sizes are already used by shelf, episode, spotlight and hero
    /// variants. Reuse them only for fitted alternates, not full-bleed art.
    private var cachedSizes: [Int] { [512] + ArtworkDecodeReuse.fittedPortraitAlternates }

    var body: some View {
        SecureAsyncArtworkImage(url: url, maximumPixelSize: maximumPixelSize, cachedAlternateSizes: cachedSizes,
                                requestsEnabled: requestsEnabled) { phase in
            content(phase.image)
        }
    }
}

/// Process-wide cache of DECODED artwork thumbnails. The HTTP layer already
/// caches bytes, but a recycled rail cell still paid a full fetch + decode
/// round-trip (seconds under load), so every scroll flashed designed
/// placeholders where posters had just been. Reserve a separate byte budget
/// for large artwork so opening Details or returning from a player does not
/// flush the browser's decoded thumbnails.
final class SecureArtworkMemoryCache: Sendable {
    static let shared = SecureArtworkMemoryCache()

    private final class Box {
        let image: CGImage
        let tint: FeaturedBannerTint?
        var cost: Int { image.bytesPerRow * image.height }
        init(_ image: CGImage, maximumPixelSize: Int) {
            self.image = image
            tint = maximumPixelSize == SecureArtworkImagePolicy.featuredBackdropDimension
                ? FeaturedBannerTint.sample(image) : nil
        }
    }
    private final class MissingArtwork {
        let expiresAt: ContinuousClock.Instant
        init(expiresAt: ContinuousClock.Instant) { self.expiresAt = expiresAt }
    }

    /// All access is serialized by the enclosing `OSAllocatedUnfairLock`.
    private struct State: @unchecked Sendable {
        var generation = 0
        let thumbnails: NSCache<NSString, Box>
        let largeArtwork: NSCache<NSString, Box>
        private var largeOrder: [(key: NSString, cost: Int)] = []
        let missing: NSCache<NSString, MissingArtwork>

        init() {
            // 80 MiB / 250 decoded images. Four 1536×864 banners (Home,
            // next, universe, guide) and two 1000² logos fit in 32 MiB at 4 B/px.
            thumbnails = NSCache<NSString, Box>()
            thumbnails.countLimit = 220
            thumbnails.totalCostLimit = 48 * 1_024 * 1_024
            largeArtwork = NSCache<NSString, Box>()
            largeArtwork.countLimit = 30
            largeArtwork.totalCostLimit = 32 * 1_024 * 1_024
            missing = NSCache<NSString, MissingArtwork>()
            missing.countLimit = 250
        }

        func cache(maximumPixelSize: Int) -> NSCache<NSString, Box> {
            maximumPixelSize <= MediaCardPresentation.continueWatching.maximumPixelSize ? thumbnails : largeArtwork
        }

        mutating func lookup(_ key: NSString, maximumPixelSize: Int) -> Box? {
            let source = cache(maximumPixelSize: maximumPixelSize)
            guard let box = source.object(forKey: key) else { return nil }
            if source === largeArtwork, largeOrder.last?.key != key,
               let index = largeOrder.firstIndex(where: { $0.key == key }) {
                let entry = largeOrder.remove(at: index)
                largeOrder.append(entry)
            }
            return box
        }

        mutating func store(_ box: Box, for key: NSString, maximumPixelSize: Int) {
            let destination = cache(maximumPixelSize: maximumPixelSize)
            if destination === largeArtwork {
                // NSCache can evict the incoming backdrop when full. Make room
                // first, without pinning any bitmaps against memory pressure.
                destination.removeObject(forKey: key)
                largeOrder.removeAll { destination.object(forKey: $0.key) == nil }
                guard box.cost <= destination.totalCostLimit else { return }
                var cost = largeOrder.reduce(box.cost) { $0 + $1.cost }
                while cost > destination.totalCostLimit || largeOrder.count >= destination.countLimit {
                    let oldest = largeOrder.removeFirst()
                    destination.removeObject(forKey: oldest.key)
                    cost -= oldest.cost
                }
                largeOrder.append((key, box.cost))
            }
            destination.setObject(box, forKey: key, cost: box.cost)
        }

        mutating func clearImages() {
            thumbnails.removeAllObjects()
            largeArtwork.removeAllObjects()
            largeOrder.removeAll()
        }
    }

    /// Bumped by `removeAll()` so a decode that was in flight when the user
    /// reset all data cannot repopulate the cache after the purge.
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let now: @Sendable () -> ContinuousClock.Instant

    init(now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) {
        self.now = now
    }

    var generation: Int { state.withLock { $0.generation } }
    func image(for url: URL, maximumPixelSize: Int = SecureArtworkImagePolicy.thumbnailDimension,
               alternateSizes: [Int] = [], ifGeneration expected: Int? = nil) -> CGImage? {
        state.withLock { state in
            if let expected, expected != state.generation { return nil }
            func cachedImage(size: Int) -> CGImage? {
                state.lookup(cacheKey(url, maximumPixelSize: size), maximumPixelSize: size)?.image
            }
            if let exact = cachedImage(size: maximumPixelSize) { return exact }
            for size in alternateSizes where size != maximumPixelSize {
                if let alternate = cachedImage(size: size) { return alternate }
            }
            return nil
        }
    }
    func featuredTint(for url: URL) -> FeaturedBannerTint? {
        state.withLock { state in
            let size = SecureArtworkImagePolicy.featuredBackdropDimension
            return state.lookup(cacheKey(url, maximumPixelSize: size), maximumPixelSize: size)?.tint
        }
    }

    func store(
        _ image: CGImage,
        for url: URL,
        maximumPixelSize: Int = SecureArtworkImagePolicy.thumbnailDimension,
        ifGeneration expected: Int? = nil
    ) {
        // The request pool finishes off the main actor. Never sample pixels
        // inside the lock used by visible cards, or persist a separate palette.
        let box = Box(image, maximumPixelSize: maximumPixelSize)
        state.withLock { state in
            if let expected, expected != state.generation { return }
            state.missing.removeObject(forKey: url.absoluteString as NSString)
            state.store(box, for: cacheKey(url, maximumPixelSize: maximumPixelSize), maximumPixelSize: maximumPixelSize)
        }
    }

    func isKnownMissing(_ url: URL, ifGeneration expected: Int) -> Bool {
        let instant = now()
        let key = url.absoluteString as NSString
        return state.withLock { state in
            guard state.generation == expected, let entry = state.missing.object(forKey: key) else { return false }
            if instant < entry.expiresAt { return true }
            state.missing.removeObject(forKey: key)
            return false
        }
    }

    /// Absence is about the approved source URL, not the requested bitmap size.
    /// Keep it briefly so returning to a row doesn't fetch a known 404 again.
    func rememberMissing(_ url: URL, ifGeneration expected: Int) {
        let expiresAt = now().advanced(by: .seconds(60))
        state.withLock { state in
            guard state.generation == expected else { return }
            state.missing.setObject(MissingArtwork(expiresAt: expiresAt), forKey: url.absoluteString as NSString)
        }
    }

    private func cacheKey(_ url: URL, maximumPixelSize: Int) -> NSString {
        "\(url.absoluteString)#vpstudio-thumbnail-\(maximumPixelSize)" as NSString
    }
    func removeAll() {
        state.withLock { state in
            state.generation += 1
            state.clearImages()
            state.missing.removeAllObjects()
        }
    }
}

private enum SecureArtworkHTTPSession {
    static let shared: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        _ = configuration.gated(.artwork)
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 45
        configuration.requestCachePolicy = .returnCacheDataElseLoad
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = URLCache(
            memoryCapacity: 24 * 1_024 * 1_024,
            diskCapacity: 0
        )
        return URLSession(configuration: configuration)
    }()
}

extension SecureArtworkRequestPool {
    private struct ArtworkResponse: Sendable {
        let bytes: Data
        let mayRetain: Bool
    }

    static let savedPublicArtwork = makeSavedPublicArtworkPool(cache: .shared, disk: .shared)

    static func makeSavedPublicArtworkPool(cache: SecureArtworkMemoryCache,
                                           disk: SecurePublicArtworkDiskCache) -> SecureArtworkRequestPool {
        SecureArtworkRequestPool(cache: cache, maximumConcurrentRequests: 2, respectsKnownMissing: false,
                                 loadWithGeneration: { request, generation in
            guard let data = await disk.data(for: request.url, generation: generation),
                  let image = SecureArtworkImagePolicy.decodedThumbnail(from: data, maximumPixelSize: request.maximumPixelSize)
            else { throw SecureArtworkLoadingError.invalidImage }
            return image
        })
    }

    static let shared: SecureArtworkRequestPool = {
        let cache = SecureArtworkMemoryCache.shared
        let bodies = SecureArtworkBodyPool(cache: cache, loadForPurpose: { try await artworkBytes(from: $0, purpose: $1) })
        return SecureArtworkRequestPool(cache: cache, loadForPurpose: { request, generation, purpose in
            let response = try await bodies.data(for: request.url, generation: generation, purpose: purpose)
            let data = response.bytes
            try Task.checkCancellation()
            let image = autoreleasepool {
                SecureArtworkImagePolicy.decodedThumbnail(from: data, maximumPixelSize: request.maximumPixelSize)
            }
            try Task.checkCancellation()
            guard let image else { throw SecureArtworkLoadingError.invalidImage }
            if response.mayRetain {
                await SecurePublicArtworkDiskCache.shared.rememberDecodedBody(data, for: request.url, generation: generation)
            }
            return image
        })
    }()

    private static func artworkBytes(from url: URL, purpose: ArtworkLoadPurpose) async throws -> ArtworkResponse {
        #if DEBUG && targetEnvironment(simulator)
        if let fixture = try FunctionalSimulatorQA.localArtworkFixture(for: url) {
            return ArtworkResponse(bytes: fixture, mayRetain: false)
        }
        #endif
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await BoundedHTTPResponseLoader.data(
                for: purpose.request(for: url),
                session: SecureArtworkHTTPSession.shared,
                redirectPolicy: .sameOrigin,
                maximumBytes: HTTPResponseBudget.artwork
            )
        } catch let error as URLError where error.code == .fileDoesNotExist {
            // Only a validated HTTP response can establish a reusable miss.
            throw SecureArtworkLoadingError.invalidResponse
        } catch let error as URLError where purpose == .preload && error.networkUnavailableReason != nil {
            throw PreloadError.transportUnavailable
        }
        try SecureArtworkLoadingError.validate(response)
        return ArtworkResponse(bytes: data, mayRetain: SecurePublicArtworkDiskCache.permitsRetention(of: url, response: response))
    }
}

/// Wrapping horizontal layout that flows children onto the next line when width runs out.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    var wrapsWideItems = false

    private func itemSize(_ subview: LayoutSubview, width: CGFloat) -> CGSize {
        let ideal = subview.sizeThatFits(.unspecified)
        guard wrapsWideItems, ideal.width > width else { return ideal }
        let constrained = subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
        return .init(width: min(width, constrained.width), height: constrained.height)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }

        let intrinsicWidth = subviews.enumerated().reduce(CGFloat(0)) { partial, element in
            let size = element.element.sizeThatFits(.unspecified)
            let spacingWidth = element.offset == 0 ? CGFloat(0) : spacing
            return partial + spacingWidth + size.width
        }
        let maxWidth = max(proposal.width ?? intrinsicWidth, 0)
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var requiredWidth: CGFloat = 0

        for sub in subviews {
            let size = itemSize(sub, width: maxWidth)
            if x + size.width > maxWidth, x > 0 {
                requiredWidth = max(requiredWidth, x - spacing)
                y += rowHeight + spacing
                x = 0
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        requiredWidth = max(requiredWidth, x - spacing)
        let resolvedWidth = proposal.width ?? requiredWidth
        return CGSize(width: resolvedWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x: CGFloat = bounds.minX
        var y: CGFloat = bounds.minY
        var rowHeight: CGFloat = 0

        for sub in subviews {
            let size = itemSize(sub, width: max(0, bounds.width))
            if x + size.width > bounds.maxX, x > bounds.minX {
                y += rowHeight + spacing
                x = bounds.minX
                rowHeight = 0
            }
            sub.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

/// A stylized pill tag for genres, quality labels, and metadata badges.
///
/// Renders with ultra-thin glass material and a hairline specular stroke.
/// Pass a `tintColor` to tint the background and label for quality-coded badges.
struct GlassTag: View {
    let text: String
    var tintColor: Color?
    var symbol: String?
    var weight: Font.Weight = .medium
    var foregroundColor: Color?

    var body: some View {
        HStack(spacing: 4) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .semibold))
            }
            Text(text)
                .font(.caption)
                .fontWeight(weight)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(tagBackground, in: VPPillShape())
        .overlay {
            VPPillShape()
                .strokeBorder(
                    LinearGradient(
                        colors: [VPColor.specularBright, VPColor.specularDim],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
        }
        .foregroundStyle(foregroundStyle)
    }

    private var tagBackground: AnyShapeStyle {
        if let tintColor {
            AnyShapeStyle(tintColor.opacity(0.18))
        } else {
            AnyShapeStyle(.ultraThinMaterial)
        }
    }

    private var foregroundStyle: AnyShapeStyle {
        if let foregroundColor {
            return AnyShapeStyle(foregroundColor)
        }

        return tintColor.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.primary)
    }
}

/// A spatial-aware button with hover effects for visionOS.
///
/// Renders with a custom glass background instead of the native bordered style,
/// giving it a more immersive, spatial character.
struct SpatialButton: View {
    let title: String
    let icon: String
    var tint: Color?
    let action: () -> Void

    init(title: String, icon: String, tint: Color? = nil, action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.tint = tint
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.subheadline)
                .fontWeight(.medium)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(buttonBackground, in: RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [VPColor.specularBright, VPColor.specularDim],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 1
                        )
                }
        }
        .buttonStyle(.plain)
        .shadow(color: .black.opacity(0.07), radius: 24, y: 0)
        .shadow(color: .black.opacity(0.13), radius: 8, y: 4)
        #if os(visionOS)
        .hoverEffect(.lift)
        #endif
    }

    private var buttonBackground: AnyShapeStyle {
        if let tint {
            AnyShapeStyle(tint.opacity(0.22))
        } else {
            AnyShapeStyle(.regularMaterial)
        }
    }
}

/// A circular icon-only glass button for compact actions (play, delete, etc.).
///
/// Uses ultra-thin material with the token specular stroke and dual-layer shadows.
/// The visible circle honors the requested size while its transparent interaction
/// frame remains at least `VPSpace.minTapTarget` (60pt) for spatial accessibility.
struct GlassIconButton: View {
    let icon: String
    var tint: Color?
    var size: CGFloat = VPSpace.minTapTarget
    var accessibilityLabel: String?
    var accessibilityHint: String?
    let action: () -> Void

    private var visualDiameter: CGFloat { max(size, 32) }
    private var hitTargetDiameter: CGFloat { max(visualDiameter, VPSpace.minTapTarget) }

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: visualDiameter * 0.4, weight: .semibold))
                .foregroundStyle(tint ?? .white)
                .frame(width: visualDiameter, height: visualDiameter)
                .background(.ultraThinMaterial, in: VPPillShape())
                .overlay {
                    VPPillShape()
                        .strokeBorder(
                            LinearGradient(
                                colors: [VPColor.specularBright, VPColor.specularDim],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 1
                        )
                }
                .frame(width: hitTargetDiameter, height: hitTargetDiameter)
                .contentShape(Rectangle())
        }
        .buttonStyle(GlassIconButtonStyle())
        .shadow(color: .black.opacity(0.07), radius: 24, y: 0)
        .shadow(color: .black.opacity(0.13), radius: 8, y: 4)
        .modifier(
            GlassIconButtonAccessibilityModifier(
                accessibilityLabel: accessibilityLabel,
                accessibilityHint: accessibilityHint
            )
        )
        #if os(visionOS)
        .hoverEffect(.highlight)
        #endif
    }
}

/// Plain glass button style that adds a subtle pressed-scale (0.97) animation.
private struct GlassIconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

private struct GlassIconButtonAccessibilityModifier: ViewModifier {
    let accessibilityLabel: String?
    let accessibilityHint: String?

    func body(content: Content) -> some View {
        if let accessibilityLabel {
            content
                .accessibilityLabel(accessibilityLabel)
                .accessibilityHint(accessibilityHint ?? "")
        } else if let accessibilityHint {
            content
                .accessibilityHint(accessibilityHint)
        } else {
            content
        }
    }
}

/// A capsule progress bar with glass-morphism styling.
///
/// Displays a filled track over a translucent background with specular stroke.
struct GlassProgressBar: View {
    let progress: Double
    var tint: Color = .white
    var height: CGFloat = 6

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(.white.opacity(0.12))
                Capsule()
                    .fill(tint)
                    .frame(width: geo.size.width * max(0, min(1, progress)))
            }
        }
        .frame(height: height)
        .clipShape(Capsule())
        .overlay {
            Capsule()
                .strokeBorder(
                    LinearGradient(
                        colors: [VPColor.specularBright, VPColor.specularDim],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.5
                )
        }
    }
}

// MARK: - Artwork & State Surfaces

enum ArtworkFallbackStyle {
    private static let palettes: [[Color]] = [
        [Color(red: 0.16, green: 0.22, blue: 0.52), Color(red: 0.44, green: 0.18, blue: 0.63)],
        [Color(red: 0.10, green: 0.36, blue: 0.42), Color(red: 0.18, green: 0.63, blue: 0.52)],
        [Color(red: 0.42, green: 0.16, blue: 0.28), Color(red: 0.82, green: 0.33, blue: 0.29)],
        [Color(red: 0.35, green: 0.25, blue: 0.08), Color(red: 0.86, green: 0.63, blue: 0.22)],
        [Color(red: 0.12, green: 0.20, blue: 0.38), Color(red: 0.26, green: 0.48, blue: 0.80)],
        [Color(red: 0.16, green: 0.14, blue: 0.18), Color(red: 0.35, green: 0.33, blue: 0.42)],
    ]
    private static let fillerWords: Set<String> = ["a", "an", "and", "at", "by", "for", "from", "in", "of", "on", "the", "to"]

    static func initials(for title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "VP" }

        let tokens = trimmed
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .map { $0.uppercased() }
            .filter { !fillerWords.contains($0.lowercased()) }

        if tokens.count >= 2 {
            return String((tokens[0].prefix(1) + tokens[1].prefix(1)).prefix(2))
        }

        if let first = tokens.first {
            return String(first.prefix(2))
        }

        let letters = trimmed.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
        let fallback = String(String.UnicodeScalarView(letters).prefix(2)).uppercased()
        return fallback.isEmpty ? "VP" : fallback
    }

    static func palette(for title: String, type: MediaType?) -> [Color] {
        let hash = title.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) }
        let index = abs(hash % palettes.count)
        var palette = palettes[index]

        switch type {
        case .movie:
            palette[0] = palette[0].opacity(0.95)
            palette[1] = palette[1].opacity(0.95)
        case .series:
            palette[0] = Color(red: 0.10, green: 0.23, blue: 0.48)
            palette[1] = Color(red: 0.31, green: 0.61, blue: 0.93)
        case nil:
            break
        }

        return palette
    }

    static func metadata(for type: MediaType?, year: Int?) -> String {
        let label = type?.displayName.uppercased() ?? "FEATURE"
        if let year {
            return "\(label) • \(year)"
        }
        return label
    }

    static func accentSymbol(for type: MediaType?) -> String {
        switch type {
        case .series:
            return "tv.fill"
        case .movie, nil:
            return "film.stack.fill"
        }
    }
}

struct ArtworkFallbackPosterView: View {
    let title: String
    var type: MediaType? = nil
    var year: Int? = nil
    var backdrop: Image? = nil
    var compact: Bool = false
    /// Shelf cards already render their title and metadata below the artwork.
    var showsCoverText: Bool = true

    var palette: [Color] {
        ArtworkFallbackStyle.palette(for: title, type: type)
    }

    var initials: String {
        ArtworkFallbackStyle.initials(for: title)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: compact ? 12 : 20, style: .continuous)
        ZStack {
            LinearGradient(colors: [palette[1].opacity(0.7), palette[0], .black],
                           startPoint: .topTrailing, endPoint: .bottomLeading)
                .background(VPColor.abyss)

            if compact {
                Text(initials)
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                    .lineLimit(1).minimumScaleFactor(0.6)
                    .foregroundStyle(.white.opacity(0.94))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .padding(10)
            } else {
                cover(still: backdrop)
            }
        }
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(.white.opacity(0.16), lineWidth: 1).allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private func cover(still: Image?) -> some View {
        if showsCoverText {
            titledCover(still: still)
        } else if let still {
            still.resizable().scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: VPRadius.tag, style: .continuous))
                .padding(9)
                .accessibilityHidden(true)
        } else {
            Image(systemName: type == .series ? "tv" : "film")
                .font(.system(size: 26, weight: .regular))
                .foregroundStyle(.white.opacity(0.72))
                .frame(width: 56, height: 56)
                .background(.black.opacity(0.22), in: RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous))
                .accessibilityHidden(true)
        }
    }

    private func titledCover(still: Image?) -> some View {
        GeometryReader { proxy in
            let inset: CGFloat = proxy.size.width < 140 ? 12 : 16
            VStack(alignment: .leading, spacing: 8) {
                Spacer(minLength: 0)
                if let still {
                    still.resizable().scaledToFit()
                        .frame(width: max(0, proxy.size.width - 2 * inset), height: proxy.size.width * 0.53)
                        .clipShape(RoundedRectangle(cornerRadius: VPRadius.tag, style: .continuous))
                        .accessibilityHidden(true)
                    Spacer(minLength: 0)
                }
                // Leave the top corner clear for rank and scheduled-episode
                // badges supplied by the surrounding card.
                Label(ArtworkFallbackStyle.metadata(for: type, year: year),
                      systemImage: ArtworkFallbackStyle.accentSymbol(for: type))
                    .font(.system(size: 10, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.68)
                    .foregroundStyle(.white.opacity(0.86))
                Text(title)
                    .font(.system(size: min(25, max(14, proxy.size.width * 0.14)), weight: .semibold))
                    .lineLimit(still == nil ? 3 : 2)
                    .minimumScaleFactor(0.74)
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.leading)
            }
            .padding(inset)
        }
    }
}

struct CinematicStateCard<Content: View>: View {
    var accent: Color = .accentColor
    var artworkName: String? = nil
    var minHeight: CGFloat = 220
    @ViewBuilder let content: () -> Content

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            RoundedRectangle(cornerRadius: VPRadius.surface, style: .continuous)
                .fill(.regularMaterial)

            if let artworkName {
                VPStudioBundledArtwork.image(named: artworkName)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .frame(height: minHeight, alignment: .center)
                    .opacity(0.28)
                    .clipped()
                    .allowsHitTesting(false)
            }

            Circle()
                .fill(accent.opacity(0.18))
                .frame(width: 220, height: 220)
                .blur(radius: 18)
                .offset(x: 70, y: 50)

            LinearGradient(
                colors: [.black.opacity(0.06), .black.opacity(0.34)],
                startPoint: .top,
                endPoint: .bottom
            )

            RoundedRectangle(cornerRadius: VPRadius.surface, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            .white.opacity(0.30),
                            accent.opacity(0.18),
                            .white.opacity(0.08),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )

            content()
                .padding(24)
        }
        .frame(maxWidth: .infinity)
        .frame(minHeight: minHeight)
        .clipShape(RoundedRectangle(cornerRadius: VPRadius.surface, style: .continuous))
        .glassShadow()
    }
}

// MARK: - Design Tokens

/// The signature neon red/pink gradient used throughout the cinematic UI.
extension LinearGradient {
    /// Aliased to the canonical `VPColor.accentGradient` — single source of truth, identical value.
    static var vpAccent: LinearGradient { VPColor.accentGradient }
}

extension Color {
    /// Aliased to the canonical accent tokens (identical RGB) so there is one source of truth.
    /// Specular strokes in this file now use VPColor.specularBright/specularDim to match
    /// glassSurface() neighbors. The dual glass shadow pair (glassShadow()) is intentionally
    /// kept as-is: it has no VPElevation equivalent and unifying it is a separate visual pass.
    static var vpRed: Color { VPColor.accent }
    static var vpRedLight: Color { VPColor.accentLight }
}

// MARK: - Paste Button

/// A clipboard paste button for use next to SecureField / TextField inputs.
struct PasteFieldButton: View {
    let onPaste: (String) -> Void

    var body: some View {
        Button {
            #if os(macOS)
            if let string = NSPasteboard.general.string(forType: .string) {
                onPaste(string.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            #else
            if let string = UIPasteboard.general.string {
                onPaste(string.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            #endif
        } label: {
            Image(systemName: "doc.on.clipboard")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Paste from Clipboard")
        .accessibilityHint("Pastes the current clipboard text into this field.")
        #if os(visionOS)
        .hoverEffect(.highlight)
        #endif
    }
}

// MARK: - Reusable Glass View Extensions

extension View {
    /// Standard glass morphism specular stroke overlay.
    func glassStroke(cornerRadius: CGFloat = VPRadius.control, lineWidth: CGFloat = 1) -> some View {
        self.overlay {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [VPColor.specularBright, VPColor.specularDim],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: lineWidth
                )
        }
    }

    /// Standard dual-layer glass shadow.
    func glassShadow() -> some View {
        self
            .shadow(color: .black.opacity(0.07), radius: 24, y: 0)
            .shadow(color: .black.opacity(0.13), radius: 8, y: 4)
    }

    /// Combined glass card treatment (material background + stroke + shadow).
    func glassCard(cornerRadius: CGFloat = VPRadius.control, material: Material = .ultraThinMaterial) -> some View {
        self
            .background(material, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .glassStroke(cornerRadius: cornerRadius)
            .glassShadow()
    }
}
