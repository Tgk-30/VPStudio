#if os(visionOS)
import CryptoKit
import Foundation
import GRDB
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

private struct CastStub: MetadataProvider {
    let cast: [TitleCastMember]
    var supportsTitlePeople: Bool { true }
    var capabilities: MetadataProviderCapabilities {
        MetadataProviderCapabilities(suppliesIMDbRatings: false, supportsYearFiltering: true,
            supportsGenreFiltering: false, supportsReleaseDateRangeFiltering: false,
            supportsOriginalLanguageFiltering: false, acceptsLegacyNumericIdentifiers: false,
            supportsPersonCreditSearch: true, discoverySemantics: .live, artworkCoverage: .none)
    }
    private var nothing: MetadataSearchResult { .init(items: [], page: 1, totalPages: 1, totalResults: 0) }
    func getTitleCast(tmdbId: Int, type: MediaType) async throws -> [TitleCastMember] { cast }
    func getPersonFilmography(tmdbId: Int) async throws -> [MediaPreview] { [] }
    func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult { nothing }
    func search(query: String, type: MediaType?, page: Int, year: Int?, language: String?) async throws
        -> MetadataSearchResult { nothing }
    func getDetail(id: String, type: MediaType) async throws -> MediaItem { MediaItem(id: id, type: type, title: id) }
    func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult { nothing }
    func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult { nothing }
    func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult { nothing }
    func searchPersonCredits(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult { nothing }
    func getGenres(type: MediaType) async throws -> [Genre] { [] }
    func getSeasons(tmdbId: Int) async throws -> [Season] { [] }
    func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] { [] }
    func getSeasons(id: String, type: MediaType) async throws -> [Season] { [] }
    func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] { [] }
    func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds { ExternalIds(imdbId: nil, tvdbId: nil) }
}

