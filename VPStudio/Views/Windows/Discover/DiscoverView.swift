import SwiftUI

enum DiscoverInitialLoadPolicy {
    static func shouldStart(hasPerformedInitialLoad: Bool) -> Bool {
        !hasPerformedInitialLoad
    }

    /// A completed load stays sticky across tab teardown. Cancellation is
    /// different: it means live OMDb hydration did not finish, so the next
    /// Discover entry must be allowed to retry instead of remaining forever on
    /// the bundled/partially hydrated snapshot.
    static func shouldMarkCompleted(isCancelled: Bool) -> Bool {
        !isCancelled
    }
}

struct DiscoverMediaRowSpec: Identifiable, Equatable {
    let id: String
    let title: String
    let symbol: String
    let items: [MediaPreview]
    let animationDelay: Double

    var kind: DiscoverCatalogKind? { DiscoverCatalogKind.allCases.first { $0.rowID == id } }
}

enum DiscoverHeroPresentationPolicy {
    struct ControlItem: Identifiable, Equatable {
        let id: String
        let title: String
        let type: MediaType
        let year: Int?
        let posterURL: URL?
        let backdropURL: URL?
        let index: Int
        let count: Int

        var accessibilityLabel: String {
            "Show \(title), featured title \(index + 1) of \(count)"
        }

        var metadata: String {
            year.map { "\(type.displayName) · \($0)" } ?? type.displayName
        }

        func selectionIndex(in items: [MediaPreview]) -> Int? {
            items.firstIndex { $0.id == id }
        }
    }

    static func controlItems(for items: [MediaPreview]) -> [ControlItem] {
        items.enumerated().map { index, item in
            ControlItem(id: item.id, title: item.title, type: item.type, year: item.year,
                        posterURL: item.posterURL, backdropURL: item.backdropURL, index: index, count: items.count)
        }
    }

    static func heroItems(
        featuredBackdrops: [MediaPreview],
        trendingMovies: [MediaPreview],
        trendingShows: [MediaPreview],
        popularMovies: [MediaPreview],
        topRatedMovies: [MediaPreview],
        nowPlayingMovies: [MediaPreview]
    ) -> [MediaPreview] {
        let featuredWithBackdrops = itemsWithRenderableBackdrops(in: featuredBackdrops)
        if !featuredWithBackdrops.isEmpty {
            return uniqueLineup(featuredWithBackdrops)
        }

        let fallbackSources = [
            trendingMovies,
            trendingShows,
            popularMovies,
            topRatedMovies,
            nowPlayingMovies,
        ]

        if let backdropSource = fallbackSources
            .map(itemsWithRenderableBackdrops)
            .first(where: { !$0.isEmpty }) {
            return uniqueLineup(backdropSource)
        }

        if !featuredBackdrops.isEmpty {
            return uniqueLineup(featuredBackdrops)
        }

        return fallbackSources.first(where: { !$0.isEmpty }).map(uniqueLineup) ?? []
    }

    private static func uniqueLineup(_ items: [MediaPreview]) -> [MediaPreview] {
        var seen = Set<String>()
        var result: [MediaPreview] = []
        for item in items where seen.insert(item.id).inserted {
            result.append(item)
            if result.count == 5 { break }
        }
        return result
    }

    private static func itemsWithRenderableBackdrops(in items: [MediaPreview]) -> [MediaPreview] {
        items.filter { $0.backdropURL != nil }
    }
}

enum DiscoverHierarchyPolicy {
    static let continueWatchingDelay = 0.02
    static let firstCatalogDelay = 0.05
    static let catalogDelayStep = 0.07

    static func shouldShowContinueWatching(count: Int) -> Bool {
        count > 0
    }

    static func animationDelay(forVisibleCatalogIndex index: Int) -> Double {
        firstCatalogDelay + (Double(index) * catalogDelayStep)
    }

    static func visibleCatalogRows(
        trendingMovies: [MediaPreview],
        trendingShows: [MediaPreview],
        popularMovies: [MediaPreview],
        topRatedMovies: [MediaPreview],
        nowPlayingMovies: [MediaPreview],
        upcomingMovies: [MediaPreview] = [],
        enabledCatalogs: Set<DiscoverCatalogKind> = DiscoverCatalogPreferencesPolicy.defaultKinds,
        discoverySemantics: MetadataDiscoverySemantics = .live
    ) -> [DiscoverMediaRowSpec] {
        let candidates: [(kind: DiscoverCatalogKind, items: [MediaPreview])] = [
            (.trendingMovies, trendingMovies),
            (.trendingShows, trendingShows),
            (.popularMovies, popularMovies),
            (.topRatedMovies, topRatedMovies),
            (.nowPlayingMovies, nowPlayingMovies),
            (.upcomingMovies, upcomingMovies),
        ]

        return candidates
            .filter { enabledCatalogs.contains($0.kind) && !$0.items.isEmpty && $0.kind.isAvailable(for: discoverySemantics) }
            .enumerated()
            .map { index, row in
                DiscoverMediaRowSpec(
                    id: row.kind.rowID,
                    title: row.kind.title(for: discoverySemantics),
                    symbol: row.kind.symbol,
                    items: row.items,
                    animationDelay: animationDelay(forVisibleCatalogIndex: index)
                )
            }
    }
}

struct DiscoverAICuratedSectionState: Equatable {
    let isLoading: Bool
    let isRegenerateEnabled: Bool
    let primaryRecommendation: AIMovieRecommendation?
    let primaryPreview: MediaPreview?
    let supportingRecommendations: [AIMovieRecommendation]
    let showsEmptyState: Bool
}

enum DiscoverAICuratedSectionPolicy {
    static let helperCopy = "Picked from your watchlist, favorites, ratings, and recent activity."
    static let maxSupportingRecommendations = 3

    static func makeState(
        enabled: Bool,
        isLoading: Bool,
        heroPreview: MediaPreview?,
        recommendations: [AIMovieRecommendation]
    ) -> DiscoverAICuratedSectionState? {
        guard enabled else { return nil }

        if isLoading {
            return DiscoverAICuratedSectionState(
                isLoading: true,
                isRegenerateEnabled: false,
                primaryRecommendation: nil,
                primaryPreview: nil,
                supportingRecommendations: [],
                showsEmptyState: false
            )
        }

        return DiscoverAICuratedSectionState(
            isLoading: false,
            isRegenerateEnabled: true,
            primaryRecommendation: recommendations.first,
            primaryPreview: heroPreview,
            supportingRecommendations: Array(recommendations.dropFirst().prefix(maxSupportingRecommendations)),
            showsEmptyState: recommendations.isEmpty
        )
    }
}

enum DiscoverLoadingPresentationMode: Equatable {
    case blockingSkeleton
    case refreshingRetainedContent
    case content
}

enum DiscoverLoadingPresentationPolicy {
    static let refreshTitle = "Refreshing Home"

    static func presentationMode(
        isLoading: Bool,
        featuredBackdropCount: Int,
        continueWatchingCount: Int,
        catalogRowCount: Int,
        aiRecommendationCount: Int
    ) -> DiscoverLoadingPresentationMode {
        guard isLoading else { return .content }

        let hasRenderableContent = featuredBackdropCount > 0
            || continueWatchingCount > 0
            || catalogRowCount > 0
            || aiRecommendationCount > 0

        return hasRenderableContent ? .refreshingRetainedContent : .blockingSkeleton
    }
}

struct DiscoverErrorPresentation: Equatable {
    let isSetupError: Bool
    let artworkName: String
    let tagText: String
    let tagSymbol: String
    let headline: String
    let message: String
    let retryTitle: String
}

enum DiscoverErrorPresentationPolicy {
    static let setupInlineMessage = MetadataSetupCopy.message(for: .browse)

    static let offlineMessage = "Live discovery is unavailable while Offline mode is active. Downloads, your Library and History still work. Change it in Settings → Privacy & Data."

    /// The line above the saved titles. A nil mode is one that can't be read.
    static func notice(for networkMode: NetworkMode?) -> String? {
        switch networkMode {
        case nil: "Your privacy setting can’t be read · Showing saved titles. Live discovery is off."
        case .offline: "Offline mode · Showing saved titles. Live discovery is off."
        case .standard, .fullLocal: nil
        }
    }

    static func presentation(for error: AppError, networkMode: NetworkMode? = NetworkModeState.shared.known) -> DiscoverErrorPresentation {
        guard let networkMode else {
            return DiscoverErrorPresentation(isSetupError: false, artworkName: "genre-art-deep", tagText: "Privacy setting",
                tagSymbol: "wifi.slash", headline: "Your privacy setting can’t be read",
                message: "Live discovery stays off until then. Downloads, your Library and History still work. Choose a mode in Settings → Privacy & Data.",
                retryTitle: "Retry")
        }
        if networkMode == .offline {
            return DiscoverErrorPresentation(isSetupError: false, artworkName: "genre-art-deep", tagText: "Offline mode",
                tagSymbol: "wifi.slash", headline: "Offline catalog", message: offlineMessage, retryTitle: "Retry")
        }
        let isSetupError = error.requiresMetadataSetupAction
        return DiscoverErrorPresentation(
            isSetupError: isSetupError,
            artworkName: isSetupError ? "genre-art-new" : "genre-art-deep",
            tagText: isSetupError ? "Setup needed" : "Home needs attention",
            tagSymbol: isSetupError ? "sparkles" : "arrow.clockwise",
            headline: isSetupError ? MetadataSetupCopy.title : (error.errorDescription ?? "Home couldn’t load"),
            message: inlineMessage(for: error, isSetupError: isSetupError),
            retryTitle: isSetupError ? "Retry Later" : "Retry"
        )
    }

    private static func inlineMessage(for error: AppError, isSetupError: Bool) -> String {
        if isSetupError {
            return setupInlineMessage
        }

        if let suggestion = error.recoverySuggestion, !suggestion.isEmpty {
            return suggestion
        }

        return error.errorDescription ?? "Something went wrong."
    }
}

struct DiscoverDetailRoute: Identifiable, Hashable {
    let preview: MediaPreview
    let initialAction: DetailInitialAction
    let playbackRequest: DetailPlaybackLaunchRequest?

    init(preview: MediaPreview, initialAction: DetailInitialAction, playNext: DiscoverPlayNextSelection? = nil) {
        self.preview = preview
        self.initialAction = initialAction
        playbackRequest = DetailPlaybackLaunchRequest(action: initialAction, discoverPlayNext: playNext)
    }

    var id: String {
        let base = [
            preview.id,
            preview.episodeId ?? "none",
            initialAction.rawValue
        ].joined(separator: "-")
        return playbackRequest.map { "\(base)-\($0.id.uuidString)" } ?? base
    }
}

enum DiscoverNavigationPolicy {
    static func browseRoute(for preview: MediaPreview) -> DiscoverDetailRoute {
        DiscoverDetailRoute(preview: preview, initialAction: .none)
    }

    static func playRoute(for preview: MediaPreview) -> DiscoverDetailRoute {
        DiscoverDetailRoute(preview: preview, initialAction: .playBestCached)
    }

    static func playNextRoute(for preview: MediaPreview, after completion: WatchHistory) -> DiscoverDetailRoute {
        guard let selection = DiscoverPlayNextSelection(completion: completion, preview: preview) else {
            return browseRoute(for: preview)
        }
        return DiscoverDetailRoute(preview: preview, initialAction: .playBestCached, playNext: selection)
    }

    static func continueWatchingRoute(for preview: MediaPreview) -> DiscoverDetailRoute {
        // No exact saved source could be reused. Keep the selected episode and
        // its checkpoint, without automatically beginning another transfer.
        browseRoute(for: preview)
    }

    static func episodeGuideRoute(for preview: MediaPreview) -> DiscoverDetailRoute? {
        guard preview.type == .series else { return nil }
        return DiscoverDetailRoute(preview: preview, initialAction: .browseEpisodes)
    }

    static func serverNextEpisodeRoute(for next: YAWFHomeNextEpisode) -> DiscoverDetailRoute {
        // The guide proves the episode, not a ready transfer. Open Sources
        // at that episode without autoplay or automatically waiting on a file.
        DiscoverDetailRoute(preview: next.preview, initialAction: .chooseSources)
    }
}

struct DiscoverSavedShelvesRecoveryNotice: View {
    let retainsTitles: Bool
    let isRetrying: Bool
    let onRetry: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: VPSpace.normal))
            : AnyLayout(HStackLayout(alignment: .center, spacing: VPSpace.normal))
        layout {
            VStack(alignment: .leading, spacing: VPSpace.micro) {
                Text(retainsTitles ? "Saved lists couldn’t refresh" : "Saved lists couldn’t load")
                    .font(.headline)
                    .foregroundStyle(VPColor.textPrimary)
                Text(retainsTitles ? "Showing the last loaded titles." : "Try again to show your lists on Home.")
                    .font(.callout)
                    .foregroundStyle(VPColor.textSecondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)

            Button(isRetrying ? "Retrying…" : "Retry", action: onRetry)
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .disabled(isRetrying)
                .accessibilityLabel(isRetrying ? "Retrying saved lists" : "Retry saved lists")
                .accessibilityIdentifier("discover.savedShelves.retry")
        }
        .padding(VPSpace.normal)
        .glassSurface(.rest, cornerRadius: VPRadius.surface)
        .accessibilityElement(children: .contain)
    }
}

/// What Home stands on. A view of its own because it reads a stored setting, which `DiscoverView` must not hold.
private struct DiscoverHomeBackdrop: View {
    @AppStorage(VPDesignFlags.useObsidianGlassKey) private var useObsidianGlass = true

    var body: some View {
        if useObsidianGlass {
            VPBackground(suppressesMaterial: true)
        } else {
            VPMenuBackground()
                .ignoresSafeArea()
        }
    }
}

