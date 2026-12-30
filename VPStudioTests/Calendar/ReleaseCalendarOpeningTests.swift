#if os(visionOS)
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

/// U70: Calendar opened with the window's edge through the month and its buttons.
@MainActor
@Suite("Where Calendar opens", .serialized, .timeLimit(.minutes(1)))
struct ReleaseCalendarOpeningTests {
    private typealias Span = ReleaseCalendarOpening.Span

    /// What the edge at the top cuts, for every week today can be in and rows from a bare day to two previews.
    @Test(arguments: [CGFloat(560), 780, 1_000])
    func theMonthRowIsWholeOrGoneAndTodayIsSeen(viewport: CGFloat) {
        let month = Span(top: 236, bottom: 330)
        for height in stride(from: CGFloat(60), through: 320, by: 20) {
            for index in 0..<6 {
                let top = 380 + CGFloat(index) * (height + 8), week = Span(top: top, bottom: top + height)
                let offset = ReleaseCalendarOpening.offset(viewport: viewport, month: month, week: week)
                let place = "\(viewport) high, week \(index + 1), rows of \(height): \(offset)"
                #expect(offset <= month.top - 16 || offset >= month.bottom, "the edge cuts the month row, \(place)")
                #expect(week.top >= offset && week.top + 60 <= offset + viewport, "today's number is out of view, \(place)")
            }
        }
        // Today's week is whole with the page at rest: the heading and the filters stay in sight.
        #expect(ReleaseCalendarOpening.offset(viewport: viewport, month: month, week: Span(top: 380, bottom: viewport - 16)) == 0)
        #expect(ReleaseCalendarOpening.offset(viewport: viewport, month: month, week: Span(top: 380, bottom: viewport)) == month.top - 16)
    }

    /// The rows of the real page, plain blocks for the rest. The second answer makes the weeks taller.
    @MainActor @Observable fileprivate final class Page {
        var weekHeight: CGFloat = 100
        /// Without its weeks the page has a ring in their place, as while it loads.
        var hasWeeks = true
        var hasDay = true
        var path: [String] = []
        var shows = false
        var opening = ReleaseCalendarOpening()
        /// Goes to the chosen day's panel, as the real page's own reader does.
        @ObservationIgnored var reveal: (() -> Void)?
    }

    private struct Calendar: View {
        @Bindable var page: Page
        var body: some View {
            GeometryReader { geometry in
                ScrollViewReader { scroll in
                    ScrollView {
                        VStack(spacing: VPSpace.normal) {
                            Color.gray.frame(height: 220)
                            Color.blue.frame(height: 94).calendarPlace(\.monthRow, in: $page.opening)
                            if page.hasWeeks {
                                VStack(spacing: 8) {
                                    ForEach(0..<5) { week in
                                        Color.gray.frame(height: page.weekHeight).background {
                                            if week == 3 { Color.clear.calendarPlace(\.todaysWeek, in: $page.opening) }
                                        }
                                    }
                                }
                            } else {
                                Color.gray.frame(height: 220)
                            }
                            if page.hasDay { Color.gray.frame(height: 700).id("day") }
                        }
                        .coordinateSpace(.named(ReleaseCalendarOpening.space))
                    }
                    .modifier(ReleaseCalendarOpeningScroll(opening: $page.opening, viewport: geometry.size.height, shows: page.shows))
                    .onAppear { page.reveal = { scroll.scrollTo("day", anchor: .top) } }
                }
            }
        }
    }

    /// Calendar opens a title on the same stack.
    private struct Stack: View {
        @Bindable var page: Page
        var body: some View {
            NavigationStack(path: $page.path) {
                Calendar(page: page).toolbar(.hidden, for: .navigationBar)
                    .navigationDestination(for: String.self) { Text($0) }
            }
        }
    }

    private func scrollView(_ view: UIView) -> UIScrollView? {
        (view as? UIScrollView) ?? view.subviews.lazy.compactMap { scrollView($0) }.first
    }

