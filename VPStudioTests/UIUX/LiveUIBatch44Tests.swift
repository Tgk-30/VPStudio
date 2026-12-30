import CoreGraphics
import Foundation
import SwiftUI
import Testing
import os
@testable import VPStudio

@MainActor
private func isolatedState() async throws -> AppState {
    let database = try DatabaseManager(inMemoryNamed: "batch44-\(UUID().uuidString)")
    try await database.migrate()
    return AppState(database: database, secretStore: TestSecretStore(),
                    indexerManager: IndexerManager(database: database, indexers: [], hasInitialized: true))
}

/// D4: a cut synopsis offers More, which expands it in place, and Less folds it.
@MainActor
@Suite("Title page synopsis More")
struct SynopsisMoreTests {
    private let long = String(repeating: "A long synopsis sentence that keeps going across the page. ", count: 12)

    @Test func aCutSynopsisExpandsAndFolds() async throws {
        let host = SwiftUIViewDiagnosticHost.LiveHost(DetailSynopsis(text: long, lineLimit: 3).frame(width: 420),
                                                      width: 480, height: 900)
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains("More") },
                     "\(host.accessibleText())")
        #expect(host.activate("More"))
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains("Less") }, "\(host.accessibleText())")
        #expect(host.activate("Less"))
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains("More") })
    }

    @Test func aShortSynopsisHasNoControl() async throws {
        let host = SwiftUIViewDiagnosticHost.LiveHost(DetailSynopsis(text: "Short.", lineLimit: 3).frame(width: 420),
                                                      width: 480, height: 400)
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains("Short.") })
        try await Task.sleep(for: .milliseconds(300))
        #expect(!host.accessibleText().contains("More"), "\(host.accessibleText())")
        // Accessibility sizes show the whole synopsis, so there is nothing to expand.
        let ax = SwiftUIViewDiagnosticHost.LiveHost(DetailSynopsis(text: long, lineLimit: nil).frame(width: 420),
                                                    width: 480, height: 2_400)
        defer { ax.close() }
        try await Task.sleep(for: .milliseconds(300))
        #expect(!ax.accessibleText().contains("More"))
    }
}

/// D6: genres sit in the facts line, in the banner's order (year · genres · runtime).
@MainActor
@Suite("Title page genres in the facts")
struct FactsGenreTests {
    @Test func genresFollowTheYearAndPrecedeTheRuntime() async throws {
        let item = MediaItem(id: "movie-tmdb-4401", type: .movie, title: "Fixture", year: 2024, posterPath: nil,
                             backdropPath: nil, overview: nil, genres: ["Drama", "Science Fiction", "Adventure"],
                             imdbRating: nil, runtime: 151, status: nil, tmdbId: 4_401, lastFetched: nil)
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            DetailFactsRow(mediaType: .movie, item: item, seasons: [], contentRating: nil) { EmptyView() },
            width: 1_000, height: 300)
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains("2h 31m") },
                     "\(host.accessibleText())")
        let text = host.accessibleText()
        let year = try #require(text.firstIndex(of: "2024"))
        let genres = try #require(text.firstIndex(of: "Drama, Science Fiction"), "\(text)")
        let runtime = try #require(text.firstIndex(of: "2h 31m"))
        #expect(year < genres && genres < runtime, "\(text)")
        #expect(!text.contains { $0.contains("Adventure") }, "two genres, as on the banner")
        #expect(SeriesDetailPresentationPolicy.genreFact([" ", ""]) == nil)
    }
}

