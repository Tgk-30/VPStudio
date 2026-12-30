import CoreGraphics
import Foundation
import Testing
import os
#if canImport(UIKit)
import SwiftUI
import UIKit
#endif
@testable import VPStudio

@Suite("MediaCardView Poster Loading")
struct MediaCardViewPosterLoadingTests {
    @Test func noPosterURLDoesNotShowLoadingIndicator() {
        let preview = MediaPreview(
            id: "movie-1",
            type: .movie,
            title: "No Poster",
            year: 2024,
            posterPath: nil,
            imdbRating: nil,
            tmdbId: nil
        )

        #expect(MediaCardView.shouldShowPosterLoadingIndicator(for: preview) == false)
    }

    @Test func posterURLKeepsDesignedFallbackWithoutLoadingIndicator() {
        let preview = MediaPreview(
            id: "movie-1",
            type: .movie,
            title: "Has Poster",
            year: 2024,
            posterPath: "/poster.jpg",
            imdbRating: nil,
            tmdbId: 1
        )

        #expect(MediaCardView.shouldShowPosterLoadingIndicator(for: preview) == false)
    }

    @Test func fullyAnimatedInteractionKeepsCustomHoverChromeOnVisionOS() {
        #expect(MediaCardView.InteractionMode.fullyAnimated.allowsCustomHoverChrome(onVisionOS: true) == true)
    }

    @Test func systemHoverOnlyDisablesCustomHoverChromeOnVisionOS() {
        #expect(MediaCardView.InteractionMode.systemHoverOnly.allowsCustomHoverChrome(onVisionOS: true) == false)
    }

    @Test func systemHoverOnlyStillAllowsLegacyHoverChromeOffVisionOS() {
        #expect(MediaCardView.InteractionMode.systemHoverOnly.allowsCustomHoverChrome(onVisionOS: false) == true)
    }

    #if os(visionOS)
    @MainActor @Test func posterModesKeepTheSameRestingFootprint() throws {
        let item = MediaPreview(id: "quiet", type: .movie, title: "Quiet Harbor")
        func footprint(_ mode: MediaCardView.InteractionMode) throws -> CGSize {
            let poster = MediaCardView(item: item, interactionMode: mode, posterWidth: 166)
            let renderer = ImageRenderer(content: poster.fixedSize())
            renderer.scale = 1
            let image = try #require(renderer.cgImage)
            return CGSize(width: image.width, height: image.height)
        }
        let standard = try footprint(.systemHoverOnly)
        // A 166-point poster and its caption's two-point inset on each side.
        #expect(standard.width == 170)
        #expect(standard.height >= 249)
        #expect(try footprint(.fullyAnimated) == standard)
    }

    /// The white glow belongs to the card's own hover chrome, which visionOS leaves off by
    /// default: a resting card there has its soft edge and nothing else, and a card that
    /// asks for the chrome still has both. Counted on the mounted card's layers.
    @MainActor @Test func aCardCarriesTheHoverGlowOnlyWhenItCanShowIt() async throws {
        let item = MediaPreview(id: "quiet", type: .movie, title: "Quiet Harbor")
        func shadows(_ mode: MediaCardView.InteractionMode, expecting count: Int) async throws -> [CGFloat] {
            let host = SwiftUIViewDiagnosticHost.LiveHost(
                MediaCardView(item: item, interactionMode: mode, posterWidth: 166)
                    .environment(\.secureArtworkRequestPool, NoNetworkHarness.artworkPool()),
                width: 400, height: 500)
            defer { host.close() }
            func walk(_ layer: CALayer) -> [CGFloat] {
                (layer.shadowOpacity > 0 ? [layer.shadowRadius] : []) + (layer.sublayers ?? []).flatMap(walk)
            }
            _ = await SwiftUIViewDiagnosticHost.waitUntil { walk(host.rootView.layer).count == count }
            try await Task.sleep(for: .milliseconds(150))
            return walk(host.rootView.layer).sorted()
        }
        let standard = try await shadows(.systemHoverOnly, expecting: 1)
        let animated = try await shadows(.fullyAnimated, expecting: 2)
        #expect(standard.count == 1, "shadow radii on a resting card: \(standard)")
        #expect(animated.count == 2, "shadow radii with the card's own chrome: \(animated)")
    }
    #endif

    @Test func systemHoverDoesNotMountTheCustomPosterMaterial() throws {
        let repoRoot = TestSourceTree.url(#filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: repoRoot.appending(path: "VPStudio/Views/Components/MediaCardView.swift"),
                                encoding: .utf8)
        let cardStart = try #require(source.range(of: "private func posterCard("))
        let cardEnd = try #require(source.range(of: "private var resumeCard"))
        let card = source[cardStart.lowerBound..<cardEnd.lowerBound]
        let material = try #require(card.range(of: ".fill(.ultraThinMaterial)"))
        #expect(card[..<material.lowerBound].contains("if hoverChromeEnabled {"))
    }