    @Test func backFromATitleKeepsTheViewersPlace() async throws {
        let page = Page()
        page.shows = true
        let host = SwiftUIViewDiagnosticHost.LiveHost(Stack(page: page), width: 900, height: 780)
        defer { host.close() }
        func offset() -> CGFloat? { scrollView(host.rootView).map { $0.contentOffset.y + $0.adjustedContentInset.top } }
        let opened = await SwiftUIViewDiagnosticHost.waitUntil { offset().map { $0 > 100 } == true }
        try #require(opened, "the page did not open at the month row: \(String(describing: offset()))")
        let opening = try #require(offset())
        // The viewer chooses a day, in the order of a day's tile: the page is theirs, then it goes to the day's panel. An
        // offset set on the scroll view itself is no viewer's scroll: SwiftUI put the page back to its opening place, and
        // the test compared that place with itself (mistake builds of 98).
        page.opening.isOver = true
        page.reveal?()
        let moved = await SwiftUIViewDiagnosticHost.waitUntil { offset().map { $0 >= opening + 150 } == true }
        try #require(moved, "the page did not go to the day: opened at \(opening), now \(String(describing: offset()))")
        try await Task.sleep(for: .milliseconds(300))
        let place = try #require(offset())
        try #require(place >= opening + 150, "the page did not stay at the day: opened at \(opening), now \(place)")
        page.path = ["A film"]
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains("A film") }, "no page was pushed")
        try await Task.sleep(for: .milliseconds(700))
        page.path = []
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { !host.accessibleText().contains("A film") }, "the pushed page stayed")
        try await Task.sleep(for: .milliseconds(700))
        let after = try #require(offset())
        print("U70_BACK opened=\(opening) before=\(place) after=\(after)")
        #expect(abs(after - place) <= 1, "Back moved the page from \(place) to \(after)")
    }

    /// U75: a move that SwiftUI does not count as a scroll by hand, here one made on the scroll view itself. The page still
    /// counted as opening, and the second answer took it back to its opening place; in the app Back from a title did, over 663
    /// points. Opened at the month row, and at the very top, where nothing had to be moved.
    @Test(arguments: [(CGFloat(100), CGFloat(220)), (60, 0)])
    func aMoveThatIsNoScrollByHandIsKeptToo(week: CGFloat, opens: CGFloat) async throws {
        let page = Page()
        page.weekHeight = week
        page.shows = true
        let host = SwiftUIViewDiagnosticHost.LiveHost(Stack(page: page), width: 900, height: 780)
        defer { host.close() }
        func offset() -> CGFloat { scrollView(host.rootView).map { $0.contentOffset.y + $0.adjustedContentInset.top } ?? -1 }
        let opened = await SwiftUIViewDiagnosticHost.waitUntil { page.opening.todaysWeek != nil && abs(offset() - opens) <= 1 }
        try #require(opened, "the page opened at \(offset()), not \(opens)")
        try await Task.sleep(for: .milliseconds(300))
        let scroll = try #require(scrollView(host.rootView))
        scroll.setContentOffset(CGPoint(x: 0, y: scroll.contentOffset.y + 300), animated: false)
        let place = opens + 300
        try #require(abs(offset() - place) <= 1, "the page is too short for this test: \(offset())")
        try await Task.sleep(for: .milliseconds(300))
        #expect(abs(offset() - place) <= 1, "the page was put back to \(offset())")
        // The second answer: from here on the page is the viewer's.
        page.weekHeight = week + 40
        try await Task.sleep(for: .milliseconds(300))
        #expect(abs(offset() - place) <= 1, "the second answer moved the page to \(offset())")
        page.path = ["A film"]
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains("A film") }, "no page was pushed")
        try await Task.sleep(for: .milliseconds(700))
        page.path = []
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { !host.accessibleText().contains("A film") }, "the pushed page stayed")
        try await Task.sleep(for: .milliseconds(700))
        print("U75_BACK opens=\(opens) place=\(place) after=\(offset()) over=\(page.opening.isOver)")
        #expect(abs(offset() - place) <= 1, "Back moved the page to \(offset())")
    }

    /// Calendar's page is short at first: a ring stands where the weeks will be, or the chosen day's panel is not in yet, and the
    /// page can go no further than its end. It goes on to the month row when the rest comes.
    @Test(arguments: [false, true]) func aPageThatStartsShortStillGoesToTheMonthRow(hasWeeks: Bool) async throws {
        let page = Page()
        page.hasWeeks = hasWeeks
        page.hasDay = false
        page.shows = true
        let host = SwiftUIViewDiagnosticHost.LiveHost(Calendar(page: page), width: 900, height: 780)
        defer { host.close() }
        func offset() -> CGFloat { scrollView(host.rootView).map { $0.contentOffset.y + $0.adjustedContentInset.top } ?? -1 }
        let short = await SwiftUIViewDiagnosticHost.waitUntil {
            page.opening.monthRow != nil && (page.opening.todaysWeek != nil) == hasWeeks && (hasWeeks ? offset() > 20 : offset() == 0)
        }
        try #require(short, "the short page stands at \(offset())")
        try await Task.sleep(for: .milliseconds(300))
        let end = offset()
        try #require(end < 200, "the page is not short: \(end)")
        page.hasWeeks = true
        page.hasDay = true
        let opened = await SwiftUIViewDiagnosticHost.waitUntil { abs(offset() - 220) <= 1 }
        #expect(opened, "the page stayed at \(offset()), from \(end)")
        try await Task.sleep(for: .milliseconds(300))
        print("U70_SHORT weeks=\(hasWeeks) end=\(end) after=\(offset()) over=\(page.opening.isOver)")
        #expect(abs(offset() - 220) <= 1, "the page left the month row: \(offset())")
        #expect(!page.opening.isOver, "the page's own growth was taken for a scroll")
    }

    @Test func aPageTooShortForThePlaceStandsAtItsEnd() {
        typealias Stand = ReleaseCalendarOpeningScroll.Stand
        let room = Stand.Room(content: CGSize(width: 900, height: 1_600), container: CGSize(width: 900, height: 780), insets: EdgeInsets())
        #expect(Stand(y: 220, room: room).isAt(220) && !Stand(y: 230, room: room).isAt(220))
        #expect(Stand(y: 820, room: room).isAt(1_000), "the end of a page that is too short")
        #expect(!Stand(y: 700, room: room).isAt(1_000))
    }

    @Test func thePageIsPutRightAfterEachAnswerUntilTheViewerMovesIt() async throws {
        let page = Page()
        let host = SwiftUIViewDiagnosticHost.LiveHost(Calendar(page: page), width: 900, height: 780)
        defer { host.close() }
        let scroll = try #require(scrollView(host.rootView))
        func offset() -> CGFloat { scroll.contentOffset.y + scroll.adjustedContentInset.top }
        #expect(offset() == 0, "nothing is loaded yet")
        page.shows = true
        // Month row at 236. Today's row, the fourth, begins at 346 + 3 x 108 = 670 and ends at 770, too close to the edge.
        let first = await SwiftUIViewDiagnosticHost.waitUntil { abs(offset() - 220) <= 1 }
        #expect(first, "the month row is not whole at the top: \(offset())")
        page.weekHeight = 210
        // Now it begins at 1000 and ends at 1210, below a window that shows the month row: today's week whole.
        let viewport = scroll.bounds.height - scroll.adjustedContentInset.top - scroll.adjustedContentInset.bottom
        let wholeWeek = 1_210 + 16 - viewport
        let second = await SwiftUIViewDiagnosticHost.waitUntil { abs(offset() - wholeWeek) <= 1 }
        #expect(second, "the page did not follow the second answer: \(offset())")
        page.opening.isOver = true
        page.weekHeight = 120
        try await Task.sleep(for: .milliseconds(300))
        #expect(abs(offset() - wholeWeek) <= 1, "the page moved under the viewer: \(offset())")
    }
}
#endif
