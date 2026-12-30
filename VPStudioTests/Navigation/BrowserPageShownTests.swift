#if os(visionOS)
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

// Between a press on another tab and that tab's page, the page being left is still on screen
// (`BrowserPageFollow`). Nothing on it may change its look in that turn. In server mode Home's
// Continue Watching shelf and banner, and Search's saved position, used to ask which tab was
// selected: they went away with the press, and the page moved up just before it left.
// Mounted here: the real Home and the real Search in the app's own tab hosts, with a server
// that answers from this file and the turn held back by hand.

@MainActor
private final class HeldTurn {
    private(set) var waiting: [@MainActor () -> Void] = []
    func hold(_ change: @escaping @MainActor () -> Void) { waiting.append(change) }
    func run() {
        let now = waiting
        waiting = []
        now.forEach { $0() }
    }
}

/// One viewer with one unfinished episode of the series the banner shows.
private final class ViewerServer: @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [String] = []
    var paths: [String] { lock.withLock { calls } }

    func access() async throws -> YAWFCatalogAccess {
        let database = try DatabaseManager(inMemoryNamed: "page-shown-server-\(UUID().uuidString)")
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: TestSecretStore())
        try await settings.setBool(key: SettingsKeys.yawfStreamEnabled, value: true)
        try await settings.setString(key: SettingsKeys.yawfStreamBaseURL, value: "https://pages.example.test/private")
        let client = YAWFStreamClient(settingsManager: settings, session: URLProtocolHarness.makeSession(handler: respond))
        return try await client.catalogAccess()
    }

    private static let series: [String: Any] =
        ["id": "tmdb-42", "tmdbId": 42, "type": "series", "title": "Harbor House", "year": 2025]

    private static func movie(_ id: Int, _ title: String) -> [String: Any] {
        ["id": "tmdb-\(id)", "tmdbId": id, "type": "movie", "title": title]
    }

    private static func saved(_ media: String) -> [String: Any] {
        ["mediaId": media, "episodeId": "42-s2e3", "progressSeconds": 1044, "durationSeconds": 3600, "completed": false,
         "lastWatched": "2026-11-20T10:42:12.150Z", "preview": ["id": media, "title": "Harbor House", "type": "series", "year": 2025]]
    }

    private func respond(_ request: URLRequest) throws -> (HTTPURLResponse, Data) {
        let url = try #require(request.url)
        lock.withLock { calls.append(url.path) }
        var headers = ["Content-Type": "application/json"]
        var status = 200
        let body: [String: Any]
        switch url.path {
        case "/private/api/bootstrap":
            headers["Set-Cookie"] = "ds_session=fixture; Path=/private; Secure; HttpOnly"
            body = ["session": [:], "csrfToken": "fixture-csrf", "setupRequired": false]
        case "/private/api/auth/session":
            body = ["session": ["username": "one", "displayName": "Evening", "role": "owner", "userId": "one",
                                "sessionId": "first", "profileId": "one", "isKid": false]]
        case let path where path.hasSuffix("/home"):
            var hero = Self.series
            hero["backdropPath"] = "/fixture-42.jpg"
            body = ["hero": hero, "trendingMovies": [Self.movie(94, "First Horizon"), Self.movie(95, "Second Horizon")],
                    "trendingTV": [hero], "popularMovies": [Self.movie(15, "Family Flight")],
                    "topRatedMovies": [Self.movie(23, "Chasing Dawn")], "nowPlayingMovies": [Self.movie(25, "Ink Skies")],
                    "upcomingMovies": [Self.movie(50, "Next Horizon")]]
        case "/private/api/history":
            body = ["items": [Self.saved("series-tmdb-42")]]
        case "/private/api/history/series-tmdb-42/entries":
            body = ["items": [Self.saved("series-tmdb-42")]]
        case "/private/api/history/tmdb-42/entries":
            body = ["items": [[String: Any]]()]
        case "/private/api/search":
            body = ["items": [Self.series], "page": 1, "totalPages": 1, "totalResults": 1]
        default:
            status = 404
            body = ["error": "Not part of this fixture"]
        }
        return (try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)),
                try JSONSerialization.data(withJSONObject: body))
    }
}

