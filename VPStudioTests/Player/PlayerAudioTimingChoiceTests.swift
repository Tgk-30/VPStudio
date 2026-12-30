import Foundation
import Testing
@testable import VPStudio

@Suite("Audio timing durable title choices", .serialized)
struct PlayerAudioSyncPersistenceTests {
    private actor NoSecrets: SecretStore {
        func getSecret(for key: String) async throws -> String? { nil }
        func setSecret(_ secret: String, for key: String) async throws { Issue.record("Audio timing does not write secrets") }
        func deleteSecret(for key: String) async throws {}
        func deleteAllSecrets() async throws {}
    }

    @Test func legacyPreferencesMergeExplicitResetAndBoundImportedValues() {
        let old = PlayerTitlePreferences.decode("{\"playbackRate\":1.5,\"subtitlesOff\":true}")
        #expect(old.audioDelayMilliseconds == nil)
        var tuned = old
        tuned.audioDelayMilliseconds = 10_000
        var reset = PlayerTitlePreferences.empty
        reset.audioDelayMilliseconds = 0
        let merged = tuned.merging(reset)
        #expect(merged.audioDelayMilliseconds == 0)
        #expect(merged.playbackRate == 1.5)
        #expect(merged.subtitlesOff == true)
        #expect(PlayerTitlePreferences.decode(merged.encoded) == merged)
        #expect(PlayerTitlePreferences.decode("{\"audioDelayMilliseconds\":999999}").audioDelayMilliseconds == 10_000)
        #expect(PlayerTitlePreferences.empty.encoded == nil)
    }

    @Test func timingPersistsThroughTheExistingStoreAndRemainsEpisodeScoped() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: NoSecrets())
        let key = try #require(PlayerTitlePreferences.storageKey(mediaID: "tt1", episodeID: "episode1"))
        let other = try #require(PlayerTitlePreferences.storageKey(mediaID: "tt1", episodeID: "episode2"))
        var choice = PlayerTitlePreferences.empty
        choice.audioDelayMilliseconds = -10_000
        try await settings.savePlayerTitlePreferences(choice, forKey: key)
        let reopened = SettingsManager(database: database, secretStore: NoSecrets())
        #expect(try await reopened.playerTitlePreferences(forKey: key).audioDelayMilliseconds == -10_000)
        #expect(try await reopened.playerTitlePreferences(forKey: other).audioDelayMilliseconds == nil)
        try await settings.savePlayerTitlePreferences(.empty, forKey: key)
        #expect(try await reopened.playerTitlePreferences(forKey: key) == .empty)
    }
}
