#if os(visionOS)
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

/// U76 on a mounted page: a title from a lower shelf, then Back. In the app Home went from 0 to 537 points.
@MainActor
@Suite("Home stands still through a title", .serialized, .timeLimit(.minutes(1)))
struct HomeStandsStillTests {
    @Observable final class Page {
        var path: [String] = []
        var hasContinueWatching: Bool
        var goTo: DiscoverHomeSection?
        init(hasContinueWatching: Bool) { self.hasContinueWatching = hasContinueWatching }

        var shelves: [DiscoverHomeSection] {
            [.featured] + (hasContinueWatching ? [.continueWatching] : [])
                + ["popular", "new", "top", "more", "last", "end"].map { .catalog($0) }
        }
    }
    private static let rowHeight: CGFloat = 320

    private struct Home: View {
        @Bindable var page: Page
        let viewport: DiscoverHomeViewport

        var body: some View {
            NavigationStack(path: $page.path) {
                ScrollViewReader { reader in
                    ScrollView {
                        DiscoverHomeColumn {
                            Color.clear.frame(height: 1).id(DiscoverHomeSection.heading)
                            DiscoverHomeShelfStack(sections: page.shelves) { section in
                                Text(HomeStandsStillTests.name(section)).frame(height: HomeStandsStillTests.rowHeight)
                            }
                        }
                    }
                    .modifier(DiscoverHomeViewportRetention(viewport: viewport, sections: [.heading] + page.shelves,
                                                            disabled: false))
                    .onChange(of: page.goTo) { _, row in if let row { reader.scrollTo(row, anchor: .top) } }
                }
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(for: String.self) { Text($0) }
            }
        }
    }

    nonisolated private static func name(_ section: DiscoverHomeSection) -> String { "Row \(section)" }

    private func scrollView(_ view: UIView) -> UIScrollView? {
        (view as? UIScrollView) ?? view.subviews.lazy.compactMap { scrollView($0) }.first
    }

    private func offset(_ host: SwiftUIViewDiagnosticHost.LiveHost) -> CGFloat? {
        scrollView(host.rootView).map { $0.contentOffset.y + $0.adjustedContentInset.top }
    }

    /// The middle of a row in the window; nil while it is not drawn.
    private func place(of section: DiscoverHomeSection, in host: SwiftUIViewDiagnosticHost.LiveHost) -> CGFloat? {
        SwiftUIViewDiagnosticHost.elements(host.rootView)
            .first { $0.accessibilityLabel == Self.name(section) }?.accessibilityFrame.midY
    }

    /// As the app does it: the shelf is noted and the title pushed. `behind` is what changes on Home meanwhile.
    private func openATitle(from section: DiscoverHomeSection, _ page: Page, _ viewport: DiscoverHomeViewport,
                            _ host: SwiftUIViewDiagnosticHost.LiveHost, behind: () -> Void, atBack: () -> Void) async throws {
        viewport.remember(section, in: [.heading] + page.shelves)
        page.path = ["A film"]
        behind()
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains("A film") }, "no page was pushed")
        try await Task.sleep(for: .milliseconds(700))
        page.path = []
        atBack()
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { !host.accessibleText().contains("A film") }, "the pushed page stayed")
        try await Task.sleep(for: .milliseconds(700))
    }

    @Test func backFromATitleLeavesHomeWhereItWas() async throws {
        let page = Page(hasContinueWatching: true), viewport = DiscoverHomeViewport()
        let host = SwiftUIViewDiagnosticHost.LiveHost(Home(page: page, viewport: viewport), width: 900, height: 700)
        defer { host.close() }
        // The column is lazy: its height is a guess from the rows built so far. What counts is that Home has room to move.
        try #require(await SwiftUIViewDiagnosticHost.waitUntil {
            scrollView(host.rootView).map { $0.contentSize.height - $0.bounds.height > 100 } == true
        }, "a page that cannot scroll says nothing by standing still")
        let before = try #require(offset(host))

        // The server's shelf is away while the title is open.
        try await openATitle(from: .catalog("popular"), page, viewport, host,
                             behind: { page.hasContinueWatching = false }, atBack: { page.hasContinueWatching = true })
        let after = try #require(offset(host))
        print("U76_BACK before=\(before) after=\(after)")
        #expect(abs(after - before) <= 1, "Back moved Home from \(before) to \(after)")
    }

    /// The first film ever, opened from a lower shelf: Continue Watching is new above the viewer. SwiftUI may hold the
    /// row at the top or let it go down by that one shelf; Home itself must not go to the row that was pressed.
    @Test func aNewShelfAboveNeverSendsAScrolledHomeToThePressedRow() async throws {
        let page = Page(hasContinueWatching: false), viewport = DiscoverHomeViewport()
        let host = SwiftUIViewDiagnosticHost.LiveHost(Home(page: page, viewport: viewport), width: 900, height: 1_200)
        defer { host.close() }
        let first = DiscoverHomeSection.catalog("top"), pressed = DiscoverHomeSection.catalog("more")
        let shelf = Self.rowHeight + DiscoverLayoutPolicy.homeColumnSpacing
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { place(of: .featured, in: host) != nil })
        page.goTo = first
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { offset(host).map { $0 > 500 } == true },
                     "Home was not scrolled")
        try await Task.sleep(for: .milliseconds(500))
        let before = try #require(place(of: pressed, in: host))

        try await openATitle(from: pressed, page, viewport, host, behind: { page.hasContinueWatching = true }, atBack: {})
        let after = try #require(place(of: pressed, in: host), "the pressed row is out of sight: \(host.accessibleText())")
        print("U76_NEW_SHELF before=\(before) after=\(after) shelf=\(shelf)")
        #expect(abs(after - before) <= 2 || abs(after - before - shelf) <= 2,
                "the pressed row went from \(before) to \(after); one shelf is \(shelf)")
    }
}
#endif
