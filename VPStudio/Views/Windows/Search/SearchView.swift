import Combine
import SwiftUI

enum SearchShellCopyPolicy {
    static func title(
        explorePhase: ExplorePhase,
        submittedQuery: String,
        hasSelectedGenre: Bool,
        hasActiveMoodCard: Bool
    ) -> String {
        if explorePhase == .results || !submittedQuery.isEmpty {
            return "Search the catalog"
        }

        if hasSelectedGenre || hasActiveMoodCard {
            return "Hold the lane"
        }

        return "Find the next frame"
    }

    static func subtitle(
        activeMoodCardTitle: String?,
        selectedGenreName: String?,
        submittedQuery: String,
        supportsPersonCreditSearch: Bool = true
    ) -> String {
        if let activeMoodCardTitle {
            return "You are already inside \(activeMoodCardTitle.lowercased()) picks. Tighten the lane with search and filters without losing the browse context."
        }

        if let selectedGenreName {
            return "You are browsing \(selectedGenreName.lowercased()) picks. Search can get precise while the editorial browse lane stays open."
        }

        if !submittedQuery.isEmpty {
            return "Tighten the query, switch type, or add filters."
        }

        if supportsPersonCreditSearch {
            return "Search a title, actor, or keyword — or let AI pick for you."
        }
        return "Search a title or keyword — or let AI pick for you."
    }
}

enum SearchLoadingPresentationMode: Equatable {
    case idle
    case blockingSkeleton
    case refreshingRetainedResults
    case empty
    case error
    case results
}

enum SearchLoadingPresentationPolicy {
    static let refreshTitle = "Updating results…"

    static func presentationMode(
        explorePhase: ExplorePhase,
        resultCount: Int,
        aiRecommendationCount: Int
    ) -> SearchLoadingPresentationMode {
        let hasRetainedResults = resultCount > 0 || aiRecommendationCount > 0

        if explorePhase == .searching {
            return hasRetainedResults ? .refreshingRetainedResults : .blockingSkeleton
        }

        switch explorePhase {
        case .idle:
            return .idle
        case .searching:
            return .blockingSkeleton
        case .results:
            return .results
        case .empty:
            return .empty
        case .error:
            return .error
        }
    }
}

enum SearchAutoOpenPolicy {
    static func selectedResult(
        from results: [MediaPreview],
        preferredTitle: String?
    ) -> MediaPreview? {
        let normalizedPreferredTitle = preferredTitle?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        if let normalizedPreferredTitle, !normalizedPreferredTitle.isEmpty,
           let preferredResult = results.first(where: {
               $0.title.lowercased().contains(normalizedPreferredTitle)
           }) {
            return preferredResult
        }

        return results.first
    }
}

enum SearchResultsPresentationPolicy {
    /// Added to the viewport inset below, which already clears the window edge.
    /// The tab bar hangs outside the window and needs no room in here.
    static let bottomContentPadding: CGFloat = VPSpace.roomy
    static let bottomViewportInset: CGFloat = 132

    static func showsSpotlight(isTitleSearch: Bool, resultCount: Int, hasMore: Bool) -> Bool {
        isTitleSearch && resultCount == 1 && !hasMore
    }

    static func resultCountText(loaded: Int, isPartial: Bool, checkingTitleMatches: Bool = false) -> String {
        let count = loaded == 1 ? "1 result" : "\(formattedCount(loaded)) results"
        if checkingTitleMatches { return "\(count) so far" }
        return isPartial ? "\(count) shown" : count
    }

    static func shouldShowTypeFilterSection(
        submittedQuery: String,
        hasSelectedGenre: Bool,
        hasActiveMoodCard: Bool,
        explorePhase: ExplorePhase,
        hasActiveFilters: Bool
    ) -> Bool {
        !submittedQuery.isEmpty
            || hasSelectedGenre
            || hasActiveMoodCard
            || explorePhase == .results
            || hasActiveFilters
    }

    static func shouldShowFilterSummary(
        hasActiveMoodCard: Bool,
        hasSelectedGenre: Bool,
        sortOption: DiscoverFilters.SortOption,
        languageFilters: Set<String>,
        yearFilter: Int?,
        yearRangePreset: YearRangePreset?,
        supportsLanguageFilters: Bool = true,
        supportsGenreFilters: Bool = true,
        supportsYearFilters: Bool = true,
        supportsReleaseDateFilters: Bool = true
    ) -> Bool {
        hasActiveMoodCard
            || (supportsGenreFilters && hasSelectedGenre)
            || isVisibleNonDefaultSort(
                sortOption,
                supportsReleaseDateFilters: supportsReleaseDateFilters
            )
            || (supportsLanguageFilters && isExplicitLanguageSelection(languageFilters))
            || (supportsYearFilters && (yearFilter != nil || yearRangePreset != nil))
    }

    static func shouldShowResultsFilterSummary(
        hasSelectedGenre: Bool,
        sortOption: DiscoverFilters.SortOption,
        languageFilters: Set<String>,
        yearFilter: Int?,
        yearRangePreset: YearRangePreset?,
        supportsLanguageFilters: Bool = true,
        supportsGenreFilters: Bool = true,
        supportsYearFilters: Bool = true,
        supportsReleaseDateFilters: Bool = true
    ) -> Bool {
        isVisibleNonDefaultSort(
            sortOption,
            supportsReleaseDateFilters: supportsReleaseDateFilters
        )
            || (supportsGenreFilters && hasSelectedGenre)
            || (supportsLanguageFilters && isExplicitLanguageSelection(languageFilters))
            || (supportsYearFilters && (yearFilter != nil || yearRangePreset != nil))
    }

    static func visibleActiveFilterCount(
        sortOption: DiscoverFilters.SortOption,
        languageFilters: Set<String>,
        yearFilter: Int?,
        yearRangePreset: YearRangePreset?,
        selectedGenre: Genre?,
        supportsLanguageFilters: Bool,
        supportsGenreFilters: Bool = true,
        supportsYearFilters: Bool = true,
        supportsReleaseDateFilters: Bool = true,
        visibleMinimumRating: Double? = nil
    ) -> Int {
        var count = 0
        if isVisibleNonDefaultSort(
            sortOption,
            supportsReleaseDateFilters: supportsReleaseDateFilters
        ) { count += 1 }
        if supportsYearFilters && (yearFilter != nil || yearRangePreset != nil) { count += 1 }
        if supportsLanguageFilters && isExplicitLanguageSelection(languageFilters) { count += 1 }
        if supportsGenreFilters && selectedGenre != nil { count += 1 }
        if visibleMinimumRating != nil { count += 1 }
        return count
    }

    static func selectedContentDescriptor(selectedType: MediaType?) -> String {
        switch selectedType {
        case .movie?: return "movies"
        case .series?: return "TV shows"
        case nil: return "movies and TV shows"
        }
    }

    static func resultsContextTitle(
        activeMoodCardTitle: String?,
        selectedGenreName: String?,
        submittedQuery: String
    ) -> String {
        if let activeMoodCardTitle {
            return activeMoodCardTitle
        }

        if let selectedGenreName {
            return selectedGenreName
        }

        if !submittedQuery.isEmpty {
            return "Results for \"\(submittedQuery)\""
        }

        return "Browse Results"
    }

    /// Grouped thousands for long, retained result lists.
    static func formattedCount(_ value: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale.current
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }

    static func resultsContextSubtitle(
        activeMoodCardTitle: String?,
        activeMoodCardIsNewReleases: Bool,
        activeMoodCardIsFutureReleases: Bool,
        selectedGenreName: String?,
        submittedQuery: String,
        selectedType: MediaType?,
        resultCount: Int = 0,
        resultsArePartial: Bool = false,
        sortName: String? = nil
    ) -> String {
        let descriptor = selectedContentDescriptor(selectedType: selectedType)

        if activeMoodCardTitle != nil {
            if activeMoodCardIsNewReleases {
                return sortName.map { "Recently released \(descriptor) · \($0)" } ?? "Recently released \(descriptor)."
            }

            if activeMoodCardIsFutureReleases {
                return sortName.map { "Upcoming \(descriptor) · \($0)" } ?? "Upcoming \(descriptor)."
            }

            return "Mood-led \(descriptor) you can tighten with filters or a direct search."
        }

        if let selectedGenreName {
            return "Popular \(descriptor) in \(selectedGenreName), ready for deeper filtering."
        }

        if !submittedQuery.isEmpty {
            let countText = resultCountText(loaded: resultCount, isPartial: resultsArePartial)
            if let sortName {
                return "\(countText) for \(descriptor), sorted by \(sortName.lowercased())."
            }
            return "\(countText) for \(descriptor)."
        }

        return "Browse rails and direct search stay in the same place so you can pivot quickly."
    }

    static func emptyStateQuery(from query: String) -> String {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "this selection" : trimmed
    }

    static func displayedSortOptions(
        capabilities: MetadataProviderCapabilities? = nil
    ) -> [DiscoverFilters.SortOption] {
        let options: [DiscoverFilters.SortOption] = [
            .popularityDesc,
            .ratingDesc,
            .releaseDateDesc,
            .titleAsc,
        ]
        guard let capabilities else { return options }
        return SearchFilterCapabilityPolicy.displayedSortOptions(
            from: options,
            capabilities: capabilities
        )
    }

    private static func isVisibleNonDefaultSort(
        _ option: DiscoverFilters.SortOption,
        supportsReleaseDateFilters: Bool
    ) -> Bool {
        guard option != .popularityDesc else { return false }
        switch option {
        case .releaseDateDesc, .releaseDateAsc:
            return supportsReleaseDateFilters
        case .ratingDesc, .ratingAsc,
             .popularityDesc, .popularityAsc, .titleAsc:
            return true
        }
    }

    private static func isExplicitLanguageSelection(_ languageFilters: Set<String>) -> Bool {
        languageFilters != ["en-US"] && !languageFilters.isEmpty
    }
}

/// Policy for the companion `searchDetailInitialAction` that rides alongside the
/// Search tab's pushed detail selection. The action must be reset to `.none` the
/// moment the selection clears (back-nav), otherwise a `.playBestCached` set for an
/// AI Pick "Play" leaks into the NEXT plain row tap and auto-plays instead of opening
/// Detail normally (regression from the one-tap-play work, f62f2e8).
enum SearchDetailActionResetPolicy {
    /// The action that should accompany a new selection value. A `nil` selection
    /// (the binding clearing on back-nav) always resets to `.none`; a non-nil
    /// selection preserves the caller-supplied `intendedAction`.
    static func resolvedAction(
        forNewSelection newSelection: MediaPreview?,
        intendedAction: DetailInitialAction
    ) -> DetailInitialAction {
        newSelection == nil ? .none : intendedAction
    }
}

enum SearchQueryBarPolicy {
    static func trimmedDraft(_ draft: String) -> String {
        draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func showsClearButton(localDraft: String, submittedQuery: String) -> Bool {
        !trimmedDraft(localDraft).isEmpty || !submittedQuery.isEmpty
    }

    static func canSubmit(localDraft: String) -> Bool {
        !trimmedDraft(localDraft).isEmpty
    }
}

struct ExploreStarterTitle: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let query: String
    let symbol: String
}

enum ExploreStarterTitlePolicy {
    static let chipMinWidth: CGFloat = 150
    static let chipMaxWidth: CGFloat = 190
    static let chipMinHeight = VPSpace.minTapTarget
    static let chipSpacing: CGFloat = 10
    static let titleMinimumScale: CGFloat = 0.82

    static let titles: [ExploreStarterTitle] = [
        ExploreStarterTitle(id: "dune-part-two", title: "Dune: Part Two", query: "Dune: Part Two", symbol: "film"),
        ExploreStarterTitle(id: "severance", title: "Severance", query: "Severance", symbol: "tv"),
        ExploreStarterTitle(id: "oppenheimer", title: "Oppenheimer", query: "Oppenheimer", symbol: "atom"),
        ExploreStarterTitle(id: "the-bear", title: "The Bear", query: "The Bear", symbol: "play.rectangle"),
        ExploreStarterTitle(id: "inside-out-2", title: "Inside Out 2", query: "Inside Out 2", symbol: "face.smiling"),
        ExploreStarterTitle(id: "the-last-of-us", title: "The Last of Us", query: "The Last of Us", symbol: "star"),
    ]

    /// The catalog's trending titles, movies and shows alternating, one chip per title.
    static func titles(movies: [MediaPreview], series: [MediaPreview], count: Int = 6) -> [ExploreStarterTitle] {
        var picked: [ExploreStarterTitle] = []
        var seen = Set<String>()
        for index in 0..<max(movies.count, series.count) {
            for item in [index < movies.count ? movies[index] : nil, index < series.count ? series[index] : nil] {
                guard let item, picked.count < count else { continue }
                let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty, seen.insert(title.lowercased()).inserted else { continue }
                picked.append(ExploreStarterTitle(id: item.id, title: title, query: title,
                                                  symbol: item.type == .series ? "tv" : "film"))
            }
        }
        return picked
    }

    /// How long the start page must stay before it asks for trending titles.
    static let settleDelay: Duration = .milliseconds(300)

    /// A catalog with a live trending list shows only its own titles (none
    /// while loading, after a failed read, or when it has none, and then no
    /// heading either). A catalog without one (OMDb's curated snapshot) and
    /// an install with no catalog keep the fixed list.
    static func shown(catalogAccess: SearchCatalogAccess, hasLiveTrending: Bool,
                      catalogTitles: [ExploreStarterTitle]?) -> [ExploreStarterTitle] {
        catalogAccess == .ready && hasLiveTrending ? (catalogTitles ?? []) : titles
    }

    static func gridColumns() -> [GridItem] {
        [
            GridItem(
                .adaptive(minimum: chipMinWidth, maximum: chipMaxWidth),
                spacing: chipSpacing,
                alignment: .top
            )
        ]
    }

    static func accessibilityLabel(for title: ExploreStarterTitle) -> String {
        "Search for \(title.title)"
    }
}

private struct ExploreStarterTitleShelf: View {
    let titles: [ExploreStarterTitle]
    let onSelect: (ExploreStarterTitle) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Starter Titles")
                .vpScaledFont(18, weight: .bold, design: .rounded, relativeTo: .title3)
                .foregroundStyle(VPColor.neutral)

            LazyVGrid(
                columns: ExploreStarterTitlePolicy.gridColumns(),
                alignment: .leading,
                spacing: ExploreStarterTitlePolicy.chipSpacing
            ) {
                ForEach(titles) { title in
                    Button {
                        onSelect(title)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: title.symbol)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(VPColor.textSecondary)
                                .frame(width: 14, height: 14)

                            Text(title.title)
                                .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                                .foregroundStyle(VPColor.textPrimary)
                                .lineLimit(1)
                                .minimumScaleFactor(ExploreStarterTitlePolicy.titleMinimumScale)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .frame(
                            maxWidth: .infinity,
                            minHeight: ExploreStarterTitlePolicy.chipMinHeight,
                            alignment: .leading
                        )
                        .background {
                            RoundedRectangle(cornerRadius: VPRadius.chip, style: .continuous)
                                .fill(VPColor.neutral.opacity(0.07))
                                .overlay {
                                    RoundedRectangle(cornerRadius: VPRadius.chip, style: .continuous)
                                        .fill(
                                            LinearGradient(
                                                colors: [
                                                    VPColor.neutral.opacity(0.07),
                                                    .clear,
                                                ],
                                                startPoint: .top,
                                                endPoint: .bottom
                                            )
                                        )
                                }
                                .overlay {
                                    RoundedRectangle(cornerRadius: VPRadius.chip, style: .continuous)
                                        .stroke(VPColor.neutral.opacity(0.11), lineWidth: 0.75)
                                }
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(ExploreStarterTitlePolicy.accessibilityLabel(for: title)))
                    #if os(visionOS)
                    .hoverEffect(.highlight)
                    #endif
                }
            }
        }
        .frame(maxWidth: ExploreGenreTilePolicy.maxGridWidth, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}

struct SearchView: View {
    @Environment(\.vpLanguage) private var navText
    @Environment(\.browsingExperience) private var experience
    @Environment(AppState.self) private var appState
    private var presentPlayerWindow = PlayerWindowPresentation()
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(VPDesignFlags.useObsidianGlassKey) private var useObsidianGlass = true
    @State private var viewModel = SearchViewModel()
    @Environment(\.browserPageIsShown) private var pageIsShown
    /// For what Search draws. `ownsNavigation` is for what it opens.
    private var isShown: Bool { appState.isShown(.search, page: pageIsShown) }
    /// False from the moment another tab is pressed, one turn before Search leaves the screen.
    private var ownsNavigation: Bool { appState.selectedTab == .search }
    private var ownsVisibleResultsViewport: Bool {
        appState.searchDetailSelection == nil && !appState.isMainWindowSuppressedForPlayer
    }
    private var allowsResultsViewportPaging: Bool {
        ownsVisibleResultsViewport && !disablesAutomaticTasks && isShown
            && appState.activePlayerSession == nil && !appState.isResettingAllData && scenePhase != .background
            && !isShowingFilters && !isShowingDeviceCatalog && !isShowingMetadataSettings && serverResumeSheet == nil
            && assistantWorkspace == nil
    }
    /// Pushed detail for the Search tab, hoisted to AppState so it survives the player
    /// dismissing/re-opening the main window (see `AppState.searchDetailSelection`).
    private var searchSelection: Binding<MediaPreview?> {
        appState.retainedBrowserDestination(.search, \.searchDetailSelection)
    }
    @State private var metadataReloadTask: Task<Void, Never>?
    private enum ResultCoordinateSpace: Hashable { case scrollContent }

