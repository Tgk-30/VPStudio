import Foundation
import Testing
@testable import VPStudio

/// The complete host suite launches thousands of Swift Testing tasks at once.
/// Wait until a yield can make a prompt round trip before starting an absolute
/// latency measurement, otherwise runner startup starvation is incorrectly
/// charged to the production operation (the failed full run charged 12.47s to
/// this 40ms deadline while trivial neighboring tests reported the same stall).
private func awaitResponsiveMetadataTestExecutor() async {
    let clock = ContinuousClock()
    for _ in 0..<16 {
        let startedAt = clock.now
        await Task.yield()
        if startedAt.duration(to: clock.now) < .milliseconds(100) {
            return
        }
    }
}

@Suite("MetadataProvider Policies")
struct MetadataProviderPolicyTests {
    @Test
    func discoverFilterDateHelpersUseUTCAndOffsets() {
        let now = Date(timeIntervalSince1970: 1_735_689_600) // 2025-01-01 00:00:00 UTC

        #expect(DiscoverFilters.todayString(now: now) == "2025-01-01")
        #expect(DiscoverFilters.dateString(daysFromNow: 7, now: now) == "2025-01-08")
        #expect(DiscoverFilters.dateString(daysFromNow: -1, now: now) == "2024-12-31")
    }

    @Test(arguments: [
        ("en-US", "en"),
        ("JA-jp", "ja"),
        ("pt", "pt"),
        ("", ""),
    ])
    func iso639LanguageCodeUsesFirstLocaleComponent(locale: String, expected: String) {
        #expect(DiscoverFilters.iso639LanguageCode(from: locale) == expected)
    }

    @Test
    func sortOptionsMapSeriesSpecificTMDBFields() {
        #expect(DiscoverFilters.SortOption.releaseDateDesc.tmdbValue(for: .movie) == "primary_release_date.desc")
        #expect(DiscoverFilters.SortOption.releaseDateDesc.tmdbValue(for: .series) == "first_air_date.desc")
        #expect(DiscoverFilters.SortOption.releaseDateAsc.tmdbValue(for: .series) == "first_air_date.asc")
        #expect(DiscoverFilters.SortOption.titleAsc.tmdbValue(for: .movie) == "title.asc")
        #expect(DiscoverFilters.SortOption.titleAsc.tmdbValue(for: .series) == "name.asc")
        #expect(DiscoverFilters.SortOption.ratingDesc.tmdbValue(for: .series) == "vote_average.desc")
    }

