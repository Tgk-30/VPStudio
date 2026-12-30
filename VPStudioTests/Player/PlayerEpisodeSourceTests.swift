import Foundation
import Testing
@testable import VPStudio

private actor EpisodeIndexerSpy: DetailIndexerManaging {
    var queries: [String] = []
    var coordinates: [[Int?]] = []
    let failsPrimary: Bool
    let result: [TorrentResult]
    init(failsPrimary: Bool = false, result: [TorrentResult] = []) { self.failsPrimary = failsPrimary; self.result = result }
    func initialize() async throws {}
    func search(imdbId: String, type: MediaType, season: Int?, episode: Int?) async throws -> [TorrentResult] {
        #expect(type == .series); coordinates.append([season, episode])
        if failsPrimary { throw URLError(.unsupportedURL) }
        return result
    }
    func searchByQuery(query: String, type: MediaType) async throws -> [TorrentResult] {
        #expect(type == .series); queries.append(query); return result
    }
}

private actor EpisodeServerSpy: DetailYAWFStreamProviding {
    struct Resolve: Sendable, Equatable {
        var hash: String; var service: DebridServiceType?; var mediaID: String?; var type: MediaType?
        var season: Int?; var episode: Int?
    }
    var searches: [[Int?]] = []
    var resolves: [Resolve] = []
    let enabled: Bool
    init(enabled: Bool = true) { self.enabled = enabled }
    func search(imdbID: String, type: MediaType, season: Int?, episode: Int?, title: String?, year: Int?) async throws -> [TorrentResult] {
        #expect(type == .series); searches.append([season, episode])
        guard enabled else { throw YAWFStreamError.notEnabled }
        return []
    }
    func resolveStream(infoHash: String, preferredService: DebridServiceType?, mediaID: String?, mediaType: MediaType?, seasonNumber: Int?, episodeNumber: Int?) async throws -> StreamInfo {
        Issue.record("Automatic episode playback must not use the wait-capable server endpoint.")
        throw DebridError.fileNotReady("The fixture only accepts ready playback.")
    }
    func resolveReadyStream(infoHash: String, preferredService: DebridServiceType?, mediaID: String?, mediaType: MediaType?, seasonNumber: Int?, episodeNumber: Int?) async throws -> StreamInfo {
        resolves.append(Resolve(hash: infoHash, service: preferredService, mediaID: mediaID, type: mediaType, season: seasonNumber, episode: episodeNumber))
        return Fixtures.stream(url: "https://8.8.8.8/server.mp4")
    }
}

@Suite("Episode continuation provider routing")
struct PlayerEpisodeSourceTests {
    let episode = PlayerSessionRequest.NextEpisodeCandidate(episodeId: "s2e1", seasonNumber: 2, episodeNumber: 1, title: "Premiere")
    let hash = String(repeating: "a", count: 40)

    @Test func appendedEpisodeUsesChildFilesAndParentRecoveryAcrossLocalAndServerSearch() async throws {
        let local = EpisodeIndexerSpy(failsPrimary: true), server = EpisodeServerSpy()
        let next = PlayerSessionRequest.NextEpisodeCandidate(episodeId: "30984-s18e4", seasonNumber: 18,
                                                             episodeNumber: 4, title: "Chapter 4")
        let mediaID = "series-omdb-tt0434665"
        _ = try await PlayerEpisodeSourceSearch(local: local, server: server).search(
            next, mediaId: mediaID, imdbId: nil, title: "Bleach")
        #expect(await local.coordinates == [[2, 4]])
        #expect(await local.queries.contains("Bleach: Thousand-Year Blood War S02E04"))
        #expect(await server.searches == [[2, 4]])
        let manager = StubDebridManager()
        let source = Fixtures.torrent(hash: hash, title: "Bleach S02E04", cached: true)
        let resolved = try await PlayerEpisodeSourceResolver(local: manager, server: server)
            .resolve(source, episode: next, mediaId: mediaID)
        #expect(await manager.lastResolvedSeasonNumber == 2)
        #expect(await manager.lastResolvedEpisodeNumber == 4)
        #expect(resolved.recoveryContext?.mediaID == mediaID)
        #expect(resolved.recoveryContext?.seasonNumber == 18)
        #expect(resolved.recoveryContext?.episodeNumber == 4)
    }

