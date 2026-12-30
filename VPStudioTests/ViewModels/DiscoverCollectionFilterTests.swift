import Foundation
import Testing
@testable import VPStudio

actor FilterCollectionProvider: MetadataProvider {
    nonisolated let supportsAdvancedDiscoveryFilters: Bool
    nonisolated let capabilities: MetadataProviderCapabilities
    private(set) var queries: [DiscoverFilters] = []
    private(set) var calls: [String] = []
    var heldCategoryPage: Int?
    var heldGenreType: MediaType?
    private var emptyUpcoming = false
    private var cancelledCategoryPage: Int?
    private var emptyFilteredPages: Set<Int> = []
    private var pageContinuation: CheckedContinuation<Void, Never>?
    private var genreContinuation: CheckedContinuation<Void, Never>?

    init(advanced: Bool = true, semantics: MetadataDiscoverySemantics = .live, suppliesIMDb: Bool = false) {
        supportsAdvancedDiscoveryFilters = advanced
        var capabilities = MetadataProviderCapabilities.conservative
        capabilities.discoverySemantics = semantics
        capabilities.suppliesIMDbRatings = suppliesIMDb
        self.capabilities = capabilities
    }
    func holdPage(_ page: Int) { heldCategoryPage = page }
    func holdGenres(_ type: MediaType) { heldGenreType = type }
    func clearUpcoming() { emptyUpcoming = true }
    func cancelCategoryPage(_ page: Int?) { cancelledCategoryPage = page }
    func leaveFilteredPagesEmpty(_ pages: Set<Int>) { emptyFilteredPages = pages }
    func pageHeld() -> Bool { pageContinuation != nil }
    func genresHeld() -> Bool { genreContinuation != nil }
    func releasePage() { pageContinuation?.resume(); pageContinuation = nil }
    func releaseGenres() { genreContinuation?.resume(); genreContinuation = nil }
    private func result(_ id: String, type: MediaType, page: Int) -> MetadataSearchResult {
        MetadataSearchResult(items: [Fixtures.mediaPreview(id: id, type: type)], page: page, totalPages: 3, totalResults: 3)
    }
    func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult {
        calls.append("\(category.rawValue):\(page)")
        if cancelledCategoryPage == page { throw URLError(.cancelled) }
        if category == .upcoming && emptyUpcoming {
            return MetadataSearchResult(items: [], page: page, totalPages: 1, totalResults: 0)
        }
        if heldCategoryPage == page { await withCheckedContinuation { pageContinuation = $0 } }
        return result("base-\(page)", type: type, page: page)
    }
    func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult {
        calls.append("trending:\(page)"); return result("trending-\(page)", type: type, page: page)
    }
    func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult {
        queries.append(filters)
        if emptyFilteredPages.contains(filters.page) {
            return MetadataSearchResult(items: [], page: filters.page, totalPages: 3, totalResults: 1)
        }
        return result("filtered-\(filters.page)", type: type, page: filters.page)
    }
    func getGenres(type: MediaType) async throws -> [Genre] {
        if heldGenreType == type { await withCheckedContinuation { genreContinuation = $0 } }
        return [Genre(id: type == .movie ? 1 : 2, name: type.displayName)]
    }
    func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult { result("search", type: type ?? .movie, page: page) }
    func getDetail(id: String, type: MediaType) async throws -> MediaItem { MediaItem(id: id, type: type, title: id) }
}

@Suite("Discover collection filters")
@MainActor
struct DiscoverCollectionFilterTests {
    private let configuration = MetadataProviderConfiguration(tmdbApiKey: "fixture")

