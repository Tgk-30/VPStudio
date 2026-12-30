#if os(visionOS)
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

/// U66: the fields and headings that had the faults of U64 and U65 elsewhere.
@MainActor
@Suite("Names of filled fields in the other forms", .serialized, .timeLimit(.minutes(2)))
struct FilledFieldNamesTests {
    @Test func everyFieldOfASearchProviderKeepsItsName() async throws {
        var draft = IndexerSettingsView.IndexerDraft.new()
        draft.name = "Harbor Index"
        draft.baseURL = "https://index.invalid"
        draft.apiKey = "qa-fixture-not-a-key"
        draft.endpointPath = "/api"
        draft.categoryFilter = "2000"
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            IndexerSettingsView(initialIsShowingEditor: true, initialDraft: draft, disablesAutomaticTasks: true)
        }.environment(IsolatedAppState.make()), width: 1_100, height: 1_600)
        defer { host.close() }
        func sheet() -> UIView? { host.rootView.window?.rootViewController?.presentedViewController?.viewIfLoaded }
        let shown = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) {
            host.isPresentationOnScreen && (sheet().map(fields) ?? []).count == 5
        }
        let form = try #require(sheet())
        #expect(shown, "\(fields(form).count) fields: \(host.presentedText())")
        await expectNames([("Name", "Harbor Index"), ("Base URL", "https://index.invalid"), ("API Key", "qa-fixture-not-a-key"),
                           ("Endpoint Path", "/api"), ("Category Filter (optional)", "2000")], in: form)
    }

    @Test func everyFieldOfAServerHasItsName() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let browser = SourceBrowser(store: MediaSourceStore(database: database, secrets: TestSecretStore()))
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            SourceServerForm(browser: browser, source: nil) { _ in Issue.record("Unexpected connection") }, width: 760, height: 1_600)
        defer { host.close() }
        let shown = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { fields(host.rootView).count == 4 }
        #expect(shown, "\(fields(host.rootView).count) fields: \(host.accessibleText())")
        await expectNames([("Name (optional)", ""), ("Server address", ""), ("Username", ""), ("Password", "")], in: host.rootView)
    }

    /// The rest of U66: a room, the two CSV imports and the years of a collection's filters.
    @Test func aRoomsNewNameSaysWhatItIs() async throws {
        try await expectNames([("Room name", "Lake View")], on: EnvironmentRenameForm(originalName: "The Observatory",
            name: .constant("Lake View"), isSaving: false, failure: nil))
    }

    @Test func theFolderOfACSVImportKeepsItsName() async throws {
        try await expectNames([("Subfolder name", "Winter Films")], on: LibraryCSVImportSheet(initialFolderName: "Winter Films",
            initialAutoSubfolderPerFile: false, disablesAutomaticTasks: true, onImportComplete: { _ in Issue.record("Unexpected import") }))
        // Not filled: the sheet takes no first value. Its name has to stand beside the field, not in it.
        try await expectNames([("Folder name (optional)", "")], on: IMDbCSVImportSheet())
    }

    @Test func theYearsOfACollectionSayWhichIsWhich() async throws {
        let model = DiscoverCollectionViewModel(providerFactory: { _ in FilterCollectionProvider() })
        await model.load(kind: .trendingMovies, configuration: MetadataProviderConfiguration(tmdbApiKey: "fixture"))
        var filters = DiscoverCollectionFilterDraft(type: .movie)
        filters.yearFrom = 2010
        filters.yearTo = 2020
        try await model.applyFilters(filters)
        try await expectNames([("From year", "2010"), ("Through year", "2020")], on: DiscoverCollectionFiltersSheet(model: model,
            kind: .trendingMovies, onApply: { _ in Issue.record("Unexpected filters") }, onSettings: {}))
    }

    private func expectNames(_ expected: [(name: String, text: String)], on page: some View) async throws {
        let host = SwiftUIViewDiagnosticHost.LiveHost(page.environment(IsolatedAppState.make()), width: 760, height: 1_400)
        defer { host.close() }
        func firstList(_ view: UIView) -> UIScrollView? {
            (view as? UIScrollView) ?? view.subviews.lazy.compactMap { firstList($0) }.first
        }
        // A form builds its rows as they scroll in.
        let shown = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(6)) {
            if fields(host.rootView).count == expected.count { return true }
            if let list = firstList(host.rootView) {
                let end = max(0, list.contentSize.height - list.bounds.height)
                list.setContentOffset(CGPoint(x: list.contentOffset.x, y: min(end, list.contentOffset.y + 40)), animated: false)
            }
            return false
        }
        try #require(shown, "\(fields(host.rootView).count) fields: \(host.accessibleText())")
        await expectNames(expected, in: host.rootView)
    }

    /// The name is given to the field and not left to a placeholder, which is gone as soon as something is typed.
    /// Asked the way VoiceOver asks, for the page's elements: read from the text fields alone, every name was missing on the
    /// first run. Each name has to stand on the field with that name's own text.
    private func expectNames(_ expected: [(name: String, text: String)], in view: UIView) async {
        func missing() -> [String] {
            let elements = SwiftUIViewDiagnosticHost.elements(view)
            let all = fields(view)
            return expected.filter { name, text in
                // A password shows dots to VoiceOver, so it is read from the field itself.
                !all.contains { $0.accessibilityLabel == name && ($0.text ?? "") == text }
                    && !elements.contains {
                        $0.accessibilityLabel == name && ($0.accessibilityValue ?? "") == text && !$0.accessibilityTraits.contains(.staticText)
                    }
            }.map { $0.name }
        }
        let named = await SwiftUIViewDiagnosticHost.waitUntil { missing().isEmpty }
        let all = fields(view)
        #expect(named, "without a name: \(missing()); fields: \(all.map { $0.accessibilityLabel ?? "none" }); read out: \(SwiftUIViewDiagnosticHost.collectText(view))")
        #expect(all.allSatisfy { ($0.placeholder ?? "").isEmpty }, "\(all.map(\.placeholder))")
    }

    private func fields(_ view: UIView) -> [UITextField] {
        ((view as? UITextField).map { [$0] } ?? []) + view.subviews.flatMap { fields($0) }
    }

    /// Setup's headings stood at one size whatever the viewer had chosen. At the standard size nothing may move.
    @Test(arguments: [(0, "Welcome to VPStudio", 32), (4, "Almost there", 28)])
    func setupsHeadingsGrowWithTheText(step: Int, words: String, points: Int) async throws {
        let standard = try await height(of: words, step: step, size: .large)
        let largest = try await height(of: words, step: step, size: .accessibility5)
        print("U66_HEADING \(words) standard=\(standard) largest=\(largest)")
        #expect(abs(standard - UIFont.systemFont(ofSize: CGFloat(points), weight: .bold).lineHeight) <= 1, "the standard size moved: \(standard)")
        #expect(largest > standard * 1.4, "\(words) does not grow: \(standard) to \(largest)")
    }

    private func height(of words: String, step: Int, size: DynamicTypeSize) async throws -> CGFloat {
        let host = SwiftUIViewDiagnosticHost.LiveHost(SetupWizardView(initialStep: step).environment(IsolatedAppState.make())
            .environment(\.dynamicTypeSize, size), width: 900, height: 1_200)
        defer { host.close() }
        func heading() -> NSObject? {
            SwiftUIViewDiagnosticHost.elements(host.rootView).first { $0.accessibilityLabel == words }
        }
        let shown = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { (heading()?.accessibilityFrame.height ?? 0) > 0 }
        try #require(shown, "\(host.accessibleText())")
        return try #require(heading()).accessibilityFrame.height
    }
}
#endif