    private struct GridOriginKey: Equatable, Sendable {
        let layout: SearchViewportLayout
        let generation: Int
        let episodeLabel: String?
        let episodeName: String?
        let episodeStatus: SearchExactEpisodeStatus?
        let episodeRetry: SearchEpisodeCheckRetryStatus?
        let originalTitleMatch: String?
        let artworkAvailableAtLargeText: Bool?
        let resumeSummary: String?
        let serverRecovery: SearchServerHistoryRecovery.Status?
        let error: String?
        let offersResumeSourceRecovery: Bool
        let comparison: SearchTitleComparisonLayout
    }

    private struct GridOriginSample: Equatable, Sendable {
        let key: GridOriginKey
        let y: CGFloat?
    }

    @State private var gridOriginSample: GridOriginSample?
    private typealias SpotlightResumeScope = SearchSpotlightResumeWorkspace.Request
    private struct SpotlightResumeOpening: Equatable {
        let id = UUID()
        let scope: SpotlightResumeScope
        var historyCommitFence: ResumeHistoryCommitFence? = nil

        static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id && lhs.scope == rhs.scope }
    }
    private typealias SpotlightWatchedSelection = SearchSpotlightResumeWorkspace.WatchedSelection
    @State private var spotlightResumeWorkspace = SearchSpotlightResumeWorkspace()
    @State private var spotlightResumeOpening: SpotlightResumeOpening?
    @State private var spotlightResumeTask: Task<Void, Never>?
    @State private var spotlightResumeError: String?
    @State private var spotlightResumeSourceRecovery: SearchSpotlightResumeSourceRecovery?
    private struct ServerResumeScope: Equatable {
        let target: YAWFExactSearchResumeTarget
        let access: YAWFCatalogAccess
        let searchGeneration: Int
        let dataGeneration: UInt64
        let revision: UInt64
    }
    private struct ServerResumeSelection: Identifiable {
        let id = UUID()
        let scope: ServerResumeScope
        let resume: YAWFExactSearchResume
    }
    private struct ServerResumePresentation: Identifiable {
        let id = UUID()
        let selection: ServerResumeSelection
    }
    @State private var serverResumeRevision: UInt64 = 0
    @State private var serverResumeRead = SearchServerHistoryRead<ServerResumeScope, ServerResumeSelection>()
    @State private var serverNextRead = SearchServerHistoryRead<UUID, Episode>()
    @State private var checkingServerQueueID: UUID?
    @State private var serverResumeSheet: ServerResumePresentation?
    private struct EpisodeMetadataScope: Equatable {
        let target: SearchExactEpisodeTarget
        let generation: Int
        let dataGeneration: UInt64
    }
    @State private var catalogEpisode = SearchEpisodeCheck<EpisodeMetadataScope>()
    @State private var selectedYear: Int? = nil
    @State private var selectedYearRangePreset: YearRangePreset? = nil
    @State private var selectedMinimumRating: Double? = nil
    @State private var selectedLanguages: Set<String> = ["en-US"]
    @State private var selectedOriginalLanguage: String?
    @State private var isShowingFilters = false
    @State private var isShowingDeviceCatalog = false
    @State private var deviceCatalogSeed: DeviceCatalogQuery?
    @State private var assistantWorkspace: SearchAssistantWorkspace?
    @State private var isShowingMetadataSettings = false
    @State private var restoredDeviceCatalog: DeviceCatalogPlaybackReturn?
    @State private var deviceCatalogLaunchID: UUID?
    @State private var deviceCatalogHistoryFence: ResumeHistoryCommitFence?
    // Genre + sort are local drafts (like year/language) so the filter sheet commits ALL filters
    // once via applyFilterDraft on Apply, instead of live-browsing genre/sort on every change.
    @State private var draftSortOption: DiscoverFilters.SortOption = .popularityDesc
    @State private var draftGenre: Genre?
    private var userRatings: [String: TasteEvent] { appState.browserTasteRatings.ratings }
    @State private var hasHydratedRecentSearches = false
    @State private var recentSearchReloadID = 0
    @State private var hasAppliedSearchQARuntime = false
    @State private var hasAutoOpenedQAResult = false
    @State private var querySeed = SearchQuerySeed(text: "")
    /// Trakt gating for the "For You" affordance, loaded async in `.task`
    /// (SettingsManager reads are async) and evaluated via `PersonalizedRecsGatePolicy`.
    @State private var hasTraktToken = false
    @State private var traktHistorySyncEnabled = false
    private let contentMaxWidth: CGFloat = 1440
    private let disablesAutomaticTasks: Bool

    init(
        initialViewModel: SearchViewModel? = nil,
        initialSearchDraft: String = "",
        disablesAutomaticTasks: Bool = false
    ) {
        _viewModel = State(initialValue: initialViewModel ?? SearchViewModel())
        let restoredDraft = initialSearchDraft.isEmpty ? initialViewModel?.queryDraft ?? "" : initialSearchDraft
        _querySeed = State(initialValue: SearchQuerySeed(text: restoredDraft))
        self.disablesAutomaticTasks = disablesAutomaticTasks
    }

    private var searchLoadingPresentation: SearchLoadingPresentationMode {
        SearchLoadingPresentationPolicy.presentationMode(
            explorePhase: viewModel.explorePhase,
            resultCount: viewModel.results.count,
            aiRecommendationCount: viewModel.aiRecommendations.count
        )
    }

    private var catalogAccess: SearchCatalogAccess {
        disablesAutomaticTasks ? .ready : viewModel.catalogAccess
    }

    private var supportsSearchLanguageFilters: Bool {
        viewModel.metadataCapabilities.supportsOriginalLanguageFiltering
    }

    private var supportsSearchGenreFilters: Bool {
        viewModel.metadataCapabilities.supportsGenreFiltering
    }

    private var canEditBrowseFilters: Bool { !isTitleSearch && !viewModel.hasQueryText }
    private var visibleBrowseGenre: Genre? { !isTitleSearch && supportsSearchGenreFilters ? viewModel.selectedGenre : nil }
    private var visibleBrowseMood: ExploreMoodCard? { isTitleSearch ? nil : viewModel.activeMoodCard }

    private var supportsSearchYearFilters: Bool {
        viewModel.metadataCapabilities.supportsYearFiltering
    }

    private var supportsSearchReleaseDateFilters: Bool {
        viewModel.metadataCapabilities.supportsReleaseDateRangeFiltering
    }

    var body: some View {
        #if DEBUG
        let _ = QARuntimeOptions.printsRedrawCauses ? Self._printChanges() : ()
        #endif
        ZStack {
            // Match the rest of the app's Obsidian-Glass background instead of the legacy
            // purple menu background (Explore was missed in the v2.0.1 migration).
            if useObsidianGlass {
                VPBackground(suppressesMaterial: true)
            } else {
                VPMenuBackground()
                    .ignoresSafeArea()
            }

            if catalogAccess == .ready {
                onlineSearch
            } else {
                catalogEntry
            }
        }
        #if !os(macOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .opensTitle(searchSelection, appState.openTitle(
            appState.searchDetailSelection, at: .search, action: appState.searchDetailInitialAction,
            request: appState.searchDetailPlaybackRequest))
        .task(id: viewModel.quickJumpRevision) {
            guard !disablesAutomaticTasks else { return }
            #if DEBUG && targetEnvironment(simulator)
            if FunctionalSimulatorQA.tracesSearchViewportLifecycle {
                FunctionalSimulatorQA.traceSearchViewportLifecycle("root-task-start",
                    detail: "detail=\(appState.searchDetailSelection != nil) suppressed=\(appState.isMainWindowSuppressedForPlayer)")
            }
            #endif
            restoreDeviceCatalogAfterPlayback()
            #if DEBUG && targetEnvironment(simulator)
            if !isShowingDeviceCatalog, searchEntryQARoute == nil, FunctionalSimulatorQA.claimDeviceCatalogStage("open") {
                openDeviceCatalog()
            }
            #endif
            if querySeed.text != viewModel.queryDraft, !viewModel.queryDraft.isEmpty {
                querySeed = SearchQuerySeed(text: viewModel.queryDraft)
            }
            await reloadMetadataConfigurationAndSearch()
            await reloadPersonalizedRecsGate()
            applySearchQARuntimeIfNeeded()
            #if DEBUG && targetEnvironment(simulator)
            if FunctionalSimulatorQA.isEnabled, QARuntimeOptions.autoOpenSearchFilterSheet,
               ProcessInfo.processInfo.environment["VPSTUDIO_QA_FUNCTIONAL_FILTERS"] != "1",
               catalogAccess == .ready, appState.selectedTab == .search {
                openSearchFilters()
            }
            await exerciseBrowseLanguageFiltersIfRequested()
            await exerciseEpisodeSearchFromBrowseIfRequested()
            await exerciseTitleFilterConflictIfRequested()
            await exerciseSearchEntryIfNeeded()
            await FunctionalSimulatorQA.exerciseBrowserPlaybackReturn(appState: appState, viewModel: viewModel)
            #endif
        }
        .task(id: recentSearchReloadID) {
            guard !disablesAutomaticTasks else { return }
            await viewModel.loadRecentSearchesAndAwait(from: appState.settingsManager)
            guard !Task.isCancelled else { return }
            hasHydratedRecentSearches = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .recentSearchPrivacyDidChange)) { notification in
            guard !disablesAutomaticTasks,
                  (notification.object as? SettingsManager) === appState.settingsManager else { return }
            viewModel.invalidateRecentSearchPrivacy()
            reloadRecentSearchHistory()
            invalidateSpotlightResume()
            invalidateServerResume()
        }
        .onReceive(NotificationCenter.default.publisher(for: .watchHistoryDidChange)) { _ in
            guard !disablesAutomaticTasks, let scope = spotlightResumeReadScope else { return }
            if let opening = spotlightResumeOpening, opening.scope == scope, let fence = opening.historyCommitFence {
                fence.recordHistoryChange()
                return
            }
            invalidateSpotlightResume(keepingCard: true)
        }
        .onChange(of: showsSpotlightResume) { _, canRead in
            if !canRead { invalidateSpotlightResume(keepingCard: true) }
        }
        .onChange(of: spotlightResumeTarget) { _, target in
            spotlightResumeWorkspace.discardIfRetired(by: target)
            spotlightResumeError = nil
            spotlightResumeSourceRecovery = nil
        }
        .onChange(of: serverResumeScope) { _, scope in
            serverResumeRead.retire(unless: scope)
            serverNextRead.retire(unless: serverNextOwner?.id)
            if serverResumeSheet?.selection.scope != scope { serverResumeSheet = nil }
        }
        .onChange(of: appState.yawfHistoryProgressFeedback) { _, feedback in
            if feedback == .saved || feedback == .conflict { invalidateServerResume() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .tasteProfileDidChange)) { _ in
            guard !disablesAutomaticTasks else { return }
            appState.refreshBrowserTasteRatings(invalidatePending: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: .metadataApiKeyDidChange)) { _ in
            guard !disablesAutomaticTasks else { return }
            closeAssistant()
            invalidateSpotlightResume()
            refreshMetadataConfiguration(forceReload: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: .yawfCatalogConnectionDidChange)) { _ in
            guard !disablesAutomaticTasks else { return }
            closeAssistant()
            invalidateSpotlightResume()
            invalidateServerResume()
            if viewModel.isUsingYAWFCatalog { appState.searchDetailSelection = nil }
            viewModel.invalidateYAWFCatalog()
            refreshMetadataConfiguration(forceReload: true)
        }
        .onDisappear {
            #if DEBUG && targetEnvironment(simulator)
            if FunctionalSimulatorQA.tracesSearchViewportLifecycle {
                FunctionalSimulatorQA.traceSearchViewportLifecycle("root-disappear",
                    detail: "detail=\(appState.searchDetailSelection != nil) suppressed=\(appState.isMainWindowSuppressedForPlayer)")
            }
            #endif
            // A retained browser can become visible again with different
            // privacy settings. Require confirmation before showing Recents.
            hasHydratedRecentSearches = false
            closeAssistant()
            invalidateSpotlightResume(keepingCard: appState.isMainWindowSuppressedForPlayer || appState.searchDetailSelection != nil)
            invalidateServerResume()
            viewModel.cancelInFlightWork()
            metadataReloadTask?.cancel()
            metadataReloadTask = nil
        }
        .onChange(of: searchResultIDsForQAAutoOpen) { _, _ in
            applySearchResultQARuntimeIfNeeded()
        }
        .sheet(item: $serverResumeSheet) { presentation in
            let selected = presentation.selection
            NavigationStack {
                YAWFViewingHistoryView(searchResume: selected.resume, ownsSearchResume: {
                    ownsNavigation && serverResumeSheet?.id == presentation.id && serverResumeScope == selected.scope
                        && serverResumeResult?.id == selected.id
                }, refreshSearchResume: {
                    guard serverResumeSheet?.id == presentation.id else { return }
                    invalidateServerResume()
                },
                   openSearchEpisodeDetails: savedServerEpisodeAction(for: selected,
                      origin: .readySources(presentation: presentation.id)))
            }
        }
        .sheet(isPresented: $isShowingDeviceCatalog, onDismiss: {
            if !isShowingDeviceCatalog {
                restoredDeviceCatalog = nil
                deviceCatalogSeed = nil
            }
        }) {
            let catalog = DeviceCatalogSearch(database: appState.database)
            let localQuery = restoredDeviceCatalog?.bookmark.query ?? deviceCatalogSeed ?? .init(
                text: viewModel.queryDraft.isEmpty ? viewModel.submittedQuery : viewModel.queryDraft,
                type: viewModel.selectedType)
            DeviceCatalogSheet(workspace: DeviceCatalogWorkspace { query, cursor in
                try await catalog.search(query, after: cursor)
            }, text: localQuery.text, type: localQuery.type, initialTitle: restoredDeviceCatalog?.bookmark.title,
               restoringList: restoredDeviceCatalog?.bookmark.list,
               readDownloads: { title, intent in
                   try await appState.deviceCatalogDownloads(for: title, returning: restoredDeviceCatalog,
                        requestedEpisode: intent.episode, requestedSeason: intent.requestedSeason)
               },
               playDownload: playFromDeviceCatalog, playNext: playNextFromDeviceCatalog, openDownloads: {
                isShowingDeviceCatalog = false
                appState.selectedTab = .downloads
            })
        }
        .onChange(of: appState.canRestoreDeviceCatalog) { _, ready in
            if ready { restoreDeviceCatalogAfterPlayback() }
        }
        .onBrowserWatchHistoryChange {
            deviceCatalogHistoryFence?.recordHistoryChange()
        }
        .onReceive(NotificationCenter.default.publisher(for: .guestModeDidChange, object: appState)) { _ in
            deviceCatalogLaunchID = nil
        }
        .onChange(of: appState.isSwitchingYAWFViewingProfile) { _, switching in
            if switching { closeAssistant() }
        }
        .onChange(of: appState.isResettingAllData) { _, resetting in
            if resetting {
                closeAssistant()
                invalidateSpotlightResume()
                restoredDeviceCatalog = nil
                deviceCatalogSeed = nil
                isShowingDeviceCatalog = false
                isShowingMetadataSettings = false
            }
        }
        .onChange(of: experience) { _, mode in
            if mode == .simple { assistantWorkspace = nil }
        }
        .sheet(item: $assistantWorkspace) { workspace in
            NavigationStack {
                SearchAssistantSheet(workspace: workspace, onClose: closeAssistant) { preview in
                    guard assistantWorkspace === workspace, !viewModel.catalogNeedsReload,
                          appState.selectedTab == .search, !appState.isResettingAllData,
                          !appState.isSwitchingYAWFViewingProfile else { return }
                    if let access = workspace.serverAccess {
                        guard viewModel.yawfResumeCatalogAccess == access else { return }
                    } else {
                        guard viewModel.localAssistantCatalog != nil else { return }
                    }
                    closeAssistant()
                    openDetail(for: preview, action: .none)
                }
            }
        }
        .sheet(isPresented: $isShowingMetadataSettings, onDismiss: {
            refreshMetadataConfiguration()
        }) {
            MetadataSettingsSheet(doneAccessibilityID: "search.metadataSettings.done", onDone: closeMetadataSettings)
        }
        .sheet(isPresented: $isShowingFilters) {
            ExploreFilterSheet(
                sortOption: $draftSortOption,
                selectedYear: $selectedYear,
                selectedYearRangePreset: $selectedYearRangePreset,
                selectedLanguages: $selectedLanguages,
                genres: canEditBrowseFilters && supportsSearchGenreFilters ? viewModel.genres : [],
                selectedGenre: $draftGenre,
                selectedMinimumRating: $selectedMinimumRating,
                displayedSortOptions: displayedSortOptions,
                selectedOriginalLanguage: $selectedOriginalLanguage,
                showsGenreFilters: canEditBrowseFilters && supportsSearchGenreFilters,
                showsYearFilters: supportsSearchYearFilters,
                showsLanguageFilters: supportsSearchLanguageFilters,
                showsReleaseDateSortOptions: supportsSearchReleaseDateFilters,
                supportsRatingFilter: canEditBrowseFilters && viewModel.metadataCapabilities.discoverySemantics != .unavailable,
                hasActiveMoodBrowse: visibleBrowseMood != nil,
                canFilterOriginalLanguage: canEditBrowseFilters,
                onApply: applySearchFilterDraft
            )
        }
    }

    private func applySearchFilterDraft() {
        // Title searches don't apply the discovery-only filters. Preserve the
        // saved lane even if Reset Draft cleared the sheet's hidden fields.
        let browse = viewModel.currentFilterDraft
        viewModel.applyFilterDraft(SearchFilterDraft(
            sortOption: draftSortOption,
            selectedYear: supportsSearchYearFilters ? selectedYear : nil,
            selectedYearRangePreset: supportsSearchYearFilters ? selectedYearRangePreset : nil,
            selectedLanguages: supportsSearchLanguageFilters
                ? selectedLanguages : [ExploreFilterSheetLanguageSelectionPolicy.defaultLanguageCode],
            selectedOriginalLanguage: canEditBrowseFilters ? selectedOriginalLanguage : browse.selectedOriginalLanguage,
            selectedGenre: canEditBrowseFilters && supportsSearchGenreFilters ? draftGenre : browse.selectedGenre,
            selectedMinimumRating: canEditBrowseFilters ? selectedMinimumRating : browse.selectedMinimumRating
        ))
    }

    private func openSearchFilters() {
        guard !isShowingFilters else { return }
        // Snapshot before presenting; reopening after Cancel discards the old draft.
        selectedYear = supportsSearchYearFilters ? viewModel.yearFilter : nil
        selectedYearRangePreset = supportsSearchYearFilters ? viewModel.yearRangePreset : nil
        selectedMinimumRating = viewModel.minimumRating
        selectedOriginalLanguage = viewModel.currentFilterDraft.selectedOriginalLanguage
        selectedLanguages = supportsSearchLanguageFilters
            ? SearchLanguageOption.normalizeSelection(from: viewModel.languageFilters)
            : [ExploreFilterSheetLanguageSelectionPolicy.defaultLanguageCode]
        draftSortOption = viewModel.sortOption
        draftGenre = supportsSearchGenreFilters ? viewModel.selectedGenre : nil
        if canEditBrowseFilters, supportsSearchGenreFilters, viewModel.genres.isEmpty { viewModel.loadGenres() }
        isShowingFilters = true
    }

    #if DEBUG && targetEnvironment(simulator)
    private func exerciseTitleFilterConflictIfRequested() async {
        guard FunctionalSimulatorQA.isEnabled, catalogAccess == .ready,
              Bundle.main.bundleIdentifier?.hasPrefix("com.tgk30.VPStudio.QuietExploreQA.") == true,
              ProcessInfo.processInfo.environment["VPSTUDIO_QA_SEARCH_FILTER_CONFLICT"] == "1",
              appState.selectedTab == .search, viewModel.queryDraft.isEmpty else { return }
        let query = "bleach thousand year blood wars (2022) · S2 · E4"
        viewModel.selectedType = .movie
        viewModel.applyFilterDraft(.init(sortOption: .releaseDateDesc, selectedYearRangePreset: .tens))
        submitSearch(queryText: query)
        guard let conflict = viewModel.titleSearchFilterConflict,
              conflict.requestedType == .series, conflict.conflictingRange == .tens else { return }
        PlaybackTrace.emit("QA Search title filter conflict ready")
        let marker = URL.documentsDirectory.appending(path: "QA/resolve-title-filter-conflict")
        let deadline = ContinuousClock.now + .seconds(30)
        while !Task.isCancelled, appState.selectedTab == .search, ContinuousClock.now < deadline {
            if FileManager.default.fileExists(atPath: marker.path) {
                viewModel.resolveTitleSearchFilterConflict(conflict, for: query)
                return
            }
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
        }
    }

    private func exerciseEpisodeSearchFromBrowseIfRequested() async {
        guard FunctionalSimulatorQA.isEnabled, catalogAccess == .ready,
              Bundle.main.bundleIdentifier?.hasPrefix("com.tgk30.VPStudio.QuietExploreQA.") == true,
              ProcessInfo.processInfo.environment["VPSTUDIO_QA_SEARCH_TITLE_FROM_GENRE"] == "1",
              appState.selectedTab == .search, viewModel.queryDraft.isEmpty else { return }
        let directory = URL.documentsDirectory.appending(path: "QA", directoryHint: .isDirectory)
        func wait(_ condition: () -> Bool) async -> Bool {
            let deadline = ContinuousClock.now + .seconds(25)
            while !Task.isCancelled, appState.selectedTab == .search, ContinuousClock.now < deadline {
                if condition() { return true }
                do { try await Task.sleep(for: .milliseconds(80)) } catch { return false }
            }
            return false
        }
        func marker(_ name: String) -> Bool {
            FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path)
        }
        viewModel.selectGenre(Genre(id: 18, name: "Drama"))
        guard await wait({ !viewModel.isSearching && !viewModel.results.isEmpty }) else { return }
        PlaybackTrace.emit("QA Search episode from Drama browse ready")
        guard await wait({ marker("submit-episode-from-browse") }) else { return }
        submitSearch(queryText: "Severance (2022) season 2 episode 4")
        guard await wait({ !viewModel.isSearching && viewModel.results.contains(where: { $0.title == "Severance" }) }),
              let result = viewModel.results.first(where: { $0.title == "Severance" }) else { return }
        PlaybackTrace.emit("QA Search episode title feed delivered")
        guard await wait({ marker("open-episode-title-filters") }) else { return }
        openSearchFilters()
        PlaybackTrace.emit("QA Search episode title filters open")
        guard await wait({ marker("open-episode-from-browse") }) else { return }
        isShowingFilters = false
        guard await wait({ !isShowingFilters }) else { return }
        do { try await Task.sleep(for: .milliseconds(550)) } catch { return }
        guard viewModel.displayedTitleSpotlight == result, spotlightEpisodeLabel(for: result) == "S02E04" else { return }
        openRequestedEpisodeGuide(result, committedQuery: viewModel.submittedQuery, generation: viewModel.searchGeneration)
        guard appState.searchDetailInitialAction == .browseEpisodes, appState.searchDetailSelection?.seasonNumber == 2,
              appState.searchDetailSelection?.episodeNumber == 4 else { return }
        PlaybackTrace.emit("QA Search opened exact season 2 episode 4")
    }

    private func exerciseBrowseLanguageFiltersIfRequested() async {
        guard FunctionalSimulatorQA.isEnabled, catalogAccess == .ready,
              Bundle.main.bundleIdentifier?.hasPrefix("com.tgk30.VPStudio.QuietExploreQA.") == true,
              ProcessInfo.processInfo.environment["VPSTUDIO_QA_BROWSE_LANGUAGE_FILTERS"] == "1",
              viewModel.activeMoodCard == nil, viewModel.selectedGenre == nil,
              appState.selectedTab == .search, viewModel.queryDraft.isEmpty else { return }
        let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("QA", isDirectory: true)
        func wait(_ condition: () -> Bool) async -> Bool {
            let until = ContinuousClock.now + .seconds(25)
            while !Task.isCancelled, appState.selectedTab == .search, ContinuousClock.now < until {
                if condition() { return true }
                do { try await Task.sleep(for: .milliseconds(80)) } catch { return false }
            }
            return false
        }
        func marker(_ name: String) -> Bool {
            FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path)
        }
        viewModel.selectGenre(Genre(id: 18, name: "Drama"))
        guard await wait({ !viewModel.isSearching && !viewModel.results.isEmpty }) else { return }
        openSearchFilters()
        PlaybackTrace.emit("QA Browse language default filters open")
        guard await wait({ isShowingFilters && marker("apply-browse-japanese") }) else { return }
        selectedOriginalLanguage = "ja"
        let before = viewModel.totalResults
        applySearchFilterDraft()
        isShowingFilters = false
        guard await wait({ !viewModel.isSearching && viewModel.visibleOriginalLanguage == "ja"
            && viewModel.totalResults > 0 && viewModel.totalResults < before }) else { return }
        PlaybackTrace.emit("QA Browse language Japanese results")
        guard await wait({ marker("reopen-browse-languages") }) else { return }
        openSearchFilters()
        guard selectedOriginalLanguage == "ja", selectedLanguages == ["en-US"] else { return }
        PlaybackTrace.emit("QA Browse languages retained English and Japanese")
    }
    #endif

    private func centeredStage<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .frame(maxWidth: contentMaxWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
    }

    // MARK: - Search Bar

    private var isTitleSearch: Bool { viewModel.isShowingTitleSearch }

    private var requestedEpisodeLabel: String? {
        guard isTitleSearch else { return nil }
        return TitleSearchQueryPolicy.intent(for: viewModel.submittedQuery).episodeLabel
    }

    private var searchBarSection: some View {
        centeredStage {
            VStack(alignment: .leading, spacing: 10) {
                if !isTitleSearch {
                    SearchEpisodeEntryHeading()
                }

                // Leave the editor outside the adaptive controls so changing
                // width, filters, or search phase doesn’t replace its draft/focus.
                SearchQueryBar(
                    viewModel: viewModel,
                    seed: querySeed,
                    placeholder: "Search movies and TV shows",
                    onSubmit: { text in submitSearch(queryText: text) },
                    onClear: {
                        querySeed = SearchQuerySeed(text: "")
                        viewModel.clearSearchText()
                    }
                )
                .frame(maxWidth: .infinity)
                if viewModel.isUsingYAWFCatalog {
                    Label("Catalog from YAWF Stream", systemImage: "server.rack")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("search.yawfCatalog")
                }
            }
            .padding(.horizontal, VPSpace.roomy)
        }
        .padding(.top, VPSpace.roomy)
        .padding(.bottom, VPSpace.tight)
    }

    private var onlineSearch: some View {
        VStack(spacing: 0) {
            searchBarSection
            inlineFilterBar
            ZStack {
                switch searchLoadingPresentation {
                case .idle:
                    exploreIdleContent
                        .transition(.opacity.animation(.easeInOut(duration: 0.25)))
                case .blockingSkeleton:
                    ExploreSkeletonView()
                        .transition(.opacity.animation(.easeInOut(duration: 0.2)))
                case .empty:
                    let savedTitles = viewModel.emptySavedTitlesScope
                    Group {
                        if let conflict = viewModel.titleSearchFilterConflict {
                            let query = viewModel.submittedQuery
                            SearchTitleFilterConflictNotice(conflict: conflict) {
                                viewModel.resolveTitleSearchFilterConflict(conflict, for: query)
                            }
                        } else if let genre = viewModel.unavailableReleaseGenre, let mood = visibleBrowseMood {
                            SearchReleaseGenreNotice(genre: genre.name, feed: mood.title,
                                type: viewModel.selectedType ?? .movie) {
                                viewModel.removeUnavailableReleaseGenre(genre)
                            }
                        } else if let scope = viewModel.emptyTitleScope {
                            scrollableEmptyTitleStage(savedTitles) {
                                SearchEmptyFilteredTitleNotice(scope: scope, suggestion: viewModel.spellingSuggestion,
                                    onWiden: { viewModel.widenEmptyTitleSearch(scope) }) { suggestion in
                                        guard viewModel.canSubmitSpellingSuggestion(suggestion, generation: scope.generation) else { return }
                                        submitSearch(queryText: suggestion)
                                    }
                            }
                        } else {
                            let generation = viewModel.searchGeneration
                            let empty = ExploreEmptyView(query: emptyStateQuery, canLoadMore: viewModel.hasMore,
                                isLoadingMore: viewModel.isLoadingMore, onLoadMore: { viewModel.loadMore() },
                                suggestedSearch: viewModel.spellingSuggestion) { suggestion in
                                guard viewModel.canSubmitSpellingSuggestion(suggestion, generation: generation) else { return }
                                submitSearch(queryText: suggestion)
                            }
                            if let savedTitles {
                                scrollableEmptyTitleStage(savedTitles) { empty }
                            } else {
                                empty
                            }
                        }
                    }
                        .frame(maxHeight: .infinity)
                        .safeAreaInset(edge: .bottom) {
                            if isTitleSearch, viewModel.titleSearchCoverageIssue != nil { searchResultsInset }
                        }
                        .transition(.opacity.animation(.easeInOut(duration: 0.25)))
                case .error:
                    errorContent
                        .frame(maxHeight: .infinity)
                        .transition(.opacity.animation(.easeInOut(duration: 0.25)))
                case .refreshingRetainedResults, .results:
                    resultsSection(showRefreshIndicator: searchLoadingPresentation == .refreshingRetainedResults)
                        .transition(.opacity.animation(.easeInOut(duration: 0.25)))
                }
            }
            .animation(.easeOut(duration: 0.18), value: searchLoadingPresentation)
        }
        #if DEBUG && targetEnvironment(simulator)
        .task(id: viewModel.spellingSuggestion) {
            guard FunctionalSimulatorQA.verifiesSpellingSuggestion,
                  viewModel.spellingSuggestion == "Oppenheimer" else { return }
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            guard viewModel.spellingSuggestion == "Oppenheimer" else { return }
            submitSearch(queryText: "Oppenheimer")
        }
        #endif
    }

    private func scrollableEmptyTitleStage<Content: View>(_ scope: SearchSavedTitlesScope?,
                                                          @ViewBuilder content: @escaping () -> Content) -> some View {
        ScrollView {
            SearchSavedTitlesRecovery(onSearchSavedTitles: scope.map { scope in { openDeviceCatalog(for: scope) } },
                content: content)
                .frame(maxWidth: .infinity)
                .padding(VPSpace.roomy)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private var catalogEntry: some View {
        ScrollView {
            centeredStage {
                VStack(alignment: .leading, spacing: VPSpace.roomy) {
                    VPPageHeading(title: navText.title(.search), subtitle: "Find movies and TV shows.")
                    VPCard {
                        VStack(alignment: .leading, spacing: VPSpace.normal) {
                            switch catalogAccess {
                            case .checking:
                                ProgressView("Checking online search…")
                                    .foregroundStyle(VPColor.textSecondary)
                            case .needsSetup:
                                VPSectionHeader(title: MetadataSetupCopy.title, systemImage: "magnifyingglass")
                                Text(MetadataSetupCopy.message(for: .search))
                                    .foregroundStyle(VPColor.textSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            case .checkFailed:
                                VPSectionHeader(title: "Couldn’t check online search", systemImage: "exclamationmark.circle")
                                Text("Try reading your search settings again. Saved titles are still available.")
                                    .foregroundStyle(VPColor.textSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            case .ready:
                                EmptyView()
                            }
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: VPSpace.snug) { catalogEntryActions }
                                VStack(alignment: .leading, spacing: VPSpace.snug) { catalogEntryActions }
                            }
                        }
                    }
                    .frame(maxWidth: 720, alignment: .leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, VPSpace.roomy)
                .padding(.top, VPSpace.roomy)
                .padding(.bottom, SearchResultsPresentationPolicy.bottomContentPadding)
            }
        }
        .accessibilityIdentifier("search.catalogEntry")
    }

    @ViewBuilder
    private var catalogEntryActions: some View {
        switch catalogAccess {
        case .needsSetup:
            Button("Connect Catalog", systemImage: "link", action: openMetadataSettings)
                .buttonStyle(VPButtonStyle(kind: .primary))
                .accessibilityIdentifier("search.connectMetadata")
        case .checkFailed:
            Button("Try Again", systemImage: "arrow.clockwise") { refreshMetadataConfiguration() }
                .buttonStyle(VPButtonStyle(kind: .primary))
                .accessibilityIdentifier("search.retryConfiguration")
        case .checking, .ready:
            EmptyView()
        }
        Button("On This Device", systemImage: "internaldrive", action: openDeviceCatalog)
            .buttonStyle(VPButtonStyle(kind: .secondary))
            .accessibilityHint("Searches title information saved on this device.")
            .accessibilityIdentifier("search.onDevice")
    }

    private func openDeviceCatalog() {
        deviceCatalogSeed = nil
        isShowingDeviceCatalog = true
    }

    private func openDeviceCatalog(for scope: SearchSavedTitlesScope) {
        guard spotlightResumeCanRead, !appState.isResettingAllData, !appState.isSwitchingYAWFViewingProfile,
              scenePhase != .background, assistantWorkspace == nil, serverResumeSheet == nil,
              let query = viewModel.deviceCatalogQuery(for: scope) else { return }
        restoredDeviceCatalog = nil
        deviceCatalogSeed = query
        isShowingDeviceCatalog = true
    }
    private func openMetadataSettings() { isShowingMetadataSettings = true }
    private func closeMetadataSettings() { isShowingMetadataSettings = false }

    #if DEBUG && targetEnvironment(simulator)
    private var searchEntryQARoute: String? {
        guard FunctionalSimulatorQA.isEnabled else { return nil }
        return ProcessInfo.processInfo.environment["VPSTUDIO_QA_SEARCH_ENTRY_ROUTE"]
    }

    private func exerciseSearchEntryIfNeeded() async {
        guard let route = searchEntryQARoute, catalogAccess == .needsSetup,
              !isShowingDeviceCatalog, !isShowingMetadataSettings else { return }
        // The selected local playback fixture already claims its own retry and
        // return. This script only opens the unconfigured entry's initial action.
        guard FunctionalSimulatorQA.claimSearchEntryRoute(route) else { return }
        PlaybackTrace.emit("QA search entry needs metadata")
        try? await Task.sleep(for: .seconds(4))
        guard !Task.isCancelled, catalogAccess == .needsSetup, appState.selectedTab == .search,
              !isShowingDeviceCatalog, !isShowingMetadataSettings else { return }
        if route == "local" {
            openDeviceCatalog()
            PlaybackTrace.emit("QA search entry opened local catalog")
        } else if route == "metadata" {
            openMetadataSettings()
            PlaybackTrace.emit("QA search entry opened metadata settings")
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled, isShowingMetadataSettings else { return }
            closeMetadataSettings()
            PlaybackTrace.emit("QA search entry dismissed metadata settings")
        }
    }
    #endif

    private func playFromDeviceCatalog(
        _ bookmark: DeviceCatalogPlaybackBookmark, _ file: DeviceCatalogDownload, _ intent: DeviceCatalogPlaybackIntent
    ) async throws {
        try await openDeviceCatalogPlayback(bookmark, requiresHistory: intent != .startOver) { fence, owns in
            try await appState.prepareDeviceCatalogPlayback(file, title: bookmark.title, intent: intent,
                requestedEpisode: bookmark.query.titleIntent.episode, historyCommitFence: fence, ownsSelection: owns)
        }
    }

    private func playNextFromDeviceCatalog(_ bookmark: DeviceCatalogPlaybackBookmark, _ next: DownloadWatchPlayNext) async throws {
        let intent = bookmark.query.titleIntent
        guard intent.episode == nil, intent.requestedSeason.map({ $0 == next.episode.seasonNumber }) ?? true else {
            throw DeviceCatalogPlaybackError.nextUnavailable
        }
        try await openDeviceCatalogPlayback(bookmark, requiresHistory: true) { fence, owns in
            try await appState.prepareDeviceCatalogNext(next, title: bookmark.title, historyCommitFence: fence, ownsSelection: owns)
        }
    }

    private func openDeviceCatalogPlayback(_ bookmark: DeviceCatalogPlaybackBookmark, requiresHistory: Bool,
        prepare: (ResumeHistoryCommitFence?, @MainActor () -> Bool) async throws -> PlayerSessionRequest
    ) async throws {
        let id = UUID()
        let fence = requiresHistory ? ResumeHistoryCommitFence() : nil
        deviceCatalogLaunchID = id
        deviceCatalogHistoryFence = fence
        defer {
            if deviceCatalogLaunchID == id { deviceCatalogLaunchID = nil }
            if deviceCatalogHistoryFence === fence { deviceCatalogHistoryFence = nil }
        }
        @MainActor func owns() -> Bool {
            !Task.isCancelled && deviceCatalogLaunchID == id && isShowingDeviceCatalog
                && appState.selectedTab == .search && !appState.isResettingAllData
        }
        let request = try await prepare(fence, owns)
        try Task.checkCancellation()
        guard owns() else { throw CancellationError() }
        if let fence, !fence.isConfirmed { throw DeviceCatalogPlaybackError.positionsUnavailable }
        isShowingDeviceCatalog = false
        appState.beginEmbeddedPlayerSession(request, restoringDeviceCatalog: bookmark)
        presentPlayerWindow(request)
    }

    private func restoreDeviceCatalogAfterPlayback() {
        guard !isShowingDeviceCatalog, let route = appState.consumeDeviceCatalogPlaybackReturn() else { return }
        restoredDeviceCatalog = route
        isShowingDeviceCatalog = true
    }

    private var deviceCatalogButton: some View {
        Button(action: openDeviceCatalog) {
            SearchToolLabel(title: "On This Device", symbol: "internaldrive")
        }
        .buttonStyle(.plain)
        .accessibilityHint("Searches title information saved on this device.")
        .accessibilityIdentifier("search.onDevice")
        .vpInteractive()
    }

    private var shouldShowTypeFilterSection: Bool {
        SearchResultsPresentationPolicy.shouldShowTypeFilterSection(
            submittedQuery: viewModel.submittedQuery,
            hasSelectedGenre: visibleBrowseGenre != nil,
            hasActiveMoodCard: visibleBrowseMood != nil,
            explorePhase: viewModel.explorePhase,
            hasActiveFilters: visibleActiveFilterCount > 0
        )
    }

    private var recommendationsMenu: some View {
        Menu {
            if !viewModel.catalogNeedsReload && (viewModel.localAssistantCatalog != nil || viewModel.yawfResumeCatalogAccess != nil) {
                Button("AI Assistant…", systemImage: "text.bubble", action: openAssistant)
            }
            Button {
                viewModel.fetchAIRecommendations(aiManager: appState.aiAssistantManager)
            } label: {
                Label("Curate For Me", systemImage: "sparkles")
            }

            if NaturalLanguageSearchPolicy.looksLikePhrase(viewModel.queryDraft) {
                Button {
                    viewModel.fetchNaturalLanguageRecommendations(
                        query: viewModel.queryDraft.trimmingCharacters(in: .whitespacesAndNewlines),
                        aiManager: appState.aiAssistantManager
                    )
                } label: {
                    Label("Ask AI About This Search", systemImage: "text.bubble")
                }
            }

            if personalizedRecsEnabled {
                Button {
                    viewModel.fetchPersonalizedRecommendations(aiManager: appState.aiAssistantManager)
                } label: {
                    Label("For You", systemImage: "person.fill.viewfinder")
                }
            }
        } label: {
            SearchToolLabel(title: "Recommendations", symbol: "sparkles", isLoading: viewModel.isLoadingAI)
        }
        // A borderless menu adds its own padding beside the other two tools.
        .menuStyle(.button)
        .buttonStyle(.plain)
        .disabled(viewModel.isLoadingAI)
        .accessibilityLabel("Recommendations")
        .accessibilityHint("Opens optional AI and personalized recommendations.")
        .accessibilityIdentifier("search.recommendations")
    }

    private func openAssistant() {
        guard experience == .advanced, assistantWorkspace == nil, !viewModel.catalogNeedsReload, !appState.isSwitchingYAWFViewingProfile else { return }
        if let access = viewModel.yawfResumeCatalogAccess {
            assistantWorkspace = SearchAssistantWorkspace(server: access)
            return
        }
        guard let catalog = viewModel.localAssistantCatalog else { return }
        let manager = appState.aiAssistantManager
        assistantWorkspace = SearchAssistantWorkspace(catalog: catalog) { prompt in
            try await manager.getRecommendations(forNaturalLanguageQuery: prompt)
        }
    }

    private func closeAssistant() {
        assistantWorkspace?.cancel()
        assistantWorkspace = nil
    }

    private var filterUtilityButton: some View {
        Button {
            openSearchFilters()
        } label: {
            SearchToolLabel(title: "Filters", symbol: "slider.horizontal.3", count: visibleActiveFilterCount)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Search filters")
        .accessibilityValue(visibleActiveFilterCount == 1 ? "1 active filter" : "\(visibleActiveFilterCount) active filters")
        .accessibilityIdentifier("search.filters")
        .accessibilityHint("Opens the search filters.")
        .vpInteractive()
    }

    // MARK: - Inline Filter Bar

    private var inlineFilterBar: some View {
        centeredStage {
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                SearchWorkspaceControls(showsScopes: shouldShowTypeFilterSection) {
                    typeFilterSection
                } tools: {
                    filterUtilityButton
                    deviceCatalogButton
                    if experience == .advanced, appState.hasConfiguredAIProvider { recommendationsMenu }
                }
                if shouldShowCompactFilterSummary {
                    compactFilterSummaryRow
                }
            }
            .padding(.horizontal, VPSpace.roomy)
        }
        .padding(.bottom, VPSpace.tight)
    }

    /// Controls the catalog's title translation, not the work's original language.
    private var addLanguageMenu: some View {
        let selected = ExploreFilterSheetLanguageSelectionPolicy.displayLanguage(from: viewModel.languageFilters)
        return Menu {
            ForEach(
                SearchLanguageOption.common,
                id: \SearchLanguageOption.Option.code
            ) { option in
                Button {
                    viewModel.applyLanguageFilters([option.code])
                } label: {
                    HStack {
                        Text(option.name)
                        if selected == option.code {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
            SearchActiveFilterChip(title: "Title Language", symbol: "globe",
                tint: .white.opacity(0.08), isActionable: true)
        }
        .buttonStyle(.plain)
        #if os(visionOS)
        .hoverEffect(.highlight)
        #endif
    }

    private var shouldShowCompactFilterSummary: Bool {
        !viewModel.visibleRefinements.isEmpty || (visibleBrowseMood != nil && supportsSearchLanguageFilters)
    }

    private var visibleActiveFilterCount: Int { viewModel.visibleRefinements.count }

    private var compactFilterSummaryRow: some View {
        let generation = viewModel.searchGeneration
        return SearchRefinementStrip(refinements: viewModel.visibleRefinements, onRemove: { refinement in
            viewModel.removeRefinement(refinement, generation: generation)
        }, onClear: {
            guard generation == viewModel.searchGeneration, !viewModel.catalogNeedsReload else { return }
            viewModel.clearAllFilters()
        }) {
            if supportsSearchLanguageFilters { addLanguageMenu }
        }
    }

    // MARK: - Type Filter

    private var typeFilterSection: some View {
        SearchContentTypePicker(selectedType: viewModel.selectedType,
            isBrowsing: canEditBrowseFilters && (visibleBrowseMood != nil || visibleBrowseGenre != nil),
            onSelect: setSelectedType)
    }

    private func setSelectedType(_ type: MediaType?) {
        guard viewModel.selectedType != type else { return }
        viewModel.selectedType = type
        viewModel.handleSelectedTypeChange()
    }

    // MARK: - Idle Content (Explore)

    private var exploreIdleContent: some View {
        ScrollView {
            centeredStage {
                VStack(alignment: .leading, spacing: 32) {
                    RecentSearchesSection(
                        searches: recentSearchHistoryAccess == .available ? viewModel.recentSearches : [],
                        access: recentSearchHistoryAccess,
                        saveFailed: viewModel.recentSearchSaveFailed,
                        onSelect: { term in
                            guard recentSearchHistoryAccess == .available else { return }
                            submitSearch(queryText: term)
                        },
                        onRemove: { term in
                            guard recentSearchHistoryAccess == .available else { return }
                            viewModel.removeRecentSearch(term)
                            viewModel.saveRecentSearches(to: appState.settingsManager)
                        },
                        onClear: {
                            guard recentSearchHistoryAccess == .available else { return }
                            viewModel.clearRecentSearches()
                            viewModel.saveRecentSearches(to: appState.settingsManager)
                        },
                        onRetry: retryRecentSearchHistory
                    )

                    let availableMoodCards = SearchFilterCapabilityPolicy.availableMoodCards(
                        from: ExploreGenreCatalog.cards,
                        capabilities: viewModel.metadataCapabilities
                    )
                    // Genres, moods and lists each under their own heading (E5).
                    ForEach(ExploreCategoryGroup.groups(availableMoodCards), id: \.kind) { group in
                        ExploreGenreGrid(
                            title: group.kind.title,
                            cards: group.cards,
                            onSelect: { card in
                                viewModel.selectMoodCard(card)
                            }
                        )
                    }

                    let starters = ExploreStarterTitlePolicy.shown(catalogAccess: viewModel.catalogAccess,
                        hasLiveTrending: viewModel.metadataCapabilities.discoverySemantics == .live,
                        catalogTitles: viewModel.catalogStarterTitles)
                    if !starters.isEmpty {
                        ExploreStarterTitleShelf(titles: starters) { title in
                            submitSearch(queryText: title.query)
                        }
                    }
                }
                // Starter titles load only while this page is on screen (a start
                // page shown while Search is going away asks nothing).
                .onAppear { viewModel.starterTitlesPageAppeared() }
                .onDisappear { viewModel.starterTitlesPageDisappeared() }
                .onChange(of: viewModel.catalogAccess) { _, _ in
                    if viewModel.isStarterPageVisible { viewModel.starterTitlesPageAppeared() }
                }
                .padding(.top, 12)
                .padding(.bottom, SearchResultsPresentationPolicy.bottomContentPadding)
            }
            // Match searchBarSection: pad OUTSIDE centeredStage (was an inner .horizontal 40
            // that pushed Recent/Browse ~40pt right of the search bar's left edge).
            .padding(.horizontal, VPSpace.roomy)
        }
        .safeAreaInset(edge: .bottom) {
            VPBottomViewportScrim(height: SearchResultsPresentationPolicy.bottomViewportInset)
        }
    }


    // MARK: - Error Content

    private var errorContent: some View {
        ScrollView {
            centeredStage {
                Group {
                    if let failure = viewModel.failedPage {
                        SearchPageFailureNotice(error: failure.error, context: emptyStateQuery,
                            onRetry: { viewModel.retryFailedPage(failure) }, onSearchDevice: openDeviceCatalog)
                    } else if let error = viewModel.error {
                        ExploreErrorView(
                            error: error,
                            onRetry: retryCatalogRequest,
                            onOpenSettings: openMetadataSettings,
                            onSearchDevice: openDeviceCatalog
                        )
                    }
                }
                .padding(.horizontal, VPSpace.roomy)
                .padding(.top, VPSpace.normal)
                .padding(.bottom, SearchResultsPresentationPolicy.bottomContentPadding)
            }
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    // MARK: - Active Filter Summary

    private var selectedContentDescriptor: String {
        SearchResultsPresentationPolicy.selectedContentDescriptor(selectedType: viewModel.selectedType)
    }

    private var resultsContextTitle: String {
        if viewModel.showsOnlyAI { return "Recommendations" }
        if isTitleSearch {
            return SearchResultsPresentationPolicy.resultCountText(loaded: viewModel.results.count,
                isPartial: viewModel.titleCountIsPartial, checkingTitleMatches: viewModel.hasProvisionalTitleResults)
        }
        return SearchResultsPresentationPolicy.resultsContextTitle(
            activeMoodCardTitle: viewModel.activeMoodCard?.title,
            selectedGenreName: viewModel.selectedGenre?.name,
            submittedQuery: viewModel.submittedQuery
        )
    }

    private var resultsContextSubtitle: String? {
        if viewModel.showsOnlyAI { return nil }
        if isTitleSearch {
            let intent = TitleSearchQueryPolicy.intent(for: viewModel.submittedQuery)
            if let episode = intent.episodeLabel {
                let year = intent.year.map { " · Release year: \($0)" } ?? ""
                return "Requested episode: \(episode)\(year)"
            }
            if let season = intent.requestedSeason {
                let year = intent.year.map { " · Release year: \($0)" } ?? ""
                return "Requested season: \(season)\(year)"
            }
            if let year = intent.year { return "Release year: \(year)" }
            // The search field already shows the entered text. The featured
            // card names a resolved single title without repeating it here.
            if (viewModel.results.count != 1 || viewModel.hasMore),
               let matched = viewModel.matchedTitleQuery, matched != viewModel.submittedQuery {
                return "Matches for “\(matched)”"
            }
            return nil
        }
        let mood = visibleBrowseMood
        let isReleaseFeed = mood?.isNewReleases == true || mood?.isFutureReleases == true
        return SearchResultsPresentationPolicy.resultsContextSubtitle(
            activeMoodCardTitle: mood?.title,
            activeMoodCardIsNewReleases: mood?.isNewReleases == true,
            activeMoodCardIsFutureReleases: mood?.isFutureReleases == true,
            selectedGenreName: viewModel.selectedGenre?.name,
            submittedQuery: viewModel.submittedQuery,
            selectedType: isReleaseFeed ? (viewModel.selectedType ?? .movie) : viewModel.selectedType,
            sortName: isReleaseFeed ? viewModel.sortOption.displayName : nil
        )
    }

    private func resultsHeaderSection(showRefreshIndicator: Bool) -> some View {
        let shortcut = viewModel.lateGuideShortcut
        let reservesGuideAction = isTitleSearch && viewModel.displayedTitleSpotlight == nil
            && TitleSearchQueryPolicy.intent(for: viewModel.submittedQuery).requestsSeriesGuide
        return centeredStage {
            SearchRetainedResultsHeader(title: resultsContextTitle, subtitle: resultsContextSubtitle,
                isRefreshing: showRefreshIndicator, refreshTitle: viewModel.hasProvisionalTitleResults
                    ? "Checking for more title matches" : SearchLoadingPresentationPolicy.refreshTitle,
                reservesGuideAction: reservesGuideAction, guideShortcut: shortcut) {
                guard let shortcut, spotlightResumeCanRead, !appState.isPlayerSessionClosing(nil),
                      !appState.isResettingAllData, !appState.isSwitchingYAWFViewingProfile, scenePhase != .background,
                      assistantWorkspace == nil, serverResumeSheet == nil,
                      let destination = viewModel.lateGuideDestination(for: shortcut) else { return }
                openDetail(for: destination, action: .browseEpisodes)
            }
        }
        .task {
            if supportsSearchGenreFilters, viewModel.genres.isEmpty {
                viewModel.loadGenres()
            }
        }
    }

    /// Expose a useful subset of sort options for the menu.
    private var displayedSortOptions: [DiscoverFilters.SortOption] {
        SearchResultsPresentationPolicy.displayedSortOptions(
            capabilities: viewModel.metadataCapabilities
        )
    }

    // MARK: - Results

    private func resultsSection(showRefreshIndicator: Bool) -> some View {
        let spotlight = viewModel.displayedTitleSpotlight
        let episodeMetadataScope = currentEpisodeMetadataScope
        let episodeMetadataRequest = catalogEpisode.request(for: visibleEpisodeMetadataScope)
        let episodeRead = catalogEpisode.value(for: episodeMetadataScope)
        let episodeRecovery = catalogEpisode.recovery(for: episodeMetadataRequest?.scope)
        let resumeScope = spotlightResumeReadScope
        let presentation = spotlightResumeWorkspace.presentation(for: spotlightResumeTarget, request: resumeScope)
        let watched = spotlightResumeWorkspace.watchedPresentation(for: spotlightResumeTarget, request: resumeScope)
        let localWatchedRow = watched.map { presentation in
            let selection = presentation.selection
            return SearchLocalWatchedEpisodeRow(watched: selection.watched, next: selection.next,
                isOpening: presentation.status == .ready && spotlightResumeTask != nil,
                openLastEpisode: {
                    if let verified = presentation.verifiedSelection { openSpotlightWatched(verified, selectsNext: false) }
                },
                openNextEpisode: {
                    if let verified = presentation.verifiedSelection { openSpotlightWatched(verified, selectsNext: true) }
                },
                readStatus: presentation.status, retryRead: retrySpotlightResumeRead)
        }
        let exactServerScope = serverResumeScope
        let verifiedServerResume = serverResumeRead.value(for: exactServerScope)
        let nextEpisodeOwner = serverNextOwner
        let verifiedNextEpisode = serverNextRead.value(for: nextEpisodeOwner?.id)
        let serverResumeRow = verifiedServerResume.flatMap { serverContinuationRow($0, next: verifiedNextEpisode) }
        let serverRecovery: SearchServerHistoryRecovery? = if presentation == nil,
            let nextEpisodeOwner, let status = serverNextRead.recovery(for: nextEpisodeOwner.id) {
            .init(check: .nextEpisode, status: status) { Task { await loadNextServerEpisode(nextEpisodeOwner, retry: true) } }
        } else if presentation == nil, watched == nil, let exactServerScope,
                  let status = serverResumeRead.recovery(for: exactServerScope) {
            .init(check: .savedPosition, status: status) { Task { await loadServerResume(exactServerScope, retry: true) } }
        } else {
            nil
        }
        let verified = presentation?.verifiedSelection != nil
        let resumeError = verified ? spotlightResumeError : nil
        let chooseResumeSources = spotlightResumeSourceRecovery.flatMap { recovery -> (() -> Void)? in
            guard recovery.matches(selection: presentation?.verifiedSelection, scope: resumeScope) else { return nil }
            return { openSpotlightResumeSources(recovery) }
        }
        let episodeLabel = spotlightEpisodeLabel(for: spotlight)
        let committedTitleQuery = isTitleSearch ? viewModel.submittedQuery : nil
        let titleSearchGeneration = viewModel.searchGeneration
        let comparableTitles = viewModel.comparableExactTitles
        let comparisonLayout = SearchTitleComparisonLayout(titles: comparableTitles,
            isExpanded: viewModel.isTitleComparisonExpanded, lastOpenedID: viewModel.lastOpenedMatchID)
        let requestedGuideSeason = if let spotlight, let committedTitleQuery {
            viewModel.seasonGuideDestination(for: spotlight, committedQuery: committedTitleQuery,
                generation: titleSearchGeneration)?.seasonNumber
        } else { nil as Int? }
        let originalTitleMatch: String? = if let spotlight, let committedTitleQuery {
            TitleSearchQueryPolicy.matchingOriginalTitle(for: spotlight, query: committedTitleQuery)
        } else { nil }
        let scrollsEpisodeMatch = dynamicTypeSize.isAccessibilitySize
        let hasOtherResults = viewModel.results.count > (spotlight == nil ? 0 : 1)
        let resultPublication = viewModel.resultsRevision
        return VStack(spacing: 0) {
            resultsHeaderSection(showRefreshIndicator: showRefreshIndicator)

            if !scrollsEpisodeMatch, let spotlight, let episodeLabel {
                centeredStage {
                    exactEpisodeMatch(spotlight, label: episodeLabel, savedEpisode: presentation?.verifiedSelection?.destination,
                                      read: episodeRead, originalTitleMatch: originalTitleMatch,
                                      committedQuery: committedTitleQuery)
                    .padding(.horizontal, VPSpace.roomy)
                    .padding(.bottom, VPSpace.tight)
                }
            }

            GeometryReader { geometry in
                let scrollWidth = max(0, min(geometry.size.width, contentMaxWidth) - 2 * VPSpace.roomy)
                let appearance = VPAppearanceStore.shared.preferences
                let originalLayout = SearchViewportLayout(width: scrollWidth.rounded(),
                    posterWidth: appearance.posterSize.width(accessibilitySize: dynamicTypeSize.isAccessibilitySize),
                    spacing: appearance.density.spacing,
                    textSize: String(describing: dynamicTypeSize), spotlightID: spotlight?.id,
                    comparedIDs: comparisonLayout.visibleIDs,
                    ratingsInCaption: appearance.posterRatings.resolved(for: dynamicTypeSize) == .caption)
                let gridOriginKey = (spotlight != nil && hasOtherResults) || comparisonLayout != .hidden
                    ? GridOriginKey(layout: originalLayout, generation: viewModel.searchGeneration,
                        episodeLabel: episodeLabel, episodeName: scrollsEpisodeMatch ? episodeRead?.metadata?.title : nil,
                        episodeStatus: scrollsEpisodeMatch ? episodeRead?.status : nil,
                        episodeRetry: episodeRecovery,
                        originalTitleMatch: originalTitleMatch,
                        artworkAvailableAtLargeText: scrollsEpisodeMatch && episodeLabel == nil
                            ? spotlight.map(SearchSpotlightArtworkPolicy.hasArtwork) : nil,
                        resumeSummary: presentation?.selection.resumeLayoutSummary
                            ?? verifiedServerResume.map {
                                "\($0.resume.entry.detail ?? "") \($0.resume.entry.status) \(verifiedNextEpisode?.displayTitle ?? "")"
                            } ?? watched.map { "\($0.selection.watched.label) \($0.selection.next?.displayTitle ?? "")" },
                        serverRecovery: serverRecovery?.status,
                        error: resumeError, offersResumeSourceRecovery: chooseResumeSources != nil, comparison: comparisonLayout)
                    : nil
                let origin = gridOriginKey.flatMap { key in gridOriginSample?.key == key ? gridOriginSample?.y : nil }
                let measuredLayout = searchViewportLayout(originalLayout, gridOrigin: origin)
                ScrollViewReader { scrollProxy in
                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: VPSpace.normal) {
                            // Keep the exact action first without letting a wrapped
                            // title or target at large text consume the browse viewport.
                            if scrollsEpisodeMatch, let spotlight, let episodeLabel {
                                exactEpisodeMatch(spotlight, label: episodeLabel, savedEpisode: presentation?.verifiedSelection?.destination,
                                                  read: episodeRead, originalTitleMatch: originalTitleMatch,
                                                  committedQuery: committedTitleQuery)
                            }
                            if episodeLabel != nil, let episodeRecovery, let scope = episodeMetadataRequest?.scope {
                                SearchEpisodeCheckRetry(status: episodeRecovery) {
                                    guard visibleEpisodeMetadataScope == scope else { return }
                                    catalogEpisode.retryCheck(in: scope)
                                }
                            }
                            if episodeLabel != nil, let presentation {
                                SearchSpotlightResumeRow(selection: presentation.selection,
                                    isOpening: verified && spotlightResumeTask != nil, error: resumeError,
                                    onResume: { openSpotlightResume(presentation.selection) },
                                    onCancel: cancelSpotlightResumeOpening, readStatus: presentation.status,
                                    onRetry: retrySpotlightResumeRead, onChooseSources: chooseResumeSources)
                            } else if episodeLabel != nil, let serverResumeRow {
                                serverResumeRow
                            }
                            if episodeLabel != nil, let serverRecovery { serverRecovery }
                            if episodeLabel != nil, viewModel.results.count > 1 {
                                Text("Other matches")
                                    .font(.headline)
                                    .foregroundStyle(VPColor.textPrimary)
                                    .accessibilityAddTraits(.isHeader)
                            }
                            if let committedTitleQuery, !comparableTitles.isEmpty {
                                SearchTitleComparison(titles: comparableTitles, query: committedTitleQuery,
                                    isExpanded: Binding(get: {
                                        viewModel.searchGeneration == titleSearchGeneration && viewModel.isTitleComparisonExpanded
                                    }, set: { expanded in
                                        viewModel.setTitleComparisonExpanded(expanded, query: committedTitleQuery,
                                            generation: titleSearchGeneration)
                                    }), artworkRequestsEnabled: !disablesAutomaticTasks,
                                    lastOpenedID: viewModel.lastOpenedMatchID) { title in
                                    guard spotlightResumeCanRead, !appState.isPlayerSessionClosing(nil),
                                          !appState.isResettingAllData, !appState.isSwitchingYAWFViewingProfile,
                                          scenePhase != .background, assistantWorkspace == nil, serverResumeSheet == nil,
                                          viewModel.canOpenComparedTitle(title, query: committedTitleQuery,
                                              generation: titleSearchGeneration) else { return }
                                    openSearchResult(title, committedTitleQuery: committedTitleQuery,
                                                     generation: titleSearchGeneration)
                                }
                            }
                            SearchResultStage(
                                spotlight: episodeLabel == nil ? spotlight : nil,
                                hasOtherResults: hasOtherResults,
                                // Never inherit an AI Pick's .playBestCached.
                                onSpotlightSelect: { openSearchResult($0, committedTitleQuery: committedTitleQuery,
                                                                     generation: titleSearchGeneration) },
                                originalTitleMatch: originalTitleMatch, requestedSeason: requestedGuideSeason,
                                resume: presentation?.selection, isResuming: verified && spotlightResumeTask != nil,
                                resumeError: resumeError, resumeReadStatus: presentation?.status ?? .ready,
                                onResume: { if let selection = presentation?.verifiedSelection { openSpotlightResume(selection) } },
                                onCancelResume: cancelSpotlightResumeOpening, onRetryResume: retrySpotlightResumeRead,
                                onChooseResumeSources: chooseResumeSources,
                                serverResume: serverResumeRow, serverHistoryRecovery: serverRecovery, localWatched: localWatchedRow,
                                highlightsConfirmedTitle: spotlight?.id == viewModel.exactTitleSpotlight?.id,
                                onQuickAction: quickTitleAction(for: spotlight, scope: resumeScope)
                            ) {
                                resultsGrid(layout: originalLayout, committedQuery: committedTitleQuery,
                                            generation: titleSearchGeneration, originKey: gridOriginKey)
                            }

                            aiRecommendationsSection

                            SearchPaginationFooter(viewModel: viewModel)
                                .id("search-page-footer")
                        }
                        .padding(.bottom, SearchResultsPresentationPolicy.bottomContentPadding)
                        .frame(width: scrollWidth)
                        .coordinateSpace(.named(ResultCoordinateSpace.scrollContent))
                    }
                    .modifier(SearchViewportTracking(model: viewModel, layout: measuredLayout,
                        resultPublication: resultPublication,
                        isVisible: ownsVisibleResultsViewport,
                        isGeometryReady: gridOriginKey == nil || origin != nil,
                        allowsAutomaticPaging: allowsResultsViewportPaging))
                    .safeAreaInset(edge: .bottom) { searchResultsInset }
                    .task(id: appState.isResettingAllData) {
                        guard !disablesAutomaticTasks else { return }
                        appState.refreshBrowserTasteRatings()
                    }
#if DEBUG && targetEnvironment(simulator)
                    .modifier(FunctionalSimulatorQA.SearchScrollProbeModifier())
                    .task {
                        await FunctionalSimulatorQA.exerciseSearchFilters(viewModel: viewModel)
                        if FunctionalSimulatorQA.isEnabled, QARuntimeOptions.autoOpenSearchFilterSheet,
                           !Task.isCancelled, appState.selectedTab == .search, viewModel.yearFilter == 2024 {
                            openSearchFilters()
                        }
                    }
                    .task(id: FunctionalSimulatorQA.searchScrollRoundTripState.generation) {
                        let trace = FunctionalSimulatorQA.tracesSearchViewportLifecycle ? UUID().uuidString : nil
                        if let trace {
                            FunctionalSimulatorQA.traceSearchViewportLifecycle("grid-task-start",
                                detail: "task=\(trace) visible=\(ownsVisibleResultsViewport)")
                        }
                        defer {
                            if let trace {
                                FunctionalSimulatorQA.traceSearchViewportLifecycle("grid-task-end",
                                    detail: "task=\(trace) cancelled=\(Task.isCancelled)")
                            }
                        }
                        await FunctionalSimulatorQA.scrollResults(viewModel: viewModel) { id in
                            withAnimation(.linear(duration: 0.2)) {
                                scrollProxy.scrollTo(id, anchor: .bottom)
                            }
                        }
                    }
#endif
                    // Inset the viewport instead of its scroll targets. An
                    // append can otherwise shift the content to align the
                    // inset target with the scroll view's leading edge.
                    .frame(width: scrollWidth)
                    .frame(maxWidth: .infinity)
                }
                .id("results-scroll-\(viewModel.selectedType?.rawValue ?? "all")-\(viewModel.scrollToTopTrigger)")
            }
        }
        .task(id: episodeMetadataRequest) {
            guard let request = episodeMetadataRequest else { return }
            await catalogEpisode.load(request, season: request.scope.target.coordinate.season,
                ownsRequest: { visibleEpisodeMetadataScope == request.scope }) { isCurrent in
                await viewModel.loadExactEpisode(request.scope.target, database: appState.database, isCurrent: isCurrent)
            }
        }
        .onChange(of: visibleEpisodeMetadataScope) { previous, _ in catalogEpisode.retireRetry(for: previous) }
        .task(id: resumeScope) {
            guard let resumeScope, let spotlight else { return }
            await loadSpotlightResume(in: resumeScope, spotlight: spotlight)
        }
        .task(id: exactServerScope) {
            guard let exactServerScope else { return }
            await loadServerResume(exactServerScope)
        }
        .task(id: nextEpisodeOwner?.id) {
            guard let nextEpisodeOwner else { return }
            await loadNextServerEpisode(nextEpisodeOwner)
        }
        .onChange(of: resumeScope, initial: true) { _, scope in
            if let opening = spotlightResumeOpening, opening.scope != scope { cancelSpotlightResumeOpening() }
        }
        .onDisappear {
            catalogEpisode.retireRetry(for: episodeMetadataRequest?.scope)
            if let opening = spotlightResumeOpening, opening.scope == resumeScope { cancelSpotlightResumeOpening() }
        }
    }

    private func searchViewportLayout(_ layout: SearchViewportLayout, gridOrigin: CGFloat?) -> SearchViewportLayout {
        var measured = layout
        measured.gridOrigin = gridOrigin
        return measured
    }

    private func resultsGrid(layout: SearchViewportLayout, committedQuery: String?, generation: Int,
                             originKey: GridOriginKey?) -> some View {
        SearchResultsGrid(viewModel: viewModel, excludedID: layout.spotlightID, comparedIDs: layout.comparedIDs, userRatings: userRatings,
            onMoreInfo: { item in
                guard generation == viewModel.searchGeneration, !viewModel.catalogNeedsReload else { return }
                openDetail(for: item, action: .none)
            },
            onSelect: { openSearchResult($0, committedTitleQuery: committedQuery, generation: generation) })
            // Even a comparison containing every result has a measurable
            // end, so the scroll owner can settle and retain its position.
            .frame(minHeight: layout.comparedIDs.isEmpty ? nil : 1)
            .onGeometryChange(for: GridOriginSample?.self) { geometry in
                guard let originKey else { return nil }
                let y = geometry.frame(in: .named(ResultCoordinateSpace.scrollContent)).minY
                return GridOriginSample(key: originKey, y: y.isFinite && y >= 0 ? y.rounded() : nil)
            } action: { sample in
                gridOriginSample = sample
            }
    }

    /// Opening something from the results: refused as soon as another tab is pressed.
    private var spotlightResumeCanRead: Bool { ownsNavigation && showsSpotlightResume }

    /// Reading and showing saved positions with the results: lasts as long as the page is on screen.
    private var showsSpotlightResume: Bool {
        ownsVisibleResultsViewport && isShown && appState.activePlayerSession == nil
            && !isShowingDeviceCatalog && !isShowingFilters && !isShowingMetadataSettings
    }

    private var serverResumeScope: ServerResumeScope? {
        guard showsSpotlightResume, !disablesAutomaticTasks, !appState.isResettingAllData,
              !appState.isSwitchingYAWFViewingProfile, scenePhase != .background, !viewModel.catalogNeedsReload,
              TitleSearchQueryPolicy.intent(for: viewModel.submittedQuery).requestedSeason == nil,
              let access = viewModel.yawfResumeCatalogAccess, let spotlight = viewModel.displayedTitleSpotlight,
              let target = YAWFExactSearchResumeTarget(spotlight: spotlight, query: viewModel.submittedQuery) else { return nil }
        return .init(target: target, access: access, searchGeneration: viewModel.searchGeneration,
                     dataGeneration: appState.dataMutationGeneration, revision: serverResumeRevision)
    }

    private var serverResumeResult: ServerResumeSelection? {
        serverResumeRead.value(for: serverResumeScope)
    }

    private var serverNextOwner: ServerResumeSelection? {
        guard let selection = serverResumeResult, selection.scope.target.selectsLastPlayedEpisode,
              selection.resume.entry.completed || selection.resume.entry.queuedNext else { return nil }
        return selection
    }

    private func loadServerResume(_ scope: ServerResumeScope, retry: Bool = false) async {
        await serverResumeRead.load(scope, retry: retry, ownsRead: { scope == serverResumeScope }) {
            try await scope.access.client.exactSearchResume(scope.target, catalogAccess: scope.access)
                .map { ServerResumeSelection(scope: scope, resume: $0) }
        }
    }

    private func openServerResume(_ selection: ServerResumeSelection) {
        guard ownsNavigation, serverResumeSheet == nil, serverResumeResult?.id == selection.id,
              serverResumeScope == selection.scope, selection.resume.entry.canChooseResumeSource else { return }
        serverResumeSheet = .init(selection: selection)
    }

    private func loadNextServerEpisode(_ selection: ServerResumeSelection, retry: Bool = false) async {
        await serverNextRead.load(selection.id, retry: retry, ownsRead: { serverNextOwner?.id == selection.id }) {
            try await selection.scope.access.client.nextSearchEpisode(after: selection.resume, target: selection.scope.target)
        }
    }

    private func serverContinuationRow(_ selection: ServerResumeSelection, next: Episode?) -> SearchServerResumeRow? {
        let entry = selection.resume.entry
        let nextAction = next.flatMap { nextServerEpisodeAction(for: selection, episode: $0) }
        let details: (() -> Void)?
        if entry.queuedNext {
            // An unverified queue is neither an actionable successor nor
            // evidence of a last-watched episode. Wait for the released row.
            guard let next, nextAction != nil else { return nil }
            details = nextServerEpisodeAction(for: selection, episode: next, action: .browseEpisodes)
        } else {
            details = savedServerEpisodeAction(for: selection, origin: .searchRow)
        }
        return SearchServerResumeRow(entry: entry, findSources: { openServerResume(selection) },
            openEpisodeDetails: details, nextEpisode: next, openNextEpisode: nextAction,
            isCheckingQueue: checkingServerQueueID == selection.id)
    }

    private func nextServerEpisodeAction(for selection: ServerResumeSelection, episode: Episode,
                                         action: DetailInitialAction = .chooseSources) -> (() -> Void)? {
        guard let spotlight = viewModel.displayedTitleSpotlight,
              let next = selection.scope.target.nextEpisodeDestination(spotlight: spotlight, episode: episode) else { return nil }
        return serverEpisodeAction(for: selection, destination: next, action: action, origin: .searchRow,
                                   queuedEpisode: selection.resume.entry.queuedNext ? episode : nil) {
            serverNextRead.value(for: serverNextOwner?.id) == episode
        }
    }

    private func savedServerEpisodeAction(for selection: ServerResumeSelection,
                                          origin: SearchServerEpisodeNavigationOrigin) -> (() -> Void)? {
        guard let spotlight = viewModel.displayedTitleSpotlight,
              let episode = selection.scope.target.savedEpisodeDestination(
                spotlight: spotlight, entry: selection.resume.entry) else { return nil }
        return serverEpisodeAction(for: selection, destination: episode, action: .none, origin: origin)
    }

    private func serverEpisodeAction(for selection: ServerResumeSelection, destination: MediaPreview,
                                     action: DetailInitialAction, origin: SearchServerEpisodeNavigationOrigin,
                                     queuedEpisode: Episode? = nil,
                                     ownsDestination: @escaping () -> Bool = { true }) -> () -> Void {
        return {
            Task { @MainActor in
                @MainActor func ownsOpening() -> Bool {
                    !Task.isCancelled && ownsNavigation && serverResumeScope == selection.scope && assistantWorkspace == nil
                        && !appState.isPlayerSessionClosing(nil)
                        && origin.owns(selection.id, resultID: serverResumeResult?.id, sheetID: serverResumeSheet?.id)
                        && ownsDestination()
                }
                guard ownsOpening() else { return }
                let client = selection.scope.access.client
                let allowed: Bool?
                if let queuedEpisode {
                    guard checkingServerQueueID != selection.id else { return }
                    checkingServerQueueID = selection.id
                    allowed = try? await client.canOpenQueuedSearchEpisode(selection.resume, episode: queuedEpisode)
                    if checkingServerQueueID == selection.id { checkingServerQueueID = nil }
                } else {
                    allowed = try? await client.canOpenSavedSearchEpisode(selection.resume)
                }
                // The same result remains in Search when the sheet is
                // dismissed. That result alone cannot authorize a late push.
                guard ownsOpening() else { return }
                guard allowed == true else { invalidateServerResume(); return }
                serverResumeSheet = nil
                openDetail(for: destination, action: action)
            }
        }
    }

    private func invalidateServerResume() {
        serverResumeRevision &+= 1
        serverResumeSheet = nil
        serverResumeRead.retire()
        serverNextRead.retire()
    }

    private var currentEpisodeMetadataScope: EpisodeMetadataScope? {
        guard !disablesAutomaticTasks, !appState.isResettingAllData, !appState.isSwitchingYAWFViewingProfile,
              scenePhase != .background, !viewModel.catalogNeedsReload,
              let spotlight = viewModel.displayedTitleSpotlight,
              let target = SearchExactEpisodeTarget(item: spotlight, committedQuery: viewModel.submittedQuery) else { return nil }
        return .init(target: target, generation: viewModel.searchGeneration, dataGeneration: appState.dataMutationGeneration)
    }

    private var visibleEpisodeMetadataScope: EpisodeMetadataScope? {
        guard showsSpotlightResume else { return nil }
        return currentEpisodeMetadataScope
    }

    private var spotlightResumeTarget: SearchSpotlightResumeWorkspace.Target? {
        guard !disablesAutomaticTasks, !appState.isResettingAllData,
              !viewModel.isUsingYAWFCatalog, !viewModel.catalogNeedsReload,
              let spotlight = viewModel.displayedTitleSpotlight else { return nil }
        let query = viewModel.submittedQuery
        guard TitleSearchQueryPolicy.intent(for: query).requestedSeason == nil,
              TitleSearchQueryPolicy.exactPresentationMatcher(for: query)(spotlight) else { return nil }
        return .init(resultID: spotlight.id, query: query, searchGeneration: viewModel.searchGeneration,
                     dataGeneration: appState.dataMutationGeneration)
    }

    private var spotlightResumeReadScope: SpotlightResumeScope? {
        guard showsSpotlightResume, let target = spotlightResumeTarget else { return nil }
        return spotlightResumeWorkspace.request(for: target)
    }

    private func quickTitleAction(for item: MediaPreview?, scope: SpotlightResumeScope?) -> (() -> Void)? {
        guard let item, let scope, scope.target.resultID == item.id else { return nil }
        func destination() -> MediaPreview? {
            guard scope == spotlightResumeReadScope, spotlightResumeWorkspace.confirmsNoContinuation(scope),
                  !appState.isPlayerSessionClosing(nil), !appState.isSwitchingYAWFViewingProfile,
                  scenePhase != .background, assistantWorkspace == nil, serverResumeSheet == nil,
                  spotlightResumeTask == nil else { return nil }
            return viewModel.quickTitleDestination(item, query: scope.target.query, generation: scope.target.searchGeneration)
        }
        guard destination() != nil else { return nil }
        return {
            guard ownsNavigation, let current = destination() else { return }
            openDetail(for: current, action: current.type == .movie ? .playBestCached : .browseEpisodes)
        }
    }

    private var visibleSpotlightWatched: SpotlightWatchedSelection? {
        guard let scope = spotlightResumeReadScope else { return nil }
        return spotlightResumeWorkspace.watchedPresentation(for: scope.target, request: scope)?.verifiedSelection
    }

    private func invalidateSpotlightResume(keepingCard: Bool = false) {
        cancelSpotlightResumeOpening(refreshDeferredHistory: false)
        spotlightResumeWorkspace.invalidate(keepingCard: keepingCard)
        spotlightResumeError = nil
        spotlightResumeSourceRecovery = nil
    }

    private func retrySpotlightResumeRead() {
        guard let scope = spotlightResumeReadScope else { return }
        let resumeStatus = spotlightResumeWorkspace.presentation(for: scope.target, request: scope)?.status
        let watchedStatus = spotlightResumeWorkspace.watchedPresentation(for: scope.target, request: scope)?.status
        guard resumeStatus == .unavailable || watchedStatus == .unavailable else { return }
        invalidateSpotlightResume(keepingCard: true)
    }

    private func cancelSpotlightResumeOpening(refreshDeferredHistory: Bool) {
        let opening = spotlightResumeOpening
        spotlightResumeTask?.cancel()
        spotlightResumeTask = nil
        spotlightResumeOpening = nil
        if refreshDeferredHistory, let opening, opening.scope.target == spotlightResumeTarget,
           opening.historyCommitFence?.hasUnconfirmedChanges == true {
            spotlightResumeWorkspace.invalidate(keepingCard: true)
            spotlightResumeError = nil
            spotlightResumeSourceRecovery = nil
        }
    }

    private func cancelSpotlightResumeOpening() {
        cancelSpotlightResumeOpening(refreshDeferredHistory: true)
    }

    private func loadSpotlightResume(in scope: SpotlightResumeScope, spotlight: MediaPreview) async {
        guard scope == spotlightResumeReadScope, spotlight.id == scope.target.resultID else { return }
        do {
            let isGuest = try await appState.settingsManager.getBool(key: SettingsKeys.guestModeEnabled, default: false)
            guard !Task.isCancelled, scope == spotlightResumeReadScope else { return }
            let loaded = isGuest ? nil : try await SearchSpotlightResume.load(
                spotlight: spotlight, query: scope.target.query, database: appState.database)
            guard !Task.isCancelled else { return }
            guard scope == spotlightResumeReadScope else { return }
            if isGuest || loaded != nil {
                spotlightResumeWorkspace.complete(loaded, request: scope, current: spotlightResumeReadScope)
            } else {
                try await loadSpotlightWatched(in: scope, spotlight: spotlight)
            }
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled else { return }
            let current = spotlightResumeReadScope
            spotlightResumeWorkspace.fail(scope, current: current)
        }
    }

    private func loadSpotlightWatched(in scope: SpotlightResumeScope, spotlight: MediaPreview) async throws {
        let watched = try await SearchSpotlightWatchedEpisode.load(
            spotlight: spotlight, query: scope.target.query, database: appState.database)
        guard !Task.isCancelled, scope == spotlightResumeReadScope else { return }
        let saved = watched.map { SpotlightWatchedSelection(scope: scope, watched: $0, next: $0.airedSavedSuccessor()) }
        spotlightResumeWorkspace.completeWatched(saved, request: scope, current: spotlightResumeReadScope)
        guard let watched, let saved else { return }
        do {
            // The metadata provider is optional for Last Episode. A delayed
            // or unavailable guide must not block that local action.
            guard saved.next == nil, let next = try await viewModel.loadSpotlightSuccessor(watched, stillOwnsRead: {
                guard !Task.isCancelled, visibleSpotlightWatched == saved else { return false }
                return try await appState.settingsManager.playbackTrackingAuthority() == watched.authority
                    && !Task.isCancelled && visibleSpotlightWatched == saved
            }),
            try await watched.canOfferNext(next, query: scope.target.query, database: appState.database),
            !Task.isCancelled, visibleSpotlightWatched == saved else { return }
            spotlightResumeWorkspace.completeWatched(.init(scope: scope, watched: watched, next: next),
                request: scope, current: spotlightResumeReadScope)
        } catch {
            // A guide failure cannot justify guessing a successor.
        }
    }

    private func openSpotlightWatched(_ selection: SpotlightWatchedSelection, selectsNext: Bool) {
        guard ownsNavigation, spotlightResumeTask == nil, selection == visibleSpotlightWatched else { return }
        let destination: MediaPreview
        if selectsNext {
            guard let next = selection.next else { return }
            destination = selection.watched.nextDestination(next)
        } else {
            destination = selection.watched.destination
        }
        let opening = SpotlightResumeOpening(scope: selection.scope)
        spotlightResumeOpening = opening
        spotlightResumeTask = Task { @MainActor in
            defer {
                if spotlightResumeOpening == opening {
                    spotlightResumeOpening = nil
                    spotlightResumeTask = nil
                }
            }
            let query = selection.scope.target.query
            let current = if selectsNext, let next = selection.next {
                try? await selection.watched.canOfferNext(next, query: query, database: appState.database)
            } else {
                try? await selection.watched.isCurrent(query: query, database: appState.database)
            }
            guard !Task.isCancelled, ownsNavigation, spotlightResumeOpening == opening,
                  selection.scope == visibleSpotlightWatched?.scope,
                  selection.watched == visibleSpotlightWatched?.watched,
                  !selectsNext || selection.next == visibleSpotlightWatched?.next else { return }
            guard current == true else { invalidateSpotlightResume(keepingCard: true); return }
            openDetail(for: destination, action: selectsNext ? .chooseSources : .none)
        }
    }

    private func openSpotlightResume(_ selection: SearchSpotlightResume) {
        guard ownsNavigation, let scope = spotlightResumeReadScope, spotlightResumeTask == nil,
              verifiedSpotlightResume(in: scope) == selection else { return }
        spotlightResumeError = nil
        spotlightResumeSourceRecovery = nil
        let historyCommitFence = ResumeHistoryCommitFence()
        let opening = SpotlightResumeOpening(scope: scope, historyCommitFence: historyCommitFence)
        spotlightResumeOpening = opening
        spotlightResumeTask = Task { @MainActor in
            defer {
                if spotlightResumeOpening == opening {
                    spotlightResumeOpening = nil
                    spotlightResumeTask = nil
                    if historyCommitFence.hasUnconfirmedChanges, scope.target == spotlightResumeTarget {
                        invalidateSpotlightResume(keepingCard: true)
                    }
                }
            }
            @MainActor func ownsResume() -> Bool {
                !Task.isCancelled && ownsNavigation && spotlightResumeOpening == opening
                    && scope == spotlightResumeReadScope && verifiedSpotlightResume(in: scope) == selection
            }
            do {
                guard ownsResume(),
                      try await appState.settingsManager.getBool(key: SettingsKeys.guestModeEnabled, default: false) == false,
                      ownsResume() else { return }
                // Reuse the exact checkpoint and ready-only admission that Home
                // uses. Never treat a stale saved point as a Play-from-start tap.
                let request = try await appState.resolveContinueWatchingSession(
                    history: selection.history, preview: selection.destination, requiresCurrentCheckpoint: true,
                    requiresLatestSeriesCheckpoint: selection.destination.type == .series
                        && TitleSearchQueryPolicy.intent(for: scope.target.query).episode == nil,
                    historyCommitFence: historyCommitFence)
                guard ownsResume() else { return }
                guard historyCommitFence.isConfirmed else {
                    if !historyCommitFence.hasUnconfirmedChanges {
                        spotlightResumeError = "Couldn’t confirm playback. Try Resume again."
                    }
                    return
                }
                if let request {
                    appState.beginEmbeddedPlayerSession(request)
                    presentPlayerWindow(request)
                } else {
                    openDetail(for: selection.destination, action: .chooseSources)
                }
            } catch ContinueWatchingResumeError.checkpointChanged {
                guard ownsResume() else { return }
                invalidateSpotlightResume(keepingCard: true)
            } catch {
                guard ownsResume() else { return }
                let failure = error as? ContinueWatchingResumeError
                spotlightResumeSourceRecovery = failure.flatMap {
                    .init(error: $0, selection: selection, scope: scope)
                }
                spotlightResumeError = failure?.localizedDescription
                    ?? "Couldn’t resume. Open Details to choose a source."
            }
        }
    }

    private func openSpotlightResumeSources(_ recovery: SearchSpotlightResumeSourceRecovery) {
        let scope = recovery.scope
        guard ownsNavigation, spotlightResumeTask == nil, spotlightResumeSourceRecovery == recovery,
              recovery.matches(selection: verifiedSpotlightResume(in: scope), scope: spotlightResumeReadScope),
              let spotlight = viewModel.displayedTitleSpotlight else { return }
        let opening = SpotlightResumeOpening(scope: scope)
        spotlightResumeOpening = opening
        spotlightResumeTask = Task { @MainActor in
            defer {
                if spotlightResumeOpening == opening {
                    spotlightResumeOpening = nil
                    spotlightResumeTask = nil
                }
            }
            @MainActor func ownsRecovery() -> Bool {
                !Task.isCancelled && ownsNavigation && spotlightResumeOpening == opening && spotlightResumeSourceRecovery == recovery
                    && recovery.matches(selection: verifiedSpotlightResume(in: scope), scope: spotlightResumeReadScope)
            }
            do {
                guard ownsRecovery(),
                      try await appState.settingsManager.getBool(key: SettingsKeys.guestModeEnabled, default: false) == false,
                      ownsRecovery() else { return }
                let destination = try await recovery.confirmedDestination(spotlight: spotlight, in: appState.database,
                    afterWrites: appState.playbackCheckpointQueue, ownsRequest: ownsRecovery)
                guard ownsRecovery() else { return }
                openDetail(for: destination, action: .chooseSources)
            } catch ContinueWatchingResumeError.checkpointChanged {
                guard ownsRecovery() else { return }
                invalidateSpotlightResume(keepingCard: true)
            } catch {
                guard ownsRecovery() else { return }
                spotlightResumeError = "Couldn’t confirm the saved position. Try Choose Sources again."
            }
        }
    }

    private func verifiedSpotlightResume(in scope: SpotlightResumeScope) -> SearchSpotlightResume? {
        spotlightResumeWorkspace.presentation(for: scope.target, request: scope)?.verifiedSelection
    }

    private func exactEpisodeMatch(_ item: MediaPreview, label: String, savedEpisode: MediaPreview?,
                                   read: SearchExactEpisodeRead?, originalTitleMatch: String?, committedQuery: String?) -> some View {
        let generation = viewModel.searchGeneration
        let metadata = read?.metadata
        return SearchEpisodeMatchRow(item: item, episodeLabel: label, savedEpisode: savedEpisode, catalogStill: metadata?.still,
                              originalTitleMatch: originalTitleMatch, episodeName: metadata?.title, status: read?.status ?? .requested) {
            guard let committedQuery else { return }
            openRequestedEpisodeGuide(item, committedQuery: committedQuery, generation: generation)
        }
        .disabled(viewModel.catalogNeedsReload)
    }

    private func openRequestedEpisodeGuide(_ item: MediaPreview, committedQuery: String, generation: Int,
                                           entry: SearchViewModel.EpisodeGuideEntry = .spotlight) {
        guard spotlightResumeCanRead, !appState.isPlayerSessionClosing(nil), !appState.isResettingAllData,
              !appState.isSwitchingYAWFViewingProfile, scenePhase != .background,
              assistantWorkspace == nil, serverResumeSheet == nil,
              let destination = viewModel.episodeGuideDestination(for: item, committedQuery: committedQuery,
                                                                  generation: generation, entry: entry) else { return }
        openDetail(for: destination, action: .browseEpisodes)
    }

    private func spotlightEpisodeLabel(for spotlight: MediaPreview?) -> String? {
        guard let label = requestedEpisodeLabel, let spotlight,
              TitleSearchQueryPolicy.episodeDestination(for: spotlight, query: viewModel.submittedQuery) != nil else { return nil }
        return label
    }

    private var searchResultsInset: SearchRetainedResultsInset {
        let isPageFailure = viewModel.paginationError != nil
        let generation = viewModel.searchGeneration
        return SearchRetainedResultsInset(
            error: isPageFailure ? nil : viewModel.error,
            coverageIssue: isTitleSearch && !isPageFailure ? viewModel.titleSearchCoverageIssue : nil,
            catalogChanged: viewModel.catalogNeedsReload,
            spellingSuggestion: isTitleSearch && !isPageFailure ? viewModel.spellingSuggestion : nil,
            onRetry: { retryCatalogRequest() },
            onOpenSettings: openMetadataSettings,
            onSearchSuggestion: { suggestion in
                guard viewModel.canSubmitSpellingSuggestion(suggestion, generation: generation) else { return }
                submitSearch(queryText: suggestion)
            }
        )
    }

    private var emptyStateQuery: String {
        SearchResultsPresentationPolicy.emptyStateQuery(from: viewModel.emptyStateQuery)
    }

    @ViewBuilder
    private var aiRecommendationsSection: some View {
        if viewModel.isLoadingAI {
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                Text("Getting AI recommendations\u{2026}")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 8)
            .transition(.opacity.combined(with: .move(edge: .top)))
        }

        if let aiError = viewModel.aiError {
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                Label { Text(aiError).fixedSize(horizontal: false, vertical: true) } icon: {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.yellow)
                }
                .font(.callout)
                .foregroundStyle(VPColor.textSecondary)
                FlowLayout(spacing: VPSpace.tight, wrapsWideItems: true) {
                    Button("Try Again", systemImage: "arrow.clockwise") {
                        viewModel.retryAIRecommendations(aiManager: appState.aiAssistantManager)
                    }
                    .accessibilityLabel("Try AI recommendations again")
                    Button("Dismiss", systemImage: "xmark", action: viewModel.clearAIRecommendations)
                        .accessibilityLabel("Dismiss the AI message")
                }
                .buttonStyle(VPButtonStyle(kind: .tertiary))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: VPRadius.chip, style: .continuous))
            .glassStroke(cornerRadius: VPRadius.chip)
            .transition(.opacity)
        }

        if !viewModel.aiRecommendations.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                let headingLayout = dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: VPSpace.tight))
                    : AnyLayout(HStackLayout(spacing: VPSpace.normal))
                headingLayout {
                    Label("AI Picks", systemImage: "sparkles")
                        .font(.headline)
                        .foregroundStyle(VPColor.textPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityAddTraits(.isHeader)
                    Button("Clear", systemImage: "xmark", action: viewModel.clearAIRecommendations)
                        .buttonStyle(VPButtonStyle(kind: .tertiary))
                        .accessibilityLabel("Clear AI recommendations")
                }

                if dynamicTypeSize.isAccessibilitySize {
                    LazyVStack(spacing: VPSpace.normal) {
                        ForEach(viewModel.aiRecommendations, content: recommendationCard)
                    }
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: VPSpace.normal) {
                            ForEach(viewModel.aiRecommendations) { recommendation in
                                recommendationCard(recommendation).frame(width: 320)
                            }
                        }
                        .padding(.trailing, VPSpace.roomy)
                    }
                }
            }
            .transition(.opacity.combined(with: .move(edge: .top)))
        }
    }

    private func recommendationCard(_ recommendation: AIMovieRecommendation) -> some View {
        let preview = recommendation.toMediaPreview()
        // A card is not a Button. Details and ready-only Play are separate
        // targets so a selection cannot bubble to the other action.
        return AIRecommendationCard(recommendation: recommendation,
            onDetails: { openDetail(for: preview, action: .none) },
            onPlay: { openDetail(for: preview, action: .playBestCached) })
    }

    // MARK: - Helpers

    private var recentSearchHistoryAccess: RecentSearchHistoryAccess {
        if disablesAutomaticTasks { return .available }
        return hasHydratedRecentSearches ? viewModel.recentSearchHistoryAccess : .checking
    }

    private func reloadRecentSearchHistory() {
        hasHydratedRecentSearches = false
        recentSearchReloadID &+= 1
    }

    private func retryRecentSearchHistory() {
        if recentSearchHistoryAccess == .available, viewModel.recentSearchSaveFailed {
            viewModel.saveRecentSearches(to: appState.settingsManager)
        } else if recentSearchHistoryAccess == .unavailable {
            reloadRecentSearchHistory()
        }
    }

    @MainActor
    private func submitSearch(queryText: String) {
        let trimmed = SearchQueryBarPolicy.trimmedDraft(queryText)
        guard !trimmed.isEmpty else { return }

        querySeed = SearchQuerySeed(text: trimmed)

        viewModel.search(queryText: trimmed)
        if recentSearchHistoryAccess == .available {
            viewModel.recordRecentSearch(trimmed, using: appState.settingsManager)
        }
    }

    private func applySearchQARuntimeIfNeeded() {
        guard !hasAppliedSearchQARuntime else { return }
        guard let qaQuery = QARuntimeOptions.searchQuery?
            .trimmingCharacters(in: .whitespacesAndNewlines), !qaQuery.isEmpty else {
            return
        }

        hasAppliedSearchQARuntime = true
        querySeed = SearchQuerySeed(text: qaQuery)
        if viewModel.queryDraft != qaQuery { viewModel.queryDraft = qaQuery }

        if viewModel.submittedQuery == qaQuery, !viewModel.results.isEmpty { return }
        if QARuntimeOptions.autoSubmitSearchQuery {
            submitSearch(queryText: qaQuery)
        }
    }

    private var searchResultIDsForQAAutoOpen: [String] {
        guard QARuntimeOptions.autoOpenFirstSearchResult, !hasAutoOpenedQAResult else { return [] }
        return viewModel.results.map(\.id)
    }

    @MainActor
    private func applySearchResultQARuntimeIfNeeded() {
        guard QARuntimeOptions.autoOpenFirstSearchResult else { return }
        guard !hasAutoOpenedQAResult else { return }
        guard appState.searchDetailSelection == nil else { return }
        guard !viewModel.results.isEmpty else { return }

        let selectedResult = SearchAutoOpenPolicy.selectedResult(
            from: viewModel.results,
            preferredTitle: QARuntimeOptions.preferredResultTitle
        )
        guard let selectedResult else { return }
        hasAutoOpenedQAResult = true
        openSearchResult(selectedResult, committedTitleQuery: isTitleSearch ? viewModel.submittedQuery : nil,
                         generation: viewModel.searchGeneration)
    }

    @MainActor
    private func refreshMetadataConfiguration(forceReload: Bool = false, retryingFailure: Bool = false) {
        guard !disablesAutomaticTasks, !appState.isResettingAllData else { return }
        metadataReloadTask?.cancel()
        metadataReloadTask = Task {
            await reloadMetadataConfigurationAndSearch(forceReload: forceReload, retryingFailure: retryingFailure)
        }
    }

    @MainActor
    private func reloadMetadataConfigurationAndSearch(forceReload: Bool = false, retryingFailure: Bool = false) async {
        await viewModel.restoreAfterNavigation(configurationLoader: {
            try await appState.browserMetadataConfiguration()
        }, forceReload: forceReload, retryingFailure: retryingFailure)
    }

    private func retryCatalogRequest() {
        if viewModel.isUsingYAWFCatalog { refreshMetadataConfiguration(retryingFailure: true) }
        else { viewModel.retry() }
    }

    @MainActor
    private func reloadPersonalizedRecsGate() async {
        let token = (try? await appState.settingsManager.getString(key: SettingsKeys.traktAccessToken)) ?? ""
        hasTraktToken = !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        traktHistorySyncEnabled = (try? await appState.settingsManager.getBool(
            key: SettingsKeys.traktSyncHistory,
            default: true
        )) ?? true
    }

    private var personalizedRecsEnabled: Bool {
        PersonalizedRecsGatePolicy.isEnabled(
            hasTraktToken: hasTraktToken,
            historySyncEnabled: traktHistorySyncEnabled
        )
    }

    /// Pushes the Search detail for a recommendation, optionally requesting an
    /// initial action (one-tap play of the best cached source).
    @MainActor
    private func openDetail(for preview: MediaPreview, action: DetailInitialAction) {
        appState.openSearchDetail(preview, initialAction: action)
        viewModel.rememberOpenedMatch(preview)
    }

    @MainActor
    private func openSearchResult(_ preview: MediaPreview, committedTitleQuery: String?, generation: Int) {
        guard generation == viewModel.searchGeneration else { return }
        if let committedTitleQuery {
            if !viewModel.hasProvisionalTitleResults,
               TitleSearchQueryPolicy.seasonDestination(for: preview, query: committedTitleQuery) != nil {
                guard spotlightResumeCanRead, !appState.isPlayerSessionClosing(nil), !appState.isResettingAllData,
                      !appState.isSwitchingYAWFViewingProfile, scenePhase != .background,
                      assistantWorkspace == nil, serverResumeSheet == nil,
                      let destination = viewModel.seasonGuideDestination(for: preview, committedQuery: committedTitleQuery,
                          generation: generation) else { return }
                openDetail(for: destination, action: .browseEpisodes)
                return
            }
            if !viewModel.hasProvisionalTitleResults,
               TitleSearchQueryPolicy.episodeDestination(for: preview, query: committedTitleQuery) != nil {
                // Exact titles that arrive after page one stay in the grid.
                // They still open the episode the viewer actually requested.
                openRequestedEpisodeGuide(preview, committedQuery: committedTitleQuery, generation: generation, entry: .resultCard)
                return
            }
            guard isTitleSearch, let destination = viewModel.titleResultDestination(for: preview,
                committedQuery: committedTitleQuery) else { return }
            openDetail(for: destination, action: .none)
        } else if !isTitleSearch {
            openDetail(for: preview, action: .none)
        }
    }
}

