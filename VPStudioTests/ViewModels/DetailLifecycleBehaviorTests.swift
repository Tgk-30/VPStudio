import Foundation
import SwiftUI
import UIKit
import Testing
@testable import VPStudio

@Suite("Detail Lifecycle Behavior", .serialized)
struct DetailLifecycleBehaviorTests {
    @Test @MainActor func sourceSelectionReturnRefiltersWithoutRepeatingSearchAndNewEpisodeStillSearches() async throws {
        let (appState, directory) = try await makeIsolatedAppState()
        defer { try? FileManager.default.removeItem(at: directory) }
        let indexer = FixedDetailIndexerManager(results: makeTorrentResults(count: 25))
        let model = DetailViewModel(appState: appState, indexerManager: indexer,
                                    debridManager: StubDebridManager(), downloadManager: StubDownloadManager())
        model.mediaItem = MediaItem(id: "tt2300555", type: .series, title: "Retained Sources")
        let episode = Episode(id: "s1e1", mediaId: "tt2300555", seasonNumber: 1, episodeNumber: 1,
                              title: "Pilot", overview: nil, airDate: nil, stillPath: nil, runtime: nil)
        model.selectedSeason = 1
        model.selectEpisode(episode)
        try await appState.settingsManager.setString(key: SettingsKeys.sourceFilterMaximumQuality, value: "SD")
        await model.prepareEpisodeSourceSelection()
        #expect(model.torrentSearch.filteredResultCount == 25)
        #expect(model.torrentSearch.results.isEmpty)
        #expect(await indexer.searchCallCount() == 1)
        model.cancelInFlightWork()
        try await appState.settingsManager.setString(key: SettingsKeys.sourceFilterMaximumQuality, value: nil)
        await model.prepareEpisodeSourceSelection()
        #expect(model.torrentSearch.results.count == 10)
        model.loadMoreTorrentResults()
        await model.prepareEpisodeSourceSelection()
        #expect(model.torrentSearch.results.count == 20)
        #expect(await indexer.searchCallCount() == 1)
        await model.searchTorrents()
        #expect(await indexer.searchCallCount() == 2)
        let second = Episode(id: "s1e2", mediaId: episode.mediaId, seasonNumber: 1, episodeNumber: 2,
                             title: "Second", overview: nil, airDate: nil, stillPath: nil, runtime: nil)
        model.selectEpisode(second)
        await model.prepareEpisodeSourceSelection()
        #expect(await indexer.searchCallCount() == 3)
        #expect(model.torrentSearch.lastSearchEpisodeId == "s1e2")
        model.selectEpisode(episode)
        model.selectEpisode(second)
        #expect(!model.requiresFreshEpisodeSearch)
        #expect(!model.torrentSearch.hasRetainedResults)
        await model.prepareEpisodeSourceSelection()
        #expect(await indexer.searchCallCount() == 4)
        #expect(model.torrentSearch.results.count == 10)
    }

    @Test @MainActor func currentBandwidthCapsRejectStaleRowsAndResolvedOversizeFiles() async throws {
        let (appState, directory) = try await makeIsolatedAppState()
        defer { try? FileManager.default.removeItem(at: directory) }
        let debrid = StubDebridManager()
        let model = DetailViewModel(appState: appState, indexerManager: StubIndexerManager(),
                                    debridManager: debrid, downloadManager: StubDownloadManager())
        model.mediaItem = MediaItem(id: "tt-source-caps", type: .movie, title: "Caps")
        let high = Fixtures.torrent(hash: "high", title: "Controlled source", quality: .uhd4k)
        model.torrentSearch.results = [high]
        try await appState.settingsManager.setBool(key: SettingsKeys.dataSaverEnabled, value: true)
        #expect(await model.resolveStream(torrent: high) == nil)
        #expect(await debrid.lastResolvedHash == nil)
        #expect(model.torrentSearch.results.isEmpty)
        #expect(model.torrentSearch.filteredResultCount == 1)
        #expect(model.debridResolver.streams.isEmpty)
        let low = Fixtures.torrent(hash: "low", title: "Controlled source", quality: .hd720p)
        await debrid.setResolvedStream(Fixtures.stream(quality: .hd720p, sizeBytes: 6 * 1_073_741_824))
        #expect(await model.resolveStream(torrent: low) == nil)
        #expect(model.debridResolver.streams.isEmpty)
        await debrid.setResolvedStream(Fixtures.stream(quality: .hd720p, sizeBytes: 1_000))
        #expect(await model.resolveStream(torrent: low)?.quality == .hd720p)
        try await appState.settingsManager.setBool(key: SettingsKeys.dataSaverEnabled, value: false)
        #expect(await model.refreshSourceFilters())
        #expect(model.torrentSearch.results.map(\.infoHash) == [high.infoHash])
    }

    @Test @MainActor func directSourcesCannotBypassSavedMaximumQuality() async throws {
        let (appState, directory) = try await makeIsolatedAppState()
        defer { try? FileManager.default.removeItem(at: directory) }
        let debrid = StubDebridManager()
        let model = DetailViewModel(appState: appState, indexerManager: StubIndexerManager(),
                                    debridManager: debrid, downloadManager: StubDownloadManager())
        model.mediaItem = MediaItem(id: "tt-direct-caps", type: .movie, title: "Caps")
        var source = Fixtures.torrent(hash: "direct", title: "Controlled source", quality: .hd1080p)
        source.directStreamURL = "https://8.8.8.8/native.mp4"
        try await appState.settingsManager.setString(key: SettingsKeys.sourceFilterMaximumQuality, value: "720p")
        #expect(await model.resolveStream(torrent: source) == nil)
        #expect(model.debridResolver.streams.isEmpty)
        try await appState.settingsManager.setString(key: SettingsKeys.sourceFilterMaximumQuality, value: nil)
        #expect(await model.resolveStream(torrent: source) != nil)
        #expect(await debrid.lastResolvedHash == nil)
    }
    @MainActor
    private func makeIsolatedAppState() async throws -> (AppState, URL) {
        let appState = try await makeMigratedAppState()
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        return (appState, tempDir)
    }

    @MainActor
    private func makeMigratedAppState() async throws -> AppState {
        let database = try DatabaseManager(inMemoryNamed: "detail-lifecycle-\(UUID().uuidString)")
        try await database.migrate()
        // No indexers or debrid account unless a test adds a fixture one.
        return IsolatedAppState.make(database: database)
    }

    @Test
    @MainActor
    func searchPublishesInitialBatchAndLoadMoreRevealsTenAtATime() async throws {
        let appState = try await makeMigratedAppState()
        let indexer = FixedDetailIndexerManager(results: makeTorrentResults(count: 25))
        let debrid = StubDebridManager()
        let downloads = StubDownloadManager()
        let viewModel = DetailViewModel(
            appState: appState,
            indexerManager: indexer,
            debridManager: debrid,
            downloadManager: downloads
        )
        viewModel.mediaItem = MediaItem(id: "tt2300001", type: .movie, title: "Batch Test")

        await viewModel.searchTorrents()

        #expect(viewModel.torrentSearch.results.count == 10)
        #expect(viewModel.canLoadMoreTorrents)
        #expect(viewModel.remainingTorrentCount == 15)
        #expect(viewModel.nextTorrentBatchCount == 10)

        viewModel.loadMoreTorrentResults()
        #expect(viewModel.torrentSearch.results.count == 20)
        #expect(viewModel.remainingTorrentCount == 5)
        #expect(viewModel.nextTorrentBatchCount == 5)

        viewModel.loadMoreTorrentResults()
        #expect(viewModel.torrentSearch.results.count == 25)
        #expect(viewModel.remainingTorrentCount == 0)
        #expect(viewModel.canLoadMoreTorrents == false)
    }

    @Test
    @MainActor
    func newSearchResetsPreviouslyExpandedBatchWindow() async throws {
        let appState = try await makeMigratedAppState()
        let indexer = SequentialDetailIndexerManager(
            firstResults: makeTorrentResults(count: 24),
            secondResults: makeTorrentResults(count: 4)
        )
        let debrid = StubDebridManager()
        let downloads = StubDownloadManager()
        let viewModel = DetailViewModel(
            appState: appState,
            indexerManager: indexer,
            debridManager: debrid,
            downloadManager: downloads
        )
        viewModel.mediaItem = MediaItem(id: "tt2300002", type: .movie, title: "Batch Reset Test")

        await viewModel.searchTorrents()
        viewModel.loadMoreTorrentResults()
        #expect(viewModel.torrentSearch.results.count == 20)

        await viewModel.searchTorrents()

        #expect(viewModel.torrentSearch.results.count == 4)
        #expect(viewModel.remainingTorrentCount == 0)
        #expect(viewModel.canLoadMoreTorrents == false)
    }

