import CoreGraphics
import Observation
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

/// Live finding (candidate 35): after Back or a tab return, Home sat 28 pt too
/// high. Home now has no row drawn outside its layout frame (the leading banner
/// is the column's first row), so a restore that aligns a row to the top lines
/// it up as a fresh open does. This mounts the real Home with a stub catalog and
/// injected artwork, and compares the Home controls' position on a fresh mount
/// and after remounting the same model (what a tab return does).
/// What it cannot show: whether this host replays the app's exact restore; the
/// live check measures that.
private struct TrendingCatalog: MetadataProvider {
    /// Live discovery shows the catalog rows (trending, popular…); the default, conservative
    /// capabilities hide them, which is what the other tests here have always used.
    var live = false
    var capabilities: MetadataProviderCapabilities {
        var result = MetadataProviderCapabilities.conservative
        if live { result.discoverySemantics = .live }
        return result
    }
    private func page(_ type: MediaType) -> MetadataSearchResult {
        let items = (1...6).map { index in
            MediaPreview(id: "\(type.rawValue)-tmdb-\(9_000 + index)", type: type, title: "Fixture \(index)",
                         year: 2026, posterPath: "/home-top-poster-\(index).jpg",
                         backdropPath: "/home-top-backdrop-\(index).jpg", tmdbId: 9_000 + index)
        }
        return MetadataSearchResult(items: items, page: 1, totalPages: 1, totalResults: items.count)
    }
    func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult { self.page(.movie) }
    func search(query: String, type: MediaType?, page: Int, year: Int?, language: String?) async throws
        -> MetadataSearchResult { self.page(.movie) }
    func getDetail(id: String, type: MediaType) async throws -> MediaItem { MediaItem(id: id, type: type, title: id) }
    func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult {
        self.page(type)
    }
    func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult {
        self.page(type)
    }
    func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult { self.page(type) }
    func searchPersonCredits(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
        self.page(.movie)
    }
    func getGenres(type: MediaType) async throws -> [Genre] { [] }
    func getSeasons(tmdbId: Int) async throws -> [Season] { [] }
    func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] { [] }
    func getSeasons(id: String, type: MediaType) async throws -> [Season] { [] }
    func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] { [] }
    func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds { ExternalIds(imdbId: nil, tvdbId: nil) }
}

@MainActor @Observable
private final class Mounting { var shown = true }

private struct HomeHarness: View {
    let mounting: Mounting
    let model: DiscoverViewModel
    var body: some View {
        if mounting.shown {
            NavigationStack { DiscoverView(viewModel: model) }
        } else {
            Color.clear
        }
    }
}

@MainActor
@Suite("Home top edge, mounted", .serialized)
struct HomeTopEdgeMountedTests {
    private func controlTop(_ host: SwiftUIViewDiagnosticHost.LiveHost) -> CGFloat? {
        // The Home actions on the banner (identifiers aren't exposed to this
        // walk; labels are).
        SwiftUIViewDiagnosticHost.elements(host.rootView).first {
            $0.accessibilityLabel == "Customize Home" || $0.accessibilityLabel == "Movies"
        }?.accessibilityFrame.minY
    }

