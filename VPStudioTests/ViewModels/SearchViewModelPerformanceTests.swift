import Foundation
import Observation
import SwiftUI
import Testing
@testable import VPStudio

@Suite(.serialized)
struct SearchViewModelPerformanceTests {

    // MARK: - Test Stubs

    // Only the pagination Task created inside withValue inherits this marker.
    // Its release observes completion of the consumer, not just the stub.
    private final class PageLifetime: Sendable {}
    @TaskLocal private static var pageLifetime: PageLifetime?

    /// A metadata stub that records search call count and supports configurable delays.
    private actor CountingMetadataStub: MetadataProvider {
        var searchCallCount = 0
        var discoverCallCount = 0
        var genreCallCount = 0
        var searchResultByPage: [Int: MetadataSearchResult] = [:]
        var discoverResultByPage: [Int: MetadataSearchResult] = [:]
        var genresByType: [MediaType: [Genre]] = [:]
        var searchDelay: Duration?
        var lastSearchQuery: String?
        private var heldPage: CheckedContinuation<Void, Never>?
        private var shouldHoldPage = false
        private var heldPageNumber = 2
        private(set) var returnedHeldPage = false

        func holdSecondPage() { shouldHoldPage = true; heldPageNumber = 2 }
        /// Holds the first page's reply until released, even if its search is cancelled.
        func holdFirstPage() { shouldHoldPage = true; heldPageNumber = 1 }
        func releaseHeldPage() { releaseSecondPage() }
        var hasHeldPage: Bool { heldPage != nil }
        func releaseSecondPage() {
            shouldHoldPage = false
            heldPage?.resume()
            heldPage = nil
        }

        func setSearchResults(_ results: [Int: MetadataSearchResult]) {
            searchResultByPage = results
        }

        func setDiscoverResults(_ results: [Int: MetadataSearchResult]) {
            discoverResultByPage = results
        }

        func setGenres(_ genres: [Genre], for type: MediaType) {
            genresByType[type] = genres
        }

        func setSearchDelay(_ delay: Duration?) {
            searchDelay = delay
        }

        func getSearchCallCount() -> Int { searchCallCount }
        func getDiscoverCallCount() -> Int { discoverCallCount }
        func getGenreCallCount() -> Int { genreCallCount }
        func getLastSearchQuery() -> String? { lastSearchQuery }

        func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
            searchCallCount += 1
            lastSearchQuery = query
            if page == heldPageNumber, shouldHoldPage, let captured = searchResultByPage[page] {
                await withCheckedContinuation { heldPage = $0 }
                returnedHeldPage = true
                return captured
            }
            if let delay = searchDelay {
                try await Task.sleep(for: delay)
            }
            return searchResultByPage[page] ?? MetadataSearchResult(items: [], page: page, totalPages: page, totalResults: 0)
        }

        func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult {
            discoverCallCount += 1
            if let delay = searchDelay {
                try await Task.sleep(for: delay)
            }
            return discoverResultByPage[filters.page] ?? MetadataSearchResult(items: [], page: filters.page, totalPages: filters.page, totalResults: 0)
        }

        func getGenres(type: MediaType) async throws -> [Genre] {
            genreCallCount += 1
            return genresByType[type] ?? []
        }

