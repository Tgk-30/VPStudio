import Foundation
import Testing
@testable import VPStudio

private actor FetchCounter {
    private(set) var count = 0

    func next() -> Int {
        count += 1
        return count
    }
}

private actor MetadataCacheControlledFetch {
    private(set) var starts = 0
    private(set) var cancellations = 0
    private var continuation: CheckedContinuation<Int, Error>?

    func fetch() async throws -> Int {
        starts += 1
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
            }
        } onCancel: {
            Task { await self.cancelFetch() }
        }
    }

    func succeed(_ value: Int) {
        let continuation = self.continuation
        self.continuation = nil
        continuation?.resume(returning: value)
    }

    private func cancelFetch() {
        cancellations += 1
        let continuation = self.continuation
        self.continuation = nil
        continuation?.resume(throwing: CancellationError())
    }
}

private actor CompositeCancellationProbe {
    private(set) var primaryStarts = 0
    private(set) var legacyStarts = 0
    private(set) var legacyCancellations = 0

    func beginPrimaryAndWaitForLegacy(maximumYields: Int = 1_024) async -> Bool {
        primaryStarts += 1
        for _ in 0..<maximumYields {
            if legacyStarts > 0 { return true }
            await Task.yield()
        }
        return legacyStarts > 0
    }

    func beginLegacy() {
        legacyStarts += 1
    }

    func recordLegacyCancellation() {
        legacyCancellations += 1
    }
}

private struct CancellationCoordinatedMetadataProvider: MetadataProvider {
    private struct LegacyDidNotStart: Error {}

    enum Role: Sendable {
        case primary
        case legacy
    }

    let role: Role
    let probe: CompositeCancellationProbe

