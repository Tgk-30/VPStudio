import CoreGraphics
import Foundation
import GRDB
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import VPStudio

@Suite("Environment Settings catalog recovery")
@MainActor
struct EnvironmentSettingsCatalogTests {
    @Test func onlyASuccessfulEmptyReadShowsNoImports() async {
        let model = EnvironmentSettingsCatalog()
        #expect(model.status == .checking)
        #expect(!model.hasConfirmedNoImports && !model.acceptsSelectionAndDeletion)
        await model.refresh(read: { throw CocoaError(.fileReadNoPermission) }, ownsLoad: { true },
                            reconcile: { _ in Issue.record("Failed catalog reconciliation") })
        #expect(model.status == .unavailable && !model.isRefreshing)
        #expect(!model.hasConfirmedNoImports && !model.acceptsSelectionAndDeletion)
        await model.refresh(read: { [] }, ownsLoad: { true }, reconcile: { #expect($0.isEmpty) })
        #expect(model.status == .confirmed && !model.isRefreshing)
        #expect(model.hasConfirmedNoImports && model.acceptsSelectionAndDeletion)
    }

    @Test func realCatalogFailureKeepsTheSavedPanoramaUntilARetrySucceeds() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("settings-catalog-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("catalog.sqlite").path
        let database = try DatabaseManager(path: path)
        try await database.migrate()
        let manager = EnvironmentCatalogManager(database: database,
            environmentsDirectory: root.appendingPathComponent("Rooms", isDirectory: true))
        let image = root.appendingPathComponent("Long Evening Panorama.png")
        try writePanorama(to: image)
        let imported = try await manager.importEnvironment(from: image)
        #expect(try await manager.activateAsset(id: imported.id))
        let persisted = try #require(try await manager.activeAsset())
        let managedFile = URL(fileURLWithPath: persisted.assetPath)
        let expectedBytes = try Data(contentsOf: managedFile)
        let model = EnvironmentSettingsCatalog()
        var reconciled: [[EnvironmentAsset]] = []
        func read() async { await model.refresh(read: { try await manager.fetchAssets() },
            ownsLoad: { true }, reconcile: { reconciled.append($0) }) }

        await read()
        #expect(model.status == .confirmed && model.assets == [persisted])
        let editor = try DatabaseQueue(path: path)
        try await editor.write { try $0.execute(sql: "ALTER TABLE environment_assets RENAME TO temporarily_unavailable_rooms") }
        await read()
        #expect(model.status == .unavailable && model.assets == [persisted])
        #expect(!model.hasConfirmedNoImports && !model.acceptsSelectionAndDeletion)
        #expect(reconciled == [[persisted]])
        #expect(try Data(contentsOf: managedFile) == expectedBytes)

        try await editor.write { try $0.execute(sql: "ALTER TABLE temporarily_unavailable_rooms RENAME TO environment_assets") }
        await read()
        #expect(model.status == .confirmed && model.assets == [persisted] && model.acceptsSelectionAndDeletion)
        #expect(reconciled == [[persisted], [persisted]])
        #expect(try await manager.activeAsset() == persisted)
        #expect(try Data(contentsOf: managedFile) == expectedBytes)
        print("QA_ENVIRONMENT_CATALOG retained=\(model.assets.count) bytes=\(expectedBytes.count) reconciliations=\(reconciled.count)")
    }

    @Test func aCommittedImportRemainsVisibleWithoutConfirmingAStaleLibrary() async {
        let model = EnvironmentSettingsCatalog()
        let imported = testAsset(id: "completed-import")
        model.recordCommittedImport(imported)
        model.recordCommittedImport(imported)
        #expect(model.assets == [imported] && model.status == .checking)
        #expect(!model.hasConfirmedNoImports && !model.acceptsSelectionAndDeletion)

        await model.refresh(read: { throw CocoaError(.fileReadNoPermission) }, ownsLoad: { true },
                            reconcile: { _ in Issue.record("Failed read must not reconcile") })
        #expect(model.status == .unavailable && model.assets == [imported])
        #expect(!model.acceptsSelectionAndDeletion)

        await model.refresh(read: { [imported] }, ownsLoad: { true }, reconcile: { #expect($0 == [imported]) })
        #expect(model.status == .confirmed && model.assets == [imported] && model.acceptsSelectionAndDeletion)
    }

    @Test(arguments: [false, true])
    func retiredReadCannotReplaceANewerResultOrUndoReset(reset: Bool) async throws {
        let model = EnvironmentSettingsCatalog()
        let gate = HeldSettingsCatalogRead()
        let old = testAsset(id: "retired")
        let new = testAsset(id: "current")
        let waiting = Task { @MainActor in
            await model.refresh(read: { await gate.wait(); return [old] }, ownsLoad: { true },
                                reconcile: { _ in Issue.record("A retired environment list reconciled") })
        }
        let deadline = ContinuousClock.now + .seconds(2)
        while !(await gate.entered) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await gate.entered)
        #expect(model.isRefreshing && model.status == .checking)
        if reset {
            model.reset()
        } else {
            await model.refresh(read: { [new] }, ownsLoad: { true }, reconcile: { #expect($0 == [new]) })
        }
        await gate.release()
        await waiting.value
        #expect(model.assets == (reset ? [] : [new]))
        #expect(model.status == (reset ? .checking : .confirmed))
        #expect(!model.isRefreshing)
    }

    @Test func failedRoomDeletionRollsBackCatalogAndSavedPlaybackChoice() async throws {
        try await withImportedRooms { database, manager, editor, selected, other in
            let selectedFile = URL(fileURLWithPath: selected.assetPath)
            let original = try Data(contentsOf: selectedFile)
            try await editor.write { db in
                // Fail the final preference deletion and disallow compensating
                // row inserts. A real transaction never needs to reinsert.
                try db.execute(sql: """
                    CREATE TRIGGER reject_preference_delete BEFORE DELETE ON app_settings
                    WHEN OLD.key = '\(SettingsKeys.preferredEnvironment)'
                    BEGIN SELECT RAISE(ABORT, 'fixture preference write failure'); END;
                    CREATE TRIGGER reject_room_reinsert BEFORE INSERT ON environment_assets
                    BEGIN SELECT RAISE(ABORT, 'fixture row cannot be reinserted'); END;
                    """)
            }
            await #expect(throws: DatabaseError.self) { try await manager.deleteAsset(id: selected.id) }
            #expect(try await database.fetchActiveEnvironmentAsset()?.id == selected.id)
            #expect(try await database.getSetting(key: SettingsKeys.preferredEnvironment) == selected.id)
            #expect(try await database.getSetting(key: SettingsKeys.activeEnvironmentSelectionCleared) == nil)
            #expect(try Data(contentsOf: selectedFile) == original)
            #expect(try await database.fetchEnvironmentAssets().map(\.id).sorted() == [selected.id, other.id].sorted())

            try await editor.write { db in
                try db.execute(sql: "DROP TRIGGER reject_preference_delete; DROP TRIGGER reject_room_reinsert;")
            }
            try await manager.deleteAsset(id: selected.id)
            #expect(try await database.fetchEnvironmentAssets().map(\.id) == [other.id])
            #expect(try await database.getSetting(key: SettingsKeys.preferredEnvironment) == nil)
            #expect(try await database.getSetting(key: SettingsKeys.activeEnvironmentSelectionCleared) == "1")
            #expect(!FileManager.default.fileExists(atPath: selected.assetPath))
            #expect(FileManager.default.fileExists(atPath: other.assetPath))
        }
    }

    @Test func deletingAnOldActiveRowKeepsTheDifferentSavedRoom() async throws {
        try await withImportedRooms { database, manager, _, old, saved in
            // Historical split state: the persisted preference was updated,
            // but an old row still carries the active flag.
            try await database.setSetting(key: SettingsKeys.preferredEnvironment, value: saved.id)
            try await manager.deleteAsset(id: old.id)
            #expect(try await database.fetchEnvironmentAssets().map(\.id) == [saved.id])
            #expect(try await database.fetchActiveEnvironmentAsset()?.id == saved.id)
            #expect(try await database.getSetting(key: SettingsKeys.preferredEnvironment) == saved.id)
            #expect(try await database.getSetting(key: SettingsKeys.activeEnvironmentSelectionCleared) == nil)
            #expect(FileManager.default.fileExists(atPath: saved.assetPath))
        }
    }

    @Test func sharedRemovalDoesNotClearSelectionBeforeAConfirmedCommit() async throws {
        try await withImportedRooms { database, manager, editor, selected, other in
            let app = AppState(database: database, environmentCatalogManager: manager)
            app.reconcileEnvironmentSelection(withLoadedAssets: try await manager.fetchAssets())
            #expect(app.selectedEnvironmentAsset?.id == selected.id)
            try await app.removeImportedEnvironment(id: other.id)
            #expect(app.selectedEnvironmentAsset?.id == selected.id)
            #expect(try await database.fetchActiveEnvironmentAsset()?.id == selected.id)

            try await editor.write { db in
                try db.execute(sql: """
                    CREATE TRIGGER reject_room_delete BEFORE DELETE ON environment_assets
                    BEGIN SELECT RAISE(ABORT, 'fixture deletion failure'); END;
                    """)
            }
            await #expect(throws: DatabaseError.self) { try await app.removeImportedEnvironment(id: selected.id) }
            #expect(app.selectedEnvironmentAsset?.id == selected.id)
            #expect(try await database.getSetting(key: SettingsKeys.preferredEnvironment) == selected.id)
            #expect(FileManager.default.fileExists(atPath: selected.assetPath))
            try await editor.write { try $0.execute(sql: "DROP TRIGGER reject_room_delete") }

            let builtIn = EnvironmentAsset(id: "protected-bundled", name: "Bundled Room",
                sourceType: .bundled, assetPath: "bundle://fixture.usdz")
            try await database.saveEnvironmentAsset(builtIn)
            try await app.removeImportedEnvironment(id: builtIn.id)
            #expect(try await database.fetchEnvironmentAssets().contains { $0.id == builtIn.id })
            #expect(app.selectedEnvironmentAsset?.id == selected.id)

            try await app.removeImportedEnvironment(id: selected.id)
            #expect(app.selectedEnvironmentAsset == nil)
            #expect(try await database.getSetting(key: SettingsKeys.preferredEnvironment) == nil)
            #expect(!FileManager.default.fileExists(atPath: selected.assetPath))
        }
    }

    private func withImportedRooms(
        _ exercise: (DatabaseManager, EnvironmentCatalogManager, DatabaseQueue, EnvironmentAsset, EnvironmentAsset) async throws -> Void
    ) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("catalog-delete-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("catalog.sqlite").path
        let database = try DatabaseManager(path: path)
        try await database.migrate()
        let manager = EnvironmentCatalogManager(database: database,
            environmentsDirectory: root.appendingPathComponent("Rooms", isDirectory: true))
        let firstFile = root.appendingPathComponent("First Room.png")
        let secondFile = root.appendingPathComponent("Second Room.png")
        try writePanorama(to: firstFile)
        try writePanorama(to: secondFile)
        let first = try await manager.importEnvironment(from: firstFile)
        let second = try await manager.importEnvironment(from: secondFile)
        #expect(try await manager.activateAsset(id: first.id))
        try await exercise(database, manager, try DatabaseQueue(path: path), first, second)
    }

    private func testAsset(id: String) -> EnvironmentAsset {
        .init(id: id, name: id, sourceType: .imported, assetPath: "/unused/room.png")
    }

    private func writePanorama(to url: URL) throws {
        let context = try #require(CGContext(data: nil, width: 2048, height: 1024,
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 0.21, green: 0.37, blue: 0.56, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 2048, height: 1024))
        context.setFillColor(red: 0.81, green: 0.54, blue: 0.33, alpha: 1)
        context.fill(CGRect(x: 0, y: 512, width: 2048, height: 512))
        let image = try #require(context.makeImage())
        let writer = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(writer, image, nil)
        try #require(CGImageDestinationFinalize(writer))
    }
}

private actor HeldSettingsCatalogRead {
    private(set) var entered = false
    private var released = false
    private var waiter: CheckedContinuation<Void, Never>?

    func wait() async {
        entered = true
        guard !released else { return }
        await withCheckedContinuation { waiter = $0 }
    }

    func release() {
        released = true
        waiter?.resume()
        waiter = nil
    }
}