    @Test func filtersExecuteFullDiscoverAndRetainAcrossBrowserRecreation() async throws {
        let provider = FilterCollectionProvider()
        let model = DiscoverCollectionViewModel(providerFactory: { _ in provider })
        await model.load(kind: .trendingMovies, configuration: configuration)
        var draft = DiscoverCollectionFilterDraft(type: .movie)
        draft.genreIDs = [18, 12]; draft.yearFrom = 2010; draft.yearTo = 2020
        draft.minimumRating = 8; draft.minimumVotes = 500; draft.maximumRuntime = 120; draft.originalLanguage = "ja"; draft.sort = .ratingDesc
        try await model.applyFilters(draft)
        await model.loadNextPage()
        model.visibleItemID = "filtered-2"
        await model.load(kind: .trendingMovies, configuration: configuration)
        #expect(model.items.map(\.id) == ["filtered-1", "filtered-2"])
        #expect(model.visibleItemID == "filtered-2")
        #expect(model.title == "Discover Movies")
        let queries = await provider.queries
        #expect(queries.map(\.page) == [1, 2])
        #expect(queries[1].genreIds == [12, 18])
        #expect(queries[1].releaseDateGte == "2010-01-01")
        #expect(queries[1].releaseDateLte == "2020-12-31")
        #expect(queries[1].maxRuntimeMinutes == 120)
        #expect(queries[1].minVotes == 500)
        #expect(queries[1].originalLanguage == "ja")
        #expect(queries[1].usesCatalogSemantics)
        #expect(await provider.calls == ["trending:1"])
    }

    @Test func applyingAnUnchangedDraftDoesNotRestartPagesAndClearRestoresCategory() async throws {
        let provider = FilterCollectionProvider()
        let model = DiscoverCollectionViewModel(providerFactory: { _ in provider })
        await model.load(kind: .topRatedMovies, configuration: configuration)
        var draft = DiscoverCollectionFilterDraft(type: .movie); draft.sort = .titleAsc
        try await model.applyFilters(draft); await model.loadNextPage(); try await model.applyFilters(draft)
        #expect(await provider.queries.count == 2)
        await model.clearFilters()
        #expect(model.appliedFilters == nil)
        #expect(model.items.map(\.id) == ["base-1"])
        #expect(model.currentPage == 1)
        #expect(await provider.calls == ["top_rated:1", "top_rated:1"])
    }

