import Foundation
import Observation
import os

enum ExplorePhase: Equatable {
    case idle
    case searching
    case results
    case empty
    case error
}

enum SearchCatalogAccess: Equatable {
    case checking
    case ready
    case needsSetup
    case checkFailed
}

struct SearchPageFailure {
    let id = UUID()
    let error: AppError
}

struct SearchViewportLayout: Equatable, Sendable {
    let width: CGFloat
    let posterWidth: CGFloat
    let spacing: CGFloat
    let textSize: String
    let spotlightID: String?
    var gridOrigin: CGFloat? = nil
    var comparedIDs: Set<MediaPreview.ID> = []
    var ratingsInCaption = false

    /// The ranked rows have the same geometry; only the content ahead of them
    /// moved. Compare the configuration separately from the measured origin.
    func hasSameGrid(as other: Self) -> Bool {
        width == other.width && posterWidth == other.posterWidth && spacing == other.spacing
            && textSize == other.textSize && spotlightID == other.spotlightID && comparedIDs == other.comparedIDs
            && ratingsInCaption == other.ratingsInCaption
    }
}

enum SearchViewportTarget: Equatable {
    case start
    case point(CGFloat)
    case result(String)
}

struct SearchViewportBookmark: Equatable {
    let offset: CGFloat
    let layout: SearchViewportLayout
    var visibleID: String?
    var visibleNeighbors: [String] = []
    var gridOrderChanged = false

    func target(in layout: SearchViewportLayout, contains: (String) -> Bool) -> SearchViewportTarget {
        guard offset >= 2 else { return .start }
        if self.layout == layout, !gridOrderChanged { return .point(offset) }
        let previousOrigin = Self.validOrigin(self.layout.gridOrigin)
        let origin = Self.validOrigin(layout.gridOrigin)
        if let previousOrigin, offset < previousOrigin {
            // A point in the banner or Resume controls isn't a grid bookmark.
            // SwiftUI can still report a visible poster beside that point, or
            // retain the last poster after all rows scroll out of view.
            guard layout.spotlightID != nil || origin != nil else { return .start }
            let adjusted = origin.map { min(offset, $0) } ?? offset
            return adjusted < 2 ? .start : .point(adjusted)
        }
        if !gridOrderChanged, self.layout.hasSameGrid(as: layout), let previousOrigin, let origin {
            // Preserve the point within the grid, not its old absolute y.
            let adjusted = origin + (offset - previousOrigin)
            if adjusted.isFinite { return adjusted < 2 ? .start : .point(adjusted) }
        }
        if let visibleID, contains(visibleID) { return .result(visibleID) }
        if let neighbor = visibleNeighbors.first(where: contains) { return .result(neighbor) }
        return .start
    }

    private static func validOrigin(_ value: CGFloat?) -> CGFloat? {
        guard let value, value.isFinite, value >= 0 else { return nil }
        return value
    }
}

enum SearchErrorPresentationPolicy {
    static func displayMessage(for error: Error) -> String {
        IndexerLogSanitizer.displayMessage(for: error)
    }
}

protocol SearchSettingsStorage: Sendable {
    func recentSearchHistorySnapshot() async throws -> RecentSearchHistorySnapshot
    func saveRecentSearchHistory(_ json: String, authority: String?) async throws -> Bool
}

extension SettingsManager: SearchSettingsStorage {}

/// Preset year-range filters for quick access in the inline filter bar.
enum YearRangePreset: Hashable, Sendable, Identifiable, CaseIterable {
    case recent      // 2024-2026
    case twenties    // 2020s
    case tens        // 2010s
    case classic     // Pre-2000

    var id: Self { self }

    var displayName: String {
        switch self {
        case .recent: return "2024-2026"
        case .twenties: return "2020s"
        case .tens: return "2010s"
        case .classic: return "Classic"
        }
    }

    /// Returns the year range (inclusive) for this preset.
    var yearRange: ClosedRange<Int> {
        switch self {
        case .recent: return 2024...2026
        case .twenties: return 2020...2029
        case .tens: return 2010...2019
        case .classic: return 1900...1999
        }
    }

    /// Range presets must not be collapsed into an exact API year. Search endpoints
    /// expose only an exact-year parameter, so every preset is fetched without that
    /// parameter and filtered across its full inclusive range locally. Discover-backed
    /// genre browsing uses the corresponding release-date window instead.
    var filterYear: Int? {
        nil
    }

    /// Returns whether a specific year falls within this preset's range.
    func contains(year: Int) -> Bool {
        yearRange.contains(year)
    }

    var releaseDateWindow: (gte: String, lte: String) {
        (
            String(format: "%04d-01-01", yearRange.lowerBound),
            String(format: "%04d-12-31", yearRange.upperBound)
        )
    }
}

struct SearchTitleFilterConflict: Sendable, Equatable {
    let requestedType: MediaType?
    let episodeLabel: String?
    let requestedSeason: Int?
    let requestedYear: Int?
    let conflictingYear: Int?
    let conflictingRange: YearRangePreset?

    init?(intent: TitleSearchQueryPolicy.Intent, selectedType: MediaType?,
          selectedYear: Int?, selectedRange: YearRangePreset?) {
        let required = TitleSearchQueryPolicy.requiredFilters(for: intent)
        requestedType = selectedType != nil && selectedType != required.type ? required.type : nil
        episodeLabel = intent.episodeLabel
        requestedSeason = intent.requestedSeason
        if let year = required.year {
            conflictingYear = selectedYear == year ? nil : selectedYear
            conflictingRange = selectedRange.flatMap { $0.contains(year: year) ? nil : $0 }
        } else {
            conflictingYear = nil
            conflictingRange = nil
        }
        requestedYear = conflictingYear == nil && conflictingRange == nil ? nil : required.year
        guard requestedType != nil || requestedYear != nil else { return nil }
    }
}

struct SearchEmptyTitleScope: Equatable {
    let query: String
    let generation: Int
    let type: MediaType?
    let year: Int?
    let range: YearRangePreset?
}

struct SearchSavedTitlesScope: Equatable {
    let query: DeviceCatalogQuery
    let generation: Int
}

struct SearchFilterDraft: Sendable, Equatable {
    var sortOption: DiscoverFilters.SortOption = .popularityDesc
    var selectedYear: Int? = nil
    /// Set only when the caller is intentionally carrying a quick-range preset.
    /// A year chosen in the filter sheet is exact and must leave this nil.
    var selectedYearRangePreset: YearRangePreset? = nil
    var selectedLanguages: Set<String> = ["en-US"]
    var selectedOriginalLanguage: String? = nil
    var selectedGenre: Genre? = nil
    /// Only reaches the provider through `discover`. Text search cannot honor it —
    /// neither provider puts a rating on a search row (`TMDBService` deliberately
    /// leaves `imdbRating` nil, and OMDb search rows omit it) — so the UI must expose
    /// this control only in a discover-backed browse.
    var selectedMinimumRating: Double? = nil
}

enum SearchActiveRefinement: Equatable, Identifiable {
    case genre(Genre)
    case sort(DiscoverFilters.SortOption)
    case titleLanguage(Set<String>)
    case originalLanguage(String)
    case year(Int)
    case yearRange(YearRangePreset)
    case rating(Double)

    var id: String {
        switch self {
        case .genre: "genre"
        case .sort: "sort"
        case .titleLanguage: "titleLanguage"
        case .originalLanguage: "originalLanguage"
        case .year, .yearRange: "year"
        case .rating: "rating"
        }
    }
}

/// Keeps Search's filter promises aligned with the provider that will actually
/// execute them. OMDb can filter by year and sort its hydrated rows by IMDb
/// rating, but it cannot provide exact genre, original-language, or release-date
/// range discovery.
enum SearchFilterCapabilityPolicy {
    static let defaultLanguageCode = "en-US"
    /// Matches OMDb's existing bounded discover hydration: enough parallelism
    /// to avoid a long serial cold load without unbounded API fan-out.
    static let maximumRatingEnrichmentConcurrency = 6

    static func normalizedDraft(
        _ draft: SearchFilterDraft,
        for capabilities: MetadataProviderCapabilities
    ) -> SearchFilterDraft {
        var normalized = draft

        if !capabilities.supportsYearFiltering {
            normalized.selectedYear = nil
            normalized.selectedYearRangePreset = nil
        }
        if !capabilities.supportsOriginalLanguageFiltering {
            normalized.selectedLanguages = [defaultLanguageCode]
            normalized.selectedOriginalLanguage = nil
        }
        if !capabilities.supportsGenreFiltering {
            normalized.selectedGenre = nil
        }
        // A minimum rating is only ever executed by `discover`. A provider with no
        // discovery endpoint would silently drop it, so clear it rather than promise it.
        if capabilities.discoverySemantics == .unavailable {
            normalized.selectedMinimumRating = nil
        }
        if !allowsSortOption(normalized.sortOption, capabilities: capabilities) {
            normalized.sortOption = .popularityDesc
        }

        return normalized
    }

    static func allowsSortOption(
        _ option: DiscoverFilters.SortOption,
        capabilities: MetadataProviderCapabilities
    ) -> Bool {
        switch option {
        case .releaseDateDesc, .releaseDateAsc:
            return capabilities.supportsReleaseDateRangeFiltering
        case .ratingDesc, .ratingAsc,
             .popularityDesc, .popularityAsc, .titleAsc:
            // IMDb-backed rating ordering remains a valid OMDb operation.
            return true
        }
    }

    static func displayedSortOptions(
        from options: [DiscoverFilters.SortOption],
        capabilities: MetadataProviderCapabilities
    ) -> [DiscoverFilters.SortOption] {
        options.filter { allowsSortOption($0, capabilities: capabilities) }
    }

    static func requiresIMDbRatingEnrichment(
        for option: DiscoverFilters.SortOption
    ) -> Bool {
        option == .ratingDesc || option == .ratingAsc
    }

    static func supports(
        moodCard: ExploreMoodCard,
        capabilities: MetadataProviderCapabilities
    ) -> Bool {
        moodCard.isSpecialCard
            ? capabilities.supportsReleaseDateRangeFiltering
            : capabilities.supportsGenreFiltering
    }

    static func availableMoodCards(
        from cards: [ExploreMoodCard],
        capabilities: MetadataProviderCapabilities
    ) -> [ExploreMoodCard] {
        cards.filter { supports(moodCard: $0, capabilities: capabilities) }
    }
}

/// Raised when a rating-sorted page could not obtain a single rating.
///
/// Distinct from a generic search failure: the catalog page itself loaded fine, so the honest
/// message is that the *ordering* is unavailable rather than that the search broke.
enum SearchRatingEnrichmentError: LocalizedError, Equatable {
    case ratingsUnavailable(reason: String)

    var errorDescription: String? {
        switch self {
        case .ratingsUnavailable(let reason):
            return "Ratings are unavailable right now, so this search can't be sorted by rating. \(reason)"
        }
    }
}

@Observable
@MainActor
final class SearchViewModel {
    private static let logger = Logger(subsystem: "com.vpstudio", category: "search-view-model")
    /// The most recently committed text query backing active/paginated search results.
    /// Raw typing lives in `queryDraft` so the Search field can change without constantly
    /// mutating the committed search state used by load-more and reload paths.
    var query = "" {
        didSet {
            guard queryDraft != query else { return }
            queryDraft = query
        }
    }

    /// Raw text currently shown in the Search field. This can change freely while the user
    /// types, but it is only committed back into `query` when an actual search executes.
    var queryDraft = "" {
        didSet {
            guard !isHandlingEmptyQueryDraft else { return }
            let hadCommittedQuery = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let hadSubmittedQuery = !submittedQuery.isEmpty || hasAttemptedTextSearch
            let isLeavingTextResults = hadCommittedQuery || hadSubmittedQuery
            let trimmed = queryDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed != submittedQuery {
                cancelSpellingCheck()
                titleSearchFilterConflict = nil
            }
            let nextHasQueryText = !trimmed.isEmpty

            if hasQueryText != nextHasQueryText {
                hasQueryText = nextHasQueryText
            }

            let nextHasAttemptedTextSearch = !submittedQuery.isEmpty && trimmed == submittedQuery
            if hasAttemptedTextSearch != nextHasAttemptedTextSearch {
                hasAttemptedTextSearch = nextHasAttemptedTextSearch

                if !nextHasAttemptedTextSearch, paginationError == nil {
                    error = nil
                }
            }

            if !nextHasQueryText, submittedQuery != "" {
                submittedQuery = ""
            }

            if !nextHasQueryText {
                // An erased draft isn't a new browse. Keep the current
                // cards, cursor, and any page the viewer already requested.
                guard isLeavingTextResults else {
                    retireErasedPhrase()
                    debounceTask?.cancel()
                    debounceTask = nil
                    debouncedSearchGeneration += 1
                    refreshExplorePhaseIfNeeded()
                    return
                }

                let selectedGenreContext = selectedGenre
                let specialMoodContext = activeMoodCard?.isSpecialCard == true ? activeMoodCard : nil

                isHandlingEmptyQueryDraft = true
                defer { isHandlingEmptyQueryDraft = false }

                cancelInFlightWork()
                leftDuringPhrase = false
                searchGeneration += 1
                isSearchPaginationContext = false
                matchedTitleQuery = nil
                matchedTitleSearchRoute = nil
                replaceResults([])
                error = nil
                currentPage = 1
                totalPages = 1
                totalResults = 0
                isLoadingMore = false
                lastPaginationTime = nil
                if !query.isEmpty { query = "" }

                if let selectedGenreContext {
                    browseGenre(selectedGenreContext)
                    return
                }

                if let specialMoodContext {
                    loadMoodCard(specialMoodContext)
                    return
                }
            }

            refreshExplorePhaseIfNeeded()
        }
    }
    var results: [MediaPreview] = [] {
        didSet {
            resultsRevision &+= 1
            comparisonOffsets = nil
            if let sample = searchViewportSettlement, sample.takeover != nil {
                // A page can land between the first drag after returning and
                // the next visible row. Keep the gesture, not the old grid's
                // coordinates. The old IDs are a comparison, never demand.
                searchViewportSettlement?.takeover = ViewportTakeover(
                    resultsRevision: resultsRevision, initialOffset: nil,
                    initialVisibleIDs: sample.visibleIDs ?? [])
            }
            if shouldRebuildResultIDCache {
                resultIDCache = Set(results.map(\.id))
                resultPositions = Self.indexedResultPositions(results)
            } else {
                shouldRebuildResultIDCache = true
            }
            refreshExplorePhaseIfNeeded()
        }
    }
    var isSearching = false {
        didSet { refreshExplorePhaseIfNeeded() }
    }
    var error: AppError? {
        didSet { refreshExplorePhaseIfNeeded() }
    }
    private(set) var titleSearchCoverageIssue: MetadataTitleSearchCoverageIssue?
    private(set) var spellingSuggestion: String?
    private(set) var hasProvisionalTitleResults = false
    var selectedType: MediaType? = nil
    var currentPage = 1
    var totalPages = 1
    /// Provider-reported candidate count, before local filters and deduplication.
    var totalResults = 0
    var titleCountIsPartial: Bool {
        isSearching || error != nil || titleSearchCoverageIssue != nil || currentPage < totalPages
    }
    private(set) var catalogNeedsReload = false
    var hasMore: Bool { !catalogNeedsReload && currentPage < totalPages && currentPage < Self.maxPageLimit }
    var failedPage: SearchPageFailure? {
        guard hasMore, let paginationFailure, paginationFailure.generation == searchGeneration else { return nil }
        return paginationFailure.presentation
    }
    var paginationError: AppError? { failedPage?.error }
    var needsExplicitPageContinuation: Bool {
        hasMore && paginationGapGeneration == searchGeneration
    }
    /// Tracks whether the current pagination path should favor text search.
    /// This is used when a genre is selected but an explicit text search was
    /// executed; while this flag is true, loadMore() should stay in search mode.
    private var isSearchPaginationContext = false

    // MARK: - Genre Filtering

    var genres: [Genre] = []
    var selectedGenre: Genre? {
        didSet {
            selectedGenreType = selectedGenre == nil ? nil : (selectedType ?? .movie)
            unavailableReleaseGenre = nil
            refreshExplorePhaseIfNeeded()
            guard !isApplyingSelectedGenreState, selectedGenre != oldValue else { return }
            handleExternalSelectedGenreChange()
        }
    }
    @ObservationIgnored private var selectedGenreType: MediaType?
    private(set) var unavailableReleaseGenre: Genre?
    private var isApplyingSelectedGenreState = false
    private var genreCacheByType: [MediaType: [Genre]] = [:]
    private var genreLoadTask: Task<Void, Never>?
    private var genreLoadTaskType: MediaType?
    private var genreLoadGeneration = 0

    // MARK: - Sort & Filter

    var sortOption: DiscoverFilters.SortOption = .popularityDesc
    var yearFilter: Int?
    var yearRangePreset: YearRangePreset?
    var languageFilters: Set<String> = ["en-US"]
    private var browseOriginalLanguage: String?
    private static let defaultLanguageCode = SearchFilterCapabilityPolicy.defaultLanguageCode

    /// Primary language sent to the API. When multiple languages are selected,
    /// this returns the first known non-default choice so the search path remains
    /// deterministic.
    var primaryLanguage: String? {
        if hasDeclaredMetadataCapabilities,
           !metadataCapabilities.supportsOriginalLanguageFiltering {
            return nil
        }
        return preferredLanguageCode(in: languageFilters)
    }

    /// Discover's original-language restriction is independent of the locale
    /// used to display titles. Text searches never inherit this restriction.
    var originalLanguageCode: String? {
        if hasDeclaredMetadataCapabilities,
           !metadataCapabilities.supportsOriginalLanguageFiltering {
            return nil
        }
        return browseOriginalLanguage
    }

    /// The number of currently active non-default filters.
    var activeFilterCount: Int {
        var count = 0
        if sortOption != .popularityDesc { count += 1 }
        if yearFilter != nil || yearRangePreset != nil { count += 1 }
        if hasExplicitLanguageSelection { count += 1 }
        if visibleOriginalLanguage != nil { count += 1 }
        if selectedGenre != nil { count += 1 }
        if minimumRating != nil { count += 1 }
        return count
    }

    /// Whether any non-default filters are active.
    var hasActiveFilters: Bool { activeFilterCount > 0 }

    /// The mood card that is currently driving results (nil for text search or genre selection).
    private(set) var activeMoodCard: ExploreMoodCard? {
        didSet { refreshExplorePhaseIfNeeded() }
    }

    var currentFilterDraft: SearchFilterDraft {
        SearchFilterDraft(
            sortOption: sortOption,
            selectedYear: yearFilter,
            selectedYearRangePreset: yearRangePreset,
            selectedLanguages: languageFilters,
            selectedOriginalLanguage: browseOriginalLanguage,
            selectedGenre: selectedGenre,
            selectedMinimumRating: minimumRating
        )
    }

    private var defaultRefinementSort: DiscoverFilters.SortOption {
        isShowingTitleSearch || hasQueryText ? .popularityDesc : Self.defaultMoodSort(activeMoodCard)
    }

    var visibleRefinements: [SearchActiveRefinement] {
        let draft = SearchFilterCapabilityPolicy.normalizedDraft(currentFilterDraft, for: metadataCapabilities)
        let canEditBrowse = !isShowingTitleSearch && !hasQueryText
        var refinements: [SearchActiveRefinement] = []
        if canEditBrowse, let genre = draft.selectedGenre { refinements.append(.genre(genre)) }
        if draft.sortOption != defaultRefinementSort { refinements.append(.sort(draft.sortOption)) }
        let languages = SearchLanguageOption.normalizeSelection(from: draft.selectedLanguages)
        if languages != [SearchFilterCapabilityPolicy.defaultLanguageCode] { refinements.append(.titleLanguage(languages)) }
        if canEditBrowse, let code = visibleOriginalLanguage { refinements.append(.originalLanguage(code)) }
        if let range = draft.selectedYearRangePreset { refinements.append(.yearRange(range)) }
        else if let year = draft.selectedYear { refinements.append(.year(year)) }
        if canEditBrowse, draft.selectedGenre != nil || activeMoodCard != nil,
           let rating = draft.selectedMinimumRating, rating.isFinite {
            refinements.append(.rating(rating))
        }
        return refinements
    }

    func removeRefinement(_ refinement: SearchActiveRefinement, generation: Int) {
        // A retired strip must not clear a newly entered feed or a changed value.
        guard generation == searchGeneration, !catalogNeedsReload, visibleRefinements.contains(refinement) else { return }
        var draft = currentFilterDraft
        switch refinement {
        case .genre: draft.selectedGenre = nil
        case .sort: draft.sortOption = defaultRefinementSort
        case .titleLanguage: draft.selectedLanguages = [SearchFilterCapabilityPolicy.defaultLanguageCode]
        case .originalLanguage: draft.selectedOriginalLanguage = nil
        case .year, .yearRange:
            draft.selectedYear = nil
            draft.selectedYearRangePreset = nil
        case .rating: draft.selectedMinimumRating = nil
        }
        applyFilterDraft(draft)
    }