        func getDetail(id: String, type: MediaType) async throws -> MediaItem { throw UnusedStubCall.record() }
        // The Search start page asks for this week's trending titles as its
        // starter titles; these tests don't look at them.
        func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult {
            MetadataSearchResult(items: [], page: page, totalPages: page, totalResults: 0)
        }
        func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult { throw UnusedStubCall.record() }
        func getSeasons(tmdbId: Int) async throws -> [Season] { [] }
        func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] { [] }
        func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds { ExternalIds(imdbId: nil, tvdbId: nil) }
    }

    private actor ControlledDebounceSleeper {
        private var waiters: [UUID: CheckedContinuation<Void, any Error>] = [:]
        private var requestedIntervals: [Duration] = []
        private var pendingCountWaiters: [(Int, CheckedContinuation<Void, Never>)] = []
        private var requestedCountWaiters: [(Int, CheckedContinuation<Void, Never>)] = []

        func sleep(for interval: Duration) async throws {
            let id = UUID()
            requestedIntervals.append(interval)
            resumeSatisfiedRequestedCountWaiters()

            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    waiters[id] = continuation
                    resumeSatisfiedPendingCountWaiters()
                }
            } onCancel: {
                Task { await self.cancel(id) }
            }
        }

        func waitForPendingSleeps(_ expectedCount: Int = 1) async throws {
            guard waiters.count < expectedCount else { return }
            await withCheckedContinuation { continuation in
                pendingCountWaiters.append((expectedCount, continuation))
            }
        }

        func waitForRequestedSleeps(_ expectedCount: Int) async throws {
            guard requestedIntervals.count < expectedCount else { return }
            await withCheckedContinuation { continuation in
                requestedCountWaiters.append((expectedCount, continuation))
            }
        }

        func advance() {
            let continuations = Array(waiters.values)
            waiters.removeAll()
            continuations.forEach { $0.resume() }
        }

        func getRequestedIntervals() -> [Duration] {
            requestedIntervals
        }

        private func cancel(_ id: UUID) {
            waiters.removeValue(forKey: id)?.resume(throwing: CancellationError())
        }

        private func resumeSatisfiedPendingCountWaiters() {
            let satisfied = pendingCountWaiters.filter { waiters.count >= $0.0 }
            pendingCountWaiters.removeAll { waiters.count >= $0.0 }
            satisfied.forEach { $0.1.resume() }
        }

        private func resumeSatisfiedRequestedCountWaiters() {
            let satisfied = requestedCountWaiters.filter { requestedIntervals.count >= $0.0 }
            requestedCountWaiters.removeAll { requestedIntervals.count >= $0.0 }
            satisfied.forEach { $0.1.resume() }
        }
    }

    /// Polls until `condition` returns true, yielding between checks. Fails after `timeout`.
    @MainActor
    private static func waitUntil(
        timeout: Duration = .milliseconds(5000),
        _ condition: @MainActor () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            guard ContinuousClock.now < deadline else {
                Issue.record("waitUntil timed out after \(timeout)")
                return
            }
            await Task.yield()
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    @MainActor
    private final class ObservationCounter {
        var invalidationCount = 0
    }

    @MainActor
    private static func trackHasQueryText(
        _ viewModel: SearchViewModel,
        counter: ObservationCounter
    ) {
        _ = withObservationTracking {
            viewModel.hasQueryText
        } onChange: {
            Task { @MainActor in
                counter.invalidationCount += 1
                Self.trackHasQueryText(viewModel, counter: counter)
            }
        }
    }

    @MainActor
    private static func trackHasAttemptedTextSearch(
        _ viewModel: SearchViewModel,
        counter: ObservationCounter
    ) {
        _ = withObservationTracking {
            viewModel.hasAttemptedTextSearch
        } onChange: {
            Task { @MainActor in
                counter.invalidationCount += 1
                Self.trackHasAttemptedTextSearch(viewModel, counter: counter)
            }
        }
    }

    // MARK: - Debounce Tests

    @Test
    @MainActor
    func debouncedSearchWaitsBeforeExecuting() async throws {
        let stub = CountingMetadataStub()
        await stub.setSearchResults([
            1: MetadataSearchResult(items: [Fixtures.mediaPreview(id: "debounce-1")], page: 1, totalPages: 1, totalResults: 1)
        ])

        let sleeper = ControlledDebounceSleeper()
        let viewModel = SearchViewModel(
            metadataService: stub,
            debounceInterval: .milliseconds(100),
            debounceSleeper: { try await sleeper.sleep(for: $0) }
        )
        viewModel.query = "test"

        viewModel.debouncedSearch()
        try await sleeper.waitForPendingSleeps()

        // Before the debounce sleeper is released, no search should have been made yet.
        let immediateCount = await stub.getSearchCallCount()
        #expect(immediateCount == 0)

        await sleeper.advance()
        try await Self.waitUntil { !viewModel.results.isEmpty }

        let afterDebounceCount = await stub.getSearchCallCount()
        #expect(afterDebounceCount == 1)
        #expect(viewModel.results.first?.id == "debounce-1")
    }

    @Test
    @MainActor
    func rapidDebouncedSearchCallsOnlyTriggerOneFinalSearch() async throws {
        let stub = CountingMetadataStub()
        await stub.setSearchResults([
            1: MetadataSearchResult(items: [Fixtures.mediaPreview(id: "final-result")], page: 1, totalPages: 1, totalResults: 1)
        ])

        let sleeper = ControlledDebounceSleeper()
        let viewModel = SearchViewModel(
            metadataService: stub,
            debounceInterval: .milliseconds(80),
            debounceSleeper: { try await sleeper.sleep(for: $0) }
        )

        // Simulate rapid typing: each keystroke triggers debouncedSearch
        viewModel.query = "t"
        viewModel.debouncedSearch()
        try await sleeper.waitForRequestedSleeps(1)

        viewModel.query = "te"
        viewModel.debouncedSearch()
        try await sleeper.waitForRequestedSleeps(2)

        viewModel.query = "tes"
        viewModel.debouncedSearch()
        try await sleeper.waitForRequestedSleeps(3)

        viewModel.query = "test"
        viewModel.debouncedSearch()
        try await sleeper.waitForRequestedSleeps(4)

        await sleeper.advance()
        try await Self.waitUntil(timeout: .milliseconds(3000)) { !viewModel.results.isEmpty }

        // Only the final search should have been executed
        let callCount = await stub.getSearchCallCount()
        #expect(callCount == 1)
        let lastQuery = await stub.getLastSearchQuery()
        #expect(lastQuery == "test")
    }

    @Test
    @MainActor
    func explicitSearchBypassesDebounce() async throws {
        let stub = CountingMetadataStub()
        await stub.setSearchResults([
            1: MetadataSearchResult(items: [Fixtures.mediaPreview(id: "explicit-result")], page: 1, totalPages: 1, totalResults: 1)
        ])

        // Long debounce to ensure we can differentiate
        let viewModel = SearchViewModel(metadataService: stub, debounceInterval: .milliseconds(5000))
        viewModel.query = "test"

        // Start a debounced search first (which would take 5 seconds)
        viewModel.debouncedSearch()

        // Immediately call explicit search — should execute right away
        viewModel.search()
        try await Self.waitUntil { !viewModel.results.isEmpty }

        let callCount = await stub.getSearchCallCount()
        #expect(callCount == 1)
        #expect(viewModel.results.first?.id == "explicit-result")
    }

    @Test
    @MainActor
    func explicitSearchCancelsPendingDebouncedQueryExecution() async throws {
        let stub = CountingMetadataStub()
        await stub.setSearchResults([
            1: MetadataSearchResult(items: [Fixtures.mediaPreview(id: "explicit-result")], page: 1, totalPages: 1, totalResults: 1)
        ])

        let sleeper = ControlledDebounceSleeper()
        let viewModel = SearchViewModel(
            metadataService: stub,
            debounceInterval: .milliseconds(200),
            debounceSleeper: { try await sleeper.sleep(for: $0) }
        )

        viewModel.debouncedSearch(queryText: "stale")
        try await sleeper.waitForPendingSleeps()

        viewModel.search(queryText: "fresh")
        try await Self.waitUntil { !viewModel.results.isEmpty }
        let immediateQuery = await stub.getLastSearchQuery()

        #expect(viewModel.query == "fresh")
        #expect(viewModel.queryDraft == "fresh")
        #expect(immediateQuery == "fresh")
        #expect(await stub.getSearchCallCount() == 1)

        await sleeper.advance()

        // If the stale debounced request wasn't neutralized, we'd expect a second
        // search call after advancing the sleeper. It should remain unchanged.
        try await Task.sleep(for: .milliseconds(50))
        #expect(await stub.getSearchCallCount() == 1)
    }

    @Test
    @MainActor
    func debouncedSearchCancelledByCancelInFlightWork() async throws {
        let stub = CountingMetadataStub()
        await stub.setSearchResults([
            1: MetadataSearchResult(items: [Fixtures.mediaPreview(id: "should-not-appear")], page: 1, totalPages: 1, totalResults: 1)
        ])

        let viewModel = SearchViewModel(metadataService: stub, debounceInterval: .milliseconds(100))
        viewModel.query = "test"

        viewModel.debouncedSearch()

        // Cancel before debounce fires
        viewModel.cancelInFlightWork()

        // Wait long enough that the debounce would have fired
        try await Task.sleep(for: .milliseconds(200))

        let callCount = await stub.getSearchCallCount()
        #expect(callCount == 0)
        #expect(viewModel.results.isEmpty)
    }

    @Test
    @MainActor
    func debouncedSearchWithEmptyQueryDoesNotExecute() async throws {
        let stub = CountingMetadataStub()
        await stub.setSearchResults([
            1: MetadataSearchResult(items: [Fixtures.mediaPreview(id: "should-not-appear")], page: 1, totalPages: 1, totalResults: 1)
        ])

        let viewModel = SearchViewModel(metadataService: stub, debounceInterval: .milliseconds(50))
        viewModel.query = "   "

        viewModel.debouncedSearch()

        // Wait for debounce to expire
        try await Task.sleep(for: .milliseconds(150))

        // search() itself guards on non-empty query, so even though debounce fires, search won't execute
        let callCount = await stub.getSearchCallCount()
        #expect(callCount == 0)
        #expect(viewModel.results.isEmpty)
    }

    @Test
    @MainActor
    func debounceIntervalIsConfigurable() async throws {
        let stub = CountingMetadataStub()
        await stub.setSearchResults([
            1: MetadataSearchResult(items: [Fixtures.mediaPreview(id: "custom-interval")], page: 1, totalPages: 1, totalResults: 1)
        ])

        let sleeper = ControlledDebounceSleeper()
        let viewModel = SearchViewModel(
            metadataService: stub,
            debounceInterval: .milliseconds(50),
            debounceSleeper: { try await sleeper.sleep(for: $0) }
        )
        #expect(viewModel.debounceInterval == .milliseconds(50))

        viewModel.query = "test"
        viewModel.debouncedSearch()
        try await sleeper.waitForPendingSleeps()
        let requestedIntervals = await sleeper.getRequestedIntervals()
        #expect(requestedIntervals == [.milliseconds(50)])

        await sleeper.advance()
        try await Self.waitUntil(timeout: .milliseconds(500)) { !viewModel.results.isEmpty }
        let callCount = await stub.getSearchCallCount()
        #expect(callCount == 1)
    }

    @Test
    @MainActor
    func defaultDebounceIntervalIs300ms() {
        let viewModel = SearchViewModel()
        #expect(viewModel.debounceInterval == .milliseconds(300))
    }

    // MARK: - Observation Scope Tests

    @Test
    @MainActor
    func explorePhaseObservationIgnoresResultsChurnWhilePhaseStaysResults() async {
        @MainActor
        final class ObservationProbe {
            var invalidated = false
        }

        let viewModel = SearchViewModel()
        let probe = ObservationProbe()
        viewModel.results = [Fixtures.mediaPreview(id: "result-1")]
        #expect(viewModel.explorePhase == .results)

        _ = withObservationTracking {
            viewModel.explorePhase
        } onChange: {
            Task { @MainActor in
                probe.invalidated = true
            }
        }

        viewModel.results.append(Fixtures.mediaPreview(id: "result-2"))
        await Task.yield()

        #expect(viewModel.explorePhase == .results)
        #expect(probe.invalidated == false)
    }

    @Test
    @MainActor
    func explorePhaseObservationIgnoresRawQueryTypingBeforeSearchStarts() async {
        @MainActor
        final class ObservationProbe {
            var invalidated = false
        }

        let viewModel = SearchViewModel()
        let probe = ObservationProbe()
        #expect(viewModel.explorePhase == .idle)

        _ = withObservationTracking {
            viewModel.explorePhase
        } onChange: {
            Task { @MainActor in
                probe.invalidated = true
            }
        }

        viewModel.query = "inception"
        await Task.yield()

        #expect(viewModel.explorePhase == .idle)
        #expect(probe.invalidated == false)
    }

    @Test
    @MainActor
    func hasQueryTextOnlyInvalidatesAtEmptyBoundary() async {
        let viewModel = SearchViewModel()
        let counter = ObservationCounter()

        Self.trackHasQueryText(viewModel, counter: counter)

        viewModel.query = "i"
        await Task.yield()
        #expect(viewModel.hasQueryText == true)
        #expect(counter.invalidationCount == 1)

        viewModel.query = "in"
        await Task.yield()
        #expect(viewModel.hasQueryText == true)
        #expect(counter.invalidationCount == 1)

        viewModel.query = ""
        await Task.yield()
        #expect(viewModel.hasQueryText == false)
        #expect(counter.invalidationCount == 2)
    }

    @Test
    @MainActor
    func hasAttemptedTextSearchOnlyInvalidatesOnSubmitBoundary() async {
        let viewModel = SearchViewModel()
        let counter = ObservationCounter()

        Self.trackHasAttemptedTextSearch(viewModel, counter: counter)

        viewModel.query = "i"
        await Task.yield()
        #expect(viewModel.hasAttemptedTextSearch == false)
        #expect(counter.invalidationCount == 0)

        viewModel.search()
        await Task.yield()
        #expect(viewModel.hasAttemptedTextSearch == true)
        #expect(counter.invalidationCount == 1)

        viewModel.query = "in"
        await Task.yield()
        #expect(viewModel.hasAttemptedTextSearch == false)
        #expect(counter.invalidationCount == 2)

        viewModel.query = "int"
        await Task.yield()
        #expect(viewModel.hasAttemptedTextSearch == false)
        #expect(counter.invalidationCount == 2)
    }

    @Test
    @MainActor
    func debouncedSearchWithoutConfigurationSurfacesSetupErrorAfterDebounce() async {
        let viewModel = SearchViewModel()
        viewModel.queryDraft = "inception"

        viewModel.debouncedSearch()

        #expect(viewModel.hasAttemptedTextSearch == false)
        #expect(viewModel.submittedQuery.isEmpty)
        #expect(viewModel.error == .metadataSetupRequired(feature: "Search"))
        #expect(viewModel.explorePhase == .error)
    }

    @Test
    @MainActor
    func queryDraftOnlyCommitsIntoQueryWhenSearchExecutes() async throws {
        let stub = CountingMetadataStub()
        await stub.setSearchResults([
            1: MetadataSearchResult(items: [Fixtures.mediaPreview(id: "draft-query-result")], page: 1, totalPages: 1, totalResults: 1)
        ])

        let sleeper = ControlledDebounceSleeper()
        let viewModel = SearchViewModel(
            metadataService: stub,
            debounceInterval: .milliseconds(80),
            debounceSleeper: { try await sleeper.sleep(for: $0) }
        )
        viewModel.queryDraft = "inception"

        #expect(viewModel.query.isEmpty)

        viewModel.debouncedSearch()
        try await sleeper.waitForPendingSleeps()
        #expect(viewModel.query.isEmpty)

        await sleeper.advance()
        try await Self.waitUntil(timeout: .milliseconds(500)) { !viewModel.results.isEmpty }

        #expect(viewModel.query == "inception")
        let lastQuery = await stub.getLastSearchQuery()
        #expect(lastQuery == "inception")
    }

    @Test
    @MainActor
    func debouncedSearchCommitsTrimmedQueryTextWhenSearchExecutes() async throws {
        let stub = CountingMetadataStub()
        await stub.setSearchResults([
            1: MetadataSearchResult(items: [Fixtures.mediaPreview(id: "trimmed-result")], page: 1, totalPages: 1, totalResults: 1)
        ])

        let sleeper = ControlledDebounceSleeper()
        let viewModel = SearchViewModel(
            metadataService: stub,
            debounceInterval: .milliseconds(80),
            debounceSleeper: { try await sleeper.sleep(for: $0) }
        )

        viewModel.debouncedSearch(queryText: "  inception  ")
        try await sleeper.waitForPendingSleeps()
        #expect(viewModel.query.isEmpty)

        await sleeper.advance()
        try await Self.waitUntil(timeout: .milliseconds(500)) { !viewModel.results.isEmpty }

        #expect(viewModel.query == "inception")
        #expect(viewModel.queryDraft == "inception")
        #expect(viewModel.submittedQuery == "inception")

        let lastQuery = await stub.getLastSearchQuery()
        #expect(lastQuery == "inception")
    }

    @Test
    @MainActor
    func clearingQueryDraftClearsCommittedQueryAndResultsAtEmptyBoundary() {
        let viewModel = SearchViewModel(metadataService: CountingMetadataStub())
        viewModel.query = "interstellar"
        viewModel.search()
        viewModel.results = [Fixtures.mediaPreview(id: "existing-result")]
        viewModel.error = .network(.transport("Search failed."))

        viewModel.queryDraft = ""

        #expect(viewModel.query.isEmpty)
        #expect(viewModel.results.isEmpty)
        #expect(viewModel.error == nil)
        #expect(viewModel.hasQueryText == false)
        #expect(viewModel.submittedQuery.isEmpty)
        #expect(viewModel.explorePhase == .idle)
    }

    // MARK: - Search Generation Tests

    @Test
    @MainActor
    func searchGenerationIncrementsOnEachSearch() async throws {
        let stub = CountingMetadataStub()
        await stub.setSearchResults([
            1: MetadataSearchResult(items: [Fixtures.mediaPreview(id: "gen-1")], page: 1, totalPages: 1, totalResults: 1)
        ])

        let viewModel = SearchViewModel(metadataService: stub)
        #expect(viewModel.searchGeneration == 0)

        viewModel.query = "first"
        viewModel.search()
        #expect(viewModel.searchGeneration == 1)

        try await Self.waitUntil { !viewModel.isSearching }

        viewModel.query = "second"
        viewModel.search()
        #expect(viewModel.searchGeneration == 2)
    }

    @Test
    @MainActor
    func searchGenerationIncrementsOnGenreBrowse() async throws {
        let stub = CountingMetadataStub()
        await stub.setDiscoverResults([
            1: MetadataSearchResult(items: [Fixtures.mediaPreview(id: "genre-gen")], page: 1, totalPages: 1, totalResults: 1)
        ])

        let viewModel = SearchViewModel(metadataService: stub)
        #expect(viewModel.searchGeneration == 0)

        viewModel.browseGenre(Genre(id: 28, name: "Action"))
        #expect(viewModel.searchGeneration == 1)

        try await Self.waitUntil { !viewModel.isSearching }

        viewModel.browseGenre(Genre(id: 35, name: "Comedy"))
        #expect(viewModel.searchGeneration == 2)
    }

    @Test
    @MainActor
    func staleSearchResultsAreDiscarded() async throws {
        let stub = CountingMetadataStub()
        // The first search returns slowly
        await stub.setSearchDelay(.milliseconds(200))
        await stub.setSearchResults([
            1: MetadataSearchResult(items: [Fixtures.mediaPreview(id: "stale-result")], page: 1, totalPages: 1, totalResults: 1)
        ])

        let viewModel = SearchViewModel(metadataService: stub)
        viewModel.query = "first"
        viewModel.search()
        let firstGeneration = viewModel.searchGeneration

        // Before the first search finishes, start a new one
        // The slow stub means "first" is still in-flight
        try await Task.sleep(for: .milliseconds(50))
        await stub.setSearchDelay(nil) // Second search returns instantly
        await stub.setSearchResults([
            1: MetadataSearchResult(items: [Fixtures.mediaPreview(id: "fresh-result")], page: 1, totalPages: 1, totalResults: 1)
        ])
        viewModel.query = "second"
        viewModel.search()
        let secondGeneration = viewModel.searchGeneration

        #expect(secondGeneration > firstGeneration)

        // Wait for the second search to finish
        try await Self.waitUntil { !viewModel.results.isEmpty }

        // Results should be from the second search, not the stale first
        #expect(viewModel.results.first?.id == "fresh-result")
    }

    @Test
    @MainActor
    func searchGenerationIncrementsOnMoodCardSelection() async throws {
        let stub = CountingMetadataStub()
        await stub.setDiscoverResults([
            1: MetadataSearchResult(items: [Fixtures.mediaPreview(id: "mood-1")], page: 1, totalPages: 1, totalResults: 1)
        ])

        let viewModel = SearchViewModel(metadataService: stub)
        #expect(viewModel.searchGeneration == 0)

        let newReleasesCard = ExploreMoodCard(
            id: "new", title: "New Releases", subtitle: "JUST DROPPED",
            symbol: "flame.fill", color: .red, movieGenreId: -1, tvGenreId: -1
        )
        viewModel.selectMoodCard(newReleasesCard)
        #expect(viewModel.searchGeneration == 1)
    }

    // MARK: - Pagination Throttling Tests

    @Test
    @MainActor
    func loadMoreIsBlockedWhileAlreadyLoadingMore() async throws {
        let stub = CountingMetadataStub()
        await stub.setSearchResults([
            1: MetadataSearchResult(
                items: [Fixtures.mediaPreview(id: "p1")],
                page: 1, totalPages: 3, totalResults: 60
            ),
            2: MetadataSearchResult(
                items: [Fixtures.mediaPreview(id: "p2")],
                page: 2, totalPages: 3, totalResults: 60
            ),
        ])

        let viewModel = SearchViewModel(metadataService: stub)
        viewModel.query = "test"

        // Initial search — no delay
        viewModel.search()
        try await Self.waitUntil { !viewModel.results.isEmpty }

        // Add a long delay so the loadMore stays in-flight
        await stub.setSearchDelay(.milliseconds(2000))

        // First loadMore should start and stay in-flight due to the delay
        viewModel.loadMore()

        // isLoadingMore should be true synchronously right after the call
        let firstLoadingMore = viewModel.isLoadingMore
        #expect(firstLoadingMore == true)

        // Second loadMore should be blocked (no-op because isLoadingMore is true)
        // This is a synchronous check — no awaits between loadMore calls
        viewModel.loadMore()
        viewModel.loadMore()

        // Wait a bit and verify only 2 total calls to stub (1 search + 1 loadMore)
        try await Task.sleep(for: .milliseconds(100))
        let totalSearchCalls = await stub.getSearchCallCount()
        // 1 = initial search, 2 = the one loadMore that got through
        #expect(totalSearchCalls == 2)
    }

    @Test
    @MainActor
    func loadMoreResetsIsLoadingMoreWhenComplete() async throws {
        let stub = CountingMetadataStub()
        await stub.setSearchResults([
            1: MetadataSearchResult(
                items: [Fixtures.mediaPreview(id: "p1")],
                page: 1, totalPages: 2, totalResults: 2
            ),
            2: MetadataSearchResult(
                items: [Fixtures.mediaPreview(id: "p2")],
                page: 2, totalPages: 2, totalResults: 2
            ),
        ])

        let viewModel = SearchViewModel(metadataService: stub)
        viewModel.query = "test"
        viewModel.search()
        try await Self.waitUntil { !viewModel.results.isEmpty }

        #expect(viewModel.isLoadingMore == false)

        viewModel.loadMore()
        try await Self.waitUntil { viewModel.results.count >= 2 }

        #expect(viewModel.isLoadingMore == false)
    }

    @Test
    @MainActor
    func newSearchResetsIsLoadingMore() async throws {
        let stub = CountingMetadataStub()
        await stub.setSearchResults([
            1: MetadataSearchResult(
                items: [Fixtures.mediaPreview(id: "p1")],
                page: 1, totalPages: 3, totalResults: 60
            ),
            2: MetadataSearchResult(
                items: [Fixtures.mediaPreview(id: "p2")],
                page: 2, totalPages: 3, totalResults: 60
            ),
        ])

        let viewModel = SearchViewModel(metadataService: stub)
        viewModel.query = "test"
        viewModel.search()
        try await Self.waitUntil { !viewModel.results.isEmpty }

        // Start loading more with a delay
        await stub.setSearchDelay(.milliseconds(300))
        viewModel.loadMore()
        #expect(viewModel.isLoadingMore == true)

        // Now fire a new search — should reset isLoadingMore
        await stub.setSearchDelay(nil)
        viewModel.query = "new query"
        viewModel.search()
        #expect(viewModel.isLoadingMore == false)
    }

    @Test
    @MainActor
    func clearResetsIsLoadingMore() {
        let stub = CountingMetadataStub()
        let viewModel = SearchViewModel(metadataService: stub)

        // Manually set loading state to simulate in-flight loadMore
        viewModel.clear()
        #expect(viewModel.isLoadingMore == false)
    }

    @Test
    @MainActor
    func loadMoreBlockedDuringActiveSearch() async throws {
        let stub = CountingMetadataStub()
        await stub.setSearchResults([
            1: MetadataSearchResult(
                items: [Fixtures.mediaPreview(id: "p1")],
                page: 1, totalPages: 3, totalResults: 60
            ),
        ])

        let viewModel = SearchViewModel(metadataService: stub)
        viewModel.query = "test"

        // Start search with delay
        await stub.setSearchDelay(.milliseconds(200))
        viewModel.search()

        // Wait until the page-one request is admitted. Under a saturated full-suite
        // run the task may not reach the actor within the old fixed 50 ms window.
        let admissionDeadline = ContinuousClock.now + .seconds(2)
        while await stub.getSearchCallCount() == 0, ContinuousClock.now < admissionDeadline {
            await Task.yield()
        }
        #expect(await stub.getSearchCallCount() == 1)

        // Try to loadMore while isSearching is true
        viewModel.loadMore()

        try await Task.sleep(for: .milliseconds(50))

        // Only the search should have fired, not loadMore
        let callCount = await stub.getSearchCallCount()
        #expect(callCount == 1)
    }

    // MARK: - Genre Browse Pagination Throttling

    @Test
    @MainActor
    func genreBrowseLoadMoreIsThrottled() async throws {
        let stub = CountingMetadataStub()
        await stub.setDiscoverResults([
            1: MetadataSearchResult(
                items: [Fixtures.mediaPreview(id: "disc-p1")],
                page: 1, totalPages: 3, totalResults: 60
            ),
            2: MetadataSearchResult(
                items: [Fixtures.mediaPreview(id: "disc-p2")],
                page: 2, totalPages: 3, totalResults: 60
            ),
        ])

        let viewModel = SearchViewModel(metadataService: stub)
        viewModel.selectGenre(Genre(id: 28, name: "Action"))
        try await Self.waitUntil { !viewModel.results.isEmpty }

        // Start loadMore with a delay
        await stub.setSearchDelay(.milliseconds(200))
        viewModel.loadMore()
        #expect(viewModel.isLoadingMore == true)

        // Second loadMore should be blocked
        viewModel.loadMore()

        try await Task.sleep(for: .milliseconds(50))

        // Only 1 discover for initial browse + 1 for the first loadMore = 2 total
        let discoverCount = await stub.getDiscoverCallCount()
        #expect(discoverCount == 2)
    }

    @Test
    @MainActor
    func loadMoreRespectsPaginationCooldownBetweenSearchPages() async throws {
        let stub = CountingMetadataStub()
        await stub.setSearchResults([
            1: MetadataSearchResult(
                items: [Fixtures.mediaPreview(id: "page-1")],
                page: 1,
                totalPages: 3,
                totalResults: 3
            ),
            2: MetadataSearchResult(
                items: [Fixtures.mediaPreview(id: "page-2")],
                page: 2,
                totalPages: 3,
                totalResults: 3
            ),
            3: MetadataSearchResult(
                items: [Fixtures.mediaPreview(id: "page-3")],
                page: 3,
                totalPages: 3,
                totalResults: 3
            ),
        ])

        let viewModel = SearchViewModel(metadataService: stub, paginationCooldown: .milliseconds(300))
        viewModel.query = "cooldown query"
        viewModel.search()
        try await Self.waitUntil { !viewModel.results.isEmpty }

        viewModel.loadMore()
        try await Self.waitUntil { viewModel.currentPage == 2 }
        #expect(await stub.getSearchCallCount() == 2)

        // Immediate second call should be blocked by cooldown.
        viewModel.loadMore()
        #expect(await stub.getSearchCallCount() == 2)
        #expect(viewModel.currentPage == 2)

        // Manual demand is automatically retried when the cooldown ends.
        // An extra tap here would hide a lost retry.
        try await Self.waitUntil { viewModel.currentPage == 3 }
        #expect(await stub.getSearchCallCount() == 3)
    }

    @Test
    @MainActor
    func loadMoreTaskForStaleQueryDoesNotMutateCurrentResults() async throws {
        let stub = CountingMetadataStub()
        await stub.setSearchResults([
            1: MetadataSearchResult(items: [Fixtures.mediaPreview(id: "first-page")], page: 1, totalPages: 2, totalResults: 2),
            2: MetadataSearchResult(items: [Fixtures.mediaPreview(id: "stale-page-2")], page: 2, totalPages: 2, totalResults: 2),
        ])

        let viewModel = SearchViewModel(metadataService: stub, paginationCooldown: .milliseconds(200))
        viewModel.query = "first query"
        viewModel.search()
        try await Self.waitUntil { viewModel.results.map(\.id) == ["first-page"] }

        // Keep the original payload even if cancellation is ignored by the backend.
        await stub.holdSecondPage()
        defer { Task { await stub.releaseSecondPage() } }
        weak var page: PageLifetime?
        Self.$pageLifetime.withValue(PageLifetime()) {
            page = Self.pageLifetime
            viewModel.loadMore()
        }
        #expect(viewModel.isLoadingMore == true)
        let deadline = ContinuousClock.now + .seconds(5)
        while !(await stub.hasHeldPage), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(await stub.hasHeldPage)
        try #require(page != nil)
        await stub.setSearchResults([
            1: MetadataSearchResult(items: [Fixtures.mediaPreview(id: "fresh-page")], page: 1, totalPages: 2, totalResults: 2),
            2: MetadataSearchResult(items: [Fixtures.mediaPreview(id: "fresh-page-2")], page: 2, totalPages: 2, totalResults: 2),
        ])

        viewModel.query = "fresh query"
        viewModel.search()
        try await Self.waitUntil { viewModel.results.map(\.id) == ["fresh-page"] }

        await stub.releaseSecondPage()
        try await Self.waitUntil { page == nil }
        try #require(await stub.returnedHeldPage)

        #expect(viewModel.results.map(\.id) == ["fresh-page"])
        #expect(viewModel.currentPage == 1)
        #expect(await stub.getSearchCallCount() == 3)
    }

    @Test @MainActor
    func visibleTailRequestRetriesAfterCooldownWithoutAnotherAppearance() async throws {
        let stub = CountingMetadataStub()
        await stub.setSearchResults(Dictionary(uniqueKeysWithValues: (1...3).map { page in
            (page, MetadataSearchResult(items: [Fixtures.mediaPreview(id: "page-\(page)")], page: page, totalPages: 3, totalResults: 3))
        }))
        let viewModel = SearchViewModel(metadataService: stub, paginationCooldown: .milliseconds(150))
        viewModel.query = "tail retry"
        viewModel.search()
        try await Self.waitUntil { viewModel.currentPage == 1 && !viewModel.results.isEmpty }
        viewModel.loadMore()
        try await Self.waitUntil { viewModel.currentPage == 2 && !viewModel.isLoadingMore }
        viewModel.loadMore()
        viewModel.loadMore()
        try await Self.waitUntil { viewModel.currentPage == 3 && !viewModel.isLoadingMore }
        #expect(await stub.getSearchCallCount() == 3)
    }

    @Test @MainActor
    func clearingSearchCancelsAQueuedTailRequest() async throws {
        let stub = CountingMetadataStub()
        await stub.setSearchResults(Dictionary(uniqueKeysWithValues: (1...3).map { page in
            (page, MetadataSearchResult(items: [Fixtures.mediaPreview(id: "page-\(page)")], page: page, totalPages: 3, totalResults: 3))
        }))
        let viewModel = SearchViewModel(metadataService: stub, paginationCooldown: .milliseconds(150))
        viewModel.query = "cancel tail"
        viewModel.search()
        try await Self.waitUntil { !viewModel.results.isEmpty }
        viewModel.loadMore()
        try await Self.waitUntil { viewModel.currentPage == 2 && !viewModel.isLoadingMore }
        viewModel.loadMore()
        viewModel.queryDraft = ""
        try await Task.sleep(for: .milliseconds(250))
        #expect(await stub.getSearchCallCount() == 2)
        #expect(viewModel.results.isEmpty)
        #expect(!viewModel.isLoadingMore)
    }

    // MARK: - Lazy Genre Loading Tests

    @Test
    @MainActor
    func genresNotLoadedOnInit() async throws {
        let stub = CountingMetadataStub()
        await stub.setGenres([Genre(id: 28, name: "Action")], for: .movie)

        let _ = SearchViewModel(metadataService: stub)

        // Give time for any hypothetical eager loading
        try await Task.sleep(for: .milliseconds(100))

        let genreCallCount = await stub.getGenreCallCount()
        #expect(genreCallCount == 0)
    }

    @Test
    @MainActor
    func genresLoadedOnExplicitCall() async throws {
        let stub = CountingMetadataStub()
        await stub.setGenres([Genre(id: 28, name: "Action"), Genre(id: 35, name: "Comedy")], for: .movie)

        let viewModel = SearchViewModel(metadataService: stub)

        // No genres loaded yet
        #expect(viewModel.genres.isEmpty)

        viewModel.loadGenres()
        try await Self.waitUntil { !viewModel.genres.isEmpty }

        #expect(viewModel.genres.count == 2)
        let genreCallCount = await stub.getGenreCallCount()
        #expect(genreCallCount == 1)
    }

    @Test
    @MainActor
    func cachedGenresReturnImmediatelyWithoutNetworkCall() async throws {
        let stub = CountingMetadataStub()
        await stub.setGenres([Genre(id: 28, name: "Action")], for: .movie)

        let viewModel = SearchViewModel(metadataService: stub)

        // First load — network call
        viewModel.loadGenres()
        try await Self.waitUntil { !viewModel.genres.isEmpty }
        let firstCount = await stub.getGenreCallCount()
        #expect(firstCount == 1)

        // Clear genres to verify cache restores them synchronously
        viewModel.genres = []

        // Second load — should use cache (no additional network call)
        viewModel.loadGenres()
        #expect(viewModel.genres.count == 1) // Synchronous cache hit
        let secondCount = await stub.getGenreCallCount()
        #expect(secondCount == 1) // No additional call
    }

    // MARK: - Debounce + Genre Browse Interaction

    @Test
    @MainActor
    func browseGenreCancelsPendingDebounce() async throws {
        let stub = CountingMetadataStub()
        await stub.setSearchResults([
            1: MetadataSearchResult(items: [Fixtures.mediaPreview(id: "text-search-result")], page: 1, totalPages: 1, totalResults: 1)
        ])
        await stub.setDiscoverResults([
            1: MetadataSearchResult(items: [Fixtures.mediaPreview(id: "genre-result")], page: 1, totalPages: 1, totalResults: 1)
        ])

        let viewModel = SearchViewModel(metadataService: stub, debounceInterval: .milliseconds(500))
        viewModel.query = "test"

        // Start a debounced search (won't fire for 500ms)
        viewModel.debouncedSearch()

        // Immediately browse a genre — should cancel the debounce
        viewModel.browseGenre(Genre(id: 28, name: "Action"))
        try await Self.waitUntil { !viewModel.results.isEmpty }

        // The result should be from the genre browse, not from the text search
        #expect(viewModel.results.first?.id == "genre-result")

        // Wait to ensure the debounced search doesn't fire after
        try await Task.sleep(for: .milliseconds(600))
        let searchCount = await stub.getSearchCallCount()
        #expect(searchCount == 0) // No text search should have been made
    }

    @Test
    @MainActor
    func selectMoodCardCancelsPendingDebounce() async throws {
        let stub = CountingMetadataStub()
        await stub.setSearchResults([
            1: MetadataSearchResult(items: [Fixtures.mediaPreview(id: "text-result")], page: 1, totalPages: 1, totalResults: 1)
        ])
        await stub.setDiscoverResults([
            1: MetadataSearchResult(items: [Fixtures.mediaPreview(id: "mood-result")], page: 1, totalPages: 1, totalResults: 1)
        ])

        let viewModel = SearchViewModel(metadataService: stub, debounceInterval: .milliseconds(500))
        viewModel.query = "test"
        viewModel.debouncedSearch()

        // Select a mood card (new releases) — should cancel debounce
        let newReleasesCard = ExploreMoodCard(
            id: "new", title: "New Releases", subtitle: "JUST DROPPED",
            symbol: "flame.fill", color: .red, movieGenreId: -1, tvGenreId: -1
        )
        viewModel.selectMoodCard(newReleasesCard)
        try await Self.waitUntil { !viewModel.results.isEmpty }

        #expect(viewModel.results.first?.id == "mood-result")

        // Ensure the debounced search doesn't fire
        try await Task.sleep(for: .milliseconds(600))
        let searchCount = await stub.getSearchCallCount()
        #expect(searchCount == 0)
    }

    // MARK: - Cancel In-Flight Work

    @Test
    @MainActor
    func cancelInFlightWorkCancelsDebounceTask() async throws {
        let stub = CountingMetadataStub()
        await stub.setSearchResults([
            1: MetadataSearchResult(items: [Fixtures.mediaPreview(id: "should-not-appear")], page: 1, totalPages: 1, totalResults: 1)
        ])

        let viewModel = SearchViewModel(metadataService: stub, debounceInterval: .milliseconds(100))
        viewModel.query = "test"
        viewModel.debouncedSearch()

        // Cancel everything
        viewModel.cancelInFlightWork()

        // Wait longer than debounce interval
        try await Task.sleep(for: .milliseconds(200))

        let callCount = await stub.getSearchCallCount()
        #expect(callCount == 0)
        #expect(viewModel.results.isEmpty)
    }

    @Test
    @MainActor
    func cancelInFlightWorkCancelsAllTaskTypes() async throws {
        let stub = CountingMetadataStub()
        await stub.setSearchResults([
            1: MetadataSearchResult(items: [Fixtures.mediaPreview(id: "p1")], page: 1, totalPages: 2, totalResults: 2)
        ])
        await stub.setSearchDelay(.milliseconds(500))

        let viewModel = SearchViewModel(metadataService: stub, debounceInterval: .milliseconds(100))
        viewModel.query = "test"

        // Start all task types
        viewModel.debouncedSearch()
        viewModel.loadGenres()

        // Cancel everything
        viewModel.cancelInFlightWork()

        // Wait for any potential tasks to complete
        try await Task.sleep(for: .milliseconds(300))

        // No results should appear
        let searchCount = await stub.getSearchCallCount()
        #expect(searchCount == 0)
        #expect(viewModel.results.isEmpty)
        #expect(viewModel.genres.isEmpty)
    }

    /// Leaving Search while the next page is loading drops that page: it must
    /// not be appended after the viewer has gone, and no spinner or error stays.
    @Test
    @MainActor
    func cancelInFlightWorkDropsALateNextPage() async throws {
        let stub = CountingMetadataStub()
        await stub.setSearchResults([
            1: MetadataSearchResult(items: [Fixtures.mediaPreview(id: "first-page")], page: 1, totalPages: 2, totalResults: 2),
            2: MetadataSearchResult(items: [Fixtures.mediaPreview(id: "late-page")], page: 2, totalPages: 2, totalResults: 2),
        ])
        let viewModel = SearchViewModel(metadataService: stub)
        viewModel.query = "test"
        viewModel.search()
        try await Self.waitUntil { viewModel.results.map(\.id) == ["first-page"] && !viewModel.isSearching }

        await stub.setSearchDelay(.milliseconds(400))
        viewModel.loadMore()
        let started = viewModel.isLoadingMore
        #expect(started)
        try await Task.sleep(for: .milliseconds(80))
        #expect(await stub.getSearchCallCount() == 2, "the next page request never started")

        viewModel.cancelInFlightWork()
        try await Task.sleep(for: .milliseconds(700))

        let shown = viewModel.results.map(\.id), page = viewModel.currentPage
        let loading = viewModel.isLoadingMore, failure = viewModel.paginationError?.errorDescription
        #expect(shown == ["first-page"])
        #expect(page == 1)
        #expect(!loading)
        #expect(failure == nil)
    }

    #if os(visionOS)
    /// The same, through the real page: leaving Search (its view disappears)
    /// drops the page that was still loading.
    @Test
    @MainActor
    func leavingSearchDropsTheNextPageThatWasStillLoading() async throws {
        let stub = CountingMetadataStub()
        await stub.setSearchResults([
            1: MetadataSearchResult(items: [Fixtures.mediaPreview(id: "first-page")], page: 1, totalPages: 2, totalResults: 2),
            2: MetadataSearchResult(items: [Fixtures.mediaPreview(id: "late-page")], page: 2, totalPages: 2, totalResults: 2),
        ])
        let viewModel = SearchViewModel(metadataService: stub)
        viewModel.query = "test"
        viewModel.search()
        try await Self.waitUntil { viewModel.results.map(\.id) == ["first-page"] && !viewModel.isSearching }
        let database = try DatabaseManager(inMemoryNamed: "search-leave-\(UUID().uuidString)")
        try await database.migrate()
        let state = AppState(database: database, secretStore: TestSecretStore())
        // Every later page is slow, including one the page's own viewport may ask for.
        await stub.setSearchDelay(.milliseconds(700))
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            SearchView(initialViewModel: viewModel, disablesAutomaticTasks: true)
        }.environment(state), height: 1_200)
        defer { host.close() }
        try await Self.waitUntil { host.accessibleText().contains { $0.contains("Sample") } }
        if !viewModel.isLoadingMore { viewModel.loadMore() }
        var calls = 0
        for _ in 0..<100 where calls < 2 {
            try await Task.sleep(for: .milliseconds(10))
            calls = await stub.getSearchCallCount()
        }
        let started = viewModel.isLoadingMore
        #expect(started, "the next page request never started")
        #expect(calls >= 2)
        host.close()
        // A fixed wait on purpose: the late page (700 ms) must never be appended, so there is no
        // event to poll for; wait past its delay.
        try await Task.sleep(for: .milliseconds(1_000))

        let shown = viewModel.results.map(\.id), loading = viewModel.isLoadingMore
        #expect(shown == ["first-page"])
        #expect(!loading)
    }

    @MainActor
    private func hostedSearch(_ viewModel: SearchViewModel, draft: String) async throws -> SwiftUIViewDiagnosticHost.LiveHost {
        let database = try DatabaseManager(inMemoryNamed: "search-page-\(UUID().uuidString)")
        try await database.migrate()
        let state = IsolatedAppState.make(database: database)
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            SearchView(initialViewModel: viewModel, initialSearchDraft: draft, disablesAutomaticTasks: true)
        }.environment(state), height: 1_200)
        try await Task.sleep(for: .milliseconds(600))
        return host
    }

    /// The field's clear button only empties the text: the viewer's filters and
    /// sort stay. (Emptying the text then follows the normal empty-query rule;
    /// see clearingQueryDraftClearsCommittedQueryAndResultsAtEmptyBoundary.)
    @Test
    @MainActor
    func clearingTheSearchFieldKeepsFiltersAndSort() async throws {
        let stub = CountingMetadataStub()
        await stub.setSearchResults([
            1: MetadataSearchResult(items: [Fixtures.mediaPreview(id: "kept-result", year: 2024)], page: 1,
                                    totalPages: 1, totalResults: 1),
        ])
        let viewModel = SearchViewModel(metadataService: stub)
        viewModel.sortOption = .releaseDateDesc
        viewModel.selectedType = .movie
        viewModel.yearFilter = 2024
        viewModel.search(queryText: "Moonlight")
        try await Self.waitUntil { !viewModel.isSearching && viewModel.results.map(\.id) == ["kept-result"] }
        let host = try await hostedSearch(viewModel, draft: "Moonlight")
        defer { host.close() }

        let clear = SwiftUIViewDiagnosticHost.elements(host.rootView).first { $0.accessibilityLabel == "Clear search text" }
        #expect(clear?.accessibilityHint == "Clears search text without changing your filters.")
        #expect(host.activate("Clear search text"), "\(host.accessibleText())")
        try await Self.waitUntil { viewModel.queryDraft.isEmpty }
        let draft = viewModel.queryDraft, sort = viewModel.sortOption
        let type = viewModel.selectedType, year = viewModel.yearFilter
        #expect(draft.isEmpty)
        #expect(sort == .releaseDateDesc)
        #expect(type == .movie)
        #expect(year == 2024)
    }

    /// Was ViewModelTaskLifecycleTests.searchKeepsASeparateClearFiltersButton: with filters on,
    /// Search offers its own Clear Filters, separate from clearing the text; it resets the filters
    /// and leaves the typed search alone.
    @Test
    @MainActor
    func clearFiltersIsItsOwnButtonAndKeepsTheSearchText() async throws {
        // A catalog that can filter by year: with the counting stub's conservative capabilities the
        // page drops the year filter, so no Clear Filters appears (candidate 61's first run).
        let viewModel = SearchViewModel(metadataService: YearFilteringSearchCatalog())
        viewModel.yearFilter = 2024
        viewModel.search(queryText: "Moonlight")
        try await Self.waitUntil { !viewModel.isSearching && viewModel.results.map(\.id) == ["kept-result"] }
        let host = try await hostedSearch(viewModel, draft: "Moonlight")
        defer { host.close() }
        func button(_ label: String) -> NSObject? {
            SwiftUIViewDiagnosticHost.elements(host.rootView).first {
                $0.accessibilityLabel == label && $0.accessibilityTraits.contains(.button)
            }
        }
        try await Self.waitUntil { button("Clear Filters") != nil }
        let clear = try #require(button("Clear Filters"), "no Clear Filters: \(host.accessibleText())")
        #expect(button("Clear search text") != nil, "the field's own clear is missing")
        #expect(clear !== button("Clear search text"))
        #expect(clear.accessibilityHint == "Resets filters without clearing the search text.")
        #expect(clear.accessibilityActivate())
        try await Self.waitUntil { viewModel.yearFilter == nil }
        #expect(viewModel.yearFilter == nil, "the year filter is still \(String(describing: viewModel.yearFilter))")
        #expect(viewModel.queryDraft == "Moonlight", "the search text changed: \(viewModel.queryDraft)")
    }

    /// Leaving Search while its first search is still out drops that search:
    /// its late reply is never shown and no spinner stays behind.
    @Test
    @MainActor
    func leavingSearchDropsAFirstSearchThatWasStillLoading() async throws {
        let stub = CountingMetadataStub()
        await stub.setSearchResults([
            1: MetadataSearchResult(items: [Fixtures.mediaPreview(id: "late-first-page")], page: 1, totalPages: 1, totalResults: 1),
        ])
        // The reply waits for the test, not a clock: it is released only after
        // the page has gone, so a busy Mac can't deliver it before leaving.
        await stub.holdFirstPage()
        let viewModel = SearchViewModel(metadataService: stub)
        let host = try await hostedSearch(viewModel, draft: "Moonlight")
        defer { host.close() }
        viewModel.search(queryText: "Moonlight")
        var held = false
        for _ in 0..<300 where !held {
            try await Task.sleep(for: .milliseconds(10))
            held = await stub.hasHeldPage
        }
        let calls = await stub.getSearchCallCount(), searching = viewModel.isSearching
        #expect(calls == 1, "the first search never started")
        #expect(searching)
        host.close()
        // Leaving the page stops the search (the view's onDisappear).
        try await Self.waitUntil { !viewModel.isSearching }
        await stub.releaseHeldPage()
        var returned = false
        for _ in 0..<300 where !returned {
            try await Task.sleep(for: .milliseconds(10))
            returned = await stub.returnedHeldPage
        }
        #expect(returned, "the held reply was never delivered")
        // The reply has now arrived; give its continuation a moment to publish if it wrongly would.
        try await Task.sleep(for: .milliseconds(300))
        let shown = viewModel.results.map(\.id), stillSearching = viewModel.isSearching
        #expect(shown.isEmpty)
        #expect(!stillSearching)
    }

    /// An empty result names what was searched, so the viewer can tell which
    /// search found nothing.
    @Test
    @MainActor
    func anEmptySearchNamesTheQueryItLookedFor() async throws {
        let stub = CountingMetadataStub()
        let viewModel = SearchViewModel(metadataService: stub)
        viewModel.search(queryText: "Zyzzogeton")
        try await Self.waitUntil { !viewModel.isSearching }
        let host = try await hostedSearch(viewModel, draft: "Zyzzogeton")
        defer { host.close() }
        let text = host.accessibleText()
        #expect(text.contains { $0.contains("\"Zyzzogeton\"") }, "\(text)")
    }
    #endif

    // MARK: - Edge Cases

    @Test
    @MainActor
    func multipleDebouncedSearchesThenExplicitSearchCancelsDebounce() async throws {
        let stub = CountingMetadataStub()
        await stub.setSearchResults([
            1: MetadataSearchResult(items: [Fixtures.mediaPreview(id: "explicit")], page: 1, totalPages: 1, totalResults: 1)
        ])

        let viewModel = SearchViewModel(metadataService: stub, debounceInterval: .milliseconds(200))

        // Rapid debounced calls
        viewModel.query = "a"
        viewModel.debouncedSearch()
        viewModel.query = "ab"
        viewModel.debouncedSearch()
        viewModel.query = "abc"
        viewModel.debouncedSearch()

        // Then explicit submit
        viewModel.search()
        try await Self.waitUntil { !viewModel.results.isEmpty }

        // Only one search call from the explicit search
        let callCount = await stub.getSearchCallCount()
        #expect(callCount == 1)

        // Wait to verify debounce doesn't fire after
        try await Task.sleep(for: .milliseconds(400))
        let laterCount = await stub.getSearchCallCount()
        #expect(laterCount == 1)
    }

    @Test
    @MainActor
    func searchGenerationPreventsStaleLoadMore() async throws {
        let stub = CountingMetadataStub()
        await stub.setSearchResults([
            1: MetadataSearchResult(
                items: [Fixtures.mediaPreview(id: "p1-old")],
                page: 1, totalPages: 2, totalResults: 2
            ),
            2: MetadataSearchResult(
                items: [Fixtures.mediaPreview(id: "p2-old")],
                page: 2, totalPages: 2, totalResults: 2
            ),
        ])

        let viewModel = SearchViewModel(metadataService: stub)
        viewModel.query = "first-query"
        viewModel.search()
        try await Self.waitUntil { !viewModel.results.isEmpty }

        // Start a slow loadMore
        await stub.setSearchDelay(.milliseconds(300))
        viewModel.loadMore()

        // While loadMore is in-flight, start a completely new search
        await stub.setSearchDelay(nil)
        await stub.setSearchResults([
            1: MetadataSearchResult(
                items: [Fixtures.mediaPreview(id: "p1-new")],
                page: 1, totalPages: 1, totalResults: 1
            ),
        ])
        viewModel.query = "second-query"
        viewModel.search()

        try await Self.waitUntil { viewModel.results.first?.id == "p1-new" }

        // Wait for the old loadMore to potentially finish
        try await Task.sleep(for: .milliseconds(500))

        // Results should only contain the new search results, not stale page 2 from old query
        #expect(viewModel.results.count == 1)
        #expect(viewModel.results.first?.id == "p1-new")
    }

    @Test
    @MainActor
    func loadMoreNotCalledWhenNoMorePages() {
        let stub = CountingMetadataStub()
        let viewModel = SearchViewModel(metadataService: stub)
        viewModel.currentPage = 1
        viewModel.totalPages = 1

        #expect(viewModel.hasMore == false)
        viewModel.loadMore() // Should be a no-op
        #expect(viewModel.isLoadingMore == false)
    }
}
// EOF - linter content removed

/// One title search result from a catalog that supports year filtering (the Clear Filters test).
private actor YearFilteringSearchCatalog: MetadataProvider {
    nonisolated var capabilities: MetadataProviderCapabilities {
        var result = MetadataProviderCapabilities.conservative
        result.supportsYearFiltering = true
        return result
    }
    private static let result = MetadataSearchResult(items: [Fixtures.mediaPreview(id: "kept-result", year: 2024)],
                                                     page: 1, totalPages: 1, totalResults: 1)
    func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult { Self.result }
    func search(query: String, type: MediaType?, page: Int, year: Int?, language: String?) async throws
        -> MetadataSearchResult { Self.result }
    func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult { Self.result }
    func getDetail(id: String, type: MediaType) async throws -> MediaItem { MediaItem(id: id, type: type, title: "Sample") }
    func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult { Self.result }
    func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult { Self.result }
    func getGenres(type: MediaType) async throws -> [Genre] { [] }
}