    @Test func emptyFilteredPagesKeepTheSelectedLanguageAndYear() async throws {
        let provider = FilterCollectionProvider()
        await provider.leaveFilteredPagesEmpty([1, 2])
        let model = DiscoverCollectionViewModel(providerFactory: { _ in provider })
        await model.load(kind: .popularMovies, configuration: configuration)
        var draft = DiscoverCollectionFilterDraft(type: .movie)
        draft.originalLanguage = "ja"
        draft.yearFrom = 2022
        draft.yearTo = 2022
        try await model.applyFilters(draft)
        #expect(model.items.map(\.id) == ["filtered-3"])
        let queries = await provider.queries
        #expect(queries.map(\.page) == [1, 2, 3])
        #expect(queries.allSatisfy { $0.originalLanguage == "ja"
            && $0.releaseDateGte == "2022-01-01" && $0.releaseDateLte == "2022-12-31" })
        #expect(await provider.calls == ["popular:1"])
    }

    @Test func aHeldOldPageCannotAppendAfterFilterApplication() async throws {
        let provider = FilterCollectionProvider(); await provider.holdPage(2)
        let model = DiscoverCollectionViewModel(providerFactory: { _ in provider })
        await model.load(kind: .popularMovies, configuration: configuration)
        let old = Task { await model.loadNextPage() }
        for _ in 0..<200 { if await provider.pageHeld() { break }; try await Task.sleep(for: .milliseconds(5)) }
        #expect(await provider.pageHeld())
        var draft = DiscoverCollectionFilterDraft(type: .movie); draft.minimumRating = 8
        try await model.applyFilters(draft); await provider.releasePage(); await old.value
        #expect(model.items.map(\.id) == ["filtered-1"])
        #expect(model.currentPage == 1)
        #expect(!model.isLoading)
    }

    @Test func changingMediaTypeResetsIdentityAndQueriesTheCorrectEndpoint() async throws {
        let provider = FilterCollectionProvider()
        let model = DiscoverCollectionViewModel(providerFactory: { _ in provider })
        await model.load(kind: .popularMovies, configuration: configuration)
        var draft = DiscoverCollectionFilterDraft(type: .series); draft.maximumRuntime = 90; draft.sort = .releaseDateDesc
        try await model.applyFilters(draft)
        #expect(model.mediaType == .series)
        #expect(model.items.allSatisfy { $0.type == .series })
        #expect(await provider.queries.last?.maxRuntimeMinutes == nil)
        #expect(model.title == "Discover TV Shows")
    }

    @Test func unsupportedProvidersDoNotPretendToExecuteAdvancedFilters() async throws {
        let provider = FilterCollectionProvider(advanced: false)
        let model = DiscoverCollectionViewModel(providerFactory: { _ in provider })
        await model.load(kind: .popularMovies, configuration: configuration)
        var draft = DiscoverCollectionFilterDraft(type: .movie); draft.minimumVotes = 500
        await #expect(throws: (any Error).self) { try await model.applyFilters(draft) }
        #expect(model.items.map(\.id) == ["base-1"])
        #expect(await provider.queries.isEmpty)
    }

    @Test func curatedSnapshotCannotPublishAnUpcomingCollection() async {
        let provider = FilterCollectionProvider(semantics: .curatedSnapshot)
        let model = DiscoverCollectionViewModel(providerFactory: { _ in provider })
        await model.load(kind: .upcomingMovies, configuration: configuration)
        #expect(model.unavailableMessage?.contains("future release dates") == true)
        #expect(!model.hasMore)
        #expect(await provider.calls.isEmpty)
        #expect(!DiscoverCatalogKind.upcomingMovies.isAvailable(for: .curatedSnapshot))
        #expect(DiscoverCatalogKind.upcomingMovies.isAvailable(for: .live))
    }

    @Test func staleGenreResponseCannotOverwriteTheNewMediaType() async throws {
        let provider = FilterCollectionProvider(); await provider.holdGenres(.movie)
        let model = DiscoverCollectionViewModel(providerFactory: { _ in provider })
        await model.load(kind: .popularMovies, configuration: configuration)
        let old = Task { await model.loadGenres(type: .movie) }
        for _ in 0..<200 { if await provider.genresHeld() { break }; try await Task.sleep(for: .milliseconds(5)) }
        #expect(await provider.genresHeld())
        await model.loadGenres(type: .series); await provider.releaseGenres(); await old.value
        #expect(model.genres.map(\.id) == [2])
        #expect(!model.isLoadingGenres)
    }

    @Test func editingAnotherMediaTypeDoesNotRenameAppliedGenreChipsOnCancel() async throws {
        let provider = FilterCollectionProvider()
        let model = DiscoverCollectionViewModel(providerFactory: { _ in provider })
        await model.load(kind: .popularMovies, configuration: configuration)
        await model.loadGenres(type: .movie)
        var draft = DiscoverCollectionFilterDraft(type: .movie); draft.genreIDs = [1]
        try await model.applyFilters(draft)
        await model.loadGenres(type: .series)
        #expect(model.genres.map(\.id) == [2])
        #expect(model.filterGenres.map(\.id) == [1])
        #expect(model.appliedFilters?.chips(for: .popularMovies, genres: model.filterGenres).first?.title == MediaType.movie.displayName)
    }

    @Test func cancelledNetworkPageDoesNotPublishAnErrorOrDiscardRows() async {
        let provider = FilterCollectionProvider()
        let model = DiscoverCollectionViewModel(providerFactory: { _ in provider })
        await model.load(kind: .popularMovies, configuration: configuration)
        let revision = model.contentRevision
        await provider.cancelCategoryPage(2)
        await model.loadNextPageIfVisible(["base-1"], revision: revision)
        #expect(model.items.map(\.id) == ["base-1"])
        #expect(model.errorMessage == nil && !model.isLoading && model.hasMore)
        await provider.cancelCategoryPage(nil)
        await model.loadNextPageIfVisible(["base-1"], revision: revision)
        #expect(model.currentPage == 2)
    }

    @Test func connectionErrorsAreActionableWithoutLeakingRequestURLs() {
        #expect(DiscoverCollectionErrorPolicy.message(for: URLError(.notConnectedToInternet)) == "You're offline. Reconnect to the internet and try again.")
        #expect(DiscoverCollectionErrorPolicy.message(for: URLError(.timedOut)).contains("too long"))
        #expect(DiscoverCollectionErrorPolicy.message(for: URLError(.userAuthenticationRequired)).contains("Settings"))
        #expect(DiscoverCollectionErrorPolicy.isCancellation(URLError(.cancelled)))
        #expect(DiscoverCollectionErrorPolicy.isCancellation(CancellationError()))
        let error = NSError(domain: "fixture", code: 1, userInfo: [NSLocalizedDescriptionKey: "Request https://203.0.113.8/stream?token=fixture-secret failed"])
        #expect(!DiscoverCollectionErrorPolicy.message(for: error).contains("fixture-secret"))
    }

    @Test func cachingAndCompositeForwardAdvancedSupportFromTheCatalog() {
        let provider = FilterCollectionProvider()
        let cached = CachingMetadataProvider(wrapping: provider, configuration: configuration)
        let composite = CompositeMetadataProvider(omdbProvider: nil, tmdbProvider: cached)
        #expect(cached.supportsAdvancedDiscoveryFilters)
        #expect(composite.supportsAdvancedDiscoveryFilters)
        #expect(!CompositeMetadataProvider(omdbProvider: FilterCollectionProvider(advanced: false), tmdbProvider: nil).supportsAdvancedDiscoveryFilters)
    }

    @Test func catalogRatingsKeepProviderOrderAndDoNotApplyAnIMDbThreshold() async throws {
        let catalog = FilterCollectionProvider()
        let composite = CompositeMetadataProvider(omdbProvider: FilterCollectionProvider(suppliesIMDb: true), tmdbProvider: catalog, maximumBrowseArtworkItems: 0)
        var filters = DiscoverFilters(minRating: 10, sortBy: .ratingDesc)
        let legacy = try await composite.discover(type: .movie, filters: filters)
        #expect(legacy.items.isEmpty)
        filters.usesCatalogSemantics = true
        let fullCatalog = try await composite.discover(type: .movie, filters: filters)
        #expect(fullCatalog.items.map(\.id) == ["filtered-1"])
    }

    @Test func liveUpcomingLoadsARealCategoryAndTheHierarchyNeverFabricatesASnapshotRow() async {
        let provider = FilterCollectionProvider()
        let model = DiscoverViewModel(metadataService: provider)
        await model.load(configuration: configuration)
        #expect(await provider.calls.contains("upcoming:1"))
        #expect(!model.upcomingMovies.isEmpty)
        let live = DiscoverHierarchyPolicy.visibleCatalogRows(trendingMovies: [], trendingShows: [], popularMovies: [], topRatedMovies: [], nowPlayingMovies: [], upcomingMovies: model.upcomingMovies)
        #expect(live.map(\.id) == ["upcoming-movies"])
        let curated = DiscoverHierarchyPolicy.visibleCatalogRows(trendingMovies: [], trendingShows: [], popularMovies: [], topRatedMovies: [], nowPlayingMovies: [], upcomingMovies: model.upcomingMovies, discoverySemantics: .curatedSnapshot)
        #expect(curated.isEmpty)
        await provider.clearUpcoming()
        await model.refresh()
        #expect(model.upcomingMovies.isEmpty)
    }

    @Test func yearBoundsAndNumbersAreValidatedWithoutLosingTheDraft() throws {
        var draft = DiscoverCollectionFilterDraft(type: .movie); draft.yearFrom = 2020; draft.yearTo = 2000
        let normalized = try draft.normalized()
        #expect(normalized.yearFrom == 2000 && normalized.yearTo == 2020)
        #expect(draft.yearFrom == 2020)
        for year in [20, 1799, DiscoverCollectionFilterDraft.maximumYear + 1, Int.max] {
            draft.yearFrom = year
            #expect(throws: (any Error).self) { try draft.normalized() }
        }
        draft.yearFrom = nil; draft.minimumRating = .nan
        #expect(throws: (any Error).self) { try draft.normalized() }
        draft.minimumRating = nil; draft.minimumVotes = -1
        #expect(throws: (any Error).self) { try draft.normalized() }
        draft.minimumVotes = nil; draft.genreIDs = [-1]
        #expect(throws: (any Error).self) { try draft.normalized() }
    }

    @Test func chipsRemoveEachConstraintAndDefaultsRestoreTheExactOriginalKind() throws {
        var draft = DiscoverCollectionFilterDraft(type: .movie)
        draft.genreIDs = [18, 12]; draft.yearFrom = 2010; draft.yearTo = 2020; draft.minimumRating = 8
        draft.minimumVotes = 500; draft.maximumRuntime = 90; draft.originalLanguage = " JA "; draft.sort = .titleAsc
        draft = try draft.normalized()
        #expect(draft.originalLanguage == "ja")
        let chips = draft.chips(for: .upcomingMovies, genres: [Genre(id: 18, name: "Drama"), Genre(id: 12, name: "Adventure")])
        #expect(chips.first?.title == "Adventure")
        for chip in chips { draft = draft.removing(chip.id, kind: .upcomingMovies) }
        #expect(draft.isDefault(for: .upcomingMovies))
        #expect(draft.request(page: 2).minVotes == nil)
    }

    @Test func ratedCatalogDefaultsUseFiftyVotesWithoutAnInventedVoteChip() {
        var draft = DiscoverCollectionFilterDraft(type: .movie); draft.minimumRating = 8
        #expect(draft.request(page: 3).minVotes == 50)
        #expect(!draft.chips(for: .popularMovies, genres: []).contains { $0.id == "votes" })
    }

    @Test func cacheIdentityIncludesEveryAdvancedConstraintAndRatingSemantics() {
        var filters = DiscoverFilters(); let original = MetadataCacheKey.component(for: filters)
        filters.genreIds = [18, 12]; let genres = MetadataCacheKey.component(for: filters)
        #expect(genres != original)
        filters.genreIds = [12, 18, 18]; #expect(MetadataCacheKey.component(for: filters) == genres)
        filters.minVotes = 500; let votes = MetadataCacheKey.component(for: filters); #expect(votes != genres)
        filters.maxRuntimeMinutes = 90; let runtime = MetadataCacheKey.component(for: filters); #expect(runtime != votes)
        filters.usesCatalogSemantics = true; #expect(MetadataCacheKey.component(for: filters) != runtime)
    }

    #if DEBUG && targetEnvironment(simulator)
    @Test func encodedFixtureFacetsActuallyMatchTheRequestedMetadata() async throws {
        let provider = FunctionalQAMetadataProvider()
        var draft = DiscoverCollectionFilterDraft(type: .movie)
        draft.genreIDs = [18, 12]; draft.yearFrom = 2010; draft.yearTo = 2024
        draft.minimumVotes = 100; draft.maximumRuntime = 120; draft.originalLanguage = "en"; draft.sort = .titleAsc
        let result = try await provider.discover(type: .movie, filters: draft.request(page: 1))
        #expect(!result.items.isEmpty)
        for preview in result.items {
            let detail = try await provider.getDetail(id: preview.id, type: .movie)
            #expect(detail.genres.contains("Drama") && detail.genres.contains("Adventure"))
            #expect((detail.runtime ?? 1_000) <= 120)
            #expect((preview.year ?? 0) >= 2010 && (preview.year ?? 9_999) <= 2024)
        }
    }
    #endif
}
