import Foundation
import Testing
import SwiftUI
import os
@testable import VPStudio

@Suite("Privacy mode network gate", .serialized)
struct NetworkModeTests {
    @Test func policyMatchesYAWFStreamsThreeModes() {
        for category in NetworkCategory.allCases {
            #expect(NetworkModePolicy.allows(category, mode: .standard, host: "api.example.com"))
        }
        for category: NetworkCategory in [.metadata, .artwork, .debrid, .indexers, .subtitles, .yawfServer, .streaming] {
            #expect(NetworkModePolicy.allows(category, mode: .fullLocal, host: "api.example.com"))
        }
        for category: NetworkCategory in [.ai, .sync, .environments] {
            #expect(!NetworkModePolicy.allows(category, mode: .fullLocal, host: "api.example.com"))
        }
        for category in NetworkCategory.allCases {
            #expect(!NetworkModePolicy.allows(category, mode: .offline, host: "api.example.com"))
        }
        #expect(NetworkModePolicy.allows(.yawfServer, mode: .offline, host: "192.168.1.20"))
        #expect(NetworkModePolicy.allows(.streaming, mode: .offline, host: "nas.local"))
        #expect(!NetworkModePolicy.allows(.metadata, mode: .offline, host: "127.0.0.1"))
    }

    @Test func localHostsAreOnlyPrivateOrLoopback() {
        for host in ["127.0.0.1", "localhost", "10.0.0.4", "172.16.9.1", "172.31.255.1", "192.168.0.2", "169.254.3.3", "::1", "media.local"] {
            #expect(NetworkModePolicy.isLocal(host), "\(host)")
        }
        for host in ["8.8.8.8", "172.32.0.1", "172.15.0.1", "example.com", "193.168.0.1", "192.168.1.20.example.org", "10.example.0.0.1", "", "local"] {
            #expect(!NetworkModePolicy.isLocal(host), "\(host)")
        }
        #expect(NetworkModePolicy.allowsPlayback(of: URL(fileURLWithPath: "/tmp/movie.mkv"), mode: .offline))
        #expect(!NetworkModePolicy.allowsPlayback(of: URL(string: "https://cdn.example.com/x")!, mode: .offline))
    }

    /// Local addresses in forms that a reader could take for something else:
    /// a sign-in inside the address, a dot at the end, hex, a short form, an
    /// interface name on an address that has none.
    @Test(arguments: ["viewer@nas", "viewer:secret@192.168.1.20", "nas.", "192.168.1.20.", "0x0a000001", "0x7f.0.0.1",
                      "10.1", "[fd12::1%25en0]"])
    func aSourcePasswordIsNotSentToAnOddlyWrittenLocalAddress(host: String) {
        let account = SourceAccount(username: "viewer", password: "fixture")
        #expect(throws: SourceIssue.address) { _ = try SourceHTTP(origin: SourceOrigin("http://\(host):8080/media"), account: account) }
        #expect(throws: SourceIssue.address) { _ = try FTPSource(address: "ftp://\(host)/movies", account: account) }
        #expect(throws: SourceIssue.address) { _ = try NFSSource(address: "nfs://\(host)/movies") }
    }

