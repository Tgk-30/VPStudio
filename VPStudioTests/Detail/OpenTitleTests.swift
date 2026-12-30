import Foundation
import Observation
import SwiftUI
import Testing
@testable import VPStudio

/// Each page that opens titles hands SwiftUI one kept object per opened title (`OpenTitle`).
@MainActor
@Suite("An opened title is one kept object", .serialized)
struct OpenTitleTests {
    private func title(_ id: String, _ type: MediaType = .movie) -> MediaPreview {
        MediaPreview(id: id, type: type, title: "Fixture \(id)", tmdbId: 1)
    }

    @Test func theSameRouteGivesTheSameObjectAndAnyChangeANewOne() {
        let state = IsolatedAppState.make(), film = title("film-a")
        state.selectedTab = .search
        func opened() -> OpenTitle {
            state.openTitle(state.searchDetailSelection, at: .search, action: state.searchDetailInitialAction,
                            request: state.searchDetailPlaybackRequest)
        }
        let nothing = opened()
        #expect(nothing.preview == nil && opened() === nothing)

        state.openSearchDetail(film, initialAction: .none)
        let browsed = opened()
        #expect(browsed.preview == film && browsed.initialAction == .none && browsed.playbackRequest == nil)
        #expect(opened() === browsed)

        // Play on the title that is already open, twice: each press is its own request.
        state.openSearchDetail(film, initialAction: .playBestCached)
        let played = opened()
        #expect(played !== browsed && played.playbackRequest != nil && played.playbackRequest === state.searchDetailPlaybackRequest)
        #expect(played.context == state.relatedTitleNavigation.context(for: .search) && played.context != browsed.context)
        state.openSearchDetail(film, initialAction: .playBestCached)
        #expect(opened() !== played && opened().playbackRequest !== played.playbackRequest)

        // Back: the page still sliding away keeps its object, and with it the browser stack it was opened in.
        let last = opened()
        state.searchDetailSelection = nil
        #expect(opened() === last && last.context != state.relatedTitleNavigation.context(for: .search))
        state.openSearchDetail(film, initialAction: .none)
        #expect(opened() !== last && opened().initialAction == .none && opened().playbackRequest == nil)
    }