    @Test
    func popularitySortPreservesProviderAuthorityAndAscendingExactlyReversesIt() {
        let providerOrdered = [
            MediaPreview(id: "most", type: .movie, title: "Most"),
            MediaPreview(id: "middle", type: .movie, title: "Middle"),
            MediaPreview(id: "least", type: .movie, title: "Least"),
        ]

        #expect(
            MetadataSearchResultSortPolicy.sort(providerOrdered, by: .popularityDesc).map(\.id)
                == ["most", "middle", "least"]
        )
        #expect(
            MetadataSearchResultSortPolicy.sort(providerOrdered, by: .popularityAsc).map(\.id)
                == ["least", "middle", "most"]
        )
    }

    @Test
    func mediaTypeSearchYearParameterMatchesTMDBAPI() {
        #expect(MediaType.movie.tmdbSearchYearParameterName == "year")
        #expect(MediaType.series.tmdbSearchYearParameterName == "first_air_date_year")
    }

    @Test
    func mediaCategoriesDifferForMovieAndSeries() {
        #expect(MediaCategory.categories(for: .movie) == [.popular, .topRated, .nowPlaying, .upcoming])
        #expect(MediaCategory.categories(for: .series) == [.popular, .topRated, .airingToday, .onTheAir])
        #expect(MediaCategory.nowPlaying.displayName == "Now Playing")
        #expect(MediaCategory.onTheAir.displayName == "On The Air")
    }

    @Test
    func defaultSearchOverloadIgnoresYearAndLanguage() async throws {
        let provider = DefaultSearchOnlyMetadataProvider()

        let result = try await provider.search(
            query: " dune ",
            type: .movie,
            page: 3,
            year: 2021,
            language: "en"
        )

        #expect(result.page == 3)
        #expect(result.totalResults == 1)
        #expect(await provider.recordedQueries == [" dune "])
        #expect(await provider.recordedTypes == [.movie])
        #expect(await provider.recordedPages == [3])
    }

    @Test
    func defaultMetadataProviderRejectsTMDBOnlyHooksWhenProviderDoesNotSupportThem() async throws {
        let provider = DefaultSearchOnlyMetadataProvider()

        await #expect(throws: MetadataProviderError.unsupportedIdentifier("tmdb-438631")) {
            _ = try await provider.getSeasons(tmdbId: 438_631)
        }
        await #expect(throws: MetadataProviderError.unsupportedIdentifier("tmdb-438631")) {
            _ = try await provider.getEpisodes(tmdbId: 438_631, season: 1)
        }
        await #expect(throws: MetadataProviderError.unsupportedIdentifier("tmdb-438631")) {
            _ = try await provider.getExternalIds(tmdbId: 438_631, type: .movie)
        }
    }

    @Test
    func eitherMetadataKeyAloneConfiguresTheCatalog() {
        #expect(MetadataProviderConfiguration(omdbApiKey: " omdb ").isConfigured)
        #expect(MetadataProviderConfiguration(tmdbApiKey: " tmdb ").isConfigured)
        #expect(MetadataProviderConfiguration(tmdbApiKey: " tmdb ").hasAnyProvider)
        #expect(MetadataProviderConfiguration(tmdbApiKey: " tmdb ").providerSummary == "TMDB")
        #expect(MetadataProviderConfiguration(omdbApiKey: " omdb ").providerSummary == "OMDb")
        #expect(MetadataProviderConfiguration(omdbApiKey: " omdb ", tmdbApiKey: " tmdb ").providerSummary == "TMDB + OMDb")
        #expect(MetadataProviderConfiguration(omdbApiKey: " omdb ", tmdbApiKey: " tmdb ").configuredProviderNames == ["TMDB", "OMDb"])
        #expect(!MetadataProviderConfiguration(omdbApiKey: "  ", tmdbApiKey: "\n").isConfigured)
        #expect(!MetadataProviderConfiguration(omdbApiKey: "  ", tmdbApiKey: "\n").hasAnyProvider)
        #expect(MetadataProviderConfiguration(omdbApiKey: "omdb").omdbPlan == .free)
        #expect(MetadataProviderPlan.fromStoredValue(" paid ") == .paid)
        #expect(MetadataProviderPlan.fromStoredValue("unknown") == .free)
    }

    @Test
    func metadataProviderFactoryModeCoversSingleProviderAndPaidArtworkRoutes() {
        #expect(MetadataProviderFactory.mode(for: MetadataProviderConfiguration()) == .unconfigured)
        #expect(MetadataProviderFactory.mode(for: MetadataProviderConfiguration(omdbApiKey: "omdb")) == .omdbOnly)
        #expect(MetadataProviderFactory.mode(for: MetadataProviderConfiguration(tmdbApiKey: "tmdb")) == .tmdbOnly)
        #expect(MetadataProviderFactory.mode(for: MetadataProviderConfiguration(
            omdbApiKey: "omdb",
            tmdbApiKey: "tmdb"
        )) == .dualProviderOMDbArtwork)
        #expect(MetadataProviderFactory.mode(for: MetadataProviderConfiguration(
            omdbApiKey: "omdb",
            tmdbApiKey: "tmdb",
            omdbPlan: .paid,
            tmdbPlan: .free
        )) == .dualProviderOMDbArtwork)
        #expect(MetadataProviderFactory.mode(for: MetadataProviderConfiguration(
            omdbApiKey: "omdb",
            tmdbApiKey: "tmdb",
            omdbPlan: .paid,
            tmdbPlan: .paid
        )) == .dualProviderOMDbArtwork)
    }

    /// Catalog operations route to TMDb when it is configured; detail and IMDb ratings
    /// stay OMDb-authoritative. A TMDb-only credential is therefore a working browse
    /// configuration rather than an all-throwing provider.
    @Test
    func metadataProviderFactoryRoutesCatalogToTMDbAndKeepsOMDbDetailAuthority() {
        let unconfigured = MetadataProviderFactory.make(configuration: MetadataProviderConfiguration())
        let omdbOnly = MetadataProviderFactory.make(configuration: MetadataProviderConfiguration(omdbApiKey: "omdb"))
        let tmdbOnly = MetadataProviderFactory.make(configuration: MetadataProviderConfiguration(tmdbApiKey: "tmdb"))
        let both = MetadataProviderFactory.make(configuration: MetadataProviderConfiguration(
            omdbApiKey: "omdb",
            tmdbApiKey: "tmdb"
        ))

        #expect(unconfigured is UnconfiguredMetadataProvider)
        #expect(!(unconfigured is OMDbService))
        #expect(omdbOnly is OMDbService)
        // A lone TMDb key now yields a usable catalog provider. It still cannot supply
        // `imdbRating` — TMDb declares `suppliesIMDbRatings: false`, so rating-dependent
        // affordances stay hidden by capability rather than by an throwing provider.
        #expect(!(tmdbOnly is UnconfiguredMetadataProvider))
        #expect(tmdbOnly.capabilities.suppliesIMDbRatings == false)
        #expect(tmdbOnly.capabilities.supportsGenreFiltering)
        #expect(both is CompositeMetadataProvider)

        // In dual mode the composite advertises TMDb's browsing dimensions while
        // keeping OMDb's rating authority.
        #expect(both.capabilities.supportsGenreFiltering)
        #expect(both.capabilities.supportsReleaseDateRangeFiltering)
        #expect(both.capabilities.supportsOriginalLanguageFiltering)
        #expect(both.capabilities.suppliesIMDbRatings)
    }

    @Test
    func unconfiguredMetadataProviderFailsWithoutStartingEmptyCredentialOMDbRequests() async {
        let provider = MetadataProviderFactory.make(configuration: MetadataProviderConfiguration())

        await #expect(throws: MetadataProviderError.unsupportedIdentifier("unconfigured")) {
            _ = try await provider.search(query: "Dune", type: .movie, page: 1)
        }
        await #expect(throws: MetadataProviderError.unsupportedIdentifier("unconfigured")) {
            _ = try await provider.getDetail(id: "tt1160419", type: .movie)
        }
        await #expect(throws: MetadataProviderError.unsupportedIdentifier("unconfigured")) {
            _ = try await provider.getEpisodes(id: "tt0944947", type: .series, season: 1)
        }
    }

    @Test
    func metadataProviderIdentifierPolicyNormalizesTMDBIDs() {
        #expect(MetadataProviderIdentifierPolicy.tmdbID(from: "438631") == 438_631)
        #expect(MetadataProviderIdentifierPolicy.tmdbID(from: " TMDB-438631 ") == 438_631)
        #expect(MetadataProviderIdentifierPolicy.tmdbID(from: "MOVIE-TMDB-438631") == 438_631)
        #expect(MetadataProviderIdentifierPolicy.tmdbID(from: "series-tmdb-1396") == 1_396)
        #expect(MetadataProviderIdentifierPolicy.tmdbID(from: "episode-tmdb-62086") == 62_086)
        #expect(MetadataProviderIdentifierPolicy.tmdbID(from: "tmdb-episode-62086") == 62_086)
        #expect(MetadataProviderIdentifierPolicy.tmdbID(from: "tmdb-0") == nil)
        #expect(MetadataProviderIdentifierPolicy.tmdbID(from: "movie-tmdb-438631-extra") == nil)
        #expect(MetadataProviderIdentifierPolicy.tmdbID(from: "polluted-tmdb-438631") == nil)
    }

    @Test
    func compositeProviderKeepsOMDbIdentityAndUsesTMDbAsFallbackArtwork() async throws {
        let tmdb = CompositeTestMetadataProvider(
            detail: MediaItem(
                id: "tmdb-603",
                type: .movie,
                title: "The Matrix",
                year: 1999,
                posterPath: "/tmdb-poster.jpg",
                backdropPath: "/tmdb-backdrop.jpg",
                overview: "TMDb overview",
                genres: ["Action"],
                imdbRating: 8.2,
                runtime: 136,
                tmdbId: 603
            )
        )
        let omdb = CompositeTestMetadataProvider(
            detail: MediaItem(
                id: "TT0133093",
                type: .movie,
                title: "The Matrix",
                year: 1999,
                posterPath: "https://m.media-amazon.com/images/M/matrix.jpg",
                backdropPath: nil,
                overview: "OMDb overview",
                genres: ["Sci-Fi"],
                imdbRating: 8.7,
                runtime: 136,
                tmdbId: nil
            )
        )
        let provider = CompositeMetadataProvider(omdbProvider: omdb, tmdbProvider: tmdb)

        let detail = try await provider.getDetail(id: "tt0133093", type: .movie)

        #expect(detail.id == "movie-omdb-tt0133093")
        #expect(detail.posterPath == "https://m.media-amazon.com/images/M/matrix.jpg")
        #expect(detail.backdropPath == "/tmdb-backdrop.jpg")
        #expect(detail.imdbRating == 8.7)
        #expect(detail.tmdbId == 603)
        #expect(await omdb.detailIDs == ["tt0133093"])
    }

    @Test
    func compositeStartsLegacyArtworkLookupAlongsideCanonicalOMDbDetail() async throws {
        let rendezvous = CompositeDetailRendezvous()
        let omdb = CompositeTestMetadataProvider(
            detail: MediaItem(
                id: "movie-omdb-tt0133093",
                type: .movie,
                title: "The Matrix",
                year: 1999,
                posterPath: "https://m.media-amazon.com/images/M/matrix.jpg",
                imdbRating: 8.7
            ),
            detailRendezvous: rendezvous
        )
        let tmdb = CompositeTestMetadataProvider(
            detail: MediaItem(
                id: "movie-tmdb-603",
                type: .movie,
                title: "The Matrix",
                year: 1999,
                backdropPath: "/matrix-backdrop.jpg",
                imdbRating: 1.0,
                tmdbId: 603
            ),
            detailRendezvous: rendezvous
        )
        let provider = CompositeMetadataProvider(omdbProvider: omdb, tmdbProvider: tmdb)
        let load = Task {
            try await provider.getDetail(id: "movie-omdb-tt0133093", type: .movie)
        }

        // Count scheduling opportunities instead of wall time. A wall-clock
        // deadline can expire while the full test runner has not scheduled
        // this test or either child once; yields are consumed only while the
        // test is actually executing and still fail deterministically if the
        // optional lookup is never launched.
        let startedTogether = await rendezvous.waitForArrivals(2)
        await rendezvous.releaseAll()
        let detail = try await load.value

        #expect(startedTogether)
        #expect(detail.id == "movie-omdb-tt0133093")
        #expect(detail.imdbRating == 8.7)
        #expect(detail.backdropPath == "/matrix-backdrop.jpg")
        #expect(detail.tmdbId == 603)
    }

    @Test
    func compositePublishesCanonicalOMDbDetailWhenOptionalArtworkMissesDeadline() async throws {
        let omdb = CompositeTestMetadataProvider(
            detail: MediaItem(
                id: "movie-omdb-tt0133093",
                type: .movie,
                title: "The Matrix",
                year: 1999,
                posterPath: "https://m.media-amazon.com/images/M/matrix.jpg",
                imdbRating: 8.7
            )
        )
        let tmdb = CompositeTestMetadataProvider(
            detail: MediaItem(
                id: "movie-omdb-tt0133093",
                type: .movie,
                title: "The Matrix",
                year: 1999,
                backdropPath: "/late-backdrop.jpg",
                tmdbId: 603
            ),
            detailDelay: .seconds(2)
        )
        let provider = CompositeMetadataProvider(
            omdbProvider: omdb,
            tmdbProvider: tmdb,
            legacyArtworkLatencyBudget: .milliseconds(40)
        )
        await awaitResponsiveMetadataTestExecutor()
        let clock = ContinuousClock()
        let startedAt = clock.now

        let detail = try await provider.getDetail(id: "movie-omdb-tt0133093", type: .movie)
        let elapsed = startedAt.duration(to: clock.now)

        #expect(elapsed < .milliseconds(300))
        #expect(detail.id == "movie-omdb-tt0133093")
        #expect(detail.imdbRating == 8.7)
        #expect(detail.backdropPath == nil)
    }

    @Test
    func compositeProviderUsesTitleLookupForOMDbWhenTMDBHasNoIMDbID() async throws {
        let tmdb = CompositeTestMetadataProvider(
            detail: MediaItem(
                id: "tmdb-438631",
                type: .movie,
                title: "Dune: Part Two",
                year: 2024,
                posterPath: "/tmdb-poster.jpg",
                backdropPath: "/tmdb-backdrop.jpg",
                imdbRating: 8.4,
                tmdbId: 438_631
            )
        )
        let omdb = CompositeTestMetadataProvider(
            detail: MediaItem(
                id: "tt15239678",
                type: .movie,
                title: "Dune: Part Two",
                year: 2024,
                posterPath: "https://m.media-amazon.com/images/M/dune-two.jpg",
                backdropPath: "https://img.omdbapi.com/?i=tt15239678&h=720",
                imdbRating: 8.5
            )
        )
        let provider = CompositeMetadataProvider(
            omdbProvider: omdb,
            tmdbProvider: tmdb,
            prefersOMDbArtwork: true
        )

        let detail = try await provider.getDetail(id: "tmdb-438631", type: .movie)

        #expect(await omdb.detailIDs == ["Dune: Part Two (2024)"])
        #expect(detail.id == "movie-omdb-tt15239678")
        #expect(detail.posterPath == "https://m.media-amazon.com/images/M/dune-two.jpg")
        #expect(detail.backdropPath == "https://img.omdbapi.com/?i=tt15239678&h=720")
        #expect(detail.imdbRating == 8.5)
        #expect(detail.tmdbId == 438_631)
    }

    @Test
    func compositeProviderRoutesTitleLookupsToOMDbBeforeTMDB() async throws {
        let tmdb = CompositeTestMetadataProvider(
            detail: MediaItem(
                id: "tmdb-438631",
                type: .movie,
                title: "Dune: Part Two",
                year: 2024,
                posterPath: "/tmdb-poster.jpg",
                backdropPath: "/tmdb-backdrop.jpg",
                imdbRating: 8.4,
                tmdbId: 438_631
            ),
            acceptedDetailIDs: ["tt15239678"]
        )
        let omdb = CompositeTestMetadataProvider(
            detail: MediaItem(
                id: "tt15239678",
                type: .movie,
                title: "Dune: Part Two",
                year: 2024,
                posterPath: "https://m.media-amazon.com/images/M/dune-two.jpg",
                backdropPath: "https://img.omdbapi.com/?i=tt15239678&h=720",
                imdbRating: 8.5
            ),
            acceptedDetailIDs: ["Dune: Part Two (2024)"]
        )
        let provider = CompositeMetadataProvider(
            omdbProvider: omdb,
            tmdbProvider: tmdb,
            prefersOMDbArtwork: true
        )

        let detail = try await provider.getDetail(id: "Dune: Part Two (2024)", type: .movie)

        #expect(await omdb.detailIDs == ["Dune: Part Two (2024)"])
        #expect(await tmdb.detailIDs == ["tt15239678"])
        #expect(detail.id == "movie-omdb-tt15239678")
        #expect(detail.posterPath == "https://m.media-amazon.com/images/M/dune-two.jpg")
        #expect(detail.backdropPath == "https://img.omdbapi.com/?i=tt15239678&h=720")
        #expect(detail.imdbRating == 8.5)
        #expect(detail.tmdbId == 438_631)
    }

    @Test
    func compositeProviderCanPreferPaidOMDbArtworkWhenTMDBIsStandard() async throws {
        let tmdb = CompositeTestMetadataProvider(
            detail: MediaItem(
                id: "tmdb-603",
                type: .movie,
                title: "The Matrix",
                year: 1999,
                posterPath: "/tmdb-poster.jpg",
                backdropPath: "/tmdb-backdrop.jpg",
                imdbRating: 8.2,
                tmdbId: 603
            )
        )
        let omdb = CompositeTestMetadataProvider(
            detail: MediaItem(
                id: "tt0133093",
                type: .movie,
                title: "The Matrix",
                year: 1999,
                posterPath: "https://m.media-amazon.com/images/M/matrix.jpg",
                backdropPath: "https://img.omdbapi.com/?i=tt0133093&h=720",
                imdbRating: 8.7
            )
        )
        let provider = CompositeMetadataProvider(
            omdbProvider: omdb,
            tmdbProvider: tmdb,
            prefersOMDbArtwork: true
        )

        let detail = try await provider.getDetail(id: "tt0133093", type: .movie)

        #expect(detail.posterPath == "https://m.media-amazon.com/images/M/matrix.jpg")
        #expect(detail.backdropPath == "https://img.omdbapi.com/?i=tt0133093&h=720")
        #expect(detail.imdbRating == 8.7)
        #expect(detail.tmdbId == 603)
    }

    @Test
    func compositeProviderDoesNotMergeOMDbAndTMDbDetailsAcrossMediaTypes() async throws {
        let tmdb = CompositeTestMetadataProvider(
            detail: MediaItem(
                id: "tmdb-100",
                type: .movie,
                title: "Twin Title",
                year: 2024,
                posterPath: "/movie-poster.jpg",
                imdbRating: 6.2,
                tmdbId: 100
            )
        )
        let omdb = CompositeTestMetadataProvider(
            detail: MediaItem(
                id: "tt1234567",
                type: .series,
                title: "Twin Title",
                year: 2024,
                posterPath: "https://m.media-amazon.com/images/M/show.jpg",
                imdbRating: 8.9
            )
        )
        let provider = CompositeMetadataProvider(omdbProvider: omdb, tmdbProvider: tmdb)

        let detail = try await provider.getDetail(id: "tmdb-100", type: .movie)

        #expect(detail.id == "tmdb-100")
        #expect(detail.posterPath == "/movie-poster.jpg")
        #expect(detail.imdbRating == 6.2)
        #expect(detail.tmdbId == 100)
    }

    /// Search is a catalog operation and routes to TMDb, still with no detail fan-out.
    @Test
    func compositeProviderSearchUsesTMDbCatalogWithoutDetailFanOut() async throws {
        let catalogResult = MetadataSearchResult(
            items: [
                MediaPreview(
                    id: "movie-tmdb-603",
                    type: .movie,
                    title: "The Matrix",
                    year: 1999,
                    posterPath: "https://m.media-amazon.com/images/M/matrix.jpg",
                    backdropPath: nil,
                    imdbRating: nil,
                    tmdbId: 603
                ),
            ],
            page: 1,
            totalPages: 1,
            totalResults: 1
        )
        let tmdb = CompositeTestMetadataProvider(searchResult: catalogResult)
        let omdb = CompositeTestMetadataProvider()
        let provider = CompositeMetadataProvider(omdbProvider: omdb, tmdbProvider: tmdb)

        let result = try await provider.search(query: "The Matrix", type: .movie, page: 1)
        let preview = try #require(result.items.first)

        #expect(preview.posterPath == "https://m.media-amazon.com/images/M/matrix.jpg")
        // TMDb serves the catalog; OMDb sees no search traffic and nothing fans out.
        #expect(await tmdb.searchQueries == ["The Matrix"])
        #expect(await omdb.searchQueries == [])
        #expect(await omdb.detailIDs == [])
        #expect(await tmdb.detailIDs == [])
    }

    /// With no TMDb credential, search falls back to OMDb — an OMDb-only install is
    /// unchanged by the catalog split.
    @Test
    func compositeProviderSearchUsesOMDbWhenNoTMDbCredentialIsConfigured() async throws {
        let omdb = CompositeTestMetadataProvider(
            searchResult: MetadataSearchResult(
                items: [MediaPreview(id: "movie-omdb-tt0133093", type: .movie, title: "The Matrix")],
                page: 1,
                totalPages: 1,
                totalResults: 1
            )
        )
        let provider = CompositeMetadataProvider(omdbProvider: omdb, tmdbProvider: nil)

        let result = try await provider.search(query: "matrix", type: .movie, page: 1)

        #expect(result.items.map(\.id) == ["movie-omdb-tt0133093"])
        #expect(await omdb.searchQueries == ["matrix"])
        #expect(await omdb.detailIDs == [])
    }

    /// A catalog-search failure surfaces instead of silently switching provider — the
    /// no-cross-fallback guarantee, now anchored on TMDb as the catalog source.
    @Test
    func compositeProviderDoesNotFallBackToOMDbWhenTMDbSearchFails() async throws {
        let omdbResult = MetadataSearchResult(
            items: [
                MediaPreview(
                    id: "tt0133093",
                    type: .movie,
                    title: "The Matrix",
                    year: 1999,
                    posterPath: "https://m.media-amazon.com/images/M/matrix.jpg",
                    backdropPath: nil,
                    imdbRating: 8.7,
                    tmdbId: nil
                ),
            ],
            page: 1,
            totalPages: 1,
            totalResults: 1
        )
        let tmdb = CompositeTestMetadataProvider(shouldFailSearch: true)
        let omdb = CompositeTestMetadataProvider(searchResult: omdbResult)
        let provider = CompositeMetadataProvider(
            omdbProvider: omdb,
            tmdbProvider: tmdb
        )

        await #expect(throws: CompositeTestMetadataProvider.Failure.forced) {
            _ = try await provider.search(query: "matrix", type: .movie, page: 1)
        }

        #expect(await tmdb.searchQueries == ["matrix"])
        #expect(await omdb.searchQueries == [])
    }

    @Test
    func compositeProviderDoesNotAdoptMismatchedOMDbIdentity() async throws {
        let tmdb = CompositeTestMetadataProvider(
            detail: MediaItem(
                id: "tmdb-603",
                type: .movie,
                title: "The Matrix",
                year: 1999,
                posterPath: "/tmdb-poster.jpg",
                backdropPath: "/tmdb-backdrop.jpg",
                imdbRating: 8.2,
                tmdbId: 603
            )
        )
        let omdb = CompositeTestMetadataProvider(
            detail: MediaItem(
                id: "tt9999999",
                type: .movie,
                title: "The Matrix Reloaded",
                year: 2003,
                posterPath: "https://m.media-amazon.com/images/M/reloaded.jpg",
                imdbRating: 7.2,
                tmdbId: nil
            )
        )
        let provider = CompositeMetadataProvider(omdbProvider: omdb, tmdbProvider: tmdb)

        let detail = try await provider.getDetail(id: "tmdb-603", type: .movie)

        #expect(detail.id == "tmdb-603")
        #expect(detail.title == "The Matrix")
        #expect(detail.year == 1999)
        #expect(detail.posterPath == "/tmdb-poster.jpg")
        #expect(detail.imdbRating == 8.2)
        #expect(detail.tmdbId == 603)
    }

    /// Catalog search never triggers per-row detail lookups on either provider.
    @Test
    func compositeProviderDoesNotFanOutDetailForCatalogSearch() async throws {
        let tmdbResult = MetadataSearchResult(
            items: [
                MediaPreview(
                    id: "movie-tmdb-603",
                    type: .movie,
                    title: "The Matrix",
                    year: 1999,
                    posterPath: "/tmdb-poster.jpg",
                    imdbRating: 8.2,
                    tmdbId: 603
                ),
            ],
            page: 1,
            totalPages: 1,
            totalResults: 1
        )
        let tmdb = CompositeTestMetadataProvider(searchResult: tmdbResult)
        let omdb = CompositeTestMetadataProvider(
            detail: MediaItem(
                id: "tt9999999",
                type: .movie,
                title: "The Matrix Reloaded",
                year: 2003,
                posterPath: "https://m.media-amazon.com/images/M/reloaded.jpg",
                imdbRating: 7.2
            ),
            searchResult: MetadataSearchResult(
                items: [MediaPreview(id: "movie-omdb-tt0133093", type: .movie, title: "The Matrix")],
                page: 1,
                totalPages: 1,
                totalResults: 1
            )
        )
        let provider = CompositeMetadataProvider(omdbProvider: omdb, tmdbProvider: tmdb)

        let result = try await provider.search(query: "matrix", type: .movie, page: 1)
        let preview = try #require(result.items.first)

        #expect(preview.id == "movie-tmdb-603")
        #expect(preview.tmdbId == 603)
        #expect(await omdb.detailIDs == [])
        #expect(await tmdb.detailIDs == [])
    }

    /// A complete match needs no supplemental catalog lookup.
    @Test
    func compositeProviderDoesNotCallOMDbSearchWhenTMDbFindsTheExactTitle() async throws {
        let tmdbResult = MetadataSearchResult(
            items: [
                MediaPreview(
                    id: "movie-tmdb-278",
                    type: .movie,
                    title: "The Shawshank Redemption",
                    year: 1994,
                    posterPath: nil,
                    backdropPath: nil,
                    imdbRating: nil,
                    tmdbId: 278
                ),
            ],
            page: 1,
            totalPages: 1,
            totalResults: 1
        )
        let omdbResult = MetadataSearchResult(
            items: [
                MediaPreview(
                    id: "movie-omdb-tt0111161",
                    type: .movie,
                    title: "The Shawshank Redemption",
                    year: 1994,
                    posterPath: nil,
                    backdropPath: nil,
                    imdbRating: 9.3,
                    tmdbId: nil
                ),
            ],
            page: 1,
            totalPages: 1,
            totalResults: 1
        )
        let tmdb = CompositeTestMetadataProvider(searchResult: tmdbResult)
        let omdb = CompositeTestMetadataProvider(searchResult: omdbResult)
        let provider = CompositeMetadataProvider(omdbProvider: omdb, tmdbProvider: tmdb)

        let result = try await provider.search(query: "The Shawshank Redemption", type: .movie, page: 1)

        #expect(result.items.map(\.id) == ["movie-tmdb-278"])
        #expect(await tmdb.searchQueries == ["The Shawshank Redemption"])
        #expect(await omdb.searchQueries == [])
        #expect(await omdb.detailIDs == [])
    }

    /// Browse (trending/category/discover) is served by TMDb when configured. OMDb is
    /// not consulted for the catalog at all — previously it was the sole source, which
    /// is why Discover could only ever show OMDb's curated snapshot.
    ///
    /// Consequence worth stating explicitly: browse rows carry TMDb identity and NO
    /// `imdbRating`, because TMDb's `vote_average` is not an IMDb rating and OMDb
    /// remains the only authority for that field. Rating-decorated browse rows would
    /// require a per-row OMDb fan-out, which this layer deliberately does not do.
    @Test
    func compositeBrowseRoutesToTMDbAndDoesNotConsultOMDbForTheCatalog() async throws {
        let tmdbResult = MetadataSearchResult(
            items: [
                MediaPreview(
                    id: "movie-tmdb-603",
                    type: .movie,
                    title: "The Matrix",
                    year: 1999,
                    posterPath: "/tmdb-poster.jpg",
                    backdropPath: "/tmdb-backdrop.jpg",
                    imdbRating: nil,
                    tmdbId: 603
                ),
            ],
            page: 1,
            totalPages: 1,
            totalResults: 1
        )
        let omdb = CompositeTestMetadataProvider(
            searchResult: MetadataSearchResult(
                items: [
                    MediaPreview(
                        id: "movie-omdb-tt0133093",
                        type: .movie,
                        title: "The Matrix",
                        year: 1999,
                        posterPath: "https://m.media-amazon.com/images/M/matrix.jpg",
                        backdropPath: nil,
                        imdbRating: 8.7
                    ),
                ],
                page: 1,
                totalPages: 1,
                totalResults: 1
            ),
            capabilities: CompositeTestMetadataProvider.ratingCapableCapabilities
        )
        let tmdb = CompositeTestMetadataProvider(searchResult: tmdbResult)
        let provider = CompositeMetadataProvider(omdbProvider: omdb, tmdbProvider: tmdb)

        let result = try await provider.getTrending(type: .movie, timeWindow: .week, page: 1)
        let preview = try #require(result.items.first)

        #expect(preview.id == "movie-tmdb-603")
        #expect(preview.tmdbId == 603)
        #expect(preview.posterPath == "/tmdb-poster.jpg")
        // OMDb saw no catalog traffic — the rows themselves came entirely from TMDb.
        #expect(await omdb.searchQueries == [])
        #expect(await tmdb.detailIDs == [])
        // It is consulted once per row for the rating badge, by title+year, and this
        // stub has no detail to give, so the row stays honestly unrated.
        #expect(preview.imdbRating == nil)
        #expect(await omdb.detailIDs == ["The Matrix (1999)"])
    }

    /// Recommendations are TMDb-only. The composite must route there rather than let
    /// OMDb's empty protocol default silently suppress the Detail rail.
    @Test
    func compositeRoutesRecommendationsToTMDbRatherThanOMDbsEmptyDefault() async throws {
        let recommended = MetadataSearchResult(
            items: [
                MediaPreview(id: "movie-tmdb-604", type: .movie, title: "The Matrix Reloaded", tmdbId: 604),
            ],
            page: 1,
            totalPages: 1,
            totalResults: 1
        )
        let tmdb = RecommendationStubProvider(recommendations: recommended)
        let omdb = CompositeTestMetadataProvider()
        let provider = CompositeMetadataProvider(omdbProvider: omdb, tmdbProvider: tmdb)

        let result = try await provider.getRecommendations(tmdbId: 603, type: .movie, page: 1)

        #expect(result.items.map(\.id) == ["movie-tmdb-604"])
        #expect(await tmdb.recommendationRequests == [603])
    }

    /// Without TMDb there is no recommendations endpoint at all — empty, not an error,
    /// so Detail renders normally minus the rail.
    @Test
    func compositeRecommendationsAreEmptyWithoutTMDbRatherThanThrowing() async throws {
        let omdb = CompositeTestMetadataProvider()
        let provider = CompositeMetadataProvider(omdbProvider: omdb, tmdbProvider: nil)

        let result = try await provider.getRecommendations(tmdbId: 603, type: .movie, page: 1)

        #expect(result.items.isEmpty)
    }

    /// TMDb browse rows arrive unrated; OMDb decorates them by title+year lookup.
    @Test
    func compositeBrowseDecoratesTMDbRowsWithOMDbRatings() async throws {
        let tmdb = CompositeTestMetadataProvider(
            searchResult: MetadataSearchResult(
                items: [
                    MediaPreview(
                        id: "movie-tmdb-603",
                        type: .movie,
                        title: "The Matrix",
                        year: 1999,
                        posterPath: "/tmdb-poster.jpg",
                        imdbRating: nil,
                        tmdbId: 603
                    ),
                ],
                page: 1,
                totalPages: 1,
                totalResults: 1
            )
        )
        let omdb = CompositeTestMetadataProvider(
            detail: MediaItem(
                id: "tt0133093",
                type: .movie,
                title: "The Matrix",
                year: 1999,
                imdbRating: 8.7
            ),
            capabilities: CompositeTestMetadataProvider.ratingCapableCapabilities
        )
        let provider = CompositeMetadataProvider(omdbProvider: omdb, tmdbProvider: tmdb)

        let result = try await provider.getTrending(type: .movie, timeWindow: .week, page: 1)
        let preview = try #require(result.items.first)

        #expect(preview.imdbRating == 8.7)
        // Identity is unchanged — only the badge is borrowed.
        #expect(preview.id == "movie-tmdb-603")
        #expect(await omdb.detailIDs == ["The Matrix (1999)"])
    }

    /// A title lookup can land on a remake. A mismatched year must leave the row
    /// unrated rather than showing another film's score.
    @Test
    func compositeBrowseRejectsRatingFromAYearMismatchedTitleLookup() async throws {
        let tmdb = CompositeTestMetadataProvider(
            searchResult: MetadataSearchResult(
                items: [
                    MediaPreview(
                        id: "movie-tmdb-999",
                        type: .movie,
                        title: "The Matrix",
                        year: 1999,
                        posterPath: "/tmdb-poster.jpg",
                        imdbRating: nil,
                        tmdbId: 999
                    ),
                ],
                page: 1,
                totalPages: 1,
                totalResults: 1
            )
        )
        let omdb = CompositeTestMetadataProvider(
            detail: MediaItem(
                id: "tt9999999",
                type: .movie,
                title: "The Matrix",
                year: 2021,
                imdbRating: 5.7
            ),
            capabilities: CompositeTestMetadataProvider.ratingCapableCapabilities
        )
        let provider = CompositeMetadataProvider(omdbProvider: omdb, tmdbProvider: tmdb)

        let result = try await provider.getTrending(type: .movie, timeWindow: .week, page: 1)
        let preview = try #require(result.items.first)

        #expect(preview.imdbRating == nil)
    }

    /// An OMDb failure must not blank the rail — the badge is cosmetic.
    @Test
    func compositeBrowseSurvivesOMDbRatingLookupFailure() async throws {
        let tmdb = CompositeTestMetadataProvider(
            searchResult: MetadataSearchResult(
                items: [
                    MediaPreview(
                        id: "movie-tmdb-603",
                        type: .movie,
                        title: "The Matrix",
                        year: 1999,
                        posterPath: "/tmdb-poster.jpg",
                        imdbRating: nil,
                        tmdbId: 603
                    ),
                ],
                page: 1,
                totalPages: 1,
                totalResults: 1
            )
        )
        // No `detail` configured: every getDetail throws.
        let omdb = CompositeTestMetadataProvider(
            capabilities: CompositeTestMetadataProvider.ratingCapableCapabilities
        )
        let provider = CompositeMetadataProvider(omdbProvider: omdb, tmdbProvider: tmdb)

        let result = try await provider.getTrending(type: .movie, timeWindow: .week, page: 1)
        let preview = try #require(result.items.first)

        #expect(preview.id == "movie-tmdb-603")
        #expect(preview.imdbRating == nil)
    }

    /// With no TMDb credential the composite falls back to OMDb for browse, so an
    /// OMDb-only install keeps working exactly as before.
    @Test
    func compositeBrowseFallsBackToOMDbWhenNoTMDbCredentialIsConfigured() async throws {
        let omdb = CompositeTestMetadataProvider(
            searchResult: MetadataSearchResult(
                items: [
                    MediaPreview(
                        id: "movie-omdb-tt0133093",
                        type: .movie,
                        title: "The Matrix",
                        year: 1999,
                        posterPath: "https://m.media-amazon.com/images/M/matrix.jpg",
                        backdropPath: nil,
                        imdbRating: 8.7
                    ),
                ],
                page: 1,
                totalPages: 1,
                totalResults: 1
            )
        )
        let provider = CompositeMetadataProvider(omdbProvider: omdb, tmdbProvider: nil)

        let result = try await provider.getTrending(type: .movie, timeWindow: .week, page: 1)
        let preview = try #require(result.items.first)

        #expect(preview.id == "movie-omdb-tt0133093")
        #expect(preview.imdbRating == 8.7)
        #expect(provider.capabilities.supportsGenreFiltering == false)
    }
}

