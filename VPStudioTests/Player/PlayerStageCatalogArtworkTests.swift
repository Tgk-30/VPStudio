import SwiftUI
import Testing
@testable import VPStudio

@MainActor
@Suite("Opening artwork")
struct PlayerStageCatalogArtworkTests {
    private let still = "https://image.tmdb.org/t/p/w500/stage-current-episode.jpg"
    private let backdrop = "https://image.tmdb.org/t/p/w1280/stage-series.jpg"
    private let poster = "https://image.tmdb.org/t/p/w500/stage-poster.jpg"
    private let episodeID = "show-s2e3"

    @Test func stageOnlyAcceptsArtworkForTheCurrentEpisode() {
        let current = stage(episode: episode(still), activeID: episodeID)
        #expect(current.sources.still?.absoluteString == still)
        #expect(current.sources.backdrop?.absoluteString == backdrop)
        #expect(current.sources.poster?.absoluteString == poster)
        let replaced = stage(episode: episode(still), activeID: "show-s2e4")
        #expect(replaced.sources.still == nil && replaced.sources.backdrop?.absoluteString == backdrop)
        #expect(stage(episode: episode(still), activeID: nil).sources.still == nil)
    }

    @Test func downloadsUseSavedArtworkAndRestrictedSessionsNeverOfferCatalogReads() {
        let offline = stage(scope: .downloadsOnly, episode: episode(still), activeID: episodeID, requestsEnabled: true)
        #expect(offline.readsSavedPublicArtworkOnly && offline.requestsEnabled)
        #expect(offline.sources.still?.absoluteString == still)
        let disabled = stage(episode: episode(still), activeID: episodeID)
        #expect(!disabled.requestsEnabled)
        for scope in [PlaybackSessionScope.serverHistory, .cloudTransfer] {
            let restricted = stage(scope: scope, episode: episode(still), activeID: episodeID, requestsEnabled: true)
            #expect(!restricted.requestsEnabled)
            #expect(restricted.sources.still == nil && restricted.sources.backdrop == nil && restricted.sources.poster == nil)
        }
    }

    @Test func unsupportedArtworkAddressesDoNotReplaceTheBundledBackdrop() {
        let art = PlayerStageCatalogArtwork(scope: .standard, episode: episode("file:///private-cover.jpg"), episodeID: episodeID,
            posterPath: "//m.media-amazon.com/images/M/poster.jpg", backdropPath: "javascript:alert(1)",
            requestsEnabled: false, usesAppleEnvironmentChrome: false, animatesChanges: false)
        #expect(art.sources.still == nil && art.sources.backdrop == nil && art.sources.poster == nil)
    }

    #if os(visionOS)
    @Test func onlyAFullSizeMatchingShelfPortraitCanBridgeAnOpening() throws {
        let cache = SecureArtworkMemoryCache()
        let preview = try #require(URL(string: "https://image.tmdb.org/t/p/w342/stage-poster.jpg"))
        let cover = try image(120, 180, rgb: [0.1, 0.8, 0.2])
        let art = stage(episode: nil, activeID: nil)
        cache.store(cover, for: preview, maximumPixelSize: 180)
        #expect(art.cachedShelfPoster(in: cache) == nil)
        cache.store(try image(320, 180, rgb: [1, 0, 0]), for: preview, maximumPixelSize: 512)
        #expect(art.cachedShelfPoster(in: cache) == nil)
        cache.store(cover, for: preview, maximumPixelSize: 512)
        #expect(art.cachedShelfPoster(in: cache) === cover)
        #expect(stage(scope: .downloadsOnly, episode: nil, activeID: nil).cachedShelfPoster(in: cache) === cover)
        #expect(stage(scope: .serverHistory, episode: nil, activeID: nil).cachedShelfPoster(in: cache) == nil)
        #expect(stage(scope: .cloudTransfer, episode: nil, activeID: nil).cachedShelfPoster(in: cache) == nil)
        for path in [poster + "?variant=2", poster + "#alternate", "/different.jpg",
                     "https://m.media-amazon.com/t/p/w500/stage-poster.jpg"] {
            let other = PlayerStageCatalogArtwork(scope: .standard, episode: nil, episodeID: nil, posterPath: path,
                backdropPath: nil, requestsEnabled: false, usesAppleEnvironmentChrome: false, animatesChanges: false)
            #expect(other.cachedShelfPoster(in: cache) == nil)
        }
        cache.removeAll()
        #expect(art.cachedShelfPoster(in: cache) == nil)
    }

    @Test func openingRetainsTheShelfCoverUntilTheRealPortraitOrStillArrives() throws {
        let key = UUID().uuidString
        let path = "/\(key).jpg"
        let preview = try #require(MediaPreview(id: key, type: .series, title: "Harbor", posterPath: path).posterURL)
        let art = PlayerStageCatalogArtwork(scope: .standard, episode: episode("/\(key)-still.jpg"), episodeID: episodeID,
            posterPath: path, backdropPath: nil, requestsEnabled: false, usesAppleEnvironmentChrome: false, animatesChanges: false)
        let portrait = try #require(art.sources.poster)
        let still = try #require(art.sources.still)
        let cache = SecureArtworkMemoryCache.shared
        func check(_ name: String, channel: Int, wide: Bool) throws {
            let view = art.frame(width: 640, height: 360).clipped().environment(\.artworkDemandSuspended, true)
            let output = try #require(ImageRenderer(content: view).uiImage)
            let bitmap = try #require(output.cgImage)
            let center = try pixel(bitmap, x: 320, y: 64)
            #expect(center[channel] > 55)
            #expect(center[(channel + 1) % 3] < center[channel] / 2)
            let edge = try pixel(bitmap, x: 60, y: 64)
            #expect((edge[channel] > 55) == wide)
            if let folder = ProcessInfo.processInfo.environment["VPSTUDIO_PLAYER_OPENING_ARTWORK_RENDER"] {
                try #require(output.pngData()).write(to: URL(fileURLWithPath: folder).appendingPathComponent("bridge-\(name).png"))
            }
        }
        cache.store(try image(180, 270, rgb: [0, 0.8, 0]), for: preview, maximumPixelSize: 512)
        try check("preview", channel: 1, wide: false)
        #expect(cache.image(for: portrait, maximumPixelSize: 512) == nil)
        cache.store(try image(260, 390, rgb: [0, 0, 0.8]), for: portrait, maximumPixelSize: 512)
        try check("poster", channel: 2, wide: false)
        cache.store(try image(640, 360, rgb: [0.8, 0, 0]), for: still, maximumPixelSize: 768)
        try check("still", channel: 0, wide: true)
    }