    @Test func placesDoNotShareAndAResetForgetsAll() {
        let state = IsolatedAppState.make(), film = title("film-a"), other = title("film-b")
        let places: [OpenTitle.Place] = [.home, .collection(.trendingMovies), .collection(.trendingShows), .search, .library,
                                         .watchlist, .calendar]
        let opened = places.map { state.openTitle(film, at: $0) }
        #expect(Set(opened.map(ObjectIdentifier.init)).count == places.count)
        for (place, kept) in zip(places, opened) {
            #expect(kept.context.scope == place.scope, "\(place)")
            _ = state.openTitle(other, at: .home)
            if place != .home { #expect(state.openTitle(nil, at: place) === kept, "\(place)") }
        }
        state.openTitles.forget()
        #expect(places.allSatisfy { state.openTitle(nil, at: $0).preview == nil })
    }

    /// The launch a press asked for may start only from the page, tab and route it was made on.
    @Test func aLaunchRequestBelongsToItsOwnPlaceTabAndRoute() throws {
        let state = IsolatedAppState.make(), film = title("film-a"), stranger = try #require(DetailPlaybackLaunchRequest(action: .playBestCached))
        func owns(_ request: DetailPlaybackLaunchRequest?, _ opened: OpenTitle) -> Bool { request.map { state.owns($0, for: opened) } ?? false }

        state.selectedTab = .discover
        state.discoverDetailRoute = .init(preview: film, initialAction: .playBestCached)
        let home = state.openTitle(state.discoverDetailRoute, at: .home), homeRequest = home.playbackRequest
        #expect(owns(homeRequest, home) && !owns(stranger, home))
        state.selectedTab = .library
        #expect(!owns(homeRequest, home))

        state.selectedTab = .discover
        state.discoverCollectionSelection = .trendingMovies
        state.discoverCollectionDetailRoute = .init(preview: film, initialAction: .playBestCached)
        let shelf = state.openTitle(state.discoverCollectionDetailRoute, at: .collection(.trendingMovies))
        #expect(owns(shelf.playbackRequest, shelf) && !owns(homeRequest, shelf))
        #expect(!owns(shelf.playbackRequest, state.openTitle(state.discoverCollectionDetailRoute, at: .collection(.trendingShows))))

        state.selectedTab = .search
        state.openSearchDetail(film, initialAction: .playBestCached)
        let found = state.openTitle(state.searchDetailSelection, at: .search, action: .playBestCached, request: state.searchDetailPlaybackRequest)
        #expect(owns(found.playbackRequest, found) && !owns(shelf.playbackRequest, shelf))
        state.openSearchDetail(film, initialAction: .playBestCached)
        #expect(!owns(found.playbackRequest, found), "an older press must not start the film of a newer one")
        state.searchDetailSelection = nil
        #expect(!owns(found.playbackRequest, found))
    }

    /// The rule for everything a destination on the title route returns: one kept object and nothing beside it.
    @Test func everyPageOnTheTitleRouteHoldsOneObject() throws {
        let state = IsolatedAppState.make(), film = title("film-a")
        state.openSearchDetail(film, initialAction: .none)
        let context = state.relatedTitleNavigation.context(for: .search)
        let pushed = state.relatedTitleNavigation.push(film, in: context, after: nil)
        let first = try #require(state.relatedTitleNavigation.child(in: context, of: nil))
        let pushedAgain = state.relatedTitleNavigation.push(film, in: context, after: first.id)
        let second = try #require(state.relatedTitleNavigation.child(in: context, of: first.id))
        #expect(pushed && pushedAgain)
        #expect(first.depth == 1 && second.depth == 2 && first.context == context && second.context == context)
        #expect(state.relatedTitleNavigation.child(in: context, of: nil) === first)

        func labels(_ page: some View) -> [String?] { Mirror(reflecting: page).children.map(\.label) }
        #expect(labels(OpenTitlePage(opened: state.openTitle(film, at: .home))) == ["opened"])
        #expect(labels(RelatedTitlePage(entry: first)) == ["entry"])
        #expect(labels(OpenCreditPage(opened: OpenCredit(preview: film))) == ["opened"])
        #expect(MemoryLayout<OpenTitlePage>.size == 8 && MemoryLayout<RelatedTitlePage>.size == 8 && MemoryLayout<OpenCreditPage>.size == 8)
    }

    #if os(visionOS)
    @Observable @MainActor final class Redraws {
        var count = 0
        @ObservationIgnored var seen = 0
    }

    /// The two forms of `opensTitle`: Home hands over a route, which carries its action; Search a title, with the action beside it.
    enum Opener: CaseIterable {
        case home, search

        @MainActor func open(_ title: MediaPreview, _ action: DetailInitialAction, in state: AppState) {
            switch self {
            case .home: state.discoverDetailRoute = .init(preview: title, initialAction: action)
            case .search: state.openSearchDetail(title, initialAction: action)
            }
        }

        @MainActor func goBack(in state: AppState) {
            switch self {
            case .home: state.discoverDetailRoute = nil
            case .search: state.searchDetailSelection = nil
            }
        }

        @MainActor func newest(in state: AppState) -> OpenTitle {
            switch self {
            case .home: state.openTitle(state.discoverDetailRoute, at: .home)
            case .search: state.openTitle(state.searchDetailSelection, at: .search, action: state.searchDetailInitialAction,
                                          request: state.searchDetailPlaybackRequest)
            }
        }

        @MainActor func request(in state: AppState) -> DetailPlaybackLaunchRequest? {
            switch self {
            case .home: state.discoverDetailRoute?.playbackRequest
            case .search: state.searchDetailPlaybackRequest
            }
        }
    }

    /// What a title's page must not be: it looks the newest title up itself, so a page that is still there turns into the next one.
    private struct NewestTitlePage: View {
        @Environment(AppState.self) private var appState
        let opener: Opener

        var body: some View { OpenTitlePage(opened: opener.newest(in: appState)) }
    }

    /// A page that opens titles the way Home or Search does, and that is worked out again on demand.
    private struct Behind: View {
        @Environment(AppState.self) private var appState
        let opener: Opener
        let redraws: Redraws
        /// The control: a destination made wrong on purpose.
        var looksUpTheNewest = false

        var body: some View {
            let _ = redraws.seen += 1
            let page = Text("Behind \(redraws.count)")
            switch opener {
            case .home where looksUpTheNewest:
                page.navigationDestination(item: appState.retainedBrowserDestination(.discover, \.discoverDetailRoute)) { [opener] _ in
                    NewestTitlePage(opener: opener)
                }
            case .search where looksUpTheNewest:
                page.navigationDestination(item: appState.retainedBrowserDestination(.search, \.searchDetailSelection)) { [opener] _ in
                    NewestTitlePage(opener: opener)
                }
            case .home:
                page.opensTitle(appState.retainedBrowserDestination(.discover, \.discoverDetailRoute), opener.newest(in: appState))
            case .search:
                page.opensTitle(appState.retainedBrowserDestination(.search, \.searchDetailSelection), opener.newest(in: appState))
            }
        }
    }

    /// With SwiftUI's own destination. Redraws behind an open title hand over the same object and leave its page alone;
    /// a new action for the title that is already open does arrive. (It would not if the destination's closure looked it
    /// up: SwiftUI does not watch what that closure reads.)
    @Test(arguments: Opener.allCases)
    func redrawsBehindAnOpenTitleLeaveItAloneAndANewActionReachesIt(opener: Opener) async throws {
        let series = title("open-title-\(UUID().uuidString)", .series), redraws = Redraws(), state = IsolatedAppState.make()
        state.selectedTab = opener == .home ? .discover : .search
        let session = URLProtocolHarness.makeSession { request in
            let url = try #require(request.url)
            let response = try #require(HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil))
            return (response, Data("{}".utf8))
        }
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            NavigationStack { Behind(opener: opener, redraws: redraws) }
                .environment(state)
                .environment(\.metadataSession, session)
                .environment(\.artworkDemandSuspended, true),
            width: 1_100, height: 900)
        defer { host.close() }
        func page() -> Int { DetailView.bodyEvaluations[series.id] ?? 0 }
        func isQuiet() async throws -> Bool {
            let clock = ContinuousClock(), end = clock.now + .seconds(30)
            var last = page(), since = clock.now
            while clock.now < end {
                try await Task.sleep(for: .milliseconds(50))
                if page() != last { (last, since) = (page(), clock.now) }
                if clock.now - since >= .milliseconds(500) { return true }
            }
            return false
        }

        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(20)) { host.accessibleText().contains("Behind 0") })
        opener.open(series, .none, in: state)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(20)) { page() > 0 }, "\(host.accessibleText())")
        try #require(try await isQuiet(), "the title page never finished opening")
        let opened = page(), first = try #require(OpenTitlePage.handedOver[series.id])
        #expect(first.action == .none)
        for _ in 0..<5 {
            let seen = redraws.seen
            redraws.count += 1
            try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(20)) { redraws.seen > seen },
                         "the page behind was not redrawn, so nothing was tested")
        }
        try #require(try await isQuiet())
        let after = try #require(OpenTitlePage.handedOver[series.id])
        print("TITLE REDRAWS BEHIND \(opener) asked=\(after.times - first.times) page=\(page() - opened)")
        #expect(after.object == first.object, "the page behind handed over another object for the same title")
        #expect(page() == opened, "five redraws behind it redrew the title page \(page() - opened) times")

        opener.open(series, .browseEpisodes, in: state)
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(20)) {
            OpenTitlePage.handedOver[series.id]?.action == .browseEpisodes && page() > opened
        }, "the new action never reached the open page")
    }

    /// Keeps the page behind redrawing, on every turn of the main run loop, while a page slides away, and tells whether that page
    /// turned into another title. It asks the pages themselves (`DetailView.titlesByPage`): on visionOS a page that is sliding
    /// away has no accessible text left to read.
    @MainActor private final class LeavingPage {
        private let page: UIViewController, redraws: Redraws
        /// The pages of the title that is leaving, before the press on the next one, each with the titles it had worked out its body for.
        let pages: [UUID: Set<String>]
        private var observer: CFRunLoopObserver?
        private var asked = -1
        /// The press on the next title.
        private var request: DetailPlaybackLaunchRequest?
        /// Redraws of the page behind while the page was leaving, before the press on the next title and after it.
        private(set) var redrawn = (before: 0, after: 0)

        init(_ page: UIViewController, of title: String, redraws: Redraws) {
            (self.page, self.redraws, pages) = (page, redraws, DetailView.titlesByPage.filter { $0.value.contains(title) })
            let turns: CFRunLoopActivity = [.beforeTimers, .beforeWaiting, .exit]
            observer = CFRunLoopObserverCreateWithHandler(nil, turns.rawValue, true, .max) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.look() }
            }
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        }

        /// Every page that ever worked out its body for a title. One page keeps its number for as long as it lives.
        static func pages(of title: String) -> Set<UUID> {
            Set(DetailView.titlesByPage.lazy.filter { $0.value.contains(title) }.map(\.key))
        }

        /// The leaving page worked out its body for one more title since, at whatever moment.
        var turned: Bool { pages.contains { DetailView.titlesByPage[$0.key] != $0.value } }

        func stop() { if let observer { CFRunLoopObserverInvalidate(observer) } }

        func pressed(_ request: DetailPlaybackLaunchRequest) { self.request = request }

        /// Asks without spending it: the owner is asked only while nobody has used the request.
        var isSpent: Bool {
            var isFree = false
            _ = request?.claim { isFree = true; return false }
            return request != nil && !isFree
        }

        func look() {
            guard page.viewIfLoaded?.window != nil else { return }
            // One redraw at a time: the next is asked for once the last has been done.
            guard redraws.seen != asked else { return }
            if asked >= 0 { if request == nil { redrawn.before += 1 } else { redrawn.after += 1 } }
            asked = redraws.seen
            redraws.count += 1
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
    }

    /// Back from one title, then Play on the next before the first has slid away. The destination hands over the newest
    /// title whichever one SwiftUI names, so this holds only if SwiftUI never asks for the page that is leaving. If it did,
    /// that page would turn into the new title, could spend its launch request, and would take it away when it goes.
    @Test(arguments: Opener.allCases)
    func aPageSlidingAwayNeverTurnsIntoTheNextTitle(opener: Opener) async throws {
        let rounds = try await backAndPlayTheNext(opener)
        for round in rounds {
            #expect(round.isOpen, "the new title never opened or never did its action, \(round)")
            #expect(round.left.count == 1, "more than the page that slid away was worked out for its title, \(round)")
            #expect(!round.turned, "the page that slid away turned into the next title, \(round)")
            // Only a page of the new title can use its request, so one page of it, and not the one that left, is the one that stays.
            #expect(round.opened.count == 1 && round.opened.isDisjoint(with: round.left), "\(round)")
            #expect(round.isStillAsked, "the page that slid away took the new title with it, \(round)")
        }
        let slid = rounds.filter(\.isSliding)
        #expect(!slid.isEmpty, "no page was still sliding away at the press, so nothing was tested")
        #expect(slid.contains { $0.redrawn.after > 0 }, "the page behind was never redrawn between the press and the end of a slide, so that was not tested")
    }

    /// The control for the test above: the same walk with a page that does turn. If this finds nothing, a page that slides
    /// away is no longer worked out at all here, and the test above says nothing.
    @Test(arguments: Opener.allCases)
    func aPageMadeToTurnWhileItSlidesAwayIsNoticed(opener: Opener) async throws {
        // These pages follow every new title, so one left over from the round before would turn too: only a round with one page counts.
        let slid = try await backAndPlayTheNext(opener, looksUpTheNewest: true).filter { $0.isSliding && $0.left.count == 1 }
        try #require(!slid.isEmpty, "no page was alone and still sliding away at the press, so nothing was tested")
        #expect(slid.contains { $0.turned || $0.opened.count > 1 }, "a page made to turn was not noticed: \(slid)")
    }

    private struct Slide {
        let gap: Int, isSliding: Bool, isOpen: Bool, isStillAsked: Bool, turned: Bool, redrawn: (before: Int, after: Int)
        /// The pages worked out for the title that left, and for the next one.
        let left: Set<UUID>, opened: Set<UUID>
    }

    private func backAndPlayTheNext(_ opener: Opener, looksUpTheNewest: Bool = false) async throws -> [Slide] {
        let base = Int.random(in: 610_000...690_000), names = ["Salt Road", "North Pier", "Tin Harbour", "Low Meadow", "Glass Quay", "Ash Lane"]
        let session = URLProtocolHarness.makeSession { request in
            let url = try #require(request.url)
            let id = url.pathComponents.count == 4 ? Int(url.lastPathComponent) : nil
            let name = id.flatMap { names.indices.contains($0 - base) ? names[$0 - base] : nil }
            let body = name.map { """
                {"id": \(id ?? 0), "title": "\($0)", "release_date": "2021-03-01", "runtime": 98, "overview": "A fixture title.",
                 "genres": [{"id": 18, "name": "Drama"}], "vote_average": 7.0, "external_ids": {"imdb_id": "tt6\(id ?? 0)"}}
                """ } ?? #"{"status_message": "not in fixture"}"#
            let response = try #require(HTTPURLResponse(url: url, statusCode: name == nil ? 404 : 200, httpVersion: nil,
                                                        headerFields: ["Content-Type": "application/json"]))
            return (response, Data(body.utf8))
        }
        let state = IsolatedAppState.make()
        try await state.settingsManager.setString(key: SettingsKeys.tmdbApiKey, value: "fixture-not-a-key")
        state.selectedTab = opener == .home ? .discover : .search
        let redraws = Redraws()
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            NavigationStack { Behind(opener: opener, redraws: redraws, looksUpTheNewest: looksUpTheNewest) }
                .environment(state)
                .environment(\.metadataSession, session)
                .environment(\.artworkDemandSuspended, true)
                .environment(\.scenePhase, .active),
            width: 1_100, height: 900)
        defer { host.close() }
        func until(_ seconds: Int, _ condition: () -> Bool) async -> Bool {
            await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(seconds), condition)
        }
        func stack(_ controller: UIViewController?) -> UINavigationController? {
            guard let controller else { return nil }
            return controller as? UINavigationController ?? controller.children.lazy.compactMap(stack).first
        }
        func texts(_ page: UIViewController) -> [String] { page.viewIfLoaded.map(SwiftUIViewDiagnosticHost.collectText) ?? [] }

        try #require(await until(20) { host.accessibleText().contains("Behind 0") })
        let navigation = try #require(stack(host.rootView.window?.rootViewController))
        var rounds: [Slide] = []
        for (round, gap) in [20, 80, 160].enumerated() {
            let old = 2 * round, new = old + 1
            let titles = [old, new].map { MediaPreview(id: "movie-tmdb-\(base + $0)", type: .movie, title: names[$0], tmdbId: base + $0) }
            opener.open(titles[0], .none, in: state)
            try #require(await until(60) { navigation.viewControllers.count == 2 && navigation.transitionCoordinator == nil
                && navigation.topViewController.map { texts($0).contains { $0.contains(names[old]) } } == true }, "\(host.accessibleText())")
            let leaving = try #require(navigation.topViewController)

            opener.goBack(in: state)
            let clock = ContinuousClock(), late = clock.now + .seconds(20)
            while navigation.viewControllers.count > 1, clock.now < late { try await Task.sleep(for: .milliseconds(1)) }
            try #require(navigation.viewControllers.count == 1, "Back never arrived")
            let watch = LeavingPage(leaving, of: titles[0].id, redraws: redraws)
            defer { watch.stop() }
            try #require(!watch.pages.isEmpty, "the page of \(names[old]) was never noted, so nothing would be tested")
            try await Task.sleep(for: .milliseconds(gap))
            // Back has arrived, so the page is no longer the stack's own, and it is still on screen: it is sliding away.
            let isSliding = navigation.viewControllers.count == 1 && leaving.viewIfLoaded?.window != nil
            opener.open(titles[1], .playBestCached, in: state)
            let request = try #require(opener.request(in: state))
            watch.pressed(request)
            let isOpen = await until(60) {
                watch.look()
                return watch.isSpent && navigation.topViewController.map { page in
                    page !== leaving && texts(page).contains { $0.contains(names[new]) }
                } == true
            }
            _ = await until(5) { leaving.viewIfLoaded?.window == nil }  // watched until it is off screen, also after the next title is open
            watch.stop()
            rounds.append(Slide(gap: gap, isSliding: isSliding, isOpen: isOpen,
                                isStillAsked: opener.request(in: state) === request && navigation.viewControllers.count == 2,
                                turned: watch.turned, redrawn: watch.redrawn,
                                left: Set(watch.pages.keys), opened: LeavingPage.pages(of: titles[1].id)))
            let done = rounds[round]
            print("TITLE AFTER BACK \(opener) control=\(looksUpTheNewest) gap=\(gap) sliding=\(isSliding)",
                  "redrawn=\(done.redrawn.before)+\(done.redrawn.after) turned=\(done.turned) spent=\(watch.isSpent)",
                  "pages=\(done.left.count)+\(done.opened.count)")

            opener.goBack(in: state)
            try #require(await until(20) { navigation.viewControllers.count == 1 && navigation.transitionCoordinator == nil })
        }
        return rounds
    }
    #endif
}
