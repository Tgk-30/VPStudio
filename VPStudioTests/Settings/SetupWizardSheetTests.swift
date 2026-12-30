import SwiftUI
import Testing
import UIKit
@testable import VPStudio

#if os(visionOS)
/// Acceptance Turn Y, candidate 66: at the largest text size the debrid step cut "Real-Debrid"
/// and left the API Key field half under the fixed button bar, the metadata step hid its key
/// field and note under the bar, and "Almost there" put the missing items below the fold even
/// at the standard size. Every check here mounts the wizard the way ContentView presents it: a
/// `.sheet` over a window of the main window's default size (1280 × 780), with the same
/// appearance modifier, at the standard size and at accessibility5. Frames are read from the
/// presented sheet, so the sizes are the ones the sheet really gets.
@MainActor
@Suite("Setup wizard in its sheet", .serialized)
struct SetupWizardSheetTests {
    /// The sheet as the headset shows it (acceptance capture, Turn Y).
    static let deviceSheet = CGSize(width: 640, height: 640)
    static let barTitles = ["Skip for Now", "Continue", "Back", "Start Exploring", "Get Started"]

    private struct Presenter: View {
        let state: AppState
        let step: Int
        let size: DynamicTypeSize
        var body: some View {
            Color.clear.sheet(isPresented: .constant(true)) {
                SetupWizardView(initialStep: step)
                    .environment(state)
                    .modifier(VPCinematicAppearanceModifier())
                    .dynamicTypeSize(size)
            }
        }
    }

    @MainActor private struct Mounted {
        let host: SwiftUIViewDiagnosticHost.LiveHost
        let size: DynamicTypeSize

        var sheet: UIViewController? { host.rootView.window?.rootViewController?.presentedViewController }
        var elements: [NSObject] {
            guard let sheet, sheet.isViewLoaded else { return [] }
            return SwiftUIViewDiagnosticHost.elements(sheet.view)
        }
        var shown: [String] { host.presentedText() }
        var sheetFrame: CGRect? {
            sheet.map { UIAccessibility.convertToScreenCoordinates($0.view.bounds, in: $0.view) }
        }
        func element(_ label: String) -> NSObject? { elements.first { $0.accessibilityLabel == label } }
        func frame(_ label: String) -> CGRect? { element(label)?.accessibilityFrame }
        /// The top of the fixed button row under the step.
        var barTop: CGFloat? {
            elements.filter { element in
                element.accessibilityTraits.contains(.button)
                    && SetupWizardSheetTests.barTitles.contains { (element.accessibilityLabel ?? "").hasPrefix($0) }
            }.map(\.accessibilityFrame.minY).min()
        }
        /// A key field, by its accessibility label or, failing that, its placeholder.
        func field(_ title: String) -> CGRect? {
            if let frame = frame(title) { return frame }
            func find(_ view: UIView) -> UITextField? {
                if let field = view as? UITextField, field.placeholder == title { return field }
                for sub in view.subviews { if let found = find(sub) { return found } }
                return nil
            }
            guard let sheet, let field = find(sheet.view) else { return nil }
            return UIAccessibility.convertToScreenCoordinates(field.bounds, in: field)
        }
        var context: String {
            "size \(size), sheet \(sheetFrame.map { "\($0)" } ?? "none"), bar top \(barTop.map { "\($0)" } ?? "none"): \(shown)"
        }
    }

