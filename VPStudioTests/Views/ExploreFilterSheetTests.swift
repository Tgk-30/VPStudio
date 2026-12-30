import Foundation
import SwiftUI
import Testing
@testable import VPStudio

#if os(macOS)
import AppKit
#endif

@Suite("Explore filter release date")
struct ExploreReleaseDateDraftTests {
    @Test func appliedExactYearTakesPrecedenceOverAnOldPeriod() {
        let draft = ExploreReleaseDateDraft(year: 1942, period: .recent)
        #expect(draft.choice == .exactYear)
        #expect(draft.yearText == "1942")
        #expect(draft.year == 1942)
        #expect(draft.period == nil)
        #expect(draft.canApply)
    }

    @Test func choosingAnotherModeRemovesTheAbandonedValue() {
        var draft = ExploreReleaseDateDraft(year: 2024, period: nil)
        draft.select(.period(.tens))
        #expect(draft.year == nil)
        #expect(draft.yearText.isEmpty)
        #expect(draft.period == .tens)
        #expect(draft.canApply)

        draft.select(.exactYear)
        #expect(draft.period == nil)
        #expect(!draft.canApply)
        draft.yearText = " 2022 "
        draft.select(.exactYear)
        #expect(draft.year == 2022)
        #expect(draft.canApply)

        draft.select(.any)
        #expect(draft.year == nil)
        #expect(draft.period == nil)
        #expect(draft.canApply)
    }

    @Test(arguments: ["", "202", "02024", "+024", "202x", "1869", "2200", "20 24"])
    func rejectsIncompleteAndInvalidYearInput(_ input: String) {
        var draft = ExploreReleaseDateDraft(year: nil, period: nil)
        draft.select(.exactYear)
        draft.yearText = input
        #expect(draft.year == nil)
        #expect(!draft.canApply)
    }
}

@Suite("ExploreFilterSheet - Language Selection")
@MainActor
struct ExploreFilterSheetLanguageSelectionTests {

    @Test func unavailableProviderSectionsAndReleaseDateSortsAreRemoved() {
        let genres = [Genre(id: 28, name: "Action")]
        #expect(!ExploreFilterSheetPresentationPolicy.showsGenreSection(
            showsGenreFilters: false,
            genres: genres
        ))
        #expect(ExploreFilterSheetPresentationPolicy.showsGenreSection(
            showsGenreFilters: true,
            genres: genres
        ))

        let available = ExploreFilterSheetPresentationPolicy.availableSortOptions(
            [.popularityDesc, .ratingDesc, .releaseDateDesc, .releaseDateAsc, .titleAsc],
            showsReleaseDateSortOptions: false
        )
        #expect(available == [.popularityDesc, .ratingDesc, .titleAsc])
        #expect(ExploreFilterSheetPresentationPolicy.normalizedSortOption(
            .releaseDateDesc,
            availableOptions: available
        ) == .popularityDesc)
        #expect(ExploreFilterSheetPresentationPolicy.normalizedSortOption(
            .ratingDesc,
            availableOptions: available
        ) == .ratingDesc)
    }

    @Test func normalizeSelectionDefaultsToEnglishWhenUnknown() {
        let normalized = ExploreFilterSheetLanguageSelectionPolicy.normalizedSelection(from: ["xx-ZZ"])
        #expect(normalized == ["en-US"])
    }

    @Test func legacyMultiSelectionUsesTheOneLocaleTheCatalogRequestWillUse() {
        let choice = ExploreFilterSheetLanguageSelectionPolicy.normalizedSelection(from: ["en-US", "fr-FR", "ja-JP"])
        #expect(choice == ["fr-FR"])
        #expect(ExploreFilterSheetLanguageSelectionPolicy.displayLanguage(from: choice) == "fr-FR")
    }

    @Test func languageToggleRowBodiesBuildForSelectedAndUnselectedStates() {
        let selectedRow = LanguageToggleRow(name: "English", isSelected: true, onTap: {})
        let unselectedRow = LanguageToggleRow(name: "French", isSelected: false, onTap: {})

        _ = selectedRow.body
        _ = unselectedRow.body

        #if os(macOS)
        let host = NSHostingView(
            rootView: VStack {
                selectedRow
                unselectedRow
            }
            .frame(width: 240, height: 80)
        )
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 80),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        #expect(host.fittingSize.width > 0)
        #endif
    }

    #if os(macOS)
    @Test func sheetNormalizesSelectionWhenPresented() {
        var sortOption = DiscoverFilters.SortOption.popularityDesc
        var selectedYear: Int? = nil
        var selectedLanguages: Set<String> = ["xx-ZZ"]
        var selectedGenre: Genre? = nil

        let view = ExploreFilterSheet(
            sortOption: Binding(get: { sortOption }, set: { sortOption = $0 }),
            selectedYear: Binding(get: { selectedYear }, set: { selectedYear = $0 }),
            selectedYearRangePreset: .constant(nil),
            selectedLanguages: Binding(get: { selectedLanguages }, set: { selectedLanguages = $0 }),
            genres: [Genre(id: 28, name: "Action")],
            selectedGenre: Binding(get: { selectedGenre }, set: { selectedGenre = $0 }),
            selectedMinimumRating: .constant(nil),
            displayedSortOptions: [.popularityDesc, .ratingDesc],
            onApply: {}
        )

        let host = NSHostingView(rootView: view.frame(width: 480, height: 640))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 640),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        #expect(selectedLanguages == ["en-US"])
    }
    #endif
}