/// Compact scopes and secondary tools share a line when their full labels fit.
/// The query editor is a separate, persistent sibling of this layout.
struct SearchWorkspaceControls<Scopes: View, Tools: View>: View {
    let showsScopes: Bool
    @ViewBuilder let scopes: () -> Scopes
    @ViewBuilder let tools: () -> Tools

    private var toolsRow: some View {
        HStack(spacing: VPSpace.tight, content: tools)
            .fixedSize(horizontal: true, vertical: false)
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: VPSpace.normal) {
                if showsScopes {
                    scopes().fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 0)
                }
                toolsRow
            }
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                if showsScopes { scopes() }
                ViewThatFits(in: .horizontal) {
                    toolsRow
                    VStack(alignment: .leading, spacing: VPSpace.tight, content: tools)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct SearchToolLabel: View {
    let title: LocalizedStringKey
    let symbol: String
    var count = 0
    var isLoading = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: VPRadius.control)
        HStack(spacing: VPSpace.tight) {
            Group {
                if isLoading {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: symbol)
                }
            }
            .frame(minWidth: 22)
            .accessibilityHidden(true)
            Text(title)
                .fixedSize(horizontal: false, vertical: true)
            if count > 0 {
                Text(count, format: .number)
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .padding(.horizontal, VPSpace.tight)
                    .padding(.vertical, VPSpace.micro)
                    .background(VPColor.neutral.opacity(0.16), in: VPPillShape())
                    .accessibilityHidden(true)
            }
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(VPColor.textPrimary)
        .padding(.horizontal, VPSpace.normal)
        .padding(.vertical, VPSpace.tight)
        .frame(minHeight: VPSpace.minTapTarget)
        .background {
            if reduceTransparency || VPAppearanceStore.shared.preferences.glass == .solid {
                shape.fill(VPColor.contentPlane)
            } else {
                shape.fill(VPColor.neutral.opacity(0.10))
            }
        }
        .overlay { shape.strokeBorder(VPColor.specularDim, lineWidth: 1) }
        .contentShape(shape)
    }
}

