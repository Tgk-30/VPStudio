import Foundation
import Testing
#if os(visionOS)
import SwiftUI
import UIKit
#endif
@testable import VPStudio

@MainActor
@Suite("Next Episode from series details")
struct DetailNextPlaybackTests {
    private static let seriesID = "series-omdb-tt0910001"

    @Test(arguments: ["episode row", "Details action", "reviewed episode"])
    func aManualFinaleCompletionContinuesFromHomeAfterReopen(action: String) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("watch.sqlite").path
        let database = try DatabaseManager(path: path)
        let (model, app, metadata, _, indexer) = try await makeFixture(seasonCount: 2, database: database)
        let finale = Self.episode(season: 1, number: 2)
        let successor = Self.episode(season: 2, number: 1)
        try await database.saveWatchHistory(WatchHistory(id: "finale-checkpoint", mediaId: Self.seriesID,
            episodeId: finale.id, title: "Fixture Series", progress: 100, duration: 720,
            watchedAt: Date().addingTimeInterval(-60), isCompleted: false), catalogEpisode: finale)
        await model.loadDetail(preview: preview(for: finale), apiKey: "fixture")
        #expect(model.selectedEpisode?.id == finale.id)
        #expect(model.primaryPlaybackResumeTime == 100)

        switch action {
        case "episode row": await model.toggleEpisodeWatched(finale)
        case "Details action": await model.toggleCurrentWatchState()
        default:
            let edit = try #require(model.reviewWatchProgress(.episode, markWatched: true))
            #expect(await model.applyWatchProgress(edit) == nil)
        }

        #expect(await metadata.episodeRequests == [1, 2])
        #expect(await indexer.queries.isEmpty)
        #expect(app.activePlayerSession == nil)
        let reopened = try DatabaseManager(path: path)
        try await reopened.migrate()
        let history = try await reopened.fetchWatchHistory()
        #expect(history.count == 1)
        #expect(history.first?.isCompleted == true && history.first?.episodeId == finale.id)
        let home = DiscoverViewModel(database: reopened)
        await home.loadContinueWatching()
        let card = try #require(home.continueWatching.first)
        #expect(home.continueWatching.count == 1 && card.history == history.first)
        #expect(card.preview.episodeId == successor.id)
        #expect(card.preview.seasonNumber == 2 && card.preview.episodeNumber == 1)
        #expect(card.preview.episodeTitle == successor.title)
        let route = DiscoverNavigationPolicy.playNextRoute(for: card.preview, after: card.history)
        let selection = try #require(route.playbackRequest?.discoverPlayNext)
        #expect(try await reopened.isCurrentDiscoverPlayNext(selection, selectedEpisode: successor))
        #expect(!(try await reopened.isCurrentDiscoverPlayNext(selection, selectedEpisode: finale)))
        #expect(try await reopened.fetchDownloadedPlayNextTarget(mediaID: Self.seriesID)?.episode.id == successor.id)
        #expect(try await reopened.fetchWatchHistory() == history)

        #if os(visionOS)
        if action == "Details action", let output = ProcessInfo.processInfo.environment["VPSTUDIO_MANUAL_NEXT_OUTPUT"] {
            for size in [DynamicTypeSize.large, .accessibility5] {
                let renderer = ImageRenderer(content: MediaCardView(item: card.preview, presentation: .continueWatching,
                    offersNextEpisode: true)
                    .environment(\.dynamicTypeSize, size)
                    .environment(\.colorScheme, .dark))
                renderer.scale = 2
                let data = try #require(renderer.uiImage?.pngData())
                try data.write(to: URL(fileURLWithPath: output).appendingPathComponent("manual-finale-next-\(size).png"))
            }
        }
        #endif

