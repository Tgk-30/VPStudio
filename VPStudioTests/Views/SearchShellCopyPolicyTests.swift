import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@Suite("Search Shell Copy Policy")
struct SearchShellCopyPolicyTests {
    @Test
    func titleUsesCatalogCopyForResultsPhaseOrSubmittedQuery() {
        #expect(
            SearchShellCopyPolicy.title(
                explorePhase: .results,
                submittedQuery: "",
                hasSelectedGenre: false,
                hasActiveMoodCard: false
            ) == "Search the catalog"
        )

        #expect(
            SearchShellCopyPolicy.title(
                explorePhase: .idle,
                submittedQuery: "dune",
                hasSelectedGenre: false,
                hasActiveMoodCard: false
            ) == "Search the catalog"
        )
    }

    @Test
    func titleUsesLaneCopyForGenreOrMoodBrowseContext() {
        #expect(
            SearchShellCopyPolicy.title(
                explorePhase: .idle,
                submittedQuery: "",
                hasSelectedGenre: true,
                hasActiveMoodCard: false
            ) == "Hold the lane"
        )

        #expect(
            SearchShellCopyPolicy.title(
                explorePhase: .idle,
                submittedQuery: "",
                hasSelectedGenre: false,
                hasActiveMoodCard: true
            ) == "Hold the lane"
        )
    }

    @Test
    func titleUsesIdleCopyWhenNoSearchOrBrowseContextExists() {
        #expect(
            SearchShellCopyPolicy.title(
                explorePhase: .idle,
                submittedQuery: "",
                hasSelectedGenre: false,
                hasActiveMoodCard: false
            ) == "Find the next frame"
        )
    }

    @Test
    func subtitlePrefersMoodCardThenGenreThenSubmittedQueryThenDefault() {
        #expect(
            SearchShellCopyPolicy.subtitle(
                activeMoodCardTitle: "Comfort",
                selectedGenreName: "Horror",
                submittedQuery: "alien"
            ) == "You are already inside comfort picks. Tighten the lane with search and filters without losing the browse context."
        )

        #expect(
            SearchShellCopyPolicy.subtitle(
                activeMoodCardTitle: nil,
                selectedGenreName: "Science Fiction",
                submittedQuery: "alien"
            ) == "You are browsing science fiction picks. Search can get precise while the editorial browse lane stays open."
        )

        #expect(
            SearchShellCopyPolicy.subtitle(
                activeMoodCardTitle: nil,
                selectedGenreName: nil,
                submittedQuery: "alien"
            ) == "Tighten the query, switch type, or add filters."
        )

        #expect(
            SearchShellCopyPolicy.subtitle(
                activeMoodCardTitle: nil,
                selectedGenreName: nil,
                submittedQuery: ""
            ) == "Search a title, actor, or keyword — or let AI pick for you."
        )

        #expect(
            SearchShellCopyPolicy.subtitle(
                activeMoodCardTitle: nil,
                selectedGenreName: nil,
                submittedQuery: "",
                supportsPersonCreditSearch: false
            ) == "Search a title or keyword — or let AI pick for you."
        )
    }
}

@Suite("Search Results Presentation Policy")
struct SearchResultsPresentationPolicyTests {
    @Test func filterCountIncludesExecutableRatingWithoutCountingHiddenControls() {
        let genre = Genre(id: 18, name: "Drama")
        func count(supportsRating: Bool, hasGenre: Bool, hasMood: Bool) -> Int {
            let showsRating = ExploreFilterSheetPresentationPolicy.showsRatingFilter(
                supportsRatingFilter: supportsRating, hasGenre: hasGenre, hasActiveMoodBrowse: hasMood)
            return SearchResultsPresentationPolicy.visibleActiveFilterCount(
                sortOption: .popularityDesc, languageFilters: ["en-US"], yearFilter: nil, yearRangePreset: nil,
                selectedGenre: hasGenre ? genre : nil, supportsLanguageFilters: true,
                visibleMinimumRating: showsRating ? 7 : nil)
        }
        #expect(count(supportsRating: true, hasGenre: true, hasMood: false) == 2)
        #expect(count(supportsRating: true, hasGenre: false, hasMood: true) == 1)
        #expect(count(supportsRating: true, hasGenre: false, hasMood: false) == 0)
        #expect(count(supportsRating: false, hasGenre: true, hasMood: false) == 1)
    }