    func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
        MetadataSearchResult(items: [], page: page, totalPages: 1, totalResults: 0)
    }

    func getDetail(id: String, type: MediaType) async throws -> MediaItem {
        switch role {
        case .primary:
            guard await probe.beginPrimaryAndWaitForLegacy() else {
                throw LegacyDidNotStart()
            }
            throw CancellationError()
        case .legacy:
            await probe.beginLegacy()
            return try await withTaskCancellationHandler {
                try await Task.sleep(for: .seconds(10))
                return MediaItem(id: id, type: type, title: "Legacy")
            } onCancel: {
                Task { await probe.recordLegacyCancellation() }
            }
        }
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

@Suite("Metadata Response Cache")
struct MetadataResponseCacheTests {
    @Test func servesSecondRequestFromCacheWithinTTL() async throws {
        let cache = MetadataResponseCache()
        let counter = FetchCounter()

        let first = try await cache.value(class: .detail, key: "a") { await counter.next() }
        let second = try await cache.value(class: .detail, key: "a") { await counter.next() }

        #expect(first == 1)
        #expect(second == 1)
        #expect(await counter.count == 1)
    }

    @Test func distinctKeysFetchIndependently() async throws {
        let cache = MetadataResponseCache()
        let counter = FetchCounter()

        _ = try await cache.value(class: .detail, key: "a") { await counter.next() }
        _ = try await cache.value(class: .detail, key: "b") { await counter.next() }

        #expect(await counter.count == 2)
    }

    @Test func sameKeyDifferentClassDoesNotCollide() async throws {
        let cache = MetadataResponseCache()
        let counter = FetchCounter()

        _ = try await cache.value(class: .detail, key: "a") { await counter.next() }
        _ = try await cache.value(class: .search, key: "a") { await counter.next() }

        #expect(await counter.count == 2)
    }

    @Test func expiredEntryRefetches() async throws {
        var configuration = MetadataResponseCache.Configuration.default
        configuration.detailTTL = .milliseconds(20)
        let cache = MetadataResponseCache(configuration: configuration)
        let counter = FetchCounter()

        _ = try await cache.value(class: .detail, key: "a") { await counter.next() }
        try await Task.sleep(for: .milliseconds(60))
        let refetched = try await cache.value(class: .detail, key: "a") { await counter.next() }

        #expect(refetched == 2)
        #expect(await counter.count == 2)
    }

    @Test func concurrentRequestsForSameKeyCoalesceIntoOneFetch() async throws {
        let cache = MetadataResponseCache()
        let counter = FetchCounter()

        let values = await withThrowingTaskGroup(of: Int.self) { group -> [Int] in
            for _ in 0..<8 {
                group.addTask {
                    try await cache.value(class: .detail, key: "a") {
                        try await Task.sleep(for: .milliseconds(30))
                        return await counter.next()
                    }
                }
            }
            var collected: [Int] = []
            while let value = try? await group.next() {
                collected.append(value)
            }
            return collected
        }

        #expect(values.count == 8)
        #expect(Set(values).count == 1)
        #expect(await counter.count == 1)
    }

    @Test func oneCancelledWaiterDoesNotCancelSharedFetchAndSuccessWarmsCache() async throws {
        let cache = MetadataResponseCache()
        let controlled = MetadataCacheControlledFetch()
        let first = Task {
            try await cache.value(class: .detail, key: "shared-cancel") {
                try await controlled.fetch()
            }
        }
        let second = Task {
            try await cache.value(class: .detail, key: "shared-cancel") {
                try await controlled.fetch()
            }
        }

        let deadline = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < deadline {
            if await cache.inFlightWaiterCount(class: .detail, key: "shared-cancel") == 2,
               await controlled.starts == 1 {
                break
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        first.cancel()
        await #expect(throws: CancellationError.self) { _ = try await first.value }
        #expect(await controlled.cancellations == 0)

        await controlled.succeed(42)
        let secondValue = try await second.value
        #expect(secondValue == 42)
        let cached = try await cache.value(class: .detail, key: "shared-cancel") { 99 }
        #expect(cached == 42)
        #expect(await controlled.starts == 1)
    }

    @Test func finalCancelledWaiterCancelsMetadataFetch() async throws {
        let cache = MetadataResponseCache()
        let controlled = MetadataCacheControlledFetch()
        let request = Task {
            try await cache.value(class: .detail, key: "last-cancel") {
                try await controlled.fetch()
            }
        }

        let startDeadline = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < startDeadline {
            if await cache.inFlightWaiterCount(class: .detail, key: "last-cancel") == 1,
               await controlled.starts == 1 {
                break
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        request.cancel()
        await #expect(throws: CancellationError.self) { _ = try await request.value }

        let cancellationDeadline = ContinuousClock.now + .seconds(2)
        while await controlled.cancellations < 1, ContinuousClock.now < cancellationDeadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await controlled.cancellations == 1)
    }

    @Test func errorsAreNotCached() async throws {
        struct FetchFailure: Error {}
        let cache = MetadataResponseCache()
        let counter = FetchCounter()

        await #expect(throws: FetchFailure.self) {
            _ = try await cache.value(class: .detail, key: "a") { () -> Int in
                _ = await counter.next()
                throw FetchFailure()
            }
        }
        let recovered = try await cache.value(class: .detail, key: "a") { await counter.next() }

        #expect(recovered == 2)
        #expect(await counter.count == 2)
    }

    @Test func evictsLeastRecentlyUsedBeyondMaxEntries() async throws {
        var configuration = MetadataResponseCache.Configuration.default
        configuration.maxEntries = 8
        let cache = MetadataResponseCache(configuration: configuration)
        let counter = FetchCounter()

        for index in 0..<16 {
            _ = try await cache.value(class: .detail, key: "key-\(index)") { await counter.next() }
        }

        #expect(await cache.entryCount <= 8)

        // The newest entry must have survived eviction.
        let newest = try await cache.value(class: .detail, key: "key-15") { await counter.next() }
        #expect(newest == 16)
    }

    @Test func removeAllFlushesEverything() async throws {
        let cache = MetadataResponseCache()
        let counter = FetchCounter()

        _ = try await cache.value(class: .detail, key: "a") { await counter.next() }
        await cache.removeAll()
        #expect(await cache.entryCount == 0)

        let refetched = try await cache.value(class: .detail, key: "a") { await counter.next() }
        #expect(refetched == 2)
    }

    @Test func removeAllPreventsOlderInFlightFetchFromRewarmingCache() async throws {
        let cache = MetadataResponseCache()
        let controlled = MetadataCacheControlledFetch()
        let request = Task {
            try await cache.value(class: .detail, key: "flush-race") {
                try await controlled.fetch()
            }
        }

        let deadline = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < deadline {
            if await cache.inFlightWaiterCount(class: .detail, key: "flush-race") == 1,
               await controlled.starts == 1 {
                break
            }
            try await Task.sleep(for: .milliseconds(5))
        }

        await cache.removeAll()
        await controlled.succeed(42)
        #expect(try await request.value == 42)
        #expect(await cache.entryCount == 0)

        let refetched = try await cache.value(class: .detail, key: "flush-race") { 99 }
        #expect(refetched == 99)
    }

    @Test func cancelledCallerCannotReceivePrewarmedCachedValue() async throws {
        let cache = MetadataResponseCache()
        _ = try await cache.value(class: .detail, key: "cached") { 1 }

        let request = Task {
            try await cache.value(class: .detail, key: "cached") { 2 }
        }
        request.cancel()

        await #expect(throws: CancellationError.self) {
            _ = try await request.value
        }
    }
}

private struct CountingCacheStubProvider: MetadataProvider {
    let counter: FetchCounter
    var cancelsDetail = false

    var supportsPersonCreditSearch: Bool { false }

    private func stubItem() async -> MediaItem {
        _ = await counter.next()
        return MediaItem(id: "tt0000001", type: .movie, title: "Stub")
    }

    private func stubResult() async -> MetadataSearchResult {
        _ = await counter.next()
        return MetadataSearchResult(items: [], page: 1, totalPages: 1, totalResults: 0)
    }

    func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
        await stubResult()
    }

    func search(query: String, type: MediaType?, page: Int, year: Int?, language: String?) async throws -> MetadataSearchResult {
        await stubResult()
    }

    func getDetail(id: String, type: MediaType) async throws -> MediaItem {
        if cancelsDetail {
            _ = await counter.next()
            throw CancellationError()
        }
        return await stubItem()
    }

    func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult {
        await stubResult()
    }

    func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult {
        await stubResult()
    }

    func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult {
        await stubResult()
    }

    func searchPersonCredits(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
        await stubResult()
    }

    func getGenres(type: MediaType) async throws -> [Genre] {
        _ = await counter.next()
        return []
    }

    func getSeasons(tmdbId: Int) async throws -> [Season] {
        _ = await counter.next()
        return []
    }

    func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] {
        _ = await counter.next()
        return []
    }

    func getSeasons(id: String, type: MediaType) async throws -> [Season] {
        _ = await counter.next()
        return []
    }

    func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] {
        _ = await counter.next()
        return []
    }

    func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds {
        _ = await counter.next()
        return ExternalIds(imdbId: nil, tvdbId: nil)
    }
}

