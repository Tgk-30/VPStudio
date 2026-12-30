import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@MainActor
@Suite("Requested episode status in Search")
struct SearchEpisodeStatusTests {
    private static let series = MediaPreview(id: "series-omdb-tt14986406", type: .series,
        title: "Bleach: Thousand-Year Blood War", year: 2022)
    private static let query = "Bleach thousand year blood wars season 2 episode 4"
    private static let unnamed = Episode(id: "s02e04", mediaId: series.id, seasonNumber: 2, episodeNumber: 4,
        title: "Episode 4")

    #if os(visionOS)
    @Test func episodeWithoutArtworkLooksDifferentFromAnUnconfirmedOrUnavailableEpisode() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let provider = StubMetadataProvider()
        let search = SearchViewModel(metadataService: provider)
        let offline = SearchViewModel()
        let target = try #require(SearchExactEpisodeTarget(item: Self.series, committedQuery: Self.query))
        await provider.setEpisodesResult([Self.unnamed])
        #if VPSTUDIO_EPISODE_STATUS_BASELINE
        let found = await search.loadExactEpisodeMetadata(target, database: db, isCurrent: { true })
        await provider.setEpisodesResult([])
        let unconfirmed = await search.loadExactEpisodeMetadata(target, database: db, isCurrent: { true })
        let unavailable = await offline.loadExactEpisodeMetadata(target, database: db, isCurrent: { true })
        #else
        let found = await search.loadExactEpisode(target, database: db, isCurrent: { true })
        await provider.setEpisodesResult([])
        let unconfirmed = await search.loadExactEpisode(target, database: db, isCurrent: { true })
        let unavailable = await offline.loadExactEpisode(target, database: db, isCurrent: { true })
        #expect(found?.status == .found && found?.metadata?.hasDisplayFields == false)
        #expect(unconfirmed == .unconfirmed && unavailable == .unavailable)
        #endif
        let profiles: [(String, CGFloat, DynamicTypeSize)] = [
            ("standard", 615, .large), ("narrow", 400, .large), ("largest", 410, .accessibility5),
        ]
        let output = ProcessInfo.processInfo.environment["VPSTUDIO_EPISODE_STATUS_RENDER"]
        for (profile, width, type) in profiles {
            var renders: [Data] = []
            var heights: [CGFloat] = []
            for (name, result) in [("requested", nil), ("found", found),
                                   ("unconfirmed", unconfirmed), ("unavailable", unavailable)] {
                var row = SearchEpisodeMatchRow(item: Self.series, episodeLabel: "S02E04",
                    onOpen: { Issue.record("Rendering must not open the episode guide") })
                #if VPSTUDIO_EPISODE_STATUS_BASELINE
                row.episodeName = result?.title
                #else
                row.episodeName = result?.metadata?.title
                row.status = result?.status ?? .requested
                #endif
                let renderer = ImageRenderer(content: row.frame(width: width).padding(12)
                    .background(VPColor.abyss).environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, type))
                renderer.scale = 2
                let image = try #require(renderer.uiImage)
                #expect(image.size.width == width + 24)
                let png = try #require(image.pngData())
                renders.append(png)
                heights.append(image.size.height)
                if let output {
                    try png.write(to: URL(fileURLWithPath: output).appending(path: "\(profile)-\(name).png"))
                }
            }
            #expect(Set(renders).count == 4, "Each episode-status state must look distinct at \(profile)")
            if !type.isAccessibilitySize { #expect(Set(heights).count == 1) }
        }
        #expect(try await db.fetchWatchHistory().isEmpty)
    }
    #endif

    #if !VPSTUDIO_EPISODE_STATUS_BASELINE
    @Test func onlyAnUnambiguousMatchOrAProvedLocalEpisodeConfirmsTheCoordinate() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let provider = StubMetadataProvider()
        let search = SearchViewModel(metadataService: provider)
        let target = try #require(SearchExactEpisodeTarget(item: Self.series, committedQuery: Self.query))
        let originalSeries = Episode(id: "original-series", mediaId: "series-omdb-tt0434665",
            seasonNumber: 2, episodeNumber: 4, title: "The wrong Bleach")
        let contradictory = Episode(id: "s03e04", mediaId: Self.series.id, seasonNumber: 2, episodeNumber: 4)
        let competing = Episode(id: "competing-s02e04", mediaId: Self.series.id, seasonNumber: 2, episodeNumber: 4)
        for rows in [[originalSeries, contradictory], [Self.unnamed, competing]] {
            await provider.setEpisodesResult(rows)
            let lookup = await search.loadExactEpisode(target, database: db, isCurrent: { true })
            #expect(lookup == .unconfirmed)
        }
        try await db.saveEpisodes([Self.unnamed])
        let local = await SearchViewModel().loadExactEpisode(target, database: db, isCurrent: { true })
        #expect(local?.status == .found && local?.metadata?.hasDisplayFields == false)
    }

    @Test func aHeldExactEpisodeCatalogDoesNotMakeTheViewerWaitForItsReply() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let provider = HeldEpisodeCatalog(title: Self.series, target: Self.unnamed)
        let search = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        search.search(queryText: Self.query)
        for _ in 0..<200 where search.isSearching { try await Task.sleep(for: .milliseconds(10)) }
        #expect(search.results.contains(where: { $0.id == Self.series.id }))
        let target = try #require(SearchExactEpisodeTarget(item: Self.series, committedQuery: Self.query))
        let rows = search.results
        let generation = search.searchGeneration
        let revision = search.resultsRevision
        let searchCalls = await provider.searchCount()
        let stream = AsyncStream<SearchExactEpisodeRead?>.makeStream()
        #if VPSTUDIO_EPISODE_CHECK_BASELINE
        let original = Task {
            stream.continuation.yield(await search.loadExactEpisode(target, database: db, isCurrent: { true }))
            stream.continuation.finish()
        }
        #else
        let check = SearchEpisodeCheck<String>()
        let originalRequest = try #require(check.request(for: "same delivered result"))
        let original = Task {
            await check.load(originalRequest, ownsRequest: { true }) { owns in
                await search.loadExactEpisode(target, database: db, budget: .milliseconds(400), isCurrent: owns)
            }
            stream.continuation.yield(check.value(for: originalRequest.scope))
            stream.continuation.finish()
        }
        #endif
        let started = await optionalCatalogLookup(budget: .seconds(1)) {
            var events = provider.requested.stream.makeAsyncIterator()
            return await events.next()
        }
        #expect(started == 1)
        let reply = await optionalCatalogLookup(budget: .seconds(2)) {
            var events = stream.stream.makeAsyncIterator()
            return await events.next() ?? nil
        }
        #expect(reply == .unavailable)
        #if !VPSTUDIO_EPISODE_CHECK_BASELINE
        #expect(check.recovery(for: originalRequest.scope) == .unavailable)
        check.retryCheck(in: originalRequest.scope)
        let retry = try #require(check.request(for: originalRequest.scope))
        check.retryCheck(in: originalRequest.scope)
        #expect(check.request(for: originalRequest.scope) == retry && retry.retryID != nil)
        #expect(check.recovery(for: originalRequest.scope) == .checking)
        await check.load(retry, ownsRequest: { true }) { owns in
            await search.loadExactEpisode(target, database: db, isCurrent: owns)
        }
        #expect(check.value(for: originalRequest.scope)?.metadata?.title == "Verified sequel episode")
        #expect(check.recovery(for: originalRequest.scope) == nil)
        #expect(await provider.episodeCount() == 2)
        #endif
        await provider.releaseOldReply()
        await original.value
        #if !VPSTUDIO_EPISODE_CHECK_BASELINE
        #expect(check.value(for: originalRequest.scope)?.metadata?.title == "Verified sequel episode")
        #endif
        #expect(search.results == rows && search.searchGeneration == generation && search.resultsRevision == revision)
        #expect(await provider.searchCount() == searchCalls)
        #expect(try await db.fetchWatchHistory().isEmpty)
    }

    #if !VPSTUDIO_EPISODE_CHECK_BASELINE
    @Test func anOldRetryCannotReplaceANewerExactEpisodeOrRetryAConfirmedMiss() async throws {
        let check = SearchEpisodeCheck<String>()
        let first = try #require(check.request(for: "S02E04"))
        await check.load(first, ownsRequest: { true }) { _ in .unavailable }
        check.retryCheck(in: first.scope)
        let retry = try #require(check.request(for: first.scope))
        let begin = AsyncStream<Bool>.makeStream()
        let held = AsyncStream<Bool>.makeStream()
        var ownsOldResult = true
        let stale = Task {
            await check.load(retry, ownsRequest: { ownsOldResult }) { _ in
                begin.continuation.yield(true)
                var wait = held.stream.makeAsyncIterator()
                _ = await wait.next()
                return .found(SearchExactEpisodeMetadata(episode: Self.unnamed))
            }
        }
        var waitStart = begin.stream.makeAsyncIterator()
        #expect(await waitStart.next() == true)
        ownsOldResult = false
        check.retireRetry(for: first.scope)
        let second = try #require(check.request(for: "S02E05"))
        await check.load(second, ownsRequest: { true }) { _ in .unconfirmed }
        held.continuation.finish()
        await stale.value
        begin.continuation.finish()
        #expect(check.value(for: first.scope) == nil)
        #expect(check.value(for: second.scope) == .unconfirmed && check.recovery(for: second.scope) == nil)
        check.retryCheck(in: second.scope)
        #expect(check.request(for: second.scope) == second)
    }

    #if os(visionOS)
    @Test func retryEpisodeCheckAndBrowseEpisodesRemainSeparateAtAllTextSizes() throws {
        var guideActions = 0
        var retries = 0
        let profiles: [(String, CGFloat, DynamicTypeSize)] = [
            ("standard", 615, .large), ("narrow", 400, .large), ("largest", 410, .accessibility5)
        ]
        for (name, width, textSize) in profiles {
            let banner = SearchEpisodeMatchRow(item: Self.series, episodeLabel: "S02E04", status: .unavailable) { guideActions += 1 }
            for status: SearchEpisodeCheckRetryStatus in [.unavailable, .checking] {
                let surface = VStack(alignment: .leading, spacing: VPSpace.normal) {
                    banner
                    SearchEpisodeCheckRetry(status: status) { retries += 1 }
                }
                .frame(width: width).padding(12).background(VPColor.abyss)
                .environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, textSize)
                let renderer = ImageRenderer(content: surface)
                renderer.scale = 2
                let frame = try #require(renderer.uiImage)
                #expect(frame.size.width == width + 24 && frame.size.height > 150)
                if let directory = ProcessInfo.processInfo.environment["VPSTUDIO_EPISODE_CHECK_RENDER"] {
                    let kind = status == .checking ? "checking" : "retry"
                    try #require(frame.pngData()).write(to: URL(fileURLWithPath: directory).appending(path: "\(name)-\(kind).png"))
                }
            }
        }
        #expect(guideActions == 0 && retries == 0)
    }
    #endif
    #endif

    private actor HeldEpisodeCatalog: MetadataProvider {
        nonisolated let requested = AsyncStream<Int>.makeStream()
        private var providerCalls = 0
        private var metadataCalls = 0
        private var pending: CheckedContinuation<Void, Never>?
        private var oldReplyReleased = false
        let title: MediaPreview
        let target: Episode

        init(title: MediaPreview, target: Episode) {
            self.title = title
            self.target = target
        }
        func searchCount() -> Int { providerCalls }
        func episodeCount() -> Int { metadataCalls }
        func releaseOldReply() {
            oldReplyReleased = true
            pending?.resume()
            pending = nil
            requested.continuation.finish()
        }
        func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
            providerCalls += 1
            return .init(items: [title], page: page, totalPages: 1, totalResults: 1)
        }
        func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] {
            guard id == title.id, type == .series, season == target.seasonNumber else { return [] }
            metadataCalls += 1
            let call = metadataCalls
            if call == 1 && !oldReplyReleased {
                await withCheckedContinuation {
                    pending = $0
                    requested.continuation.yield(call)
                }
            }
            var row = target
            row.title = call == 1 ? "Late reply from the first request" : "Verified sequel episode"
            return [row]
        }
        func getDetail(id: String, type: MediaType) async throws -> MediaItem { throw URLError(.resourceUnavailable) }
        func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult {
            .init(items: [], page: page, totalPages: 1, totalResults: 0)
        }
        func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult {
            .init(items: [], page: page, totalPages: 1, totalResults: 0)
        }
        func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult {
            .init(items: [], page: filters.page, totalPages: 1, totalResults: 0)
        }
        func getGenres(type: MediaType) async throws -> [Genre] { [] }
        func getSeasons(tmdbId: Int) async throws -> [Season] { [] }
        func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] { [] }
        func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds { .init(imdbId: nil, tvdbId: nil) }
    }
    #endif
}