    @Test
    @MainActor
    func searchUsesPreviewIMDbAliasWhenLoadedDetailItemKeepsLegacyTMDbID() async throws {
        let appState = try await makeMigratedAppState()
        let indexer = FixedDetailIndexerManager(results: makeTorrentResults(count: 1))
        let metadata = TestDetailMetadataProvider(
            detailResult: MediaItem(id: "series-tmdb-77", type: .series, title: "Alias Show", tmdbId: 77),
            seasonsResult: [
                Season(id: 1, seasonNumber: 1, name: "Season 1", overview: nil, posterPath: nil, episodeCount: 1, airDate: nil)
            ],
            episodesBySeason: [
                1: [
                    Episode(
                        id: "77-s1e1",
                        mediaId: "series-tmdb-77",
                        seasonNumber: 1,
                        episodeNumber: 1,
                        title: "Pilot",
                        overview: nil,
                        airDate: nil,
                        stillPath: nil,
                        runtime: nil
                    )
                ]
            ]
        )
        let viewModel = DetailViewModel(
            appState: appState,
            metadataProviderFactory: { _ in metadata },
            indexerManager: indexer,
            debridManager: StubDebridManager(),
            downloadManager: StubDownloadManager()
        )
        let preview = MediaPreview(
            id: "series-imdb-tt2300101",
            type: .series,
            title: "Alias Show",
            tmdbId: 77
        )

        await viewModel.loadDetail(preview: preview, apiKey: "test-omdb-key")
        viewModel.selectedSeason = 1
        viewModel.selectedEpisode = Episode(
            id: "77-s1e1",
            mediaId: "series-tmdb-77",
            seasonNumber: 1,
            episodeNumber: 1,
            title: "Pilot",
            overview: nil,
            airDate: nil,
            stillPath: nil,
            runtime: nil
        )

        await viewModel.searchTorrents()

        #expect(viewModel.torrentSearch.results.count == 1)
        #expect(viewModel.lastSearchContextKey == "tt2300101-s1e1")
        #expect(viewModel.requiresFreshEpisodeSearch == false)
    }

    @Test
    @MainActor
    func omdbDetailRejectsUnverifiedPreviewTMDbAliasForExistingRatings() async throws {
        let database = try DatabaseManager(inMemoryNamed: "detail-omdb-rating-alias-\(UUID().uuidString)")
        try await database.migrate()
        let appState = IsolatedAppState.make(database: database)
        // A legacy TMDb-keyed rating must not be grafted onto an OMDb result unless
        // the provider actually verifies that alias. Keep the scale stable so the
        // assertion exercises identifier authority rather than display projection.
        try await database.setSetting(
            key: SettingsKeys.feedbackScaleMode,
            value: FeedbackScaleMode.oneToTen.rawValue
        )
        try await database.saveTasteEvent(
            TasteEvent(
                mediaId: "movie-tmdb-438631",
                eventType: .rated,
                signalStrength: 0.9,
                feedbackScale: .oneToTen,
                feedbackValue: 9,
                source: .manual,
                metadata: ["title": "Dune"]
            )
        )

        let metadata = TestDetailMetadataProvider(
            detailResult: MediaItem(id: "tt1160419", type: .movie, title: "Dune", year: 2021, tmdbId: nil),
            seasonsResult: [],
            episodesBySeason: [:]
        )
        let viewModel = DetailViewModel(
            appState: appState,
            metadataProviderFactory: { _ in metadata },
            indexerManager: StubIndexerManager(),
            debridManager: StubDebridManager(),
            downloadManager: StubDownloadManager()
        )
        let preview = MediaPreview(
            id: "movie-tmdb-438631",
            type: .movie,
            title: "Dune",
            year: 2021,
            tmdbId: 438_631
        )

        await viewModel.loadDetail(preview: preview, apiKey: "test-omdb-key")

        #expect(viewModel.mediaItem?.id == "tt1160419")
        #expect(viewModel.mediaItem?.tmdbId == nil)
        #expect(viewModel.currentFeedbackValue == nil)
        #expect(try await database.fetchLatestTasteRating(mediaId: "tt1160419") == nil)
        #expect(try await database.fetchLatestTasteRating(mediaId: "movie-tmdb-438631")?.feedbackValue == 9)

        await viewModel.submitFeedback(value: 8)

        let latestOMDbRating = try await database.fetchLatestTasteRating(mediaId: "tt1160419")
        #expect(latestOMDbRating?.mediaId == "movie-omdb-tt1160419")
        #expect(latestOMDbRating?.feedbackValue == 8)
    }

    @Test
    @MainActor
    func loadDetailUsesATMDBOnlyConfiguration() async throws {
        let appState = try await makeMigratedAppState()
        let metadata = TestDetailMetadataProvider(
            detailResult: MediaItem(id: "tmdb-438631", type: .movie, title: "Dune: Part Two", tmdbId: 438_631),
            seasonsResult: [],
            episodesBySeason: [:]
        )
        let viewModel = DetailViewModel(
            appState: appState,
            metadataConfigurationProviderFactory: { _ in metadata },
            indexerManager: StubIndexerManager(),
            debridManager: StubDebridManager(),
            downloadManager: StubDownloadManager()
        )
        let preview = MediaPreview(
            id: "movie-tmdb-438631",
            type: .movie,
            title: "Dune: Part Two",
            year: 2024,
            tmdbId: 438_631
        )

        await viewModel.loadDetail(
            preview: preview,
            configuration: MetadataProviderConfiguration(tmdbApiKey: "fixture-not-a-key")
        )

        // A TMDB key alone is a whole catalog: the title page loads.
        #expect(viewModel.mediaItem?.title == "Dune: Part Two")
        #expect(viewModel.error == nil)
        #expect(viewModel.isLoadingDetail == false)
    }

    @Test
    @MainActor
    func compositeDetailLookupUsesStableTMDbBeforeOMDbTitleFallback() async throws {
        let appState = try await makeMigratedAppState()
        let metadata = OrderedFallbackDetailMetadataProvider()
        let viewModel = DetailViewModel(
            appState: appState,
            metadataProviderFactory: { _ in metadata },
            indexerManager: StubIndexerManager(),
            debridManager: StubDebridManager(),
            downloadManager: StubDownloadManager()
        )
        let preview = MediaPreview(
            id: "series-tmdb-260001",
            type: .series,
            title: "Legacy Show",
            year: 2024,
            posterPath: nil,
            backdropPath: nil,
            imdbRating: nil,
            tmdbId: 260_001,
            episodeId: nil,
            seasonNumber: 1,
            episodeNumber: 1
        )

        await viewModel.loadDetail(preview: preview, apiKey: "test-omdb-key")

        #expect(viewModel.mediaItem?.id == "series-tmdb-260001")
        #expect(viewModel.seasons.map(\.seasonNumber) == [1])
        #expect(viewModel.episodes.map(\.title) == ["Pilot"])
        #expect(await metadata.detailIDs == ["260001"])
        #expect(await metadata.seasonIDs == ["tmdb-260001"])
        #expect(await metadata.episodeIDs == ["tmdb-260001"])
    }

    @Test
    @MainActor
    func retryAfterExplicitCancellationKeepsNewestResults() async throws {
        let appState = try await makeMigratedAppState()
        let staleResult = Fixtures.torrent(hash: "stale-hash", title: "Old.Result")
        let freshResult = Fixtures.torrent(hash: "fresh-hash", title: "New.Result")
        let indexer = BlockingDetailIndexerManager(firstResults: [staleResult], secondResults: [freshResult])
        let debrid = StubDebridManager()
        let downloads = StubDownloadManager()
        let viewModel = DetailViewModel(
            appState: appState,
            indexerManager: indexer,
            debridManager: debrid,
            downloadManager: downloads
        )
        viewModel.mediaItem = MediaItem(id: "tt1234567", type: .movie, title: "Cancellation Test")

        defer { Task { await indexer.unblockFirstSearchWithStaleResults() } }

        let firstSearch = Task { await viewModel.searchTorrents() }
        try #require(await indexer.waitForFirstSearchToStart())

        // A second caller joins an active search for the same title. Restart
        // only after the first request is explicitly retired.
        viewModel.cancelInFlightWork()
        await viewModel.searchTorrents()
        await firstSearch.value

        #expect(await indexer.searchCallCount() == 2)
        #expect(viewModel.torrentSearch.results.map(\.infoHash) == ["fresh-hash"])
        #expect(viewModel.torrentSearch.didSearch)
    }

    @Test
    @MainActor
    func cancelInFlightWorkStopsBlockedSearchBeforeItCanPublishResults() async throws {
        let appState = try await makeMigratedAppState()
        let staleResult = Fixtures.torrent(hash: "stale-hash", title: "Old.Result")
        let indexer = BlockingDetailIndexerManager(firstResults: [staleResult], secondResults: [])
        let debrid = StubDebridManager()
        let downloads = StubDownloadManager()
        let viewModel = DetailViewModel(
            appState: appState,
            indexerManager: indexer,
            debridManager: debrid,
            downloadManager: downloads
        )
        viewModel.mediaItem = MediaItem(id: "tt7654321", type: .movie, title: "Cancellation Test")

        defer { Task { await indexer.unblockFirstSearchWithStaleResults() } }

        let searchTask = Task { await viewModel.searchTorrents() }
        try #require(await indexer.waitForFirstSearchToStart())

        viewModel.cancelInFlightWork()
        await searchTask.value

        #expect(await indexer.searchCallCount() == 1)
        #expect(viewModel.torrentSearch.results.isEmpty)
        #expect(viewModel.torrentSearch.didSearch == false)
    }