/// E2: the Library header has one overflow menu; folder actions live in it.
@MainActor
@Suite("Library one menu")
struct LibraryOneMenuTests {
    @Test func theHeaderHasOneMoreMenuAndNoSeparateFolderMenu() async throws {
        let state = try await isolatedState()
        state.selectedTab = .library
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            NavigationStack { LibraryView() }.environment(state)
                .environment(\.secureArtworkRequestPool, NoNetworkHarness.artworkPool()),
            width: 1_100, height: 1_200)
        defer { host.close() }
        // The folder control reads "Browse Folders: <place>" (label and value).
        try #require(await SwiftUIViewDiagnosticHost.waitUntil {
            let text = host.accessibleText()
            return text.contains("More Library Actions") && text.contains { $0.hasPrefix("Browse Folders") }
        }, "\(host.accessibleText())")
        let labels = SwiftUIViewDiagnosticHost.elements(host.rootView).compactMap(\.accessibilityLabel)
        #expect(labels.filter { $0 == "More Library Actions" }.count == 1, "\(labels)")
        #expect(!labels.contains("Manage Folders"), "\(labels)")
        #expect(labels.contains("Sources") && labels.contains("Sort"))
    }
}

/// E3: Environments starts with Your Rooms, not a stack of headings.
@MainActor
@Suite("Environments one heading")
struct EnvironmentsHeadingTests {
    @Test func yourRoomsIsTheFirstHeading() async throws {
        let state = try await isolatedState()
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            EnvironmentsTabView(initialIsLoading: false, disablesAutomaticTasks: true).environment(state),
            width: 1_200, height: 1_400)
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains("Your Rooms") },
                     "\(host.accessibleText())")
        #expect(!host.accessibleText().contains("Choose how you watch"))
        let headers = SwiftUIViewDiagnosticHost.elements(host.rootView)
            .filter { $0.accessibilityTraits.contains(.header) }
            .sorted { $0.accessibilityFrame.minY < $1.accessibilityFrame.minY }
            .compactMap(\.accessibilityLabel)
        #expect(headers.first == "Your Rooms", "\(headers)")
        #expect(host.accessibleText().contains("Import Environment"))
    }
}

/// Holds trending replies until `open()`; later replies pass at once.
final class TrendingGate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        await withCheckedContinuation { continuation in
            let resume = lock.withLock { () -> Bool in
                if isOpen { return true }
                waiting.append(continuation)
                return false
            }
            if resume { continuation.resume() }
        }
    }

    func open() {
        let released = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            isOpen = true
            defer { waiting.removeAll() }
            return waiting
        }
        released.forEach { $0.resume() }
    }
}

/// A stub catalog that answers trending reads (no network). Live discovery and
/// genre browsing by default, like TMDB; `.curatedSnapshot` stands in for OMDb.
struct TrendingCatalogStub: MetadataProvider {
    let movies: [MediaPreview]
    let series: [MediaPreview]
    var onTrending: @Sendable () -> Void = {}
    /// Holds a trending reply until released (a request in flight).
    var gate: TrendingGate? = nil
    var discovery: MetadataDiscoverySemantics = .live
    var capabilities: MetadataProviderCapabilities {
        MetadataProviderCapabilities(suppliesIMDbRatings: false, supportsYearFiltering: true,
            supportsGenreFiltering: discovery == .live, supportsReleaseDateRangeFiltering: discovery == .live,
            supportsOriginalLanguageFiltering: false, acceptsLegacyNumericIdentifiers: false,
            supportsPersonCreditSearch: false, discoverySemantics: discovery, artworkCoverage: .none)
    }
    private func page(_ items: [MediaPreview]) -> MetadataSearchResult {
        MetadataSearchResult(items: items, page: 1, totalPages: 1, totalResults: items.count)
    }
    func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult { self.page([]) }
    func search(query: String, type: MediaType?, page: Int, year: Int?, language: String?) async throws
        -> MetadataSearchResult { self.page([]) }
    func getDetail(id: String, type: MediaType) async throws -> MediaItem { MediaItem(id: id, type: type, title: id) }
    func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult {
        onTrending()
        await gate?.wait()
        return self.page(type == .movie ? movies : series)
    }
    func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult { self.page([]) }
    func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult { self.page([]) }
    func searchPersonCredits(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult { self.page([]) }
    func getGenres(type: MediaType) async throws -> [Genre] { [] }
    func getSeasons(tmdbId: Int) async throws -> [Season] { [] }
    func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] { [] }
    func getSeasons(id: String, type: MediaType) async throws -> [Season] { [] }
    func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] { [] }
    func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds { ExternalIds(imdbId: nil, tvdbId: nil) }
}

