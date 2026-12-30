import Foundation
import os
import Testing
@testable import VPStudio

/// "Never set" and "could not be read" are different answers. Only the first is Standard, or free to pick a provider.
@Suite("A saved choice that cannot be read", .serialized)
@MainActor
struct UnreadableChoiceTests {
    static let away = "ALTER TABLE app_settings RENAME TO fixture_unreadable_settings"

    static func database() async throws -> DatabaseManager {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        return database
    }

    @Test(arguments: [NetworkMode.offline, .fullLocal])
    func aFailedRefreshKeepsTheRestriction(mode: NetworkMode) async throws {
        let saved = NetworkModeState.shared.mode
        defer { NetworkModeState.shared.mode = saved }
        let database = try await Self.database()
        let state = IsolatedAppState.make(database: database)
        try await state.settingsManager.setString(key: SettingsKeys.networkMode, value: mode.rawValue)
        await state.refreshNetworkMode()
        try #require(NetworkModeState.shared.mode == mode)

        try await database.writeInTransaction { try $0.execute(sql: Self.away) }
        await state.refreshNetworkMode()
        #expect(NetworkModeState.shared.mode == mode)
        // The gate every session asks at the moment of sending.
        let request = URLRequest(url: try #require(URL(string: "https://203.0.113.9/never")))
        #expect(AINetworkGate.canInit(with: request) && SyncNetworkGate.canInit(with: request))
    }

    @Test func aStoredModeNobodyKnowsIsNotStandard() async throws {
        let saved = NetworkModeState.shared.mode
        defer { NetworkModeState.shared.mode = saved }
        NetworkModeState.shared.mode = .offline
        let state = IsolatedAppState.make(database: try await Self.database())
        try await state.settingsManager.setString(key: SettingsKeys.networkMode, value: "strictest")
        await state.refreshNetworkMode()
        #expect(NetworkModeState.shared.mode == .offline)
    }

    /// Counts what would have left the device.
    private final class Cloud: AIProvider, @unchecked Sendable {
        let providerKind = AIProviderKind.openAI
        let sent = OSAllocatedUnfairLock(initialState: 0)

        func complete(system: String, userMessage: String) async throws -> AIProviderResponse {
            sent.withLock { $0 += 1 }
            return .init(provider: .openAI, content: "[]", model: "stub", inputTokens: 1, outputTokens: 1)
        }
    }

    @Test func aRequestWithoutAReadableProviderChoiceIsNotSent() async throws {
        let database = try await Self.database()
        let manager = AIAssistantManager(database: database)
        let cloud = Cloud()
        await manager.registerProvider(kind: .openAI, provider: cloud)
        // Never chosen: the one provider that is set up answers, as before.
        _ = try await manager.ask(prompt: "never chosen")
        try #require(cloud.sent.withLock { $0 } == 1)

        try await database.setSetting(key: SettingsKeys.defaultAIProvider, value: AIProviderKind.ollama.rawValue)
        try await database.writeInTransaction { try $0.execute(sql: Self.away) }
        await #expect(throws: AIError.self) { _ = try await manager.ask(prompt: "private") }
        // The road Search's Assistant takes: no provider is named.
        await #expect(throws: AIError.self) { _ = try await manager.getRecommendations(forNaturalLanguageQuery: "private") }
        #expect(cloud.sent.withLock { $0 } == 1)
    }

    /// Closing the sheet while it reads is not a question for the viewer.
    @Test func aClosedRequestIsCancelledNotAsked() async throws {
        let database = try await Self.database()
        let manager = AIAssistantManager(database: database)
        await manager.registerProvider(kind: .openAI, provider: Cloud())
        try await database.writeInTransaction { try $0.execute(sql: Self.away) }
        let request = Task { _ = try await manager.ask(prompt: "private") }
        request.cancel()
        await #expect(throws: CancellationError.self) { try await request.value }
    }

    @Test func fullLocalSaysThatStreamsAndCloudAccountsStayOn() throws {
        #expect(throws: Never.self) { try CloudTransport(mode: { .fullLocal }).checkMode() }
        for allowed in ["streaming", "Google Drive", "Dropbox", "OneDrive"] {
            #expect(NetworkMode.fullLocal.detail.contains(allowed), "\(allowed)")
        }
    }
}
