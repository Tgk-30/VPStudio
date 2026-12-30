import Foundation
import Testing
@testable import VPStudio

/// The start-up and indexer warnings AppState shows are the presentation
/// policy's redacted sentence, never the raw error: a provider error can carry
/// an API token, a signed host or a file path. (The source lint forbids
/// `localizedDescription` in AppState.swift; this checks what is actually stored.)
@MainActor
@Suite("AppState warnings are redacted", .serialized)
struct AppStateWarningRedactionTests {
    struct LeakyError: LocalizedError {
        static let token = "leaky-token-6c09d1f2"
        var errorDescription: String? {
            "Request to https://api.real-debrid.com/rest/1.0/torrents?auth_token=\(Self.token) failed"
        }
    }

    /// What the policy shows for the error, checked to actually differ from the raw text.
    private func redacted() throws -> String {
        let message = AppStateErrorPresentationPolicy.displayMessage(for: LeakyError())
        try #require(!message.isEmpty)
        try #require(!message.contains(LeakyError.token), "the policy itself no longer redacts: \(message)")
        try #require(message != LeakyError().localizedDescription)
        return message
    }

    @Test func aFailedEnvironmentBootstrapStoresTheRedactedMessage() async throws {
        let expected = try redacted()
        let database = try DatabaseManager(inMemoryNamed: "warning-redaction-env-\(UUID().uuidString)")
        let hooks = AppState.TestHooks(
            migrate: { try await database.migrate() },
            initializeDebrid: {},
            bootstrapEnvironments: { throw LeakyError() },
            fetchActiveEnvironment: { nil },
            fetchDebridConfigs: { [] },
            availableDebridServices: { [] },
            fetchMetadataApiKey: { nil },
            initializeIndexers: {}
        )
        let state = AppState(database: database, secretStore: TestSecretStore(), testHooks: hooks)
        await state.bootstrap()
        // Read into locals: a failed expectation through AppState dumps the whole graph.
        let warning = state.environmentBootstrapWarning, showingSetup = state.isShowingSetup
        #expect(warning == expected)
        #expect(warning?.contains(LeakyError.token) != true)
        #expect(!showingSetup, "an environment failure is not fatal")
    }

    @Test func aFailedIndexerReloadStoresTheRedactedMessage() async throws {
        let expected = try redacted()
        let database = try DatabaseManager(inMemoryNamed: "warning-redaction-indexers-\(UUID().uuidString)")
        try await database.migrate()
        let state = AppState(database: database, secretStore: TestSecretStore(),
                             testHooks: .init(initializeIndexers: { throw LeakyError() }))
        await state.reloadIndexers()
        let warning = state.indexerReloadWarning
        #expect(warning == expected)
        #expect(warning?.contains(LeakyError.token) != true)
    }
}
