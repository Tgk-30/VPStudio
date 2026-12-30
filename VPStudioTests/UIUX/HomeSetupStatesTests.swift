import SwiftUI
import Testing
import UIKit
@testable import VPStudio

#if os(visionOS)
/// What Home shows in its three set-up states, mounted on an isolated store with stand-in services:
/// nothing configured, a debrid account without a catalogue, and a catalogue configured. Replaces
/// the two source checks in DiscoverInitialLoadPolicyTests (setupSurfaceKeepsActionsFocusedWithoutFakePreviewTiles
/// and catalogSetupOpensMetadataWithoutLeavingHomeOrDismissingTheNotice), which kept the UI lane from
/// moving the catalogue card. No request leaves the process.
@MainActor
@Suite("Home set-up states", .serialized)
struct HomeSetupStatesTests {
    /// The UI lane's candidate-64 card title (FirstRunSetupCard.title), spelled out so this file also
    /// type-checks against a build from before it landed.
    private static let firstRunTitle = "Set up VPStudio"

    private struct Catalog: MetadataProvider {
        var capabilities: MetadataProviderCapabilities {
            var result = MetadataProviderCapabilities.conservative
            result.discoverySemantics = .live
            return result
        }
        private static func page(_ type: MediaType) -> MetadataSearchResult {
            let items = (1...4).map { index in
                MediaPreview(id: "\(type.rawValue)-tmdb-\(8_100 + index)", type: type, title: "Setup State \(index)", year: 2025,
                             posterPath: "/setup-state-\(index).jpg", backdropPath: "/setup-state-backdrop-\(index).jpg",
                             tmdbId: 8_100 + index)
            }
            return MetadataSearchResult(items: items, page: 1, totalPages: 1, totalResults: items.count)
        }
        func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult { Self.page(.movie) }
        func search(query: String, type: MediaType?, page: Int, year: Int?, language: String?) async throws
            -> MetadataSearchResult { Self.page(.movie) }
        func getDetail(id: String, type: MediaType) async throws -> MediaItem { MediaItem(id: id, type: type, title: id) }
        func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult { Self.page(type) }
        func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult { Self.page(type) }
        func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult { Self.page(type) }
        func searchPersonCredits(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult { Self.page(.movie) }
        func getGenres(type: MediaType) async throws -> [Genre] { [] }
        func getSeasons(tmdbId: Int) async throws -> [Season] { [] }
        func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] { [] }
        func getSeasons(id: String, type: MediaType) async throws -> [Season] { [] }
        func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] { [] }
        func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds { ExternalIds(imdbId: nil, tvdbId: nil) }
    }

    @MainActor private struct Mounted {
        let host: SwiftUIViewDiagnosticHost.LiveHost
        let state: AppState
        let model: DiscoverViewModel
        func elements() -> [NSObject] {
            var all = SwiftUIViewDiagnosticHost.elements(host.rootView)
            var presented = host.rootView.window?.rootViewController?.presentedViewController
            while let controller = presented {
                if controller.isViewLoaded { all += SwiftUIViewDiagnosticHost.elements(controller.view) }
                presented = controller.presentedViewController
            }
            return all
        }
        func button(_ label: String) -> NSObject? {
            elements().first { $0.accessibilityLabel == label && $0.accessibilityTraits.contains(.button)
                && !$0.accessibilityTraits.contains(.notEnabled) }
        }
        func shown() -> [String] { host.accessibleText() + host.presentedText() }
        func pages() -> Int {
            var controller: UIViewController? = host.rootView.window?.rootViewController
            while let current = controller {
                if let navigation = current as? UINavigationController { return navigation.viewControllers.count }
                controller = current.children.first
            }
            return 0
        }
    }

    private func home(debrid: Bool, catalogue: Bool, continueWatching: Bool = false) async throws -> Mounted {
        let database = try DatabaseManager(inMemoryNamed: "home-setup-\(UUID().uuidString)")
        try await database.migrate()
        let state = IsolatedAppState.make(database: database)
        state.selectedTab = .discover
        if debrid {
            try await database.saveDebridConfig(DebridConfig(id: "home-setup-debrid", serviceType: .realDebrid,
                apiTokenRef: "", isActive: true, priority: 0, createdAt: Date(), updatedAt: Date()))
        }
        if catalogue { try await state.settingsManager.setString(key: SettingsKeys.tmdbApiKey, value: "fixture-not-a-key") }
        if continueWatching {
            try await database.saveMediaItem(MediaItem(id: "tt8100009", type: .movie, title: "Setup State Resume", year: 2025,
                posterPath: nil, backdropPath: nil, overview: nil, genres: [], imdbRating: nil, runtime: 100, status: nil,
                tmdbId: nil, lastFetched: Date()))
            try await database.saveWatchHistory(WatchHistory(id: "home-setup-history", mediaId: "tt8100009",
                title: "Setup State Resume", progress: 900, duration: 6_000, watchedAt: Date(), isCompleted: false))
        }
        let model = DiscoverViewModel(database: database, metadataConfigurationServiceFactory: { _ in Catalog() },
                                      metadataSession: NoNetworkHarness.session())
        await model.load(configuration: catalogue ? MetadataProviderConfiguration(tmdbApiKey: "fixture-not-a-key")
                                                   : MetadataProviderConfiguration())
        if continueWatching { await model.loadContinueWatching() }
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            NavigationStack { DiscoverView(viewModel: model) }
                .environment(state)
                .environment(\.secureArtworkRequestPool, NoNetworkHarness.artworkPool())
                .environment(\.artworkDemandSuspended, true),
            width: 1_280, height: 1_400)
        return Mounted(host: host, state: state, model: model)
    }

    /// Nothing configured: one card naming what the app needs, with its three actions, and none of
    /// the catalogue's controls or cards.
    @Test func withNothingConfiguredHomeIsTheSetUpCard() async throws {
        let refusedBefore = TestNetworkGuard.refusedHosts.count
        let home = try await home(debrid: false, catalogue: false)
        defer { home.host.close() }
        let shown = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(6)) { home.shown().contains(Self.firstRunTitle) }
        let text = home.shown()
        try #require(shown, "no set-up card: \(text)")
        for label in ["Start Setup", "Connect Catalog", "Watch Downloads"] {
            #expect(home.button(label) != nil, "\(label) missing: \(text)")
        }
        for label in ["Movies", "TV Shows", "Customize Home"] {
            #expect(home.button(label) == nil, "\(label) shown with no catalogue: \(text)")
        }
        #expect(!text.contains(MetadataSetupCopy.title), "the catalogue card shows as well: \(text)")
        #expect(TestNetworkGuard.refusedHosts.count == refusedBefore, "no request may leave the test process")
    }

    /// A debrid account and no catalogue: the catalogue card, not the set-up card, with Connect
    /// Metadata and Watch Downloads and no other way out (no "Go to Library", no "Open Downloads"),
    /// and no catalogue controls. Connect Metadata opens the metadata sheet over Home: no page is
    /// pushed, the tab stays Home, and after Done the card is still there. Watch Downloads opens
    /// Downloads on its Watch list. Saving a catalogue key (the app's key-changed notice) turns Home
    /// into the catalogue.
    @Test func withADebridAccountButNoCatalogueHomeOffersTheCatalogueCard() async throws {
        let refusedBefore = TestNetworkGuard.refusedHosts.count
        let home = try await home(debrid: true, catalogue: false)
        defer { home.host.close() }
        let shown = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(6)) { home.shown().contains(MetadataSetupCopy.title) }
        let text = home.shown()
        try #require(shown, "no catalogue card: \(text)")
        #expect(!text.contains(Self.firstRunTitle), "the set-up card shows with a debrid account: \(text)")
        #expect(home.button("Connect Catalog") != nil && home.button("Watch Downloads") != nil, "\(text)")
        #expect(!text.contains { $0.contains("Go to Library") || $0.contains("Open Downloads") }, "\(text)")
        #expect(home.button("Movies") == nil && home.button("Customize Home") == nil, "\(text)")

        let pagesBefore = home.pages()
        try #require(home.button("Connect Catalog")?.accessibilityActivate() == true)
        let sheet = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) {
            home.host.presentedText().contains { $0.contains("Movie & TV Metadata") }
        }
        let sheetText = home.shown()
        #expect(sheet, "Connect Metadata did not open the metadata sheet: \(sheetText)")
        #expect(home.state.selectedTab == .discover && home.pages() == pagesBefore,
                "Connect Metadata left Home: tab \(home.state.selectedTab), pages \(pagesBefore) → \(home.pages())")
        try #require(home.button("Done")?.accessibilityActivate() == true, "no Done on the sheet: \(sheetText)")
        let closed = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) {
            home.host.rootView.window?.rootViewController?.presentedViewController == nil
        }
        #expect(closed, "the sheet did not close")
        #expect(home.shown().contains(MetadataSetupCopy.title), "closing the sheet dismissed the card: \(home.shown())")

        try #require(home.button("Watch Downloads")?.accessibilityActivate() == true)
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { home.state.selectedTab == .downloads },
                "Watch Downloads did not open Downloads: tab \(home.state.selectedTab)")
        #expect(home.state.downloadsBrowseWorkspace.selectedTab == .watch, "Downloads did not open on Watch")

        home.state.selectedTab = .discover
        try await home.state.settingsManager.setString(key: SettingsKeys.tmdbApiKey, value: "fixture-not-a-key")
        NotificationCenter.default.post(name: .metadataApiKeyDidChange, object: nil)
        let catalogue = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(6)) {
            !home.shown().contains(MetadataSetupCopy.title) && home.button("Movies") != nil
        }
        #expect(catalogue, "saving a catalogue key did not turn Home into the catalogue: \(home.shown())")
        #expect(TestNetworkGuard.refusedHosts.count == refusedBefore, "no request may leave the test process")
    }

    /// With something to continue, the catalogue card comes after the Continue Watching shelf.
    @Test func theCatalogueCardComesAfterContinueWatching() async throws {
        let home = try await home(debrid: true, catalogue: false, continueWatching: true)
        defer { home.host.close() }
        func frame(_ match: (String) -> Bool) -> CGRect? {
            home.elements().first { match($0.accessibilityLabel ?? "") }?.accessibilityFrame
        }
        let both = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(6)) {
            frame { $0.hasPrefix("Continue Watching") } != nil && frame { $0.contains(MetadataSetupCopy.title) } != nil
        }
        let text = home.shown()
        try #require(both, "Home did not show both the shelf and the card (continue \(home.model.continueWatching.count)): \(text)")
        let shelf = try #require(frame { $0.hasPrefix("Continue Watching") })
        let card = try #require(frame { $0.contains(MetadataSetupCopy.title) })
        #expect(card.minY > shelf.minY, "the catalogue card at \(card.minY) is above Continue Watching at \(shelf.minY)")
    }

    /// The privacy mode can't be read, and then turns out to be Offline: the line on Home follows.
    @Test(.timeLimit(.minutes(1))) func homeSaysThatThePrivacySettingCannotBeRead() async throws {
        let saved = NetworkModeState.shared.known
        defer { NetworkModeState.shared.known = saved }
        let home = try await home(debrid: true, catalogue: true)
        defer { home.host.close() }
        func says(_ words: String) async -> Bool {
            await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(6)) { home.shown().contains { $0.contains(words) } }
        }
        try #require(await says("Setup State 1"), "\(home.shown())")
        let steps: [(NetworkMode?, String, String)] = [(nil, "privacy setting can’t be read", "Offline mode"),
                                                       (.offline, "Offline mode", "can’t be read")]
        for (mode, words, other) in steps {
            NetworkModeState.shared.known = mode
            NotificationCenter.default.post(name: .networkModeDidChange, object: nil)
            #expect(await says(words), "\(home.shown())")
            #expect(!home.shown().contains { $0.contains(other) }, "\(home.shown())")
        }
    }

    /// A catalogue configured: the catalogue's controls and rows, and neither set-up card.
    @Test func withACatalogueHomeShowsTheCatalogue() async throws {
        let refusedBefore = TestNetworkGuard.refusedHosts.count
        let home = try await home(debrid: true, catalogue: true)
        defer { home.host.close() }
        let shown = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(6)) {
            home.button("Movies") != nil && home.button("TV Shows") != nil
        }
        let text = home.shown()
        try #require(shown, "no catalogue controls: \(text)")
        #expect(!text.contains(Self.firstRunTitle) && !text.contains(MetadataSetupCopy.title), "a set-up card with a catalogue: \(text)")
        #expect(text.contains { $0.contains("Setup State 1") }, "no catalogue titles: \(text)")
        #expect(TestNetworkGuard.refusedHosts.count == refusedBefore, "no request may leave the test process")
    }
}
#endif