    @Test(arguments: ["episode", "stale", "poster", "offline", "restricted"], [false, true])
    func openingSurfaceRendersTheCorrectArtworkWithoutOpeningMedia(example: String, largest: Bool) throws {
        let cache = SecureArtworkMemoryCache.shared
        let stillURL = try #require(URL(string: still))
        let backdropURL = try #require(URL(string: backdrop))
        let missingBackdropURL = try #require(URL(string: "https://image.tmdb.org/t/p/w1280/stage-missing-series.jpg"))
        let posterURL = try #require(URL(string: poster))
        let landscapeSize = MediaCardPresentation.continueWatching.maximumPixelSize
        cache.store(try image(640, 360, rgb: [0.92, 0.25, 0.19]), for: stillURL, maximumPixelSize: landscapeSize)
        cache.store(try image(640, 360, rgb: [0.18, 0.28, 0.93]), for: backdropURL, maximumPixelSize: landscapeSize)
        cache.store(try image(200, 300, rgb: [0.13, 0.82, 0.30]), for: posterURL,
            maximumPixelSize: MediaCardPresentation.poster.maximumPixelSize)
        if example == "poster" {
            // A syntactically valid but failed banner lets the actual
            // portrait paint right away, without a placeholder box.
            cache.rememberMissing(missingBackdropURL, ifGeneration: cache.generation)
        }
        let scope: PlaybackSessionScope = example == "offline" ? .downloadsOnly : example == "restricted" ? .serverHistory : .standard
        let art = stage(scope: scope, episode: episode(still),
            activeID: example == "stale" || example == "poster" ? "show-s2e4" : episodeID,
            backdropOverride: example == "poster" ? missingBackdropURL.absoluteString : nil)
        let width: CGFloat = largest ? 480 : 640
        let noop: () -> Void = { Issue.record("Artwork rendering must not start, retry, or cancel playback") }
        let frame = ZStack {
            Color(red: 0.045, green: 0.065, blue: 0.08)
            art
            PlayerStartupStateOverlayView(playbackState: .preparing,
                title: "Opening video", message: "Preparing this stream for Apple's player…",
                hasPlayedOnce: false, hasNextStream: false, onRetry: noop, onTryNextStream: noop, onClose: noop)
        }
        .frame(width: width, height: 360)
        .clipped()
        .environment(\.colorScheme, .dark)
        .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
        let renderer = ImageRenderer(content: frame)
        let render = try #require(renderer.uiImage)
        #expect(render.size == CGSize(width: width, height: 360))
        let cg = try #require(render.cgImage)
        let top = try pixel(cg, x: cg.width / 2, y: 48)
        switch example {
        case "episode", "offline":
            #expect(top[0] > 2 * Int(top[2]) && top[0] > 55)
        case "stale":
            #expect(top[2] > 2 * Int(top[0]) && top[2] > 55)
        case "poster":
            #expect(top[1] > 2 * Int(top[0]) && top[1] > 55)
            let edge = try pixel(cg, x: 18, y: 48)
            #expect(edge[1] < 40)
        default:
            #expect(top.allSatisfy { $0 < 40 })
        }
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_PLAYER_OPENING_ARTWORK_RENDER"] {
            try #require(render.pngData()).write(to: URL(fileURLWithPath: output)
                .appendingPathComponent("\(example)-\(largest ? "largest" : "standard").png"))
        }
    }

    private func image(_ width: Int, _ height: Int, rgb: [CGFloat]) throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: rgb[0], green: rgb[1], blue: rgb[2], alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        // A second saturated edge makes cropping and wrong image selection
        // apparent when inspecting the rendered fixture.
        context.setFillColor(red: rgb[0] * 0.48, green: rgb[1] * 0.48, blue: rgb[2] * 0.48, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height / 10))
        return try #require(context.makeImage())
    }

    private func pixel(_ image: CGImage, x: Int, y: Int) throws -> [Int] {
        let context = try #require(CGContext(data: nil, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        let index = (y * image.width + x) * 4
        return (0..<3).map { Int(bytes[index + $0]) }
    }
    #endif

    private func episode(_ path: String) -> PlayerEpisodeDetails {
        .init(Episode(id: episodeID, mediaId: "show", seasonNumber: 2, episodeNumber: 3, stillPath: path))
    }

    private func stage(scope: PlaybackSessionScope = .standard, episode: PlayerEpisodeDetails?,
                       activeID: String?, requestsEnabled: Bool = false, backdropOverride: String? = nil) -> PlayerStageCatalogArtwork {
        .init(scope: scope, episode: episode, episodeID: activeID, posterPath: poster, backdropPath: backdropOverride ?? backdrop,
            requestsEnabled: requestsEnabled, usesAppleEnvironmentChrome: false, animatesChanges: false)
    }
}