private actor DefaultSearchOnlyMetadataProvider: MetadataProvider {
    private(set) var recordedQueries: [String] = []
    private(set) var recordedTypes: [MediaType?] = []
    private(set) var recordedPages: [Int] = []

    func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
        recordedQueries.append(query)
        recordedTypes.append(type)
        recordedPages.append(page)
        return MetadataSearchResult(
            items: [],
            page: page,
            totalPages: 1,
            totalResults: 1
        )
    }

    func getDetail(id: String, type: MediaType) async throws -> MediaItem {
        MediaItem(id: id, type: type, title: "Detail")
    }

    func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult {
        MetadataSearchResult(items: [], page: page, totalPages: 1, totalResults: 0)
    }

    func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult {
        MetadataSearchResult(items: [], page: page, totalPages: 1, totalResults: 0)
    }

    func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult {
        MetadataSearchResult(items: [], page: filters.page, totalPages: 1, totalResults: 0)
    }

    func getGenres(type: MediaType) async throws -> [Genre] { [] }
}

/// Records recommendation lookups so routing can be asserted, not inferred.
private actor RecommendationStubProvider: MetadataProvider {
    private let recommendations: MetadataSearchResult
    private(set) var recommendationRequests: [Int] = []

    init(recommendations: MetadataSearchResult) {
        self.recommendations = recommendations
    }

    func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
        MetadataSearchResult(items: [], page: page, totalPages: 1, totalResults: 0)
    }

    func getDetail(id: String, type: MediaType) async throws -> MediaItem {
        throw MetadataProviderError.unsupportedIdentifier(id)
    }

    func getRecommendations(tmdbId: Int, type: MediaType, page: Int) async throws -> MetadataSearchResult {
        recommendationRequests.append(tmdbId)
        return recommendations
    }

    func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult {
        MetadataSearchResult(items: [], page: page, totalPages: 1, totalResults: 0)
    }

    func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult {
        MetadataSearchResult(items: [], page: page, totalPages: 1, totalResults: 0)
    }

    func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult {
        MetadataSearchResult(items: [], page: filters.page, totalPages: 1, totalResults: 0)
    }

    func getGenres(type: MediaType) async throws -> [Genre] { [] }
    func getSeasons(tmdbId: Int) async throws -> [Season] { [] }
    func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] { [] }
    func getSeasons(id: String, type: MediaType) async throws -> [Season] { [] }
    func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] { [] }
    func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds {
        ExternalIds(imdbId: nil, tvdbId: nil)
    }
}

