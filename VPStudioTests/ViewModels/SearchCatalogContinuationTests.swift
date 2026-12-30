import Foundation
import Testing
@testable import VPStudio

@Suite("Search catalog continuation")
@MainActor
struct SearchCatalogContinuationTests {
    @Test func imdbFirstPageKeepsItsNextPageAndRetryDespiteACatalogDecoy() async throws {
        let fixture = Fixture(.imdbFirst)
        defer { fixture.close() }
        let model = fixture.model()
        model.search(queryText: "Moonlight")
        try await waitUntil { !model.isSearching }
        let firstIDs = model.results.map(\.id)
        #expect(firstIDs.count == 10 && firstIDs.first == "series-omdb-tt2000001")
        #expect(model.currentPage == 1 && model.totalPages == 3)
        let scrollReset = model.scrollToTopTrigger
        model.cancelInFlightWork()
        model.restoreAfterNavigation(configuration: .init(omdbApiKey: "offline-omdb-test", tmdbApiKey: "offline-tmdb-test"))

        let tail = try #require(firstIDs.last)
        #expect(model.shouldTriggerPagination(for: tail))
        model.loadMore()
        try await waitUntil { !model.isLoadingMore }
        #expect(model.paginationError != nil)
        #expect(model.paginationError?.errorDescription == model.error?.errorDescription)
        #expect(model.currentPage == 1 && model.results.map(\.id) == firstIDs)
        #expect(model.explorePhase == .results)
        for id in firstIDs.suffix(SearchViewModel.paginationTriggerThreshold) {
            if model.shouldTriggerPagination(for: id) { model.loadMore() }
        }
        #expect(!model.isLoadingMore)
        #expect(fixture.calls.titleRequests(.omdb).map(\.page) == [1, 2])

        model.retry()
        try await waitUntil { !model.isLoadingMore }
        #expect(model.error == nil && model.paginationError == nil)
        #expect(model.currentPage == 2 && model.results.count == 20)
        #expect(model.results.last?.id == "series-omdb-tt2000020")
        #expect(model.results.prefix(firstIDs.count).map(\.id) == firstIDs)
        model.loadMore()
        try await waitUntil { !model.isLoadingMore }
        #expect(model.currentPage == 3 && !model.hasMore)
        #expect(Set(model.results.map(\.id)).count == 21)
        #expect(model.scrollToTopTrigger == scrollReset && model.queryDraft == "Moonlight")
        #expect(fixture.calls.titleRequests(.tmdb).map(\.page) == [1])
        #expect(fixture.calls.titleRequests(.omdb).map(\.page) == [1, 2, 2, 3])
        #expect(fixture.calls.titleRequests(.omdb).allSatisfy { $0.year == "2022" && $0.kind == "series" })
    }

    @Test func aFreshQueryClearsTheFailedPageAndCanAutomaticallyPaginateAgain() async throws {
        let fixture = Fixture(.imdbFirst)
        defer { fixture.close() }
        let model = fixture.model()
        model.search(queryText: "Moonlight")
        try await waitUntil { !model.isSearching }
        model.loadMore()
        try await waitUntil { !model.isLoadingMore }
        #expect(model.paginationError != nil)

        model.search(queryText: "Solaris")
        #expect(model.paginationError == nil)
        try await waitUntil { !model.isSearching }
        let tail = try #require(model.results.last?.id)
        #expect(model.currentPage == 1 && model.queryDraft == "Solaris")
        #expect(model.shouldTriggerPagination(for: tail))
        #expect(fixture.calls.titleRequests(.omdb).map(\.page) == [1, 2, 1])
        #expect(fixture.calls.titleRequests(.omdb).last?.query == "Solaris")
    }

    @Test func emptyContinuingCatalogPageDoesNotSwitchToImdb() async throws {
        let fixture = Fixture(.catalogGap)
        defer { fixture.close() }
        let model = fixture.model()
        model.search(queryText: "Moonlight")
        try await waitUntil { !model.isSearching }
        #expect(model.results.map(\.id) == ["series-tmdb-101"])

        model.loadMore()
        try await waitUntil { !model.isLoadingMore }
        #expect(model.currentPage == 3 && !model.hasMore)
        #expect(model.results.map(\.id) == ["series-tmdb-101", "series-tmdb-103"])
        #expect(fixture.calls.titleRequests(.tmdb).map(\.page) == [1, 2, 3])
        #expect(fixture.calls.titleRequests(.omdb).isEmpty)
    }