/// A viewer can reselect the same Recent entry after editing the field. That
/// is a new seed even when its text equals the previous programmatic value.
struct SearchQuerySeed: Equatable {
    let text: String
    private let revision = UUID()

    init(text: String) { self.text = text }
}

struct SearchQueryBar: View {
    @Environment(\.vpLanguage) private var navText
    @Bindable var viewModel: SearchViewModel
    let seed: SearchQuerySeed
    let placeholder: String
    let onSubmit: (String) -> Void
    let onClear: () -> Void

    @State private var localDraft: String
    @FocusState private var isSearchFieldFocused: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(
        viewModel: SearchViewModel,
        seed: SearchQuerySeed,
        placeholder: String = "Search titles, cast, or keywords",
        onSubmit: @escaping (String) -> Void,
        onClear: @escaping () -> Void
    ) {
        self.viewModel = viewModel
        self.seed = seed
        self.placeholder = placeholder
        self.onSubmit = onSubmit
        self.onClear = onClear
        self._localDraft = State(initialValue: seed.text)
    }

    private var showsClearButton: Bool {
        SearchQueryBarPolicy.showsClearButton(
            localDraft: localDraft,
            submittedQuery: viewModel.submittedQuery
        )
    }

    private var canSubmit: Bool {
        SearchQueryBarPolicy.canSubmit(localDraft: localDraft)
    }

