import Foundation
import Testing
@testable import VPStudio

/// Browse rows come from TMDb, but the rating badge on the card comes from OMDb.
///
/// TMDb executes `minRating` and rating sorts against its own `vote_average`, a different
/// measure from the `imdbRating` that is ultimately displayed. Without reconciliation the two
/// disagree in the way the user can actually see: asking for "8+" returned cards badged 6.x,
/// ordered by a number that never appears on screen. These tests pin the reconciliation.
@Suite("Browse Rating Reconciliation")
struct BrowseRatingReconciliationTests {
    /// Ratings keyed by the OMDb title+year lookup id, so each row can resolve differently.
    private static func makeOMDb() -> RatingByLookupProvider {
        RatingByLookupProvider(ratingsByLookupID: [
            "Alpha (2020)": 9.1,
            "Bravo (2021)": 6.4,
            "Charlie (2022)": 8.5,
            "Delta (2023)": 7.0,
        ])
    }

    private static func makeTMDb() -> CatalogStubProvider {
        CatalogStubProvider(items: [
            preview(id: 1, title: "Alpha", year: 2020),
            preview(id: 2, title: "Bravo", year: 2021),
            preview(id: 3, title: "Charlie", year: 2022),
            preview(id: 4, title: "Delta", year: 2023),
        ])
    }

    private static func preview(id: Int, title: String, year: Int) -> MediaPreview {
        MediaPreview(
            id: "movie-tmdb-\(id)",
            type: .movie,
            title: title,
            year: year,
            // Both artwork slots filled so the legacy-artwork pass stays out of this test.
            posterPath: "/poster-\(id).jpg",
            backdropPath: "/backdrop-\(id).jpg",
            imdbRating: nil,
            tmdbId: id
        )
    }

    /// The headline bug: a minimum-rating browse must be filtered by the rating it displays.
    @Test
    func minimumRatingFiltersOnTheIMDbRatingTheCardActuallyShows() async throws {
        let provider = CompositeMetadataProvider(
            omdbProvider: Self.makeOMDb(),
            tmdbProvider: Self.makeTMDb()
        )

        let result = try await provider.discover(
            type: .movie,
            filters: DiscoverFilters(minRating: 8.0, sortBy: .ratingDesc, page: 1)
        )

        // Bravo (6.4) and Delta (7.0) fall below the bar the user set and must not appear.
        #expect(result.items.map(\.title) == ["Alpha", "Charlie"])
        #expect(result.items.map(\.imdbRating) == [9.1, 8.5])
    }

    /// "Highest Rated" must order by the badge, not by TMDb's unrelated vote_average.
    @Test
    func ratingSortOrdersByIMDbRatingRatherThanCatalogOrder() async throws {
        let provider = CompositeMetadataProvider(
            omdbProvider: Self.makeOMDb(),
            tmdbProvider: Self.makeTMDb()
        )

        let descending = try await provider.discover(
            type: .movie,
            filters: DiscoverFilters(sortBy: .ratingDesc, page: 1)
        )
        #expect(descending.items.map(\.title) == ["Alpha", "Charlie", "Delta", "Bravo"])

        let ascending = try await provider.discover(
            type: .movie,
            filters: DiscoverFilters(sortBy: .ratingAsc, page: 1)
        )
        #expect(ascending.items.map(\.title) == ["Bravo", "Delta", "Charlie", "Alpha"])
    }

    /// A non-rating browse keeps the catalog's own ordering untouched — reconciliation only
    /// applies where the user actually asked about ratings.
    @Test
    func popularityBrowseKeepsCatalogOrderAndAllRows() async throws {
        let provider = CompositeMetadataProvider(
            omdbProvider: Self.makeOMDb(),
            tmdbProvider: Self.makeTMDb()
        )

        let result = try await provider.discover(
            type: .movie,
            filters: DiscoverFilters(sortBy: .popularityDesc, page: 1)
        )

        #expect(result.items.map(\.title) == ["Alpha", "Bravo", "Charlie", "Delta"])
    }

    /// A row whose rating could not be resolved cannot be shown to clear a bar it was never
    /// measured against — the same rule OMDb's own discover applies.
    @Test
    func unresolvedRatingsAreDroppedUnderAnExplicitMinimumButKeptForSorting() async throws {
        // Only Alpha resolves; the rest have no OMDb answer at all.
        let omdb = RatingByLookupProvider(ratingsByLookupID: ["Alpha (2020)": 9.1])
        let filtered = try await CompositeMetadataProvider(
            omdbProvider: omdb,
            tmdbProvider: Self.makeTMDb()
        ).discover(
            type: .movie,
            filters: DiscoverFilters(minRating: 5.0, sortBy: .ratingDesc, page: 1)
        )
        #expect(filtered.items.map(\.title) == ["Alpha"])

        // Without a minimum, unrated rows survive and simply sort behind the rated one.
        let sorted = try await CompositeMetadataProvider(
            omdbProvider: RatingByLookupProvider(ratingsByLookupID: ["Alpha (2020)": 9.1]),
            tmdbProvider: Self.makeTMDb()
        ).discover(
            type: .movie,
            filters: DiscoverFilters(sortBy: .ratingDesc, page: 1)
        )
        #expect(sorted.items.count == 4)
        #expect(sorted.items.first?.title == "Alpha")
    }

