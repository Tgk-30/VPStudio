import GRDB
import SwiftUI
import Testing
@testable import VPStudio

#if os(visionOS)
/// The Environments tab refreshes when the catalog changes. A refresh that
/// fails must keep the rooms already shown and say why, not quietly empty the
/// gallery as if nothing were installed.
@MainActor
@Suite("Environments tab keeps its rooms when a reload fails", .serialized)
struct EnvironmentsTabReloadFailureTests {
    @Test func aFailedReloadKeepsTheShownRoomsAndExplainsTheFailure() async throws {
        let database = try DatabaseManager(inMemoryNamed: "environments-reload-\(UUID().uuidString)")
        try await database.migrate()
        let room = EnvironmentAsset(id: "qa-reload-room", name: "Harbor Reload Room", sourceType: .imported,
                                    assetPath: "bundle://qa-reload-room.usdz", thumbnailPath: nil, licenseName: nil,
                                    sourceAttributionURL: nil, previewImagePath: nil, hdriYawOffset: nil,
                                    environmentTag: nil, isActive: false)
        try await database.saveEnvironmentAsset(room)
        let state = AppState(database: database, secretStore: TestSecretStore())
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack { EnvironmentsTabView() }.environment(state),
                                                      width: 1_000, height: 1_600)
        defer { host.close() }
        try await waitUntil { host.accessibleText().contains { $0.contains(room.name) } }
        #expect(!host.accessibleText().contains("Loading Environments"))

        // Every catalog read fails from here on.
        try await database.writeInTransaction { db in try db.execute(sql: "DROP TABLE environment_assets") }
        var expected = ""
        do { _ = try await state.environmentCatalogManager.fetchAssets() } catch {
            expected = EnvironmentErrorPresentationPolicy.displayMessage(for: error)
        }
        try #require(!expected.isEmpty, "the broken catalog still read successfully")
        NotificationCenter.default.post(name: .environmentsDidChange, object: nil)
        try await waitUntil { host.accessibleText().contains { $0.contains(expected) } }

        let text = host.accessibleText()
        #expect(text.contains { $0.contains(room.name) }, "the shown room disappeared: \(text)")
        #expect(!text.contains("Loading Environments"), "\(text)")
    }

    private func waitUntil(timeout: Duration = .seconds(5), _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            guard ContinuousClock.now < deadline else { Issue.record("timed out"); return }
            try await Task.sleep(for: .milliseconds(100))
        }
    }
}
#endif