/// The app's tab hosts with one real page and plain ones for the rest.
private struct OnePage<Page: View>: View {
    @Environment(AppState.self) private var state
    let tab: SidebarTab
    let turn: HeldTurn
    let page: Page
    @State private var path = NavigationPath()

    var body: some View {
        BrowserTabHosts(rootPath: $path, homeModel: state.discoverViewModel, retention: BrowserHomeRetention(isEnabled: true),
                        followsPress: true, follow: { turn.hold($0) },
                        home: Group { if tab == .discover { page } else { Text("Plain Home") } }) { other in
            if other == tab { page } else { Text("Another tab").padding(40) }
        }
    }
}

@MainActor
@Suite("The page being left keeps its look until the next page is there", .serialized, .timeLimit(.minutes(3)))
struct BrowserPageShownTests {
    private struct Piece: Hashable, CustomStringConvertible {
        let label: String, x: Int, y: Int, width: Int, height: Int
        var description: String { "\(label) [\(x),\(y) \(width)x\(height)]" }
    }

    /// Everything a viewer can read or press, and where it is.
    private func look(_ host: SwiftUIViewDiagnosticHost.LiveHost) -> Set<Piece> {
        Set(SwiftUIViewDiagnosticHost.elements(host.rootView).compactMap { element in
            guard let label = element.accessibilityLabel, !label.isEmpty else { return nil }
            let frame = element.accessibilityFrame
            guard frame.minX.isFinite, frame.minY.isFinite, frame.width.isFinite, frame.height.isFinite else { return nil }
            return Piece(label: label, x: Int(frame.minX.rounded()), y: Int(frame.minY.rounded()),
                         width: Int(frame.width.rounded()), height: Int(frame.height.rounded()))
        })
    }

    /// The page as it stands once nothing on it has changed for half a second.
    private func settledLook(_ host: SwiftUIViewDiagnosticHost.LiveHost) async throws -> Set<Piece> {
        let clock = ContinuousClock(), end = ContinuousClock.now + .seconds(15)
        var last = look(host), since = clock.now
        while clock.now < end {
            try await Task.sleep(for: .milliseconds(50))
            let now = look(host)
            if now != last { (last, since) = (now, clock.now) }
            if clock.now - since >= .milliseconds(500) { return now }
        }
        Issue.record("the page never came to rest")
        return last
    }

    /// Looks at the page again and again while the press waits for its turn.
    private func expectUnchanged(_ before: Set<Piece>, _ host: SwiftUIViewDiagnosticHost.LiveHost) async throws {
        for _ in 0..<12 {
            try await Task.sleep(for: .milliseconds(25))
            let now = look(host)
            guard now == before else {
                Issue.record("""
                the page being left changed before it left.
                gone: \(before.subtracting(now).map(\.description).sorted())
                new: \(now.subtracting(before).map(\.description).sorted())
                """)
                return
            }
        }
    }

    /// Server mode is on in this state, without an address: a page that reads its configuration
    /// again gets an error, keeps the catalogue it was given, and asks nobody.
    private func serverModeState() async throws -> AppState {
        let state = IsolatedAppState.make()
        try await state.settingsManager.setBool(key: SettingsKeys.yawfStreamEnabled, value: true)
        return state
    }

    private func mount<Page: View>(_ tab: SidebarTab, _ page: Page, _ state: AppState, _ turn: HeldTurn, height: CGFloat)
        -> SwiftUIViewDiagnosticHost.LiveHost {
        SwiftUIViewDiagnosticHost.LiveHost(
            // A window made by hand reads as in the background, where neither page asks the server anything.
            OnePage(tab: tab, turn: turn, page: page).environment(state).environment(\.scenePhase, .active)
                .environment(\.secureArtworkRequestPool, NoNetworkHarness.artworkPool()), width: 1_280, height: height)
    }