    /// Minimum rating for discover-backed browsing. Text search ignores it — see the
    /// note on `SearchFilterDraft.selectedMinimumRating` — so the filter sheet only
    /// offers this control once a browse context exists.
    var minimumRating: Double?

    var visibleOriginalLanguage: String? {
        guard queryDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              selectedGenre != nil || activeMoodCard != nil else { return nil }
        return originalLanguageCode
    }

    // MARK: - AI Recommendations

    var aiRecommendations: [AIMovieRecommendation] = [] {
        didSet { refreshExplorePhaseIfNeeded() }
    }
    var isLoadingAI = false {
        didSet { refreshExplorePhaseIfNeeded() }
    }
    var aiError: String? {
        didSet { refreshExplorePhaseIfNeeded() }
    }
    /// What Try Again asks for once more.
    private enum AIRequest {
        case curated(mood: String?)
        case phrase(String)
        case personalized
    }
    @ObservationIgnored private var lastAIRequest: AIRequest?
    /// The view went away while these were running.
    @ObservationIgnored private var leftDuringCatalogRequest = false
    @ObservationIgnored private var leftDuringPhrase = false
    /// Every title search and browse clears the AI answer first, so one that is here was asked for after them. A search
    /// that was still running may fail later: the footer says so.
    var showsOnlyAI: Bool {
        results.isEmpty && !isSearching && (isLoadingAI || !aiRecommendations.isEmpty || aiError != nil)
    }

    // MARK: - Recent Searches

    var recentSearches: [String] = [] {
        didSet { recentSearchMutationGeneration &+= 1 }
    }
    private(set) var recentSearchHistoryAccess: RecentSearchHistoryAccess = .checking
    private(set) var recentSearchSaveFailed = false

    // MARK: - Query UI State

    /// Low-churn signal used by the outer Search shell so raw keystrokes do not
    /// invalidate the full Explore layout on every character.
    private(set) var hasQueryText = false

    /// The most recently submitted non-empty text query. Empty-state copy and
    /// other shell chrome can depend on this instead of observing live typing.
    private(set) var submittedQuery = ""
    private(set) var matchedTitleQuery: String?
    private(set) var titleSearchFilterConflict: SearchTitleFilterConflict?
    private struct TitleSearchRoute: Equatable {
        let source: MetadataTitleSearchSource?
        var mixed: MetadataMixedTitleContinuation?
        let continuesMatchingTitle: Bool
    }

    @ObservationIgnored private var matchedTitleSearchRoute: TitleSearchRoute?
    private struct ConfirmedTitleFirstPage: Equatable {
        let query: String
        let route: TitleSearchRoute
        let rows: [MediaPreview]
        let totalPages: Int
        let totalResults: Int
    }
    @ObservationIgnored private var confirmedTitleFirstPage: ConfirmedTitleFirstPage?
    private(set) var exactTitleSpotlight: MediaPreview?
    private(set) var exactTitleMatches: [MediaPreview] = []
    private var expandedComparisonGeneration: Int?
    private var lastOpenedMatch: (generation: Int, id: MediaPreview.ID)?

    struct LateGuideShortcut: Equatable {
        let itemID: MediaPreview.ID
        let query: String
        let generation: Int
        let label: String
        let title: String
    }

    /// Late pages keep their grid position. Surface a unique guide match
    /// without inserting another hero above the saved scroll anchor.
    var lateGuideShortcut: LateGuideShortcut? {
        guard exactTitleMatches.count == 1, let item = exactTitleMatches.first, item.type == .series,
              ownsDeliveredTitleScope(query: submittedQuery, generation: searchGeneration),
              displayedTitleSpotlight == nil,
              let guide = TitleSearchQueryPolicy.intent(for: submittedQuery).guideLabel else { return nil }
        return .init(itemID: item.id, query: submittedQuery, generation: searchGeneration, label: "Open \(guide)", title: item.title)
    }

    func lateGuideDestination(for shortcut: LateGuideShortcut) -> MediaPreview? {
        guard lateGuideShortcut == shortcut, let item = exactTitleMatches.first else { return nil }
        if TitleSearchQueryPolicy.intent(for: shortcut.query).episode != nil {
            return episodeGuideDestination(for: item, committedQuery: shortcut.query,
                                           generation: shortcut.generation, entry: .resultCard)
        }
        return seasonGuideDestination(for: item, committedQuery: shortcut.query, generation: shortcut.generation)
    }

    var comparableExactTitles: [MediaPreview] {
        guard isShowingTitleSearch, matchedTitleQuery != nil, !catalogNeedsReload,
              !hasProvisionalTitleResults, exactTitleMatches.count > 1 else { return [] }
        return exactTitleMatches
    }

    // A tab change replaces SearchView, not the delivered pages. Keep only
    // the comparison for those pages, never a persistent viewing record.
    var isTitleComparisonExpanded: Bool {
        expandedComparisonGeneration == searchGeneration && !comparableExactTitles.isEmpty
    }

    func setTitleComparisonExpanded(_ expanded: Bool, query: String, generation: Int) {
        guard ownsTitleComparison(query: query, generation: generation) else { return }
        expandedComparisonGeneration = expanded ? generation : nil
    }

    var lastOpenedMatchID: MediaPreview.ID? {
        guard let lastOpenedMatch, lastOpenedMatch.generation == searchGeneration,
              comparableExactTitles.contains(where: { $0.id == lastOpenedMatch.id }) else { return nil }
        return lastOpenedMatch.id
    }

    func rememberOpenedMatch(_ destination: MediaPreview) {
        guard ownsTitleComparison(query: submittedQuery, generation: searchGeneration),
              exactTitleMatches.contains(where: {
                  $0.id == destination.id && $0.type == destination.type
                      && $0.title == destination.title && $0.year == destination.year
              }) else { return }
        lastOpenedMatch = (searchGeneration, destination.id)
    }

    /// Delivered rows stay visible during debounce, but their exact-match
    /// actions must not navigate on behalf of the new draft.
    private func ownsDeliveredTitleScope(query: String, generation: Int) -> Bool {
        isShowingTitleSearch && matchedTitleQuery != nil && !catalogNeedsReload && !hasProvisionalTitleResults
            && generation == searchGeneration && submittedQuery == query
            && queryDraft.trimmingCharacters(in: .whitespacesAndNewlines) == query
            && deliveredTextSearch == TextSearchScope(query: query, type: selectedType, year: yearFilter,
                range: yearRangePreset, language: primaryLanguage, sort: sortOption)
    }

    func quickTitleDestination(_ item: MediaPreview, query: String, generation: Int) -> MediaPreview? {
        guard ownsDeliveredTitleScope(query: query, generation: generation),
              exactTitleMatches.count == 1, exactTitleMatches.first?.id == item.id,
              displayedTitleSpotlight?.id == item.id,
              TitleSearchQueryPolicy.intent(for: query).guideLabel == nil else { return nil }
        return titleResultDestination(for: item, committedQuery: query)
    }

    func ownsTitleComparison(query: String, generation: Int) -> Bool {
        ownsDeliveredTitleScope(query: query, generation: generation) && !comparableExactTitles.isEmpty
    }

    func canOpenComparedTitle(_ title: MediaPreview, query: String, generation: Int) -> Bool {
        guard ownsTitleComparison(query: query, generation: generation),
              exactTitleMatches.contains(where: { $0.id == title.id }) else { return false }
        return titleResultDestination(for: title, committedQuery: query) != nil
    }

    /// A typed title can temporarily replace a saved browse lane. Its results
    /// still belong to the text feed, not to that lane's genre or mood.
    var isShowingTitleSearch: Bool { isSearchPaginationContext && !submittedQuery.isEmpty }

    private var hasExhaustedEmptyTitleFeed: Bool {
        explorePhase == .empty && isShowingTitleSearch && hasAttemptedTextSearch
            && results.isEmpty && !isLoadingMore && !titleCountIsPartial && !catalogNeedsReload
            && titleSearchFilterConflict == nil && matchedTitleQuery != nil
            && deliveredTextSearch == TextSearchScope(query: submittedQuery, type: selectedType,
                year: yearFilter, range: yearRangePreset, language: primaryLanguage, sort: sortOption)
    }

    var emptyTitleScope: SearchEmptyTitleScope? {
        guard hasExhaustedEmptyTitleFeed else { return nil }
        let required = TitleSearchQueryPolicy.requiredFilters(for: TitleSearchQueryPolicy.intent(for: submittedQuery))
        let type = required.type == nil ? selectedType : nil
        let year = required.year == nil ? yearFilter : nil
        let range = required.year == nil ? yearRangePreset : nil
        guard type != nil || year != nil || range != nil else { return nil }
        return .init(query: submittedQuery, generation: searchGeneration, type: type, year: year, range: range)
    }

    var emptySavedTitlesScope: SearchSavedTitlesScope? {
        guard hasExhaustedEmptyTitleFeed,
              queryDraft.trimmingCharacters(in: .whitespacesAndNewlines) == submittedQuery else { return nil }
        let intent = TitleSearchQueryPolicy.intent(for: submittedQuery)
        let text = intent.tmdbLink == nil ? submittedQuery : TitleSearchQueryPolicy.recentSearchText(for: submittedQuery)
        guard let text, text.count <= DeviceCatalogSearch.maximumQueryLength else { return nil }
        let query = DeviceCatalogQuery(text: text, type: intent.searchType(respecting: selectedType))
        return .init(query: query, generation: searchGeneration)
    }

    func deviceCatalogQuery(for scope: SearchSavedTitlesScope) -> DeviceCatalogQuery? {
        emptySavedTitlesScope == scope ? scope.query : nil
    }

    func titleResultDestination(for result: MediaPreview, committedQuery: String) -> MediaPreview? {
        // The button owns the query it was rendered for, even when the same
        // show also appears under a subsequently submitted episode request.
        guard isShowingTitleSearch, submittedQuery == committedQuery,
              deliveredTextSearch?.query == committedQuery,
              let live = results.first(where: { $0.id == result.id }) else { return nil }
        // Artwork can arrive after the button was rendered. Other metadata
        // and episode changes must still invalidate that old action.
        var previouslyRendered = live
        previouslyRendered.posterPath = result.posterPath
        previouslyRendered.backdropPath = result.backdropPath
        guard previouslyRendered == result else { return nil }
        return TitleSearchQueryPolicy.episodeDestination(for: live, query: committedQuery) ?? live
    }

    enum EpisodeGuideEntry {
        case spotlight, resultCard
    }

    func episodeGuideDestination(for result: MediaPreview, committedQuery: String, generation: Int,
                                 entry: EpisodeGuideEntry = .spotlight) -> MediaPreview? {
        guard ownsDeliveredTitleScope(query: committedQuery, generation: generation),
              entry == .resultCard || displayedTitleSpotlight?.id == result.id,
              let exact = SearchExactEpisodeTarget(item: result, committedQuery: committedQuery),
              let destination = titleResultDestination(for: result, committedQuery: committedQuery),
              destination.id == exact.seriesID, destination.seasonNumber == exact.coordinate.season,
              destination.episodeNumber == exact.coordinate.episode else { return nil }
        // Never let the episode-specific action fall through to a title-only
        // result. The guide itself verifies whether this episode is available.
        return destination
    }

    func seasonGuideDestination(for result: MediaPreview, committedQuery: String, generation: Int) -> MediaPreview? {
        guard ownsDeliveredTitleScope(query: committedQuery, generation: generation),
              let live = titleResultDestination(for: result, committedQuery: committedQuery) else { return nil }
        return TitleSearchQueryPolicy.seasonDestination(for: live, query: committedQuery)
    }

    var emptyStateQuery: String {
        let trimmedSubmittedQuery = submittedQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if isShowingTitleSearch {
            return trimmedSubmittedQuery
        }

        if let selectedGenre {
            return selectedGenre.name
        }

        if let activeMoodCard {
            return activeMoodCard.title
        }

        return ""
    }

    // MARK: - Scroll Control

    /// Incremented each time the view should scroll back to the top (e.g. new search).
    @ObservationIgnored var visibleResultID: String?
    @ObservationIgnored private(set) var searchViewportBookmark: SearchViewportBookmark?
    @ObservationIgnored private var searchViewportOwner: UUID?
    @ObservationIgnored private var searchViewportSpotlightID: String?
    @ObservationIgnored private var searchViewportComparedIDs: Set<MediaPreview.ID> = []
    @ObservationIgnored private var searchViewportVisibleIDs: Set<String> = []
    @ObservationIgnored private var searchViewportAnchorSample: [String] = []
    @ObservationIgnored private var searchViewportAllowsPaging = false
    // A sorted page can add titles above this viewport and leave its tail
    // unchanged. A player round trip replaces its owner, not that demand.
    @ObservationIgnored private var servedPageViewport: (generation: Int, ids: Set<String>)?
    @ObservationIgnored private var inFlightPageViewportDemand: (owner: UUID, movedByViewer: Bool)?
    @ObservationIgnored private var searchViewportSettlement: ViewportSettlement?
    @ObservationIgnored private var searchViewportSettlementTask: Task<Void, Never>?

    #if DEBUG && targetEnvironment(simulator)
    var searchViewportOwnerForQA: UUID? { searchViewportOwner }
    #endif

    private struct ViewportSettlement {
        let owner: UUID
        let layout: SearchViewportLayout
        let delay: Duration
        let restoringResultID: String?
        let resultsRevision: UInt64
        let onPositionSettled: (@MainActor (CGFloat) -> Void)?
        var offset: CGFloat?
        var visibleID: String?
        var visibleIDs: Set<String>?
        var geometryRevision: UInt64?
        var visibilityRevision: UInt64?
        var isTracking = false
        var takeover: ViewportTakeover?
    }

    private struct ViewportTakeover {
        let resultsRevision: UInt64
        var initialOffset: CGFloat?
        let initialVisibleIDs: Set<String>
        var hasNewVisibleRows = false

        func moved(to offset: CGFloat, in revision: UInt64) -> Bool {
            guard resultsRevision == revision, let initialOffset else { return false }
            return abs(offset - initialOffset) > 2
        }
    }

    var scrollToTopTrigger: Int = 0 {
        didSet {
            cancelSearchViewportSettlement()
            visibleResultID = nil
            searchViewportBookmark = nil
            searchViewportOwner = nil
            searchViewportSpotlightID = nil
            searchViewportComparedIDs = []
            searchViewportAllowsPaging = false
            servedPageViewport = nil
            resetSearchViewportDemand()
        }
    }

    func attachSearchViewport(owner: UUID, layout: SearchViewportLayout,
                              allowsAutomaticPaging: Bool = true) -> SearchViewportTarget {
        cancelSearchViewportSettlement()
        searchViewportOwner = owner
        searchViewportSpotlightID = layout.spotlightID
        searchViewportComparedIDs = layout.comparedIDs
        searchViewportAllowsPaging = allowsAutomaticPaging
        resetSearchViewportDemand()
        return searchViewportBookmark?.target(in: layout) { id in
            // A result promoted to the separate banner isn't a target inside
            // the grid. Sending that ID to ScrollPosition is a no-op.
            id != layout.spotlightID && !layout.comparedIDs.contains(id) && resultIDCache.contains(id)
        } ?? .start
    }

    func detachSearchViewport(owner: UUID) {
        guard searchViewportOwner == owner else { return }
        cancelSearchViewportSettlement()
        searchViewportOwner = nil
        searchViewportSpotlightID = nil
        searchViewportComparedIDs = []
        searchViewportAllowsPaging = false
        resetSearchViewportDemand()
    }

    func ownsSearchViewport(_ owner: UUID) -> Bool { searchViewportOwner == owner }

    func setSearchViewportPagingAllowed(_ allowed: Bool, owner: UUID) {
        guard searchViewportOwner == owner, searchViewportAllowsPaging != allowed else { return }
        searchViewportAllowsPaging = allowed
        if !allowed {
            inFlightPageViewportDemand = nil
            if case .viewport? = paginationRetryDemand { cancelPaginationRetry() }
        } else if searchViewportSettlement == nil, !isLoadingMore {
            // Dismissing a sheet doesn't necessarily produce a new visibility
            // callback. Recheck the existing tail without resetting the view.
            loadMore(demand: .viewport(owner))
        }
    }

    private func resetSearchViewportDemand() {
        searchViewportVisibleIDs = []
        searchViewportAnchorSample = []
        inFlightPageViewportDemand = nil
    }

    func rememberSearchViewport(offset: CGFloat, layout: SearchViewportLayout, owner: UUID, visibleID: String?,
                                isUserScrolling: Bool = false, publication: UInt64? = nil) {
        guard publication == nil || publication == resultsRevision,
              searchViewportOwner == owner, offset.isFinite, offset >= 0 else { return }
        if searchViewportSettlement != nil {
            guard searchViewportSettlement?.layout == layout else { return }
            searchViewportSettlement?.offset = offset
            searchViewportSettlement?.visibleID = visibleID
            searchViewportSettlement?.geometryRevision = resultsRevision
            // Once the viewer takes over, their newer scroll positions are
            // authoritative even before the gesture has finished.
            guard let takeover = searchViewportSettlement?.takeover else { return }
            if takeover.initialOffset == nil {
                searchViewportSettlement?.takeover?.initialOffset = offset
            }
            if finishSearchViewportTakeoverIfMoved(owner: owner) { return }
        }
        let movedByViewer = isUserScrolling && searchViewportBookmark.map { bookmark in
            guard bookmark.gridOrderChanged else { return false }
            // The first point after a ranked insert can be far from the
            // bookmark even when the viewer hasn't moved in the new grid.
            if let takeover = searchViewportSettlement?.takeover {
                return takeover.moved(to: offset, in: resultsRevision)
            }
            return abs(offset - bookmark.offset) > 2
        } == true
        commitSearchViewport(offset: offset, layout: layout, visibleID: visibleID, replacesDisplacedBookmark: movedByViewer)
    }

    @discardableResult
    private func commitSearchViewport(offset: CGFloat, layout: SearchViewportLayout, visibleID: String?,
                                      replacesDisplacedBookmark: Bool) -> Bool {
        // Changing the content height can report geometry at the old point
        // before SwiftUI lays out its new rows. Neither that point nor the
        // passive visible IDs should overwrite the displaced poster.
        guard searchViewportBookmark?.gridOrderChanged != true || replacesDisplacedBookmark else { return false }
        if let visibleID { visibleResultID = visibleID }
        // A geometry callback can move ahead of the visible-cell sample. Only
        // pair the sample with an anchor that was actually in that viewport.
        let neighbors = if let visibleResultID, searchViewportAnchorSample.contains(visibleResultID) {
            searchViewportAnchorSample
        } else {
            [String]()
        }
        searchViewportBookmark = SearchViewportBookmark(offset: offset, layout: layout, visibleID: visibleResultID,
                                                        visibleNeighbors: neighbors)
        return true
    }

    func rememberVisibleSearchResult(_ id: String, owner: UUID, neighbors: [String] = []) {
        guard searchViewportOwner == owner else { return }
        visibleResultID = id
        searchViewportAnchorSample = neighbors
        guard searchViewportBookmark?.gridOrderChanged != true else { return }
        searchViewportBookmark?.visibleID = id
        searchViewportBookmark?.visibleNeighbors = neighbors
    }

    private func noteRankedPageMovedBookmark(to new: [MediaPreview]) {
        guard let bookmark = searchViewportBookmark, !bookmark.gridOrderChanged, bookmark.offset >= 2,
              bookmark.layout.gridOrigin.map({ bookmark.offset >= $0 }) ?? true,
              let anchor = bookmark.visibleID, anchor != bookmark.layout.spotlightID,
              !bookmark.layout.comparedIDs.contains(anchor),
              let index = resultPositions[anchor],
              !new.indices.contains(index) || new[index].id != anchor else { return }
        // Until an identified restore or a real drag establishes a new
        // position, the old absolute point belongs to a different row.
        searchViewportBookmark?.gridOrderChanged = true
    }