    #if os(visionOS)
    /// Leaving the detail page (its view disappears) stops the source search it
    /// started, so a late indexer reply can't fill a page nobody is looking at.
    @Test
    @MainActor
    func leavingTheDetailPageStopsItsSourceSearch() async throws {
        let appState = try await makeMigratedAppState()
        let indexer = BlockingDetailIndexerManager(
            firstResults: [Fixtures.torrent(hash: "late-hash", title: "Late.Result")], secondResults: [])
        let viewModel = DetailViewModel(appState: appState, indexerManager: indexer,
                                        debridManager: StubDebridManager(), downloadManager: StubDownloadManager())
        let item = MediaItem(id: "tt7654322", type: .movie, title: "Leaving Test")
        viewModel.mediaItem = item
        defer { Task { await indexer.unblockFirstSearchWithStaleResults() } }
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            DetailView(preview: MediaPreview(id: item.id, type: .movie, title: item.title),
                       initialViewModel: viewModel, disablesAutomaticLoading: true)
        }.environment(appState))
        defer { host.close() }
        try await Task.sleep(for: .milliseconds(300))

        let search = Task { await viewModel.searchTorrents() }
        try #require(await indexer.waitForFirstSearchToStart())
        host.close()
        try await Task.sleep(for: .milliseconds(300))
        await indexer.unblockFirstSearchWithStaleResults()
        await search.value

        let published = viewModel.torrentSearch.results.map(\.infoHash), searched = viewModel.torrentSearch.didSearch
        #expect(published.isEmpty)
        #expect(searched == false)
    }

    /// Choosing a version whose link can't be resolved shows a plain sentence
    /// on that row. The provider's own error text, with its request URL and
    /// token, is never shown.
    @Test
    @MainActor
    func aVersionThatFailsToOpenShowsAPlainMessageNotTheProvidersError() async throws {
        struct ProviderFailure: LocalizedError {
            var errorDescription: String? {
                "HTTP 503 from https://api.real-debrid.com/rest/1.0/unrestrict/link?auth_token=SECRET-RD-TOKEN-9931"
            }
        }
        let appState = try await makeMigratedAppState()
        let torrent = Fixtures.torrent(hash: "raw-error-hash", title: "Raw.Error.Movie.1080p", cached: true)
        let indexer = StubIndexerManager()
        await indexer.setSearchResults([torrent])
        let debrid = StubDebridManager()
        await debrid.failResolution(with: ProviderFailure())
        let viewModel = DetailViewModel(appState: appState, indexerManager: indexer,
                                        debridManager: debrid, downloadManager: StubDownloadManager())
        let item = MediaItem(id: "tt7654323", type: .movie, title: "Raw Error Movie")
        viewModel.mediaItem = item
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            DetailView(preview: MediaPreview(id: item.id, type: .movie, title: item.title),
                       initialViewModel: viewModel, disablesAutomaticLoading: true)
        }.environment(appState), width: 1_100, height: 1_600)
        defer { host.close() }
        await viewModel.searchTorrents()
        try #require(await SwiftUIViewDiagnosticHost.waitUntil {
            host.accessibleText().contains { $0.hasPrefix("Sources") }
        }, "Sources did not appear")
        try #require(host.activate("Sources"))
        try #require(await SwiftUIViewDiagnosticHost.waitUntil {
            host.presentedText().contains { $0 == "Play" || $0.hasPrefix("Play: ") }
        }, "No playable version row")
        try #require(host.activatePresented("Play"))

        // Inspect the first complete failure, not a fixed point during the
        // sheet transition. Never wait past a leak or log the provider request.
        let message = DetailPlaybackCopyPolicy.streamResolutionFailedMessage(for: .playTorrent)
        var heading = false, recovery = false, leakedToken = false, leakedRequest = false
        await SwiftUIViewDiagnosticHost.waitUntil {
            let text = host.accessibleText() + host.presentedText()
            heading = text.contains { $0.contains("Couldn’t open this version") }
            recovery = text.contains { $0.contains(message) }
            leakedToken = text.contains { $0.contains("SECRET-RD-TOKEN-9931") }
            leakedRequest = text.contains { $0.contains("api.real-debrid.com") }
            return leakedToken || leakedRequest || (heading && recovery)
        }
        let asked = await debrid.lastResolvedHash
        #expect(asked == torrent.infoHash, "the failing provider was never asked")
        #expect(heading, "no failure shown")
        #expect(recovery, "no plain failure message")
        #expect(!leakedToken, "the token is shown")
        #expect(!leakedRequest, "the provider request is shown")
        let session = appState.activePlayerSession?.mediaId
        #expect(session == nil)
    }

    #endif

    @Test
    func errorAlertsNameTheProblemNotTheRequestBehindIt() {
        #expect(AppErrorAlertCopy.withoutRequests(
            "Network error: HTTP 503 from https://api.real-debrid.com/rest/1.0/unrestrict/link?auth_token=REDACTED")
            == "Network error: HTTP 503")
        #expect(AppErrorAlertCopy.withoutRequests("TorBox isn't set up.") == "TorBox isn't set up.")
        #expect(AppErrorAlertCopy.withoutRequests("https://example.com/x") == "Something went wrong.")
        #expect(AppErrorAlertCopy.withoutRequests("Could not open the file (https://cdn.example/a). Try another source.")
            == "Could not open the file. Try another source.")
        #expect(AppErrorAlertCopy.withoutRequests("Try https://cdn.example/a, then retry.") == "Try, then retry.")
        #expect(AppErrorAlertCopy.withoutRequests("Saved to storage at noon.") == "Saved to storage at noon.")
    }

    @Test
    func aFailedVersionKeepsTheProvidersSentenceButNeverItsRequest() {
        let plain = DetailPlaybackCopyPolicy.streamResolutionFailedMessage(for: .playTorrent)
        #expect(DetailPlaybackCopyPolicy.versionFailureMessage(
            providerDescription: "TorBox isn't set up. Add it in Settings.", for: .playTorrent)
            == "TorBox isn't set up. Add it in Settings.")
        #expect(DetailPlaybackCopyPolicy.versionFailureMessage(
            providerDescription: "HTTP 503 from https://api.real-debrid.com/x?auth_token=REDACTED", for: .playTorrent) == plain)
        #expect(DetailPlaybackCopyPolicy.versionFailureMessage(providerDescription: "  ", for: .playTorrent) == plain)
        #expect(DetailPlaybackCopyPolicy.versionFailureMessage(providerDescription: nil, for: .playTorrent) == plain)
    }

    /// Every surface reads the one error the model publishes for a version
    /// that fails to open, so that error itself never carries the request.
    @Test
    @MainActor
    func aFailedVersionPublishesNoRequestButKeepsSetupGuidanceAndRetry() async throws {
        struct QuotedRequest: LocalizedError {
            var errorDescription: String? {
                "HTTP 503 from https://api.real-debrid.com/rest/1.0/unrestrict/link?auth_token=SECRET-RD-TOKEN-4417"
            }
        }
        let plain = DetailPlaybackCopyPolicy.streamResolutionFailedMessage(for: .playTorrent)
        let setup = DebridError.networkError("TorBox is not configured. Add it in Settings > Debrid Services.")
        let quotedByProvider = DebridError.networkError("Request to https://api.torbox.app/v1/api/torrents/requestdl failed")
        for failure in [QuotedRequest() as Error, quotedByProvider] {
            let appState = try await makeMigratedAppState()
            let torrent = Fixtures.torrent(hash: "quoted-request-hash", title: "Quoted.Request.Movie.1080p", cached: true)
            let indexer = StubIndexerManager()
            await indexer.setSearchResults([torrent])
            let debrid = StubDebridManager()
            await debrid.failResolution(with: failure)
            let viewModel = DetailViewModel(appState: appState, indexerManager: indexer,
                                            debridManager: debrid, downloadManager: StubDownloadManager())
            viewModel.mediaItem = MediaItem(id: "tt7654324", type: .movie, title: "Quoted Request Movie")
            await viewModel.searchTorrents()
            let source = await viewModel.resolveManualPlaybackSource(torrent: torrent, intent: .readyOnly)
            guard case .failed = source else {
                Issue.record("The failing version did not report a failure: \(source)")
                continue
            }
            let asked = await debrid.lastResolvedHash
            #expect(asked == torrent.infoHash)
            let published = viewModel.error?.errorDescription ?? ""
            #expect(published == plain)
            #expect(!published.contains("://") && !published.contains("api.") && !published.contains("SECRET"))

            // Retry still re-asks the provider for the same version, and a
            // provider sentence without a request is published unchanged.
            await debrid.failResolution(with: setup)
            await viewModel.retryLastFailedOperation(apiKey: "")
            #expect(viewModel.error == AppError(setup))
            #expect(viewModel.error?.errorDescription == "Network error: TorBox is not configured. Add it in Settings > Debrid Services.")
        }
    }

    /// The in-player episode list shows a failed version on its own row. It
    /// used to show the model's error as written, request host included.
    @Test
    func aFailedVersionInThePlayersEpisodeListNeverShowsTheProvidersRequest() {
        let plain = "This source could not be opened. Try another source."
        #expect(PlayerEpisodeSourcesView.openingFailureMessage(
            providerDescription: "TorBox isn't set up. Add it in Settings.") == "TorBox isn't set up. Add it in Settings.")
        let quoted = PlayerEpisodeSourcesView.openingFailureMessage(
            providerDescription: "HTTP 503 from https://api.real-debrid.com/rest/1.0/unrestrict/link?auth_token=REDACTED")
        #expect(quoted == plain)
        #expect(!quoted.contains("real-debrid") && !quoted.contains("://"))
        #expect(PlayerEpisodeSourcesView.openingFailureMessage(providerDescription: "  ") == plain)
        #expect(PlayerEpisodeSourcesView.openingFailureMessage(providerDescription: nil) == plain)
    }

    @Test
    @MainActor
    func loadDetailRestoresEpisodeFromPreviewContextInsteadOfResettingToSeasonOneEpisodeOne() async throws {
        let appState = try await makeMigratedAppState()
        let metadata = TestDetailMetadataProvider(
            detailResult: MediaItem(id: "ttyoungpope", type: .series, title: "The Young Pope", tmdbId: 123),
            seasonsResult: [
                Season(id: 1, seasonNumber: 1, name: "Season 1", overview: nil, posterPath: nil, episodeCount: 10, airDate: nil),
                Season(id: 2, seasonNumber: 2, name: "Season 2", overview: nil, posterPath: nil, episodeCount: 10, airDate: nil)
            ],
            episodesBySeason: [
                2: [
                    Episode(id: "123-s2e4", mediaId: "tmdb-123", seasonNumber: 2, episodeNumber: 4, title: "Episode 4", overview: nil, airDate: nil, stillPath: nil, runtime: nil),
                    Episode(id: "123-s2e5", mediaId: "tmdb-123", seasonNumber: 2, episodeNumber: 5, title: "Episode 5", overview: nil, airDate: nil, stillPath: nil, runtime: nil)
                ]
            ]
        )

        let viewModel = DetailViewModel(
            appState: appState,
            metadataProviderFactory: { _ in metadata },
            indexerManager: StubIndexerManager(),
            debridManager: StubDebridManager(),
            downloadManager: StubDownloadManager()
        )

        let preview = MediaPreview(
            id: "ttyoungpope",
            type: .series,
            title: "The Young Pope",
            tmdbId: 123,
            episodeId: "123-s2e5"
        )

        await viewModel.loadDetail(preview: preview, apiKey: "test-omdb-key")

        #expect(viewModel.selectedSeason == 2)
        #expect(viewModel.selectedEpisode?.episodeNumber == 5)
    }

    @Test
    @MainActor
    func reloadLibraryStateRefreshesStoredWatchHistoryAndEpisodeStates() async throws {
        let (appState, tempDir) = try await makeIsolatedAppState()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        try await appState.database.saveWatchHistory(
            WatchHistory(
                id: "young-pope-history",
                mediaId: "ttyoungpope",
                episodeId: "ttyoungpope-s1e2",
                title: "Episode 2",
                progress: 3600,
                duration: 3600,
                watchedAt: Date(),
                isCompleted: true
            )
        )

        let viewModel = DetailViewModel(
            appState: appState,
            indexerManager: StubIndexerManager(),
            debridManager: StubDebridManager(),
            downloadManager: StubDownloadManager()
        )
        viewModel.setPreviewContext(
            MediaPreview(
                id: "ttyoungpope",
                type: .series,
                title: "The Young Pope"
            )
        )

        await viewModel.reloadLibraryState()

        #expect(viewModel.watchHistory?.episodeId == "ttyoungpope-s1e2")
        #expect(viewModel.episodeWatchStates["ttyoungpope-s1e2"]?.isCompleted == true)
    }

    @Test
    @MainActor
    func resolveStreamUsesSelectedEpisodeContextForSeries() async throws {
        let appState = try await makeMigratedAppState()
        let debrid = StubDebridManager()
        let viewModel = DetailViewModel(
            appState: appState,
            indexerManager: StubIndexerManager(),
            debridManager: debrid,
            downloadManager: StubDownloadManager()
        )
        viewModel.mediaItem = MediaItem(id: "ttyoungpope", type: .series, title: "The Young Pope")
        viewModel.selectedEpisode = Episode(
            id: "123-s1e5",
            mediaId: "ttyoungpope",
            seasonNumber: 1,
            episodeNumber: 5,
            title: "Episode 5",
            overview: nil,
            airDate: nil,
            stillPath: nil,
            runtime: nil
        )

        let torrent = Fixtures.torrent(hash: "young-pope-pack", title: "The.Young.Pope.S01.Pack")
        _ = await viewModel.resolveStream(torrent: torrent)

        #expect(await debrid.lastResolvedHash == "young-pope-pack")
        #expect(await debrid.lastResolvedMagnetURI == torrent.magnetURI)
        #expect(await debrid.lastResolvedSeasonNumber == 1)
        #expect(await debrid.lastResolvedEpisodeNumber == 5)
    }

    @Test
    @MainActor
    func resolveStreamUsesDirectStremioURLWithoutDebridRoundTrip() async throws {
        let appState = try await makeMigratedAppState()
        let debrid = StubDebridManager()
        let viewModel = DetailViewModel(
            appState: appState,
            indexerManager: StubIndexerManager(),
            debridManager: debrid,
            downloadManager: StubDownloadManager()
        )
        viewModel.mediaItem = MediaItem(id: "ttdirect", type: .movie, title: "Direct")

        var torrent = Fixtures.torrent(
            hash: "abcdef1234567890abcdef1234567890abcdef12",
            title: "Direct.2026.1080p.WEB-DL.mkv",
            indexerName: "Stremio Torrentio"
        )
        torrent.directStreamURL = "https://cdn.example.com/direct/Direct.2026.1080p.WEB-DL.mkv?token=abc"

        let stream = await viewModel.resolveStream(torrent: torrent)

        #expect(stream?.streamURL.absoluteString == torrent.directStreamURL)
        #expect(stream?.debridService == "Stremio Torrentio")
        // A direct file is recovered by its own request, never by claiming
        // that the release's torrent hash is the same file.
        #expect(stream?.recoveryContext?.infoHash == "direct-source")
        #expect(stream?.recoveryContext?.directResumeDigest != nil)
        #expect(await debrid.lastResolvedHash == nil)
        #expect(viewModel.debridResolver.streams.first == stream)
    }

    @Test(arguments: ["first visit", "bookmarked special", "only specials"])
    @MainActor
    func specialsDoNotOutrankUnloadedRegularSeasons(scenario: String) async throws {
        let (app, directory) = try await makeIsolatedAppState()
        defer { try? FileManager.default.removeItem(at: directory) }
        let id = "series-omdb-tt1234567"
        let special = Episode(id: "\(id)-s0e3", mediaId: id, seasonNumber: 0, episodeNumber: 3)
        let pilot = Episode(id: "\(id)-s1e1", mediaId: id, seasonNumber: 1, episodeNumber: 1)
        var seasons = [Season(id: 0, seasonNumber: 0, name: "Specials", episodeCount: 5)]
        if scenario != "only specials" {
            seasons += [Season(id: 1, seasonNumber: 1, name: "Season 1", episodeCount: 0),
                        Season(id: 2, seasonNumber: 2, name: "Season 2", episodeCount: 0)]
        }
        if scenario == "bookmarked special" {
            try await app.database.saveWatchHistory(WatchHistory(id: "bookmark", mediaId: id, episodeId: special.id,
                title: "Special", progress: 40, duration: 300, watchedAt: Date(), isCompleted: false))
        }
        let metadata = TestDetailMetadataProvider(
            detailResult: MediaItem(id: id, type: .series, title: "Guide", tmdbId: 123),
            seasonsResult: seasons, episodesBySeason: [0: [special], 1: [pilot]])
        let model = DetailViewModel(appState: app, metadataProviderFactory: { _ in metadata },
                                    indexerManager: StubIndexerManager(), debridManager: StubDebridManager(),
                                    downloadManager: StubDownloadManager())
        await model.loadDetail(preview: MediaPreview(id: id, type: .series, title: "Guide", tmdbId: 123), apiKey: "fixture")
        let expected = scenario == "first visit" ? pilot : special
        #expect(model.selectedSeason == expected.seasonNumber)
        #expect(model.episodes.map(\.id) == [expected.id])
        if scenario == "bookmarked special" { #expect(model.selectedEpisode?.id == special.id) }
    }

    @Test
    @MainActor
    func loadDetailSkipsEmptySpecialsSeasonForDefaultSelection() async throws {
        let appState = try await makeMigratedAppState()
        let metadata = TestDetailMetadataProvider(
            detailResult: MediaItem(
                id: "tt34809853",
                type: .series,
                title: "Teach You a Lesson",
                tmdbId: 276161
            ),
            seasonsResult: [
                Season(id: 0, seasonNumber: 0, name: "Specials", overview: nil, posterPath: nil, episodeCount: 0, airDate: nil),
                Season(id: 1, seasonNumber: 1, name: "Season 1", overview: nil, posterPath: nil, episodeCount: 10, airDate: nil),
            ],
            episodesBySeason: [
                1: [
                    Episode(
                        id: "276161-s1e1",
                        mediaId: "tmdb-276161",
                        seasonNumber: 1,
                        episodeNumber: 1,
                        title: "Episode 1",
                        overview: nil,
                        airDate: nil,
                        stillPath: nil,
                        runtime: nil
                    ),
                ],
            ]
        )
        let viewModel = DetailViewModel(
            appState: appState,
            metadataProviderFactory: { _ in metadata },
            indexerManager: StubIndexerManager(),
            debridManager: StubDebridManager(),
            downloadManager: StubDownloadManager()
        )
        let preview = MediaPreview(
            id: "tt34809853",
            type: .series,
            title: "Teach You a Lesson",
            tmdbId: 276161
        )

        await viewModel.loadDetail(preview: preview, apiKey: "test-omdb-key")

        #expect(viewModel.selectedSeason == 1)
        #expect(viewModel.episodes.map(\.episodeNumber) == [1])
    }

    @Test
    @MainActor
    func resolveStreamRefreshesStremioResolverURLThroughLocalDebridWithHash() async throws {
        let hash = "abcdef1234567890abcdef1234567890abcdef12"
        let appState = try await makeMigratedAppState()
        let debrid = StubDebridManager()
        await debrid.setResolvedStream(
            Fixtures.stream(
                url: "https://rd.example.com/generated/Regional.Release.mkv",
                fileName: "Regional.Release.mkv",
                debridService: DebridServiceType.realDebrid.rawValue
            )
        )
        let viewModel = DetailViewModel(
            appState: appState,
            indexerManager: StubIndexerManager(),
            debridManager: debrid,
            downloadManager: StubDownloadManager()
        )
        viewModel.mediaItem = MediaItem(id: "ttresolver", type: .movie, title: "Resolver")

        var torrent = Fixtures.torrent(
            hash: hash,
            title: "Regional.Release.1080p.WEB-DL.mkv",
            cached: true,
            indexerName: "Stremio Torrentio"
        )
        torrent.directStreamURL = "https://torrentio.strem.fun/resolve/rd/\(hash)/Regional.Release.mkv"

        let stream = await viewModel.resolveStream(torrent: torrent)

        #expect(stream?.streamURL.absoluteString == "https://rd.example.com/generated/Regional.Release.mkv")
        #expect(stream?.debridService == DebridServiceType.realDebrid.rawValue)
        #expect(stream?.recoveryContext?.infoHash == hash)
        #expect(await debrid.lastResolvedHash == hash)
        #expect(await debrid.lastResolvedMagnetURI == torrent.magnetURI)
    }

    @Test
    @MainActor
    func resolveStreamUsesStremioRealDebridGeneratedURLDirectlyWithHash() async throws {
        let hash = "abcdef1234567890abcdef1234567890abcdef12"
        let appState = try await makeMigratedAppState()
        let debrid = StubDebridManager()
        await debrid.setResolvedStream(
            Fixtures.stream(
                url: "https://rd.example.com/generated/Regional.Release.mkv",
                fileName: "Regional.Release.mkv",
                debridService: DebridServiceType.realDebrid.rawValue
            )
        )
        let viewModel = DetailViewModel(
            appState: appState,
            indexerManager: StubIndexerManager(),
            debridManager: debrid,
            downloadManager: StubDownloadManager()
        )
        viewModel.mediaItem = MediaItem(id: "ttrdgenerated", type: .movie, title: "Resolver")

        var torrent = Fixtures.torrent(
            hash: hash,
            title: "Regional.Release.1080p.WEB-DL.mkv",
            cached: true,
            indexerName: "Stremio Torrentio"
        )
        torrent.directStreamURL = "https://sea1.download.real-debrid.com/d/abc/Regional.Release.mkv"

        let stream = await viewModel.resolveStream(torrent: torrent)

        #expect(stream?.streamURL.absoluteString == torrent.directStreamURL)
        #expect(stream?.debridService == "Stremio Torrentio")
        #expect(stream?.recoveryContext?.directResumeDigest != nil)
        #expect(stream?.recoveryContext?.infoHash != hash)
        #expect(stream?.recoveryContext?.magnetURI == nil)
        #expect(await debrid.lastResolvedHash == nil)
        #expect(await debrid.lastResolvedMagnetURI == nil)
    }

    @Test
    @MainActor
    func resolveStreamUsesStremioRealDebridGeneratedURLDirectlyWithoutHash() async throws {
        let appState = try await makeMigratedAppState()
        let debrid = StubDebridManager()
        await debrid.setUnrestrictedStream(
            Fixtures.stream(
                url: "https://rd.example.com/refreshed/Regional.Release.mkv",
                fileName: "Regional.Release.mkv",
                debridService: DebridServiceType.realDebrid.rawValue
            )
        )
        let viewModel = DetailViewModel(
            appState: appState,
            indexerManager: StubIndexerManager(),
            debridManager: debrid,
            downloadManager: StubDownloadManager()
        )
        viewModel.mediaItem = MediaItem(id: "ttrdgenerated-direct", type: .movie, title: "Resolver")

        var torrent = Fixtures.torrent(
            hash: "direct-regional",
            title: "Regional.Release.1080p.WEB-DL.mkv",
            cached: true,
            indexerName: "Stremio Torrentio"
        )
        torrent.directStreamURL = "https://sea1.download.real-debrid.com/d/abc/Regional.Release.mkv"

        let stream = await viewModel.resolveStream(torrent: torrent)

        #expect(stream?.streamURL.absoluteString == torrent.directStreamURL)
        #expect(stream?.debridService == "Stremio Torrentio")
        #expect(stream?.recoveryContext?.directResumeDigest != nil)
        #expect(await debrid.lastUnrestrictedLink == nil)
        #expect(await debrid.lastUnrestrictedServiceType == nil)
        #expect(await debrid.lastResolvedHash == nil)
    }

    @Test
    @MainActor
    func queueDownloadRefreshesStremioResolverURLThroughLocalDebridWithHash() async throws {
        let hash = "abcdef1234567890abcdef1234567890abcdef12"
        let appState = try await makeMigratedAppState()
        let debrid = StubDebridManager()
        let downloads = StubDownloadManager()
        await debrid.setResolvedStream(
            Fixtures.stream(
                url: "https://rd.example.com/generated/Regional.Download.mkv",
                fileName: "Regional.Download.mkv",
                debridService: DebridServiceType.realDebrid.rawValue
            )
        )
        let viewModel = DetailViewModel(
            appState: appState,
            indexerManager: StubIndexerManager(),
            debridManager: debrid,
            downloadManager: downloads
        )
        viewModel.mediaItem = MediaItem(id: "ttresolver-download", type: .movie, title: "Resolver Download")

        var torrent = Fixtures.torrent(
            hash: hash,
            title: "Regional.Download.1080p.WEB-DL.mkv",
            cached: true,
            indexerName: "Stremio Torrentio"
        )
        torrent.directStreamURL = "https://torrentio.strem.fun/resolve/realdebrid/\(hash)/Regional.Download.mkv"

        await viewModel.queueDownload(torrent: torrent)

        let tasks = (try? await downloads.listDownloads()) ?? []
        #expect(await debrid.lastResolvedHash == hash)
        #expect(await debrid.lastResolvedMagnetURI == torrent.magnetURI)
        #expect(tasks.first?.streamURL == "https://rd.example.com/generated/Regional.Download.mkv")
        #expect(viewModel.downloadState(for: torrent) == .downloading)
    }

    @Test @MainActor func sameSeasonPackKeepsIndependentDownloadActionsAndExactEpisodeFiles() async throws {
        let (appState, directory) = try await makeIsolatedAppState()
        defer { try? FileManager.default.removeItem(at: directory) }
        let debrid = StubDebridManager()
        let downloads = StubDownloadManager()
        let model = DetailViewModel(appState: appState, indexerManager: StubIndexerManager(),
                                    debridManager: debrid, downloadManager: downloads)
        let series = MediaItem(id: "series-tmdb-761", type: .series, title: "Season Pack")
        model.mediaItem = series
        let first = Episode(id: "s2e3", mediaId: series.id, seasonNumber: 2, episodeNumber: 3, title: "Eastern Gate")
        let second = Episode(id: "s2e4", mediaId: series.id, seasonNumber: 2, episodeNumber: 4, title: "Watchtower")
        let torrent = Fixtures.torrent(hash: "abcdef1234567890abcdef1234567890abcdef12", title: "Season.Pack.S02.1080p")

        model.selectEpisode(first)
        let oldRowAction = try #require(model.downloadIntent(for: torrent))
        await debrid.setResolvedStream(Fixtures.stream(fileName: "Season.Pack.S02E03.mp4"))
        await model.queueDownload(oldRowAction)
        #expect(model.downloadState(for: torrent) == .downloading)
        #expect(await debrid.lastResolvedEpisodeNumber == 3)

        model.selectEpisode(second)
        #expect(model.downloadState(for: torrent) == .idle)
        await model.queueDownload(oldRowAction)
        #expect(try await downloads.listDownloads().count == 1)
        #expect(await debrid.lastResolvedEpisodeNumber == 3)
        await debrid.setResolvedStream(Fixtures.stream(fileName: "Season.Pack.S02E04.mp4"))
        await model.queueDownload(torrent: torrent)
        #expect(await debrid.lastResolvedSeasonNumber == 2)
        #expect(await debrid.lastResolvedEpisodeNumber == 4)

        var rows = try await downloads.listDownloads()
        try #require(rows.count == 2)
        #expect(rows.map(\.episodeId) == [first.id, second.id])
        #expect(rows.map(\.episodeTitle) == [first.title, second.title])
        #expect(rows.map(\.episodeNumber) == [3, 4])
        #expect(rows.map(\.fileName) == ["Season.Pack.S02E03.mp4", "Season.Pack.S02E04.mp4"])
        rows[0].status = .completed
        rows[1].status = .paused
        await downloads.setDownloads(rows)
        await model.refreshDownloadStates()
        #expect(model.downloadState(for: torrent) == .paused)
        model.selectEpisode(first)
        #expect(model.downloadState(for: torrent) == .completed)
    }

    @Test @MainActor func alreadyFinishedEnqueueRefreshesTheExactButtonWithoutANotification() async throws {
        let (appState, directory) = try await makeIsolatedAppState()
        defer { try? FileManager.default.removeItem(at: directory) }
        let debrid = StubDebridManager()
        let downloads = StubDownloadManager()
        await downloads.setEnqueueSnapshotStatus(.completed)
        await debrid.setResolvedStream(Fixtures.stream(fileName: "Ready.1080p.mp4"))
        let model = DetailViewModel(appState: appState, indexerManager: StubIndexerManager(),
                                    debridManager: debrid, downloadManager: downloads)
        model.mediaItem = MediaItem(id: "tt1234567", type: .movie, title: "Ready")
        let torrent = Fixtures.torrent(hash: "abcdef1234567890abcdef1234567890abcdef12", title: "Ready.1080p")
        await model.queueDownload(torrent: torrent)
        let tasks = try await downloads.listDownloads()
        let task = try #require(tasks.first)
        #expect(tasks.count == 1)
        #expect(await downloads.statusRequests == [Set([task.id])])
        #expect(model.downloadState(for: torrent) == .completed)
    }

    @Test
    @MainActor
    func queueDownloadUsesCanonicalIMDbMediaIdentifierWhenPreviewProvidesAlias() async throws {
        let appState = try await makeMigratedAppState()
        let debrid = StubDebridManager()
        let downloads = StubDownloadManager()
        let viewModel = DetailViewModel(
            appState: appState,
            indexerManager: StubIndexerManager(),
            debridManager: debrid,
            downloadManager: downloads
        )
        viewModel.mediaItem = MediaItem(
            id: "movie-tmdb-438631",
            type: .movie,
            title: "Dune",
            tmdbId: 438_631
        )
        viewModel.setPreviewContext(
            MediaPreview(
                id: "movie-imdb-tt1160419",
                type: .movie,
                title: "Dune",
                year: 2021,
                posterPath: nil,
                imdbRating: nil,
                tmdbId: nil
            )
        )

        let torrent = Fixtures.torrent(
            hash: "canonical-download",
            title: "Dune.2021.1080p.WEB-DL.mkv",
            cached: true
        )

        await viewModel.queueDownload(torrent: torrent)

        let tasks = (try? await downloads.listDownloads()) ?? []
        #expect(tasks.first?.mediaId == "movie-omdb-tt1160419")
    }

    @Test
    @MainActor
    func resolveStreamSavesAnOpaqueResumeProofForSyntheticDirectOnlyResult() async throws {
        let appState = try await makeMigratedAppState()
        let debrid = StubDebridManager()
        let viewModel = DetailViewModel(
            appState: appState,
            indexerManager: StubIndexerManager(),
            debridManager: debrid,
            downloadManager: StubDownloadManager()
        )
        viewModel.mediaItem = MediaItem(id: "ttdirect", type: .movie, title: "Direct")

        var torrent = Fixtures.torrent(
            hash: "direct-abcdef1234567890abcdef1234567890abcdef12",
            title: "Direct.2026.1080p.WEB-DL.mkv",
            indexerName: "Stremio Torrentio"
        )
        torrent.directStreamURL = "https://cdn.example.com/direct/Direct.2026.1080p.WEB-DL.mkv?token=abc"

        let stream = await viewModel.resolveStream(torrent: torrent)

        #expect(stream?.streamURL.absoluteString == torrent.directStreamURL)
        let context = try #require(stream?.recoveryContext)
        #expect(context.directResumeDigest != nil)
        #expect(context.mediaID == "ttdirect" && context.mediaType == .movie)
        #expect(context.magnetURI == nil && context.torrentId == nil)
        #expect(await debrid.lastResolvedHash == nil)
    }

    @Test
    @MainActor
    func resolveStreamAttachesRecoveryContextForDebridLinkRefresh() async throws {
        let appState = try await makeMigratedAppState()
        let debrid = StubDebridManager()
        await debrid.setResolvedStream(
            Fixtures.stream(debridService: DebridServiceType.allDebrid.rawValue)
        )
        let viewModel = DetailViewModel(
            appState: appState,
            indexerManager: StubIndexerManager(),
            debridManager: debrid,
            downloadManager: StubDownloadManager()
        )
        viewModel.mediaItem = MediaItem(id: "ttyoungpope", type: .series, title: "The Young Pope")
        viewModel.selectedEpisode = Episode(
            id: "123-s1e5",
            mediaId: "ttyoungpope",
            seasonNumber: 1,
            episodeNumber: 5,
            title: "Episode 5",
            overview: nil,
            airDate: nil,
            stillPath: nil,
            runtime: nil
        )

        let torrent = Fixtures.torrent(hash: "YOUNG-POPE-PACK", title: "The.Young.Pope.S01.Pack")
        let stream = await viewModel.resolveStream(torrent: torrent)

        #expect(stream?.recoveryContext?.infoHash == "young-pope-pack")
        #expect(stream?.recoveryContext?.preferredService == .allDebrid)
        #expect(stream?.recoveryContext?.magnetURI == torrent.magnetURI)
        #expect(stream?.recoveryContext?.seasonNumber == 1)
        #expect(stream?.recoveryContext?.episodeNumber == 5)
        #expect(viewModel.debridResolver.streams.first?.recoveryContext == stream?.recoveryContext)
    }

    @Test
    @MainActor
    func loadDetailFallsBackToMostRecentEpisodeHistoryForSeries() async throws {
        let db = try DatabaseManager(inMemoryNamed: "detail-history-\(UUID().uuidString)")
        try await db.migrate()

        let history = WatchHistory(
            id: "ttyoungpope-123-s2e4-progress",
            mediaId: "ttyoungpope",
            episodeId: "123-s2e4",
            title: "Episode 4",
            progress: 1200,
            duration: 3600,
            quality: nil,
            debridService: nil,
            streamURL: nil,
            watchedAt: Date(),
            isCompleted: false
        )
        try await db.saveWatchHistory(history)

        let appState = IsolatedAppState.make(database: db)
        let metadata = TestDetailMetadataProvider(
            detailResult: MediaItem(id: "ttyoungpope", type: .series, title: "The Young Pope", tmdbId: 123),
            seasonsResult: [
                Season(id: 1, seasonNumber: 1, name: "Season 1", overview: nil, posterPath: nil, episodeCount: 10, airDate: nil),
                Season(id: 2, seasonNumber: 2, name: "Season 2", overview: nil, posterPath: nil, episodeCount: 10, airDate: nil)
            ],
            episodesBySeason: [
                2: [
                    Episode(id: "123-s2e4", mediaId: "tmdb-123", seasonNumber: 2, episodeNumber: 4, title: "Episode 4", overview: nil, airDate: nil, stillPath: nil, runtime: nil),
                    Episode(id: "123-s2e5", mediaId: "tmdb-123", seasonNumber: 2, episodeNumber: 5, title: "Episode 5", overview: nil, airDate: nil, stillPath: nil, runtime: nil)
                ]
            ]
        )

        let viewModel = DetailViewModel(
            appState: appState,
            metadataProviderFactory: { _ in metadata },
            indexerManager: StubIndexerManager(),
            debridManager: StubDebridManager(),
            downloadManager: StubDownloadManager()
        )

        let preview = MediaPreview(id: "ttyoungpope", type: .series, title: "The Young Pope", tmdbId: 123)

        await viewModel.loadDetail(preview: preview, apiKey: "test-omdb-key")

        #expect(viewModel.selectedSeason == 2)
        #expect(viewModel.selectedEpisode?.episodeNumber == 4)
    }

    @Test(arguments: [false, true])
    @MainActor
    func reopeningSeriesRemembersAnUnplayedSeasonAndEpisode(selectEpisode: Bool) async throws {
        let (appState, directory) = try await makeIsolatedAppState()
        defer { try? FileManager.default.removeItem(at: directory) }
        let mediaID = "series-omdb-tt1234567"
        let episode = Episode(id: "opaque-episode-four", mediaId: mediaID, seasonNumber: 2,
                              episodeNumber: 4, title: "Episode Four")
        let metadata = TestDetailMetadataProvider(
            detailResult: MediaItem(id: mediaID, type: .series, title: "Remember Me", tmdbId: 123),
            seasonsResult: [
                Season(id: 1, seasonNumber: 1, name: "Season 1", episodeCount: 4),
                Season(id: 2, seasonNumber: 2, name: "Season 2", episodeCount: 4)
            ],
            episodesBySeason: [2: [episode]]
        )
        func makeModel() -> DetailViewModel {
            DetailViewModel(appState: appState, metadataProviderFactory: { _ in metadata },
                            indexerManager: StubIndexerManager(), debridManager: StubDebridManager(),
                            downloadManager: StubDownloadManager())
        }
        let preview = MediaPreview(id: mediaID, type: .series, title: "Remember Me", tmdbId: 123)
        let first = makeModel()
        await first.loadDetail(preview: preview, apiKey: "fixture")
        await first.loadSeason(2, apiKey: "fixture")
        if selectEpisode { first.selectEpisode(episode) }
        // Wait for the real durable record, not an arbitrary render delay.
        var saved: String?
        for _ in 0..<100 {
            saved = try await appState.database.getSetting(key: "series.viewingPosition.v1.\(mediaID)")
            if let saved, !selectEpisode || saved.contains("opaque-episode-four") { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(saved != nil)
        let reopened = makeModel()
        await reopened.loadDetail(preview: preview, apiKey: "fixture")
        #expect(reopened.selectedSeason == 2)
        #expect(reopened.selectedEpisode?.id == (selectEpisode ? episode.id : nil))
        #expect(reopened.episodeRailRestorationID == (selectEpisode ? episode.id : nil))
        #expect(try await appState.database.fetchWatchHistory(mediaId: mediaID) == nil)
    }

    @Test
    @MainActor
    func playbackReturnSelectsTheContinuedEpisodeAcrossSeasons() async throws {
        let (appState, directory) = try await makeIsolatedAppState()
        defer { try? FileManager.default.removeItem(at: directory) }
        let mediaID = "series-omdb-tt1234567"
        let firstEpisode = Episode(id: "123-s1e4", mediaId: mediaID, seasonNumber: 1, episodeNumber: 4)
        let continued = Episode(id: "123-s2e1", mediaId: mediaID, seasonNumber: 2, episodeNumber: 1)
        let metadata = TestDetailMetadataProvider(
            detailResult: MediaItem(id: mediaID, type: .series, title: "Remember Me", tmdbId: 123),
            seasonsResult: [Season(id: 1, seasonNumber: 1, name: "Season 1", episodeCount: 4),
                            Season(id: 2, seasonNumber: 2, name: "Season 2", episodeCount: 4)],
            episodesBySeason: [1: [firstEpisode], 2: [continued]]
        )
        let model = DetailViewModel(appState: appState, metadataProviderFactory: { _ in metadata },
            indexerManager: StubIndexerManager(), debridManager: StubDebridManager(), downloadManager: StubDownloadManager())
        await model.loadDetail(preview: MediaPreview(id: mediaID, type: .series, title: "Remember Me", tmdbId: 123,
                                                    episodeId: firstEpisode.id), apiKey: "fixture")
        #expect(model.selectedEpisode?.id == firstEpisode.id)
        model.torrentSearch.results = [Fixtures.torrent(hash: "old-source", title: "Previous Episode")]
        model.torrentSearch.markCompletedSearch(episodeId: firstEpisode.id, contextKey: "tt1234567-s1e4")
        try await appState.database.saveWatchHistory(WatchHistory(id: "continued", mediaId: mediaID,
            episodeId: continued.id, title: "Episode One", progress: 40, duration: 300,
            watchedAt: Date(), isCompleted: false))
        await model.restoreSeriesPositionAfterPlayback(for: mediaID)
        #expect(model.selectedSeason == 2)
        #expect(model.selectedEpisode?.id == continued.id)
        #expect(model.episodeRailRestorationID == continued.id)
        #expect(model.requiresFreshEpisodeSearch)
        #expect(model.torrentSearch.results.isEmpty)
    }

    @Test
    @MainActor
    func selectingAnotherEpisodeCancelsInFlightSearchAndSuppressesStaleResults() async throws {
        let appState = try await makeMigratedAppState()
        let staleResult = Fixtures.torrent(hash: "stale-episode-hash", title: "Old.Episode.Result")
        let indexer = BlockingDetailIndexerManager(firstResults: [staleResult], secondResults: [])
        let debrid = StubDebridManager()
        let downloads = StubDownloadManager()
        let viewModel = DetailViewModel(
            appState: appState,
            indexerManager: indexer,
            debridManager: debrid,
            downloadManager: downloads
        )
        viewModel.mediaItem = MediaItem(id: "tt3333333", type: .series, title: "Episode Cancellation Test")
        viewModel.selectedSeason = 1
        let episodeOne = Episode(
            id: "tt3333333-s1e1",
            mediaId: "tt3333333",
            seasonNumber: 1,
            episodeNumber: 1,
            title: "Episode 1",
            overview: nil,
            airDate: nil,
            stillPath: nil,
            runtime: nil
        )
        let episodeTwo = Episode(
            id: "tt3333333-s1e2",
            mediaId: "tt3333333",
            seasonNumber: 1,
            episodeNumber: 2,
            title: "Episode 2",
            overview: nil,
            airDate: nil,
            stillPath: nil,
            runtime: nil
        )
        viewModel.episodes = [episodeOne, episodeTwo]
        viewModel.selectedEpisode = episodeOne

        defer { Task { await indexer.unblockFirstSearchWithStaleResults() } }

        let searchTask = Task { await viewModel.searchTorrents() }
        try #require(await indexer.waitForFirstSearchToStart())

        viewModel.selectEpisode(episodeTwo)
        await searchTask.value

        #expect(await indexer.searchCallCount() == 1)
        #expect(viewModel.selectedEpisode?.id == episodeTwo.id)
        #expect(viewModel.torrentSearch.results.isEmpty)
        #expect(viewModel.torrentSearch.didSearch == false)
    }

    @Test
    @MainActor
    func retryReplaysFailedStreamResolutionForLastTorrent() async throws {
        let appState = try await makeMigratedAppState()
        let debrid = RetryableDetailDebridManager()
        let viewModel = DetailViewModel(
            appState: appState,
            indexerManager: StubIndexerManager(),
            debridManager: debrid,
            downloadManager: StubDownloadManager()
        )
        viewModel.mediaItem = MediaItem(id: "ttretry-stream", type: .movie, title: "Retry Stream")
        let torrent = Fixtures.torrent(hash: "retry-stream-hash", title: "Retry.Stream.1080p")

        let initialStream = await viewModel.resolveStream(torrent: torrent)

        #expect(initialStream == nil)
        #expect(viewModel.error != nil)
        #expect(await debrid.resolveCallCount() == 1)
        #expect(viewModel.debridResolver.streams.isEmpty)

        await viewModel.retryLastFailedOperation(apiKey: "")

        #expect(viewModel.error == nil)
        #expect(await debrid.resolveCallCount() == 2)
        #expect(viewModel.debridResolver.streams.count == 1)
        #expect(viewModel.debridResolver.streams.first?.recoveryContext?.infoHash == "retry-stream-hash")
    }

    @Test
    @MainActor
    func retryReplaysFailedDownloadQueueForLastTorrent() async throws {
        let appState = try await makeMigratedAppState()
        let debrid = RetryableDetailDebridManager(initialResolveFailures: 0)
        let downloads = RetryableDetailDownloadManager()
        let viewModel = DetailViewModel(
            appState: appState,
            indexerManager: StubIndexerManager(),
            debridManager: debrid,
            downloadManager: downloads
        )
        viewModel.mediaItem = MediaItem(id: "ttretry-download", type: .movie, title: "Retry Download")
        let torrent = Fixtures.torrent(hash: "retry-download-hash", title: "Retry.Download.1080p")

        await viewModel.queueDownload(torrent: torrent)

        #expect(viewModel.error != nil)
        #expect(await downloads.enqueueCallCount() == 1)
        #expect(await downloads.downloadCount() == 0)
        #expect(viewModel.downloadState(for: torrent) == .failed)

        await viewModel.retryLastFailedOperation(apiKey: "")

        #expect(viewModel.error == nil)
        #expect(await downloads.enqueueCallCount() == 2)
        #expect(await downloads.downloadCount() == 1)
        #expect(viewModel.downloadState(for: torrent) == .downloading)
    }

    @Test
    @MainActor
    func seriesWatchTallyCountsLoadedOMDbEpisodeIMDbIDs() async throws {
        let appState = try await makeMigratedAppState()
        let viewModel = DetailViewModel(
            appState: appState,
            indexerManager: StubIndexerManager(),
            debridManager: StubDebridManager(),
            downloadManager: StubDownloadManager()
        )
        viewModel.mediaItem = MediaItem(id: "tt2300999", type: .series, title: "OMDb Series")
        viewModel.seasons = [
            Season(id: 1, seasonNumber: 1, name: "Season 1", overview: nil, posterPath: nil, episodeCount: 2, airDate: nil)
        ]
        viewModel.episodes = [
            Episode(
                id: "tt2301001",
                mediaId: "tt2300999",
                seasonNumber: 1,
                episodeNumber: 1,
                title: "Pilot",
                overview: nil,
                airDate: nil,
                stillPath: nil,
                runtime: nil
            ),
            Episode(
                id: "tt2301002",
                mediaId: "tt2300999",
                seasonNumber: 1,
                episodeNumber: 2,
                title: "Second",
                overview: nil,
                airDate: nil,
                stillPath: nil,
                runtime: nil
            )
        ]
        viewModel.episodeWatchStates = [
            "tt2301001": WatchHistory(
                id: "watch-omdb-episode",
                mediaId: "tt2300999",
                episodeId: "tt2301001",
                title: "Pilot",
                progress: 1,
                duration: 1,
                watchedAt: Date(),
                isCompleted: true
            ),
            "s01e01": WatchHistory(
                id: "watch-duplicate-synthetic-alias",
                mediaId: "tt2300999",
                episodeId: "s01e01",
                title: "Pilot",
                progress: 1,
                duration: 1,
                watchedAt: Date(),
                isCompleted: true
            ),
            "tt-unloaded-episode": WatchHistory(
                id: "watch-unloaded-omdb-episode",
                mediaId: "tt2300999",
                episodeId: "tt-unloaded-episode",
                title: "Unknown",
                progress: 1,
                duration: 1,
                watchedAt: Date(),
                isCompleted: true
            ),
            "s01e02": WatchHistory(
                id: "watch-trakt-synced-episode",
                mediaId: "tt2300999",
                episodeId: "s01e02",
                title: "Second",
                progress: 1,
                duration: 1,
                watchedAt: Date(),
                isCompleted: true
            )
        ]

        let tally = viewModel.seriesWatchTally
        #expect(tally.watched == 2)
        #expect(tally.total == 2)
    }

    // NOTE: an empty-API-key variant of the test above was committed as a
    // duplicate method in 2b2d728a (never compiled — invalid redeclaration).
    // Once un-shadowed it fails: episode loading requires a configured
    // metadata provider, so `apiKey: ""` legitimately yields no episodes.
    // The keyed variant above pins the actual default-selection behavior.

    private func makeTorrentResults(count: Int) -> [TorrentResult] {
        (0..<count).map { index in
            Fixtures.torrent(
                hash: "batch-hash-\(index)",
                title: "Batch.Result.\(index).1080p"
            )
        }
    }
}

private actor TestDetailMetadataProvider: DetailMetadataProviding {
    // Detail rail is not under test here; an explicit empty keeps the protocol's
    // no-silent-default rule intact.
    func getRecommendations(tmdbId: Int, type: MediaType, page: Int) async throws -> MetadataSearchResult {
        MetadataSearchResult(items: [], page: page, totalPages: 1, totalResults: 0)
    }

    let detailResult: MediaItem
    let seasonsResult: [Season]
    let episodesBySeason: [Int: [Episode]]

    init(detailResult: MediaItem, seasonsResult: [Season], episodesBySeason: [Int: [Episode]]) {
        self.detailResult = detailResult
        self.seasonsResult = seasonsResult
        self.episodesBySeason = episodesBySeason
    }

    func getDetail(id: String, type: MediaType) async throws -> MediaItem { detailResult }
    func getSeasons(id: String, type: MediaType) async throws -> [Season] { seasonsResult }
    func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] { episodesBySeason[season] ?? [] }
    func getSeasons(tmdbId: Int) async throws -> [Season] { seasonsResult }
    func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] { episodesBySeason[season] ?? [] }
}