    @Test func anExhaustedMainCatalogDoesNotHideTheNextImdbPage() async throws {
        let fixture = Fixture(.mixedImdbContinuation)
        defer { fixture.close() }
        let model = fixture.model()
        let query = "Moonlight (2022)"
        model.search(queryText: query)
        try await waitUntil { !model.isSearching }
        let firstIDs = model.results.map(\.id)
        #expect(firstIDs.count == 11 && firstIDs.first == "series-tmdb-101")
        try #require(model.currentPage == 1 && model.totalPages == 3 && model.hasMore)
        #expect(model.titleCountIsPartial && model.totalResults == 21)

        let reset = model.scrollToTopTrigger
        model.cancelInFlightWork()
        model.restoreAfterNavigation(configuration: .init(omdbApiKey: "offline-omdb-test", tmdbApiKey: "offline-tmdb-test"))
        let tail = try #require(firstIDs.last)
        #expect(model.shouldTriggerPagination(for: tail))
        model.loadMore()
        try await waitUntil { !model.isLoadingMore }
        #expect(model.currentPage == 1 && model.results.map(\.id) == firstIDs)
        #expect(model.paginationError != nil && model.explorePhase == .results)

        model.retry()
        try await waitUntil { !model.isLoadingMore }
        #expect(model.currentPage == 2 && model.paginationError == nil)
        let exact = try #require(model.results.first(where: { $0.title == "Moonlight" }))
        #expect(exact.id == "series-omdb-tt2000011")
        #expect(model.results.prefix(firstIDs.count).map(\.id) == firstIDs)
        #expect(model.exactTitleSpotlight == nil) // Don't shift the viewport with a late banner.

        model.loadMore()
        try await waitUntil { !model.isLoadingMore }
        #expect(model.currentPage == 3 && !model.hasMore && !model.titleCountIsPartial)
        #expect(Set(model.results.map(\.id)).count == 22)
        #expect(model.scrollToTopTrigger == reset && model.queryDraft == query)
        #expect(fixture.calls.titleRequests(.tmdb).map(\.page) == [1])
        let requests = fixture.calls.titleRequests(.omdb)
        #expect(requests.map(\.page) == [1, 2, 2, 3])
        #expect(requests.allSatisfy { $0.query == "Moonlight" && $0.year == "2022" && $0.kind == "series" })
    }

    @Test func mixedResultsReachBothCatalogsWithoutSkippingPagesOrRetryingTheOtherCatalog() async throws {
        let fixture = Fixture(.mixedCatalogContinuation)
        defer { fixture.close() }
        let model = fixture.model()
        model.search(queryText: "Moonlight (2022)")
        try await waitUntil { !model.isSearching }
        let firstIDs = model.results.map(\.id)
        #expect(firstIDs.count == 11 && model.currentPage == 1 && model.hasMore)
        #expect(fixture.calls.titleRequests(.tmdb).map(\.page) == [1])
        #expect(fixture.calls.titleRequests(.omdb).map(\.page) == [1])
        model.loadMore()
        try await waitUntil { !model.isLoadingMore }
        #expect(model.results.map(\.id) == firstIDs + ["series-tmdb-102"])
        try #require(model.currentPage == 2 && model.totalPages == 5 && model.hasMore)
        #expect(fixture.calls.titleRequests(.tmdb).map(\.page) == [1, 2])
        #expect(fixture.calls.titleRequests(.omdb).map(\.page) == [1])

        let reset = model.scrollToTopTrigger
        let layout = SearchViewportLayout(width: 1_080, posterWidth: 170, spacing: 16,
                                          textSize: "large", spotlightID: nil)
        let owner = UUID()
        _ = model.attachSearchViewport(owner: owner, layout: layout)
        model.rememberSearchViewport(offset: 186, layout: layout, owner: owner, visibleID: firstIDs[4])
        model.detachSearchViewport(owner: owner)
        model.cancelInFlightWork()
        model.restoreAfterNavigation(configuration: .init(omdbApiKey: "offline-omdb-test", tmdbApiKey: "offline-tmdb-test"))
        #expect(model.attachSearchViewport(owner: UUID(), layout: layout) == .point(186))

        model.loadMore()
        try await waitUntil { !model.isLoadingMore }
        #expect(model.paginationError != nil && model.currentPage == 2 && model.results.count == 12)
        model.retry()
        try await waitUntil { !model.isLoadingMore }
        #expect(model.error == nil && model.currentPage == 3)
        #expect(model.results.first(where: { $0.title == "Moonlight" })?.id == "series-omdb-tt2000011")
        #expect(model.exactTitleSpotlight == nil)
        #expect(fixture.calls.titleRequests(.tmdb).map(\.page) == [1, 2])
        #expect(fixture.calls.titleRequests(.omdb).map(\.page) == [1, 2, 2])

        model.loadMore()
        try await waitUntil { !model.isLoadingMore }
        #expect(model.results.last?.id == "series-tmdb-103")
        #expect(model.currentPage == 4 && model.hasMore)
        model.loadMore()
        try await waitUntil { !model.isLoadingMore }
        #expect(model.results.last?.id == "series-omdb-tt2000021")
        #expect(model.currentPage == 5 && !model.hasMore && !model.titleCountIsPartial)
        #expect(model.results.prefix(firstIDs.count).map(\.id) == firstIDs)
        #expect(Set(model.results.map(\.id)).count == 24 && model.results.count == 24)
        #expect(model.scrollToTopTrigger == reset && model.queryDraft == "Moonlight (2022)")
        #expect(fixture.calls.titleRequests(.tmdb).map(\.page) == [1, 2, 3])
        #expect(fixture.calls.titleRequests(.omdb).map(\.page) == [1, 2, 2, 3])
    }

