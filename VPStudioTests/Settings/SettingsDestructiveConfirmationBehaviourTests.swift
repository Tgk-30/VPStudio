import SwiftUI
import Testing
@testable import VPStudio

/// Destructive settings actions ask first. Tapping Delete or Reset shows a
/// confirmation that names what will be lost, and nothing is removed until
/// that confirmation is accepted.
@MainActor
@Suite("Settings destructive actions confirm first", .serialized)
struct SettingsDestructiveConfirmationBehaviourTests {
    private func state() async throws -> (AppState, DatabaseManager) {
        let database = try DatabaseManager(inMemoryNamed: "destructive-\(UUID().uuidString)")
        try await database.migrate()
        return (AppState(database: database, secretStore: TestSecretStore()), database)
    }

    private func pause() async { try? await Task.sleep(for: .milliseconds(700)) }

    @Test func deletingADebridServiceAsksAndKeepsItUntilConfirmed() async throws {
        let (state, database) = try await state()
        try await database.saveDebridConfig(DebridConfig(id: "qa-debrid", serviceType: .realDebrid, apiTokenRef: ""))
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack { DebridSettingsView() }.environment(state), height: 2_400)
        defer { host.close() }
        await pause()
        #expect(host.activate("Delete"), "\(host.accessibleText())")
        await pause()
        let dialog = host.presentedText()
        #expect(dialog.contains { $0.contains("Delete Debrid Service?") }, "\(dialog)")
        #expect(dialog.contains { $0.contains("removes the provider and stored API key") }, "\(dialog)")
        #expect(try await database.fetchAllDebridConfigs().contains { $0.id == "qa-debrid" })
        #expect(host.activatePresented("Delete"), "\(dialog)")
        await pause()
        #expect(try await database.fetchAllDebridConfigs().contains { $0.id == "qa-debrid" } == false)
    }

    @Test func deletingAnIndexerAsksAndKeepsItUntilConfirmed() async throws {
        let (state, database) = try await state()
        try await database.saveIndexerConfig(IndexerConfig(id: "qa-indexer", name: "QA Indexer", indexerType: .torznab,
            baseURL: "https://indexer.example", apiKey: nil, isActive: true, priority: 0, apiKeyTransport: .header))
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack { IndexerSettingsView() }.environment(state), height: 2_400)
        defer { host.close() }
        await pause()
        #expect(host.perform("Delete Indexer", on: "More actions for QA Indexer"), "\(host.accessibleText())")
        await pause()
        let dialog = host.presentedText()
        #expect(dialog.contains { $0.contains("QA Indexer") && $0.contains("removes the indexer") }, "\(dialog)")
        #expect(try await database.fetchIndexerConfigs().contains { $0.id == "qa-indexer" })
        #expect(host.activatePresented("Delete"), "\(dialog)")
        await pause()
        #expect(try await database.fetchIndexerConfigs().contains { $0.id == "qa-indexer" } == false)
    }

    @Test func deletingAnImportedRoomAsksFirst() async throws {
        let (state, _) = try await state()
        let room = EnvironmentSettingsBehaviourTests.imported("qa-room", "QA Imported Room")
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            EnvironmentSettingsView(initialAssets: [room], disablesAutomaticTasks: true)
        }.environment(state), height: 3_200)
        defer { host.close() }
        await pause()
        #expect(host.perform("Delete", on: "More actions for QA Imported Room"), "\(host.accessibleText())")
        await pause()
        let dialog = host.presentedText()
        #expect(dialog.contains { $0.contains("QA Imported Room") && $0.contains("removes the imported environment") }, "\(dialog)")
    }

    @Test func resettingAIUsageAsksFirst() async throws {
        let (state, _) = try await state()
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            AISettingsView(disablesAutomaticTasks: true)
        }.environment(state), height: 3_000)
        defer { host.close() }
        await pause()
        #expect(host.activate("Reset Statistics"), "\(host.accessibleText())")
        await pause()
        let dialog = host.presentedText()
        #expect(dialog.contains { $0.contains("cost history for all AI providers") }, "\(dialog)")
    }

    @Test func easyNewsIsNotOfferedForSharedStreaming() {
        #expect(!DebridSettingsView.sharedStreamingServiceTypes.contains(.easyNews))
        #expect(!DebridSettingsView.sharedStreamingServiceTypes.isEmpty)
    }
}