    /// A source password goes without encryption only to the viewer's own
    /// network.
    @Test(arguments: [("nas", true), ("192.168.1.20", true), ("nas.local", true), ("xn--mller-kva.local", true), ("[fd12::1]", true), ("[::ffff:10.0.0.5]", true),
                      ("010.0.0.1", false), ("134744072", false), ("10.0.0.1.example.com", false), ("nas.example.com", false),
                      ("[fc::1]", false), ("nas.lan", false), ("100.64.0.1", false)])
    func aSourcePasswordGoesUnencryptedOnlyToTheViewersOwnNetwork(host: String, isAllowed: Bool) throws {
        let account = SourceAccount(username: "viewer", password: "fixture")
        func accepts(_ make: () throws -> Void) -> Bool { (try? make()) != nil }
        #expect(accepts { _ = try SourceHTTP(origin: SourceOrigin("http://\(host):8080/media"), account: account) } == isAllowed)
        #expect(accepts { _ = try FTPSource(address: "ftp://\(host)/movies", account: account) } == isAllowed)
        #expect(accepts { _ = try NFSSource(address: "nfs://\(host)/movies") } == isAllowed)
        if !isAllowed {
            #expect(throws: SourceIssue.address, "the address is refused, not the sign-in") {
                _ = try FTPSource(address: "ftp://\(host)/movies", account: account)
            }
        }
        #expect(accepts { _ = try SourceHTTP(origin: SourceOrigin("https://\(host):8080/media"), account: account) })
    }

    /// Until F18 an address takes ASCII letters only, on every road. The viewer
    /// is told what to enter instead. A local name reaches its device only in
    /// its own letters, so F18 cannot just turn it into its xn-- form.
    @Test(arguments: ["http://müller.local:8080/media", "https://müller.local:8080/media", "ftp://müller.local/movies",
                      "nfs://müller.local/movies", "http://nas/Müller", "nfs://nas/Müller"])
    func anAddressWithAnUmlautIsTaken(address: String) {
        var refusal: (any Error)?
        withKnownIssue("F18: letters outside ASCII are refused in a source address", isIntermittent: true) {
            do {
                switch address.prefix(3) {
                case "ftp": _ = try FTPSource(address: address, account: nil)
                case "nfs": _ = try NFSSource(address: address)
                default: _ = try SourceHTTP(origin: SourceOrigin(address))
                }
            } catch {
                refusal = error
                throw error
            }
        }
        if let refusal { #expect(SourceIssue.from(refusal).errorDescription?.contains("IP address") == true) }
    }

    /// What Offline mode, the loopback-only QA rule and the test network guard
    /// call local does not grow with the list for passwords.
    @Test(arguments: ["nas", "nas.lan", "100.64.0.1", "box.home.arpa", "api.internal"])
    func theListForPasswordsDoesNotOpenTheOtherChecks(host: String) {
        #expect(!NetworkModePolicy.isLocal(host))
        #expect(!NetworkModePolicy.allows(.streaming, mode: .offline, host: host))
        #expect(NetworkModeGate.refuses(.streaming, mode: .standard, host: host, loopbackOnly: true))
    }

    /// A server at a name without a dot works, but not in Offline mode. The
    /// app's own gate refuses it there before anything is sent, and the viewer
    /// is told so. Any other failure keeps the general sentence.
    @Test(arguments: [(NetworkMode.offline, "nas", true), (.offline, "192.168.1.20", false), (.standard, "nas", false)])
    func aServerThatOfflineModeRefusesSaysSo(mode: NetworkMode, host: String, namesTheMode: Bool) async throws {
        let saved = NetworkModeState.shared.mode
        defer { NetworkModeState.shared.mode = saved }
        NetworkModeState.shared.mode = mode
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: TestSecretStore())
        let client = namesTheMode ? YAWFStreamClient(settingsManager: settings)
            : YAWFStreamClient(settingsManager: settings, session: URLProtocolHarness.makeSession { _ in
                throw URLError(.cannotConnectToHost)
            })
        let draft = YAWFStreamConnectionDraft(isEnabled: true, serverURL: URL(string: "http://\(host):8787/yawf"),
            username: "viewer", password: "fixture", allowsInsecureHTTP: true)
        let error = await #expect(throws: YAWFStreamError.self) {
            try await client.saveConnection(draft, intent: .signIn(code: nil))
        }
        let message = try #require(error?.errorDescription)
        #expect(message.contains("Offline mode") == namesTheMode)
        #expect(message.hasPrefix("Could not reach YAWF Stream") == !namesTheMode)
    }

    @Test @MainActor func offlineMovieUsesSavedMetadataAndExplainsWhySourcesAreHidden() async throws {
        let saved = NetworkModeState.shared.mode
        defer { NetworkModeState.shared.mode = saved }
        NetworkModeState.shared.mode = .offline
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let state = AppState(database: database, secretStore: TestSecretStore())
        let id = "movie-omdb-tt1000214"
        let preview = MediaPreview(id: id, type: .movie, title: "Night Shift", year: 2025,
            posterPath: nil, imdbRating: nil, tmdbId: nil)
        try await database.saveMediaItem(MediaItem(id: id, type: .movie, title: preview.title, year: 2025))
        let lookups = OSAllocatedUnfairLock(initialState: 0)
        let vm = DetailViewModel(appState: state, metadataConfigurationProviderFactory: { _ in
            lookups.withLock { $0 += 1 }
            return StubMetadataProvider()
        })
        let configuration = MetadataProviderConfiguration(omdbApiKey: "fixture")
        await vm.loadDetail(preview: preview, configuration: configuration)
        #expect(lookups.withLock { $0 } == 0)
        #expect(vm.mediaItem?.id == id)
        #if canImport(UIKit)
        let text = SwiftUIViewDiagnosticHost.accessibleText(
            SeriesDetailLayout(viewModel: vm, artworkPreview: preview, title: preview.title,
                metadataConfiguration: configuration, mediaType: .movie, streamResultsAnchor: "sources",
                isPlayerOpening: .constant(false), playerOpeningError: .constant(nil),
                onPlayPrimary: {}, onPlayTorrent: { _, _ in }, onShowRatingSheet: {})
                .environment(state), width: 1280, height: 2200)
        #expect(!text.contains("Sources"))
        #expect(text.contains { $0.contains("Offline mode") })
        #endif
    }

    @Test @MainActor func offlineDetailSkipsInternetDiscoveryButKeepsLANSearch() async throws {
        let saved = NetworkModeState.shared.mode
        defer { NetworkModeState.shared.mode = saved }
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let state = AppState(database: database, secretStore: TestSecretStore())
        let provider = SourceRequestLog()
        let debrid = StubDebridManager()
        let vm = DetailViewModel(appState: state, indexerManager: provider,
            debridManager: debrid, yawfStreamProvider: provider)
        let id = "movie-omdb-tt1000214"
        let preview = MediaPreview(id: id, type: .movie, title: "Night Shift", year: 2025,
            posterPath: nil, imdbRating: nil, tmdbId: nil)
        vm.setPreviewContext(preview)
        vm.mediaItem = MediaItem(id: id, type: .movie, title: preview.title, year: 2025)
        NetworkModeState.shared.mode = .offline
        #expect(await vm.shouldAutoSearchPlaybackSources() == false)
        let choice = vm.openInitialSourceChoices(for: preview)
        #expect(choice == .unavailable)
        await vm.searchTorrents()
        _ = await vm.resolvePrimaryPlaybackSource()
        let stale = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Retained version", cached: true)
        #expect(vm.downloadIntent(for: stale) == nil)
        let stream = await vm.resolveStream(torrent: stale)
        #expect(stream == nil)
        #expect(await debrid.lastResolvedHash == nil)
        #expect(await provider.requests.isEmpty)

        try await state.settingsManager.setString(key: SettingsKeys.yawfStreamEnabled, value: "1")
        try await state.settingsManager.setString(key: SettingsKeys.yawfStreamBaseURL, value: "https://203.0.113.9")
        await vm.searchTorrents()
        #expect(await provider.requests.isEmpty)
        await provider.addTestVersions()
        try await state.settingsManager.setString(key: SettingsKeys.yawfStreamBaseURL, value: "https://192.168.1.20")
        await vm.searchTorrents()
        #expect(await provider.requests == ["server"])
        #expect(vm.torrents.map(\.title) == ["Server version"])

        NetworkModeState.shared.mode = .standard
        vm.invalidateSourceChoices()
        await vm.searchTorrents()
        let requests = await provider.requests
        #expect(requests.contains("indexer"))
        #expect(vm.torrents.contains { $0.title == "Internet version" })
    }

    @Test @MainActor func offlineSavedLinksStopBeforeLookingForAnIndexerOrTransfer() async throws {
        let saved = NetworkModeState.shared.mode
        defer { NetworkModeState.shared.mode = saved }
        NetworkModeState.shared.mode = .offline
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let state = AppState(database: db, secretStore: TestSecretStore())
        let query = PlaybackSourceQuery(imdbID: nil, type: .movie, season: nil, episode: nil, title: "Test", year: nil)
        // Incomplete recovery references must not even enter provider validation.
        for digest in [nil, String(repeating: "a", count: 64)] {
            let context = try #require(StreamRecoveryContext(infoHash: String(repeating: "b", count: 40),
                                                             directResumeDigest: digest))
            do {
                _ = try await state.resolveSavedHistoryStream(from: context, directQuery: query)
                Issue.record("Offline mode should have stopped link recovery")
            } catch {
                #expect(error is NetworkModeBlockedError)
            }
        }
    }

    @Test func existingSessionsRespectModeChangesBeforeReachingTheTransport() async throws {
        let saved = NetworkModeState.shared.mode
        defer { NetworkModeState.shared.mode = saved }
        for category in NetworkCategory.allCases {
            RecordingTransport.log.withLock { $0.removeAll() }
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [RecordingTransport.self]
            let session = URLSession(configuration: config.gated(category))
            defer { session.invalidateAndCancel() }
            var expected = [String]()
            for mode: NetworkMode in [.standard, .offline, .fullLocal, .offline, .standard] {
                NetworkModeState.shared.mode = mode
                let unrestricted = mode == .standard || (mode == .fullLocal && ![.ai, .sync, .environments].contains(category))
                for host in ["203.0.113.9", "192.168.1.20"] {
                    let allowed = unrestricted || (mode == .offline && host == "192.168.1.20"
                        && [.yawfServer, .streaming].contains(category))
                    let url = URL(string: "https://\(host)/\(mode.rawValue)")!
                    if allowed { expected.append(url.absoluteString) }
                    do {
                        _ = try await session.data(from: url)
                        #expect(allowed, "\(category) in \(mode)")
                    } catch let error as URLError {
                        #expect(!allowed && error.code == .notConnectedToInternet)
                    }
                }
                #expect(RecordingTransport.log.withLock { $0 } == expected, "\(category) in \(mode)")
            }
        }
    }

    @Test func gatedSessionsFailBeforeSendingAndStandardRestoresThem() async throws {
        let saved = NetworkModeState.shared.mode
        defer { NetworkModeState.shared.mode = saved }
        let session = URLSession(configuration: URLSessionConfiguration.ephemeral.gated(.ai))
        let request = URLRequest(url: URL(string: "https://203.0.113.9/never")!)
        NetworkModeState.shared.mode = .fullLocal
        #expect(AINetworkGate.canInit(with: request))
        #expect(!MetadataNetworkGate.canInit(with: request))
        do {
            _ = try await session.data(for: request)
            Issue.record("Expected the gate to refuse the request")
        } catch let error as URLError {
            #expect(error.code == .notConnectedToInternet)
            #expect(error.localizedDescription.contains("Full Local"))
        }
        NetworkModeState.shared.mode = .standard
        #expect(!AINetworkGate.canInit(with: request))
        #expect(NetworkMode.resolved(nil) == .standard && NetworkMode.resolved("offline") == .offline)
    }

    @Test @MainActor func offlineModeRefusesRemoteStreamsButNotDownloads() async {
        let saved = NetworkModeState.shared.mode
        defer { NetworkModeState.shared.mode = saved }
        NetworkModeState.shared.mode = .offline
        let remote = Fixtures.stream(url: "https://cdn.example.com/movie", fileName: "Movie.mp4")
        let result = await EmbeddedPlaybackAdmission.confirm(stream: remote, ownsLaunch: { true }) { .ksPlayerDirect }
        #expect(result == .offline)
        #expect(result.message?.contains("Offline mode") == true)
        let local = Fixtures.stream(url: "file:///tmp/missing-\(UUID()).mp4", fileName: "Movie.mp4")
        #expect(await EmbeddedPlaybackAdmission.confirm(stream: local, ownsLaunch: { true }) { .ksPlayerDirect } != .offline)
    }
}

