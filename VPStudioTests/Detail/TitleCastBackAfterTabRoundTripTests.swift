#if os(visionOS)
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

/// Back from a cast member must return to the title page, also after a tab
/// round trip rebuilt the Search stack around the retained title page.
/// An ordinary behavioural check of the Back trail, not the reproduction of a
/// defect: the live landing on the results came from a press driver that sent
/// one bar-button press twice.
/// Every Back waits for a settled page on both sides: sent while the page was
/// still sliding in, it did not land within a second in a cold process.
/// There the page itself also holds the main thread, for 38 seconds on the way
/// in and 6.6 on the way out (P14). The waits outlast that, so a Back that does
/// nothing fails and a slow one is a known issue with its seconds.
@MainActor
@Suite("Back from a cast member after a tab round trip", .serialized)
struct TitleCastBackAfterTabRoundTripTests {
    private final class Ledger: @unchecked Sendable {
        private let lock = NSLock()
        private var seen: [String] = []
        func record(_ url: URL?) { lock.withLock { seen.append("\(url?.host ?? "")\(url?.path ?? "")") } }
        var requests: [String] { lock.withLock { seen } }
    }

    /// The tab switch the way ContentView does it: a path-based stack whose
    /// host is replaced (`.id`) on every tab change, the tab's content inside,
    /// and Search's retained title page as an item destination.
    private struct TabRoundTripHost: View {
        let state: AppState
        @State private var path = NavigationPath()

        var body: some View {
            NavigationStack(path: $path) {
                content(for: state.selectedTab)
            }
            .id(state.selectedTab)
            .onChange(of: state.selectedTab) { _, _ in
                if !path.isEmpty { path = NavigationPath() }
            }
        }

        @ViewBuilder
        private func content(for tab: SidebarTab) -> some View {
            if tab == .search {
                Text("Search results fixture")
                    .toolbar(.hidden, for: .navigationBar)
                    .navigationDestination(item: state.retainedBrowserDestination(.search, \.searchDetailSelection)) { item in
                        BrowserDetailHost(context: state.relatedTitleNavigation.context(for: .search), preview: item,
                                          isRetainedRoot: true)
                    }
            } else {
                Text("Home fixture")
            }
        }
    }

    private static func navigationController(in root: UIViewController?) -> UINavigationController? {
        guard let root else { return nil }
        if let navigation = root as? UINavigationController { return navigation }
        for child in root.children { if let found = navigationController(in: child) { return found } }
        return navigationController(in: root.presentedViewController)
    }

    private static func describe(_ navigation: UINavigationController?) -> String {
        guard let navigation else { return "no navigation controller" }
        let titles = navigation.viewControllers.map { $0.navigationItem.title ?? $0.title ?? "untitled" }
        return "depth \(navigation.viewControllers.count), top \"\(titles.last ?? "none")\", stack \(titles)"
    }

    /// The bar's own Back item: named after the previous page or "Back" by the
    /// system, "Back" by the light look's replacement.
    private static func backItem(in navigation: UINavigationController) -> NSObject? {
        let previous = navigation.viewControllers.dropLast().last?.navigationItem
        let names = ["Back", previous?.title, previous?.backButtonTitle].compactMap { $0 }
        return SwiftUIViewDiagnosticHost.elements(navigation.navigationBar).first {
            $0.accessibilityTraits.contains(.button) && names.contains($0.accessibilityLabel ?? "")
        }
    }