        await model.toggleEpisodeWatched(finale)
        await home.loadContinueWatching()
        #expect(home.continueWatching.isEmpty)
        #expect(!(try await reopened.isCurrentDiscoverPlayNext(selection, selectedEpisode: successor)))
    }

    @Test(arguments: ["partial guide", "already watched", "newer checkpoint", "empty episode ID"])
    func manualCompletionNeverGuessesOrReplacesNewerProgress(condition: String) async throws {
        let (model, app, _, _, indexer) = try await makeFixture(seasonCount: 2)
        let opening = Self.episode(season: 1, number: 1)
        let successor = Self.episode(season: 1, number: 2)
        await model.loadDetail(preview: preview(for: opening), apiKey: "fixture")
        if condition == "partial guide" {
            model.episodes = [opening]
        } else if condition == "empty episode ID" {
            let unavailable = Episode(id: " ", mediaId: Self.seriesID, seasonNumber: 1, episodeNumber: 1)
            model.selectedEpisode = unavailable
            model.episodes = [unavailable, successor]
        }
        let edit = try #require(model.reviewWatchProgress(.episode, markWatched: true))
        if condition == "already watched" {
            try await app.database.saveWatchHistory(WatchHistory(id: "older-watch", mediaId: Self.seriesID,
                episodeId: successor.id, title: "Fixture Series", progress: 720, duration: 720,
                watchedAt: edit.reviewedAt.addingTimeInterval(-60), isCompleted: true), catalogEpisode: successor)
        } else if condition == "newer checkpoint" {
            try await app.database.saveWatchHistory(WatchHistory(id: "newer-save", mediaId: Self.seriesID,
                episodeId: opening.id, title: "Fixture Series", progress: 180, duration: 720,
                watchedAt: edit.reviewedAt.addingTimeInterval(60), isCompleted: false), catalogEpisode: opening)
        }
        #expect(await model.applyWatchProgress(edit) == nil)
        let home = DiscoverViewModel(database: app.database)
        await home.loadContinueWatching()
        #expect(try await app.database.fetchDiscoverEpisodeContinuations().isEmpty)
        #expect(await indexer.queries.isEmpty)
        if condition == "newer checkpoint" {
            #expect(home.continueWatching.first?.history.id == "newer-save")
            #expect(home.continueWatching.first?.history.progress == 180)
            #expect(home.continueWatching.first?.preview.episodeId == opening.id)
        } else {
            #expect(home.continueWatching.isEmpty)
        }
        if condition == "empty episode ID" { #expect(try await app.database.fetchWatchHistory().isEmpty) }
    }

    @Test func crossSeasonPrefetchUsesOnlySuccessorsCheckpointAndSource() async throws {
        let (model, app, metadata, debrid, indexer) = try await makeFixture(seasonCount: 2)
        let current = Self.episode(season: 1, number: 2)
        let successor = Self.episode(season: 2, number: 1)
        try await app.database.markEpisodeWatched(mediaId: Self.seriesID, episodeId: current.id, title: "Finale")
        await model.loadDetail(preview: preview(for: current), apiKey: "fixture")
        let action = try #require(model.nextPlaybackAction)
        #expect(action.origin.episodeID == current.id)
        #expect(action.episode.id == successor.id)

        // This newer save wasn't present when the Detail control was rendered.
        try await app.database.saveWatchHistory(WatchHistory(id: "next-progress", mediaId: Self.seriesID,
            episodeId: successor.id, title: "First of the next season", progress: 73.25, duration: 720,
            watchedAt: Date(), isCompleted: false))
        let prepared = try #require(try await model.prepareNextEpisodeForPlayback(action))
        #expect(prepared.episodeID == successor.id)
        #expect(prepared.checkpointID == "next-progress")
        #expect(model.primaryPlaybackResumeTime == 73.25)
        #expect(model.selectedSeason == 2)
        #expect(model.episodes.map(\.id) == [successor.id, Self.episode(season: 2, number: 2).id])
        #expect(model.episodeRailRestorationID == successor.id)
        #expect(await metadata.episodeRequests == [1, 2])

        let source = await model.resolvePrimaryPlaybackSource()
        guard case .instant(let stream, _) = source else {
            Issue.record("The resolved source should belong to the next episode")
            return
        }
        let request = model.makePlayerSessionRequest(stream: stream, preview: preview(for: current))
        #expect(request.episodeId == successor.id)
        #expect(await indexer.queries == [.init(season: 2, episode: 1)])
        #expect(await debrid.lastResolvedSeasonNumber == 2)
        #expect(await debrid.lastResolvedEpisodeNumber == 1)
        #expect(try await app.database.fetchWatchHistory().count == 2)
    }

    @Test func failedOrIncompleteNextSeasonCanBeCheckedWithoutLeavingTheFinale() async throws {
        let (model, app, metadata, _, indexer) = try await makeFixture(seasonCount: 2, usesResponseCache: true)
        let finale = Self.episode(season: 1, number: 2)
        let opener = Self.episode(season: 2, number: 1)
        let later = Self.episode(season: 2, number: 2)
        try await app.database.markEpisodeWatched(mediaId: Self.seriesID, episodeId: finale.id, title: "Finale")
        let history = try await app.database.fetchWatchHistory()
        await metadata.setReply(.failure, for: 2)
        await model.loadDetail(preview: preview(for: finale), apiKey: "fixture")

        let firstCheck = try #require(model.nextEpisodeSuggestion?.catalogCheck)
        #expect(firstCheck.state == .retry && firstCheck.nextSeason == 2)
        #expect(firstCheck.origin.episodeID == finale.id && model.nextPlaybackAction == nil)
        let firstRequests = await metadata.episodeRequests
        #expect(firstRequests.first == 1 && firstRequests.dropFirst().allSatisfy { $0 == 2 })
        #expect(firstRequests.contains(2))

        // A provider that returns S02E02 without S02E01 still has no verified opener.
        await metadata.setReply(.episodes([later]), for: 2)
        let started = model.checkNextEpisodeCatalog(firstCheck)
        #expect(started && model.nextEpisodeSuggestion?.catalogCheck?.state == .checking)
        #expect(!model.checkNextEpisodeCatalog(firstCheck))
        for _ in 0..<100 where model.nextEpisodeSuggestion?.catalogCheck?.state == .checking {
            try await Task.sleep(for: .milliseconds(10))
        }
        let retry = try #require(model.nextEpisodeSuggestion?.catalogCheck)
        #expect(retry.state == .retry && retry.attemptID != firstCheck.attemptID)
        #expect(model.nextPlaybackAction == nil && !model.checkNextEpisodeCatalog(firstCheck))
        let incompleteRequests = await metadata.episodeRequests
        #expect(incompleteRequests.count > firstRequests.count)

        // This retry must bypass the retained, nonempty but incomplete episode list.
        await metadata.setReply(nil, for: 2)
        #expect(model.checkNextEpisodeCatalog(retry))
        for _ in 0..<100 where model.nextPlaybackAction == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        let next = try #require(model.nextPlaybackAction)
        #expect(model.nextEpisodeSuggestion?.catalogCheck == nil && next.episode.id == opener.id)
        let refreshedRequests = await metadata.episodeRequests
        #expect(refreshedRequests.count > incompleteRequests.count && refreshedRequests.dropFirst().allSatisfy { $0 == 2 })
        #expect(model.selectedSeason == 1 && model.selectedEpisode?.id == finale.id)
        #expect(try await app.database.fetchWatchHistory() == history)
        #expect(await indexer.queries.isEmpty && app.activePlayerSession == nil)

        try await app.database.saveWatchHistory(WatchHistory(id: "next-opener-resume", mediaId: Self.seriesID,
            episodeId: opener.id, title: "Season opener", progress: 73.25, duration: 720,
            watchedAt: Date(), isCompleted: false), catalogEpisode: opener)
        let prepared = try #require(try await model.prepareNextEpisodeForPlayback(next))
        #expect(prepared.episodeID == opener.id && prepared.checkpointID == "next-opener-resume")
        #expect(model.primaryPlaybackResumeTime == 73.25 && model.selectedSeason == 2)
        #expect(await indexer.queries.isEmpty && app.activePlayerSession == nil)
    }

    @Test func explicitSeasonCheckRefreshesOnlyThatSeasonThroughTheNestedCaches() async throws {
        let wire = NextSeasonRefreshWire()
        let session = URLProtocolHarness.makeSession(handler: wire.respond)
        defer { session.invalidateAndCancel() }
        let config = MetadataProviderConfiguration(omdbApiKey: "fixture")
        let cache = MetadataResponseCache()
        let raw = OMDbService(apiKey: "fixture", session: session)
        let nested = CachingMetadataProvider(wrapping: raw, configuration: config, namespace: .authoritativeOMDb, cache: cache)
        let provider = CachingDetailMetadataProvider(wrapping: CompositeMetadataProvider(omdbProvider: nested, tmdbProvider: nil),
            configuration: config, cache: cache)
        let id = "tt0910001"
        #expect(try await provider.getEpisodes(id: id, type: .series, season: 2).map(\.episodeNumber) == [2])
        #expect(try await provider.getEpisodes(id: id, type: .series, season: 3).map(\.episodeNumber) == [1])
        let (refreshed, neighbor) = try await EpisodeCatalogReadPolicy.$freshSeason.withValue(2) {
            let refreshed = try await provider.getEpisodes(id: id, type: .series, season: 2)
            let neighbor = try await provider.getEpisodes(id: id, type: .series, season: 3)
            return (refreshed, neighbor)
        }
        #expect(refreshed.map(\.episodeNumber) == [1] && neighbor.map(\.episodeNumber) == [1])
        #expect(try await provider.getEpisodes(id: id, type: .series, season: 2).map(\.episodeNumber) == [1])
        #expect(wire.servedSeasons == [2, 3, 2])
    }

    @Test func explicitOMDbReadBypassesThePersistedSeasonWithoutEvictingOtherKeys() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let initial = OMDbSharedResponseStore(directoryURL: directory)
        let incomplete = Data("Only episode two".utf8)
        _ = try await initial.data(for: "season2") { incomplete }
        let neighbor = Data("Season three".utf8)
        _ = try await initial.data(for: "season3") { neighbor }
        let reopened = OMDbSharedResponseStore(directoryURL: directory)
        let complete = Data("Verified opener".utf8)
        let refreshed = try await reopened.data(for: "season2", refreshCachedValue: true) { complete }
        #expect(refreshed == complete)
        let later = OMDbSharedResponseStore(directoryURL: directory)
        let persisted = try await later.data(for: "season2") {
            Issue.record("The refreshed response should be retained.")
            return incomplete
        }
        let otherSeason = try await later.data(for: "season3") {
            Issue.record("A scoped refresh must not evict another season.")
            return incomplete
        }
        #expect(persisted == complete && otherSeason == neighbor)
    }

    @Test func partialSeasonAndUnwatchedEpisodeNeverOfferACrossSeasonCheck() async throws {
        let (model, app, metadata, _, _) = try await makeFixture(seasonCount: 2)
        let finale = Self.episode(season: 1, number: 2)
        let first = Self.episode(season: 1, number: 1)
        await metadata.setReply(.failure, for: 2)
        await model.loadDetail(preview: preview(for: finale), apiKey: "fixture")
        #expect(model.nextEpisodeSuggestion == nil)
        try await app.database.markEpisodeWatched(mediaId: Self.seriesID, episodeId: first.id, title: "First")
        model.selectEpisode(first)
        model.episodes = [first]
        await model.loadEpisodeWatchStates()
        #expect(model.currentWatchStatusState == .watched)
        #expect(model.nextEpisodeSuggestion == nil)
    }

    #if os(visionOS)
    @Test func nextSeasonCheckReflowsAtLargestTextAndDoesNotInvokeItsAction() throws {
        let origin = DetailPrimaryPlaybackIdentity(mediaID: Self.seriesID, type: .series,
            episodeID: Self.episode(season: 1, number: 2).id, checkpointID: nil, checkpointDate: nil, revision: 0)
        let output = ProcessInfo.processInfo.environment["VPSTUDIO_NEXT_SEASON_RENDER"]
        for (suffix, size, width) in [("standard", DynamicTypeSize.large, 580), ("largest", .accessibility5, 420)] {
            for (name, state) in [("retry", DetailNextEpisodeCatalogCheck.State.retry), ("checking", .checking)] {
                let check = DetailNextEpisodeCatalogCheck(origin: origin, nextSeason: 2, state: state, attemptID: UUID())
                let view = DetailNextEpisodeCatalogRow(check: check) { Issue.record("Rendering must not check the guide.") }
                    .padding(24)
                    .frame(width: CGFloat(width), alignment: .leading)
                    .background(VPColor.contentPlane)
                    .environment(\.colorScheme, .dark)
                    .environment(\.dynamicTypeSize, size)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                let image = try #require(renderer.uiImage)
                #expect(image.cgImage?.width == width * 2)
                #expect(image.size.height <= 300)
                if let output {
                    try #require(image.pngData()).write(to: URL(fileURLWithPath: output).appending(path: "\(name)-\(suffix).png"))
                }
            }
        }
    }
    #endif

    @Test func playNextWaitsForItsQueuedResumeWithoutWaitingForAnotherEpisode() async throws {
        let (model, app, _, _, indexer) = try await makeFixture(seasonCount: 2)
        let current = Self.episode(season: 1, number: 2)
        let next = Self.episode(season: 2, number: 1)
        let sibling = Self.episode(season: 2, number: 2)
        let opaque = Episode(id: "episode-omdb-tt9977701", mediaId: Self.seriesID, seasonNumber: 2, episodeNumber: 1)
        let old = WatchHistory(id: "old-next", mediaId: Self.seriesID, episodeId: next.id, title: "Fixture Series",
            progress: 26.5, duration: 720, watchedAt: Date(timeIntervalSince1970: 1000), isCompleted: false)
        try await app.database.markEpisodeWatched(mediaId: Self.seriesID, episodeId: current.id, title: "Finale")
        try await app.database.saveWatchHistory(old, catalogEpisode: next)
        await model.loadDetail(preview: preview(for: current), apiKey: "fixture")
        let action = try #require(model.nextPlaybackAction)
        #expect(action.episode.id == next.id)

        let (position, releasePosition) = AsyncStream<Void>.makeStream()
        let (other, releaseOther) = AsyncStream<Void>.makeStream()
        defer { releasePosition.finish(); releaseOther.finish() }
        var arrived = false, siblingArrived = false
        let write = app.playbackCheckpointQueue.enqueue(
            checkpoint: .init(mediaID: Self.seriesID, episodeID: opaque.id), catalogEpisode: opaque
        ) {
            arrived = true
            for await _ in position {}
            do {
                try await app.database.saveEpisodes([opaque])
                var fresh = old
                fresh.id = "last-next"
                fresh.episodeId = opaque.id
                fresh.watchedAt = old.watchedAt.addingTimeInterval(1)
                fresh.progress = 47.5
                try await app.database.saveWatchHistory(fresh, catalogEpisode: opaque)
            } catch { Issue.record(error) }
        }
        for _ in 0..<100 where !arrived { try await Task.sleep(for: .milliseconds(5)) }
        try #require(arrived)
        let later = app.playbackCheckpointQueue.enqueue(checkpoint: .init(mediaID: Self.seriesID, episodeID: sibling.id)) {
            siblingArrived = true
            for await _ in other {}
        }
        var outcome: Result<DetailPrimaryPlaybackIdentity?, Error>?
        let prepare = Task {
            do { outcome = .success(try await model.prepareNextEpisodeForPlayback(action)) }
            catch { outcome = .failure(error) }
        }
        // A responsive prior build settles just the SQL read here.
        for _ in 0..<30 where outcome == nil { try await Task.sleep(for: .milliseconds(5)) }
        let returnedBeforeClose = outcome != nil
        #expect(!returnedBeforeClose)
        #expect(await indexer.queries.isEmpty)
        releasePosition.finish()
        for _ in 0..<100 where !siblingArrived || outcome == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(siblingArrived && outcome != nil)
        releaseOther.finish()
        await write.value
        await later.value
        await prepare.value
        let result = try #require(outcome).get()
        let prepared = try #require(result)
        #expect(prepared.episodeID == next.id)
        #expect(prepared.checkpointID == "last-next")
        let selectedTime = model.primaryPlaybackResumeTime
        #expect(selectedTime == 47.5)
        #expect(model.selectedSeason == 2 && model.selectedEpisode?.id == next.id)
    }

    @Test func sameSeasonOffersNextOnlyForWatchedAndRejectsOldButtonAfterRetarget() async throws {
        let (model, app, _, _, indexer) = try await makeFixture(seasonCount: 1)
        let first = Self.episode(season: 1, number: 1)
        let last = Self.episode(season: 1, number: 2)
        await model.loadDetail(preview: preview(for: first), apiKey: "fixture")
        #expect(model.nextPlaybackAction == nil)
        try await app.database.markEpisodeWatched(mediaId: Self.seriesID, episodeId: first.id, title: "First")
        await model.loadEpisodeWatchStates()
        let stale = try #require(model.nextPlaybackAction)
        model.selectEpisode(last)
        model.selectEpisode(first)
        #expect(try await model.prepareNextEpisodeForPlayback(stale) == nil)
        #expect(model.selectedEpisode?.id == first.id)
        let fresh = try #require(model.nextPlaybackAction)
        #expect(try await model.prepareNextEpisodeForPlayback(fresh)?.episodeID == last.id)
        #expect(model.primaryPlaybackResumeTime == nil)
        #expect(model.nextPlaybackAction == nil)
        #expect(await indexer.queries.isEmpty)
    }

    private static func episode(season: Int, number: Int) -> Episode {
        Episode(id: "fixture-s\(season)e\(number)", mediaId: seriesID, seasonNumber: season,
                episodeNumber: number, title: "Episode \(number)")
    }

    private func preview(for episode: Episode) -> MediaPreview {
        MediaPreview(id: Self.seriesID, type: .series, title: "Fixture Series", episodeId: episode.id,
                     seasonNumber: episode.seasonNumber, episodeNumber: episode.episodeNumber)
    }

    private func makeFixture(seasonCount: Int, database: DatabaseManager? = nil, usesResponseCache: Bool = false) async throws ->
        (DetailViewModel, AppState, NextMetadata, StubDebridManager, NextIndexer) {
        let db = try database ?? DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let keys = TestSecretStore()
        let app = AppState(database: db, secretStore: keys, settingsManager: SettingsManager(database: db, secretStore: keys))
        let media = MediaItem(id: Self.seriesID, type: .series, title: "Fixture Series")
        let metadata = NextMetadata(media: media, catalog: (1...seasonCount).map { season in
            [Self.episode(season: season, number: 1), Self.episode(season: season, number: 2)]
        })
        let indexer = NextIndexer()
        let debrid = StubDebridManager()
        await debrid.setResolvedStream(Fixtures.stream(url: "https://8.8.8.8/episode.mp4", fileName: "episode.mp4"))
        let cache = MetadataResponseCache()
        let model = DetailViewModel(appState: app, metadataProviderFactory: { _ in metadata },
            metadataConfigurationProviderFactory: { configuration in
                if usesResponseCache {
                    return CachingDetailMetadataProvider(wrapping: metadata, configuration: configuration, cache: cache)
                }
                return metadata
            },
            indexerManager: indexer, debridManager: debrid, downloadManager: StubDownloadManager())
        return (model, app, metadata, debrid, indexer)
    }
}