private actor OrderedFallbackDetailMetadataProvider: DetailMetadataProviding {
    // Detail rail is not under test here; an explicit empty keeps the protocol's
    // no-silent-default rule intact.
    func getRecommendations(tmdbId: Int, type: MediaType, page: Int) async throws -> MetadataSearchResult {
        MetadataSearchResult(items: [], page: page, totalPages: 1, totalResults: 0)
    }

    nonisolated var detailLookupPreference: DetailMetadataLookupPreference { .omdbOrProviderID }

    private(set) var detailIDs: [String] = []
    private(set) var seasonIDs: [String] = []
    private(set) var episodeIDs: [String] = []

    func getDetail(id: String, type: MediaType) async throws -> MediaItem {
        detailIDs.append(id)
        if id == "260001" {
            return MediaItem(
                id: "series-tmdb-260001",
                type: .series,
                title: "Legacy Show",
                year: 2024,
                tmdbId: 260_001
            )
        }
        throw OMDbError.notFound
    }

    func getSeasons(id: String, type: MediaType) async throws -> [Season] {
        seasonIDs.append(id)
        guard id == "tmdb-260001" else { return [] }
        return [
            Season(
                id: 1,
                seasonNumber: 1,
                name: "Season 1",
                overview: nil,
                posterPath: nil,
                episodeCount: 1,
                airDate: nil
            ),
        ]
    }

    func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] {
        episodeIDs.append(id)
        guard id == "tmdb-260001", season == 1 else { return [] }
        return [
            Episode(
                id: "tmdb-260001-s1e1",
                mediaId: "series-tmdb-260001",
                seasonNumber: 1,
                episodeNumber: 1,
                title: "Pilot",
                overview: nil,
                airDate: nil,
                stillPath: nil,
                runtime: nil
            ),
        ]
    }
}