    @Test func homesServerShelfAndBannerStayAsTheyAreUntilThePressedPageIsThere() async throws {
        let server = ViewerServer(), state = try await serverModeState(), turn = HeldTurn()
        state.selectedTab = .discover
        var configuration = MetadataProviderConfiguration()
        configuration.yawfCatalog = try await server.access()
        let model = DiscoverViewModel(database: state.database, metadataSession: NoNetworkHarness.session())
        await model.load(configuration: configuration)
        model.hasPerformedInitialLoad = true
        try #require(model.yawfDiscoveryAudience == .full && !model.featuredBackdrops.isEmpty, "\(server.paths)")

        // Tall enough that the banner and the shelves under it are laid out at once.
        let host = mount(.discover, DiscoverView(viewModel: model), state, turn, height: 2_400)
        defer { host.close() }
        func shelf() -> Bool { host.accessibleText().contains { $0.hasPrefix("Continue Watching on YAWF") } }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(8), shelf),
                     "no server shelf: \(host.accessibleText()) \(server.paths)")
        #expect(server.paths.contains("/private/api/history"), "the first page never asked for the saved positions")
        let before = try await settledLook(host)
        try #require(before.contains { $0.label == "Server profile: Evening" }, "\(before)")

        state.selectedTab = .library
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { turn.waiting.count == 1 })
        try await expectUnchanged(before, host)
        // The shelf is still there to be pressed, but it belongs to a page on its way out.
        let top = try #require(before.first { $0.label.hasPrefix("Continue Watching on YAWF") }).y
        let bottom = try #require(before.first { $0.label == "Server profile: Evening" }).y
        let controls = SwiftUIViewDiagnosticHost.elements(host.rootView).filter {
            $0.accessibilityTraits.contains(.button) && ($0.accessibilityLabel ?? "").contains("Harbor House")
                && $0.accessibilityFrame.midY > CGFloat(top) && $0.accessibilityFrame.midY < CGFloat(bottom)
        }
        try #require(!controls.isEmpty, "\(before)")
        controls.forEach { _ = $0.accessibilityActivate() }
        try await Task.sleep(for: .milliseconds(200))
        #expect(host.presentedText().isEmpty && state.discoverDetailRoute == nil, "\(host.presentedText())")

        turn.run()
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains("Another tab") && !shelf() },
                "\(host.accessibleText())")
        state.selectedTab = .discover
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { turn.waiting.count == 1 })
        turn.run()
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(8), shelf), "the shelf did not come back with Home")
    }

    @Test func searchsSavedPositionStaysUntilThePressedPageIsThere() async throws {
        let server = ViewerServer(), state = try await serverModeState(), turn = HeldTurn()
        state.selectedTab = .search
        let model = SearchViewModel(metadataService: YAWFCatalogProvider(access: try await server.access()))
        model.search(queryText: "Harbor House")
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(8)) {
            !model.isSearching && !model.isLoadingMore && model.displayedTitleSpotlight != nil
        }, "\(server.paths)")

        let host = mount(.search, SearchView(initialViewModel: model), state, turn, height: 1_600)
        defer { host.close() }
        func row() -> Bool { host.accessibleText().contains { $0.contains("Continue on YAWF Stream") } }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(8), row),
                     "no saved position: \(host.accessibleText()) \(server.paths)")
        #expect(server.paths.contains { $0.hasPrefix("/private/api/history") }, "the first page never asked for the saved position")
        let before = try await settledLook(host)

        state.selectedTab = .library
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { turn.waiting.count == 1 })
        try await expectUnchanged(before, host)
        try #require(host.activate("Find Ready Sources"), "\(host.accessibleText())")
        try await Task.sleep(for: .milliseconds(200))
        #expect(host.presentedText().isEmpty && state.searchDetailSelection == nil, "\(host.presentedText())")

        turn.run()
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains("Another tab") && !row() },
                "\(host.accessibleText())")
    }

    /// The window's own notices over the page read this. Until the hosts have spoken it is the
    /// selected tab; from then on it is the page on screen, whatever is pressed.
    @Test func whatIsDrawnOverThePageFollowsThePageOnScreen() async throws {
        let state = IsolatedAppState.make(), shown = BrowserShownTab()
        state.selectedTab = .library
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            BrowserShownTabReader(shown: shown) { Text("Over \($0.rawValue)") }.environment(state), width: 400, height: 200)
        defer { host.close() }
        func over(_ tab: SidebarTab) async -> Bool {
            await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText() == ["Over \(tab.rawValue)"] }
        }
        #expect(await over(.library))
        state.selectedTab = .discover
        #expect(await over(.discover))
        shown.tab = .discover
        state.selectedTab = .downloads
        try await Task.sleep(for: .milliseconds(200))
        #expect(await over(.discover), "\(host.accessibleText())")
        shown.tab = .downloads
        #expect(await over(.downloads))
    }
}
#endif
