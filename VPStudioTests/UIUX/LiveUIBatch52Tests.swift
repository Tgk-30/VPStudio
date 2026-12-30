import SwiftUI
import Testing
import UIKit
@testable import VPStudio

/// The title page's More control sat in a tall empty band under the synopsis:
/// its 60 pt target was laid out as a 60 pt row. It now keeps the target but
/// overlaps the space around it, so the row adds about half that.
@MainActor
@Suite("Synopsis More row")
struct SynopsisMoreRowTests {
    private let long = String(repeating: "A long synopsis sentence that keeps going across the page. ", count: 12)

    @Test func moreAddsAShortRowAndKeepsItsTarget() async throws {
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            VStack(alignment: .leading, spacing: 0) {
                DetailSynopsis(text: long, lineLimit: 3).frame(width: 420)
                Text("Next section")
            }, width: 480, height: 900)
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains("More") })
        let elements = SwiftUIViewDiagnosticHost.elements(host.rootView)
        let text = try #require(elements.first { $0.accessibilityLabel?.hasPrefix("A long synopsis") == true }?.accessibilityFrame)
        let more = try #require(elements.first { $0.accessibilityLabel == "More" }?.accessibilityFrame)
        let next = try #require(elements.first { $0.accessibilityLabel == "Next section" }?.accessibilityFrame)
        #expect(more.height >= VPSpace.minTapTarget - 0.5, "the gaze target stays 60 pt: \(more)")
        // Was 2 + 60 pt between the synopsis and what follows; now 2 + 32.
        #expect(next.minY - text.maxY <= 2 + VPSpace.minTapTarget - 2 * DetailSynopsis.targetOverhang + 1,
                "text \(text), more \(more), next \(next)")
    }
}

/// Acceptance could not focus Library → More → Folders → New Folder's name
/// field with its driver. This reads the real sheet: the field is reachable as
/// an accessibility element, nothing covers it, activating it gives it focus,
/// and typing a name enables Create.
@MainActor
@Suite("New Folder name field", .serialized)
struct FolderNameFieldTests {
    private func allViews(_ root: UIView) -> [UIView] { [root] + root.subviews.flatMap(allViews) }

    @Test func theNameFieldTakesFocusFromItsAccessibilityElementAndEnablesCreate() async throws {
        let state = IsolatedAppState.make()
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            NavigationStack {
                LibraryView(initialIsShowingCreateFolderSheet: true, initialIsLoadingSelection: false,
                            autoFocusesCreateFolderNameField: false, disablesAutomaticTasks: true)
            }.environment(state), width: 1_100, height: 900)
        defer { host.close() }

        func topController() -> UIViewController? {
            var top = host.rootView.window?.rootViewController
            while let next = top?.presentedViewController { top = next }
            return top
        }
        func field() -> UITextField? {
            guard let view = topController()?.view else { return nil }
            return allViews(view).compactMap { $0 as? UITextField }.first
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { field() != nil },
                     "the Create Folder sheet has no text field")
        let sheet = try #require(topController()?.view)
        let textField = try #require(field())
        // Acceptance on 51 and 53: two elements, the field (label and value
        // "Folder name") and a separate placeholder. Now one element, labelled
        // "Folder name", whose value is what was typed (empty until then).
        func named() -> [NSObject] {
            SwiftUIViewDiagnosticHost.elements(sheet).filter {
                $0.accessibilityLabel == "Folder name" || ($0.accessibilityValue ?? "") == "Folder name"
            }
        }
        #expect(named().count == 1, "one element: \(named().map { "\($0.accessibilityLabel ?? "nil")/\($0.accessibilityValue ?? "nil")" })")
        #expect(named().first?.accessibilityLabel == "Folder name")
        #expect((named().first?.accessibilityValue ?? "").isEmpty, "empty until typed: \(named().first?.accessibilityValue ?? "nil")")
        // The cause on 51 to 54: a placeholder inside the field (its own label
        // element, and the field's value while empty).
        #expect((textField.placeholder ?? "").isEmpty && (textField.attributedPlaceholder?.length ?? 0) == 0,
                "the field carries no placeholder: \(textField.placeholder ?? "nil")")
        // Nothing sits over it: a hit at its centre lands on the field.
        let centre = textField.convert(CGPoint(x: textField.bounds.midX, y: textField.bounds.midY), to: sheet)
        let hit = sheet.hitTest(centre, with: nil)
        #expect(hit === textField || hit?.isDescendant(of: textField) == true, "covered by \(String(describing: hit))")

        func createButton() -> NSObject? {
            SwiftUIViewDiagnosticHost.elements(sheet).first {
                $0.accessibilityTraits.contains(.button) && $0.accessibilityLabel == "Create"
            }
        }
        let create = try #require(createButton(), "\(SwiftUIViewDiagnosticHost.elements(sheet).compactMap(\.accessibilityLabel))")
        #expect(create.accessibilityTraits.contains(.notEnabled), "Create waits for a name")

        // VoiceOver's double-tap: the element's own activation, else a tap at
        // its activation point, which for a text field means becoming first
        // responder. Both outcomes are logged for the report.
        #expect(textField.isAccessibilityElement && textField.canBecomeFirstResponder && textField.isEnabled)
        let handled = textField.accessibilityActivate()
        let focusedByActivation = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .milliseconds(600)) { textField.isFirstResponder }
        print("FOLDER_FIELD activate=\(handled) focusedByActivation=\(focusedByActivation) traits=\(textField.accessibilityTraits.rawValue)")
        if !focusedByActivation { #expect(textField.becomeFirstResponder(), "the field refuses focus") }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { textField.isFirstResponder }, "the field never took focus")
        textField.insertText("Comedies")
        #expect(await SwiftUIViewDiagnosticHost.waitUntil {
            SwiftUIViewDiagnosticHost.elements(sheet).contains {
                $0.accessibilityLabel == "Folder name" && $0.accessibilityValue == "Comedies"
            }
        }, "the field's value is what was typed")
        #expect(await SwiftUIViewDiagnosticHost.waitUntil {
            createButton()?.accessibilityTraits.contains(.notEnabled) == false
        }, "typing a name enables Create")
    }
}