struct DiscoverView: View {
    @Environment(\.vpLanguage) private var navText
    @Environment(AppState.self) private var appState
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    /// False while Home is kept mounted behind another tab (`BrowserHomeRetention`).
    @Environment(\.browserHomeIsInFront) private var isInFront
    @Environment(\.browserPageIsShown) private var pageIsShown
    /// For what Home draws. `ownsNavigation` is for what it opens.
    private var isShown: Bool { appState.isShown(.discover, page: pageIsShown) }
    /// False from the moment another tab is pressed, one turn before Home leaves the screen.
    private var ownsNavigation: Bool { appState.selectedTab == .discover }
    private var presentPlayerWindow = PlayerWindowPresentation()
    // No `@AppStorage` here. The main window makes a new `DiscoverView` with every press of a tab,
    // and one that holds a stored setting never compares equal to the last: a hidden Home would
    // work out its page each time (`bench/default-state`, 2026-12-23). See `DiscoverHomeBackdrop`.
    private let homeLayoutStore = DiscoverHomeLayoutStore.shared
    @Bindable var viewModel: DiscoverViewModel
    /// When the first-run Quick Start prompt is on screen, suppress Discover's own setup panel so
    /// the user isn't shown two competing "finish setup" surfaces at once.
    var suppressSetupSurface: Bool = false
    /// Pushed detail route for the Discover tab, hoisted to AppState so it survives the player
    /// dismissing/re-opening the main window (see `AppState.discoverDetailRoute`).
    private var discoverRoute: Binding<DiscoverDetailRoute?> {
        appState.retainedBrowserDestination(.discover, \.discoverDetailRoute)
    }
    private var collectionRoute: Binding<DiscoverCatalogKind?> {
        appState.retainedBrowserDestination(.discover, \.discoverCollectionSelection) {
            appState.discoverCollectionDetailRoute == nil
        }
    }
    @State private var viewportHeight: CGFloat = 800
    @State private var heroViewportIsNarrow = false
    @State private var homeLayoutRequest: DiscoverHomeLayoutRequest?
    @State private var isShowingMetadataSettings = false
    /// nil until read; a failed read keeps the ordinary setup card.
    @State private var hasDebridAccount: Bool?
    @State private var awaitingHomeReturnRefresh = true
    @State private var metadataReloadTask: Task<Void, Never>?
    @State private var tasteProfileRefreshTask: Task<Void, Never>?
    @State private var recommendationsFilterTask: Task<Void, Never>?
    @State private var savedShelvesReloadTask: Task<Void, Never>?
    private var userRatings: [String: TasteEvent] { appState.browserTasteRatings.ratings }
    /// The Continue Watching item currently being resolved for direct resume (drives the tile
    /// spinner and prevents duplicate taps while debrid re-resolves the stored source).
    @State private var resumingItemID: String?
    @State private var continueWatchingIsStartingOver = false
    @State private var continueWatchingResumeAttemptID: UUID?
    @State private var continueWatchingResumeTask: Task<Void, Never>?
    @State private var continueWatchingResumeFence: ResumeHistoryCommitFence?
    @State private var continueWatchingOrigin: DiscoverHomeSection = .continueWatching
    @State private var continueWatchingSourceNotice: DiscoverSavedResumeNotice?
    @State private var continueWatchingFeedback: ContinueWatchingShelfFeedback?
    @State private var featuredRecoveryTitleID: String?
    @State private var isUpdatingContinueWatching = false
    private struct YAWFContinuationScope: Equatable {
        let access: YAWFCatalogAccess
        let audience: YAWFDiscoveryAudience
        let dataGeneration: UInt64
        let revision: UUID

        func hasSameReader(as other: Self) -> Bool {
            access == other.access && audience == other.audience && dataGeneration == other.dataGeneration
        }
    }
    private struct YAWFContinuationSheet: Identifiable {
        let id = UUID()
        let scope: YAWFContinuationScope
        let selection: YAWFExactSearchResume
        let fromFeatured: Bool
    }
    private struct YAWFContinuationResult {
        let scope: YAWFContinuationScope
        let history: YAWFHomeContinueWatching?
        let viewport: DiscoverHomeViewport?
        let failed: Bool
        var isChecking = false
        var next: YAWFHomeNextEpisode? = nil
        var nextLookupID: UUID?
        var nextRecovery: YAWFHomeNextRecovery?

        var allowsPlayback: Bool { !failed && !isChecking }
        var nextIsOnHold: Bool { !allowsPlayback || nextLookupID != nil || nextRecovery == .find }

        var visibleSelection: YAWFExactSearchResume? {
            history?.cards.first?.selection ?? (next == nil ? nil : history?.nextCandidate?.completion)
        }

        func readOnly(in newScope: YAWFContinuationScope, failed: Bool) -> Self? {
            guard scope.hasSameReader(as: newScope), visibleSelection != nil else { return nil }
            return .init(scope: newScope, history: history, viewport: viewport, failed: failed, isChecking: !failed, next: next)
        }
    }
    @State private var yawfContinuationRevision = UUID()
    @State private var yawfContinuationResult: YAWFContinuationResult?
    @State private var yawfContinuationSheet: YAWFContinuationSheet?
    @State private var openingYAWFNextEpisode: (ticket: UUID, featuredID: String?)?
    @State private var yawfEpisodeGuideCheck: (id: UUID, guide: YAWFHomeEpisodeGuide, task: Task<Void, Never>)?
    @State private var yawfEpisodeGuideRetry: YAWFHomeEpisodeGuide?

    /// Whose server history Home shows and reads. Opening anything from it also asks `ownsNavigation`.
    private var yawfContinuationScope: YAWFContinuationScope? {
        guard homeLayoutStore.snapshot.layout.isShown(.continueWatching), isShown,
              appState.discoverDetailRoute == nil, appState.discoverCollectionSelection == nil,
              appState.activePlayerSession == nil, scenePhase != .background, !appState.isResettingAllData,
              !appState.isSwitchingYAWFViewingProfile, let access = viewModel.yawfHomeHistoryAccess,
              let audience = viewModel.yawfDiscoveryAudience else { return nil }
        return .init(access: access, audience: audience, dataGeneration: appState.dataMutationGeneration,
                     revision: yawfContinuationRevision)
    }

    private var currentYAWFContinuation: YAWFContinuationResult? {
        guard let result = yawfContinuationResult, result.scope == yawfContinuationScope else { return nil }
        return result
    }

    private var yawfNextEpisodeLookupID: UUID? { currentYAWFContinuation?.nextLookupID }

    private var catalogRows: [DiscoverMediaRowSpec] {
        DiscoverHierarchyPolicy.visibleCatalogRows(
            trendingMovies: viewModel.trendingMovies,
            trendingShows: viewModel.trendingShows,
            popularMovies: viewModel.popularMovies,
            topRatedMovies: viewModel.topRatedMovies,
            nowPlayingMovies: viewModel.nowPlayingMovies,
            upcomingMovies: viewModel.upcomingMovies,
            enabledCatalogs: enabledCatalogs,
            discoverySemantics: viewModel.discoverySemantics
        )
    }

    private var enabledCatalogs: Set<DiscoverCatalogKind> {
        let layout = homeLayoutStore.snapshot.layout
        return Set(layout.order.compactMap { section in
            layout.isShown(section) ? section.catalogKind : nil
        })
    }

    private var aiCuratedSectionState: DiscoverAICuratedSectionState? {
        DiscoverAICuratedSectionPolicy.makeState(
            enabled: viewModel.showsPersonalizedRecommendations && viewModel.aiRecommendationsEnabled,
            isLoading: viewModel.isLoadingAIRecommendations,
            heroPreview: viewModel.aiHeroPreview,
            recommendations: viewModel.aiRecommendations
        )
    }

    private var heroItems: [MediaPreview] {
        viewModel.visibleFeaturedTitles
    }

    private var discoverLoadingPresentation: DiscoverLoadingPresentationMode {
        DiscoverLoadingPresentationPolicy.presentationMode(
            isLoading: viewModel.isLoading,
            featuredBackdropCount: homeLayoutStore.snapshot.layout.isShown(.featured) ? heroItems.count : 0,
            continueWatchingCount: hasContinueWatchingSurface ? max(1, viewModel.continueWatching.count) : 0,
            catalogRowCount: catalogRows.count + requestedSavedLists.filter { !savedItems(for: $0).isEmpty }.count,
            aiRecommendationCount: homeLayoutStore.snapshot.layout.isShown(.recommendations) ? viewModel.aiRecommendations.count : 0
        )
    }

    private var hasContinueWatchingSurface: Bool {
        homeLayoutStore.snapshot.layout.isShown(.continueWatching)
            && (!viewModel.continueWatching.isEmpty || viewModel.continueWatchingNeedsRetry
                || currentYAWFContinuation?.history?.selections.isEmpty == false || currentYAWFContinuation?.failed == true
                || currentYAWFContinuation?.next != nil || currentYAWFContinuation?.nextRecovery != nil
                || (continueWatchingOrigin == .continueWatching && continueWatchingFeedback != nil))
    }

    private var noticePlacement: DiscoverSetupSurfacePolicy.NoticePlacement {
        let lastSavedList = homeLayoutStore.snapshot.layout.order.compactMap { section -> UserLibraryEntry.ListType? in
            guard case .savedList(let list) = section, !savedItems(for: list).isEmpty else { return nil }
            return list
        }.last
        return DiscoverSetupSurfacePolicy.noticePlacement(
            hasNotice: viewModel.error != nil,
            hasContinueWatching: hasContinueWatchingSurface,
            suppressSetupSurface: suppressSetupSurface,
            lastVisibleSavedList: lastSavedList
        )
    }

    private var heroHeight: CGFloat {
        VPAppearanceStore.shared.preferences.heroSize.height(
            DiscoverLayoutPolicy.heroHeight(
                viewportHeight: viewportHeight,
                hasContinueWatching: hasContinueWatchingSurface,
                accessibilitySize: dynamicTypeSize.isAccessibilitySize
            ),
            accessibilitySize: dynamicTypeSize.isAccessibilitySize
        )
    }

    private var homeSections: [DiscoverHomeSection] {
        guard discoverLoadingPresentation != .blockingSkeleton else { return [] }
        var available = Set(catalogRows.map { DiscoverHomeSection.catalog($0.id) })
        for list in requestedSavedLists where !savedItems(for: list).isEmpty {
            available.insert(.savedList(list))
        }
        if homeLayoutStore.snapshot.layout.isShown(.featured), !heroItems.isEmpty { available.insert(.featured) }
        if hasContinueWatchingSurface { available.insert(.continueWatching) }
        if viewModel.serviceBrowser != nil { available.insert(.services) }
        if homeLayoutStore.snapshot.layout.isShown(.recommendations), aiCuratedSectionState != nil {
            available.insert(.recommendations)
        }
        return [.heading] + homeLayoutStore.snapshot.layout.orderedShelves(available: available)
    }

    private var pendingHomeSections: Set<DiscoverHomeSection> {
        let layout = homeLayoutStore.snapshot.layout
        let isHydratingHome = viewModel.isLoading || !viewModel.hasCompletedInitialLoad
        var pending = Set<DiscoverHomeSection>()
        for section in layout.order where layout.isShown(section) {
            switch section {
            case .heading:
                break
            case .continueWatching:
                if isHydratingHome || awaitingHomeReturnRefresh
                    || (yawfContinuationScope != nil && currentYAWFContinuation == nil)
                    || yawfNextEpisodeLookupID != nil { pending.insert(section) }
            case .catalog, .featured, .recommendations, .services:
                if isHydratingHome { pending.insert(section) }
            case .savedList(let list):
                if isHydratingHome || (requestedSavedLists.contains(list)
                    && !viewModel.settledSavedHomeShelfLists.contains(list)) {
                    pending.insert(section)
                }
            }
        }
        return pending
    }

    private func rememberHomeSection(_ section: DiscoverHomeSection) {
        guard !QARuntimeOptions.scrollAnchorBottom else { return }
        viewModel.homeViewport.remember(section, in: homeSections)
    }

    private func openCatalogItem(_ item: MediaPreview, in row: DiscoverMediaRowSpec) {
        rememberHomeSection(.catalog(row.id))
        appState.discoverDetailRoute = DiscoverNavigationPolicy.browseRoute(for: item)
    }

    private var requestedSavedLists: Set<UserLibraryEntry.ListType> {
        guard viewModel.allowsLocalSavedShelves, !appState.isResettingAllData else { return [] }
        return homeLayoutStore.snapshot.layout.enabledSavedLists
    }

    private var savedShelvesNeedRetry: Bool {
        !viewModel.failedSavedHomeShelfLists.isDisjoint(with: requestedSavedLists)
    }

    private func savedItems(for list: UserLibraryEntry.ListType) -> [MediaPreview] {
        guard requestedSavedLists.contains(list) else { return [] }
        return viewModel.savedHomeShelves[list] ?? []
    }

    private func openSavedList(_ list: UserLibraryEntry.ListType) {
        guard requestedSavedLists.contains(list), appState.activePlayerSession == nil else { return }
        rememberHomeSection(.savedList(list))
        var scope = appState.libraryBrowseByList[list] ?? LibraryBrowseScope()
        scope.folderID = nil
        scope.text = ""
        appState.libraryBrowseByList[list] = scope
        appState.libraryDetailSelection = nil
        appState.libraryActiveList = list
        appState.selectedTab = .library
    }

    var body: some View {
        #if DEBUG
        let _ = viewModel.homeBodyEvaluations &+= 1
        let _ = QARuntimeOptions.printsRedrawCauses ? Self._printChanges() : ()
        #endif
        discoverViewportBody
            .sheet(item: $yawfContinuationSheet) { sheet in
                NavigationStack {
                    YAWFViewingHistoryView(searchResume: sheet.selection, ownsSearchResume: {
                        ownsNavigation && yawfContinuationSheet?.id == sheet.id && yawfContinuationScope == sheet.scope
                    }, refreshSearchResume: refreshYAWFContinuation,
                       openSearchEpisodeDetails: readySourceGuide(for: sheet), resumeBackTitle: "Back to Home")
                }
            }
            .task(id: yawfContinuationScope) {
                guard let scope = yawfContinuationScope else { return }
                await loadYAWFContinuation(scope)
            }
            .task(id: yawfNextEpisodeLookupID) {
                guard let result = currentYAWFContinuation, let id = result.nextLookupID,
                      let candidate = result.history?.nextCandidate else { return }
                await loadYAWFNextEpisode(after: candidate, scope: result.scope, lookupID: id)
            }
            .onChange(of: yawfContinuationScope) { _, scope in
                if yawfContinuationResult?.scope != scope { yawfContinuationResult = nil }
                if yawfContinuationSheet?.scope != scope { yawfContinuationSheet = nil }
                openingYAWFNextEpisode = nil
                cancelYAWFEpisodeGuideCheck()
            }
            .onReceive(NotificationCenter.default.publisher(for: .recentSearchPrivacyDidChange)) { notification in
                guard (notification.object as? SettingsManager) === appState.settingsManager else { return }
                viewModel.serviceBrowser?.forgetVisit()
                viewModel.homeViewport.forgetServerContinueWatching()
                resetYAWFContinuation()
            }
            .onChange(of: appState.yawfHistoryProgressFeedback) { _, feedback in
                if feedback == .saved || feedback == .conflict { refreshYAWFContinuation() }
            }
    }