    @Test func cachedLastFrameFileURLsBypassNetworkArtworkLoading() throws {
        // Resolve the repo root from this file's location — the test process's
        // working directory is not the repo root under `xcodebuild test`.
        let repoRoot = TestSourceTree.url(#filePath)
            .deletingLastPathComponent() // Views
            .deletingLastPathComponent() // VPStudioTests
            .deletingLastPathComponent() // repo root
        let sourceURL = repoRoot
            .appendingPathComponent("VPStudio/Views/Components/MediaCardView.swift")
        let source = try String(contentsOf: sourceURL, encoding: .utf8)

        #expect(source.contains("LocalFrameArtworkImage("))
        #expect(source.contains("FrameCaptureService.storedFrame(from: reference.path)"))
        // The local last-frame path decodes off the main actor via a cached async loader. The old
        // synchronous `UIImage(contentsOfFile:)` / `NSImage(contentsOf:)` in the view-building path
        // (a seconds-long stall while browsing Continue Watching) must be gone.
        #expect(!source.contains("UIImage(contentsOfFile:"))
        #expect(!source.contains("NSImage(contentsOf:"))
        #expect(source.contains("Task.detached"))
        #expect(source.contains("LocalFrameArtworkCache.resolvedImage(for: request)"))
        #expect(source.contains("loaded.frame == frame"))
        #expect(source.contains("LocalFrameArtworkImage(frame: frame"))
        #expect(source.contains("loading: { portraitFallback(mayFetch: false) }"))
        #expect(source.range(of: #"\bAsyncImage\s*\("#, options: .regularExpression) == nil)
    }

    @MainActor
    @Test func aHostedPlayerSuspendsOnlyTheCoveredBrowsersArtworkTasks() throws {
        let root = TestSourceTree.url(#filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let app = try String(contentsOf: root.appending(path: "VPStudio/App/VPStudioApp.swift"), encoding: .utf8)
        let window = try #require(app.range(of: "private struct BrowserPlaybackWindow"))
        let browser = try #require(app.range(of: "ContentView(isCoveredByHostedPlayer: showsPlayer)", range: window.upperBound..<app.endIndex))
        let player = try #require(app.range(of: "if let request = playback.request", range: browser.upperBound..<app.endIndex))
        let wiring = ".environment(\\.artworkDemandSuspended, showsPlayer)"
        #expect(app[browser.lowerBound..<player.lowerBound].contains(wiring))
        #expect(app.components(separatedBy: wiring).count == 2)

        let glass = try String(contentsOf: root.appending(path: "VPStudio/Views/Components/GlassCard.swift"), encoding: .utf8)
        let cards = try String(contentsOf: root.appending(path: "VPStudio/Views/Components/MediaCardView.swift"), encoding: .utf8)
        #expect(glass.contains(".artworkTask(id: identity)"))
        #expect(cards.contains(".artworkTask(id: identity)") && cards.contains(".artworkTask(id: frame)"))

        let cache = SecureArtworkMemoryCache()
        let artwork = SecureArtworkPresentation()
        let identity = SecureArtworkPresentation.Identity(url: artworkURL("return-cover"),
            maximumPixelSize: 512, generation: cache.generation)
        #expect(artwork.paint(for: identity, cache: cache, alternateSizes: []).followUp == .load)
        let image = SecureArtworkImagePolicy.image(from: try image(width: 32, height: 48))
        artwork.publish(.success(image), for: identity)
        let retained = artwork.paint(for: identity, cache: cache, alternateSizes: [])
        #expect(retained.phase.image != nil && retained.followUp == .none)
    }

    @Test func continueWatchingSchedulesTheDelayedCoverOnlyInItsNoFrameFallback() throws {
        let root = TestSourceTree.url(#filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let card = try String(contentsOf: root.appending(path: "VPStudio/Views/Components/MediaCardView.swift"), encoding: .utf8)
        #expect(card.contains("loading: { portraitFallback(mayFetch: false) }"))
        #expect(card.contains("fallback: { delayedPortraitFallback(landscape: identity, mayFetchImmediately: mayFetchPortrait) }"))
        let start = try #require(card.range(of: "private func delayedPortraitFallback("))
        let end = try #require(card.range(of: "private func portraitFallback(", range: start.upperBound..<card.endIndex))
        let body = card[start.lowerBound..<end.lowerBound]
        #expect(body.contains(".artworkTask(id: id)"))
        #expect(body.contains("!Task.isCancelled, cache.generation == id.landscape.generation"))
        #expect(body.contains("plan.cachedLandscape(in: cache) == nil"))
        let home = try String(contentsOf: root.appending(path: "VPStudio/Views/Windows/Discover/DiscoverView.swift"), encoding: .utf8)
        #expect(home.contains("if discoverViewport != nil || cardPresentation == .continueWatching {\n            button.limitArtworkDemandToScrollViewport()"))
    }

    @MainActor
    @Test func decodedArtworkSizeStaysWithItsSuccessfulPaintAndIdentity() throws {
        let cache = SecureArtworkMemoryCache()
        let emptyCache = SecureArtworkMemoryCache()
        let artwork = SecureArtworkPresentation()
        let url = artworkURL("paint-shape")
        let first = SecureArtworkPresentation.Identity(url: url, maximumPixelSize: 512, generation: cache.generation)
        let bitmap = try image(width: 32, height: 48)
        let expectedSize = CGSize(width: 32, height: 48)
        artwork.publish(.failure(URLError(.timedOut)), for: first)
        cache.store(bitmap, for: url, maximumPixelSize: 768)
        let warmed = artwork.paint(for: first, cache: cache, alternateSizes: [768])
        #expect(warmed.followUp == .retain && warmed.recoveredImage)
        #expect(warmed.pixelSize == expectedSize)
        artwork.retainPaintedPhase(warmed.phase, for: first, pixelSize: warmed.pixelSize)

        let retained = artwork.paint(for: first, cache: emptyCache, alternateSizes: [])
        #expect(retained.followUp == .none && retained.pixelSize == expectedSize)
        let next = SecureArtworkPresentation.Identity(url: url, maximumPixelSize: 512, generation: first.generation + 1)
        let pending = artwork.paint(for: next, cache: cache, alternateSizes: [768])
        #expect(pending.phase.image == nil && pending.pixelSize == nil && pending.followUp == .load)

        let landscape = try image(width: 48, height: 24)
        let landscapeSize = CGSize(width: 48, height: 24)
        artwork.publish(.success(SecureArtworkImagePolicy.image(from: landscape)), for: next, pixelSize: landscapeSize)
        #expect(artwork.paint(for: next, cache: emptyCache, alternateSizes: []).pixelSize == landscapeSize)
        #expect(artwork.paint(for: first, cache: emptyCache, alternateSizes: []).pixelSize == nil)
    }

    @Test func landscapePlanKeepsExactStillAheadOfBackdropAndReusesThePortraitBudget() throws {
        let still = artworkURL("still")
        let backdrop = artworkURL("backdrop")
        let poster = artworkURL("poster")
        let cache = SecureArtworkMemoryCache()
        let cover = try image(width: 12, height: 18)
        let landscape = try image(width: 32, height: 18)
        let episode = try image(width: 48, height: 27)
        let plan = ContinueWatchingArtworkPlan(still: still, backdrop: backdrop, poster: poster)

        cache.store(cover, for: poster, maximumPixelSize: MediaCardPresentation.poster.maximumPixelSize)
        #expect(plan.cachedLandscape(in: cache) == nil)
        #expect(plan.cachedPoster(in: cache) === cover)
        cache.store(landscape, for: backdrop, maximumPixelSize: MediaCardPresentation.continueWatching.maximumPixelSize)
        #expect(plan.cachedLandscape(in: cache) === landscape)
        cache.store(episode, for: still, maximumPixelSize: MediaCardPresentation.continueWatching.maximumPixelSize)
        #expect(plan.cachedLandscape(in: cache) === episode)
    }

    @Test func landscapePlanIgnoresDisallowedAndDuplicateWork() {
        let still = artworkURL("still")
        let duplicate = ContinueWatchingArtworkPlan(still: still, backdrop: still, poster: still)
        #expect(duplicate.landscapeURLs == [still])
        #expect(duplicate.posterURL == nil)
        let disallowed = ContinueWatchingArtworkPlan(
            still: URL(string: "https://127.0.0.1/private.jpg"),
            backdrop: URL(string: "https://user@image.tmdb.org/private.jpg"),
            poster: URL(fileURLWithPath: "/tmp/private.jpg")
        )
        #expect(disallowed.landscapeURLs.isEmpty)
        #expect(disallowed.posterURL == nil)
    }

    @Test func aWarmLargeBackdropAvoidsASecondRequestAfterTheExactStillFails() async throws {
        let still = artworkURL("held-missing-still")
        let backdrop = artworkURL("large-warm-backdrop")
        let cache = SecureArtworkMemoryCache()
        let warm = try image(width: 1_536, height: 864)
        let unexpectedDownload = try image(width: 768, height: 432)
        cache.store(warm, for: backdrop, maximumPixelSize: 1_536)
        let attempts = OSAllocatedUnfairLock(initialState: [URL]())
        let pool = SecureArtworkRequestPool(cache: cache) { request in
            attempts.withLock { $0.append(request.url) }
            if request.url == still { throw ArtworkFixtureError.missingStill }
            return unexpectedDownload
        }
        let plan = ContinueWatchingArtworkPlan(still: still, backdrop: backdrop, poster: nil)
        #expect(plan.cachedLandscape(in: cache) === warm)
        let result = try await plan.resolveLandscape(using: pool, generation: cache.generation)
        #expect(result === warm)
        #expect(attempts.withLock { $0 } == [still])
    }

    @Test func landscapeReuseDoesNotUpscaleThePortraitBudgetOrCrossImageIdentities() throws {
        let still = artworkURL("sized-still")
        let backdrop = artworkURL("sized-backdrop")
        let unrelated = artworkURL("unrelated")
        let cache = SecureArtworkMemoryCache()
        let low = try image(width: 512, height: 288)
        let wide = try image(width: 1_024, height: 576)
        let plan = ContinueWatchingArtworkPlan(still: still, backdrop: backdrop, poster: nil)
        cache.store(low, for: still, maximumPixelSize: 512)
        cache.store(wide, for: unrelated, maximumPixelSize: 1_024)
        #expect(plan.cachedLandscape(in: cache) == nil)
        cache.store(wide, for: backdrop, maximumPixelSize: 1_024)
        #expect(plan.cachedLandscape(in: cache) === wide)
        let exact = try image(width: 1_536, height: 864)
        cache.store(exact, for: still, maximumPixelSize: 1_536)
        #expect(plan.cachedLandscape(in: cache) === exact)
    }

    @Test func alternateThumbnailReuseCannotEscapeItsCacheGeneration() async throws {
        let still = artworkURL("retired-still")
        let cache = SecureArtworkMemoryCache()
        let staleGeneration = cache.generation
        let pool = SecureArtworkRequestPool(cache: cache) { _ in
            Issue.record("A cached or retired request must not start a transfer.")
            throw URLError(.cannotLoadFromNetwork)
        }
        await pool.removeAll()
        let current = try image(width: 1_024, height: 576)
        cache.store(current, for: still, maximumPixelSize: 1_024)
        let plan = ContinueWatchingArtworkPlan(still: still, backdrop: nil, poster: nil)
        await #expect(throws: CancellationError.self) {
            try await plan.resolveLandscape(using: pool, generation: staleGeneration)
        }
        #expect(try await plan.resolveLandscape(using: pool, generation: cache.generation) === current)
    }

    @MainActor
    @Test func aKnownShelfMissCanBorrowOnlyItsOwnWarmDetailPoster() throws {
        let cache = SecureArtworkMemoryCache()
        let preview = try #require(URL(string: "https://image.tmdb.org/t/p/w342/Edition.jpg"))
        let detail = artworkURL("Edition")
        let plan = ContinueWatchingArtworkPlan(still: nil, backdrop: nil, poster: preview)
        let presentation = SecureArtworkPresentation()
        let identity = SecureArtworkPresentation.Identity(url: preview, maximumPixelSize: 512, generation: cache.generation)
        func paint() -> SecureArtworkPresentation.Paint {
            presentation.paint(for: identity, cache: cache, alternateSizes: ArtworkDecodeReuse.fittedPortraitAlternates,
                               reuseDetailPoster: true)
        }

        cache.rememberMissing(preview, ifGeneration: identity.generation)
        presentation.publish(.failure(URLError(.fileDoesNotExist)), for: identity)
        let portrait = try image(width: 96, height: 144)
        cache.store(portrait, for: artworkURL("Other"), maximumPixelSize: 512)
        cache.store(portrait, for: detail, maximumPixelSize: 180)
        cache.store(try image(width: 144, height: 96), for: detail, maximumPixelSize: 512)
        #expect(paint().phase.image == nil && plan.cachedPoster(in: cache) == nil)

        cache.store(portrait, for: detail, maximumPixelSize: 512)
        let borrowed = paint()
        #expect(borrowed.phase.image != nil && borrowed.followUp == .borrowedPoster)
        #expect(plan.cachedPoster(in: cache) === portrait)
        #expect(cache.image(for: preview, maximumPixelSize: 512) == nil)
        #expect(presentation.paint(for: identity, cache: cache, alternateSizes: []).phase.image == nil)
        let banner = SecureArtworkPresentation.Identity(url: preview, maximumPixelSize: 1_024, generation: cache.generation)
        #expect(presentation.paint(for: banner, cache: cache, alternateSizes: [], reuseDetailPoster: true).phase.image == nil)

        let exact = try image(width: 128, height: 192)
        cache.store(exact, for: preview, maximumPixelSize: 768)
        #expect(plan.cachedPoster(in: cache) === exact)
        #expect(paint().followUp == .retain)
        #expect(paint().pixelSize == CGSize(width: 128, height: 192))
        cache.removeAll()
        #expect(plan.cachedPoster(in: cache) == nil)
        cache.store(portrait, for: detail, maximumPixelSize: 512)
        #expect(paint().phase.image == nil)
    }

    @Test func detailPosterReuseRejectsNoncanonicalOrPrivateVariants() throws {
        let cache = SecureArtworkMemoryCache()
        cache.store(try image(width: 96, height: 144), for: artworkURL("Edition"), maximumPixelSize: 512)
        for path in [
            "http://image.tmdb.org/t/p/w342/Edition.jpg",
            "https://m.media-amazon.com/t/p/w342/Edition.jpg",
            "https://name@image.tmdb.org/t/p/w342/Edition.jpg",
            "https://image.tmdb.org:443/t/p/w342/Edition.jpg",
            "https://image.tmdb.org/t/p/w342/Edition.jpg?variant=1",
            "https://image.tmdb.org/t/p/w342/Edition.jpg#fragment",
            "https://image.tmdb.org/t/p/w342/sub/Edition.jpg",
            "https://image.tmdb.org/t/p/w342/%45dition.jpg",
            "https://image.tmdb.org/t/p/original/Edition.jpg"
        ] {
            let url = try #require(URL(string: path))
            #expect(ArtworkDecodeReuse.detailPoster(for: url, in: cache, generation: cache.generation) == nil)
        }
    }

    #if canImport(UIKit)
    @MainActor
    @Test func theFirstSuspendedShelfAndResumeRenderUseTheDetailPosterUntilExactArtArrives() throws {
        let id = UUID().uuidString
        let item = MediaPreview(id: id, type: .movie, title: "High Water", year: 2025, posterPath: "/\(id).jpg")
        let preview = try #require(item.posterURL)
        let movie = MediaItem(id: id, type: item.type, title: item.title, year: item.year, posterPath: item.posterPath)
        let detailURL = try #require(movie.posterURL)
        #expect(preview != detailURL)
        let cache = SecureArtworkMemoryCache.shared
        let detail = try image(width: 96, height: 144, filling: CGColor(red: 0, green: 0, blue: 0.8, alpha: 1))
        cache.store(detail, for: detailURL, maximumPixelSize: 512)
        let poster = MediaCardView(item: item, posterWidth: 170)
        let resume = MediaCardView(item: item, progressPercent: 0.4, presentation: .continueWatching, remainingSeconds: 720)
        for exact in [false, true] {
            if exact {
                let green = try image(width: 96, height: 144, filling: CGColor(red: 0, green: 0.8, blue: 0, alpha: 1))
                cache.store(green, for: preview, maximumPixelSize: 512)
            }
            let label = exact ? "shelf" : "detail"
            let card = try renderArtwork(poster, named: "\(label)-in-grid")
            let tile = try renderArtwork(resume, named: "\(label)-in-resume")
            #expect(isFixtureColor(try pixel(in: card, x: 85, y: 127), green: exact))
            #expect(isFixtureColor(try pixel(in: tile, x: 160, y: 90), green: exact))
        }
    }

    @MainActor
    @Test func aMissingCoverBelongsToTheCatalogIDNotTheTranslatedCaption() throws {
        func art(_ id: String, _ title: String, _ type: MediaType, _ label: String) throws -> Data {
            let preview = MediaPreview(id: id, type: type, title: title, year: 2025)
            let card = try renderArtwork(MediaCardView(item: preview, posterWidth: 170), named: label)
            // Compare only the print. Captions, shadows and rounded corners are outside the crop.
            let crop = try #require(card.cropping(to: CGRect(x: 12, y: 12, width: 146, height: 230)))
            return try #require(UIImage(cgImage: crop).pngData())
        }
        for type in MediaType.allCases {
            let first = try art("other", "Harbor Passage at Dawn", type, "\(type)-original")
            let translated = try art("other", "Le port à l’aube", type, "\(type)-localized")
            let remake = try art("visible", "Harbor Passage at Dawn", type, "\(type)-remake")
            #expect(first == translated)
            #expect(first != remake)
        }
    }

    @MainActor
    @Test(arguments: ["backdrop", "still", "poster"])
    func retainedLargeArtworkPaintsInsteadOfAnEmptyTile(kind: String) throws {
        let id = UUID().uuidString
        let still = artworkURL("fixture-still-\(id)")
        let backdrop = artworkURL("fixture-backdrop-\(id)")
        let poster = artworkURL("fixture-poster-\(id)")
        let cache = SecureArtworkMemoryCache.shared
        let color = kind == "still" ? CGColor(red: 0, green: 0.8, blue: 0, alpha: 1)
            : CGColor(red: 0, green: 0, blue: 0.8, alpha: 1)
        let chosen = kind == "still" ? still : kind == "poster" ? poster : backdrop
        let decodeSize = kind == "poster" ? 1_024 : 1_536
        let fixture = try image(width: kind == "poster" ? 682 : 1_536,
                                height: kind == "poster" ? 1_024 : 864, filling: color)
        cache.store(fixture, for: chosen, maximumPixelSize: decodeSize)
        try #require(cache.image(for: chosen, maximumPixelSize: decodeSize) === fixture)
        let preview = MediaPreview(id: id, type: .series, title: "Harbor at Noon", year: 2024,
            posterPath: kind == "poster" ? poster.absoluteString : nil,
            backdropPath: kind == "poster" ? nil : backdrop.absoluteString, imdbRating: nil,
            tmdbId: nil, episodeId: "s2e3", seasonNumber: 2, episodeNumber: 3, episodeTitle: "The Ferry")
        var episodePreview = preview
        episodePreview.episodeStillPath = still.absoluteString
        let card = MediaCardView(item: episodePreview, progressPercent: 0.4, presentation: .continueWatching, remainingSeconds: 720)
        let tile = try renderArtwork(card, named: "continue-\(kind)")
        let tilePixel = try pixel(in: tile, x: 160, y: 88)
        #expect(isFixtureColor(tilePixel, green: kind == "still"))
        if kind != "poster" {
            let slot = EpisodeLandscapeArtwork(episodeStillURL: still, seriesBackdropURL: backdrop) { Color.red }
                .frame(width: 320, height: 180)
            let episode = try renderArtwork(slot, named: "episode-\(kind)")
            #expect(isFixtureColor(try pixel(in: episode, x: 160, y: 88), green: kind == "still"))
        }
    }

    @MainActor
    @Test(arguments: [144, 256])
    func posterFieldUsesDecodedWidthInsteadOfForcingAPortrait(width: Int) throws {
        let id = UUID().uuidString
        let item = MediaPreview(id: id, type: .movie, title: "The Crossing", posterPath: "/\(id).jpg")
        let bitmap = try markedArtwork(width: width)
        let url = try #require(item.posterURL)
        SecureArtworkMemoryCache.shared.store(bitmap, for: url, maximumPixelSize: MediaCardPresentation.poster.maximumPixelSize)
        let card = MediaCardView(item: item, progressPercent: 0.4, presentation: .continueWatching)
        let home = try renderArtwork(card, named: "poster-shape-\(width)")
        #expect(home.width == 320)
        // Both probes are beyond the old fixed 106-point poster frame.
        let edge = width == 144 ? 90 : 8
        for x in [edge, home.width - 1 - edge] {
            #expect(isFixtureColor(try pixel(in: home, x: x, y: 90), green: false))
        }
        try expectBothArtworkEdges(in: home, x: 160, height: 180, description: "poster \(width)")
        if width == 256 {
            let history = ContinueWatchingArtwork(plan: .init(still: nil, backdrop: nil, poster: url),
                frame: nil, placeholder: { Color.gray }, portrait: { _ in Color.pink })
            let tile = try renderArtwork(history.frame(width: 156, height: 88), named: "history-wide-poster")
            #expect(isFixtureColor(try pixel(in: tile, x: 4, y: 44), green: false))
        }
    }

    @MainActor
    @Test(arguments: [false, true])
    func mislabeledWideArtworkKeepsBothEndsOfTheOriginalImage(square: Bool) throws {
        let original = try markedArtwork(width: square ? 144 : 90)
        let id = UUID().uuidString
        let url = artworkURL("wrong-shape-\(id)")
        let cache = SecureArtworkMemoryCache.shared
        cache.store(original, for: url, maximumPixelSize: MediaCardPresentation.continueWatching.maximumPixelSize)
        let shape = square ? "square-backdrop" : "portrait-still"
        var preview = MediaPreview(id: id, type: .series, title: "Harbor at Noon",
            backdropPath: square ? url.absoluteString : nil,
            episodeId: "s2e3", seasonNumber: 2, episodeNumber: 3, episodeTitle: "The Ferry")
        preview.episodeStillPath = square ? nil : url.absoluteString
        let card = MediaCardView(item: preview, progressPercent: 0.4, presentation: .continueWatching, remainingSeconds: 720)
        let rendered = try renderArtwork(card, named: "continue-\(shape)")
        try expectBothArtworkEdges(in: rendered, x: 160, height: 180, description: shape)
        #expect(isFixtureColor(try pixel(in: rendered, x: 160, y: 90), green: false))
    }

    @MainActor
    @Test func aMislabeledPortraitStillDoesNotHideAWarmWideBackdrop() throws {
        let id = UUID().uuidString
        let still = artworkURL("mislabeled-still-\(id)"), backdrop = artworkURL("wide-backdrop-\(id)")
        let portrait = try image(width: 96, height: 144, filling: CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        let wide = try image(width: 256, height: 144, filling: CGColor(red: 0, green: 1, blue: 0, alpha: 1))
        let cache = SecureArtworkMemoryCache.shared
        let size = MediaCardPresentation.continueWatching.maximumPixelSize
        cache.store(portrait, for: still, maximumPixelSize: size)
        cache.store(wide, for: backdrop, maximumPixelSize: size)
        var item = MediaPreview(id: id, type: .series, title: "Harbor at Noon", year: 2024,
            backdropPath: backdrop.absoluteString, episodeId: "s2e3", seasonNumber: 2, episodeNumber: 3,
            episodeTitle: "The Ferry")
        item.episodeStillPath = still.absoluteString
        let card = MediaCardView(item: item, progressPercent: 0.4, presentation: .continueWatching, remainingSeconds: 720)
        let rendered = try renderArtwork(card, named: "wide-before-fitted-portrait")
        #expect(rendered.width == 320)
        #expect(isFixtureColor(try pixel(in: rendered, x: 25, y: 90), green: true), "Backdrop fills the slot")
        #expect(isFixtureColor(try pixel(in: rendered, x: 160, y: 90), green: true), "Backdrop replaces the fitted portrait")
    }

    @MainActor
    @Test(arguments: ["portrait-still", "square-backdrop", "wide-still"])
    func episodeArtworkKeepsBothEdgesWithoutChangingTheSlot(shape: String) throws {
        let url = artworkURL("episode-shape-\(UUID().uuidString)")
        let width = shape == "portrait-still" ? 90 : (shape == "square-backdrop" ? 144 : 256)
        let bitmap = try markedArtwork(width: width)
        SecureArtworkMemoryCache.shared.store(bitmap, for: url,
            maximumPixelSize: MediaCardPresentation.continueWatching.maximumPixelSize)
        let fromBackdrop = shape == "square-backdrop"
        let artwork = EpisodeLandscapeArtwork(episodeStillURL: fromBackdrop ? nil : url,
            seriesBackdropURL: fromBackdrop ? url : nil) { Color.pink }
        let rendered = try renderArtwork(artwork.frame(width: 320, height: 180), named: "episode-\(shape)")
        #expect(rendered.width == 320 && rendered.height == 180)
        try expectBothArtworkEdges(in: rendered, x: 160, height: 180, description: shape)
        #expect(isFixtureColor(try pixel(in: rendered, x: 160, y: 90), green: false))
        #expect(isFixtureColor(try pixel(in: rendered, x: 2, y: 90), green: false) == (shape == "wide-still"))
    }

    @MainActor
    @Test(arguments: ["classic", "cinema"])
    func landscapeCardsKeepSourceEdgesThatWouldBeLostToWidescreenCrop(format: String) throws {
        let cinema = format == "cinema"
        let url = artworkURL("wide-composition-\(UUID().uuidString)")
        let width = cinema ? 344 : 192
        let source = try #require(CGContext(data: nil, width: width, height: 144, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        source.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        source.fill(CGRect(x: 0, y: 0, width: width, height: 144))
        source.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        source.fill(CGRect(x: 0, y: 0, width: cinema ? 14 : width, height: cinema ? 144 : 8))
        source.setFillColor(red: 0, green: 1, blue: 0, alpha: 1)
        source.fill(CGRect(x: cinema ? width - 14 : 0, y: cinema ? 0 : 136, width: cinema ? 14 : width,
                           height: cinema ? 144 : 8))
        let original = try #require(source.makeImage())
        let cache = SecureArtworkMemoryCache.shared
        cache.store(original, for: url, maximumPixelSize: MediaCardPresentation.continueWatching.maximumPixelSize)

        var item = MediaPreview(id: format, type: .series, title: "Harbor at Noon", year: 1989,
            episodeId: "show-s2e3", seasonNumber: 2, episodeNumber: 3, episodeTitle: "The Ferry")
        item.episodeStillPath = url.absoluteString
        let home = try renderArtwork(
            MediaCardView(item: item, progressPercent: 0.4, presentation: .continueWatching, remainingSeconds: 720),
            named: "home-\(format)")
        let episode = try renderArtwork(
            EpisodeLandscapeArtwork(episodeStillURL: url, seriesBackdropURL: nil) { Color.gray }
                .frame(width: 320, height: 180), named: "episode-\(format)")
        let history = try renderArtwork(
            ContinueWatchingArtwork(plan: .init(still: url, backdrop: nil, poster: nil), frame: nil,
                placeholder: { Color.gray }, portrait: { $0.resizable().scaledToFit() })
                .frame(width: 156, height: 88)
                .background(.black), named: "history-\(format)")
        #expect(home.width == 320 && home.height > 180)
        #expect(episode.width == 320 && episode.height == 180)
        #expect(history.width == 156 && history.height == 88)
        for (surface, bitmap, slotHeight) in [("home", home, 180), ("episode", episode, 180), ("history", history, 88)] {
            let slotWidth = bitmap.width
            let scanLength = cinema ? slotWidth : slotHeight
            let samples = try (2..<(scanLength - 2)).map { value in
                try pixel(in: bitmap, x: cinema ? value : slotWidth / 2, y: cinema ? slotHeight / 2 : value)
            }
            #expect(samples.filter { $0[0] > 200 && $0[1] < 35 && $0[2] < 35 }.count >= 2,
                "Keep the red edge on \(surface) for \(format)")
            #expect(samples.filter { $0[0] < 35 && $0[1] > 200 && $0[2] < 35 }.count >= 2,
                "Keep the green edge on \(surface) for \(format)")
            #expect(isFixtureColor(try pixel(in: bitmap, x: slotWidth / 2, y: slotHeight / 2), green: false))
        }
    }

    @MainActor
    @Test
    func featuredHeroPlacesMisfiledPortraitToTheRightOfCopy() throws {
        let url = artworkURL("featured-shape-\(UUID().uuidString)")
        SecureArtworkMemoryCache.shared.store(try markedArtwork(width: 90), for: url, maximumPixelSize: 1_536)
        let preview = MediaPreview(id: "hero", type: .movie, title: "Harbor at Noon", year: 2025,
            backdropPath: url.absoluteString)
        let hero = FeaturedHeroView(item: preview, height: 340, onPlay: {}, onShowInfo: {})
        let rendered = try renderArtwork(hero.frame(width: 960), named: "featured-portrait-backdrop")
        #expect(rendered.width == 960 && rendered.height == 340)
        try expectBothArtworkEdges(in: rendered, x: 818, height: 340, description: "featured portrait")
        #expect(isFixtureColor(try pixel(in: rendered, x: 818, y: 170), green: false))
        #expect(!isFixtureColor(try pixel(in: rendered, x: 530, y: 170), green: false))
    }

    private func markedArtwork(width: Int) throws -> CGImage {
        let bitmap = try #require(CGContext(data: nil, width: width, height: 144, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        bitmap.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        bitmap.fill(CGRect(x: 0, y: 0, width: width, height: 144))
        bitmap.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        bitmap.fill(CGRect(x: 0, y: 0, width: width, height: 16))
        bitmap.setFillColor(red: 0, green: 1, blue: 0, alpha: 1)
        bitmap.fill(CGRect(x: 0, y: 128, width: width, height: 16))
        return try #require(bitmap.makeImage())
    }

    private func expectBothArtworkEdges(in image: CGImage, x: Int, height: Int, description: String) throws {
        let samples = try stride(from: 8, through: height - 8, by: 3).map { try pixel(in: image, x: x, y: $0) }
        #expect(samples.filter { $0[0] > 200 && $0[1] < 35 && $0[2] < 35 }.count >= 2,
                "Artwork keeps the red edge in \(description)")
        #expect(samples.filter { $0[0] < 35 && $0[1] > 200 && $0[2] < 35 }.count >= 2,
                "Artwork keeps the green edge in \(description)")
    }

    @MainActor
    private func renderArtwork<Content: View>(_ content: Content, named name: String) throws -> CGImage {
        let renderer = ImageRenderer(content: content
            .environment(\.artworkDemandSuspended, true)
            .environment(\.dynamicTypeSize, .large)
            .environment(\.colorScheme, .dark))
        let rendered = try #require(renderer.uiImage)
        if let path = ProcessInfo.processInfo.environment["VPSTUDIO_RESUME_GEOMETRY_OUTPUT"] {
            try #require(rendered.pngData()).write(to: URL(fileURLWithPath: path).appendingPathComponent("\(name).png"))
        }
        return try #require(rendered.cgImage)
    }

    private func pixel(in image: CGImage, x: Int, y: Int) throws -> [UInt8] {
        let single = try #require(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
        var sample = [UInt8](repeating: 0, count: 4)
        try sample.withUnsafeMutableBytes { bytes in
            let context = try #require(CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(single, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return sample
    }

    private func isFixtureColor(_ rgba: [UInt8], green: Bool) -> Bool {
        rgba[0] < 50 && rgba[green ? 2 : 1] < 50 && rgba[green ? 1 : 2] > 120
    }
    #endif

    @Test func aQuickStillMissFallsThroughWithoutWaitingForTheBackdropGrace() async throws {
        let fixture = try FlightFixture()
        let task = fixture.start()
        defer { task.cancel(); fixture.release.finish() }
        try await fixture.waitForStill()

        #expect(fixture.started.withLock { $0.map(\.url) } == [fixture.still])
        #expect(fixture.plan.cachedPoster(in: fixture.cache) === fixture.cover)
        fixture.release.finish()
        #expect(try await task.value === fixture.landscape)
        #expect(fixture.started.withLock { $0.map(\.url) } == [fixture.still, fixture.backdrop])
        #expect(fixture.started.withLock { $0.allSatisfy { $0.maximumPixelSize == 768 } })
    }

    @Test(arguments: [false, true])
    func aColdPortraitChecksTheBackdropWithoutLosingItsFallback(backdropWorks: Bool) async throws {
        let still = artworkURL("cold-portrait"), backdrop = artworkURL("cold-landscape")
        let portrait = try image(width: 96, height: 144)
        let wide = try image(width: 256, height: 144)
        let cache = SecureArtworkMemoryCache()
        let calls = OSAllocatedUnfairLock(initialState: [URL]())
        let pool = SecureArtworkRequestPool(cache: cache) { request in
            calls.withLock { $0.append(request.url) }
            if request.url == still { return portrait }
            #expect(request.url == backdrop)
            if backdropWorks { return wide }
            throw ArtworkFixtureError.missingStill
        }
        let plan = ContinueWatchingArtworkPlan(still: still, backdrop: backdrop, poster: nil)
        let selected = try await plan.resolveLandscape(using: pool, generation: cache.generation, waitForBackdrop: {
            try await Task.sleep(for: .seconds(10))
        })
        #expect(selected === (backdropWorks ? wide : portrait))
        #expect(plan.cachedLandscape(in: cache) === (backdropWorks ? wide : portrait))
        #expect(calls.withLock { $0 } == [still, backdrop])
    }

    @Test(arguments: ["missing", "wide", "portrait"])
    @MainActor
    func aSlowStillCanShowTheWideFallbackBeforeCompleting(stillShape: String) async throws {
        let still = artworkURL("slow-still")
        let backdrop = artworkURL("fast-backdrop")
        let exact = try image(width: stillShape == "portrait" ? 24 : 64, height: 36)
        let fallback = try image(width: 80, height: 45)
        let cache = SecureArtworkMemoryCache()
        let (hold, release) = AsyncStream<Void>.makeStream()
        let (stillRequests, stillRequested) = AsyncStream<Void>.makeStream()
        let (grace, elapse) = AsyncStream<Void>.makeStream()
        defer { release.finish(); stillRequested.finish(); elapse.finish() }
        let pool = SecureArtworkRequestPool(cache: cache) { request in
            if request.url == still {
                stillRequested.yield()
                var iterator = hold.makeAsyncIterator()
                _ = await iterator.next()
                if stillShape != "missing" { return exact }
                throw ArtworkFixtureError.missingStill
            }
            #expect(request.url == backdrop)
            return fallback
        }
        let plan = ContinueWatchingArtworkPlan(still: still, backdrop: backdrop, poster: nil)
        var provisional: CGImage?
        let task = Task { @MainActor in
            #if VPSTUDIO_BACKDROP_GRACE_BASELINE
            try await plan.resolveLandscape(using: pool, generation: cache.generation)
            #else
            try await plan.resolveLandscape(using: pool, generation: cache.generation, waitForBackdrop: {
                var iterator = grace.makeAsyncIterator()
                _ = await iterator.next()
                try Task.checkCancellation()
            }, onProvisionalArtwork: { provisional = $0 })
            #endif
        }
        var started = stillRequests.makeAsyncIterator()
        _ = await started.next()
        #expect(plan.cachedLandscape(in: cache) == nil)
        elapse.finish()
        for _ in 0..<100 {
            if plan.cachedLandscape(in: cache) != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(plan.cachedLandscape(in: cache) === fallback)
        #if !VPSTUDIO_BACKDROP_GRACE_BASELINE
        for _ in 0..<40 {
            if provisional != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(provisional === fallback)
        #endif
        release.finish()
        #expect(try await task.value === (stillShape == "wide" ? exact : fallback))
    }

    #if !VPSTUDIO_BACKDROP_GRACE_BASELINE
    @Test func aFastExactStillCancelsTheDeferredBackdrop() async throws {
        let still = artworkURL("fast-exact")
        let fallback = artworkURL("unused-backdrop")
        let exact = try image(width: 64, height: 36)
        let cache = SecureArtworkMemoryCache()
        let pool = SecureArtworkRequestPool(cache: cache) { request in
            #expect(request.url == still)
            return exact
        }
        let plan = ContinueWatchingArtworkPlan(still: still, backdrop: fallback, poster: nil)
        let result = try await plan.resolveLandscape(using: pool, generation: cache.generation, waitForBackdrop: {
            try await Task.sleep(for: .seconds(30))
        }, onProvisionalArtwork: { _ in Issue.record("Fast still must not publish a fallback") })
        #expect(result === exact)
        #expect(cache.image(for: fallback, maximumPixelSize: 768) == nil)
    }
    #endif

    @Test func recyclingTheCardCancelsTheStillWithoutRequestingTheBackdrop() async throws {
        let fixture = try FlightFixture()
        let task = fixture.start()
        defer { task.cancel(); fixture.release.finish() }
        try await fixture.waitForStill()

        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        fixture.release.finish()
        #expect(fixture.started.withLock { $0.map(\.url) } == [fixture.still])
    }

    private enum ArtworkFixtureError: Error {
        case timedOut, missingStill
    }

    private struct FlightFixture: Sendable {
        let still = artworkURL("still")
        let backdrop = artworkURL("backdrop")
        let cache = SecureArtworkMemoryCache()
        let started = OSAllocatedUnfairLock(initialState: [SecureArtworkRequestPool.Request]())
        let cover: CGImage
        let landscape: CGImage
        let plan: ContinueWatchingArtworkPlan
        let pool: SecureArtworkRequestPool
        let release: AsyncStream<Void>.Continuation

        init() throws {
            let poster = artworkURL("poster")
            plan = .init(still: still, backdrop: backdrop, poster: poster)
            cover = try image(width: 12, height: 18)
            cache.store(cover, for: poster, maximumPixelSize: MediaCardPresentation.poster.maximumPixelSize)
            let landscape = try image(width: 32, height: 18)
            self.landscape = landscape
            let (stream, release) = AsyncStream<Void>.makeStream()
            self.release = release
            pool = SecureArtworkRequestPool(cache: cache) { [started, still] request in
                started.withLock { $0.append(request) }
                if request.url == still {
                    for await _ in stream {}
                    throw ArtworkFixtureError.missingStill
                }
                return landscape
            }
        }

        func start() -> Task<CGImage?, any Error> {
            let generation = cache.generation
            return Task {
                #if VPSTUDIO_BACKDROP_GRACE_BASELINE
                try await plan.resolveLandscape(using: pool, generation: generation)
                #else
                try await plan.resolveLandscape(using: pool, generation: generation, waitForBackdrop: {
                    try await Task.sleep(for: .seconds(30))
                })
                #endif
            }
        }

        func waitForStill() async throws {
            for _ in 0..<200 {
                if started.withLock({ !$0.isEmpty }) { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            throw ArtworkFixtureError.timedOut
        }
    }
}

private func artworkURL(_ name: String) -> URL {
    URL(string: "https://image.tmdb.org/t/p/w500/\(name).jpg")!
}

private func image(width: Int, height: Int, filling color: CGColor? = nil) throws -> CGImage {
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
        bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    if let color {
        context.setFillColor(color)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    }
    return try #require(context.makeImage())
}
