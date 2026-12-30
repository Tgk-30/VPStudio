import Foundation
import Testing
@testable import VPStudio

@Suite(.serialized)
struct DiscoverViewModelTests {
    private actor DiscoverMetadataStub: MetadataProvider {
        var trendingMovieItems: [MediaPreview] = []
        var trendingShowItems: [MediaPreview] = []
        var popularItems: [MediaPreview] = []
        var topRatedItems: [MediaPreview] = []
        var nowPlayingItems: [MediaPreview] = []

        func setTrendingMovieItems(_ items: [MediaPreview]) { trendingMovieItems = items }
        func setTrendingShowItems(_ items: [MediaPreview]) { trendingShowItems = items }
        func setPopularItems(_ items: [MediaPreview]) { popularItems = items }
        func setTopRatedItems(_ items: [MediaPreview]) { topRatedItems = items }
        func setNowPlayingItems(_ items: [MediaPreview]) { nowPlayingItems = items }

        func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult { throw UnusedStubCall.record() }
        func getDetail(id: String, type: MediaType) async throws -> MediaItem { throw UnusedStubCall.record() }

        func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult {
            let items = type == .movie ? trendingMovieItems : trendingShowItems
            return MetadataSearchResult(items: items, page: page, totalPages: 1, totalResults: items.count)
        }

        func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult {
            let items: [MediaPreview]
            switch category {
            case .popular: items = popularItems
            case .topRated: items = topRatedItems
            case .nowPlaying: items = nowPlayingItems
            default: items = []
            }
            return MetadataSearchResult(items: items, page: page, totalPages: 1, totalResults: items.count)
        }

        func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult { throw UnusedStubCall.record() }
        func getGenres(type: MediaType) async throws -> [Genre] { [] }
        func getSeasons(tmdbId: Int) async throws -> [Season] { [] }
        func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] { [] }
        func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds { ExternalIds(imdbId: nil, tvdbId: nil) }
    }

    private actor KeyedDiscoverMetadataStub: MetadataProvider {
        let marker: String

        init(marker: String) {
            self.marker = marker
        }

        func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult { throw UnusedStubCall.record() }
        func getDetail(id: String, type: MediaType) async throws -> MediaItem { throw UnusedStubCall.record() }

        func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult {
            let id = type == .movie ? "tm-\(marker)" : "ts-\(marker)"
            let preview = MediaPreview(
                id: id,
                type: type,
                title: "Sample",
                year: 2024,
                posterPath: nil,
                backdropPath: type == .movie ? "/\(id)-backdrop.jpg" : nil,
                imdbRating: nil,
                tmdbId: 1
            )
            return MetadataSearchResult(items: [preview], page: page, totalPages: 1, totalResults: 1)
        }

        func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult {
            let id: String
            switch category {
            case .popular: id = "popular-\(marker)"
            case .topRated: id = "top-\(marker)"
            case .nowPlaying: id = "now-\(marker)"
            default: id = "other-\(marker)"
            }
            return MetadataSearchResult(items: [Fixtures.mediaPreview(id: id, type: type)], page: page, totalPages: 1, totalResults: 1)
        }

        func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult { throw UnusedStubCall.record() }
        func getGenres(type: MediaType) async throws -> [Genre] { [] }
        func getSeasons(tmdbId: Int) async throws -> [Season] { [] }
        func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] { [] }
        func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds { ExternalIds(imdbId: nil, tvdbId: nil) }
    }

    private actor FailingDiscoverMetadataStub: MetadataProvider {
        func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult { throw NetworkError.transport("provider failed") }
        func getDetail(id: String, type: MediaType) async throws -> MediaItem { throw NetworkError.transport("provider failed") }
        func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult { throw NetworkError.transport("provider failed") }
        func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult { throw NetworkError.transport("provider failed") }
        func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult { throw NetworkError.transport("provider failed") }
        func getGenres(type: MediaType) async throws -> [Genre] { throw NetworkError.transport("provider failed") }
        func getSeasons(tmdbId: Int) async throws -> [Season] { throw NetworkError.transport("provider failed") }
        func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] { throw NetworkError.transport("provider failed") }
        func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds { throw NetworkError.transport("provider failed") }
    }

    private actor PrioritizedDiscoverMetadataStub: MetadataProvider {
        private var events: [String] = []
        private let heroFails: Bool

        init(heroFails: Bool = false) {
            self.heroFails = heroFails
        }

        func eventLog() -> [String] { events }

        func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult { throw UnusedStubCall.record() }
        func getDetail(id: String, type: MediaType) async throws -> MediaItem { throw UnusedStubCall.record() }

        func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult {
            if type == .movie {
                events.append("hero:start")
                try? await Task.sleep(for: .milliseconds(50))
                events.append("hero:complete")
                if heroFails {
                    throw NetworkError.transport("hero failed")
                }
            } else {
                events.append("secondary:trending-shows")
            }
            let preview = Fixtures.mediaPreview(id: type == .movie ? "hero" : "shows", type: type)
            return MetadataSearchResult(items: [preview], page: page, totalPages: 1, totalResults: 1)
        }

        func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult {
            events.append("secondary:\(category.rawValue)")
            return MetadataSearchResult(
                items: [Fixtures.mediaPreview(id: category.rawValue, type: type)],
                page: page,
                totalPages: 1,
                totalResults: 1
            )
        }

        func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult { throw UnusedStubCall.record() }
        func getGenres(type: MediaType) async throws -> [Genre] { [] }
        func getSeasons(tmdbId: Int) async throws -> [Season] { [] }
        func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] { [] }
        func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds { ExternalIds(imdbId: nil, tvdbId: nil) }
    }

    private actor RowConcurrencyDiscoverMetadataStub: MetadataProvider {
        private var activeRequests = 0
        private var observedMaximum = 0

        func maximumConcurrentRequests() -> Int { observedMaximum }

        func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult { throw UnusedStubCall.record() }
        func getDetail(id: String, type: MediaType) async throws -> MediaItem { throw UnusedStubCall.record() }

        func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult {
            try await delayedResult(id: type == .movie ? "hero" : "shows", type: type, page: page)
        }

        func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult {
            try await delayedResult(id: category.rawValue, type: type, page: page)
        }

        func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult { throw UnusedStubCall.record() }
        func getGenres(type: MediaType) async throws -> [Genre] { [] }
        func getSeasons(tmdbId: Int) async throws -> [Season] { [] }
        func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] { [] }
        func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds { ExternalIds(imdbId: nil, tvdbId: nil) }

        private func delayedResult(id: String, type: MediaType, page: Int) async throws -> MetadataSearchResult {
            activeRequests += 1
            observedMaximum = max(observedMaximum, activeRequests)
            defer { activeRequests -= 1 }
            try await Task.sleep(for: .milliseconds(40))
            return MetadataSearchResult(
                items: [Fixtures.mediaPreview(id: id, type: type)],
                page: page,
                totalPages: 1,
                totalResults: 1
            )
        }
    }

    private actor CancellationAwareDiscoverMetadataStub: MetadataProvider {
        private var startedRequests = 0
        private var cancelledRequests = 0

        func counts() -> (started: Int, cancelled: Int) {
            (startedRequests, cancelledRequests)
        }

        func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult { throw UnusedStubCall.record() }
        func getDetail(id: String, type: MediaType) async throws -> MediaItem { throw UnusedStubCall.record() }

        func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult {
            try await cancellableResult(id: type == .movie ? "hero" : "shows", type: type, page: page)
        }

        func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult {
            try await cancellableResult(id: category.rawValue, type: type, page: page)
        }

        func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult { throw UnusedStubCall.record() }
        func getGenres(type: MediaType) async throws -> [Genre] { [] }
        func getSeasons(tmdbId: Int) async throws -> [Season] { [] }
        func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] { [] }
        func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds { ExternalIds(imdbId: nil, tvdbId: nil) }

        private func cancellableResult(id: String, type: MediaType, page: Int) async throws -> MetadataSearchResult {
            startedRequests += 1
            do {
                try await Task.sleep(for: .seconds(30))
            } catch {
                cancelledRequests += 1
                throw error
            }
            return MetadataSearchResult(
                items: [Fixtures.mediaPreview(id: id, type: type)],
                page: page,
                totalPages: 1,
                totalResults: 1
            )
        }
    }

    @Test(arguments: ExhaustiveMode.choose(fast: Array(0..<10), full: Array(0..<20)))
    @MainActor
    func loadPopulatesAllBuckets(index: Int) async {
        let stub = DiscoverMetadataStub()
        await stub.setTrendingMovieItems([Self.makePreview(id: "tm-\(index)", type: .movie, backdropPath: "/tm-\(index).jpg")])
        await stub.setTrendingShowItems([Fixtures.mediaPreview(id: "ts-\(index)", type: .series)])
        await stub.setPopularItems([Fixtures.mediaPreview(id: "popular-\(index)", type: .movie)])
        await stub.setTopRatedItems([Fixtures.mediaPreview(id: "top-\(index)", type: .movie)])
        await stub.setNowPlayingItems([Fixtures.mediaPreview(id: "now-\(index)", type: .movie)])

        let viewModel = DiscoverViewModel(metadataService: stub)
        await viewModel.load(apiKey: "unused")

        #expect(viewModel.trendingMovies.count == 1)
        #expect(viewModel.trendingShows.count == 1)
        #expect(viewModel.popularMovies.count == 1)
        #expect(viewModel.topRatedMovies.count == 1)
        #expect(viewModel.nowPlayingMovies.count == 1)
        #expect(viewModel.featuredBackdrops.first?.id == "tm-\(index)")
        #expect(viewModel.isLoading == false)
    }

    @Test
    @MainActor
    func coldLoadStartsSecondaryCatalogRowsBeforeSlowHeroCompletes() async throws {
        let stub = PrioritizedDiscoverMetadataStub()
        let viewModel = DiscoverViewModel(metadataService: stub)

        await viewModel.load(apiKey: "unused")

        let events = await stub.eventLog()
        let heroCompletion = try #require(events.firstIndex(of: "hero:complete"))
        let firstSecondary = try #require(events.firstIndex(where: { $0.hasPrefix("secondary:") }))
        #expect(firstSecondary < heroCompletion)
        #expect(viewModel.trendingMovies.first?.id == "hero")
        #expect(viewModel.isLoading == false)
    }

    @Test
    @MainActor
    func failedHeroKeepsFallbackWithoutGatingSuccessfulSecondaryRows() async {
        let stub = PrioritizedDiscoverMetadataStub(heroFails: true)
        let viewModel = DiscoverViewModel(metadataService: stub)

        await viewModel.load(apiKey: "unused")

        #expect(viewModel.trendingMovies == BundledDiscoverSnapshot.current.trendingMovies)
        #expect(viewModel.trendingShows.map(\.id) == ["shows"])
        #expect(viewModel.popularMovies.map(\.id) == [MediaCategory.popular.rawValue])
        #expect(viewModel.topRatedMovies.map(\.id) == [MediaCategory.topRated.rawValue])
        #expect(viewModel.nowPlayingMovies.map(\.id) == [MediaCategory.nowPlaying.rawValue])
        #expect(viewModel.error == nil)
        #expect(viewModel.isLoading == false)
    }

    @Test
    @MainActor
    func remoteRowLoadingIsBoundedWhileStillConcurrent() async {
        let stub = RowConcurrencyDiscoverMetadataStub()
        let viewModel = DiscoverViewModel(metadataService: stub)

        await viewModel.load(apiKey: "unused")

        #expect(await stub.maximumConcurrentRequests() == DiscoverViewModel.maximumConcurrentRemoteRows)
        #expect(viewModel.isLoading == false)
    }

    @Test
    @MainActor
    func cancellingLoadCancelsInFlightRowsAndDoesNotPublishLateResults() async throws {
        let stub = CancellationAwareDiscoverMetadataStub()
        let viewModel = DiscoverViewModel(metadataService: stub)
        let snapshot = BundledDiscoverSnapshot.current

        let task = Task { @MainActor in
            await viewModel.load(apiKey: "unused")
        }

        let deadline = ContinuousClock.now + .seconds(3)
        while await stub.counts().started < DiscoverViewModel.maximumConcurrentRemoteRows,
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await stub.counts().started == DiscoverViewModel.maximumConcurrentRemoteRows)

        task.cancel()
        await task.value

        #expect(await stub.counts().cancelled == DiscoverViewModel.maximumConcurrentRemoteRows)
        #expect(viewModel.trendingMovies == snapshot.trendingMovies)
        #expect(viewModel.trendingShows == snapshot.trendingShows)
        #expect(viewModel.popularMovies == snapshot.popularMovies)
        #expect(viewModel.isLoading == false)
    }

    @Test
    @MainActor
    func liveRowPublicationPreservesProviderOrdering() async {
        let stub = DiscoverMetadataStub()
        await stub.setTrendingMovieItems([
            Self.makePreview(id: "first", type: .movie, backdropPath: "/first.jpg"),
            Self.makePreview(id: "second", type: .movie, backdropPath: "/second.jpg"),
            Self.makePreview(id: "third", type: .movie, backdropPath: "/third.jpg"),
        ])

        let viewModel = DiscoverViewModel(metadataService: stub)
        await viewModel.load(apiKey: "unused")

        #expect(viewModel.trendingMovies.map(\.id) == ["first", "second", "third"])
        #expect(viewModel.featuredBackdrops.map(\.id) == ["first", "second", "third"])
    }

    @Test(arguments: ExhaustiveMode.choose(fast: Array(0..<10), full: Array(0..<20)))
    @MainActor
    func refreshOnlyReplacesTrendingMovies(index: Int) async {
        let stub = DiscoverMetadataStub()
        await stub.setTrendingMovieItems([Self.makePreview(id: "first-\(index)", type: .movie, backdropPath: "/first-\(index).jpg")])
        await stub.setTrendingShowItems([Fixtures.mediaPreview(id: "show-\(index)", type: .series)])

        let viewModel = DiscoverViewModel(metadataService: stub)
        await viewModel.load(apiKey: "unused")

        await stub.setTrendingMovieItems([Self.makePreview(id: "second-\(index)", type: .movie, backdropPath: "/second-\(index).jpg")])
        await viewModel.refresh()

        #expect(viewModel.trendingMovies.first?.id == "second-\(index)")
        #expect(viewModel.featuredBackdrops.first?.id == "second-\(index)")
        #expect(viewModel.trendingShows.first?.id == "show-\(index)")
    }

    @Test
    @MainActor
    func loadFiltersFeaturedBackdropsToRenderableWideArtwork() async {
        let stub = DiscoverMetadataStub()
        await stub.setTrendingMovieItems([
            Self.makePreview(id: "poster-only", type: .movie, posterPath: "https://m.media-amazon.com/images/M/poster.jpg"),
            Self.makePreview(id: "backdrop-a", type: .movie, backdropPath: "/backdrop-a.jpg"),
            Self.makePreview(id: "invalid-backdrop", type: .movie, backdropPath: "javascript:alert(1)"),
            Self.makePreview(id: "backdrop-b", type: .movie, backdropPath: "https://image.tmdb.org/t/p/w1280/backdrop-b.jpg"),
        ])

        let viewModel = DiscoverViewModel(metadataService: stub)
        await viewModel.load(apiKey: "unused")

        #expect(viewModel.trendingMovies.map(\.id) == ["poster-only", "backdrop-a", "invalid-backdrop", "backdrop-b"])
        #expect(viewModel.featuredBackdrops.map(\.id) == ["backdrop-a", "backdrop-b"])
    }

    @Test
    @MainActor
    func loadReplacesMetadataServiceWhenApiKeyChanges() async {
        let viewModel = DiscoverViewModel(metadataServiceFactory: { key in
            KeyedDiscoverMetadataStub(marker: key)
        })

        await viewModel.load(apiKey: "key-a")
        #expect(viewModel.trendingMovies.first?.id == "tm-key-a")
        #expect(viewModel.featuredBackdrops.first?.id == "tm-key-a")
        #expect(viewModel.error == nil)

        await viewModel.load(apiKey: "key-b")
        #expect(viewModel.trendingMovies.first?.id == "tm-key-b")
        #expect(viewModel.featuredBackdrops.first?.id == "tm-key-b")
        #expect(viewModel.trendingShows.first?.id == "ts-key-b")
        #expect(viewModel.error == nil)
    }

    @Test
    @MainActor
    func loadWithChangedApiKeyUsesBundledRowsWhenReplacementProviderFails() async {
        let viewModel = DiscoverViewModel(metadataServiceFactory: { key in
            if key == "failing-key" {
                return FailingDiscoverMetadataStub()
            }
            return KeyedDiscoverMetadataStub(marker: key)
        })

        await viewModel.load(apiKey: "key-a")
        #expect(viewModel.trendingMovies.first?.id == "tm-key-a")
        #expect(viewModel.trendingShows.first?.id == "ts-key-a")
        #expect(viewModel.popularMovies.first?.id == "popular-key-a")
        #expect(viewModel.error == nil)

        await viewModel.load(apiKey: "failing-key")

        let snapshot = BundledDiscoverSnapshot.current
        #expect(viewModel.trendingMovies == snapshot.trendingMovies)
        #expect(viewModel.trendingShows == snapshot.trendingShows)
        #expect(viewModel.popularMovies == snapshot.popularMovies)
        #expect(viewModel.topRatedMovies == snapshot.topRatedMovies)
        #expect(viewModel.nowPlayingMovies == snapshot.nowPlayingMovies)
        #expect(viewModel.featuredBackdrops == snapshot.featuredBackdrops)
        #expect(viewModel.error == nil)
        #expect(viewModel.isLoading == false)
    }

    @Test
    @MainActor
    func loadWithEmptyApiKeyRequiresOrReusesConfiguredService() async {
        let viewModel = DiscoverViewModel(metadataServiceFactory: { key in
            KeyedDiscoverMetadataStub(marker: key.isEmpty ? "empty" : key)
        })

        await viewModel.load(apiKey: "   ")
        #expect(viewModel.isLoading == false)
        #expect(viewModel.error == .metadataSetupRequired(feature: "Discover"))
        #expect(viewModel.trendingMovies.isEmpty)

        await viewModel.load(apiKey: "valid-key")
        #expect(viewModel.trendingMovies.first?.id == "tm-valid-key")
        #expect(viewModel.error == nil)

        await viewModel.refresh()
        #expect(viewModel.trendingMovies.first?.id == "tm-valid-key")
        #expect(viewModel.error == nil)
    }

    private static func makePreview(
        id: String,
        type: MediaType,
        posterPath: String? = nil,
        backdropPath: String? = nil
    ) -> MediaPreview {
        MediaPreview(
            id: id,
            type: type,
            title: "Sample",
            year: 2024,
            posterPath: posterPath,
            backdropPath: backdropPath,
            imdbRating: nil,
            tmdbId: 1
        )
    }
}
