import Testing
@testable import VPStudio

@Suite("Discover Hierarchy Policy")
struct DiscoverHierarchyPolicyTests {
    @Test
    func heroItemsPreferFeaturedBackdropsWhenAvailable() {
        let featured = [
            Self.makePreview(id: "featured-1", type: .movie, backdropPath: "/featured-1.jpg"),
            Self.makePreview(id: "featured-2", type: .movie, backdropPath: "/featured-2.jpg"),
        ]
        let fallback = [Fixtures.mediaPreview(id: "fallback-1", type: .series)]

        let heroItems = DiscoverHeroPresentationPolicy.heroItems(
            featuredBackdrops: featured,
            trendingMovies: fallback,
            trendingShows: [],
            popularMovies: [],
            topRatedMovies: [],
            nowPlayingMovies: []
        )

        #expect(heroItems.map(\.id) == featured.map(\.id))
    }

    @Test
    func heroItemsLimitFeaturedBackdropsToFive() {
        let featured = (1...7).map {
            Self.makePreview(id: "featured-\($0)", type: .movie, backdropPath: "/featured-\($0).jpg")
        }

        let heroItems = DiscoverHeroPresentationPolicy.heroItems(
            featuredBackdrops: featured,
            trendingMovies: [Fixtures.mediaPreview(id: "fallback", type: .movie)],
            trendingShows: [],
            popularMovies: [],
            topRatedMovies: [],
            nowPlayingMovies: []
        )

        #expect(heroItems.map(\.id) == ["featured-1", "featured-2", "featured-3", "featured-4", "featured-5"])
    }

    @Test
    func heroItemsFilterFeaturedToRenderableBackdrops() {
        let featured = [
            Self.makePreview(id: "poster-only", posterPath: "https://m.media-amazon.com/images/M/poster.jpg"),
            Self.makePreview(id: "backdrop-1", backdropPath: "/backdrop-1.jpg"),
            Self.makePreview(id: "backdrop-2", backdropPath: "https://image.tmdb.org/t/p/w1280/backdrop-2.jpg"),
        ]

        let heroItems = DiscoverHeroPresentationPolicy.heroItems(
            featuredBackdrops: featured,
            trendingMovies: [],
            trendingShows: [],
            popularMovies: [],
            topRatedMovies: [],
            nowPlayingMovies: []
        )

        #expect(heroItems.map(\.id) == ["backdrop-1", "backdrop-2"])
    }

    @Test
    func heroItemsPreferFallbackBackdropsBeforePosterOnlyFeatured() {
        let featured = [
            Self.makePreview(id: "poster-only-featured", posterPath: "https://m.media-amazon.com/images/M/poster.jpg"),
        ]
        let trendingShows = [
            Self.makePreview(id: "show-backdrop", type: .series, backdropPath: "/show-backdrop.jpg"),
        ]

        let heroItems = DiscoverHeroPresentationPolicy.heroItems(
            featuredBackdrops: featured,
            trendingMovies: [],
            trendingShows: trendingShows,
            popularMovies: [],
            topRatedMovies: [],
            nowPlayingMovies: []
        )

        #expect(heroItems.map(\.id) == ["show-backdrop"])
    }

    @Test
    func heroItemsCanStillUsePosterOnlyFeaturedWhenNoBackdropsExist() {
        let featured = [
            Self.makePreview(id: "poster-only-featured", posterPath: "https://m.media-amazon.com/images/M/poster.jpg"),
        ]

        let heroItems = DiscoverHeroPresentationPolicy.heroItems(
            featuredBackdrops: featured,
            trendingMovies: [Fixtures.mediaPreview(id: "fallback", type: .movie)],
            trendingShows: [],
            popularMovies: [],
            topRatedMovies: [],
            nowPlayingMovies: []
        )

        #expect(heroItems.map(\.id) == ["poster-only-featured"])
    }

    @Test
    func heroItemsFallBackToFirstPopulatedCatalogSource() {
        let trendingShows = [Fixtures.mediaPreview(id: "show-1", type: .series)]
        let popular = [Fixtures.mediaPreview(id: "popular-1", type: .movie)]

        let heroItems = DiscoverHeroPresentationPolicy.heroItems(
            featuredBackdrops: [],
            trendingMovies: [],
            trendingShows: trendingShows,
            popularMovies: popular,
            topRatedMovies: [],
            nowPlayingMovies: []
        )

        #expect(heroItems.map(\.id) == trendingShows.map(\.id))
    }

    @Test
    func heroItemsFallbackPrecedenceContinuesThroughMovieRails() {
        let nowPlaying = [Fixtures.mediaPreview(id: "now-1", type: .movie)]
        let topRated = [Fixtures.mediaPreview(id: "top-1", type: .movie)]
        let popular = [Fixtures.mediaPreview(id: "popular-1", type: .movie)]

        let heroItems = DiscoverHeroPresentationPolicy.heroItems(
            featuredBackdrops: [],
            trendingMovies: [],
            trendingShows: [],
            popularMovies: popular,
            topRatedMovies: topRated,
            nowPlayingMovies: nowPlaying
        )

        #expect(heroItems.map(\.id) == ["popular-1"])
    }

