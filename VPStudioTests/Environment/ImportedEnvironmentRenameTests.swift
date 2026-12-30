import Foundation
import Testing
@testable import VPStudio
#if os(visionOS)
import SwiftUI
import UIKit
#endif

@MainActor
@Suite("Rename imported environments")
struct ImportedEnvironmentRenameTests {
    @Test func renamePersistsWithoutChangingFilesOrTheSelectedRoom() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let assetURL = root.appending(path: "room.usdz")
        let previewURL = root.appending(path: "preview.jpg")
        let model = Data("room bytes".utf8), preview = Data("preview bytes".utf8)
        try model.write(to: assetURL)
        try preview.write(to: previewURL)
        let databaseURL = root.appending(path: "fixture.sqlite")
        let database = try DatabaseManager(path: databaseURL.path)
        try await database.migrate()
        let room = EnvironmentAsset(id: "imported-observatory", name: "Room 1", sourceType: .imported,
            assetPath: assetURL.path, licenseName: "Fixture attribution", previewImagePath: previewURL.path,
            hdriYawOffset: 15, environmentTag: "evening")
        let neighbor = EnvironmentAsset(id: "other", name: "Other Room", sourceType: .bundled, assetPath: "bundle://other")
        try await database.saveEnvironmentAsset(room)
        try await database.saveEnvironmentAsset(neighbor)
        #expect(try await database.saveEnvironmentSelection(assetID: room.id))
        let original = try #require(try await database.fetchActiveEnvironmentAsset())
        let other = try #require(try await database.fetchEnvironmentAssets().first { $0.id == neighbor.id })
        let app = AppState(database: database, secretStore: TestSecretStore())
        app.selectedEnvironmentAsset = original
        app.activeEnvironment = .customEnvironment

        try await app.renameImportedEnvironment(id: room.id, expectedName: room.name, name: "  The 夜 Observatory  ")

        let reopened = try DatabaseManager(path: databaseURL.path)
        var expected = original
        expected.name = "The 夜 Observatory"
        #expect(try await reopened.fetchEnvironmentAssets() == [expected, other])
        #expect(try await reopened.getSetting(key: SettingsKeys.preferredEnvironment) == room.id)
        #expect(app.selectedEnvironmentAsset == expected && app.activeEnvironment == .customEnvironment)
        #expect(try Data(contentsOf: assetURL) == model)
        #expect(try Data(contentsOf: previewURL) == preview)
    }

    @Test func staleOrInvalidEditsNeverOverwriteOrRecreateAnAsset() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let manager = EnvironmentCatalogManager(database: database)
        let imported = EnvironmentAsset(id: "room", name: "Room", sourceType: .imported, assetPath: "/fixture/room.usdz")
        let bundled = EnvironmentAsset(id: "built-in", name: "Cinema", sourceType: .bundled, assetPath: "bundle://cinema")
        try await database.saveEnvironmentAsset(imported)
        try await database.saveEnvironmentAsset(bundled)
        await #expect(throws: EnvironmentRenamePolicy.Failure.invalidName) {
            _ = try await manager.renameImportedAsset(id: imported.id, expectedName: imported.name, name: " ")
        }
        await #expect(throws: EnvironmentRenamePolicy.Failure.changedRoom) {
            _ = try await manager.renameImportedAsset(id: bundled.id, expectedName: bundled.name, name: "Changed")
        }
        let changed = try await manager.renameImportedAsset(id: imported.id, expectedName: imported.name, name: "New Name")
        #expect(changed.name == "New Name")
        await #expect(throws: EnvironmentRenamePolicy.Failure.changedRoom) {
            _ = try await manager.renameImportedAsset(id: imported.id, expectedName: imported.name, name: "Old Editor")
        }
        #expect(try await database.fetchEnvironmentAssets().first { $0.id == imported.id } == changed)
        #expect(try await database.deleteEnvironmentAsset(id: imported.id))
        await #expect(throws: EnvironmentRenamePolicy.Failure.changedRoom) {
            _ = try await manager.renameImportedAsset(id: imported.id, expectedName: changed.name, name: "Deleted Editor")
        }
        #expect(try await database.fetchEnvironmentAssets().map(\.id) == [bundled.id])
    }

    @Test func aRetiredCatalogCannotRenameInANewerGeneration() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let gate = DataMutationGate()
        let manager = EnvironmentCatalogManager(database: database, mutationGate: gate, mutationGeneration: 0)
        let room = EnvironmentAsset(id: "room", name: "Room", sourceType: .imported, assetPath: "/fixture/room.usdz")
        try await database.saveEnvironmentAsset(room)
        await gate.beginReset(nextGeneration: 1)
        await gate.finishReset()

        await #expect(throws: DataMutationGateError.staleGeneration) {
            _ = try await manager.renameImportedAsset(id: room.id, expectedName: room.name, name: "Old Request")
        }
        #expect(try await database.fetchEnvironmentAssets().map(\.name) == [room.name])
    }

    @Test func validatesDisplayNamesWithoutRedirectingOrTruncatingInput() {
        #expect(EnvironmentRenamePolicy.normalizedName("  Lake View 夜  ") == "Lake View 夜")
        for invalid in ["", "   ", "Rooms/Lake", "Room\\Lake", "file:room", "Line\nBreak",
                        String(repeating: "x", count: 81)] {
            #expect(EnvironmentRenamePolicy.normalizedName(invalid) == nil)
        }
        let valid = String(repeating: "é", count: 80)
        #expect(EnvironmentRenamePolicy.normalizedName(valid) == valid)
    }

    #if os(visionOS)
    @Test func nameEditorMessageFitsAtBothTextSizes() throws {
        guard let output = ProcessInfo.processInfo.environment["VPSTUDIO_ROOM_RENAME_RENDER"] else { return }
        let variants: [(String, DynamicTypeSize, CGFloat)] = [("standard", .large, 540), ("largest", .accessibility5, 375)]
        for (variant, size, width) in variants {
            let view = EnvironmentRenameForm(originalName: "The Observatory Above the Northern Lake",
                name: .constant("Lake View"), isSaving: false,
                failure: EnvironmentRenamePolicy.Failure.changedRoom.errorDescription)
                .padding(18)
                .frame(width: width)
                .background(VPColor.contentPlane)
                .environment(\.colorScheme, .dark)
                .environment(\.dynamicTypeSize, size)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let image = try #require(renderer.uiImage)
            #expect(image.cgImage?.width == Int(width * 2))
            try #require(image.pngData()).write(to: URL(fileURLWithPath: output).appending(path: "room-\(variant).png"))
        }
    }
    #endif
}