/// E5: with a catalog, starter titles come from it; the fixed list is for no catalog.
@MainActor
@Suite("Search starter titles from the catalog")
struct SearchStarterTitlesTests {
    private func items(_ type: MediaType, _ names: [String]) -> [MediaPreview] {
        names.enumerated().map { MediaPreview(id: "\(type.rawValue)-tmdb-\(8_000 + $0.offset)", type: type, title: $0.element) }
    }

    @Test func trendingTitlesAlternateAndTheFixedListIsOnlyForNoCatalog() {
        let titles = ExploreStarterTitlePolicy.titles(movies: items(.movie, ["M1", "M2", "Same", "M4"]),
                                                      series: items(.series, ["S1", "same", "S3", "S4"]))
        // A title met twice keeps the spelling of whichever came first in the
        // alternation: the show's "same" (second round) before the movie's "Same" (third).
        #expect(titles.map(\.title) == ["M1", "S1", "M2", "same", "S3", "M4"])
        #expect(titles.first?.symbol == "film" && titles[1].symbol == "tv")
        #expect(ExploreStarterTitlePolicy.shown(catalogAccess: .ready, hasLiveTrending: true, catalogTitles: nil).isEmpty)
        #expect(ExploreStarterTitlePolicy.shown(catalogAccess: .ready, hasLiveTrending: true, catalogTitles: []).isEmpty)
        #expect(ExploreStarterTitlePolicy.shown(catalogAccess: .needsSetup, hasLiveTrending: false, catalogTitles: nil)
                == ExploreStarterTitlePolicy.titles)
        // A catalog without a live trending list (OMDb) keeps the fixed list.
        #expect(ExploreStarterTitlePolicy.shown(catalogAccess: .ready, hasLiveTrending: false, catalogTitles: nil)
                == ExploreStarterTitlePolicy.titles)
    }

    @Test func theStartPageShowsTheCatalogsTitles() async throws {
        let state = try await isolatedState()
        let model = SearchViewModel(metadataService: TrendingCatalogStub(movies: items(.movie, ["Trend Movie"]),
                                                                  series: items(.series, ["Trend Show"])))
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            NavigationStack { SearchView(initialViewModel: model) }.environment(state)
                .environment(\.secureArtworkRequestPool, NoNetworkHarness.artworkPool()), height: 1_400)
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) {
            host.accessibleText().contains("Search for Trend Movie")
        }, "\(host.accessibleText())")
        let text = host.accessibleText()
        #expect(text.contains("Search for Trend Show"))
        #expect(!text.contains("Search for Dune: Part Two"), "no dated fixed list beside a catalog")
    }

    /// Candidate 45: a start page shown only while Search was closing asked the
    /// catalog for trending titles; candidate 48 showed a timed check was not
    /// enough. The model's own visibility gate is checked step by step, with a
    /// held reply instead of sleeps.
    @Test func aStartPageThatGoesNeitherAsksNorTakesALateReply() async throws {
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let gate = TrendingGate()
        let model = SearchViewModel(metadataService: TrendingCatalogStub(movies: items(.movie, ["Late"]), series: [],
            onTrending: { calls.withLock { $0 += 1 } }, gate: gate))
        // Gone before the settle delay: nothing is asked.
        model.starterTitlesPageAppeared()
        model.starterTitlesPageDisappeared()
        await model.waitForStarterTitlesIdle()
        #expect(calls.withLock { $0 } == 0)
        #expect(model.catalogStarterTitles == nil)
        // Gone while the first request is in flight: no second request, and
        // the late reply is dropped.
        model.starterTitlesPageAppeared()
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { calls.withLock { $0 } == 1 })
        model.starterTitlesPageDisappeared()
        gate.open()
        await model.waitForStarterTitlesIdle()
        #expect(calls.withLock { $0 } == 1)
        #expect(model.catalogStarterTitles == nil)
        // Back on screen, it loads.
        model.starterTitlesPageAppeared()
        await model.waitForStarterTitlesIdle()
        #expect(model.catalogStarterTitles?.map(\.title) == ["Late"])
    }

    /// Mounted: close Search and, once the model has seen the page go, no
    /// further request starts and nothing is published.
    @Test func aClosedSearchStartsNoCatalogRequest() async throws {
        let state = try await isolatedState()
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let gate = TrendingGate()
        let model = SearchViewModel(metadataService: TrendingCatalogStub(movies: items(.movie, ["Never"]), series: [],
            onTrending: { calls.withLock { $0 += 1 } }, gate: gate))
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            NavigationStack { SearchView(initialViewModel: model) }.environment(state)
                .environment(\.secureArtworkRequestPool, NoNetworkHarness.artworkPool()), height: 1_400)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { model.isStarterPageVisible })
        host.close()
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { !model.isStarterPageVisible })
        let atClose = calls.withLock { $0 }
        gate.open()
        await model.waitForStarterTitlesIdle()
        #expect(calls.withLock { $0 } == atClose, "no request after the page went")
        #expect(model.catalogStarterTitles == nil, "a late reply is not shown")
    }

    /// A viewer with only an OMDb key: OMDb has no live trending list, so the
    /// start page keeps the fixed starter titles and asks the catalog nothing.
    @Test func aCatalogWithoutLiveTrendingKeepsTheFixedList() async throws {
        let state = try await isolatedState()
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let model = SearchViewModel(metadataService: TrendingCatalogStub(movies: items(.movie, ["Never"]), series: [],
            onTrending: { calls.withLock { $0 += 1 } }, discovery: .curatedSnapshot))
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            NavigationStack { SearchView(initialViewModel: model) }.environment(state)
                .environment(\.secureArtworkRequestPool, NoNetworkHarness.artworkPool()), height: 1_400)
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) {
            host.accessibleText().contains("Search for Dune: Part Two")
        }, "\(host.accessibleText())")
        try await Task.sleep(for: ExploreStarterTitlePolicy.settleDelay + .milliseconds(400))
        #expect(calls.withLock { $0 } == 0)
        #expect(!host.accessibleText().contains("Search for Never"))
    }

    /// U66: the heading stood at one size whatever the viewer had chosen.
    @Test func theHeadingGrowsWithTheText() async throws {
        let state = try await isolatedState()
        func height(_ size: DynamicTypeSize) async throws -> CGFloat {
            let model = SearchViewModel(metadataService: TrendingCatalogStub(movies: [], series: [], discovery: .curatedSnapshot))
            let host = SwiftUIViewDiagnosticHost.LiveHost(
                NavigationStack { SearchView(initialViewModel: model) }.environment(state)
                    .environment(\.secureArtworkRequestPool, NoNetworkHarness.artworkPool()).environment(\.dynamicTypeSize, size),
                height: 1_400)
            defer { host.close() }
            func heading() -> CGFloat {
                SwiftUIViewDiagnosticHost.elements(host.rootView).first { $0.accessibilityLabel == "Starter Titles" }?
                    .accessibilityFrame.height ?? 0
            }
            try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { heading() > 0 }, "\(host.accessibleText())")
            return heading()
        }
        let standard = try await height(.large), largest = try await height(.accessibility5)
        print("U66_STARTER standard=\(standard) largest=\(largest)")
        #expect(largest > standard * 1.4, "\(standard) to \(largest)")
    }

    /// A live catalog with no trending titles shows no Starter Titles heading.
    @Test func noTitlesMeansNoHeading() async throws {
        let state = try await isolatedState()
        let model = SearchViewModel(metadataService: TrendingCatalogStub(movies: [], series: []))
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            NavigationStack { SearchView(initialViewModel: model) }.environment(state)
                .environment(\.secureArtworkRequestPool, NoNetworkHarness.artworkPool()), height: 1_400)
        defer { host.close() }
        // The read has happened once the titles are known (empty).
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { model.catalogStarterTitles != nil })
        try await Task.sleep(for: .milliseconds(200))
        let text = host.accessibleText()
        #expect(!text.contains("Starter Titles"), "\(text)")
        #expect(!text.contains { $0.hasPrefix("Search for ") }, "\(text)")
    }

    @Test func categoriesAreGroupedByKind() {
        let groups = ExploreCategoryGroup.groups(ExploreGenreCatalog.cards)
        #expect(groups.map(\.kind) == [.genres, .moods, .lists])
        #expect(groups[1].cards.map(\.id) == ["deep", "chill"])
        #expect(groups[2].cards.map(\.id) == ["new", "upcoming"])
        #expect(groups.reduce(0) { $0 + $1.cards.count } == ExploreGenreCatalog.cards.count)
        #expect(ExploreCategoryGroup.groups([]).isEmpty)
    }
}

