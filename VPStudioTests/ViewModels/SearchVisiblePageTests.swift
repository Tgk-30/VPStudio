import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@Suite("Search and Explore advance to visible pages")
@MainActor
struct SearchVisiblePageTests {
    enum Feed: CaseIterable, Sendable { case title, genre, newReleases }

    @Test func aDuplicateInsideTheNewPageFillsArtworkWithoutAddingAnotherCard() async throws {
        let provider = Provider(pages: [1: [221], 2: [101, 101, 221]], totalPages: 2,
            titles: [101: "New Row", 221: "Existing Row"],
            postersByPageRow: [2: [1: "/new-approved.jpg", 2: "/existing-approved.jpg"]])
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        try start(.title, model: model)
        try await waitUntil { !model.isSearching && model.results.count == 1 }
        let owner = UUID(), trigger = model.scrollToTopTrigger
        _ = model.attachSearchViewport(owner: owner, layout: viewportLayout)
        model.rememberSearchViewport(offset: 350, layout: viewportLayout, owner: owner, visibleID: "movie-tmdb-221")
        model.loadMore()
        try await waitUntil { !model.isLoadingMore && model.currentPage == 2 }
        #expect(model.results.map(\.id) == ["movie-tmdb-221", "movie-tmdb-101"])
        #expect(model.results.map(\.posterPath) == ["/existing-approved.jpg", "/new-approved.jpg"])
        #expect(model.searchViewportBookmark?.offset == 350 && model.scrollToTopTrigger == trigger)
        #expect(await provider.requests.map(\.page) == [1, 2])
    }

    @Test(arguments: [false, true])
    func pendingPageArtworkMustRebaseOrRetireWhenResultsChange(submitsNewQuery: Bool) async throws {
        let provider = Provider(pages: [1: [221], 2: [221, 101]], totalPages: 2,
            postersByPageRow: [2: [0: "/page-backfill.jpg", 1: "/new-posters.jpg"]])
        let artwork = PageArtworkGate()
        defer { Task { await artwork.release() } }
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero,
            pageArtworkEnrichment: { try await artwork.prepare($0, $1, $2) })
        try start(.title, model: model)
        try await waitUntil { !model.isSearching && model.results.count == 1 }
        let owner = UUID(), trigger = model.scrollToTopTrigger
        _ = model.attachSearchViewport(owner: owner, layout: viewportLayout)
        model.rememberSearchViewport(offset: 350, layout: viewportLayout, owner: owner, visibleID: "movie-tmdb-221")
        model.loadMore()
        try await waitUntil { await artwork.calls.count == 1 }
        #expect(model.isLoadingMore && model.currentPage == 1 && model.results.first?.posterPath == nil)

