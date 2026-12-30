import SwiftUI
import Testing
import UIKit
@testable import VPStudio

#if os(visionOS)
/// Acceptance Turn AA (A01): at the largest size the AI Assistant's results landed below the
/// fold with no visible change, and Recommend was cut at the sheet's bottom. Mounted as Search
/// presents it: a `.sheet` holding a NavigationStack, over a window of the main window's
/// default size (1280 × 780), at the standard size and at accessibility5. The AI and the
/// catalog are stand-ins: no request leaves the process.
@MainActor
@Suite("AI Assistant sheet layout", .serialized)
struct SearchAssistantSheetLayoutTests {
    private struct Presenter: View {
        let workspace: SearchAssistantWorkspace
        let size: DynamicTypeSize
        var body: some View {
            Color.clear.sheet(isPresented: .constant(true)) {
                NavigationStack {
                    SearchAssistantSheet(workspace: workspace, onClose: {}, onDetails: { _ in })
                }
                .dynamicTypeSize(size)
            }
        }
    }

    private func elements(_ host: SwiftUIViewDiagnosticHost.LiveHost) -> [NSObject] {
        guard let sheet = host.rootView.window?.rootViewController?.presentedViewController, sheet.isViewLoaded else { return [] }
        return SwiftUIViewDiagnosticHost.elements(sheet.view)
    }

    @Test(arguments: [false, true])
    func recommendStaysInViewAndTheAnswerScrollsIntoView(largest: Bool) async throws {
        let catalog = StubMetadataProvider()
        await catalog.setSearchResult(.init(items: [MediaPreview(id: "movie-tmdb-22", type: .movie, title: "Amélie", year: 2001)],
                                            page: 1, totalPages: 1, totalResults: 1))
        let workspace = SearchAssistantWorkspace(catalog: catalog) { _ in
            [AIMovieRecommendation(title: "Amelie", year: 2001, type: .movie, reason: "A warm, playful story.",
                                   imdbId: "tt9999999", tmdbId: 999)]
        }
        let host = SwiftUIViewDiagnosticHost.LiveHost(Presenter(workspace: workspace, size: largest ? .accessibility5 : .large),
                                                      width: 1_280, height: 780)
        defer { host.close() }
        func element(_ label: String) -> NSObject? { elements(host).first { $0.accessibilityLabel == label } }
        func sheetFrame() -> CGRect? {
            guard let sheet = host.rootView.window?.rootViewController?.presentedViewController else { return nil }
            return UIAccessibility.convertToScreenCoordinates(sheet.view.bounds, in: sheet.view)
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(6)) {
            element("Recommend") != nil && elements(host).contains { ($0.accessibilityLabel ?? "").hasPrefix("Cozy mysteries") }
        }, "the sheet never showed Recommend and the examples: \(host.presentedText())")
        let sheet = try #require(sheetFrame())

        // Recommend sits wholly inside the sheet before and after an answer.
        func recommendInView() -> Bool {
            guard let recommend = element("Recommend")?.accessibilityFrame else { return false }
            return sheet.insetBy(dx: -1, dy: -1).contains(recommend)
        }
        #expect(recommendInView(), "Recommend is cut by the sheet: \(element("Recommend")?.accessibilityFrame ?? .zero) vs \(sheet)")

        // Fill the prompt from an example, then Recommend.
        let example = try #require(elements(host).first { ($0.accessibilityLabel ?? "").hasPrefix("Cozy mysteries") })
        try #require(example.accessibilityActivate())
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(3)) {
            element("Recommend")?.accessibilityTraits.contains(.notEnabled) == false
        }, "Recommend never enabled after the example filled the prompt")
        try #require(element("Recommend")?.accessibilityActivate() == true)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(6)) { element("Verified titles") != nil },
                     "no results: \(host.presentedText())")
        try await Task.sleep(for: .milliseconds(800))

        let heading = try #require(element("Verified titles")?.accessibilityFrame)
        let barTop = element("Recommend")?.accessibilityFrame.minY ?? sheet.maxY
        print("QA_ASSISTANT \(largest ? "ax5" : "standard") sheet=\(sheet) heading=\(heading) barTop=\(barTop)")
        #expect(heading.minY >= sheet.minY && heading.maxY <= barTop,
                "the results heading is not in view after Recommend: \(heading), sheet \(sheet), bar top \(barTop)")
        #expect(recommendInView(), "Recommend is cut after the answer")
    }
}
#endif
