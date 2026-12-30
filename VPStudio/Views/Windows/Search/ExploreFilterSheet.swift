import SwiftUI

enum ExploreFilterSheetLanguageSelectionPolicy {
    static let defaultLanguageCode = "en-US"

    static func normalizedSelection(from codes: Set<String>) -> Set<String> {
        [displayLanguage(from: codes)]
    }

    static func displayLanguage(from codes: Set<String>) -> String {
        SearchLanguageOption.common.first {
            $0.code != defaultLanguageCode && codes.contains($0.code)
        }?.code ?? defaultLanguageCode
    }

}

enum ExploreFilterSheetPresentationPolicy {
    static func showsRatingFilter(supportsRatingFilter: Bool, hasGenre: Bool, hasActiveMoodBrowse: Bool) -> Bool {
        supportsRatingFilter && (hasGenre || hasActiveMoodBrowse)
    }

    static func showsGenreSection(showsGenreFilters: Bool, genres: [Genre]) -> Bool {
        showsGenreFilters && !genres.isEmpty
    }

    static func availableSortOptions(
        _ options: [DiscoverFilters.SortOption],
        showsReleaseDateSortOptions: Bool
    ) -> [DiscoverFilters.SortOption] {
        guard !showsReleaseDateSortOptions else { return options }
        return options.filter {
            $0 != .releaseDateDesc && $0 != .releaseDateAsc
        }
    }

    static func normalizedSortOption(
        _ option: DiscoverFilters.SortOption,
        availableOptions: [DiscoverFilters.SortOption]
    ) -> DiscoverFilters.SortOption {
        guard !availableOptions.contains(option) else { return option }
        return availableOptions.first ?? .popularityDesc
    }
}

struct ExploreReleaseDateDraft: Equatable {
    enum Choice: Hashable {
        case any
        case period(YearRangePreset)
        case exactYear
    }

    static let allowedYears = 1870...2199
    var choice: Choice
    var yearText: String

    init(year: Int?, period: YearRangePreset?) {
        if let year {
            choice = .exactYear
            yearText = String(year)
        } else {
            choice = period.map(Choice.period) ?? .any
            yearText = ""
        }
    }

    var year: Int? {
        let text = yearText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard choice == .exactYear, text.utf8.count == 4,
              text.utf8.allSatisfy({ (48...57).contains($0) }),
              let year = Int(text), Self.allowedYears.contains(year) else { return nil }
        return year
    }

    var period: YearRangePreset? {
        if case .period(let period) = choice { return period }
        return nil
    }

    var canApply: Bool { choice != .exactYear || year != nil }

    mutating func select(_ next: Choice) {
        guard choice != next else { return }
        yearText = ""
        choice = next
    }
}

struct ExploreFilterSheet: View {
    @Binding var sortOption: DiscoverFilters.SortOption
    @Binding var selectedYear: Int?
    @Binding var selectedYearRangePreset: YearRangePreset?
    @Binding var selectedLanguages: Set<String>
    let genres: [Genre]
    @Binding var selectedGenre: Genre?
    @Binding var selectedMinimumRating: Double?
    let displayedSortOptions: [DiscoverFilters.SortOption]
    var selectedOriginalLanguage: Binding<String?> = .constant(nil)
    var showsGenreFilters = true
    var showsYearFilters = true
    var showsLanguageFilters = true
    var showsReleaseDateSortOptions = true
    /// Whether the provider can execute a rating filter at all (it runs via `discover`).
    var supportsRatingFilter = false
    /// Whether a mood-card browse is already driving results.
    var hasActiveMoodBrowse = false
    var canFilterOriginalLanguage = false
    let onApply: () -> Void

    /// Minimum rating only reaches the provider through `discover`, so it is offered
    /// only when the applied filters will actually produce a browse — a genre is
    /// chosen here, or a mood browse is already running. Showing it during text search
    /// would promise a filter that silently does nothing.
    private var showsRatingFilter: Bool {
        ExploreFilterSheetPresentationPolicy.showsRatingFilter(
            supportsRatingFilter: supportsRatingFilter, hasGenre: selectedGenre != nil, hasActiveMoodBrowse: hasActiveMoodBrowse)
    }

    static let ratingOptions: [Double] = [5, 6, 7, 8, 9]
    @Environment(\.dismiss) private var dismiss
    @State private var dateDraft: ExploreReleaseDateDraft? = nil

    private var availableSortOptions: [DiscoverFilters.SortOption] {
        ExploreFilterSheetPresentationPolicy.availableSortOptions(
            displayedSortOptions,
            showsReleaseDateSortOptions: showsReleaseDateSortOptions
        )
    }

    private var releaseDraft: ExploreReleaseDateDraft {
        dateDraft ?? ExploreReleaseDateDraft(year: selectedYear, period: selectedYearRangePreset)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Sort by", selection: $sortOption) {
                        ForEach(availableSortOptions, id: \.self) { option in
                            Text(option.displayName).tag(option)
                        }
                    }
                    .pickerStyle(.menu)

