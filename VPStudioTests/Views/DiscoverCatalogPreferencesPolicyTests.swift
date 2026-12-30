import Testing
@testable import VPStudio

@Suite("DiscoverCatalogPreferencesPolicy")
struct DiscoverCatalogPreferencesPolicyTests {
    @Test
    func catalogKindMetadataUsesStableIDsTitlesAndSymbols() {
        #expect(DiscoverCatalogKind.allCases.map(\.id) == [
            "trendingMovies",
            "trendingShows",
            "popularMovies",
            "topRatedMovies",
            "nowPlayingMovies",
            "upcomingMovies",
        ])
        #expect(DiscoverCatalogKind.allCases.map(\.rowID) == [
            "trending-movies",
            "trending-shows",
            "popular-movies",
            "top-rated-movies",
            "now-playing-movies",
            "upcoming-movies",
        ])
        #expect(DiscoverCatalogKind.allCases.map(\.title) == [
            "Trending Now",
            "Trending TV Shows",
            "Popular",
            "Top Rated",
            "Now Playing",
            "Upcoming",
        ])
        #expect(DiscoverCatalogKind.allCases.map(\.symbol) == [
            "flame",
            "tv",
            "star",
            "trophy",
            "film",
            "calendar.badge.clock",
        ])
    }

    @Test
    func emptyOrUnknownStorageFallsBackToDefaultCatalogs() {
        #expect(DiscoverCatalogPreferencesPolicy.enabledKinds(from: "").count == DiscoverCatalogKind.allCases.count)
        #expect(DiscoverCatalogPreferencesPolicy.enabledKinds(from: "missing").count == DiscoverCatalogKind.allCases.count)
    }

    @Test
    func encodedSelectionPreservesCanonicalRowOrder() {
        let encoded = DiscoverCatalogPreferencesPolicy.encoded([.nowPlayingMovies, .trendingMovies])

        #expect(encoded == "trendingMovies,nowPlayingMovies")
    }

    @Test
    func togglingLastSelectedCatalogKeepsCurrentSelection() {
        let current: Set<DiscoverCatalogKind> = [.popularMovies]

        #expect(DiscoverCatalogPreferencesPolicy.selection(afterToggling: .popularMovies, in: current) == current)
    }

    @Test
    func togglingUnselectedCatalogAddsItToSelection() {
        let current: Set<DiscoverCatalogKind> = [.popularMovies]

        #expect(
            DiscoverCatalogPreferencesPolicy.selection(
                afterToggling: .trendingShows,
                in: current
            ) == [.popularMovies, .trendingShows]
        )
    }

    @Test
    func errorRetryBehaviorDistinguishesSetupErrorsFromRefreshableErrors() {
        #expect(DiscoverErrorActionPolicy.retryBehavior(isSetupError: true) == .dismissOnly)
        #expect(DiscoverErrorActionPolicy.retryBehavior(isSetupError: false) == .refreshAndDismiss)
    }

    @Test
    func setupNoticeDoesNotGetInTheWayOfSavedPlayback() {
        #expect(DiscoverSetupSurfacePolicy.noticePlacement(
            hasNotice: true, hasContinueWatching: true, suppressSetupSurface: false
        ) == .afterContinueWatching)
        #expect(DiscoverSetupSurfacePolicy.noticePlacement(
            hasNotice: true, hasContinueWatching: false, suppressSetupSurface: false
        ) == .beforeContent)
        #expect(DiscoverSetupSurfacePolicy.noticePlacement(
            hasNotice: true, hasContinueWatching: true, suppressSetupSurface: true
        ) == .hidden)
        #expect(DiscoverSetupSurfacePolicy.noticePlacement(
            hasNotice: false, hasContinueWatching: true, suppressSetupSurface: false
        ) == .hidden)
        #expect(DiscoverSetupSurfacePolicy.noticePlacement(
            hasNotice: true, hasContinueWatching: false, suppressSetupSurface: false,
            lastVisibleSavedList: .watchlist
        ) == .afterSavedList(.watchlist))
        #expect(DiscoverSetupSurfacePolicy.noticePlacement(
            hasNotice: true, hasContinueWatching: false, suppressSetupSurface: true,
            lastVisibleSavedList: .favorites
        ) == .hidden)
    }

    @Test
    func layoutPolicyReservesBottomClearanceForBottomTabs() {
        #expect(DiscoverLayoutPolicy.heroHeight == 560)
        #expect(DiscoverLayoutPolicy.bottomViewportInset == 132)
        #expect(DiscoverLayoutPolicy.bottomContentPadding <= VPSpace.section)
    }

    @Test
    func visibleRowsHonorEnabledCatalogsAndRecomputeDelays() {
        let movie = Fixtures.mediaPreview(id: "movie")
        let show = Fixtures.mediaPreview(id: "show", type: .series)

        let rows = DiscoverHierarchyPolicy.visibleCatalogRows(
            trendingMovies: [movie],
            trendingShows: [show],
            popularMovies: [movie],
            topRatedMovies: [movie],
            nowPlayingMovies: [movie],
            enabledCatalogs: [.trendingShows, .topRatedMovies]
        )

        #expect(rows.map(\.id) == ["trending-shows", "top-rated-movies"])
        #expect(rows.map(\.animationDelay) == [
            DiscoverHierarchyPolicy.firstCatalogDelay,
            DiscoverHierarchyPolicy.firstCatalogDelay + DiscoverHierarchyPolicy.catalogDelayStep,
        ])
    }
}