    @Test func primarySearchFailureFallsBackToTheExactEpisodeQuery() async throws {
        let local = EpisodeIndexerSpy(failsPrimary: true), server = EpisodeServerSpy(enabled: false)
        _ = try await PlayerEpisodeSourceSearch(local: local, server: server).search(
            episode, mediaId: "omdb-tt123", imdbId: "tt123", title: "Series Name")
        #expect(await local.coordinates == [[2, 1]])
        #expect(await local.queries == ["Series Name S02E01"])
        #expect(await server.searches == [[2, 1]])
    }

    @Test func noIMDbUsesTitleQueryWithoutCallingServerWithAnInvalidIdentifier() async throws {
        let local = EpisodeIndexerSpy(), server = EpisodeServerSpy()
        _ = try await PlayerEpisodeSourceSearch(local: local, server: server).search(
            episode, mediaId: "provider-show-5", imdbId: nil, title: "Series Name")
        #expect(await local.coordinates.isEmpty)
        #expect(await local.queries == ["Series Name S02E01"])
        #expect(await server.searches.isEmpty)
    }

    @Test func serverOwnedSourceReturnsToServerWithMediaAndEpisodeAuthority() async throws {
        let local = StubDebridManager(), server = EpisodeServerSpy()
        var source = Fixtures.torrent(hash: hash, title: "Series", cached: true)
        source.resolutionAuthority = .yawfStream
        _ = try await PlayerEpisodeSourceResolver(local: local, server: server).resolve(source, episode: episode, mediaId: "tt123")
        #expect(await server.resolves == [.init(hash: hash, service: .realDebrid, mediaID: "tt123", type: .series, season: 2, episode: 1)])
        #expect(await local.lastResolvedHash == nil)
    }

    @Test func localSourceUsesNewEpisodeCoordinatesAndFreshRecoveryIdentity() async throws {
        let local = StubDebridManager(), server = EpisodeServerSpy()
        let source = Fixtures.torrent(hash: hash, title: "Series", cached: true)
        let result = try await PlayerEpisodeSourceResolver(local: local, server: server).resolve(source, episode: episode, mediaId: "tt123")
        #expect(await local.lastResolvedHash == hash)
        #expect(await local.instantResolutionCount == 1)
        #expect(await local.lastResolvedSeasonNumber == 2)
        #expect(await local.lastResolvedEpisodeNumber == 1)
        #expect(result.recoveryContext?.mediaID == "tt123")
        #expect(result.recoveryContext?.mediaType == .series)
        #expect(result.recoveryContext?.effectiveResolutionAuthority == .localDebrid)
        #expect(result.recoveryContext?.torrentId == nil)
        #expect(await server.resolves.isEmpty)
    }

    @Test func directSourceKeepsAllowedHeadersAndNeverBorrowsTheDeclaredTorrent() async throws {
        let local = StubDebridManager(), server = EpisodeServerSpy()
        var source = Fixtures.torrent(hash: hash, title: "Series")
        source.directStreamURL = "https://8.8.8.8/episode.mp4"
        source.directStreamRequestHeaders = ["User-Agent": "Player QA"]
        let result = try await PlayerEpisodeSourceResolver(local: local, server: server).resolve(source, episode: episode, mediaId: "tt123")
        #expect(result.requestHeaders?["User-Agent"] == "Player QA")
        let context = try #require(result.recoveryContext)
        #expect(context.directResumeDigest != nil)
        #expect(context.mediaID == "tt123" && context.seasonNumber == 2 && context.episodeNumber == 1)
        #expect(context.magnetURI == nil && context.torrentId == nil)
        #expect(DebridHashValidator.normalizedInfoHash(context.infoHash) == nil)
        #expect(await local.lastResolvedHash == nil)
        #expect(await server.resolves.isEmpty)
    }

    @Test func localEpisodeRetainsExactProviderTransferForLaterResume() async throws {
        let local = StubDebridManager(), server = EpisodeServerSpy()
        let source = Fixtures.torrent(hash: hash, title: "Series", cached: true)
        let context = try #require(StreamRecoveryContext(infoHash: hash, seasonNumber: 2, episodeNumber: 1,
            torrentId: "321", resolvedDebridService: DebridServiceType.torBox.rawValue,
            resolvedFileName: "Series.S02E01.mkv", resolvedFileSizeBytes: 428))
        await local.setResolvedStream(Fixtures.stream(fileName: "Series.S02E01.mkv", sizeBytes: 428,
            debridService: DebridServiceType.torBox.rawValue, recoveryContext: context))
        let result = try await PlayerEpisodeSourceResolver(local: local, server: server).resolve(
            source, episode: episode, mediaId: "series-omdb-tt1234567")
        #expect(result.recoveryContext?.torrentId == "321")
        #expect(result.recoveryContext?.resolvedFileName == result.fileName)
        #expect(result.recoveryContext?.reuseExistingTransferOnly == true)
        #expect(result.recoveryContext?.mediaID == "series-omdb-tt1234567")
    }
}

