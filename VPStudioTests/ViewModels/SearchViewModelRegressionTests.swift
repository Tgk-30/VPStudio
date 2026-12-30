import Foundation
import Testing
@testable import VPStudio

@Suite("SearchViewModel - Regression Coverage")
struct SearchViewModelRegressionTests {
    /// Single-request gate used by cancellation/race tests. The request announces
    /// that it has entered the provider before waiting for an explicit release,
    /// so tests never infer "in flight" from a wall-clock sleep.
    private actor ControlledRequestLatch {
        private enum LatchError: Error {
            case duplicateRequest
        }

        private var didStart = false
        private var didFinish = false
        private var releaseRequested = false
        private var cancellationRequested = false
        private var cancellationObserved = false
        private var requestContinuation: CheckedContinuation<Void, any Error>?
        private var startWaiters: [CheckedContinuation<Void, Never>] = []
        private var finishWaiters: [CheckedContinuation<Void, Never>] = []

        func suspend() async throws {
            guard !didStart else { throw LatchError.duplicateRequest }
            didStart = true
            let waiters = startWaiters
            startWaiters.removeAll()
            waiters.forEach { $0.resume() }

            do {
                try await withTaskCancellationHandler(operation: {
                    try await withCheckedThrowingContinuation {
                        (continuation: CheckedContinuation<Void, any Error>) in
                        if cancellationRequested || Task.isCancelled {
                            continuation.resume(throwing: CancellationError())
                        } else if releaseRequested {
                            continuation.resume()
                        } else {
                            requestContinuation = continuation
                        }
                    }
                }, onCancel: {
                    Task { await self.requestCancellation() }
                })
                try Task.checkCancellation()
                complete(cancelled: false)
            } catch {
                complete(cancelled: error is CancellationError || Task.isCancelled)
                throw error
            }
        }

        func waitUntilStarted() async {
            guard !didStart else { return }
            await withCheckedContinuation { continuation in
                startWaiters.append(continuation)
            }
        }

        func release() {
            releaseRequested = true
            guard let continuation = requestContinuation else { return }
            requestContinuation = nil
            continuation.resume()
        }

        func waitUntilFinished() async {
            guard !didFinish else { return }
            await withCheckedContinuation { continuation in
                finishWaiters.append(continuation)
            }
        }

        func wasCancelled() -> Bool {
            cancellationObserved
        }

        private func requestCancellation() {
            guard !didFinish else { return }
            cancellationRequested = true
            guard let continuation = requestContinuation else { return }
            requestContinuation = nil
            continuation.resume(throwing: CancellationError())
        }

        private func complete(cancelled: Bool) {
            guard !didFinish else { return }
            didFinish = true
            cancellationObserved = cancelled
            requestContinuation = nil
            let waiters = finishWaiters
            finishWaiters.removeAll()
            waiters.forEach { $0.resume() }
        }
    }

    private actor SearchRegressionMetadataStub: MetadataProvider {
        private var searchCalls: [String] = []

        func reset() {
            searchCalls.removeAll()
        }

        func getSearchCalls() -> [String] {
            searchCalls
        }

        func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
            searchCalls.append(query)
            return MetadataSearchResult(
                items: [Fixtures.mediaPreview(id: "result-\(query)-p\(page)")],
                page: page,
                totalPages: page,
                totalResults: 1
            )
        }