    /// One press, one action. A system bar button declines activation, and
    /// VoiceOver then taps it: the control that holds the action gets that tap.
    /// Returns how it was pressed, nil if nothing took the press.
    private static func pressOnce(_ item: NSObject) -> String? {
        if item.accessibilityActivate() { return "activated" }
        var object: NSObject? = item
        while let current = object, !(current is UIView) { object = (current as? UIAccessibilityElement)?.accessibilityContainer as? NSObject }
        guard let view = object as? UIView else { return nil }
        // Around the item first, then inside it.
        var candidates = Array(sequence(first: view, next: \.superview).prefix { !($0 is UINavigationBar) })
        var inside = view.subviews
        while let next = inside.popLast() { candidates.append(next); inside += next.subviews }
        for case let control as UIControl in candidates
        where control.isEnabled && !control.allControlEvents.isDisjoint(with: [.touchUpInside, .primaryActionTriggered]) {
            // UIKit runs a primary action on this event too; sending both would press twice.
            control.sendActions(for: .touchUpInside)
            return "tapped"
        }
        return nil
    }

    private enum Back: String { case pop, barItem }
    private static let outlastsColdProcess = Duration.seconds(90)
    /// Longer than any page change here takes when nothing holds it up.
    private static let slowBack = Duration.seconds(2)

    @Test(arguments: [false, true])
    func backFromACastMemberReturnsToTheTitlePage(afterTabRoundTrip: Bool) async throws {
        try await goBackFromACastMember(afterTabRoundTrip: afterTabRoundTrip, by: .pop)
    }

    /// The viewer's case: the cast page stands still, and one press of the
    /// bar's Back leaves it. A cold process is the interesting one, so run
    /// this test alone as well.
    @Test func onePressOfTheBarsBackLeavesASettledCastPage() async throws {
        try await goBackFromACastMember(afterTabRoundTrip: false, by: .barItem)
    }