    @Test func anIdenticalMixedFirstPageRetryKeepsTheConsumedProviderCursor() async throws {
        let fixture = Fixture(.mixedCatalogContinuation)
        defer { fixture.close() }
        let model = fixture.model()
        model.search(queryText: "Moonlight (2022)")
        try await waitUntil { !model.isSearching }
        model.loadMore()
        try await waitUntil { !model.isLoadingMore }
        let displayed = model.results
        let reset = model.scrollToTopTrigger
        model.retry()
        try await waitUntil { !model.isSearching }
        try #require(model.currentPage == 2)
        #expect(model.results == displayed && model.scrollToTopTrigger == reset)
        #expect(fixture.calls.titleRequests(.tmdb).map(\.page) == [1, 2, 1])
        // OMDb serves its validated first page from its response cache.
        #expect(fixture.calls.titleRequests(.omdb).map(\.page) == [1])
        model.loadMore()
        try await waitUntil { !model.isLoadingMore }
        #expect(model.paginationError != nil && model.currentPage == 2)
        model.retry()
        try await waitUntil { !model.isLoadingMore }
        #expect(model.paginationError == nil && model.currentPage == 3)
        #expect(model.results.first(where: { $0.title == "Moonlight" })?.id == "series-omdb-tt2000011")
        #expect(fixture.calls.titleRequests(.tmdb).map(\.page) == [1, 2, 1])
        #expect(fixture.calls.titleRequests(.omdb).map(\.page) == [1, 2, 2])
    }