private final class RecordingTransport: URLProtocol, @unchecked Sendable {
    static let log = OSAllocatedUnfairLock(initialState: [String]())
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        Self.log.withLock { $0.append(url.absoluteString) }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private actor SourceRequestLog: DetailIndexerManaging, DetailYAWFStreamProviding {
    private(set) var requests: [String] = []

    func initialize() async throws {}
    func search(imdbId: String, type: MediaType, season: Int?, episode: Int?) async throws -> [TorrentResult] {
        requests.append("indexer")
        return []
    }
    func searchByQuery(query: String, type: MediaType) async throws -> [TorrentResult] {
        requests.append("title")
        return []
    }
    func searchServerSources(_ query: PlaybackSourceQuery, onBatch: PlaybackSourceBatchHandler?) async throws -> [TorrentResult] {
        requests.append("server")
        guard !rows.isEmpty else { return [] }
        await onBatch?(rows)
        return rows
    }

    private var rows: [TorrentResult] = []
    func addTestVersions() {
        var server = Fixtures.torrent(hash: String(repeating: "c", count: 40), title: "Server version")
        server.resolutionAuthority = .yawfStream
        var internet = Fixtures.torrent(hash: String(repeating: "d", count: 40), title: "Internet version")
        internet.directStreamURL = "https://media.example.org/video.mp4"
        rows = [server, internet]
    }
    func search(imdbID: String, type: MediaType, season: Int?, episode: Int?, title: String?, year: Int?) async throws -> [TorrentResult] {
        Issue.record("Unexpected unscoped search")
        return []
    }
    func resolveStream(infoHash: String, preferredService: DebridServiceType?, mediaID: String?,
                       mediaType: MediaType?, seasonNumber: Int?, episodeNumber: Int?) async throws -> StreamInfo {
        Issue.record("Empty search must not resolve a stream")
        throw URLError(.notConnectedToInternet)
    }
}