    @Test func spotlightRequiresOneSettledTitleRatherThanAnIncompleteGrid() {
        #expect(SearchResultsPresentationPolicy.showsSpotlight(isTitleSearch: true, resultCount: 1, hasMore: false))
        #expect(!SearchResultsPresentationPolicy.showsSpotlight(isTitleSearch: true, resultCount: 1, hasMore: true))
        #expect(!SearchResultsPresentationPolicy.showsSpotlight(isTitleSearch: true, resultCount: 2, hasMore: false))
        #expect(!SearchResultsPresentationPolicy.showsSpotlight(isTitleSearch: false, resultCount: 1, hasMore: false))
    }

    @Test func compactHeadingKeepsPaginationTruthful() {
        #expect(SearchResultsPresentationPolicy.resultCountText(loaded: 1, isPartial: false) == "1 result")
        #expect(SearchResultsPresentationPolicy.resultCountText(loaded: 1, isPartial: true) == "1 result shown")
        #expect(SearchResultsPresentationPolicy.resultCountText(loaded: 24, isPartial: true) == "24 results shown")
        #expect(SearchResultsPresentationPolicy.resultCountText(loaded: 92, isPartial: false) == "92 results")
    }

    @Test
    func bottomPaddingKeepsLastGridRowClearOfVisionWindowChrome() {
        #expect(SearchResultsPresentationPolicy.bottomViewportInset == 132)
        // The inset does the clearing. Padding on top of it left half a window empty.
        #expect(SearchResultsPresentationPolicy.bottomContentPadding <= VPSpace.section)
    }