    /// Reconciliation is only correct when OMDb is the one supplying the badge. With no TMDb
    /// credential the catalog provider is OMDb itself, which already filtered and sorted.
    @Test
    func omdbOnlyBrowseIsLeftAloneEntirely() async throws {
        let omdb = CatalogStubProvider(
            items: [
                MediaPreview(id: "movie-omdb-tt2", type: .movie, title: "Low", year: 2001, imdbRating: 2.0),
                MediaPreview(id: "movie-omdb-tt1", type: .movie, title: "High", year: 2002, imdbRating: 9.0),
            ],
            capabilities: CompositeTestRatingCapabilities.ratingCapable
        )
        let provider = CompositeMetadataProvider(omdbProvider: omdb, tmdbProvider: nil)

        let result = try await provider.discover(
            type: .movie,
            filters: DiscoverFilters(minRating: 8.0, sortBy: .ratingDesc, page: 1)
        )

        // Untouched: the composite must not second-guess the provider that ran the query.
        #expect(result.items.map(\.title) == ["Low", "High"])
    }
}

enum CompositeTestRatingCapabilities {
    static let ratingCapable = MetadataProviderCapabilities(
        suppliesIMDbRatings: true,
        supportsYearFiltering: true,
        supportsGenreFiltering: false,
        supportsReleaseDateRangeFiltering: false,
        supportsOriginalLanguageFiltering: false,
        acceptsLegacyNumericIdentifiers: false,
        supportsPersonCreditSearch: false,
        discoverySemantics: .curatedSnapshot,
        artworkCoverage: .posterOnly
    )
}

/// Serves a fixed catalog page for every browse operation.
private actor CatalogStubProvider: MetadataProvider {
    private let items: [MediaPreview]
    private let stubCapabilities: MetadataProviderCapabilities

    init(items: [MediaPreview], capabilities: MetadataProviderCapabilities = .conservative) {
        self.items = items
        self.stubCapabilities = capabilities
    }

    nonisolated var capabilities: MetadataProviderCapabilities { stubCapabilities }

    func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
        MetadataSearchResult(items: items, page: page, totalPages: 1, totalResults: items.count)
    }

    func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult {
        try await search(query: "discover", type: type, page: filters.page)
    }

    func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult {
        try await search(query: "trending", type: type, page: page)
    }

    func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult {
        try await search(query: "category", type: type, page: page)
    }

    func getDetail(id: String, type: MediaType) async throws -> MediaItem {
        throw MetadataProviderError.unsupportedIdentifier(id)
    }

    func getGenres(type: MediaType) async throws -> [Genre] { [] }
}

/// Answers `getDetail` by OMDb title+year lookup id, so each browse row resolves independently.
private actor RatingByLookupProvider: MetadataProvider {
    private let ratingsByLookupID: [String: Double]
    private(set) var requestedLookupIDs: [String] = []

    init(ratingsByLookupID: [String: Double]) {
        self.ratingsByLookupID = ratingsByLookupID
    }

    nonisolated var capabilities: MetadataProviderCapabilities {
        CompositeTestRatingCapabilities.ratingCapable
    }

    func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
        MetadataSearchResult(items: [], page: page, totalPages: 1, totalResults: 0)
    }

    /// This provider is never the catalog source — it exists only to answer the rating join.
    func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult {
        MetadataSearchResult(items: [], page: filters.page, totalPages: 1, totalResults: 0)
    }

    func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult {
        MetadataSearchResult(items: [], page: page, totalPages: 1, totalResults: 0)
    }

    func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult {
        MetadataSearchResult(items: [], page: page, totalPages: 1, totalResults: 0)
    }

    func getDetail(id: String, type: MediaType) async throws -> MediaItem {
        requestedLookupIDs.append(id)
        guard let rating = ratingsByLookupID[id] else {
            throw MetadataProviderError.unsupportedIdentifier(id)
        }
        // Echo the looked-up title and year so the join's identity check can match the row.
        let lookup = OMDbTitleLookupPolicy.titleLookup(from: id)
        return MediaItem(
            id: "movie-omdb-tt\(abs(id.hashValue % 1_000_000))",
            type: type,
            title: lookup?.title ?? id,
            year: lookup?.year,
            imdbRating: rating
        )
    }

    func getGenres(type: MediaType) async throws -> [Genre] { [] }
}
