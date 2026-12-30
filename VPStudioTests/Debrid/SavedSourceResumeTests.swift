import Foundation
import Testing
@testable import VPStudio

/// J38 (journey, candidate 63): Resume through the production saved-source
/// path (`AppState.resolveSavedHistoryStream`, which Continue Watching and the
/// title page's Resume both use). The position is saved on a stream the
/// debrid manager resolved, as a played title saves it (its recovery context,
/// through JSON as the history stores it). No player, no network, no media.
@MainActor
@Suite("Resume reopens the saved debrid file", .serialized)
struct SavedSourceResumeTests {
    private static let hash = String(repeating: "3d", count: 20)

    /// A Real-Debrid-shaped service: an https link for the first play, a new
    /// one when the same ready transfer is reopened.
    private actor ProviderStandIn: DebridReadyTransferProviding {
        nonisolated let serviceType = DebridServiceType.realDebrid
        private(set) var readyRequests: [DebridReadyTransferReference] = []
        func validateToken() async throws -> Bool { true }
        func getAccountInfo() async throws -> DebridAccountInfo {
            DebridAccountInfo(username: "stand-in", email: nil, premiumExpiry: nil, isPremium: true)
        }
        func checkCache(hashes: [String]) async throws -> [String: CacheStatus] {
            Dictionary(uniqueKeysWithValues: hashes.map { ($0, .cached(fileId: nil, fileName: nil, fileSize: nil)) })
        }
        func addMagnet(hash: String) async throws -> String { "TRANSFER7" }
        func selectFiles(torrentId: String, fileIds: [Int]) async throws {}
        func getStreamURL(torrentId: String) async throws -> StreamInfo { link("https://1.1.1.1/first") }
        func unrestrict(link: String) async throws -> URL { throw URLError(.unsupportedURL) }
        func getReadyStream(for reference: DebridReadyTransferReference) async throws -> StreamInfo {
            readyRequests.append(reference)
            return link("https://1.1.1.1/renewed")
        }
        private func link(_ url: String) -> StreamInfo {
            StreamInfo(streamURL: URL(string: url)!, quality: .hd1080p, codec: .h264, audio: .aac, source: .bluRay,
                       hdr: .sdr, fileName: "Harbor.2009.1080p.BluRay.x264.mkv", sizeBytes: 42,
                       debridService: serviceType.rawValue)
        }
    }

    private func appState(_ factory: @escaping DebridServiceFactory) async throws -> AppState {
        let database = IsolatedAppState.migratedDatabase()
        let secrets = TestSecretStore()
        let manager = DebridManager(database: database, secretStore: secrets, serviceFactory: factory)
        _ = try await manager.persistConfiguration(.init(id: "resume-debrid", serviceType: .realDebrid, apiTokenRef: ""),
                                                   token: "resume-placeholder")
        return AppState(database: database, secretStore: secrets, debridManager: manager,
                        indexerManager: IndexerManager(database: database, secretStore: secrets, indexers: [], hasInitialized: true))
    }

    /// The position as the watch history keeps it.
    private func saved(_ stream: StreamInfo) throws -> StreamRecoveryContext {
        let context = try #require(stream.recoveryContext, "a resolved stream carries its recovery context")
        return try JSONDecoder().decode(StreamRecoveryContext.self, from: JSONEncoder().encode(context))
    }

    private let query = PlaybackSourceQuery(imdbID: "tt0499549", type: .movie, season: nil, episode: nil,
                                            title: "Harbor", year: 2009)

    /// The product: a saved position on a provider's file reopens that file.
    @Test func resumeReopensTheSameProviderFileWithANewLink() async throws {
        let provider = ProviderStandIn()
        let app = try await appState { _, _ in provider }
        let first = try await app.debridManager.resolveInstantStream(hash: Self.hash, preferredService: .realDebrid,
                                                                     magnetURI: nil, seasonNumber: nil, episodeNumber: nil)
        #expect(first.streamURL.absoluteString == "https://1.1.1.1/first")
        let resumed = try await app.resolveSavedHistoryStream(from: try saved(first), directQuery: query)
        #expect(resumed.streamURL.absoluteString == "https://1.1.1.1/renewed")
        #expect(resumed.fileName == first.fileName)
        #expect(resumed.recoveryContext?.torrentId == "TRANSFER7")
        #expect(await provider.readyRequests.map(\.torrentID) == ["TRANSFER7"])
    }

    /// The QA debrid fixture: its own configured file reopens in a QA launch,
    /// and nowhere else.
    @Test func theQAFixtureResumesItsOwnFileOnlyInAQALaunch() async throws {
        let file = try NativeEngineFixtures.url("Harbor.2009.3D.1080p.BluRay.x264.mp4")
        let fixture = QADebridFixture(hash: Self.hash, serviceType: .realDebrid, streamURLs: [file],
                                      fileName: "Harbor.2009.3D.1080p.BluRay.x264.mp4")
        let app = try await appState { _, _ in QADebridService(fixture: fixture) }
        DebridManager.setQAModeOverride(true)
        defer { DebridManager.setQAModeOverride(nil) }
        let first = try await app.debridManager.resolveInstantStream(hash: Self.hash, preferredService: .realDebrid,
                                                                     magnetURI: nil, seasonNumber: nil, episodeNumber: nil)
        #expect(first.streamURL == file)
        let context = try saved(first)
        let resumed = try await app.resolveSavedHistoryStream(from: context, directQuery: query)
        #expect(resumed.streamURL == file && resumed.fileName == fixture.fileName)

        // Outside a QA launch the same local link is refused, as on the first play.
        DebridManager.setQAModeOverride(false)
        await #expect(throws: (any Error).self) {
            _ = try await app.resolveSavedHistoryStream(from: context, directQuery: query)
        }
    }
}