    @Test
    func typeFilterSectionAppearsForCommittedSearchBrowseContextResultsOrFilters() {
        #expect(!SearchResultsPresentationPolicy.shouldShowTypeFilterSection(
            submittedQuery: "",
            hasSelectedGenre: false,
            hasActiveMoodCard: false,
            explorePhase: .idle,
            hasActiveFilters: false
        ))

        #expect(SearchResultsPresentationPolicy.shouldShowTypeFilterSection(
            submittedQuery: "dune",
            hasSelectedGenre: false,
            hasActiveMoodCard: false,
            explorePhase: .idle,
            hasActiveFilters: false
        ))
        #expect(SearchResultsPresentationPolicy.shouldShowTypeFilterSection(
            submittedQuery: "",
            hasSelectedGenre: true,
            hasActiveMoodCard: false,
            explorePhase: .idle,
            hasActiveFilters: false
        ))
        #expect(SearchResultsPresentationPolicy.shouldShowTypeFilterSection(
            submittedQuery: "",
            hasSelectedGenre: false,
            hasActiveMoodCard: true,
            explorePhase: .idle,
            hasActiveFilters: false
        ))
        #expect(SearchResultsPresentationPolicy.shouldShowTypeFilterSection(
            submittedQuery: "",
            hasSelectedGenre: false,
            hasActiveMoodCard: false,
            explorePhase: .results,
            hasActiveFilters: false
        ))
        #expect(SearchResultsPresentationPolicy.shouldShowTypeFilterSection(
            submittedQuery: "",
            hasSelectedGenre: false,
            hasActiveMoodCard: false,
            explorePhase: .idle,
            hasActiveFilters: true
        ))
        let omdbVisibleFilterCount = SearchResultsPresentationPolicy.visibleActiveFilterCount(
            sortOption: .popularityDesc,
            languageFilters: ["fr-FR"],
            yearFilter: nil,
            yearRangePreset: nil,
            selectedGenre: nil,
            supportsLanguageFilters: false
        )
        #expect(omdbVisibleFilterCount == 0)
        #expect(!SearchResultsPresentationPolicy.shouldShowTypeFilterSection(
            submittedQuery: "",
            hasSelectedGenre: false,
            hasActiveMoodCard: false,
            explorePhase: .idle,
            hasActiveFilters: omdbVisibleFilterCount > 0
        ))
    }

    @Test
    func compactAndResultsFilterSummariesUseNonDefaultFilters() {
        #expect(!SearchResultsPresentationPolicy.shouldShowFilterSummary(
            hasActiveMoodCard: false,
            hasSelectedGenre: false,
            sortOption: .popularityDesc,
            languageFilters: ["en-US"],
            yearFilter: nil,
            yearRangePreset: nil
        ))

        #expect(SearchResultsPresentationPolicy.shouldShowFilterSummary(
            hasActiveMoodCard: true,
            hasSelectedGenre: false,
            sortOption: .popularityDesc,
            languageFilters: ["en-US"],
            yearFilter: nil,
            yearRangePreset: nil
        ))
        #expect(SearchResultsPresentationPolicy.shouldShowFilterSummary(
            hasActiveMoodCard: false,
            hasSelectedGenre: true,
            sortOption: .popularityDesc,
            languageFilters: ["en-US"],
            yearFilter: nil,
            yearRangePreset: nil
        ))
        #expect(SearchResultsPresentationPolicy.shouldShowFilterSummary(
            hasActiveMoodCard: false,
            hasSelectedGenre: false,
            sortOption: .ratingDesc,
            languageFilters: ["en-US"],
            yearFilter: nil,
            yearRangePreset: nil
        ))
        #expect(SearchResultsPresentationPolicy.shouldShowFilterSummary(
            hasActiveMoodCard: false,
            hasSelectedGenre: false,
            sortOption: .popularityDesc,
            languageFilters: ["ja-JP"],
            yearFilter: nil,
            yearRangePreset: nil
        ))
        #expect(!SearchResultsPresentationPolicy.shouldShowFilterSummary(
            hasActiveMoodCard: false,
            hasSelectedGenre: false,
            sortOption: .popularityDesc,
            languageFilters: ["ja-JP"],
            yearFilter: nil,
            yearRangePreset: nil,
            supportsLanguageFilters: false
        ))
        #expect(SearchResultsPresentationPolicy.shouldShowFilterSummary(
            hasActiveMoodCard: false,
            hasSelectedGenre: false,
            sortOption: .popularityDesc,
            languageFilters: ["en-US"],
            yearFilter: 1999,
            yearRangePreset: nil
        ))
        #expect(SearchResultsPresentationPolicy.shouldShowFilterSummary(
            hasActiveMoodCard: false,
            hasSelectedGenre: false,
            sortOption: .popularityDesc,
            languageFilters: ["en-US"],
            yearFilter: nil,
            yearRangePreset: .classic
        ))

        #expect(!SearchResultsPresentationPolicy.shouldShowResultsFilterSummary(
            hasSelectedGenre: false,
            sortOption: .popularityDesc,
            languageFilters: [],
            yearFilter: nil,
            yearRangePreset: nil
        ))
        #expect(SearchResultsPresentationPolicy.shouldShowResultsFilterSummary(
            hasSelectedGenre: true,
            sortOption: .popularityDesc,
            languageFilters: ["en-US"],
            yearFilter: nil,
            yearRangePreset: nil
        ))
        #expect(SearchResultsPresentationPolicy.shouldShowResultsFilterSummary(
            hasSelectedGenre: false,
            sortOption: .ratingDesc,
            languageFilters: ["en-US"],
            yearFilter: nil,
            yearRangePreset: nil
        ))
        #expect(SearchResultsPresentationPolicy.shouldShowResultsFilterSummary(
            hasSelectedGenre: false,
            sortOption: .popularityDesc,
            languageFilters: ["fr-FR"],
            yearFilter: nil,
            yearRangePreset: nil
        ))
        #expect(!SearchResultsPresentationPolicy.shouldShowResultsFilterSummary(
            hasSelectedGenre: false,
            sortOption: .popularityDesc,
            languageFilters: ["fr-FR"],
            yearFilter: nil,
            yearRangePreset: nil,
            supportsLanguageFilters: false
        ))
        #expect(SearchResultsPresentationPolicy.shouldShowResultsFilterSummary(
            hasSelectedGenre: false,
            sortOption: .popularityDesc,
            languageFilters: ["en-US"],
            yearFilter: 1982,
            yearRangePreset: nil
        ))
        #expect(SearchResultsPresentationPolicy.shouldShowResultsFilterSummary(
            hasSelectedGenre: false,
            sortOption: .popularityDesc,
            languageFilters: ["en-US"],
            yearFilter: nil,
            yearRangePreset: .classic
        ))

        #expect(SearchResultsPresentationPolicy.visibleActiveFilterCount(
            sortOption: .ratingDesc,
            languageFilters: ["fr-FR"],
            yearFilter: 1982,
            yearRangePreset: nil,
            selectedGenre: Genre(id: 18, name: "Drama"),
            supportsLanguageFilters: false
        ) == 3)
        #expect(SearchResultsPresentationPolicy.visibleActiveFilterCount(
            sortOption: .popularityDesc,
            languageFilters: ["fr-FR"],
            yearFilter: nil,
            yearRangePreset: nil,
            selectedGenre: nil,
            supportsLanguageFilters: false
        ) == 0)
    }

    @Test
    func resultContextTitleUsesMoodGenreQueryThenBrowseFallback() {
        #expect(SearchResultsPresentationPolicy.resultsContextTitle(
            activeMoodCardTitle: "Comfort",
            selectedGenreName: "Horror",
            submittedQuery: "alien"
        ) == "Comfort")
        #expect(SearchResultsPresentationPolicy.resultsContextTitle(
            activeMoodCardTitle: nil,
            selectedGenreName: "Horror",
            submittedQuery: "alien"
        ) == "Horror")
        #expect(SearchResultsPresentationPolicy.resultsContextTitle(
            activeMoodCardTitle: nil,
            selectedGenreName: nil,
            submittedQuery: "alien"
        ) == "Results for \"alien\"")
        #expect(SearchResultsPresentationPolicy.resultsContextTitle(
            activeMoodCardTitle: nil,
            selectedGenreName: nil,
            submittedQuery: ""
        ) == "Browse Results")
    }

    @Test
    func resultContextSubtitleDistinguishesShownFromExhaustedResults() {
        #expect(SearchResultsPresentationPolicy.resultsContextSubtitle(
            activeMoodCardTitle: nil,
            activeMoodCardIsNewReleases: false,
            activeMoodCardIsFutureReleases: false,
            selectedGenreName: nil,
            submittedQuery: "dune",
            selectedType: .movie,
            resultCount: 20,
            resultsArePartial: true
        ) == "20 results shown for movies.")

        #expect(SearchResultsPresentationPolicy.resultsContextSubtitle(
            activeMoodCardTitle: nil,
            activeMoodCardIsNewReleases: false,
            activeMoodCardIsFutureReleases: false,
            selectedGenreName: nil,
            submittedQuery: "dune",
            selectedType: .movie,
            resultCount: 7
        ) == "7 results for movies.")

        #expect(SearchResultsPresentationPolicy.resultsContextSubtitle(
            activeMoodCardTitle: nil,
            activeMoodCardIsNewReleases: false,
            activeMoodCardIsFutureReleases: false,
            selectedGenreName: nil,
            submittedQuery: "dune",
            selectedType: .movie,
            resultCount: 1
        ) == "1 result for movies.")
    }

    @Test
    func resultContextSubtitleDistinguishesMoodSpecialsGenreQueryAndBrowse() {
        #expect(SearchResultsPresentationPolicy.resultsContextSubtitle(
            activeMoodCardTitle: "New Releases",
            activeMoodCardIsNewReleases: true,
            activeMoodCardIsFutureReleases: false,
            selectedGenreName: nil,
            submittedQuery: "",
            selectedType: .movie,
            sortName: DiscoverFilters.SortOption.titleAsc.displayName
        ) == "Recently released movies · Title A-Z")

        #expect(SearchResultsPresentationPolicy.resultsContextSubtitle(
            activeMoodCardTitle: "Coming Soon",
            activeMoodCardIsNewReleases: false,
            activeMoodCardIsFutureReleases: true,
            selectedGenreName: nil,
            submittedQuery: "",
            selectedType: .series,
            sortName: DiscoverFilters.SortOption.ratingDesc.displayName
        ) == "Upcoming TV shows · Highest Rated")

        #expect(SearchResultsPresentationPolicy.resultsContextSubtitle(
            activeMoodCardTitle: "Deep",
            activeMoodCardIsNewReleases: false,
            activeMoodCardIsFutureReleases: false,
            selectedGenreName: nil,
            submittedQuery: "",
            selectedType: nil
        ) == "Mood-led movies and TV shows you can tighten with filters or a direct search.")

        #expect(SearchResultsPresentationPolicy.resultsContextSubtitle(
            activeMoodCardTitle: nil,
            activeMoodCardIsNewReleases: false,
            activeMoodCardIsFutureReleases: false,
            selectedGenreName: "Science Fiction",
            submittedQuery: "",
            selectedType: .movie
        ) == "Popular movies in Science Fiction, ready for deeper filtering.")

        #expect(SearchResultsPresentationPolicy.resultsContextSubtitle(
            activeMoodCardTitle: nil,
            activeMoodCardIsNewReleases: false,
            activeMoodCardIsFutureReleases: false,
            selectedGenreName: nil,
            submittedQuery: "alien",
            selectedType: nil
        ) == "0 results for movies and TV shows.")

        #expect(SearchResultsPresentationPolicy.resultsContextSubtitle(
            activeMoodCardTitle: nil,
            activeMoodCardIsNewReleases: false,
            activeMoodCardIsFutureReleases: false,
            selectedGenreName: nil,
            submittedQuery: "",
            selectedType: nil
        ) == "Browse rails and direct search stay in the same place so you can pivot quickly.")
    }

    @Test
    func emptyStateQueryAndDisplayedSortOptionsStayStable() {
        #expect(SearchResultsPresentationPolicy.emptyStateQuery(from: "  alien  ") == "alien")
        #expect(SearchResultsPresentationPolicy.emptyStateQuery(from: " \n ") == "this selection")
        #expect(SearchResultsPresentationPolicy.displayedSortOptions() == [
            .popularityDesc,
            .ratingDesc,
            .releaseDateDesc,
            .titleAsc,
        ])
    }

    @Test
    func omdbCapabilitiesKeepYearAndRatingWhileRemovingUnsupportedDiscoveryControls() {
        let capabilities = OMDbService(apiKey: "unused").capabilities
        let draft = SearchFilterDraft(
            sortOption: .ratingDesc,
            selectedYear: 2024,
            selectedLanguages: ["fr-FR"],
            selectedGenre: Genre(id: 18, name: "Drama")
        )
        let normalized = SearchFilterCapabilityPolicy.normalizedDraft(
            draft,
            for: capabilities
        )

        #expect(normalized.sortOption == .ratingDesc)
        #expect(normalized.selectedYear == 2024)
        #expect(normalized.selectedLanguages == ["en-US"])
        #expect(normalized.selectedGenre == nil)
        #expect(SearchResultsPresentationPolicy.displayedSortOptions(capabilities: capabilities) == [
            .popularityDesc,
            .ratingDesc,
            .titleAsc,
        ])
        #expect(SearchFilterCapabilityPolicy.availableMoodCards(
            from: ExploreGenreCatalog.cards,
            capabilities: capabilities
        ).isEmpty)

        let unsupportedReleaseDraft = SearchFilterDraft(sortOption: .releaseDateDesc)
        #expect(SearchFilterCapabilityPolicy.normalizedDraft(
            unsupportedReleaseDraft,
            for: capabilities
        ).sortOption == .popularityDesc)
    }

    @Test
    func selectedContentDescriptorUsesStableSearchLabels() {
        #expect(SearchResultsPresentationPolicy.selectedContentDescriptor(selectedType: .movie) == "movies")
        #expect(SearchResultsPresentationPolicy.selectedContentDescriptor(selectedType: .series) == "TV shows")
        #expect(SearchResultsPresentationPolicy.selectedContentDescriptor(selectedType: nil) == "movies and TV shows")
    }
}

