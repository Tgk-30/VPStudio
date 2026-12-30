import SwiftUI
import Testing
@testable import VPStudio

/// What the AI settings page shows, read the way VoiceOver reads it:
/// one provider at a time, provider-specific guidance, progress while that
/// provider's models load, and Delete API Key only when a key is saved.
@MainActor
@Suite("AI settings screen behaviour", .serialized)
struct AISettingsScreenBehaviourTests {
    private func shown(_ view: AISettingsView) -> [String] {
        SwiftUIViewDiagnosticHost.accessibleText(
            NavigationStack { view }.environment(AppState(secretStore: TestSecretStore(), testHooks: .init())), height: 2_400)
    }

    #if canImport(UIKit)
    @Test func missedUsageIsVisibleUntilTheNextSuccessfulWrite() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        let state = AppState(database: database, secretStore: TestSecretStore())
        let manager = state.aiAssistantManager
        let provider = StubAIProvider(providerKind: .gemini, result: .success(
            AIProviderResponse(provider: .gemini, content: "ok", model: "gemini-2.5-flash",
                               inputTokens: 10, outputTokens: 5)))
        await manager.registerProvider(kind: .gemini, provider: provider)
        // No usage table yet. The reply succeeds but the insert fails.
        _ = try await manager.ask(prompt: "hello", provider: .gemini)
        #expect(await manager.lastUsagePersistenceErrorMessage != nil)
        try await database.migrate()
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack { AISettingsView() }
            .environment(state), height: 3_000)
        defer { host.close() }
        func showsWarning() -> Bool {
            host.accessibleText().contains { $0.contains("Usage totals may be incomplete") }
        }
        let shown = await SwiftUIViewDiagnosticHost.waitUntil { showsWarning() }
        try #require(shown)
        // Hydrating the real settings screen replaces the registered providers.
        await manager.registerProvider(kind: .gemini, provider: provider)
        _ = try await manager.ask(prompt: "hello", provider: .gemini)
        let cleared = await SwiftUIViewDiagnosticHost.waitUntil { !showsWarning() }
        #expect(cleared)
    }
    #endif

    @Test func setupGuidanceAndTheSelectedProvidersOwnMessageAreShown() {
        let text = shown(AISettingsView(initialOpenRouterKey: "sk-or-test", initialSelectedProvider: .openRouter,
                                        initialPreferredProvider: .openRouter, disablesAutomaticTasks: true))
        #expect(text.contains { $0.contains(AISettingsPolicy.providerSetupInstruction) }, "\(text)")
        #expect(text.contains { $0.contains("OpenRouter models load only while OpenRouter is selected") }, "\(text)")
        #expect(!text.contains { $0.contains("Mistral models load only") }, "another provider's message leaked")
    }

    @Test func deleteIsOfferedOnlyForASavedKey() {
        let withKey = shown(AISettingsView(initialMistralKey: "mistral-key", initialSelectedProvider: .mistral,
                                           initialPreferredProvider: .mistral, disablesAutomaticTasks: true))
        #expect(withKey.contains { $0.hasPrefix("Delete API Key") }, "\(withKey)")
        let withoutKey = shown(AISettingsView(initialSelectedProvider: .mistral, initialPreferredProvider: .mistral,
                                              disablesAutomaticTasks: true))
        #expect(!withoutKey.contains { $0.hasPrefix("Delete API Key") }, "\(withoutKey)")
    }

    @Test func refreshProgressNamesTheSelectedProviderOnly() {
        let text = shown(AISettingsView(initialMiniMaxKey: "mm-key", initialSelectedProvider: .minimax,
                                        initialPreferredProvider: .minimax, initialIsFetchingModels: true,
                                        disablesAutomaticTasks: true))
        let refreshing = text.filter { $0.hasPrefix("Refreshing ") }
        #expect(refreshing.count == 1, "\(text)")
        #expect(refreshing.first?.contains("MiniMax") == true, "\(refreshing)")
    }
}
