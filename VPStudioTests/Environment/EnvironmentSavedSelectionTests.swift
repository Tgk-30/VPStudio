import Foundation
import GRDB
import Testing
@testable import VPStudio

@Suite("Atomic saved environment selection")
struct EnvironmentSavedSelectionTests {
    @Test @MainActor func failedMovieWindowSaveKeepsThePreviousPreferenceInMemoryAndOnDisk() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let database = fixture.database
        try await database.migrate()
        try await database.saveEnvironmentAsset(fixture.assets[0])
        try await database.saveEnvironmentAsset(fixture.assets[1])
        #expect(try await database.saveEnvironmentSelection(assetID: fixture.assets[0].id))
        let app = AppState(database: database)
        let active = try #require(try await database.fetchActiveEnvironmentAsset())
        app.selectedEnvironmentAsset = active
        app.activeEnvironment = .hdriSkybox

        try fixture.rejectWritingSetting(SettingsKeys.activeEnvironmentSelectionCleared)
        #expect(!(await app.clearEnvironmentSelection()))
        #expect(app.selectedEnvironmentAsset?.id == active.id)
        #expect(app.activeEnvironment == .hdriSkybox)
        #expect(try await database.fetchActiveEnvironmentAsset()?.id == active.id)
        #expect(try await database.getSetting(key: SettingsKeys.preferredEnvironment) == active.id)
        #expect(try await database.getSetting(key: SettingsKeys.activeEnvironmentSelectionCleared) == nil)

        try fixture.allowSettingWrites()
        #expect(await app.clearEnvironmentSelection())
        #expect(app.selectedEnvironmentAsset == nil)
        #expect(app.activeEnvironment == nil)
        #expect(try await database.fetchActiveEnvironmentAsset() == nil)
        #expect(try await database.getSetting(key: SettingsKeys.preferredEnvironment) == nil)
        #expect(try await database.getSetting(key: SettingsKeys.activeEnvironmentSelectionCleared) == "1")
        #expect(Set(try await database.fetchEnvironmentAssets().map(\.id)) == Set(fixture.assets.map(\.id)))
    }

    @Test func failedActivationDoesNotPartiallyUndoAnExplicitMovieWindowChoice() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let database = fixture.database
        try await database.migrate()
        try await database.saveEnvironmentAsset(fixture.assets[0])
        #expect(try await database.saveEnvironmentSelection(assetID: nil))

        try fixture.rejectWritingSetting(SettingsKeys.preferredEnvironment)
        await #expect(throws: (any Error).self) {
            try await database.saveEnvironmentSelection(assetID: fixture.assets[0].id)
        }
        #expect(try await database.fetchActiveEnvironmentAsset() == nil)
        #expect(try await database.getSetting(key: SettingsKeys.activeEnvironmentSelectionCleared) == "1")
        #expect(try await database.getSetting(key: SettingsKeys.preferredEnvironment) == nil)

        try fixture.allowSettingWrites()
        #expect(try await database.saveEnvironmentSelection(assetID: fixture.assets[0].id))
        #expect(try await database.fetchActiveEnvironmentAsset()?.id == fixture.assets[0].id)
        #expect(try await database.getSetting(key: SettingsKeys.preferredEnvironment) == fixture.assets[0].id)
        #expect(try await database.getSetting(key: SettingsKeys.activeEnvironmentSelectionCleared) == nil)
    }

    @Test func missingAndRepeatedSelectionDoNotChangeUnrelatedRows() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let database = fixture.database
        try await database.migrate()
        for asset in fixture.assets { try await database.saveEnvironmentAsset(asset) }
        let selected = fixture.assets[1].id
        #expect(try await database.saveEnvironmentSelection(assetID: selected))
        #expect(!(try await database.saveEnvironmentSelection(assetID: "unknown-import")))
        #expect(try await database.saveEnvironmentSelection(assetID: selected))
        let rows = try await database.fetchEnvironmentAssets()
        #expect(rows.filter(\.isActive).map(\.id) == [selected])
        #expect(Set(rows.map(\.id)) == Set(fixture.assets.map(\.id)))
        #expect(try await database.getSetting(key: SettingsKeys.preferredEnvironment) == selected)
    }

    @Test func aRetiredPlayerRequestCannotReplaceTheSavedRoom() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let database = fixture.database
        try await database.migrate()
        let rooms = try fixture.assets.map { asset in
            let file = fixture.directory.appendingPathComponent(asset.assetPath)
            try Data([0]).write(to: file)
            return EnvironmentAsset(id: asset.id, name: asset.name, sourceType: .imported, assetPath: file.path)
        }
        for room in rooms { try await database.saveEnvironmentAsset(room) }
        try #require(try await database.saveEnvironmentSelection(assetID: rooms[0].id))
        let catalog = EnvironmentCatalogManager(database: database, environmentsDirectory: fixture.directory)
        try #require(await catalog.resolvedAssetURL(for: rooms[1]) != nil)

        #if VPSTUDIO_IMPORTED_ROOM_BASELINE
        let replaced = try await catalog.activateAsset(id: rooms[1].id)
        #else
        let replaced = try await catalog.activateAsset(id: rooms[1].id, canCommitSelection: { false })
        #endif
        try #require(!replaced)
        #expect(try await database.getSetting(key: SettingsKeys.preferredEnvironment) == rooms[0].id)
        #expect(try await database.fetchActiveEnvironmentAsset()?.id == rooms[0].id)

        #if !VPSTUDIO_IMPORTED_ROOM_BASELINE
        #expect(try await catalog.activateAsset(id: rooms[1].id, canCommitSelection: { true }))
        #expect(try await database.getSetting(key: SettingsKeys.preferredEnvironment) == rooms[1].id)
        #expect(try await database.fetchActiveEnvironmentAsset()?.id == rooms[1].id)
        #endif
    }

    private struct Fixture {
        let directory: URL
        let path: String
        let database: DatabaseManager
        let assets = [
            EnvironmentAsset(id: "forest", name: "Forest", sourceType: .imported, assetPath: "forest.hdr"),
            EnvironmentAsset(id: "desert", name: "Desert", sourceType: .imported, assetPath: "desert.hdr"),
        ]

        init() throws {
            directory = FileManager.default.temporaryDirectory.appendingPathComponent("EnvironmentSelection-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            path = directory.appendingPathComponent("vpstudio.sqlite").path
            database = try DatabaseManager(path: path)
        }

        func rejectWritingSetting(_ key: String) throws {
            let connection = try DatabaseQueue(path: path)
            try connection.write { db in
                let quotedKey = key.replacingOccurrences(of: "'", with: "''")
                try db.execute(sql: """
                    CREATE TRIGGER test_reject_selection_setting BEFORE INSERT ON app_settings
                    WHEN NEW.key = '\(quotedKey)'
                    BEGIN SELECT RAISE(ABORT, 'Fixture save refused'); END;
                    """)
            }
        }

        func allowSettingWrites() throws {
            let connection = try DatabaseQueue(path: path)
            try connection.write { db in
                try db.execute(sql: "DROP TRIGGER test_reject_selection_setting")
            }
        }

        func remove() { try? FileManager.default.removeItem(at: directory) }
    }
}
