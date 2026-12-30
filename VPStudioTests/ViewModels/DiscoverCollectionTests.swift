import Foundation
import Observation
import SwiftUI
import Synchronization
import Testing
#if os(visionOS)
import UIKit
#endif
@testable import VPStudio

private actor CollectionProvider: MetadataProvider {
    nonisolated let capabilities: MetadataProviderCapabilities
    var responses: [Int: MetadataSearchResult] = [:]
    var failurePage: Int?
    var heldPage: Int?
    var continuation: CheckedContinuation<Void, Never>?
    private(set) var calls: [String] = []

    init(semantics: MetadataDiscoverySemantics = .live) {
        var capabilities = MetadataProviderCapabilities.conservative
        capabilities.discoverySemantics = semantics
        self.capabilities = capabilities
    }

    func configure(_ responses: [Int: MetadataSearchResult], failurePage: Int? = nil, heldPage: Int? = nil) {
        self.responses = responses
        self.failurePage = failurePage
        self.heldPage = heldPage
    }
    func release() { continuation?.resume(); continuation = nil }
    func isHeld() -> Bool { continuation != nil }
    func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult {
        calls.append("trending:\(type.rawValue):\(timeWindow.rawValue):\(page)")
        return try await response(page)
    }
    func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult {
        calls.append("\(category.rawValue):\(type.rawValue):\(page)")
        return try await response(page)
    }
    private func response(_ page: Int) async throws -> MetadataSearchResult {
        if heldPage == page { await withCheckedContinuation { continuation = $0 } }
        if failurePage == page { throw URLError(.notConnectedToInternet) }
        return responses[page] ?? MetadataSearchResult(items: [], page: page, totalPages: page, totalResults: 0)
    }
    func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult { try await response(page) }
    func getDetail(id: String, type: MediaType) async throws -> MediaItem { MediaItem(id: id, type: type, title: id) }
    func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult { try await response(filters.page) }
    func getGenres(type: MediaType) async throws -> [Genre] { [] }
}