private struct MarkerDetailProvider: DetailMetadataProviding {
    // Detail rail is not under test here; an explicit empty keeps the protocol's
    // no-silent-default rule intact.
    func getRecommendations(tmdbId: Int, type: MediaType, page: Int) async throws -> MetadataSearchResult {
        MetadataSearchResult(items: [], page: page, totalPages: 1, totalResults: 0)
    }

    let counter: FetchCounter
    let title: String

    func getDetail(id: String, type: MediaType) async throws -> MediaItem {
        _ = await counter.next()
        return MediaItem(id: id, type: type, title: title)
    }

    func getSeasons(id: String, type: MediaType) async throws -> [Season] { [] }
    func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] { [] }
}

@Suite("Caching Metadata Provider")
struct CachingMetadataProviderTests {
    private func makeProvider(
        counter: FetchCounter,
        omdbKey: String = "key-a"
    ) -> CachingMetadataProvider {
        CachingMetadataProvider(
            wrapping: CountingCacheStubProvider(counter: counter),
            configuration: MetadataProviderConfiguration(omdbApiKey: omdbKey),
            cache: MetadataResponseCache()
        )
    }

    @Test func repeatedDetailLookupHitsUpstreamOnce() async throws {
        let counter = FetchCounter()
        let sharedCache = MetadataResponseCache()
        let provider = CachingMetadataProvider(
            wrapping: CountingCacheStubProvider(counter: counter),
            configuration: MetadataProviderConfiguration(omdbApiKey: "key-a"),
            cache: sharedCache
        )

        _ = try await provider.getDetail(id: "tt0000001", type: .movie)
        _ = try await provider.getDetail(id: "tt0000001", type: .movie)

        #expect(await counter.count == 1)
    }