    private var leadingIndicator: some View {
        Group {
            if viewModel.isSearching {
                ProgressView()
                    .controlSize(.small)
            } else {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(VPColor.textSecondary)
            }
        }
        .frame(width: 24, height: 24)
        .transition(.scale.combined(with: .opacity))
    }

    private var userDraft: Binding<String> {
        Binding(get: { localDraft }, set: { text in
            guard text != localDraft else { return }
            localDraft = text
            if viewModel.queryDraft != text { viewModel.queryDraft = text }
            // Only input delivered by the field can trigger a live search.
            // Rehydrating the browser never consumes the next keystroke.
            if SearchQueryBarPolicy.canSubmit(localDraft: text) {
                viewModel.debouncedSearch(queryText: text)
            }
        })
    }

    private func commitDraft() {
        guard canSubmit else { return }
        isSearchFieldFocused = false
        onSubmit(localDraft)
    }

    /// Return ends the editing by itself, so the focus is not cleared from inside its callback as well:
    /// in build 102 no text field took the focus by a tap after that.
    private func commitFromReturn() {
        guard canSubmit else { return }
        onSubmit(localDraft)
    }

    private var draftField: some View {
        TextField(placeholder, text: userDraft, prompt: .fieldPrompt(placeholder))
            .textFieldStyle(.plain)
            .accessibilityIdentifier("search.query")
            // Once filled, a field without a name reads only what was typed.
            .accessibilityLabel("Search titles")
            .accessibilityHint("Add a year in parentheses, or add a season and episode after a show title.")
            .font(.title3)
            .foregroundStyle(VPColor.textPrimary)
            .submitLabel(.search)
            .disableAutomaticTextEntryAdjustments()
            .focused($isSearchFieldFocused)
            .onChange(of: seed) { _, newValue in
                if newValue.text != localDraft { localDraft = newValue.text }
            }
            .onSubmit(commitFromReturn)
    }

