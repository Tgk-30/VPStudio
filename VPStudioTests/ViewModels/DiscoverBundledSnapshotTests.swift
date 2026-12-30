import Foundation
import Testing
@testable import VPStudio

@Suite("Bundled Discover cold load")
struct DiscoverBundledSnapshotTests {
    @MainActor
    private func waitUntil(
        timeout: Duration = .seconds(3),
        _ condition: @MainActor () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(condition())
    }

    @Test
    func snapshotIsVersionedCompleteAndCanonicallyOMDbTyped() {
        let snapshot = BundledDiscoverSnapshot.current
        let allItems = snapshot.standardRows.flatMap { $0 }

        #expect(snapshot.version == "vpstudio-discover-snapshot/v1")
        #expect(snapshot.hasUsableStandardRows)
        #expect(snapshot.standardRows.count == 5)
        #expect(snapshot.standardRows.allSatisfy { !$0.isEmpty })
        #expect(snapshot.featuredBackdrops.allSatisfy { $0.backdropURL != nil })
        #expect(snapshot.trendingMovies.first?.id == "movie-omdb-tt15239678")
        #expect(snapshot.trendingShows.first?.id == "series-omdb-tt11280740")
        #expect(allItems.allSatisfy { item in
            IMDbIdentifierPolicy.canonicalMediaID(from: item.id, type: item.type) == item.id
        })
        #expect(allItems.allSatisfy { $0.tmdbId == nil })
    }

    @Test
    @MainActor
    func omdbColdLoadPublishesEveryBundledRowBeforeLiveRequestFinishes() async {
        let gate = DiscoverAsyncGate()
        let provider = GatedLiveDiscoverProvider(gate: gate, gateEveryRow: true)
        let viewModel = DiscoverViewModel(metadataService: provider)
        let snapshot = BundledDiscoverSnapshot.current

        let loadTask = Task { @MainActor in
            await viewModel.load(configuration: MetadataProviderConfiguration(omdbApiKey: "omdb-key"))
        }
        await gate.waitUntilStarted()

        #expect(viewModel.isLoading)
        #expect(viewModel.error == nil)
        #expect(viewModel.trendingMovies == snapshot.trendingMovies)
        #expect(viewModel.trendingShows == snapshot.trendingShows)
        #expect(viewModel.popularMovies == snapshot.popularMovies)
        #expect(viewModel.topRatedMovies == snapshot.topRatedMovies)
        #expect(viewModel.nowPlayingMovies == snapshot.nowPlayingMovies)
        #expect(viewModel.featuredBackdrops == snapshot.featuredBackdrops)

        await gate.open()
        await loadTask.value
    }

    @Test
    @MainActor
    func slowHeroDoesNotGateProgressiveSecondaryRowPublication() async throws {
        let gate = DiscoverAsyncGate()
        let provider = GatedLiveDiscoverProvider(gate: gate)
        let viewModel = DiscoverViewModel(metadataService: provider)
        let snapshot = BundledDiscoverSnapshot.current

        let loadTask = Task { @MainActor in
            await viewModel.load(configuration: MetadataProviderConfiguration(omdbApiKey: "omdb-key"))
        }
        await gate.waitUntilStarted()

        try await waitUntil {
            viewModel.nowPlayingMovies.first?.id == GatedLiveDiscoverIDs.nowPlayingMovie
        }
        #expect(viewModel.isLoading)
        #expect(viewModel.trendingMovies == snapshot.trendingMovies)
        #expect(viewModel.trendingShows.map(\.id) == [GatedLiveDiscoverIDs.trendingShow])
        #expect(viewModel.popularMovies.map(\.id) == [GatedLiveDiscoverIDs.popularMovie])
        #expect(viewModel.topRatedMovies.map(\.id) == [GatedLiveDiscoverIDs.topRatedMovie])
        #expect(viewModel.nowPlayingMovies.map(\.id) == [GatedLiveDiscoverIDs.nowPlayingMovie])

        await gate.open()
        await loadTask.value
        #expect(viewModel.trendingMovies.map(\.id) == [GatedLiveDiscoverIDs.trendingMovie])
    }

    @Test
    @MainActor
    func validatedLiveProviderRowsReplaceBundledRowsAfterHydration() async {
        let gate = DiscoverAsyncGate()
        let provider = GatedLiveDiscoverProvider(gate: gate)
        let viewModel = DiscoverViewModel(metadataService: provider)

        let loadTask = Task { @MainActor in
            await viewModel.load(configuration: MetadataProviderConfiguration(omdbApiKey: "omdb-key"))
        }
        await gate.waitUntilStarted()
        #expect(viewModel.trendingMovies.first?.id == "movie-omdb-tt15239678")

        await gate.open()
        await loadTask.value

        #expect(viewModel.trendingMovies.map(\.id) == [GatedLiveDiscoverIDs.trendingMovie])
        #expect(viewModel.trendingShows.map(\.id) == [GatedLiveDiscoverIDs.trendingShow])
        #expect(viewModel.popularMovies.map(\.id) == [GatedLiveDiscoverIDs.popularMovie])
        #expect(viewModel.topRatedMovies.map(\.id) == [GatedLiveDiscoverIDs.topRatedMovie])
        #expect(viewModel.nowPlayingMovies.map(\.id) == [GatedLiveDiscoverIDs.nowPlayingMovie])
        #expect(viewModel.featuredBackdrops.map(\.id) == [GatedLiveDiscoverIDs.trendingMovie])
        #expect(viewModel.error == nil)
        #expect(!viewModel.isLoading)
    }

    @Test
    @MainActor
    func refreshRetainsNonemptyLiveRowsUntilReplacementFinishes() async {
        let gate = DiscoverAsyncGate()
        let provider = RefreshGatedDiscoverProvider(refreshGate: gate)
        let viewModel = DiscoverViewModel(metadataService: provider)
        let configuration = MetadataProviderConfiguration(omdbApiKey: "omdb-key")

        await viewModel.load(configuration: configuration)
        let retainedTrending = viewModel.trendingMovies
        let retainedShows = viewModel.trendingShows
        let retainedPopular = viewModel.popularMovies
        let retainedTopRated = viewModel.topRatedMovies
        let retainedNowPlaying = viewModel.nowPlayingMovies

        let refreshTask = Task { @MainActor in
            await viewModel.refresh()
        }
        await gate.waitUntilStarted()

        #expect(viewModel.isLoading)
        #expect(viewModel.trendingMovies == retainedTrending)
        #expect(viewModel.trendingShows == retainedShows)
        #expect(viewModel.popularMovies == retainedPopular)
        #expect(viewModel.topRatedMovies == retainedTopRated)
        #expect(viewModel.nowPlayingMovies == retainedNowPlaying)
        #expect(viewModel.trendingMovies.first?.id != BundledDiscoverSnapshot.current.trendingMovies.first?.id)

        await gate.open()
        await refreshTask.value

        #expect(viewModel.trendingMovies.first?.id == RefreshGatedDiscoverProvider.id(for: .trendingMovie, generation: 2))
        #expect(viewModel.trendingShows.first?.id == RefreshGatedDiscoverProvider.id(for: .trendingShow, generation: 2))
        #expect(!viewModel.isLoading)
    }

    @Test
    @MainActor
    func unconfiguredLoadDoesNotSeedOrConstructAProvider() async {
        let recorder = DiscoverFactoryCallRecorder()
        let viewModel = DiscoverViewModel(metadataConfigurationServiceFactory: { _ in
            recorder.record()
            return ImmediateEmptyDiscoverProvider()
        })

        await viewModel.load(configuration: MetadataProviderConfiguration())

        assertNoRemoteRows(in: viewModel)
        #expect(recorder.count == 0)
        #expect(viewModel.error == .metadataSetupRequired(feature: "Discover"))
    }

    @Test
    @MainActor
    func tmdbOnlyLoadUsesItsCatalogWithoutTheBundledSnapshot() async {
        let recorder = DiscoverFactoryCallRecorder()
        let viewModel = DiscoverViewModel(metadataConfigurationServiceFactory: { _ in
            recorder.record()
            return ImmediateEmptyDiscoverProvider()
        })

        await viewModel.load(configuration: MetadataProviderConfiguration(tmdbApiKey: "fixture-not-a-key"))

        // TMDB alone builds the catalog once and asks it for Home; the OMDb
        // snapshot is never published, and no setup error appears.
        assertNoRemoteRows(in: viewModel)
        #expect(recorder.count == 1)
        #expect(viewModel.error == nil)
    }

    @MainActor
    private func assertNoRemoteRows(in viewModel: DiscoverViewModel) {
        #expect(viewModel.trendingMovies.isEmpty)
        #expect(viewModel.trendingShows.isEmpty)
        #expect(viewModel.popularMovies.isEmpty)
        #expect(viewModel.topRatedMovies.isEmpty)
        #expect(viewModel.nowPlayingMovies.isEmpty)
        #expect(viewModel.featuredBackdrops.isEmpty)
    }
}

