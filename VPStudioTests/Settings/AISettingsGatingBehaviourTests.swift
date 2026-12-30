import SwiftUI
import UIKit
import Testing
@testable import VPStudio

#if os(visionOS)
/// The Discover AI row can only be turned on once an AI provider is usable,
/// and a saved cloud key is never shown as text.
@MainActor
@Suite("AI settings gating", .serialized)
struct AISettingsGatingBehaviourTests {
    private func page(_ view: AISettingsView) async throws -> (SwiftUIViewDiagnosticHost.LiveHost, DatabaseManager) {
        let database = try DatabaseManager(inMemoryNamed: "ai-gating-\(UUID().uuidString)")
        try await database.migrate()
        let state = AppState(database: database, secretStore: TestSecretStore())
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack { view }.environment(state), height: 3_000)
        try? await Task.sleep(for: .milliseconds(700))
        return (host, database)
    }

    private func toggleValue(_ host: SwiftUIViewDiagnosticHost.LiveHost, _ label: String) -> String? {
        host.accessibleText().first { $0.hasPrefix(label + ":") }
    }

    @Test func withoutAProviderTheDiscoverRowStaysOff() async throws {
        let (host, database) = try await page(AISettingsView(disablesAutomaticTasks: true))
        defer { host.close() }
        let text = host.accessibleText()
        #expect(text.contains("Configure at least one AI provider before enabling Discover recommendations."), "\(text)")
        #expect(text.contains { $0.contains("row on the Discover page using your taste profile") }, "\(text)")
        let autoGenerate = SwiftUIViewDiagnosticHost.elements(host.rootView).first {
            ($0.accessibilityLabel ?? "").hasPrefix("Auto-generate recommendations")
        }
        let autoTraits = autoGenerate?.accessibilityTraits ?? []
        #expect(autoGenerate != nil && autoTraits.contains(.notEnabled), "auto-generate should be unavailable: \(text)")
        #expect(host.activate("Show AI Curated Row"), "\(text)")
        try? await Task.sleep(for: .milliseconds(500))
        #expect(toggleValue(host, "Show AI Curated Row") == "Show AI Curated Row: 0", "\(host.accessibleText())")
        // Reverting the switch may save "off"; it must never save "on".
        let stored = try await database.getSetting(key: SettingsKeys.discoverAIRecommendationsEnabled)
        #expect(stored == nil || stored == "false" || stored == "0", "stored \(String(describing: stored))")
    }

    @Test func withAUsableProviderTheDiscoverRowTurnsOnAndIsSaved() async throws {
        let (host, database) = try await page(AISettingsView(initialAnthropicKey: "sk-ant-gating-fixture",
            initialSelectedProvider: .anthropic, initialPreferredProvider: .anthropic, disablesAutomaticTasks: true))
        defer { host.close() }
        let text = host.accessibleText()
        #expect(!text.contains("Configure at least one AI provider before enabling Discover recommendations."), "\(text)")
        #expect(host.activate("Show AI Curated Row"), "\(text)")
        try? await Task.sleep(for: .milliseconds(600))
        #expect(toggleValue(host, "Show AI Curated Row") == "Show AI Curated Row: 1", "\(host.accessibleText())")
        let stored = try await database.getSetting(key: SettingsKeys.discoverAIRecommendationsEnabled)
        #expect(stored == "true" || stored == "1", "stored \(String(describing: stored))")
    }

    /// Every cloud provider's section: its saved key loads (Delete API Key is
    /// offered) but reads only as secure bullets, never as the key.
    @Test(arguments: AISettingsPolicy.cloudProviders)
    func theSelectedProvidersSavedKeyIsNeverReadable(provider: AIProviderKind) async throws {
        let key = "sk-\(provider.rawValue)-shown-check-5150"
        let view = switch provider {
        case .anthropic: AISettingsView(initialAnthropicKey: key, initialSelectedProvider: provider,
                                        initialPreferredProvider: provider, disablesAutomaticTasks: true)
        case .openAI: AISettingsView(initialOpenAIKey: key, initialSelectedProvider: provider,
                                     initialPreferredProvider: provider, disablesAutomaticTasks: true)
        case .gemini: AISettingsView(initialGeminiKey: key, initialSelectedProvider: provider,
                                     initialPreferredProvider: provider, disablesAutomaticTasks: true)
        case .openRouter: AISettingsView(initialOpenRouterKey: key, initialSelectedProvider: provider,
                                         initialPreferredProvider: provider, disablesAutomaticTasks: true)
        case .mistral: AISettingsView(initialMistralKey: key, initialSelectedProvider: provider,
                                      initialPreferredProvider: provider, disablesAutomaticTasks: true)
        case .minimax: AISettingsView(initialMiniMaxKey: key, initialSelectedProvider: provider,
                                      initialPreferredProvider: provider, disablesAutomaticTasks: true)
        case .ollama, .local: AISettingsView(disablesAutomaticTasks: true)
        }
        try #require(AISettingsPolicy.cloudProviders.contains(provider))
        let (host, _) = try await page(view)
        defer { host.close() }
        let text = host.accessibleText()
        #expect(text.contains { $0.hasPrefix("Delete API Key") }, "the saved key did not load: \(text)")
        #expect(!text.contains { $0.contains(key) }, "\(key) is readable in \(text)")
        // The filled field reads as bullets (with or without a field name in front).
        let bullets = text.filter { line in
            let value = line.split(separator: ":", maxSplits: 1).last.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            return !value.isEmpty && value.allSatisfy { $0 == "•" }
        }
        #expect(bullets.count == 1, "expected one secure key field: \(text)")
    }
}
#endif