private final class NextSeasonRefreshWire: @unchecked Sendable {
    private let lock = NSLock()
    private var seasons: [Int] = []
    var servedSeasons: [Int] { lock.withLock { seasons } }

    func respond(_ request: URLRequest) throws -> (HTTPURLResponse, Data) {
        let url = try #require(request.url)
        let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        let seasonValue = try #require(query.first { $0.name == "Season" }?.value)
        let season = try #require(Int(seasonValue))
        let episode = lock.withLock {
            let isIncomplete = season == 2 && !seasons.contains(season)
            seasons.append(season)
            return isIncomplete ? 2 : 1
        }
        let data = Data(#"{"Response":"True","Season":"\#(season)","Episodes":[{"Title":"Fixture","Episode":"\#(episode)"}]}"#.utf8)
        let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]))
        return (response, data)
    }
}

private actor NextMetadata: DetailMetadataProviding {
    enum Reply: Sendable {
        case failure
        case episodes([Episode])
    }

    let media: MediaItem
    let catalog: [[Episode]]
    private(set) var episodeRequests: [Int] = []
    private var replies: [Int: Reply] = [:]

    init(media: MediaItem, catalog: [[Episode]]) {
        self.media = media
        self.catalog = catalog
    }

    func getDetail(id: String, type: MediaType) async throws -> MediaItem { media }

    func getSeasons(id: String, type: MediaType) async throws -> [Season] {
        catalog.enumerated().map { index, episodes in
            Season(id: index + 1, seasonNumber: index + 1, name: "Season \(index + 1)", episodeCount: episodes.count)
        }
    }

    func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] {
        episodeRequests.append(season)
        switch replies[season] {
        case .failure: throw URLError(.timedOut)
        case .episodes(let episodes): return episodes
        case nil: return catalog.indices.contains(season - 1) ? catalog[season - 1] : []
        }
    }

    func setReply(_ reply: Reply?, for season: Int) { replies[season] = reply }

    func getRecommendations(tmdbId: Int, type: MediaType, page: Int) async throws -> MetadataSearchResult {
        MetadataSearchResult(items: [], page: page, totalPages: 1, totalResults: 0)
    }
}

private actor NextIndexer: DetailIndexerManaging {
    struct Query: Equatable, Sendable {
        let season: Int?
        let episode: Int?
    }

    private(set) var queries: [Query] = []

    func initialize() async throws {}

    func search(imdbId: String, type: MediaType, season: Int?, episode: Int?) async throws -> [TorrentResult] {
        queries.append(Query(season: season, episode: episode))
        guard season == 2, episode == 1 else { return [] }
        return [Fixtures.torrent(hash: String(repeating: "a", count: 40),
                                title: "Fixture.Series.S02E01", cached: true)]
    }

    func searchByQuery(query: String, type: MediaType) async throws -> [TorrentResult] { [] }
}