private actor DiscoverAsyncGate {
    private var didStart = false
    private var isOpen = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func waitUntilStarted() async {
        if didStart { return }
        await withCheckedContinuation { continuation in
            startWaiters.append(continuation)
        }
    }

    func waitForOpen() async {
        didStart = true
        let waiters = startWaiters
        startWaiters.removeAll(keepingCapacity: false)
        waiters.forEach { $0.resume() }

        if isOpen { return }
        await withCheckedContinuation { continuation in
            if isOpen {
                continuation.resume()
            } else {
                releaseWaiters.append(continuation)
            }
        }
    }

    func open() {
        isOpen = true
        let waiters = releaseWaiters
        releaseWaiters.removeAll(keepingCapacity: false)
        waiters.forEach { $0.resume() }
    }
}

private enum GatedLiveDiscoverIDs {
    static let trendingMovie = "movie-omdb-tt9900001"
    static let trendingShow = "series-omdb-tt9900002"
    static let popularMovie = "movie-omdb-tt9900003"
    static let topRatedMovie = "movie-omdb-tt9900004"
    static let nowPlayingMovie = "movie-omdb-tt9900005"
}

private struct GatedLiveDiscoverProvider: MetadataProvider {
    let gate: DiscoverAsyncGate
    var gateEveryRow = false

