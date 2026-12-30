import Foundation
import Testing
@testable import VPStudio

@Suite("Search titles appear before optional credits")
@MainActor
struct SearchTitleFirstDeliveryTests {
    @Test(arguments: [true, false])
    func lateCreditsOnlyFoldAProviderAliasWhenItsReleaseIsVerified(verified: Bool) async throws {
        let provider = Provider(crossCatalogIdentity: verified ? "tt14986406" : "tt2222222")
        defer { Task { await provider.releaseCredits() } }
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        model.search(queryText: "Arc Light")
        try await waitUntil { await provider.creditRequests.count == 1 }
        let initial = try #require(model.exactTitleSpotlight)
        #expect(initial.id == "movie-omdb-tt14986406" && initial.posterPath == nil)
        model.loadMore()
        try await waitUntil { model.currentPage == 2 && !model.isLoadingMore }
        let layout = SearchViewportLayout(width: 760, posterWidth: 180, spacing: 12,
                                          textSize: "standard", spotlightID: initial.id)
        let owner = UUID(), scrollTrigger = model.scrollToTopTrigger
        _ = model.attachSearchViewport(owner: owner, layout: layout)
        model.rememberSearchViewport(offset: 380, layout: layout, owner: owner, visibleID: "movie-tmdb-102")
        await provider.releaseCredits()
        try await waitUntil { model.results.last?.id == "movie-tmdb-103" }

        let retained = ["movie-omdb-tt14986406", "movie-tmdb-110", "movie-tmdb-102"]
        #expect(model.results.map(\.id) == retained + (verified ? [] : ["movie-tmdb-101"]) + ["movie-tmdb-103"])
        #expect(model.results.first?.posterPath == (verified ? "/verified-cover.jpg" : nil))
        #expect(model.exactTitleSpotlight?.id == (verified ? initial.id : nil))
        #expect(model.currentPage == 2 && model.totalPages == 2 && model.scrollToTopTrigger == scrollTrigger)
        #expect(model.searchViewportBookmark?.offset == 380)
        #expect(await provider.titleRequests.map(\.page) == [1, 2])
        #expect(await provider.externalIDRequests == [101])
    }

