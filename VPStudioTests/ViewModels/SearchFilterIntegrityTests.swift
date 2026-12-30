import Foundation
import Testing
@testable import VPStudio

@Suite("Explore filters and result counts")
@MainActor
struct SearchFilterIntegrityTests {
    @Test func wrongTypeCannotShortCircuitAnExactSpellingRecovery() async throws {
        let provider = SearchTypeFixtureCatalog(role: .alternate)
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        model.selectedType = .series
        model.search(queryText: "Night-Shift")
        try await settle(model)

        #expect(model.results.map(\.id) == ["series-night-shift"])
        #expect(model.queryDraft == "Night-Shift" && model.matchedTitleQuery == "night shift")
        #expect(await provider.recorded().map(\.query) == ["Night-Shift", "night shift"])
    }

    @Test func aWrongTypeCatalogPageCannotHideTheAlternateProviderOrLeakDuringPagination() async throws {
        let catalog = SearchTypeFixtureCatalog(role: .wrongType)
        let imdb = SearchTypeFixtureCatalog(role: .results)
        let service = CompositeMetadataProvider(omdbProvider: imdb, tmdbProvider: catalog)
        let model = SearchViewModel(metadataService: service, paginationCooldown: .zero)
        model.selectedType = .series
        model.search(queryText: "Night Shift")
        try await settle(model)
        #expect(model.results.map(\.id) == ["series-night-shift"])
        #expect(model.hasMore && model.titleCountIsPartial && model.totalResults == 64)

        model.loadMore()
        try await settle(model)
        #expect(model.results.map(\.id) == ["series-night-shift", "series-night-shift-later"])
        #expect(model.currentPage == 2 && !model.hasMore && !model.titleCountIsPartial)
        #expect(model.totalResults == 64)
        #expect(await catalog.recorded().map(\.page) == [1])
        #expect(await imdb.recorded().map(\.page) == [1, 2])
        #expect(await imdb.recorded().allSatisfy { $0.type == .series })
    }

    @Test func allTypesKeepsDifferentMediaWithTheSameName() async throws {
        let model = SearchViewModel(metadataService: SearchTypeFixtureCatalog(role: .results),
                                    paginationCooldown: .zero)
        model.search(queryText: "Night Shift")
        try await settle(model)
        #expect(model.results.map(\.type) == [.movie, .series])
    }

    @Test func partialCoverageAndPageCapDoNotLookLikeCompleteResults() {
        let model = SearchViewModel()
        model.currentPage = SearchViewModel.maxPageLimit
        model.totalPages = SearchViewModel.maxPageLimit + 1
        #expect(!model.hasMore && model.titleCountIsPartial)
        model.totalPages = model.currentPage
        #expect(!model.titleCountIsPartial)
        model.error = .network(.transport("Fixture unavailable"))
        #expect(model.titleCountIsPartial)
    }

    private func settle(_ model: SearchViewModel) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while (model.isSearching || model.isLoadingMore) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(!model.isSearching && !model.isLoadingMore && model.error == nil)
    }
}

actor SearchTypeFixtureCatalog: MetadataProvider {
    enum Role { case alternate, wrongType, results }
    struct Call: Sendable {
        let query: String
        let type: MediaType?
        let page: Int
    }

    private let role: Role
    private var calls: [Call] = []

    init(role: Role) { self.role = role }

    func recorded() -> [Call] { calls }

    func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
        calls.append(.init(query: query, type: type, page: page))
        let movie = preview("movie-night-shift", .movie, "Night Shift")
        let series = preview("series-night-shift", .series, "Night Shift")
        switch role {
        case .wrongType:
            return .init(items: [movie], page: page, totalPages: 1, totalResults: 1)
        case .alternate:
            return .init(items: query == "night shift" ? [series] : [movie], page: page, totalPages: 1, totalResults: 1)
        case .results:
            let items = page == 1 ? [movie, series] :
                [series, movie, preview("series-night-shift-later", .series, "Night Shift Stories")]
            return .init(items: items, page: page, totalPages: 2, totalResults: 64)
        }
    }

    private func preview(_ id: String, _ type: MediaType, _ title: String) -> MediaPreview {
        .init(id: id, type: type, title: title, year: 2022,
            posterPath: nil, backdropPath: nil, imdbRating: nil, tmdbId: nil)
    }

    func getDetail(id: String, type: MediaType) async throws -> MediaItem { throw TMDBError.notFound(id) }
    func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult { empty(page) }
    func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult { empty(page) }
    func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult { empty(filters.page) }
    func getGenres(type: MediaType) async throws -> [Genre] { [] }
    func getSeasons(tmdbId: Int) async throws -> [Season] { [] }
    func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] { [] }
    func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds { .init(imdbId: nil, tvdbId: nil) }
    private func empty(_ page: Int) -> MetadataSearchResult { .init(items: [], page: page, totalPages: 1, totalResults: 0) }
}