        if submitsNewQuery {
            model.search(queryText: "New Query")
            try await waitUntil { !model.isSearching && model.results.first?.id == "movie-tmdb-201" }
            await artwork.release()
            try await waitUntil { await artwork.delivered }
            await Task.yield()
            #expect(model.currentPage == 1 && model.results.map(\.id) == ["movie-tmdb-201"])
            #expect(model.results.first?.posterPath == nil)
            #expect(await provider.requests.map(\.page) == [1, 2, 1])
        } else {
            model.results[0].posterPath = "/already-delivered.jpg"
            model.results.append(MediaPreview(id: "movie-tmdb-101", type: .movie,
                title: "Earlier new arrival", year: 2024, tmdbId: 101))
            await artwork.release()
            try await waitUntil { !model.isLoadingMore && model.currentPage == 2 }
            #expect(await artwork.calls.count == 2)
            #expect(model.results.map(\.id) == ["movie-tmdb-221", "movie-tmdb-101"])
            #expect(model.results.map(\.posterPath) == ["/already-delivered.jpg", "/new-posters.jpg"])
            #expect(model.results.last?.title == "Earlier new arrival")
            #expect(model.searchViewportBookmark?.offset == 350 && model.scrollToTopTrigger == trigger)
            #expect(await provider.requests.map(\.page) == [1, 2])
        }
    }

    private actor PageArtworkGate {
        private var pending: CheckedContinuation<Void, Never>?
        private var released = false
        private(set) var calls: [[MediaPreview.ID]] = []
        private(set) var delivered = false

        func prepare(_ rows: [MediaPreview], _ duplicates: [MediaPreview], _ aliases: [SearchResultMergePolicy.PageArtworkAlias])
            async throws -> SearchResultMergePolicy.PageArtworkPatch? {
            let patch = try await SearchResultMergePolicy.fillingPageArtwork(in: rows, from: duplicates, verifiedAliases: aliases)
            calls.append(rows.map(\.id))
            if !released { await withCheckedContinuation { pending = $0 } }
            delivered = true
            return patch
        }

        func release() { released = true; pending?.resume(); pending = nil }
    }

    @Test(arguments: [Feed.genre, .newReleases], [true, false])
    func clearingAnUnsubmittedDraftKeepsTheLoadedLaneAndItsNextPage(_ feed: Feed, usesClearButton: Bool) async throws {
        let provider = Provider(pages: [1: [101], 2: [102], 3: [103]], totalPages: 3)
        let model = SearchViewModel(metadataService: provider, debounceInterval: .zero, paginationCooldown: .zero)
        model.yearFilter = 2024
        try start(feed, model: model)
        try await waitUntil { !model.isSearching && model.results.count == 1 }
        model.loadMore()
        try await waitUntil { !model.isLoadingMore && model.currentPage == 2 }
        let filter = model.currentFilterDraft
        let lane = model.activeMoodCard?.id
        let trigger = model.scrollToTopTrigger
        let owner = UUID()
        _ = model.attachSearchViewport(owner: owner, layout: viewportLayout)
        model.rememberSearchViewport(offset: 350, layout: viewportLayout, owner: owner, visibleID: model.results.last?.id)

        model.queryDraft = "Unsubmitted draft"
        model.debouncedSearch()
        if usesClearButton {
            model.clearSearchText()
        } else {
            model.queryDraft = ""
        }
        #expect(model.queryDraft.isEmpty && model.submittedQuery.isEmpty)
        #expect(model.currentFilterDraft == filter && model.activeMoodCard?.id == lane)
        #expect(model.results.map(\.id) == ["movie-tmdb-101", "movie-tmdb-102"] && model.currentPage == 2)
        #expect(model.searchViewportBookmark?.offset == 350 && model.scrollToTopTrigger == trigger)
        #expect(!model.isSearching)

        model.loadMore()
        try await waitUntil { !model.isLoadingMore && !model.isSearching }
        #expect(model.currentPage == 3 && model.results.last?.id == "movie-tmdb-103")
        let requests = await provider.requests
        #expect(requests.map(\.page) == [1, 2, 3])
        #expect(requests.allSatisfy { $0.query == nil })
    }

    @Test(arguments: [Feed.genre, .newReleases])
    func browsePageRetryUsesTheLaneOnScreenWhileTyping(_ feed: Feed) async throws {
        let provider = Provider(pages: [1: Array(101..<121), 2: [121]], totalPages: 2, failOncePage: 2)
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        try start(feed, model: model)
        try await waitUntil { !model.isSearching && model.results.count == 20 }
        let ids = model.results.map(\.id)
        let tail = try #require(ids.last)
        let owner = UUID(), reset = model.scrollToTopTrigger
        _ = model.attachSearchViewport(owner: owner, layout: viewportLayout)
        model.rememberSearchViewport(offset: 620, layout: viewportLayout, owner: owner, visibleID: tail)

        model.queryDraft = "New Query"
        model.searchViewportVisibilityChanged([tail], owner: owner)
        try #require(!model.isLoadingMore)
        #expect(await provider.requests.map(\.page) == [1])

        model.loadMore()
        try #require(model.isLoadingMore, "Load More Results belongs to the visible browse lane.")
        try await waitUntil { !model.isLoadingMore && model.paginationError != nil }
        #expect(model.currentPage == 1 && model.results.map(\.id) == ids)
        model.retry()
        try #require(model.isLoadingMore, "Retry Page must not submit the draft or lose the failed cursor.")
        try await waitUntil { !model.isLoadingMore && model.currentPage == 2 }
        #expect(model.results.map(\.id) == ids + ["movie-tmdb-121"])
        #expect(model.queryDraft == "New Query" && model.submittedQuery.isEmpty)
        #expect(model.paginationError == nil && model.searchViewportBookmark?.offset == 620)
        #expect(model.scrollToTopTrigger == reset)
        let requests = await provider.requests
        #expect(requests.map(\.page) == [1, 2, 2])
        #expect(requests.allSatisfy { $0.query == nil && $0.genreID == requests.first?.genreID
            && $0.gte == requests.first?.gte && $0.lte == requests.first?.lte && $0.sort == requests.first?.sort })
        #expect(requests.first?.genreID == (feed == .genre ? 28 : nil))
        #expect((requests.first?.gte != nil) == (feed == .newReleases))
    }

    @Test(arguments: [Feed.genre, .newReleases], [false, true])
    func inFlightManualBrowsePageSurvivesTypingButNotSubmission(_ feed: Feed, submits: Bool) async throws {
        let provider = Provider(pages: [1: [101], 2: [102]], totalPages: 2, gatedPage: 2)
        defer { Task { await provider.releasePage() } }
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        try start(feed, model: model)
        try await waitUntil { !model.isSearching && model.results.count == 1 }
        model.loadMore()
        try await waitUntil { await provider.requests.map(\.page) == [1, 2] }
        model.queryDraft = "New Query"

        if submits {
            model.search()
            try await waitUntil { !model.isSearching && model.results.first?.id == "movie-tmdb-201" }
            await provider.releasePage()
            try await waitUntil { await provider.didDeliverCancelledPage }
            #expect(!model.isLoadingMore && model.currentPage == 1 && model.submittedQuery == "New Query")
            #expect(model.results.map(\.id) == ["movie-tmdb-201"])
            #expect(await provider.requests.map(\.query) == [nil, nil, "New Query"])
        } else {
            await provider.releasePage()
            try await waitUntil { !model.isLoadingMore }
            #expect(model.currentPage == 2 && model.results.map(\.id) == ["movie-tmdb-101", "movie-tmdb-102"])
            #expect(model.queryDraft == "New Query" && model.submittedQuery.isEmpty)
            #expect(await provider.requests.map(\.query) == [nil, nil])
        }
    }

    @Test(arguments: [Feed.genre, .newReleases])
    func clearingACommittedTitleReturnsToTheSameLaneWithoutMislabelingTitleRows(_ feed: Feed) async throws {
        let provider = Provider(pages: [1: [101]], totalPages: 2, gatedRequestIndex: 3)
        defer { Task { await provider.releasePage() } }
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        model.yearFilter = 2024
        model.sortOption = .titleAsc
        try start(feed, model: model)
        try await waitUntil { !model.isSearching && model.results.count == 1 }
        let filter = model.currentFilterDraft
        let lane = model.activeMoodCard?.id
        model.search(queryText: "New Query")
        try await waitUntil { !model.isSearching && model.results.first?.id == "movie-tmdb-201" }
        model.clearSearchText()
        #expect(model.queryDraft.isEmpty && model.submittedQuery.isEmpty)
        #expect(model.currentFilterDraft == filter && model.activeMoodCard?.id == lane)
        #expect(model.results.isEmpty && model.isSearching)
        try await waitUntil { await provider.requests.count == 3 }
        let requests = await provider.requests
        #expect(requests.map(\.query) == [nil, "New Query", nil])
        #expect(requests.last?.genreID == requests.first?.genreID)
        #expect(requests.last?.gte == requests.first?.gte)
        #expect(requests.last?.sort == requests.first?.sort)
        await provider.releasePage()
        try await waitUntil { !model.isSearching && model.results.first?.id == "movie-tmdb-101" }
        #expect(model.currentPage == 1 && model.hasMore)
    }

    @Test(arguments: Feed.allCases)
    func changingCatalogCannotContinueTheOldCursorOrDiscardRowsOnFailedRefresh(_ feed: Feed) async throws {
        let old = Provider(pages: [1: [101], 2: [102], 3: [103]], totalPages: 3, gatedPage: 3)
        let replacement = Provider(pages: [1: [201], 2: [202], 3: [203]], totalPages: 3, failOncePage: 1)
        defer { Task { await old.releasePage() } }
        let model = SearchViewModel(metadataServiceFactory: { $0 == "catalog-a" ? old : replacement }, paginationCooldown: .zero)
        model.configure(apiKey: "catalog-a")
        try start(feed, model: model)
        try await waitUntil { !model.isSearching && model.results.count == 1 }
        model.loadMore()
        try await waitUntil { !model.isLoadingMore && model.currentPage == 2 }
        let scope = model.currentFilterDraft
        let owner = UUID()
        let tail = try #require(model.results.last?.id)
        _ = model.attachSearchViewport(owner: owner, layout: viewportLayout)
        model.rememberSearchViewport(offset: 350, layout: viewportLayout, owner: owner, visibleID: tail)
        let scrollRevision = model.scrollToTopTrigger
        model.loadMore()
        try await waitUntil { await old.requests.map(\.page) == [1, 2, 3] }

        model.configure(apiKey: "catalog-b")
        model.searchViewportVisibilityChanged([tail], owner: owner)
        model.loadMore()
        try #require(!model.isLoadingMore && !model.hasMore)
        #expect(await replacement.requests.isEmpty)
        #expect(model.error != nil && model.paginationError == nil)
        await old.releasePage()
        try await waitUntil { await old.didDeliverCancelledPage }
        #expect(model.results.map(\.id) == ["movie-tmdb-101", "movie-tmdb-102"])

        model.retry()
        try await waitUntil { await replacement.requests.map(\.page) == [1] && !model.isSearching }
        #expect(model.results.map(\.id) == ["movie-tmdb-101", "movie-tmdb-102"])
        #expect(model.currentPage == 2 && !model.hasMore)
        #expect(model.searchViewportBookmark?.offset == 350 && model.scrollToTopTrigger == scrollRevision)
        #expect(model.currentFilterDraft == scope && model.error != nil)
        model.retry()
        try await waitUntil { !model.isSearching && model.results.map(\.id) == ["movie-tmdb-201"] }
        model.loadMore()
        try await waitUntil { !model.isLoadingMore && model.currentPage == 2 }
        let requests = await replacement.requests
        #expect(requests.map(\.page) == [1, 1, 2])
        #expect(model.results.map(\.id) == ["movie-tmdb-201", "movie-tmdb-202"])
        #expect(requests.first?.query == (feed == .title ? "Arc Light" : nil))
        #expect(requests.first?.genreID == (feed == .genre ? 28 : nil))
        #expect((requests.first?.gte != nil) == (feed == .newReleases))
    }

    @Test(arguments: Feed.allCases)
    func returningToExploreWithANewCatalogReloadsTheRetainedScopeWithoutAnEmptyInterlude(_ feed: Feed) async throws {
        let old = Provider(pages: [1: [101]], totalPages: 2)
        let replacement = Provider(pages: [1: [201]], totalPages: 2, gatedPage: 1)
        defer { Task { await replacement.releasePage() } }
        let model = SearchViewModel(metadataServiceFactory: { $0 == "catalog-a" ? old : replacement }, paginationCooldown: .zero)
        model.configure(apiKey: "catalog-a")
        try start(feed, model: model)
        try await waitUntil { !model.isSearching && model.results.count == 1 }
        let oldOwner = UUID()
        _ = model.attachSearchViewport(owner: oldOwner, layout: viewportLayout)
        model.rememberSearchViewport(offset: 240, layout: viewportLayout, owner: oldOwner, visibleID: model.results.first?.id)
        model.detachSearchViewport(owner: oldOwner)
        model.cancelInFlightWork()
        if feed == .title { model.queryDraft = "Unsubmitted draft" }
        model.restoreAfterNavigation(configuration: .init(omdbApiKey: "catalog-b"))
        try #require(model.results.map(\.id) == ["movie-tmdb-101"])
        try await waitUntil { await replacement.requests.map(\.page) == [1] }
        #expect(model.isSearching)
        #expect(model.attachSearchViewport(owner: UUID(), layout: viewportLayout) == .point(240))
        #expect((await replacement.requests.first?.query) == (feed == .title ? "Arc Light" : nil))
        if feed == .title { #expect(model.queryDraft == "Unsubmitted draft") }
        await replacement.releasePage()
        try await waitUntil { !model.isSearching && model.results.map(\.id) == ["movie-tmdb-201"] }
        #expect(model.currentPage == 1 && model.hasMore)
    }

    @Test(arguments: Feed.allCases)
    func oneTailRequestPassesDuplicateAndEmptyPages(feed: Feed) async throws {
        // A related poster still pages from the visible tail; a sole exact
        // hero has its own explicit continuation regression.
        let provider = Provider(pages: [1: [101], 2: [101], 3: [], 4: [104]], totalPages: 4,
            titles: [101: "Arc Light: Behind the Scenes"])
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        try start(feed, model: model)
        try await waitUntil { !model.isSearching && !model.results.isEmpty }
        let first = try #require(model.results.first?.id)
        let trigger = model.scrollToTopTrigger
        let owner = UUID()
        let layout = SearchViewportLayout(width: 760, posterWidth: 172, spacing: 12, textSize: "default", spotlightID: nil)
        _ = model.attachSearchViewport(owner: owner, layout: layout)
        model.rememberSearchViewport(offset: 240, layout: layout, owner: owner, visibleID: first)

        #expect(model.shouldTriggerPagination(for: first))
        model.searchViewportVisibilityChanged([first], owner: owner, isSettled: true)
        try await waitUntil { !model.isLoadingMore }
        #expect(model.results.map(\.id) == ["movie-tmdb-101", "movie-tmdb-104"])
        #expect(model.currentPage == 4 && !model.hasMore)
        #expect(model.scrollToTopTrigger == trigger && model.attachSearchViewport(owner: UUID(), layout: layout) == .point(240))
        let issued = await provider.requests
        #expect(issued.map(\.page) == [1, 2, 3, 4])
        #expect(issued.allSatisfy { $0.genreID == issued.first?.genreID && $0.query == issued.first?.query
            && $0.gte == issued.first?.gte && $0.lte == issued.first?.lte && $0.sort == issued.first?.sort })
        if feed == .genre { #expect(issued.first?.genreID == 28) }
        if feed == .newReleases {
            #expect(issued.first?.gte != nil && issued.first?.lte != nil && issued.first?.sort == .releaseDateDesc)
        }
    }

    enum DemandChange: CaseIterable, Sendable { case scrollAway, detach, remount }

    @Test(arguments: DemandChange.allCases)
    func aDelayedTailRequestCannotLoadAfterItsViewportLeavesTheTail(_ change: DemandChange) async throws {
        let fixture = try await modelWithAnAutomaticPageInCooldown()
        switch change {
        case .scrollAway:
            fixture.model.searchViewportVisibilityChanged([], owner: fixture.owner, isSettled: true)
        case .detach:
            fixture.model.detachSearchViewport(owner: fixture.owner)
        case .remount:
            let replacement = UUID()
            _ = fixture.model.attachSearchViewport(owner: replacement, layout: viewportLayout)
            // A late callback from the old grid cannot become demand.
            fixture.model.searchViewportVisibilityChanged([fixture.tail], owner: fixture.owner, isSettled: true)
        }
        try await Task.sleep(for: .milliseconds(650))
        #expect(await fixture.provider.requests.map(\.page) == [1, 2])
        #expect(fixture.model.currentPage == 2 && fixture.model.results.count == 40)
    }

    @Test func explicitLoadMoreSurvivesScrollingAwayFromAnAlreadyQueuedAutomaticRequest() async throws {
        let fixture = try await modelWithAnAutomaticPageInCooldown()
        fixture.model.loadMore()
        fixture.model.searchViewportVisibilityChanged([], owner: fixture.owner, isSettled: true)
        try await waitUntil { fixture.model.currentPage == 3 }
        #expect(await fixture.provider.requests.map(\.page) == [1, 2, 3])
        #expect(fixture.model.results.count == 60)
    }

    @Test func aCoveredViewportHoldsItsPageAndBookmarkUntilItIsVisibleAgain() async throws {
        let fixture = try await modelWithAnAutomaticPageInCooldown()
        let model = fixture.model
        let owner = fixture.owner
        model.rememberSearchViewport(offset: 620, layout: viewportLayout, owner: owner, visibleID: fixture.tail)
        let bookmark = model.searchViewportBookmark

        model.setSearchViewportPagingAllowed(false, owner: owner)
        model.searchViewportVisibilityChanged([fixture.tail], owner: owner)
        try await Task.sleep(for: .milliseconds(650))
        let coveredRequests = await fixture.provider.requests.map(\.page)
        #expect(coveredRequests == [1, 2])
        #expect(model.currentPage == 2 && model.results.count == 40)
        #expect(model.searchViewportBookmark == bookmark)

        // A sheet can dismiss without a new geometry or visibility callback.
        model.setSearchViewportPagingAllowed(true, owner: owner)
        try await waitUntil { model.currentPage == 3 && !model.isLoadingMore }
        #expect(await fixture.provider.requests.map(\.page) == [1, 2, 3])
        #expect(model.searchViewportBookmark == bookmark)
    }

    @Test func coveringTheViewportDoesNotCancelAnExplicitPageQueuedDuringCooldown() async throws {
        let fixture = try await modelWithAnAutomaticPageInCooldown()
        fixture.model.loadMore()
        fixture.model.setSearchViewportPagingAllowed(false, owner: fixture.owner)
        try await waitUntil { fixture.model.currentPage == 3 }
        #expect(await fixture.provider.requests.map(\.page) == [1, 2, 3])
    }

    @Test func aNewCoveredOwnerDoesNotInheritAnEarlierViewportsPermission() async throws {
        let fixture = try await modelWithAnAutomaticPageInCooldown()
        let owner = UUID()
        _ = fixture.model.attachSearchViewport(owner: owner, layout: viewportLayout, allowsAutomaticPaging: false)
        fixture.model.setSearchViewportPagingAllowed(true, owner: fixture.owner)
        fixture.model.searchViewportVisibilityChanged([fixture.tail], owner: owner)
        try await Task.sleep(for: .milliseconds(650))
        #expect(await fixture.provider.requests.map(\.page) == [1, 2])
        fixture.model.setSearchViewportPagingAllowed(true, owner: owner)
        try await waitUntil { fixture.model.currentPage == 3 }
        #expect(await fixture.provider.requests.map(\.page) == [1, 2, 3])
    }

    enum SparsePageVisibility: CaseIterable, Sendable { case covered, awayFromTail, remounted }

    @Test(arguments: Feed.allCases, SparsePageVisibility.allCases)
    func aSparseAutomaticPageOnlyContinuesWhileItsTailIsVisible(feed: Feed, visibility: SparsePageVisibility) async throws {
        let provider = Provider(pages: [1: Array(101..<121), 2: [120], 3: [301]], totalPages: 3, gatedPage: 2)
        defer { Task { await provider.releasePage() } }
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        try start(feed, model: model)
        try await waitUntil { !model.isSearching && model.results.count == 20 }
        let tail = try #require(model.results.last?.id)
        let first = try #require(model.results.first?.id)
        let owner = UUID()
        let restored = UUID()
        _ = model.attachSearchViewport(owner: owner, layout: viewportLayout)
        model.rememberSearchViewport(offset: 620, layout: viewportLayout, owner: owner, visibleID: tail)
        model.searchViewportVisibilityChanged([tail], owner: owner)
        try await waitUntil { await provider.requests.map(\.page) == [1, 2] }

        switch visibility {
        case .covered: model.setSearchViewportPagingAllowed(false, owner: owner)
        case .awayFromTail: model.searchViewportVisibilityChanged([first], owner: owner)
        case .remounted:
            #expect(model.attachSearchViewport(owner: restored, layout: viewportLayout) == .point(620))
            model.searchViewportVisibilityChanged([tail], owner: owner)
        }
        await provider.releasePage()
        try await waitUntil { !model.isLoadingMore }

        let pausedRequests = await provider.requests.map(\.page)
        #expect(pausedRequests == [1, 2])
        #expect(model.currentPage == 2 && model.results.count == 20)
        #expect(model.hasMore && model.paginationError == nil && !model.needsExplicitPageContinuation)
        #expect(model.searchViewportBookmark?.offset == 620)

        switch visibility {
        case .covered: model.setSearchViewportPagingAllowed(true, owner: owner)
        case .awayFromTail: model.searchViewportVisibilityChanged([tail], owner: owner)
        case .remounted: model.searchViewportVisibilityChanged([tail], owner: restored)
        }
        try await waitUntil { !model.isLoadingMore && model.currentPage == 3 }
        #expect(await provider.requests.map(\.page) == [1, 2, 3])
        #expect(model.results.count == 21 && model.results.contains { $0.id == "movie-tmdb-301" })
    }

    @Test func explicitLoadMoreCanFinishSparsePagesWhileCovered() async throws {
        let provider = Provider(pages: [1: [101], 2: [101], 3: [301]], totalPages: 3, gatedPage: 2)
        defer { Task { await provider.releasePage() } }
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        try start(.title, model: model)
        try await waitUntil { !model.isSearching && model.results.count == 1 }
        let owner = UUID()
        _ = model.attachSearchViewport(owner: owner, layout: viewportLayout)
        model.loadMore()
        try await waitUntil { await provider.requests.map(\.page) == [1, 2] }
        model.setSearchViewportPagingAllowed(false, owner: owner)
        await provider.releasePage()
        try await waitUntil { !model.isLoadingMore }
        #expect(await provider.requests.map(\.page) == [1, 2, 3])
        #expect(model.results.map(\.id) == ["movie-tmdb-101", "movie-tmdb-301"])
    }

    #if !VPSTUDIO_SEARCH_SCROLL_BASELINE
    @Test(arguments: [false, true])
    func anUnmeasuredResumeLayoutCannotStealAnActiveOrJustFinishedDrag(endsWhileMeasuring: Bool) async throws {
        let provider = Provider(pages: [1: Array(201..<221), 2: [101]], totalPages: 2)
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        try start(.title, model: model)
        try await waitUntil { !model.isSearching && model.results.count == 20 }
        let session = SearchViewportTrackingSession()
        var initial = viewportLayout
        initial.gridOrigin = 120
        let owner = ObjectIdentifier(model)
        let first = try #require(session.attach(model: model, input: .init(model: owner, layout: initial),
            replacing: nil, allowsPaging: true)).lease
        let tail = model.results.suffix(2).map(\.id)
        let leading = try #require(tail.first)
        model.rememberSearchViewport(offset: 610, layout: initial, owner: first.owner, visibleID: leading)
        let bookmark = try #require(model.searchViewportBookmark)
        session.phaseChanged(.interacting, lease: first)

        let pending = try #require(session.attach(model: model,
            input: .init(model: owner, layout: viewportLayout, isGeometryReady: false),
            replacing: first, allowsPaging: true))
        #expect(pending.target == nil && session.phase == .interacting)
        #expect(session.accepts(pending.lease) && !session.acceptsGeometry(pending.lease))
        #expect(!session.acceptsGeometry(first))
        session.noteGeometry(maximum: 80, lease: pending.lease)
        session.phaseChanged(.idle, lease: first)
        #expect(session.phase == .interacting && session.maximumOffset == nil)
        #expect(model.searchViewportBookmark == bookmark)
        #expect(await provider.requests.map(\.page) == [1])
        if endsWhileMeasuring { session.phaseChanged(.idle, lease: pending.lease) }
        else { session.phaseChanged(.decelerating, lease: pending.lease) }

        var measured = initial
        measured.gridOrigin = 180
        let ready = try #require(session.attach(model: model, input: .init(model: owner, layout: measured),
            replacing: pending.lease, allowsPaging: true))
        #expect(ready.reusesViewport && ready.lease.followedUserMotion)
        #expect(session.phase == (endsWhileMeasuring ? .idle : .decelerating))
        #expect(session.acceptsGeometry(ready.lease) && !session.accepts(pending.lease))
        #expect(ready.target == .point(670) && model.searchViewportBookmark == bookmark)
        session.phaseChanged(.idle, lease: ready.lease)
        model.rememberSearchViewport(offset: 725, layout: measured, owner: ready.lease.owner, visibleID: leading)
        model.searchViewportVisibilityChanged(tail, owner: ready.lease.owner)
        try await waitUntil { !model.isLoadingMore && model.currentPage == 2 }
        #expect(model.searchViewportBookmark?.offset == 725)
        #expect(await provider.requests.map(\.page) == [1, 2])
    }

    @Test func firstMeasurementRetainsTrackingButALaterMountDoesNotInheritTheGesture() throws {
        let model = SearchViewModel()
        let session = SearchViewportTrackingSession()
        let owner = ObjectIdentifier(model)
        let measuring = SearchViewportTrackingSession.Input(model: owner, layout: viewportLayout, isGeometryReady: false)
        let valid = SearchViewportTrackingSession.Input(model: owner, layout: viewportLayout)
        let pending = try #require(session.attach(model: model, input: measuring, replacing: nil, allowsPaging: true))
        session.phaseChanged(.tracking, lease: pending.lease)
        let ready = try #require(session.attach(model: model, input: valid, replacing: pending.lease, allowsPaging: true))
        #expect(ready.target == .start && !ready.reusesViewport && session.phase == .tracking)
        #expect(!ready.lease.followedUserMotion)
        session.phaseChanged(.interacting, lease: ready.lease)
        let nextPending = try #require(session.attach(model: model, input: measuring, replacing: ready.lease, allowsPaging: true))
        let detached = session.detach(nextPending.lease)
        #expect(detached)
        let returned = try #require(session.attach(model: model, input: valid, replacing: nil, allowsPaging: true))
        #expect(!returned.lease.followedUserMotion && session.phase == .idle)
        #expect(!session.accepts(nextPending.lease))
    }

    @Test func onlyVisibleTitleComparisonChangesInvalidateItsMeasuredHeight() {
        let titles = (1...3).map {
            MediaPreview(id: "movie-tmdb-\($0)", type: .movie, title: "Example", year: 2000 + $0, tmdbId: $0)
        }
        let firstTwo = Array(titles.prefix(2))
        #expect(SearchTitleComparisonLayout(titles: [], isExpanded: true) == .hidden)
        let pair = SearchTitleComparisonLayout(titles: firstTwo, isExpanded: false)
        #expect(pair == .visible(firstTwo.map(\.id), hasOverflow: false, lastOpenedID: nil))
        let compact = SearchTitleComparisonLayout(titles: titles, isExpanded: false)
        #expect(compact != pair)
        #expect(compact == .visible(firstTwo.map(\.id), hasOverflow: true, lastOpenedID: nil))
        #expect(compact == SearchTitleComparisonLayout(titles: titles, isExpanded: false, lastOpenedID: titles[2].id))
        #expect(compact != SearchTitleComparisonLayout(titles: titles, isExpanded: false, lastOpenedID: titles[0].id))
        #expect(compact == SearchTitleComparisonLayout(titles: titles + [
            MediaPreview(id: "s4", type: .series, title: "Example", year: 2023)
        ], isExpanded: false))
        #expect(SearchTitleComparisonLayout(titles: titles, isExpanded: true)
            == .visible(titles.map(\.id), hasOverflow: true, lastOpenedID: nil))
        #expect(SearchTitleComparisonLayout(titles: titles, isExpanded: true)
            != SearchTitleComparisonLayout(titles: firstTwo, isExpanded: true))
    }

    @Test func retiredSearchLeasesCannotEndADragOrPinAnOldOffsetAfterReflow() throws {
        let model = SearchViewModel()
        let session = SearchViewportTrackingSession()
        let input = SearchViewportTrackingSession.Input(model: ObjectIdentifier(model), layout: viewportLayout)
        let first = try #require(session.attach(model: model, input: input, replacing: nil, allowsPaging: true))
        #expect(first.target == .start && !first.reusesViewport)
        session.phaseChanged(.interacting, lease: first.lease)
        session.noteGeometry(maximum: 1_200, lease: first.lease)
        var changed = viewportLayout
        changed.gridOrigin = 180
        let reflow = SearchViewportTrackingSession.Input(model: ObjectIdentifier(model), layout: changed)
        let second = try #require(session.attach(model: model, input: reflow, replacing: first.lease, allowsPaging: true))
        #expect(second.reusesViewport && session.phase == .interacting && session.maximumOffset == nil)
        session.noteGeometry(maximum: 900, lease: second.lease)
        session.phaseChanged(.idle, lease: first.lease)
        session.noteGeometry(maximum: 80, lease: first.lease)
        let detachedStale = session.detach(first.lease)
        #expect(!detachedStale && !model.ownsSearchViewport(first.lease.owner) && model.ownsSearchViewport(second.lease.owner))
        #expect(session.phase == .interacting && session.maximumOffset == 900)
        session.phaseChanged(.decelerating, lease: second.lease)
        // Round-trip to the original geometry: layout equality is not ownership.
        let returned = try #require(session.attach(model: model, input: input, replacing: second.lease, allowsPaging: true))
        session.phaseChanged(.tracking, lease: first.lease)
        #expect(session.phase == .decelerating && !session.accepts(first.lease))
        session.phaseChanged(.idle, lease: returned.lease)
        #expect(session.phase == .idle && session.accepts(returned.lease))
    }

    @Test func aNewSearchSurfaceKeepsPagingAfterTheOldMountEnds() async throws {
        let provider = Provider(pages: [1: Array(201..<221), 2: [101]], totalPages: 2)
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        try start(.title, model: model)
        try await waitUntil { !model.isSearching && model.results.count == 20 }
        let input = SearchViewportTrackingSession.Input(model: ObjectIdentifier(model), layout: viewportLayout)
        let before = SearchViewportTrackingSession()
        let first = try #require(before.attach(model: model, input: input, replacing: nil, allowsPaging: true)).lease
        let visible = model.results.suffix(2).map(\.id)
        let leading = try #require(visible.first)
        model.rememberSearchViewport(offset: 610, layout: viewportLayout, owner: first.owner, visibleID: leading)

        let returned = SearchViewportTrackingSession()
        let restored = try #require(returned.attach(model: model, input: input, replacing: nil, allowsPaging: true))
        #expect(restored.target == .point(610) && !before.accepts(first))
        before.phaseChanged(.tracking, lease: first)
        let retired = before.detach(first)
        #expect(retired && returned.accepts(restored.lease))
        let owner = restored.lease.owner
        model.beginSearchViewportSettlement(owner: owner, layout: viewportLayout, delay: .seconds(30))
        returned.phaseChanged(.tracking, lease: restored.lease)
        model.rememberSearchViewport(offset: 610, layout: viewportLayout, owner: owner, visibleID: leading)
        model.searchViewportVisibilityChanged([leading], owner: owner)
        returned.phaseChanged(.interacting, lease: restored.lease)
        returned.phaseChanged(.idle, lease: first)
        #expect(returned.phase == .interacting)
        model.rememberSearchViewport(offset: 690, layout: viewportLayout, owner: owner, visibleID: leading, isUserScrolling: true)
        model.searchViewportVisibilityChanged(visible, owner: owner, isUserScrolling: true)
        try await waitUntil { model.currentPage == 2 && !model.isLoadingMore }
        #expect(model.searchViewportBookmark?.offset == 690)
        #expect(await provider.requests.map(\.page) == [1, 2])
    }
    #endif

    enum InFlightVisibility: CaseIterable, Sendable {
        case freshTail, unchangedTail, retreat, unsettled, remount, covered, failure
    }

    @Test(arguments: InFlightVisibility.allCases)
    func aPageInFlightRetainsOnlyFreshCurrentTailDemand(_ visibility: InFlightVisibility) async throws {
        try await checkHeldSortedPage(feed: .title, visibility: visibility)
    }

    @Test func sortedGenreAlsoContinuesFromFreshTailDemandDuringAPage() async throws {
        try await checkHeldSortedPage(feed: .genre, visibility: .freshTail)
    }

    @Test(arguments: [false, true])
    func aReorderedViewportDoesNotRequestAnotherPageAfterReturn(whileLoading: Bool) async throws {
        let provider = Provider(pages: [1: Array(201..<221), 2: [101], 3: [102], 4: [103]],
            totalPages: 4, gatedPage: 2, titles: [101: "A Light", 102: "Abacus Light", 103: "Acorn Light"])
        defer { Task { await provider.releasePage() } }
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        model.sortOption = .titleAsc
        try start(.title, model: model)
        try await waitUntil { model.results.count == 20 && !model.isSearching }
        let visible = model.results.suffix(2).map(\.id)
        let savedAnchor = try #require(visible.first)
        let tail = try #require(visible.last)

        let beforePlayback = UUID()
        _ = model.attachSearchViewport(owner: beforePlayback, layout: viewportLayout)
        model.rememberSearchViewport(offset: 620, layout: viewportLayout, owner: beforePlayback, visibleID: savedAnchor)
        model.detachSearchViewport(owner: beforePlayback)
        model.cancelInFlightWork()
        let returned = UUID()
        #expect(model.attachSearchViewport(owner: returned, layout: viewportLayout) == .point(620))
        model.searchViewportVisibilityChanged(visible, owner: returned)
        try await waitUntil { await provider.requests.map(\.page) == [1, 2] }

        if whileLoading { model.searchViewportVisibilityChanged([tail, savedAnchor, tail], owner: returned) }
        await provider.releasePage()
        try await waitUntil { !model.isLoadingMore }
        if !whileLoading {
            model.searchViewportVisibilityChanged(visible, owner: returned)
            try await waitUntil { !model.isLoadingMore }
        }
        let stationaryRequests = await provider.requests.map(\.page)
        print("QA_SEARCH_STATIONARY_TAIL_\(whileLoading)=\(stationaryRequests)")
        try #require(stationaryRequests == [1, 2])
        #expect(model.searchViewportBookmark?.offset == 620 && model.visibleResultID == savedAnchor)
        #expect(model.results.first?.id == "movie-tmdb-101" && model.results.count == 21)

        // A genuine change in visible rows is a new request, even when the
        // same final poster is still visible. Never block ordinary scrolling.
        model.searchViewportVisibilityChanged([tail], owner: returned, isUserScrolling: true)
        try await waitUntil { model.currentPage == 3 && !model.isLoadingMore }
        model.searchViewportVisibilityChanged([tail], owner: returned)
        #expect(!model.isLoadingMore && model.results.count == 22)
        #expect(await provider.requests.map(\.page) == [1, 2, 3])
    }

    @Test(arguments: [Feed.title, .genre], [false, true])
    func passiveNarrowingDoesNotSpendAnotherPageAtTheServedTail(_ feed: Feed, beforeReply: Bool) async throws {
        try await checkNarrowedTail(feed, beforeReply: beforeReply, isUserScrolling: false)
    }

    @Test func aDragDuringTheHeldPageCanStillDemandItsNarrowedTail() async throws {
        try await checkNarrowedTail(.title, beforeReply: true, isUserScrolling: true)
    }

    private func checkNarrowedTail(_ feed: Feed, beforeReply: Bool, isUserScrolling: Bool) async throws {
        let provider = Provider(pages: [1: Array(201..<221), 2: [101], 3: [102]],
            totalPages: 3, gatedPage: 2, titles: [101: "A Light", 102: "Abacus Light"])
        defer { Task { await provider.releasePage() } }
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        model.sortOption = .titleAsc
        try start(feed, model: model)
        try await waitUntil { model.results.count == 20 && !model.isSearching }
        let visible = model.results.suffix(3).map(\.id)
        let anchor = try #require(visible.first)
        let narrowed = Array(visible.suffix(2))
        let original = UUID()
        _ = model.attachSearchViewport(owner: original, layout: viewportLayout)
        model.rememberSearchViewport(offset: 620, layout: viewportLayout, owner: original, visibleID: anchor)
        model.searchViewportVisibilityChanged(visible, owner: original)
        try await waitUntil { await provider.requests.map(\.page) == [1, 2] }
        if beforeReply {
            model.searchViewportVisibilityChanged(narrowed, owner: original, isUserScrolling: isUserScrolling)
        }
        await provider.releasePage()
        try await waitUntil { !model.isLoadingMore }
        if !beforeReply {
            model.detachSearchViewport(owner: original)
            model.cancelInFlightWork()
            model.restoreAfterNavigation(configuration: MetadataProviderConfiguration())
            let returned = UUID()
            _ = model.attachSearchViewport(owner: returned, layout: viewportLayout)
            // Clearing or narrowing layout samples does not mean the viewer
            // moved the grid. The first new settled sample is still the old tail.
            model.searchViewportVisibilityChanged([], owner: returned, isSettled: false)
            model.searchViewportVisibilityChanged(narrowed, owner: returned)
            try await waitUntil { !model.isLoadingMore }
        }
        let requests = await provider.requests.map(\.page)
        if isUserScrolling {
            #expect(requests == [1, 2, 3])
            #expect(model.results.count == 22 && model.currentPage == 3)
            return
        }
        try #require(requests == [1, 2])
        #expect(model.results.count == 21 && model.currentPage == 2)
        #expect(model.searchViewportBookmark?.offset == 620)

        model.loadMore()
        try await waitUntil { model.currentPage == 3 && !model.isLoadingMore }
        #expect(await provider.requests.map(\.page) == [1, 2, 3])
    }

    @Test(arguments: [Feed.title, .genre], [false, true])
    func aHeldSortedPageRestoresTheSamePosterWhenItMovesTheSavedRow(_ feed: Feed, insertsAhead: Bool) async throws {
        // At this width four new posters fill an entire row, so reusing
        // the same y offset would land on a different set of movies.
        let incoming = Array(101...104)
        let incomingTitles = Dictionary(uniqueKeysWithValues: incoming.map {
            ($0, "\(insertsAhead ? "A" : "Z") Light \($0)")
        })
        let provider = Provider(pages: [1: Array(201..<221), 2: incoming, 3: [105]],
                                totalPages: 3, gatedPage: 2, titles: incomingTitles)
        defer { Task { await provider.releasePage() } }
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        model.sortOption = .titleAsc
        try start(feed, model: model)
        try await waitUntil { model.results.count == 20 && !model.isSearching }
        let visible = model.results.suffix(2).map(\.id)
        let anchor = try #require(visible.first)
        var layout = viewportLayout
        layout.gridOrigin = 210
        let first = UUID()
        _ = model.attachSearchViewport(owner: first, layout: layout)
        model.rememberSearchViewport(offset: 620, layout: layout, owner: first, visibleID: anchor)
        model.searchViewportVisibilityChanged(visible, owner: first)
        try await waitUntil { await provider.requests.map(\.page) == [1, 2] }

        model.detachSearchViewport(owner: first)
        await provider.releasePage()
        try await waitUntil { !model.isLoadingMore && model.currentPage == 2 }
        #expect(model.results.firstIndex { $0.id == anchor } == (insertsAhead ? 22 : 18))
        #expect(model.searchViewportBookmark?.offset == 620)
        let originalTarget: SearchViewportTarget = insertsAhead ? .result(anchor) : .point(620)
        let returned = UUID()
        #expect(model.attachSearchViewport(owner: returned, layout: layout) == originalTarget)
        model.searchViewportVisibilityChanged(visible, owner: returned)
        #expect(await provider.requests.map(\.page) == [1, 2])
        #expect(!model.isLoadingMore)

        // After SwiftUI has a real sample in the new grid, use that point,
        // rather than jumping to the top of the poster on every return.
        if insertsAhead {
            model.beginSearchViewportSettlement(owner: returned, layout: layout, delay: .zero, restoringResultID: anchor)
        }
        model.rememberSearchViewport(offset: 840, layout: layout, owner: returned, visibleID: anchor)
        if insertsAhead {
            model.searchViewportVisibilityChanged(Array(visible.reversed()), owner: returned)
            try await waitUntil { model.searchViewportBookmark?.offset == 840 }
        }
        model.detachSearchViewport(owner: returned)
        #expect(model.attachSearchViewport(owner: UUID(), layout: layout) == .point(840))
        #expect(model.searchViewportBookmark?.visibleID == anchor)
    }

    @Test(arguments: [Feed.title, .genre], [false, true])
    func passiveReflowCannotReplaceTheDisplacedPosterBeforePlayback(_ feed: Feed, geometryFirst: Bool) async throws {
        let incoming = Array(101...104)
        let provider = Provider(pages: [1: Array(201..<221), 2: incoming], totalPages: 2,
            gatedPage: 2, titles: Dictionary(uniqueKeysWithValues: incoming.map { ($0, "A Light \($0)") }))
        defer { Task { await provider.releasePage() } }
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        model.sortOption = .titleAsc
        try start(feed, model: model)
        try await waitUntil { model.results.count == 20 && !model.isSearching }
        let oldRows = model.results.suffix(2).map(\.id)
        let anchor = try #require(oldRows.first)
        let owner = UUID()
        var layout = viewportLayout
        layout.gridOrigin = 210
        _ = model.attachSearchViewport(owner: owner, layout: layout)
        model.rememberSearchViewport(offset: 620, layout: layout, owner: owner, visibleID: anchor)
        model.searchViewportVisibilityChanged(oldRows, owner: owner)
        try await waitUntil { await provider.requests.map(\.page) == [1, 2] }
        await provider.releasePage()
        try await waitUntil { model.currentPage == 2 && !model.isLoadingMore }
        try #require(model.searchViewportBookmark?.gridOrderChanged == true)
        let replacementAtOldPoint = model.results[18].id
        try #require(replacementAtOldPoint != anchor)

        // Layout can deliver a content-height update with old geometry;
        // visible IDs can arrive in either order around that callback.
        if geometryFirst {
            model.rememberSearchViewport(offset: 620, layout: layout, owner: owner, visibleID: anchor)
            model.searchViewportVisibilityChanged([replacementAtOldPoint], owner: owner)
        } else {
            model.searchViewportVisibilityChanged([replacementAtOldPoint], owner: owner)
            model.rememberSearchViewport(offset: 622, layout: layout, owner: owner, visibleID: replacementAtOldPoint)
        }
        model.detachSearchViewport(owner: owner)
        let returned = UUID()
        #expect(model.attachSearchViewport(owner: returned, layout: layout) == .result(anchor))
        #expect(model.searchViewportBookmark?.visibleNeighbors == oldRows)
        #expect(model.searchViewportBookmark?.offset == 620)
        #expect(await provider.requests.map(\.page) == [1, 2])
    }

    enum RestoreSampleFault: String, CaseIterable { case missingPositionID, notVisible, catalogChanged }

    @Test(arguments: RestoreSampleFault.allCases)
    func restoreGeometryNeedsTheRequestedVisiblePosterAndViewerScrollingCanTakeOver(fault: RestoreSampleFault) async throws {
        let provider = Provider(pages: [1: Array(201..<221), 2: [101]], totalPages: 2, titles: [101: "A Light"])
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        model.sortOption = .titleAsc
        try start(.title, model: model)
        try await waitUntil { model.results.count == 20 && !model.isSearching }
        let anchor = try #require(model.results.last?.id)
        let owner = UUID()
        _ = model.attachSearchViewport(owner: owner, layout: viewportLayout)
        model.rememberSearchViewport(offset: 620, layout: viewportLayout, owner: owner, visibleID: anchor)
        model.loadMore()
        try await waitUntil { model.currentPage == 2 && !model.isLoadingMore }
        let other = model.results[19].id
        try #require(other != anchor)
        let returned = UUID()
        #expect(model.attachSearchViewport(owner: returned, layout: viewportLayout) == .result(anchor))
        model.beginSearchViewportSettlement(owner: returned, layout: viewportLayout, delay: .zero, restoringResultID: anchor)
        if fault == .catalogChanged {
            // A newer publication can make even a matching pair obsolete.
            model.results.append(.init(id: "movie-tmdb-999", type: .movie, title: "Later delivery"))
        }
        // Neither the position command nor mere visibility establishes the
        // new point without corroboration from the same grid.
        model.rememberSearchViewport(offset: 950, layout: viewportLayout, owner: returned,
                                     visibleID: fault == .missingPositionID ? other : anchor)
        model.searchViewportVisibilityChanged([fault == .notVisible ? other : anchor], owner: returned)
        try await Task.sleep(for: .milliseconds(20))
        #expect(model.searchViewportBookmark?.gridOrderChanged == true)
        #expect(model.searchViewportBookmark?.visibleID == anchor)

        model.rememberSearchViewport(offset: 620, layout: viewportLayout, owner: returned,
                                     visibleID: other, isUserScrolling: true)
        #expect(model.searchViewportBookmark?.gridOrderChanged == true)
        model.rememberSearchViewport(offset: 725, layout: viewportLayout, owner: returned,
                                     visibleID: other, isUserScrolling: true)
        try #require(model.searchViewportBookmark?.gridOrderChanged == false)
        #expect(model.searchViewportBookmark?.visibleID == other)
        model.detachSearchViewport(owner: returned)
        #expect(model.attachSearchViewport(owner: UUID(), layout: viewportLayout) == .point(725))
        #expect(await provider.requests.map(\.page) == [1, 2])
    }

    @Test(arguments: [Feed.title, .genre], [false, true])
    func returningToAnAlreadyServedTailDoesNotPageUntilNewDemand(_ feed: Feed, manual: Bool) async throws {
        let provider = Provider(pages: [1: Array(201..<221), 2: [101], 3: [102]],
            totalPages: 3, titles: [101: "A Light", 102: "Abacus Light"])
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        model.sortOption = .titleAsc
        try start(feed, model: model)
        try await waitUntil { model.results.count == 20 && !model.isSearching }
        let visible = model.results.suffix(2).map(\.id)
        let anchor = try #require(visible.first)
        let original = UUID()
        _ = model.attachSearchViewport(owner: original, layout: viewportLayout)
        model.rememberSearchViewport(offset: 620, layout: viewportLayout, owner: original, visibleID: anchor)
        model.searchViewportVisibilityChanged(visible, owner: original)
        try await waitUntil { model.currentPage == 2 && !model.isLoadingMore }
        #expect(model.results.suffix(2).map(\.id) == visible)

        model.detachSearchViewport(owner: original)
        model.cancelInFlightWork()
        model.restoreAfterNavigation(configuration: MetadataProviderConfiguration())
        let returned = UUID()
        #expect(model.attachSearchViewport(owner: returned, layout: viewportLayout) == .result(anchor))
        model.beginSearchViewportSettlement(owner: returned, layout: viewportLayout, delay: .seconds(5))
        model.interruptSearchViewportSettlement(owner: returned)
        model.rememberSearchViewport(offset: 620, layout: viewportLayout, owner: returned, visibleID: anchor)
        model.searchViewportVisibilityChanged(visible + [anchor], owner: returned)
        model.finishSearchViewportInteraction(owner: returned)
        try #require(!model.isLoadingMore)
        #expect(model.currentPage == 2 && model.results.count == 21)
        #expect(model.searchViewportBookmark?.offset == 620 && model.visibleResultID == anchor)
        #expect(await provider.requests.map(\.page) == [1, 2])

        if manual {
            model.loadMore()
        } else {
            // Scroll away and return to the same tail in this visit. This is
            // new demand even though it lands on the previously served IDs.
            model.searchViewportVisibilityChanged([try #require(model.results.first?.id)], owner: returned)
            model.searchViewportVisibilityChanged(visible, owner: returned)
        }
        try await waitUntil { model.currentPage == 3 && !model.isLoadingMore }
        #expect(await provider.requests.map(\.page) == [1, 2, 3])
    }

    @Test func aPageCanceledDuringPlaybackCanRestartAtTheSameTail() async throws {
        let provider = Provider(pages: [1: Array(201..<221), 2: [101]], totalPages: 3, gatedPage: 2,
                                titles: [101: "A Light"])
        defer { Task { await provider.releasePage() } }
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        model.sortOption = .titleAsc
        try start(.title, model: model)
        try await waitUntil { model.results.count == 20 && !model.isSearching }
        let visible = model.results.suffix(2).map(\.id)
        let original = UUID()
        _ = model.attachSearchViewport(owner: original, layout: viewportLayout)
        model.searchViewportVisibilityChanged(visible, owner: original)
        try await waitUntil { await provider.requests.map(\.page) == [1, 2] }
        model.detachSearchViewport(owner: original)
        model.cancelInFlightWork()
        await provider.releasePage()
        try await waitUntil { await provider.didDeliverCancelledPage }
        #expect(model.currentPage == 1 && model.results.count == 20)

        let returned = UUID()
        _ = model.attachSearchViewport(owner: returned, layout: viewportLayout)
        model.searchViewportVisibilityChanged(visible, owner: returned)
        try await waitUntil { model.currentPage == 2 && !model.isLoadingMore }
        #expect(model.results.first?.id == "movie-tmdb-101" && model.results.count == 21)
        #expect(await provider.requests.map(\.page) == [1, 2, 2])
    }

    private func checkHeldSortedPage(feed: Feed, visibility: InFlightVisibility) async throws {
        // New pages sort ahead of this viewport, so the tail IDs do not
        // change after delivery. There is no second visibility callback.
        let pageOne = Array(201..<221)
        let provider = Provider(pages: [1: pageOne, 2: [101], 3: [102], 4: [103]], totalPages: 4,
                                failOncePage: visibility == .failure ? 2 : nil, gatedPage: 2,
                                titles: [101: "A Light", 102: "Abacus Light", 103: "Acorn Light"])
        defer { Task { await provider.releasePage() } }
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        model.sortOption = .titleAsc
        try start(feed, model: model)
        try await waitUntil { model.results.count == pageOne.count && !model.isSearching }
        let first = try #require(model.results.first?.id)
        let tail = try #require(model.results.last?.id)
        #expect(!model.shouldTriggerPagination(for: first))
        #expect(model.shouldTriggerPagination(for: tail))

        let original = UUID()
        _ = model.attachSearchViewport(owner: original, layout: viewportLayout)
        model.rememberSearchViewport(offset: 620, layout: viewportLayout, owner: original, visibleID: first)
        model.detachSearchViewport(owner: original)
        model.cancelInFlightWork()
        let owner = UUID()
        #expect(model.attachSearchViewport(owner: owner, layout: viewportLayout) == .point(620))

        if visibility == .unchangedTail {
            model.searchViewportVisibilityChanged([tail], owner: owner)
        } else {
            model.searchViewportVisibilityChanged([first], owner: owner)
            model.loadMore()
        }
        try await waitUntil { await provider.requests.map(\.page) == [1, 2] }
        #expect(model.isLoadingMore)
        model.searchViewportVisibilityChanged([tail], owner: owner)
        switch visibility {
        case .retreat: model.searchViewportVisibilityChanged([first], owner: owner)
        case .unsettled: model.searchViewportVisibilityChanged([tail], owner: owner, isSettled: false)
        case .covered: model.setSearchViewportPagingAllowed(false, owner: owner)
        case .remount:
            _ = model.attachSearchViewport(owner: UUID(), layout: viewportLayout)
            model.searchViewportVisibilityChanged([tail], owner: owner)
        default: break
        }

        await provider.releasePage()
        try await waitUntil { !model.isLoadingMore }
        let expectedPages = visibility == .freshTail ? [1, 2, 3] : [1, 2]
        #expect(await provider.requests.map(\.page) == expectedPages)
        #expect(model.currentPage == (visibility == .failure ? 1 : expectedPages.count))
        #expect(model.results.last?.id == tail && model.hasMore)
        #expect(model.searchViewportBookmark?.offset == 620)
        if visibility == .failure {
            #expect(model.paginationError != nil)
            #expect(model.results.count == 20)
        } else {
            let expectedInsertions = visibility == .freshTail ? ["movie-tmdb-101", "movie-tmdb-102"] : ["movie-tmdb-101"]
            #expect(model.results.prefix(expectedInsertions.count).map(\.id) == expectedInsertions)
            #expect(model.results.count == 20 + expectedInsertions.count)
        }
    }

    @Test func aVisibleTailAfterRestorationCanStillLoadAndTransientVisibilityCannot() async throws {
        let provider = visiblePageProvider()
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        try start(.title, model: model)
        try await waitUntil { model.results.count == 20 && !model.isSearching }
        let tail = try #require(model.results.last?.id)
        let old = UUID()
        _ = model.attachSearchViewport(owner: old, layout: viewportLayout)
        model.rememberSearchViewport(offset: 250, layout: viewportLayout, owner: old, visibleID: tail)
        model.detachSearchViewport(owner: old)
        let owner = UUID()
        #expect(model.attachSearchViewport(owner: owner, layout: viewportLayout) == .point(250))
        model.searchViewportVisibilityChanged([tail], owner: owner, isSettled: false)
        #expect(!model.isLoadingMore && model.currentPage == 1)
        #expect(await provider.requests.map(\.page) == [1])
        model.searchViewportVisibilityChanged([tail], owner: owner, isSettled: true)
        try await waitUntil { model.currentPage == 2 && !model.isLoadingMore }
        #expect(await provider.requests.map(\.page) == [1, 2])
        #expect(model.searchViewportBookmark?.offset == 250)
    }

    @Test(arguments: [false, true])
    func returnOnlySettlesGeometryAndDemandFromTheDeliveredRows(newGeometry: Bool) async throws {
        let provider = visiblePageProvider()
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        try start(.title, model: model)
        try await waitUntil { model.results.count == 20 && !model.isSearching }
        let tail = try #require(model.results.last?.id)
        let original = UUID(), returned = UUID()
        _ = model.attachSearchViewport(owner: original, layout: viewportLayout)
        model.rememberSearchViewport(offset: 900, layout: viewportLayout, owner: original, visibleID: tail)
        model.detachSearchViewport(owner: original)
        #expect(model.attachSearchViewport(owner: returned, layout: viewportLayout) == .point(900))

        var corrections: [CGFloat] = []
        model.beginSearchViewportSettlement(owner: returned, layout: viewportLayout, delay: .zero) {
            corrections.append($0)
        }
        model.rememberSearchViewport(offset: 720, layout: viewportLayout, owner: returned, visibleID: tail)
        model.searchViewportVisibilityChanged([tail], owner: returned)

        // A later catalog publication changes what the ScrollView is laying
        // out before its pending correction or visible-tail demand is used.
        // The tail ID still exists, so ID membership alone cannot reject it.
        model.results.swapAt(0, 1)
        let first = try #require(model.results.first?.id)
        if newGeometry {
            // A fresh point can arrive before the new row visibility report.
            model.rememberSearchViewport(offset: 510, layout: viewportLayout, owner: returned, visibleID: first)
        }

        try await Task.sleep(for: .milliseconds(40))
        #expect(model.searchViewportBookmark?.offset == (newGeometry ? 510 : 900))
        #expect(model.searchViewportBookmark?.visibleID == (newGeometry ? first : tail))
        #expect(corrections == (newGeometry ? [510] : []))
        #expect(!model.isLoadingMore)
        #expect(await provider.requests.map(\.page) == [1])

        // Only the next real visibility report can page from this tail.
        model.searchViewportVisibilityChanged([tail], owner: returned)
        try await waitUntil { model.currentPage == 2 && !model.isLoadingMore }
        #expect(await provider.requests.map(\.page) == [1, 2])
    }

    @Test func aLateRenderedCallbackCannotReplaceFreshReturnSamples() async throws {
        let provider = visiblePageProvider()
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        try start(.title, model: model)
        try await waitUntil { model.results.count == 20 && !model.isSearching }
        let tail = try #require(model.results.last?.id)
        let original = UUID(), returned = UUID()
        _ = model.attachSearchViewport(owner: original, layout: viewportLayout)
        model.rememberSearchViewport(offset: 900, layout: viewportLayout, owner: original, visibleID: tail)
        model.detachSearchViewport(owner: original)
        #expect(model.attachSearchViewport(owner: returned, layout: viewportLayout) == .point(900))
        var corrections: [CGFloat] = []
        model.beginSearchViewportSettlement(owner: returned, layout: viewportLayout, delay: .zero) {
            corrections.append($0)
        }

        let retired = model.resultsRevision
        model.results.swapAt(0, 1)
        let current = model.resultsRevision
        try #require(current != retired)
        let first = try #require(model.results.first?.id)
        model.rememberSearchViewport(offset: 510, layout: viewportLayout, owner: returned, visibleID: first, publication: current)
        model.searchViewportVisibilityChanged([first], owner: returned, publication: current)
        model.rememberSearchViewport(offset: 720, layout: viewportLayout, owner: returned, visibleID: tail, publication: retired)
        model.searchViewportVisibilityChanged([tail], owner: returned, publication: retired)

        try await waitUntil { corrections == [510] }
        #expect(model.searchViewportBookmark?.visibleID == first)
        #expect(model.searchViewportBookmark?.offset == 510)
        #expect(await provider.requests.map(\.page) == [1])

        model.searchViewportVisibilityChanged([tail], owner: returned, publication: retired)
        #expect(!model.isLoadingMore)
        model.searchViewportVisibilityChanged([tail], owner: returned, publication: current)
        try await waitUntil { model.currentPage == 2 && !model.isLoadingMore }
        #expect(await provider.requests.map(\.page) == [1, 2])
    }

    @Test func aRestoredTailSettlesWithoutAnotherScrollEvent() async throws {
        let provider = visiblePageProvider()
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        try start(.title, model: model)
        try await waitUntil { model.results.count == 20 && !model.isSearching }
        let tail = try #require(model.results.last?.id)
        let initial = UUID()
        _ = model.attachSearchViewport(owner: initial, layout: viewportLayout)
        model.rememberSearchViewport(offset: 900, layout: viewportLayout, owner: initial, visibleID: tail)

        let restored = UUID()
        #expect(model.attachSearchViewport(owner: restored, layout: viewportLayout) == .point(900))
        var pinnedOffset: CGFloat?
        model.beginSearchViewportSettlement(owner: restored, layout: viewportLayout, delay: .zero) {
            pinnedOffset = $0
            #expect(!model.isLoadingMore)
        }
        // SwiftUI clamped the target against the new viewport. No geometry
        // or visibility callback follows these two real observations.
        model.rememberSearchViewport(offset: 720, layout: viewportLayout, owner: restored, visibleID: tail)
        model.searchViewportVisibilityChanged([tail], owner: restored)
        #expect(!model.isLoadingMore && model.searchViewportBookmark?.offset == 900)

        try await waitUntil { model.currentPage == 2 && !model.isLoadingMore }
        #expect(model.searchViewportBookmark?.offset == 720 && pinnedOffset == 720)
        #expect(await provider.requests.map(\.page) == [1, 2])
    }

    @Test func aTailSeenOnlyDuringReflowIsNotPaginationDemand() async throws {
        let provider = visiblePageProvider()
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        try start(.title, model: model)
        try await waitUntil { model.results.count == 20 && !model.isSearching }
        let first = try #require(model.results.first?.id)
        let tail = try #require(model.results.last?.id)
        let initial = UUID()
        _ = model.attachSearchViewport(owner: initial, layout: viewportLayout)
        model.rememberSearchViewport(offset: 400, layout: viewportLayout, owner: initial, visibleID: first)

        let reflowed = SearchViewportLayout(width: 640, posterWidth: 172, spacing: 12, textSize: "large", spotlightID: nil)
        let owner = UUID()
        #expect(model.attachSearchViewport(owner: owner, layout: reflowed) == .result(first))
        model.beginSearchViewportSettlement(owner: owner, layout: reflowed, delay: .zero)
        model.rememberSearchViewport(offset: 500, layout: reflowed, owner: owner, visibleID: tail)
        model.searchViewportVisibilityChanged([tail], owner: owner)
        model.rememberSearchViewport(offset: 180, layout: reflowed, owner: owner, visibleID: first)
        model.searchViewportVisibilityChanged([first], owner: owner)

        try await waitUntil { model.searchViewportBookmark?.layout == reflowed }
        #expect(model.searchViewportBookmark?.offset == 180 && model.visibleResultID == first)
        #expect(!model.isLoadingMore && model.currentPage == 1)
        #expect(await provider.requests.map(\.page) == [1])
    }

    @Test(arguments: Feed.allCases)
    func anInterruptedRestoreCanPageAtTheSameVisibleTailOnceIdle(feed: Feed) async throws {
        let provider = visiblePageProvider()
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        try start(feed, model: model)
        try await waitUntil { model.results.count == 20 && !model.isSearching }
        let tail = try #require(model.results.last?.id)
        let original = UUID()
        _ = model.attachSearchViewport(owner: original, layout: viewportLayout)
        model.rememberSearchViewport(offset: 900, layout: viewportLayout, owner: original, visibleID: tail)
        model.detachSearchViewport(owner: original)
        let returned = UUID()
        #expect(model.attachSearchViewport(owner: returned, layout: viewportLayout) == .point(900))
        let trigger = model.scrollToTopTrigger
        var corrections = 0
        model.beginSearchViewportSettlement(owner: returned, layout: viewportLayout, delay: .milliseconds(10)) { _ in
            corrections += 1
        }
        model.rememberSearchViewport(offset: 720, layout: viewportLayout, owner: returned, visibleID: tail)
        model.searchViewportVisibilityChanged([tail], owner: returned)
        model.interruptSearchViewportSettlement(owner: returned)
        // A tiny nudge over the same cells does not yield a new visibility callback.
        try await Task.sleep(for: .milliseconds(30))
        #expect(!model.isLoadingMore && corrections == 0)
        #expect(await provider.requests.map(\.page) == [1])

        model.finishSearchViewportInteraction(owner: returned)
        model.finishSearchViewportInteraction(owner: returned)
        #expect(model.searchViewportBookmark?.offset == 720 && model.visibleResultID == tail)
        try await waitUntil { model.currentPage == 2 && !model.isLoadingMore }
        #expect(model.results.count == 40 && Set(model.results.map(\.id)).count == 40)
        #expect(model.scrollToTopTrigger == trigger && corrections == 0)
        #expect(await provider.requests.map(\.page) == [1, 2])
    }

    @Test(arguments: [false, true])
    func firstTouchHoldsReturnCorrectionUntilReleaseOrRealScroll(drags: Bool) async throws {
        let provider = visiblePageProvider()
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        try start(.title, model: model)
        try await waitUntil { model.results.count == 20 && !model.isSearching }
        let first = try #require(model.results.first?.id)
        let tail = try #require(model.results.last?.id)
        let initial = UUID()
        _ = model.attachSearchViewport(owner: initial, layout: viewportLayout)
        model.rememberSearchViewport(offset: 900, layout: viewportLayout, owner: initial, visibleID: tail)
        model.detachSearchViewport(owner: initial)

        let returned = UUID()
        #expect(model.attachSearchViewport(owner: returned, layout: viewportLayout) == .point(900))
        var corrections: [CGFloat] = []
        model.beginSearchViewportSettlement(owner: returned, layout: viewportLayout, delay: .milliseconds(20)) {
            corrections.append($0)
        }
        let observed = drags ? first : tail
        let offset: CGFloat = drags ? 180 : 720
        model.rememberSearchViewport(offset: offset, layout: viewportLayout, owner: returned, visibleID: observed)
        model.searchViewportVisibilityChanged([observed], owner: returned)
        #if !VPSTUDIO_SEARCH_TRACKING_BEFORE
        model.pauseSearchViewportSettlementForTracking(owner: returned)
        #endif

        // SwiftUI can be tracking the viewer's first touch without any drag.
        // It is not safe to amend a clamped scroll request at this point.
        try await Task.sleep(for: .milliseconds(90))
        try #require(corrections.isEmpty, "Return correction ran during the first touch.")
        #expect(model.searchViewportBookmark?.offset == 900)
        #expect(await provider.requests.map(\.page) == [1])

        if drags {
            model.interruptSearchViewportSettlement(owner: returned)
            model.rememberSearchViewport(offset: 710, layout: viewportLayout, owner: returned, visibleID: tail)
            model.searchViewportVisibilityChanged([tail], owner: returned)
            try #require(model.isLoadingMore, "A real scroll to new rows needn't wait for idle.")
        } else {
            model.finishSearchViewportInteraction(owner: returned)
            #expect(corrections.isEmpty && !model.isLoadingMore, "The touch itself isn't page demand.")
        }
        try await waitUntil { model.currentPage == 2 && !model.isLoadingMore }
        #expect(await provider.requests.map(\.page) == [1, 2])
        #expect(corrections == (drags ? [] : [720]))
        #expect(model.searchViewportBookmark?.offset == (drags ? 710 : 720))
    }

    @Test(arguments: [false, true])
    func scrollingToNewRowsAfterRestoreDoesNotWaitForIdle(geometryArrivesFirst: Bool) async throws {
        let provider = visiblePageProvider()
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        try start(.title, model: model)
        try await waitUntil { model.results.count == 20 && !model.isSearching }
        let first = try #require(model.results.first?.id)
        let tail = try #require(model.results.last?.id)
        let original = UUID()
        _ = model.attachSearchViewport(owner: original, layout: viewportLayout)
        model.rememberSearchViewport(offset: 240, layout: viewportLayout, owner: original, visibleID: first)
        model.detachSearchViewport(owner: original)
        model.cancelInFlightWork()

        let returned = UUID()
        #expect(model.attachSearchViewport(owner: returned, layout: viewportLayout) == .point(240))
        var corrections = 0
        model.beginSearchViewportSettlement(owner: returned, layout: viewportLayout, delay: .seconds(5)) { _ in
            corrections += 1
        }
        model.rememberSearchViewport(offset: 240, layout: viewportLayout, owner: returned, visibleID: first)
        model.searchViewportVisibilityChanged([first], owner: returned)
        model.interruptSearchViewportSettlement(owner: returned)

        // Either callback can arrive first. A changed target set by itself
        // could still just be layout; don't page until geometry also moves.
        if geometryArrivesFirst {
            model.rememberSearchViewport(offset: 720, layout: viewportLayout, owner: returned, visibleID: tail)
        } else {
            model.rememberSearchViewport(offset: 241, layout: viewportLayout, owner: returned, visibleID: first)
            model.searchViewportVisibilityChanged([tail], owner: returned)
        }
        #expect(!model.isLoadingMore && model.currentPage == 1)
        #expect(await provider.requests.map(\.page) == [1])
        if geometryArrivesFirst {
            model.searchViewportVisibilityChanged([tail], owner: returned)
        } else {
            model.rememberSearchViewport(offset: 720, layout: viewportLayout, owner: returned, visibleID: tail)
        }

        // No phase change to idle and no timer release before this demand.
        try #require(model.isLoadingMore)
        try await waitUntil { model.currentPage == 2 && !model.isLoadingMore }
        model.finishSearchViewportInteraction(owner: returned)
        #expect(model.searchViewportBookmark?.offset == 720 && model.visibleResultID == tail)
        #expect(model.results.count == 40 && corrections == 0)
        #expect(await provider.requests.map(\.page) == [1, 2])
    }

    @Test(arguments: Feed.allCases, [false, true])
    func aPageArrivingDuringTheReturnDragDoesNotHoldTheNextTailUntilIdle(feed: Feed, geometryFirst: Bool) async throws {
        let provider = Provider(pages: [1: Array(101..<121), 2: Array(201..<221), 3: Array(301..<321)],
                                totalPages: 3, gatedPage: 2)
        defer { Task { await provider.releasePage() } }
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        try start(feed, model: model)
        try await waitUntil { model.results.count == 20 && !model.isSearching }
        let input = SearchViewportTrackingSession.Input(model: ObjectIdentifier(model), layout: viewportLayout)
        let session = SearchViewportTrackingSession()
        let original = try #require(session.attach(model: model, input: input, replacing: nil, allowsPaging: true)).lease
        let anchor = model.results[18].id
        model.rememberSearchViewport(offset: 900, layout: viewportLayout, owner: original.owner, visibleID: anchor)
        model.searchViewportVisibilityChanged([anchor], owner: original.owner)
        try await waitUntil { await provider.requests.map(\.page) == [1, 2] }
        let retired = model.resultsRevision
        try #require(session.detach(original))

        let restored = try #require(session.attach(model: model, input: input, replacing: nil, allowsPaging: true))
        try #require(restored.target == .point(900))
        let owner = restored.lease.owner
        var corrections = 0
        model.beginSearchViewportSettlement(owner: owner, layout: viewportLayout, delay: .seconds(10)) { _ in
            corrections += 1
        }
        model.rememberSearchViewport(offset: 900, layout: viewportLayout, owner: owner, visibleID: anchor)
        model.searchViewportVisibilityChanged([anchor], owner: owner)
        session.phaseChanged(.interacting, lease: restored.lease)
        await provider.releasePage()
        try await waitUntil { model.currentPage == 2 && !model.isLoadingMore }
        let current = model.resultsRevision
        try #require(current != retired && model.results.count == 40)
        let tail = try #require(model.results.last?.id)

        func point(_ offset: CGFloat, _ id: String, revision: UInt64) {
            model.rememberSearchViewport(offset: offset, layout: viewportLayout, owner: owner, visibleID: id,
                                         isUserScrolling: true, publication: revision)
        }
        func rows(_ id: String, revision: UInt64) {
            model.searchViewportVisibilityChanged([id], owner: owner, isUserScrolling: true, publication: revision)
        }
        // The first new measurements may be a reflow. Later callbacks from
        // the pre-delivery surface must not wake the tail or pin the old row.
        if geometryFirst { point(930, anchor, revision: current) }
        rows(anchor, revision: current)
        if !geometryFirst { point(930, anchor, revision: current) }
        point(2_100, tail, revision: retired)
        rows(tail, revision: retired)
        session.phaseChanged(.decelerating, lease: restored.lease)
        if geometryFirst { point(2_100, tail, revision: current) }
        else { rows(tail, revision: current) }
        #expect(!model.isLoadingMore)
        #expect(await provider.requests.map(\.page) == [1, 2])
        if geometryFirst { rows(tail, revision: current) }
        else { point(2_100, tail, revision: current) }

        // No idle phase, retry, or timer. Fresh motion can fetch exactly once.
        try #require(model.isLoadingMore)
        session.phaseChanged(.idle, lease: restored.lease)
        try await waitUntil { model.currentPage == 3 && !model.isLoadingMore }
        #expect(model.searchViewportBookmark?.offset == 2_100 && model.searchViewportBookmark?.visibleID == tail)
        #expect(corrections == 0 && model.results.count == 60 && Set(model.results.map(\.id)).count == 60)
        #expect(await provider.requests.map(\.page) == [1, 2, 3])
    }

    @Test(arguments: [false, true])
    func firstGeometryFromARankedPageDuringReturnCannotMasqueradeAsADrag(viewerMoves: Bool) async throws {
        let incoming = Array(101...104)
        let provider = Provider(pages: [1: Array(201..<221), 2: incoming], totalPages: 2,
            gatedPage: 2, titles: Dictionary(uniqueKeysWithValues: incoming.map { ($0, "A Light \($0)") }))
        defer { Task { await provider.releasePage() } }
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        model.sortOption = .titleAsc
        try start(.title, model: model)
        try await waitUntil { model.results.count == 20 && !model.isSearching }
        let anchor = model.results[18].id
        let original = UUID(), returned = UUID()
        _ = model.attachSearchViewport(owner: original, layout: viewportLayout)
        model.rememberSearchViewport(offset: 620, layout: viewportLayout, owner: original, visibleID: anchor)
        model.searchViewportVisibilityChanged([anchor], owner: original)
        try await waitUntil { await provider.requests.map(\.page) == [1, 2] }
        model.detachSearchViewport(owner: original)
        _ = model.attachSearchViewport(owner: returned, layout: viewportLayout)
        model.beginSearchViewportSettlement(owner: returned, layout: viewportLayout, delay: .seconds(10))
        model.rememberSearchViewport(offset: 620, layout: viewportLayout, owner: returned, visibleID: anchor)
        model.searchViewportVisibilityChanged([anchor], owner: returned)
        model.interruptSearchViewportSettlement(owner: returned)
        await provider.releasePage()
        try await waitUntil { !model.isLoadingMore && model.currentPage == 2 }
        try #require(model.results[22].id == anchor)
        let displaced = model.results[18].id
        model.rememberSearchViewport(offset: 800, layout: viewportLayout, owner: returned, visibleID: displaced,
                                     isUserScrolling: true, publication: model.resultsRevision)
        model.searchViewportVisibilityChanged([displaced], owner: returned, isUserScrolling: true)
        if viewerMoves {
            let destination = model.results[9].id
            model.searchViewportVisibilityChanged([destination], owner: returned, isUserScrolling: true)
            model.rememberSearchViewport(offset: 400, layout: viewportLayout, owner: returned, visibleID: destination,
                                         isUserScrolling: true)
        }
        model.finishSearchViewportInteraction(owner: returned)
        model.detachSearchViewport(owner: returned)
        let target = model.attachSearchViewport(owner: UUID(), layout: viewportLayout)
        #expect(target == (viewerMoves ? .point(400) : .result(anchor)))
        #expect(model.searchViewportBookmark?.visibleID == (viewerMoves ? model.results[9].id : anchor))
        #expect(await provider.requests.map(\.page) == [1, 2])
    }

    @Test(arguments: [false, true])
    func eachNewGridRequiresFreshMotionAndTailEvidenceDuringTheSameReturnGesture(covered: Bool) async throws {
        let provider = visiblePageProvider()
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        try start(.title, model: model)
        try await waitUntil { model.results.count == 20 && !model.isSearching }
        let anchor = model.results[3].id
        let tail = model.results[19].id
        let owner = UUID()
        _ = model.attachSearchViewport(owner: owner, layout: viewportLayout)
        model.beginSearchViewportSettlement(owner: owner, layout: viewportLayout, delay: .seconds(10))
        model.rememberSearchViewport(offset: 480, layout: viewportLayout, owner: owner, visibleID: anchor)
        model.searchViewportVisibilityChanged([anchor], owner: owner)
        model.interruptSearchViewportSettlement(owner: owner)

        model.results.swapAt(0, 1)
        let earlier = model.resultsRevision
        model.rememberSearchViewport(offset: 702, layout: viewportLayout, owner: owner, visibleID: anchor, isUserScrolling: true)
        model.searchViewportVisibilityChanged([tail], owner: owner, isUserScrolling: true)
        model.rememberSearchViewport(offset: 704, layout: viewportLayout, owner: owner, visibleID: tail, isUserScrolling: true)
        #expect(!model.isLoadingMore)

        // The next grid reports movement but the old tail callback is not
        // valid here. A sheet must also withhold demand until uncovering.
        model.results.swapAt(0, 1)
        if covered { model.setSearchViewportPagingAllowed(false, owner: owner) }
        model.rememberSearchViewport(offset: 800, layout: viewportLayout, owner: owner, visibleID: anchor, isUserScrolling: true)
        model.searchViewportVisibilityChanged([anchor], owner: owner, isUserScrolling: true)
        model.rememberSearchViewport(offset: 970, layout: viewportLayout, owner: owner, visibleID: tail, isUserScrolling: true)
        model.searchViewportVisibilityChanged([tail], owner: owner, isUserScrolling: true, publication: earlier)
        #expect(!model.isLoadingMore)
        #expect(await provider.requests.map(\.page) == [1])
        model.searchViewportVisibilityChanged([tail], owner: owner, isUserScrolling: true)
        if covered {
            #expect(!model.isLoadingMore)
            model.setSearchViewportPagingAllowed(true, owner: owner)
        }
        try #require(model.isLoadingMore)
        model.finishSearchViewportInteraction(owner: owner)
        try await waitUntil { model.currentPage == 2 && !model.isLoadingMore }
        #expect(await provider.requests.map(\.page) == [1, 2])
    }

    enum TakeoverOutcome: CaseIterable, Sendable { case awayFromTail, unsettledSignal, staleSurface }

    @Test(arguments: TakeoverOutcome.allCases)
    func anInterruptedRestoreDoesNotPageFromAnObsoleteTail(_ outcome: TakeoverOutcome) async throws {
        let provider = visiblePageProvider()
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        try start(.title, model: model)
        try await waitUntil { model.results.count == 20 && !model.isSearching }
        let first = try #require(model.results.first?.id)
        let tail = try #require(model.results.last?.id)
        let returned = UUID()
        _ = model.attachSearchViewport(owner: returned, layout: viewportLayout)
        model.beginSearchViewportSettlement(owner: returned, layout: viewportLayout, delay: .milliseconds(10))
        model.rememberSearchViewport(offset: 720, layout: viewportLayout, owner: returned, visibleID: tail)
        model.searchViewportVisibilityChanged([tail], owner: returned)
        model.interruptSearchViewportSettlement(owner: returned)

        switch outcome {
        case .awayFromTail:
            model.rememberSearchViewport(offset: 180, layout: viewportLayout, owner: returned, visibleID: first)
            model.searchViewportVisibilityChanged([first], owner: returned)
        case .unsettledSignal:
            model.searchViewportVisibilityChanged([tail], owner: returned, isSettled: false)
        case .staleSurface:
            let newOwner = UUID()
            _ = model.attachSearchViewport(owner: newOwner, layout: viewportLayout)
            model.rememberSearchViewport(offset: 180, layout: viewportLayout, owner: newOwner, visibleID: first)
        }
        model.finishSearchViewportInteraction(owner: returned)
        #expect(!model.isLoadingMore)
        #expect(await provider.requests.map(\.page) == [1])
        if outcome != .unsettledSignal {
            #expect(model.searchViewportBookmark?.offset == 180 && model.visibleResultID == first)
        }
    }

    @Test(arguments: [false, true])
    func pendingRestorationCannotOverwriteUserScrollOrAReplacement(_ reattach: Bool) async throws {
        let provider = visiblePageProvider()
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        try start(.title, model: model)
        try await waitUntil { model.results.count == 20 && !model.isSearching }
        let first = try #require(model.results.first?.id)
        let tail = try #require(model.results.last?.id)
        let original = UUID()
        _ = model.attachSearchViewport(owner: original, layout: viewportLayout)
        model.beginSearchViewportSettlement(owner: original, layout: viewportLayout, delay: .milliseconds(5))
        model.rememberSearchViewport(offset: 600, layout: viewportLayout, owner: original, visibleID: tail)
        model.searchViewportVisibilityChanged([tail], owner: original)

        let owner: UUID
        if reattach {
            owner = UUID()
            _ = model.attachSearchViewport(owner: owner, layout: viewportLayout)
        } else {
            owner = original
            model.interruptSearchViewportSettlement(owner: owner)
        }
        model.rememberSearchViewport(offset: 110, layout: viewportLayout, owner: owner, visibleID: first)
        try await Task.sleep(for: .milliseconds(40))
        #expect(model.searchViewportBookmark?.offset == 110 && model.visibleResultID == first)
        #expect(await provider.requests.map(\.page) == [1])
    }

    @Test func longGapStopsAtTheBudgetAndRequiresAnExplicitContinuation() async throws {
        let provider = Provider(pages: [1: [101], 2: [199], 3: [101], 4: [], 5: [105]], totalPages: 7)
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        model.yearFilter = 2024
        try start(.title, model: model)
        try await waitUntil { !model.isSearching && !model.results.isEmpty }
        model.loadMore()
        try await waitUntil { !model.isLoadingMore }
        #expect(model.currentPage == 4 && model.hasMore)
        #expect(model.results.map(\.id) == ["movie-tmdb-101"] && model.yearFilter == 2024)
        #expect(model.needsExplicitPageContinuation && model.paginationError == nil)
        for _ in 0..<5 {
            if model.shouldTriggerPagination(for: "movie-tmdb-101") { model.loadMore() }
        }
        #expect(await provider.requests.map(\.page) == [1, 2, 3, 4])
        model.loadMore()
        try await waitUntil { !model.isLoadingMore }
        #expect(model.currentPage == 5 && !model.needsExplicitPageContinuation && model.hasMore)
        #expect(model.results.map(\.id) == ["movie-tmdb-101", "movie-tmdb-105"])
        #expect(await provider.requests.map(\.page) == [1, 2, 3, 4, 5])
    }

    @Test(arguments: [false, true], [false, true])
    func keepLookingUsesTheDisplayedSearchWithoutSubmittingTheDraft(superseded: Bool, editsAfterTap: Bool) async throws {
        let provider = Provider(pages: [1: [101], 2: [199], 3: [101], 4: [], 5: [105]],
                                totalPages: 7, gatedPage: 5)
        defer { Task { await provider.releasePage() } }
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        model.yearFilter = 2024
        try start(.title, model: model)
        try await waitUntil { !model.isSearching && !model.results.isEmpty }
        let owner = UUID(), trigger = model.scrollToTopTrigger
        _ = model.attachSearchViewport(owner: owner, layout: viewportLayout)
        model.rememberSearchViewport(offset: 350, layout: viewportLayout, owner: owner, visibleID: "movie-tmdb-101")
        model.loadMore()
        try await waitUntil { !model.isLoadingMore && model.needsExplicitPageContinuation }
        #expect(model.currentPage == 4)

        if !editsAfterTap { model.queryDraft = "New Query" }
        model.searchViewportVisibilityChanged(["movie-tmdb-101"], owner: owner)
        #expect(await provider.requests.map(\.page) == [1, 2, 3, 4])
        model.loadMore() // The actual Keep Looking action.
        try #require(model.isLoadingMore, "Keep Looking must act on the still-visible feed.")
        try await waitUntil { await provider.requests.count == 5 }
        let attempted = try #require(await provider.requests.last)
        #expect(attempted.page == 5 && attempted.query == "Arc Light")
        if editsAfterTap { model.queryDraft = "New Query" }
        #expect(model.queryDraft == "New Query" && model.submittedQuery == "Arc Light")
        print("QA_KEEP_LOOKING page=\(attempted.page) query=\(attempted.query ?? "<none>") draft=\(model.queryDraft)")

        if superseded {
            model.search()
            try await waitUntil { !model.isSearching && model.results.first?.id == "movie-tmdb-201" }
            await provider.releasePage()
            try await waitUntil { await provider.didDeliverCancelledPage }
            #expect(model.results.map(\.id) == ["movie-tmdb-201"])
            #expect(model.currentPage == 1 && model.submittedQuery == "New Query")
        } else {
            await provider.releasePage()
            try await waitUntil { !model.isLoadingMore }
            #expect(model.results.map(\.id) == ["movie-tmdb-101", "movie-tmdb-105"])
            #expect(model.currentPage == 5 && model.queryDraft == "New Query")
            #expect(model.searchViewportBookmark?.offset == 350 && model.scrollToTopTrigger == trigger)
        }
    }

    @Test func heldTitlePageRetryUsesTheDisplayedFeedWhileTyping() async throws {
        let provider = Provider(pages: [1: [101], 2: [102]], totalPages: 2, failOncePage: 2, gatedRequestIndex: 3)
        defer { Task { await provider.releasePage() } }
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        try start(.title, model: model)
        try await waitUntil { !model.isSearching && model.results.count == 1 }
        model.loadMore()
        try await waitUntil { !model.isLoadingMore && model.failedPage != nil }
        model.retryFailedPage(try #require(model.failedPage))
        try await waitUntil { await provider.requests.count == 3 }
        model.queryDraft = "New Query"
        await provider.releasePage()
        try await waitUntil { !model.isLoadingMore }
        #expect(model.results.map(\.id) == ["movie-tmdb-101", "movie-tmdb-102"])
        #expect(model.currentPage == 2 && model.failedPage == nil && model.paginationError == nil)
        #expect(model.submittedQuery == "Arc Light" && model.queryDraft == "New Query")
        let requests = await provider.requests
        #expect(requests.map(\.page) == [1, 2, 2] && requests.allSatisfy { $0.query == "Arc Light" })
    }

    @Test func typingStillWithdrawsAnAutomaticTitlePage() async throws {
        let provider = Provider(pages: [1: Array(101..<121), 2: [121]], totalPages: 2, gatedPage: 2)
        defer { Task { await provider.releasePage() } }
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        try start(.title, model: model)
        try await waitUntil { !model.isSearching && model.results.count == 20 }
        let owner = UUID()
        _ = model.attachSearchViewport(owner: owner, layout: viewportLayout)
        model.searchViewportVisibilityChanged([try #require(model.results.last?.id)], owner: owner)
        try await waitUntil { await provider.requests.map(\.page) == [1, 2] }
        model.queryDraft = "New Query"
        await provider.releasePage()
        try await waitUntil { !model.isLoadingMore }
        #expect(model.results.count == 20 && model.currentPage == 1 && model.hasMore)
        #expect(model.submittedQuery == "Arc Light" && model.queryDraft == "New Query")
    }

    @Test func retryStartsAtTheActualFailedPageInsideAGap() async throws {
        let provider = Provider(pages: [1: [101], 2: [], 3: [103]], totalPages: 3, failOncePage: 3)
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        try start(.genre, model: model)
        try await waitUntil { !model.isSearching && !model.results.isEmpty }
        model.loadMore()
        try await waitUntil { !model.isLoadingMore }
        #expect(model.currentPage == 2 && model.paginationError != nil && !model.needsExplicitPageContinuation)
        #expect(!model.shouldTriggerPagination(for: "movie-tmdb-101"))
        model.retry()
        try await waitUntil { !model.isLoadingMore }
        #expect(model.currentPage == 3 && model.paginationError == nil)
        #expect(model.results.map(\.id) == ["movie-tmdb-101", "movie-tmdb-103"])
        #expect(await provider.requests.map(\.page) == [1, 2, 3, 3])
    }

    @Test func failedTailRemainsExplicitAcrossDraftEditingAndBrowserReturn() async throws {
        let provider = Provider(pages: [1: Array(101..<121), 2: [201]], totalPages: 3, failOncePage: 2)
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        defer { model.cancelInFlightWork() }
        try start(.title, model: model)
        try await waitUntil { !model.isSearching && model.results.count == 20 }
        let initialIDs = model.results.map(\.id)
        let tail = try #require(initialIDs.last)
        let original = UUID()
        _ = model.attachSearchViewport(owner: original, layout: viewportLayout)
        model.rememberSearchViewport(offset: 620, layout: viewportLayout, owner: original, visibleID: tail)
        model.searchViewportVisibilityChanged([tail], owner: original)
        try await waitUntil { model.paginationError != nil && !model.isLoadingMore }
        let failure = try #require(model.paginationError?.errorDescription)
        let scrollReset = model.scrollToTopTrigger

        model.queryDraft = "Different draft"
        #expect(model.paginationError?.errorDescription == failure)
        model.detachSearchViewport(owner: original)
        model.cancelInFlightWork()
        model.restoreAfterNavigation(configuration: MetadataProviderConfiguration())
        let returned = UUID()
        #expect(model.attachSearchViewport(owner: returned, layout: viewportLayout) == .point(620))
        model.queryDraft = "Arc Light"
        model.debouncedSearch()
        model.searchViewportVisibilityChanged([tail], owner: returned)
        #expect(model.paginationError?.errorDescription == failure)
        try #require(!model.isLoadingMore, "A restored tail is not consent to retry the failed request.")
        #expect(await provider.requests.map(\.page) == [1, 2])
        #expect(model.currentPage == 1 && model.results.map(\.id) == initialIDs)

        model.queryDraft = "Different draft"
        model.retry() // Retry Page acts on the delivered query, not the unsubmitted draft.
        try await waitUntil { !model.isLoadingMore && model.currentPage == 2 }
        let attempts = await provider.requests
        #expect(attempts.map(\.page) == [1, 2, 2] && attempts.allSatisfy { $0.query == "Arc Light" })
        #expect(model.results.map(\.id) == initialIDs + ["movie-tmdb-201"])
        #expect(model.paginationError == nil && model.queryDraft == "Different draft" && model.submittedQuery == "Arc Light")
        #expect(model.searchViewportBookmark?.offset == 620 && model.scrollToTopTrigger == scrollReset)
    }

    @Test(arguments: [false, true])
    func emptyDeliveredSearchKeepsItsExplicitPageActionOnReturn(failed: Bool) async throws {
        let provider = Provider(pages: failed ? [1: [199], 2: [102]] : [1: [199], 4: [104]],
                                totalPages: 4, failOncePage: failed ? 2 : nil)
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        defer { model.cancelInFlightWork() }
        model.yearFilter = 2024
        try start(.title, model: model)
        try await waitUntil { !model.isSearching && (model.needsExplicitPageContinuation || model.paginationError != nil) }
        let reached = failed ? 1 : 3
        let initialRequests = failed ? [1, 2] : [1, 2, 3]
        let trigger = model.scrollToTopTrigger
        #expect(model.currentPage == reached && model.results.isEmpty)
        #expect(await provider.requests.map(\.page) == initialRequests)

        model.queryDraft = "Different draft"
        #expect(model.explorePhase == (failed ? .error : .empty))
        model.cancelInFlightWork()
        model.restoreAfterNavigation(configuration: .init())
        try #require(!model.isSearching, "A delivered empty feed with an explicit page action must not requery page one.")
        #expect(model.currentPage == reached && model.scrollToTopTrigger == trigger)
        #expect(model.needsExplicitPageContinuation == !failed)
        #expect((model.paginationError != nil) == failed)
        #expect(await provider.requests.map(\.page) == initialRequests)

        if failed { model.retry() } else { model.loadMore() }
        try await waitUntil { !model.isLoadingMore && !model.results.isEmpty }
        #expect(model.currentPage == reached + 1 && model.scrollToTopTrigger == trigger)
        #expect(model.results.map(\.id) == [failed ? "movie-tmdb-102" : "movie-tmdb-104"])
        #expect(model.paginationError == nil && !model.needsExplicitPageContinuation)
        let attempts = await provider.requests
        #expect(attempts.map(\.page) == initialRequests + [reached + 1])
        #expect(attempts.allSatisfy { $0.query == "Arc Light" })
        #expect(model.queryDraft == "Different draft" && model.submittedQuery == "Arc Light")
    }

    @Test(arguments: [Feed.title, .genre, .newReleases])
    func interruptedKeepLookingRetainsTheLastAcceptedCursorAndExplicitStop(_ feed: Feed) async throws {
        let provider = Provider(pages: [1: Array(101..<121), 2: [101], 3: [102], 5: [103], 6: [301]],
                                totalPages: 7, gatedPage: 6)
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        defer {
            model.cancelInFlightWork()
            Task { await provider.releasePage() }
        }
        try start(feed, model: model)
        try await waitUntil { !model.isSearching && model.results.count == 20 }
        let ids = model.results.map(\.id)
        let tail = try #require(ids.last)
        let original = UUID(), trigger = model.scrollToTopTrigger
        _ = model.attachSearchViewport(owner: original, layout: viewportLayout)
        model.rememberSearchViewport(offset: 620, layout: viewportLayout, owner: original, visibleID: tail)
        model.loadMore()
        try await waitUntil { !model.isLoadingMore && model.needsExplicitPageContinuation }
        try #require(model.currentPage == 4)

        model.loadMore()
        try await waitUntil { await provider.requests.contains { $0.page == 6 } }
        #expect(model.currentPage == 5 && model.isLoadingMore && model.results.map(\.id) == ids)
        model.detachSearchViewport(owner: original)
        model.cancelInFlightWork()
        await provider.releasePage()
        try await waitUntil { await provider.didDeliverCancelledPage }
        model.restoreAfterNavigation(configuration: .init())
        let returned = UUID()
        #expect(model.attachSearchViewport(owner: returned, layout: viewportLayout) == .point(620))
        try #require(model.needsExplicitPageContinuation, "The accepted duplicate page is not a new visible result.")
        model.searchViewportVisibilityChanged([tail], owner: returned)
        #expect(!model.isLoadingMore && model.currentPage == 5)
        #expect(await provider.requests.map(\.page) == [1, 2, 3, 4, 5, 6])

        model.loadMore()
        try await waitUntil { !model.isLoadingMore && model.currentPage == 6 }
        #expect(model.results.map(\.id) == ids + ["movie-tmdb-301"])
        #expect(!model.needsExplicitPageContinuation && model.paginationError == nil)
        #expect(model.searchViewportBookmark?.offset == 620 && model.scrollToTopTrigger == trigger)
        #expect(await provider.requests.map(\.page) == [1, 2, 3, 4, 5, 6, 6])
    }

    @Test func interruptedEmptyRetryReturnsToItsFailureWithoutSubmittingTheDraft() async throws {
        let provider = Provider(pages: [1: [199], 2: [102]], totalPages: 3, failOncePage: 2, gatedRequestIndex: 3)
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        defer {
            model.cancelInFlightWork()
            Task { await provider.releasePage() }
        }
        model.yearFilter = 2024
        try start(.title, model: model)
        try await waitUntil { !model.isSearching && model.paginationError != nil }
        let failure = try #require(model.paginationError)
        let trigger = model.scrollToTopTrigger
        model.queryDraft = "New Query"
        model.retry()
        try await waitUntil { await provider.requests.count == 3 }
        #expect(model.isLoadingMore && model.explorePhase == .empty)

        model.cancelInFlightWork()
        await provider.releasePage()
        try await waitUntil { await provider.didDeliverCancelledPage }
        model.restoreAfterNavigation(configuration: .init())
        try #require(!model.isSearching && model.paginationError == failure,
                     "Returning must not restart page one or submit the unrelated draft.")
        #expect(model.explorePhase == .error && model.currentPage == 1 && model.results.isEmpty)
        #expect(await provider.requests.map(\.page) == [1, 2, 2])

        model.retry()
        try await waitUntil { !model.isLoadingMore && model.currentPage == 2 }
        #expect(model.results.map(\.id) == ["movie-tmdb-102"])
        #expect(model.paginationError == nil && model.error == nil)
        #expect(model.queryDraft == "New Query" && model.submittedQuery == "Arc Light")
        #expect(model.scrollToTopTrigger == trigger)
        let attempts = await provider.requests
        #expect(attempts.map(\.page) == [1, 2, 2, 2] && attempts.allSatisfy { $0.query == "Arc Light" })
    }

    @Test func concurrentCreditsDoNotCountAsTitlesFromTheHeldPage() async throws {
        let provider = Provider(pages: [1: [101], 2: [101], 3: [103]], totalPages: 3, gatedPage: 2, credits: true)
        defer { Task { await provider.releasePage(); await provider.releaseCredits() } }
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        try start(.title, model: model)
        try await waitUntil { await provider.didRequestCredits }
        model.loadMore()
        try await waitUntil { await provider.requests.contains { $0.page == 2 } }
        await provider.releaseCredits()
        try await waitUntil { model.results.map(\.id) == ["movie-tmdb-101", "movie-tmdb-900"] }
        #expect(model.currentPage == 1 && model.isLoadingMore)
        await provider.releasePage()
        try await waitUntil { !model.isLoadingMore }
        #expect(model.currentPage == 3 && model.results.map(\.id) == ["movie-tmdb-101", "movie-tmdb-900", "movie-tmdb-103"])
        #expect(await provider.requests.map(\.page) == [1, 2, 3])
    }

    @Test func anObsoleteDiscoveryPageCannotContinueIntoANewQuery() async throws {
        let provider = Provider(pages: [1: [101], 2: [101], 3: [103]], totalPages: 4, gatedPage: 3)
        defer { Task { await provider.releasePage() } }
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        try start(.newReleases, model: model)
        try await waitUntil { !model.isSearching && !model.results.isEmpty }
        model.loadMore()
        try await waitUntil { await provider.requests.contains { $0.page == 3 } }
        model.search(queryText: "New Query")
        try await waitUntil { !model.isSearching && model.results.first?.id == "movie-tmdb-201" }
        await provider.releasePage()
        try await waitUntil { await provider.didDeliverCancelledPage }
        await Task.yield()
        #expect(model.results.map(\.id) == ["movie-tmdb-201"])
        #expect(model.currentPage == 1 && !model.isLoadingMore && !model.needsExplicitPageContinuation)
        #expect(await provider.requests.map(\.page) == [1, 2, 3, 1])
    }

    @Test func anOrderingReplyCannotReplaceAQueryThatFinishedWhileItWasSuspended() async throws {
        let provider = Provider(pages: [1: [221, 222], 2: [101]], totalPages: 2)
        let gate = PageOrderingGate()
        defer { Task { await gate.release() } }
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero,
            pageOrdering: { try await gate.order($0, $1, $2, $3) })
        model.sortOption = .titleAsc
        try start(.title, model: model)
        try await waitUntil { !model.isSearching && model.results.count == 2 }
        model.loadMore()
        try await waitUntil { await !gate.calls.isEmpty }
        #expect(model.isLoadingMore && model.currentPage == 1)
        #expect(model.results.map(\.id) == ["movie-tmdb-221", "movie-tmdb-222"])

        model.search(queryText: "New Query")
        try await waitUntil { !model.isSearching && model.results.first?.id == "movie-tmdb-201" }
        await gate.release()
        try await waitUntil { await gate.delivered }
        await Task.yield()
        #expect(model.results.map(\.id) == ["movie-tmdb-201"])
        #expect(model.currentPage == 1 && model.totalPages == 1 && !model.isLoadingMore)
        #expect(await provider.requests.map(\.page) == [1, 2, 1])
    }

    @Test func orderedPageRebasesOverNewlyPresentedRowsWithoutRepublishingTheirIDs() async throws {
        let provider = Provider(pages: [1: [221], 2: [101, 103, 101], 3: [104]], totalPages: 3,
                                titles: [101: "A", 103: "M", 104: "N", 221: "Z"])
        let gate = PageOrderingGate()
        defer { Task { await gate.release() } }
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero,
            pageOrdering: { try await gate.order($0, $1, $2, $3) })
        model.sortOption = .titleAsc
        try start(.title, model: model)
        try await waitUntil { !model.isSearching && model.results.count == 1 }
        let owner = UUID(), trigger = model.scrollToTopTrigger
        _ = model.attachSearchViewport(owner: owner, layout: viewportLayout)
        model.rememberSearchViewport(offset: 620, layout: viewportLayout, owner: owner, visibleID: "movie-tmdb-221")
        model.loadMore()
        try await waitUntil { await !gate.calls.isEmpty }

        let delivered = MediaPreview(id: "movie-tmdb-101", type: .movie, title: "B already presented")
        model.results.append(delivered)
        #expect(model.isLoadingMore && model.currentPage == 1)
        await gate.release()
        try await waitUntil { model.currentPage == 2 && !model.isLoadingMore }
        #expect(model.results.map(\.title) == ["B already presented", "M", "Z"])
        #expect(await gate.calls == [["movie-tmdb-101", "movie-tmdb-103"], ["movie-tmdb-103"]])
        #expect(await gate.orderedPrefixes == [true, false])

        model.loadMore()
        try await waitUntil { model.currentPage == 3 && !model.isLoadingMore }
        #expect(model.results.map(\.title) == ["B already presented", "M", "N", "Z"])
        #expect(await gate.orderedPrefixes == [true, false, true])
        #expect(await provider.requests.map(\.page) == [1, 2, 3])
        #expect(model.searchViewportBookmark?.offset == 620 && model.scrollToTopTrigger == trigger)
    }

    @Test func anUnverifiedGenrePageIsSortedBeforeLaterPagesCanReuseItsOrder() async throws {
        let provider = Provider(pages: [1: [221, 101], 2: [103], 3: [104]], totalPages: 3,
                                titles: [101: "A", 103: "M", 104: "N", 221: "Z"])
        let gate = PageOrderingGate()
        await gate.release()
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero,
            pageOrdering: { try await gate.order($0, $1, $2, $3) })
        model.sortOption = .titleAsc
        try start(.genre, model: model)
        try await waitUntil { !model.isSearching && model.results.count == 2 }
        #expect(model.results.map(\.title) == ["Z", "A"])

        for expectedPage in [2, 3] {
            model.loadMore()
            try await waitUntil { model.currentPage == expectedPage && !model.isLoadingMore }
        }
        #expect(model.results.map(\.title) == ["A", "M", "N", "Z"])
        #expect(await gate.orderedPrefixes == [false, true])
        #expect(await provider.requests.map(\.page) == [1, 2, 3])
    }

    private actor PageOrderingGate {
        private var pending: CheckedContinuation<Void, Never>?
        private var released = false
        private(set) var calls: [[String]] = []
        private(set) var orderedPrefixes: [Bool] = []
        private(set) var delivered = false

        func order(_ page: [MediaPreview], _ existing: [MediaPreview],
                   _ sort: DiscoverFilters.SortOption, _ existingIsOrdered: Bool) async throws -> [MediaPreview] {
            calls.append(page.map(\.id))
            orderedPrefixes.append(existingIsOrdered)
            if !released { await withCheckedContinuation { pending = $0 } }
            delivered = true
            // Simulate a late successful reply even if the requester retired.
            return MetadataSearchResultSortPolicy.appendingPage(page, to: existing, by: sort)
        }

        func release() { released = true; pending?.resume(); pending = nil }
    }

    private func start(_ feed: Feed, model: SearchViewModel) throws {
        switch feed {
        case .title: model.search(queryText: "Arc Light")
        case .genre: model.selectGenre(.init(id: 28, name: "Action"))
        case .newReleases:
            let card = ExploreGenreCatalog.cards.first(where: \.isNewReleases)
            model.selectMoodCard(try #require(card))
        }
    }

    private var viewportLayout: SearchViewportLayout {
        SearchViewportLayout(width: 760, posterWidth: 172, spacing: 12, textSize: "default", spotlightID: nil)
    }

    @Test func popularityAscendingKeepsTheMovedPosterAndIndexesThePrependedPage() async throws {
        let provider = Provider(pages: [1: Array(201..<221), 2: Array(101..<105)], totalPages: 2)
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        model.sortOption = .popularityAsc
        try start(.title, model: model)
        try await waitUntil { model.results.count == 20 && !model.isSearching }
        let before = model.results.map(\.id)
        let anchor = before[12]
        let owner = UUID()
        _ = model.attachSearchViewport(owner: owner, layout: viewportLayout)
        model.rememberSearchViewport(offset: 620, layout: viewportLayout, owner: owner, visibleID: anchor)
        model.searchViewportVisibilityChanged([before[13], anchor], owner: owner)
        model.loadMore()
        try await waitUntil { model.currentPage == 2 && !model.isLoadingMore }
        let after = model.results.map(\.id)
        #expect(Array(after.suffix(before.count)) == before)
        #expect(model.searchGridRows(excluding: anchor).map(\.id) == after.filter { $0 != anchor })
        model.detachSearchViewport(owner: owner)
        let returned = UUID()
        #expect(model.attachSearchViewport(owner: returned, layout: viewportLayout) == .result(anchor))

        let newLeading = after[1]
        model.searchViewportVisibilityChanged([before[13], anchor, newLeading], owner: returned)
        #expect(model.visibleResultID == newLeading)
        #expect(await provider.requests.map(\.page) == [1, 2])
    }

    private func visiblePageProvider() -> Provider {
        Provider(pages: [1: Array(101..<121), 2: Array(201..<221), 3: Array(301..<321)], totalPages: 3)
    }

    private func modelWithAnAutomaticPageInCooldown() async throws
        -> (model: SearchViewModel, provider: Provider, owner: UUID, tail: String) {
        let provider = visiblePageProvider()
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .milliseconds(500))
        try start(.title, model: model)
        try await waitUntil { model.results.count == 20 && !model.isSearching }
        let owner = UUID()
        _ = model.attachSearchViewport(owner: owner, layout: viewportLayout)
        model.searchViewportVisibilityChanged([try #require(model.results.last?.id)], owner: owner, isSettled: true)
        try await waitUntil { model.currentPage == 2 && !model.isLoadingMore }
        let tail = try #require(model.results.last?.id)
        #expect(model.shouldTriggerPagination(for: tail))
        model.searchViewportVisibilityChanged([tail], owner: owner, isSettled: true)
        try #require(!model.isLoadingMore)
        return (model, provider, owner, tail)
    }

    private func waitUntil(_ condition: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < deadline {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(await condition())
    }

    private actor Provider: MetadataProvider {
        struct Request: Sendable {
            let page: Int
            let query: String?
            var genreID: Int? = nil
            var gte: String? = nil
            var lte: String? = nil
            var sort: DiscoverFilters.SortOption? = nil
        }

        nonisolated let capabilities: MetadataProviderCapabilities
        private let pages: [Int: [Int]]
        private let totalPages: Int
        private var failOncePage: Int?
        private let gatedPage: Int?
        private let gatedRequestIndex: Int?
        private let titles: [Int: String]
        private let postersByPageRow: [Int: [Int: String]]
        private var pageWait: CheckedContinuation<Void, Never>?
        private var creditWait: CheckedContinuation<Void, Never>?
        private var pageReleased = false
        private var creditReleased = false
        private(set) var requests: [Request] = []
        private(set) var didRequestCredits = false
        private(set) var didDeliverCancelledPage = false

        init(pages: [Int: [Int]], totalPages: Int, failOncePage: Int? = nil, gatedPage: Int? = nil,
             gatedRequestIndex: Int? = nil, credits: Bool = false,
             titles: [Int: String] = [:], postersByPageRow: [Int: [Int: String]] = [:]) {
            self.pages = pages
            self.totalPages = totalPages
            self.failOncePage = failOncePage
            self.gatedPage = gatedPage
            self.gatedRequestIndex = gatedRequestIndex
            self.titles = titles
            self.postersByPageRow = postersByPageRow
            var capabilities = MetadataProviderCapabilities.conservative
            capabilities.discoverySemantics = .live
            capabilities.supportsGenreFiltering = true
            capabilities.supportsYearFiltering = true
            capabilities.supportsReleaseDateRangeFiltering = true
            capabilities.supportsPersonCreditSearch = credits
            self.capabilities = capabilities
        }

        func releasePage() { pageReleased = true; pageWait?.resume(); pageWait = nil }
        func releaseCredits() { creditReleased = true; creditWait?.resume(); creditWait = nil }

        func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
            try await readPage(.init(page: page, query: query))
        }

        func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult {
            try await readPage(.init(page: filters.page, query: nil, genreID: filters.genreId, gte: filters.releaseDateGte,
                lte: filters.releaseDateLte, sort: filters.sortBy))
        }

        func searchPersonCredits(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
            didRequestCredits = true
            if !creditReleased { await withCheckedContinuation { creditWait = $0 } }
            return .init(items: [row(900, title: "Filmography")], page: 1, totalPages: 1, totalResults: 1)
        }

        private func readPage(_ request: Request) async throws -> MetadataSearchResult {
            requests.append(request)
            if request.query == "New Query" {
                return .init(items: [row(201, title: "New Query")], page: 1, totalPages: 1, totalResults: 1)
            }
            if request.page == gatedPage || requests.count == gatedRequestIndex {
                if !pageReleased { await withCheckedContinuation { pageWait = $0 } }
                didDeliverCancelledPage = Task.isCancelled
            }
            if request.page == failOncePage {
                failOncePage = nil
                throw URLError(.networkConnectionLost)
            }
            let items = pages[request.page, default: []].enumerated().map { index, id in
                var result = row(id, title: titles[id] ?? request.query ?? "Movie \(id)")
                result.posterPath = postersByPageRow[request.page]?[index]
                return result
            }
            return .init(items: items, page: request.page, totalPages: totalPages, totalResults: totalPages + 1)
        }

        private func row(_ id: Int, title: String) -> MediaPreview {
            .init(id: "movie-tmdb-\(id)", type: .movie, title: title, year: id == 199 ? 1999 : 2024,
                posterPath: nil, imdbRating: nil, tmdbId: id)
        }

        func getDetail(id: String, type: MediaType) async throws -> MediaItem { throw URLError(.resourceUnavailable) }
        func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult { empty(page) }
        func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult { empty(page) }
        func getGenres(type: MediaType) async throws -> [Genre] { [] }
        func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds { .init(imdbId: nil, tvdbId: nil) }
        private func empty(_ page: Int) -> MetadataSearchResult { .init(items: [], page: page, totalPages: 1, totalResults: 0) }
    }
}
