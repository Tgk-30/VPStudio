import SwiftUI
import Testing
import UIKit
@testable import VPStudio

#if os(visionOS)
/// At the largest text size a setup step can be taller than the sheet. Its
/// navigation button must stay on screen and clear of the step's text, with the
/// step scrolling above it, so nobody gets stuck on a page they can't leave.
@MainActor
@Suite("Setup wizard at large text sizes", .serialized)
struct SetupWizardLargeTextTests {
    @Test(arguments: [(0, "Get Started"), (1, "Skip for Now"), (2, "Skip for Now"), (4, "Start Exploring")])
    func theNavigationButtonStaysReachableAtTheLargestTextSize(step: Int, button: String) async throws {
        let database = try DatabaseManager(inMemoryNamed: "setup-large-text-\(UUID().uuidString)")
        try await database.migrate()
        let state = AppState(database: database, secretStore: TestSecretStore())
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            SetupWizardView(initialStep: step).environment(state)
                .environment(\.dynamicTypeSize, .accessibility5),
            width: 640, height: 560)
        defer { host.close() }
        try? await Task.sleep(for: .milliseconds(1_200))

        let root = host.rootView
        // Accessibility frames are in screen space; the host view's own frame
        // there is the origin for window coordinates.
        let window = root.bounds
        func frames() -> [(label: String, frame: CGRect)] {
            let origin = root.accessibilityFrame.origin
            return SwiftUIViewDiagnosticHost.elements(root).map { element in
                (element.accessibilityLabel ?? "", element.accessibilityFrame.offsetBy(dx: -origin.x, dy: -origin.y))
            }
        }
        let navigation = ["Get Started", "Back", "Skip for Now", "Continue", "Start Exploring"]
        for element in frames() where navigation.contains(element.label) || element.label == "Exit Setup" {
            #expect(element.frame.height >= 60 && element.frame.width >= 60,
                    "\(element.label) needs a full target: \(element.frame)")
        }
        let target = try #require(frames().first { $0.label.hasPrefix(button) }, "\(button) missing: \(frames().map(\.label))")
        #expect(window.insetBy(dx: -1, dy: -1).contains(target.frame), "\(button) at \(target.frame) is outside \(window)")

        // Bring the end of the step into view, the way a person would scroll.
        for scroll in Self.scrollViews(in: root) where scroll.contentSize.height > scroll.bounds.height {
            scroll.setContentOffset(CGPoint(x: 0, y: scroll.contentSize.height - scroll.bounds.height), animated: false)
        }
        root.layoutIfNeeded()
        try? await Task.sleep(for: .milliseconds(400))
        let scrolled = try #require(frames().first { $0.label.hasPrefix(button) })
        let colliding = frames().filter { element in
            !navigation.contains { element.label.hasPrefix($0) } && !element.label.isEmpty
                && element.frame.maxY > scrolled.frame.minY + 1
        }
        #expect(colliding.isEmpty, "step \(step): text runs into or below \(button): \(colliding)")
        print("QA_SETUP_LARGE_TEXT step=\(step) button=\(scrolled.frame) window=\(window)")
    }

    private static func scrollViews(in view: UIView) -> [UIScrollView] {
        ((view as? UIScrollView).map { [$0] } ?? []) + view.subviews.flatMap { scrollViews(in: $0) }
    }
}
#endif
