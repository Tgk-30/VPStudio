import Foundation
import Testing
@testable import VPStudio
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

@Suite("Embedded subtitle timing policy")
@MainActor
struct KSEmbeddedSubtitleTimingTests {
    @Test func timingCapabilityExcludesNativeBitmapAndOffButIncludesRealTextConsumers() {
        #expect(PlayerSubtitleSyncPolicy.supportsTiming(subtitlesEnabled: true, externalTrackIndex: -1, compatibilityTextTrack: true))
        #expect(PlayerSubtitleSyncPolicy.supportsTiming(subtitlesEnabled: true, externalTrackIndex: 0, compatibilityTextTrack: false))
        #expect(!PlayerSubtitleSyncPolicy.supportsTiming(subtitlesEnabled: true, externalTrackIndex: -1, compatibilityTextTrack: false))
        #expect(!PlayerSubtitleSyncPolicy.supportsTiming(subtitlesEnabled: false, externalTrackIndex: 0, compatibilityTextTrack: true))
        #expect(PlayerSubtitleSyncPolicy.embeddedDelay(offsetSeconds: 10, isTextTrack: true) == -10)
        #expect(PlayerSubtitleSyncPolicy.embeddedDelay(offsetSeconds: -10, isTextTrack: true) == 10)
        #expect(PlayerSubtitleSyncPolicy.embeddedDelay(offsetSeconds: 10, isTextTrack: false) == 0)
        #expect(PlayerSubtitleSyncPolicy.embeddedDelay(offsetSeconds: -10, isTextTrack: false) == 0)
        #expect(PlayerSubtitleSyncPolicy.embeddedDelay(offsetSeconds: -10, isTextTrack: false, isSeekablePGS: true) == 10)
        #expect(PlayerSubtitleSyncPolicy.supportsTiming(subtitlesEnabled: true, externalTrackIndex: -1,
            compatibilityTextTrack: false, compatibilityBitmapTrack: true))
        #expect(!PlayerSubtitleSyncPolicy.supportsTiming(subtitlesEnabled: false, externalTrackIndex: -1,
            compatibilityTextTrack: false, compatibilityBitmapTrack: true))
    }
    @Test func fullMacRangeIsBoundedBeforeNumericConversionAndAddition() {
        #expect(PlayerSubtitleSyncPolicy.minimumMilliseconds == -10_000)
        #expect(PlayerSubtitleSyncPolicy.maximumMilliseconds == 10_000)
        #expect(PlayerSubtitleSyncPolicy.milliseconds(forOffsetSeconds: .greatestFiniteMagnitude) == 10_000)
        #expect(PlayerSubtitleSyncPolicy.milliseconds(forOffsetSeconds: -.greatestFiniteMagnitude) == -10_000)
        #expect(PlayerSubtitleSyncPolicy.adjusted(10_000, by: .max) == 10_000)
        #expect(PlayerSubtitleSyncPolicy.adjusted(-10_000, by: .min) == -10_000)
    }
}

@Suite("Subtitle timing persistence and lifecycle protections", .serialized)
struct PlayerSubtitleTimingPersistenceTests {
    private actor NoSecrets: SecretStore {
        func getSecret(for key: String) async throws -> String? { nil }
        func setSecret(_ secret: String, for key: String) async throws { Issue.record("Timing never writes credentials") }
        func deleteSecret(for key: String) async throws {}
        func deleteAllSecrets() async throws {}
    }

    @Test func titleCorrectionsMergeAndSurviveImmediateStoreReopen() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: NoSecrets())
        #expect(try await settings.savePlayerSubtitleTiming(10_000, forTitleKey: "imdb:tt1"))
        #expect(try await settings.savePlayerSubtitleTiming(-10_000, forTitleKey: "imdb:tt2"))
        let reopened = SettingsManager(database: database, secretStore: NoSecrets())
        let saved = try await reopened.playerSubtitleTimings()
        #expect(saved.offsets["imdb:tt1"] == 10_000)
        #expect(saved.offsets["imdb:tt2"] == -10_000)
        #expect(saved.defaultMilliseconds == 0)
    }

    @Test func resetPersistsExplicitZeroAgainstAFreshNonzeroGlobalDefault() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: NoSecrets())
        try await settings.setString(key: SettingsKeys.subtitleOffsetMilliseconds, value: "1000")
        #expect(try await settings.savePlayerSubtitleTiming(0, forTitleKey: "imdb:tt1"))
        #expect(try await settings.playerSubtitleTimings().offsets["imdb:tt1"] == 0)
        #expect(try await settings.getString(key: SettingsKeys.subtitleOffsetMilliseconds) == "1000")
    }

    @Test func guestModeAndStaleResetGenerationCannotWriteTiming() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: NoSecrets())
        try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: true)
        #expect(try await !settings.savePlayerSubtitleTiming(5_000, forTitleKey: "imdb:tt1"))
        #expect(try await settings.playerSubtitleTimings().offsets.isEmpty)
        try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: false)
        let gate = DataMutationGate()
        let stale = SettingsManager(database: database, secretStore: NoSecrets(), mutationGate: gate, mutationGeneration: 0)
        await gate.beginReset(nextGeneration: 1)
        await gate.finishReset()
        await #expect(throws: DataMutationGateError.staleGeneration) { try await stale.savePlayerSubtitleTiming(5_000, forTitleKey: "imdb:tt1") }
        #expect(try await settings.playerSubtitleTimings().offsets.isEmpty)
    }

    @Test func malformedStoredMapIsNotSilentlyOverwrittenByANudge() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: NoSecrets())
        try await settings.setString(key: PlayerSubtitleSyncPolicy.perTitleStorageKey, value: "broken but preserved")
        await #expect(throws: PlayerSubtitleTimingStorageError.invalidStoredOffsets) {
            try await settings.savePlayerSubtitleTiming(100, forTitleKey: "imdb:tt1")
        }
        #expect(try await settings.getString(key: PlayerSubtitleSyncPolicy.perTitleStorageKey) == "broken but preserved")
    }
}
