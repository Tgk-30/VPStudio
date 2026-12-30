import Foundation
import GRDB
import Testing
@testable import VPStudio

@Suite(.serialized) @MainActor
struct EnvironmentPlaybackPreferenceTests {
    @Test(arguments: [
        (nil, nil, EnvironmentPlaybackStart.smartRoom), ("TRUE", "false", .savedRoom),
        ("0", "true", .movieWindow), ("false", "0", .movieWindow)
    ] as [(String?, String?, EnvironmentPlaybackStart)])
    func loadingLegacyChoicesNeverWritesThem(autoOpen: String?, suggest: String?, start: EnvironmentPlaybackStart) async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        try await database.setSetting(key: SettingsKeys.autoOpenEnvironment, value: autoOpen)
        try await database.setSetting(key: SettingsKeys.autoSuggestEnvironmentByGenre, value: suggest)
        let settings = SettingsManager(database: database, secretStore: TestSecretStore())
        let preference = EnvironmentPlaybackPreference()

        await preference.refresh { try await settings.environmentPlaybackDefaults() }

        #expect(preference.confirmed?.start == start)
        #expect(preference.pending == nil && preference.failure == nil)
        #expect(try await database.getSetting(key: SettingsKeys.autoOpenEnvironment) == autoOpen)
        #expect(try await database.getSetting(key: SettingsKeys.autoSuggestEnvironmentByGenre) == suggest)
    }

    @Test func realWriteFailureRetainsSavedChoiceAndRetryReenablesSuggestions() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("defaults.sqlite").path
        let database = try DatabaseManager(path: path)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: TestSecretStore())
        try await database.setSetting(key: SettingsKeys.autoOpenEnvironment, value: "0")
        try await database.setSetting(key: SettingsKeys.autoSuggestEnvironmentByGenre, value: "0")
        try await database.setSetting(key: SettingsKeys.activeEnvironmentSelectionCleared, value: "1")
        let queue = try DatabaseQueue(path: path)
        try await queue.write { db in
            try db.execute(sql: """
                CREATE TRIGGER reject_suggestion BEFORE INSERT ON app_settings
                WHEN new.key = 'auto_suggest_environment_by_genre'
                BEGIN SELECT RAISE(ABORT, 'controlled write refusal'); END
                """)
        }
        let preference = EnvironmentPlaybackPreference()
        await preference.refresh { try await settings.environmentPlaybackDefaults() }
        let unsuccessful = try #require(preference.choose(.smartRoom) { try await settings.saveEnvironmentPlaybackStart($0) })
        #expect(await unsuccessful.value == false)
        #expect(preference.confirmed?.start == .movieWindow)
        #expect(preference.failure == .save(.smartRoom))
        #expect(preference.confirmed?.roomWasCleared == true)
        #expect(try await database.getSetting(key: SettingsKeys.autoOpenEnvironment) == "0")
        #expect(try await database.getSetting(key: SettingsKeys.autoSuggestEnvironmentByGenre) == "0")
        #expect(try await database.getSetting(key: SettingsKeys.activeEnvironmentSelectionCleared) == "1")

        try await queue.write { try $0.execute(sql: "DROP TRIGGER reject_suggestion") }
        let retry = try #require(preference.choose(.smartRoom) { try await settings.saveEnvironmentPlaybackStart($0) })
        #expect(await retry.value)
        #expect(preference.pending == nil && preference.failure == nil)
        let persisted = try await settings.environmentPlaybackDefaults()
        #expect(persisted == preference.confirmed)
        #expect(persisted.start == .smartRoom && !persisted.roomWasCleared)
        #expect(try await settings.getBool(key: SettingsKeys.autoOpenEnvironment))
        #expect(try await settings.getBool(key: SettingsKeys.autoSuggestEnvironmentByGenre))
        #expect(!(try await settings.getBool(key: SettingsKeys.activeEnvironmentSelectionCleared)))
    }

    @Test func pendingMovieWindowImmediatelyStopsAutomaticOpeningAndWritesAfterItsCallerReturns() async throws {
        let initial = EnvironmentPlaybackDefaults(autoOpen: "1", suggestByGenre: "1", cleared: nil)
        let preference = EnvironmentPlaybackPreference(confirmed: initial)
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: TestSecretStore())
        let gate = Gate()
        let oldRevision = try #require(await preference.automaticOpenRevision())
        let tap = Task {
            preference.choose(.movieWindow) {
                await gate.hold()
                return try await settings.saveEnvironmentPlaybackStart($0)
            }
        }
        let write = try #require(await tap.value)
        await gate.waitForEntry()
        tap.cancel()
        #expect(preference.pending == .movieWindow && preference.confirmed == initial)
        #expect(preference.revision != oldRevision)
        #expect(await preference.automaticOpenRevision() == nil)
        #expect(preference.choose(.savedRoom) { _ in initial } == nil)
        gate.release()
        #expect(await write.value)
        #expect(preference.confirmed?.start == .movieWindow)
        #expect(!(try await settings.getBool(key: SettingsKeys.autoOpenEnvironment, default: true)))
        #expect(try await database.getSetting(key: SettingsKeys.autoSuggestEnvironmentByGenre) == nil)
    }

    @Test func resetInvalidatesAWriteAndAPrecedingPlaybackDecision() async throws {
        let preference = EnvironmentPlaybackPreference(confirmed: .init(autoOpen: nil, suggestByGenre: nil, cleared: nil))
        let gate = Gate()
        let write = try #require(preference.choose(.savedRoom) { _ in
            await gate.hold()
            return .init(autoOpen: "1", suggestByGenre: "0", cleared: nil)
        })
        await gate.waitForEntry()
        let before = preference.revision
        preference.invalidate()
        gate.release()
        #expect(await write.value == false)
        #expect(preference.revision != before)
        #expect(preference.confirmed == nil && preference.failure == nil && preference.pending == nil)
    }

    @Test func retryingTheAlreadySelectedSmartChoiceRespectsTheExplicitMovieWindowOverride() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: TestSecretStore())
        try await database.setSetting(key: SettingsKeys.activeEnvironmentSelectionCleared, value: "1")
        let preference = EnvironmentPlaybackPreference()
        await preference.refresh { try await settings.environmentPlaybackDefaults() }
        #expect(preference.confirmed?.start == .smartRoom && preference.confirmed?.roomWasCleared == true)
        let write = try #require(preference.choose(.smartRoom) { try await settings.saveEnvironmentPlaybackStart($0) })
        #expect(await write.value)
        #expect(preference.confirmed?.roomWasCleared == false)
        #expect(preference.choose(.smartRoom) { try await settings.saveEnvironmentPlaybackStart($0) } == nil)
    }

    @MainActor private final class Gate {
        private var blocked: CheckedContinuation<Void, Never>?
        private var waiting: CheckedContinuation<Void, Never>?

        func hold() async {
            await withCheckedContinuation { continuation in
                blocked = continuation
                waiting?.resume()
                waiting = nil
            }
        }

        func waitForEntry() async {
            if blocked != nil { return }
            await withCheckedContinuation { waiting = $0 }
        }

        func release() {
            blocked?.resume()
            blocked = nil
        }
    }
}
