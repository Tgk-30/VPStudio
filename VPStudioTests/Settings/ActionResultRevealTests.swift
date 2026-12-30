import SwiftUI
import Testing
import UIKit
@testable import VPStudio

#if os(visionOS)
/// Batch 6 item 8: at the largest size an action's result could land below the fold with no
/// sign (Search Providers' Test Connection on 69). One rule (VPPageReveal): the result is
/// scrolled into view. Search Providers pushed in a NavigationStack at the main window's default
/// size, at both text sizes, with eight sources so the last one's row sits below the fold.
/// The tested source has no API key saved, so the check answers without sending anything.
@MainActor
@Suite("Action results come into view", .serialized)
struct ActionResultRevealTests {
    private struct Pushed<Page: View>: View {
        let page: Page
        @State private var shown = true
        var body: some View {
            NavigationStack { Text("Settings root").navigationDestination(isPresented: $shown) { page } }
        }
    }

    @Test(arguments: [false, true])
    func testConnectionsResultScrollsIntoView(largest: Bool) async throws {
        let configs = (1...8).map { index in
            IndexerConfig(id: "qa-\(index)", name: "QA Source \(index)", indexerType: .torznab,
                          baseURL: "https://torznab-\(index).invalid", apiKey: nil, isActive: true, priority: index - 1,
                          endpointPath: "/api", apiKeyTransport: .header)
        }
        let state = IsolatedAppState.make()
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            Pushed(page: IndexerSettingsView(initialConfigs: configs, disablesAutomaticTasks: true))
                .environment(state).dynamicTypeSize(largest ? .accessibility5 : .large),
            width: 1_280, height: 780)
        defer { host.close() }
        let window = UIAccessibility.convertToScreenCoordinates(host.rootView.bounds, in: host.rootView)
        func test(_ name: String) -> NSObject? {
            SwiftUIViewDiagnosticHost.elements(host.rootView).first {
                $0.accessibilityLabel == "Test connection to \(name)" && $0.accessibilityTraits.contains(.button)
            }
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { test("QA Source 8") != nil },
                     "no Test Connection for the last source: \(host.accessibleText())")
        try #require(test("QA Source 8")?.accessibilityActivate() == true)
        func result() -> CGRect? {
            SwiftUIViewDiagnosticHost.elements(host.rootView).first {
                ($0.accessibilityLabel ?? "").contains("Nothing was sent: QA Source 8")
            }?.accessibilityFrame
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { result() != nil },
                     "no result for QA Source 8: \(host.accessibleText())")
        try await Task.sleep(for: .milliseconds(700))
        let frame = try #require(result())
        print("QA_REVEAL \(largest ? "ax5" : "standard") result=\(frame) window=\(window)")
        #expect(window.insetBy(dx: -1, dy: -1).contains(frame), "the result is not in view after Test Connection: \(frame)")
    }
}
#endif