    func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
        result(id: GatedLiveDiscoverIDs.trendingMovie, type: .movie, page: page)
    }

    func getDetail(id: String, type: MediaType) async throws -> MediaItem {
        throw MetadataProviderError.unsupportedIdentifier(id)
    }

    func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult {
        if gateEveryRow || type == .movie {
            await gate.waitForOpen()
        }
        if type == .movie {
            return result(id: GatedLiveDiscoverIDs.trendingMovie, type: .movie, page: page, includesBackdrop: true)
        }
        return result(id: GatedLiveDiscoverIDs.trendingShow, type: .series, page: page)
    }

    func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult {
        if gateEveryRow {
            await gate.waitForOpen()
        }
        let id: String
        switch category {
        case .popular: id = GatedLiveDiscoverIDs.popularMovie
        case .topRated: id = GatedLiveDiscoverIDs.topRatedMovie
        case .nowPlaying: id = GatedLiveDiscoverIDs.nowPlayingMovie
        default: id = GatedLiveDiscoverIDs.popularMovie
        }
        return result(id: id, type: type, page: page)
    }

    func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult {
        result(id: GatedLiveDiscoverIDs.popularMovie, type: type, page: filters.page)
    }

    func getGenres(type: MediaType) async throws -> [Genre] { [] }
    func getSeasons(tmdbId: Int) async throws -> [Season] { [] }
    func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] { [] }
    func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds {
        ExternalIds(imdbId: nil, tvdbId: nil)
    }

    private func result(
        id: String,
        type: MediaType,
        page: Int,
        includesBackdrop: Bool = false
    ) -> MetadataSearchResult {
        let preview = MediaPreview(
            id: id,
            type: type,
            title: "Live OMDb item",
            year: 2026,
            posterPath: "/\(id)-poster.jpg",
            backdropPath: includesBackdrop ? "/\(id)-backdrop.jpg" : nil,
            imdbRating: 8.5,
            tmdbId: nil
        )
        return MetadataSearchResult(items: [preview], page: page, totalPages: 1, totalResults: 1)
    }
}

