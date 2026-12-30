import Foundation
import Testing
#if os(visionOS)
import SwiftUI
import UIKit
#endif
@testable import VPStudio

@Suite("Compare exact Search releases")
@MainActor
struct SearchTitleComparisonTests {
    private static let original = MediaPreview(id: "series-tmdb-7321", type: .series, title: "Harbor Lights", year: 2013)
    private static let remake = MediaPreview(id: "series-tmdb-7322", type: .series, title: "Harbor Lights", year: 2020)
    private static let film = MediaPreview(id: "movie-tmdb-7323", type: .movie, title: "Harbor Lights", year: 2020)
    private static let decoy = MediaPreview(id: "series-tmdb-7324", type: .series, title: "Harbor Lights: The Making Of", year: 2020)
    private static let revival = MediaPreview(id: "series-tmdb-7325", type: .series, title: "Harbor Lights", year: 2025)

    @Test func promotedReleasesDoNotRepeatInPostersOrLoseAnotherEdition() async throws {
        let catalog = Catalog(pages: [[Self.film, Self.original, Self.decoy], [Self.remake, Self.original]])
        let model = SearchViewModel(metadataService: catalog, paginationCooldown: .zero)
        model.search(queryText: "Harbor Lights")
        try await finish { model.isSearching }
        model.loadMore()
        try await finish { model.isLoadingMore }
        let full = model.results
        for expanded in [false, true, false] {
            let matches = model.comparableExactTitles
            let ids = Set(matches.prefix(expanded ? matches.count : 2).map(\.id))
            let layout = SearchTitleComparisonLayout(titles: matches, isExpanded: expanded)
            let grid = model.searchGridRows(excluding: nil, comparedIDs: layout.visibleIDs)
            #expect(grid.map(\.id) == full.map(\.id).filter { !ids.contains($0) })
            #expect(grid.count + ids.count == full.count)
            #expect(grid.contains(Self.decoy))
            #expect(grid.contains(Self.remake) == !expanded)
        }
        #expect(model.results == full && model.currentPage == 2)
        #expect(await catalog.recorded().map(\.page) == [1, 2])
    }

    @Test func anExpandedComparisonStillLoadsTheNextPageFromTheFinalPoster() async throws {
        let query = "Harbor Lights"
        let more = (1...7).map { i in
            MediaPreview(id: "movie-tmdb-44\(i)", type: .movie, title: query, year: 1980 + i)
        }
        let end = MediaPreview(id: "series-tmdb-887", type: .series, title: "Harbor Lights: Behind the Scenes")
        let catalog = Catalog(pages: [[Self.original, Self.film, Self.decoy], more, [end]])
        let model = SearchViewModel(metadataService: catalog, paginationCooldown: .zero)
        model.search(queryText: query)
        try await finish { model.isSearching }
        model.loadMore()
        try await finish { model.isLoadingMore }
        try #require(model.results.suffix(5).allSatisfy { $0.title == query })
        model.setTitleComparisonExpanded(true, query: query, generation: model.searchGeneration)
        let comparison = SearchTitleComparisonLayout(titles: model.comparableExactTitles,
            isExpanded: model.isTitleComparisonExpanded)
        let layout = SearchViewportLayout(width: 960, posterWidth: 160, spacing: 12, textSize: "large",
            spotlightID: nil, gridOrigin: 624, comparedIDs: comparison.visibleIDs)
        let owner = UUID()
        _ = model.attachSearchViewport(owner: owner, layout: layout)
        let posters = model.searchGridRows(excluding: nil, comparedIDs: layout.comparedIDs)
        try #require(posters.map(\.id) == [Self.decoy.id])
        model.searchViewportVisibilityChanged(more.map(\.id), owner: owner)
        #expect(!model.isLoadingMore && model.currentPage == 2)
        model.searchViewportVisibilityChanged([Self.decoy.id], owner: owner, isUserScrolling: true)
        try await finish { model.isLoadingMore }
        #expect(model.currentPage == 3 && !model.hasMore)
        #expect(model.searchGridRows(excluding: nil, comparedIDs: layout.comparedIDs).map(\.id) == [Self.decoy.id, end.id])
        #expect(await catalog.recorded().map(\.page) == [1, 2, 3])
    }