@Suite("Search Query Bar Policy")
struct SearchQueryBarPolicyTests {
    @Test
    func draftNormalizationDrivesSubmitAndClearState() {
        #expect(SearchQueryBarPolicy.trimmedDraft("  dune \n") == "dune")
        #expect(SearchQueryBarPolicy.canSubmit(localDraft: "  dune "))
        #expect(!SearchQueryBarPolicy.canSubmit(localDraft: " \n "))

        #expect(SearchQueryBarPolicy.showsClearButton(localDraft: " arrival ", submittedQuery: ""))
        #expect(SearchQueryBarPolicy.showsClearButton(localDraft: "", submittedQuery: "arrival"))
        #expect(!SearchQueryBarPolicy.showsClearButton(localDraft: " \n ", submittedQuery: ""))
    }

    @Test
    func selectingTheSameRecentQueryIsANewFieldSeed() {
        let previous = SearchQuerySeed(text: "Dune")
        let repeated = SearchQuerySeed(text: "Dune")
        #expect(previous.text == repeated.text)
        #expect(previous != repeated)
        #expect(previous == previous)
    }

    #if os(visionOS)
    @Test @MainActor func searchWorkspaceToolsReflowWithoutDroppingTheirTextLabels() throws {
        let controls = SearchWorkspaceControls(showsScopes: true) {
            HStack {
                ForEach(["All", "Movies", "TV Shows"], id: \.self) { scope in
                    Text(scope).font(.subheadline.weight(.semibold))
                        .padding(.horizontal, VPSpace.tight)
                        .frame(minHeight: VPSpace.minTapTarget)
                }
            }
        } tools: {
            Button { Issue.record("Rendering must not open Filters") } label: {
                SearchToolLabel(title: "Filters", symbol: "slider.horizontal.3", count: 2)
            }
            .buttonStyle(.plain)
            Button { Issue.record("Rendering must not open local search") } label: {
                SearchToolLabel(title: "On This Device", symbol: "internaldrive")
            }
            .buttonStyle(.plain)
            Menu {
                Button("Curate For Me") { Issue.record("Rendering must not request recommendations") }
            } label: {
                SearchToolLabel(title: "Recommendations", symbol: "sparkles")
            }
            .menuStyle(.borderlessButton)
        }
        var heights: [CGFloat] = []
        for (label, width, typeSize) in [
            ("standard", CGFloat(980), DynamicTypeSize.large),
            ("largest", CGFloat(600), .accessibility5),
            ("narrow", CGFloat(300), .accessibility5)
        ] {
            let renderer = ImageRenderer(content: controls.frame(width: width).padding(16)
                .background(Color.black)
                .environment(\.colorScheme, .dark)
                .environment(\.dynamicTypeSize, typeSize))
            renderer.scale = 2
            let image = try #require(renderer.uiImage)
            #expect(image.size.width == width + 32)
            heights.append(image.size.height)
            if let path = ProcessInfo.processInfo.environment["VPSTUDIO_SEARCH_INPUT_QA_EXPORT"] {
                try #require(image.pngData()).write(to: URL(fileURLWithPath: path).appendingPathComponent("search-toolbar-\(label).png"))
            }
        }
        #expect(heights[0] == VPSpace.minTapTarget + 32)
        #expect(heights[1] >= heights[0] + VPSpace.minTapTarget)
        #expect(heights[2] >= heights[1])
    }

