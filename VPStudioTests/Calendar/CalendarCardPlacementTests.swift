import SwiftUI
import Testing
import UIKit
@testable import VPStudio

#if os(visionOS)
/// Acceptance Turn Y: with no catalogue, Calendar's "Connect a movie and TV catalog" card filled
/// only the left third of the window. Mounted in its navigation stack at the main window's
/// default width (1280), at the standard size and at accessibility5.
@MainActor
@Suite("Calendar's state card placement", .serialized)
struct CalendarCardPlacementTests {
    @Test(arguments: [false, true])
    func theNoCatalogCardIsCentredInThePage(largest: Bool) async throws {
        let state = IsolatedAppState.make()
        state.isBootstrapping = false
        state.selectedTab = .calendar
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack { ReleaseCalendarView() }
            .environment(state).environment(\.scenePhase, .active)
            .dynamicTypeSize(largest ? .accessibility5 : .large), width: 1_280, height: 780)
        defer { host.close() }
        func card() -> CGRect? {
            SwiftUIViewDiagnosticHost.elements(host.rootView).first {
                ($0.accessibilityLabel ?? "").contains(ReleaseCalendarCopy.needsCatalog)
            }?.accessibilityFrame
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(6)) { card() != nil },
                     "no catalogue card: \(host.accessibleText())")
        let frame = try #require(card())
        let page = UIAccessibility.convertToScreenCoordinates(host.rootView.bounds, in: host.rootView)
        #expect(abs(frame.midX - page.midX) <= 24,
                "the card is not centred: card \(frame), page \(page)")
        #expect(frame.minX - page.minX > page.width / 6,
                "the card starts at the page's leading edge: card \(frame), page \(page)")
    }
}
#endif