    private func goBackFromACastMember(afterTabRoundTrip: Bool, by back: Back) async throws {
        let tmdbID = Int.random(in: 600_000...699_999)
        let personID = Int.random(in: 900_000...999_999)
        let ledger = Ledger()
        let session = URLProtocolHarness.makeSession { request in
            ledger.record(request.url)
            let url = try #require(request.url)
            var status = 200
            let body: String
            switch url.path {
            case "/3/movie/\(tmdbID)":
                body = """
                {"id": \(tmdbID), "title": "Cast Back Fixture", "release_date": "2021-03-01", "runtime": 98,
                 "overview": "A fixture title.", "genres": [{"id": 18, "name": "Drama"}], "vote_average": 7.0,
                 "external_ids": {"imdb_id": "tt6\(tmdbID)"},
                 "credits": {"cast": [{"id": \(personID), "name": "Riley Fixture", "character": "Lead"}]}}
                """
            case "/3/movie/\(tmdbID)/credits":
                body = #"{"cast":[{"id":\#(personID),"name":"Riley Fixture","character":"Lead"}]}"#
            case "/3/person/\(personID)/combined_credits":
                body = #"{"cast":[{"id":\#(tmdbID + 1),"media_type":"movie","title":"Another Fixture Film"}]}"#
            default:
                status = 404
                body = #"{"status_message": "not in fixture"}"#
            }
            let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                                        headerFields: ["Content-Type": "application/json"]))
            return (response, Data(body.utf8))
        }
        let database = try DatabaseManager(inMemoryNamed: "cast-back-\(UUID().uuidString)")
        try await database.migrate()
        // No indexers: the title page's own source search has nobody to ask.
        // Emptying the table is not enough: AppState's default indexer manager
        // seeds the built-in indexers again, and candidate 47's run showed this
        // test asking torrentio, apibay and yts (refused by the test guard).
        try await database.writeInTransaction { raw in try raw.execute(sql: "DELETE FROM indexer_configs") }
        let state = IsolatedAppState.make(database: database)
        try await state.settingsManager.setString(key: SettingsKeys.tmdbApiKey, value: "fixture-not-a-key")
        let preview = MediaPreview(id: "movie-tmdb-\(tmdbID)", type: .movie, title: "Cast Back Fixture", tmdbId: tmdbID)
        state.selectedTab = .search

        let host = SwiftUIViewDiagnosticHost.LiveHost(
            TabRoundTripHost(state: state)
                .environment(state)
                .environment(\.metadataSession, session)
                .environment(\.artworkDemandSuspended, true),
            width: 1_100, height: 1_200)
        defer { host.close() }
        func navigation() -> UINavigationController? { Self.navigationController(in: host.rootView.window?.rootViewController) }
        /// `page` is shown and no page change is running, on two polls in a row.
        func settles(_ page: () -> Bool) async -> Bool {
            var quietPolls = 0
            return await SwiftUIViewDiagnosticHost.waitUntil(timeout: Self.outlastsColdProcess) {
                quietPolls = page() && navigation()?.transitionCoordinator == nil ? quietPolls + 1 : 0
                return quietPolls >= 2
            }
        }
        func castShown() -> Bool { SwiftUIViewDiagnosticHost.elements(host.rootView).contains { $0.accessibilityLabel == "Riley Fixture" } }

        // Open the title from the results: a push onto the stack on screen.
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains("Search results fixture") })
        state.searchDetailSelection = preview
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: Self.outlastsColdProcess) { castShown() },
                     "title page cast: \(host.accessibleText()) requests \(ledger.requests)")
        if afterTabRoundTrip {
            state.selectedTab = .discover
            try #require(await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains("Home fixture") },
                         "Home: \(host.accessibleText())")
            state.selectedTab = .search
            try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: Self.outlastsColdProcess) { castShown() },
                         "title page again: \(host.accessibleText()) \(Self.describe(navigation()))")
        }
        try #require(state.searchDetailSelection == preview)
        let openingBegan = ContinuousClock.now
        try #require(host.activate("Riley Fixture"))
        try #require(await settles {
            navigation()?.topViewController?.navigationItem.title == "Riley Fixture"
                && host.accessibleText().contains("Filmography")
        }, "person page: \(Self.describe(navigation())) \(host.accessibleText())")
        let opened = ContinuousClock.now - openingBegan
        let before = Self.describe(navigation())
        let stack = try #require(navigation())
        let depth = stack.viewControllers.count

        let sent: String
        // Before the press: its work can run inside the press itself.
        let began = ContinuousClock.now
        switch back {
        case .pop:
            sent = stack.popViewController(animated: false) == nil ? "pop returned nothing" : "pop returned a page"
        case .barItem:
            let buttons = SwiftUIViewDiagnosticHost.elements(stack.navigationBar).map { $0.accessibilityLabel ?? "unnamed" }
            let item = try #require(Self.backItem(in: stack), "no Back in the bar: \(buttons), \(before)")
            sent = try #require(Self.pressOnce(item), "nothing took the press: \(item), \(before)")
        }
        let popped = await SwiftUIViewDiagnosticHost.waitUntil(timeout: Self.outlastsColdProcess) {
            navigation()?.viewControllers.count == depth - 1
        }
        let landed: Bool = if popped { await settles(castShown) } else { false }
        let took = ContinuousClock.now - began
        let after = Self.describe(navigation())
        let seen = "\(afterTabRoundTrip ? "after a tab round trip" : "fresh"), \(back.rawValue), \(sent), popped \(popped), "
            + "title page settled \(landed), Back took \(took), cast page opened in \(opened): before Back \(before); after Back \(after)"
        print("CAST_BACK \(seen)")
        #expect(navigation()?.viewControllers.count == depth - 1, "\(seen)")
        #expect(landed && castShown() && !host.accessibleText().contains("Search results fixture"), "title page not on top: \(seen)")
        if popped, landed {
            withKnownIssue("P14: Back took \(took); a cold process rebuilds the pages while the main thread waits", isIntermittent: true) {
                #expect(took < Self.slowBack)
            }
        }
        #expect(state.searchDetailSelection == preview, "selection: \(String(describing: state.searchDetailSelection?.title)); \(seen)")
        #expect(!ledger.requests.contains { !$0.hasPrefix("api.themoviedb.org") }, "\(ledger.requests)")
    }
}
#endif
