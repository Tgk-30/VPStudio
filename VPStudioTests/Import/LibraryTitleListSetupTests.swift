#if os(visionOS)
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

/// Matching a list needs a catalog. Setting one up must not cost the list.
@Suite("A title list survives setting up the catalog", .serialized)
@MainActor
struct LibraryTitleListSetupTests {
    @Test(.timeLimit(.minutes(1)))
    func metadataSettingsOpenOverTheListAndTheListIsStillThere() async throws {
        let app = IsolatedAppState.make()
        app.selectedTab = .library
        let live = SwiftUIViewDiagnosticHost.LiveHost(LibraryTitleListImportSheet { _ in }.environment(app), width: 900, height: 1_000)
        defer { live.close() }
        func editor(_ view: UIView) -> UITextView? {
            (view as? UITextView) ?? view.subviews.lazy.compactMap(editor).first
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { editor(live.rootView) != nil }, "\(live.accessibleText())")
        let field = try #require(editor(live.rootView))
        field.text = "Dune (2021)\nHarbor"
        field.delegate?.textViewDidChange?(field)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { live.accessibleText().contains("Clear List") })
        try #require(live.activate("Find Matches"))
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { live.accessibleText().contains("Open Metadata Settings") },
                     "\(live.accessibleText())")
        try #require(live.activate("Open Metadata Settings"))
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { live.presentedText().contains { $0.contains("Movie & TV Metadata") } },
                "\(live.presentedText())")
        #expect(app.selectedTab == .library)
        _ = await SwiftUIViewDiagnosticHost.waitUntil { live.isPresentationOnScreen }
        #expect(live.activatePresented("Done"))
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { live.presentedText().isEmpty })
        #expect(editor(live.rootView)?.text == "Dune (2021)\nHarbor")
    }
}
#endif
