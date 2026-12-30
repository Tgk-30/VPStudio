import AVFoundation
import Foundation
import os
import Testing
@testable import VPStudio

@MainActor
@Suite("Episode source selection handoff")
struct PlayerEpisodeSourceSelectionTests {
    @Test func findingMoreSourcesKeepsTheMovieWindowAndExpandedPlayerOpen() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let player = try String(contentsOf: root.appending(path: "VPStudio/Views/Windows/Player/PlayerView.swift"),
                                encoding: .utf8)
        func region(_ start: String, _ end: String) throws -> Substring {
            let from = try #require(player.range(of: start)).lowerBound
            let to = try #require(player.range(of: end, range: from..<player.endIndex)).lowerBound
            return player[from..<to]
        }
        let windowed = try region("private func playerSourceChoiceList", "private var windowedSourceContext")
        let expanded = try region("private func expandedSourceList", "private func requestExpandedSource")
        #expect(windowed.contains("readySearch:"))
        #expect(expanded.contains("readySearch:"))
        #expect(!windowed.contains("currentSourceSearchAction("))
        #expect(!expanded.contains("currentSourceSearchAction("))
    }

    private let next = PlayerSessionRequest.NextEpisodeCandidate(
        episodeId: "series-s2e1", seasonNumber: 2, episodeNumber: 1, title: "Season two premiere"
    )

    private func session() -> PlayerSessionRequest {
        PlayerSessionRequest(stream: Fixtures.stream(), mediaTitle: "Series", mediaId: "omdb:series:tt1234567",
                             imdbId: "tt1234567", tmdbId: 123, posterPath: "/poster.jpg", backdropPath: "/backdrop.jpg",
                             episodeId: "series-s1e8", nextEpisode: next)
    }

    private func resolveReady(_ row: TorrentResult, target: PlayerInSessionSourceTarget, in model: DetailViewModel,
                              ownsPage: @MainActor () -> Bool = { true }) async -> DetailManualPlaybackSource {
        #if VPSTUDIO_READY_ROW_OWNERSHIP_BASELINE
        return await target.resolve(row.id, in: model, ownsPage: ownsPage)
        #else
        return await target.resolve(row, in: model, ownsPage: ownsPage)
        #endif
    }

    @Test func inSessionSearchNeedsExactEpisodeOwnershipAndAnOnlineScope() throws {
        let app = IsolatedAppState.make(testHooks: .init())
        var request = session()
        request.episodeId = "opaque-episode"
        app.activePlayerSession = request
        #expect(app.inSessionSourceTarget(sessionID: request.id, episodeID: request.episodeId) == nil)
        request.pendingNextEpisodeLookup = .init(season: 2, episode: 4)
        app.activePlayerSession = request
        let target = try #require(app.inSessionSourceTarget(sessionID: request.id, episodeID: request.episodeId))
        #expect(target.preview.seasonNumber == 2 && target.preview.episodeNumber == 4)
        #expect(app.inSessionSourceTarget(sessionID: request.id, episodeID: "another-episode") == nil)
        #expect(app.inSessionSourceTarget(sessionID: UUID(), episodeID: request.episodeId) == nil)
        request.playbackScope = .downloadsOnly
        app.activePlayerSession = request
        #expect(app.inSessionSourceTarget(sessionID: request.id, episodeID: request.episodeId) == nil)
    }

    @Test func readySourceFinderUsesThePlayingEpisodeAndNeverStartsATransfer() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let secrets = TestSecretStore()
        let settings = SettingsManager(database: database, secretStore: secrets)
        let app = AppState(database: database, secretStore: secrets, settingsManager: settings)
        var request = session()
        request.episodeId = "s2e4"
        let ready = finderSource(letter: "a", episode: 4, cached: true)
        let context = try #require(StreamRecoveryContext(infoHash: ready.infoHash, preferredService: .torBox,
            seasonNumber: 2, episodeNumber: 4, mediaID: "series-omdb-tt1234567", mediaType: .series, torrentId: "424",
            resolvedDebridService: DebridServiceType.torBox.rawValue, resolvedFileName: "Series.S02E04.mkv",
            resolvedFileSizeBytes: 1_000))
        request.stream = Fixtures.stream(url: "https://93.184.216.34/first-link", fileName: "Series.S02E04.mkv",
            debridService: DebridServiceType.torBox.rawValue, recoveryContext: context)
        app.activePlayerSession = request
        let target = try #require(app.inSessionSourceTarget(sessionID: request.id, episodeID: "s2e4"))
        let unready = finderSource(letter: "b", episode: 4, cached: false)
        let neighbor = finderSource(letter: "c", episode: 5, cached: true)
        let indexer = StubIndexerManager()
        await indexer.setSearchResults([neighbor, unready, ready])
        let delivered = request.stream.withStreamURL(try #require(URL(string: "https://93.184.216.34/delivery")))
        let resolver = FinderReadyResolver(stream: delivered)
        let downloads = StubDownloadManager()
        let model = DetailViewModel(appState: app, indexerManager: indexer, debridManager: resolver,
                                    yawfStreamProvider: EmptyFinderServer(), downloadManager: downloads)
        target.configure(model)
        await model.prepareEpisodeSourceSelection()
        #expect(target.readyRows(in: model).map(\.id) == [ready.id])
        for refused in [unready, neighbor] {
            if case .failed = await resolveReady(refused, target: target, in: model) {} else {
                Issue.record("Finder should not resolve an unconfirmed or neighboring episode.")
            }
        }
        let shown = try #require(target.readyRows(in: model).first)
        let result = await resolveReady(shown, target: target, in: model)
        guard case .ready(let stream) = result else { Issue.record("Expected the cached copy."); return }
        #expect(stream.streamURL == delivered.streamURL)
        #expect(stream.id != request.stream.id)
        #expect(PlayerViewStatePolicy.streamTransitionPlan(from: request.stream, to: stream) != nil)
        let playing = PlayerSourceChoicePolicy.ReadyFinderPlayback(stream: request.stream, hasFailed: false)
        #expect(PlayerSourceChoicePolicy.readyFinderRelation(stream, current: playing) == .currentVersion)
        #expect(PlayerSourceChoicePolicy.isCurrentReadyFinderRow(ready, observation: .init(row: ready, resolved: stream),
            current: playing))
        #expect(await resolver.calls == ["\(ready.infoHash):2:4"])
        #expect(try await downloads.listDownloads().isEmpty)
        #expect(app.activePlayerSession == request && app.episodeSourceSelection == nil)

        var successor = request
        successor.episodeId = "s2e5"
        let successorTarget = try #require(PlayerInSessionSourceTarget(session: successor, episodeID: "s2e5"))
        #expect(successorTarget.readyRows(in: model).isEmpty)
        if case .superseded = await resolveReady(shown, target: successorTarget, in: model) {} else {
            Issue.record("A changed episode cannot reuse the retired finder’s rows.")
        }
        #expect(await resolver.calls == ["\(ready.infoHash):2:4"])
    }

    #if os(visionOS)
    @Test func aRefusedEpisodeCanFindAnExpandedVersionWithoutRestartingOrDownloading() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let app = AppState(database: database, secretStore: TestSecretStore())
        var request = session()
        request.episodeId = "s2e4"
        let source = Fixtures.stream(url: "https://93.184.216.34/original", fileName: "Series.S02E04.mpg")
        request.stream = source
        request.availableStreams = [source]
        app.activePlayerSession = request
        let target = try #require(app.inSessionSourceTarget(sessionID: request.id, episodeID: request.episodeId))
        let failure = AVPlayerEngine.startupFailure(statusCode: 0, comment: nil, itemError:
            NSError(domain: AVFoundationErrorDomain, code: AVError.Code.fileFormatNotRecognized.rawValue))
        let native = PlayerPlaybackEngineRoute(streamID: source.id, playbackMode: .apple,
            orderedEngines: PlayerEngineSelector().engineOrder(for: source, playbackMode: .apple))
        let retry = try #require(native.compatibilityRecovery(after: [failure], for: source, current: source,
            scope: .standard, requiresNative: false, hasStarted: false, requestsPlayback: true))
        let search = try #require(PlayerAppleTheaterPolicy.ExpansionSearch(target: target,
            context: .init(sourceID: source.id, sourceRevision: UUID(), episodeID: request.episodeId, scope: .standard),
            queue: request.availableStreams, generation: app.dataMutationGeneration))
        let offer = PlayerAppleTheaterPolicy.viewingOffer(readiness: .compatibility,
            activeEngine: retry.engineOrder(for: source.id).first, savedMode: retry.playbackMode,
            isPreparing: false, sourceAdmitsAVPlayer: !retry.isCompatibilityRecovery(for: source.id), expansionSearch: search)
        try #require(offer.acceptsPrimary(.findForExpansion(search)))
        let route = PlayerReadySourceFinderRoute(isExpanded: false, windowedMode: offer.route.savedDefault,
            onlyExpandedCandidates: offer.offersExpansionVersions)
        let ready = finderSource(letter: "a", episode: 4, cached: true)
        let indexer = StubIndexerManager()
        await indexer.setSearchResults([finderSource(letter: "b", episode: 5, cached: true),
                                        finderSource(letter: "c", episode: 4, cached: false), ready])
        let other = Fixtures.stream(url: "https://93.184.216.34/another", fileName: "Series.S02E04.mp4")
        let resolver = FinderReadyResolver(stream: other)
        let downloads = StubDownloadManager()
        let model = DetailViewModel(appState: app, indexerManager: indexer, debridManager: resolver,
            yawfStreamProvider: EmptyFinderServer(), downloadManager: downloads)
        defer { model.cancelInFlightWork() }
        target.configure(model)
        route.apply(to: model.torrentSearch)
        await model.prepareEpisodeSourceSelection()
        try #require(route.requiresAppleExpanded && route.owns(model.torrentSearch))
        let rows = target.readyRows(in: model)
        #expect(rows.map(\.id) == [ready.id])
        #expect(await resolver.calls.isEmpty)
        let chosen = try #require(rows.first)
        guard case .ready(let result) = await resolveReady(chosen, target: target, in: model) else {
            Issue.record("Expected the selected S2E4 version."); return
        }
        let playing = PlayerSourceChoicePolicy.ReadyFinderPlayback(stream: source, hasFailed: false,
            refusals: retry.expansionRefusals(for: source))
        #expect(PlayerSourceChoicePolicy.readyFinderRelation(source, current: playing, mode: .apple) == .refusedCopy(.apple))
        #expect(PlayerSourceChoicePolicy.readyFinderRelation(result, current: playing, mode: .apple) == nil)
        #expect(await resolver.calls == ["\(ready.infoHash):2:4"])
        #expect(try await downloads.listDownloads().isEmpty)
        #expect(app.activePlayerSession == request && app.episodeSourceSelection == nil)
    }
    #endif

    @Test(arguments: ["before-tap", "during-check", "swarm", "filtered", "reordered"])
    func reusingAReadyRowIDDoesNotAuthorizeANewProviderOrAnExcludedVersion(_ change: String) async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let secrets = TestSecretStore()
        let app = AppState(database: database, secretStore: secrets)
        var request = session()
        request.episodeId = "s2e4"
        app.activePlayerSession = request
        let target = try #require(app.inSessionSourceTarget(sessionID: request.id, episodeID: request.episodeId))
        let ready = finderSource(letter: "a", episode: 4, cached: true)
        let bound = Fixtures.stream(url: "https://93.184.216.34/ready", fileName: "Series.S02E04.mkv")
        let release = AsyncStream<Void>.makeStream()
        defer { release.continuation.finish() }
        let holdsResolution = ["during-check", "filtered", "reordered"].contains(change)
        let resolver = FinderReadyResolver(stream: bound) {
            if holdsResolution {
                var gate = release.stream.makeAsyncIterator()
                _ = await gate.next()
            }
        }
        let downloads = StubDownloadManager()
        let model = DetailViewModel(appState: app, indexerManager: StubIndexerManager(), debridManager: resolver,
                                    yawfStreamProvider: EmptyFinderServer(), downloadManager: downloads)
        target.configure(model)
        model.torrentSearch.setSearchResults([ready], initialBatchSize: 6)
        let shown = try #require(target.readyRows(in: model).first)
        var replacement = shown
        if change == "swarm" {
            replacement.seeders += 8; replacement.leechers += 1
        } else {
            replacement.cachedOnService = DebridServiceType.realDebrid.rawValue
        }
        #expect(replacement.id == shown.id && replacement != shown)

        let result: DetailManualPlaybackSource
        if holdsResolution {
            let pending = Task { await resolveReady(shown, target: target, in: model) }
            let deadline = ContinuousClock.now + .seconds(2)
            while await resolver.calls.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
            #expect(await resolver.calls.count == 1)
            if change == "filtered" {
                model.torrentSearch.setReleaseSearchText("Different release")
                #expect(target.readyRows(in: model).isEmpty)
            } else if change == "reordered" {
                let other = finderSource(letter: "b", episode: 4, cached: true)
                // Keep the pending choice genuinely off-page, past the single trailing match.
                let middle = finderSource(letter: "c", episode: 4, cached: true)
                model.torrentSearch.setSearchResults([other, middle, shown], initialBatchSize: 1)
                #expect(target.readyRows(in: model).map(\.id) == [other.id])
            } else {
                model.torrentSearch.setSearchResults([replacement], initialBatchSize: 6)
            }
            release.continuation.finish()
            result = await pending.value
        } else {
            model.torrentSearch.setSearchResults([replacement], initialBatchSize: 6)
            result = await resolveReady(shown, target: target, in: model)
        }

        switch (change, result) {
        case ("before-tap", .failed): #expect(await resolver.calls.isEmpty)
        case ("during-check", .superseded), ("filtered", .superseded):
            #expect(await resolver.preferredServices == [.torBox])
        case ("swarm", .ready(let stream)), ("reordered", .ready(let stream)):
            #expect(stream.streamURL == bound.streamURL)
            #expect(await resolver.preferredServices == [.torBox])
        default: Issue.record("The Finder did not retain the exact ready-row choice.")
        }
        if change == "before-tap" || change == "during-check" {
            let fresh = try #require(target.readyRows(in: model).first)
            if case .ready = await resolveReady(fresh, target: target, in: model) {} else {
                Issue.record("The newly displayed provider must still be selectable.")
            }
            #expect(await resolver.preferredServices.compactMap { $0 }.last == .realDebrid)
        }
        #expect(try await downloads.listDownloads().isEmpty)
        #expect(app.activePlayerSession == request && app.episodeSourceSelection == nil)
    }

    @Test func readyFinderUsesOriginalTitleAndAirYearFromThePlayingEpisode() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let secrets = TestSecretStore()
        let app = AppState(database: database, secretStore: secrets)
        let imdb = "tt29144001", mediaID = "series-omdb-tt29144001"
        let title = "Northbound at Night", original = "北行き夜行列車"
        let laterEpisode = Episode(id: "northbound-s2e4", mediaId: mediaID,
            seasonNumber: 2, episodeNumber: 4, title: "The Crossing", airDate: "2025-03-03")
        let readyHash = String(repeating: "a", count: 40)
        let releaseTitle = original + ".2025.S02E04.1080p.H264"
        let requests = OSAllocatedUnfairLock(initialState: [String]())
        let session = URLProtocolHarness.makeSession { request in
            let url = try #require(request.url)
            let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "query" })?.value)
            requests.withLock { $0.append(query) }
            let rows: [[String: String]] = query == original + " S02E04" ? [
                ["title": releaseTitle, "infoHash": readyHash],
                ["title": original + ".2023.S02E04.1080p.H264", "infoHash": String(repeating: "b", count: 40)],
                ["title": original + ".2025.S02E05.1080p.H264", "infoHash": String(repeating: "c", count: 40)],
                ["title": original + ".Behind.The.Scenes.S02E04.1080p.H264", "infoHash": String(repeating: "d", count: 40)]
            ] : []
            let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (response, try JSONSerialization.data(withJSONObject: rows))
        }
        defer { session.invalidateAndCancel() }
        let indexer = IndexerManager(database: database, secretStore: secrets, indexers: [
            TorznabIndexer(name: "Original titles", baseURL: "https://8.8.8.8/catalog",
                endpointPath: "/api/v1/search", session: session)
        ], hasInitialized: true)
        let delivered = Fixtures.stream(url: "https://93.184.216.34/different-version",
            fileName: releaseTitle + ".mp4", debridService: DebridServiceType.torBox.rawValue)
        let resolver = FinderReadyResolver(stream: delivered, cacheResults: [
            readyHash: (.cached(fileId: "1", fileName: delivered.fileName, fileSize: delivered.sizeBytes), .torBox)
        ])
        let downloads = StubDownloadManager()
        let detail = DetailViewModel(appState: app, indexerManager: indexer, debridManager: resolver,
                                     yawfStreamProvider: EmptyFinderServer(), downloadManager: downloads)
        var media = MediaItem(id: mediaID, type: .series, title: title, year: 2021, tmdbId: 427_293)
        media.catalogOriginalTitle = original
        detail.mediaItem = media
        detail.selectedSeason = 2
        detail.selectedEpisode = laterEpisode
        let request = detail.makePlayerSessionRequest(stream: Fixtures.stream(fileName: "Existing.S02E04.mp4"),
            preview: .init(id: imdb, type: .series, title: title, year: 2021))
        app.activePlayerSession = request
        let target = try #require(app.inSessionSourceTarget(sessionID: request.id, episodeID: laterEpisode.id))
        let finder = DetailViewModel(appState: app, indexerManager: indexer, debridManager: resolver,
                                     yawfStreamProvider: EmptyFinderServer(), downloadManager: downloads)
        defer { finder.cancelInFlightWork() }
        target.configure(finder)
        await finder.prepareEpisodeSourceSelection()
        let deadline = ContinuousClock.now + .seconds(2)
        while finder.isCheckingSourceAvailability, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(requests.withLock { $0 } == ["{ImdbId:\(imdb)} {Season:2} {Episode:4}",
            title + " S02E04", original + " S02E04"])
        #expect(finder.torrentSearch.allResultsSnapshot.map(\.title) == [releaseTitle])
        let rows = target.readyRows(in: finder)
        #expect(rows.map(\.infoHash) == [readyHash])
        #expect(await resolver.calls.isEmpty)
        guard let row = rows.first,
              case .ready(let stream) = await resolveReady(row, target: target, in: finder) else {
            Issue.record("The exact later-season ready release must be usable from Playback Sources.")
            return
        }
        #expect(stream.streamURL == delivered.streamURL)
        #expect(await resolver.calls == ["\(readyHash):2:4"])
        #expect(try await downloads.listDownloads().isEmpty)
        #expect(app.activePlayerSession == request && app.episodeSourceSelection == nil)
    }

    @Test func readyFinderIgnoresOriginalNamesAndAirDatesFromOtherIdentities() throws {
        let app = IsolatedAppState.make(testHooks: .init())
        var request = session()
        let detailsID = try #require(request.tmdbId)
        let exact = Episode(id: try #require(request.episodeId), mediaId: request.mediaId,
            seasonNumber: 1, episodeNumber: 8, airDate: "2026-11-18")
        let preview = MediaPreview(id: request.mediaId, type: .series, title: request.mediaTitle,
            year: 2021, tmdbId: detailsID, catalogOriginalTitle: "Unconfirmed Preview")
        var media = MediaItem(id: request.mediaId, type: .series, title: request.mediaTitle,
            year: 2021, tmdbId: detailsID)
        media.catalogOriginalTitle = "北行き夜行列車"
        let model = DetailViewModel(appState: app)
        request.mediaDetails = PlayerMediaDetails(media: media, preview: preview)
        request.tmdbId = detailsID + 1
        var neighbor = exact
        neighbor.id = "series-s1e7"
        neighbor.episodeNumber = 7
        request.episodeDetails = PlayerEpisodeDetails(neighbor)
        let mismatched = try #require(PlayerInSessionSourceTarget(session: request, episodeID: exact.id))
        mismatched.configure(model)
        #expect(model.mediaItem?.catalogOriginalTitle == nil && model.selectedEpisode?.airDate == nil)
        #expect(model.selectedEpisode?.id == exact.id && model.selectedEpisode?.episodeNumber == 8)

        request.tmdbId = detailsID
        request.mediaDetails = PlayerMediaDetails(media: nil, preview: preview)
        request.episodeDetails = PlayerEpisodeDetails(exact)
        let previewOnly = try #require(PlayerInSessionSourceTarget(session: request, episodeID: exact.id))
        previewOnly.configure(model)
        #expect(model.mediaItem?.catalogOriginalTitle == nil)
        #expect(model.selectedEpisode?.airDate == exact.airDate)

        request.mediaDetails = PlayerMediaDetails(media: media, preview: preview)
        let archive = try JSONEncoder().encode(request)
        let archivedKeys = try #require(JSONSerialization.jsonObject(with: archive) as? [String: String]).keys
        #expect(Set(archivedKeys) == ["id"])
        let restored = try JSONDecoder().decode(PlayerSessionRequest.self, from: archive)
        #expect(PlayerInSessionSourceTarget(session: restored, episodeID: nil) == nil)
    }

    @Test func readyFinderFiltersTheWholeRankedEpisodeBeforePagingOrResolving() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let secrets = TestSecretStore()
        let settings = SettingsManager(database: database, secretStore: secrets)
        let app = AppState(database: database, secretStore: secrets, settingsManager: settings)
        var request = session()
        request.episodeId = "s2e4"
        app.activePlayerSession = request
        let target = try #require(app.inSessionSourceTarget(sessionID: request.id, episodeID: "s2e4"))
        func release(_ n: Int, _ title: String, quality: VideoQuality = .uhd4k,
                     codec: VideoCodec = .h265, cached: Bool = true) -> TorrentResult {
            Fixtures.torrent(hash: String(format: "%040x", n), title: title,
                quality: quality, codec: codec, cached: cached)
        }
        let filler = (1...14).map { release($0, "Series.S02E04.Broadcast.UHD.\($0)") }
        let festival = release(40, "Series.S02E04.Festival.DUAL-Audio.720p", quality: .hd720p, codec: .h264)
        let wrongFormat = release(41, "Series.S02E04.Festival.Dual.Audio.720p", quality: .hd720p)
        let unready = release(42, "Series.S02E04.Festival.Dual.Audio.720p", quality: .hd720p, codec: .h264, cached: false)
        let neighbor = release(43, "Series.S02E05.Festival.Dual.Audio.720p", quality: .hd720p, codec: .h264)
        let indexer = StubIndexerManager()
        await indexer.setSearchResults(filler + [festival, wrongFormat, unready, neighbor])
        let stream = Fixtures.stream(url: "https://93.184.216.34/delivered", fileName: "Series.S02E04.Festival.720p.mp4")
        let resolver = FinderReadyResolver(stream: stream)
        let downloads = StubDownloadManager()
        let model = DetailViewModel(appState: app, indexerManager: indexer, debridManager: resolver,
            yawfStreamProvider: EmptyFinderServer(), downloadManager: downloads)
        defer { model.cancelInFlightWork() }
        target.configure(model)
        await model.prepareEpisodeSourceSelection()
        let firstPage = target.readyRows(in: model)
        #expect(firstPage.count == 10 && firstPage.allSatisfy { $0.quality == .uhd4k })
        #expect(model.canLoadMoreTorrents && model.torrentSearch.pickerSummary.instant == 16)
        model.torrentSearch.setReleaseSearchText("Ｆestival dual audio")
        #expect(Set(target.readyRows(in: model).map(\.id)) == [festival.id, wrongFormat.id])
        let filter = SourcePickerFilters(instantOnly: true, quality: .hd720p, codec: .h264)
        model.torrentSearch.setPickerFilters(filter)
        #expect(target.readyRows(in: model).map(\.id) == [festival.id] && !model.canLoadMoreTorrents)
        #expect(await resolver.calls.isEmpty)
        for excluded in [wrongFormat, unready, neighbor] {
            if case .failed = await resolveReady(excluded, target: target, in: model) {} else {
                Issue.record("A filtered, unconfirmed or neighboring row must not open.")
            }
        }
        let shown = try #require(target.readyRows(in: model).first)
        guard case .ready(let resolved) = await resolveReady(shown, target: target, in: model) else {
            Issue.record("The original ready row must remain resolvable.")
            return
        }
        #expect(resolved.streamURL == stream.streamURL)
        #expect(await resolver.calls == ["\(festival.infoHash):2:4"])
        #expect(try await downloads.listDownloads().isEmpty)
        #expect(app.activePlayerSession == request)

        await model.searchTorrents()
        #expect(model.torrentSearch.pickerFilters == filter)
        #expect(model.torrentSearch.releaseSearchText == "Ｆestival dual audio")
        #expect(target.readyRows(in: model).map(\.id) == [festival.id])
        model.torrentSearch.setPickerFilters(.init(instantOnly: true))
        model.torrentSearch.setReleaseSearchText("")
        #expect(target.readyRows(in: model).map(\.id) == firstPage.map(\.id))
        #expect(await resolver.calls.count == 1)
    }

    @Test func lastReadyAlternativeDoesNotRequireAnExtraPageOrBypassThePreviewBudget() throws {
        let app = IsolatedAppState.make(testHooks: .init())
        var request = session()
        request.episodeId = "series-s2e8"
        app.activePlayerSession = request
        let target = try #require(app.inSessionSourceTarget(sessionID: request.id, episodeID: request.episodeId))
        let model = DetailViewModel(appState: app, indexerManager: StubIndexerManager(), downloadManager: StubDownloadManager())
        defer { model.cancelInFlightWork() }
        target.configure(model)
        let picker = model.torrentSearch
        let rows = ["a", "b", "c"].map { finderSource(letter: $0, episode: 8, cached: true) }
        picker.showReadySearchPreview(rows, limit: 2)
        #expect(picker.canRevealMorePickerRows && target.readyRows(in: model) == Array(rows.prefix(2)))
        #expect(target.currentReadySelection(rows[2], in: model) == nil)

        picker.setSearchResults(rows, initialBatchSize: 2)
        #expect(picker.canLoadMoreResults && picker.results.count == 2)
        #expect(!picker.canRevealMorePickerRows && target.readyRows(in: model) == rows)
        #expect(target.currentReadySelection(rows[2], in: model) == rows[2])
        picker.setSearchResults(rows, initialBatchSize: 1)
        #expect(picker.canRevealMorePickerRows && target.readyRows(in: model) == [rows[0]])
        #expect(picker.revealMoreResults(batchSize: 1))
        #expect(!picker.canRevealMorePickerRows && target.readyRows(in: model) == rows)
    }

    private func finderSource(letter: String, episode: Int, cached: Bool) -> TorrentResult {
        TorrentResult(infoHash: String(repeating: letter, count: 40), title: "Series.S02E0\(episode).1080p.h264",
            sizeBytes: 2_000_000_000, seeders: 14, leechers: 1, quality: .hd1080p, codec: .h264,
            audio: .aac, source: .webDL, hdr: .sdr, indexerName: "QA", isCached: cached,
            cachedOnService: cached ? DebridServiceType.torBox.rawValue : nil)
    }

    private actor FinderReadyResolver: DetailDebridManaging {
        let stream: StreamInfo
        let cacheResults: [String: (CacheStatus, DebridServiceType)]
        let beforeDelivery: @Sendable () async -> Void
        private(set) var calls: [String] = []
        private(set) var preferredServices: [DebridServiceType?] = []

        init(stream: StreamInfo, cacheResults: [String: (CacheStatus, DebridServiceType)] = [:],
             beforeDelivery: @escaping @Sendable () async -> Void = {}) {
            self.stream = stream
            self.cacheResults = cacheResults
            self.beforeDelivery = beforeDelivery
        }
        func checkCacheAcrossServices(hashes: [String]) async throws -> [String: (CacheStatus, DebridServiceType)] {
            cacheResults.filter { hashes.contains($0.key) }
        }
        func resolveStream(hash: String, preferredService: DebridServiceType?, magnetURI: String?,
                           seasonNumber: Int?, episodeNumber: Int?) async throws -> StreamInfo {
            Issue.record("Ready lookup unexpectedly used the transfer resolver.")
            throw CancellationError()
        }
        func resolveInstantStream(hash: String, preferredService: DebridServiceType?, magnetURI: String?,
                                  seasonNumber: Int?, episodeNumber: Int?) async throws -> StreamInfo {
            calls.append("\(hash):\(seasonNumber ?? -1):\(episodeNumber ?? -1)")
            preferredServices.append(preferredService)
            await beforeDelivery()
            return stream
        }
    }

    private struct EmptyFinderServer: DetailYAWFStreamProviding {
        func search(imdbID: String, type: MediaType, season: Int?, episode: Int?, title: String?,
                    year: Int?) async throws -> [TorrentResult] { [] }
        func resolveStream(infoHash: String, preferredService: DebridServiceType?, mediaID: String?, mediaType: MediaType?,
                           seasonNumber: Int?, episodeNumber: Int?) async throws -> StreamInfo {
            Issue.record("No server source was selected.")
            throw CancellationError()
        }
    }

    #if os(visionOS)
    @Test func readyFinderChecksResolvedFileIdentityBeforeMutatingTheQueue() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let player = try String(contentsOf: root.appending(path: "VPStudio/Views/Windows/Player/PlayerView.swift"),
                                encoding: .utf8)
        let start = try #require(player.range(of: "private func acceptInSessionReadySource("))
        let end = try #require(player.range(of: "private var windowedSourceContext:", range: start.upperBound..<player.endIndex))
        let handler = player[start.lowerBound..<end.lowerBound]
        let check = try #require(handler.range(of: "PlayerSourceChoicePolicy.readyFinderRelation(", options: .backwards))
        let queue = try #require(handler.range(of: "streamQueue.firstIndex"))
        #expect(check.lowerBound < queue.lowerBound)
    }

    @Test func goingBackFromRoomFinderRevokesAHeldReadyLinkEvenAfterReopeningTheSameMenu() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let secrets = TestSecretStore()
        let settings = SettingsManager(database: database, secretStore: secrets)
        let app = AppState(database: database, secretStore: secrets, settingsManager: settings)
        var request = session()
        request.episodeId = "s2e4"
        app.activePlayerSession = request
        let target = try #require(app.inSessionSourceTarget(sessionID: request.id, episodeID: "s2e4"))
        let ready = finderSource(letter: "a", episode: 4, cached: true)
        let delivered = Fixtures.stream(url: "https://93.184.216.34/delivery", fileName: "Series.S02E04.mkv")
        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        let resolver = FinderReadyResolver(stream: delivered) {
            started.continuation.yield(())
            var gate = release.stream.makeAsyncIterator()
            _ = await gate.next()
        }
        defer {
            release.continuation.finish()
            started.continuation.finish()
        }
        let indexer = StubIndexerManager()
        await indexer.setSearchResults([ready])
        let downloads = StubDownloadManager()
        let model = DetailViewModel(appState: app, indexerManager: indexer, debridManager: resolver,
                                    yawfStreamProvider: EmptyFinderServer(), downloadManager: downloads)
        target.configure(model)
        await model.prepareEpisodeSourceSelection()
        try #require(target.readyRows(in: model).map(\.id) == [ready.id])
        let picker = ImmersiveTrackPicker()
        let current = request.stream
        picker.showSources(.init(current: current, streams: [current], scope: .standard,
            currentSourceFailed: false, makeReadySearch: { [weak picker] menuID, pageID in
                .init(target: target, ownsPage: { picker?.ownsReadySourceFinder(pageID, in: menuID) == true },
                    accept: { _, _, _, _, _ in Issue.record("Resolving a ready link alone must not adopt it") })
            })) { true }
        let menuID = try #require(picker.presentation?.id)
        try #require(picker.openReadySourceFinder(in: menuID))
        let first = try #require(picker.presentation?.readySourceFinderID)
        let access = try #require(picker.readySourceFinder(first, in: menuID))
        let shown = try #require(target.readyRows(in: model).first)
        let pending = Task { await resolveReady(shown, target: access.target, in: model, ownsPage: access.ownsPage) }
        var incoming = started.stream.makeAsyncIterator()
        _ = await incoming.next()
        picker.returnFromReadySourceFinder(first, in: menuID)
        #expect(!access.ownsPage() && picker.sources(in: menuID)?.streams == [current])
        try #require(picker.openReadySourceFinder(in: menuID))
        let second = try #require(picker.presentation?.readySourceFinderID)
        #expect(second != first && picker.readySourceFinder(second, in: menuID) != nil)
        picker.finishReadySourceFinder(first, in: menuID)
        #expect(picker.ownsReadySourceFinder(second, in: menuID))
        release.continuation.finish()
        if case .superseded = await pending.value {} else {
            Issue.record("A late link returned to the room after its search page was replaced")
        }
        #expect(await resolver.calls == ["\(ready.infoHash):2:4"])
        #expect(try await downloads.listDownloads().isEmpty)
        #expect(app.activePlayerSession == request && app.episodeSourceSelection == nil)
        picker.finishReadySourceFinder(second, in: menuID)
        #expect(picker.presentation == nil)
    }

    @Test func aManualEpisodePickHonorsTheSavedEngineBeforeAdoption() async throws {
        let db = try DatabaseManager(inMemoryNamed: "manual-episode-\(UUID())")
        try await db.migrate()
        let secrets = TestSecretStore()
        let settings = SettingsManager(database: db, secretStore: secrets)
        let app = AppState(database: db, secretStore: secrets, settingsManager: settings)
        let current = session()
        app.activePlayerSession = current
        let url = "https://93.184.216.34/delivery"
        let avi = Fixtures.stream(url: url, fileName: "Chosen.Episode.avi")
        let mp4 = Fixtures.stream(url: url, fileName: "Alternate.Episode.mp4")
        func admit(_ stream: StreamInfo) async throws {
            try await PlayerEpisodeContinuationPresentation.windowed.admitManualSource(stream, ownsSelection: {
                app.activePlayerSession?.id == current.id
            }) {
                await app.confirmEmbeddedPlayback(stream, ownsLaunch: { app.activePlayerSession?.id == current.id })
            }
        }

        try await admit(avi) // KSPlayer can open it in this window.
        #expect(try await settings.getString(key: SettingsKeys.playerPlaybackMode) == nil)
        #expect(app.activePlayerSession == current)
        try await admit(mp4)
        try await settings.setString(key: SettingsKeys.playerPlaybackMode, value: PlayerPlaybackMode.ksPlayerDirect.rawValue)
        try await admit(avi)
        #expect(try await settings.getString(key: SettingsKeys.playerPlaybackMode) == PlayerPlaybackMode.ksPlayerDirect.rawValue)
        #expect(app.activePlayerSession == current)
    }

    @Test func expandedManualPickKeepsAVPlayerEvenIfDirectWouldAllowTheSource() async throws {
        let expanded = PlayerEpisodeContinuationPresentation.appleExpanded(UUID())
        let avi = Fixtures.stream(fileName: "Chosen.Episode.avi")
        let mp4 = Fixtures.stream(fileName: "Alternate.Episode.mp4")
        func shouldNotReadWindowedSetting() async -> EmbeddedPlaybackAdmission {
            Issue.record("Expanded playback consulted the next windowed playback mode")
            return .allowed
        }
        await #expect(throws: PlayerEpisodeContinuationError.sourceUnavailableInExpandedView) {
            try await expanded.admitManualSource(avi, ownsSelection: { true }, confirmWindowed: shouldNotReadWindowedSetting)
        }
        try await expanded.admitManualSource(mp4, ownsSelection: { true }, confirmWindowed: shouldNotReadWindowedSetting)
    }
    #endif

    @Test func manualPickCannotCommitAfterLosingThePresentationOrSettings() async throws {
        let stream = Fixtures.stream()
        let window = PlayerEpisodeContinuationPresentation.windowed
        await #expect(throws: PlayerEpisodeContinuationError.playbackSettingsUnavailable) {
            try await window.admitManualSource(stream, ownsSelection: { true }) { .settingsUnavailable }
        }
        await #expect(throws: CancellationError.self) {
            try await PlayerEpisodeContinuationPresentation.transitioning.admitManualSource(stream, ownsSelection: { true }) {
                Issue.record("A changing presentation started an engine read")
                return .allowed
            }
        }
        for late in [EmbeddedPlaybackAdmission.allowed, .unsupported(.apple), .settingsUnavailable] {
            var current = true
            await #expect(throws: CancellationError.self) {
                try await window.admitManualSource(stream, ownsSelection: { current }) {
                    current = false
                    return late
                }
            }
        }
    }

    @Test func manualRouteErrorsAreNotTransferFailures() {
        for error: PlayerEpisodeContinuationError in [.selectedSourceForPlaybackMode(.apple),
                                                       .playbackSettingsUnavailable, .sourceUnavailableInExpandedView] {
            #expect(error.isManualSourceAdmissionFailure)
        }
        #expect(!PlayerEpisodeContinuationError.readyLinkTimedOut.isManualSourceAdmissionFailure)
        #expect(!PlayerEpisodeContinuationError.noInstantSource.isManualSourceAdmissionFailure)
        #expect(PlayerEpisodeContinuationError.selectedSourceForPlaybackMode(.apple).resolvedFileRejectionMode == .apple)
        #expect(PlayerEpisodeContinuationError.sourceUnavailableInExpandedView.resolvedFileRejectionMode == .apple)
        #expect(PlayerEpisodeContinuationError.playbackSettingsUnavailable.resolvedFileRejectionMode == nil)
        #expect(PlayerEpisodeContinuationError.readyLinkTimedOut.resolvedFileRejectionMode == nil)
    }

    @Test func queuedSelectionUsesExactNextEpisodeAndPreservesBrowserWorkspace() throws {
        let app = IsolatedAppState.make(testHooks: .init()), request = session()
        app.selectedTab = .search
        let workspace = app.searchViewModel
        app.activePlayerSession = request
        #expect(app.requestEpisodeSourceSelection(sessionID: request.id, next: next))
        let selection = try #require(app.episodeSourceSelection)
        #expect(selection.ownerSessionID == request.id)
        #expect(selection.preview.id == "tt1234567")
        #expect(selection.preview.title == "Series")
        #expect(selection.preview.episodeId == next.episodeId)
        #expect(selection.preview.seasonNumber == 2)
        #expect(selection.preview.episodeNumber == 1)
        #expect(selection.preview.tmdbId == 123)
        #expect(selection.preview.posterPath == "/poster.jpg")
        #expect(app.selectedTab == .search)
        #expect(app.searchViewModel === workspace)
        #expect(app.activePlayerSession?.id == request.id)
        #expect(app.presentableEpisodeSourceSelection == nil)
    }

    @Test func chooserWaitsForRealCloseAndBrowserRestoration() throws {
        let app = IsolatedAppState.make(testHooks: .init()), request = session()
        app.activePlayerSession = request
        app.beginMainWindowSuppressionForPlayer(sessionID: request.id)
        #expect(app.requestEpisodeSourceSelection(sessionID: request.id, next: next))
        app.beginClosingPlayerSession(request.id)
        app.releaseClosingPlayerSessionIdentity(request.id)
        #expect(app.activePlayerSession == nil)
        #expect(app.presentableEpisodeSourceSelection == nil)
        app.finishClosingPlayerSession(request.id)
        #expect(app.presentableEpisodeSourceSelection == nil)
        app.clearMainWindowSuppressionForPlayer(sessionID: request.id)
        #expect(app.presentableEpisodeSourceSelection?.preview.episodeId == next.episodeId)
    }

    @Test func staleMissingClosingAndDifferentEpisodeRequestsAreRejected() {
        let app = IsolatedAppState.make(testHooks: .init()), request = session()
        #expect(!app.requestEpisodeSourceSelection(sessionID: request.id, next: next))
        app.activePlayerSession = request
        #expect(!app.requestEpisodeSourceSelection(sessionID: UUID(), next: next))
        var wrong = next; wrong.episodeNumber = 2
        #expect(!app.requestEpisodeSourceSelection(sessionID: request.id, next: wrong))
        app.beginClosingPlayerSession(request.id)
        #expect(!app.requestEpisodeSourceSelection(sessionID: request.id, next: next))
        #expect(app.episodeSourceSelection == nil)
    }

    @Test func newPlaybackClearsTheChooserAndOldDismissCannotClearANewRequest() throws {
        let app = IsolatedAppState.make(testHooks: .init()), first = session()
        app.activePlayerSession = first
        #expect(app.requestEpisodeSourceSelection(sessionID: first.id, next: next))
        let oldID = try #require(app.episodeSourceSelection?.id)
        let second = session()
        app.beginEmbeddedPlayerSession(second)
        #expect(app.episodeSourceSelection == nil)
        #expect(app.requestEpisodeSourceSelection(sessionID: second.id, next: next))
        let newID = app.episodeSourceSelection?.id
        app.dismissEpisodeSourceSelection(id: oldID)
        #expect(app.episodeSourceSelection?.id == newID)
        app.dismissEpisodeSourceSelection(id: newID)
        #expect(app.episodeSourceSelection == nil)
    }

    @Test func choosingSourcesNeverMeansPlayOnOpen() {
        #expect(!DetailInitialActionPolicy.isPlayOnOpen(.chooseSources))
        #expect(DetailInitialActionPolicy.resumePlaybackOutcome(
            action: .chooseSources, hasMediaItem: true, previewType: .series,
            hasSelectedEpisode: true, hasActivePlayerSession: false
        ) == .ignore)
    }

    @Test func replacementOpensThePlayingEpisodeNotTheQueuedNextEpisode() throws {
        let app = IsolatedAppState.make(testHooks: .init()), request = session()
        app.selectedTab = .search
        app.activePlayerSession = request
        #expect(!app.requestCurrentSourceRecovery(sessionID: request.id, episodeID: next.episodeId))
        #expect(!app.requestCurrentSourceRecovery(sessionID: UUID(), episodeID: request.episodeId))
        #expect(app.requestCurrentSourceRecovery(sessionID: request.id, episodeID: request.episodeId))
        #expect(!app.requestCurrentSourceRecovery(sessionID: request.id, episodeID: request.episodeId))
        let chosen = try #require(app.episodeSourceSelection)
        #expect(chosen.purpose == .replaceCurrentSource)
        #expect(chosen.preview.episodeId == "series-s1e8")
        #expect(chosen.preview.seasonNumber == 1 && chosen.preview.episodeNumber == 8)
        #expect(app.selectedTab == .search)
        #expect(app.presentableEpisodeSourceSelection == nil)
    }

    @Test func movieRecoveryHasNoEpisodeAndRejectsUnidentifiedSeries() throws {
        let movie = PlayerSessionRequest(stream: Fixtures.stream(), mediaTitle: "Film", mediaId: "movie-tmdb-12")
        let preview = try #require(PlayerEpisodeSourceSelection.recoveryPreview(for: movie, episodeID: nil))
        #expect(preview.type == .movie && preview.episodeId == nil)
        var ambiguous = session()
        ambiguous.episodeId = nil
        #expect(PlayerEpisodeSourceSelection.recoveryPreview(for: ambiguous, episodeID: nil) == nil)
        let restored = try JSONDecoder().decode(PlayerSessionRequest.self, from: JSONEncoder().encode(movie))
        #expect(PlayerEpisodeSourceSelection.recoveryPreview(for: restored, episodeID: nil) == nil)
    }

    @Test func validatedEpisodeAliasMustMatchBothTheSeriesAndTheExactCoordinate() throws {
        let request = session()
        let preview = try #require(PlayerEpisodeSourceSelection.recoveryPreview(for: request, episodeID: request.episodeId))
        let recovery = PlayerEpisodeSourceSelection(ownerSessionID: request.id, preview: preview, purpose: .replaceCurrentSource)
        let item = MediaItem(id: "series-tmdb-123", type: .series, title: "Series", tmdbId: 123)
        var episode = Episode(id: "123-s1e8", mediaId: item.id, seasonNumber: 1, episodeNumber: 8)
        #expect(recovery.matchesCurrentVideo(item: item, episode: episode))
        episode.seasonNumber = 2
        #expect(!recovery.matchesCurrentVideo(item: item, episode: episode))
        episode.seasonNumber = 1
        episode.mediaId = "series-tmdb-321"
        #expect(!recovery.matchesCurrentVideo(item: item, episode: episode))
        episode.mediaId = item.id
        let wrong = MediaItem(id: "series-omdb-tt7654321", type: .series, title: "Series", tmdbId: 123)
        #expect(!recovery.matchesCurrentVideo(item: wrong, episode: episode))
    }

    @Test func opaqueEpisodeDoesNotAllowAGuessAndContradictoryCoordinatesAreRejected() throws {
        var request = session()
        request.episodeId = "opaque-fixture-episode"
        let preview = try #require(PlayerEpisodeSourceSelection.recoveryPreview(for: request, episodeID: request.episodeId))
        let recovery = PlayerEpisodeSourceSelection(ownerSessionID: request.id, preview: preview, purpose: .replaceCurrentSource)
        let item = MediaItem(id: "series-omdb-tt1234567", type: .series, title: "Series")
        let old = Episode(id: "opaque-fixture-episode", mediaId: item.id, seasonNumber: 3, episodeNumber: 4)
        #expect(recovery.matchesCurrentVideo(item: item, episode: old))
        var other = old
        other.id = "different-episode"
        #expect(!recovery.matchesCurrentVideo(item: item, episode: other))

        request = session()
        request.episodeDetails = PlayerEpisodeDetails(Episode(id: "series-s1e8", mediaId: item.id, seasonNumber: 2, episodeNumber: 8))
        #expect(PlayerEpisodeSourceSelection.recoveryPreview(for: request, episodeID: request.episodeId) == nil)
    }

    @Test(arguments: [false, true])
    func browserCanOpenButReplacementWaitsForTheClosingCheckpoint(cancel: Bool) async throws {
        let app = IsolatedAppState.make(testHooks: .init()), request = session()
        app.activePlayerSession = request
        #expect(app.requestCurrentSourceRecovery(sessionID: request.id, episodeID: request.episodeId))
        let selectionID = try #require(app.episodeSourceSelection?.id)
        let hold = SourceRecoveryCheckpointGate()
        let checkpoint = Task { await hold.wait() }
        app.beginClosingPlayerSession(request.id)
        app.attachCurrentSourceClosingCheckpoint(sessionID: request.id, task: checkpoint)
        app.releaseClosingPlayerSessionIdentity(request.id)
        #expect(app.presentableEpisodeSourceSelection == nil)
        app.finishClosingPlayerSession(request.id)
        #expect(app.presentableEpisodeSourceSelection?.id == selectionID)
        var started = false
        var accepted: Bool?
        let pending = Task {
            started = true
            accepted = await app.waitForCurrentSourceRecovery(selectionID: selectionID)
        }
        while !started { await Task.yield() }
        #expect(accepted == nil)
        if cancel { app.dismissEpisodeSourceSelection(id: selectionID) }
        await hold.release()
        await pending.value
        #expect(accepted == !cancel)
    }
}

private actor SourceRecoveryCheckpointGate {
    private var released = false
    private var continuation: CheckedContinuation<Void, Never>?

    func wait() async {
        if !released { await withCheckedContinuation { continuation = $0 } }
    }

    func release() {
        released = true
        continuation?.resume()
        continuation = nil
    }
}