                    if ExploreFilterSheetPresentationPolicy.showsGenreSection(
                        showsGenreFilters: showsGenreFilters,
                        genres: genres
                    ) {
                        Picker("Genre", selection: $selectedGenre) {
                            Text("All Genres").tag(nil as Genre?)
                            ForEach(genres) { genre in
                                Text(genre.name).tag(genre as Genre?)
                            }
                        }
                        .pickerStyle(.menu)
                    }
                    if showsLanguageFilters {
                        Picker("Display titles in", selection: displayLanguage) {
                            ForEach(SearchLanguageOption.common) { option in
                                Text(option.name).tag(option.code)
                            }
                        }
                        .pickerStyle(.menu)
                        .accessibilityHint("Changes the language of catalog titles, not which titles are included.")
                        .accessibilityIdentifier("search.filters.display-language")
                        if canFilterOriginalLanguage && (selectedGenre != nil || hasActiveMoodBrowse) {
                            Picker("Original language", selection: selectedOriginalLanguage) {
                                Text("Any Language").tag(nil as String?)
                                ForEach(DiscoverCollectionFilterDraft.languages, id: \.code) { option in
                                    Text(option.title).tag(Optional(option.code))
                                }
                            }
                            .pickerStyle(.menu)
                            .accessibilityHint("Limits the category or genre to titles made in this language.")
                            .accessibilityIdentifier("search.filters.original-language")
                        }
                    }
                } header: {
                    Text("Results")
                } footer: {
                    Text("Apply updates all filters together. Cancel keeps your current results.")
                }

                if showsYearFilters || showsRatingFilter {
                    Section("Refine") {
                        if showsYearFilters { releaseDateRows }
                        if showsRatingFilter { ratingPicker }
                    }
                }

                Section {
                    Button("Reset Draft", action: resetDraft)
                        .accessibilityHint("Restores defaults without changing results until you apply.")
                }
            }
            .navigationTitle("Filters")
            #if os(visionOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .onAppear {
                normalizeUnavailableSelections()
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") {
                        applyDraft()
                    }.buttonStyle(VPBarButtonStyle(isText: true))
                    .disabled(showsYearFilters && !releaseDraft.canApply)
                    .accessibilityIdentifier("search.filters.apply")
                }
                ToolbarItem(placement: .cancellationAction) {
                    VPDismissButton("Cancel").buttonStyle(VPBarButtonStyle(isText: true))
                        .accessibilityIdentifier("search.filters.cancel")
                }
            }
        }
        #if os(visionOS)
        .presentationDetents([.large])
        #endif
    }

    @ViewBuilder
    private var releaseDateRows: some View {
        Picker("Release date", selection: Binding(
            get: { releaseDraft.choice },
            set: { choice in
                var updated = releaseDraft
                updated.select(choice)
                dateDraft = updated
            }
        )) {
            Text("Any time").tag(ExploreReleaseDateDraft.Choice.any)
            ForEach(YearRangePreset.allCases) { preset in
                Text(preset.displayName).tag(ExploreReleaseDateDraft.Choice.period(preset))
            }
            Text("Exact year").tag(ExploreReleaseDateDraft.Choice.exactYear)
        }
        .pickerStyle(.menu)

        if releaseDraft.choice == .exactYear {
            VStack(alignment: .leading, spacing: 8) {
                TextField("Release year (e.g. 2024)", text: Binding(
                    get: { releaseDraft.yearText },
                    set: { text in
                        var updated = releaseDraft
                        updated.yearText = text
                        dateDraft = updated
                    }
                ))
                .accessibilityLabel("Release year")
                if !releaseDraft.canApply {
                    Text("Enter a four-digit year from 1870 to 2199.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var ratingPicker: some View {
        Picker("Minimum rating", selection: $selectedMinimumRating) {
            Text("Any rating").tag(nil as Double?)
            ForEach(Self.ratingOptions, id: \.self) { rating in
                Text("\(Int(rating))+").tag(rating as Double?)
            }
        }
        .pickerStyle(.menu)
    }

    private var displayLanguage: Binding<String> {
        Binding(get: { ExploreFilterSheetLanguageSelectionPolicy.displayLanguage(from: selectedLanguages) },
                set: { selectedLanguages = [$0] })
    }

    private func resetDraft() {
        dateDraft = ExploreReleaseDateDraft(year: nil, period: nil)
        sortOption = .popularityDesc
        selectedGenre = nil
        selectedMinimumRating = nil
        selectedLanguages = [ExploreFilterSheetLanguageSelectionPolicy.defaultLanguageCode]
        selectedOriginalLanguage.wrappedValue = nil
        normalizeUnavailableSelections()
    }

    private func applyDraft() {
        guard !showsYearFilters || releaseDraft.canApply else { return }
        if showsYearFilters {
            let date = releaseDraft
            selectedYear = date.year
            selectedYearRangePreset = date.period
        }
        normalizeUnavailableSelections()
        onApply()
        dismiss()
    }

    private func normalizeUnavailableSelections() {
        if !showsGenreFilters {
            selectedGenre = nil
        }
        if !showsYearFilters {
            selectedYear = nil
            selectedYearRangePreset = nil
        } else if selectedYear != nil {
            // An exact year wins if both somehow arrive set: it is the narrower promise.
            selectedYearRangePreset = nil
        }
        // Drop a rating the applied filters could not execute — e.g. the genre that
        // justified it was cleared before Apply.
        if !showsRatingFilter {
            selectedMinimumRating = nil
        }
        if showsLanguageFilters {
            selectedLanguages = ExploreFilterSheetLanguageSelectionPolicy.normalizedSelection(from: selectedLanguages)
        } else {
            selectedLanguages = [ExploreFilterSheetLanguageSelectionPolicy.defaultLanguageCode]
            selectedOriginalLanguage.wrappedValue = nil
        }
        sortOption = ExploreFilterSheetPresentationPolicy.normalizedSortOption(
            sortOption,
            availableOptions: availableSortOptions
        )
    }

}

struct LanguageToggleRow: View {
    let name: String
    let isSelected: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack {
                Text(name)
                    .foregroundStyle(.primary)
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark")
                        .foregroundStyle(Color.accentColor)
                        .fontWeight(.semibold)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
