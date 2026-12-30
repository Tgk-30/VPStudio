import Foundation
import Testing
@testable import VPStudio

@Suite("Local Core ML Release Quarantine")
struct LocalCoreMLReleasePolicyTests {
    private actor TestLocalProvider: AIProvider {
        let providerKind: AIProviderKind = .local
        let modelID = "retained/local-model"

        func complete(system: String, userMessage: String) async throws -> AIProviderResponse {
            throw AIError.noProviderConfigured
        }
    }

    @Test
    func retiredCatalogIsNotAdvertisedOrSelectable() {
        #expect(!LocalCoreMLReleasePolicy.isAvailable)
        #expect(AIModelCatalog.models(for: .local).isEmpty)
        #expect(AIModelCatalog.defaultModel(for: .local) == nil)
        #expect(!AISettingsPolicy.selectableProviders.contains(.local))
    }

    @Test
    func legacyIdentifiersRemainKnownForRetentionAndCleanup() {
        #expect(LocalCoreMLReleasePolicy.legacyModelIDs == [
            AIModelCatalog.localSmolLM2.id,
            AIModelCatalog.localPhi3Mini.id,
            AIModelCatalog.localOpenELM3B.id,
        ])
    }

    @Test
    func downloadedRowsCannotReenableProductionLocalProvider() {
        #expect(!LocalCoreMLReleasePolicy.permitsLocalProvider(hasUsableModel: false))
        #expect(!LocalCoreMLReleasePolicy.permitsLocalProvider(hasUsableModel: true))
        #expect(AIAssistantManager.availableDefaultProviders(
            configuredCloudProviders: [.openAI],
            hasOllamaEndpoint: false,
            hasUsableLocalProvider: true
        ) == [.openAI])
    }

    @Test
    func directLocalRegistrationCannotBypassReleaseQuarantine() async throws {
        let database = try DatabaseManager(inMemoryNamed: "local-provider-quarantine-\(UUID().uuidString)")
        try await database.migrate()
        let manager = AIAssistantManager(database: database)

        let accepted = await manager.registerProvider(kind: .local, provider: TestLocalProvider())

        #expect(!accepted)
        #expect(await manager.hasConfiguredProvider == false)
    }
}