/// E6: Calendar row posters load only for rows on screen.
@MainActor
@Suite("Calendar row artwork gate", .serialized)
struct CalendarArtworkGateTests {
    @Test func onlyRowsOnScreenRequestTheirPoster() async throws {
        let day = try #require(ReleaseCalendarDay(rawValue: "2026-12-21"))
        let entries = (0..<40).map {
            ReleaseCalendarEntry(media: MediaPreview(id: "movie-tmdb-\(9_100 + $0)", type: .movie, title: "Release \($0)",
                                                     posterPath: "/calendar-gate-\($0).jpg", tmdbId: 9_100 + $0), date: day)
        }
        let seen = OSAllocatedUnfairLock(initialState: [String]())
        let bitmap = try #require(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())
        let pool = SecureArtworkRequestPool(cache: .shared, load: { request in
            seen.withLock { $0.append(request.url.lastPathComponent) }
            return bitmap
        })
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            ScrollView { LazyVStack(spacing: 12) { ForEach(entries) { CalendarReleaseArtwork(entry: $0).frame(height: 90) } } }
                .environment(\.secureArtworkRequestPool, pool),
            width: 400, height: 500)
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { !seen.withLock { $0 }.isEmpty })
        try await Task.sleep(for: .milliseconds(800))
        let requested = seen.withLock { $0 }
        let indices = requested.compactMap { Int($0.replacingOccurrences(of: "calendar-gate-", with: "").replacingOccurrences(of: ".jpg", with: "")) }
        // About five rows fit in 500 pt; a look-ahead of a row or two is allowed, forty is not.
        #expect(indices.count < 15, "\(requested)")
        #expect(indices.allSatisfy { $0 < 15 }, "\(requested)")
    }
}