@Suite("Discover full collections")
@MainActor
struct DiscoverCollectionTests {
    private let configuration = MetadataProviderConfiguration(omdbApiKey: "fixture")
    private func page(_ page: Int, _ ids: [String], type: MediaType = .movie, totalPages: Int = 3) -> MetadataSearchResult {
        MetadataSearchResult(items: ids.map { Fixtures.mediaPreview(id: $0, type: type) }, page: page, totalPages: totalPages, totalResults: 100)
    }
    private func waitForHold(_ provider: CollectionProvider) async throws {
        for _ in 0..<200 {
            if await provider.isHeld() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("Collection request did not reach hold")
    }

    @Test func exactRailRoutesUseProviderCategoriesAndPages() async throws {
        let provider = CollectionProvider()
        for kind in DiscoverCatalogKind.allCases { _ = try await kind.fetch(using: provider, page: 7) }
        #expect(await provider.calls == ["trending:movie:week:7", "trending:series:week:7", "popular:movie:7", "top_rated:movie:7", "now_playing:movie:7", "upcoming:movie:7"])
    }

    @Test func curatedRowsNeverClaimToBeLiveRankings() {
        for kind in DiscoverCatalogKind.allCases {
            #expect(!kind.usesRanking(for: .curatedSnapshot))
            #expect(!kind.usesRanking(for: .unavailable))
            #expect(!kind.railTitle(for: .curatedSnapshot).contains("Top 10"))
        }
        #expect(DiscoverCatalogKind.trendingMovies.railTitle(for: .live) == "Top 10 Movies")
        #expect(DiscoverCatalogKind.trendingShows.railTitle(for: .live) == "Top 10 TV Shows")
        #expect(!DiscoverCatalogKind.topRatedMovies.usesRanking(for: .live))
    }

    @Test func pagesKeepProviderOrderAndDeduplicateWithoutResorting() async {
        let provider = CollectionProvider()
        await provider.configure([1: page(1, ["b", "a", "b"]), 2: page(2, ["a", "d", "c"])])
        let model = DiscoverCollectionViewModel(providerFactory: { _ in provider })
        await model.load(kind: .topRatedMovies, configuration: configuration)
        await model.loadNextPage()
        #expect(model.items.map(\.id) == ["b", "a", "d", "c"])
        #expect(model.currentPage == 2)
        #expect(model.hasMore)
    }

    @Test func browserRecreationRetainsPagesAndAnchorWithoutRequests() async {
        let provider = CollectionProvider()
        await provider.configure([1: page(1, ["one"]), 2: page(2, ["two"])])
        let model = DiscoverCollectionViewModel(providerFactory: { _ in provider })
        await model.load(kind: .popularMovies, configuration: configuration)
        await model.loadNextPage()
        model.visibleItemID = "two"
        await model.load(kind: .popularMovies, configuration: configuration)
        #expect(model.items.map(\.id) == ["one", "two"])
        #expect(model.visibleItemID == "two")
        #expect(await provider.calls.count == 2)
    }

    @Test func failedPageRetainsRowsAndRetriesThatExactPage() async {
        let provider = CollectionProvider()
        await provider.configure([1: page(1, ["one"]), 2: page(2, ["two"])], failurePage: 2)
        let model = DiscoverCollectionViewModel(providerFactory: { _ in provider })
        await model.load(kind: .nowPlayingMovies, configuration: configuration)
        await model.loadNextPage()
        #expect(model.items.map(\.id) == ["one"])
        #expect(model.currentPage == 1)
        #expect(model.errorMessage != nil)
        await provider.configure([2: page(2, ["two"])])
        await model.load(kind: .nowPlayingMovies, configuration: configuration)
        await model.loadNextPageIfVisible(["one"], revision: model.contentRevision)
        #expect(model.currentPage == 1)
        #expect(model.errorMessage != nil)
        #expect(await provider.calls.count == 2)
        await model.load(kind: .nowPlayingMovies, configuration: configuration, retryingPage: true)
        #expect(model.currentPage == 2)
        #expect(model.errorMessage == nil)
        #expect(await provider.calls.suffix(2) == ["now_playing:movie:2", "now_playing:movie:2"])
    }

    @Test func onlyVisibleTailRowsPageAndRestoringTheSameViewportDoesNotChainLoads() async {
        let provider = CollectionProvider()
        let first = (1...12).map { "title-\($0)" }
        await provider.configure([1: page(1, first), 2: page(2, ["thirteen"]), 3: page(3, ["fourteen"])])
        let model = DiscoverCollectionViewModel(providerFactory: { _ in provider })
        await model.load(kind: .popularMovies, configuration: configuration)
        let revision = model.contentRevision
        await model.loadNextPageIfVisible(Set(first.prefix(3)), revision: revision)
        await model.loadNextPageIfVisible([], revision: revision)
        #expect(await provider.calls == ["popular:movie:1"])
        let tail = Set(first.suffix(3))
        await model.loadNextPageIfVisible(tail, revision: revision)
        #expect(model.currentPage == 2)
        #expect(model.items.map(\.id) == first + ["thirteen"])
        await model.load(kind: .popularMovies, configuration: configuration)
        await model.loadNextPageIfVisible([], revision: revision)
        await model.loadNextPageIfVisible(tail, revision: revision)
        #expect(await provider.calls == ["popular:movie:1", "popular:movie:2"])
        await model.loadNextPageIfVisible(["thirteen"], revision: revision)
        #expect(model.items.last?.id == "fourteen")
        #expect(await provider.calls == ["popular:movie:1", "popular:movie:2", "popular:movie:3"])
    }

    @Test func heldPageSurvivesVisibilityChurnAndRequiresANewlyDeliveredRow() async throws {
        let provider = CollectionProvider()
        let first = (1...12).map { "title-\($0)" }
        await provider.configure([1: page(1, first), 2: page(2, ["thirteen"]), 3: page(3, ["fourteen"])], heldPage: 2)
        let model = DiscoverCollectionViewModel(providerFactory: { _ in provider })
        await model.load(kind: .popularMovies, configuration: configuration)
        let revision = model.contentRevision
        let tail = Set(first.suffix(3))
        let inFlight = Task { await model.loadNextPageIfVisible(tail, revision: revision) }
        try await waitForHold(provider)
        // A new geometry sample while loading isn't a new page request.
        await model.loadNextPageIfVisible(["title-10", "title-11"], revision: revision)
        await model.loadNextPageIfVisible([], revision: revision)
        await provider.release()
        await inFlight.value
        #expect(model.items.map(\.id) == first + ["thirteen"])
        model.visibleItemID = "title-10"
        await model.load(kind: .popularMovies, configuration: configuration)
        #expect(model.visibleItemID == "title-10")
        await model.loadNextPageIfVisible(tail, revision: revision)
        #expect(model.currentPage == 2)
        #expect(await provider.calls.count == 2)
        await model.loadNextPageIfVisible(["title-8", "title-10", "title-12"], revision: revision)
        #expect(model.currentPage == 2)
        await model.loadNextPageIfVisible(["title-12", "thirteen"], revision: revision)
        #expect(model.items.map(\.id) == first + ["thirteen", "fourteen"])
        #expect(await provider.calls == ["popular:movie:1", "popular:movie:2", "popular:movie:3"])
    }

    @Test func manualPageDoesNotChainFromAPreviouslyLoadedRow() async {
        let provider = CollectionProvider()
        await provider.configure([1: page(1, ["one"]), 2: page(2, ["two"]), 3: page(3, ["three"])])
        let model = DiscoverCollectionViewModel(providerFactory: { _ in provider })
        await model.load(kind: .popularMovies, configuration: configuration)
        await model.loadNextPage()
        await model.loadNextPageIfVisible(["one"], revision: model.contentRevision)
        #expect(model.currentPage == 2)
        #expect(await provider.calls.count == 2)
        await model.loadNextPageIfVisible(["one", "two"], revision: model.contentRevision)
        #expect(model.items.map(\.id) == ["one", "two", "three"])
    }

    @Test func changingCollectionsAcceptsSharedIDsAndRetiresHeldPages() async throws {
        let provider = CollectionProvider()
        let moviePages = [1: page(1, ["one"]), 2: page(2, ["two"])]
        await provider.configure(moviePages, heldPage: 2)
        let model = DiscoverCollectionViewModel(providerFactory: { _ in provider })
        await model.load(kind: .popularMovies, configuration: configuration)
        let oldRevision = model.contentRevision
        let oldPage = Task { await model.loadNextPageIfVisible(["one"], revision: oldRevision) }
        try await waitForHold(provider)
        await provider.configure([1: page(1, ["one"], type: .series), 2: page(2, ["two"], type: .series)])
        await model.load(kind: .trendingShows, configuration: configuration)
        await provider.release()
        await oldPage.value
        #expect(model.items.map(\.id) == ["one"] && model.items.allSatisfy { $0.type == .series })
        await model.loadNextPageIfVisible(["one"], revision: oldRevision)
        #expect(model.currentPage == 1)
        await model.loadNextPageIfVisible(["one"], revision: model.contentRevision)
        #expect(model.items.map(\.id) == ["one", "two"] && model.items.allSatisfy { $0.type == .series })
    }

    @Test func retiredGridVisibilityCannotPageARefreshedCollectionWithTheSameTitles() async {
        let provider = CollectionProvider()
        await provider.configure([1: page(1, ["one"]), 2: page(2, ["two"])])
        let model = DiscoverCollectionViewModel(providerFactory: { _ in provider })
        await model.load(kind: .popularMovies, configuration: configuration)
        let retired = model.contentRevision
        await model.load(kind: .popularMovies, configuration: configuration, force: true)
        #expect(model.contentRevision != retired)
        await model.loadNextPageIfVisible(["one"], revision: retired)
        #expect(await provider.calls == ["popular:movie:1", "popular:movie:1"])
        await model.loadNextPageIfVisible(["one"], revision: model.contentRevision)
        #expect(await provider.calls.last == "popular:movie:2")
    }

    @Test func returnKeepsTheBookmarkUntilTheNewGridShowsTheRightRow() async {
        let provider = CollectionProvider()
        await provider.configure([1: page(1, ["one", "two", "three"])])
        let model = DiscoverCollectionViewModel(providerFactory: { _ in provider })
        await model.load(kind: .popularMovies, configuration: configuration)
        let oldOwner = model.attachViewport()
        let old = DiscoverCollectionViewModel.ViewportStamp(owner: oldOwner, revision: model.contentRevision)
        model.rememberVisibleItem("three", from: old)
        model.detachViewport(oldOwner)
        model.rememberLeadingEdge(from: old)
        model.rememberVisibleItem("one", from: old)
        #expect(model.visibleItemID == "three")

        let returned = DiscoverCollectionViewModel.ViewportStamp(owner: model.attachViewport(), revision: model.contentRevision)
        model.detachViewport(oldOwner) // A late disappearance cannot detach the replacement.
        #expect(!model.acceptVisibleRows(["three"], from: old))
        #expect(!model.acceptVisibleRows(["one"], from: returned))
        model.rememberVisibleItem("one", from: returned)
        #expect(model.visibleItemID == "three")
        #expect(model.acceptVisibleRows(["two", "three"], from: returned))
        model.rememberVisibleItem("two", from: returned)
        #expect(model.visibleItemID == "two")
        #expect(await provider.calls == ["popular:movie:1"])
    }

    @Test func scrollingDoesNotInvalidateTheCollectionBindingButCatalogReplacementDoes() async {
        let provider = CollectionProvider()
        let rows = (0..<240).map { "scroll-title-\($0)" }
        await provider.configure([1: page(1, rows), 2: page(2, ["next-page-title"])])
        let model = DiscoverCollectionViewModel(providerFactory: { _ in provider })
        await model.load(kind: .popularMovies, configuration: configuration)
        let revision = model.contentRevision
        let owner = model.attachViewport()
        let stamp = DiscoverCollectionViewModel.ViewportStamp(owner: owner, revision: revision)
        let observed = Mutex(0)
        func scrollTarget(revision: UUID) -> String? {
            #if VPSTUDIO_COLLECTION_BOOKMARK_BASELINE
            return model.kind == .popularMovies && model.contentRevision == revision ? model.visibleItemID : nil
            #else
            return model.scrollTarget(for: .popularMovies, revision: revision)
            #endif
        }
        var bookmark: String?
        for id in rows {
            let previous = withObservationTracking { scrollTarget(revision: revision) } onChange: {
                observed.withLock { $0 += 1 }
            }
            #expect(previous == bookmark)
            model.rememberVisibleItem(id, from: stamp)
            bookmark = id
        }
        #expect(observed.withLock { $0 } == 0)
        #expect(scrollTarget(revision: revision) == rows.last)
        #expect(await provider.calls == ["popular:movie:1"])

        // Appending rows doesn't replace the retained target. A fresh mount
        // re-reads that same target instead of asking for an extra page.
        await model.loadNextPage()
        model.detachViewport(owner)
        let returned = DiscoverCollectionViewModel.ViewportStamp(owner: model.attachViewport(), revision: revision)
        #expect(model.contentRevision == revision && scrollTarget(revision: revision) == rows.last)
        model.rememberLeadingEdge(from: stamp)
        #expect(scrollTarget(revision: revision) == rows.last)
        #expect(!model.acceptVisibleRows(["next-page-title"], from: returned))
        #expect(model.acceptVisibleRows([rows.last!, "next-page-title"], from: returned))
        #expect(!model.shouldLoadNextPageIfVisible(["next-page-title"], revision: revision))

        let replacement = Mutex(false)
        withObservationTracking { _ = scrollTarget(revision: revision) } onChange: {
            replacement.withLock { $0 = true }
        }
        await provider.configure([1: page(1, ["new-top", rows.last!])])
        await model.refresh(kind: .popularMovies, configuration: configuration)
        #expect(replacement.withLock { $0 })
        #expect(model.contentRevision != revision && scrollTarget(revision: revision) == nil)
        #expect(scrollTarget(revision: model.contentRevision) == rows.last)
        #expect(await provider.calls == ["popular:movie:1", "popular:movie:2", "popular:movie:1"])
    }

    @Test(arguments: [false, true])
    func restoredCollectionDoesNotFetchPastAPageThatFinishedWhileCovered(keepBookmark: Bool) async throws {
        let provider = CollectionProvider()
        let first = (1...12).map { "title-\($0)" }
        await provider.configure([1: page(1, first), 2: page(2, ["thirteen"]), 3: page(3, ["fourteen"])], heldPage: 2)
        let model = DiscoverCollectionViewModel(providerFactory: { _ in provider })
        await model.load(kind: .popularMovies, configuration: configuration)
        let owner = model.attachViewport()
        let old = DiscoverCollectionViewModel.ViewportStamp(owner: owner, revision: model.contentRevision)
        let firstDrag = model.beginViewportMovement(from: old)
        #expect(firstDrag)
        if keepBookmark { model.rememberVisibleItem("title-12", from: old) }
        let request = Task { await model.loadNextPageIfVisible(["title-12"], revision: old.revision) }
        try await waitForHold(provider)
        model.detachViewport(owner)
        await provider.release()
        await request.value

        await model.load(kind: .popularMovies, configuration: configuration)
        let returned = DiscoverCollectionViewModel.ViewportStamp(owner: model.attachViewport(), revision: model.contentRevision)
        let restoredRows: Set<String> = ["title-12", "thirteen"]
        #expect(model.acceptVisibleRows(restoredRows, from: returned))
        #expect(!model.shouldLoadNextPageIfVisible(restoredRows, revision: returned.revision))
        await model.loadNextPageIfVisible(restoredRows, revision: returned.revision)
        #expect(model.currentPage == 2)
        #expect(model.items.map(\.id) == first + ["thirteen"])
        #expect(model.visibleItemID == (keepBookmark ? "title-12" : nil))
        #expect(await provider.calls == ["popular:movie:1", "popular:movie:2"])

        let staleDrag = model.beginViewportMovement(from: old)
        #expect(!staleDrag)
        #expect(!model.shouldLoadNextPageIfVisible(restoredRows, revision: returned.revision))
        let resumedDrag = model.beginViewportMovement(from: returned)
        #expect(resumedDrag)
        #expect(model.shouldLoadNextPageIfVisible(restoredRows, revision: returned.revision))
        await model.loadNextPageIfVisible(restoredRows, revision: returned.revision)
        #expect(model.items.map(\.id) == first + ["thirteen", "fourteen"])
        #expect(await provider.calls == ["popular:movie:1", "popular:movie:2", "popular:movie:3"])
    }

    @Test func reattachedViewportStillAllowsExplicitLoadMoreWithoutScrolling() async {
        let provider = CollectionProvider()
        await provider.configure([1: page(1, ["one"]), 2: page(2, ["two"]), 3: page(3, ["three"])])
        let model = DiscoverCollectionViewModel(providerFactory: { _ in provider })
        await model.load(kind: .popularMovies, configuration: configuration)
        let stamp = DiscoverCollectionViewModel.ViewportStamp(owner: model.attachViewport(), revision: model.contentRevision)
        #expect(model.acceptVisibleRows(["one"], from: stamp))
        #expect(!model.shouldLoadNextPageIfVisible(["one"], revision: stamp.revision))
        await model.loadNextPage()
        #expect(model.currentPage == 2)
        #expect(model.acceptVisibleRows(["one", "two"], from: stamp))
        #expect(!model.shouldLoadNextPageIfVisible(["two"], revision: stamp.revision))
        #expect(await provider.calls == ["popular:movie:1", "popular:movie:2"])
    }

    @Test func refreshFailureKeepsDeliveredPagesAndTheirBookmark() async throws {
        let provider = CollectionProvider()
        let original = [1: page(1, ["one", "two"]), 2: page(2, ["three"])]
        await provider.configure(original)
        let model = DiscoverCollectionViewModel(providerFactory: { _ in provider })
        await model.load(kind: .popularMovies, configuration: configuration)
        await model.loadNextPage()
        let revision = model.contentRevision
        model.visibleItemID = "three"
        let owner = model.attachViewport()

        await provider.configure(original, failurePage: 1, heldPage: 1)
        let refresh = Task { await model.refresh(kind: .popularMovies, configuration: configuration) }
        try await waitForHold(provider)
        #expect(model.isRefreshing)
        #expect(!model.isLoading)
        #expect(model.items.map(\.id) == ["one", "two", "three"])
        #expect(model.contentRevision == revision)
        #expect(model.visibleItemID == "three")
        await model.loadNextPage()
        await model.refresh(kind: .popularMovies, configuration: configuration)
        #expect(await provider.calls == ["popular:movie:1", "popular:movie:2", "popular:movie:1"])
        await provider.release()
        await refresh.value
        #expect(model.items.map(\.id) == ["one", "two", "three"])
        #expect(model.currentPage == 2)
        #expect(model.hasMore)
        #expect(model.contentRevision == revision)
        #expect(model.visibleItemID == "three")
        #expect(model.errorMessage == nil)
        #expect(model.refreshErrorMessage != nil)
        #expect(!model.isRefreshing)

        await provider.configure([1: page(1, ["new", "three"]), 2: page(2, ["another"])])
        await model.refresh(kind: .popularMovies, configuration: configuration)
        #expect(model.items.map(\.id) == ["new", "three"])
        #expect(model.currentPage == 1)
        #expect(model.contentRevision != revision)
        #expect(model.visibleItemID == "three")
        #expect(model.refreshErrorMessage == nil)
        let current = DiscoverCollectionViewModel.ViewportStamp(owner: owner, revision: model.contentRevision)
        #expect(model.acceptVisibleRows(["three"], from: current))
        #expect(!model.shouldLoadNextPageIfVisible(["three"], revision: current.revision))
        model.beginViewportMovement(from: current)
        await model.loadNextPageIfVisible(["three"], revision: current.revision)
        #expect(model.items.map(\.id) == ["new", "three", "another"])
    }

    @Test func refreshReplacesAHeldTailRequestWithoutMixingTheirCatalogOrders() async throws {
        let provider = CollectionProvider()
        await provider.configure([1: page(1, ["old"]), 2: page(2, ["late"])], heldPage: 2)
        let model = DiscoverCollectionViewModel(providerFactory: { _ in provider })
        await model.load(kind: .popularMovies, configuration: configuration)
        let tail = Task { await model.loadNextPage() }
        try await waitForHold(provider)
        await provider.configure([1: page(1, ["new"]), 2: page(2, ["late"])])
        await model.refresh(kind: .popularMovies, configuration: configuration)
        await provider.release()
        await tail.value
        #expect(model.items.map(\.id) == ["new"])
        #expect(model.currentPage == 1)
        #expect(!model.isLoading && !model.isRefreshing)
    }

    @Test func cancelledOrRetiredRefreshCannotChangeTheCurrentCollection() async throws {
        let old = CollectionProvider()
        let new = CollectionProvider()
        await old.configure([1: page(1, ["old"])])
        await new.configure([1: page(1, ["new"])])
        let model = DiscoverCollectionViewModel(providerFactory: { $0.omdbApiKey == "fixture" ? old : new })
        await model.load(kind: .popularMovies, configuration: configuration)
        await old.configure([1: page(1, ["outdated"])], failurePage: 1, heldPage: 1)
        let cancelled = Task { await model.refresh(kind: .popularMovies, configuration: configuration) }
        try await waitForHold(old)
        cancelled.cancel()
        await old.release()
        await cancelled.value
        #expect(model.items.map(\.id) == ["old"])
        #expect(model.refreshErrorMessage == nil)
        #expect(!model.isRefreshing)
        let retired = Task { await model.refresh(kind: .popularMovies, configuration: configuration) }
        try await waitForHold(old)
        let changed = MetadataProviderConfiguration(omdbApiKey: "new fixture")
        await model.refresh(kind: .topRatedMovies, configuration: changed)
        await old.release()
        await retired.value
        #expect(model.kind == .topRatedMovies)
        #expect(model.items.map(\.id) == ["new"])
        #expect(model.refreshErrorMessage == nil)
        #expect(!model.isRefreshing)
    }

    #if os(visionOS)
    @Test func refreshNoticeRendersWithoutReplacingTheCollectionAtLargeText() throws {
        for size: DynamicTypeSize in [.large, .accessibility5] {
            let notice = DiscoverCollectionRefreshNotice(
                message: "You’re offline. Reconnect and try again.", isRefreshing: false, onRetry: {})
            let view = notice.padding(24).frame(width: 700)
                .background(Color(red: 0.08, green: 0.12, blue: 0.19))
                .environment(\.dynamicTypeSize, size)
                .environment(\.colorScheme, .dark)
            let image = try #require(ImageRenderer(content: view).uiImage)
            #expect(image.size.width == 700 && image.size.height > 80)
            if let directory = ProcessInfo.processInfo.environment["VPSTUDIO_COLLECTION_REFRESH_RENDER"] {
                let file = URL(fileURLWithPath: directory).appendingPathComponent(size.isAccessibilitySize ? "ax5.png" : "standard.png")
                try #require(image.pngData()).write(to: file)
            }
        }
    }
    #endif

    @Test func retiringARevisionRejectsOldAnchorsAndPagingEvenWhenIDsAreShared() async {
        let provider = CollectionProvider()
        await provider.configure([1: page(1, ["one", "two"]), 2: page(2, ["three"])])
        let model = DiscoverCollectionViewModel(providerFactory: { _ in provider })
        await model.load(kind: .popularMovies, configuration: configuration)
        let owner = model.attachViewport()
        let retired = DiscoverCollectionViewModel.ViewportStamp(owner: owner, revision: model.contentRevision)
        model.rememberVisibleItem("two", from: retired)
        await model.load(kind: .popularMovies, configuration: configuration, force: true)
        model.rememberVisibleItem("two", from: retired)
        #expect(model.visibleItemID == nil)
        #expect(!model.acceptVisibleRows(["two"], from: retired))
        #expect(await provider.calls == ["popular:movie:1", "popular:movie:1"])

        let fresh = DiscoverCollectionViewModel.ViewportStamp(owner: owner, revision: model.contentRevision)
        #expect(model.acceptVisibleRows(["two"], from: fresh))
        model.rememberVisibleItem("two", from: fresh)
        await model.loadNextPageIfVisible(["two"], revision: fresh.revision)
        #expect(model.items.map(\.id) == ["one", "two", "three"])
        #expect(model.visibleItemID == "two")
    }

    @Test func movementCanOverridePendingRestoreAndDeliberateTopClearsIt() async {
        let provider = CollectionProvider()
        await provider.configure([1: page(1, ["one", "two"])])
        let model = DiscoverCollectionViewModel(providerFactory: { _ in provider })
        await model.load(kind: .popularMovies, configuration: configuration)
        model.visibleItemID = "two"
        let returned = DiscoverCollectionViewModel.ViewportStamp(owner: model.attachViewport(), revision: model.contentRevision)
        model.rememberLeadingEdge(from: returned)
        #expect(model.visibleItemID == "two")
        model.beginViewportMovement(from: returned)
        model.rememberVisibleItem("missing", from: returned)
        #expect(model.visibleItemID == "two")
        model.rememberVisibleItem("one", from: returned)
        #expect(model.visibleItemID == "one")
        model.rememberLeadingEdge(from: returned)
        #expect(model.visibleItemID == nil)
    }

    #if !VPSTUDIO_COLLECTION_SCROLL_LEASE_BASELINE
    @Test func aLateTileCannotUndoAnIntentionalReturnToTheTop() async throws {
        let provider = CollectionProvider()
        let first = (1...12).map { "title-\($0)" }
        await provider.configure([1: page(1, first), 2: page(2, ["older-bookmark"])])
        let model = DiscoverCollectionViewModel(providerFactory: { _ in provider })
        await model.load(kind: .popularMovies, configuration: configuration)
        await model.loadNextPage()
        model.visibleItemID = "older-bookmark"
        let session = DiscoverCollectionScrollSession()
        let input = DiscoverCollectionScrollSession.Ownership.Input(viewport: ObjectIdentifier(model),
            layout: .init(kind: .popularMovies, revision: model.contentRevision, width: 780,
                posterWidth: 170, spacing: 16, textSize: .large))
        let firstMount = try #require(session.attach(input, model: model, replacing: nil))

        _ = session.phaseChanged(.interacting, atTop: false, from: firstMount)
        session.remember("title-3", from: firstMount)
        #expect(model.visibleItemID == "title-3")
        _ = session.phaseChanged(.idle, atTop: true, from: firstMount)
        #expect(model.visibleItemID == nil)
        _ = session.phaseChanged(.tracking, atTop: true, from: firstMount)
        _ = session.phaseChanged(.idle, atTop: true, from: firstMount)
        session.remember("older-bookmark", from: firstMount)
        #expect(session.detach(firstMount))

        let returned = try #require(session.attach(input, model: model, replacing: nil))
        let restored = model.scrollTarget(for: .popularMovies, revision: input.layout.revision)
        #expect(restored == nil)
        #expect(model.items.map(\.id) == first + ["older-bookmark"])
        #expect(await provider.calls == ["popular:movie:1", "popular:movie:2"])

        _ = session.phaseChanged(.interacting, atTop: true, from: returned)
        session.remember("title-3", from: returned)
        _ = session.phaseChanged(.idle, atTop: false, from: returned)
        // A non-top drag may still report its final tile just after idle.
        session.remember("title-4", from: returned)
        #expect(model.visibleItemID == "title-4")
    }

    @Test func theFirstDragCanPageWithAnUnchangedPreRestoreVisibilitySample() async throws {
        let provider = CollectionProvider()
        let first = (1...12).map { "title-\($0)" }
        await provider.configure([1: page(1, first), 2: page(2, ["thirteen"]), 3: page(3, ["fourteen"])])
        let model = DiscoverCollectionViewModel(providerFactory: { _ in provider })
        await model.load(kind: .popularMovies, configuration: configuration)
        await model.loadNextPage()
        model.visibleItemID = "title-6"
        let session = DiscoverCollectionScrollSession()
        let input = DiscoverCollectionScrollSession.Ownership.Input(viewport: ObjectIdentifier(model),
            layout: .init(kind: .popularMovies, revision: model.contentRevision, width: 780,
                posterWidth: 170, spacing: 16, textSize: .large))
        let lease = try #require(session.attach(input, model: model, replacing: nil))
        #expect(session.visibleChanged(["thirteen"], from: lease) == nil)
        session.remember("thirteen", from: lease)
        #expect(model.visibleItemID == "title-6")
        #expect(session.phaseChanged(.tracking, atTop: false, from: lease) == nil)
        #expect(await provider.calls == ["popular:movie:1", "popular:movie:2"])
        let requested = try #require(session.phaseChanged(.interacting, atTop: false, from: lease))
        #expect(requested.ids == ["thirteen"])
        session.remember("thirteen", from: lease)
        await session.load(requested)
        #expect(model.visibleItemID == "thirteen")
        #expect(await provider.calls == ["popular:movie:1", "popular:movie:2", "popular:movie:3"])
    }

    @Test(arguments: ["away", "remount", "covered"])
    func sparseAutomaticScanStopsWhenTheViewerLeavesTheTail(scenario: String) async throws {
        let remount = scenario == "remount"
        let provider = CollectionProvider()
        let first = (1...12).map { "title-\($0)" }
        let anchor = "title-12"
        let pages = [1: page(1, first, totalPages: 4), 2: page(2, [anchor], totalPages: 4),
                     3: page(3, ["next"], totalPages: 4), 4: page(4, ["last"], totalPages: 4)]
        await provider.configure(pages, heldPage: 2)
        let model = DiscoverCollectionViewModel(providerFactory: { _ in provider })
        await model.load(kind: .popularMovies, configuration: configuration)
        let session = DiscoverCollectionScrollSession()
        let input = DiscoverCollectionScrollSession.Ownership.Input(viewport: ObjectIdentifier(model),
            layout: .init(kind: .popularMovies, revision: model.contentRevision, width: 780,
                          posterWidth: 170, spacing: 16, textSize: .large))
        let original = try #require(session.attach(input, model: model, replacing: nil))
        _ = session.phaseChanged(.interacting, atTop: false, from: original)
        session.remember(anchor, from: original)
        let initial = try #require(session.visibleChanged([anchor], from: original))
        var viewportVisible = true
        let work = Task { await session.load(initial, whileVisible: { viewportVisible }) }
        try await waitForHold(provider)

        let current: DiscoverCollectionScrollSession.Ownership.Lease
        if remount {
            #expect(session.detach(original))
            current = try #require(session.attach(input, model: model, replacing: nil))
            #expect(session.visibleChanged([anchor], from: current) == nil)
        } else if scenario == "covered" {
            // The view can be covered before SwiftUI delivers detachment.
            current = original
            viewportVisible = false
            #expect(session.accepts(current))
        } else {
            current = original
            #expect(session.visibleChanged(["title-1"], from: current) == nil)
        }

        await provider.release()
        await work.value
        #expect(await provider.calls == ["popular:movie:1", "popular:movie:2"])
        #expect(model.currentPage == 2 && model.items.map(\.id) == first)
        #expect(!model.isLoading && model.hasMore && !model.requiresManualContinuation)
        #expect(model.visibleItemID == anchor)
        await model.load(kind: .popularMovies, configuration: configuration)

        // Returning to the previously visible tail is not a refresh. The
        // next real demand picks up after the confirmed duplicate page.
        viewportVisible = true
        let resumed = remount
            ? session.phaseChanged(.interacting, atTop: false, from: current)
            : session.visibleChanged([anchor], from: current)
        await session.load(try #require(resumed))
        #expect(await provider.calls == ["popular:movie:1", "popular:movie:2", "popular:movie:3"])
        #expect(model.currentPage == 3 && model.items.map(\.id) == first + ["next"])
        #expect(model.visibleItemID == anchor)
    }

    @Test func automaticSparseScanStopsAtItsBudgetEvenWhenTheTailStaysVisible() async {
        let provider = CollectionProvider()
        let first = (1...12).map { "title-\($0)" }
        let anchor = "title-12"
        await provider.configure([1: page(1, first, totalPages: 6), 2: page(2, [anchor], totalPages: 6),
            3: page(3, [], totalPages: 6), 4: page(4, [anchor], totalPages: 6),
            5: page(5, ["next"], totalPages: 6), 6: page(6, ["last"], totalPages: 6)])
        let model = DiscoverCollectionViewModel(providerFactory: { _ in provider })
        await model.load(kind: .popularMovies, configuration: configuration)
        let viewport = DiscoverCollectionViewModel.ViewportStamp(owner: model.attachViewport(),
            revision: model.contentRevision)
        model.beginViewportMovement(from: viewport)
        model.rememberVisibleItem(anchor, from: viewport)
        await model.loadNextPageIfVisible([anchor], revision: viewport.revision)
        #expect(await provider.calls == (1...4).map { "popular:movie:\($0)" })
        #expect(model.requiresManualContinuation && model.currentPage == 4)
        #expect(model.items.map(\.id) == first && model.visibleItemID == anchor)
        await model.loadNextPageIfVisible([anchor], revision: viewport.revision)
        #expect(await provider.calls == (1...4).map { "popular:movie:\($0)" })
        await model.loadNextPage()
        #expect(await provider.calls == (1...5).map { "popular:movie:\($0)" })
        #expect(model.items.map(\.id) == first + ["next"])
        #expect(!model.requiresManualContinuation && model.hasMore)
    }


    @Test func returningToTheSameLayoutDoesNotReviveOldBookmarksOrPageRequests() async throws {
        let provider = CollectionProvider()
        let first = (1...12).map { "title-\($0)" }
        await provider.configure([1: page(1, first), 2: page(2, ["thirteen"]), 3: page(3, ["fourteen"])])
        let model = DiscoverCollectionViewModel(providerFactory: { _ in provider })
        await model.load(kind: .popularMovies, configuration: configuration)
        await model.loadNextPage()
        model.visibleItemID = "thirteen"
        let session = DiscoverCollectionScrollSession()
        func input(_ width: CGFloat, text: DynamicTypeSize) -> DiscoverCollectionScrollSession.Ownership.Input {
            .init(viewport: ObjectIdentifier(model), layout: .init(kind: .popularMovies,
                revision: model.contentRevision, width: width, posterWidth: text.isAccessibilitySize ? 240 : 170,
                spacing: 16, textSize: text))
        }
        let original = try #require(session.attach(input(780, text: .large), model: model, replacing: nil))
        _ = session.phaseChanged(.interacting, atTop: false, from: original)
        let retiredDemand = try #require(session.visibleChanged(["thirteen"], from: original))
        let wide = try #require(session.attach(input(1080, text: .accessibility3), model: model, replacing: original))
        let returned = try #require(session.attach(input(780, text: .large), model: model, replacing: wide))
        #expect(returned.input == original.input && returned.owner != original.owner)
        #expect(session.phaseChanged(.idle, atTop: true, from: original) == nil)
        session.remember("title-1", from: original)
        #expect(!session.detach(wide))
        await session.load(retiredDemand)
        #expect(model.visibleItemID == "thirteen")
        #expect(await provider.calls == ["popular:movie:1", "popular:movie:2"])
        // A real gesture remained in progress across the same-content reflow.
        let newDemand = try #require(session.phaseChanged(.idle, atTop: false, atBottom: true, from: returned))
        // A new sample before the queued task starts can retire its demand.
        _ = session.visibleChanged(["title-4"], from: returned)
        await session.load(newDemand)
        #expect(model.currentPage == 2)
        #expect(session.detach(returned))
        let remounted = try #require(session.attach(input(780, text: .large), model: model, replacing: nil))
        #expect(session.phaseChanged(.idle, atTop: false, atBottom: true, from: remounted) == nil)
        let load = try #require(session.phaseChanged(.interacting, atTop: false, atBottom: true, from: remounted))
        await session.load(load)
        #expect(model.visibleItemID == "thirteen")
        #expect(await provider.calls == ["popular:movie:1", "popular:movie:2", "popular:movie:3"])
    }
    #endif

    @Test func pageFooterSeparatesNoResultsRetryLoadingAndBrowsingLimit() {
        func state(titles: Bool = true, setupError: Bool = false, available: Bool = true,
                   loading: Bool = false, error: String? = nil, more: Bool = false,
                   limit: Bool = false) -> DiscoverCollectionPageState? {
            DiscoverCollectionPageState(hasTitles: titles, hasConfigurationError: setupError, isAvailable: available,
                isLoading: loading, pageError: error, hasMore: more, reachedLimit: limit)
        }
        #expect(state(titles: false, loading: true) == nil)
        #expect(state(titles: false, error: "First page failed") == nil)
        #expect(state(setupError: true, more: true) == nil)
        #expect(state(available: false) == nil)
        #expect(state(error: "Next page failed", more: true) == .failed("Next page failed"))
        #expect(state(loading: true, more: true) == .loading)
        #expect(state(more: true) == .more)
        #expect(state() == .finished)
        #expect(state(limit: true) == .limited)
    }

    @Test func emptyAndFinalPagesStopPagination() async {
        let provider = CollectionProvider()
        let model = DiscoverCollectionViewModel(providerFactory: { _ in provider })
        await model.load(kind: .popularMovies, configuration: configuration)
        #expect(model.items.isEmpty)
        #expect(model.currentPage == 1)
        #expect(!model.hasMore)
        await provider.configure([1: page(1, ["one"], totalPages: 1)])
        await model.load(kind: .popularMovies, configuration: configuration, force: true)
        #expect(!model.hasMore)
        #expect(model.items.count == 1)
    }

    @Test func visibleTailLooksPastAnEmptyPageAndRepeatedTitles() async {
        let provider = CollectionProvider()
        await provider.configure([1: page(1, ["first", "anchor"], totalPages: 4),
            2: page(2, [], totalPages: 4), 3: page(3, ["first", "anchor"], totalPages: 4),
            4: page(4, ["later"], totalPages: 4)])
        let model = DiscoverCollectionViewModel(providerFactory: { _ in provider })
        await model.load(kind: .popularMovies, configuration: configuration)
        let revision = model.contentRevision
        let owner = model.attachViewport()
        let stamp = DiscoverCollectionViewModel.ViewportStamp(owner: owner, revision: revision)
        model.beginViewportMovement(from: stamp)
        model.rememberVisibleItem("anchor", from: stamp)
        await model.loadNextPageIfVisible(["anchor"], revision: revision)
        #expect(await provider.calls == (1...4).map { "popular:movie:\($0)" })
        #expect(model.items.map(\.id) == ["first", "anchor", "later"])
        #expect(model.currentPage == 4)
        #expect(model.scrollTarget(for: .popularMovies, revision: revision) == "anchor")
        #expect(!model.hasMore && model.errorMessage == nil)
    }

    @Test(arguments: [true, false])
    func sparseBudgetWaitsForKeepLookingWithoutRewindingOnReturn(startsEmpty: Bool) async {
        let provider = CollectionProvider()
        let firstGap = startsEmpty ? 1 : 2
        let continuation = firstGap + 3
        var pages = [1: page(1, ["retained"], totalPages: continuation)]
        for gap in firstGap..<continuation {
            pages[gap] = page(gap, [], totalPages: continuation)
        }
        pages[continuation] = page(continuation, ["later"], totalPages: continuation)
        await provider.configure(pages)
        let model = DiscoverCollectionViewModel(providerFactory: { _ in provider })
        await model.load(kind: .popularMovies, configuration: configuration)
        if !startsEmpty { await model.loadNextPage() }
        let revision = model.contentRevision
        let owner = model.attachViewport()
        model.beginViewportMovement(from: .init(owner: owner, revision: revision))
        await model.load(kind: .popularMovies, configuration: configuration)
        await model.loadNextPageIfVisible(["retained"], revision: revision)
        #expect(await provider.calls == (1..<continuation).map { "popular:movie:\($0)" })
        #expect(model.currentPage == continuation - 1)
        #expect(model.items.map(\.id) == (startsEmpty ? [] : ["retained"]))
        #expect(model.hasMore && model.errorMessage == nil)
        #expect(model.requiresManualContinuation)
        await model.loadNextPage()
        #expect(model.items.map(\.id) == (startsEmpty ? ["later"] : ["retained", "later"]))
        #expect(await provider.calls == (1...continuation).map { "popular:movie:\($0)" })
        #expect(!model.hasMore && !model.requiresManualContinuation)
    }

    @Test(arguments: [true, false])
    func errorAfterASkippedPageRetriesTheFailedCursor(startsEmpty: Bool) async {
        let provider = CollectionProvider()
        let pages = [1: page(1, startsEmpty ? [] : ["retained"], totalPages: 4),
                     2: page(2, [], totalPages: 4), 3: page(3, ["later"], totalPages: 4)]
        await provider.configure(pages, failurePage: 3)
        let model = DiscoverCollectionViewModel(providerFactory: { _ in provider })
        await model.load(kind: .popularMovies, configuration: configuration)
        if !startsEmpty { await model.loadNextPage() }
        #expect(model.currentPage == 2)
        #expect(model.errorMessage != nil)
        await provider.configure(pages)
        await model.load(kind: .popularMovies, configuration: configuration, retryingPage: true)
        #expect(await provider.calls == [1, 2, 3, 3].map { "popular:movie:\($0)" })
        #expect(model.items.map(\.id) == (startsEmpty ? ["later"] : ["retained", "later"]))
        #expect(model.errorMessage == nil && !model.requiresManualContinuation)
    }

    @Test func replacingACollectionDoesNotPublishAnEmptyPartialRefresh() async {
        let provider = CollectionProvider()
        await provider.configure([1: page(1, ["first", "anchor"])])
        let model = DiscoverCollectionViewModel(providerFactory: { _ in provider })
        await model.load(kind: .popularMovies, configuration: configuration)
        model.visibleItemID = "anchor"
        let revision = model.contentRevision
        let sparse = Dictionary(uniqueKeysWithValues: (1...3).map { ($0, page($0, [], totalPages: 6)) })
        await provider.configure(sparse)
        await model.refresh(kind: .popularMovies, configuration: configuration)
        #expect(model.items.map(\.id) == ["first", "anchor"])
        #expect(model.scrollTarget(for: .popularMovies, revision: revision) == "anchor")
        #expect(model.currentPage == 1 && model.refreshErrorMessage != nil)
        await provider.configure([1: page(1, [], totalPages: 6), 2: page(2, ["new", "anchor"], totalPages: 6)])
        await model.refresh(kind: .popularMovies, configuration: configuration)
        #expect(model.items.map(\.id) == ["new", "anchor"])
        #expect(model.currentPage == 2 && model.refreshErrorMessage == nil)
        #expect(model.visibleItemID == "anchor")
    }

    @Test func malformedAndWrongTypePagesCannotBeMistakenForSparsePages() async {
        let provider = CollectionProvider()
        let model = DiscoverCollectionViewModel(providerFactory: { _ in provider })
        for bad in [page(9, ["bad"]), page(1, ["bad"], type: .series), page(1, [" "])] {
            await provider.configure([1: bad])
            await model.load(kind: .popularMovies, configuration: configuration, force: true)
            #expect(model.items.isEmpty)
            #expect(model.currentPage == 0)
            #expect(model.errorMessage != nil)
        }
        #expect(await provider.calls == Array(repeating: "popular:movie:1", count: 3))
    }

    @Test func sparseFooterDistinguishesKeepLookingFromEndAndRetry() {
        func state(titles: Bool, more: Bool = true, error: String? = nil) -> DiscoverCollectionPageState? {
            DiscoverCollectionPageState(hasTitles: titles, hasConfigurationError: false, isAvailable: true,
                isLoading: false, pageError: error, hasMore: more, reachedLimit: false, requiresContinuation: true)
        }
        #expect(state(titles: false) == .continueLooking)
        #expect(state(titles: true) == .continueLooking)
        #expect(state(titles: false, more: false) == nil)
        #expect(state(titles: true, more: false) == .finished)
        #expect(state(titles: true, error: "Offline") == .failed("Offline"))
    }

    #if os(visionOS)
    @Test(arguments: [0, 48], [false, true])
    func keepLookingFitsTheEmptyAndRetainedGridFooter(count: Int, largest: Bool) throws {
        let view = DiscoverCollectionPageFooter(count: count, state: .continueLooking,
            onLoadMore: { Issue.record("Drawing must not request a page") },
            onRetry: { Issue.record("Sparse continuation must not retry an error") })
            .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
            .environment(\.colorScheme, .dark)
            .frame(width: 420)
        let renderedHeight = try #require(ImageRenderer(content: view).uiImage?.size.height)
        #expect(renderedHeight < 276)
        let stage = view.padding(10).frame(width: 440, height: 296).background(.black).clipped()
        let rendered = try #require(ImageRenderer(content: stage).uiImage)
        if let path = ProcessInfo.processInfo.environment["VPSTUDIO_DISCOVER_CONTINUATION_RENDER"] {
            let name = "\(count)-\(largest ? "largest" : "standard").png"
            try #require(rendered.pngData()).write(to: URL(fileURLWithPath: path).appendingPathComponent(name))
        }
    }
    #endif

    @Test func unavailableProviderDoesNotPretendToHaveAnEmptyCollection() async {
        let provider = CollectionProvider(semantics: .unavailable)
        let model = DiscoverCollectionViewModel(providerFactory: { _ in provider })
        await model.load(kind: .popularMovies, configuration: configuration)
        #expect(model.semantics == .unavailable)
        #expect(!model.hasMore)
        #expect(await provider.calls.isEmpty)
    }

    @Test func overlappingPageRequestsAreCoalesced() async throws {
        let provider = CollectionProvider()
        await provider.configure([1: page(1, ["one"])], heldPage: 1)
        let model = DiscoverCollectionViewModel(providerFactory: { _ in provider })
        let task = Task { await model.load(kind: .popularMovies, configuration: configuration) }
        try await waitForHold(provider)
        await model.loadNextPage()
        #expect(await provider.calls.count == 1)
        await provider.release()
        await task.value
        #expect(!model.isLoading)
    }

    @Test func cancellationPreservesPagesAndAllowsRetry() async throws {
        let provider = CollectionProvider()
        await provider.configure([1: page(1, ["one"]), 2: page(2, ["two"])], heldPage: 2)
        let model = DiscoverCollectionViewModel(providerFactory: { _ in provider })
        await model.load(kind: .popularMovies, configuration: configuration)
        let task = Task { await model.loadNextPage() }
        try await waitForHold(provider)
        task.cancel()
        await provider.release()
        await task.value
        #expect(model.items.map(\.id) == ["one"])
        #expect(model.currentPage == 1)
        #expect(model.errorMessage == nil)
        #expect(!model.isLoading)
        await provider.configure([2: page(2, ["two"])])
        await model.loadNextPage()
        #expect(model.items.count == 2)
    }

    @Test func oldConfigurationCannotPublishIntoNewCollection() async throws {
        let old = CollectionProvider()
        let new = CollectionProvider()
        await old.configure([1: page(1, ["old"])], heldPage: 1)
        await new.configure([1: page(1, ["new"])])
        let model = DiscoverCollectionViewModel(providerFactory: { $0.omdbApiKey == "fixture" ? old : new })
        let task = Task { await model.load(kind: .popularMovies, configuration: configuration) }
        try await waitForHold(old)
        await model.load(kind: .topRatedMovies, configuration: MetadataProviderConfiguration(omdbApiKey: "changed"))
        await old.release()
        await task.value
        #expect(model.kind == .topRatedMovies)
        #expect(model.items.map(\.id) == ["new"])
        #expect(!model.isLoading)
    }
}