        func getDetail(id: String, type: MediaType) async throws -> MediaItem { throw UnusedStubCall.record() }
        func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult {
            MetadataSearchResult(items: [], page: page, totalPages: page, totalResults: 0)
        }
        func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult {
            MetadataSearchResult(items: [], page: page, totalPages: page, totalResults: 0)
        }
        func getGenres(type: MediaType) async throws -> [Genre] { [] }
        func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult {
            MetadataSearchResult(items: [], page: filters.page, totalPages: filters.page, totalResults: 0)
        }
        func getSeasons(tmdbId: Int) async throws -> [Season] { [] }
        func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] { [] }
        func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds {
            ExternalIds(imdbId: nil, tvdbId: nil)
        }
    }

    private actor SearchTrackingMetadataStub: MetadataProvider {
        private var searchCalls = 0

        func getSearchCallCount() -> Int {
            searchCalls
        }

        func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
            searchCalls += 1
            return MetadataSearchResult(
                items: [Fixtures.mediaPreview(id: "result-\(page)")],
                page: page,
                totalPages: page,
                totalResults: 1
            )
        }

        func getDetail(id: String, type: MediaType) async throws -> MediaItem { throw UnusedStubCall.record() }
        func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult {
            MetadataSearchResult(items: [], page: page, totalPages: page, totalResults: 0)
        }
        func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult {
            MetadataSearchResult(items: [], page: page, totalPages: page, totalResults: 0)
        }
        func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult {
            MetadataSearchResult(items: [], page: filters.page, totalPages: filters.page, totalResults: 0)
        }
        func getGenres(type: MediaType) async throws -> [Genre] { [] }
        func getSeasons(tmdbId: Int) async throws -> [Season] { [] }
        func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] { [] }
        func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds {
            ExternalIds(imdbId: nil, tvdbId: nil)
        }
    }

    private actor SearchFilterAwareMetadataStub: MetadataProvider {
        struct SearchCall: Sendable, Equatable {
            let query: String
            let page: Int
            let year: Int?
            let language: String?
        }

        private var searchCalls: [SearchCall] = []
        private var discoverCalls: [DiscoverFilters] = []

        func reset() {
            searchCalls.removeAll()
            discoverCalls.removeAll()
        }

        func getSearchCalls() -> [SearchCall] {
            searchCalls
        }

        func getDiscoverCalls() -> [DiscoverFilters] {
            discoverCalls
        }

        func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
            try await search(query: query, type: type, page: page, year: nil, language: nil)
        }

        func search(
            query: String,
            type: MediaType?,
            page: Int,
            year: Int?,
            language: String?
        ) async throws -> MetadataSearchResult {
            searchCalls.append(SearchCall(query: query, page: page, year: year, language: language))
            return MetadataSearchResult(
                items: [Fixtures.mediaPreview(id: "result-\(query)-p\(page)")],
                page: page,
                totalPages: page,
                totalResults: 1
            )
        }

        func getDetail(id: String, type: MediaType) async throws -> MediaItem { throw UnusedStubCall.record() }
        func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult {
            MetadataSearchResult(items: [], page: page, totalPages: page, totalResults: 0)
        }
        func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult {
            MetadataSearchResult(items: [], page: page, totalPages: page, totalResults: 0)
        }
        func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult {
            discoverCalls.append(filters)
            return MetadataSearchResult(items: [], page: filters.page, totalPages: filters.page, totalResults: 0)
        }
        func getGenres(type: MediaType) async throws -> [Genre] { [] }
        func getSeasons(tmdbId: Int) async throws -> [Season] { [] }
        func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] { [] }
        func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds {
            ExternalIds(imdbId: nil, tvdbId: nil)
        }
    }

    private actor SearchMetadataDelayStub: MetadataProvider {
        private var responses: [Int: MetadataSearchResult] = [:]
        private var delays: [Int: Duration] = [:]
        private var searchCalls: [(query: String, page: Int)] = []
        private var controlledResponses: [Int: ControlledRequestLatch] = [:]

        func setSearchResponse(
            _ result: MetadataSearchResult,
            for page: Int,
            delay: Duration? = nil
        ) {
            responses[page] = result
            if let delay {
                delays[page] = delay
            }
        }

        func getSearchCalls() -> [(query: String, page: Int)] {
            searchCalls
        }

        func controlSearchResponse(for page: Int) -> ControlledRequestLatch {
            let latch = ControlledRequestLatch()
            controlledResponses[page] = latch
            return latch
        }

        func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
            searchCalls.append((query, page))

            if let latch = controlledResponses[page] {
                try await latch.suspend()
            } else if let delay = delays[page] {
                try await Task.sleep(for: delay)
            }

            return responses[page] ?? MetadataSearchResult(
                items: [],
                page: page,
                totalPages: page,
                totalResults: 0
            )
        }

        func getDetail(id: String, type: MediaType) async throws -> MediaItem { throw UnusedStubCall.record() }
        func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult {
            MetadataSearchResult(items: [], page: page, totalPages: page, totalResults: 0)
        }
        func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult {
            MetadataSearchResult(items: [], page: page, totalPages: page, totalResults: 0)
        }
        func getGenres(type: MediaType) async throws -> [Genre] { [] }
        func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult {
            MetadataSearchResult(items: [], page: filters.page, totalPages: filters.page, totalResults: 0)
        }
        func getSeasons(tmdbId: Int) async throws -> [Season] { [] }
        func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] { [] }
        func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds { ExternalIds(imdbId: nil, tvdbId: nil) }
    }

    private actor SearchGenreLoadDelayMetadataStub: MetadataProvider {
        private var genres: [MediaType: [Genre]] = [:]
        private var delays: [MediaType: Duration] = [:]
        private var genreLoadCalls: [MediaType] = []
        private var controlledGenreLoads: [Int: ControlledRequestLatch] = [:]

        func setGenres(_ genres: [Genre], for type: MediaType = .movie) {
            self.genres[type] = genres
        }

        func setGenreLoadDelay(_ delay: Duration, for type: MediaType = .movie) {
            delays[type] = delay
        }

        func getGenreLoadCalls() -> [MediaType] {
            genreLoadCalls
        }

        func controlGenreLoad(callNumber: Int) -> ControlledRequestLatch {
            let latch = ControlledRequestLatch()
            controlledGenreLoads[callNumber] = latch
            return latch
        }

        func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
            MetadataSearchResult(items: [], page: page, totalPages: page, totalResults: 0)
        }

        func getDetail(id: String, type: MediaType) async throws -> MediaItem { throw UnusedStubCall.record() }
        func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult {
            MetadataSearchResult(items: [], page: page, totalPages: page, totalResults: 0)
        }
        func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult {
            MetadataSearchResult(items: [], page: page, totalPages: page, totalResults: 0)
        }
        func getGenres(type: MediaType) async throws -> [Genre] {
            genreLoadCalls.append(type)
            let callNumber = genreLoadCalls.count

            if let latch = controlledGenreLoads[callNumber] {
                try await latch.suspend()
            } else if let delay = delays[type] {
                try await Task.sleep(for: delay)
            }

            return genres[type] ?? []
        }
        func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult {
            MetadataSearchResult(items: [], page: filters.page, totalPages: filters.page, totalResults: 0)
        }
        func getSeasons(tmdbId: Int) async throws -> [Season] { [] }
        func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] { [] }
        func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds {
            ExternalIds(imdbId: nil, tvdbId: nil)
        }
    }

    private actor SearchAndGenreDelayMetadataStub: MetadataProvider {
        private var searchResponses: [Int: MetadataSearchResult] = [:]
        private var searchDelays: [Int: Duration] = [:]
        private var genreResponse: [MediaType: [Genre]] = [:]
        private var genreDelays: [MediaType: Duration] = [:]
        private var searchCalls: [Int] = []
        private var genreCalls: [MediaType] = []
        private var controlledSearches: [Int: ControlledRequestLatch] = [:]
        private var controlledGenreLoads: [Int: ControlledRequestLatch] = [:]

        func setSearchResponse(_ result: MetadataSearchResult, for page: Int, delay: Duration? = nil) {
            searchResponses[page] = result
            if let delay {
                searchDelays[page] = delay
            }
        }

        func setGenres(_ genres: [Genre], for type: MediaType = .movie, delay: Duration? = nil) {
            genreResponse[type] = genres
            if let delay {
                genreDelays[type] = delay
            }
        }

        func getSearchCalls() -> [Int] {
            searchCalls
        }

        func getGenreLoadCalls() -> [MediaType] {
            genreCalls
        }

        func controlSearch(callNumber: Int) -> ControlledRequestLatch {
            let latch = ControlledRequestLatch()
            controlledSearches[callNumber] = latch
            return latch
        }

        func controlGenreLoad(callNumber: Int) -> ControlledRequestLatch {
            let latch = ControlledRequestLatch()
            controlledGenreLoads[callNumber] = latch
            return latch
        }

        func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
            searchCalls.append(page)
            let callNumber = searchCalls.count
            if let latch = controlledSearches[callNumber] {
                try await latch.suspend()
            } else if let delay = searchDelays[page] {
                try await Task.sleep(for: delay)
            }
            return searchResponses[page] ?? MetadataSearchResult(
                items: [],
                page: page,
                totalPages: page,
                totalResults: 0
            )
        }

        func getDetail(id: String, type: MediaType) async throws -> MediaItem { throw UnusedStubCall.record() }
        func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult {
            MetadataSearchResult(items: [], page: page, totalPages: page, totalResults: 0)
        }
        func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult {
            MetadataSearchResult(items: [], page: page, totalPages: page, totalResults: 0)
        }
        func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult {
            MetadataSearchResult(items: [], page: filters.page, totalPages: filters.page, totalResults: 0)
        }
        func getGenres(type: MediaType) async throws -> [Genre] {
            genreCalls.append(type)
            let callNumber = genreCalls.count
            if let latch = controlledGenreLoads[callNumber] {
                try await latch.suspend()
            } else if let delay = genreDelays[type] {
                try await Task.sleep(for: delay)
            }
            return genreResponse[type] ?? []
        }
        func getSeasons(tmdbId: Int) async throws -> [Season] { [] }
        func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] { [] }
        func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds {
            ExternalIds(imdbId: nil, tvdbId: nil)
        }
    }

    private actor SearchDiscoverDelayMetadataStub: MetadataProvider {
        private var searchCalls = 0
        private var discoverResponses: [Int: MetadataSearchResult] = [:]
        private var discoverDelays: [Int: Duration] = [:]
        private var discoverCalls: [Int] = []
        private var controlledDiscoverResponses: [Int: ControlledRequestLatch] = [:]
        private var defaultSearchResponse = MetadataSearchResult(
            items: [],
            page: 1,
            totalPages: 1,
            totalResults: 0
        )

        func getSearchCalls() -> Int {
            searchCalls
        }

        func getDiscoverCalls() -> [Int] {
            discoverCalls
        }

        func setSearchResponse(_ result: MetadataSearchResult) {
            defaultSearchResponse = result
        }

        func setDiscoverResponse(_ result: MetadataSearchResult, for page: Int, delay: Duration? = nil) {
            discoverResponses[page] = result
            if let delay {
                discoverDelays[page] = delay
            }
        }

        func controlDiscoverResponse(for page: Int) -> ControlledRequestLatch {
            let latch = ControlledRequestLatch()
            controlledDiscoverResponses[page] = latch
            return latch
        }

        func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
            searchCalls += 1
            return defaultSearchResponse
        }

        func getDetail(id: String, type: MediaType) async throws -> MediaItem { throw UnusedStubCall.record() }
        func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult {
            MetadataSearchResult(items: [], page: page, totalPages: page, totalResults: 0)
        }
        func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult {
            MetadataSearchResult(items: [], page: page, totalPages: page, totalResults: 0)
        }
        func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult {
            discoverCalls.append(filters.page)
            if let latch = controlledDiscoverResponses[filters.page] {
                try await latch.suspend()
            } else if let delay = discoverDelays[filters.page] {
                try await Task.sleep(for: delay)
            }
            return discoverResponses[filters.page] ?? MetadataSearchResult(
                items: [],
                page: filters.page,
                totalPages: filters.page,
                totalResults: 0
            )
        }
        func getGenres(type: MediaType) async throws -> [Genre] { [] }
        func getSeasons(tmdbId: Int) async throws -> [Season] { [] }
        func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] { [] }
        func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds {
            ExternalIds(imdbId: nil, tvdbId: nil)
        }
    }

    private actor SearchCallIndexedMetadataStub: MetadataProvider {
        private var callResponses: [Int: MetadataSearchResult] = [:]
        private var callDelays: [Int: Duration] = [:]
        private var searchCallCount = 0
        private var controlledCalls: [Int: ControlledRequestLatch] = [:]

        func setSearchResult(_ result: MetadataSearchResult, forCall call: Int, delay: Duration? = nil) {
            callResponses[call] = result
            if let delay {
                callDelays[call] = delay
            }
        }

        func controlSearchCall(_ number: Int) -> ControlledRequestLatch {
            let latch = ControlledRequestLatch()
            controlledCalls[number] = latch
            return latch
        }

        func getSearchCalls() -> Int {
            searchCallCount
        }

        func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
            searchCallCount += 1
            let callNumber = searchCallCount

            if let latch = controlledCalls[callNumber] {
                try await latch.suspend()
            } else if let delay = callDelays[callNumber] {
                try await Task.sleep(for: delay)
            }

            return callResponses[callNumber] ?? MetadataSearchResult(
                items: [],
                page: page,
                totalPages: 1,
                totalResults: 0
            )
        }

        func getDetail(id: String, type: MediaType) async throws -> MediaItem { throw UnusedStubCall.record() }
        func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult {
            MetadataSearchResult(items: [], page: page, totalPages: page, totalResults: 0)
        }
        func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult {
            MetadataSearchResult(items: [], page: page, totalPages: page, totalResults: 0)
        }
        func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult {
            MetadataSearchResult(items: [], page: filters.page, totalPages: filters.page, totalResults: 0)
        }
        func getGenres(type: MediaType) async throws -> [Genre] { [] }
        func getSeasons(tmdbId: Int) async throws -> [Season] { [] }
        func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] { [] }
        func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds {
            ExternalIds(imdbId: nil, tvdbId: nil)
        }
    }

    private actor SearchFailureMetadataStub: MetadataProvider {
        struct Call: Hashable {
            let query: String
            let page: Int
        }

        private struct SearchFailure: Error {}

        private var responses: [String: [Int: MetadataSearchResult]] = [:]
        private var delays: [Call: Duration] = [:]
        private var failingCalls: Set<Call> = []
        private var searchCalls: [Call] = []
        private let defaultResult = MetadataSearchResult(items: [], page: 1, totalPages: 1, totalResults: 0)

        func setSearchResult(_ result: MetadataSearchResult, for query: String, page: Int) {
            responses[query, default: [:]][page] = result
        }

        func setSearchDelay(_ delay: Duration, for query: String, page: Int) {
            delays[Call(query: query, page: page)] = delay
        }

        func setSearchFailure(_ fail: Bool, for query: String, page: Int) {
            let call = Call(query: query, page: page)
            if fail {
                failingCalls.insert(call)
            } else {
                failingCalls.remove(call)
            }
        }

        func getSearchCalls() -> [Call] {
            searchCalls
        }

        func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
            searchCalls.append(Call(query: query, page: page))

            if let delay = delays[Call(query: query, page: page)] {
                try await Task.sleep(for: delay)
            }

            if failingCalls.contains(Call(query: query, page: page)) {
                throw SearchFailure()
            }

            return responses[query]?[page] ?? defaultResult
        }

        func getDetail(id: String, type: MediaType) async throws -> MediaItem { throw UnusedStubCall.record() }
        func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult {
            MetadataSearchResult(items: [], page: page, totalPages: page, totalResults: 0)
        }
        func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult {
            MetadataSearchResult(items: [], page: page, totalPages: page, totalResults: 0)
        }
        func getGenres(type: MediaType) async throws -> [Genre] { [] }
        func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult {
            MetadataSearchResult(items: [], page: filters.page, totalPages: filters.page, totalResults: 0)
        }
        func getSeasons(tmdbId: Int) async throws -> [Season] { [] }
        func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] { [] }
        func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds {
            ExternalIds(imdbId: nil, tvdbId: nil)
        }
    }

    private actor DiscoverTrackingMetadataStub: MetadataProvider {
        private var discoverCalls: Int = 0
        private var discoverFilters: [DiscoverFilters] = []

        func getDiscoverCallCount() -> Int {
            discoverCalls
        }

        func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
            MetadataSearchResult(items: [], page: page, totalPages: page, totalResults: 0)
        }

        func getDetail(id: String, type: MediaType) async throws -> MediaItem { throw UnusedStubCall.record() }
        func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult {
            MetadataSearchResult(items: [], page: page, totalPages: page, totalResults: 0)
        }
        func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult {
            MetadataSearchResult(items: [], page: page, totalPages: page, totalResults: 0)
        }
        func getGenres(type: MediaType) async throws -> [Genre] { [] }
        func getSeasons(tmdbId: Int) async throws -> [Season] { [] }
        func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] { [] }
        func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds {
            ExternalIds(imdbId: nil, tvdbId: nil)
        }

        func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult {
            discoverCalls += 1
            discoverFilters.append(filters)
            return MetadataSearchResult(
                items: [Fixtures.mediaPreview(id: "genre-page-\(filters.page)")],
                page: filters.page,
                totalPages: 1,
                totalResults: 1
            )
        }
    }

    private final class MetadataServiceFactorySpy: @unchecked Sendable {
        private(set) var createdKeys: [String] = []

        func callAsFunction(_ key: String) -> any MetadataProvider {
            createdKeys.append(key)
            return SearchRegressionMetadataStub()
        }
    }

    private final class MetadataConfigurationServiceFactorySpy: @unchecked Sendable {
        private(set) var createdConfigurations: [MetadataProviderConfiguration] = []

        func callAsFunction(_ configuration: MetadataProviderConfiguration) -> any MetadataProvider {
            createdConfigurations.append(configuration)
            return SearchRegressionMetadataStub()
        }
    }

    @MainActor
    private static func waitUntil(
        timeout: Duration = .milliseconds(2000),
        _ condition: @MainActor () -> Bool
    ) async throws {
        try await Self.waitUntil(timeout: timeout) { () async -> Bool in
            condition()
        }
    }

    @MainActor
    private static func waitUntil(
        timeout: Duration = .milliseconds(2000),
        _ condition: @MainActor () async -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while !(await condition()) {
            guard ContinuousClock.now < deadline else {
                Issue.record("waitUntil timed out after \(timeout)")
                return
            }
            await Task.yield()
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    @Test
    @MainActor
    func configureTrimsApiKeyBeforeFactoryInvocation() {
        let factorySpy = MetadataServiceFactorySpy()
        let viewModel = SearchViewModel(metadataServiceFactory: factorySpy.callAsFunction)

        viewModel.configure(apiKey: "  spaced-api-key  ")

        #expect(factorySpy.createdKeys == ["spaced-api-key"])
    }

    @Test
    @MainActor
    func configureWithPaidOMDbPlanUsesPlanAwareFactory() {
        let factorySpy = MetadataConfigurationServiceFactorySpy()
        let viewModel = SearchViewModel(
            metadataConfigurationServiceFactory: factorySpy.callAsFunction
        )

        let configuration = MetadataProviderConfiguration(
            omdbApiKey: "paid-omdb-key",
            omdbPlan: .paid
        )
        viewModel.configure(configuration: configuration)

        #expect(factorySpy.createdConfigurations == [configuration])
    }

    @Test
    @MainActor
    func searchQueryTextArgCommitsTrimmedValueAndHitsService() async throws {
        let stub = SearchRegressionMetadataStub()
        let viewModel = SearchViewModel(metadataService: stub)

        viewModel.search(queryText: "   matrix   ")

        try await Self.waitUntil { !viewModel.results.isEmpty }
        let calls = await stub.getSearchCalls()

        #expect(calls == ["matrix"])
        #expect(viewModel.query == "matrix")
        #expect(viewModel.queryDraft == "matrix")
        #expect(viewModel.submittedQuery == "matrix")
    }

    @Test
    @MainActor
    func searchQueryTextArgWithWhitespaceOnlyDoesNothingAndLeavesStateIntact() async throws {
        let stub = SearchRegressionMetadataStub()
        let viewModel = SearchViewModel(metadataService: stub)

        viewModel.query = "orig"
        viewModel.queryDraft = "orig"
        await stub.reset()

        viewModel.search(queryText: "   \t   ")
        await Task.yield()
        try await Task.sleep(for: .milliseconds(80))

        #expect(await stub.getSearchCalls().isEmpty)
        #expect(viewModel.query == "orig")
        #expect(viewModel.queryDraft == "orig")
        #expect(viewModel.submittedQuery.isEmpty)
        #expect(viewModel.results.isEmpty)
    }

    @Test
    @MainActor
    func configureWithWhitespaceOnInjectedServicePreservesStateAndCallCount() async throws {
        let trackingStub = SearchTrackingMetadataStub()
        let viewModel = SearchViewModel(metadataService: trackingStub)
        let initialGeneration = viewModel.searchGeneration

        viewModel.configure(apiKey: "   ")
        #expect(viewModel.searchGeneration == initialGeneration)

        viewModel.query = "dune"
        viewModel.search()

        for _ in 0..<20 {
            if await trackingStub.getSearchCallCount() == 1 {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }

        #expect(await trackingStub.getSearchCallCount() == 1)
        #expect(viewModel.searchGeneration == initialGeneration + 1)
    }

    @Test
    @MainActor
    func configureWhitespaceResetsConfiguredServiceContextAndStopsServiceCalls() async throws {
        let service = SearchRegressionMetadataStub()
        let viewModel = SearchViewModel(metadataServiceFactory: { _ in
            service
        })

        viewModel.configure(apiKey: "abc-123")
        viewModel.selectedGenre = Genre(id: 28, name: "Action")
        viewModel.selectMoodCard(ExploreGenreCatalog.cards.first(where: { $0.id == "new" })!)
        viewModel.error = .network(.transport("stale"))
        viewModel.results = [Fixtures.mediaPreview(id: "stale")]
        viewModel.query = "Dune"

        viewModel.search()

        var calls = await service.getSearchCalls()
        for _ in 0..<40 {
            if calls.count == 1 {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
            calls = await service.getSearchCalls()
        }

        #expect(await service.getSearchCalls().count == 1)
        let generationAfterSearch = viewModel.searchGeneration

        viewModel.configure(apiKey: "   ")

        #expect(viewModel.searchGeneration == generationAfterSearch + 1)
        #expect(viewModel.results.isEmpty)
        #expect(viewModel.error == nil)
        #expect(viewModel.selectedGenre == nil)
        #expect(viewModel.activeMoodCard == nil)
        #expect(viewModel.genres.isEmpty)
        #expect(viewModel.isSearching == false)
        #expect(viewModel.totalPages == 1)

        viewModel.search()
        #expect(viewModel.searchGeneration == generationAfterSearch + 1)
        #expect(viewModel.error == .metadataSetupRequired(feature: "Search"))
        #expect(await service.getSearchCalls().count == 1)
    }

    @Test
    @MainActor
    func shouldTriggerPaginationRespectsGlobalPageCap() {
        let viewModel = SearchViewModel()
        viewModel.results = (0..<7).map { Fixtures.mediaPreview(id: "item-\($0)") }
        viewModel.currentPage = SearchViewModel.maxPageLimit
        viewModel.totalPages = SearchViewModel.maxPageLimit + 100

        #expect(viewModel.hasMore == false)
        #expect(viewModel.shouldTriggerPagination(for: "item-6") == false)
    }

    @Test
    @MainActor
    func configureWithSameNormalizedApiKeyIsNoop() {
        let factorySpy = MetadataServiceFactorySpy()
        let viewModel = SearchViewModel(metadataServiceFactory: factorySpy.callAsFunction)

        viewModel.configure(apiKey: "original-key")
        viewModel.configure(apiKey: "  original-key  ")

        #expect(factorySpy.createdKeys == ["original-key"])
        #expect(viewModel.currentPage == 1)
    }

    @Test
    @MainActor
    func configureWithDifferentApiKeyReplacesFactoryServiceAndBumpsSearchState() async throws {
        actor CountingMetadataStub: MetadataProvider {
            private var calls = 0

            func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
                calls += 1
                return MetadataSearchResult(
                    items: [Fixtures.mediaPreview(id: "counted-\(page)")],
                    page: page,
                    totalPages: page,
                    totalResults: 1
                )
            }
            func getDetail(id: String, type: MediaType) async throws -> MediaItem { throw UnusedStubCall.record() }
            func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult { MetadataSearchResult(items: [], page: 1, totalPages: 1, totalResults: 0) }
            func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult { MetadataSearchResult(items: [], page: 1, totalPages: 1, totalResults: 0) }
            func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult { MetadataSearchResult(items: [], page: 1, totalPages: 1, totalResults: 0) }
            func getGenres(type: MediaType) async throws -> [Genre] { [] }
            func getSeasons(tmdbId: Int) async throws -> [Season] { [] }
            func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] { [] }
            func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds { ExternalIds(imdbId: nil, tvdbId: nil) }

            func getCallCount() async -> Int { calls }
        }

        final class StubFactory: @unchecked Sendable {
            private var serviceA = CountingMetadataStub()
            private var serviceB = CountingMetadataStub()
            private(set) var calls: [String] = []

            func create(_ key: String) -> any MetadataProvider {
                calls.append(key)
                return key == "key-one" ? serviceA : serviceB
            }

            func firstServiceCalls() async -> Int {
                await serviceA.getCallCount()
            }

            func secondServiceCalls() async -> Int {
                await serviceB.getCallCount()
            }
        }

        let factory = StubFactory()
        let viewModel = SearchViewModel(metadataServiceFactory: { key in
            factory.create(key)
        })

        viewModel.configure(apiKey: "key-one")
        viewModel.query = "first"
        viewModel.search()
        #expect(viewModel.searchGeneration == 1)
        try await Self.waitUntil { await factory.firstServiceCalls() == 1 }

        viewModel.configure(apiKey: "key-two")
        viewModel.query = "second"
        viewModel.search()
        #expect(viewModel.searchGeneration == 3)

        #expect(factory.calls == ["key-one", "key-two"])

        var attempts = 0
        while attempts < 100 {
            let firstServiceCalls = await factory.firstServiceCalls()
            let secondServiceCalls = await factory.secondServiceCalls()
            if firstServiceCalls == 1 && secondServiceCalls == 1 {
                break
            }
            attempts += 1
            try? await Task.sleep(for: .milliseconds(20))
        }

        #expect(await factory.firstServiceCalls() == 1)
        #expect(await factory.secondServiceCalls() == 1)
    }

    @Test
    @MainActor
    func searchWhitespaceQueryDoesNotMutateCommittedTextOrGeneration() async throws {
        let stub = SearchTrackingMetadataStub()
        let viewModel = SearchViewModel(metadataService: stub)

        viewModel.query = "interstellar"
        viewModel.search()

        try await Task.sleep(for: .milliseconds(20))
        #expect(viewModel.searchGeneration == 1)
        #expect(await stub.getSearchCallCount() == 1)
        #expect(viewModel.submittedQuery == "interstellar")
        #expect(viewModel.query == "interstellar")
        #expect(viewModel.queryDraft == "interstellar")

        viewModel.search(queryText: "\n  \t")

        try await Task.sleep(for: .milliseconds(20))
        #expect(viewModel.searchGeneration == 1)
        #expect(await stub.getSearchCallCount() == 1)
        #expect(viewModel.submittedQuery == "interstellar")
        #expect(viewModel.query == "interstellar")
        #expect(viewModel.queryDraft == "interstellar")
    }

    @Test
    @MainActor
    func loadMoreSearchResultIsIgnoredIfQueryChangesBeforePage2Returns() async throws {
        let stub = SearchMetadataDelayStub()
        await stub.setSearchResponse(
            MetadataSearchResult(
                items: [Fixtures.mediaPreview(id: "alpha-page-1")],
                page: 1,
                totalPages: 2,
                totalResults: 2
            ),
            for: 1
        )
        await stub.setSearchResponse(
            MetadataSearchResult(
                items: [Fixtures.mediaPreview(id: "alpha-page-2")],
                page: 2,
                totalPages: 2,
                totalResults: 2
            ),
            for: 2
        )
        let pageTwoLatch = await stub.controlSearchResponse(for: 2)

        let viewModel = SearchViewModel(metadataService: stub)
        viewModel.query = "alpha"
        viewModel.search()

        try await Self.waitUntil {
            viewModel.results.map(\.id) == ["alpha-page-1"]
        }

        viewModel.loadMore()
        await pageTwoLatch.waitUntilStarted()
        viewModel.query = "beta"
        await pageTwoLatch.release()
        await pageTwoLatch.waitUntilFinished()
        try await Self.waitUntil { viewModel.isLoadingMore == false }

        let calls = await stub.getSearchCalls()
        #expect(calls.count == 2)
        #expect(calls.first?.query == "alpha")
        #expect(calls.first?.page == 1)
        #expect(calls.dropFirst().first?.query == "alpha")
        #expect(calls.dropFirst().first?.page == 2)

        #expect(viewModel.results.map(\.id) == ["alpha-page-1"])
        #expect(viewModel.currentPage == 1)
    }

    @Test
    @MainActor
    func staleSearchErrorDoesNotOverwriteSubsequentSearchResult() async throws {
        let stub = SearchFailureMetadataStub()
        await stub.setSearchDelay(.milliseconds(220), for: "alpha", page: 1)
        await stub.setSearchFailure(true, for: "alpha", page: 1)

        await stub.setSearchResult(
            MetadataSearchResult(
                items: [Fixtures.mediaPreview(id: "beta-page-1")],
                page: 1,
                totalPages: 1,
                totalResults: 1
            ),
            for: "beta",
            page: 1
        )

        let viewModel = SearchViewModel(metadataService: stub)
        viewModel.search(queryText: "alpha")
        try await Task.sleep(for: .milliseconds(20))

        viewModel.search(queryText: "beta")
        try await Self.waitUntil {
            viewModel.results.map(\.id) == ["beta-page-1"]
        }

        try await Task.sleep(for: .milliseconds(260))

        #expect(viewModel.results.map(\.id) == ["beta-page-1"])
        #expect(viewModel.error == nil)

        let calls = await stub.getSearchCalls()
        #expect(calls.count == 2)
        #expect(calls[0].query == "alpha")
        #expect(calls[1].query == "beta")
    }

    @Test
    @MainActor
    func clearDoesNotTriggerGenreBrowseWhenResettingQueryDraft() async throws {
        let stub = DiscoverTrackingMetadataStub()
        let genre = Genre(id: 28, name: "Action")
        let viewModel = SearchViewModel(metadataService: stub)
        viewModel.selectGenre(genre)

        var discoverCalls = await stub.getDiscoverCallCount()
        for _ in 0..<60 {
            if discoverCalls >= 1 {
                break
            }
            try await Task.sleep(for: .milliseconds(25))
            discoverCalls = await stub.getDiscoverCallCount()
        }

        #expect(await stub.getDiscoverCallCount() == 1)
        #expect(viewModel.results.map(\.id) == ["genre-page-1"])

        viewModel.clear()

        await Task.yield()
        try await Task.sleep(for: .milliseconds(80))

        #expect(viewModel.selectedGenre == nil)
        #expect(viewModel.query.isEmpty)
        #expect(viewModel.queryDraft.isEmpty)
        #expect(viewModel.results.isEmpty)
        #expect(await stub.getDiscoverCallCount() == 1)
    }

    @Test
    @MainActor
    func clearAllFiltersCancelsStaleDebouncedSearch() async throws {
        let stub = SearchRegressionMetadataStub()
        let viewModel = SearchViewModel(
            metadataService: stub,
            debounceInterval: .milliseconds(120)
        )
        viewModel.queryDraft = "alpha"

        viewModel.debouncedSearch()
        try await Task.sleep(for: .milliseconds(40))

        viewModel.clearAllFilters()
        #expect(viewModel.sortOption == .popularityDesc)

        var searchCalls = await stub.getSearchCalls().count
        for _ in 0..<60 {
            if searchCalls == 1 {
                break
            }
            try await Task.sleep(for: .milliseconds(25))
            searchCalls = await stub.getSearchCalls().count
        }

        try await Task.sleep(for: .milliseconds(180))
        #expect((await stub.getSearchCalls()).count == 1)
        #expect(viewModel.query == "alpha")
        #expect(viewModel.queryDraft == "alpha")
        #expect(viewModel.results.map(\.id) == ["result-alpha-p1"])
    }

    @Test
    @MainActor
    func clearAllFiltersIncrementsSearchGenerationWhenRerunningInProgressSearch() async throws {
        let stub = SearchCallIndexedMetadataStub()
        await stub.setSearchResult(
            MetadataSearchResult(
                items: [Fixtures.mediaPreview(id: "search-result-stale")],
                page: 1,
                totalPages: 1,
                totalResults: 1
            ),
            forCall: 1,
            delay: .milliseconds(220)
        )
        await stub.setSearchResult(
            MetadataSearchResult(
                items: [Fixtures.mediaPreview(id: "search-result-fresh")],
                page: 1,
                totalPages: 1,
                totalResults: 1
            ),
            forCall: 2,
            delay: nil
        )

        let firstRequest = await stub.controlSearchCall(1)
        let viewModel = SearchViewModel(metadataService: stub)
        let generationBefore = viewModel.searchGeneration
        #expect(generationBefore == 0)

        viewModel.query = "apollo"
        viewModel.search()
        #expect(viewModel.searchGeneration == 1)
        await firstRequest.waitUntilStarted()

        viewModel.selectedGenre = Genre(id: 28, name: "Action")
        viewModel.clearAllFilters()

        #expect(viewModel.searchGeneration == 4)
        #expect(viewModel.selectedGenre == nil)
        #expect(viewModel.query == "apollo")

        try await Self.waitUntil {
            viewModel.results.map(\.id) == ["search-result-fresh"]
        }

        #expect(await stub.getSearchCalls() == 2)
        try await Self.waitUntil { await firstRequest.wasCancelled() }
        try await Task.sleep(for: .milliseconds(260))
        #expect(viewModel.results.map(\.id) == ["search-result-fresh"])
    }

    @Test
    @MainActor
    func clearAllFiltersResetsSearchFiltersBeforeTextSearchRequery() async throws {
        let stub = SearchFilterAwareMetadataStub()
        let viewModel = SearchViewModel(metadataService: stub)
        viewModel.yearFilter = 2017
        viewModel.languageFilters = ["fr-FR"]
        viewModel.query = "apollo"

        viewModel.search()

        var initialCallCount = await stub.getSearchCalls().count
        for _ in 0..<60 {
            if initialCallCount == 1 { break }
            try await Task.sleep(for: .milliseconds(20))
            initialCallCount = await stub.getSearchCalls().count
        }

        let initialSearch = await stub.getSearchCalls().first
        #expect(initialCallCount == 1)
        #expect(initialSearch?.year == 2017)
        #expect(initialSearch?.language == "fr-FR")

        viewModel.clearAllFilters()

        var calls = await stub.getSearchCalls()
        for _ in 0..<80 {
            if calls.count == 2 { break }
            try await Task.sleep(for: .milliseconds(25))
            calls = await stub.getSearchCalls()
        }

        let secondSearch = calls.last
        #expect(calls.count == 2)
        #expect(secondSearch?.year == nil)
        #expect(secondSearch?.language == nil)
        #expect(viewModel.yearFilter == nil)
        #expect(viewModel.languageFilters == ["en-US"])
        #expect(viewModel.sortOption == .popularityDesc)
        #expect(viewModel.query == "apollo")
    }

    @Test
    @MainActor
    func clearAllFiltersResetsFiltersWhenGenreContextIsCleared() async throws {
        let stub = SearchFilterAwareMetadataStub()
        let viewModel = SearchViewModel(metadataService: stub)
        let genre = Genre(id: 28, name: "Action")

        viewModel.yearFilter = 2017
        viewModel.languageFilters = ["fr-FR"]
        viewModel.query = "neon"
        viewModel.selectGenre(genre)

        var discoverCalls = await stub.getDiscoverCalls()
        for _ in 0..<80 {
            if discoverCalls.count == 1 { break }
            try await Task.sleep(for: .milliseconds(25))
            discoverCalls = await stub.getDiscoverCalls()
        }
        #expect(discoverCalls.count == 1)
        #expect(discoverCalls[0].year == 2017)
        #expect(discoverCalls[0].language == "fr-FR")

        viewModel.clearAllFilters()

        var calls = await stub.getSearchCalls()
        for _ in 0..<80 {
            if calls.count == 1 { break }
            try await Task.sleep(for: .milliseconds(25))
            calls = await stub.getSearchCalls()
        }

        let searchCall = calls.first
        #expect(calls.count == 1)
        #expect(searchCall?.year == nil)
        #expect(searchCall?.language == nil)
        #expect(viewModel.selectedGenre == nil)
        #expect(viewModel.activeMoodCard == nil)
        #expect(viewModel.query == "neon")
    }

    @Test
    @MainActor
    func clearAllFiltersResetsFiltersBeforeSpecialMoodCardSearchRerun() async throws {
        let stub = SearchFilterAwareMetadataStub()
        let moodCard = ExploreGenreCatalog.cards.first(where: { $0.isSpecialCard })!
        let viewModel = SearchViewModel(metadataService: stub)

        viewModel.yearFilter = 2017
        viewModel.languageFilters = ["fr-FR"]
        viewModel.query = "space"
        viewModel.selectMoodCard(moodCard)

        viewModel.clearAllFilters()

        var calls = await stub.getSearchCalls()
        for _ in 0..<80 {
            if calls.count == 1 { break }
            try await Task.sleep(for: .milliseconds(25))
            calls = await stub.getSearchCalls()
        }

        let searchCall = calls.first
        #expect(calls.count == 1)
        #expect(searchCall?.year == nil)
        #expect(searchCall?.language == nil)
        #expect(viewModel.activeMoodCard?.id == moodCard.id)
        #expect(viewModel.selectedGenre == nil)
        #expect(viewModel.sortOption == .popularityDesc)
    }

    @Test
    @MainActor
    func clearAllFiltersResetsFiltersBeforeSpecialMoodDiscoverReplay() async throws {
        let stub = SearchFilterAwareMetadataStub()
        let moodCard = ExploreGenreCatalog.cards.first(where: { $0.id == "new" })!
        let viewModel = SearchViewModel(metadataService: stub)

        viewModel.sortOption = .ratingDesc
        viewModel.yearFilter = 2020
        viewModel.languageFilters = ["fr-FR"]

        viewModel.selectMoodCard(moodCard)

        var discoverCalls = await stub.getDiscoverCalls()
        for _ in 0..<80 {
            if discoverCalls.count == 1 { break }
            try await Task.sleep(for: .milliseconds(25))
            discoverCalls = await stub.getDiscoverCalls()
        }
        #expect(discoverCalls.count == 1)
        #expect(discoverCalls[0].year == 2020)
        #expect(discoverCalls[0].language == "fr-FR")

        viewModel.clearAllFilters()

        discoverCalls = await stub.getDiscoverCalls()
        for _ in 0..<80 {
            if discoverCalls.count == 2 { break }
            try await Task.sleep(for: .milliseconds(25))
            discoverCalls = await stub.getDiscoverCalls()
        }

        let replayDiscover = discoverCalls.last
        #expect(discoverCalls.count == 2)
        #expect(replayDiscover?.year == nil)
        #expect(replayDiscover?.language == nil)
        #expect(viewModel.sortOption == .releaseDateDesc)
        #expect(replayDiscover?.sortBy == .releaseDateDesc)
    }

    @Test
    @MainActor
    func clearAllFiltersCancelsInFlightSearchLoadMoreAndKeepsFreshSearchContext() async throws {
        let stub = SearchMetadataDelayStub()
        await stub.setSearchResponse(
            MetadataSearchResult(
                items: [Fixtures.mediaPreview(id: "search-page-1")],
                page: 1,
                totalPages: 3,
                totalResults: 3
            ),
            for: 1
        )
        await stub.setSearchResponse(
            MetadataSearchResult(
                items: [Fixtures.mediaPreview(id: "search-page-2")],
                page: 2,
                totalPages: 3,
                totalResults: 3
            ),
            for: 2
        )
        let pageTwoLatch = await stub.controlSearchResponse(for: 2)

        let viewModel = SearchViewModel(
            metadataService: stub,
            paginationCooldown: .milliseconds(0)
        )

        viewModel.search(queryText: "apollo")
        try await Self.waitUntil {
            viewModel.results.map(\.id) == ["search-page-1"]
        }

        #expect(viewModel.currentPage == 1)
        #expect(viewModel.totalPages == 3)

        viewModel.loadMore()
        #expect(viewModel.isLoadingMore == true)
        await pageTwoLatch.waitUntilStarted()

        viewModel.clearAllFilters()
        await pageTwoLatch.waitUntilFinished()
        try await Self.waitUntil {
            viewModel.isLoadingMore == false
        }
        #expect(await pageTwoLatch.wasCancelled())

        #expect(viewModel.selectedGenre == nil)
        #expect(viewModel.query == "apollo")
        #expect(viewModel.currentPage == 1)

        try await Self.waitUntil {
            let calls = await stub.getSearchCalls()
            return calls.count == 3 && viewModel.results.map(\.id) == ["search-page-1"]
        }

        let calls = await stub.getSearchCalls()
        #expect(calls.count == 3)
        #expect(calls.map { $0.page } == [1, 2, 1])
        #expect(viewModel.totalPages == 3)
    }

    @Test
    @MainActor
    func clearAllFiltersWithGenreContextCancelsInFlightLoadMoreAndPreservesSearchState() async throws {
        let stub = SearchMetadataDelayStub()
        await stub.setSearchResponse(
            MetadataSearchResult(
                items: [Fixtures.mediaPreview(id: "genre-search-page-1")],
                page: 1,
                totalPages: 3,
                totalResults: 3
            ),
            for: 1
        )
        await stub.setSearchResponse(
            MetadataSearchResult(
                items: [Fixtures.mediaPreview(id: "genre-search-page-2")],
                page: 2,
                totalPages: 3,
                totalResults: 3
            ),
            for: 2
        )
        let pageTwoLatch = await stub.controlSearchResponse(for: 2)

        let viewModel = SearchViewModel(
            metadataService: stub,
            paginationCooldown: .milliseconds(0)
        )
        let genre = Genre(id: 28, name: "Action")

        viewModel.selectedGenre = genre
        viewModel.search(queryText: "apollo")
        try await Self.waitUntil {
            viewModel.results.map(\.id) == ["genre-search-page-1"]
        }

        #expect(viewModel.currentPage == 1)
        #expect(viewModel.totalPages == 3)
        #expect(viewModel.searchGeneration == 2)

        viewModel.loadMore()
        #expect(viewModel.isLoadingMore == true)
        await pageTwoLatch.waitUntilStarted()

        viewModel.clearAllFilters()
        await pageTwoLatch.waitUntilFinished()
        try await Self.waitUntil {
            viewModel.isLoadingMore == false
        }
        #expect(await pageTwoLatch.wasCancelled())

        #expect(viewModel.searchGeneration == 4)
        #expect(viewModel.selectedGenre == nil)
        #expect(viewModel.activeMoodCard == nil)
        #expect(viewModel.query == "apollo")
        #expect(viewModel.currentPage == 1)

        try await Self.waitUntil {
            let calls = await stub.getSearchCalls()
            return calls.count == 3 && viewModel.results.map(\.id) == ["genre-search-page-1"]
        }

        let calls = await stub.getSearchCalls()
        #expect(calls.count == 3)
        #expect(calls[0].query == "apollo")
        #expect(calls[1].query == "apollo")
        #expect(calls[2].query == "apollo")
        #expect(calls.map { $0.page } == [1, 2, 1])
    }

    @Test
    @MainActor
    func clearAllFiltersCancelsInFlightGenreLoadAndAllowsImmediateReload() async throws {
        let stub = SearchGenreLoadDelayMetadataStub()
        let genreList = [Genre(id: 28, name: "Action"), Genre(id: 35, name: "Comedy")]
        await stub.setGenres(genreList)
        let firstLoadLatch = await stub.controlGenreLoad(callNumber: 1)
        let secondLoadLatch = await stub.controlGenreLoad(callNumber: 2)

        let viewModel = SearchViewModel(metadataService: stub)

        viewModel.loadGenres()
        await firstLoadLatch.waitUntilStarted()

        var calls = await stub.getGenreLoadCalls()
        #expect(calls.count == 1)
        #expect(viewModel.genres.isEmpty)

        viewModel.clearAllFilters()
        viewModel.loadGenres()
        await secondLoadLatch.waitUntilStarted()

        // Release both requests after the replacement has demonstrably started.
        // The first must finish as cancelled; the second supplies the fresh list.
        await firstLoadLatch.release()
        await secondLoadLatch.release()
        await firstLoadLatch.waitUntilFinished()
        await secondLoadLatch.waitUntilFinished()
        #expect(await firstLoadLatch.wasCancelled())

        try await Self.waitUntil { viewModel.genres == genreList }
        calls = await stub.getGenreLoadCalls()
        #expect(calls.count == 2)
        #expect(viewModel.genres == genreList)
    }

    @Test
    @MainActor
    func clearCancelsInFlightSearchAndGenreLoad() async throws {
        let stub = SearchAndGenreDelayMetadataStub()
        await stub.setSearchResponse(
            MetadataSearchResult(
                items: [Fixtures.mediaPreview(id: "search-page-1")],
                page: 1,
                totalPages: 1,
                totalResults: 1
            ),
            for: 1
        )
        await stub.setGenres(
            [Genre(id: 28, name: "Action")]
        )
        let searchLatch = await stub.controlSearch(callNumber: 1)
        let genreLatch = await stub.controlGenreLoad(callNumber: 1)

        let viewModel = SearchViewModel(metadataService: stub, paginationCooldown: .milliseconds(0))
        let initialGeneration = viewModel.searchGeneration

        viewModel.search(queryText: "apollo")
        viewModel.loadGenres()
        await searchLatch.waitUntilStarted()
        await genreLatch.waitUntilStarted()

        #expect(viewModel.isSearching == true)
        #expect(await stub.getSearchCalls().count == 1)
        #expect(await stub.getGenreLoadCalls().count == 1)

        viewModel.clear()
        #expect(viewModel.searchGeneration == initialGeneration + 2)
        #expect(viewModel.query.isEmpty)
        #expect(viewModel.queryDraft.isEmpty)
        #expect(viewModel.results.isEmpty)
        #expect(viewModel.genres.isEmpty)
        #expect(viewModel.isSearching == false)
        #expect(viewModel.isLoadingMore == false)

        await searchLatch.release()
        await genreLatch.release()
        await searchLatch.waitUntilFinished()
        await genreLatch.waitUntilFinished()
        #expect(await searchLatch.wasCancelled())
        #expect(await genreLatch.wasCancelled())

        #expect(await stub.getSearchCalls().count == 1)
        #expect(await stub.getGenreLoadCalls().count == 1)
        #expect(viewModel.results.isEmpty)
        #expect(viewModel.genres.isEmpty)
    }

    @Test
    @MainActor
    func staleLoadMoreFailureDoesNotRestoreErrorAfterClear() async throws {
        let stub = SearchFailureMetadataStub()
        await stub.setSearchResult(
            MetadataSearchResult(
                items: [Fixtures.mediaPreview(id: "alpha-page-1")],
                page: 1,
                totalPages: 2,
                totalResults: 2
            ),
            for: "alpha",
            page: 1
        )
        await stub.setSearchFailure(true, for: "alpha", page: 2)
        await stub.setSearchDelay(.milliseconds(220), for: "alpha", page: 2)

        let viewModel = SearchViewModel(metadataService: stub, paginationCooldown: .milliseconds(0))
        viewModel.search(queryText: "alpha")

        try await Self.waitUntil {
            viewModel.results.map(\.id) == ["alpha-page-1"]
        }
        #expect(viewModel.error == nil)

        viewModel.loadMore()
        try await Task.sleep(for: .milliseconds(40))

        viewModel.clear()
        #expect(viewModel.results.isEmpty)
        #expect(viewModel.error == nil)
        #expect(viewModel.query.isEmpty)

        try await Task.sleep(for: .milliseconds(260))
        #expect(viewModel.error == nil)
        #expect(viewModel.results.isEmpty)
        #expect(viewModel.currentPage == 1)
    }

    @Test
    @MainActor
    func clearCancelsInFlightSearchTaskAndPreventsLateResult() async throws {
        let stub = SearchMetadataDelayStub()
        await stub.setSearchResponse(
            MetadataSearchResult(
                items: [Fixtures.mediaPreview(id: "alpha-page-1")],
                page: 1,
                totalPages: 1,
                totalResults: 1
            ),
            for: 1,
            delay: .milliseconds(220)
        )

        let viewModel = SearchViewModel(metadataService: stub)
        let generationBeforeClear = viewModel.searchGeneration

        viewModel.search(queryText: "alpha")
        #expect(viewModel.searchGeneration == generationBeforeClear + 1)
        #expect(viewModel.query == "alpha")
        #expect(viewModel.queryDraft == "alpha")
        #expect(viewModel.isSearching == true)

        try await Task.sleep(for: .milliseconds(40))
        viewModel.clear()

        #expect(viewModel.searchGeneration == generationBeforeClear + 2)
        #expect(viewModel.results.isEmpty)
        #expect(viewModel.error == nil)
        #expect(viewModel.query.isEmpty)
        #expect(viewModel.queryDraft.isEmpty)
        #expect(viewModel.isSearching == false)

        try await Task.sleep(for: .milliseconds(260))
        #expect(await stub.getSearchCalls().count == 1)
        #expect(viewModel.results.isEmpty)
        #expect(viewModel.error == nil)
    }

    @Test
    @MainActor
    func clearDuringInFlightSearchErrorDoesNotLeakErrorState() async throws {
        let stub = SearchFailureMetadataStub()
        await stub.setSearchFailure(true, for: "beta", page: 1)
        await stub.setSearchDelay(.milliseconds(220), for: "beta", page: 1)

        let viewModel = SearchViewModel(metadataService: stub)
        let generationBeforeClear = viewModel.searchGeneration

        viewModel.search(queryText: "beta")

        try await Task.sleep(for: .milliseconds(40))
        viewModel.clear()

        #expect(viewModel.searchGeneration == generationBeforeClear + 2)
        #expect(viewModel.query.isEmpty)
        #expect(viewModel.queryDraft.isEmpty)
        #expect(viewModel.hasAttemptedTextSearch == false)
        #expect(viewModel.error == nil)

        try await Task.sleep(for: .milliseconds(260))
        #expect(await stub.getSearchCalls().count == 1)
        #expect(viewModel.results.isEmpty)
        #expect(viewModel.error == nil)
        #expect(viewModel.hasAttemptedTextSearch == false)
    }

    @Test
    @MainActor
    func clearingQueryDraftWhileSpecialMoodCardIsActiveReloadsMoodDiscover() async throws {
        let stub = DiscoverTrackingMetadataStub()
        let moodCard = ExploreGenreCatalog.cards.first(where: { $0.id == "new" })!

        let viewModel = SearchViewModel(metadataService: stub)
        viewModel.query = "space"
        viewModel.selectMoodCard(moodCard)

        try await Self.waitUntil {
            viewModel.results.map(\.id) == ["genre-page-1"]
        }

        let discoverCallsBeforeClear = await stub.getDiscoverCallCount()
        #expect(discoverCallsBeforeClear == 1)
        #expect(viewModel.activeMoodCard?.id == "new")
        #expect(viewModel.selectedGenre == nil)

        viewModel.queryDraft = "   "

        var discoverCallsAfterClear = await stub.getDiscoverCallCount()
        for _ in 0..<60 {
            if discoverCallsAfterClear >= discoverCallsBeforeClear + 1 {
                break
            }
            try await Task.sleep(for: .milliseconds(25))
            discoverCallsAfterClear = await stub.getDiscoverCallCount()
        }

        #expect(discoverCallsAfterClear == discoverCallsBeforeClear + 1)
        #expect(viewModel.activeMoodCard?.id == "new")
        #expect(viewModel.selectedGenre == nil)
        #expect(viewModel.query.isEmpty)
        #expect(viewModel.queryDraft.isEmpty)
        #expect(viewModel.sortOption == .releaseDateDesc)
        #expect(viewModel.results.map(\.id) == ["genre-page-1"])
    }

    @Test
    @MainActor
    func failedSearchErrorAndAttemptedStateClearWhenQueryDraftIsEmptied() async throws {
        let stub = SearchFailureMetadataStub()
        await stub.setSearchFailure(true, for: "alpha", page: 1)

        let viewModel = SearchViewModel(metadataService: stub)
        viewModel.queryDraft = "alpha"
        viewModel.search()

        try await Self.waitUntil {
            viewModel.error != nil
        }
        #expect(viewModel.hasAttemptedTextSearch == true)
        #expect(viewModel.submittedQuery == "alpha")
        #expect(viewModel.query == "alpha")
        #expect(viewModel.queryDraft == "alpha")

        viewModel.queryDraft = "   "

        #expect(viewModel.hasAttemptedTextSearch == false)
        #expect(viewModel.submittedQuery.isEmpty)
        #expect(viewModel.query.isEmpty)
        #expect(viewModel.queryDraft.isEmpty)
        #expect(viewModel.error == nil)
    }

    @Test
    @MainActor
    func aTypedYearSearchKeepsUndatedRowsButNeverAnotherYear() async throws {
        let stub = SearchFailureMetadataStub()
        await stub.setSearchResult(
            MetadataSearchResult(
                items: [
                    Fixtures.mediaPreview(id: "apollo-2024", year: 2024),
                    Fixtures.mediaPreview(id: "apollo-2023", year: 2023),
                    Fixtures.mediaPreview(id: "apollo-no-year", year: nil)
                ],
                page: 1,
                totalPages: 1,
                totalResults: 3
            ),
            for: "apollo",
            page: 1
        )

        let viewModel = SearchViewModel(metadataService: stub)
        viewModel.selectedType = nil
        viewModel.yearFilter = 2024
        viewModel.search(queryText: "apollo")

        try await Self.waitUntil {
            viewModel.results.map(\.id) == ["apollo-2024"]
        }

        #expect(viewModel.results.map(\.id) == ["apollo-2024"])
        #expect(viewModel.results.first?.year == 2024)

        viewModel.selectedType = .movie
        viewModel.search(queryText: "apollo")

        try await Self.waitUntil {
            viewModel.results.map(\.id).count == 2
        }

        #expect(viewModel.results.map(\.id) == ["apollo-2024", "apollo-no-year"])
        #expect(await stub.getSearchCalls().count == 2)
    }

    @Test
    @MainActor
    func clearCancelsInFlightSpecialMoodLoadMoreAndKeepsEmptyState() async throws {
        let stub = SearchDiscoverDelayMetadataStub()
        await stub.setDiscoverResponse(
            MetadataSearchResult(
                items: [Fixtures.mediaPreview(id: "mood-page-1")],
                page: 1,
                totalPages: 2,
                totalResults: 2
            ),
            for: 1
        )
        await stub.setDiscoverResponse(
            MetadataSearchResult(
                items: [Fixtures.mediaPreview(id: "mood-page-2")],
                page: 2,
                totalPages: 2,
                totalResults: 2
            ),
            for: 2
        )
        let pageTwoLatch = await stub.controlDiscoverResponse(for: 2)

        let viewModel = SearchViewModel(metadataService: stub, paginationCooldown: .milliseconds(0))
        let moodCard = ExploreGenreCatalog.cards.first(where: { $0.id == "new" })!

        viewModel.selectMoodCard(moodCard)
        try await Self.waitUntil {
            viewModel.results.map(\.id) == ["mood-page-1"]
        }

        let generationBeforeClear = viewModel.searchGeneration
        viewModel.loadMore()
        await pageTwoLatch.waitUntilStarted()

        #expect(await stub.getDiscoverCalls().count == 2)

        viewModel.clear()

        #expect(viewModel.searchGeneration == generationBeforeClear + 1)
        #expect(viewModel.results.isEmpty)
        #expect(viewModel.query.isEmpty)
        #expect(viewModel.queryDraft.isEmpty)
        #expect(viewModel.selectedGenre == nil)
        #expect(viewModel.activeMoodCard == nil)
        #expect(viewModel.isSearching == false)
        #expect(viewModel.isLoadingMore == false)

        await pageTwoLatch.release()
        await pageTwoLatch.waitUntilFinished()
        #expect(await pageTwoLatch.wasCancelled())

        #expect(await stub.getDiscoverCalls().count == 2)
        #expect(viewModel.results.isEmpty)
        #expect(viewModel.totalPages == 1)
        #expect(viewModel.currentPage == 1)
    }

    @Test
    @MainActor
    func loadMoreSearchLocallyFiltersByYearAcrossPagesWhenTypeIsUnspecified() async throws {
        let stub = SearchMetadataDelayStub()
        await stub.setSearchResponse(
            MetadataSearchResult(
                items: [
                    Fixtures.mediaPreview(id: "apollo-page-1-year-2024", year: 2024),
                    Fixtures.mediaPreview(id: "apollo-page-1-year-2023", year: 2023),
                    Fixtures.mediaPreview(id: "apollo-page-1-no-year", year: nil)
                ],
                page: 1,
                totalPages: 2,
                totalResults: 3
            ),
            for: 1
        )
        await stub.setSearchResponse(
            MetadataSearchResult(
                items: [
                    Fixtures.mediaPreview(id: "apollo-page-1-year-2024", year: 2024),
                    Fixtures.mediaPreview(id: "apollo-page-2-year-2024", year: 2024),
                    Fixtures.mediaPreview(id: "apollo-page-2-year-2023", year: 2023)
                ],
                page: 2,
                totalPages: 2,
                totalResults: 3
            ),
            for: 2
        )
        let pageOneLatch = await stub.controlSearchResponse(for: 1)
        let pageTwoLatch = await stub.controlSearchResponse(for: 2)

        let viewModel = SearchViewModel(
            metadataService: stub,
            paginationCooldown: .milliseconds(0)
        )

        viewModel.selectedType = nil
        viewModel.yearFilter = 2024
        viewModel.search(queryText: "apollo")

        await pageOneLatch.waitUntilStarted()
        await pageOneLatch.release()
        await pageOneLatch.waitUntilFinished()
        try await Self.waitUntil {
            viewModel.results.map(\.id) == ["apollo-page-1-year-2024"]
                && viewModel.totalPages == 2
        }

        #expect(viewModel.results.map(\.id) == ["apollo-page-1-year-2024"])

        viewModel.loadMore()
        await pageTwoLatch.waitUntilStarted()
        await pageTwoLatch.release()
        await pageTwoLatch.waitUntilFinished()
        try await Self.waitUntil {
            viewModel.currentPage == 2
                && viewModel.results.map(\.id) == ["apollo-page-1-year-2024", "apollo-page-2-year-2024"]
        }

        #expect(viewModel.results.map(\.id) == ["apollo-page-1-year-2024", "apollo-page-2-year-2024"])
    }

    @Test
    @MainActor
    func explicitDebouncedSearchQueryDoesNotMutateStateAfterClear() async throws {
        let stub = SearchMetadataDelayStub()
        await stub.setSearchResponse(
            MetadataSearchResult(
                items: [Fixtures.mediaPreview(id: "dune-page-1")],
                page: 1,
                totalPages: 1,
                totalResults: 1
            ),
            for: 1,
            delay: .milliseconds(260)
        )

        let viewModel = SearchViewModel(
            metadataService: stub,
            debounceInterval: .milliseconds(180)
        )
        let initialGeneration = viewModel.searchGeneration

        viewModel.debouncedSearch(queryText: "  dune  ")
        #expect(viewModel.hasAttemptedTextSearch == false)
        #expect(viewModel.submittedQuery.isEmpty)
        #expect(viewModel.query.isEmpty)
        #expect(viewModel.queryDraft.isEmpty)

        try await Task.sleep(for: .milliseconds(60))
        viewModel.clear()

        #expect(viewModel.searchGeneration == initialGeneration + 1)
        #expect(viewModel.hasAttemptedTextSearch == false)
        #expect(viewModel.submittedQuery.isEmpty)
        #expect(viewModel.query.isEmpty)
        #expect(viewModel.queryDraft.isEmpty)

        try await Task.sleep(for: .milliseconds(260))
        #expect(await stub.getSearchCalls().count == 0)
    }

    @Test
    @MainActor
    func clearingQueryDraftInGenreContextReloadsGenreBrowse() async throws {
        let stub = SearchFilterAwareMetadataStub()
        let genre = Genre(id: 28, name: "Action")
        let viewModel = SearchViewModel(metadataService: stub)
        viewModel.selectGenre(genre)

        var discoverCalls = await stub.getDiscoverCalls()
        for _ in 0..<80 {
            if discoverCalls.count == 1 {
                break
            }
            try await Task.sleep(for: .milliseconds(25))
            discoverCalls = await stub.getDiscoverCalls()
        }
        #expect(discoverCalls.count == 1)
        #expect(viewModel.results.isEmpty)
        #expect(viewModel.selectedGenre == genre)

        viewModel.queryDraft = "   "

        discoverCalls = await stub.getDiscoverCalls()
        for _ in 0..<80 {
            if discoverCalls.count > 1 {
                break
            }
            try await Task.sleep(for: .milliseconds(25))
            discoverCalls = await stub.getDiscoverCalls()
        }

        #expect(viewModel.selectedGenre == genre)
        #expect(discoverCalls.count == 1)
        #expect(viewModel.results.isEmpty)
        #expect(viewModel.queryDraft == "   ")
    }

    @Test
    @MainActor
    func aTypeChangeDoesNotLetAnotherYearInFromTheNextPage() async throws {
        let stub = SearchMetadataDelayStub()
        await stub.setSearchResponse(
            MetadataSearchResult(
                items: [
                    Fixtures.mediaPreview(id: "orion-page-1-year-2024", year: 2024),
                    Fixtures.mediaPreview(id: "orion-page-1-year-2023", year: 2023)
                ],
                page: 1,
                totalPages: 2,
                totalResults: 2
            ),
            for: 1
        )
        await stub.setSearchResponse(
            MetadataSearchResult(
                items: [
                    Fixtures.mediaPreview(id: "orion-page-2-year-2023", year: 2023)
                ],
                page: 2,
                totalPages: 2,
                totalResults: 2
            ),
            for: 2
        )

        let viewModel = SearchViewModel(metadataService: stub, paginationCooldown: .milliseconds(0))
        viewModel.selectedType = nil
        viewModel.yearFilter = 2024
        viewModel.search(queryText: "orion")

        try await Self.waitUntil {
            viewModel.results.map(\.id) == ["orion-page-1-year-2024"]
        }

        #expect(await stub.getSearchCalls().count == 1)
        #expect(viewModel.results.map(\.id) == ["orion-page-1-year-2024"])

        viewModel.selectedType = .movie
        viewModel.loadMore()

        try await Self.waitUntil {
            let calls = await stub.getSearchCalls()
            return calls.count == 2 && viewModel.currentPage == 2
        }

        #expect(viewModel.results.map(\.id) == ["orion-page-1-year-2024"])
    }

    @Test
    @MainActor
    func loadMoreSearchDeduplicatesOverlappingItemsById() async throws {
        let stub = SearchMetadataDelayStub()
        await stub.setSearchResponse(
            MetadataSearchResult(
                items: [
                    Fixtures.mediaPreview(id: "omega-page-1-a"),
                    Fixtures.mediaPreview(id: "omega-page-1-b")
                ],
                page: 1,
                totalPages: 2,
                totalResults: 3
            ),
            for: 1
        )
        await stub.setSearchResponse(
            MetadataSearchResult(
                items: [
                    Fixtures.mediaPreview(id: "omega-page-1-b"),
                    Fixtures.mediaPreview(id: "omega-page-2-c")
                ],
                page: 2,
                totalPages: 2,
                totalResults: 3
            ),
            for: 2
        )

        let viewModel = SearchViewModel(metadataService: stub, paginationCooldown: .milliseconds(0))
        viewModel.search(queryText: "omega")

        try await Self.waitUntil {
            viewModel.results.map(\.id) == ["omega-page-1-a", "omega-page-1-b"]
        }

        viewModel.loadMore()

        try await Self.waitUntil {
            let calls = await stub.getSearchCalls()
            return calls.count == 2 && viewModel.currentPage == 2
        }

        #expect(viewModel.results.map(\.id) == ["omega-page-1-a", "omega-page-1-b", "omega-page-2-c"])
    }

    @Test
    @MainActor
    func clearAllFiltersInGenreContextWithEmptyQueryReturnsEmptyResults() async throws {
        let stub = SearchFilterAwareMetadataStub()
        let genre = Genre(id: 35, name: "Comedy")
        let viewModel = SearchViewModel(metadataService: stub)
        viewModel.yearFilter = 2021
        viewModel.languageFilters = ["fr-FR"]
        viewModel.selectGenre(genre)

        var discoverCalls = await stub.getDiscoverCalls()
        for _ in 0..<80 {
            if discoverCalls.count == 1 {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
            discoverCalls = await stub.getDiscoverCalls()
        }
        #expect(discoverCalls.count == 1)

        viewModel.queryDraft = "   "

        try await Task.sleep(for: .milliseconds(80))
        discoverCalls = await stub.getDiscoverCalls()
        #expect(discoverCalls.count == 1)

        viewModel.clearAllFilters()

        try await Task.sleep(for: .milliseconds(80))
        discoverCalls = await stub.getDiscoverCalls()

        #expect(viewModel.selectedGenre == nil)
        #expect(viewModel.query.isEmpty)
        #expect(viewModel.queryDraft == "   ")
        #expect(viewModel.results.isEmpty)
        #expect(viewModel.yearFilter == nil)
        #expect(viewModel.languageFilters == ["en-US"])
        #expect(viewModel.sortOption == .popularityDesc)
        #expect(discoverCalls.count == 1)
    }
}


@Suite("Title query recovery and catalog completeness")
struct TitleSearchRecoveryTests {
    @Test func pastedTMDbEpisodeChecksOneTypedIdentityAndDropsLinkTracking() async throws {
        let item = MediaItem(id: "series-omdb-tt14986406", type: .series,
            title: "Bleach: Thousand-Year Blood War", year: 2022, posterPath: "/cover.jpg", tmdbId: 996542)
        let provider = Provider(exactItem: item)
        let query = "https://www.themoviedb.org/tv/996542-bleach/season/2/episode/4?tracking=discard#section (2022)"
        let attempted = try? await TitleSearchQueryPolicy.search(service: provider, query: query,
            type: nil, page: 1, year: nil, language: nil)
        let lookup = try #require(attempted)
        #expect(lookup.isExactIdentityMatch && lookup.result.totalPages == 1)
        #expect(await provider.recorded().isEmpty)
        #expect(await provider.exactLookups() == ["series:series-tmdb-996542"])
        let row = try #require(lookup.result.items.first)
        #expect(row.id == item.id && row.posterPath == item.posterPath && row.tmdbId == 996542)
        let target = try #require(TitleSearchQueryPolicy.episodeDestination(for: row, query: query))
        #expect(target.seasonNumber == 2 && target.episodeNumber == 4)
        let recent = try #require(TitleSearchQueryPolicy.recentSearchText(for: query))
        #expect(recent == "https://www.themoviedb.org/tv/996542/season/2/episode/4 (2022)")
        #expect(TitleSearchQueryPolicy.episodeDestination(for: row, query: recent) == target)
    }

    @Test func tmdbLinkRequiresMatchingEditionTypeAndYearWithoutASecondProbe() async throws {
        let query = "https://themoviedb.org/movie/996542-other-edition/"
        let exact = MediaItem(id: "movie-tmdb-996542", type: .movie, title: "The exact edition", year: 2022, tmdbId: 996542)
        let provider = Provider(exactItem: exact)
        let wrongType = try await TitleSearchQueryPolicy.search(service: provider, query: query,
            type: .series, page: 1, year: nil, language: nil)
        #expect(wrongType.result.items.isEmpty && wrongType.isExactIdentityMatch)
        #expect(await provider.exactLookups().isEmpty)
        let found = try await TitleSearchQueryPolicy.search(service: provider, query: query,
            type: nil, page: 1, year: nil, language: nil)
        #expect(found.result.items.map(\.id) == [exact.id])
        let filtered = try await TitleSearchQueryPolicy.search(service: provider, query: query,
            type: nil, page: 1, year: nil, language: nil, releaseYears: 2000...2009)
        #expect(filtered.result.items.isEmpty && filtered.result.totalResults == 0)
        let pageTwo = try await TitleSearchQueryPolicy.search(service: provider, query: query,
            type: nil, page: 2, year: nil, language: nil)
        #expect(pageTwo.result.items.isEmpty)
        let mismatched = Provider(exactItem: .init(id: "movie-tmdb-45", type: .movie,
            title: exact.title, year: 2022, tmdbId: 996542))
        let conflict = try await TitleSearchQueryPolicy.search(service: mismatched, query: query,
            type: .movie, page: 1, year: nil, language: nil)
        #expect(conflict.result.items.isEmpty)
        #expect(await provider.recorded().isEmpty)
        #expect(await mismatched.recorded().isEmpty)
        #expect(await provider.exactLookups() == ["movie:movie-tmdb-996542", "movie:movie-tmdb-996542"])
    }

    @Test func tmdbLinkUsesConfiguredDetailsEndpointAndNoShareParameters() async throws {
        let fixture = URLProtocolHarness.makeSession { request in
            let url = try #require(request.url)
            #expect(url.host == "api.themoviedb.org" && url.path == "/3/movie/42")
            #expect(url.query?.contains("tracking") != true && url.fragment == nil)
            let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]))
            return (response, Data(#"{"id":42,"title":"The Exact Film","release_date":"2022-02-23","poster_path":"/exact.jpg"}"#.utf8))
        }
        defer { fixture.invalidateAndCancel() }
        let provider = TMDBService(apiKey: "offline-test", session: fixture)
        let result = try await TitleSearchQueryPolicy.search(service: provider,
            query: "https://www.themoviedb.org/movie/42-other-slug?tracking=ignore", type: nil, page: 1, year: nil, language: nil)
        let row = try #require(result.result.items.first)
        #expect(row.id == "movie-tmdb-42" && row.title == "The Exact Film" && row.posterPath == "/exact.jpg")
    }

    @Test func omdbOnlyExplainsTMDbLinkWithoutSendingATitleSearch() async throws {
        let fixture = URLProtocolHarness.makeSession { _ in
            Issue.record("A TMDb ID must not be looked up as OMDb title text.")
            throw URLError(.badURL)
        }
        defer { fixture.invalidateAndCancel() }
        let service = OMDbService(apiKey: "offline-test", session: fixture)
        do {
            _ = try await TitleSearchQueryPolicy.search(service: service, query: "https://www.themoviedb.org/movie/42",
                type: nil, page: 1, year: nil, language: nil)
            Issue.record("A TMDb link was treated as an empty OMDb search.")
        } catch let error as AppError {
            #expect(error.errorDescription?.contains("This catalog can’t open TMDb links") == true)
        }
    }

    @Test func deniedTMDbLinkDoesNotRetryAsANameOrAnotherType() async {
        let provider = Provider(detailDenied: true)
        await #expect(throws: YAWFCatalogError.accessDenied) {
            try await TitleSearchQueryPolicy.search(service: provider, query: "https://themoviedb.org/tv/996542",
                type: nil, page: 1, year: nil, language: nil)
        }
        #expect(await provider.exactLookups() == ["series:series-tmdb-996542"])
        #expect(await provider.recorded().isEmpty)
    }

    @Test func pastedIMDbLinkUsesOnlyTheCanonicalIdentityAndKeepsTheEpisode() async throws {
        let exact = MediaItem(id: "series-omdb-tt14986406", type: .series,
            title: "Bleach: Thousand-Year Blood War", year: 2022)
        let provider = Provider(exactItem: exact)
        let query = "https://www.imdb.com/title/tt14986406/?ref_=fixture [2022] S02E04"
        let result = try await TitleSearchQueryPolicy.search(service: provider, query: query, type: nil, page: 1, year: nil, language: nil)
        #expect(result.isExactIdentityMatch && result.result.totalPages == 1)
        let item = try #require(result.result.items.first)
        #expect(item.id == exact.id && item.title == exact.title && item.year == 2022)
        #expect(await provider.recorded().isEmpty)
        #expect(await provider.exactLookups() == ["series:series-omdb-tt14986406"])
        let episode = try #require(TitleSearchQueryPolicy.episodeDestination(for: item, query: query))
        #expect(episode.seasonNumber == 2 && episode.episodeNumber == 4)
        #expect(TitleSearchQueryPolicy.recentSearchText(for: query) == "tt14986406 (2022) S02E04")
    }

    @Test func bareIMDbIDChecksBothKindsButOnlyAdmitsTheExactTypedResult() async throws {
        let exact = MediaItem(id: "series-omdb-tt14986406", type: .series,
            title: "Bleach: Thousand-Year Blood War", year: 2022)
        let provider = Provider(exactItem: exact)
        let query = "TT14986406"
        let result = try await TitleSearchQueryPolicy.search(service: provider, query: query, type: nil, page: 1, year: nil, language: nil)
        #expect(result.result.items.map(\.id) == [exact.id])
        #expect(await provider.exactLookups() == ["movie:movie-omdb-tt14986406", "series:series-omdb-tt14986406"])
        let movie = try await TitleSearchQueryPolicy.search(service: provider, query: query, type: .movie, page: 1, year: nil, language: nil)
        #expect(movie.result.items.isEmpty && movie.isExactIdentityMatch)
        let year = try await TitleSearchQueryPolicy.search(service: provider, query: query, type: .series, page: 1, year: 2004, language: nil)
        #expect(year.result.items.isEmpty && year.isExactIdentityMatch)
        let wrong = Provider(exactItem: MediaItem(id: "series-omdb-tt1234", type: .series, title: exact.title, year: 2022))
        let mismatch = try await TitleSearchQueryPolicy.search(service: wrong, query: query, type: .series, page: 1, year: nil, language: nil)
        #expect(mismatch.result.items.isEmpty && mismatch.isExactIdentityMatch)
        #expect(await provider.recorded().isEmpty)
        #expect(await wrong.recorded().isEmpty)
    }

    @Test func deniedIMDbLookupDoesNotProbeAnotherTypeOrRunTextSearch() async {
        let provider = Provider(detailDenied: true)
        await #expect(throws: YAWFCatalogError.accessDenied) {
            try await TitleSearchQueryPolicy.search(service: provider, query: "tt14986406",
                type: nil, page: 1, year: nil, language: nil)
        }
        #expect(await provider.exactLookups() == ["movie:movie-omdb-tt14986406"])
        #expect(await provider.recorded().isEmpty)
    }

    @Test(arguments: [
        "https://imdb.com.example.invalid/title/tt14986406/",
        "https://account@www.imdb.com/title/tt14986406/",
        "https://www.imdb.com/title/tt14986406/episodes",
        "https://www.imdb.com:title/title/tt14986406/",
        "//www.imdb.com/title/tt14986406/",
        "https://www.imdb.com/title/%74t14986406/",
        "https://themoviedb.org.example.invalid/tv/996542/season/2/episode/4",
        "http://www.themoviedb.org/tv/996542",
        "https://user@www.themoviedb.org/tv/996542",
        "https://www.themoviedb.org/movie/996542/season/2",
        "https://www.themoviedb.org/tv/996542/season/2/episode/0",
        "https://www.themoviedb.org/tv/%3996542/season/2",
        "https://www.themoviedb.org/tv/996542/season/2/episode/4 S03E01"
    ])
    func invalidLinksNeverReachTheCatalogOrRecents(_ query: String) async throws {
        let provider = Provider()
        await #expect(throws: AppError.self) {
            try await TitleSearchQueryPolicy.search(service: provider, query: query, type: nil, page: 1, year: nil, language: nil)
        }
        #expect(await provider.recorded().isEmpty)
        #expect(await provider.exactLookups().isEmpty)
        #expect(TitleSearchQueryPolicy.recentSearchText(for: query) == nil)
    }

    private actor Provider: MetadataProvider {
        struct Call: Sendable { let query: String; let type: MediaType?; let page: Int; let year: Int?; let language: String? }
        private var calls: [Call] = []
        private let accepted: Set<String>
        private let distractorsOnMiss: Bool
        private var fails: Bool
        private var transientFailure: URLError.Code?
        private let exactItem: MediaItem?
        private let detailError: TMDBError?
        private let detailDenied: Bool
        private let queryResults: [String: [MediaPreview]]
        private let deniedQueries: Set<String>
        private let pages: [Int: [MediaPreview]]
        private var detailIDs: [String] = []
        init(accepted: Set<String> = [], fails: Bool = false, distractorsOnMiss: Bool = false,
             exactItem: MediaItem? = nil, detailError: TMDBError? = nil,
             queryResults: [String: [MediaPreview]] = [:], deniedQueries: Set<String> = [],
             pages: [Int: [MediaPreview]] = [:], detailDenied: Bool = false) {
            self.accepted = accepted; self.fails = fails; self.distractorsOnMiss = distractorsOnMiss
            self.exactItem = exactItem; self.detailError = detailError
            self.detailDenied = detailDenied
            self.queryResults = queryResults
            self.deniedQueries = deniedQueries
            self.pages = pages
        }
        func recorded() -> [Call] { calls }
        func exactLookups() -> [String] { detailIDs }
        func setFailure(_ fails: Bool) { self.fails = fails }
        func setTransientFailure(_ code: URLError.Code?) { transientFailure = code }
        func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
            try await search(query: query, type: type, page: page, year: nil, language: nil)
        }
        func search(query: String, type: MediaType?, page: Int, year: Int?, language: String?) async throws -> MetadataSearchResult {
            calls.append(Call(query: query, type: type, page: page, year: year, language: language))
            if deniedQueries.contains(query) { throw YAWFCatalogError.accessDenied }
            if fails { throw TMDBError.unauthorized }
            if let transientFailure { throw URLError(transientFailure) }
            let items = pages[page] ?? queryResults[query] ?? (accepted.contains(query) ? [Fixtures.mediaPreview(
                id: page == 1 ? "series-omdb-tt14986406" : "fixture-page-two", type: .series,
                title: page == 1 ? "Bleach: Thousand-Year Blood War" : "Another matching fixture", year: 2022)]
                : distractorsOnMiss ? [Fixtures.mediaPreview(id: "related-original-series", type: .series, title: "Bleach", year: 2004)] : [])
            return MetadataSearchResult(items: items, page: page, totalPages: items.isEmpty ? 1 : 2, totalResults: items.isEmpty ? 0 : 2)
        }
        func getDetail(id: String, type: MediaType) async throws -> MediaItem {
            detailIDs.append("\(type.rawValue):\(id)")
            if detailDenied { throw YAWFCatalogError.accessDenied }
            if let detailError { throw detailError }
            guard let exactItem else { throw TMDBError.notFound(id) }
            return exactItem
        }
        func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult { empty(page) }
        func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult { empty(page) }
        func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult { empty(filters.page) }
        func getGenres(type: MediaType) async throws -> [Genre] { [] }
        func getSeasons(tmdbId: Int) async throws -> [Season] { [] }
        func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] { [] }
        func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds { ExternalIds(imdbId: nil, tvdbId: nil) }
        private func empty(_ page: Int) -> MetadataSearchResult { MetadataSearchResult(items: [], page: page, totalPages: 1, totalResults: 0) }
    }

    @MainActor @Test func releaseYearSurvivesTypedPaginationAndKeepsTheEnteredTitle() async throws {
        let older = Fixtures.mediaPreview(id: "movie-dune-1984", title: "Dune", year: 1984)
        let exact = Fixtures.mediaPreview(id: "movie-dune-2021", title: "Dune", year: 2021)
        let unknown = Fixtures.mediaPreview(id: "movie-dune-unknown", title: "Dune", year: nil)
        let later = Fixtures.mediaPreview(id: "movie-dune-2", title: "Dune: Behind the Scenes", year: 2021)
        let provider = Provider(pages: [1: [older, exact], 2: [unknown, later]])
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        model.selectedType = .movie
        model.search(queryText: "Dune (2021)")
        let deadline = ContinuousClock.now + .seconds(5)
        while model.isSearching && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(!model.isSearching && model.results.map(\.id) == [exact.id])
        #expect(model.queryDraft == "Dune (2021)" && model.matchedTitleQuery == "Dune")
        #expect(model.yearFilter == nil)
        model.loadMore()
        while model.isLoadingMore && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.currentPage == 2 && model.results.map(\.id) == [exact.id, later.id])
        let calls = await provider.recorded()
        #expect(calls.map(\.page) == [1, 2])
        #expect(calls.allSatisfy { $0.query == "Dune" && $0.year == 2021 && $0.type == .movie })
    }

    @Test func aConflictingYearDoesNotSilentlyChangeTheVisibleFilter() async throws {
        let provider = Provider(queryResults: ["Dune": [Fixtures.mediaPreview(title: "Dune", year: 1984)]])
        let result = try await TitleSearchQueryPolicy.search(service: provider, query: "Dune [2021]",
            type: .movie, page: 1, year: 1984, language: nil)
        #expect(result.result.items.isEmpty && result.result.totalPages == 1)
        #expect(await provider.recorded().isEmpty)
    }

    @Test(arguments: ["bleach thousand year blood wars", "BLEACH: Thousand-Year Blood War", "Bleach TYBW", "Bleach TYBW [2022]", "Bleach Sennen Kessen-hen"])
    func englishPluralPunctuationAndOriginalTitleCanReachRealProviderRows(query: String) async throws {
        let provider = Provider(accepted: ["Bleach Sennen Kessen-hen"])
        let lookup = try await TitleSearchQueryPolicy.search(service: provider, query: query, type: .series, page: 1, year: 2022, language: "ja")
        #expect(lookup.result.items.first?.id == "series-omdb-tt14986406")
        let calls = await provider.recorded()
        #expect(calls.count <= 3 && calls.allSatisfy { $0.type == .series && $0.year == 2022 && $0.language == "ja" })
    }

    @Test func successfulLiteralSearchDoesNotFanOutOrSubstituteItsIdentity() async throws {
        let query = "bleach thousand year blood wars", provider = Provider(accepted: ["bleach thousand year blood wars"])
        let result = try await TitleSearchQueryPolicy.search(service: provider, query: query, type: nil, page: 1, year: nil, language: nil)
        #expect(result.query == query && result.result.items.count == 1)
        let requests = await provider.recorded()
        #expect(requests.count == 1 && requests.first?.type == .series && requests.first?.year == 2022)
    }

    @Test func nonemptyUnrelatedResultsDoNotStopAliasRecovery() async throws {
        let provider = Provider(accepted: ["Bleach Sennen Kessen-hen"], distractorsOnMiss: true)
        let result = try await TitleSearchQueryPolicy.search(service: provider, query: "bleach thousand year blood wars",
            type: .series, page: 1, year: nil, language: nil)
        #expect(result.result.items.first?.id == "series-omdb-tt14986406")
        #expect(result.query == "Bleach Sennen Kessen-hen")
        #expect(await provider.recorded().count <= 3)
    }

    @Test(arguments: [false, true])
    func exactIdentityFindsTheSequelWhenTextCannot(containsOriginal: Bool) async throws {
        let detail = MediaItem(id: "series-omdb-tt14986406", type: .series,
            title: "Bleach: Thousand-Year Blood War", year: 2022, posterPath: "/test-poster.jpg")
        let provider = Provider(distractorsOnMiss: containsOriginal, exactItem: detail)
        let query = "bleach thousand year blood wars"
        let lookup = try await TitleSearchQueryPolicy.search(service: provider, query: query,
            type: .series, page: 1, year: 2022, language: "ja")
        #expect(lookup.result.items.map(\.id) == [detail.id])
        #expect(lookup.result.items.first?.posterPath == detail.posterPath)
        #expect(lookup.result.totalPages == (containsOriginal ? 2 : 1))
        #expect(lookup.result.totalResults == (containsOriginal ? 2 : 1))
        #expect(lookup.isExactIdentityMatch)
        #expect(lookup.query == (containsOriginal ? query : detail.title))
        #expect(await provider.recorded().map(\.query) == [query])
        #expect(await provider.exactLookups() == ["series:series-omdb-tt14986406"])
    }

    @MainActor @Test func identityRecoveryKeepsTheExactEpisodeAndTheOriginalSearchPage() async throws {
        let literal = "bleach thousand year blood wars"
        let query = literal + " S02E04"
        let sequel = MediaItem(id: "series-omdb-tt14986406", type: .series,
            title: "Bleach: Thousand-Year Blood War", year: 2022, posterPath: "/sequel-poster.jpg")
        let original = Fixtures.mediaPreview(id: "series-omdb-tt0434665", type: .series, title: "Bleach", year: 2004)
        let related = Fixtures.mediaPreview(id: "series-related", type: .series, title: "Thousand-Year Stories", year: 2022)
        let later = Fixtures.mediaPreview(id: "series-later", type: .series, title: "Behind the Battle", year: 2022)
        let duplicate = MediaPreview(id: sequel.id, type: .series, title: sequel.title, year: 2022,
            backdropPath: "/sequel-banner.jpg")
        let provider = Provider(exactItem: sequel, pages: [1: [original, related], 2: [duplicate, later]])
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        model.search(queryText: query)
        var deadline = ContinuousClock.now + .seconds(5)
        while model.isSearching && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        let spotlight = try #require(model.displayedTitleSpotlight)
        let destination = try #require(TitleSearchQueryPolicy.episodeDestination(for: spotlight, query: model.submittedQuery))
        #expect(spotlight.id == sequel.id && spotlight.posterPath == sequel.posterPath)
        #expect(destination.seasonNumber == 2 && destination.episodeNumber == 4)
        try #require(!model.isSearching && model.results.map(\.id) == [sequel.id, related.id] && model.hasMore)
        #expect(model.matchedTitleQuery == literal && model.queryDraft == query)

        let layout = SearchViewportLayout(width: 980, posterWidth: 162, spacing: 20, textSize: "large",
                                         spotlightID: spotlight.id, gridOrigin: 320)
        let owner = UUID()
        _ = model.attachSearchViewport(owner: owner, layout: layout, allowsAutomaticPaging: false)
        model.rememberSearchViewport(offset: 380, layout: layout, owner: owner, visibleID: related.id)
        model.loadMore()
        deadline = ContinuousClock.now + .seconds(5)
        while model.isLoadingMore && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.currentPage == 2 && !model.hasMore)
        #expect(model.results.map(\.id) == [sequel.id, related.id, later.id])
        #expect(model.displayedTitleSpotlight?.backdropPath == "/sequel-banner.jpg")
        #expect(model.searchViewportBookmark?.visibleID == related.id && model.searchViewportBookmark?.offset == 380)
        let requests = await provider.recorded()
        #expect(requests.map(\.page) == [1, 2])
        #expect(requests.allSatisfy { $0.query == literal && $0.type == .series && $0.year == 2022 })
        #expect(await provider.exactLookups() == ["series:series-omdb-tt14986406"])
    }

    @Test func aDifferentIMDbIdentityDoesNotSatisfyTheKnownTitle() async throws {
        let original = MediaItem(id: "series-omdb-tt0434665", type: .series,
            title: "Bleach: Thousand-Year Blood War", year: 2022)
        let provider = Provider(distractorsOnMiss: true, exactItem: original)
        #expect(!TitleSearchQueryPolicy.hasTitleMatch(in: [
            Fixtures.mediaPreview(id: original.id, type: .series, title: original.title, year: original.year)
        ], query: "Bleach TYBW"))
        let lookup = try await TitleSearchQueryPolicy.search(service: provider, query: "Bleach TYBW",
            type: nil, page: 1, year: nil, language: nil)
        #expect(lookup.result.items.isEmpty)
        #expect(lookup.query == "Bleach TYBW" && lookup.result.totalPages == 2)
        #expect(await provider.exactLookups().count == 1)
    }

    @Test func conflictingTypeYearAndLaterPagesDoNotIssueIdentityRequests() async throws {
        let provider = Provider()
        for (type, page, year) in [(MediaType.movie, 1, 2022), (.series, 1, 2004), (.series, 2, 2022)] {
            _ = try await TitleSearchQueryPolicy.search(service: provider, query: "Bleach TYBW",
                type: type, page: page, year: year, language: nil)
        }
        #expect(await provider.exactLookups().isEmpty)
    }

    @Test func identityFailureDoesNotMasqueradeAsACompleteCatalogMiss() async throws {
        let provider = Provider(detailError: .unauthorized)
        await #expect(throws: TMDBError.unauthorized) {
            try await TitleSearchQueryPolicy.search(service: provider, query: "Bleach TYBW",
                type: .series, page: 1, year: nil, language: nil)
        }
        #expect(await provider.recorded().map(\.query) == TitleSearchQueryPolicy.candidates(for: "Bleach TYBW"))
        #expect(await provider.exactLookups().count == 1)
    }

    @Test func relatedCatalogRowsStillCheckTheConfiguredIMDbProvider() async throws {
        let query = "bleach thousand year blood wars"
        let related = Fixtures.mediaPreview(id: "related-2022", type: .series, title: "Bleach: The Making Of", year: 2022)
        let catalog = Provider(queryResults: [query: [related], "Bleach Thousand-Year Blood War": [related]])
        let imdb = Provider(accepted: ["Bleach Thousand-Year Blood War"])
        let service = CompositeMetadataProvider(omdbProvider: imdb, tmdbProvider: catalog)
        let result = try await TitleSearchQueryPolicy.search(service: service, query: "bleach thousand year blood wars",
            type: .series, page: 1, year: nil, language: nil)
        #expect(result.result.items.first?.id == "series-omdb-tt14986406")
        #expect(result.result.items.contains { $0.id == related.id })
        #expect(result.result.page == 1)
    }

    @Test func unmatchedAliasesRetainTheOriginalCatalogAndPaginationQuery() async throws {
        let provider = Provider(distractorsOnMiss: true)
        let query = "Bleach TYBW"
        let result = try await TitleSearchQueryPolicy.search(service: provider, query: query,
            type: .series, page: 1, year: nil, language: nil)
        #expect(result.query == query)
        #expect(result.result.items.isEmpty)
        #expect(result.result.totalPages == 2)
    }

    @Test func emptyCatalogChecksConfiguredIMDbSourceButErrorsAreNotMisses() async throws {
        let imdb = Provider(accepted: ["Bleach Thousand-Year Blood War"]), catalog = Provider()
        let provider = CompositeMetadataProvider(omdbProvider: imdb, tmdbProvider: catalog)
        let lookup = try await TitleSearchQueryPolicy.search(service: provider, query: "bleach thousand year blood wars", type: .series, page: 1, year: 2022, language: "en")
        #expect(lookup.result.items.first?.id == "series-omdb-tt14986406")
        #expect(await imdb.recorded().allSatisfy { $0.type == .series && $0.year == 2022 && $0.language == "en" })
        let failing = Provider(fails: true)
        do {
            _ = try await TitleSearchQueryPolicy.search(service: CompositeMetadataProvider(omdbProvider: imdb, tmdbProvider: failing), query: "bleach thousand year blood wars", type: nil, page: 1, year: nil, language: nil)
            Issue.record("Provider authorization errors must not become an empty catalog or an alias retry")
        } catch { #expect(error as? TMDBError == .unauthorized) }
        #expect(await failing.recorded().count == 1)
    }

    @MainActor @Test func recoveredQueryKeepsUserTextAndPaginatesTheActualMatchedCatalog() async throws {
        let provider = Provider(accepted: ["Bleach Thousand-Year Blood War"])
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        model.selectedType = .series
        model.search(queryText: "bleach thousand year blood wars")
        let deadline = ContinuousClock.now + .seconds(5)
        while model.isSearching && ContinuousClock.now < deadline { await Task.yield(); try await Task.sleep(for: .milliseconds(5)) }
        #expect(!model.isSearching && model.results.first?.id == "series-omdb-tt14986406")
        #expect(model.queryDraft == "bleach thousand year blood wars")
        #expect(model.matchedTitleQuery == "Bleach Thousand-Year Blood War")
        model.loadMore()
        while model.isLoadingMore && ContinuousClock.now < deadline { await Task.yield(); try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.currentPage == 2 && model.results.count == 2)
        #expect(await provider.recorded().last?.query == "Bleach Thousand-Year Blood War")
        #expect(await provider.recorded().last?.page == 2)
    }
    @Test func regularSearchSkipsCaseOnlyRetryButKeepsMeaningfulVariants() {
        #expect(TitleSearchQueryPolicy.candidates(for: "Dune") == ["Dune"])
        #expect(TitleSearchQueryPolicy.candidates(for: "no-op") == ["no-op", "no op"])
        #expect(TitleSearchQueryPolicy.candidates(for: "Bleach TYBW").count == 3)
    }

    @Test func literalPluralOnTheSecondaryCatalogOutranksSingularOnThePrimary() async throws {
        let query = "The Boys"
        let singular = Fixtures.mediaPreview(id: "movie-tmdb-1", title: "The Boy")
        let literal = Fixtures.mediaPreview(id: "series-omdb-tt1190634", type: .series, title: "The Boys")
        let catalog = Provider(queryResults: [query: [singular]])
        let imdb = Provider(queryResults: [query: [literal]])
        let lookup = try await TitleSearchQueryPolicy.search(
            service: CompositeMetadataProvider(omdbProvider: imdb, tmdbProvider: catalog),
            query: query, type: nil, page: 1, year: nil, language: nil
        )
        #expect(lookup.result.items == [literal, singular])
        #expect(lookup.query == query && lookup.result.titleSearchSource == .catalog)
        #expect(await catalog.recorded().map(\.query) == [query])
        #expect(await imdb.recorded().map(\.query) == [query])
    }

    @Test func plainTitleSearchChecksTheSecondCatalogEvenWithoutAnAlternateSpelling() async throws {
        let query = "severance"
        let related = Fixtures.mediaPreview(id: "movie-tmdb-19", title: "After Severance", year: 2019)
        let exact = Fixtures.mediaPreview(id: "series-omdb-tt11280740", type: .series, title: "Severance", year: 2022)
        let catalog = Provider(queryResults: [query: [related]])
        let imdb = Provider(queryResults: [query: [exact]])
        try #require(TitleSearchQueryPolicy.candidates(for: query) == [query])
        let lookup = try await TitleSearchQueryPolicy.search(
            service: CompositeMetadataProvider(omdbProvider: imdb, tmdbProvider: catalog),
            query: query, type: nil, page: 1, year: nil, language: nil
        )
        #expect(lookup.result.items == [exact, related])
        #expect(TitleSearchQueryPolicy.exactSpotlight(in: lookup.result.items, query: query) == exact)
        #expect(lookup.query == query && lookup.result.titleSearchSource == .catalog)
        #expect(await imdb.recorded().map(\.query) == [query])
    }

    @MainActor @Test func tmdbTimeoutUsesTheSecondCatalogsPagesUntilExplicitRetry() async throws {
        let query = "severance"
        let recovered = Fixtures.mediaPreview(id: "series-omdb-tt11280740", type: .series, title: "Severance", year: 2022)
        let next = Fixtures.mediaPreview(id: "series-omdb-tt1946571", type: .series, title: "Severance: Extras", year: 2023)
        let restored = Fixtures.mediaPreview(id: "series-tmdb-104212", type: .series, title: "Severance", year: 2022)
        let primary = Provider(queryResults: [query: [restored]])
        let secondary = Provider(pages: [1: [recovered], 2: [next]])
        await primary.setTransientFailure(.timedOut)
        let provider = CachingMetadataProvider(wrapping: CompositeMetadataProvider(omdbProvider: secondary,
            tmdbProvider: primary), configuration: .init(), cache: MetadataResponseCache())
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        model.selectedType = .series
        model.search(queryText: query)
        func settle() async throws {
            let deadline = ContinuousClock.now + .seconds(4)
            while (model.isSearching || model.isLoadingMore) && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            try #require(!model.isSearching && !model.isLoadingMore)
        }
        try await settle()
        #expect(model.results == [recovered] && model.error == nil && model.titleSearchCoverageIssue != nil)
        #expect(model.titleCountIsPartial)
        model.loadMore()
        try await settle()
        #expect(model.results == [recovered, next] && model.currentPage == 2)
        #expect(await primary.recorded().map(\.page) == [1])
        #expect(await secondary.recorded().map(\.page) == [1, 2])
        #expect(model.titleCountIsPartial)

        let scrollTrigger = model.scrollToTopTrigger
        model.retry()
        try await settle()
        #expect(model.currentPage == 2 && model.scrollToTopTrigger == scrollTrigger)
        #expect(model.results == [recovered, next])
        await primary.setTransientFailure(nil)
        model.retry()
        try await settle()
        #expect(model.results == [restored] && model.currentPage == 1 && model.titleSearchCoverageIssue == nil)
        #expect(model.queryDraft == query)
        #expect(await primary.recorded().map(\.page) == [1, 1, 1])
    }

    @Test(arguments: [false, true])
    func singularRecoveryWaitsForABoundedLiteralCheck(literalExists: Bool) async throws {
        let query = "The-Boys"
        let singular = Fixtures.mediaPreview(id: "movie-tmdb-1", title: "The Boy")
        let literal = Fixtures.mediaPreview(id: "series-tmdb-2", type: .series, title: "The Boys")
        let provider = Provider(queryResults: [query: [singular], "the boy": [singular],
                                               "the boys": literalExists ? [literal] : []])
        let lookup = try await TitleSearchQueryPolicy.search(service: provider, query: query, type: nil,
                                                             page: 1, year: nil, language: nil)
        #expect(await provider.recorded().map(\.query) ==
            (literalExists ? [query, "the boys"] : [query, "the boys", "the boy"]))
        #expect(lookup.result.items == (literalExists ? [literal] : [singular]))
        #expect(lookup.query == (literalExists ? "the boys" : query))
        #expect(lookup.result.totalPages == 2)
    }

    @MainActor @Test func exploreShowsTheRecoveredLiteralWithoutReplacingUserText() async throws {
        let query = "The-Boys"
        let singular = Fixtures.mediaPreview(id: "movie-tmdb-1", title: "The Boy")
        let literal = Fixtures.mediaPreview(id: "series-tmdb-2", type: .series, title: "The Boys")
        let provider = Provider(queryResults: [query: [singular], "the boys": [singular, literal]])
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        model.search(queryText: query)
        let deadline = ContinuousClock.now + .seconds(5)
        while model.isSearching && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(!model.isSearching && model.results == [literal, singular])
        #expect(model.exactTitleSpotlight == literal)
        #expect(model.queryDraft == query && model.matchedTitleQuery == "the boys")
        #expect(await provider.recorded().map(\.query) == [query, "the boys"])
    }

    @MainActor @Test func optionalCatalogFailureKeepsResultsAndAnActualRetryReachesTheCatalog() async throws {
        let query = "The-Boys"
        let singular = Fixtures.mediaPreview(id: "movie-tmdb-1", title: "The Boy")
        let literal = Fixtures.mediaPreview(id: "series-omdb-tt1190634", type: .series, title: "The Boys")
        let primary = Provider(queryResults: [query: [singular]])
        let secondary = Provider(fails: true, queryResults: [query: [literal]])
        let provider = CachingMetadataProvider(wrapping: CompositeMetadataProvider(omdbProvider: secondary,
            tmdbProvider: primary), configuration: .init(), cache: MetadataResponseCache())
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)

        func settle() async throws {
            let deadline = ContinuousClock.now + .seconds(5)
            while model.isSearching && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
            try #require(!model.isSearching)
        }
        model.search(queryText: query)
        try await settle()
        #expect(model.results == [singular] && model.explorePhase == .results)
        #expect(model.queryDraft == query && model.matchedTitleQuery == query)
        #expect(model.hasMore && model.error == nil)
        #expect(model.titleSearchCoverageIssue == .secondaryCatalog(.network(.unauthorized)))
        let before = await secondary.recorded().count
        let originalScroll = model.scrollToTopTrigger

        model.retry()
        try await settle()
        #expect(model.results == [singular] && model.scrollToTopTrigger == originalScroll)
        let repeatCount = await secondary.recorded().count
        #expect(repeatCount > before)

        await secondary.setFailure(false)
        model.retry()
        try await settle()
        #expect(model.results == [literal, singular] && model.exactTitleSpotlight == literal)
        #expect(model.titleSearchCoverageIssue == nil)
        #expect(await secondary.recorded().count > repeatCount)
        #expect(model.queryDraft == query && model.matchedTitleQuery == query)
    }

    @Test func unavailableFallbackCannotBeReportedAsAnEmptySearch() async throws {
        let primary = Provider()
        let secondary = Provider(fails: true)
        let service = CompositeMetadataProvider(omdbProvider: secondary, tmdbProvider: primary)
        await #expect(throws: TMDBError.unauthorized) {
            try await TitleSearchQueryPolicy.search(service: service, query: "The-Boys",
                                                    type: nil, page: 1, year: nil, language: nil)
        }
        #expect(await primary.recorded().count == 1)
        #expect(await secondary.recorded().count == 1)
    }

    @Test func unavailableKnownIdentityNeverOffersTheOriginalSeriesAndStaysMarkedIncomplete() async throws {
        let provider = Provider(distractorsOnMiss: true, detailError: .unauthorized)
        let lookup = try await TitleSearchQueryPolicy.search(service: provider, query: "Bleach TYBW",
            type: .series, page: 1, year: nil, language: nil)
        #expect(!lookup.isExactIdentityMatch && lookup.result.items.isEmpty && lookup.result.totalPages == 2)
        #expect(lookup.result.titleSearchCoverageIssue == .titleRecovery(.network(.unauthorized)))
        #expect(await provider.exactLookups().count == 1)
    }

    @Test func laterAccountDenialCannotTurnIntoAPartialSuccess() async throws {
        let other = Fixtures.mediaPreview(id: "movie-tmdb-1", title: "The Boy")
        let provider = Provider(queryResults: ["The-Boys": [other]], deniedQueries: ["the boys"])
        await #expect(throws: YAWFCatalogError.accessDenied) {
            try await TitleSearchQueryPolicy.search(service: provider, query: "The-Boys",
                type: nil, page: 1, year: nil, language: nil)
        }
        #expect(await provider.recorded().map(\.query) == ["The-Boys", "the boys"])
    }

}
