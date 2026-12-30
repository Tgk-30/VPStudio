import SwiftUI
import Testing
import UIKit
@testable import VPStudio

#if os(visionOS)
/// Batch 5 item 4 (journey, batch 1 carry-over): Movie & TV Metadata, Search Providers, Playback
/// and Environments left an empty band between the back button and an in-page title. One rule:
/// the title sits on the bar beside Back, as on Trending Now, and the content starts under it.
/// Each page is pushed in a real NavigationStack over a root page, as Settings pushes it, at the
/// main window's default size (1280 × 780), with automatic loading off (no request).
@MainActor
@Suite("Settings page titles on the bar", .serialized)
struct SettingsPageTitleBarTests {
    private struct Pushed<Page: View>: View {
        let page: Page
        @State private var shown = true
        var body: some View {
            NavigationStack {
                Text("Settings root").navigationDestination(isPresented: $shown) { page }
            }
        }
    }

    private static let pages: [(String, @MainActor () -> AnyView)] = [
        ("Movie & TV Metadata", { AnyView(MetadataSettingsView(disablesAutomaticTasks: true)) }),
        ("Search Providers", { AnyView(IndexerSettingsView(disablesAutomaticTasks: true)) }),
        ("Playback", { AnyView(PlayerSettingsView(disablesAutomaticTasks: true)) }),
        ("Environments", { AnyView(EnvironmentSettingsView(disablesAutomaticTasks: true)) }),
    ]

    @Test(arguments: [0, 1, 2, 3])
    func theTitleSitsBesideBackAndTheContentStartsUnderIt(page index: Int) async throws {
        let (title, make) = Self.pages[index]
        let state = IsolatedAppState.make()
        let host = SwiftUIViewDiagnosticHost.LiveHost(Pushed(page: make()).environment(state), width: 1_280, height: 780)
        defer { host.close() }
        func elements() -> [NSObject] { SwiftUIViewDiagnosticHost.elements(host.rootView) }
        func back() -> CGRect? {
            elements().first { ($0.accessibilityLabel ?? "").hasPrefix("Back") || $0.accessibilityLabel == "Settings root"
                && $0.accessibilityTraits.contains(.button) }?.accessibilityFrame
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) {
            back() != nil && elements().contains { $0.accessibilityLabel == title }
        }, "\(title): no back button or no title: \(host.accessibleText())")
        try await Task.sleep(for: .milliseconds(500))
        let backFrame = try #require(back())
        let titles = elements().filter { $0.accessibilityLabel == title }.map(\.accessibilityFrame)
        #expect(titles.count == 1, "\(title) is shown \(titles.count) times: \(titles)")
        let titleFrame = try #require(titles.first)
        #expect(abs(titleFrame.midY - backFrame.midY) <= 24, "\(title) is not on the bar beside Back: \(titleFrame) vs \(backFrame)")

        let barBottom = max(backFrame.maxY, titleFrame.maxY)
        let content = elements().filter { element in
            let label = element.accessibilityLabel ?? ""
            return !label.isEmpty && label != title && !label.hasPrefix("Back") && label != "Settings root"
                && element.accessibilityFrame.minY >= barBottom - 1
        }.map(\.accessibilityFrame.minY)
        let firstContent = try #require(content.min(), "\(title): no content under the bar: \(host.accessibleText())")
        #expect(firstContent - barBottom <= 72, "\(title): an empty band of \(firstContent - barBottom) pt under the bar")
    }
}
#endif
