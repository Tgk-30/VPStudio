import SwiftUI
import Testing
import UIKit
@testable import VPStudio

#if os(visionOS)
/// Acceptance Turn X (candidate 63, one session at the largest text size): navigation became a
/// sidebar showing Home, Search, Library, Settings and Environments only, with no Calendar or
/// Downloads in view, so a person could not reach them without scrolling a rail that gives no sign
/// that it scrolls. The real sidebar is mounted at the window's size, at the standard and the
/// largest text size; every tab must be drawn inside the visible rail. EXPECTED RED at
/// accessibility5 until the UI lane's batch 3 lands.
@MainActor
@Suite("Sidebar at the largest text size", .serialized)
struct SidebarLargestTextReachTests {
    private func store() throws -> (VPNavigationStore, () -> Void) {
        let name = "sidebar-reach-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        return (VPNavigationStore(defaults: defaults), {
            defaults.removePersistentDomain(forName: name)
            UserDefaults.standard.removeSuite(named: name)
        })
    }

    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func everyTabIsInViewInTheSidebar(_ size: DynamicTypeSize) async throws {
        let (navigationStore, removeSuite) = try store()
        defer { removeSuite() }
        let window = CGSize(width: 1_280, height: 720)
        let rail = VPSidebarView(selectedTab: .constant(.discover), opensEnvironmentPicker: false,
            onOpenEnvironmentPicker: {}, onTabSelection: { _ in }, availableSize: window, navigationStore: navigationStore)
            .environment(IsolatedAppState.make())
            .environment(\.dynamicTypeSize, size)
            .frame(maxHeight: window.height - 24)
        let host = SwiftUIViewDiagnosticHost.LiveHost(rail, width: 400, height: window.height)
        defer { host.close() }
        // The tabs a new install shows (VPSidebarView.sidebarMainTabs), Environments and Settings.
        let names = ["Home", "Search", "Library", "Calendar", "Downloads", "Environments", "Settings"]
        func tab(_ name: String) -> NSObject? {
            SwiftUIViewDiagnosticHost.elements(host.rootView).first {
                let label = $0.accessibilityLabel ?? ""
                return (label == name || label.hasPrefix(name + ":") || label.hasPrefix(name + ",")) && $0.accessibilityTraits.contains(.button)
            }
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { tab("Home") != nil }, "\(size): no sidebar: \(host.accessibleText())")
        let origin = host.rootView.accessibilityFrame.origin
        let visible = host.rootView.bounds
        var report: [String] = []
        var unreachable: [String] = []
        for name in names {
            guard let element = tab(name) else { unreachable.append("\(name): not in the rail"); continue }
            let frame = element.accessibilityFrame.offsetBy(dx: -origin.x, dy: -origin.y)
            report.append("\(name) \(frame)")
            if !visible.contains(frame) { unreachable.append("\(name) at \(frame), outside \(visible.size)") }
        }
        #expect(unreachable.isEmpty, "\(size): tabs out of view: \(unreachable); all: \(report); shown: \(host.accessibleText())")
    }
}
#endif
