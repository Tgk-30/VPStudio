import GRDB
import SwiftUI
import Testing
@testable import VPStudio

/// When a settings save fails, the page says so. A setting must never look
/// saved while the write silently failed.
@MainActor
@Suite("Settings save failures are shown", .serialized)
struct SettingsSaveFailureSurfaceTests {
    private func brokenAfterLoad<Content: View>(table: String = "app_settings",
                                                seed: (DatabaseManager) async throws -> Void = { _ in },
                                                _ page: (AppState) -> Content) async throws
        -> (SwiftUIViewDiagnosticHost.LiveHost, DatabaseManager, [String]) {
        let database = try DatabaseManager(inMemoryNamed: "settings-failure-\(UUID().uuidString)")
        try await database.migrate()
        try await seed(database)
        let state = AppState(database: database, secretStore: TestSecretStore())
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack { page(state) }.environment(state), height: 2_400)
        try? await Task.sleep(for: .milliseconds(800))
        let before = host.accessibleText()
        // Every write to this table from here on fails.
        try await database.writeInTransaction { db in try db.execute(sql: "DROP TABLE \(table)") }
        return (host, database, before)
    }

    private func expectFailureShown(_ host: SwiftUIViewDiagnosticHost.LiveHost, before: [String], control: String) async {
        #expect(host.activate(control), "\(control) not found in \(before)")
        try? await Task.sleep(for: .milliseconds(800))
        let appeared = host.accessibleText().filter { !before.contains($0) }
        #expect(appeared.contains(AppError.savedDataMessage), "no error shown after a failed save: \(appeared)")
        #expect(!appeared.contains { $0.contains("SQLite") || $0.contains("INSERT") || $0.contains("UPDATE") },
                "raw database text shown: \(appeared)")
    }

    @Test func indexersPageShowsAFailedSave() async throws {
        let indexer = IndexerConfig(id: "qa-indexer", name: "QA Indexer", indexerType: .torznab,
                                    baseURL: "https://indexer.example", apiKey: nil, isActive: true, priority: 0,
                                    apiKeyTransport: .header)
        let (host, _, before) = try await brokenAfterLoad(table: "indexer_configs", seed: {
            try await $0.saveIndexerConfig(indexer)
        }) { _ in IndexerSettingsView() }
        defer { host.close() }
        await expectFailureShown(host, before: before, control: "QA Indexer enabled")
    }

    @Test func debridPageShowsAFailedSave() async throws {
        let config = DebridConfig(id: "qa-debrid", serviceType: .realDebrid, apiTokenRef: "")
        let (host, _, before) = try await brokenAfterLoad(table: "debrid_configs", seed: {
            try await $0.saveDebridConfig(config)
        }) { _ in DebridSettingsView() }
        defer { host.close() }
        await expectFailureShown(host, before: before, control: "\(DebridServiceType.realDebrid.displayName) active")
    }

    @Test func subtitlesPageShowsAFailedSave() async throws {
        let (host, _, before) = try await brokenAfterLoad { _ in SubtitleSettingsView() }
        defer { host.close() }
        await expectFailureShown(host, before: before, control: "Auto-Search Subtitles")
    }
}

@Suite("Database errors read as plain language")
struct DatabaseErrorPresentationTests {
    @Test func databaseFailuresNeverShowSQL() {
        let error = AppError(DatabaseError(resultCode: .SQLITE_ERROR, message: "no such table: app_settings",
                                           sql: "INSERT OR REPLACE INTO app_settings (key, value) VALUES (?, ?)"))
        #expect(error.errorDescription == AppError.savedDataMessage)
        #expect(error.recoverySuggestion?.contains("reopen VPStudio") == true)
    }

    @Test func fullStorageIsNamed() {
        let error = AppError(DatabaseError(resultCode: .SQLITE_FULL))
        #expect(error.errorDescription == AppError.storageFullMessage)
        #expect(error.recoverySuggestion?.contains("Storage") == true)
    }
}

/// Removing a debrid service must not quietly leave its token behind: if the
/// keychain refuses to delete it, the removal fails visibly and is rolled back.
@Suite("Debrid removal with a failing keychain", .serialized)
struct DebridRemovalSecretFailureTests {
    actor RefusingSecretStore: SecretStore {
        struct Refused: Error {}
        var values: [String: String] = [:]
        func setSecret(_ value: String, for key: String) async throws { values[key] = value }
        func getSecret(for key: String) async throws -> String? { values[key] }
        func deleteSecret(for key: String) async throws { throw Refused() }
        func deleteAllSecrets() async throws { throw Refused() }
    }

    @Test func aRefusedTokenDeletionFailsTheRemovalAndKeepsTheService() async throws {
        let database = try DatabaseManager(inMemoryNamed: "debrid-refused-delete-\(UUID().uuidString)")
        try await database.migrate()
        let store = RefusingSecretStore()
        let config = DebridConfig(id: "refused", serviceType: .realDebrid, apiTokenRef: "")
        try await store.setSecret("token-value", for: config.secretKey)
        try await database.saveDebridConfig(config)
        let manager = DebridManager(database: database, secretStore: store)

        await #expect(throws: RefusingSecretStore.Refused.self) { try await manager.deleteConfiguration(id: config.id) }
        // Rolled back: the service is still listed and its token still resolves.
        #expect(try await database.fetchAllDebridConfigs().contains { $0.id == config.id })
        #expect(try await store.getSecret(for: config.secretKey) == "token-value")
    }
}

/// Metadata keys: a successful save says so; a failed save shows an error
/// and never the "saved" notice.
@MainActor
@Suite("Metadata settings save feedback", .serialized)
struct MetadataSettingsSaveFeedbackTests {
    private func page(breakWrites: Bool) async throws -> (SwiftUIViewDiagnosticHost.LiveHost, [String]) {
        let database = try DatabaseManager(inMemoryNamed: "metadata-save-\(UUID().uuidString)")
        try await database.migrate()
        let state = AppState(database: database, secretStore: TestSecretStore())
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            MetadataSettingsView(initialOMDbApiKey: "omdb-qa-key", initialBaselineOMDbApiKey: "", disablesAutomaticTasks: true)
        }.environment(state), height: 2_400)
        try? await Task.sleep(for: .milliseconds(500))
        if breakWrites {
            try await database.writeInTransaction { db in try db.execute(sql: "DROP TABLE app_settings") }
        }
        return (host, host.accessibleText())
    }

    @Test func aSuccessfulSaveShowsTheSavedNotice() async throws {
        let (host, before) = try await page(breakWrites: false)
        defer { host.close() }
        #expect(host.activate("Save changes"), "\(before)")
        try? await Task.sleep(for: .milliseconds(600))
        let appeared = host.accessibleText().filter { !before.contains($0) }
        #expect(appeared.contains { $0.contains(MetadataSettingsPolicy.savedMessage) }, "\(appeared)")
    }

    @Test func aFailedSaveShowsAnErrorAndNotTheSavedNotice() async throws {
        let (host, before) = try await page(breakWrites: true)
        defer { host.close() }
        #expect(host.activate("Save changes"), "\(before)")
        try? await Task.sleep(for: .milliseconds(600))
        let appeared = host.accessibleText().filter { !before.contains($0) }
        #expect(appeared.contains(AppError.savedDataMessage), "\(appeared)")
        #expect(!appeared.contains { $0.contains(MetadataSettingsPolicy.savedMessage) }, "\(appeared)")
    }
}