    @Test func returningToTheThirdReleasePreservesItsEpisodeAndReadingPosition() async throws {
        let query = "Harbor Lights S2E4"
        let catalog = Catalog(pages: [[Self.original, Self.remake], [Self.revival, Self.decoy]])
        let model = SearchViewModel(metadataService: catalog, paginationCooldown: .zero)
        let app = AppState(testHooks: .init())
        app.selectedTab = .search
        model.search(queryText: query)
        try await finish { model.isSearching }
        model.loadMore()
        try await finish { model.isLoadingMore }
        let generation = model.searchGeneration
        #expect(model.comparableExactTitles.count == 3)
        model.setTitleComparisonExpanded(true, query: query, generation: generation)
        let layout = SearchViewportLayout(width: 420, posterWidth: 140, spacing: 12, textSize: "large",
                                          spotlightID: nil, gridOrigin: 442)
        let owner = UUID()
        _ = model.attachSearchViewport(owner: owner, layout: layout, allowsAutomaticPaging: false)
        model.rememberSearchViewport(offset: 162, layout: layout, owner: owner, visibleID: nil)
        let guide = try #require(model.episodeGuideDestination(for: Self.revival, committedQuery: query,
            generation: generation, entry: .resultCard))
        app.openSearchDetail(guide, initialAction: .browseEpisodes)
        model.rememberOpenedMatch(guide)
        model.detachSearchViewport(owner: owner)
        model.cancelInFlightWork()
        let stale = app.retainedBrowserDestination(.search, \.searchDetailSelection)
        app.selectedTab = .downloads
        stale.wrappedValue = nil
        app.selectedTab = .search
        #expect(app.searchDetailSelection?.id == Self.revival.id)
        #expect(app.searchDetailSelection?.seasonNumber == 2 && app.searchDetailSelection?.episodeNumber == 4)
        #expect(app.searchDetailPlaybackRequest == nil && app.activePlayerSession == nil)
        let current = app.retainedBrowserDestination(.search, \.searchDetailSelection)
        current.wrappedValue = nil
        model.restoreAfterNavigation(configuration: .init())
        #expect(model.isTitleComparisonExpanded && model.lastOpenedMatchID == Self.revival.id)
        let target = model.attachSearchViewport(owner: UUID(), layout: layout, allowsAutomaticPaging: false)
        #expect(target == .point(162))
        #expect(model.currentPage == 2 && model.searchGeneration == generation)
        #expect(await catalog.recorded().map(\.page) == [1, 2])

        model.queryDraft = "Harbor Lights S2E5"
        model.setTitleComparisonExpanded(false, query: query, generation: generation)
        model.rememberOpenedMatch(Self.original)
        #expect(model.isTitleComparisonExpanded && model.lastOpenedMatchID == Self.revival.id)
        model.search(queryText: "Harbor Lights S2E5")
        try await finish { model.isSearching }
        model.setTitleComparisonExpanded(true, query: query, generation: generation)
        #expect(!model.isTitleComparisonExpanded && model.lastOpenedMatchID == nil)
    }

    @Test func laterExactReleaseComparesWithoutReloadingOrInventingAnEpisode() async throws {
        let query = "Harbor Lights S2E4"
        let provider = Catalog(pages: [[Self.original, Self.decoy], [Self.remake, Self.original, Self.film]])
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        model.search(queryText: query)
        try await finish { model.isSearching }
        let generation = model.searchGeneration
        #expect(model.displayedTitleSpotlight == Self.original)
        #expect(model.comparableExactTitles.isEmpty)

        model.loadMore()
        try await finish { model.isLoadingMore }
        #expect(model.displayedTitleSpotlight == nil)
        #expect(model.comparableExactTitles == [Self.original, Self.remake])
        #expect(model.results == [Self.original, Self.decoy, Self.remake])
        #expect(model.currentPage == 2 && model.searchGeneration == generation && model.queryDraft == query)
        for release in [Self.original, Self.remake] {
            #expect(model.canOpenComparedTitle(release, query: query, generation: generation))
            let guide = try #require(model.episodeGuideDestination(for: release, committedQuery: query,
                generation: generation, entry: .resultCard))
            #expect(guide.id == release.id && guide.seasonNumber == 2 && guide.episodeNumber == 4)
            #expect(guide.episodeId == nil)
        }
        #expect(!model.canOpenComparedTitle(Self.decoy, query: query, generation: generation))
        #expect(!model.canOpenComparedTitle(Self.film, query: query, generation: generation))
        let calls = await provider.recorded()
        #expect(calls == [.init(query: "Harbor Lights", type: .series, page: 1),
                          .init(query: "Harbor Lights", type: .series, page: 2)])

        model.queryDraft = "Harbor Lights S3E1"
        #expect(!model.canOpenComparedTitle(Self.original, query: query, generation: generation))
        model.search(queryText: "Harbor Lights (2020) S2E4")
        try await finish { model.isSearching }
        #expect(model.comparableExactTitles.isEmpty)
        #expect(!model.canOpenComparedTitle(Self.remake, query: query, generation: generation))
    }

    @Test func comparisonKeepsMovieAndSeriesIdentitiesAndTheGridCursor() async throws {
        let query = "Harbor Lights"
        let provider = Catalog(pages: [[Self.decoy, Self.film, Self.original], [Self.remake]])
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        model.search(queryText: query)
        try await finish { model.isSearching }
        let generation = model.searchGeneration
        let collapsed = SearchViewportLayout(width: 900, posterWidth: 170, spacing: 12, textSize: "large",
            spotlightID: nil, gridOrigin: 60)
        let owner = UUID()
        _ = model.attachSearchViewport(owner: owner, layout: collapsed, allowsAutomaticPaging: false)
        model.rememberSearchViewport(offset: 250, layout: collapsed, owner: owner, visibleID: Self.film.id)

        #expect(model.comparableExactTitles == [Self.film, Self.original])
        #expect(model.canOpenComparedTitle(Self.film, query: query, generation: generation))
        #expect(model.titleResultDestination(for: Self.film, committedQuery: query)?.type == .movie)
        #expect(model.titleResultDestination(for: Self.original, committedQuery: query)?.type == .series)
        let unchanged = await provider.recorded()
        #expect(unchanged.count == 1 && model.currentPage == 1)

        var expanded = collapsed
        expanded.gridOrigin = 220
        let target = model.attachSearchViewport(owner: UUID(), layout: expanded, allowsAutomaticPaging: false)
        #expect(target == .point(410))
        model.loadMore()
        try await finish { model.isLoadingMore }
        #expect(model.comparableExactTitles == [Self.film, Self.original, Self.remake])
        #expect(model.currentPage == 2 && model.results.count == 4)
    }

    @Test func comparedSeasonKeepsTheExactReleaseUnderAnExplicitSort() async throws {
        let query = "Harbor Lights · Season 2"
        let provider = Catalog(pages: [[Self.original, Self.film, Self.remake]])
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        model.applySortOption(.releaseDateDesc)
        model.search(queryText: query)
        try await finish { model.isSearching }
        let generation = model.searchGeneration
        #expect(Set(model.comparableExactTitles.map(\.id)) == [Self.original.id, Self.remake.id])
        #expect(model.results == [Self.remake, Self.original])
        for release in [Self.original, Self.remake] {
            #expect(model.canOpenComparedTitle(release, query: query, generation: generation))
            let guide = try #require(model.seasonGuideDestination(for: release, committedQuery: query, generation: generation))
            #expect(guide.id == release.id && guide.seasonNumber == 2 && guide.requestsExactGuideSeason)
            #expect(guide.episodeId == nil && guide.episodeNumber == nil)
        }
        model.queryDraft = "Harbor Lights · Season 3"
        #expect(!model.canOpenComparedTitle(Self.remake, query: query, generation: generation))
    }

    #if os(visionOS)
    @Test func comparisonShowsTwoChoicesImmediatelyAndExpandsWithoutAnActivation() throws {
        var selections = 0
        let original = try renderedCover(for: Self.original, color: .systemTeal)
        let film = try renderedCover(for: Self.film, color: .systemIndigo)
        for (size, width, name) in [(DynamicTypeSize.large, CGFloat(690), "standard"),
                                     (.accessibility5, 352, "largest")] {
            var heights: [CGFloat] = []
            for (expanded, state) in [(false, "collapsed"), (true, "open")] {
                let query = name == "largest" ? "Harbor Lights · Season 2" : "Harbor Lights"
                let view = SearchTitleComparison(titles: [original, name == "largest" ? Self.remake : film, Self.revival],
                    query: query, isExpanded: .constant(expanded), artworkRequestsEnabled: false,
                    lastOpenedID: Self.revival.id) { _ in selections += 1 }
                    .frame(width: width)
                    .padding(12)
                    .background(VPColor.abyss)
                    .environment(\.dynamicTypeSize, size)
                    .environment(\.colorScheme, .dark)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                let image = try #require(renderer.uiImage)
                #expect(image.size.width == width + 24)
                heights.append(image.size.height)
                if let directory = ProcessInfo.processInfo.environment["VPSTUDIO_TITLE_COMPARE_RENDER_OUTPUT"] {
                    try #require(image.pngData()).write(to: URL(fileURLWithPath: directory)
                        .appendingPathComponent("\(name)-\(state).png"))
                }
            }
            #expect(heights[0] > 150)
            #expect(heights[1] > heights[0] + 90)
        }
        #expect(selections == 0)
    }

    private func renderedCover(for release: MediaPreview, color: UIColor) throws -> MediaPreview {
        var item = release
        item.posterPath = "https://image.tmdb.org/t/p/w342/qa-comparison-\(release.id).jpg"
        let url = try #require(item.posterURL)
        let artwork = UIGraphicsImageRenderer(size: CGSize(width: 84, height: 126)).image { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 84, height: 126))
            UIColor.white.withAlphaComponent(0.5).setFill()
            context.fill(CGRect(x: 8, y: 93, width: 68, height: 3))
            context.fill(CGRect(x: 8, y: 102, width: 42, height: 2))
        }
        SecureArtworkMemoryCache.shared.store(try #require(artwork.cgImage), for: url, maximumPixelSize: 144)
        return item
    }
    #endif

    private func finish(_ isRunning: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        while isRunning(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(!isRunning())
    }

    private actor Catalog: MetadataProvider {
        struct Call: Equatable, Sendable {
            let query: String
            let type: MediaType?
            let page: Int
        }

        private let pages: [[MediaPreview]]
        private var calls: [Call] = []
        init(pages: [[MediaPreview]]) { self.pages = pages }
        func recorded() -> [Call] { calls }

        func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
            try await search(query: query, type: type, page: page, year: nil, language: nil)
        }
        func search(query: String, type: MediaType?, page: Int, year: Int?, language: String?) async throws -> MetadataSearchResult {
            calls.append(.init(query: query, type: type, page: page))
            let rows = pages.indices.contains(page - 1) && query == "Harbor Lights" ? pages[page - 1] : []
            return .init(items: rows.filter { (type == nil || $0.type == type) && (year == nil || $0.year == year) },
                page: page, totalPages: pages.count, totalResults: pages.reduce(0) { $0 + $1.count })
        }
        func getDetail(id: String, type: MediaType) async throws -> MediaItem { throw TMDBError.notFound(id) }
        func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult { empty(page) }
        func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult { empty(page) }
        func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult { empty(filters.page) }
        func getRecommendations(tmdbId: Int, type: MediaType, page: Int) async throws -> MetadataSearchResult { empty(page) }
        func getGenres(type: MediaType) async throws -> [Genre] { [] }
        func getSeasons(tmdbId: Int) async throws -> [Season] { [] }
        func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] { [] }
        func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds { .init(imdbId: nil, tvdbId: nil) }

        private func empty(_ page: Int) -> MetadataSearchResult {
            .init(items: [], page: page, totalPages: 1, totalResults: 0)
        }
    }
}