    private var clearButton: some View {
        Button {
            localDraft = ""
            onClear()
        } label: {
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(VPColor.textTertiary)
                .frame(width: VPSpace.minTapTarget, height: VPSpace.minTapTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        #if os(visionOS)
        .hoverEffect(.highlight)
        #endif
        .accessibilityLabel("Clear search text")
        .accessibilityHint("Clears search text without changing your filters.")
        .transition(.scale.combined(with: .opacity))
    }

    private var queryFieldSurface: some View {
        HStack(spacing: 12) {
            leadingIndicator.allowsHitTesting(false)
            draftField

            if showsClearButton {
                // Expand into the existing field padding without moving the glyph.
                clearButton.padding(-8)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: viewModel.isSearching)
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .frame(minHeight: 60)
        .background {
            RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous)
                .fill(VPColor.neutral.opacity(0.10))
                .overlay {
                    RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    VPColor.neutral.opacity(0.05),
                                    .clear,
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                }
                .overlay {
                    RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous)
                        .stroke(isSearchFieldFocused ? VPColor.accent.opacity(0.8) : VPColor.neutral.opacity(0.18), lineWidth: 1)
                }
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.14), radius: 6, y: 2)
        .background {
            // Only empty chrome forwards focus. The field and Clear own
            // their own touches, without a parent tap recognizer.
            Button { isSearchFieldFocused = true } label: {
                Color.clear.contentShape(VPPillShape())
            }
            .buttonStyle(.plain)
            .accessibilityHidden(true)
        }
        .animation(.easeInOut(duration: 0.18), value: showsClearButton)
    }

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .trailing, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 8))
        layout {
            queryFieldSurface
            Button(navText.title(.search), action: commitDraft)
                .buttonStyle(VPButtonStyle(kind: .primary))
                .fixedSize(horizontal: true, vertical: false)
                .disabled(!canSubmit)
                .accessibilityIdentifier("search.submit")
        }
    }
}

