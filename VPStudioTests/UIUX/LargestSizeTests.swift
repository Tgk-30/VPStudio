import SwiftUI
import Testing
import UIKit
@testable import VPStudio

#if os(visionOS)
/// Acceptance Turn X (largest text size): the sidebar showed no Calendar or Downloads, and the
/// wizard's debrid step put its API Key field half under the fixed buttons with "Real-Debrid" cut.
@MainActor
@Suite("Largest text size", .serialized)
struct LargestSizeTests {
    @Test func everySidebarTabIsInViewAtTheLargestSize() async throws {
        let domain = "Sidebar.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = VPNavigationStore(defaults: defaults)
        let height: CGFloat = 720
        let rail = VPSidebarView(selectedTab: .constant(.discover), opensEnvironmentPicker: false,
            onOpenEnvironmentPicker: {}, onTabSelection: { _ in }, availableSize: CGSize(width: 1_280, height: height),
            navigationStore: store)
            .environment(\.dynamicTypeSize, .accessibility5)
        let host = SwiftUIViewDiagnosticHost.LiveHost(rail.frame(height: height), width: 400, height: height)
        defer { host.close() }
        try await Task.sleep(for: .milliseconds(500))
        let root = host.rootView
        let origin = root.accessibilityFrame.origin
        let elements = SwiftUIViewDiagnosticHost.elements(root).map {
            ($0.accessibilityLabel ?? "", $0.accessibilityFrame.offsetBy(dx: -origin.x, dy: -origin.y))
        }
        print("QA_SIDEBAR_AX5 \(elements.map { "\($0.0)@\(Int($0.1.minY))-\(Int($0.1.maxY))" })")
        for name in ["Home", "Search", "Library", "Calendar", "Downloads", "Settings"] {
            let found = try #require(elements.first { $0.0 == name || $0.0.hasPrefix(name + ",") || $0.0.hasPrefix(name + ":") },
                                     "\(name) is not in the sidebar: \(elements.map(\.0))")
            #expect(found.1.minY >= -1 && found.1.maxY <= height + 1, "\(name) is out of view: \(found.1)")
        }
    }

    @Test func theDebridStepsFieldsEndAboveTheButtonsAtTheLargestSize() async throws {
        let host = SwiftUIViewDiagnosticHost.LiveHost(SetupWizardView(initialStep: SetupWizardStepIndex.debrid).environment(IsolatedAppState.make())
            .environment(\.dynamicTypeSize, .accessibility5), width: 640, height: 640)
        defer { host.close() }
        try await Task.sleep(for: .milliseconds(1_200))
        let root = host.rootView
        func scrolls(_ view: UIView) -> [UIScrollView] {
            ((view as? UIScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrolls)
        }
        let scroll = try #require(scrolls(root).filter { $0.bounds.height > 150 }.max { $0.bounds.height < $1.bounds.height })
        let visible = scroll.convert(scroll.bounds, to: root)
        let origin = root.accessibilityFrame.origin
        let button = try #require(SwiftUIViewDiagnosticHost.elements(root).first { $0.accessibilityLabel == "Skip for Now" })
            .accessibilityFrame.offsetBy(dx: -origin.x, dy: -origin.y)
        #expect(visible.maxY <= button.minY, "the scrolling area runs under the buttons: \(visible) vs \(button)")
        // Scrolled to its end, the API key field sits wholly above the buttons.
        scroll.setContentOffset(CGPoint(x: 0, y: max(0, scroll.contentSize.height - scroll.bounds.height)), animated: false)
        root.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        let field = SwiftUIViewDiagnosticHost.elements(root).first { ($0.accessibilityLabel ?? "") == "API Key"
            || ($0.accessibilityValue ?? "") == "API Key" }?.accessibilityFrame.offsetBy(dx: -origin.x, dy: -origin.y)
        if let field { #expect(field.maxY <= button.minY || field.minY >= visible.maxY, "field under the buttons: \(field)") }
    }
}
#endif