    func searchViewportVisibilityChanged(_ ids: [String], owner: UUID, isSettled: Bool = true,
                                         isUserScrolling: Bool = false, publication: UInt64? = nil,
                                         confirmedAnchor: String? = nil) {
        guard publication == nil || publication == resultsRevision, searchViewportOwner == owner else { return }
        let visible = isSettled ? Set(ids.filter {
            $0 != searchViewportSpotlightID && !searchViewportComparedIDs.contains($0) && resultPositions[$0] != nil
        }) : []
        // An empty update is meaningful: a pending request no longer has a
        // visible tail. Do not treat transient restoration geometry as demand.
        if searchViewportSettlement != nil {
            searchViewportSettlement?.visibleIDs = visible
            searchViewportSettlement?.visibilityRevision = resultsRevision
            if let takeover = searchViewportSettlement?.takeover {
                searchViewportSettlement?.takeover?.hasNewVisibleRows =
                    !visible.isEmpty && visible != takeover.initialVisibleIDs
                _ = finishSearchViewportTakeoverIfMoved(owner: owner)
            }
            return
        }
        let visibilityChanged = visible != searchViewportVisibleIDs
        if visibilityChanged {
            searchViewportVisibleIDs = visible
        }
        guard !visible.isEmpty else {
            inFlightPageViewportDemand = nil
            return
        }
        if let served = servedPageViewport, served.ids != visible,
           isUserScrolling || !visible.isSubset(of: served.ids) {
            // A narrower report can contain only already-served posters,
            // particularly after rebuilding the browser. That is not a drag.
            servedPageViewport = nil
        }
        // SwiftUI reports a set of targets, not the visual order. Only sort
        // the visible IDs, and don't resample a stationary set.
        if visibilityChanged || visibleResultID == nil {
            let neighbors = Array(visible.sorted { (resultPositions[$0] ?? .max) < (resultPositions[$1] ?? .max) }.prefix(16))
            if let first = neighbors.first {
                let anchor = confirmedAnchor.flatMap { visible.contains($0) ? $0 : nil } ?? first
                rememberVisibleSearchResult(anchor, owner: owner, neighbors: neighbors)
            }
        }
        guard searchViewportAllowsPaging else { return }
        if isLoadingMore {
            // A sorted page can insert above the viewport without yielding
            // another visibility event. Retain new demand, not a stationary tail.
            if visibilityChanged {
                let moved = isUserScrolling || inFlightPageViewportDemand?.movedByViewer == true
                inFlightPageViewportDemand = visible.contains(where: { shouldTriggerPagination(for: $0) })
                    ? (owner, moved) : nil
            }
            return
        }
        loadMore(demand: .viewport(owner))
    }

    func beginSearchViewportSettlement(owner: UUID, layout: SearchViewportLayout,
                                       delay: Duration = .milliseconds(750),
                                       restoringResultID: String? = nil,
                                       onPositionSettled: (@MainActor (CGFloat) -> Void)? = nil) {
        guard searchViewportOwner == owner else { return }
        cancelSearchViewportSettlement()
        resetSearchViewportDemand()
        searchViewportSettlement = ViewportSettlement(owner: owner, layout: layout, delay: delay,
            restoringResultID: restoringResultID, resultsRevision: resultsRevision, onPositionSettled: onPositionSettled)
        scheduleSearchViewportSettlement(owner: owner, delay: delay)
    }