/// E4: a badge only when there is something to act on; the recent row's section says what it holds.
@MainActor
@Suite("Settings badges and recent section")
struct SettingsBadgeTests {
    @Test func onlyActionableStatusesWearABadge() {
        #expect(SettingsBadgePolicy.showsBadge(.init(message: "TMDB key required", kind: .warning)))
        #expect(!SettingsBadgePolicy.showsBadge(.init(message: "7 assets", kind: .positive)))
        #expect(!SettingsBadgePolicy.showsBadge(.init(message: "Saved on this device", kind: .neutral)))
        #expect(!SettingsBadgePolicy.showsBadge(.init(message: "", kind: .warning)))
    }

    @Test func theRecentRowSitsUnderRecentlyOpened() async throws {
        let state = try await isolatedState()
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            NavigationStack {
                // Not Appearance: Obsidian Glass pins Appearance at the top, so
                // it is never offered as the recent row (why candidate 45 failed).
                SettingsView(initialDestinationStatuses: [.environments: .init(message: "7 assets", kind: .positive)],
                             initialRecentDestination: .subtitles, disablesAutomaticTasks: true)
            }.environment(state),
            width: 1_100, height: 1_600)
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains("Recently Opened") },
                     "\(host.accessibleText())")
        let text = host.accessibleText()
        #expect(!text.contains("Continue"), "\(text)")
        #expect(!text.contains("Recent"), "no separate Recent badge on the row: \(text)")
    }
}