    @Test
    func heroItemsFallbackLimitsSelectedSourceToFive() {
        let topRated = (1...8).map { Fixtures.mediaPreview(id: "top-\($0)", type: .movie) }

        let heroItems = DiscoverHeroPresentationPolicy.heroItems(
            featuredBackdrops: [],
            trendingMovies: [],
            trendingShows: [],
            popularMovies: [],
            topRatedMovies: topRated,
            nowPlayingMovies: []
        )

        #expect(heroItems.map(\.id) == ["top-1", "top-2", "top-3", "top-4", "top-5"])
    }

    @Test
    func heroItemsReturnEmptyWhenAllSourcesAreEmpty() {
        let heroItems = DiscoverHeroPresentationPolicy.heroItems(
            featuredBackdrops: [],
            trendingMovies: [],
            trendingShows: [],
            popularMovies: [],
            topRatedMovies: [],
            nowPlayingMovies: []
        )

        #expect(heroItems.isEmpty)
    }

    @Test
    func continueWatchingVisibilityDependsOnCount() {
        #expect(DiscoverHierarchyPolicy.shouldShowContinueWatching(count: 0) == false)
        #expect(DiscoverHierarchyPolicy.shouldShowContinueWatching(count: 1))
        #expect(DiscoverHierarchyPolicy.shouldShowContinueWatching(count: 8))
    }

    @Test
    func visibleCatalogRowsHideEmptySections() {
        let rows = DiscoverHierarchyPolicy.visibleCatalogRows(
            trendingMovies: [Fixtures.mediaPreview(id: "tm-1", type: .movie)],
            trendingShows: [],
            popularMovies: [],
            topRatedMovies: [Fixtures.mediaPreview(id: "top-1", type: .movie)],
            nowPlayingMovies: []
        )

        #expect(rows.map(\.id) == ["trending-movies", "top-rated-movies"])
    }

    @Test
    func visibleCatalogRowsPreserveCanonicalOrder() {
        let rows = DiscoverHierarchyPolicy.visibleCatalogRows(
            trendingMovies: [Fixtures.mediaPreview(id: "tm-1", type: .movie)],
            trendingShows: [Fixtures.mediaPreview(id: "ts-1", type: .series)],
            popularMovies: [Fixtures.mediaPreview(id: "popular-1", type: .movie)],
            topRatedMovies: [Fixtures.mediaPreview(id: "top-1", type: .movie)],
            nowPlayingMovies: [Fixtures.mediaPreview(id: "now-1", type: .movie)]
        )

        #expect(rows.map(\.id) == [
            "trending-movies",
            "trending-shows",
            "popular-movies",
            "top-rated-movies",
            "now-playing-movies",
        ])
    }

    @Test
    func visibleCatalogRowsAssignCompactAnimationDelaysForVisibleRows() {
        let rows = DiscoverHierarchyPolicy.visibleCatalogRows(
            trendingMovies: [],
            trendingShows: [Fixtures.mediaPreview(id: "ts-1", type: .series)],
            popularMovies: [],
            topRatedMovies: [Fixtures.mediaPreview(id: "top-1", type: .movie)],
            nowPlayingMovies: [Fixtures.mediaPreview(id: "now-1", type: .movie)]
        )

        #expect(rows.count == 3)
        expectApproxEqual(rows[0].animationDelay, 0.05)
        expectApproxEqual(rows[1].animationDelay, 0.12)
        expectApproxEqual(rows[2].animationDelay, 0.19)
    }

    @Test
    func visibleCatalogRowsKeepTitleAndSymbolMetadata() {
        let rows = DiscoverHierarchyPolicy.visibleCatalogRows(
            trendingMovies: [Fixtures.mediaPreview(id: "tm-1", type: .movie)],
            trendingShows: [Fixtures.mediaPreview(id: "ts-1", type: .series)],
            popularMovies: [],
            topRatedMovies: [],
            nowPlayingMovies: []
        )

        #expect(rows[0].title == "Trending Now")
        #expect(rows[0].symbol == "flame")
        #expect(rows[1].title == "Trending TV Shows")
        #expect(rows[1].symbol == "tv")
    }

    @Test
    func visibleCatalogRowsReturnEmptyWhenNoDataAvailable() {
        let rows = DiscoverHierarchyPolicy.visibleCatalogRows(
            trendingMovies: [],
            trendingShows: [],
            popularMovies: [],
            topRatedMovies: [],
            nowPlayingMovies: []
        )

        #expect(rows.isEmpty)
    }

    private func expectApproxEqual(_ value: Double, _ expected: Double, tolerance: Double = 0.0001) {
        #expect(abs(value - expected) < tolerance)
    }

    private static func makePreview(
        id: String,
        type: MediaType = .movie,
        posterPath: String? = nil,
        backdropPath: String? = nil
    ) -> MediaPreview {
        MediaPreview(
            id: id,
            type: type,
            title: "Sample",
            year: 2024,
            posterPath: posterPath,
            backdropPath: backdropPath,
            imdbRating: nil,
            tmdbId: nil
        )
    }
}