private actor FixedDetailIndexerManager: DetailIndexerManaging {
    private let results: [TorrentResult]
    private var searchCalls = 0

    init(results: [TorrentResult]) {
        self.results = results
    }

    func initialize() async throws {}

    func search(imdbId: String, type: MediaType, season: Int?, episode: Int?) async throws -> [TorrentResult] {
        searchCalls += 1
        return results
    }

    func searchCallCount() -> Int { searchCalls }

    func searchByQuery(query: String, type: MediaType) async throws -> [TorrentResult] {
        []
    }
}

private actor SequentialDetailIndexerManager: DetailIndexerManaging {
    private let firstResults: [TorrentResult]
    private let secondResults: [TorrentResult]
    private var searchCalls = 0

    init(firstResults: [TorrentResult], secondResults: [TorrentResult]) {
        self.firstResults = firstResults
        self.secondResults = secondResults
    }

    func initialize() async throws {}

    func search(imdbId: String, type: MediaType, season: Int?, episode: Int?) async throws -> [TorrentResult] {
        searchCalls += 1
        if searchCalls == 1 {
            return firstResults
        }
        return secondResults
    }

    func searchByQuery(query: String, type: MediaType) async throws -> [TorrentResult] {
        []
    }
}

private actor BlockingDetailIndexerManager: DetailIndexerManaging {
    private let firstResults: [TorrentResult]
    private let secondResults: [TorrentResult]

    private var searchCalls = 0
    private var firstSearchContinuation: CheckedContinuation<[TorrentResult], Error>?
    private var firstSearchReleased = false

    init(firstResults: [TorrentResult], secondResults: [TorrentResult]) {
        self.firstResults = firstResults
        self.secondResults = secondResults
    }

    func initialize() async throws {}

    func search(imdbId: String, type: MediaType, season: Int?, episode: Int?) async throws -> [TorrentResult] {
        searchCalls += 1
        if searchCalls == 1 {
            try Task.checkCancellation()
            guard !firstSearchReleased else { return firstResults }
            return try await withTaskCancellationHandler(
                operation: {
                    try await withCheckedThrowingContinuation { continuation in
                        firstSearchContinuation = continuation
                    }
                },
                onCancel: {
                    Task { await self.resumeFirstSearchIfNeeded(throwing: CancellationError()) }
                }
            )
        }

        return secondResults
    }

    func searchByQuery(query: String, type: MediaType) async throws -> [TorrentResult] {
        []
    }

    func waitForFirstSearchToStart() async -> Bool {
        for _ in 0..<100 {
            if firstSearchContinuation != nil { return true }
            do { try await Task.sleep(for: .milliseconds(10)) } catch { return false }
        }
        return false
    }

    func unblockFirstSearchWithStaleResults() {
        firstSearchReleased = true
        firstSearchContinuation?.resume(returning: firstResults)
        firstSearchContinuation = nil
    }

    private func resumeFirstSearchIfNeeded(throwing error: Error) {
        firstSearchContinuation?.resume(throwing: error)
        firstSearchContinuation = nil
    }

    func searchCallCount() -> Int {
        searchCalls
    }
}

