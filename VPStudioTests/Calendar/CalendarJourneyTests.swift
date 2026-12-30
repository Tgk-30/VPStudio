import SwiftUI
import Testing
import UIKit
@testable import VPStudio

#if os(visionOS)
/// Journey J25: the Calendar said "Followed episodes and movie releases" while listing films
/// nobody followed, and opened at the top of the month with today's week off screen.
@MainActor
@Suite("Calendar journey", .serialized)
struct CalendarJourneyTests {
    @Test func theSubtitleSaysWhatIsListed() async throws {
        let state = IsolatedAppState.make()
        state.isBootstrapping = false
        state.selectedTab = .calendar
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack { ReleaseCalendarView() }
            .environment(state).environment(\.scenePhase, .active), width: 1_200, height: 1_000)
        defer { host.close() }
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) {
            host.accessibleText().contains { $0.contains(ReleaseCalendarCopy.subtitle) }
        }, "\(host.accessibleText())")
        #expect(!host.accessibleText().contains { $0.contains("Followed episodes and movie releases") })
    }

    /// J22: the type and year line sits directly under a one-line title, and neighbouring
    /// cards keep one caption height with the gap at the bottom.
    @Test func posterCaptionsKeepTheFactsUnderTheTitle() async throws {
        let short = MediaPreview(id: "movie-tmdb-9301", type: .movie, title: "Up", year: 2009)
        let long = MediaPreview(id: "movie-tmdb-9302", type: .movie, title: "A Considerably Longer Title For Two Lines", year: 1988)
        let host = SwiftUIViewDiagnosticHost.LiveHost(HStack(alignment: .top, spacing: 20) {
            MediaCardView(item: short)
            MediaCardView(item: long)
        }.environment(\.secureArtworkRequestPool, NoNetworkHarness.artworkPool()), width: 600, height: 600)
        defer { host.close() }
        let root = host.rootView
        func frame(_ label: String) -> CGRect? {
            let origin = root.accessibilityFrame.origin
            return SwiftUIViewDiagnosticHost.elements(root).first { ($0.accessibilityLabel ?? "").hasPrefix(label) }?
                .accessibilityFrame.offsetBy(dx: -origin.x, dy: -origin.y)
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { frame("Movie · 2009") != nil }, "\(host.accessibleText())")
        let title = try #require(frame("Up")), facts = try #require(frame("Movie · 2009"))
        print("JOURNEY_CAPTION title=\(title) facts=\(facts)")
        #expect(facts.minY - title.maxY <= 10, "a gap of \(facts.minY - title.maxY) pt between the title and its facts")
        for size in [DynamicTypeSize.large] {
            let a = try #require(ImageRenderer(content: MediaCardView(item: short).environment(\.dynamicTypeSize, size)).cgImage)
            let b = try #require(ImageRenderer(content: MediaCardView(item: long).environment(\.dynamicTypeSize, size)).cgImage)
            #expect(a.height == b.height, "captions change the card height: \(a.height) vs \(b.height)")
        }
    }

    /// J17: "Watch Orders" (and "All Services") are text links in the rows' "See All ›" style,
    /// not large dark buttons, beside a heading in the poster rows' style.
    @Test func theServiceShelfUsesRowHeadingAndTextLinks() async throws {
        let browser = ServiceBrowser(region: .canada, tmdb: nil, guides: FranchiseDirectory(session: NoNetworkHarness.session()))
        let host = SwiftUIViewDiagnosticHost.LiveHost(ServiceShelf(browser: browser, configure: {}, open: { _ in })
            .environment(\.colorScheme, .dark), width: 1_200, height: 500)
        defer { host.close() }
        let root = host.rootView
        func frame(_ label: String) -> CGRect? {
            let origin = root.accessibilityFrame.origin
            return SwiftUIViewDiagnosticHost.elements(root).first { $0.accessibilityLabel == label }?
                .accessibilityFrame.offsetBy(dx: -origin.x, dy: -origin.y)
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { frame("Watch Orders") != nil }, "\(host.accessibleText())")
        let link = try #require(frame("Watch Orders"))
        let reference = SwiftUIViewDiagnosticHost.LiveHost(VPSeeAllLink(title: "Watch Orders", accessibilityLabel: "Watch Orders") {},
                                                           width: 400, height: 100)
        defer { reference.close() }
        let referenceFrame = try #require(SwiftUIViewDiagnosticHost.elements(reference.rootView).first {
            $0.accessibilityLabel == "Watch Orders" }?.accessibilityFrame)
        #expect(abs(link.width - referenceFrame.width) <= 2 && abs(link.height - referenceFrame.height) <= 2,
                "not the See All link: \(link) vs \(referenceFrame)")
        #expect(frame("Franchise Guides") != nil, "\(host.accessibleText())")
    }

    @Test func monthViewRevealsTodaysWeekOnlyForThisMonthOnceLoaded() throws {
        let today = try #require(ReleaseCalendarDay(rawValue: "2026-12-22"))
        let thisMonth = try #require(ReleaseCalendarDay(rawValue: "2026-12-01"))
        let nextMonth = try #require(ReleaseCalendarDay(rawValue: "2027-01-01"))
        #expect(ReleaseCalendarTodayReveal(ready: true, presentation: "month", today: today, displayed: thisMonth).shows)
        #expect(!ReleaseCalendarTodayReveal(ready: false, presentation: "month", today: today, displayed: thisMonth).shows)
        #expect(!ReleaseCalendarTodayReveal(ready: true, presentation: "agenda", today: today, displayed: thisMonth).shows)
        #expect(!ReleaseCalendarTodayReveal(ready: true, presentation: "month", today: today, displayed: nextMonth).shows)
    }
}
#endif