    /// Nil while it can't be read.
    @State private var networkMode = NetworkModeState.shared.known

    private var homeContent: some View {
        let rows = catalogRows
        let sections = homeSections
        let bannerLeads = featuredBannerLeads(sections)
        return ScrollView {
            DiscoverHomeColumn {
                // No page title: the tab bar names Home. When the Featured
                // banner leads it is the column's first row, at the window's
                // top edge, so every scroll restore (a remembered shelf, a tab
                // return) lines it up as a fresh open does. The top's scroll
                // identity then lives in an overlay, outside the column.
                if !DiscoverLayoutPolicy.topAnchorIsOverlay(bannerLeads: bannerLeads) {
                    homeHeading
                        .id(DiscoverHomeSection.heading)
                }
                if let notice = DiscoverErrorPresentationPolicy.notice(for: networkMode), viewModel.error == nil {
                    Label {
                        Text(notice)
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "wifi.slash")
                    }
                    .font(VPFont.captionEmph)
                    .foregroundStyle(VPColor.textSecondary)
                    .padding(.horizontal, MediaRowScrollCuePolicy.horizontalEffectMargin)
                    .accessibilityIdentifier("discover.offlineNotice")
                }
                if showsFirstRunSetup {
                    FirstRunSetupCard(onStartSetup: { appState.isShowingSetup = true },
                                      onConnectMetadata: openMetadataSettings, onWatchDownloads: watchDownloads,
                                      isDisabled: resumingItemID != nil || appState.isResettingAllData)
                        .frame(maxWidth: .infinity, minHeight: 520)
                        .padding(.horizontal, MediaRowScrollCuePolicy.horizontalEffectMargin)
                } else if noticePlacement == .beforeContent, let error = viewModel.error {
                    discoverStatePanel(error: error)
                        .padding(.horizontal, MediaRowScrollCuePolicy.horizontalEffectMargin)
                }

                if discoverLoadingPresentation == .blockingSkeleton {
                    DiscoverSkeletonView()
                        .transition(.opacity)
                } else {
                    DiscoverHomeShelfStack(sections: Array(sections.dropFirst())) { section in
                        homeShelf(section, catalogRows: rows)
                    }

                    if sections.count == 1, viewModel.error == nil, !savedShelvesNeedRetry,
                       !viewModel.isRefreshingSavedHomeShelves {
                        VPStateCard(systemImage: "rectangle.stack", title: "No enabled shelves have content yet",
                            message: "Browse Movies or TV Shows when available, or turn on more Home shelves.",
                            actionTitle: "Customize Home", action: presentHomeLayout)
                            .padding(.horizontal, MediaRowScrollCuePolicy.horizontalEffectMargin)
                    }
                }
                if savedShelvesNeedRetry {
                    DiscoverSavedShelvesRecoveryNotice(
                        retainsTitles: requestedSavedLists.contains { !savedItems(for: $0).isEmpty },
                        isRetrying: viewModel.isRefreshingSavedHomeShelves,
                        onRetry: reloadSavedHomeShelves
                    )
                    .padding(.horizontal, MediaRowScrollCuePolicy.horizontalEffectMargin)
                }
            }
            .overlay(alignment: .top) {
                if DiscoverLayoutPolicy.topAnchorIsOverlay(bannerLeads: bannerLeads) {
                    Color.clear.frame(height: 0).id(DiscoverHomeSection.heading)
                }
            }
            .animation(VPAppearanceStore.shared.preferences.motion.reducesMotion(system: systemReduceMotion)
                       ? nil : .easeOut(duration: 0.25), value: discoverLoadingPresentation == .blockingSkeleton)
            .padding(.bottom, DiscoverLayoutPolicy.bottomContentPadding)
            .onReceive(NotificationCenter.default.publisher(for: .networkModeDidChange)) { _ in
                networkMode = NetworkModeState.shared.known
            }
            .onAppear { networkMode = NetworkModeState.shared.known }
        }
        #if DEBUG && targetEnvironment(simulator)
        .coordinateSpace(name: FunctionalSimulatorQA.DiscoverShelfPositionProbe.viewportSpace)
        #endif
        .modifier(DiscoverHomeViewportRetention(viewport: viewModel.homeViewport, sections: sections,
                                               disabled: QARuntimeOptions.scrollAnchorBottom,
                                               pendingShelves: pendingHomeSections))
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { viewportHeight = $0 }
        .onGeometryChange(for: Bool.self) {
            $0.size.width - 2 * MediaRowScrollCuePolicy.horizontalEffectMargin < DiscoverFeaturedStageLayout.minimumOverlayWidth
        } action: { heroViewportIsNarrow = $0 }
        .safeAreaInset(edge: .bottom) {
            VPBottomViewportScrim(height: DiscoverLayoutPolicy.bottomViewportInset)
        }
        .defaultScrollAnchor(QARuntimeOptions.scrollAnchorBottom ? .bottom : .top)
        .vpTopScrollEdgeFade()
        .background { DiscoverHomeBackdrop() }
    }

    private var discoverViewportBody: some View {
        Group {
            if let browser = viewModel.serviceBrowser, browser.screen != .home {
                ServiceBrowserView(browser: browser, online: appState.networkMonitor.isConnected) { route in
                    guard viewModel.serviceBrowser === browser, appState.selectedTab == .discover,
                          appState.activePlayerSession == nil, !appState.isResettingAllData,
                          appState.discoverDetailRoute == nil else { return false }
                    appState.discoverDetailRoute = route
                    return true
                }
            } else {
                homeContent
            }
        }
        #if !os(macOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .opensTitle(discoverRoute, appState.openTitle(appState.discoverDetailRoute, at: .home))
        .navigationDestination(item: collectionRoute) { kind in
            DiscoverCollectionView(kind: kind)
        }
        .sheet(item: $homeLayoutRequest) { request in
            DiscoverHomeLayoutEditor(request: request, semantics: viewModel.discoverySemantics) { draft, restore in
                guard !appState.isResettingAllData, homeLayoutRequest?.id == request.id else { return false }
                return homeLayoutStore.apply(draft, from: request.snapshot, replacingUnreadable: restore)
            }
        }
        .sheet(isPresented: $isShowingMetadataSettings) {
            MetadataSettingsSheet(doneAccessibilityID: "discover.metadataSettings.done", onDone: closeMetadataSettings)
        }
        .refreshable {
            if let browser = viewModel.serviceBrowser, browser.screen != .home {
                if appState.networkMonitor.isConnected { await browser.refresh(force: true) }
                return
            }
            refreshYAWFContinuation()
            await reloadDiscoverForLatestMetadataKey()
            if homeSections.contains(.services), appState.networkMonitor.isConnected {
                await viewModel.serviceBrowser?.refresh(force: true)
            }
        }
        .task(id: HomeFrontTask(id: viewModel.initialLoadRetryGeneration, inFront: isInFront)) {
            guard isInFront else { return }
            defer { if !Task.isCancelled { awaitingHomeReturnRefresh = false } }
            guard DiscoverInitialLoadPolicy.shouldStart(
                hasPerformedInitialLoad: viewModel.hasPerformedInitialLoad
            ), let attemptID = viewModel.beginInitialLoadAttempt() else {
                guard viewModel.hasCompletedInitialLoad else { return }
                viewModel.configure(database: appState.database)
                let configuration = try? await appState.browserMetadataConfiguration()
                await viewModel.refreshAfterBrowserReturn(configuration: configuration)
                return
            }
            await reloadDiscoverForLatestMetadataKey()
            viewModel.finishInitialLoadAttempt(
                attemptID,
                completed: DiscoverInitialLoadPolicy.shouldMarkCompleted(
                    isCancelled: Task.isCancelled
                )
            )
        }
        #if DEBUG && targetEnvironment(simulator)
        .task(id: viewModel.error?.requiresMetadataSetupAction) { await refreshDebridAccount() }
        .onChange(of: appState.isShowingSetup) { _, showing in
            if !showing { Task { await refreshDebridAccount() } }
        }
        .onChange(of: isInFront) { _, inFront in
            if inFront { Task { await refreshDebridAccount() } }
        }
        .task(id: viewModel.error?.requiresMetadataSetupAction) { await exerciseWatchDownloadsRecovery() }
        .task(id: viewModel.error?.requiresMetadataSetupAction) { await exerciseMetadataSetupIfRequested() }
        #endif
        .onReceive(NotificationCenter.default.publisher(for: .metadataApiKeyDidChange)) { _ in
            viewModel.retireServiceBrowser()
            viewModel.invalidateLocalSavedShelves()
            metadataReloadTask?.cancel()
            metadataReloadTask = Task { await reloadDiscoverForLatestMetadataKey() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .yawfCatalogConnectionDidChange)) { _ in
            viewModel.retireServiceBrowser()
            resetYAWFContinuation()
            viewModel.invalidateLocalSavedShelves()
            metadataReloadTask?.cancel()
            metadataReloadTask = Task { await reloadDiscoverForLatestMetadataKey() }
        }
        .onChange(of: viewModel.yawfDiscoveryAudience) { old, new in
            guard old != nil, old != new else { return }
            appState.discoverDetailRoute = nil
            appState.discoverCollectionDetailRoute = nil
            appState.discoverCollectionSelection = nil
            appState.discoverCollectionViewModel.invalidateYAWFCatalog()
        }
        .task(id: HomeFrontTask(id: appState.isResettingAllData, inFront: isInFront)) {
            guard isInFront else { return }
            appState.refreshBrowserTasteRatings()
        }
        .task(id: HomeFrontTask(id: requestedSavedLists, inFront: isInFront)) {
            guard isInFront else { return }
            await viewModel.loadSavedHomeShelves(lists: requestedSavedLists)
        }
        #if DEBUG && targetEnvironment(simulator)
        .task {
            await FunctionalSimulatorQA.exerciseContinueWatching(appState: appState, viewModel: viewModel) {
                handleContinueWatchingTap($0)
            }
        }
        .task {
            FunctionalSimulatorQA.openInitialCollection(appState: appState)
            await FunctionalSimulatorQA.exerciseDiscoverPlaybackReturn(appState: appState, viewModel: viewModel) {
                guard let row = catalogRows.first(where: { $0.kind == .popularMovies }),
                      let item = row.items.first else { return false }
                openCatalogItem(item, in: row)
                return true
            }
        }
        #endif
        .onReceive(NotificationCenter.default.publisher(for: .tasteProfileDidChange)) { _ in
            appState.refreshBrowserTasteRatings(invalidatePending: true)
            tasteProfileRefreshTask?.cancel()
            tasteProfileRefreshTask = Task {
                await viewModel.refreshLocalPersonalizationState()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .libraryDidChange)) { _ in
            recommendationsFilterTask?.cancel()
            recommendationsFilterTask = Task {
                await viewModel.refreshLocalPersonalizationState()
            }
            reloadSavedHomeShelves()
        }
        .onBrowserWatchHistoryChange {
            continueWatchingResumeFence?.recordHistoryChange()
            recommendationsFilterTask?.cancel()
            recommendationsFilterTask = Task {
                await viewModel.refreshLocalPersonalizationState()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .discoverAISettingsDidChange)) { _ in
            recommendationsFilterTask?.cancel()
            recommendationsFilterTask = Task {
                await viewModel.reloadAIRecommendationSettings(
                    aiManager: appState.aiAssistantManager,
                    settingsManager: appState.settingsManager
                )
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .appWillResetAllData)) { _ in
            resetYAWFContinuation()
            savedShelvesReloadTask?.cancel()
            homeLayoutRequest = nil
            isShowingMetadataSettings = false
            continueWatchingFeedback = nil
            continueWatchingSourceNotice = nil
            cancelContinueWatchingResume()
            isUpdatingContinueWatching = false
        }
        .onReceive(NotificationCenter.default.publisher(for: .appDidResetAllData)) { _ in
            homeLayoutStore.reload()
            metadataReloadTask?.cancel()
            tasteProfileRefreshTask?.cancel()
            recommendationsFilterTask?.cancel()
            cancelContinueWatchingResume()
            recommendationsFilterTask = Task {
                await viewModel.reloadAIRecommendationSettings(
                    aiManager: appState.aiAssistantManager,
                    settingsManager: appState.settingsManager
                )
            }
        }
        .onChange(of: appState.discoverDetailRoute != nil || appState.discoverCollectionSelection != nil) { _, coversHome in
            if coversHome { cancelContinueWatchingResume() }
        }
        .onDisappear { leaveTheFront(staysMounted: false) }
        .onChange(of: isInFront) { _, inFront in
            if !inFront { leaveTheFront(staysMounted: true) }
        }
    }

    /// Home is no longer what the viewer sees: it disappeared, or it stays mounted
    /// behind another tab. The mount tasks above run again when it is back in front.
    private func leaveTheFront(staysMounted: Bool) {
        resetYAWFContinuation()
        // A Home that stays mounted keeps its rows current while hidden and shows
        // them at once on return; the return refresh replaces only what differs.
        // Only a Home that will be rebuilt has a shelf waiting on that refresh.
        if !staysMounted { awaitingHomeReturnRefresh = true }
        metadataReloadTask?.cancel()
        tasteProfileRefreshTask?.cancel()
        recommendationsFilterTask?.cancel()
        savedShelvesReloadTask?.cancel()
        cancelContinueWatchingResume()
    }

    private func reloadSavedHomeShelves() {
        savedShelvesReloadTask?.cancel()
        savedShelvesReloadTask = Task {
            await viewModel.loadSavedHomeShelves(lists: requestedSavedLists)
        }
    }

    @ViewBuilder private func homeShelf(_ section: DiscoverHomeSection, catalogRows: [DiscoverMediaRowSpec]) -> some View {
        switch section {
        case .heading: EmptyView()
        case .featured: featuredStage
        case .services:
            if let browser = viewModel.serviceBrowser {
                if appState.networkMonitor.isConnected {
                    ServiceShelf(browser: browser, configure: openMetadataSettings,
                                 edgeMargin: MediaRowScrollCuePolicy.horizontalEffectMargin) { destination in
                        guard appState.selectedTab == .discover, appState.activePlayerSession == nil,
                              !appState.isResettingAllData, viewModel.serviceBrowser === browser else { return }
                        rememberHomeSection(.services)
                        browser.open(destination)
                    }
                    .padding(.horizontal, MediaRowScrollCuePolicy.horizontalEffectMargin)
                } else {
                    watchDownloadsButton.padding(.horizontal, MediaRowScrollCuePolicy.horizontalEffectMargin)
                }
            }
        case .continueWatching:
            VStack(alignment: .leading, spacing: 28) {
                continueWatchingShelf
                yawfContinueWatchingShelf
                if noticePlacement == .afterContinueWatching, !showsFirstRunSetup, let error = viewModel.error {
                    discoverStatePanel(error: error, compact: true)
                        .padding(.horizontal, MediaRowScrollCuePolicy.horizontalEffectMargin)
                }
            }
        case .recommendations: aiCuratedSection
        case .savedList(let list):
            VStack(alignment: .leading, spacing: 28) {
                MediaRow(title: list.displayName, symbol: section.layoutSymbol, items: savedItems(for: list),
                    userRatings: userRatings, animationDelay: 0,
                    allowsPosterLibrary: viewModel.allowsLocalSavedShelves && !viewModel.isUsingYAWFCatalog,
                    discoverViewport: viewModel.homeViewport, discoverShelf: section,
                    onSeeAll: { openSavedList(list) }) { item in
                    guard requestedSavedLists.contains(list), appState.activePlayerSession == nil else { return }
                    rememberHomeSection(section)
                    appState.discoverDetailRoute = DiscoverNavigationPolicy.browseRoute(for: item)
                }
                if noticePlacement == .afterSavedList(list), !showsFirstRunSetup, let error = viewModel.error {
                    discoverStatePanel(error: error, compact: true)
                        .padding(.horizontal, MediaRowScrollCuePolicy.horizontalEffectMargin)
                }
            }
        case .catalog(let id):
            if let row = catalogRows.first(where: { $0.id == id }) {
                let restrictedTitle = row.kind.flatMap { viewModel.yawfDiscoveryAudience?.collectionTitle(for: $0) }
                let ranked = restrictedTitle == nil && row.kind?.usesRanking(for: viewModel.discoverySemantics) == true
                MediaRow(
                    title: restrictedTitle ?? row.kind?.railTitle(for: viewModel.discoverySemantics) ?? row.title,
                    symbol: row.symbol,
                    items: ranked ? Array(row.items.prefix(10)) : row.items,
                    userRatings: userRatings,
                    animationDelay: row.animationDelay,
                    ranked: ranked,
                    allowsPosterLibrary: viewModel.allowsLocalSavedShelves && !viewModel.isUsingYAWFCatalog,
                    discoverViewport: viewModel.homeViewport,
                    discoverShelf: section,
                    onSeeAll: row.kind.map { kind in
                        {
                            rememberHomeSection(section)
                            appState.discoverCollectionDetailRoute = nil
                            appState.discoverCollectionSelection = kind
                        }
                    }
                ) { item in
                    openCatalogItem(item, in: row)
                }
                #if DEBUG && targetEnvironment(simulator)
                .modifier(FunctionalSimulatorQA.DiscoverShelfPositionProbe(isPopularShelf: row.kind == .popularMovies))
                #endif
            }
        }
    }

    private func presentHomeLayout() {
        guard !appState.isResettingAllData, appState.activePlayerSession == nil, resumingItemID == nil else { return }
        homeLayoutStore.reload()
        homeLayoutRequest = .init(snapshot: homeLayoutStore.snapshot)
    }

    /// The Featured banner is the first thing on Home: nothing (offline
    /// note, error, loading skeleton) sits above it.
    private func featuredBannerLeads(_ sections: [DiscoverHomeSection]) -> Bool {
        // A stacked (narrow window / large text) banner is an inset card whose
        // own buttons sit top-leading: the slim action row goes above it.
        let stacked = DiscoverFeaturedStageLayout.stacksInformation(viewportIsNarrow: heroViewportIsNarrow,
            textSize: dynamicTypeSize,
            heroHeight: DiscoverFeaturedStageLayout.stageHeight(preferred: heroHeight, lineup: heroItems))
        return !stacked && sections.dropFirst().first == .featured
            && discoverLoadingPresentation != .blockingSkeleton
            && !(DiscoverErrorPresentationPolicy.notice(for: networkMode) != nil && viewModel.error == nil)
            && !(noticePlacement == .beforeContent && viewModel.error != nil)
    }

    /// Without a leading banner, Home's actions sit in a slim row at the top.
    private var homeHeading: some View {
        HStack(alignment: .center, spacing: 12) {
            homeStatus
            Spacer(minLength: 16)
            FlowLayout(spacing: 10) { homeActions }
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, MediaRowScrollCuePolicy.horizontalEffectMargin)
        .padding(.top, 20)
        .padding(.bottom, -12)
    }

    /// Home's actions floating over the top of the Featured banner.
    private var bannerActions: some View {
        HStack(spacing: 8) {
            homeStatus
            homeActions
        }
        .featuredBannerBar()
        .padding(.top, 18)
        .padding(.trailing, MediaRowScrollCuePolicy.horizontalEffectMargin + 8)
    }

    /// Refreshing and catalog-source status, small, beside the actions.
    @ViewBuilder private var homeStatus: some View {
        if discoverLoadingPresentation == .refreshingRetainedContent {
            ProgressView().controlSize(.small)
                .accessibilityLabel(DiscoverLoadingPresentationPolicy.refreshTitle)
        }
        if viewModel.isUsingYAWFCatalog {
            let source = viewModel.yawfDiscoveryAudience == .moviesOnly ? "Curated movies from YAWF Stream" : "Catalog from YAWF Stream"
            Image(systemName: "server.rack")
                .font(.caption)
                .foregroundStyle(VPColor.textSecondary)
                .frame(minWidth: 28, minHeight: 28)
                .help(source)
                .accessibilityLabel(source)
                .accessibilityIdentifier("discover.yawfCatalog")
        }
    }

    /// No movie and TV catalog: Movies, TV Shows and Customize Home have nothing to show (journey J2).
    private var lacksCatalog: Bool { viewModel.error?.requiresMetadataSetupAction == true }

    private var showsFirstRunSetup: Bool {
        CatalogSetupPolicy.showsFirstRunSetup(lacksCatalog: lacksCatalog, hasDebridAccount: hasDebridAccount)
    }

    private func refreshDebridAccount() async {
        guard let configs = try? await appState.database.fetchAllDebridConfigs(), !Task.isCancelled else { return }
        hasDebridAccount = configs.contains { $0.isActive }
    }

    @ViewBuilder private var homeActions: some View {
        if !lacksCatalog {
            catalogActions
        }
    }

    @ViewBuilder private var catalogActions: some View {
        ForEach([DiscoverCatalogKind.trendingMovies, .trendingShows]) { kind in
            if kind.isAvailable(for: viewModel.discoverySemantics), viewModel.yawfDiscoveryAudience?.allows(kind) != false {
                Button {
                    appState.discoverCollectionDetailRoute = nil
                    appState.discoverCollectionSelection = kind
                } label: {
                    FeaturedBannerChip { Text(kind == .trendingMovies ? "Movies" : "TV Shows") }
                }
                .buttonStyle(.plain)
                .foregroundStyle(VPColor.textPrimary)
                #if os(visionOS)
                .hoverEffect(.highlight)
                #endif
            }
        }
        Button(action: presentHomeLayout) {
            FeaturedBannerChip(isSymbol: true) {
                Label("Customize Home", systemImage: "slider.horizontal.3").labelStyle(.iconOnly)
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(VPColor.textPrimary)
        #if os(visionOS)
        .hoverEffect(.highlight)
        #endif
        .disabled(resumingItemID != nil || appState.isResettingAllData)
        .help("Customize Home")
        .accessibilityIdentifier("discover.layout.open")
        .featuredBannerSymbolTarget()
    }

    private var secondarySetupActionTint: Color {
        VPColor.neutral.opacity(0.95)
    }

    private var secondarySetupActionForeground: Color {
        VPColor.neutral.opacity(0.9)
    }

    @ViewBuilder
    private func discoverStatePanel(error: AppError, compact: Bool = false) -> some View {
        let presentation = DiscoverErrorPresentationPolicy.presentation(for: error)
        if presentation.isSetupError {
            VPCard {
                VStack(alignment: .leading, spacing: VPSpace.normal) {
                    VPSectionHeader(title: presentation.headline, systemImage: "film")
                    Text(presentation.message)
                        .font(.subheadline)
                        .foregroundStyle(VPColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    FlowLayout(spacing: VPSpace.snug) {
                        Button("Connect Catalog", systemImage: "link", action: openMetadataSettings)
                            .buttonStyle(VPButtonStyle(kind: .primary))
                            .disabled(resumingItemID != nil || appState.isResettingAllData)
                            .accessibilityIdentifier("discover.connectMetadata")
                        watchDownloadsButton
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityIdentifier("discover.catalogSetup")
        } else {
            catalogFailurePanel(presentation, compact: compact)
        }
    }

    private func catalogFailurePanel(_ presentation: DiscoverErrorPresentation, compact: Bool) -> some View {
        let accent: Color = .orange

        return CinematicStateCard(
            accent: accent,
            artworkName: presentation.artworkName,
            minHeight: compact ? 156 : 228
        ) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 14) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(VPColor.neutral)
                        .frame(width: 50, height: 50)
                        .background(accent.opacity(0.26), in: Circle())
                        .overlay {
                            Circle()
                                .strokeBorder(VPColor.neutral.opacity(0.16), lineWidth: 1)
                        }

                    VStack(alignment: .leading, spacing: 6) {
                        GlassTag(
                            text: presentation.tagText,
                            tintColor: accent.opacity(0.22),
                            symbol: presentation.tagSymbol
                        )
                        Text(presentation.headline)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(VPColor.neutral)
                        Text(presentation.message)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 0)

                    Button {
                        viewModel.error = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                            .frame(width: 32, height: 32)
                            .background(VPColor.neutral.opacity(0.08), in: Circle())
                            .overlay {
                                Circle()
                                    .strokeBorder(VPColor.neutral.opacity(0.12), lineWidth: 1)
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss error message")
                }

                FlowLayout(spacing: 10) {
                    watchDownloadsButton
                    Button {
                        if DiscoverErrorActionPolicy.retryBehavior(isSetupError: presentation.isSetupError) == .refreshAndDismiss {
                            Task { await reloadDiscoverForLatestMetadataKey() }
                        }
                        viewModel.error = nil
                    } label: {
                        GlassTag(
                            text: presentation.retryTitle,
                            tintColor: secondarySetupActionTint,
                            symbol: "arrow.clockwise",
                            foregroundColor: secondarySetupActionForeground
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var watchDownloadsButton: some View {
        Button("Watch Downloads", systemImage: "play.rectangle", action: watchDownloads)
            .buttonStyle(VPButtonStyle(kind: .secondary))
            .disabled(resumingItemID != nil || appState.isResettingAllData)
            .accessibilityIdentifier("discover.error.watchDownloads")
            .accessibilityHint("Opens videos saved on this device without requiring a catalog.")
    }

    private func openMetadataSettings() {
        guard appState.selectedTab == .discover, !appState.isResettingAllData, resumingItemID == nil,
              viewModel.error?.requiresMetadataSetupAction == true else { return }
        isShowingMetadataSettings = true
    }

    private func closeMetadataSettings() {
        isShowingMetadataSettings = false
    }

    private func watchDownloads() {
        guard appState.selectedTab == .discover, !appState.isResettingAllData, resumingItemID == nil else { return }
        appState.downloadsBrowseWorkspace.selectedTab = .watch
        appState.selectedTab = .downloads
    }

    #if DEBUG && targetEnvironment(simulator)
    private func exerciseMetadataSetupIfRequested() async {
        guard Bundle.main.bundleIdentifier?.hasPrefix("com.tgk30.VPStudio.QuietCatalogSetupQA.") == true,
              ProcessInfo.processInfo.environment["VPSTUDIO_QA_DISCOVER_METADATA_SETUP"] == "1",
              viewModel.error?.requiresMetadataSetupAction == true else { return }
        let directory = URL.documentsDirectory.appending(path: "QA")
        func waitFor(_ name: String) async -> Bool {
            let deadline = ContinuousClock.now + .seconds(45)
            while !Task.isCancelled, appState.selectedTab == .discover, !appState.isResettingAllData,
                  viewModel.error?.requiresMetadataSetupAction == true, ContinuousClock.now < deadline {
                if FileManager.default.fileExists(atPath: directory.appending(path: name).path) { return true }
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return false }
            }
            return false
        }
        PlaybackTrace.emit("QA Home catalog setup ready")
        guard await waitFor("open-metadata") else { return }
        openMetadataSettings()
        guard isShowingMetadataSettings else { return }
        PlaybackTrace.emit("QA Home metadata sheet requested")
        guard await waitFor("close-metadata") else { return }
        closeMetadataSettings()
        PlaybackTrace.emit("QA Home metadata closed; setup retained")
    }

    private func exerciseWatchDownloadsRecovery() async {
        guard Bundle.main.bundleIdentifier?.hasPrefix("com.tgk30.VPStudio.QuietDownloadRecoveryQA.") == true,
              ProcessInfo.processInfo.environment["VPSTUDIO_QA_DISCOVER_WATCH_DOWNLOADS"] == "1",
              viewModel.error?.requiresMetadataSetupAction == true else { return }
        appState.downloadsBrowseWorkspace.selectedTab = .manage
        PlaybackTrace.emit("QA Discover setup recovery ready with Downloads Manage selected")
        let trigger = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("QA/watch-downloads")
        let deadline = ContinuousClock.now + .seconds(35)
        while !Task.isCancelled, ContinuousClock.now < deadline {
            if FileManager.default.fileExists(atPath: trigger.path) {
                guard viewModel.error?.requiresMetadataSetupAction == true,
                      appState.selectedTab == .discover else { return }
                watchDownloads()
                PlaybackTrace.emit("QA Discover Watch Downloads selected watch=\(appState.downloadsBrowseWorkspace.selectedTab == .watch)")
                return
            }
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
        }
    }
    #endif

    // MARK: - AI Curated Section

    @ViewBuilder
    private var aiCuratedSection: some View {
        if let state = aiCuratedSectionState {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 16) {
                            recommendationsHeading.fixedSize()
                            Spacer(minLength: 0)
                            regenerateRecommendationsButton(state)
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            recommendationsHeading
                            regenerateRecommendationsButton(state)
                        }
                    }
                }
                .padding(.horizontal, MediaRowScrollCuePolicy.horizontalEffectMargin)

                if state.isLoading {
                    aiCuratedLoadingView
                } else if state.showsEmptyState {
                    aiCuratedEmptyState
                } else if let primaryRecommendation = state.primaryRecommendation {
                    let primaryPreview = state.primaryPreview ?? primaryRecommendation.toMediaPreview()

                    VStack(alignment: .leading, spacing: 14) {
                        AICuratedHeroCard(
                            preview: primaryPreview,
                            recommendation: primaryRecommendation
                        ) {
                            rememberHomeSection(.recommendations)
                            appState.discoverDetailRoute = DiscoverNavigationPolicy.browseRoute(for: primaryPreview)
                        }

                        if !state.supportingRecommendations.isEmpty {
                            VStack(spacing: 10) {
                                ForEach(state.supportingRecommendations) { recommendation in
                                    let recommendationPreview = viewModel.aiPreview(for: recommendation)
                                    AICuratedSupportingRow(recommendation: recommendation) {
                                        rememberHomeSection(.recommendations)
                                        appState.discoverDetailRoute = DiscoverNavigationPolicy.browseRoute(for: recommendationPreview)
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, MediaRowScrollCuePolicy.horizontalEffectMargin)
                }
            }
            .transition(.opacity)
        }
    }

    private var recommendationsHeading: some View {
        Text("Curated for You")
            .font(MediaRowHeaderStyle.title)
            .foregroundStyle(VPColor.textPrimary)
            .accessibilityAddTraits(.isHeader)
    }

    private func regenerateRecommendationsButton(_ state: DiscoverAICuratedSectionState) -> some View {
        Button {
            Task {
                await viewModel.regenerateAIRecommendations(
                    aiManager: appState.aiAssistantManager,
                    settingsManager: appState.settingsManager
                )
            }
        } label: {
            HStack(spacing: 8) {
                if state.isLoading {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "arrow.trianglehead.2.clockwise")
                }
                Text(state.isLoading ? "Refreshing…" : "Regenerate")
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 14)
            .frame(minHeight: VPSpace.minTapTarget)
            .background(VPColor.neutral.opacity(0.08), in: Capsule())
        }
        .buttonStyle(.plain)
        .foregroundStyle(VPColor.textPrimary)
        .disabled(!state.isRegenerateEnabled)
        #if os(visionOS)
        .hoverEffect(.highlight)
        #endif
    }

    private var aiCuratedLoadingView: some View {
        VStack(alignment: .leading, spacing: 12) {
            SkeletonBlock(width: 560, height: 236, cornerRadius: 22)

            ForEach(0 ..< 3, id: \.self) { _ in
                SkeletonBlock(width: 420, height: 62, cornerRadius: 16)
            }
        }
        .padding(.horizontal, MediaRowScrollCuePolicy.horizontalEffectMargin)
    }

    private var aiCuratedEmptyState: some View {
        // Unified off-state surface (VPStateCard) so the empty AI section shares the app's premium
        // glass aesthetic. Regenerate — the section's existing action — is the single CTA.
        VPStateCard(
            systemImage: "sparkles.tv",
            title: "No AI picks yet",
            message: "Rate a few titles or add more to your library, then regenerate for fresh recommendations.",
            tint: .purple,
            actionTitle: "Regenerate",
            action: {
                Task {
                    await viewModel.regenerateAIRecommendations(
                        aiManager: appState.aiAssistantManager,
                        settingsManager: appState.settingsManager
                    )
                }
            }
        )
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, MediaRowScrollCuePolicy.horizontalEffectMargin)
        .padding(.vertical, 12)
    }

    @MainActor
    private func reloadDiscoverForLatestMetadataKey() async {
        viewModel.configure(database: appState.database)
        let configuration: MetadataProviderConfiguration
        do { configuration = try await appState.browserMetadataConfiguration() }
        catch {
            guard !Task.isCancelled, !DiscoverCollectionErrorPolicy.isCancellation(error) else { return }
            viewModel.showConfigurationError(error)
            await viewModel.loadContinueWatching()
            return
        }
        guard !Task.isCancelled else { return }
        await viewModel.load(configuration: configuration)
        guard !Task.isCancelled, viewModel.showsPersonalizedRecommendations else { return }
        await viewModel.refreshResolvedAIPreviewsIfNeeded()
        guard !Task.isCancelled else { return }
        await viewModel.loadAIRecommendationsIfNeeded(
            aiManager: appState.aiAssistantManager,
            settingsManager: appState.settingsManager
        )
    }

    /// Per-item watch progress (0...1) for Continue Watching tiles, keyed by preview id.
    private var continueWatchingProgress: [String: Double] {
        var result: [String: Double] = [:]
        for entry in viewModel.continueWatching where !entry.history.isCompleted {
            result[entry.preview.continueWatchingRowID] = ContinueWatchingCardPolicy.progress(for: entry.history)
        }
        return result
    }

    private var continueWatchingRemainingSeconds: [String: Double] {
        var result: [String: Double] = [:]
        for entry in viewModel.continueWatching where !entry.history.isCompleted {
            result[entry.preview.continueWatchingRowID] = ContinueWatchingCardPolicy.remainingSeconds(for: entry.history)
        }
        return result
    }

    @ViewBuilder private var continueWatchingShelf: some View {
        let visibleRows = viewModel.continueWatching
        let restartable = Dictionary(visibleRows.compactMap { entry -> (String, WatchHistory)? in
            guard WatchProgressResumePolicy.savedSource(for: entry.history) != nil else { return nil }
            return (entry.preview.continueWatchingRowID, entry.history)
        }, uniquingKeysWith: { first, _ in first })
        let showCards = DiscoverHierarchyPolicy.shouldShowContinueWatching(count: visibleRows.count)
        let pendingAttempt = continueWatchingResumeAttemptID
        if showCards || viewModel.continueWatchingNeedsRetry
            || (continueWatchingOrigin == .continueWatching && (pendingAttempt != nil || continueWatchingFeedback != nil)) {
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                continueWatchingRecovery(in: .continueWatching)
                if showCards || pendingAttempt != nil {
                    MediaRow(
                        title: "Continue Watching",
                        symbol: "play.circle",
                        items: visibleRows.map(\.preview),
                        userRatings: userRatings,
                        animationDelay: DiscoverHierarchyPolicy.continueWatchingDelay,
                        progressByItemID: continueWatchingProgress,
                        savedFramesByItemID: continueWatchingFrames,
                        remainingSecondsByItemID: continueWatchingRemainingSeconds,
                        nextEpisodeItemIDs: Set(visibleRows.lazy.filter { $0.history.isCompleted }.map(\.preview.continueWatchingRowID)),
                        pausesNextEpisodeActions: viewModel.continueWatchingNeedsRetry,
                        resumingItemID: continueWatchingOrigin == .continueWatching ? resumingItemID : nil,
                        cardPresentation: .continueWatching,
                        discoverViewport: viewModel.homeViewport,
                        discoverShelf: .continueWatching,
                        onViewDetails: { preview in
                            cancelContinueWatchingResume()
                            rememberHomeSection(.continueWatching)
                            guard !MediaSource.owns(mediaID: preview.id) else { return appState.openMediaSources() }
                            appState.discoverDetailRoute = DiscoverNavigationPolicy.continueWatchingRoute(for: preview)
                        },
                        onBrowseEpisodes: openContinueWatchingEpisodeGuide,
                        restartableItemIDs: Set(restartable.keys),
                        onStartOver: { preview in
                            guard let history = restartable[preview.continueWatchingRowID] else { return }
                            handleContinueWatchingTap(preview, restartHistory: history)
                        },
                        onRemoveFromShelf: { preview in
                            guard let entry = visibleRows.first(where: {
                                $0.preview.continueWatchingRowID == preview.continueWatchingRowID
                            }) else { return }
                            cancelContinueWatchingResume()
                            changeContinueWatching(.remove(entry.history))
                        },
                        onCancelResume: (continueWatchingOrigin == .continueWatching ? pendingAttempt : nil).map { attemptID in
                            { cancelContinueWatchingResume(attemptID: attemptID) }
                        },
                        isStartingOver: continueWatchingIsStartingOver,
                        shelfActionInProgress: isUpdatingContinueWatching
                    ) { item in
                        handleContinueWatchingTap(item)
                    }
                }
                if let issue = viewModel.continueWatchingReadIssue {
                    // Keep a failed refresh from shifting the retained card
                    // rail or obscuring its Resume actions.
                    ContinueWatchingReadNotice(hasRetainedCards: showCards, issue: issue, retry: retryContinueWatching)
                        .padding(.horizontal, MediaRowScrollCuePolicy.horizontalEffectMargin)
                }
            }
        }
    }

    @ViewBuilder private var yawfContinueWatchingShelf: some View {
        if let result = currentYAWFContinuation {
            if let history = result.history, let viewport = result.viewport,
               !history.cards.isEmpty || result.next != nil {
                YAWFHomeContinueWatchingShelf(history: history, viewport: viewport, next: result.next,
                    isOpeningNext: openingYAWFNextEpisode != nil,
                    isReadOnly: !result.allowsPlayback,
                    isNextOnHold: result.nextIsOnHold,
                    onNext: { openYAWFNextEpisode($0, scope: result.scope) },
                    onBrowseEpisodes: { guide in
                        guard result.scope == yawfContinuationScope else { return }
                        openingYAWFNextEpisode = nil
                        openYAWFEpisodeGuide(guide, scope: result.scope)
                    },
                    isCheckingEpisodeGuide: yawfEpisodeGuideCheck != nil) { selection in
                    guard result.scope == yawfContinuationScope else { return }
                    openingYAWFNextEpisode = nil
                    if selection.entry.queuedNext {
                        openYAWFEpisodeGuide(.queuedVersions(selection, featured: false), scope: result.scope)
                    } else {
                        openYAWFResume(selection, scope: result.scope)
                    }
                }
                .id(ObjectIdentifier(viewport))
                yawfGuideNotice(forFeatured: false, result: result)
                if !result.allowsPlayback {
                    YAWFHomeHistoryReadNotice(isChecking: result.isChecking, retry: refreshYAWFContinuation)
                        .padding(.horizontal, MediaRowScrollCuePolicy.horizontalEffectMargin)
                }
            } else if result.failed {
                VPStateCard(systemImage: "clock.badge.exclamationmark", title: "YAWF history unavailable",
                    message: "Continue Watching on this device is unchanged.",
                    actionTitle: "Retry Server History", action: refreshYAWFContinuation)
                    .padding(.horizontal, MediaRowScrollCuePolicy.horizontalEffectMargin)
            }
            if let recovery = result.nextRecovery {
                YAWFHomeNextRecoveryNotice(recovery: recovery,
                    isRetrying: result.nextLookupID != nil || openingYAWFNextEpisode != nil) {
                    retryYAWFNextEpisode(recovery, scope: result.scope)
                }
                .padding(.horizontal, MediaRowScrollCuePolicy.horizontalEffectMargin)
            }
        }
    }

    private func refreshYAWFContinuation() {
        let previous = currentYAWFContinuation
        resetYAWFContinuation()
        if let scope = yawfContinuationScope {
            yawfContinuationResult = previous?.readOnly(in: scope, failed: false)
        }
    }

    private func resetYAWFContinuation() {
        yawfContinuationRevision = UUID()
        yawfContinuationResult = nil
        yawfContinuationSheet = nil
        openingYAWFNextEpisode = nil
        cancelYAWFEpisodeGuideCheck()
    }

    private func loadYAWFContinuation(_ scope: YAWFContinuationScope) async {
        guard scope == yawfContinuationScope else { return }
        let previous = currentYAWFContinuation
        do {
            let read = try await scope.access.client.refreshHomeContinueWatching(catalogAccess: scope.access,
                audience: scope.audience, previous: previous?.visibleSelection)
            guard !Task.isCancelled, scope == yawfContinuationScope else { return }
            guard case .current(let result) = read else {
                if read == .keepReadOnly, let retained = previous?.readOnly(in: scope, failed: true) {
                    yawfContinuationResult = retained
                } else {
                    retireYAWFContinuation(scope)
                }
                return
            }
            if result == nil { viewModel.homeViewport.forgetServerContinueWatching() }
            let candidate = result?.nextCandidate
            let viewport = (result?.selections.first ?? candidate?.completion).map {
                viewModel.homeViewport.serverContinueWatchingViewport(for: $0, audience: scope.audience)
            }
            yawfContinuationResult = .init(scope: scope, history: result, viewport: viewport, failed: false,
                                           next: result?.retainedNextEpisode(previous?.next),
                                           nextLookupID: candidate.map { _ in UUID() })
        } catch is CancellationError {
            // A superseded Home has nothing to publish.
        } catch {
            guard !Task.isCancelled, scope == yawfContinuationScope else { return }
            retireYAWFContinuation(scope)
        }
    }

    private func loadYAWFNextEpisode(after candidate: YAWFHomeContinueWatching.NextCandidate,
                                     scope: YAWFContinuationScope, lookupID: UUID) async {
        guard yawfContinuationScope == scope, yawfNextEpisodeLookupID == lookupID else { return }
        let check = await YAWFHomeNextCheck.run {
            try await scope.access.client.homeNextEpisode(after: candidate)
        }
        guard !Task.isCancelled, yawfContinuationScope == scope, yawfNextEpisodeLookupID == lookupID else { return }
        yawfContinuationResult?.nextLookupID = nil
        switch check {
        case .checked(let next):
            yawfContinuationResult?.next = next
            yawfContinuationResult?.nextRecovery = nil
        case .unavailable:
            yawfContinuationResult?.nextRecovery = .find
        case .retired:
            retireYAWFContinuation(scope)
        }
    }

    private func retryYAWFNextEpisode(_ recovery: YAWFHomeNextRecovery, scope: YAWFContinuationScope) {
        guard currentYAWFContinuation?.scope == scope, currentYAWFContinuation?.nextRecovery == recovery,
              yawfEpisodeGuideCheck == nil,
              yawfNextEpisodeLookupID == nil, openingYAWFNextEpisode == nil, yawfContinuationSheet == nil else { return }
        switch recovery {
        case .find:
            guard currentYAWFContinuation?.history?.nextCandidate != nil else { return }
            yawfContinuationResult?.nextLookupID = UUID()
        case .open:
            guard let next = currentYAWFContinuation?.next else { return }
            openYAWFNextEpisode(next, scope: scope)
        }
    }

    private func retireYAWFContinuation(_ scope: YAWFContinuationScope) {
        cancelYAWFEpisodeGuideCheck()
        viewModel.homeViewport.forgetServerContinueWatching()
        yawfContinuationSheet = nil
        yawfContinuationResult = .init(scope: scope, history: nil, viewport: nil, failed: true)
    }

    private func openYAWFResume(_ selection: YAWFExactSearchResume, scope: YAWFContinuationScope,
                                featured: MediaPreview? = nil) {
        guard ownsNavigation, selection.entry.canChooseResumeSource, yawfContinuationSheet == nil,
              yawfEpisodeGuideCheck == nil, openingYAWFNextEpisode == nil,
              resumingItemID == nil, !appState.isPlayerSessionClosing(nil),
              let current = currentYAWFContinuation, current.scope == scope, current.allowsPlayback,
              let history = current.history else { return }
        if let featured {
            guard history.featuredPosition(for: featured) == .resume(selection) else { return }
        } else {
            guard history.presentedCards(with: current.next).contains(where: { $0.selection == selection }) else { return }
        }
        rememberHomeSection(featured == nil ? .continueWatching : .featured)
        yawfContinuationSheet = .init(scope: scope, selection: selection, fromFeatured: featured != nil)
    }

    private func openYAWFNextEpisode(_ next: YAWFHomeNextEpisode, scope: YAWFContinuationScope,
                                     fromFeatured: Bool = false) {
        guard ownsNavigation, openingYAWFNextEpisode == nil, yawfContinuationSheet == nil, yawfEpisodeGuideCheck == nil,
              resumingItemID == nil, !appState.isPlayerSessionClosing(nil),
              yawfContinuationScope == scope, currentYAWFContinuation?.nextIsOnHold == false,
              currentYAWFContinuation?.next == next else { return }
        let ticket = UUID()
        openingYAWFNextEpisode = (ticket, fromFeatured ? next.preview.id : nil)
        Task { @MainActor in
            defer { if openingYAWFNextEpisode?.ticket == ticket { openingYAWFNextEpisode = nil } }
            let check = await YAWFHomeNextCheck.run {
                try await scope.access.client.canOpenHomeNextEpisode(next, catalogAccess: scope.access, audience: scope.audience)
            }
            guard !Task.isCancelled, openingYAWFNextEpisode?.ticket == ticket, yawfContinuationScope == scope,
                  resumingItemID == nil, !appState.isPlayerSessionClosing(nil),
                  currentYAWFContinuation?.next == next, yawfContinuationSheet == nil, ownsNavigation else { return }
            if fromFeatured {
                guard homeLayoutStore.snapshot.layout.isShown(.featured), homeLayoutRequest == nil,
                      viewModel.featuredWorkspace.selectedTitle(in: heroItems.map(\.id)) == next.preview.id else { return }
            }
            switch check {
            case .checked(true):
                yawfContinuationResult?.nextRecovery = nil
                rememberHomeSection(fromFeatured ? .featured : .continueWatching)
                appState.discoverDetailRoute = DiscoverNavigationPolicy.serverNextEpisodeRoute(for: next)
            case .checked(false):
                resetYAWFContinuation()
            case .unavailable:
                yawfContinuationResult?.nextRecovery = .open
            case .retired:
                retireYAWFContinuation(scope)
            }
        }
    }

    private func cancelYAWFEpisodeGuideCheck() {
        yawfEpisodeGuideCheck?.task.cancel()
        yawfEpisodeGuideCheck = nil
        yawfEpisodeGuideRetry = nil
    }

    private func yawfGuideDestination(for guide: YAWFHomeEpisodeGuide, in result: YAWFContinuationResult) -> MediaPreview? {
        guard result.allowsPlayback, result.scope.audience == .full, let history = result.history else { return nil }
        var featured: MediaPreview?
        if guide.isFeatured {
            guard homeLayoutStore.snapshot.layout.isShown(.featured) else { return nil }
            let lineup = heroItems
            let selectedID = viewModel.featuredWorkspace.selectedTitle(in: lineup.map(\.id))
            featured = lineup.first { $0.id == selectedID }
        }
        return guide.destination(in: history, next: result.next, nextIsOnHold: result.nextIsOnHold, featured: featured)
    }

    private func readySourceGuide(for sheet: YAWFContinuationSheet) -> (() -> Void)? {
        let guide: YAWFHomeEpisodeGuide = sheet.fromFeatured ? .featured(sheet.selection) : .saved(sheet.selection)
        guard let current = currentYAWFContinuation, current.scope == sheet.scope,
              yawfGuideDestination(for: guide, in: current) != nil else { return nil }
        return {
            guard yawfContinuationSheet?.id == sheet.id, let latest = currentYAWFContinuation,
                  latest.scope == sheet.scope, yawfGuideDestination(for: guide, in: latest) != nil else { return }
            yawfContinuationSheet = nil
            openYAWFEpisodeGuide(guide, scope: sheet.scope)
        }
    }

    @ViewBuilder private func yawfGuideNotice(forFeatured: Bool, result: YAWFContinuationResult) -> some View {
        if yawfEpisodeGuideCheck?.guide.isFeatured == forFeatured {
            YAWFHomeEpisodeGuideNotice(isChecking: true, retry: {})
                .padding(.horizontal, MediaRowScrollCuePolicy.horizontalEffectMargin)
        } else if let retry = yawfEpisodeGuideRetry, retry.isFeatured == forFeatured,
                  yawfGuideDestination(for: retry, in: result) != nil {
            YAWFHomeEpisodeGuideNotice(isChecking: false) { openYAWFEpisodeGuide(retry, scope: result.scope) }
                .padding(.horizontal, MediaRowScrollCuePolicy.horizontalEffectMargin)
        }
    }

    private func openYAWFEpisodeGuide(_ guide: YAWFHomeEpisodeGuide, scope: YAWFContinuationScope) {
        func currentDestination() -> MediaPreview? {
            guard !Task.isCancelled, ownsNavigation, homeLayoutRequest == nil, resumingItemID == nil,
                  yawfContinuationSheet == nil, openingYAWFNextEpisode == nil, !appState.isPlayerSessionClosing(nil),
                  let current = currentYAWFContinuation, current.scope == scope else { return nil }
            return yawfGuideDestination(for: guide, in: current)
        }

        guard yawfEpisodeGuideCheck == nil, currentDestination() != nil else { return }
        yawfEpisodeGuideRetry = nil
        let id = UUID()
        let task = Task { @MainActor in
            defer { if yawfEpisodeGuideCheck?.id == id { yawfEpisodeGuideCheck = nil } }
            guard yawfEpisodeGuideCheck?.id == id, currentDestination() != nil else { return }
            let check = await YAWFHomeNextCheck.run { try await guide.canOpen(using: scope.access) }
            guard yawfEpisodeGuideCheck?.id == id, let destination = currentDestination(),
                  let route = DiscoverNavigationPolicy.episodeGuideRoute(for: destination) else { return }
            switch check {
            case .checked(true):
                rememberHomeSection(guide.isFeatured ? .featured : .continueWatching)
                appState.discoverDetailRoute = guide.route(for: destination, otherwise: route)
            case .checked(false):
                refreshYAWFContinuation()
            case .unavailable:
                yawfEpisodeGuideRetry = guide
            case .retired:
                retireYAWFContinuation(scope)
            }
        }
        yawfEpisodeGuideCheck = (id, guide, task)
    }

    private func retryContinueWatching() async {
        let generation = appState.dataMutationGeneration
        func ownsHome() -> Bool {
            appState.selectedTab == .discover && appState.discoverDetailRoute == nil
                && appState.discoverCollectionSelection == nil && !appState.isResettingAllData
                && appState.dataMutationGeneration == generation
        }
        guard ownsHome() else { return }
        await viewModel.loadContinueWatching(canPublish: ownsHome)
    }

    @ViewBuilder
    private func continueWatchingRecovery(in section: DiscoverHomeSection) -> some View {
        if continueWatchingOrigin == section {
            if let feedback = continueWatchingFeedback {
                ContinueWatchingShelfStatus(feedback: feedback, isUpdating: isUpdatingContinueWatching || resumingItemID != nil,
                                            onUndo: { changeContinueWatching(.undo($0)) },
                                            onDismiss: { continueWatchingFeedback = nil })
                    .padding(.horizontal, MediaRowScrollCuePolicy.horizontalEffectMargin)
            }
            if let notice = continueWatchingSourceNotice,
               let item = viewModel.continueWatching.first(where: {
                !$0.history.isCompleted && $0.preview.continueWatchingRowID == notice.rowID
            }) {
                let preview = item.preview
                ResumeReadyLinkRecovery(subject: "\(preview.title) · \(ContinueWatchingCardPolicy.detail(for: preview))",
                    failure: notice.failure, settings: appState.settingsManager,
                    isStartingOver: notice.restartHistory != nil,
                    onRetry: {
                        guard ownsContinueWatchingRecovery(notice, showing: item.history, in: section) else { return }
                        handleContinueWatchingTap(preview, from: section, restartHistory: notice.restartHistory)
                    },
                    onDetails: {
                        guard ownsContinueWatchingRecovery(notice, showing: item.history, in: section) else { return }
                        rememberHomeSection(section)
                        continueWatchingSourceNotice = nil
                        guard !notice.failure.opensSources else { return appState.openMediaSources() }
                        appState.discoverDetailRoute = DiscoverNavigationPolicy.continueWatchingRoute(for: preview)
                    },
                    onDismiss: {
                        if continueWatchingSourceNotice?.attemptID == notice.attemptID { continueWatchingSourceNotice = nil }
                    })
                    .padding(.horizontal, MediaRowScrollCuePolicy.horizontalEffectMargin)
            }
        }
    }

    private func openContinueWatchingEpisodeGuide(_ displayed: MediaPreview) {
        guard appState.selectedTab == .discover, appState.discoverDetailRoute == nil,
              appState.discoverCollectionSelection == nil, appState.activePlayerSession == nil,
              !appState.isPlayerSessionClosing(nil), !appState.isResettingAllData,
              !isUpdatingContinueWatching,
              let current = viewModel.continueWatching.first(where: {
                  $0.preview.type == displayed.type && $0.preview.continueWatchingRowID == displayed.continueWatchingRowID
              }),
              let route = DiscoverNavigationPolicy.episodeGuideRoute(for: current.preview) else { return }
        cancelContinueWatchingResume()
        rememberHomeSection(.continueWatching)
        appState.discoverDetailRoute = route
    }

    private func ownsContinueWatchingRecovery(_ notice: DiscoverSavedResumeNotice, showing history: WatchHistory,
                                              in section: DiscoverHomeSection) -> Bool {
        guard appState.selectedTab == .discover, appState.discoverDetailRoute == nil,
              appState.discoverCollectionSelection == nil, appState.activePlayerSession == nil,
              !appState.isResettingAllData, continueWatchingOrigin == section,
              resumingItemID == nil, !isUpdatingContinueWatching else { return false }
        let live = viewModel.continueWatching.first { $0.preview.continueWatchingRowID == notice.rowID }
        return notice.owns(currentAttempt: continueWatchingSourceNotice?.attemptID, generation: appState.dataMutationGeneration,
                           displayed: history, current: live?.history)
    }

    private var featuredServerHistory: DiscoverFeaturedServerHistory? {
        guard viewModel.isUsingYAWFCatalog else { return nil }
        guard homeLayoutStore.snapshot.layout.isShown(.continueWatching) else { return .hidden }
        guard let current = currentYAWFContinuation, !current.isChecking else { return .checking }
        guard !current.failed else { return .failed }
        guard let history = current.history else { return .hidden }
        return .ready(history, next: current.next, checkingNext: current.nextLookupID != nil, recovery: current.nextRecovery)
    }

    private func featuredAction(for item: MediaPreview) -> DiscoverFeaturedPlaybackPresentation {
        DiscoverFeaturedContinuationPolicy.presentation(for: item, in: viewModel.continueWatching, server: featuredServerHistory)
    }

    private var featuredStage: some View {
        let lineup = heroItems
        let height = DiscoverFeaturedStageLayout.stageHeight(preferred: heroHeight, lineup: lineup)
        let openingAttempt = continueWatchingOrigin == .featured ? continueWatchingResumeAttemptID : nil
        let recoveryIsShowing = isShowingFeaturedRecovery(in: lineup)
        let serverNextNeedsAttention = currentYAWFContinuation.map { result in
            guard result.nextLookupID != nil || result.nextRecovery != nil,
                  let titleID = result.history?.nextCandidate?.target.key.media else { return false }
            return viewModel.featuredWorkspace.selectedTitle(in: lineup.map(\.id)) == titleID
        } ?? false
        return VStack(alignment: .leading, spacing: VPSpace.tight) {
            DiscoverFeaturedStage(
                items: lineup, workspace: viewModel.featuredWorkspace, height: height,
                stacksInformation: DiscoverFeaturedStageLayout.stacksInformation(
                    viewportIsNarrow: heroViewportIsNarrow, textSize: dynamicTypeSize, heroHeight: height
                ),
                isSurfaceActive: isShown && appState.discoverDetailRoute == nil
                    && appState.discoverCollectionSelection == nil && appState.activePlayerSession == nil
                    && homeLayoutRequest == nil && yawfContinuationSheet == nil && !appState.isSwitchingYAWFViewingProfile
                    && !appState.isMainWindowSuppressedForPlayer && !appState.isResettingAllData && !suppressSetupSurface,
                primaryAction: featuredAction,
                isOpening: openingAttempt != nil || openingYAWFNextEpisode?.featuredID != nil
                    || yawfEpisodeGuideCheck?.guide.isFeatured == true,
                onPlay: handleFeaturedPrimaryAction,
                onDetails: { item in
                    cancelContinueWatchingResume()
                    rememberHomeSection(.featured)
                    appState.discoverDetailRoute = DiscoverNavigationPolicy.browseRoute(for: item)
                },
                recoveryIsShowing: recoveryIsShowing || serverNextNeedsAttention || yawfEpisodeGuideRetry?.isFeatured == true,
                historyRevision: yawfContinuationScope?.revision,
                onManuallySelect: dismissRecoveryForAnotherFeaturedTitle,
                details: { viewModel.featuredDetails.details(for: $0) },
                detailsGeneration: viewModel.featuredDetails.generation,
                logoLanguage: viewModel.featuredLogoLanguage,
                showsWatchlist: viewModel.allowsLocalSavedShelves && !viewModel.isUsingYAWFCatalog,
                loadDetails: { await viewModel.loadFeaturedDetails(for: $0) }
            )
            .id(viewModel.featuredWorkspace.resetGeneration)
            .overlay(alignment: .topTrailing) {
                if featuredBannerLeads(homeSections) { bannerActions }
            }
            if let openingAttempt {
                SavedResumePendingControls { cancelContinueWatchingResume(attemptID: openingAttempt) }
                    .padding(.horizontal, MediaRowScrollCuePolicy.horizontalEffectMargin)
            }
            if recoveryIsShowing {
                continueWatchingRecovery(in: .featured)
            }
            if let result = currentYAWFContinuation {
                yawfGuideNotice(forFeatured: true, result: result)
            }
        }
    }

    private func isShowingFeaturedRecovery(in lineup: [MediaPreview]) -> Bool {
        guard continueWatchingOrigin == .featured, let featuredRecoveryTitleID,
              viewModel.featuredWorkspace.selectedTitle(in: lineup.map(\.id)) == featuredRecoveryTitleID else { return false }
        if continueWatchingFeedback != nil { return true }
        guard let notice = continueWatchingSourceNotice else { return false }
        return viewModel.continueWatching.contains {
            !$0.history.isCompleted && $0.preview.continueWatchingRowID == notice.rowID
        }
    }

    private func dismissRecoveryForAnotherFeaturedTitle(_ selectedID: String) {
        if yawfEpisodeGuideRetry?.isFeatured == true { yawfEpisodeGuideRetry = nil }
        guard continueWatchingOrigin == .featured, featuredRecoveryTitleID != selectedID else { return }
        featuredRecoveryTitleID = nil
        continueWatchingFeedback = nil
        continueWatchingSourceNotice = nil
    }

    private func handleFeaturedPrimaryAction(_ item: MediaPreview, displayed: DiscoverFeaturedPlaybackPresentation) {
        guard resumingItemID == nil, appState.activePlayerSession == nil, !appState.isPlayerSessionClosing(nil),
              appState.selectedTab == .discover, appState.discoverDetailRoute == nil,
              appState.discoverCollectionSelection == nil, !appState.isResettingAllData,
              !appState.isSwitchingYAWFViewingProfile, yawfContinuationSheet == nil,
              yawfEpisodeGuideCheck == nil, openingYAWFNextEpisode == nil,
              heroItems.contains(item), viewModel.featuredWorkspace.selectedTitle(in: heroItems.map(\.id)) == item.id else { return }
        featuredRecoveryTitleID = item.id
        let current = featuredAction(for: item)
        guard current == displayed else {
            continueWatchingOrigin = .featured
            continueWatchingSourceNotice = nil
            continueWatchingFeedback = .init(title: "Saved position changed",
                detail: "Nothing started. Check the updated action on this title.")
            return
        }
        if let action = current.serverAction {
            if continueWatchingOrigin == .featured {
                continueWatchingFeedback = nil
                continueWatchingSourceNotice = nil
            }
            switch action {
            case .checking, .checkingNext: return
            case .retryHistory: refreshYAWFContinuation()
            case .retryNext:
                if let scope = yawfContinuationScope { retryYAWFNextEpisode(.find, scope: scope) }
            case .resume(let selection):
                if let scope = yawfContinuationScope { openYAWFResume(selection, scope: scope, featured: item) }
            case .queued(let selection):
                if let scope = yawfContinuationScope {
                    openYAWFEpisodeGuide(.queuedVersions(selection, featured: true), scope: scope)
                }
            case .next(let next, _):
                if let scope = yawfContinuationScope { openYAWFNextEpisode(next, scope: scope, fromFeatured: true) }
            case .lastWatched(let selection):
                if let scope = yawfContinuationScope { openYAWFEpisodeGuide(.featured(selection), scope: scope) }
            case .episodes:
                rememberHomeSection(.featured)
                appState.discoverDetailRoute = DiscoverNavigationPolicy.episodeGuideRoute(for: item)
            case .play:
                rememberHomeSection(.featured)
                appState.discoverDetailRoute = DiscoverNavigationPolicy.playRoute(for: item)
            }
        } else if let row = DiscoverFeaturedContinuationPolicy.row(for: item, in: viewModel.continueWatching) {
            handleContinueWatchingTap(row.preview, from: .featured)
        } else {
            rememberHomeSection(.featured)
            appState.discoverDetailRoute = DiscoverNavigationPolicy.playRoute(for: item)
        }
    }

    /// Only project a path and revision here. Visible cards resolve/decode
    /// the managed file off-main, if they need fallback artwork.
    private var continueWatchingFrames: [String: SavedFrameArtworkReference] {
        var result: [String: SavedFrameArtworkReference] = [:]
        for entry in viewModel.continueWatching where !entry.history.isCompleted {
            result[entry.preview.continueWatchingRowID] = SavedFrameArtworkReference(history: entry.history)
        }
        return result
    }

    /// Reopen the exact saved copy. If it isn't ready, explain that here;
    /// only an explicit Details action leaves Home for source selection.
    private func handleContinueWatchingTap(_ preview: MediaPreview, from section: DiscoverHomeSection = .continueWatching,
                                          restartHistory: WatchHistory? = nil) {
        guard appState.discoverDetailRoute == nil, appState.discoverCollectionSelection == nil,
              !appState.isResettingAllData else { return }
        rememberHomeSection(section)
        // A different card supersedes the old attempt. Its UUID and
        // cancellation fence prevent a late result from opening over this one.
        guard !MediaRow.resumeBlocksCard(preview.continueWatchingRowID, resumingItemID: resumingItemID) else { return }
        cancelContinueWatchingResume()
        if section == .featured || continueWatchingOrigin != section { continueWatchingFeedback = nil }
        continueWatchingOrigin = section
        continueWatchingSourceNotice = nil
        guard appState.activePlayerSession == nil else {
            continueWatchingFeedback = .anotherVideo(isStartingOver: restartHistory != nil)
            return
        }
        guard let entry = viewModel.continueWatching.first(where: {
            $0.preview.continueWatchingRowID == preview.continueWatchingRowID
        }) else {
            continueWatchingFeedback = .init(title: "Saved position changed",
                detail: "Nothing started. Check the updated Continue Watching cards.")
            return
        }
        guard !entry.history.isCompleted || !viewModel.continueWatchingNeedsRetry else { return }
        let resumeItemID = preview.continueWatchingRowID
        let attemptID = UUID()
        resumingItemID = resumeItemID
        continueWatchingIsStartingOver = restartHistory != nil
        continueWatchingResumeAttemptID = attemptID
        let fence = ResumeHistoryCommitFence()
        continueWatchingResumeFence = fence
        let generation = appState.dataMutationGeneration
        continueWatchingResumeTask = Task { @MainActor in
            defer { clearContinueWatchingResumeState(for: attemptID) }
            @MainActor func ownsAttempt() -> Bool {
                !Task.isCancelled && continueWatchingResumeAttemptID == attemptID && appState.selectedTab == .discover
                    && appState.discoverDetailRoute == nil && appState.discoverCollectionSelection == nil
                    && appState.dataMutationGeneration == generation && !appState.isResettingAllData
            }
            func publishRecovery(_ failure: SavedResumeSourceFailure) {
                continueWatchingSourceNotice = .init(attemptID: attemptID, generation: generation,
                    rowID: resumeItemID, failure: failure, restartHistory: restartHistory)
            }
            if entry.history.isCompleted, restartHistory == nil {
                await openDiscoverPlayNext(entry) { ownsAttempt() && !viewModel.continueWatchingNeedsRetry }
                return
            }
            let resolution: Result<PlayerSessionRequest?, Error>
            do {
                let request = try await appState.resolveContinueWatchingSession(
                    history: restartHistory ?? entry.history, preview: entry.preview,
                    historyCommitFence: fence, startsOver: restartHistory != nil)
                try fence.requireConfirmationForHandoff()
                resolution = .success(request)
            } catch {
                resolution = .failure(error)
            }
            guard ownsAttempt() else { return }
            clearContinueWatchingResumeState(for: attemptID)
            switch resolution {
            case .success(.some(let request)) where appState.activePlayerSession == nil:
                // A URL-only callback cannot honor the saved position.
                appState.beginEmbeddedPlayerSession(request)
                presentPlayerWindow(request)
            case .success(.some):
                continueWatchingFeedback = .anotherVideo(isStartingOver: restartHistory != nil)
            case .success(.none):
                publishRecovery(.noReadyCopy)
            case .failure(let error as ContinueWatchingResumeError):
                if let failure = error.sourceFailure {
                    publishRecovery(failure)
                    return
                }
                if error == .historyUnavailable {
                    publishRecovery(.historyUnavailable)
                    return
                }
                continueWatchingFeedback = .init(title: restartHistory != nil ? "Couldn’t start over" : "Couldn’t resume",
                    detail: error.localizedDescription)
                if error == .checkpointChanged || error == .checkpointUnconfirmed {
                    await viewModel.loadContinueWatching {
                        appState.selectedTab == .discover && appState.dataMutationGeneration == generation
                    }
                }
            case .failure(let error):
                if !(error is CancellationError) { publishRecovery(.unavailable) }
            }
        }
    }

    private func openDiscoverPlayNext(_ entry: DiscoverContinueWatchingRow, ownsAttempt: @MainActor () -> Bool) async {
        let route = DiscoverNavigationPolicy.playNextRoute(for: entry.preview, after: entry.history)
        guard ownsAttempt(), let selection = route.playbackRequest?.discoverPlayNext else { return }
        do {
            let request = try await appState.prepareDiscoverDownloadedNext(selection, ownsSelection: ownsAttempt)
            guard ownsAttempt(), appState.activePlayerSession == nil else { return }
            if let request {
                appState.beginEmbeddedPlayerSession(request)
                presentPlayerWindow(request)
            } else {
                appState.discoverDetailRoute = route
            }
        } catch is CancellationError {
            return
        } catch DownloadWatchPlaybackError.checkpointChanged {
            guard ownsAttempt() else { return }
            continueWatchingFeedback = .init(title: "Next episode changed",
                detail: "Nothing started. Check the updated episode on Home.")
            await viewModel.loadContinueWatching(canPublish: ownsAttempt)
        } catch {
            guard ownsAttempt() else { return }
            continueWatchingFeedback = .init(title: "Couldn’t check the next episode",
                detail: "Nothing started. Try Play Next again or open Details to choose an episode.")
        }
    }

    private func cancelContinueWatchingResume(attemptID expectedAttemptID: UUID? = nil) {
        guard let attemptID = continueWatchingResumeAttemptID,
              expectedAttemptID == nil || expectedAttemptID == attemptID else { return }
        continueWatchingResumeTask?.cancel()
        clearContinueWatchingResumeState(for: attemptID)
    }

    private func clearContinueWatchingResumeState(for attemptID: UUID) {
        guard continueWatchingResumeAttemptID == attemptID else { return }
        continueWatchingResumeAttemptID = nil
        continueWatchingResumeFence = nil
        resumingItemID = nil
        continueWatchingIsStartingOver = false
        continueWatchingResumeTask = nil
    }

    private enum ContinueWatchingChange: Sendable {
        case remove(WatchHistory)
        case undo(ContinueWatchingRemoval)
    }

    private func changeContinueWatching(_ change: ContinueWatchingChange) {
        guard !isUpdatingContinueWatching, resumingItemID == nil else { return }
        if continueWatchingOrigin != .continueWatching {
            continueWatchingSourceNotice = nil
            continueWatchingFeedback = nil
        }
        continueWatchingOrigin = .continueWatching
        let generation = appState.dataMutationGeneration
        let database = appState.database
        let gate = appState.dataMutationGate
        isUpdatingContinueWatching = true
        Task { @MainActor in
            defer { if appState.dataMutationGeneration == generation { isUpdatingContinueWatching = false } }
            do {
                switch change {
                case .remove(let snapshot):
                    let removal = try await gate.withPermit(generation: generation) {
                        try await database.removeFromContinueWatching(snapshot)
                    }
                    guard appState.dataMutationGeneration == generation else { return }
                    if let removal {
                        continueWatchingFeedback = .removed(removal)
                        viewModel.continueWatching.removeAll { $0.history == snapshot }
                    } else {
                        continueWatchingFeedback = .init(title: snapshot.isCompleted ? "This episode changed" : "This saved position changed",
                                                         detail: "Check the updated card and try again.")
                    }
                case .undo(let removal):
                    let restored = try await gate.withPermit(generation: generation) {
                        try await database.undoContinueWatchingRemoval(removal)
                    }
                    guard appState.dataMutationGeneration == generation else { return }
                    continueWatchingFeedback = restored ? nil : .init(title: "Continue Watching changed",
                                                                       detail: "Your saved position is still in History.")
                }
                await viewModel.loadContinueWatching(canPublish: { appState.dataMutationGeneration == generation })
            } catch {
                guard appState.dataMutationGeneration == generation else { return }
                switch change {
                case .remove:
                    continueWatchingFeedback = .init(title: "Couldn't remove this card",
                                                     detail: "Your saved position is unchanged. Try again.")
                case .undo(let removal):
                    continueWatchingFeedback = .init(title: "Couldn't undo the removal",
                                                     detail: "Your saved position is still in History.", removal: removal)
                }
            }
        }
    }
}

// MARK: - AI Curated Views

struct AICuratedHeroCard: View {
    @Environment(\.dynamicTypeSize) private var textSize
    let preview: MediaPreview
    let recommendation: AIMovieRecommendation
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            ViewThatFits(in: .horizontal) {
                if !textSize.isAccessibilitySize, hasArtwork {
                    HStack(spacing: 0) {
                        copy.frame(minWidth: 350, idealWidth: 390, maxWidth: .infinity, alignment: .leading)
                        artwork.frame(width: 280, height: 168)
                            .padding(12)
                    }
                }
                VStack(alignment: .leading, spacing: 0) {
                    copy
                    if hasArtwork {
                        artwork.frame(height: 150)
                            .padding([.horizontal, .bottom], 12)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(VPColor.neutral.opacity(0.08), in: RoundedRectangle(cornerRadius: 22))
            .glassStroke(cornerRadius: 22)
            .contentShape(.interaction, RoundedRectangle(cornerRadius: 22))
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens title details")
        #if os(visionOS)
        .hoverEffect(.highlight)
        #endif
    }

    private var copy: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Featured pick", systemImage: "sparkles")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(VPColor.textSecondary)

            Text(preview.title)
                .font(.title2.bold())
                .foregroundStyle(VPColor.textPrimary)
                .lineLimit(textSize.isAccessibilitySize ? nil : 3)
                .fixedSize(horizontal: false, vertical: true)

            AIRecommendationFacts(
                recommendation: recommendation, year: preview.year ?? recommendation.year,
                rating: preview.ratingString
            )

            Text(recommendation.reason)
                .font(.subheadline)
                .foregroundStyle(VPColor.textSecondary)
                .lineLimit(textSize.isAccessibilitySize ? nil : 3)
                .fixedSize(horizontal: false, vertical: true)

            Label("Open details", systemImage: "arrow.up.right")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(VPColor.textPrimary)
                .accessibilityHidden(true)
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
    }

    private var backdropURL: URL? {
        MediaArtworkURLPolicy.url(for: preview.backdropPath, legacyTMDBSizePath: "w1280")
    }

    private var posterURL: URL? {
        MediaArtworkURLPolicy.url(for: preview.posterPath, legacyTMDBSizePath: "w500")
    }

    private var hasArtwork: Bool { backdropURL != nil || posterURL != nil }

    private var artwork: some View {
        RoundedRectangle(cornerRadius: 14)
            .fill(.black.opacity(0.20))
            .overlay {
                GeometryReader { proxy in
                    if let backdropURL {
                        SecureAsyncArtworkImage(url: backdropURL, maximumPixelSize: 768,
                            cachedAlternateSizes: ArtworkDecodeReuse.landscapeAlternates) { phase in
                            if let image = phase.image {
                                image.resizable().scaledToFill()
                                    .frame(width: proxy.size.width, height: proxy.size.height)
                            } else {
                                posterFallback(size: proxy.size)
                            }
                        }
                    } else {
                        posterFallback(size: proxy.size)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .accessibilityHidden(true)
    }

    @ViewBuilder private func posterFallback(size: CGSize) -> some View {
        if let posterURL {
            SecureAsyncArtworkImage(url: posterURL, maximumPixelSize: 512,
                cachedAlternateSizes: ArtworkDecodeReuse.fittedPortraitAlternates) { phase in
                phase.image?.resizable().scaledToFit()
                    .frame(width: size.width, height: size.height)
            }
        }
    }
}

struct AICuratedSupportingRow: View {
    @Environment(\.dynamicTypeSize) private var textSize
    let recommendation: AIMovieRecommendation
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(recommendation.title)
                        .font(.headline)
                        .foregroundStyle(VPColor.textPrimary)
                        .lineLimit(textSize.isAccessibilitySize ? nil : 2)
                        .fixedSize(horizontal: false, vertical: true)

                    AIRecommendationFacts(recommendation: recommendation, year: recommendation.year, rating: "")

                    Text(recommendation.reason)
                        .font(.subheadline)
                        .foregroundStyle(VPColor.textSecondary)
                        .lineLimit(textSize.isAccessibilitySize ? nil : 2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: "chevron.forward")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(VPColor.textSecondary)
                    .accessibilityHidden(true)
            }
            .multilineTextAlignment(.leading)
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: VPSpace.minTapTarget, alignment: .leading)
            .background(VPColor.neutral.opacity(0.06), in: RoundedRectangle(cornerRadius: 16))
            .glassStroke(cornerRadius: 16)
            .contentShape(.interaction, RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens title details")
        #if os(visionOS)
        .hoverEffect(.highlight)
        #endif
    }
}

private struct AIRecommendationFacts: View {
    let recommendation: AIMovieRecommendation
    let year: Int?
    let rating: String

    var body: some View {
        FlowLayout(spacing: 8) {
            Text(recommendation.type.displayName)
            if let year { Text(String(year)) }
            if !rating.isEmpty {
                Label(rating, systemImage: "star")
                    .accessibilityLabel("IMDb rating \(rating)")
            }
            if let score = recommendation.score, (0 ... 1).contains(score) {
                Text("\(score.formatted(.percent.precision(.fractionLength(0)))) estimated match")
            }
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(VPColor.textSecondary)
    }
}

// MARK: - MediaRow

enum MediaRowScrollCuePolicy {
    /// Keeps the first/last card and their focus/shadow effects away from the viewport edge.
    /// Also the leading edge shared by every Home heading, card and banner.
    static let horizontalEffectMargin: CGFloat = VPSpace.roomy
    /// Above and below a row's cards. Rows don't clip, so this is only air (B8; was 12).
    static let verticalEffectMargin: CGFloat = 4
}

/// One header style for every Home shelf, matching Browse by Service.
enum MediaRowHeaderStyle {
    static let title = Font.system(.title2).weight(.bold)
    /// Header to cards: close enough to read as one unit.
    static let headerSpacing: CGFloat = VPSpace.tight
}

/// Identity for Home's mount tasks. A Home kept mounted behind another tab is not
/// rebuilt on return, so being in front is part of the identity: the tasks are
/// cancelled when Home is hidden and run again when it returns, as they are when
/// Home disappears and is rebuilt.
private struct HomeFrontTask<ID: Hashable>: Hashable {
    let id: ID
    let inFront: Bool
}

struct MediaRow: View {
    let title: String
    var symbol: String = ""
    let items: [MediaPreview]
    var userRatings: [String: TasteEvent] = [:]
    var animationDelay: Double = 0
    /// Continue Watching only: per-item watch progress (0...1) and last-frame artwork, plus the
    /// item currently resolving a direct resume. Empty/nil for normal browse rows.
    var progressByItemID: [String: Double] = [:]
    var savedFramesByItemID: [String: SavedFrameArtworkReference] = [:]
    var remainingSecondsByItemID: [String: Double] = [:]
    var nextEpisodeItemIDs: Set<String> = []
    var nextEpisodeActionLabel: LocalizedStringKey = "Play Next"
    var isHistoryReadOnly = false
    var historyOnHoldItemID: String? = nil
    var pausesNextEpisodeActions = false
    var resumingItemID: String? = nil
    var cardPresentation: MediaCardPresentation = .poster
    var contentMargin = MediaRowScrollCuePolicy.horizontalEffectMargin
    var allowsEntranceAnimation = true
    var ranked = false
    var allowsPosterLibrary: Bool?
    var discoverViewport: DiscoverHomeViewport?
    var discoverShelf: DiscoverHomeSection?
    var onSeeAll: (() -> Void)?
    var onViewDetails: ((MediaPreview) -> Void)?
    var onBrowseEpisodes: ((MediaPreview) -> Void)?
    var browseEpisodeItemIDs: Set<String>?
    var restartableItemIDs: Set<String> = []
    var onStartOver: ((MediaPreview) -> Void)?
    var onRemoveFromShelf: ((MediaPreview) -> Void)?
    var onCancelResume: (() -> Void)?
    var isStartingOver = false
    var shelfActionInProgress = false
    let onSelect: (MediaPreview) -> Void

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @State private var appeared = false

    private var animatesEntrance: Bool {
        allowsEntranceAnimation && discoverViewport == nil
            && !VPAppearanceStore.shared.preferences.motion.reducesMotion(system: systemReduceMotion)
    }

    @ViewBuilder private var shelfScroll: some View {
        if let discoverViewport, let discoverShelf {
            scrollingCards.modifier(DiscoverShelfViewportRetention(
                viewport: discoverViewport, shelf: discoverShelf, items: items.map(\.continueWatchingRowID)))
        } else {
            scrollingCards
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: MediaRowHeaderStyle.headerSpacing) {
            rowHeader
            shelfScroll
        }
        .opacity(animatesEntrance && !appeared ? 0 : 1)
        .offset(y: animatesEntrance && !appeared ? 18 : 0)
        .onAppear {
            guard animatesEntrance else { return }
            withAnimation(.spring(response: 0.55, dampingFraction: 0.82).delay(animationDelay)) {
                appeared = true
            }
        }
    }

    /// Continue Watching: another tile in the row has an Episodes shortcut under its card.
    private var reservesEpisodeRow: Bool {
        guard cardPresentation == .continueWatching, onBrowseEpisodes != nil else { return false }
        return items.contains { $0.type == .series && browseEpisodeItemIDs?.contains($0.continueWatchingRowID) != false }
    }

    @ViewBuilder private var cardStack: some View {
        let spacing: CGFloat = VPAppearanceStore.shared.preferences.density == .compact ? 8 : 12
        if cardPresentation == .continueWatching {
            // Built together (the shelf holds ten at most), so the row is as tall as its
            // tallest tile and every card stretches to one height. A lazy row takes its
            // height from its first card: an episode's taller tile after a film was squeezed,
            // drawn 22 pt above its neighbours and over its own Episodes row (candidate 88).
            HStack(alignment: .top, spacing: spacing) {
                ForEach(items, id: \.continueWatchingRowID) { item in
                    continueWatchingTile(for: item)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .id(item.continueWatchingRowID)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .scrollTargetLayout(isEnabled: discoverViewport != nil && discoverShelf != nil)
        } else {
            LazyHStack(alignment: .top, spacing: spacing) {
                ForEach(items, id: \.continueWatchingRowID) { item in
                    cardButton(for: item)
                        .id(item.continueWatchingRowID)
                }
            }
            .scrollTargetLayout(isEnabled: discoverViewport != nil && discoverShelf != nil)
        }
    }

    private var scrollingCards: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            cardStack
            .padding(.horizontal, contentMargin)
            .padding(.vertical, MediaRowScrollCuePolicy.verticalEffectMargin)
        }
        // Shadows and spatial focus effects are intentionally allowed outside the scroll
        // viewport. Rows run to the window's edge, so a partly visible card is the cue that
        // there's more; a fade on top of it only showed up as a grey box.
        .scrollClipDisabled()
    }

    static func resumeBlocksCard(_ id: String, resumingItemID: String?) -> Bool {
        resumingItemID == id
    }

    private func continueWatchingTile(for item: MediaPreview) -> some View {
        let id = item.continueWatchingRowID
        let episodes: (() -> Void)? = browseEpisodeItemIDs?.contains(id) != false
            ? onBrowseEpisodes.map { open in { open(item) } } : nil
        let actions = ContinueWatchingCardActions(onDetails: onViewDetails.map { open in { open(item) } },
            opensSources: MediaSource.owns(mediaID: item.id),
            onStartOver: restartableItemIDs.contains(id) ? onStartOver.map { start in { start(item) } } : nil,
            onRemove: onRemoveFromShelf.map { remove in { remove(item) } })
        return ContinueWatchingCardTile(item: item, actions: actions, onEpisodes: episodes,
            reservesEpisodeRow: reservesEpisodeRow,
            actionsDisabled: Self.resumeBlocksCard(id, resumingItemID: resumingItemID) || shelfActionInProgress
                || isHistoryReadOnly || historyOnHoldItemID == id) { reservesMenu in
            cardButton(for: item, reservesContinueWatchingMenu: reservesMenu)
        }
    }

    @ViewBuilder private func cardButton(for item: MediaPreview, reservesContinueWatchingMenu: Bool = false) -> some View {
        let playNext = nextEpisodeItemIDs.contains(item.continueWatchingRowID)
        let isOnHold = isHistoryReadOnly || historyOnHoldItemID == item.continueWatchingRowID
            || (playNext && pausesNextEpisodeActions)
        let rank = ranked ? items.firstIndex(where: { $0.id == item.id }).map { $0 + 1 } : nil
        let button = Button { onSelect(item) } label: {
            MediaCardView(
                item: item,
                userRating: TasteRatingLookupPolicy.rating(
                    in: userRatings, mediaId: item.id, type: item.type, tmdbId: item.tmdbId
                ),
                progressPercent: progressByItemID[item.continueWatchingRowID],
                savedFrame: savedFramesByItemID[item.continueWatchingRowID],
                isResuming: resumingItemID == item.continueWatchingRowID,
                presentation: cardPresentation,
                remainingSeconds: remainingSecondsByItemID[item.continueWatchingRowID],
                offersNextEpisode: playNext,
                nextEpisodeActionLabel: nextEpisodeActionLabel,
                isHistoryReadOnly: isOnHold,
                posterRank: rank,
                showsTypeInCaption: !MediaCardCaptionPolicy.isSingleType(items),
                reservesContinueWatchingMenu: reservesContinueWatchingMenu
            )
        }
        .buttonStyle(.plain)
        .contentShape(.interaction, Rectangle())
        .accessibilityIdentifier("media-row.\(title).\(item.continueWatchingRowID)")
        .accessibilityHint(cardPresentation == .continueWatching
            ? (isOnHold ? "Playback is unavailable until this position is confirmed."
                : playNext ? "Play the next episode or choose a source." : "Resume from your saved position.") :
            rank.map { "Rank \($0). Show title details." } ?? "Show title details.")
        .disabled(cardPresentation == .continueWatching && (shelfActionInProgress || isOnHold
            || Self.resumeBlocksCard(item.continueWatchingRowID, resumingItemID: resumingItemID)))
        if cardPresentation == .poster, let allowsPosterLibrary {
            button.posterHoldMenu(for: item, allowsLibrary: allowsPosterLibrary) { onSelect(item) }
                .limitArtworkDemandToScrollViewport()
        } else if discoverViewport != nil || cardPresentation == .continueWatching {
            button.limitArtworkDemandToScrollViewport()
        } else {
            button
        }
    }

    private var rowHeader: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                rowTitle
                Spacer(minLength: 12)
                headerAction.fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: 10) { rowTitle; headerAction }
        }
        .padding(.horizontal, contentMargin)
    }

    private var rowTitle: some View {
        Text(title).font(MediaRowHeaderStyle.title)
            .foregroundStyle(VPColor.textPrimary).fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private var headerAction: some View {
        if let onCancelResume {
            SavedResumePendingControls(isStartingOver: isStartingOver, onCancel: onCancelResume)
        } else if let onSeeAll {
            Button(action: onSeeAll) {
                HStack(spacing: VPSpace.micro) {
                    Text("See All")
                    Image(systemName: "chevron.forward").font(.caption.weight(.bold)).accessibilityHidden(true)
                }
                .font(VPFont.label)
                .foregroundStyle(VPColor.textSecondary)
                .padding(.horizontal, VPSpace.snug)
                .frame(minHeight: VPSpace.minTapTarget)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            #if os(visionOS)
            .hoverEffect(.highlight)
            #endif
            .accessibilityLabel("See all \(title)")
            .accessibilityIdentifier("discover.see-all.\(title)")
        }
    }
}