    private func image() throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: 64, height: 36, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.3, blue: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 36))
        return try #require(context.makeImage())
    }

    @Test func homeReturnsToTheSamePlaceAsAFreshOpen() async throws {
        let database = try DatabaseManager(inMemoryNamed: "home-top-\(UUID().uuidString)")
        try await database.migrate()
        let state = AppState(database: database, secretStore: TestSecretStore())
        // Home re-reads the saved configuration when it appears; without a key
        // it shows the setup card instead of the banner.
        try await state.settingsManager.setString(key: SettingsKeys.tmdbApiKey, value: "fixture-not-a-key")
        let refusedBefore = TestNetworkGuard.refusedHosts.count
        // The services shelf builds its own TMDB client: keep it on the harness.
        let model = DiscoverViewModel(metadataConfigurationServiceFactory: { _ in TrendingCatalog() },
                                      metadataSession: NoNetworkHarness.session())
        await model.load(configuration: MetadataProviderConfiguration(tmdbApiKey: "fixture-not-a-key"))
        try #require(!model.featuredBackdrops.isEmpty, "fixture produced no Featured lineup")
        let bitmap = try image()
        let pool = SecureArtworkRequestPool(cache: .shared, load: { _ in bitmap })
        let mounting = Mounting()
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            HomeHarness(mounting: mounting, model: model)
                .environment(state)
                .environment(\.secureArtworkRequestPool, pool),
            width: 1_280, height: 720)
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { controlTop(host) != nil },
                     "\(host.accessibleText())")
        let fresh = try #require(controlTop(host))

        mounting.shown = false
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { controlTop(host) == nil })
        mounting.shown = true
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { controlTop(host) != nil })
        // Give the retained viewport its restore pass.
        try await Task.sleep(for: .milliseconds(600))
        let returned = try #require(controlTop(host))
        #expect(abs(returned - fresh) < 1, "fresh \(fresh), after return \(returned)")
        #expect(fresh >= 0, "the Home controls sit inside the window: \(fresh)")
        #expect(TestNetworkGuard.refusedHosts.count == refusedBefore, "no request may leave the test process")
    }

    /// Owner item 2 on the mounted Home (stub catalog, injected artwork, isolated store): there is
    /// no "Home" title, as a header or in the navigation bar; the Featured lineup and rotation
    /// controls are compact (at most a 64 pt row each, not page-wide), the rotation control is a
    /// toggle (Pause Rotation and Start Rotation swap when pressed), and the banner's own buttons are sized
    /// to their content rather than spanning the banner.
    @Test func homeHasNoTitleAndItsBannerControlsAreCompact() async throws {
        let database = try DatabaseManager(inMemoryNamed: "home-title-\(UUID().uuidString)")
        try await database.migrate()
        let state = IsolatedAppState.make(database: database)
        try await state.settingsManager.setString(key: SettingsKeys.tmdbApiKey, value: "fixture-not-a-key")
        let refusedBefore = TestNetworkGuard.refusedHosts.count
        let model = DiscoverViewModel(metadataConfigurationServiceFactory: { _ in TrendingCatalog() },
                                      metadataSession: NoNetworkHarness.session())
        await model.load(configuration: MetadataProviderConfiguration(tmdbApiKey: "fixture-not-a-key"))
        try #require(!model.featuredBackdrops.isEmpty, "fixture produced no Featured lineup")
        let bitmap = try image()
        let pool = SecureArtworkRequestPool(cache: .shared, load: { _ in bitmap })
        let width: CGFloat = 1_280
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            HomeHarness(mounting: Mounting(), model: model).environment(state).environment(\.secureArtworkRequestPool, pool),
            width: width, height: 720)
        defer { host.close() }
        func element(_ label: String) -> NSObject? {
            SwiftUIViewDiagnosticHost.elements(host.rootView).first {
                $0.accessibilityLabel == label && $0.accessibilityTraits.contains(.button)
            }
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) {
            element("Featured lineup") != nil && (element("Pause Rotation") != nil || element("Start Rotation") != nil)
        }, "no Featured controls: \(host.accessibleText())")

        let elements = SwiftUIViewDiagnosticHost.elements(host.rootView)
        #expect(!elements.contains { $0.accessibilityLabel == "Home" && $0.accessibilityTraits.contains(.header) },
                "Home has a title header")
        var controller: UIViewController? = host.rootView.window?.rootViewController
        var titles: [String] = []
        while let current = controller {
            if let navigation = current as? UINavigationController {
                titles += navigation.viewControllers.compactMap { $0.navigationItem.title }
            }
            controller = current.children.first
        }
        #expect(!titles.contains("Home"), "navigation titles: \(titles)")

        let rotating = element("Pause Rotation") != nil
        let rotation = rotating ? "Pause Rotation" : "Start Rotation"
        for label in ["Featured lineup", rotation] {
            let frame = try #require(element(label)).accessibilityFrame
            #expect(frame.height <= 64 && frame.width <= 320, "\(label) is \(frame.size)")
        }
        for label in ["Play", "More Info"] {
            let button = elements.first {
                ($0.accessibilityLabel ?? "").hasPrefix(label) && $0.accessibilityTraits.contains(.button)
            }
            if let frame = button?.accessibilityFrame {
                #expect(frame.width < width / 3, "\(label) spans \(frame.width) of \(width) pt")
            } else {
                Issue.record("no \(label) button on the banner: \(host.accessibleText())")
            }
        }
        try #require(element(rotation)?.accessibilityActivate() == true)
        let other = rotating ? "Start Rotation" : "Pause Rotation"
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(3)) { element(other) != nil },
                "\(rotation) did not toggle to \(other): \(host.accessibleText())")
        #expect(TestNetworkGuard.refusedHosts.count == refusedBefore, "no request may leave the test process")
    }

    /// Owner item 2: Continue Watching comes after the Featured lineup. With one title part
    /// watched, the mounted Home draws the Continue Watching shelf below the banner's
    /// controls (the window is tall enough that both are laid out at once).
    @Test func continueWatchingIsDrawnBelowTheFeaturedBanner() async throws {
        let database = try DatabaseManager(inMemoryNamed: "home-order-\(UUID().uuidString)")
        try await database.migrate()
        let state = IsolatedAppState.make(database: database)
        try await state.settingsManager.setString(key: SettingsKeys.tmdbApiKey, value: "fixture-not-a-key")
        try await database.saveMediaItem(MediaItem(id: "tt0000001", type: .movie, title: "Harbor Lights", year: 2024,
            // No artwork address: Continue Watching loads its card art outside the injected pool, and
            // candidate 61 refused a request to image.tmdb.org for these paths.
            posterPath: nil, backdropPath: nil, overview: nil, genres: [],
            imdbRating: nil, runtime: 100, status: nil, tmdbId: 9_101, lastFetched: Date()))
        try await database.saveWatchHistory(WatchHistory(id: "tt0000001-history", mediaId: "tt0000001", episodeId: nil,
            title: "Harbor Lights", progress: 1_200, duration: 6_000, quality: nil, debridService: nil, streamURL: nil,
            watchedAt: Date(), isCompleted: false))
        let refusedBefore = TestNetworkGuard.refusedHosts.count
        let model = DiscoverViewModel(database: database, metadataConfigurationServiceFactory: { _ in TrendingCatalog() },
                                      metadataSession: NoNetworkHarness.session())
        await model.load(configuration: MetadataProviderConfiguration(tmdbApiKey: "fixture-not-a-key"))
        await model.loadContinueWatching()
        try #require(!model.featuredBackdrops.isEmpty && model.continueWatching.count == 1,
                     "fixture: \(model.featuredBackdrops.count) featured, \(model.continueWatching.count) to continue")
        let bitmap = try image()
        let pool = SecureArtworkRequestPool(cache: .shared, load: { _ in bitmap })
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            HomeHarness(mounting: Mounting(), model: model).environment(state).environment(\.secureArtworkRequestPool, pool),
            width: 1_280, height: 2_400)
        defer { host.close() }
        func frame(_ match: (String) -> Bool) -> CGRect? {
            SwiftUIViewDiagnosticHost.elements(host.rootView).first { match($0.accessibilityLabel ?? "") }?.accessibilityFrame
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(6)) {
            frame { $0 == "Featured lineup" } != nil && frame { $0.hasPrefix("Continue Watching") } != nil
        }, "Home did not show both: \(host.accessibleText())")
        let banner = try #require(frame { $0 == "Featured lineup" })
        let shelf = try #require(frame { $0.hasPrefix("Continue Watching") })
        #expect(shelf.minY > banner.maxY, "Continue Watching at \(shelf.minY) is not below the banner's controls at \(banner.maxY)")
        #expect(TestNetworkGuard.refusedHosts.count == refusedBefore, "no request may leave the test process")
    }

    /// Matrix row D04: a catalog row's "See All" on the mounted Home asks the app to open that
    /// row's full collection (it sets the collection selection the app's navigation follows).
    /// The catalog needs live discovery for Home to show catalog rows at all.
    @Test func aCatalogRowsSeeAllOpensItsFullList() async throws {
        let database = try DatabaseManager(inMemoryNamed: "home-see-all-\(UUID().uuidString)")
        try await database.migrate()
        let state = IsolatedAppState.make(database: database)
        try await state.settingsManager.setString(key: SettingsKeys.tmdbApiKey, value: "fixture-not-a-key")
        let refusedBefore = TestNetworkGuard.refusedHosts.count
        let model = DiscoverViewModel(metadataConfigurationServiceFactory: { _ in TrendingCatalog(live: true) },
                                      metadataSession: NoNetworkHarness.session())
        await model.load(configuration: MetadataProviderConfiguration(tmdbApiKey: "fixture-not-a-key"))
        let bitmap = try image()
        let pool = SecureArtworkRequestPool(cache: .shared, load: { _ in bitmap })
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            HomeHarness(mounting: Mounting(), model: model).environment(state).environment(\.secureArtworkRequestPool, pool),
            width: 1_280, height: 4_000)
        defer { host.close() }
        func seeAll() -> NSObject? {
            SwiftUIViewDiagnosticHost.elements(host.rootView).first {
                ($0.accessibilityLabel ?? "").hasPrefix("See all ") && $0.accessibilityTraits.contains(.button)
                    && !$0.accessibilityTraits.contains(.notEnabled)
            }
        }
        let rows = "semantics \(model.discoverySemantics), trending \(model.trendingMovies.count)/\(model.trendingShows.count), "
            + "popular \(model.popularMovies.count), top rated \(model.topRatedMovies.count), "
            + "now playing \(model.nowPlayingMovies.count), upcoming \(model.upcomingMovies.count)"
        let found = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(6)) { seeAll() != nil }
        try #require(found, "no See All on Home (\(rows)): \(host.accessibleText())")
        let button = try #require(seeAll())
        let row = String((button.accessibilityLabel ?? "").dropFirst("See all ".count))
        #expect(state.discoverCollectionSelection == nil)
        try #require(button.accessibilityActivate())
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(3)) { state.discoverCollectionSelection != nil },
                "See all \(row) asked for no collection (\(rows)); Home then showed: \(host.accessibleText())")
        #expect(TestNetworkGuard.refusedHosts.count == refusedBefore, "no request may leave the test process")
    }

    @Test func theLeadingBannerIsTheColumnsFirstRow() {
        #expect(DiscoverLayoutPolicy.topAnchorIsOverlay(bannerLeads: true))
        #expect(!DiscoverLayoutPolicy.topAnchorIsOverlay(bannerLeads: false))
    }
}