    @Test func differentArgumentsFetchSeparately() async throws {
        let counter = FetchCounter()
        let cache = MetadataResponseCache()
        let provider = CachingMetadataProvider(
            wrapping: CountingCacheStubProvider(counter: counter),
            configuration: MetadataProviderConfiguration(omdbApiKey: "key-a"),
            cache: cache
        )

        _ = try await provider.getDetail(id: "tt0000001", type: .movie)
        _ = try await provider.getDetail(id: "tt0000002", type: .movie)
        _ = try await provider.getDetail(id: "tt0000001", type: .series)

        #expect(await counter.count == 3)
    }

    @Test func differentConfigurationsDoNotShareEntries() async throws {
        let counter = FetchCounter()
        let sharedCache = MetadataResponseCache()
        let first = CachingMetadataProvider(
            wrapping: CountingCacheStubProvider(counter: counter),
            configuration: MetadataProviderConfiguration(omdbApiKey: "key-a"),
            cache: sharedCache
        )
        let second = CachingMetadataProvider(
            wrapping: CountingCacheStubProvider(counter: counter),
            configuration: MetadataProviderConfiguration(omdbApiKey: "key-b"),
            cache: sharedCache
        )

        _ = try await first.getDetail(id: "tt0000001", type: .movie)
        _ = try await second.getDetail(id: "tt0000001", type: .movie)

        #expect(await counter.count == 2)
    }

    @Test func nestedLegacyTMDbCacheCannotSubstituteForPrimaryDetailResult() async throws {
        let counter = FetchCounter()
        let sharedCache = MetadataResponseCache()
        let configuration = MetadataProviderConfiguration(omdbApiKey: "omdb", tmdbApiKey: "tmdb")
        let legacy = CachingMetadataProvider(
            wrapping: CountingCacheStubProvider(counter: counter),
            configuration: configuration,
            namespace: .legacyTMDb,
            cache: sharedCache
        )
        let primary = CachingDetailMetadataProvider(
            wrapping: MarkerDetailProvider(counter: counter, title: "OMDb authoritative"),
            configuration: configuration,
            cache: sharedCache
        )

        _ = try await legacy.getDetail(id: "tt0000001", type: .movie)
        let result = try await primary.getDetail(id: "tt0000001", type: .movie)

        #expect(result.title == "OMDb authoritative")
        #expect(await counter.count == 2)
    }

    @Test func compositePropagatesOMDbCancellationAfterStartingOptionalLegacyArtwork() async {
        let probe = CompositeCancellationProbe()
        let provider = CompositeMetadataProvider(
            omdbProvider: CancellationCoordinatedMetadataProvider(role: .primary, probe: probe),
            tmdbProvider: CancellationCoordinatedMetadataProvider(role: .legacy, probe: probe)
        )

        await #expect(throws: CancellationError.self) {
            _ = try await provider.getDetail(id: "tt0000001", type: .movie)
        }
        #expect(await probe.primaryStarts == 1)
        #expect(await probe.legacyStarts == 1)

        for _ in 0..<128 {
            if await probe.legacyCancellations > 0 { break }
            await Task.yield()
        }
        #expect(await probe.legacyCancellations == 1)
    }

    @Test func trendingAndCategoryAndDiscoverAreCached() async throws {
        let counter = FetchCounter()
        let provider = makeProvider(counter: counter)

        _ = try await provider.getTrending(type: .movie, timeWindow: .week, page: 1)
        _ = try await provider.getTrending(type: .movie, timeWindow: .week, page: 1)
        _ = try await provider.discover(type: .movie, filters: DiscoverFilters(page: 1))
        _ = try await provider.discover(type: .movie, filters: DiscoverFilters(page: 1))
        _ = try await provider.discover(type: .movie, filters: DiscoverFilters(page: 2))

        #expect(await counter.count == 3)
    }
}