    private func scheduleSearchViewportSettlement(owner: UUID, delay: Duration) {
        searchViewportSettlementTask = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard !Task.isCancelled else { return }
            self?.finishSearchViewportSettlement(owner: owner)
        }
    }

    func pauseSearchViewportSettlementForTracking(owner: UUID) {
        guard searchViewportOwner == owner, let sample = searchViewportSettlement,
              !sample.isTracking, sample.takeover == nil else { return }
        // A touch can become a tap or a drag. Don't issue a correction,
        // checkpoint the provisional position, or page from it while held.
        searchViewportSettlementTask?.cancel()
        searchViewportSettlementTask = nil
        searchViewportSettlement?.isTracking = true
    }

    func interruptSearchViewportSettlement(owner: UUID) {
        guard searchViewportOwner == owner, let sample = searchViewportSettlement,
              sample.takeover == nil else { return }
        // The gesture supersedes the correction. A new position and visible
        // row set can resume paging while the gesture is still in progress.
        searchViewportSettlementTask?.cancel()
        searchViewportSettlementTask = nil
        searchViewportSettlement?.isTracking = false
        searchViewportSettlement?.takeover = ViewportTakeover(
            resultsRevision: resultsRevision,
            initialOffset: sample.geometryRevision == resultsRevision ? sample.offset : nil,
            initialVisibleIDs: sample.visibilityRevision == resultsRevision ? sample.visibleIDs ?? [] : []
        )
    }

    private func finishSearchViewportTakeoverIfMoved(owner: UUID) -> Bool {
        guard let sample = searchViewportSettlement, let takeover = sample.takeover,
              sample.geometryRevision == resultsRevision, sample.visibilityRevision == resultsRevision,
              takeover.hasNewVisibleRows, let offset = sample.offset,
              takeover.moved(to: offset, in: resultsRevision) else { return false }
        finishSearchViewportSettlement(owner: owner)
        return true
    }

    func finishSearchViewportInteraction(owner: UUID) {
        guard searchViewportOwner == owner, let sample = searchViewportSettlement else { return }
        if sample.takeover != nil {
            // A small nudge over the same cells can still page at the visible tail.
            finishSearchViewportSettlement(owner: owner)
        } else if sample.isTracking {
            searchViewportSettlement?.isTracking = false
            // A tap alone isn't new demand. Resume ordinary settlement with
            // the latest geometry, without replaying the initial restore.
            scheduleSearchViewportSettlement(owner: owner, delay: sample.delay)
        }
    }

    private func cancelSearchViewportSettlement() {
        searchViewportSettlementTask?.cancel()
        searchViewportSettlementTask = nil
        searchViewportSettlement = nil
    }

    private func finishSearchViewportSettlement(owner: UUID) {
        guard searchViewportOwner == owner, let sample = searchViewportSettlement,
              sample.owner == owner, !sample.isTracking else { return }
        searchViewportSettlement = nil
        searchViewportSettlementTask = nil
        // A retained search can publish new rows while SwiftUI is settling
        // a saved point. Don't pin that old point or page from old visible
        // cells, even if their IDs still exist in the latest results.
        let offset = sample.geometryRevision == resultsRevision ? sample.offset : nil
        let visibleID = sample.geometryRevision == resultsRevision ? sample.visibleID : nil
        let visibleIDs = sample.visibilityRevision == resultsRevision ? sample.visibleIDs : nil
        // SwiftUI may report the settled position and visible cells once,
        // entirely inside the restoration window. Publish the last real sample
        // even if the viewer never scrolls again or the offset was clamped.
        let restoredPoster = sample.restoringResultID.flatMap { id -> String? in
            guard offset != nil, sample.takeover == nil, sample.resultsRevision == resultsRevision,
                  visibleID == id, visibleIDs?.contains(id) == true else { return nil }
            return id
        }
        let movedByViewer = offset.map { sample.takeover?.moved(to: $0, in: resultsRevision) == true } ?? false
        if let offset {
            let committed = commitSearchViewport(offset: offset, layout: sample.layout,
                visibleID: restoredPoster ?? visibleIDs?.min(by: { (resultPositions[$0] ?? .max) < (resultPositions[$1] ?? .max) }) ?? visibleID,
                replacesDisplacedBookmark: restoredPoster != nil || movedByViewer)
            if committed && sample.takeover == nil { sample.onPositionSettled?(offset) }
        }
        if let ids = visibleIDs {
            searchViewportVisibilityChanged(Array(ids), owner: owner, isUserScrolling: movedByViewer,
                                            confirmedAnchor: restoredPoster)
        }
    }

    // MARK: - Explore Phase

    /// Stored separately from the high-churn source properties so views that only
    /// care about the lane phase do not observe every results mutation.
    private(set) var explorePhase: ExplorePhase = .idle

    /// Tracks whether the current non-empty text query has actually been submitted.
    /// This prevents the center pane from swapping out of the idle Explore grid on the
    /// very first keystroke before the debounced request even begins.
    private(set) var hasAttemptedTextSearch = false

    private var derivedExplorePhase: ExplorePhase {
        if isSearching { return .searching }
        if showsOnlyAI { return .results }
        if error != nil && results.isEmpty && !(isLoadingMore && paginationError != nil) { return .error }
        let hasSubmittedTextQuery = hasAttemptedTextSearch && !queryDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasResults = !results.isEmpty || !aiRecommendations.isEmpty
        if hasResults || isLoadingAI { return .results }
        if selectedGenre != nil || activeMoodCard != nil { return .empty }
        if hasSubmittedTextQuery || needsExplicitPageContinuation || (isLoadingMore && isShowingTitleSearch) { return .empty }
        return .idle
    }

    /// True when the current results came from a genre-browse discover call
    /// rather than a text search.
    var isGenreBrowsing: Bool { selectedGenre != nil && !isSearchPaginationContext }

    private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var spellingTask: Task<Void, Never>?
    private var loadMoreTask: Task<Void, Never>?
    private var paginationRetryTask: Task<Void, Never>?
    @ObservationIgnored private var paginationRetryDemand: PaginationDemand?
    private enum PaginationDemand {
        case manual
        case viewport(UUID)
    }
    // The displayed feed owns its failed cursor. Editing the draft clears
    // general Search feedback but does not consent to a new page attempt.
    private var paginationFailure: (generation: Int, presentation: SearchPageFailure)?
    private var paginationGapGeneration: Int?
    private var retainedRefreshFailureGeneration: Int?
    @ObservationIgnored private var deliveredTextSearch: TextSearchScope?

    private struct TextSearchScope: Equatable {
        let query: String
        let type: MediaType?
        let year: Int?
        let range: YearRangePreset?
        let language: String?
        let sort: DiscoverFilters.SortOption
    }
    private var debounceTask: Task<Void, Never>?
    private var aiTask: Task<Void, Never>?
    @ObservationIgnored private var recentSearchSaveTask: Task<Void, Never>?
    @ObservationIgnored private var recentSearchMutationGeneration = 0
    @ObservationIgnored private var recentSearchLoadID = 0
    @ObservationIgnored private var recentSearchSaveID = 0
    @ObservationIgnored private var recentSearchAuthority: String?
    private var metadataService: (any MetadataProvider)?
    private(set) var catalogAccess: SearchCatalogAccess = .checking
    /// The start page's starter titles from the catalog's trending titles; nil
    /// until loaded for the current catalog.
    private(set) var catalogStarterTitles: [ExploreStarterTitle]?
    @ObservationIgnored private var starterTitlesLoadID = 0
    /// Whether the start page is on screen: set on appear, cleared on
    /// disappear. Every trending request and the publish check it, so a page
    /// that has gone (a closed window, a dropped search) neither asks the
    /// catalog nor takes a late reply.
    private(set) var isStarterPageVisible = false
    @ObservationIgnored private var starterTitlesTask: Task<Void, Never>?
    @ObservationIgnored private var starterTitlesTaskID = 0
    private(set) var quickJumpRevision = 0
    private var pendingQuickJump: String?
    private(set) var metadataCapabilities: MetadataProviderCapabilities = .conservative
    private let metadataServiceFactory: @Sendable (MetadataProviderConfiguration) -> any MetadataProvider
    private var configuredMetadataConfiguration: MetadataProviderConfiguration?
    @ObservationIgnored private var metadataConfigurationReadID = 0

    /// Monotonically-increasing counter used to discard stale search/loadMore results.
    private(set) var searchGeneration: Int = 0
    @ObservationIgnored private var activeTitleSearchGeneration: Int?

    /// Monotonically-increasing counter used to discard stale AI recommendation results.
    private(set) var aiGeneration: Int = 0

    /// Monotonically-increasing counter used to ensure only the latest debounced
    /// request can execute after its delay window.
    private var debouncedSearchGeneration: Int = 0

    /// True while a loadMore page request is in flight — prevents duplicate pagination requests.
    private(set) var isLoadingMore = false {
        didSet { refreshExplorePhaseIfNeeded() }
    }

    /// Internal guard to prevent nested `queryDraft` updates when synchronizing
    /// `query` from within empty-query handling.
    private var isHandlingEmptyQueryDraft = false

    /// The debounce interval used by `debouncedSearch()`. Configurable for testing.
    let debounceInterval: Duration
    private let debounceSleeper: @Sendable (Duration) async throws -> Void

    /// Minimum interval between successive `loadMore()` calls to prevent rapid-fire pagination
    /// when fast scrolling causes multiple `.onAppear` triggers in quick succession.
    let paginationCooldown: Duration

    /// Maximum number of recent searches persisted and surfaced in the UI.
    private static let maxRecentSearchCount = 20

    /// Hard cap on the maximum page number that can be requested. Prevents unbounded pagination
    /// from consuming excessive memory and network resources.
    static let maxPageLimit = 500

    /// A provider or local filter can leave the first page empty. Check a few
    /// more before showing the empty state, but never drain the catalog automatically.
    private static let initialEmptyPageLookahead = 2
    // Duplicate or filtered pages don't mount new tail cells. Skip a short
    // gap per request without automatically draining a sparse catalog.
    private static let visiblePageBudget = 3

    /// Timestamp of the last successful `loadMore()` initiation, used with `paginationCooldown`.
    private var lastPaginationTime: ContinuousClock.Instant? {
        didSet {
            if lastPaginationTime == nil { cancelPaginationRetry() }
        }
    }

    /// Cached alongside `results` so paginated appends can deduplicate without rebuilding
    /// an ID set from the full grid on every new page.
    private var resultIDCache: Set<String> = []
    @ObservationIgnored private var resultPositions: [String: Int] = [:]
    @ObservationIgnored private var comparisonOffsets: (ids: Set<MediaPreview.ID>, offsets: SearchGridRows.Offsets)?
    private var shouldRebuildResultIDCache = true
    @ObservationIgnored private(set) var resultsRevision: UInt64 = 0
    @ObservationIgnored private var confirmedResultOrder: (revision: UInt64, sort: DiscoverFilters.SortOption)?

    typealias PageOrdering = @Sendable (_ page: [MediaPreview], _ existing: [MediaPreview],
                                        _ sort: DiscoverFilters.SortOption, _ existingIsOrdered: Bool) async throws -> [MediaPreview]
    private let pageOrdering: PageOrdering
    typealias PageArtworkEnrichment = @Sendable (_ existing: [MediaPreview], _ duplicates: [MediaPreview],
                                                  _ aliases: [SearchResultMergePolicy.PageArtworkAlias]) async throws
        -> SearchResultMergePolicy.PageArtworkPatch?
    private let pageArtworkEnrichment: PageArtworkEnrichment
    typealias DeferredCreditAssembly = @Sendable (_ credits: [MediaPreview], _ retained: [MediaPreview],
                                                  _ displayedIDs: Set<MediaPreview.ID>,
                                                  _ aliases: [MediaPreview.ID: MediaPreview.ID]) async throws
        -> SearchResultMergePolicy.DeferredCreditMerge?
    private let deferredCreditAssembly: DeferredCreditAssembly

    private var hasExplicitLanguageSelection: Bool {
        !languageFilters.isEmpty && languageFilters != [Self.defaultLanguageCode]
    }

    /// Protocol-extension defaults are conservative so older injected test
    /// providers need not claim capabilities they never modelled. A production
    /// provider is authoritative once it publishes a non-conservative profile.
    private var hasDeclaredMetadataCapabilities: Bool {
        metadataCapabilities != .conservative
    }

    var supportsPersonCreditSearch: Bool {
        metadataService?.supportsPersonCreditSearch == true
    }

    init(
        metadataService: (any MetadataProvider)? = nil,
        metadataServiceFactory: (@Sendable (String) -> any MetadataProvider)? = nil,
        metadataConfigurationServiceFactory: (@Sendable (MetadataProviderConfiguration) -> any MetadataProvider)? = nil,
        debounceInterval: Duration = .milliseconds(300),
        debounceSleeper: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        paginationCooldown: Duration = .milliseconds(500),
        pageOrdering: @escaping PageOrdering = MetadataSearchResultSortPolicy.orderPage,
        pageArtworkEnrichment: @escaping PageArtworkEnrichment = SearchResultMergePolicy.fillingPageArtwork,
        deferredCreditAssembly: @escaping DeferredCreditAssembly = SearchResultMergePolicy.preparingDeferredCredits
    ) {
        self.metadataService = metadataService
        self.catalogAccess = metadataService == nil ? .checking : .ready
        self.metadataCapabilities = metadataService?.capabilities ?? .conservative
        if let metadataConfigurationServiceFactory {
            self.metadataServiceFactory = metadataConfigurationServiceFactory
        } else if let metadataServiceFactory {
            // Explicitly injected factories remain unwrapped so tests and
            // previews can observe every request deterministically.
            self.metadataServiceFactory = { configuration in
                metadataServiceFactory(configuration.omdbApiKey ?? "")
            }
        } else {
            self.metadataServiceFactory = { configuration in
                if let access = configuration.yawfCatalog { return YAWFCatalogProvider(access: access) }
                return CachingMetadataProvider(
                    wrapping: MetadataProviderFactory.make(configuration: configuration),
                    configuration: configuration
                )
            }
        }
        self.debounceInterval = debounceInterval
        self.debounceSleeper = debounceSleeper
        self.paginationCooldown = paginationCooldown
        self.pageOrdering = pageOrdering
        self.pageArtworkEnrichment = pageArtworkEnrichment
        self.deferredCreditAssembly = deferredCreditAssembly
        refreshExplorePhaseIfNeeded()
    }

    private func refreshExplorePhaseIfNeeded() {
        let nextPhase = derivedExplorePhase
        guard explorePhase != nextPhase else { return }
        explorePhase = nextPhase
    }

    /// Episode enrichment is not search demand. Read only the current exact
    /// episode, and never mutate its result row, cursor, or scroll identity.
    func loadExactEpisode(_ target: SearchExactEpisodeTarget, database: DatabaseManager,
                          budget: Duration = .seconds(6),
                          isCurrent: @MainActor () -> Bool) async -> SearchExactEpisodeRead? {
        let configuration = configuredMetadataConfiguration
        func ownsRead() -> Bool {
            !Task.isCancelled && !catalogNeedsReload && configuredMetadataConfiguration == configuration && isCurrent()
        }
        guard ownsRead() else { return nil }
        let deadline = ContinuousClock.now + max(.zero, budget)
        let usesServerCatalog = isUsingYAWFCatalog
        var local: SearchExactEpisodeMetadata?
        // Server catalog reads must use the current viewer, not device data
        // left by a different account or catalog.
        if !usesServerCatalog {
            let cached = await optionalCatalogLookup(budget: min(.seconds(1), ContinuousClock.now.duration(to: deadline))) {
                try? await database.cachedEpisodeForSearch(mediaID: target.seriesID, coordinate: target.coordinate)
            }
            guard ownsRead() else { return nil }
            local = cached.map(SearchExactEpisodeMetadata.init(episode:))
            if let local, local.still != nil { return .found(local) }
        }
        guard let service = metadataService else { return local.map(SearchExactEpisodeRead.found) ?? .unavailable }
        var verified = local
        var numericReadUnavailable = false
        if let tmdbID = target.tmdbID, usesServerCatalog || service.capabilities.acceptsLegacyNumericIdentifiers {
            let canCheckSeriesID = !usesServerCatalog && !target.catalogIDIsNumeric
            let now = ContinuousClock.now
            // Only a cross-reference is optional. Leave at least half of
            // the remaining budget for the selected series’ own catalog.
            let numericDeadline = canCheckSeriesID
                ? now + min(.seconds(2), max(.zero, now.duration(to: deadline)) / 2)
                : deadline
            let numericMiss: SearchExactEpisodeRead
            do {
                let rows = try await Self.exactEpisodeRows(before: numericDeadline) {
                    try await service.getEpisodes(tmdbId: tmdbID, season: target.coordinate.season)
                }
                guard ownsRead() else { return nil }
                if let exact = target.metadata(inCatalog: rows) {
                    if exact.hasDisplayFields { return .found(exact.fillingMissingFields(from: local)) }
                    // An unnamed episode still exists. The other authority
                    // may supply artwork or a name, but cannot erase proof.
                    verified = local ?? exact
                }
                numericMiss = .unconfirmed
            } catch is CancellationError {
                return nil
            } catch {
                numericMiss = .unavailable
                numericReadUnavailable = true
            }
            guard ownsRead() else { return nil }
            // Don't retry the same numeric season under an alias, or expand
            // an authenticated catalog request into a different authority.
            guard canCheckSeriesID else {
                return verified.map(SearchExactEpisodeRead.found) ?? numericMiss
            }
        }
        do {
            let rows = try await Self.exactEpisodeRows(before: deadline) {
                try await service.getEpisodes(id: target.seriesID, type: .series, season: target.coordinate.season)
            }
            guard ownsRead() else { return nil }
            if let exact = target.metadata(inCatalog: rows) { return .found(exact.fillingMissingFields(from: verified)) }
            return verified.map(SearchExactEpisodeRead.found) ?? (numericReadUnavailable ? .unavailable : .unconfirmed)
        } catch is CancellationError {
            return nil
        } catch {
            guard ownsRead() else { return nil }
            return verified.map(SearchExactEpisodeRead.found) ?? .unavailable
        }
    }

    private nonisolated static func exactEpisodeRows(before deadline: ContinuousClock.Instant,
                                                     read: @escaping @Sendable () async throws -> [Episode]) async throws -> [Episode] {
        let reply: Result<[Episode], Error>? = await optionalCatalogLookup(budget: ContinuousClock.now.duration(to: deadline)) {
            do { return .success(try await read()) }
            catch { return .failure(error) }
        }
        try Task.checkCancellation()
        guard let reply else { throw URLError(.timedOut) }
        return try reply.get()
    }

    func loadSpotlightSuccessor(_ watched: SearchSpotlightWatchedEpisode,
                                stillOwnsRead: () async throws -> Bool) async throws -> Episode? {
        guard !isUsingYAWFCatalog else { return nil }
        return try await watched.next(using: metadataService, stillOwnsRead: stillOwnsRead)
    }

    func searchGridRows(excluding spotlightID: MediaPreview.ID?, comparedIDs: Set<MediaPreview.ID> = []) -> SearchGridRows {
        guard !comparedIDs.isEmpty else {
            return SearchGridRows(results, omitting: spotlightID.flatMap { resultPositions[$0] })
        }
        var omitted = comparedIDs
        if let spotlightID { omitted.insert(spotlightID) }
        if let comparisonOffsets, comparisonOffsets.ids == omitted {
            return SearchGridRows(results, offsets: comparisonOffsets.offsets)
        }
        // A longer comparison can remove nonadjacent ranked items. Build
        // its index once per publication, not for each visibility callback.
        let offsets = SearchGridRows.Offsets(omitting: Set(omitted.compactMap { resultPositions[$0] }), from: results.indices)
        comparisonOffsets = (omitted, offsets)
        return SearchGridRows(results, offsets: offsets)
    }

    private nonisolated static func indexedResultPositions(_ rows: [MediaPreview]) -> [String: Int] {
        var positions: [String: Int] = [:]
        positions.reserveCapacity(rows.count)
        for (index, row) in rows.enumerated() where positions[row.id] == nil {
            positions[row.id] = index
        }
        return positions
    }

    @concurrent
    private nonisolated static func prepareRankedResultPositions(_ rows: [MediaPreview]) async -> [String: Int] {
        indexedResultPositions(rows)
    }

    private func indexAppendedResults(_ additions: [MediaPreview], after retainedCount: Int) {
        for (offset, row) in additions.enumerated() {
            resultPositions[row.id] = retainedCount + offset
        }
    }

    private func replaceResults(_ items: [MediaPreview]) {
        // The first page needs the same artwork-aware deduplication as
        // later pages: one card per ID, with the first row's identity and order.
        let page = SearchResultMergePolicy.gatherPageRows(items, displayedIDs: [])
        resultIDCache = page.newIDs
        resultPositions = Self.indexedResultPositions(page.additions)
        shouldRebuildResultIDCache = false
        deliveredTextSearch = nil
        confirmedTitleFirstPage = nil
        paginationFailure = nil
        catalogNeedsReload = false
        exactTitleSpotlight = nil
        exactTitleMatches = []
        titleSearchCoverageIssue = nil
        hasProvisionalTitleResults = false
        results = page.additions
    }

    private func retireProvisionalTitleDelivery() {
        guard hasProvisionalTitleResults else { return }
        hasProvisionalTitleResults = false
        titleSearchCoverageIssue = .incompleteFirstPage(.unknown("The title check was interrupted."))
    }

    private func appendUniqueResults(_ items: [MediaPreview]) {
        guard !items.isEmpty else { return }

        var uniqueItems: [MediaPreview] = []
        uniqueItems.reserveCapacity(items.count)

        for item in items where resultIDCache.insert(item.id).inserted {
            uniqueItems.append(item)
        }

        guard !uniqueItems.isEmpty else { return }

        indexAppendedResults(uniqueItems, after: results.count)
        shouldRebuildResultIDCache = false
        results.append(contentsOf: uniqueItems)
    }

    /// The words asked about are gone from the field, so their answer must not arrive. Picks that
    /// were not asked from the field, and the browse behind them, go on.
    private func retireErasedPhrase() {
        leftDuringPhrase = false
        guard isLoadingAI, case .phrase = lastAIRequest else { return }
        aiTask?.cancel()
        aiTask = nil
        aiGeneration += 1
        lastAIRequest = nil
        isLoadingAI = false
    }

    func cancelInFlightWork() {
        if isSearching { leftDuringCatalogRequest = true }
        if isLoadingAI, case .phrase = lastAIRequest { leftDuringPhrase = true }
        cancelSearchViewportSettlement()
        cancelSpellingCheck()
        searchTask?.cancel()
        searchTask = nil
        activeTitleSearchGeneration = nil
        retireProvisionalTitleDelivery()
        cancelPaginationRetry()
        loadMoreTask?.cancel()
        loadMoreTask = nil
        inFlightPageViewportDemand = nil
        debounceTask?.cancel()
        debounceTask = nil
        aiTask?.cancel()
        aiTask = nil
        isLoadingMore = false
        isSearching = false
        aiGeneration += 1
        isLoadingAI = false
        genreLoadTask?.cancel()
        genreLoadTask = nil
        genreLoadTaskType = nil
        genreLoadGeneration += 1
    }

    // Note: cancelInFlightWork() should be called from .onDisappear in the view.
    // deinit cannot access @MainActor properties in Swift 6 strict concurrency.

    func configure(apiKey: String) {
        configure(configuration: MetadataProviderConfiguration(omdbApiKey: apiKey))
    }

    /// A command can arrive while Search is offscreen. Never issue a title
    /// request against the last tab visit's cached account or provider.
    func prepareQuickJump(_ text: String) -> Bool {
        let title = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return false }
        metadataConfigurationReadID &+= 1
        cancelInFlightWork()
        searchGeneration += 1
        clearProviderOwnedSearchState()
        submittedQuery = ""
        queryDraft = title
        query = title
        pendingQuickJump = title
        catalogAccess = .checking
        quickJumpRevision &+= 1
        return true
    }

    /// Reattaching the browser after playback is not a new search. Keep the
    /// delivered pages and anchor, but retry an interrupted empty search or an
    /// explicitly requested provider refresh.
    func restoreAfterNavigation(configuration: MetadataProviderConfiguration, forceReload: Bool = false,
                                retryingFailure: Bool = false) {
        let catalogWasInterrupted = leftDuringCatalogRequest, phraseWasInterrupted = leftDuringPhrase
        leftDuringCatalogRequest = false
        leftDuringPhrase = false
        configure(configuration: configuration)
        if let title = pendingQuickJump {
            pendingQuickJump = nil
            // Unconfigured viewers can still search On This Device with
            // the same draft. Don't auto-send it after a later account setup.
            if catalogAccess == .ready, queryDraft == title { search(queryText: title) }
            return
        }
        if catalogNeedsReload {
            reloadRetainedCatalog()
            return
        }
        if !forceReload, !retryingFailure, results.isEmpty {
            // The phrase took the place of the title search, so there is no feed to come back to: say what happened.
            if phraseWasInterrupted, submittedQuery.isEmpty, selectedGenre == nil, activeMoodCard == nil,
               case .phrase = lastAIRequest, !isLoadingAI, aiRecommendations.isEmpty, aiError == nil {
                aiError = "The request stopped when you left Search."
                return
            }
            // Asking the catalog again would throw away the answer the viewer comes back to.
            if showsOnlyAI, !catalogWasInterrupted { return }
        }
        // An empty visible grid can still own a valid cursor and an
        // explicit Retry Page / Keep Looking action. Do not rewind it.
        guard forceReload || retryingFailure || (results.isEmpty && paginationError == nil && !needsExplicitPageContinuation) else { return }
        guard !submittedQuery.isEmpty || selectedGenre != nil || activeMoodCard != nil else { return }
        if retryingFailure {
            retry()
            return
        }
        requery()
    }

    func restoreAfterNavigation(configurationLoader: @MainActor () async throws -> MetadataProviderConfiguration,
                                forceReload: Bool = false, retryingFailure: Bool = false) async {
        guard !Task.isCancelled else { return }
        metadataConfigurationReadID &+= 1
        let readID = metadataConfigurationReadID
        let retryGeneration = searchGeneration
        do {
            let configuration = try await configurationLoader()
            #if DEBUG && targetEnvironment(simulator)
            if FunctionalSimulatorQA.isEnabled {
                Self.logger.info("QA search configuration reload configured=\(configuration.isConfigured) cancelled=\(Task.isCancelled) rows=\(self.results.count) force=\(forceReload)")
            }
            #endif
            guard !Task.isCancelled, metadataConfigurationReadID == readID else {
                Self.logger.debug("Ignored superseded search configuration reload")
                return
            }
            guard !retryingFailure || retryGeneration == searchGeneration else { return }
            restoreAfterNavigation(configuration: configuration, forceReload: forceReload, retryingFailure: retryingFailure)
        } catch is CancellationError {
            Self.logger.debug("Ignored canceled search configuration reload")
        } catch {
            guard !Task.isCancelled, metadataConfigurationReadID == readID else { return }
            // A failed settings read is not evidence that the user removed a key.
            if metadataService == nil || pendingQuickJump != nil { catalogAccess = .checkFailed }
            Self.logger.error("Could not reload metadata configuration; preserving search workspace")
        }
    }

    /// The start page appeared (or its catalog changed while it is shown):
    /// load starter titles once it has stayed for the settle delay.
    func starterTitlesPageAppeared() {
        isStarterPageVisible = true
        // A pending load that was cancelled by a disappearance is replaced.
        if let task = starterTitlesTask, !task.isCancelled { return }
        starterTitlesTaskID &+= 1
        let taskID = starterTitlesTaskID
        starterTitlesTask = Task { [weak self] in
            try? await Task.sleep(for: ExploreStarterTitlePolicy.settleDelay)
            await self?.loadStarterTitles()
            if self?.starterTitlesTaskID == taskID { self?.starterTitlesTask = nil }
        }
    }

    /// The start page went away: nothing further is asked, and a reply still
    /// on its way is dropped.
    func starterTitlesPageDisappeared() {
        isStarterPageVisible = false
        starterTitlesTask?.cancel()
        starterTitlesLoadID &+= 1
    }

    /// Returns once no starter-title load is pending or running.
    func waitForStarterTitlesIdle() async {
        while let task = starterTitlesTask {
            await task.value
            if let next = starterTitlesTask, next != task { continue }
            break
        }
    }

    /// Fills `catalogStarterTitles` from this week's trending movies and shows.
    /// A failed read leaves an empty list: never the fixed list of an
    /// unconfigured install.
    func loadStarterTitles() async {
        // Only a live trending list replaces the fixed starter titles; no request otherwise.
        guard isStarterPageVisible, catalogAccess == .ready, let service = metadataService, catalogStarterTitles == nil,
              metadataCapabilities.discoverySemantics == .live else { return }
        starterTitlesLoadID &+= 1
        let loadID = starterTitlesLoadID
        func current() -> Bool { !Task.isCancelled && isStarterPageVisible && loadID == starterTitlesLoadID }
        guard current() else { return }
        let movies = (try? await service.getTrending(type: .movie, timeWindow: .week, page: 1))?.items ?? []
        guard current() else { return }
        let series = (try? await service.getTrending(type: .series, timeWindow: .week, page: 1))?.items ?? []
        guard current(), catalogStarterTitles == nil else { return }
        catalogStarterTitles = ExploreStarterTitlePolicy.titles(movies: movies, series: series)
    }

    func configure(configuration: MetadataProviderConfiguration) {
        metadataConfigurationReadID &+= 1
        catalogAccess = configuration.isConfigured || (metadataService != nil && configuredMetadataConfiguration == nil)
            ? .ready : .needsSetup
        // Empty key means "search is not configured". Clear only services that were
        // previously configured through this key path; preserve explicitly injected
        // metadataService instances used by tests.
        if !configuration.isConfigured {
            guard configuredMetadataConfiguration != nil else { return }
            cancelInFlightWork()
            clearAIRecommendations()
            searchGeneration += 1
            metadataService = nil
            catalogStarterTitles = nil
            metadataCapabilities = .conservative
            configuredMetadataConfiguration = nil
            genreCacheByType.removeAll()
            genres = []
            clearProviderOwnedSearchState()
            return
        }

        if let configuredMetadataConfiguration {
            guard configuredMetadataConfiguration != configuration else { return }
            // Public rows may remain visible while a replacement catalog
            // answers, but its page numbers belong to a different service.
            // Account-bound rows must never cross this boundary.
            let keepsPublicRows = !results.isEmpty
                && configuredMetadataConfiguration.yawfCatalog == nil && configuration.yawfCatalog == nil
                && (!submittedQuery.isEmpty && deliveredTextSearch != nil || selectedGenre != nil || activeMoodCard != nil)
            let previousFilters = currentFilterDraft
            let previousMood = activeMoodCard?.id
            cancelInFlightWork()
            clearAIRecommendations()
            searchGeneration += 1
            let nextService = metadataServiceFactory(configuration)
            metadataService = nextService
            catalogStarterTitles = nil
            metadataCapabilities = nextService.capabilities
            self.configuredMetadataConfiguration = configuration
            genreCacheByType.removeAll()
            genres = []
            normalizeFiltersForActiveProvider()
            if keepsPublicRows, previousFilters == currentFilterDraft, previousMood == activeMoodCard?.id {
                lastPaginationTime = nil
                matchedTitleSearchRoute = nil
                confirmedTitleFirstPage = nil
                titleSearchCoverageIssue = nil
                catalogNeedsReload = true
                error = .unknown("Showing previous results. Refresh to search the new catalog.")
            } else {
                clearProviderOwnedSearchState()
            }
            return
        }

        guard metadataService == nil else { return }
        let nextService = metadataServiceFactory(configuration)
        metadataService = nextService
        catalogStarterTitles = nil
        metadataCapabilities = nextService.capabilities
        configuredMetadataConfiguration = configuration
        normalizeFiltersForActiveProvider()
    }

    var isUsingYAWFCatalog: Bool {
        // Read the observable service so provider switches update the UI.
        metadataService is YAWFCatalogProvider
    }

    var localAssistantCatalog: (any MetadataProvider)? {
        // Server AI and its restrictions are a distinct request path. Don't
        // substitute the local assistant for a signed-in server profile.
        guard configuredMetadataConfiguration?.yawfCatalog == nil, !isUsingYAWFCatalog, !catalogNeedsReload else { return nil }
        return metadataService
    }

    var yawfResumeCatalogAccess: YAWFCatalogAccess? {
        (metadataService as? YAWFCatalogProvider)?.access
    }

    func invalidateYAWFCatalog() {
        guard configuredMetadataConfiguration?.yawfCatalog != nil else { return }
        configure(configuration: MetadataProviderConfiguration())
    }

    /// Clears stale provider-specific controls without disturbing filters that
    /// remain meaningful after an OMDb-first switch (notably year and rating).
    private func normalizeFiltersForActiveProvider() {
        guard hasDeclaredMetadataCapabilities else { return }

        let normalized = SearchFilterCapabilityPolicy.normalizedDraft(
            currentFilterDraft,
            for: metadataCapabilities
        )
        sortOption = normalized.sortOption
        languageFilters = normalized.selectedLanguages
        browseOriginalLanguage = normalized.selectedOriginalLanguage

        if metadataCapabilities.supportsYearFiltering {
            yearFilter = normalized.selectedYear
        } else {
            yearFilter = nil
            yearRangePreset = nil
        }

        if !metadataCapabilities.supportsGenreFiltering {
            genreLoadTask?.cancel()
            genreLoadTask = nil
            genreLoadTaskType = nil
            genreLoadGeneration += 1
            genreCacheByType.removeAll()
            genres = []
            setSelectedGenreState(nil)
        }

        if let activeMoodCard,
           !SearchFilterCapabilityPolicy.supports(
               moodCard: activeMoodCard,
               capabilities: metadataCapabilities
           ) {
            self.activeMoodCard = nil
        }
    }

    private func clearProviderOwnedSearchState() {
        titleSearchFilterConflict = nil
        setSelectedGenreState(nil)
        activeMoodCard = nil
        matchedTitleSearchRoute = nil
        replaceResults([])
        error = nil
        isSearching = false
        isLoadingMore = false
        currentPage = 1
        totalPages = 1
        lastPaginationTime = nil
        scrollToTopTrigger += 1
    }

    // MARK: - Text Search

    /// Schedules a search after the debounce interval. Calling again before the interval
    /// expires cancels the previous pending search. Use this for live-as-you-type search.
    func debouncedSearch(queryText: String? = nil) {
        debounceTask?.cancel()

        let rawQuery = queryText ?? queryDraft
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            debounceTask = nil
            return
        }

        // The field has moved on even though its next request has not started.
        // Revoke the old title task now, but leave delivered pages and their
        // viewport alone in case the viewer returns to the committed title.
        if activeTitleSearchGeneration == searchGeneration, trimmed != submittedQuery {
            activeTitleSearchGeneration = nil
            searchTask?.cancel()
            searchTask = nil
            if hasProvisionalTitleResults {
                replaceResults([])
                totalResults = 0
            }
            if isSearching { isSearching = false }
        }

        if isSearchPaginationContext, trimmed == submittedQuery, !results.isEmpty, !isSearching {
            // A restored text field (or whitespace edit) is not a new search.
            // Explicit Submit and provider/filter refresh still use search/requery.
            debounceTask = nil
            #if DEBUG && targetEnvironment(simulator)
            if FunctionalSimulatorQA.isEnabled {
                Self.logger.info("QA ignored duplicate search draft rows=\(self.results.count) page=\(self.currentPage)")
            }
            #endif
            return
        }

        guard metadataService != nil else {
            error = .metadataSetupRequired(feature: "Search")
            refreshExplorePhaseIfNeeded()
            return
        }

        let interval = debounceInterval
        let sleeper = debounceSleeper
        debouncedSearchGeneration += 1
        let debouncedGeneration = debouncedSearchGeneration
        let expectedQuery = trimmed

        debounceTask = Task { @MainActor [weak self] in
            do {
                try await sleeper(interval)
            } catch {
                return
            }

            guard !Task.isCancelled else { return }
            guard
                let self,
                self.debouncedSearchGeneration == debouncedGeneration
            else { return }

            self.search(queryText: expectedQuery)
        }
    }

    /// Retries the last failed operation (search or genre browse).
    func retry() {
        if catalogNeedsReload {
            reloadRetainedCatalog()
            return
        }
        if let failedPage {
            retryFailedPage(failedPage)
            return
        }
        if isShowingTitleSearch {
            // Retry the visible title, not the unsent text in the editor.
            guard !isSearching else { return }
            search(queryText: submittedQuery, updatesDraft: false, preservesIdenticalPageOnRetry: true)
            return
        }
        error = nil
        requery()
    }

    func retryFailedPage(_ failure: SearchPageFailure) {
        // A leaving view may still deliver a tap, including after a retry
        // failed again at the same cursor. Only the current failure owns it.
        guard !isLoadingMore, failedPage?.id == failure.id else { return }
        loadMore()
    }

    /// Immediately executes a search, cancelling any pending debounce and prior in-flight search.
    func search(queryText: String? = nil) {
        search(queryText: queryText, updatesDraft: true)
    }

    func resolveTitleSearchFilterConflict(_ conflict: SearchTitleFilterConflict, for query: String) {
        // A notice from a previous draft or filter selection cannot mutate the
        // current workspace, even if the replacement happens to have the same year.
        guard isShowingTitleSearch, titleSearchFilterConflict == conflict, submittedQuery == query,
              queryDraft.trimmingCharacters(in: .whitespacesAndNewlines) == query,
              SearchTitleFilterConflict(intent: TitleSearchQueryPolicy.intent(for: query), selectedType: selectedType,
                  selectedYear: yearFilter, selectedRange: yearRangePreset) == conflict else { return }
        if let type = conflict.requestedType { selectedType = type }
        if conflict.conflictingYear != nil { yearFilter = nil }
        if conflict.conflictingRange != nil { yearRangePreset = nil }
        search(queryText: query)
    }

    func widenEmptyTitleSearch(_ scope: SearchEmptyTitleScope) {
        // Clear only the removable restrictions on this delivered query.
        // A newer draft, refresh, or catalog change invalidates the action.
        guard emptyTitleScope == scope,
              queryDraft.trimmingCharacters(in: .whitespacesAndNewlines) == scope.query else { return }
        if scope.type != nil { selectedType = nil }
        if scope.year != nil { yearFilter = nil }
        if scope.range != nil { yearRangePreset = nil }
        search(queryText: scope.query)
    }

    private func search(queryText: String?, updatesDraft: Bool, preservesIdenticalPageOnRetry: Bool = false) {
        pendingQuickJump = nil
        debounceTask?.cancel()
        debounceTask = nil
        debouncedSearchGeneration += 1

        let rawQuery = queryText ?? queryDraft
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let scope = TextSearchScope(query: trimmed, type: selectedType, year: yearFilter,
            range: yearRangePreset, language: primaryLanguage, sort: sortOption)
        let retainsWorkspace = isSearchPaginationContext && !results.isEmpty && deliveredTextSearch == scope
        let retainsPreviewOnly = retainsWorkspace && matchedTitleQuery == nil
        let requiredExplicitPage = retainsWorkspace && (needsExplicitPageContinuation || paginationError != nil)
        isSearchPaginationContext = true
        unavailableReleaseGenre = nil
        clearAIRecommendations()
        if activeMoodCard?.isSpecialCard == false {
            activeMoodCard = nil
        }

        if updatesDraft, queryDraft != trimmed {
            queryDraft = trimmed
        }
        if query != trimmed {
            query = trimmed
        }

        submittedQuery = trimmed
        titleSearchFilterConflict = nil
        cancelSpellingCheck()
        if !retainsWorkspace {
            // The old posters are not results for the newly submitted title
            // or filters. Only a refresh of the exact delivered scope may
            // keep its cards, cursor and action targets during the request.
            replaceResults([])
            totalResults = 0
            matchedTitleQuery = nil
            matchedTitleSearchRoute = nil
        } else {
            retireProvisionalTitleDelivery()
        }
        if !hasAttemptedTextSearch {
            hasAttemptedTextSearch = true
        }

        searchTask?.cancel()
        loadMoreTask?.cancel()
        cancelPaginationRetry()
        isLoadingMore = false
        lastPaginationTime = nil
        error = nil
        if !retainsWorkspace {
            currentPage = 1
            totalPages = 1
        }

        guard let service = metadataService else {
            replaceResults([])
            error = .metadataSetupRequired(feature: "Search")
            isSearching = false
            refreshExplorePhaseIfNeeded()
            return
        }

        searchGeneration += 1
        let generation = searchGeneration
        if retainsWorkspace {
            // Keep the delivered cursor and its explicit stop, even if an
            // interrupted refresh never makes it to the provider's response.
            paginationGapGeneration = requiredExplicitPage ? generation : nil
        } else {
            scrollToTopTrigger += 1
        }
        let expectedQuery = trimmed
        let titleIntent = TitleSearchQueryPolicy.intent(for: trimmed)
        if let conflict = SearchTitleFilterConflict(intent: titleIntent, selectedType: selectedType,
            selectedYear: yearFilter, selectedRange: yearRangePreset) {
            titleSearchFilterConflict = conflict
            isSearching = false
            refreshExplorePhaseIfNeeded()
            return
        }
        isSearching = true
        let selectedYear = yearFilter
        let (selectedType, year) = TitleSearchQueryPolicy.catalogFilters(for: titleIntent, type: self.selectedType, year: selectedYear)
        let titleYear = titleIntent.year
        let rangePreset = yearRangePreset
        let language = primaryLanguage
        let sort = sortOption
        let onCatalogPreview: MetadataTitlePreviewDelivery?
        if !retainsWorkspace, sort == .popularityDesc, service.supportsEarlyTitleResults {
            onCatalogPreview = { [weak self] rows in
                guard !Task.isCancelled, let self, self.searchGeneration == generation,
                      self.isSearching, !self.hasProvisionalTitleResults,
                      self.queryDraft.trimmingCharacters(in: .whitespacesAndNewlines) == expectedQuery else { return }
                var eligible = Self.locallyFilteredSearchItems(rows, selectedType: selectedType,
                    year: year, yearRangePreset: rangePreset)
                if let titleYear { eligible = eligible.filter { $0.year == titleYear } }
                guard !eligible.isEmpty else { return }
                self.replaceResults(TitleSearchQueryPolicy.rankedItems(eligible, query: expectedQuery))
                self.deliveredTextSearch = scope
                self.hasProvisionalTitleResults = true
                // Do not publish a cursor or a provider count until the
                // authoritative first page and its catalog have been chosen.
                self.totalResults = self.results.count
            }
        } else {
            onCatalogPreview = nil
        }
        activeTitleSearchGeneration = generation
        searchTask = Task { @MainActor [weak self] in
            defer {
                if self?.activeTitleSearchGeneration == generation { self?.activeTitleSearchGeneration = nil }
            }
            do {
                let lookup = try await TitleSearchQueryPolicy.search(service: service, query: trimmed,
                    type: selectedType, page: 1, year: selectedYear, language: language,
                    releaseYears: rangePreset?.yearRange,
                    onCatalogPreview: onCatalogPreview)
                let requiresIMDbRatings = SearchFilterCapabilityPolicy.requiresIMDbRatingEnrichment(for: sort)
                // Default title results can be shown immediately. For an
                // explicit sort or a person-only query, keep the combined
                // first-page result so ordering and empty states stay honest.
                let defersPersonCredits = sort == .popularityDesc
                    && titleIntent.episode == nil
                    && titleYear == nil
                    && Self.includesPersonCredits(service: service, page: 1, titleLookup: lookup,
                        requiresIMDbRatings: requiresIMDbRatings)
                    && !Self.locallyFilteredSearchItems(lookup.result.items, selectedType: selectedType,
                        year: year, yearRangePreset: rangePreset).isEmpty
                let result = try await Self.enrichedSearchResult(
                    service: service,
                    query: trimmed,
                    type: selectedType,
                    page: 1,
                    year: year,
                    requiredTitleYear: titleYear,
                    rangePreset: rangePreset,
                    language: language,
                    requiresIMDbRatings: requiresIMDbRatings,
                    titleLookup: lookup,
                    skipsPersonCredits: defersPersonCredits || titleIntent.episode != nil
                )
                // Do not retain the browsing workspace during the optional
                // provider call, or keep the first-page loading state alive.
                do {
                    guard
                        !Task.isCancelled,
                        let self,
                        self.searchGeneration == generation,
                        self.query.trimmingCharacters(in: .whitespacesAndNewlines) == expectedQuery
                    else { return }
                    if retainsWorkspace, !retainsPreviewOnly, let issue = result.titleSearchCoverageIssue {
                        // A still-incomplete retry can't replace pages the
                        // viewer already reached or rewind their viewport.
                        self.titleSearchCoverageIssue = issue
                        self.isSearching = false
                        return
                    }
                    let route = TitleSearchRoute(source: result.titleSearchSource,
                        mixed: result.mixedTitleContinuation, continuesMatchingTitle: lookup.continuesMatchingTitle)
                    let items = MetadataSearchResultSortPolicy.sort(result.items, by: sort)
                    let firstPage = ConfirmedTitleFirstPage(query: lookup.query, route: route, rows: items,
                        totalPages: result.totalPages, totalResults: result.totalResults)
                    if preservesIdenticalPageOnRetry, retainsWorkspace, !retainsPreviewOnly,
                       self.confirmedTitleFirstPage == firstPage {
                        // A successful recheck of the same first page doesn't
                        // rebase already delivered pages or any mixed cursor.
                        self.titleSearchCoverageIssue = nil
                        self.retainedRefreshFailureGeneration = nil
                        self.isSearching = false
                        self.checkSpellingIfNeeded(service: service, intent: titleIntent, query: expectedQuery,
                            type: selectedType, year: year, range: rangePreset, language: language, generation: generation)
                        return
                    }
                    self.matchedTitleQuery = lookup.query
                    self.matchedTitleSearchRoute = route
                    if retainsWorkspace {
                        // Reset only when the new page can actually replace the
                        // old one. A refresh isn't a second scroll during loading.
                        self.scrollToTopTrigger += 1
                        self.currentPage = 1
                        self.paginationGapGeneration = nil
                    }
                    self.replaceResults(items)
                    self.confirmedTitleFirstPage = firstPage
                    self.confirmedResultOrder = (self.resultsRevision, sort)
                    self.deliveredTextSearch = scope
                    self.titleSearchCoverageIssue = result.titleSearchCoverageIssue
                    // Feature a confirmed exact match on the first visible
                    // page, even if it is the only result delivered so far.
                    self.exactTitleMatches = self.results.filter(TitleSearchQueryPolicy.exactPresentationMatcher(for: expectedQuery))
                    if sort == .popularityDesc || titleIntent.episode != nil || titleIntent.tmdbLink != nil {
                        self.exactTitleSpotlight = self.exactTitleMatches.count == 1 ? self.exactTitleMatches.first : nil
                    } else {
                        self.exactTitleSpotlight = nil
                    }
                    self.totalPages = result.totalPages
                    self.totalResults = max(result.totalResults, self.results.count)
                    if items.isEmpty, self.hasMore {
                        await self.fetchMoreTextResults(
                            service: service, expectedQuery: expectedQuery, backendQuery: lookup.query,
                            selectedType: selectedType, year: year, rangePreset: rangePreset,
                            language: language, sort: sort, generation: generation,
                            maximumPages: Self.initialEmptyPageLookahead
                        )
                    }
                    guard !Task.isCancelled, self.searchGeneration == generation else { return }
                    self.publishCoverageFailureIfExhausted()
                    self.isSearching = false
                    self.checkSpellingIfNeeded(service: service, intent: titleIntent, query: expectedQuery,
                        type: selectedType, year: year, range: rangePreset, language: language, generation: generation)
                }
                guard defersPersonCredits, !Task.isCancelled,
                      let credits = try? await service.searchPersonCredits(query: trimmed, type: selectedType, page: 1),
                      !Task.isCancelled, let self, self.searchGeneration == generation,
                      self.query.trimmingCharacters(in: .whitespacesAndNewlines) == expectedQuery,
                      self.queryDraft.trimmingCharacters(in: .whitespacesAndNewlines) == expectedQuery else { return }

                let eligible = Self.locallyFilteredPersonCredits(credits.items, selectedType: selectedType,
                    year: year, yearRangePreset: rangePreset)
                await self.mergeDeferredPersonCredits(eligible, using: service, ownsSearch: {
                    !Task.isCancelled && self.searchGeneration == generation && self.deliveredTextSearch == scope
                        && self.queryDraft.trimmingCharacters(in: .whitespacesAndNewlines) == expectedQuery
                })
            } catch {
                guard
                    !Task.isCancelled,
                    let self,
                    self.searchGeneration == generation,
                    self.query.trimmingCharacters(in: .whitespacesAndNewlines) == expectedQuery
                else { return }
                if self.discardDeniedYAWFCatalog(error) { return }
                let failure = AppError(error, fallback: .network(.transport("Search failed.")))
                if (self.hasProvisionalTitleResults || retainsPreviewOnly), self.deliveredTextSearch == scope,
                   self.queryDraft.trimmingCharacters(in: .whitespacesAndNewlines) == expectedQuery,
                   TitleSearchQueryPolicy.canKeepCatalogPreview(after: error) {
                    // Keep only real rows that already arrived for this
                    // scope. A preview has no provider cursor or exact route.
                    self.hasProvisionalTitleResults = false
                    self.titleSearchCoverageIssue = .incompleteFirstPage(failure)
                    self.isSearching = false
                    return
                }
                if retainsWorkspace && !retainsPreviewOnly {
                    self.retainedRefreshFailureGeneration = generation
                } else {
                    self.replaceResults([])
                    self.totalResults = 0
                }
                self.error = failure
                self.isSearching = false
            }
        }
    }

    private func checkSpellingIfNeeded(service: any MetadataProvider, intent: TitleSearchQueryPolicy.Intent,
                                       query: String, type: MediaType?, year: Int?, range: YearRangePreset?,
                                       language: String?, generation: Int) {
        guard spellingTask == nil, intent.year == nil || intent.year == year,
              isSpellingCheckCurrent(query: query, intent: intent, generation: generation) else { return }
        let yearSuggestion = TitleSearchQueryPolicy.bareReleaseYearSuggestion(for: query, literal: intent)
        let seasonSuggestion = type == .movie ? nil : TitleSearchQueryPolicy.bareSeasonSuggestion(for: intent)
        let probe = TitleSearchQueryPolicy.spellingProbe(for: intent)
        guard yearSuggestion != nil || seasonSuggestion != nil || probe != nil else { return }
        spellingTask = Task { @MainActor [weak self] in
            @MainActor func check(_ term: String, type: MediaType?, year: Int?) async -> MetadataSearchResult? {
                guard !Task.isCancelled,
                      self?.isSpellingCheckCurrent(query: query, intent: intent, generation: generation) == true else { return nil }
                do {
                    return try await service.search(query: term, type: type, page: 1, year: year, language: language)
                } catch {
                    guard !Task.isCancelled, let self, self.searchGeneration == generation,
                          self.submittedQuery == query,
                          self.queryDraft.trimmingCharacters(in: .whitespacesAndNewlines) == query else { return nil }
                    // A failed guess is optional; an account/catalog denial
                    // is not. Do not launch another probe after either.
                    _ = self.discardDeniedYAWFCatalog(error)
                    return nil
                }
            }
            if let yearSuggestion, let requestedYear = yearSuggestion.year {
                // Check only one qualified query after exhausting the literal
                // result pages. Never replace that workspace automatically.
                guard year == nil || year == requestedYear, range?.contains(year: requestedYear) ?? true,
                      !yearSuggestion.requestsSeriesGuide || type != .movie else { return }
                let lookupType = yearSuggestion.searchType(respecting: type)
                guard let result = await check(yearSuggestion.title, type: lookupType, year: requestedYear),
                      !Task.isCancelled, result.titleSearchCoverageIssue == nil, result.items.count <= 50,
                      yearSuggestion.requestedSeason == nil
                        || (result.totalPages == 1 && result.totalResults <= result.items.count),
                      let self, self.isSpellingCheckCurrent(query: query, intent: intent, generation: generation) else { return }
                self.spellingSuggestion = TitleSearchQueryPolicy.verifiedBareReleaseYearSuggestion(for: yearSuggestion,
                    in: result.items, type: lookupType)
                return
            }
            if let seasonSuggestion {
                guard year == nil || seasonSuggestion.year == nil || year == seasonSuggestion.year else { return }
                let requestedYear = seasonSuggestion.year ?? year
                if let requestedYear, range?.contains(year: requestedYear) == false { return }
                guard let result = await check(seasonSuggestion.title, type: .series, year: requestedYear),
                      !Task.isCancelled, result.titleSearchCoverageIssue == nil, result.totalPages == 1,
                      result.totalResults <= result.items.count, result.items.count <= 50,
                      let self, self.isSpellingCheckCurrent(query: query, intent: intent, generation: generation) else { return }
                let eligible = TitleSearchQueryPolicy.items(result.items, matchingType: .series, year: requestedYear).filter { row in
                    guard let range else { return true }
                    return row.year.map(range.contains(year:)) == true
                }
                self.spellingSuggestion = TitleSearchQueryPolicy.verifiedBareSeasonSuggestion(for: seasonSuggestion, in: eligible)
                return
            }
            guard let probe else { return }
            for term in probe.terms {
                guard let result = await check(term, type: type, year: year) else { return }
                guard !Task.isCancelled, result.titleSearchCoverageIssue == nil, result.items.count <= 50,
                      let self, self.isSpellingCheckCurrent(query: query, intent: intent, generation: generation) else { return }
                let eligible = TitleSearchQueryPolicy.items(result.items, matchingType: type, year: year).filter { row in
                    guard let range else { return true }
                    return row.year.map(range.contains(year:)) == true
                }
                switch TitleSearchQueryPolicy.spellingVerdict(in: eligible, for: probe) {
                case .noCandidate: continue
                case .withhold: return
                case .suggest(let corrected):
                    self.spellingSuggestion = corrected
                    return
                }
            }
        }
    }

    private func isSpellingCheckCurrent(query: String, intent: TitleSearchQueryPolicy.Intent, generation: Int) -> Bool {
        guard searchGeneration == generation, submittedQuery == query,
              queryDraft.trimmingCharacters(in: .whitespacesAndNewlines) == query,
              !isSearching, !hasProvisionalTitleResults, !catalogNeedsReload,
              error == nil, titleSearchCoverageIssue == nil else { return false }
        // An exact name in a filtered-out year is not a typo signal.
        // Finish the proven cursor before issuing a speculative probe.
        if hasMore, matchedTitleSearchRoute?.continuesMatchingTitle == true { return false }
        if results.isEmpty { return !hasMore }
        if TitleSearchQueryPolicy.bareReleaseYearSuggestion(for: query, literal: intent) != nil
            || (selectedType != .movie && TitleSearchQueryPolicy.bareSeasonSuggestion(for: intent) != nil) {
            return !hasMore && !TitleSearchQueryPolicy.hasResolvedTitle(in: results, query: query)
        }
        // Plain title prefixes commonly return intentionally related results.
        // Check a nonempty feed only for explicit edition or guide requests.
        guard intent.year != nil || intent.requestsSeriesGuide else { return false }
        // If the catalog already recognizes every word of the literal
        // phrase, let its normal cursor find the exact title before probing
        // a guessed spelling. A shared stem alone is not that evidence.
        if hasMore, TitleSearchQueryPolicy.hasRelatedLiteralPhrase(in: results, intent: intent) { return false }
        return !TitleSearchQueryPolicy.hasResolvedTitle(in: results, query: query)
    }

    func canSubmitSpellingSuggestion(_ suggestion: String, generation: Int) -> Bool {
        spellingSuggestion == suggestion && isSpellingCheckCurrent(query: submittedQuery,
            intent: TitleSearchQueryPolicy.intent(for: submittedQuery), generation: generation)
    }

    private func retireSpellingSuggestionIfMatched(in added: some Sequence<MediaPreview>) {
        guard spellingSuggestion != nil,
              TitleSearchQueryPolicy.hasResolvedTitle(in: added, query: submittedQuery) else { return }
        // Keep the probe marked as attempted for this search. The actual
        // title wins; there is no reason to request another guess.
        spellingSuggestion = nil
    }

    private func cancelSpellingCheck() {
        spellingTask?.cancel()
        spellingTask = nil
        spellingSuggestion = nil
    }

    func loadMore() {
        loadMore(demand: .manual)
    }

    private func canStartPage(for demand: PaginationDemand) -> Bool {
        switch demand {
        case .manual:
            return true
        case .viewport(let owner):
            return searchViewportOwner == owner && searchViewportAllowsPaging
                && searchViewportVisibleIDs.contains(where: { shouldTriggerPagination(for: $0) })
        }
    }

    private func loadMore(demand: PaginationDemand) {
        guard canStartPage(for: demand) else { return }
        if case .viewport = demand {
            if let served = servedPageViewport,
               served.generation == searchGeneration, searchViewportVisibleIDs.isSubset(of: served.ids) { return }
        }
        let service = metadataService
        guard hasMore, !isSearching, !isLoadingMore, service != nil else { return }

        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedDraft = queryDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let browseGenre = isGenreBrowsing ? selectedGenre : nil
        let isBrowsingDiscovery = browseGenre != nil || (!isSearchPaginationContext && activeMoodCard?.isSpecialCard == true)

        var committedContinuation: TextSearchScope?
        if isBrowsingDiscovery {
            guard canContinueDiscovery(demand, genre: browseGenre, draft: trimmedDraft) else { return }
        } else {
            guard !trimmedQuery.isEmpty, !trimmedDraft.isEmpty else { return }
            if case .manual = demand, isShowingTitleSearch, submittedQuery == trimmedQuery,
               !hasProvisionalTitleResults {
                // Keep Looking and Retry Page own the delivered feed even if
                // the next edit comes after the tap. Typing never submits it.
                let scope = TextSearchScope(query: trimmedQuery, type: selectedType, year: yearFilter,
                    range: yearRangePreset, language: primaryLanguage, sort: sortOption)
                if deliveredTextSearch == scope { committedContinuation = scope }
            }
            // Viewport demand still belongs to the current draft.
            guard committedContinuation != nil || trimmedQuery == trimmedDraft else { return }
        }

        // Enforce cooldown between viewport demand and explicit requests.
        if let lastTime = lastPaginationTime {
            let elapsed = ContinuousClock.now - lastTime
            guard elapsed >= paginationCooldown else {
                schedulePaginationRetry(after: paginationCooldown - elapsed, demand: demand)
                return
            }
        }

        cancelPaginationRetry()
        inFlightPageViewportDemand = nil
        lastPaginationTime = ContinuousClock.now
        // Keep the committed Retry or Keep Looking stop while its request
        // is in flight. A window disappearing before delivery must not
        // turn an explicit action into automatic pagination or page one.
        if retainedRefreshFailureGeneration == searchGeneration {
            retainedRefreshFailureGeneration = nil
            if paginationError == nil { error = nil }
        }

        if isBrowsingDiscovery {
            loadMoreDiscovery(genre: browseGenre, card: activeMoodCard, demand: demand)
        } else {
            loadMoreSearch(committedContinuation: committedContinuation, demand: demand)
        }
    }

    private func cancelPaginationRetry() {
        paginationRetryTask?.cancel()
        paginationRetryTask = nil
        paginationRetryDemand = nil
    }

    private func finishPageLoad(generation: Int, initialPage: Int, requestedViewport: Set<String>,
                                completedLookahead: Bool) {
        // Cancellation can be followed by a new request for the same feed.
        guard !Task.isCancelled, searchGeneration == generation else { return }
        // An interrupted lookahead has advanced the provider cursor, but
        // a duplicate/empty page didn't deliver new results for this tail.
        let changedByViewer = inFlightPageViewportDemand?.movedByViewer == true
            && searchViewportVisibleIDs != requestedViewport
        if completedLookahead, currentPage > initialPage, !requestedViewport.isEmpty,
           searchViewportVisibleIDs.isSubset(of: requestedViewport), !changedByViewer {
            servedPageViewport = (generation, requestedViewport)
        }
        loadMoreTask = nil
        isLoadingMore = false
        // A new owner or an uncover can arrive while the previous task
        // still reports loading. Retest only live, eligible demand.
        let owner = inFlightPageViewportDemand?.owner ?? (completedLookahead ? nil : searchViewportOwner)
        inFlightPageViewportDemand = nil
        if let owner { loadMore(demand: .viewport(owner)) }
    }

    /// Retain one bounded retry. A manual tap wins over viewport demand; an
    /// automatic retry still needs the same mounted surface and a visible tail.
    private func schedulePaginationRetry(after delay: Duration, demand: PaginationDemand) {
        if case .manual? = paginationRetryDemand {
            // Do not demote an already queued explicit action.
        } else {
            paginationRetryDemand = demand
        }
        guard paginationRetryTask == nil else { return }
        let generation = searchGeneration
        paginationRetryTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.paginationRetryTask = nil
            let demand = self.paginationRetryDemand
            self.paginationRetryDemand = nil
            guard self.searchGeneration == generation, let demand else { return }
            self.loadMore(demand: demand)
        }
    }

    private func loadMoreDiscovery(genre: Genre?, card: ExploreMoodCard?, demand: PaginationDemand) {
        guard let service = metadataService else { return }
        let type = selectedType ?? .movie
        let request = discoveryFilters(genre: genre, card: card)
        let generation = searchGeneration
        let expectedCardID = card?.id
        let expectedGenreID = genre?.id
        let initialPage = currentPage
        let requestedViewport = searchViewportVisibleIDs

        isLoadingMore = true
        loadMoreTask?.cancel()
        loadMoreTask = Task { [weak self] in
            guard let self else { return }
            let completed = await self.fetchMoreVisibleResults(sort: request.sortBy, generation: generation,
                maximumPages: Self.visiblePageBudget, demand: demand,
                ownsFeed: { model in
                    guard !model.isSearchPaginationContext,
                          model.activeMoodCard?.id == expectedCardID,
                          model.selectedGenre?.id == expectedGenreID else { return false }
                    return model.canContinueDiscovery(demand, genre: genre)
                }
            ) { nextPage in
                var filters = request
                filters.page = nextPage
                return VisiblePage(result: try await service.discover(type: type, filters: filters))
            }
            self.finishPageLoad(generation: generation, initialPage: initialPage, requestedViewport: requestedViewport,
                                completedLookahead: completed)
        }
    }

    private func loadMoreSearch(committedContinuation: TextSearchScope?, demand: PaginationDemand) {
        guard let service = metadataService else { return }
        let expectedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let intent = TitleSearchQueryPolicy.intent(for: expectedQuery)
        let backendQuery = matchedTitleQuery ?? intent.title
        guard !expectedQuery.isEmpty else { return }
        let (selectedType, year) = TitleSearchQueryPolicy.catalogFilters(for: intent, type: self.selectedType, year: yearFilter)
        let rangePreset = yearRangePreset
        let language = primaryLanguage
        let sort = sortOption
        let generation = searchGeneration
        let initialPage = currentPage
        let requestedViewport = searchViewportVisibleIDs

        isLoadingMore = true
        loadMoreTask?.cancel()
        loadMoreTask = Task { [weak self] in
            guard let self else { return }
            let completed = await self.fetchMoreTextResults(
                service: service, expectedQuery: expectedQuery, backendQuery: backendQuery,
                selectedType: selectedType, year: year, rangePreset: rangePreset,
                language: language, sort: sort, generation: generation, maximumPages: Self.visiblePageBudget,
                committedContinuation: committedContinuation, demand: demand
            )
            defer { self.finishPageLoad(generation: generation, initialPage: initialPage, requestedViewport: requestedViewport,
                                        completedLookahead: completed) }
            guard !Task.isCancelled, completed else { return }
            self.checkSpellingIfNeeded(service: service, intent: intent, query: expectedQuery,
                type: selectedType, year: year, range: rangePreset, language: language, generation: generation)
        }
    }

    @discardableResult
    private func fetchMoreTextResults(
        service: any MetadataProvider, expectedQuery: String, backendQuery: String,
        selectedType: MediaType?, year: Int?, rangePreset: YearRangePreset?,
        language: String?, sort: DiscoverFilters.SortOption, generation: Int,
        maximumPages: Int, committedContinuation: TextSearchScope? = nil, demand: PaginationDemand = .manual
    ) async -> Bool {
        let titleYear = TitleSearchQueryPolicy.intent(for: expectedQuery).year
        return await fetchMoreVisibleResults(sort: sort, generation: generation, maximumPages: maximumPages, demand: demand,
            ownsFeed: { model in
                guard model.query.trimmingCharacters(in: .whitespacesAndNewlines) == expectedQuery else { return false }
                if let committedContinuation {
                    // A new submission changes the generation; a draft edit
                    // alone does not retire this explicit continuation.
                    return model.isShowingTitleSearch && model.submittedQuery == expectedQuery
                        && model.deliveredTextSearch == committedContinuation
                }
                return model.queryDraft.trimmingCharacters(in: .whitespacesAndNewlines) == expectedQuery
            }
        ) { nextPage in
            let route = self.matchedTitleSearchRoute
            let request = route?.mixed?.next
            let source = request?.source ?? route?.source
            var result = try await Self.enrichedSearchResult(
                service: service, query: backendQuery, type: selectedType, page: request?.number ?? nextPage,
                year: year, requiredTitleYear: titleYear,
                rangePreset: rangePreset, language: language,
                requiresIMDbRatings: SearchFilterCapabilityPolicy.requiresIMDbRatingEnrichment(for: sort),
                continuationSource: source
            )
            try Task.checkCancellation()
            var artworkAliases: [SearchResultMergePolicy.PageArtworkAlias] = []
            if self.searchGeneration == generation, let source, service.supportsEarlyTitleResults {
                let aliases = await SearchTitleAliasPolicy.continuationAliases(
                    incoming: result.items, retained: self.results, source: source, using: service
                )
                try Task.checkCancellation()
                if !aliases.isEmpty {
                    // Preserve only a verified duplicate's missing artwork,
                    // not the alternate card or its sort keys and rating.
                    result.items.removeAll { item in
                        guard let retainedID = aliases[item.id], self.resultIDCache.contains(retainedID) else { return false }
                        if item.posterPath != nil || item.backdropPath != nil {
                            artworkAliases.append(.init(retainedID: retainedID, alternate: item))
                        }
                        return true
                    }
                }
            }
            if request != nil, var mixed = route?.mixed {
                mixed.recordPage(result)
                result.page = nextPage
                result.totalPages = nextPage + mixed.remainingPages
                result.totalResults = mixed.estimatedResults
                result.mixedTitleContinuation = mixed
            }
            // Order new titles by the user's phrase without moving any
            // cards already visible or changing the provider's cursor.
            if sort == .popularityDesc { result = TitleSearchQueryPolicy.rankedFollowingPage(result, query: expectedQuery) }
            return VisiblePage(result: result, artworkAliases: artworkAliases)
        }
    }

    private struct VisiblePage {
        let result: MetadataSearchResult
        var artworkAliases: [SearchResultMergePolicy.PageArtworkAlias] = []
    }

    private func fetchMoreVisibleResults(
        sort: DiscoverFilters.SortOption, generation: Int, maximumPages: Int, demand: PaginationDemand,
        ownsFeed: (SearchViewModel) -> Bool,
        fetchPage: (Int) async throws -> VisiblePage
    ) async -> Bool {
        func isCurrent() -> Bool { !Task.isCancelled && searchGeneration == generation && ownsFeed(self) }
        for _ in 0..<maximumPages {
            guard isCurrent(), hasMore else { return true }
            // A previously admitted page may still publish. A sparse page
            // isn't permission to start another one after the viewer leaves.
            guard canStartPage(for: demand) else { return false }
            let nextPage = currentPage + 1
            do {
                let page = try await fetchPage(nextPage)
                let result = page.result
                guard isCurrent() else { return true }
                // A late person-credit response can change the grid during
                // this fetch. Only count titles delivered by this page.
                guard let didAppend = try await appendCurrentPage(result.items, artworkAliases: page.artworkAliases,
                    sort: sort, isCurrent: {
                    isCurrent() && self.currentPage + 1 == nextPage
                }) else { return true }
                if let mixed = result.mixedTitleContinuation {
                    matchedTitleSearchRoute?.mixed = mixed
                }
                let hadExplicitStop = needsExplicitPageContinuation || paginationError != nil
                currentPage = nextPage
                totalPages = result.totalPages
                totalResults = max(result.totalResults, results.count)
                paginationFailure = nil
                // A successful sparse page advances the cursor but does not
                // consume the stop while the rest of the lookahead is pending.
                if !hasMore || didAppend {
                    paginationGapGeneration = nil
                } else if hadExplicitStop {
                    paginationGapGeneration = generation
                }
                error = nil
                publishCoverageFailureIfExhausted()
                if didAppend { return true }
            } catch {
                guard isCurrent() else { return true }
                publishPaginationFailure(error, generation: generation)
                return true
            }
        }
        if isCurrent(), hasMore { paginationGapGeneration = generation }
        return true
    }

    private func appendCurrentPage(_ items: [MediaPreview], artworkAliases: [SearchResultMergePolicy.PageArtworkAlias],
                                   sort: DiscoverFilters.SortOption,
                                   isCurrent: () -> Bool) async throws -> Bool? {
        while isCurrent() {
            let page = SearchResultMergePolicy.gatherPageRows(items, displayedIDs: resultIDCache)
            let unique = page.additions
            let snapshot = results
            let revision = resultsRevision
            let patch: SearchResultMergePolicy.PageArtworkPatch?
            if !page.retainedArtwork.isEmpty || !artworkAliases.isEmpty {
                patch = try await pageArtworkEnrichment(snapshot, page.retainedArtwork, artworkAliases)
                guard isCurrent() else { return nil }
                guard revision == resultsRevision else { continue }
            } else {
                patch = nil
            }
            guard !unique.isEmpty || patch != nil else { return false }
            let existing = patch?.rows ?? snapshot
            let existingIsOrdered = confirmedResultOrder?.revision == revision && confirmedResultOrder?.sort == sort
            let ordered: [MediaPreview]
            let preservesOrder: Bool
            if unique.isEmpty {
                ordered = existing
                preservesOrder = existingIsOrdered
            } else if patch != nil || MetadataSearchResultSortPolicy.requiresPageOrdering(sort) {
                ordered = try await pageOrdering(unique, existing, sort, existingIsOrdered)
                guard isCurrent() else { return nil }
                // A late credit can deliver rows or artwork during ordering.
                // Rebase both the append and the art before publishing.
                guard revision == resultsRevision else { continue }
                preservesOrder = true
            } else {
                ordered = MetadataSearchResultSortPolicy.appendingPage(unique, to: existing, by: sort)
                preservesOrder = true
            }
            // Popularity ascending prepends the reversed page, even though
            // its order doesn't require the ranking worker.
            let movesRetainedPositions = !unique.isEmpty && (patch != nil || sort != .popularityDesc)
            let rankedPositions = movesRetainedPositions ? await Self.prepareRankedResultPositions(ordered) : nil
            guard isCurrent() else { return nil }
            guard revision == resultsRevision else { continue }
            updatePagedSpotlight(adding: unique, artworkUpdates: patch?.updatesByID, sort: sort)
            retireSpellingSuggestionIfMatched(in: unique)
            if let rankedPositions {
                noteRankedPageMovedBookmark(to: ordered)
                resultPositions = rankedPositions
            } else {
                indexAppendedResults(unique, after: snapshot.count)
            }
            resultIDCache.formUnion(page.newIDs)
            shouldRebuildResultIDCache = false
            results = ordered
            if preservesOrder { confirmedResultOrder = (resultsRevision, sort) }
            // Artwork doesn't mount a new tail item or stop sparse-page lookahead.
            return !unique.isEmpty
        }
        return nil
    }

    private func publishCoverageFailureIfExhausted() {
        guard results.isEmpty, !hasMore, error == nil, let titleSearchCoverageIssue else { return }
        error = titleSearchCoverageIssue.error
    }

    private func canContinueDiscovery(_ demand: PaginationDemand, genre: Genre?, draft trimmedDraft: String? = nil) -> Bool {
        // A footer action owns the displayed browse feed. Typing alone does
        // not replace it, but scrolling shouldn't page it while editing.
        if case .manual = demand { return true }
        let draft = trimmedDraft ?? queryDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !draft.isEmpty else { return true }
        guard genre != nil else { return false }

        let committedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return !committedQuery.isEmpty
            && draft == committedQuery
            && submittedQuery == committedQuery
    }

    private func publishPaginationFailure(_ error: Error, generation: Int) {
        guard !Task.isCancelled, searchGeneration == generation else { return }
        if discardDeniedYAWFCatalog(error) { return }
        lastPaginationTime = nil
        let failure = AppError(
            error,
            fallback: .network(.transport("Couldn't load more results. Try again."))
        )
        paginationGapGeneration = nil
        paginationFailure = (generation, SearchPageFailure(error: failure))
        self.error = failure
    }

    private func discardDeniedYAWFCatalog(_ failure: Error) -> Bool {
        guard isUsingYAWFCatalog, let failure = failure as? YAWFCatalogError else { return false }
        // Retain the query but never keep rows from authorization the server
        // has just rejected. Retry starts from page one on the current account.
        cancelInFlightWork()
        searchGeneration += 1
        clearProviderOwnedSearchState()
        totalResults = 0
        error = AppError(failure)
        return true
    }

    private func updatePagedSpotlight(adding items: [MediaPreview], artworkUpdates: [MediaPreview.ID: MediaPreview]?,
                                     sort: DiscoverFilters.SortOption) {
        guard isShowingTitleSearch else { return }
        let matches = items.filter(TitleSearchQueryPolicy.exactPresentationMatcher(for: submittedQuery))
        if let artworkUpdates, !exactTitleMatches.isEmpty {
            let updated = exactTitleMatches.map { artworkUpdates[$0.id] ?? $0 }
            if updated != exactTitleMatches { exactTitleMatches = updated }
        }
        if !matches.isEmpty { exactTitleMatches.append(contentsOf: matches) }

        guard sort == .popularityDesc || TitleSearchQueryPolicy.intent(for: submittedQuery).episode != nil else { return }
        if let spotlight = exactTitleSpotlight {
            if !matches.isEmpty {
                exactTitleSpotlight = nil
            } else if let updated = artworkUpdates?[spotlight.id], updated != spotlight {
                exactTitleSpotlight = updated
            }
        } else if isSearching && results.isEmpty && !items.isEmpty {
            // The initial filtered lookahead still owns the first visible page.
            // Later pagination must not insert a new banner.
            exactTitleSpotlight = matches.count == 1 ? matches.first : nil
        }
    }

    private func mergeDeferredPersonCredits(_ items: [MediaPreview], using provider: any MetadataProvider,
                                            ownsSearch: () -> Bool) async {
        guard !items.isEmpty, ownsSearch() else { return }
        let aliases = await SearchResultMergePolicy.verifiedCreditAliases(items, retained: results, using: provider)
        while ownsSearch() {
            let revision = resultsRevision
            // Optional credits must never turn an already usable title page
            // into an error, even if their merge is cancelled.
            let merged = try? await deferredCreditAssembly(items, results, resultIDCache, aliases)
            guard ownsSearch() else { return }
            guard resultsRevision == revision else { continue }
            guard let merged else { return }
            updatePagedSpotlight(adding: merged.additions, artworkUpdates: merged.artworkUpdates, sort: .popularityDesc)
            retireSpellingSuggestionIfMatched(in: merged.additions)
            resultIDCache.formUnion(merged.newIDs)
            indexAppendedResults(merged.additions, after: results.count)
            shouldRebuildResultIDCache = false
            results = merged.rows
            // Credits don't own the catalog's cursor, viewport or retry state.
            totalResults = max(totalResults, results.count)
            return
        }
    }

    private nonisolated static func locallyFilteredSearchItems(
        _ items: [MediaPreview],
        selectedType: MediaType?,
        year: Int?,
        yearRangePreset: YearRangePreset?
    ) -> [MediaPreview] {
        // A range preset never reaches the provider: `YearRangePreset.filterYear` is
        // always nil and selecting a preset clears `yearFilter`, so this local pass is
        // the only thing enforcing it. It must run whether or not a type is selected.
        if let yearRangePreset {
            return TitleSearchQueryPolicy.items(items, matchingType: selectedType, releaseYears: yearRangePreset.yearRange)
        }

        // Keep undated results that a typed provider query already matched,
        // but never let contrary date metadata through. YAWF filters its raw
        // pages more strictly because its text endpoint does not take a year.
        return TitleSearchQueryPolicy.items(items, matchingType: selectedType, year: year,
            admitsUndatedForYear: selectedType != nil)
    }

    private nonisolated static func enrichedSearchResult(
        service: any MetadataProvider,
        query: String,
        type: MediaType?,
        page: Int,
        year: Int?,
        requiredTitleYear: Int? = nil,
        rangePreset: YearRangePreset?,
        language: String?,
        requiresIMDbRatings: Bool,
        titleLookup: TitleSearchQueryPolicy.Lookup? = nil,
        continuationSource: MetadataTitleSearchSource? = nil,
        skipsPersonCredits: Bool = false
    ) async throws -> MetadataSearchResult {
        let primary: MetadataSearchResult
        if let titleLookup { primary = titleLookup.result }
        else if let continuationSource {
            primary = try await service.continueTitleSearch(query: query, type: type, page: page, year: year,
                                                           language: language, source: continuationSource)
        }
        else {
            primary = try await service.search(query: query, type: type, page: page, year: year, language: language)
        }

        let merged: MetadataSearchResult
        if requiredTitleYear == nil, !skipsPersonCredits, includesPersonCredits(service: service, page: page, titleLookup: titleLookup,
                                                      requiresIMDbRatings: requiresIMDbRatings),
           let personCredits = try? await service.searchPersonCredits(
               query: query,
               type: type,
               page: page
           ) {
            var eligibleCredits = personCredits
            eligibleCredits.items = locallyFilteredPersonCredits(personCredits.items, selectedType: type, year: year, yearRangePreset: rangePreset)
            merged = SearchResultMergePolicy.merge(primary: primary, secondary: eligibleCredits)
        } else {
            merged = primary
        }

        var enriched = merged
        // Discard rows outside the local filters before requesting any
        // detail ratings. An empty lookahead page should only cost one call.
        enriched.items = locallyFilteredSearchItems(
            merged.items, selectedType: type, year: year, yearRangePreset: rangePreset
        )
        if let requiredTitleYear { enriched.items = enriched.items.filter { $0.year == requiredTitleYear } }
        if requiresIMDbRatings, service.capabilities.suppliesIMDbRatings {
            enriched.items = try await previewsEnrichedWithIMDbRatings(enriched.items, service: service)
        }
        return enriched
    }

    private nonisolated static func locallyFilteredPersonCredits(_ items: [MediaPreview], selectedType: MediaType?,
                                                                 year: Int?, yearRangePreset: YearRangePreset?) -> [MediaPreview] {
        let typed = TitleSearchQueryPolicy.items(items, matchingType: selectedType)
        // Unlike typed title search, a filmography never receives the year filter.
        return locallyFilteredSearchItems(typed, selectedType: nil, year: year, yearRangePreset: yearRangePreset)
    }

    private nonisolated static func includesPersonCredits(service: any MetadataProvider, page: Int,
                                                          titleLookup: TitleSearchQueryPolicy.Lookup?,
                                                          requiresIMDbRatings: Bool) -> Bool {
        // Don't send another request to the unavailable primary catalog.
        if case .primaryCatalog? = titleLookup?.result.titleSearchCoverageIssue { return false }
        // A composite provider can append dozens of TMDb person-credit rows.
        // Never turn an explicit OMDb rating sort into a large detail fan-out.
        return page == 1 && titleLookup?.isExactIdentityMatch != true && service.supportsPersonCreditSearch
            && !(requiresIMDbRatings && service.capabilities.suppliesIMDbRatings)
    }

    /// Outcome of one row's rating lookup. All fields are `Sendable` so this can cross a
    /// task-group boundary; the failure is carried as text rather than as `any Error`
    /// because `Error` is not `Sendable`.
    private struct RatingEnrichmentOutcome: Sendable {
        let index: Int
        let preview: MediaPreview
        /// True when the provider gave a definitive answer — including "no such title".
        let providerAnswered: Bool
        /// Set when the lookup failed for a reason that says nothing about the title itself.
        let failureDescription: String?
    }

    /// Search rows arrive without ratings. Hydrate only an explicitly rating-sorted page, in
    /// small batches, through the configured provider so its persistent cache and in-flight
    /// request coalescing remain effective.
    ///
    /// Failure handling is deliberately *partial*. A single lookup failing says nothing about
    /// the other rows, and a page is now up to 20 catalog rows needing 20+ detail requests, so
    /// throwing on the first failure meant one flaky request blanked an otherwise complete,
    /// readable page and showed "Search failed."
    ///
    /// The original intent — never present a rating sort that did not actually happen — is
    /// kept, just measured over the whole page instead of per row: if the provider answered
    /// for no row at all and at least one of those failures was a hard one (auth, quota,
    /// transport), the sort genuinely did not happen and the error is surfaced. A "no such
    /// title" answer still counts as answered, so a page of genuinely unrated titles renders
    /// unrated rather than erroring, exactly as before.
    private nonisolated static func previewsEnrichedWithIMDbRatings(
        _ previews: [MediaPreview],
        service: any MetadataProvider
    ) async throws -> [MediaPreview] {
        guard previews.contains(where: { $0.imdbRating == nil }) else { return previews }

        var enriched = previews
        var startIndex = previews.startIndex
        var answeredCount = 0
        var firstHardFailure: String?

        while startIndex < previews.endIndex {
            try Task.checkCancellation()
            let endIndex = min(
                startIndex + SearchFilterCapabilityPolicy.maximumRatingEnrichmentConcurrency,
                previews.endIndex
            )
            let batch = await withTaskGroup(of: RatingEnrichmentOutcome.self) { group in
                for index in startIndex..<endIndex {
                    let preview = previews[index]
                    group.addTask {
                        guard !Task.isCancelled, preview.imdbRating == nil else {
                            return RatingEnrichmentOutcome(
                                index: index,
                                preview: preview,
                                providerAnswered: true,
                                failureDescription: nil
                            )
                        }

                        do {
                            let detail = try await service.getDetail(
                                id: preview.id,
                                type: preview.type
                            )
                            guard !Task.isCancelled else {
                                return RatingEnrichmentOutcome(
                                    index: index,
                                    preview: preview,
                                    providerAnswered: true,
                                    failureDescription: nil
                                )
                            }
                            var hydrated = preview
                            hydrated.imdbRating = detail.imdbRating
                            if hydrated.year == nil { hydrated.year = detail.year }
                            if hydrated.posterPath == nil { hydrated.posterPath = detail.posterPath }
                            if hydrated.backdropPath == nil { hydrated.backdropPath = detail.backdropPath }
                            return RatingEnrichmentOutcome(
                                index: index,
                                preview: hydrated,
                                providerAnswered: true,
                                failureDescription: nil
                            )
                        } catch {
                            // A title can disappear between the catalog page and its detail,
                            // and a catalog id can be unresolvable by the rating authority.
                            // Both are answers about that row, not evidence the sort broke.
                            let expectedMiss = Self.isExpectedRatingMiss(error)
                            return RatingEnrichmentOutcome(
                                index: index,
                                preview: preview,
                                providerAnswered: expectedMiss,
                                failureDescription: expectedMiss ? nil : error.localizedDescription
                            )
                        }
                    }
                }

                var results: [RatingEnrichmentOutcome] = []
                results.reserveCapacity(endIndex - startIndex)
                for await result in group {
                    results.append(result)
                }
                return results
            }

            try Task.checkCancellation()
            for outcome in batch {
                enriched[outcome.index] = outcome.preview
                if outcome.providerAnswered { answeredCount += 1 }
                if firstHardFailure == nil { firstHardFailure = outcome.failureDescription }
            }
            startIndex = endIndex
        }

        if answeredCount == 0, let firstHardFailure {
            throw SearchRatingEnrichmentError.ratingsUnavailable(reason: firstHardFailure)
        }

        return enriched
    }

    /// Distinguishes "this title has no rating" from "we could not ask".
    private nonisolated static func isExpectedRatingMiss(_ error: any Error) -> Bool {
        if let omdbError = error as? OMDbError, case .notFound = omdbError {
            return true
        }
        if let providerError = error as? MetadataProviderError,
           case .unsupportedIdentifier = providerError {
            return true
        }
        return false
    }

    /// The search field's clear action is the same as erasing its draft.
    /// Filter reset remains a separate action.
    func clearSearchText() {
        queryDraft = ""
    }

    func clear() {
        matchedTitleQuery = nil
        titleSearchFilterConflict = nil
        matchedTitleSearchRoute = nil
        cancelInFlightWork()
        searchGeneration += 1
        isSearchPaginationContext = false

        // Reset the query pair without triggering empty-query browse/search side-effects.
        isHandlingEmptyQueryDraft = true
        query = ""
        queryDraft = ""
        isHandlingEmptyQueryDraft = false

        isSearching = false
        hasQueryText = false
        hasAttemptedTextSearch = false
        submittedQuery = ""
        replaceResults([])
        currentPage = 1
        totalPages = 1
        setSelectedGenreState(nil)
        activeMoodCard = nil
        clearAIRecommendations()
        error = nil
        yearFilter = nil
        yearRangePreset = nil
        languageFilters = ["en-US"]
        browseOriginalLanguage = nil
        sortOption = .popularityDesc
        isLoadingMore = false
        lastPaginationTime = nil
        scrollToTopTrigger += 1
    }

    /// Resets filters to the current feed's defaults and refreshes that feed.
    func clearAllFilters() {
        cancelInFlightWork()
        leftDuringCatalogRequest = false
        leftDuringPhrase = false
        searchGeneration += 1
        aiRecommendations = []
        aiError = nil
        isLoadingAI = false
        sortOption = queryDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? Self.defaultMoodSort(activeMoodCard) : .popularityDesc
        yearFilter = nil
        yearRangePreset = nil
        languageFilters = ["en-US"]
        browseOriginalLanguage = nil
        minimumRating = nil
        error = nil
        if selectedGenre != nil {
            selectGenre(nil)
        } else {
            requery()
        }
    }

    // MARK: - Genre Loading & Browsing

    func loadGenres() {
        guard let service = metadataService else { return }
        if hasDeclaredMetadataCapabilities,
           !metadataCapabilities.supportsGenreFiltering {
            genreLoadTask?.cancel()
            genreLoadTask = nil
            genreLoadTaskType = nil
            genres = []
            return
        }
        let type = selectedType ?? .movie

        // Return cached genres if available.
        if let cached = genreCacheByType[type] {
            genres = cached
            return
        }

        // If this exact type is already loading, keep the in-flight request instead of
        // cancel/restarting it (which can happen when the filter sheet is reopened quickly).
        if genreLoadTask != nil, genreLoadTaskType == type {
            return
        }

        genreLoadTask?.cancel()
        genreLoadGeneration += 1
        let generation = genreLoadGeneration
        genres = []
        genreLoadTaskType = type
        genreLoadTask = Task { [weak self] in
            do {
                let loadedGenres = try await service.getGenres(type: type)
                guard !Task.isCancelled, let self, self.genreLoadGeneration == generation else { return }
                self.genreCacheByType[type] = loadedGenres

                // Only publish into the currently displayed list when the loaded type is
                // still active; otherwise keep it warm in cache for later.
                if (self.selectedType ?? .movie) == type {
                    self.genres = loadedGenres
                }
            } catch {
                guard !Task.isCancelled, let self, self.genreLoadGeneration == generation else { return }
                if (self.selectedType ?? .movie) == type {
                    self.genres = []
                }
                let message = SearchErrorPresentationPolicy.displayMessage(for: error)
                Self.logger.error("Genre load failed for \(type.rawValue, privacy: .public): \(message, privacy: .private)")
            }

            guard let self, self.genreLoadTaskType == type, self.genreLoadGeneration == generation else { return }
            self.genreLoadTask = nil
            self.genreLoadTaskType = nil
        }
    }

    func selectGenre(_ genre: Genre?, preservingActiveMoodCard: Bool = false) {
        if genre != nil,
           hasDeclaredMetadataCapabilities,
           !metadataCapabilities.supportsGenreFiltering {
            setSelectedGenreState(nil)
            return
        }

        let preservedMoodCard = preservingActiveMoodCard || activeMoodCard?.isSpecialCard == true ? activeMoodCard : nil
        if let genre {
            if !preservingActiveMoodCard {
                activeMoodCard = nil
            }
            setSelectedGenreState(genre)
            browseGenre(genre, updateSelectedGenre: false)
        } else {
            setSelectedGenreState(nil)
            handleClearedGenreSelection(preservedMoodCard: preservedMoodCard)
        }
    }

    private func setSelectedGenreState(_ genre: Genre?) {
        isApplyingSelectedGenreState = true
        selectedGenre = genre
        isApplyingSelectedGenreState = false
    }

    private func handleExternalSelectedGenreChange() {
        if let selectedGenre {
            if hasDeclaredMetadataCapabilities,
               !metadataCapabilities.supportsGenreFiltering {
                setSelectedGenreState(nil)
                return
            }
            if activeMoodCard?.isSpecialCard == true {
                return
            }

            activeMoodCard = nil
            browseGenre(selectedGenre, updateSelectedGenre: false)
        } else {
            let preservedMoodCard = activeMoodCard?.isSpecialCard == true ? activeMoodCard : nil
            handleClearedGenreSelection(preservedMoodCard: preservedMoodCard)
        }
    }

    private func handleClearedGenreSelection(preservedMoodCard: ExploreMoodCard?) {
        activeMoodCard = preservedMoodCard
        clearAIRecommendations()

        // Clear genre selection — if there's a text query, re-search; otherwise clear results
        let trimmed = queryDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            search()
        } else if let preservedMoodCard {
            loadMoodCard(preservedMoodCard)
        } else {
            searchTask?.cancel()
            loadMoreTask?.cancel()
            isSearching = false
            isLoadingMore = false
            lastPaginationTime = nil
            searchGeneration += 1
            scrollToTopTrigger += 1
            replaceResults([])
            currentPage = 1
            totalPages = 1
            error = nil
            refreshExplorePhaseIfNeeded()
        }
    }

    func browseGenre(_ genre: Genre) {
        if hasDeclaredMetadataCapabilities,
           !metadataCapabilities.supportsGenreFiltering {
            setSelectedGenreState(nil)
            return
        }
        browseGenre(genre, updateSelectedGenre: true)
    }

    private func browseGenre(_ genre: Genre, updateSelectedGenre: Bool, retainingCatalogRows: Bool = false) {
        guard !hasDeclaredMetadataCapabilities || metadataCapabilities.supportsGenreFiltering else {
            setSelectedGenreState(nil)
            return
        }

        if updateSelectedGenre, selectedGenre != genre {
            setSelectedGenreState(genre)
        }

        clearAIRecommendations()
        debounceTask?.cancel()
        debounceTask = nil
        let generation = beginDiscoveryFirstPage(retainingCatalogRows: retainingCatalogRows)
        let type = selectedType ?? .movie
        let request = discoveryFilters(genre: genre, card: activeMoodCard)
        let originalGenreType = selectedGenreType ?? type
        let needsGenreRemap = activeMoodCard?.isSpecialCard == true && originalGenreType != type
        if needsGenreRemap { loadGenres() }
        let genreLookup = needsGenreRemap && genreLoadTaskType == type ? genreLoadTask : nil

        guard let service = metadataService else {
            replaceResults([])
            totalPages = 1
            error = .metadataSetupRequired(feature: "Search")
            isSearching = false
            refreshExplorePhaseIfNeeded()
            return
        }

        searchTask = Task { [weak self] in
            do {
                var filters = request
                if needsGenreRemap {
                    await genreLookup?.value
                    guard !Task.isCancelled, let self, self.searchGeneration == generation,
                          (self.selectedType ?? .movie) == type else { return }
                    guard let available = self.genreCacheByType[type] else {
                        throw AppError.unknown("Couldn’t check genres for this catalog. Retry to keep your genre filter.")
                    }
                    guard let remapped = Self.remapReleaseGenre(genre, from: originalGenreType, to: type, in: available) else {
                        self.unavailableReleaseGenre = genre
                        self.isSearching = false
                        return
                    }
                    self.setSelectedGenreState(remapped)
                    filters.genreId = remapped.id
                }
                let result = try await service.discover(type: type, filters: filters)
                guard !Task.isCancelled, let self, self.searchGeneration == generation else { return }
                if retainingCatalogRows {
                    self.scrollToTopTrigger += 1
                    self.currentPage = 1
                }
                self.replaceResults(result.items)
                self.totalPages = result.totalPages
                self.totalResults = result.totalResults
                self.isSearching = false
            } catch {
                guard !Task.isCancelled, let self, self.searchGeneration == generation else { return }
                if !retainingCatalogRows { self.replaceResults([]) }
                self.error = AppError(error, fallback: .network(.transport("Genre browse failed.")))
                self.isSearching = false
            }
        }
    }

    // MARK: - Mood Card Selection

    func selectMoodCard(_ card: ExploreMoodCard) {
        loadMoodCard(card, resetsSort: true)
    }

    private static func defaultMoodSort(_ card: ExploreMoodCard?) -> DiscoverFilters.SortOption {
        card?.isNewReleases == true ? .releaseDateDesc : .popularityDesc
    }

    private func loadMoodCard(_ card: ExploreMoodCard, resetsSort: Bool = false, retainingCatalogRows: Bool = false) {
        if hasDeclaredMetadataCapabilities,
           !SearchFilterCapabilityPolicy.supports(
               moodCard: card,
               capabilities: metadataCapabilities
           ) {
            if activeMoodCard?.id == card.id {
                activeMoodCard = nil
            }
            return
        }

        let type = selectedType ?? .movie
        activeMoodCard = card

        if card.isNewReleases || card.isFutureReleases {
            // Apply a lane default on entry, not on refresh, Retry, or a type change.
            if resetsSort { sortOption = Self.defaultMoodSort(card) }
            discoverMoodCard(type: type, card: card, retainingCatalogRows: retainingCatalogRows)
        } else {
            // Regular genre card — date-limited to today via browseGenre
            let genreId = type == .series ? card.tvGenreId : card.movieGenreId
            let genre = Genre(id: genreId, name: card.title)
            selectGenre(genre, preservingActiveMoodCard: true)
        }
    }

    /// Shared discover call for special mood cards (New Releases, Future Releases).
    private func discoverMoodCard(
        type: MediaType,
        card: ExploreMoodCard,
        retainingCatalogRows: Bool
    ) {
        clearAIRecommendations()
        setSelectedGenreState(nil)

        debounceTask?.cancel()
        debounceTask = nil
        let generation = beginDiscoveryFirstPage(retainingCatalogRows: retainingCatalogRows)
        let filters = discoveryFilters(genre: nil, card: card)
        let errorMessage = card.isNewReleases ? "Failed to load new releases." : "Failed to load upcoming releases."

        guard let service = metadataService else {
            replaceResults([])
            totalPages = 1
            error = .metadataSetupRequired(feature: "Search")
            isSearching = false
            refreshExplorePhaseIfNeeded()
            return
        }

        searchTask = Task { [weak self] in
            do {
                let result = try await service.discover(type: type, filters: filters)
                guard !Task.isCancelled, let self, self.searchGeneration == generation else { return }
                if retainingCatalogRows {
                    self.scrollToTopTrigger += 1
                    self.currentPage = 1
                }
                self.replaceResults(result.items)
                self.totalPages = result.totalPages
                self.totalResults = result.totalResults
                self.isSearching = false
            } catch {
                guard !Task.isCancelled, let self, self.searchGeneration == generation else { return }
                if !retainingCatalogRows { self.replaceResults([]) }
                self.error = AppError(error, fallback: .network(.transport(errorMessage)))
                self.isSearching = false
            }
        }
    }

    private func beginDiscoveryFirstPage(retainingCatalogRows: Bool) -> Int {
        searchTask?.cancel()
        loadMoreTask?.cancel()
        isLoadingMore = false
        lastPaginationTime = nil
        isSearchPaginationContext = false
        unavailableReleaseGenre = nil
        searchGeneration += 1
        isSearching = true
        error = nil
        if !retainingCatalogRows {
            // Clear rows together with their cursor. Otherwise a canceled
            // first page looks like a delivered feed on return, and page two
            // of the new feed can be appended to the old posters.
            replaceResults([])
            totalResults = 0
            totalPages = 1
            currentPage = 1
            scrollToTopTrigger += 1
        }
        return searchGeneration
    }

    func handleSelectedTypeChange() {
        clearAIRecommendations()
        loadGenres()

        if let card = activeMoodCard {
            let trimmedQuery = queryDraft.trimmingCharacters(in: .whitespacesAndNewlines)

            if !trimmedQuery.isEmpty {
                if !card.isSpecialCard {
                    activeMoodCard = nil
                    setSelectedGenreState(nil)
                }

                search(queryText: trimmedQuery)
                return
            }

            if card.isSpecialCard {
                if let genre = selectedGenre {
                    browseGenre(genre, updateSelectedGenre: false)
                } else {
                    loadMoodCard(card)
                }
                return
            }

            let type = selectedType ?? .movie
            if let cachedGenres = genreCacheByType[type], !card.isSpecialCard {
                let nextGenreID = type == .series ? card.tvGenreId : card.movieGenreId
                let nextGenreName = card.title

                if let remappedGenre = cachedGenres.first(where: { $0.id == nextGenreID }) {
                    selectGenre(remappedGenre, preservingActiveMoodCard: true)
                    return
                }

                if let remappedByName = Self.remapGenre(
                    Genre(id: nextGenreID, name: nextGenreName),
                    in: cachedGenres
                ) {
                    selectGenre(remappedByName, preservingActiveMoodCard: true)
                    return
                }

                activeMoodCard = nil
                setSelectedGenreState(nil)
                let trimmed = queryDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    search(queryText: trimmed)
                } else {
                    searchTask?.cancel()
                    loadMoreTask?.cancel()
                    isSearching = false
                    isLoadingMore = false
                    lastPaginationTime = nil
                    searchGeneration += 1
                    scrollToTopTrigger += 1
                    replaceResults([])
                    currentPage = 1
                    totalPages = 1
                    error = nil
                    refreshExplorePhaseIfNeeded()
                }
                return
            }

            // If we don't have genres cached yet for the new type, keep behavior
            // consistent and re-run the selected mood card flow.
            loadMoodCard(card)
            return
        }

        guard let currentGenre = selectedGenre else {
            requery()
            return
        }

        let type = selectedType ?? .movie
        if let cachedGenres = genreCacheByType[type],
           let remappedGenre = Self.remapGenre(currentGenre, in: cachedGenres) {
            selectGenre(remappedGenre)
            return
        }

        // Fallback: clear stale genre context so we don't keep querying a genre lane
        // that doesn't exist for the newly selected type.
        activeMoodCard = nil
        setSelectedGenreState(nil)

        let trimmed = queryDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            search(queryText: trimmed)
        } else {
            searchTask?.cancel()
            loadMoreTask?.cancel()
            isSearching = false
            isLoadingMore = false
            lastPaginationTime = nil
            searchGeneration += 1
            scrollToTopTrigger += 1
            replaceResults([])
            currentPage = 1
            totalPages = 1
            error = nil
            refreshExplorePhaseIfNeeded()
        }
    }

    nonisolated static func remapGenre(_ genre: Genre, in availableGenres: [Genre]) -> Genre? {
        if let byID = availableGenres.first(where: { $0.id == genre.id }) {
            return byID
        }

        return availableGenres.first(where: {
            $0.name.compare(genre.name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        })
    }

    private static func remapReleaseGenre(_ genre: Genre, from source: MediaType,
                                          to destination: MediaType, in available: [Genre]) -> Genre? {
        if let byName = available.first(where: {
            $0.name.compare(genre.name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }) { return byName }

        // Use the same verified pairs as Explore’s genre cards. Some pairs
        // become ambiguous in reverse; don’t choose a different genre silently.
        let matches = Set(ExploreGenreCatalog.cards.compactMap { card -> Int? in
            guard !card.isSpecialCard,
                  (source == .series ? card.tvGenreId : card.movieGenreId) == genre.id else { return nil }
            let target = destination == .series ? card.tvGenreId : card.movieGenreId
            return target == genre.id ? nil : target
        })
        guard matches.count == 1, let id = matches.first else { return nil }
        return available.first { $0.id == id }
    }

    func removeUnavailableReleaseGenre(_ genre: Genre) {
        guard unavailableReleaseGenre == genre, selectedGenre == genre,
              activeMoodCard?.isSpecialCard == true, !isShowingTitleSearch else { return }
        selectGenre(nil)
    }

    // MARK: - Sort Option

    func applySortOption(_ option: DiscoverFilters.SortOption) {
        sortOption = hasDeclaredMetadataCapabilities
            ? SearchFilterCapabilityPolicy.normalizedDraft(
                SearchFilterDraft(sortOption: option),
                for: metadataCapabilities
            ).sortOption
            : option
        requery()
    }

    func applyYearFilter(_ year: Int?) {
        yearFilter = hasDeclaredMetadataCapabilities && !metadataCapabilities.supportsYearFiltering
            ? nil
            : year
        yearRangePreset = nil
        requery()
    }

    /// Applies a year range preset, mapping it to the appropriate year filter.
    func applyYearRangePreset(_ preset: YearRangePreset?) {
        if hasDeclaredMetadataCapabilities,
           !metadataCapabilities.supportsYearFiltering {
            yearRangePreset = nil
            yearFilter = nil
            requery()
            return
        }

        if let preset {
            if yearRangePreset == preset {
                // Toggle off
                yearRangePreset = nil
                yearFilter = nil
            } else {
                yearRangePreset = preset
                yearFilter = nil
            }
        } else {
            yearRangePreset = nil
            yearFilter = nil
        }
        requery()
    }

    func applyLanguageFilters(_ languages: Set<String>) {
        if hasDeclaredMetadataCapabilities,
           !metadataCapabilities.supportsOriginalLanguageFiltering {
            let didChange = languageFilters != [Self.defaultLanguageCode]
            languageFilters = [Self.defaultLanguageCode]
            if didChange { requery() }
            return
        }

        let nextSelection = normalizedAppliedLanguageSelection(languages)
        guard nextSelection != languageFilters else { return }

        languageFilters = nextSelection
        requery()
    }

    func toggleLanguage(_ code: String) {
        if hasDeclaredMetadataCapabilities,
           !metadataCapabilities.supportsOriginalLanguageFiltering {
            languageFilters = [Self.defaultLanguageCode]
            return
        }

        if code == Self.defaultLanguageCode {
            if languageFilters == [Self.defaultLanguageCode] {
                languageFilters = []
            } else {
                languageFilters = [Self.defaultLanguageCode]
            }
        } else if languageFilters.contains(code) {
            languageFilters.remove(code)
            if languageFilters.isEmpty {
                languageFilters = [Self.defaultLanguageCode]
            }
        } else {
            if languageFilters == [Self.defaultLanguageCode] {
                languageFilters.removeAll()
            }
            languageFilters.insert(code)
        }
        requery()
    }

    func applyFilterDraft(_ draft: SearchFilterDraft) {
        let capabilityDraft = hasDeclaredMetadataCapabilities
            ? SearchFilterCapabilityPolicy.normalizedDraft(draft, for: metadataCapabilities)
            : draft
        let draftLanguages = normalizedAppliedLanguageSelection(capabilityDraft.selectedLanguages)
        let originalLanguage = capabilityDraft.selectedOriginalLanguage.flatMap { code in
            DiscoverCollectionFilterDraft.languages.contains { $0.code == code } ? code : nil
        }
        let yearPreset = capabilityDraft.selectedYearRangePreset
        let stateChanged =
            sortOption != capabilityDraft.sortOption ||
            yearFilter != capabilityDraft.selectedYear ||
            yearRangePreset != yearPreset ||
            languageFilters != draftLanguages ||
            browseOriginalLanguage != originalLanguage ||
            selectedGenre != capabilityDraft.selectedGenre ||
            minimumRating != capabilityDraft.selectedMinimumRating

        guard stateChanged else { return }

        sortOption = capabilityDraft.sortOption
        yearFilter = capabilityDraft.selectedYear
        yearRangePreset = yearPreset
        languageFilters = draftLanguages
        browseOriginalLanguage = originalLanguage
        minimumRating = capabilityDraft.selectedMinimumRating

        if selectedGenre != capabilityDraft.selectedGenre {
            // In a release feed, genre narrows the same date window. A
            // separate genre card remains a navigation destination.
            let preservesSpecialMood = activeMoodCard?.isSpecialCard == true
                && (capabilityDraft.selectedGenre == nil
                    || queryDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if !preservesSpecialMood {
                activeMoodCard = nil
            }
            selectGenre(capabilityDraft.selectedGenre, preservingActiveMoodCard: preservesSpecialMood)
            return
        }

        requery()
    }

    private func normalizedAppliedLanguageSelection(_ languages: Set<String>) -> Set<String> {
        let normalized = Set(languages.filter { !$0.isEmpty })
        return normalized.isEmpty ? [Self.defaultLanguageCode] : normalized
    }

    private func discoveryFilters(genre: Genre?, card: ExploreMoodCard?) -> DiscoverFilters {
        let window = genreBrowseDateWindow(for: card)
        return DiscoverFilters(genreId: genre?.id, year: yearFilter, minRating: minimumRating,
            sortBy: sortOption, language: primaryLanguage,
            releaseDateGte: window.gte, releaseDateLte: window.lte, originalLanguage: originalLanguageCode)
    }

    private func genreBrowseDateWindow(for card: ExploreMoodCard?) -> (gte: String?, lte: String?) {
        if hasDeclaredMetadataCapabilities,
           !metadataCapabilities.supportsReleaseDateRangeFiltering {
            return (nil, nil)
        }

        if let card, card.isNewReleases {
            return dateWindowConstrainedByYearPreset(
                gte:
                DiscoverFilters.dateString(daysFromNow: -90),
                lte: DiscoverFilters.todayString()
            )
        }

        if let card, card.isFutureReleases {
            return dateWindowConstrainedByYearPreset(
                gte:
                DiscoverFilters.dateString(daysFromNow: 1),
                lte: DiscoverFilters.dateString(daysFromNow: 365)
            )
        }

        // Date-limit regular genre browsing so future/unannounced content does not appear.
        return dateWindowConstrainedByYearPreset(gte: nil, lte: DiscoverFilters.todayString())
    }

    private func dateWindowConstrainedByYearPreset(
        gte: String?,
        lte: String?
    ) -> (gte: String?, lte: String?) {
        guard let preset = yearRangePreset else { return (gte, lte) }
        let presetWindow = preset.releaseDateWindow
        let constrainedGTE = gte.map { max($0, presetWindow.gte) } ?? presetWindow.gte
        let constrainedLTE = lte.map { min($0, presetWindow.lte) } ?? presetWindow.lte
        return (constrainedGTE, constrainedLTE)
    }

    private func reloadRetainedCatalog() {
        guard !isSearching else { return }
        // The draft can be a different, unsubmitted title. Refresh only the
        // feed whose previous results are still visible.
        if isSearchPaginationContext, !submittedQuery.isEmpty {
            search(queryText: submittedQuery, updatesDraft: false)
        } else if let genre = selectedGenre {
            browseGenre(genre, updateSelectedGenre: false, retainingCatalogRows: true)
        } else if let card = activeMoodCard, card.isSpecialCard {
            loadMoodCard(card, retainingCatalogRows: true)
        }
    }

    /// Re-executes the current query or genre browse with the updated filters.
    func requery() {
        let trimmedQuery = queryDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedQuery.isEmpty {
            search(queryText: trimmedQuery)
            return
        }

        if let card = activeMoodCard, !card.isSpecialCard {
            if let genre = selectedGenre {
                browseGenre(genre, updateSelectedGenre: false)
            } else {
                loadMoodCard(card)
            }
            return
        }

        if let genre = selectedGenre {
            browseGenre(genre)
        } else if let card = activeMoodCard, card.isSpecialCard {
            let trimmedQuery = queryDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedQuery.isEmpty {
                loadMoodCard(card)
                return
            }

            search()
        } else {
            let trimmed = queryDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                search()
            }
        }
    }

    private func preferredLanguageCode(in selection: Set<String>) -> String? {
        guard !selection.isEmpty else { return nil }

        let prioritizedKnownCodes = SearchLanguageOption.common.map(\.code)
        if let preferred = prioritizedKnownCodes.first(where: { selection.contains($0) && $0 != Self.defaultLanguageCode }) {
            return preferred
        }

        if selection == [Self.defaultLanguageCode] {
            return nil
        }

        if let fallback = selection.first(where: { $0 != Self.defaultLanguageCode }) {
            return fallback
        }

        return nil
    }

    // MARK: - Recent Searches

    func recordRecentSearch(_ term: String, using settings: any SearchSettingsStorage) {
        guard recentSearchHistoryAccess == .available else { return }
        addRecentSearch(term)
        saveRecentSearches(to: settings)
    }

    func invalidateRecentSearchPrivacy() {
        recentSearchLoadID &+= 1
        recentSearchSaveID &+= 1
        recentSearchSaveTask?.cancel()
        recentSearchSaveTask = nil
        recentSearchAuthority = nil
        recentSearchHistoryAccess = .checking
        recentSearchSaveFailed = false
        recentSearches = []
    }

    func addRecentSearch(_ term: String) {
        let query = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, let trimmed = TitleSearchQueryPolicy.recentSearchText(for: query) else { return }
        recentSearches.removeAll { $0.lowercased() == trimmed.lowercased() }
        recentSearches.insert(trimmed, at: 0)
        if recentSearches.count > Self.maxRecentSearchCount {
            recentSearches = Array(recentSearches.prefix(Self.maxRecentSearchCount))
        }
    }

    func removeRecentSearch(_ term: String) {
        recentSearches.removeAll { $0 == term }
    }

    func clearRecentSearches() {
        recentSearches = []
    }

    func loadRecentSearches(from settingsManager: any SearchSettingsStorage) {
        Task { @MainActor [weak self] in
            await self?.loadRecentSearchesSync(from: settingsManager)
        }
    }

    func loadRecentSearchesAndAwait(from settingsManager: any SearchSettingsStorage) async {
        await loadRecentSearchesSync(from: settingsManager)
    }

    private func loadRecentSearchesSync(from settingsManager: any SearchSettingsStorage) async {
        recentSearchLoadID &+= 1
        let readID = recentSearchLoadID
        let generation = recentSearchMutationGeneration
        // A new browser window after playback must not read pre-edit history
        // while a removal or Clear All is still committing on the old window.
        await recentSearchSaveTask?.value
        func isCurrent() -> Bool {
            !Task.isCancelled && generation == recentSearchMutationGeneration && readID == recentSearchLoadID
        }
        guard isCurrent() else { return }
        do {
            let snapshot = try await settingsManager.recentSearchHistorySnapshot()
            guard isCurrent() else { return }
            guard case .available(let json, let authority) = snapshot else {
                recentSearchAuthority = nil
                recentSearchHistoryAccess = .guest
                recentSearchSaveFailed = false
                recentSearches = []
                return
            }
            if recentSearchSaveFailed && recentSearchAuthority == authority {
                recentSearchHistoryAccess = .available
                return
            }
            recentSearchSaveFailed = false
            recentSearchAuthority = authority
            let loadedTerms = try json.map { try JSONDecoder().decode([String].self, from: Data($0.utf8)) } ?? []
            var normalizedTerms: [String] = []
            var seen: Set<String> = []
            normalizedTerms.reserveCapacity(loadedTerms.count)

            for rawTerm in loadedTerms {
                let trimmedTerm = rawTerm.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmedTerm.isEmpty { continue }

                let normalized = trimmedTerm.lowercased()
                if seen.contains(normalized) { continue }

                seen.insert(normalized)
                normalizedTerms.append(trimmedTerm)
                if normalizedTerms.count >= Self.maxRecentSearchCount { break }
            }

            recentSearches = normalizedTerms
            recentSearchHistoryAccess = .available
        } catch is CancellationError {
            return
        } catch {
            guard isCurrent() else { return }
            recentSearchHistoryAccess = .unavailable
            // Keep an unsaved edit private until a fresh read confirms its
            // authority; a transient read failure is not another Clear All.
            if !recentSearchSaveFailed { recentSearches = [] }
            let message = SearchErrorPresentationPolicy.displayMessage(for: error)
            Self.logger.error("Recent search load failed: \(message, privacy: .private)")
        }
    }

    @discardableResult
    func saveRecentSearches(to settingsManager: any SearchSettingsStorage) -> Task<Void, Never>? {
        guard recentSearchHistoryAccess == .available else { return nil }
        let searches = recentSearches
        let authority = recentSearchAuthority
        recentSearchSaveID &+= 1
        let writeID = recentSearchSaveID
        let previousSave = recentSearchSaveTask
        let task = Task { @MainActor [weak self] in
            // Preserve invocation order even when an earlier settings write
            // suspends. Otherwise a slow stale write can finish last and erase
            // the user's newer recent-search list.
            await previousSave?.value
            guard !Task.isCancelled, let self, self.recentSearchAuthority == authority else { return }
            do {
                let data = try JSONEncoder().encode(searches)
                let saved = try await settingsManager.saveRecentSearchHistory(String(decoding: data, as: UTF8.self), authority: authority)
                guard !Task.isCancelled, self.recentSearchSaveID == writeID else { return }
                self.recentSearchSaveTask = nil
                self.recentSearchSaveFailed = false
                if !saved {
                    self.invalidateRecentSearchPrivacy()
                    await self.loadRecentSearchesSync(from: settingsManager)
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, self.recentSearchSaveID == writeID else { return }
                self.recentSearchSaveTask = nil
                self.recentSearchSaveFailed = true
                let message = SearchErrorPresentationPolicy.displayMessage(for: error)
                Self.logger.error("Recent search save failed: \(message, privacy: .private)")
            }
        }
        recentSearchSaveTask = task
        return task
    }

    // MARK: - Pagination Trigger

    /// Number of items from the end of the results list that should trigger a `loadMore()` call.
    static let paginationTriggerThreshold = 5

    /// Returns true if the item at the given ID is near the end of the results list.
    /// Use settled viewport targets. Check only the bounded tail, not every result.
    func shouldTriggerPagination(for itemID: String) -> Bool {
        // Reappearing tail cells (including after playback) must not silently
        // retry a failed page or drain a catalog after the lookahead budget.
        guard hasMore, paginationError == nil, !needsExplicitPageContinuation,
              retainedRefreshFailureGeneration != searchGeneration else { return false }
        // Seeing the only exact match is not evidence of scrolling past it.
        // The footer still offers the next page explicitly.
        if results.count == 1, exactTitleSpotlight?.id == itemID { return false }
        if !searchViewportComparedIDs.isEmpty {
            let grid = searchGridRows(excluding: searchViewportSpotlightID, comparedIDs: searchViewportComparedIDs)
            return grid.suffix(Self.paginationTriggerThreshold).contains { $0.id == itemID }
        }
        // Walk backward through the last N items to check if this ID matches
        let count = results.count
        let start = max(0, count - Self.paginationTriggerThreshold)
        for i in start ..< count where results[i].id == itemID {
            return true
        }
        return false
    }

    // MARK: - AI Recommendations

    func fetchAIRecommendations(aiManager: AIAssistantManager) {
        let trimmed = queryDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        fetchCuratedRecommendations(mood: trimmed.isEmpty ? nil : trimmed, aiManager: aiManager)
    }

    private func fetchCuratedRecommendations(mood moodHint: String?, aiManager: AIAssistantManager) {
        lastAIRequest = .curated(mood: moodHint)

        aiTask?.cancel()
        isLoadingAI = true
        aiError = nil
        aiGeneration += 1
        let generation = aiGeneration

        aiTask = Task { @MainActor [weak self] in
            do {
                var context = AssistantContext()
                context.currentMood = moodHint
                let recommendations = try await aiManager.getRecommendations(context: context)
                guard
                    !Task.isCancelled,
                    let self,
                    self.aiGeneration == generation
                else { return }
                self.aiRecommendations = recommendations
                self.isLoadingAI = false
            } catch AIError.noProviderConfigured {
                guard
                    !Task.isCancelled,
                    let self,
                    self.aiGeneration == generation
                else { return }
                self.aiRecommendations = []
                self.aiError = "No AI provider configured. Set one up in Settings \u{2192} AI Assistant."
                self.isLoadingAI = false
            } catch {
                guard
                    !Task.isCancelled,
                    let self,
                    self.aiGeneration == generation
                else { return }
                self.aiRecommendations = []
                self.aiError = SearchErrorPresentationPolicy.displayMessage(for: error)
                self.isLoadingAI = false
            }
        }
    }

    /// First-class natural-language search: route a free-form phrase through the
    /// AI recommendation engine (which still injects DB + Trakt history) and
    /// render the results into the shared AI Picks rail. Parallels
    /// `fetchAIRecommendations` for loading/error/generation handling.
    func fetchNaturalLanguageRecommendations(query: String, aiManager: AIAssistantManager) {
        let phrase = query.trimmingCharacters(in: .whitespacesAndNewlines)

        retireCatalogFeedForPhrase()
        lastAIRequest = .phrase(phrase)

        aiTask?.cancel()
        isLoadingAI = true
        aiError = nil
        aiGeneration += 1
        let generation = aiGeneration

        aiTask = Task { @MainActor [weak self] in
            do {
                let recommendations = try await aiManager.getRecommendations(forNaturalLanguageQuery: phrase)
                guard
                    !Task.isCancelled,
                    let self,
                    self.aiGeneration == generation
                else { return }
                self.aiRecommendations = recommendations
                self.isLoadingAI = false
            } catch AIError.noProviderConfigured {
                guard
                    !Task.isCancelled,
                    let self,
                    self.aiGeneration == generation
                else { return }
                self.aiRecommendations = []
                self.aiError = "No AI provider configured. Set one up in Settings \u{2192} AI Assistant."
                self.isLoadingAI = false
            } catch {
                guard
                    !Task.isCancelled,
                    let self,
                    self.aiGeneration == generation
                else { return }
                self.aiRecommendations = []
                self.aiError = SearchErrorPresentationPolicy.displayMessage(for: error)
                self.isLoadingAI = false
            }
        }
    }

    /// Trakt-personalized "For You": ask the engine for picks that lean on the
    /// user's recently-watched history. Parallels `fetchAIRecommendations`.
    func fetchPersonalizedRecommendations(aiManager: AIAssistantManager) {
        lastAIRequest = .personalized
        aiTask?.cancel()
        isLoadingAI = true
        aiError = nil
        aiGeneration += 1
        let generation = aiGeneration

        aiTask = Task { @MainActor [weak self] in
            do {
                let recommendations = try await aiManager.getPersonalizedRecommendations()
                guard
                    !Task.isCancelled,
                    let self,
                    self.aiGeneration == generation
                else { return }
                self.aiRecommendations = recommendations
                self.isLoadingAI = false
            } catch AIError.noProviderConfigured {
                guard
                    !Task.isCancelled,
                    let self,
                    self.aiGeneration == generation
                else { return }
                self.aiRecommendations = []
                self.aiError = "No AI provider configured. Set one up in Settings \u{2192} AI Assistant."
                self.isLoadingAI = false
            } catch {
                guard
                    !Task.isCancelled,
                    let self,
                    self.aiGeneration == generation
                else { return }
                self.aiRecommendations = []
                self.aiError = SearchErrorPresentationPolicy.displayMessage(for: error)
                self.isLoadingAI = false
            }
        }
    }

    /// The phrase takes the place of the title search or browse it was asked over. A pending search, a running page,
    /// the old cursor, its failure and its error all end here, so nothing of that feed can come back under the answer.
    /// The draft stays: the viewer can still submit it as a title.
    private func retireCatalogFeedForPhrase() {
        cancelSpellingCheck()
        debounceTask?.cancel()
        debounceTask = nil
        debouncedSearchGeneration += 1
        searchTask?.cancel()
        searchTask = nil
        activeTitleSearchGeneration = nil
        cancelPaginationRetry()
        loadMoreTask?.cancel()
        loadMoreTask = nil
        inFlightPageViewportDemand = nil
        searchGeneration += 1
        paginationGapGeneration = nil
        isSearchPaginationContext = false
        titleSearchFilterConflict = nil
        matchedTitleQuery = nil
        matchedTitleSearchRoute = nil
        submittedQuery = ""
        hasAttemptedTextSearch = false
        setSelectedGenreState(nil)
        if let card = activeMoodCard, sortOption == Self.defaultMoodSort(card) { sortOption = .popularityDesc }
        activeMoodCard = nil
        if !results.isEmpty { scrollToTopTrigger += 1 }
        replaceResults([])
        aiRecommendations = []
        error = nil
        currentPage = 1
        totalPages = 1
        totalResults = 0
        lastPaginationTime = nil
        isLoadingMore = false
        isSearching = false
    }

    /// Asks again for what failed, not for what the field says by now.
    func retryAIRecommendations(aiManager: AIAssistantManager) {
        guard aiError != nil, !isLoadingAI, let lastAIRequest else { return }
        switch lastAIRequest {
        case .curated(let mood): fetchCuratedRecommendations(mood: mood, aiManager: aiManager)
        case .phrase(let phrase): fetchNaturalLanguageRecommendations(query: phrase, aiManager: aiManager)
        case .personalized: fetchPersonalizedRecommendations(aiManager: aiManager)
        }
    }

    func clearAIRecommendations() {
        lastAIRequest = nil
        leftDuringCatalogRequest = false
        leftDuringPhrase = false
        aiTask?.cancel()
        aiTask = nil
        aiGeneration += 1
        aiRecommendations = []
        aiError = nil
        isLoadingAI = false
    }
}

// MARK: - Visual QA Seeding

extension SearchViewModel {
    /// A `SearchViewModel` pre-populated for visual QA of the **real** Search surface, mirroring
    /// `DiscoverViewModel.seededPreview()`. `showsResults == false` yields the idle Explore grid
    /// (seeded genres + recent searches); `true` yields a populated results grid with an active
    /// query and media-type filter so the production filter bar and result tiles can be QA'd.
    ///
    /// Lives here rather than in SearchPreviewSeed.swift because it assigns `private(set)` query
    /// state. Render behind `SearchView(initialViewModel:disablesAutomaticTasks: true)` so the
    /// `.task` configuration pass — which clears seeded results without a metadata key — is skipped.
    @MainActor
    static func seededPreview(showsResults: Bool = false) -> SearchViewModel {
        let viewModel = SearchViewModel()
        // Test Mode intentionally exercises the complete filter surface rather
        // than inheriting the unconfigured provider's conservative capability set.
        viewModel.metadataCapabilities = OMDbService(apiKey: "preview-only").capabilities
        viewModel.genres = SearchPreviewSeed.genres
        viewModel.recentSearches = SearchPreviewSeed.recentSearches
        guard showsResults else { return viewModel }

        viewModel.isSearchPaginationContext = true
        viewModel.submittedQuery = SearchPreviewSeed.resultsQuery
        viewModel.hasAttemptedTextSearch = true
        viewModel.queryDraft = SearchPreviewSeed.resultsQuery
        viewModel.query = SearchPreviewSeed.resultsQuery
        viewModel.selectedType = .movie
        viewModel.results = SearchPreviewSeed.results
        viewModel.isSearching = false
        viewModel.error = nil
        return viewModel
    }
}
