import SwiftUI
import Testing
import UIKit
@testable import VPStudio

#if os(visionOS)
/// Journeys J6 and J69 (candidate 74, frame s01): Settings had two "About" sections, "Appearance"
/// twice, "Run Setup" twice, a "Discover" section holding Environments, Library and Downloads
/// rows that repeat the tabs, Test Mode offered to every user, and the setup count only for
/// VoiceOver. The real Settings page, mounted in its navigation stack on an isolated store.
/// Reachability of every destination stays covered by SettingsNavCatalogTests (every destination
/// grouped and found by its search tokens), BrowsingExperienceTests (Library and Downloads found
/// by search) and QuickJumpTests.
@MainActor
@Suite("Settings root layout", .serialized)
struct SettingsRootLayoutTests {
    private func mount(_ experience: BrowsingExperience) async throws -> SwiftUIViewDiagnosticHost.LiveHost {
        let state = IsolatedAppState.make()
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack { SettingsView() }
            .environment(state).environment(\.browsingExperience, experience), width: 1_280, height: 3_200)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(6)) {
            SwiftUIViewDiagnosticHost.elements(host.rootView).contains { ($0.accessibilityLabel ?? "").hasPrefix("Playback") }
        }, "Settings never listed its pages: \(host.accessibleText())")
        try await Task.sleep(for: .milliseconds(500))
        return host
    }

    @Test func eachSectionAndActionAppearsOnceAndWhereAUserLooks() async throws {
        let host = try await mount(.advanced)
        defer { host.close() }
        let elements = SwiftUIViewDiagnosticHost.elements(host.rootView)
        let headers = elements.filter { $0.accessibilityTraits.contains(.header) }.compactMap(\.accessibilityLabel)
        let buttons = elements.filter { $0.accessibilityTraits.contains(.button) }.compactMap(\.accessibilityLabel)
        #expect(headers.filter { $0 == "About" }.count == 1, "About sections: \(headers)")
        #expect(!headers.contains("Discover"), "a Discover section: \(headers)")
        #expect(!headers.contains("Appearance"), "a second Appearance section: \(headers)")
        #expect(buttons.filter { $0 == "Run Setup" }.count == 1, "Run Setup buttons: \(buttons.filter { $0.contains("Setup") })")
        #expect(!host.accessibleText().contains { $0.hasPrefix("Menu Background Intensity") }, "the slider is still on the list")
        #expect(!buttons.contains { $0.hasPrefix("Library,") || $0.hasPrefix("Downloads,") }, "tab-repeating rows: \(buttons)")

        func frame(_ prefix: String, header: Bool = false) -> CGRect? {
            elements.first { ($0.accessibilityLabel ?? "").hasPrefix(prefix) && ($0.accessibilityTraits.contains(.header) == header) }?
                .accessibilityFrame
        }
        let watch = try #require(frame("Watch", header: true), "no Watch section: \(headers)")
        let environments = try #require(frame("Environments,"), "no Environments row")
        let nextHeader = headers.compactMap { frame($0, header: true) }.map(\.minY).filter { $0 > watch.minY }.min() ?? .infinity
        #expect(environments.minY > watch.minY && environments.minY < nextHeader, "Environments isn't under Watch")
        let privacy = try #require(frame("Privacy & Data,"))
        let version = try #require(elements.first { $0.accessibilityLabel == "Version" }?.accessibilityFrame)
        let about = try #require(frame("About", header: true))
        #expect(privacy.minY > about.minY && version.minY > about.minY, "Privacy and the version aren't in the one About")
        let developer = try #require(frame("Developer", header: true), "no Developer heading for Advanced: \(headers)")
        let testMode = try #require(frame("Test Mode,"), "no Test Mode for Advanced")
        #expect(testMode.minY > developer.minY && developer.minY > about.minY, "Test Mode isn't under Developer at the bottom")
        #expect(elements.contains { ($0.accessibilityLabel ?? "").hasSuffix("set up") && ($0.accessibilityLabel ?? "").contains(" of ") },
                "the setup count isn't on screen: \(host.accessibleText())")
    }

    @Test func simpleHasNoTestMode() async throws {
        let host = try await mount(.simple)
        defer { host.close() }
        let labels = SwiftUIViewDiagnosticHost.elements(host.rootView).compactMap(\.accessibilityLabel)
        #expect(!labels.contains { $0.hasPrefix("Test Mode") } && !labels.contains("Developer"), "\(labels)")
    }
}
#endif
