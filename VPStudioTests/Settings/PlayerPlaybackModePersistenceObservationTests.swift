import Foundation
import Testing
@testable import VPStudio

@Suite("Playback engine persistence notifications", .timeLimit(.minutes(1)))
@MainActor
struct PlayerPlaybackModePersistenceObservationTests {
    @Test func sourcePickerReloadsForEitherRouteSettingButExternalDoesNotRestartThePlayer() async throws {
        let database = try DatabaseManager(inMemoryNamed: "source-route-events-\(UUID())")
        try await database.migrate()
        let manager = SettingsManager(database: database, secretStore: SecretStoreStub())
        let engine = Changes(), picker = Changes()
        let engineToken = observe(manager, changes: engine)
        let pickerToken = observe(manager, name: .sourcePickerRouteDidChange, changes: picker)
        defer {
            NotificationCenter.default.removeObserver(engineToken)
            NotificationCenter.default.removeObserver(pickerToken)
        }
        try await manager.setString(key: SettingsKeys.playerPlaybackMode, value: "ksPlayerDirect")
        #expect(engine.count == 1 && picker.count == 1)
        try await manager.setString(key: SettingsKeys.externalPlayerApp, value: "vlc")
        #expect(engine.count == 1 && picker.count == 2)
        try await manager.setString(key: SettingsKeys.autoPlayNext, value: "false")
        #expect(engine.count == 1 && picker.count == 2)
    }

    @Test func notifiesForSuccessfulWritesIncludingSameChoiceAndRemoval() async throws {
        let database = try DatabaseManager(inMemoryNamed: "playback-mode-events-\(UUID())")
        try await database.migrate()
        let manager = SettingsManager(database: database, secretStore: SecretStoreStub())
        let other = SettingsManager(database: database, secretStore: SecretStoreStub())
        let changes = Changes()
        let token = observe(manager, changes: changes)
        defer { NotificationCenter.default.removeObserver(token) }

        try await manager.setString(key: SettingsKeys.playerPlaybackMode, value: "apple")
        #expect(changes.count == 1)
        #expect(try await manager.getString(key: SettingsKeys.playerPlaybackMode) == "apple")
        try await manager.setString(key: SettingsKeys.playerPlaybackMode, value: "apple")
        #expect(changes.count == 2)
        try await manager.setString(key: SettingsKeys.autoPlayNext, value: "false")
        #expect(changes.count == 2)
        try await other.setString(key: SettingsKeys.playerPlaybackMode, value: "ksPlayerDirect")
        #expect(changes.count == 2)
        try await manager.setString(key: SettingsKeys.playerPlaybackMode, value: nil)
        #expect(changes.count == 3)
        #expect(try await manager.getString(key: SettingsKeys.playerPlaybackMode) == nil)
    }

    @Test func rejectedStaleManagerWriteDoesNotAnnounceAnEngineChange() async throws {
        let database = try DatabaseManager(inMemoryNamed: "playback-mode-reset-events-\(UUID())")
        try await database.migrate()
        let gate = DataMutationGate()
        let manager = SettingsManager(database: database, secretStore: SecretStoreStub(),
                                      mutationGate: gate, mutationGeneration: 0)
        try await manager.setString(key: SettingsKeys.playerPlaybackMode, value: "apple")
        let changes = Changes()
        let token = observe(manager, changes: changes)
        defer { NotificationCenter.default.removeObserver(token) }
        await gate.beginReset(nextGeneration: 1)
        await #expect(throws: (any Error).self) {
            try await manager.setString(key: SettingsKeys.playerPlaybackMode, value: "ksPlayerDirect")
        }
        #expect(changes.count == 0)
        #expect(try await manager.getString(key: SettingsKeys.playerPlaybackMode) == "apple")
    }

    private func observe(_ manager: SettingsManager, name: Notification.Name = .playerPlaybackModeDidChange,
                         changes: Changes) -> NSObjectProtocol {
        NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { notification in
            guard (notification.object as? SettingsManager) === manager else { return }
            MainActor.assumeIsolated { changes.count += 1 }
        }
    }

    @MainActor private final class Changes { var count = 0 }

    private actor SecretStoreStub: SecretStore {
        func setSecret(_ secret: String, for key: String) async throws {}
        func getSecret(for key: String) async throws -> String? { nil }
        func deleteSecret(for key: String) async throws {}
        func deleteAllSecrets() async throws {}
    }
}