@Suite("Saved direct source reacquisition")
struct PlayerDirectSourceResumeTests {
    let mediaID = "series-omdb-tt1234567"
    let query = PlaybackSourceQuery(imdbID: "tt1234567", type: .series, season: 2, episode: 3,
        title: "Night Shift", year: 2024)

    private func row(url: String = "https://8.8.8.8/episode.mp4?token=fixture-link-secret",
                     agent: String = "fixture-agent", bytes: Int64 = 999) -> TorrentResult {
        .fromSearch(infoHash: String(repeating: "a", count: 40), title: "Night.Shift.S02E03.1080p",
            sizeBytes: bytes, seeders: 0, leechers: 0, indexerName: "TestAddon",
            directStreamURL: url, directStreamRequestHeaders: ["User-Agent": agent])
    }

    @Test func durableProofOmitsTheURLAndCanResolveTheExactTransportBeforeSlowProvidersComplete() async throws {
        let source = row()
        let initial = try #require(source.directPlaybackStream(mediaID: mediaID, type: .series, season: 2, episode: 3))
        let data = try JSONEncoder().encode(try #require(initial.recoveryContext))
        let record = String(decoding: data, as: UTF8.self)
        #expect(!record.contains("fixture-link-secret") && !record.contains("fixture-agent"))
        #expect(!record.contains("episode.mp4") && !record.contains(source.infoHash))
        let saved = try JSONDecoder().decode(StreamRecoveryContext.self, from: data)
        #expect(DebridReadyTransferReference(context: saved) == nil)
        let alternate = row(url: "https://8.8.8.8/episode.mp4?token=new-link")
        let returned = try await PlayerDirectSourceResume.resolve(saved, query: query) { query, onBatch in
            #expect(query.season == 2 && query.episode == 3)
            await onBatch?([alternate, source])
            try await Task.sleep(for: .seconds(5))
            Issue.record("Reacquisition waited for the remaining indexers after the exact direct link was found")
            return [source]
        }
        #expect(returned.streamURL == initial.streamURL && returned.requestHeaders == initial.requestHeaders)
        #expect(returned.recoveryContext == saved)
    }

    @Test func aDifferentTransportOrEditionCannotInheritTheCheckpoint() async throws {
        let source = row()
        let initial = try #require(source.directPlaybackStream(mediaID: mediaID, type: .series, season: 2, episode: 3))
        let saved = try #require(initial.recoveryContext)
        var server = source
        server.resolutionAuthority = .yawfStream
        var magnet = source
        magnet.directStreamURL = nil
        let replacements = [server, magnet, row(url: "https://8.8.8.8/episode.mp4?token=other"),
                            row(agent: "changed"), row(bytes: 1_000)]
        await #expect(throws: DebridReadyTransferReference.unavailable) {
            _ = try await PlayerDirectSourceResume.resolve(saved, query: query) { _, _ in replacements }
        }
        let wrongEpisode = PlaybackSourceQuery(imdbID: query.imdbID, type: .series, season: 2, episode: 4,
            title: query.title, year: query.year)
        await #expect(throws: DebridReadyTransferReference.unavailable) {
            _ = try await PlayerDirectSourceResume.resolve(saved, query: wrongEpisode) { _, _ in
                Issue.record("A mismatched episode must not search for or open the saved direct link")
                return [source]
            }
        }
    }

    @Test func aResolverEndpointWithoutAHashDoesNotBecomeAnAutomaticResumeLink() throws {
        var source = row(url: "https://torrentio.strem.fun/resolve/example/episode.mp4")
        source.infoHash = "direct-fixture"
        source.magnetURI = nil
        let stream = try #require(source.directPlaybackStream(mediaID: mediaID, type: .series, season: 2, episode: 3))
        #expect(stream.recoveryContext == nil)
    }
}