private actor RefreshGatedDiscoverProvider: MetadataProvider {
    enum Row: Sendable, Hashable {
        case trendingMovie
        case trendingShow
        case popularMovie
        case topRatedMovie
        case nowPlayingMovie
    }

    private let refreshGate: DiscoverAsyncGate
    private var requestGenerationByRow: [Row: Int] = [:]

    init(refreshGate: DiscoverAsyncGate) {
        self.refreshGate = refreshGate
    }

    nonisolated static func id(for row: Row, generation: Int) -> String {
        let imdbNumber: Int
        let prefix: String
        switch row {
        case .trendingMovie:
            imdbNumber = 9_910_000 + generation
            prefix = "movie"
        case .trendingShow:
            imdbNumber = 9_920_000 + generation
            prefix = "series"
        case .popularMovie:
            imdbNumber = 9_930_000 + generation
            prefix = "movie"
        case .topRatedMovie:
            imdbNumber = 9_940_000 + generation
            prefix = "movie"
        case .nowPlayingMovie:
            imdbNumber = 9_950_000 + generation
            prefix = "movie"
        }
        return "\(prefix)-omdb-tt\(imdbNumber)"
    }

    func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
        makeResult(row: .trendingMovie, generation: 1, page: page)
    }

    func getDetail(id: String, type: MediaType) async throws -> MediaItem {
        throw MetadataProviderError.unsupportedIdentifier(id)
    }

    func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult {
        if type == .movie {
            return await gatedResult(
                row: .trendingMovie,
                page: page,
                includesBackdrop: true
            )
        }
        return await gatedResult(
            row: .trendingShow,
            page: page
        )
    }

    func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult {
        let row: Row
        switch category {
        case .popular: row = .popularMovie
        case .topRated: row = .topRatedMovie
        case .nowPlaying: row = .nowPlayingMovie
        default: row = .popularMovie
        }
        return await gatedResult(row: row, page: page)
    }

    func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult {
        makeResult(row: .popularMovie, generation: 1, page: filters.page)
    }

    func getGenres(type: MediaType) async throws -> [Genre] { [] }
    func getSeasons(tmdbId: Int) async throws -> [Season] { [] }
    func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] { [] }
    func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds {
        ExternalIds(imdbId: nil, tvdbId: nil)
    }

    /// Each standard row owns its generation. Gating only the movie request made this fixture
    /// scheduler-dependent: concurrent rows could observe generation 1 or 2 depending on actor
    /// reentrancy, so a full-suite run could publish half a refresh before the asserted gate.
    private func gatedResult(
        row: Row,
        page: Int,
        includesBackdrop: Bool = false
    ) async -> MetadataSearchResult {
        let generation = (requestGenerationByRow[row] ?? 0) + 1
        requestGenerationByRow[row] = generation
        if generation == 2 {
            await refreshGate.waitForOpen()
        }
        return makeResult(
            row: row,
            generation: generation,
            page: page,
            includesBackdrop: includesBackdrop
        )
    }

    private func makeResult(
        row: Row,
        generation: Int,
        page: Int,
        includesBackdrop: Bool = false
    ) -> MetadataSearchResult {
        let id = Self.id(for: row, generation: generation)
        let type: MediaType = row == .trendingShow ? .series : .movie
        let preview = MediaPreview(
            id: id,
            type: type,
            title: "Live generation \(generation)",
            year: 2026,
            posterPath: "/\(id)-poster.jpg",
            backdropPath: includesBackdrop ? "/\(id)-backdrop.jpg" : nil,
            imdbRating: 8.0,
            tmdbId: nil
        )
        return MetadataSearchResult(items: [preview], page: page, totalPages: 1, totalResults: 1)
    }
}

private final class DiscoverFactoryCallRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recordedCount = 0

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return recordedCount
    }

    func record() {
        lock.lock()
        recordedCount += 1
        lock.unlock()
    }
}

private struct ImmediateEmptyDiscoverProvider: MetadataProvider {
    func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
        emptyResult(page: page)
    }

    func getDetail(id: String, type: MediaType) async throws -> MediaItem {
        throw MetadataProviderError.unsupportedIdentifier(id)
    }

    func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult {
        emptyResult(page: page)
    }

    func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult {
        emptyResult(page: page)
    }

    func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult {
        emptyResult(page: filters.page)
    }

    func getGenres(type: MediaType) async throws -> [Genre] { [] }
    func getSeasons(tmdbId: Int) async throws -> [Season] { [] }
    func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] { [] }
    func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds {
        ExternalIds(imdbId: nil, tvdbId: nil)
    }

    private func emptyResult(page: Int) -> MetadataSearchResult {
        MetadataSearchResult(items: [], page: page, totalPages: 1, totalResults: 0)
    }
}