/// A callback belongs to the lease rendered with it, not to whichever
/// owner happens to be installed when SwiftUI delivers the callback.
@MainActor final class SearchViewportTrackingSession {
    struct Input: Equatable {
        let model: ObjectIdentifier
        let layout: SearchViewportLayout
        var isGeometryReady = true
    }

    struct Lease: Equatable {
        let owner = UUID()
        let input: Input
        let followedUserMotion: Bool
    }

    private(set) var lease: Lease?
    private(set) var phase: ScrollPhase = .idle
    private(set) var maximumOffset: CGFloat?
    private weak var model: SearchViewModel?
    private var hasMounted = false
    private var movedWhileMeasuring = false
    #if DEBUG && targetEnvironment(simulator)
    var geometryProbeDepth = 0
    var geometryProbeCommandIssued = false
    let lifecycleTraceID = UUID()
    var lifecycleGeometryCount = 0
    #endif

    func attach(model: SearchViewModel, input: Input, replacing previous: Lease?, allowsPaging: Bool)
        -> (lease: Lease, target: SearchViewportTarget?, reusesViewport: Bool)? {
        guard lease == previous, input.layout.width > 0 else { return nil }
        if let previous, accepts(previous) {
            guard input != previous.input else { return nil }
            // Reflow in the same live viewport does not cancel a drag.
            if self.model !== model {
                phase = .idle
                movedWhileMeasuring = false
            }
        } else {
            phase = .idle
            movedWhileMeasuring = false
        }
        if self.model !== model, let previous { self.model?.detachSearchViewport(owner: previous.owner) }
        if !input.isGeometryReady, phase == .interacting || phase == .decelerating {
            movedWhileMeasuring = true
        }
        let next = Lease(input: input, followedUserMotion: input.isGeometryReady && movedWhileMeasuring)
        let reusesViewport = hasMounted
        if input.isGeometryReady {
            hasMounted = true
            movedWhileMeasuring = false
        }
        lease = next
        self.model = model
        maximumOffset = nil
        let target = model.attachSearchViewport(owner: next.owner, layout: input.layout,
            allowsAutomaticPaging: allowsPaging && input.isGeometryReady)
        return (next, input.isGeometryReady ? target : nil, reusesViewport)
    }