    @Test @MainActor func actualSearchEntryRendersItsSubmitActionAtStandardAndLargestText() throws {
        let model = SearchViewModel()
        model.queryDraft = "Bleach Thousand-Year Blood War"
        let bar = SearchQueryBar(viewModel: model, seed: SearchQuerySeed(text: model.queryDraft),
            onSubmit: { _ in Issue.record("Rendering must not submit") },
            onClear: { Issue.record("Rendering must not clear") })
        var height: [CGFloat] = []
        for (label, size) in [("standard", DynamicTypeSize.large), ("largest", .accessibility5)] {
            let renderer = ImageRenderer(content: bar.frame(width: 470).padding(16)
                .background(Color.black)
                .environment(\.colorScheme, .dark)
                .environment(\.dynamicTypeSize, size))
            renderer.scale = 2
            let image = try #require(renderer.uiImage)
            #expect(image.size.width == 502)
            height.append(image.size.height)
            if let path = ProcessInfo.processInfo.environment["VPSTUDIO_SEARCH_INPUT_QA_EXPORT"] {
                try #require(image.pngData()).write(to: URL(fileURLWithPath: path).appendingPathComponent("search-entry-\(label).png"))
            }
        }
        #expect(height[1] >= height[0] + 30)
        #expect(model.submittedQuery.isEmpty && !model.isSearching)
    }
    #endif
}

@Suite("Search Language Option Policy")
struct SearchLanguageOptionPolicyTests {
    @Test
    func activeOptionsIgnoreDefaultOnlyAndUnknownOnlySelections() {
        #expect(SearchLanguageOption.activeOptions(for: ["en-US"]).isEmpty)
        #expect(SearchLanguageOption.activeOptions(for: ["xx-ZZ"]).isEmpty)
    }

    @Test
    func activeOptionsFollowCommonOrderAfterNormalization() {
        let activeOptions = SearchLanguageOption.activeOptions(for: ["xx-ZZ", "fr-FR", "en-US", "ja-JP"])
        #expect(activeOptions.map(\.code) == ["en-US", "fr-FR", "ja-JP"])
    }
}
