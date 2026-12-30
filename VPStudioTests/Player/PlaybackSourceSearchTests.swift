import Foundation
import os
import Testing
@testable import VPStudio

@Suite("Playback source search", .serialized)
struct PlaybackSourceSearchTests {
    private let title = "Bleach: Thousand-Year Blood War"
    private let imdb = "tt1234567"
    private let season = 2
    private let episode = 3

    @Test @MainActor func incompleteEpisodeSearchRetriesTheSameEpisodeAndClearsAfterRecovery() async throws {
        let recovers = OSAllocatedUnfairLock(initialState: false)
        let requests = OSAllocatedUnfairLock(initialState: [String]())
        let recoveredTitle = "Bleach.Thousand-Year.Blood.War.S02E03.1080p"
        let session = URLProtocolHarness.makeSession { request in
            let url = try #require(request.url)
            let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "query" })?.value)
            requests.withLock { $0.append(query) }
            let working = url.path.hasPrefix("/working")
            let recovered = recovers.withLock { $0 }
            let status = working || recovered ? 200 : 403
            let rows: [[String: String]] = !working && recovered && query.contains("{Episode:3}")
                ? [["title": recoveredTitle, "infoHash": String(repeating: "c", count: 40)]] : []
            let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
            return (response, try JSONSerialization.data(withJSONObject: rows))
        }
        defer { session.invalidateAndCancel() }
        let database = try DatabaseManager(inMemoryNamed: "detail-search-incomplete-\(UUID())")
        try await database.migrate()
        let secrets = TestSecretStore()
        let manager = IndexerManager(database: database, secretStore: secrets, indexers: [
            TorznabIndexer(name: "Responded", baseURL: "https://8.8.8.8/working", endpointPath: "/api/v1/search", session: session),
            TorznabIndexer(name: "Unavailable", baseURL: "https://8.8.8.8/alternate", endpointPath: "/api/v1/search", session: session)
        ], hasInitialized: true)
        let state = AppState(database: database, secretStore: secrets)
        let model = DetailViewModel(appState: state, indexerManager: manager, debridManager: StubDebridManager(),
                                    yawfStreamProvider: SourceSearchServerSpy(), downloadManager: StubDownloadManager())
        defer { model.cancelInFlightWork() }
        model.mediaItem = MediaItem(id: imdb, type: .series, title: title)
        model.selectedSeason = season
        let third = Episode(id: "exact-third", mediaId: imdb, seasonNumber: season, episodeNumber: episode)
        let fourth = Episode(id: "exact-fourth", mediaId: imdb, seasonNumber: season, episodeNumber: episode + 1)
        model.selectEpisode(third)

        await model.searchTorrents()
        let failure = try #require(model.sourceSearchFailure)
        guard case .indexer(.incompleteSearch(let details)) = failure else {
            Issue.record("Expected an incomplete source search, found another failure")
            return
        }
        #expect(details.contains("Unavailable"))
        #expect(model.error == nil, "A scoped source failure must not open the Details alert")
        #expect(!model.torrentSearch.didSearch)
        #expect(model.torrentSearch.results.isEmpty)
        model.error = .unknown("A separate operation failed.")
        #expect(model.sourceSearchFailure == failure)
        model.error = nil
        #expect(model.sourceSearchFailure == failure, "Dismissing a different alert must not erase the picker failure")

        recovers.withLock { $0 = true }
        await model.searchTorrents()
        #expect(model.sourceSearchFailure == nil)
        #expect(model.selectedEpisode?.id == third.id)
        #expect(model.torrentSearch.lastSearchEpisodeId == third.id)
        #expect(model.torrentSearch.allResultsSnapshot.map(\.title) == [recoveredTitle])
        #expect(requests.withLock { $0.filter { $0.contains("{Episode:3}") }.count } == 4)

        model.selectEpisode(fourth)
        await model.searchTorrents()
        #expect(model.sourceSearchFailure == nil)
        #expect(model.torrentSearch.didSearch)
        #expect(model.torrentSearch.lastSearchEpisodeId == fourth.id)
        #expect(model.torrentSearch.results.isEmpty)
    }

    @Test @MainActor func detailRecoversTitleOnlyReleaseWhenAnotherIndexerAlreadyFoundAnIMDbResult() async throws {
        let requests = OSAllocatedUnfairLock(initialState: [String: [String]]())
        let fallbackRow = "Bleach.Thousand-Year.Blood.War.S02E03.1080p.H264"
        let scopedRow = "Bleach.Thousand-Year.Blood.War.S02E03.720p"
        let season = season, episode = episode, title = title, imdb = imdb
        let session = URLProtocolHarness.makeSession { request in
            let url = try #require(request.url)
            let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "query" })?.value)
            requests.withLock { $0[url.path, default: []].append(query) }
            let rows: [[String: String]]
            if url.path == "/scoped/api/v1/search" && query.hasPrefix("{ImdbId:") {
                rows = [["title": scopedRow, "infoHash": String(repeating: "a", count: 40)]]
            } else if url.path == "/title/api/v1/search" && query == title + " S02E03" {
                rows = [
                    ["title": fallbackRow, "infoHash": String(repeating: "b", count: 40)],
                    ["title": "Bleach.Thousand-Year.Blood.War.S02E04.1080p", "infoHash": String(repeating: "c", count: 40)],
                    ["title": "Other.Show.S02E03.1080p", "infoHash": String(repeating: "d", count: 40)]
                ]
            } else {
                rows = []
            }
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    try JSONSerialization.data(withJSONObject: rows))
        }
        defer { session.invalidateAndCancel() }
        let database = try DatabaseManager(inMemoryNamed: "detail-source-fallback-\(UUID().uuidString)")
        try await database.migrate()
        let secretStore = TestSecretStore()
        let local = IndexerManager(database: database, secretStore: secretStore, indexers: [
            TorznabIndexer(name: "Scoped", baseURL: "https://8.8.8.8/scoped", endpointPath: "/api/v1/search", session: session),
            TorznabIndexer(name: "Title-only", baseURL: "https://8.8.8.8/title", endpointPath: "/api/v1/search", session: session)
        ], hasInitialized: true)
        let app = AppState(database: database, secretStore: secretStore,
                           settingsManager: SettingsManager(database: database, secretStore: secretStore))
        let model = DetailViewModel(appState: app, indexerManager: local, debridManager: StubDebridManager(),
                                    yawfStreamProvider: SourceSearchServerSpy(), downloadManager: StubDownloadManager())
        defer { model.cancelInFlightWork() }
        model.mediaItem = MediaItem(id: imdb, type: .series, title: title)
        model.selectedSeason = season
        model.selectEpisode(Episode(id: "opaque-episode-3", mediaId: imdb, seasonNumber: season, episodeNumber: episode))
        await model.searchTorrents()
        let received = requests.withLock { $0 }
        let structured = "{ImdbId:\(imdb)} {Season:2} {Episode:3}"
        #expect(received["/scoped/api/v1/search"] == [structured])
        #expect(received["/title/api/v1/search"] == [structured, title + " S02E03"])
        #expect(Set(model.torrentSearch.allResultsSnapshot.map(\.title)) == Set([scopedRow, fallbackRow]))
        #expect(model.torrentSearch.lastSearchEpisodeId == "opaque-episode-3")
    }

    @Test func noIMDbUsesMovieTitleAndYearButDoesNotAdmitAnExplicitlyDifferentAdaptation() async throws {
        let query = PlaybackSourceQuery(imdbID: nil, type: .movie, season: nil, episode: nil, title: "Dune", year: 2021)
        let recent = Fixtures.torrent(hash: "recent", title: "Dune.2021.1080p")
        let old = Fixtures.torrent(hash: "old", title: "Dune.1984.1080p")
        #expect(query.text == "Dune 2021")
        #expect(try await query.lookup(byID: { _ in
            Issue.record("Invalid IMDb request"); return []
        }, byTitle: { _ in [old, recent] }) == [recent])
    }

    @Test func catalogOriginalNameKeepsTheExactEpisodeAndNeverAddsWorkAfterAnIMDbHit() async throws {
        let original = "北行き最終列車"
        let release = Fixtures.torrent(hash: String(repeating: "e", count: 40), title: original + ".2025.S02E04.1080p")
        let wrongYear = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: original + ".1997.S02E04.1080p")
        let wrongEpisode = Fixtures.torrent(hash: String(repeating: "b", count: 40), title: original + ".2025.S02E05.1080p")
        let query = PlaybackSourceQuery(imdbID: imdb, type: .series, season: 2, episode: 4, title: "Northbound", year: 2025,
                                        catalogOriginalTitle: original)
        #expect(try await query.lookup(byID: { _ in [release] }, byTitle: { _ in
            Issue.record("An exact targeted result should not need alternate requests")
            return []
        }) == [release])
        let recovered = try await query.lookup(byID: { _ in [] }, byTitle: { text in
            if text == "Northbound S02E04" { return [] }
            #expect(text == original + " S02E04")
            return [wrongYear, wrongEpisode, release]
        })
        #expect(recovered == [release])

        for (name, year) in [(original, nil as Int?), ("Northbound\n{ImdbId:tt1234567}", 2025),
                             ("https://example.test/media", 2025), ("NORTHBOUND", 2025)] {
            let guarded = PlaybackSourceQuery(imdbID: nil, type: .series, season: 2, episode: 4, title: "Northbound",
                                              year: year, catalogOriginalTitle: name)
            let matches = try await guarded.lookup(byID: { _ in [] }, byTitle: {
                #expect($0 == "Northbound S02E04")
                return [release]
            })
            #expect(matches.isEmpty)
        }
    }

    @Test func laterEpisodeYearIsAvailableToContinuationWithoutTreatingOtherYearsAsEquivalent() async throws {
        let episode = Episode(id: "northbound-3", mediaId: "series-omdb-tt29144001", seasonNumber: 2,
                              episodeNumber: 3, airDate: "2025-03-03")
        let saved = try JSONEncoder().encode(PlayerEpisodeDetails(episode))
        let details = try JSONDecoder().decode(PlayerEpisodeDetails.self, from: saved)
        #expect(details.airYear == 2025)
        #expect(try JSONDecoder().decode(PlayerEpisodeDetails.self, from: Data(#"{"episodeID":"legacy"}"#.utf8)).airYear == nil)
        let original = "北行き夜行列車"
        let premiereYear = Fixtures.torrent(hash: String(repeating: "1", count: 40), title: original + ".2021.S02E03.2160p")
        let airYear = Fixtures.torrent(hash: String(repeating: "2", count: 40), title: original + ".2025.S02E03.1080p")
        let wrongYear = Fixtures.torrent(hash: String(repeating: "3", count: 40), title: original + ".2023.S02E03.1080p")
        let neighbors = Fixtures.torrent(hash: String(repeating: "4", count: 40), title: original + ".2025.S02E04.1080p")
        let query = PlaybackSourceQuery(imdbID: "tt29144001", type: .series, season: 2, episode: 3,
            title: "Northbound at Night", year: 2021, catalogOriginalTitle: original, episodeAirYear: details.airYear)
        let results = try await query.lookup(byID: { _ in [] }, byTitle: { _ in [premiereYear, airYear, wrongYear, neighbors] })
        #expect(results == [premiereYear, airYear])
    }

    @Test func episodeSourceSearchStartsServerBeforeHeldLocalCompletesAndKeepsAuthorities() async throws {
        let localRow = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Bleach.S02E03")
        var serverRow = localRow
        serverRow.resolutionAuthority = .yawfStream
        serverRow.indexerName = "YAWF Streams"
        let local = SourceSearchHeldIndexer(row: localRow)
        let server = SourceSearchServerSpy(result: [serverRow])
        let query = PlayerEpisodeSourceSearch(local: local, server: server)
        let candidate = PlayerSessionRequest.NextEpisodeCandidate(episodeId: "S02E03", seasonNumber: 2,
            episodeNumber: 3, title: "The Battle")
        let id = imdb, name = title
        let task = Task { try await query.search(candidate, mediaId: id, imdbId: id, title: name) }
        for _ in 0..<100 {
            if await local.entered, await server.searches.count == 1 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await local.entered)
        #expect(await server.searches == [SourceSearchServerSpy.Lookup(id: imdb, season: 2, episode: 3)])
        await local.release()
        let merged = try await task.value
        #expect(merged == [localRow, serverRow])
        #expect(await server.resolves == 0)
    }

    @Test(arguments: [true, false]) @MainActor
    func interruptingOneSourceDoesNotDiscardTheOtherAuthority(serverInterrupted: Bool) async throws {
        var localRow = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Bleach.S02E03")
        localRow.directStreamURL = "https://8.8.8.8/local-ready.mp4"
        var serverRow = Fixtures.torrent(hash: String(repeating: "b", count: 40), title: "Bleach.S02E03", cached: true)
        serverRow.resolutionAuthority = .yawfStream
        let local = SourceSearchHeldIndexer(row: localRow, interrupts: !serverInterrupted)
        await local.release()
        let server = SourceSearchServerSpy(result: [serverRow], interrupts: serverInterrupted)
        let database = try DatabaseManager(inMemoryNamed: "detail-source-interruption-\(UUID())")
        try await database.migrate()
        let state = AppState(database: database, secretStore: TestSecretStore())
        let model = DetailViewModel(appState: state, indexerManager: local, debridManager: StubDebridManager(),
                                    yawfStreamProvider: server, downloadManager: StubDownloadManager())
        defer { model.cancelInFlightWork() }
        model.mediaItem = MediaItem(id: imdb, type: .series, title: title)
        model.selectedSeason = season
        let selected = Episode(id: "episode-3", mediaId: imdb, seasonNumber: season, episodeNumber: episode)
        model.selectEpisode(selected)
        model.torrentSearch.beginPickerPresentation()

        await model.searchTorrents()

        let survivor = serverInterrupted ? localRow : serverRow
        #expect(model.sourceSearchFailure == nil && !model.isLoading(.torrentSearch))
        #expect(model.selectedEpisode?.id == selected.id && model.torrentSearch.lastSearchEpisodeId == selected.id)
        #expect(model.torrentSearch.didSearch && model.torrentSearch.pickerSummary.instant == 1)
        #expect(model.torrentSearch.results.map(\.id) == [survivor.id])
        #expect(model.torrentSearch.results.map(\.resolutionAuthority) == [survivor.resolutionAuthority])
        #expect(model.sourcePickerAvailability.readiness == .ready(1, checking: false))
        #expect(await server.resolves == 0, "Discovery must not start a transfer")
    }

    @Test func interruptionWithoutAnyResultsIsRetryableRatherThanAUserCancellation() async throws {
        let query = PlaybackSourceQuery(imdbID: imdb, type: .series, season: season, episode: episode, title: title, year: nil)
        let local = SourceSearchHeldIndexer(row: nil)
        await local.release()
        let search = PlaybackSourceSearch(local: local, server: SourceSearchServerSpy(interrupts: true))
        do {
            _ = try await search.search(query)
            Issue.record("Interrupted source must not report a complete empty search")
        } catch IndexerManagerError.incompleteSearch(let details) {
            #expect(details.contains("YAWF Server"))
        }
    }

    @Test func cancellingTheSearchStillRejectsAResultFromANoncooperativeProvider() async throws {
        let row = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Bleach.S02E03", cached: true)
        let local = SourceSearchHeldIndexer(row: row)
        let server = SourceSearchServerSpy(result: [row])
        let search = PlaybackSourceSearch(local: local, server: server)
        let query = PlaybackSourceQuery(imdbID: imdb, type: .series, season: season, episode: episode, title: title, year: nil)
        let work = Task { try await search.search(query) }
        for _ in 0..<100 {
            if await local.entered, await server.searches.count == 1 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await local.entered)
        #expect(await server.searches.count == 1)
        work.cancel()
        await local.release()
        await #expect(throws: CancellationError.self) { try await work.value }
    }

    @Test @MainActor func continuationUsesProductionSearchBatchBeforeOtherAuthorityReturns() async throws {
        let localRow = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Bleach.S02E03")
        var serverRow = Fixtures.torrent(hash: String(repeating: "b", count: 40), title: "Bleach.S02E03", cached: true)
        serverRow.resolutionAuthority = .yawfStream
        let local = SourceSearchHeldIndexer(row: localRow)
        let server = SourceSearchServerSpy(result: [serverRow])
        let search = PlayerEpisodeSourceSearch(local: local, server: server)
        let candidate = PlayerSessionRequest.NextEpisodeCandidate(episodeId: "S02E03", seasonNumber: 2,
            episodeNumber: 3, title: "The Battle")
        let id = imdb, name = title
        let continuation = PlayerEpisodeContinuation(discover: { next, onBatch in
            try await search.search(next, mediaId: id, imdbId: id, title: name, onBatch: onBatch)
        }, checkCache: { _ in
            Issue.record("The ready server source should not need a cache check")
            return [:]
        }, resolveSource: { row, next in
            #expect(row.resolutionAuthority == .yawfStream)
            #expect(next == candidate)
            return Fixtures.stream(url: "https://8.8.8.8/early-server.mp4", fileName: "early-server.mp4")
        })
        var accepted: StreamInfo?
        let play = Task { accepted = try await continuation.resolve(next: candidate, preferences: .init()) }
        for _ in 0..<120 {
            if await local.entered, accepted != nil { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(await local.entered)
        #expect(accepted?.fileName == "early-server.mp4")
        await local.release()
        try await play.value
        #expect(await server.searches == [SourceSearchServerSpy.Lookup(id: imdb, season: 2, episode: 3)])
    }

    @Test func indexerDedupRetainsAReadyHexAlternateOverAnUncheckedBase32ReleaseAndDoesNotMergeServer() {
        let hexZero = String(repeating: "0", count: 39) + "1"
        let encoded = String(repeating: "A", count: 31) + "B"
        let slow = Fixtures.torrent(hash: encoded, title: "Unverified 4K", quality: .uhd4k)
        let ready = Fixtures.torrent(hash: hexZero, title: "Ready 720p", quality: .hd720p, cached: true)
        var direct = Fixtures.torrent(hash: hexZero, title: "Direct 1080p", quality: .hd1080p)
        direct.directStreamURL = "https://8.8.8.8/fixture.mp4"
        var serverMatch = Fixtures.torrent(hash: hexZero, title: "Server 720p", quality: .hd720p)
        serverMatch.resolutionAuthority = .yawfStream
        serverMatch.indexerName = "YAWF"
        #expect(DebridHashValidator.normalizedInfoHash(encoded) == hexZero)
        #expect(PlaybackSourceIdentity(slow) == PlaybackSourceIdentity(ready))
        #expect(PlaybackSourceIdentity(direct) != PlaybackSourceIdentity(ready))
        #expect(IndexerManager.deduplicateAndSort([slow, serverMatch, ready, direct]) == [direct, ready, serverMatch])
    }
}

private actor SourceSearchHeldIndexer: DetailIndexerManaging {
    let row: TorrentResult?
    let interrupts: Bool
    private(set) var entered = false
    private var released = false
    private var gate: CheckedContinuation<Void, Never>?

    init(row: TorrentResult?, interrupts: Bool = false) { self.row = row; self.interrupts = interrupts }
    func initialize() async throws {}
    func search(imdbId: String, type: MediaType, season: Int?, episode: Int?) async throws -> [TorrentResult] {
        entered = true
        if !released { await withCheckedContinuation { gate = $0 } }
        if interrupts { throw CancellationError() }
        return row.map { [$0] } ?? []
    }
    func searchByQuery(query: String, type: MediaType) async throws -> [TorrentResult] { [] }
    func release() { released = true; gate?.resume(); gate = nil }
}

private actor SourceSearchServerSpy: DetailYAWFStreamProviding {
    struct Lookup: Equatable { let id: String; let season: Int?; let episode: Int? }
    let result: [TorrentResult]
    let interrupts: Bool
    private(set) var searches: [Lookup] = []
    private(set) var resolves = 0

    init(result: [TorrentResult] = [], interrupts: Bool = false) { self.result = result; self.interrupts = interrupts }
    func search(imdbID: String, type: MediaType, season: Int?, episode: Int?, title: String?, year: Int?) async throws -> [TorrentResult] {
        searches.append(Lookup(id: imdbID, season: season, episode: episode))
        if interrupts { throw CancellationError() }
        return result
    }
    func resolveStream(infoHash: String, preferredService: DebridServiceType?, mediaID: String?, mediaType: MediaType?,
                       seasonNumber: Int?, episodeNumber: Int?) async throws -> StreamInfo {
        resolves += 1
        throw URLError(.unsupportedURL)
    }
}