    private func mount(step: Int, largest: Bool, state: AppState? = nil) async throws -> Mounted {
        let size: DynamicTypeSize = largest ? .accessibility5 : .large
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            Presenter(state: state ?? IsolatedAppState.make(), step: step, size: size),
            width: 1_280, height: 780)
        let mounted = Mounted(host: host, size: size)
        let ready = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(6)) {
            mounted.element("Setup progress") != nil && mounted.barTop != nil
        }
        try #require(ready, "the wizard sheet never appeared: \(mounted.context)")
        // Let the step's entrance animation finish before measuring.
        try await Task.sleep(for: .milliseconds(900))
        // Every labelled element's frame, so a failure can be read as a layout.
        let layout = mounted.elements.compactMap { element -> String? in
            guard let label = element.accessibilityLabel, !label.isEmpty else { return nil }
            let frame = element.accessibilityFrame
            return "\(label.prefix(28))@\(Int(frame.minY.rounded()))-\(Int(frame.maxY.rounded())) x\(Int(frame.minX.rounded())) w\(Int(frame.width.rounded()))"
        }
        print("WIZARD_SHEET step \(step) \(size) bar \(mounted.barTop ?? -1): \(layout)")
        return mounted
    }

    /// The checks below are only as strong as the sheet they measure: say so if the test's sheet
    /// is larger than the headset's.
    @Test(arguments: [false, true])
    func theSheetIsNoLargerThanTheHeadsetShowsIt(largest: Bool) async throws {
        let mounted = try await mount(step: SetupWizardStepIndex.debrid, largest: largest)
        defer { mounted.host.close() }
        let sheet = try #require(mounted.sheetFrame, "\(mounted.context)")
        #expect(sheet.width <= Self.deviceSheet.width + 1 && sheet.height <= Self.deviceSheet.height + 1,
                "the test's sheet is larger than the headset's 640 × 640, so the layout checks are weaker than the device: \(mounted.context)")
    }

    @Test(arguments: [false, true])
    func theDebridStepKeepsTheServiceNameWholeAndTheKeyFieldAboveTheButtons(largest: Bool) async throws {
        let mounted = try await mount(step: SetupWizardStepIndex.debrid, largest: largest)
        defer { mounted.host.close() }
        let sheet = try #require(mounted.sheetFrame, "\(mounted.context)")
        let barTop = try #require(mounted.barTop, "\(mounted.context)")
        let pickerElement = try #require(mounted.element("Debrid service"), "no service picker: \(mounted.context)")
        let picker = pickerElement.accessibilityFrame
        let field = try #require(mounted.field("API Key"), "no API Key field: \(mounted.context)")

        #expect(picker.minY >= sheet.minY && field.minY >= sheet.minY, "picker \(picker), field \(field): \(mounted.context)")
        #expect(picker.maxY <= barTop, "the service picker reaches the button bar: \(picker), \(mounted.context)")
        #expect(field.maxY + SetupWizardScrollFadePolicy.fadeHeight <= barTop,
                "the API Key field is under the bar or its fade: \(field), \(mounted.context)")

        // Acceptance Turn AA: "What's a debrid service?" was cut at the fold at accessibility5.
        let explanation = try #require(mounted.elements.first {
            ($0.accessibilityLabel ?? "").contains("debrid service?")
        }?.accessibilityFrame, "no explanation link: \(mounted.context)")
        #expect(explanation.minY >= sheet.minY && explanation.maxY + SetupWizardScrollFadePolicy.fadeHeight <= barTop,
                "the explanation link is under the bar or its fade: \(explanation), \(mounted.context)")

        // Batch 7: nothing on the step is under the bar or its fade at rest (the description's
        // last line was at accessibility5).
        let chrome = Set(["Setup progress", "Exit Setup"])
        for element in mounted.elements where !(element.accessibilityLabel ?? "").isEmpty {
            let label = element.accessibilityLabel ?? ""
            guard !chrome.contains(label), !Self.barTitles.contains(where: { label.hasPrefix($0) }) else { continue }
            #expect(element.accessibilityFrame.maxY + SetupWizardScrollFadePolicy.fadeHeight <= barTop + 1,
                    "\"\(label)\" is under the bar or its fade: \(element.accessibilityFrame), \(mounted.context)")
        }

        // The selected name in the picker's own font has room: neither cut nor wrapped.
        let name = pickerElement.accessibilityValue.flatMap { $0.isEmpty ? nil : $0 }
            ?? DebridServiceType.realDebrid.displayName
        let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: UITraitCollection(
            preferredContentSizeCategory: largest ? .accessibilityExtraExtraExtraLarge : .large))
        let needed = (name as NSString).size(withAttributes: [.font: font]).width
        if largest {
            // At the largest sizes the picker's accessibility frame is not what is drawn: it
            // reads 157 pt while the name is drawn whole at 183 pt (candidate 81, gallery frame
            // wizard-3-ax5.jpg; the test failed on that number from run 77 on). What keeps the
            // name whole there is that the picker has its row to itself: no "Service" label
            // beside it, and a row (as wide as the key field under it) with room for the name
            // and the menu's own chevron and padding.
            #expect(!mounted.shown.contains("Service"), "the picker shares its row with a label: \(mounted.context)")
            #expect(field.width >= needed + 2 * VPSpace.minTapTarget,
                    "\"\(name)\" needs \(needed) pt and the picker's row is \(field.width) pt: \(mounted.context)")
        } else {
            #expect(picker.width >= needed, "\"\(name)\" needs \(needed) pt but the picker is \(picker.width) pt: \(mounted.context)")
        }
    }

    @Test(arguments: [false, true])
    func theMetadataStepKeepsTheKeyFieldAndItsNoteAboveTheButtons(largest: Bool) async throws {
        let mounted = try await mount(step: SetupWizardStepIndex.catalog, largest: largest)
        defer { mounted.host.close() }
        let sheet = try #require(mounted.sheetFrame, "\(mounted.context)")
        let barTop = try #require(mounted.barTop, "\(mounted.context)")
        let field = try #require(mounted.field("TMDB API key or read token"), "no TMDB field: \(mounted.context)")
        let note = try #require(mounted.frame(SetupWizardValidationPolicy.metadataSkipNote), "no skip note: \(mounted.context)")

        #expect(field.minY >= sheet.minY, "field \(field): \(mounted.context)")
        #expect(field.maxY + SetupWizardScrollFadePolicy.fadeHeight <= barTop,
                "the key field is under the bar or its fade: \(field), \(mounted.context)")
        #expect(note.minY >= field.maxY, "the note is not under the field: note \(note), field \(field)")
        #expect(note.maxY + SetupWizardScrollFadePolicy.fadeHeight <= barTop,
                "the note is under the bar or its fade: \(note), \(mounted.context)")
    }

    /// Journey J54 (candidate 74): opening "What's a debrid service?" only turned its arrow; the
    /// text opened under the fixed Back / Skip buttons and nothing scrolled. Opening it must
    /// bring the whole text into view. Both sizes, the real sheet.
    @Test(arguments: [false, true])
    func openingTheDebridExplanationBringsItIntoView(largest: Bool) async throws {
        let mounted = try await mount(step: SetupWizardStepIndex.debrid, largest: largest)
        defer { mounted.host.close() }
        let toggle = try #require(mounted.elements.first { ($0.accessibilityLabel ?? "").contains("debrid service?") },
                                  "no explanation: \(mounted.context)")
        try #require(toggle.accessibilityActivate(), "the explanation could not be opened")
        func text() -> CGRect? {
            mounted.elements.first { ($0.accessibilityLabel ?? "").contains("premium download managers") }?.accessibilityFrame
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(3)) { text() != nil },
                     "the explanation did not open: \(mounted.context)")
        try await Task.sleep(for: .milliseconds(800))
        let opened = try #require(text())
        let barTop = try #require(mounted.barTop, "\(mounted.context)")
        let sheet = try #require(mounted.sheetFrame)
        #expect(opened.minY >= sheet.minY && opened.maxY <= barTop,
                "the opened explanation is not in view above the buttons: \(opened), bar top \(barTop)")
    }

    /// Journeys J55, J56 (candidate 74): the catalogue step was "Metadata API Keys", second, with
    /// "Get TMDB API Key" under the buttons (y 556) while TMDB images took the room. Now: named
    /// for what the user gets, first after the welcome, the key field, its reason and the link in
    /// view without scrolling, and the rest behind More options. Opening More options and then
    /// OMDb brings the OMDb key field into view (J54's check on this step). Both sizes.
    @Test(arguments: [false, true])
    func theCatalogStepShowsTheKeyItsReasonAndTheLinkWithoutScrolling(largest: Bool) async throws {
        let mounted = try await mount(step: SetupWizardStepIndex.catalog, largest: largest)
        defer { mounted.host.close() }
        let barTop = try #require(mounted.barTop, "\(mounted.context)")
        let fade = SetupWizardScrollFadePolicy.fadeHeight
        #expect(mounted.shown.contains(SetupWizardCopy.catalogTitle), "not named \(SetupWizardCopy.catalogTitle): \(mounted.context)")
        #expect(mounted.shown.contains { $0.contains("Step 2 of 5") }, "the catalogue isn't the second step: \(mounted.context)")
        for label in ["Get TMDB API Key", SetupWizardCopy.catalogReason, "More options"] {
            let frame = try #require(mounted.elements.first { ($0.accessibilityLabel ?? "").hasPrefix(label) }?.accessibilityFrame,
                                     "no \(label): \(mounted.context)")
            #expect(frame.maxY + fade <= barTop + 1, "\(label) is under the buttons or their fade: \(frame), bar top \(barTop)")
        }
        let field = try #require(mounted.field("TMDB API key or read token"), "no key field: \(mounted.context)")
        #expect(field.maxY + fade <= barTop + 1, "the key field is under the buttons: \(field)")

        let more = try #require(mounted.elements.first { ($0.accessibilityLabel ?? "").hasPrefix("More options") })
        try #require(more.accessibilityActivate(), "More options could not be opened")
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(3)) {
            mounted.elements.contains { ($0.accessibilityLabel ?? "").contains("OMDb ratings") }
        }, "More options did not open: \(mounted.context)")
        try await Task.sleep(for: .milliseconds(600))
        let omdb = try #require(mounted.elements.first { ($0.accessibilityLabel ?? "").contains("OMDb ratings") })
        try #require(omdb.accessibilityActivate(), "OMDb ratings could not be opened")
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(3)) { mounted.field("OMDb API Key") != nil },
                     "OMDb did not open: \(mounted.context)")
        try await Task.sleep(for: .milliseconds(800))
        let omdbField = try #require(mounted.field("OMDb API Key"))
        let barNow = try #require(mounted.barTop)
        #expect(omdbField.maxY <= barNow && omdbField.minY >= (mounted.sheetFrame?.minY ?? 0),
                "the opened OMDb field is not in view above the buttons: \(omdbField), bar top \(barNow)")
    }

    @Test(arguments: [false, true])
    func almostThereShowsTheMissingItemsAndTheirButtonsFirst(largest: Bool) async throws {
        let mounted = try await mount(step: 4, largest: largest)
        defer { mounted.host.close() }
        let barTop = try #require(mounted.barTop, "\(mounted.context)")
        try #require(mounted.shown.contains("Almost there"), "\(mounted.context)")

        var lowestMissing: CGFloat = 0
        for missing in SetupEssentials.Missing.allCases {
            let button = try #require(mounted.elements.first {
                $0.accessibilityLabel == missing.action && $0.accessibilityTraits.contains(.button)
            }?.accessibilityFrame, "no \(missing.action) button: \(mounted.context)")
            #expect(button.maxY + SetupWizardScrollFadePolicy.fadeHeight <= barTop,
                    "\(missing.action) is below the fold: \(button), \(mounted.context)")
            lowestMissing = max(lowestMissing, button.maxY)
        }

        // The saved rows come after the missing ones.
        let saved = ["\(SourceFilterPreset.balanced.displayName) source filters", "Existing playback defaults kept",
                     "Automatic quality"].compactMap { mounted.frame($0) }
        try #require(!saved.isEmpty, "no saved rows: \(mounted.context)")
        for row in saved {
            #expect(row.minY >= lowestMissing, "a saved row \(row) is above the missing items: \(mounted.context)")
        }

        // At the standard size nothing on the page is cut: every element ends above the bar.
        if !largest {
            let chrome = Set(["Setup progress", "Exit Setup"])
            let content = mounted.elements.filter { element in
                let label = element.accessibilityLabel ?? ""
                return !label.isEmpty && !chrome.contains(label)
                    && !Self.barTitles.contains { label.hasPrefix($0) }
            }
            for element in content {
                #expect(element.accessibilityFrame.maxY <= barTop,
                        "\"\(element.accessibilityLabel ?? "")\" is cut by the bar: \(element.accessibilityFrame), \(mounted.context)")
            }
        }
    }
}
#endif
