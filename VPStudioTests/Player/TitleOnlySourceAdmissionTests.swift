import Foundation
import os
import Testing
@testable import VPStudio

@Suite("Title-only playback source admission", .serialized)
struct TitleOnlySourceAdmissionTests {
    @Test @MainActor func verifiedSequelAliasFindsTheSelectedReadyEpisodeInDetailAndUpNext() async throws {
        let imdb = "tt14986406"
        let title = "Bleach: Thousand-Year Blood War"
        let selected = "[FixtureGroup] Bleach.Sennen.Kessen-hen.S02E01E02E03.1080p"
        let selectedHash = String(repeating: "b", count: 40)
        let originalHash = String(repeating: "a", count: 40)
        let requests = OSAllocatedUnfairLock(initialState: [String]())
        let session = URLProtocolHarness.makeSession { request in
            let url = try #require(request.url)
            let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "query" })?.value)
            requests.withLock { $0.append(query) }
            let rows: [[String: Any]]
            if query == "Bleach Sennen Kessen-hen S02E03" {
                rows = [
                    ["title": "Bleach.2004.S02E03.2160p", "infoHash": originalHash, "seeders": 1000],
                    ["title": "Bleach.Sennen.Kessen-hen.S02E04.2160p", "infoHash": String(repeating: "c", count: 40), "seeders": 1000],
                    ["title": "Bleach.Sennen.Kessen-hen.2004.S02E03.2160p", "infoHash": String(repeating: "d", count: 40), "seeders": 1000],
                    ["title": "[FixtureGroup] Bleach Sennen Kessen-hen - 16 1080p", "infoHash": String(repeating: "e", count: 40), "seeders": 1000],
                    ["title": "Bleach.Sennen.Kessen-hen.S02E01E04.2160p", "infoHash": originalHash, "seeders": 10_000],
                    ["title": selected, "infoHash": selectedHash, "seeders": 10],
                ]
            } else if query == "\(title) S02E03" {
                // A broad provider returned related rows, not this episode.
                rows = [
                    ["title": "Bleach.2004.S02E03.2160p", "infoHash": originalHash, "seeders": 1000],
                    ["title": "Bleach.Thousand-Year.Blood.War.S02E04.2160p", "infoHash": String(repeating: "c", count: 40), "seeders": 1000],
                ]
            } else {
                rows = []
            }
            return (try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)),
                    try JSONSerialization.data(withJSONObject: rows))
        }
        defer { session.invalidateAndCancel() }
        let database = try DatabaseManager(inMemoryNamed: "verified-source-alias-\(UUID())")
        try await database.migrate()
        let secrets = TestSecretStore()
        let local = IndexerManager(database: database, secretStore: secrets, indexers: [
            TorznabIndexer(name: "Alias-only fixture", baseURL: "https://8.8.8.8",
                           endpointPath: "/api/v1/search", session: session)
        ], hasInitialized: true)
        let server = EmptyServer()
        let provider = ReadyProvider(original: originalHash, sequel: selectedHash)
        let model = DetailViewModel(appState: AppState(database: database, secretStore: secrets),
            indexerManager: local, debridManager: provider, yawfStreamProvider: server,
            downloadManager: StubDownloadManager())
        defer { model.cancelInFlightWork() }
        model.mediaItem = MediaItem(id: imdb, type: .series, title: title, year: 2022)
        model.selectedSeason = 2
        model.selectEpisode(Episode(id: "exact-episode-3", mediaId: imdb, seasonNumber: 2, episodeNumber: 3))
        let result = await model.resolvePrimaryPlaybackSource()
        if case .instant(let stream, _) = result {
            #expect(stream.fileName == "sequel-s02e03.mp4")
        } else {
            Issue.record("The verified alias’s ready episode did not reach Detail Play")
        }
        #expect(model.torrentSearch.allResultsSnapshot.map(\.title) == [selected])
        #expect(await provider.checked == [selectedHash])
        #expect(await provider.resolved == [selectedHash])
        #expect(await provider.waits == 0)
        #expect(model.selectedEpisode?.id == "exact-episode-3")
        let order = ["{ImdbId:\(imdb)} {Season:2} {Episode:3}", "\(title) S02E03", "Bleach Sennen Kessen-hen S02E03"]
        #expect(requests.withLock { $0 } == order)

        let candidate = PlayerSessionRequest.NextEpisodeCandidate(episodeId: "S02E03", seasonNumber: 2,
            episodeNumber: 3, title: "Episode 3")
        let continuation = PlayerEpisodeSourceSearch(local: local, server: server)
        let rows = try await continuation.search(candidate, mediaId: imdb, imdbId: imdb, title: title)
        #expect(rows.map(\.title) == [selected])
        #expect(requests.withLock { $0 } == order + order)
    }

    @Test @MainActor func detailPlayDoesNotProbeOrResolveASequelWithTheSameEpisode() async throws {
        let original = "[FixtureGroup] Bleach (2004) S02E03 720p"
        let sequel = "Bleach.Thousand.Year.Blood.War.S02E03.2160p"
        let originalHash = String(repeating: "a", count: 40)
        let sequelHash = String(repeating: "b", count: 40)
        let requests = OSAllocatedUnfairLock(initialState: [String]())
        let session = URLProtocolHarness.makeSession { request in
            let url = try #require(request.url)
            let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "query" })?.value)
            requests.withLock { $0.append(query) }
            let rows = query == "Bleach S02E03" ? [
                ["title": sequel, "infoHash": sequelHash, "seeders": 1_000],
                ["title": original, "infoHash": originalHash, "seeders": 10]
            ] : []
            return (try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)),
                    try JSONSerialization.data(withJSONObject: rows))
        }
        defer { session.invalidateAndCancel() }
        let database = try DatabaseManager(inMemoryNamed: "title-only-admission-\(UUID())")
        try await database.migrate()
        let secrets = TestSecretStore()
        let local = IndexerManager(database: database, secretStore: secrets, indexers: [
            TorznabIndexer(name: "Broad title fallback", baseURL: "https://8.8.8.8",
                           endpointPath: "/api/v1/search", session: session)
        ], hasInitialized: true)
        let provider = ReadyProvider(original: originalHash, sequel: sequelHash)
        let model = DetailViewModel(appState: AppState(database: database, secretStore: secrets),
            indexerManager: local, debridManager: provider, yawfStreamProvider: EmptyServer(),
            downloadManager: StubDownloadManager())
        defer { model.cancelInFlightWork() }
        let id = "tt0434665"
        model.mediaItem = MediaItem(id: id, type: .series, title: "Bleach", year: 2004)
        model.selectedSeason = 2
        model.selectEpisode(Episode(id: "original-episode", mediaId: id, seasonNumber: 2, episodeNumber: 3))

        let result = await model.resolvePrimaryPlaybackSource()
        guard case .instant(let stream, _) = result else {
            Issue.record("Expected a ready original episode, got \(result)")
            return
        }
        #expect(stream.fileName == "original-s02e03.mp4")
        #expect(model.torrentSearch.allResultsSnapshot.map(\.title) == [original])
        #expect(await provider.checked == [originalHash])
        #expect(await provider.resolved == [originalHash])
        #expect(await provider.waits == 0)
        #expect(model.selectedEpisode?.id == "original-episode")
        #expect(requests.withLock { $0 } == ["{ImdbId:\(id)} {Season:2} {Episode:3}", "Bleach S02E03"])
    }

    @Test func movieFallbackDoesNotAcceptOtherTitlesThatContainTheRequestedName() async throws {
        let query = PlaybackSourceQuery(imdbID: nil, type: .movie, season: nil, episode: nil, title: "Dune", year: 2021)
        let expected = [
            "Dune.2021.IMAX.1080p",
            "Dune.Director’s.Cut.2021.2160p.WEB-DL",
            "[Fixture] Dune.720p",
            "Dune"
        ]
        let wrong = [
            "Dune.Part.Two.2024.2160p",
            "Making.of.Dune.2021.1080p",
            "Dune.1984.REMASTERED.2160p",
            "Dune.2021.Trailer.1080p",
            "Dune.Extended.Universe.1080p"
        ]
        #expect(try await matches(query, candidates: wrong + expected) == expected)
    }

    @Test func episodeFallbackKeepsSceneNamingAndMultiEpisodeRangesWithoutAcceptingFranchiseMatches() async throws {
        let query = PlaybackSourceQuery(imdbID: nil, type: .series, season: 2, episode: 3, title: "Bleach", year: 2004)
        let expected = [
            "[Fixture][V2] Bleach (2004) S02E02-E04 1080p",
            "Bleach.S02E01E02E03.1080p",
            "Bleach.2x03.720p",
            "Bleach Season 2 Episode 3",
            "Bleach.S02_E03.1080p"
        ]
        let wrong = [
            "Bleach (2022) S02E03",
            "Bleach.Thousand.Year.Blood.War.S02E03",
            "The.Making.Of.Bleach.S02E03",
            "Bleach.S02E04",
            "Bleach.S02E01E04.2160p",
            "Bleach The Movie S02E03",
            "Bleach 1080p",
            "Bleach.S02E030"
        ]
        #expect(try await matches(query, candidates: wrong + expected) == expected)
    }

    @Test func bracketsInsideRequestedTitleAndStructuredIMDbAuthorityArePreserved() async throws {
        let movie = PlaybackSourceQuery(imdbID: nil, type: .movie, season: nil, episode: nil, title: "[REC]", year: 2007)
        #expect(try await matches(movie, candidates: ["[REC].2007.1080p", "[REC].2.2009.1080p"]) == ["[REC].2007.1080p"])

        let episode = PlaybackSourceQuery(imdbID: "tt1234567", type: .series, season: 2, episode: 3,
                                          title: "Localized Title", year: 2004)
        let exact = Fixtures.torrent(hash: "exact", title: "Different localized name 1080p")
        let resolved = try await episode.lookup(byID: { id in
            #expect(id == "tt1234567")
            return [exact]
        }, byTitle: { _ in
            Issue.record("An authoritative IMDb hit need not be searched by its display title")
            return []
        })
        #expect(resolved == [exact])
    }

    @Test func theLiteralResponseCanAlreadyContainTheVerifiedAlias() async throws {
        let query = PlaybackSourceQuery(imdbID: "tt14986406", type: .series, season: 2, episode: 3,
                                        title: "Bleach: Thousand-Year Blood War", year: 2022)
        var requested: [String] = []
        let alias = Fixtures.torrent(hash: "alias", title: "Bleach.Sennen.Kessen-hen.S02E03.1080p")
        let found = try await query.lookup(byID: { _ in [] }, byTitle: {
            requested.append($0)
            return [alias]
        })
        #expect(found == [alias])
        #expect(requested == [query.text], "Do not request an alternative spelling after an exact match")
    }

    @Test func aSimilarTitleOrConflictingCatalogContextCannotRequestTheSequelAlias() async throws {
        for (id, mediaType, year) in [(nil, MediaType.series, 2022), ("tt0434665", .series, 2004),
                                      ("tt14986406", .series, 2004), ("tt14986406", .movie, 2022)] {
            let query = PlaybackSourceQuery(imdbID: id, type: mediaType, season: 2, episode: 3,
                                            title: "Bleach: Thousand-Year Blood War", year: year)
            var requested: [String] = []
            let alias = Fixtures.torrent(hash: "alias", title: "Bleach.Sennen.Kessen-hen.S02E03.1080p")
            let found = try await query.lookup(byID: { _ in [] }, byTitle: {
                requested.append($0)
                return [alias]
            })
            #expect(found.isEmpty)
            #expect(requested == [query.text])
        }
    }

    @Test func anInterruptedAliasIsNotReportedAsACompletedEmptySearch() async throws {
        enum Failure: Error { case aliasUnavailable }
        let query = PlaybackSourceQuery(imdbID: "tt14986406", type: .series, season: 2, episode: 3,
                                        title: "Bleach: Thousand-Year Blood War", year: 2022)
        var requested: [String] = []
        await #expect(throws: Failure.aliasUnavailable) {
            try await query.lookup(byID: { _ in [] }, byTitle: {
                requested.append($0)
                if $0 == query.text { return [] }
                throw Failure.aliasUnavailable
            })
        }
        #expect(requested == [query.text, "Bleach Sennen Kessen-hen S02E03"])
    }

    private func matches(_ query: PlaybackSourceQuery, candidates: [String]) async throws -> [String] {
        let rows = candidates.enumerated().map { Fixtures.torrent(hash: String($0.offset), title: $0.element) }
        return try await query.lookup(byID: { _ in [] }, byTitle: { _ in rows }).map(\.title)
    }
}