    @Test func laterVerifiedAliasesKeepTheFirstCardAndSkipADuplicateOnlyPage() async throws {
        let fixture = Fixture(.mixedLaterAliases)
        defer { fixture.close() }
        let model = fixture.model()
        model.search(queryText: "Moonlight (2022)")
        try await waitUntil { !model.isSearching }
        let firstIDs = model.results.map(\.id)
        let reset = model.scrollToTopTrigger
        try #require(firstIDs.count == 12 && model.currentPage == 1 && model.hasMore)
        #expect(fixture.calls.titleAliasPaths().isEmpty)
        let retainedIMDb = try #require(model.results.first { $0.id == "series-omdb-tt2000001" })
        let retainedCatalog = try #require(model.results.first { $0.id == "series-tmdb-101" })
        #expect(retainedIMDb.posterURL == nil && retainedIMDb.backdropURL == nil)
        #expect(retainedCatalog.posterURL == nil && retainedCatalog.backdropURL?.lastPathComponent == "original-wide.jpg")

        // TMDb page two is a different ID for a retained OMDb card. It
        // must not count as a visible result and stop bounded lookahead.
        model.loadMore()
        try await waitUntil { !model.isLoadingMore }
        #expect(model.currentPage == 3 && model.hasMore && model.error == nil)
        #expect(fixture.calls.titleRequests(.tmdb).map(\.page) == [1, 2])
        #expect(fixture.calls.titleRequests(.omdb).map(\.page) == [1, 2])
        #expect(Set(fixture.calls.titleAliasPaths()) == [
            "/3/tv/102/external_ids", "/3/tv/101/external_ids", "/3/tv/111/external_ids"
        ])
        #expect(fixture.calls.titleAliasPaths().count == 3)
        let ids = model.results.map(\.id)
        #expect(Array(ids.prefix(firstIDs.count)) == firstIDs)
        #expect(!ids.contains("series-tmdb-102") && !ids.contains("series-omdb-tt2000011"))
        #expect(ids.contains("series-omdb-tt2000012") && ids.contains("series-tmdb-111"))
        #expect(model.results.first(where: { $0.title == "Moonlight" })?.id == "series-omdb-tt2000013")
        #expect(ids.count == 21 && model.exactTitleSpotlight == nil && model.scrollToTopTrigger == reset)
        var expectedIMDb = retainedIMDb
        expectedIMDb.posterPath = "/alternate-tmdb.jpg"
        expectedIMDb.backdropPath = "/alternate-wide.jpg"
        var expectedCatalog = retainedCatalog
        expectedCatalog.posterPath = "https://m.media-amazon.com/images/M/alternate-omdb.jpg"
        #expect(model.results.first { $0.id == retainedIMDb.id } == expectedIMDb)
        #expect(model.titleResultDestination(for: retainedCatalog, committedQuery: "Moonlight (2022)") == expectedCatalog)
        #expect(model.results.first { $0.id == "series-tmdb-111" }?.posterURL == nil)
        #expect(fixture.calls.detailIDs().isEmpty)
    }

    @Test(arguments: [SparsePage.catalog, .imdb, .both, .catalogWithExhaustedImdb])
    func aFilteredFirstPageDoesNotDiscardItsCatalogCursor(_ sparse: SparsePage) async throws {
        let fixture = Fixture(.sparseFirstPage(sparse))
        defer { fixture.close() }
        let model = fixture.model()
        let query = "Moonlight (2022) S02E04"
        model.search(queryText: query)
        try await waitUntil { !model.isSearching }
        let beforeScroll = sparse == .both ? [] : model.results.map(\.id)
        let reset = model.scrollToTopTrigger

        // When both page-one result sets are filtered out, the bounded
        // initial lookahead should reach the exact title without a gesture.
        if sparse == .both {
            #expect(model.results.map(\.id) == ["series-omdb-tt2000011"])
            #expect(model.currentPage == 3)
        } else {
            let visibleBeforeScroll = sparse == .imdb ? "series-tmdb-101" : "series-omdb-tt2000001"
            #expect(beforeScroll == [visibleBeforeScroll])
            #expect(model.currentPage == 1 && model.hasMore && model.titleCountIsPartial)
            #expect(fixture.calls.titleRequests(.tmdb).map(\.page) == [1])
            #expect(fixture.calls.titleRequests(.omdb).map(\.page) == [1])
        }

        for _ in 0..<2 where model.hasMore {
            model.loadMore()
            try await waitUntil { !model.isLoadingMore }
        }
        let exactID = sparse == .imdb || sparse == .both ? "series-omdb-tt2000011" : "series-tmdb-102"
        let exact = try #require(model.results.first { $0.id == exactID })
        let episode = try #require(model.titleResultDestination(for: exact, committedQuery: query))
        #expect(exact.title == "Moonlight" && episode.id == exactID)
        #expect(episode.seasonNumber == 2 && episode.episodeNumber == 4)
        #expect(model.results.allSatisfy { $0.year == 2022 && $0.type == .series })
        #expect(model.results.prefix(beforeScroll.count).map(\.id) == beforeScroll)
        #expect(Set(model.results.map(\.id)).count == model.results.count)
        #expect(model.scrollToTopTrigger == reset && model.queryDraft == query)
        #expect(model.error == nil && !model.hasMore && !model.titleCountIsPartial)
        #expect(fixture.calls.titleRequests(.tmdb).map(\.page) == [1, 2])
        #expect(fixture.calls.titleRequests(.omdb).map(\.page) == (sparse.imdbHasMore ? [1, 2] : [1]))
        #expect((fixture.calls.titleRequests(.tmdb) + fixture.calls.titleRequests(.omdb)).allSatisfy {
            $0.query == "Moonlight" && $0.year == "2022" && $0.kind == "series"
        })
        #expect(fixture.calls.detailIDs().isEmpty)
    }

    @Test func realAdaptersShowTheSecondaryResultsAfterA503WithoutMixingPages() async throws {
        let fixture = Fixture(.catalogOutage)
        defer { fixture.close() }
        let model = fixture.model()
        model.search(queryText: "Moonlight")
        try await waitUntil { !model.isSearching }
        #expect(model.results.first?.id == "series-omdb-tt2000001")
        #expect(model.error == nil && model.titleSearchCoverageIssue != nil)
        #expect(model.currentPage == 1 && model.totalPages == 3 && model.titleCountIsPartial)
        model.loadMore()
        try await waitUntil { !model.isLoadingMore }
        #expect(model.currentPage == 2 && model.results.count == 20)
        #expect(model.titleSearchCoverageIssue != nil && model.results.last?.id == "series-omdb-tt2000020")
        #expect(fixture.calls.titleRequests(.tmdb).map(\.page) == [1])
        #expect(fixture.calls.titleRequests(.omdb).map(\.page) == [1, 2])
        #expect(fixture.calls.titleRequests(.omdb).allSatisfy {
            $0.query == "Moonlight" && $0.year == "2022" && $0.kind == "series"
        })
        #expect(fixture.calls.personRequests() == 0)
    }

    @Test func anEmptySecondaryDuringAnOutageDoesNotClaimNothingMatched() async throws {
        let fixture = Fixture(.catalogOutageEmpty)
        defer { fixture.close() }
        let model = fixture.model()
        model.search(queryText: "Moonlight")
        try await waitUntil { !model.isSearching }
        #expect(model.results.isEmpty && model.error != nil && model.explorePhase == .error)
        #expect(model.titleCountIsPartial && !model.hasMore)
        #expect(fixture.calls.titleRequests(.tmdb).map(\.page) == [1])
        #expect(fixture.calls.titleRequests(.omdb).map(\.page) == [1])
    }

    @Test func anUnauthorizedPrimaryStillShowsTheCredentialErrorWithoutAFallback() async throws {
        let fixture = Fixture(.catalogUnauthorized)
        defer { fixture.close() }
        let model = fixture.model()
        model.search(queryText: "Moonlight")
        try await waitUntil { !model.isSearching }
        #expect(model.results.isEmpty && model.error == .network(.unauthorized))
        #expect(fixture.calls.titleRequests(.tmdb).map(\.page) == [1])
        #expect(fixture.calls.titleRequests(.omdb).isEmpty)
    }

    @Test func detailFailureDoesNotHideTheSequelFromACatalogAlias() async throws {
        let fixture = Fixture(.bleachAlias)
        defer { fixture.close() }
        let model = fixture.model()
        let query = "bleach thousand year blood wars"
        model.search(queryText: query)
        try await waitUntil { !model.isSearching }
        #expect(model.error == nil)
        #expect(model.results.first?.title == "Bleach: Thousand-Year Blood War")
        #expect(model.results.first?.id == "series-tmdb-222")
        #expect(model.queryDraft == query)
        #expect(model.matchedTitleQuery == "Bleach Thousand-Year Blood War")
        model.loadMore()
        try await waitUntil { !model.isLoadingMore }
        #expect(model.results.map(\.id) == ["series-tmdb-222", "series-tmdb-223"])
        #expect(fixture.calls.titleRequests(.tmdb).map(\.query) == [
            query, "Bleach Thousand-Year Blood War", "Bleach Thousand-Year Blood War"
        ])
        #expect(fixture.calls.detailIDs() == ["tt14986406"])
        #expect(fixture.calls.titleRequests(.omdb).map(\.page) == [1])
    }

    @Test func exactYearAllTypesFindsTheOriginalDespiteAMatchingRemakeInTheMainCatalog() async throws {
        let fixture = Fixture(.exactYearFallback)
        defer { fixture.close() }
        let model = fixture.model()
        model.selectedType = nil
        model.yearFilter = nil
        let query = "West Side Story (1961)"
        model.search(queryText: query)
        try await waitUntil { !model.isSearching }
        #expect(model.error == nil && model.queryDraft == query)
        #expect(model.results.first?.id == "movie-omdb-tt0055614")
        #expect(model.results.allSatisfy { $0.year == 1961 })
        #expect(model.hasMore && model.currentPage == 1)
        model.loadMore()
        try await waitUntil { !model.isLoadingMore }
        #expect(model.results.last?.id == "movie-omdb-tt3000011")
        #expect(model.currentPage == 2 && !model.hasMore)
        #expect(fixture.calls.titleRequests(.tmdb).map(\.page) == [1])
        let fallback = fixture.calls.titleRequests(.omdb)
        #expect(fallback.map(\.page) == [1, 2])
        #expect(fallback.allSatisfy { $0.query == "West Side Story" && $0.year == "1961" && $0.kind == nil })
    }

    @Test func exactYearAllTypesDoesNotCheckAnotherCatalogWhenTheMatchingEditionIsAlreadyVisible() async throws {
        let fixture = Fixture(.exactYearFallback)
        defer { fixture.close() }
        let model = fixture.model()
        model.selectedType = nil
        model.yearFilter = nil
        model.search(queryText: "West Side Story (2021)")
        try await waitUntil { !model.isSearching }
        #expect(model.results.map(\.id) == ["movie-tmdb-501"])
        #expect(model.error == nil && !model.hasMore)
        #expect(fixture.calls.titleRequests(.omdb).isEmpty)
    }

    @Test(arguments: [false, true])
    func wrongYearOrUnavailableFallbackCannotHideTheMainCatalogsNextPage(fallbackUnavailable: Bool) async throws {
        let fixture = Fixture(fallbackUnavailable ? .exactYearUnavailable : .exactYearDecoy)
        defer { fixture.close() }
        let model = fixture.model()
        model.selectedType = nil
        model.yearFilter = nil
        model.search(queryText: "West Side Story (1961)")
        try await waitUntil { !model.isSearching }
        #expect(model.error == nil && model.results.map(\.id) == ["movie-tmdb-502"])
        #expect(model.currentPage == 2 && !model.hasMore)
        #expect((model.titleSearchCoverageIssue != nil) == fallbackUnavailable)
        #expect(fixture.calls.titleRequests(.tmdb).map(\.page) == [1, 2])
        #expect(fixture.calls.titleRequests(.omdb).map(\.page) == [1])
    }

    @Test func cacheCannotSatisfyOneContinuationWithTheOtherCatalogsPage() async throws {
        let fixture = Fixture(.catalogGap)
        defer { fixture.close() }
        let provider = fixture.provider
        let catalog = try await provider.continueTitleSearch(query: "Moonlight", type: .series,
            page: 2, year: 2022, language: "en-US", source: .catalog)
        let imdb = try await provider.continueTitleSearch(query: "Moonlight", type: .series,
            page: 2, year: 2022, language: "en-US", source: .imdbFallback)
        let cachedCatalog = try await provider.continueTitleSearch(query: "Moonlight", type: .series,
            page: 2, year: 2022, language: "en-US", source: .catalog)
        #expect(catalog.items.isEmpty && catalog.titleSearchSource == .catalog)
        #expect(imdb.items.first?.id == "series-omdb-tt2000011" && imdb.titleSearchSource == .imdbFallback)
        #expect(cachedCatalog.items.isEmpty && cachedCatalog.titleSearchSource == .catalog)
        #expect(fixture.calls.titleRequests(.tmdb).map(\.page) == [2])
        #expect(fixture.calls.titleRequests(.omdb).map(\.page) == [2])
    }

    @Test func yearRangeLookaheadUsesTheFirstPagesSource() async throws {
        let fixture = Fixture(.imdbFiltered)
        defer { fixture.close() }
        let model = fixture.model()
        model.yearFilter = nil
        model.yearRangePreset = .twenties
        model.search(queryText: "Moonlight")
        try await waitUntil { !model.isSearching }
        #expect(model.currentPage == 2 && model.results.count == 10)
        #expect(model.results.first?.id == "series-omdb-tt2000011")
        #expect(model.results.allSatisfy { $0.year == 2022 })
        #expect(fixture.calls.titleRequests(.tmdb).map(\.page) == [1])
        #expect(fixture.calls.titleRequests(.omdb).map(\.page) == [1, 2])
    }

    @Test func changedProviderKeepsVisibleRowsButDoesNotReuseTheirPageNumber() async throws {
        let first = Fixture(.imdbFirst)
        let changed = Fixture(.catalogGap)
        defer { first.close(); changed.close() }
        let oldProvider = first.provider
        let newProvider = changed.provider
        let model = SearchViewModel(metadataConfigurationServiceFactory: { configuration in
            configuration.omdbApiKey == "previous-test" ? oldProvider : newProvider
        }, paginationCooldown: .zero)
        model.configure(configuration: .init(omdbApiKey: "previous-test"))
        model.selectedType = .series
        model.yearFilter = 2022
        model.search(queryText: "Moonlight")
        try await waitUntil { !model.isSearching }
        let firstIDs = model.results.map(\.id)
        #expect(firstIDs.count == 10)

        model.loadMore()
        #expect(model.isLoadingMore)
        model.configure(configuration: .init(omdbApiKey: "replacement-test"))
        #expect(model.results.map(\.id) == firstIDs)
        #expect(!model.hasMore && model.error != nil)
        #expect(model.paginationError == nil)
        model.loadMore()
        #expect(!model.isLoadingMore)
        model.retry()
        try await waitUntil { !model.isSearching }
        #expect(model.currentPage == 1 && model.results.map(\.id) == ["series-tmdb-101"])
        #expect(model.error == nil)
        #expect(changed.calls.titleRequests(.tmdb).map(\.page) == [1])
        #expect(changed.calls.titleRequests(.omdb).isEmpty)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(condition())
    }

    enum SparsePage: Sendable {
        case catalog, imdb, both, catalogWithExhaustedImdb

        var catalogFirstPageIsSparse: Bool { self != .imdb }
        var imdbFirstPageIsSparse: Bool { self == .imdb || self == .both }
        var imdbHasMore: Bool { self != .catalogWithExhaustedImdb }
    }

    private enum Scenario: Equatable {
        case imdbFirst, imdbFiltered, catalogGap, bleachAlias
        case mixedImdbContinuation, mixedCatalogContinuation, mixedLaterAliases
        case exactYearFallback, exactYearDecoy, exactYearUnavailable
        case catalogOutage, catalogOutageEmpty, catalogUnauthorized
        case sparseFirstPage(SparsePage)

        var isMixedCatalogSearch: Bool {
            self == .mixedImdbContinuation || self == .mixedCatalogContinuation
        }

        var isExactYearMultiSearch: Bool {
            self == .exactYearFallback || self == .exactYearDecoy || self == .exactYearUnavailable
        }
    }
    private enum Host { case tmdb, omdb }

    private final class Ledger: @unchecked Sendable {
        struct Request {
            let host: Host
            let query: String
            let page: Int
            let year: String?
            let kind: String?
        }
        private let lock = NSLock()
        private var requests: [Request] = []
        private var ids: [String] = []
        private var aliasPaths: [String] = []
        private var personCount = 0
        func append(_ request: Request) -> Int {
            lock.withLock {
                requests.append(request)
                return requests.filter { $0.host == request.host && $0.page == request.page && $0.query == request.query }.count
            }
        }
        func appendDetail(_ id: String) { lock.withLock { ids.append(id) } }
        func appendTitleAliasPath(_ path: String) { lock.withLock { aliasPaths.append(path) } }
        func titleAliasPaths() -> [String] { lock.withLock { aliasPaths } }
        func appendPersonRequest() { lock.withLock { personCount += 1 } }
        func personRequests() -> Int { lock.withLock { personCount } }
        func detailIDs() -> [String] { lock.withLock { ids } }
        func titleRequests(_ host: Host) -> [Request] { lock.withLock { requests.filter { $0.host == host } } }
    }

    private struct Fixture {
        let provider: CachingMetadataProvider
        let calls = Ledger()
        let session: URLSession

        init(_ scenario: Scenario) {
            let calls = self.calls
            session = URLProtocolHarness.makeSession { request in
                let url = try #require(request.url)
                let params = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                func value(_ key: String) -> String? { params.first { $0.name == key }?.value }
                func response(_ object: [String: Any], status: Int = 200) throws -> (HTTPURLResponse, Data) {
                    let http = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                        headerFields: ["Content-Type": "application/json"]))
                    return (http, try JSONSerialization.data(withJSONObject: object))
                }
                let page = Int(value("page") ?? "1") ?? 1
                if url.host == "api.themoviedb.org" {
                    if scenario == .mixedLaterAliases, url.path.hasSuffix("/external_ids") {
                        calls.appendTitleAliasPath(url.path)
                        let ids: [String: (Int, String)] = [
                            "/3/tv/101/external_ids": (101, "tt2000011"),
                            "/3/tv/102/external_ids": (102, "tt2000001"),
                            "/3/tv/111/external_ids": (111, "tt8888999")
                        ]
                        let identity = try #require(ids[url.path])
                        return try response(["id": identity.0, "imdb_id": identity.1])
                    }
                    if url.path.hasPrefix("/3/find/") {
                        return try response(["tv_results": [], "movie_results": []])
                    }
                    if url.path == "/3/search/person" {
                        calls.appendPersonRequest()
                        return try response(["page": page, "results": [], "total_pages": 1, "total_results": 0])
                    }
                    if scenario.isExactYearMultiSearch {
                        try #require(url.path == "/3/search/multi")
                        let query = try #require(value("query"))
                        _ = calls.append(.init(host: .tmdb, query: query, page: page, year: value("year"), kind: nil))
                        let pages = scenario == .exactYearFallback ? 1 : 2
                        let row: [String: Any] = ["media_type": "movie", "id": 500 + page, "title": "West Side Story",
                            "release_date": page == 1 ? "2021-12-10" : "1961-10-18"]
                        return try response(["page": page, "results": [row], "total_pages": pages, "total_results": pages])
                    }
                    try #require(url.path == "/3/search/tv")
                    let query = try #require(value("query"))
                    _ = calls.append(.init(host: .tmdb, query: query, page: page,
                        year: value("first_air_date_year"), kind: "series"))
                    let rows: [[String: Any]]
                    switch scenario {
                    case .imdbFirst, .imdbFiltered:
                        rows = page == 1 ? [] : [Self.catalogRow(999, title: "Wrong provider")]
                    case .catalogGap:
                        rows = page == 2 ? [] : [Self.catalogRow(100 + page, title: "Moonlight")]
                    case .mixedImdbContinuation, .mixedCatalogContinuation:
                        rows = [Self.catalogRow(100 + page, title: "By Moonlight \(page)")]
                    case .sparseFirstPage(let sparse):
                        let outOfScope = page == 1 ? sparse.catalogFirstPageIsSparse : sparse == .both
                        let title = page == 2 && sparse.catalogFirstPageIsSparse ? "Moonlight" : "By Moonlight \(page)"
                        rows = [Self.catalogRow(100 + page, title: title, year: outOfScope ? 2004 : 2022)]
                    case .mixedLaterAliases:
                        rows = switch page {
                        case 1: [Self.catalogRow(101, title: "By Moonlight 1", backdrop: "/original-wide.jpg"),
                                 Self.catalogRow(111, title: "Twin Moonlight")]
                        case 2: [Self.catalogRow(102, title: "Moonlight 1", poster: "/alternate-tmdb.jpg", backdrop: "/alternate-wide.jpg")]
                        default: [Self.catalogRow(100 + page, title: "By Moonlight \(page)")]
                        }
                    case .bleachAlias:
                        rows = query == "Bleach Thousand-Year Blood War" ? [
                            Self.catalogRow(221 + page, title: page == 1 ? "Bleach: Thousand-Year Blood War" : "A related result")
                        ] : []
                    case .exactYearFallback, .exactYearDecoy, .exactYearUnavailable:
                        throw URLError(.badURL)
                    case .catalogOutage, .catalogOutageEmpty:
                        return try response(["status_message": "Fixture unavailable"], status: 503)
                    case .catalogUnauthorized:
                        return try response(["status_message": "Fixture unauthorized"], status: 401)
                    }
                    let pages = switch scenario {
                    case .imdbFirst, .imdbFiltered, .mixedImdbContinuation: 1
                    case .sparseFirstPage: 2
                    case .mixedCatalogContinuation: page == 1 ? 4 : 3
                    case .bleachAlias: 2
                    default: 3
                    }
                    return try response(["page": page, "results": rows, "total_pages": pages, "total_results": pages])
                }
                try #require(url.host == "www.omdbapi.com")
                if let id = value("i") {
                    calls.appendDetail(id)
                    return try response(["Response": "False", "Error": "Invalid API key!"])
                }
                let query = try #require(value("s"))
                let attempt = calls.append(.init(host: .omdb, query: query, page: page, year: value("y"), kind: value("type")))
                if scenario == .catalogOutageEmpty {
                    return try response(["Response": "False", "Error": "Movie not found!"])
                }
                if scenario.isExactYearMultiSearch {
                    if scenario == .exactYearUnavailable {
                        return try response(["Response": "False", "Error": "Search temporarily unavailable"], status: 400)
                    }
                    if scenario == .exactYearDecoy {
                        return try response(["Response": "True", "Search": [
                            ["Title": "West Side Story", "imdbID": "tt3581652", "Type": "movie", "Year": "2021", "Poster": "N/A"]
                        ], "totalResults": "1"])
                    }
                    let rows = (page == 1 ? 1...10 : 11...11).map { index in
                        ["Title": index == 1 ? "West Side Story" : "Another Movie \(index)",
                         "imdbID": index == 1 ? "tt0055614" : "tt\(3_000_000 + index)",
                         "Type": "movie", "Year": "1961", "Poster": "N/A"]
                    }
                    return try response(["Response": "True", "Search": rows, "totalResults": "11"])
                }
                if (scenario == .imdbFirst || scenario.isMixedCatalogSearch), page == 2, attempt == 1 {
                    return try response(["Response": "False", "Error": "Search temporarily unavailable"], status: 400)
                }
                if scenario == .bleachAlias {
                    return try response(["Response": "True", "Search": [
                        ["Title": "Bleach", "imdbID": "tt0434665", "Type": "series", "Year": "2004", "Poster": "N/A"]
                    ], "totalResults": "1"])
                }
                if case .sparseFirstPage(let sparse) = scenario {
                    let exact = page == 2 && sparse.imdbFirstPageIsSparse
                    let year = page == 1 && sparse.imdbFirstPageIsSparse ? "2004" : "2022"
                    return try response(["Response": "True", "Search": [
                        ["Title": exact ? "Moonlight" : "Moonlight Companion \(page)",
                         "imdbID": page == 1 ? "tt2000001" : "tt2000011", "Type": "series", "Year": year, "Poster": "N/A"]
                    ], "totalResults": sparse.imdbHasMore ? "11" : "1"])
                }
                let offset = (page - 1) * 10
                let year = scenario == .imdbFiltered && page == 1 ? "2004" : "2022"
                let exactIndex = scenario.isMixedCatalogSearch ? 11 : 1
                let rows = (1...min(10, max(1, 21 - offset))).map { index in
                    let title: String
                    if scenario == .mixedLaterAliases {
                        switch offset + index {
                        case 11: title = "By Moonlight 1"
                        case 12: title = "Twin Moonlight"
                        case 13: title = "Moonlight"
                        default: title = "Moonlight \(offset + index)"
                        }
                    } else {
                        title = offset + index == exactIndex ? "Moonlight" : "Moonlight \(offset + index)"
                    }
                    let poster: String
                    if scenario == .mixedLaterAliases, offset + index == 11 {
                        poster = "https://m.media-amazon.com/images/M/alternate-omdb.jpg"
                    } else if scenario == .mixedLaterAliases, offset + index == 12 {
                        poster = "https://m.media-amazon.com/images/M/wrong-moonlight.jpg"
                    } else {
                        poster = "N/A"
                    }
                    return ["Title": title,
                     "imdbID": "tt\(2_000_000 + offset + index)", "Type": "series", "Year": year, "Poster": poster]
                }
                return try response(["Response": "True", "Search": rows, "totalResults": "21"])
            }
            let omdb = OMDbService(apiKey: "offline-omdb-test", session: session, requestGate: .init(limit: 2))
            let tmdb = TMDBService(apiKey: "offline-tmdb-test", session: session)
            let composite = CompositeMetadataProvider(omdbProvider: omdb, tmdbProvider: tmdb,
                legacyArtworkLatencyBudget: .zero)
            provider = CachingMetadataProvider(wrapping: composite,
                configuration: .init(omdbApiKey: "offline-omdb-test", tmdbApiKey: "offline-tmdb-test"),
                cache: MetadataResponseCache())
        }

        static func catalogRow(_ id: Int, title: String, poster: String? = nil, backdrop: String? = nil,
                               year: Int = 2022) -> [String: Any] {
            var row: [String: Any] = ["id": id, "name": title, "first_air_date": "\(year)-10-11"]
            row["poster_path"] = poster
            row["backdrop_path"] = backdrop
            return row
        }

        @MainActor func model() -> SearchViewModel {
            let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
            model.selectedType = .series
            model.yearFilter = 2022
            return model
        }

        func close() { session.invalidateAndCancel() }
    }
}