private actor CompositeTestMetadataProvider: MetadataProvider {
    enum Failure: Error {
        case forced
    }

    /// Declared capabilities matter for rating enrichment: the composite only asks a
    /// provider for badges when it claims `suppliesIMDbRatings`, so an OMDb stub used
    /// in those tests must say so. Defaults to `.conservative` like the protocol.
    nonisolated let capabilities: MetadataProviderCapabilities

    let detail: MediaItem?
    let searchResult: MetadataSearchResult?
    let shouldFailSearch: Bool
    let acceptedDetailIDs: Set<String>?
    let detailRendezvous: CompositeDetailRendezvous?
    let detailDelay: Duration?
    private(set) var detailIDs: [String] = []
    private(set) var searchQueries: [String] = []

    init(
        detail: MediaItem? = nil,
        searchResult: MetadataSearchResult? = nil,
        shouldFailSearch: Bool = false,
        acceptedDetailIDs: Set<String>? = nil,
        detailRendezvous: CompositeDetailRendezvous? = nil,
        detailDelay: Duration? = nil,
        capabilities: MetadataProviderCapabilities = .conservative
    ) {
        self.detail = detail
        self.searchResult = searchResult
        self.shouldFailSearch = shouldFailSearch
        self.acceptedDetailIDs = acceptedDetailIDs
        self.detailRendezvous = detailRendezvous
        self.detailDelay = detailDelay
        self.capabilities = capabilities
    }

    /// An OMDb-like stub: the only capability rating enrichment consults.
    static let ratingCapableCapabilities = MetadataProviderCapabilities(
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

    func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
        searchQueries.append(query)
        if shouldFailSearch {
            throw Failure.forced
        }
        return searchResult ?? MetadataSearchResult(items: [], page: page, totalPages: 1, totalResults: 0)
    }

    func getDetail(id: String, type: MediaType) async throws -> MediaItem {
        detailIDs.append(id)
        if let detailDelay {
            try await Task.sleep(for: detailDelay)
        }
        if let detailRendezvous {
            await detailRendezvous.arriveAndWait()
        }
        if let acceptedDetailIDs, !acceptedDetailIDs.contains(id) {
            throw Failure.forced
        }
        guard let detail else { throw Failure.forced }
        return detail
    }

    func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult {
        try await search(query: "trending", type: type, page: page)
    }

    func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult {
        try await search(query: category.rawValue, type: type, page: page)
    }

    func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult {
        try await search(query: "discover", type: type, page: filters.page)
    }

    func getGenres(type: MediaType) async throws -> [Genre] { [] }
}

private actor CompositeDetailRendezvous {
    private(set) var arrivalCount = 0
    private var isReleased = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func arriveAndWait() async {
        arrivalCount += 1
        guard !isReleased else { return }
        await withCheckedContinuation { continuation in
            if isReleased {
                continuation.resume()
            } else {
                waiters.append(continuation)
            }
        }
    }

    func waitForArrivals(_ expectedCount: Int, maximumYields: Int = 1_024) async -> Bool {
        for _ in 0..<maximumYields {
            if arrivalCount >= expectedCount { return true }
            await Task.yield()
        }
        return arrivalCount >= expectedCount
    }

    func releaseAll() {
        isReleased = true
        let pending = waiters
        waiters.removeAll(keepingCapacity: false)
        pending.forEach { $0.resume() }
    }
}