    func accepts(_ candidate: Lease) -> Bool {
        lease?.owner == candidate.owner && model?.ownsSearchViewport(candidate.owner) == true
    }

    func acceptsGeometry(_ candidate: Lease) -> Bool {
        candidate.input.isGeometryReady && accepts(candidate)
    }

    @discardableResult
    func detach(_ candidate: Lease) -> Bool {
        guard lease == candidate else { return false }
        model?.detachSearchViewport(owner: candidate.owner)
        lease = nil
        phase = .idle
        movedWhileMeasuring = false
        maximumOffset = nil
        #if DEBUG && targetEnvironment(simulator)
        geometryProbeDepth = 0
        #endif
        return true
    }

    func noteGeometry(maximum: CGFloat, lease candidate: Lease) {
        guard acceptsGeometry(candidate) else { return }
        maximumOffset = maximum
    }

    func phaseChanged(_ phase: ScrollPhase, lease candidate: Lease) {
        guard accepts(candidate), let model else { return }
        self.phase = phase
        if !candidate.input.isGeometryReady, phase == .interacting || phase == .decelerating {
            movedWhileMeasuring = true
        }
        let owner = candidate.owner
        if phase == .tracking {
            model.pauseSearchViewportSettlementForTracking(owner: owner)
        } else if phase == .interacting || phase == .decelerating {
            model.interruptSearchViewportSettlement(owner: owner)
        } else if phase == .idle {
            model.finishSearchViewportInteraction(owner: owner)
        }
    }
}

/// Geometry writes remain unobserved; only changing the lease republishes its
/// identity and refreshes the callbacks on a mounted surface.
private struct SearchViewportTracking: ViewModifier {
    let model: SearchViewModel
    let layout: SearchViewportLayout
    let resultPublication: UInt64
    let isVisible: Bool
    let isGeometryReady: Bool
    let allowsAutomaticPaging: Bool

    private struct OffsetSample: Equatable {
        let owner: UUID
        let offset: CGFloat
        let maximum: CGFloat
        let publication: UInt64
        #if DEBUG && targetEnvironment(simulator)
        let probeVisible: Bool
        #endif
    }

    @State private var session = SearchViewportTrackingSession()
    @State private var installed: SearchViewportTrackingSession.Lease?
    @State private var position = ScrollPosition(idType: String.self)

    func body(content: Content) -> some View {
        let input = SearchViewportTrackingSession.Input(model: ObjectIdentifier(model), layout: layout,
            isGeometryReady: isGeometryReady)
        let previous = installed
        let request = isVisible && layout.width > 0 ? input : nil
        let rendered = request != nil && previous?.input == request ? previous : nil
        return content
            .scrollPosition($position, anchor: .top)
            .onAppear {
                #if DEBUG && targetEnvironment(simulator)
                traceViewport("appear")
                #endif
                if let request { attach(request, replacing: previous) }
            }
            .onChange(of: request) { old, request in
                #if DEBUG && targetEnvironment(simulator)
                traceViewport(old == nil || request == nil ? "visibility" : "layout-change")
                #endif
                if let request { attach(request, replacing: previous) } else { detach(previous) }
            }
            .onDisappear {
                #if DEBUG && targetEnvironment(simulator)
                traceViewport("disappear")
                #endif
                detach(previous)
            }
            .onChange(of: allowsAutomaticPaging) { _, allowed in
                guard let rendered, session.acceptsGeometry(rendered) else { return }
                let owner = rendered.owner
                model.setSearchViewportPagingAllowed(allowed, owner: owner)
            }
            .onScrollGeometryChange(for: OffsetSample?.self) { geometry in
                guard let rendered, rendered.input.isGeometryReady else { return nil }
                let y = geometry.contentOffset.y + geometry.contentInsets.top
                guard geometry.containerSize.height > 0, y.isFinite else { return nil }
                let end = geometry.contentSize.height + geometry.contentInsets.top
                    + geometry.contentInsets.bottom - geometry.containerSize.height
                guard end.isFinite else { return nil }
                // Don't checkpoint rubber-band overshoot or subpixel jitter.
                let maximum = max(0, end)
                #if DEBUG && targetEnvironment(simulator)
                return OffsetSample(owner: rendered.owner, offset: min(maximum, max(0, y)).rounded(), maximum: maximum.rounded(),
                                    publication: resultPublication,
                                    probeVisible: FunctionalSimulatorQA.searchRestoreGeometryProbe != nil && isVisible)
                #else
                return OffsetSample(owner: rendered.owner, offset: min(maximum, max(0, y)).rounded(), maximum: maximum.rounded(),
                                    publication: resultPublication)
                #endif
            } action: { _, sample in
                guard let rendered, let sample, sample.owner == rendered.owner, sample.publication == model.resultsRevision,
                      session.acceptsGeometry(rendered) else { return }
                #if DEBUG && targetEnvironment(simulator)
                if FunctionalSimulatorQA.tracesSearchViewportLifecycle,
                   FunctionalSimulatorQA.searchScrollRoundTripState.generation == 1,
                   session.lifecycleGeometryCount < 6 {
                    session.lifecycleGeometryCount += 1
                    traceViewport("geometry", extra: "offset=\(sample.offset) maximum=\(sample.maximum)")
                }
                if session.geometryProbeDepth > 0 {
                    session.geometryProbeDepth -= 1
                    FunctionalSimulatorQA.traceSearchRestoreGeometry(
                        session.geometryProbeCommandIssued ? "sample-after-command" : "sample-before-command",
                        offset: sample.offset)
                }
                #endif
                session.noteGeometry(maximum: sample.maximum, lease: rendered)
                model.rememberSearchViewport(offset: sample.offset, layout: layout, owner: rendered.owner,
                    visibleID: position.viewID(type: String.self),
                    isUserScrolling: session.phase == .interacting || session.phase == .decelerating,
                    publication: sample.publication)
            }
            .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.35) { ids in
                guard let rendered, session.acceptsGeometry(rendered) else { return }
                model.searchViewportVisibilityChanged(ids, owner: rendered.owner,
                    isUserScrolling: session.phase == .interacting || session.phase == .decelerating,
                    publication: resultPublication)
            }
            .onScrollPhaseChange { _, phase in
                guard let rendered else { return }
                session.phaseChanged(phase, lease: rendered)
            }
    }

    #if DEBUG && targetEnvironment(simulator)
    private func traceViewport(_ event: String, extra: String = "") {
        guard FunctionalSimulatorQA.tracesSearchViewportLifecycle else { return }
        let id = session.lifecycleTraceID.uuidString
        let owner = session.lease?.owner.uuidString ?? "none"
        FunctionalSimulatorQA.traceSearchViewportLifecycle(event,
            detail: "viewport=\(id) owner=\(owner) visible=\(isVisible) \(extra)")
    }
    #endif

    private func detach(_ lease: SearchViewportTrackingSession.Lease?) {
        guard let lease, session.detach(lease) else { return }
        installed = nil
        #if DEBUG && targetEnvironment(simulator)
        traceViewport("detach")
        #endif
    }

    private func attach(_ input: SearchViewportTrackingSession.Input, replacing previous: SearchViewportTrackingSession.Lease?) {
        // The pushed scene can keep Search alive under Details while the text
        // size changes. The covered scroll view must not relabel its old point
        // with the new layout and overwrite the bookmark's result anchor.
        guard let (lease, target, reusesViewport) = session.attach(model: model, input: input, replacing: previous,
            allowsPaging: allowsAutomaticPaging) else { return }
        installed = lease
        // A missing grid measurement isn't a disappearance. Keep listening
        // to the gesture, but don't scroll, checkpoint, or page until it arrives.
        guard let target else { return }
        #if DEBUG && targetEnvironment(simulator)
        if FunctionalSimulatorQA.tracesSearchViewportLifecycle {
            let bookmark = model.searchViewportBookmark?.offset ?? -1
            traceViewport("attach", extra: "reusesViewport=\(reusesViewport) bookmark=\(bookmark)")
        }
        if let probe = FunctionalSimulatorQA.searchRestoreGeometryProbe, case let .point(savedOffset) = target {
            session.geometryProbeDepth = 4
            session.geometryProbeCommandIssued = false
            FunctionalSimulatorQA.traceSearchRestoreGeometry("attach", offset: savedOffset)
            if probe == .omit {
                FunctionalSimulatorQA.traceSearchRestoreGeometry("omit", offset: savedOffset)
                return
            }
            if probe == .hold {
                Task { @MainActor in
                    do { try await Task.sleep(for: .milliseconds(220)) } catch { return }
                    guard session.acceptsGeometry(lease) else { return }
                    restore(target, lease: lease, reusesViewport: reusesViewport)
                }
                return
            }
        }
        #endif
        restore(target, lease: lease, reusesViewport: reusesViewport)
    }

    private func restore(_ target: SearchViewportTarget, lease: SearchViewportTrackingSession.Lease, reusesViewport: Bool) {
        let owner = lease.owner
        // A reflow can replace the lease without changing the scroll phase.
        // Don't send a fresh programmatic position during the same gesture.
        if session.phase == .tracking || session.phase == .interacting || session.phase == .decelerating {
            model.beginSearchViewportSettlement(owner: owner, layout: layout)
            if session.phase == .tracking {
                model.pauseSearchViewportSettlementForTracking(owner: owner)
            } else {
                model.interruptSearchViewportSettlement(owner: owner)
            }
            return
        }
        // The drag may have ended before the new origin was available.
        // The viewer still owns that position, not the pre-reflow bookmark.
        guard !lease.followedUserMotion else { return }
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            switch target {
            case .start:
                // A newly mounted results surface starts at the top naturally.
                // Issuing a scroll command here can pull it back to the origin
                // when a later page changes the content size.
                if reusesViewport { position.scrollTo(x: 0, y: 0) }
            case let .result(id):
                model.beginSearchViewportSettlement(owner: owner, layout: layout, restoringResultID: id)
                position.scrollTo(id: id, anchor: .top)
            case let .point(y):
                #if DEBUG && targetEnvironment(simulator)
                if FunctionalSimulatorQA.searchRestoreGeometryProbe != nil {
                    session.geometryProbeCommandIssued = true
                    FunctionalSimulatorQA.traceSearchRestoreGeometry("command", offset: y)
                }
                #endif
                let positionBinding = $position
                model.beginSearchViewportSettlement(owner: owner, layout: layout) { [session, positionBinding] offset in
                    guard session.acceptsGeometry(lease), let maximum = session.maximumOffset,
                          y > maximum + 2, abs(offset - maximum) <= 2 else { return }
                    // SwiftUI keeps the out-of-range request even after drawing
                    // at the clamped bottom. Pin the observed point before a
                    // new page makes the old request reachable.
                    var pinned = positionBinding.wrappedValue
                    pinned.scrollTo(x: 0, y: offset)
                    var update = Transaction(animation: nil)
                    update.disablesAnimations = true
                    withTransaction(update) { positionBinding.wrappedValue = pinned }
                }
                position.scrollTo(x: 0, y: y)
            }
        }
    }
}

// MARK: - Search Pagination

private struct SearchPaginationFooter: View {
    let viewModel: SearchViewModel

    var body: some View {
        if viewModel.isLoadingMore {
            PaginationLoadingView()
        } else if let failure = viewModel.failedPage {
            SearchPageFailureNotice(error: failure.error, onRetry: { viewModel.retryFailedPage(failure) })
        } else if viewModel.needsExplicitPageContinuation {
            SearchPageGapNotice(onContinue: { viewModel.loadMore() })
        } else if viewModel.hasMore {
            Button("Load More Results") {
                viewModel.loadMore()
            }
            .buttonStyle(VPButtonStyle(kind: .secondary))
            .frame(maxWidth: .infinity)
            .accessibilityHint("Loads more results without clearing your current place.")
        }
    }
}

// MARK: - Search Results Grid (extracted to minimize re-renders)

/// Extracted from SearchView so that only this subview re-renders when `results` or
/// `isLoadingMore` change. The parent SearchView's header, search bar, type filter,
/// and filter summary are not invalidated by results list mutations.
private struct SearchResultsGrid: View {
    let viewModel: SearchViewModel
    let excludedID: MediaPreview.ID?
    let comparedIDs: Set<MediaPreview.ID>
    let userRatings: [String: TasteEvent]
    let onMoreInfo: (MediaPreview) -> Void
    let onSelect: (MediaPreview) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private var columns: [GridItem] {
        let preferences = VPAppearanceStore.shared.preferences
        let accessibility = dynamicTypeSize.isAccessibilitySize
        return [GridItem(.adaptive(minimum: preferences.posterSize.width(accessibilitySize: accessibility) + 4),
                         spacing: preferences.density.spacing, alignment: .topLeading)]
    }

    var body: some View {
        LazyVGrid(columns: columns, spacing: VPAppearanceStore.shared.preferences.density.spacing) {
            ForEach(viewModel.searchGridRows(excluding: excludedID, comparedIDs: comparedIDs)) { item in
                Button {
                    onSelect(item)
                } label: {
                    MediaCardView(
                        item: item,
                        userRating: TasteRatingLookupPolicy.rating(
                            in: userRatings,
                            mediaId: item.id,
                            type: item.type,
                            tmdbId: item.tmdbId
                        )
                    )
                }
                .buttonStyle(.plain)
                .contentShape(.interaction, Rectangle())
                .posterHoldMenu(for: item, allowsLibrary: !viewModel.isUsingYAWFCatalog && !viewModel.catalogNeedsReload) {
                    onMoreInfo(item)
                }
                .limitArtworkDemandToScrollViewport()
            }
        }
        .scrollTargetLayout()
    }
}

// MARK: - Inline Filter Chip

struct SearchClearFiltersButton: View {
    let onClear: () -> Void

    var body: some View {
        Button(action: onClear) {
            Label("Clear Filters", systemImage: "xmark")
                .font(.caption.weight(.semibold))
                .foregroundStyle(VPColor.textPrimary)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.red.opacity(0.22), in: VPPillShape())
                .frame(minHeight: VPSpace.minTapTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Resets filters without clearing the search text.")
        .accessibilityIdentifier("search.clearFilters")
    }
}

/// A compact pill chip for use in the inline filter bar.
/// Active state uses tinted background and bold text. Inactive uses glass material.
struct InlineFilterChip: View {
    let text: String
    var symbol: String?
    var isActive: Bool = false
    var tint: Color = Color(red: 0.78, green: 0.79, blue: 0.82)

    var body: some View {
        HStack(spacing: 4) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 9, weight: .semibold))
            }
            Text(text)
                .font(.caption)
                .fontWeight(isActive ? .semibold : .medium)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(chipBackground, in: VPPillShape())
        .foregroundStyle(isActive ? .white.opacity(0.96) : .primary)
        .shadow(color: isActive ? tint.opacity(0.18) : .clear, radius: 14, y: 6)
        #if os(visionOS)
        .hoverEffect(.highlight)
        #endif
    }

    private var chipBackground: AnyShapeStyle {
        if isActive {
            AnyShapeStyle(tint.opacity(0.24))
        } else {
            AnyShapeStyle(Color.white.opacity(0.07))
        }
    }
}

// MARK: - Language Options

enum SearchLanguageOption {
    struct Option: Identifiable {
        var id: String { code }
        let code: String
        let name: String
    }

    static let common: [Option] = [
        Option(code: "en-US", name: "English"),
        Option(code: "es-ES", name: "Spanish"),
        Option(code: "fr-FR", name: "French"),
        Option(code: "de-DE", name: "German"),
        Option(code: "it-IT", name: "Italian"),
        Option(code: "pt-BR", name: "Portuguese"),
        Option(code: "ja-JP", name: "Japanese"),
        Option(code: "ko-KR", name: "Korean"),
        Option(code: "zh-CN", name: "Chinese"),
        Option(code: "hi-IN", name: "Hindi"),
        Option(code: "as-IN", name: "Assamese"),
        Option(code: "bn-IN", name: "Bengali (India)"),
        Option(code: "ar-SA", name: "Arabic"),
        Option(code: "ru-RU", name: "Russian"),
        Option(code: "nl-NL", name: "Dutch"),
        Option(code: "sv-SE", name: "Swedish"),
        Option(code: "pl-PL", name: "Polish"),
        Option(code: "tr-TR", name: "Turkish"),
        Option(code: "th-TH", name: "Thai"),
    ]

    static func displayName(for code: String?) -> String {
        guard let code else { return "Language" }
        return common.first(where: { $0.code == code })?.name ?? code
    }

    static func summaryName(for codes: Set<String>) -> String {
        if codes.isEmpty { return "Any" }
        if codes.count == 1, let code = codes.first {
            return displayName(for: code)
        }
        let names = codes.compactMap { code in common.first(where: { $0.code == code })?.name }
        if names.count <= 2 {
            return names.sorted().joined(separator: ", ")
        }
        return "\(names.count) languages"
    }

    static func normalizeSelection(from codes: Set<String>) -> Set<String> {
        let knownCodes = Set(common.map(\.code))
        let normalized = codes.intersection(knownCodes)

        if !normalized.isEmpty {
            return normalized
        }

        return ["en-US"]
    }

    static func activeOptions(for codes: Set<String>) -> [Option] {
        let normalized = normalizeSelection(from: codes)

        guard normalized != ["en-US"] else {
            return []
        }

        return common.filter { normalized.contains($0.code) }
    }
}
