import CoreGraphics
import Foundation
import SwiftUI
import Testing
@testable import VPStudio

/// Live finding (candidate 34): episode cards keep the series art although
/// the rows carry stills. This mounts the real title page and serves artwork
/// through an injected pool, to prove whether the rail ever asks for the
/// still, and that a failed still falls back to the series art.
/// It proves the request is (or is not) issued; pixels on screen are a
/// separate simulator check.
private actor ArtworkRequestLog {
    private(set) var requests: [SecureArtworkRequestPool.Request] = []
    func record(_ request: SecureArtworkRequestPool.Request) { requests.append(request) }
    var urls: [URL] { requests.map(\.url) }
}

@MainActor
@Suite("Episode rail asks for its stills", .serialized)
struct EpisodeRailStillRequestTests {
    private func bitmap() throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: 64, height: 36, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0, green: 1, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 36))
        return try #require(context.makeImage())
    }

    private func mountedSeries(stillPath: String, failingStill: Bool) async throws
        -> (log: ArtworkRequestLog, host: SwiftUIViewDiagnosticHost.LiveHost, model: DetailViewModel, backdrop: String) {
        let database = try DatabaseManager(inMemoryNamed: "rail-still-\(UUID().uuidString)")
        try await database.migrate()
        let state = AppState(database: database, secretStore: TestSecretStore())
        try await state.settingsManager.setString(key: SettingsKeys.tmdbApiKey, value: "fixture-not-a-key")
        let backdrop = "/rail-backdrop-\(UUID().uuidString.lowercased()).jpg"
        let catalog = StubMetadataProvider()
        await catalog.setDetailResult(MediaItem(id: "series-tmdb-777", type: .series, title: "Rail Fixture", year: 2022,
                                                backdropPath: backdrop, tmdbId: 777))
        await catalog.setSeasonsResult([Season(id: 1, seasonNumber: 1, name: "Season 1", overview: nil, posterPath: nil,
                                               episodeCount: 2, airDate: nil)])
        await catalog.setEpisodesResult([
            Episode(id: "777-s1e1", mediaId: "series-tmdb-777", seasonNumber: 1, episodeNumber: 1, title: "One",
                    overview: nil, airDate: nil, stillPath: stillPath, runtime: 28),
            Episode(id: "777-s1e2", mediaId: "series-tmdb-777", seasonNumber: 1, episodeNumber: 2, title: "Two",
                    overview: nil, airDate: nil, stillPath: nil, runtime: 28),
        ])
        let image = try bitmap()
        let log = ArtworkRequestLog()
        let pool = SecureArtworkRequestPool(cache: .shared, load: { request in
            await log.record(request)
            if failingStill, request.url.path.hasSuffix(stillPath) { throw URLError(.badServerResponse) }
            return image
        })
        let model = DetailViewModel(appState: state, metadataConfigurationProviderFactory: { _ in catalog },
                                    indexerManager: StubIndexerManager(), debridManager: StubDebridManager(),
                                    downloadManager: StubDownloadManager())
        let preview = MediaPreview(id: "series-tmdb-777", type: .series, title: "Rail Fixture", tmdbId: 777)
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            DetailView(preview: preview, initialAction: .none, initialViewModel: model)
        }
        .environment(state)
        .environment(\.secureArtworkRequestPool, pool), width: 1_200, height: 1_400)
        return (log, host, model, backdrop)
    }

    @Test func theRailAsksForEachVisibleEpisodesStill() async throws {
        let still = "/rail-still-\(UUID().uuidString.lowercased()).jpg"
        let mounted = try await mountedSeries(stillPath: still, failingStill: false)
        defer { mounted.host.close(); mounted.model.cancelInFlightWork() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) {
            mounted.host.accessibleText().contains { $0.contains("One") }
        }, "\(mounted.host.accessibleText())")
        var asked = false
        for _ in 0..<50 where !asked {
            asked = await mounted.log.urls.contains { $0.path.hasSuffix(still) }
            if !asked { try await Task.sleep(for: .milliseconds(100)) }
        }
        let paths = await mounted.log.urls.map(\.path)
        #expect(asked, "requests: \(paths)")
    }

    @Test func aFailedStillFallsBackToTheSeriesArt() async throws {
        let still = "/rail-still-\(UUID().uuidString.lowercased()).jpg"
        let mounted = try await mountedSeries(stillPath: still, failingStill: true)
        defer { mounted.host.close(); mounted.model.cancelInFlightWork() }
        // The rail falls back by requesting the series backdrop at the card's
        // size, or by painting it straight from the cache when the page header
        // already decoded it larger (no request then). Either way the backdrop
        // must be available to the card once its still has failed.
        let railSize = MediaCardPresentation.continueWatching.maximumPixelSize
        let backdropURL = try #require(MediaArtworkURLPolicy.url(for: mounted.backdrop, legacyTMDBSizePath: "w1280"))
        func backdropReadyForTheCard() -> Bool {
            let cache = SecureArtworkMemoryCache.shared
            return cache.image(for: backdropURL, maximumPixelSize: railSize,
                               alternateSizes: ArtworkDecodeReuse.landscapeAlternates, ifGeneration: cache.generation) != nil
        }
        var askedBackdropAfterStill = false
        for _ in 0..<60 where !askedBackdropAfterStill {
            // The rail's own fallback, at the card's size, not the page hero's request.
            let railSize = MediaCardPresentation.continueWatching.maximumPixelSize
            let requests = await mounted.log.requests
            if let stillIndex = requests.firstIndex(where: { $0.url.path.hasSuffix(still) }) {
                askedBackdropAfterStill = requests[stillIndex...].contains {
                    $0.url.path.hasSuffix(mounted.backdrop) && $0.maximumPixelSize == railSize
                }
            }
            if !askedBackdropAfterStill, await mounted.log.urls.contains(where: { $0.path.hasSuffix(still) }),
               backdropReadyForTheCard() {
                askedBackdropAfterStill = true
            }
            if !askedBackdropAfterStill { try await Task.sleep(for: .milliseconds(100)) }
        }
        let paths = await mounted.log.urls.map(\.path)
        #expect(askedBackdropAfterStill, "requests: \(paths)")
    }
}
