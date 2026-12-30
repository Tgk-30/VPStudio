import Foundation
import Testing
@testable import VPStudio

/// Batch 51: "this version holds no single file for the chosen episode" is its
/// own failure. It reads without a "Network error:" prefix, offers no Retry,
/// and is not passed to the next provider as if it were an outage.
@Suite("Episode file version failure")
struct EpisodeFileVersionFailureTests {
    private actor ProviderStandIn: DebridServiceProtocol {
        nonisolated let serviceType: DebridServiceType
        private(set) var added: [String] = []
        private(set) var episodeChecks = 0
        init(_ type: DebridServiceType) { serviceType = type }

        func validateToken() async throws -> Bool { true }
        func getAccountInfo() async throws -> DebridAccountInfo {
            DebridAccountInfo(username: "stand-in", email: nil, premiumExpiry: nil, isPremium: true)
        }
        func checkCache(hashes: [String]) async throws -> [String: CacheStatus] {
            Dictionary(uniqueKeysWithValues: hashes.map { ($0, .cached(fileId: nil, fileName: nil, fileSize: nil)) })
        }
        func addMagnet(hash: String) async throws -> String { added.append(hash); return "t-1" }
        func selectFiles(torrentId: String, fileIds: [Int]) async throws {}
        func selectMatchingEpisodeFile(torrentId: String, seasonNumber: Int, episodeNumber: Int,
                                       resolvedFileNameHint: String?, resolvedFileSizeHint: Int64?) async throws -> Bool {
            episodeChecks += 1
            return false
        }
        func getStreamURL(torrentId: String) async throws -> StreamInfo { throw DebridError.torrentNotFound(torrentId) }
        func unrestrict(link: String) async throws -> URL { throw DebridError.torrentNotFound(link) }
    }

    @Test func itReadsAsItsOwnSentenceWithNoRetry() {
        let named = AppError(DebridError.noEpisodeFile(service: "AllDebrid"))
        #expect(named.errorDescription == "AllDebrid couldn’t tell which file in this version is the episode you chose. Try another version.")
        #expect(named.recoverySuggestion == nil, "a second line would offer Retry on a version that can't play this episode")
        let unnamed = AppError(DebridError.noEpisodeFile(service: nil))
        #expect(unnamed.errorDescription == "Couldn’t tell which file in this version is the episode you chose. Try another version.")
        #expect(unnamed.errorDescription?.contains("Network error") == false)
    }

    @Test func theNextProviderIsNotAskedForTheSameVersion() async throws {
        let first = ProviderStandIn(.realDebrid)
        let second = ProviderStandIn(.torBox)
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let manager = DebridManager(database: database, secretStore: TestSecretStore(),
                                    serviceFactory: { type, _ in type == .realDebrid ? first : second })
        _ = try await manager.persistConfiguration(.init(id: "rd", serviceType: .realDebrid, apiTokenRef: ""), token: "a")
        _ = try await manager.persistConfiguration(.init(id: "tb", serviceType: .torBox, apiTokenRef: ""), token: "b")
        // Saving a configuration doesn't start its service; the manager does that when it loads.
        try await manager.initialize()

        await #expect(throws: DebridError.noEpisodeFile(service: nil)) {
            _ = try await manager._testResolveStreamForServices(hash: String(repeating: "ab", count: 20),
                candidateServices: [.realDebrid, .torBox], seasonNumber: 1, episodeNumber: 2)
        }
        #expect(await first.episodeChecks == 1)
        #expect(await second.added.isEmpty, "the version was retried on another provider")
    }
}