private actor ReadyProvider: DetailDebridManaging {
    let original: String
    let sequel: String
    private(set) var checked: [String] = []
    private(set) var resolved: [String] = []
    private(set) var waits = 0

    init(original: String, sequel: String) {
        self.original = original
        self.sequel = sequel
    }

    func checkCacheAcrossServices(hashes: [String]) async throws -> PlaybackSourceCacheResults {
        checked.append(contentsOf: hashes)
        return Dictionary(uniqueKeysWithValues: hashes.filter { $0 == original || $0 == sequel }
            .map { ($0, (.cached(fileId: nil, fileName: nil, fileSize: nil), .torBox)) })
    }

    func resolveInstantStream(hash: String, preferredService: DebridServiceType?, magnetURI: String?,
                              seasonNumber: Int?, episodeNumber: Int?) async throws -> StreamInfo {
        resolved.append(hash)
        #expect(seasonNumber == 2 && episodeNumber == 3)
        let file = hash == original ? "original-s02e03.mp4" : "sequel-s02e03.mp4"
        return Fixtures.stream(url: "https://8.8.8.8/\(file)", fileName: file)
    }

    func resolveStream(hash: String, preferredService: DebridServiceType?, magnetURI: String?,
                       seasonNumber: Int?, episodeNumber: Int?) async throws -> StreamInfo {
        waits += 1
        throw URLError(.unsupportedURL)
    }

    func unrestrict(link: String, serviceType: DebridServiceType) async throws -> StreamInfo {
        throw URLError(.unsupportedURL)
    }
    func cleanupRemoteTransfer(from context: StreamRecoveryContext) async {}
}

private struct EmptyServer: DetailYAWFStreamProviding {
    func search(imdbID: String, type: MediaType, season: Int?, episode: Int?, title: String?, year: Int?) async throws -> [TorrentResult] { [] }

    func resolveStream(infoHash: String, preferredService: DebridServiceType?, mediaID: String?,
                       mediaType: MediaType?, seasonNumber: Int?, episodeNumber: Int?) async throws -> StreamInfo {
        throw URLError(.unsupportedURL)
    }
}