/// Opening a cast member and going Back must not make the title page behind it work
/// out its whole body over and over. In cold runs of candidate 91 it did, for up to
/// 42 seconds on the main thread. SwiftUI's `dismiss` changes with every push onto a
/// page and every return to it, and a page that reads it is redrawn each time.
@MainActor
@Suite("A title page is not redrawn by the pages above it", .serialized)
struct TitlePageRedrawTests {
    /// The exact rule, for pages that push the title page or are pushed above it: the button
    /// that leaves the page reads `dismiss` (`VPDismissButton`), the page itself does not.
    /// Add a page here when it joins a navigation stack.
    @Test func pagesOnTheTitleRouteDoNotHoldNavigationValues() throws {
        let preview = MediaPreview(id: "movie-tmdb-1", type: .movie, title: "Fixture", tmdbId: 1)
        let state = IsolatedAppState.make()
        let account = try #require(DebridCloudTransferAccount(
            config: DebridConfig(id: "fixture", serviceType: .torBox, apiTokenRef: "")))
        let browser = DebridCloudFileBrowser(
            transfer: try DebridCloudTransfer(id: "1", title: "Fixture", sizeBytes: nil, status: .finished, fraction: 1),
            identity: .init(account: account, credentialDigest: SHA256.hash(data: Data())))
        let pages: [(name: String, value: Any)] = [
            ("DetailView", DetailView(preview: preview)),
            ("PersonFilmographyView", PersonFilmographyView(person: .init(id: 1, name: "Riley Fixture", character: nil, profilePath: nil),
                                                             provider: UnconfiguredMetadataProvider())),
            ("VPNavigationTitleModifier", VPNavigationTitleModifier(title: "Fixture", replacesBackButton: true)),
            ("YAWFWatchlistView", YAWFWatchlistView()),
            ("YAWFViewingHistoryView", YAWFViewingHistoryView()),
            ("YAWFViewingProfilesView", YAWFViewingProfilesView()),
            ("PlayerPlaybackEngineInlineSettings",
             PlayerPlaybackEngineInlineSettings(settings: IsolatedAppState.make().settingsManager, context: .sources)),
            ("DebridCloudFileBrowserView", DebridCloudFileBrowserView(browser: browser)),
            ("PlayerEpisodesSheet", PlayerEpisodesSheet(
                title: "Fixture", currentEpisodeTitle: nil, appState: state, mediaID: "show", imdbID: nil, tmdbID: nil,
                seriesBackdropURL: nil, includesProgress: false, isPlaying: { _ in false }, onSelect: { _, _, _ in },
                model: PlayerEpisodeBrowserModel(preferredSeason: 1, makeCatalog: { throw CancellationError() },
                                                 loadHistory: { _ in [:] }),
                workspace: .catalog)),
            ("PlayerEpisodeSourcesView", PlayerEpisodeSourcesView(
                episode: Episode(id: "show-s1e1", mediaId: "show", seasonNumber: 1, episodeNumber: 1), title: "Fixture",
                mediaID: "show", imdbID: nil, tmdbID: nil, appState: state, choice: .resume,
                playsInAppleExpandedView: false, onSelect: { _, _, _ in })),
            ("VPBackGesture", VPBackGesture { _ in }),
        ]
        for page in pages {
            let held = Self.navigationValues(in: page.value)
            #expect(held.isEmpty, "\(page.name) holds \(held): every push and Back above it redraws the whole page")
        }
        // The reader finds one where there is one: the button is meant to hold it.
        #expect(Self.navigationValues(in: VPDismissButton { _ in } label: { Text("Back") }) == ["_dismiss"])
    }

    private static func navigationValues(in page: Any) -> [String] {
        Mirror(reflecting: page).children.compactMap { child in
            guard let label = child.label else { return nil }
            return child.value is Environment<DismissAction> || label == "_isPresented" && child.value is Environment<Bool> ? label : nil
        }
    }

    private struct StackHost: View {
        let state: AppState
        let preview: MediaPreview
        @State private var title: MediaPreview?

        var body: some View {
            NavigationStack {
                Button("Open the title") { title = preview }
                    .navigationDestination(item: $title) { item in
                        BrowserDetailHost(context: state.relatedTitleNavigation.context(for: .search), preview: item, isRetainedRoot: true)
                    }
            }
        }
    }

    /// The real pages, mounted. The line it prints is the measurement. The limits are ceilings
    /// against a page that goes on and on: Back may reload the title, which redraws it a few times.
    @Test func openingACastMemberAndGoingBackRedrawsTheTitlePageAFewTimesAtMost() async throws {
        let tmdbID = Int.random(in: 600_000...699_999), personID = Int.random(in: 900_000...999_999)
        let session = URLProtocolHarness.makeSession { request in
            let url = try #require(request.url)
            let body: String, status: Int
            switch url.path {
            case "/3/movie/\(tmdbID)":
                (status, body) = (200, """
                {"id": \(tmdbID), "title": "Redraw Fixture", "release_date": "2021-03-01", "runtime": 98,
                 "overview": "A fixture title.", "genres": [{"id": 18, "name": "Drama"}], "vote_average": 7.0,
                 "external_ids": {"imdb_id": "tt6\(tmdbID)"},
                 "credits": {"cast": [{"id": \(personID), "name": "Riley Fixture", "character": "Lead"}]}}
                """)
            case "/3/movie/\(tmdbID)/credits":
                (status, body) = (200, #"{"cast":[{"id":\#(personID),"name":"Riley Fixture","character":"Lead"}]}"#)
            case "/3/person/\(personID)/combined_credits":
                (status, body) = (200, #"{"cast":[{"id":\#(tmdbID + 1),"media_type":"movie","title":"Another Fixture Film"}]}"#)
            default:
                (status, body) = (404, #"{"status_message": "not in fixture"}"#)
            }
            let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                                        headerFields: ["Content-Type": "application/json"]))
            return (response, Data(body.utf8))
        }
        let database = try DatabaseManager(inMemoryNamed: "title-redraw-\(UUID().uuidString)")
        try await database.migrate()
        try await database.writeInTransaction { raw in try raw.execute(sql: "DELETE FROM indexer_configs") }
        let state = IsolatedAppState.make(database: database)
        try await state.settingsManager.setString(key: SettingsKeys.tmdbApiKey, value: "fixture-not-a-key")
        state.selectedTab = .search
        let preview = MediaPreview(id: "movie-tmdb-\(tmdbID)", type: .movie, title: "Redraw Fixture", tmdbId: tmdbID)
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            StackHost(state: state, preview: preview)
                .environment(state)
                .environment(\.metadataSession, session)
                .environment(\.artworkDemandSuspended, true),
            width: 1_100, height: 1_200)
        defer { host.close() }
        func shows(_ text: String) -> Bool {
            SwiftUIViewDiagnosticHost.elements(host.rootView).contains { $0.accessibilityLabel == text }
        }
        func count() -> Int { DetailView.bodyEvaluations[preview.id] ?? 0 }
        let clock = ContinuousClock()
        /// True when nothing has been counted for a second. A busy Mac may take a while to get there.
        func isQuiet() async throws -> Bool {
            let end = clock.now + .seconds(60)
            var last = count(), since = clock.now
            while clock.now < end {
                try await Task.sleep(for: .milliseconds(50))
                if count() != last { (last, since) = (count(), clock.now) }
                if clock.now - since >= .seconds(1) { return true }
            }
            return false
        }

        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(20)) { host.activate("Open the title") })
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(60)) { shows("Riley Fixture") }, "\(host.accessibleText())")
        try #require(try await isQuiet(), "the title page never finished opening: \(count())")
        let opened = count()
        try #require(opened > 0, "nothing was counted")

        let pushBegan = clock.now
        try #require(host.activate("Riley Fixture"))
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(90)) { host.accessibleText().contains("Filmography") },
                     "\(host.accessibleText())")
        let pushTook = clock.now - pushBegan
        try #require(try await isQuiet(), "the title page went on under the cast page: \(count() - opened)")
        let pushed = count() - opened

        let stack = try #require(Self.navigationController(in: host.rootView.window?.rootViewController))
        let backBegan = clock.now
        #expect(stack.popViewController(animated: false) != nil)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(90)) {
            stack.viewControllers.count == 2 && shows("Riley Fixture") && !host.accessibleText().contains("Filmography")
        }, "\(host.accessibleText())")
        let backTook = clock.now - backBegan
        try #require(try await isQuiet(), "the title page went on after Back: \(count() - opened - pushed)")
        let returned = count() - opened - pushed

        print("TITLE PAGE EVALUATIONS opening=\(opened) castPage=\(pushed) back=\(returned) castPageTook=\(pushTook) backTook=\(backTook)")
        #expect(pushed <= 10, "opening a cast member redrew the title page \(pushed) times")
        #expect(returned <= 30, "Back redrew the title page \(returned) times")
    }

    /// A second value in what a destination returns, and SwiftUI may call the open page changed on every
    /// call: the rule in `CastMemberPage`. What the closure captures is the next test's business.
    @Test func theCastMembersPageHoldsOneKeptObject() {
        let page = CastMemberPage(opened: OpenCastMember(person: Self.member(0), catalog: UnconfiguredMetadataProvider()))
        #expect(Mirror(reflecting: page).children.map(\.label) == ["opened"])
        #expect(MemoryLayout<CastMemberPage>.size == MemoryLayout<OpenCastMember>.size)
    }

    private static func member(_ index: Int) -> TitleCastMember {
        TitleCastMember(id: Int.random(in: 700_000_000...799_999_999), name: "\(["Riley", "Sam"][index]) Fixture",
                        character: "Role \(index + 1)", profilePath: nil)
    }

    @Observable @MainActor final class Redraws { var count = 0 }

    /// The cast section under a page that hands it a new configuration, so its whole body runs again.
    private struct SectionHost: View {
        let redraws: Redraws
        let tmdbID: Int
        let catalog: CastStub
        let isOldShape: Bool

        var body: some View {
            let configuration = MetadataProviderConfiguration(tmdbApiKey: "fixture-\(redraws.count)")
            NavigationStack {
                if isOldShape {
                    OldCastSection(tmdbId: tmdbID, configuration: configuration, catalog: catalog)
                } else {
                    TitlePeopleSection(tmdbId: tmdbID, type: .movie, configuration: configuration, ratingVisit: nil, catalog: catalog)
                }
            }
        }
    }

    /// The destination as it was up to candidate 93: a closure over the section, and the page itself as its result.
    private struct OldCastSection: View {
        let tmdbId: Int
        let configuration: MetadataProviderConfiguration
        let catalog: (any MetadataProvider)?
        @State private var selectedPerson: TitleCastMember?

        var body: some View {
            let _ = TitlePeopleSection.bodyEvaluations[tmdbId, default: 0] &+= 1
            TitleCastRail(members: (catalog as? CastStub)?.cast ?? []) { selectedPerson = $0 }
                .navigationDestination(item: $selectedPerson) { person in castPage(for: person) }
        }

        private func castPage(for person: TitleCastMember) -> PersonFilmographyView? {
            catalog.map { PersonFilmographyView(person: person, provider: $0) }
        }
    }

    /// While a cast member's page is open, work on the title page behind it must leave it alone: the two
    /// setting each other off was the loop of up to 45 seconds. Five redraws of the section behind an open
    /// page: the page may not work out its body. The old shape is the control: with it the page does so.
    /// How often SwiftUI asks for the page is printed, not required: on visionOS it asks at every redraw,
    /// gets the same object back and leaves the page alone.
    @Test(arguments: [false, true])
    func redrawingTheCastSectionLeavesTheOpenCastPageAlone(isOldShape: Bool) async throws {
        let first = Self.member(0), second = Self.member(1), tmdbID = Int.random(in: 500_000_000...599_999_999)
        let redraws = Redraws(), state = IsolatedAppState.make()
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            SectionHost(redraws: redraws, tmdbID: tmdbID, catalog: CastStub(cast: [first, second]), isOldShape: isOldShape)
                .environment(state)
                .environment(\.secureArtworkRequestPool, NoNetworkHarness.artworkPool())
                .environment(\.artworkDemandSuspended, true),
            width: 1_100, height: 900)
        defer { host.close() }
        func section() -> Int { TitlePeopleSection.bodyEvaluations[tmdbID] ?? 0 }
        func handedOver() -> Int { CastMemberPage.handedOver[first.id] ?? 0 }
        func page() -> Int { PersonFilmographyView.bodyEvaluations[first.id] ?? 0 }
        func shows(_ text: String) -> Bool { host.accessibleText().contains(text) }
        /// Nothing counted for half a second. A busy Mac may take a while to get there.
        func isQuiet() async throws -> Bool {
            let clock = ContinuousClock(), end = clock.now + .seconds(30)
            var last = [section(), handedOver(), page()], since = clock.now
            while clock.now < end {
                try await Task.sleep(for: .milliseconds(50))
                let now = [section(), handedOver(), page()]
                if now != last { (last, since) = (now, clock.now) }
                if clock.now - since >= .milliseconds(500) { return true }
            }
            return false
        }
        func open(_ person: TitleCastMember) async -> Bool {
            guard await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(20), { host.activate(person.name) }) else { return false }
            return await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(20)) {
                shows("Role: \(person.character ?? "")") && shows("No movie or TV credits were found.")
            }
        }

        try #require(await open(first), "\(host.accessibleText())")
        try #require(try await isQuiet(), "the cast page never finished opening")
        let before = (section: section(), handedOver: handedOver(), page: page())
        try #require(before.page > 0, "the open page was not counted")
        for _ in 0..<5 {
            let seen = section()
            redraws.count += 1
            try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(20)) { section() > seen },
                         "the section behind the open page was not redrawn, so nothing was tested")
        }
        try #require(try await isQuiet())
        let again = page() - before.page
        // The old shape does not go through CastMemberPage, so its hand-overs are not counted.
        let asked = isOldShape ? "not counted" : "\(handedOver() - before.handedOver)"
        print("CAST SECTION REDRAWS old=\(isOldShape) section=\(section() - before.section) handedOver=\(asked) page=\(again)")
        guard !isOldShape else {
            #expect(again > 0, "the control: the old shape did not redraw the open page either, so this test could not tell")
            return
        }
        #expect(again == 0, "five redraws of the section redrew the open page \(again) times")

        // Back lets go of the person: the same one opens again, and after another Back someone else.
        for person in [first, second] {
            let stack = try #require(Self.navigationController(in: host.rootView.window?.rootViewController))
            #expect(stack.popViewController(animated: false) != nil)
            try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(20)) {
                stack.viewControllers.count == 1 && !host.accessibleText().contains { $0.hasPrefix("Role: ") }
            }, "\(host.accessibleText())")
            #expect(await open(person), "\(person.name) did not open: \(host.accessibleText())")
        }
        #expect(!shows("Role: Role 1"))
    }

    private static func navigationController(in root: UIViewController?) -> UINavigationController? {
        guard let root else { return nil }
        if let navigation = root as? UINavigationController { return navigation }
        for child in root.children { if let found = navigationController(in: child) { return found } }
        return nil
    }
}
#endif