private actor RetryableDetailDebridManager: DetailDebridManaging {
    private var remainingResolveFailures: Int
    private var resolvedStream = Fixtures.stream(url: "https://cdn.example.com/retry-stream.mkv")
    private var resolveCalls = 0

    init(initialResolveFailures: Int = 1) {
        self.remainingResolveFailures = initialResolveFailures
    }

    func resolveCallCount() -> Int {
        resolveCalls
    }

    func checkCacheAcrossServices(hashes: [String]) async throws -> [String: (CacheStatus, DebridServiceType)] {
        [:]
    }

    func resolveStream(
        hash: String,
        preferredService: DebridServiceType?,
        magnetURI: String?,
        seasonNumber: Int?,
        episodeNumber: Int?
    ) async throws -> StreamInfo {
        resolveCalls += 1
        if remainingResolveFailures > 0 {
            remainingResolveFailures -= 1
            throw URLError(.timedOut)
        }
        return resolvedStream
    }
}

private actor RetryableDetailDownloadManager: DetailDownloadManaging {
    private var remainingEnqueueFailures = 1
    private var downloads: [DownloadTask] = []
    private var enqueueCalls = 0

    func enqueueCallCount() -> Int {
        enqueueCalls
    }

    func downloadCount() -> Int {
        downloads.count
    }

    func downloadStatuses(for taskIDs: Set<String>) async throws -> [String: DownloadStatus] {
        Dictionary(uniqueKeysWithValues: downloads.lazy.filter { taskIDs.contains($0.id) }.map { ($0.id, $0.status) })
    }

    func enqueueDownload(
        stream: StreamInfo,
        mediaId: String,
        episodeId: String?,
        mediaTitle: String,
        mediaType: String,
        posterPath: String?,
        seasonNumber: Int?,
        episodeNumber: Int?,
        episodeTitle: String?
    ) async throws -> DownloadTask {
        enqueueCalls += 1
        if remainingEnqueueFailures > 0 {
            remainingEnqueueFailures -= 1
            throw URLError(.cannotConnectToHost)
        }

        let task = DownloadTask(
            mediaId: mediaId,
            episodeId: episodeId,
            streamURL: stream.streamURL.absoluteString,
            fileName: stream.fileName,
            mediaTitle: mediaTitle,
            mediaType: mediaType,
            posterPath: posterPath,
            seasonNumber: seasonNumber,
            episodeNumber: episodeNumber,
            episodeTitle: episodeTitle
        )
        downloads.append(task)
        return task
    }
}

extension StubDebridManager {
    func failResolution(with error: Error) { resolveError = error }
}
