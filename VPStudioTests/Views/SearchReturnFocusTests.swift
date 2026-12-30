#if os(visionOS)
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

/// After Return in Search every text field must still take the focus: Search itself and any other in the window.
/// Guards the behaviour only: focus taken by a real tap, where the fault of build 102 was seen, needs a pointer.
@MainActor @Suite("Search: focus after Return", .serialized)
struct SearchReturnFocusTests {
    private struct Page: View {
        let model: SearchViewModel
        let submitted: (String) -> Void
        @State private var other = ""
        var body: some View {
            VStack {
                SearchQueryBar(viewModel: model, seed: SearchQuerySeed(text: "harbor"), onSubmit: submitted, onClear: {})
                TextField("Other", text: $other).accessibilityIdentifier("other")
            }
        }
    }

    @Test func everyFieldTakesTheFocusAgainAfterReturn() async throws {
        var sent: [String] = []
        let host = SwiftUIViewDiagnosticHost.LiveHost(Page(model: SearchViewModel()) { sent.append($0) })
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { fields(host.rootView).count == 2 })
        let search = try #require(fields(host.rootView).first { $0.text == "harbor" })
        let other = try #require(fields(host.rootView).first { $0 !== search })
        for round in 1...3 {
            try #require(await takesFocus(search), "Search refused the focus before Return \(round)")
            // The way the keyboard delivers Return to a field.
            search.insertText("\n")
            try #require(await SwiftUIViewDiagnosticHost.waitUntil { sent.count == round }, "Return \(round) sent nothing")
            try await Task.sleep(for: .milliseconds(400))
            #expect(!search.isFirstResponder, "Return \(round) did not end the editing")
            #expect(await takesFocus(other), "the other field refused the focus after Return \(round)")
        }
        #expect(sent == ["harbor", "harbor", "harbor"])
    }

    /// The focus must also stay: SwiftUI may take it away again a moment later.
    private func takesFocus(_ field: UITextField) async -> Bool {
        _ = field.becomeFirstResponder()
        guard await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(1), { field.isFirstResponder }) else { return false }
        try? await Task.sleep(for: .milliseconds(300))
        return field.isFirstResponder
    }

    private func fields(_ root: UIView) -> [UITextField] {
        (root as? UITextField).map { [$0] } ?? root.subviews.flatMap(fields)
    }
}
#endif