    @Test(arguments: [false, true])
    func heldCreditAssemblyUsesTheLatestCatalogOrRetiresOnANewQuery(replacesQuery: Bool) async throws {
        let provider = Provider(artworkFixture: true)
        let creditAssembly = CreditAssemblyGate()
        defer { Task { await provider.releaseCredits(); await creditAssembly.release() } }
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero,
            deferredCreditAssembly: { try await creditAssembly.prepare($0, $1, $2, $3) })
        model.search(queryText: "Arc Light")
        try await waitUntil { await provider.creditRequests.count == 1 }
        await provider.releaseCredits()
        try await waitUntil { await creditAssembly.calls == 1 }
        #expect(model.results.count == 2 && !model.isSearching && model.hasMore)
        if replacesQuery {
            model.search(queryText: "New Query")
            try await waitUntil { model.results.first?.id == "movie-tmdb-201" && !model.isSearching }
            await creditAssembly.release()
            try await waitUntil { await creditAssembly.delivered }
            await Task.yield()
            #expect(model.results.map(\.id) == ["movie-tmdb-201"] && model.results[0].posterPath == nil)
            #expect(model.error == nil && model.currentPage == 1)
            #expect(await provider.titleRequests.map(\.query) == ["Arc Light", "New Query"])
        } else {
            model.loadMore()
            try await waitUntil { model.currentPage == 2 && !model.isLoadingMore }
            model.results[0].posterPath = "/newer-primary.jpg"
            let scrollTrigger = model.scrollToTopTrigger
            await creditAssembly.release()
            try await waitUntil { model.results.last?.id == "movie-tmdb-103" }
            #expect(await creditAssembly.calls == 2)
            #expect(model.results.map(\.id) == ["movie-tmdb-101", "movie-tmdb-110", "movie-tmdb-102", "movie-tmdb-103"])
            #expect(model.results[0].posterPath == "/newer-primary.jpg")
            #expect(model.results[2].year == 2025 && model.results[2].posterPath == nil)
            #expect(model.currentPage == 2 && model.scrollToTopTrigger == scrollTrigger)
            #expect(await provider.titleRequests.map(\.page) == [1, 2])
        }
    }

    private actor CreditAssemblyGate {
        private var pending: CheckedContinuation<Void, Never>?
        private var released = false
        private(set) var calls = 0
        private(set) var delivered = false

        func prepare(_ credits: [MediaPreview], _ rows: [MediaPreview], _ ids: Set<MediaPreview.ID>,
                     _ aliases: [MediaPreview.ID: MediaPreview.ID]) async throws -> SearchResultMergePolicy.DeferredCreditMerge? {
            let assembled = try await SearchResultMergePolicy.preparingDeferredCredits(credits, retained: rows,
                displayedIDs: ids, verifiedAliases: aliases)
            calls += 1
            // Return the computed reply even when the optional task retires.
            if !released { await withCheckedContinuation { pending = $0 } }
            delivered = true
            return assembled
        }

        func release() { released = true; pending?.resume(); pending = nil }
    }

    @Test func titlesAndPaginationAreUsableWhileCreditsAreStillWaiting() async throws {
        let provider = Provider()
        defer { Task { await provider.releaseCredits() } }
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        model.selectedType = .movie
        model.search(queryText: "Arc Light")

        // This first assertion runs while the provider call is still held.
        try await waitUntil { await provider.creditRequests.count == 1 }
        #expect(model.results.map(\.id) == ["movie-tmdb-101"] && !model.isSearching)
        #expect(model.explorePhase == .results && model.hasMore)
        #expect(await provider.creditRequests == [.init(query: "Arc Light", page: 1, type: .movie)])
        model.loadMore()
        try await waitUntil { model.currentPage == 2 && !model.isLoadingMore }
        #expect(model.results.map(\.id) == ["movie-tmdb-101", "movie-tmdb-102"])

        let owner = UUID()
        let layout = SearchViewportLayout(width: 760, posterWidth: 180, spacing: 12, textSize: "standard", spotlightID: nil)
        _ = model.attachSearchViewport(owner: owner, layout: layout)
        model.rememberSearchViewport(offset: 380, layout: layout, owner: owner, visibleID: "movie-tmdb-102")
        let priorScrollTrigger = model.scrollToTopTrigger
        await provider.releaseCredits()
        try await waitUntil { model.results.count == 3 }

        #expect(model.results.map(\.id) == ["movie-tmdb-101", "movie-tmdb-102", "movie-tmdb-103"])
        #expect(model.results.first?.title == "Arc Light")
        #expect(model.currentPage == 2 && model.totalPages == 2 && model.totalResults == 3 && !model.hasMore)
        #expect(model.scrollToTopTrigger == priorScrollTrigger)
        #expect(model.attachSearchViewport(owner: UUID(), layout: layout) == .point(380))
        #expect(await provider.titleRequests.map(\.page) == [1, 2])
    }

    @Test func creditsDoNotClearAnExistingPageFailure() async throws {
        let provider = Provider(failSecondPage: true)
        defer { Task { await provider.releaseCredits() } }
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        model.selectedType = .movie
        model.search(queryText: "Arc Light")
        try await waitUntil { await provider.creditRequests.count == 1 }
        model.loadMore()
        try await waitUntil { model.paginationError != nil }
        await provider.releaseCredits()
        try await waitUntil { model.results.contains(where: { $0.id == "movie-tmdb-103" }) }
        #expect(model.currentPage == 1 && model.paginationError != nil)
        #expect(!model.shouldTriggerPagination(for: "movie-tmdb-103"))
    }

    @Test func delayedCreditsRestoreMissingArtworkWithoutReplacingTitleOrViewport() async throws {
        let provider = Provider(artworkFixture: true)
        defer { Task { await provider.releaseCredits() } }
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        model.selectedType = .movie
        model.search(queryText: "Arc Light")
        try await waitUntil { await provider.creditRequests.count == 1 }
        let original = try #require(model.exactTitleSpotlight)
        #expect(original.posterURL == nil)
        #expect(original.backdropPath == "/original-wide.jpg")
        let layout = SearchViewportLayout(width: 760, posterWidth: 180, spacing: 12,
                                          textSize: "standard", spotlightID: original.id)
        let owner = UUID()
        _ = model.attachSearchViewport(owner: owner, layout: layout)
        model.rememberSearchViewport(offset: 380, layout: layout, owner: owner, visibleID: "movie-tmdb-110")
        let scrollReset = model.scrollToTopTrigger
        model.loadMore()
        try await waitUntil { model.currentPage == 2 && !model.isLoadingMore }
        await provider.releaseCredits()
        try await waitUntil { model.results.last?.id == "movie-tmdb-103" }

        let exact = try #require(model.results.first)
        #expect(exact.id == original.id && exact.title == original.title && exact.year == original.year)
        #expect(exact.posterPath == "/restored-art.jpg" && exact.backdropPath == original.backdropPath)
        #expect(model.exactTitleSpotlight == exact)
        #expect(model.titleResultDestination(for: original, committedQuery: "Arc Light") == exact)
        #expect(model.titleResultDestination(for: original, committedQuery: "Old Query") == nil)
        #expect(model.results.map(\.id) == ["movie-tmdb-101", "movie-tmdb-110", "movie-tmdb-102", "movie-tmdb-103"])
        #expect(model.results[2].posterURL == nil, "Disagreement about release year must not supply artwork")
        #expect(model.currentPage == 2 && model.totalPages == 2 && model.totalResults == 4)
        #expect(model.scrollToTopTrigger == scrollReset)
        #expect(model.attachSearchViewport(owner: UUID(), layout: layout) == .point(380))
        #expect(await provider.titleRequests.map(\.page) == [1, 2])
    }

    @Test func combinedSortedResultsRestoreArtworkWithoutChangingTheSort() async throws {
        let provider = Provider(artworkFixture: true, allArtworkTitlesOnFirstPage: true)
        defer { Task { await provider.releaseCredits() } }
        let model = SearchViewModel(metadataService: provider)
        model.selectedType = .movie
        model.sortOption = .releaseDateAsc
        model.search(queryText: "Arc Light")
        try await waitUntil { await provider.creditRequests.count == 1 }
        #expect(model.results.isEmpty && model.isSearching)
        await provider.releaseCredits()
        try await waitUntil { !model.isSearching }
        #expect(model.results.map(\.id) == ["movie-tmdb-103", "movie-tmdb-101", "movie-tmdb-102", "movie-tmdb-110"])
        let exact = try #require(model.results.first(where: { $0.id == "movie-tmdb-101" }))
        #expect(exact.posterPath == "/restored-art.jpg" && exact.backdropPath == "/original-wide.jpg")
        #expect(model.results.first(where: { $0.id == "movie-tmdb-102" })?.posterURL == nil)
        #expect(await provider.titleRequests.map(\.page) == [1])
    }

    @Test func replacingTheQueryRejectsLateCreditsEvenIfTheProviderFinishesAnyway() async throws {
        let provider = Provider()
        defer { Task { await provider.releaseCredits() } }
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        model.search(queryText: "Arc Light")
        try await waitUntil { await provider.creditRequests.count == 1 }
        #expect(model.results.map(\.id) == ["movie-tmdb-101"])
        model.search(queryText: "New Query")
        try await waitUntil { model.results.map(\.id) == ["movie-tmdb-201"] && !model.isSearching }
        await provider.releaseCredits()
        try await waitUntil { await provider.didCompleteCancelledCredits }
        // Schedule another main actor turn so the obsolete continuation can
        // attempt publication instead of merely observing provider delivery.
        await Task.yield()
        #expect(model.results.map(\.id) == ["movie-tmdb-201"] && model.error == nil)
        #expect(model.submittedQuery == "New Query")
    }

    @Test func personOnlySearchDoesNotPublishAFalseEmptyState() async throws {
        let provider = Provider(noDirectTitles: true)
        defer { Task { await provider.releaseCredits() } }
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        model.selectedType = .movie
        model.search(queryText: "Arc Light")
        try await waitUntil { await provider.creditRequests.count == 1 }
        #expect(model.results.isEmpty && model.isSearching && model.explorePhase == .searching)
        await provider.releaseCredits()
        try await waitUntil { !model.isSearching }
        #expect(model.results.map(\.id) == ["movie-tmdb-103"] && model.explorePhase == .results)
    }

    @Test func explicitChronologicalSortKeepsTheFirstPageInThatOrder() async throws {
        let provider = Provider()
        defer { Task { await provider.releaseCredits() } }
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        model.selectedType = .movie
        model.sortOption = .releaseDateAsc
        model.search(queryText: "Arc Light")
        try await waitUntil { await provider.creditRequests.count == 1 }
        #expect(model.isSearching && model.results.isEmpty)
        await provider.releaseCredits()
        try await waitUntil { !model.isSearching }
        #expect(model.results.map(\.id) == ["movie-tmdb-103", "movie-tmdb-101", "movie-tmdb-102"])
    }

    @Test(arguments: [false, true])
    func creditsRespectTheExactYearEvenWhenTitleSearchHasAType(explicitSort: Bool) async throws {
        let provider = Provider(addSameYearCredit: true)
        defer { Task { await provider.releaseCredits() } }
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        model.selectedType = .movie
        model.yearFilter = 2024
        if explicitSort { model.sortOption = .releaseDateAsc }
        model.search(queryText: "Arc Light")
        try await waitUntil { await provider.creditRequests.count == 1 }
        await provider.releaseCredits()
        try await waitUntil { model.results.contains(where: { $0.id == "movie-tmdb-104" }) && !model.isSearching }
        #expect(model.results.map(\.id) == ["movie-tmdb-101", "movie-tmdb-104"])
        #expect(model.results.allSatisfy { $0.type == .movie && $0.year == 2024 })
    }

    private func waitUntil(_ predicate: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < deadline {
            if await predicate() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(await predicate())
    }

    private actor Provider: MetadataProvider {
        struct Request: Equatable, Sendable {
            let query: String
            let page: Int
            let type: MediaType?
        }

        private let noDirectTitles: Bool
        private let failSecondPage: Bool
        private let addSameYearCredit: Bool
        private let artworkFixture: Bool
        private let allArtworkTitlesOnFirstPage: Bool
        private let crossCatalogIdentity: String?
        private(set) var titleRequests: [Request] = []
        private(set) var creditRequests: [Request] = []
        private(set) var externalIDRequests: [Int] = []
        private(set) var didCompleteCancelledCredits = false
        private var releaseRequested = false
        private var gate: CheckedContinuation<Void, Never>?

        init(noDirectTitles: Bool = false, failSecondPage: Bool = false, addSameYearCredit: Bool = false,
             artworkFixture: Bool = false, allArtworkTitlesOnFirstPage: Bool = false, crossCatalogIdentity: String? = nil) {
            self.noDirectTitles = noDirectTitles
            self.failSecondPage = failSecondPage
            self.addSameYearCredit = addSameYearCredit
            self.artworkFixture = artworkFixture
            self.allArtworkTitlesOnFirstPage = allArtworkTitlesOnFirstPage
            self.crossCatalogIdentity = crossCatalogIdentity
        }

        nonisolated var supportsPersonCreditSearch: Bool { true }

        func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
            titleRequests.append(.init(query: query, page: page, type: type))
            if query == "New Query" {
                return .init(items: [row(201, "New Query", 2026)], page: 1, totalPages: 1, totalResults: 1)
            }
            if noDirectTitles { return empty(page) }
            if failSecondPage && page == 2 { throw URLError(.networkConnectionLost) }
            if crossCatalogIdentity != nil {
                let exact = MediaPreview(id: "movie-omdb-tt14986406", type: .movie, title: "Arc Light", year: 2024)
                return .init(items: page == 1 ? [exact, row(110, "Another Light", 2026)] : [row(102, "Arc Light II", 2025)],
                    page: page, totalPages: 2, totalResults: 3)
            }
            if artworkFixture {
                var exact = row(101, "Arc Light", 2024)
                exact.backdropPath = "/original-wide.jpg"
                let followUp = row(102, "Arc Light II", 2025)
                var firstPage = [exact, row(110, "Another Light", 2026)]
                if allArtworkTitlesOnFirstPage { firstPage.append(followUp) }
                return .init(items: page == 1 ? firstPage : [followUp], page: page,
                             totalPages: allArtworkTitlesOnFirstPage ? 1 : 2, totalResults: 3)
            }
            let item = page == 1 ? row(101, "Arc Light", 2024) : row(102, "Arc Light II", 2025)
            return .init(items: [item], page: page, totalPages: 2, totalResults: 2)
        }

        func searchPersonCredits(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
            creditRequests.append(.init(query: query, page: page, type: type))
            guard query == "Arc Light" else { return empty(page) }
            if !releaseRequested { await withCheckedContinuation { gate = $0 } }
            // Simulate a provider that delivers a response despite cancellation.
            didCompleteCancelledCredits = Task.isCancelled
            if crossCatalogIdentity != nil {
                var duplicate = row(101, "Arc Light", 2024)
                duplicate.posterPath = "/verified-cover.jpg"
                return .init(items: [duplicate, row(103, "From the Filmography", 1995)], page: 1,
                    totalPages: 1, totalResults: 2)
            }
            if artworkFixture {
                var exact = row(101, "Other display name", 2024)
                exact.posterPath = "/restored-art.jpg"
                exact.backdropPath = "/alternate-wide.jpg"
                var conflict = row(102, "Arc Light II", 1990)
                conflict.posterPath = "/unrelated-art.jpg"
                return .init(items: [exact, conflict, row(103, "From the Filmography", 1995)],
                             page: 1, totalPages: 1, totalResults: 3)
            }
            var rows = noDirectTitles ? [row(103, "From the Filmography", 1995)] : [
                row(101, "Duplicate Artwork", 1900), row(102, "Arc Light II", 2025), row(103, "From the Filmography", 1995),
                .init(id: "series-tmdb-110", type: .series, title: "Wrong Type", year: 2001, posterPath: nil,
                    imdbRating: nil, tmdbId: 110)
            ]
            if addSameYearCredit { rows.append(row(104, "Same Year Credit", 2024)) }
            return .init(items: rows, page: 1, totalPages: noDirectTitles ? 1 : 50, totalResults: noDirectTitles ? 1 : 500)
        }

        func releaseCredits() {
            releaseRequested = true
            gate?.resume()
            gate = nil
        }

        func getDetail(id: String, type: MediaType) async throws -> MediaItem { throw URLError(.resourceUnavailable) }
        func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult { empty(page) }
        func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult { empty(page) }
        func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult { empty(filters.page) }
        func getGenres(type: MediaType) async throws -> [Genre] { [] }
        func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds {
            externalIDRequests.append(tmdbId)
            return .init(imdbId: tmdbId == 101 && type == .movie ? crossCatalogIdentity : nil, tvdbId: nil, id: tmdbId)
        }

        private func empty(_ page: Int) -> MetadataSearchResult {
            .init(items: [], page: page, totalPages: 1, totalResults: 0)
        }

        private func row(_ id: Int, _ title: String, _ year: Int) -> MediaPreview {
            .init(id: "movie-tmdb-\(id)", type: .movie, title: title, year: year, posterPath: nil, imdbRating: nil, tmdbId: id)
        }
    }
}
