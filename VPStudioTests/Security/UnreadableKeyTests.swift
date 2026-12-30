import Foundation
import os
import Security
import Testing
@testable import VPStudio

/// Nobody chose a provider, so the first one with a saved key answers. A saved key that cannot be had keeps its
/// place: the app asks, and the question does not go to the next provider. The whole road is the app's own, from the
/// keychain call to the request.
@Suite("An AI key that cannot be read", .serialized)
@MainActor
struct UnreadableKeyTests {
    /// `errSecNotAvailable` and `errSecMissingEntitlement` once switched the app to an empty store in memory, which
    /// answered "no such key". They have to arrive here as "could not be read", like a locked keychain.
    nonisolated private static let refusals: [OSStatus] = [errSecInteractionNotAllowed, errSecNotAvailable, errSecMissingEntitlement]

    private static let anthropic = "api.anthropic.com", openAI = "api.openai.com"

    /// Both keys saved, no provider chosen.
    private func app(_ sandbox: ResetSandbox, _ keychain: KeychainWithARefusedItem,
                     saved: [String] = [SettingsKeys.anthropicApiKey, SettingsKeys.openAIApiKey]) async throws -> AppState {
        let state = IsolatedAppState.make(database: try await UnreadableChoiceTests.database(), secretStore: keychain.store,
            testHooks: .init(migrate: {}, initializeDebrid: {}, bootstrapEnvironments: {}, fetchActiveEnvironment: { nil },
            fetchDebridConfigs: { [] }, availableDebridServices: { [] }, fetchMetadataApiKey: { nil }))
        state.resetDependencies = sandbox.dependencies
        for key in saved { try await state.settingsManager.setString(key: key, value: "fixture-not-a-key") }
        return state
    }

    /// Sends one question on the road Search's Assistant takes. The test process refuses every request and
    /// writes down which host it was for.
    private func send(_ state: AppState, to provider: AIProviderKind? = nil) async -> (asked: Bool, hosts: Set<String>) {
        let mode = NetworkModeState.shared.mode
        NetworkModeState.shared.mode = .standard
        defer { NetworkModeState.shared.mode = mode }
        let before = TestNetworkGuard.refusedHosts.count
        var asked = false
        do { _ = try await state.aiAssistantManager.ask(prompt: "private", provider: provider) }
        catch let error as AIError { asked = String(describing: error) == "providerChoiceUnreadable" }
        catch {}
        return (asked, Set(TestNetworkGuard.refusedHosts.dropFirst(before)).intersection([Self.anthropic, Self.openAI]))
    }

    @Test(.timeLimit(.minutes(1)), arguments: refusals)
    func aLaunchThatCannotReadTheFirstKeyAsks(status: OSStatus) async throws {
        let sandbox = try ResetSandbox()
        defer { sandbox.close() }
        let keychain = KeychainWithARefusedItem()
        let state = try await app(sandbox, keychain)
        keychain.refuse(SettingsKeys.anthropicApiKey, status)
        await state.bootstrap()
        let sent = await send(state)
        #expect(sent.asked && sent.hosts.isEmpty, "\(sent)")
    }

    @Test(.timeLimit(.minutes(1)), arguments: refusals)
    func aRefreshThatLosesTheFirstKeyAsks(status: OSStatus) async throws {
        let sandbox = try ResetSandbox()
        defer { sandbox.close() }
        let keychain = KeychainWithARefusedItem()
        let state = try await app(sandbox, keychain)
        await state.configureAIProviders()
        // Control: while it can be read, the first one answers.
        let first = await send(state)
        try #require(first.hosts == [Self.anthropic], "\(first)")
        keychain.refuse(SettingsKeys.anthropicApiKey, status)
        await state.configureAIProviders()
        let sent = await send(state)
        #expect(sent.asked && sent.hosts.isEmpty, "\(sent)")
    }

    /// "Try again" has to be able to succeed, and with the provider it would have been.
    @Test(.timeLimit(.minutes(1)))
    func theKeyIsReadAgainWhenAQuestionIsSent() async throws {
        let sandbox = try ResetSandbox()
        defer { sandbox.close() }
        let keychain = KeychainWithARefusedItem()
        let state = try await app(sandbox, keychain)
        keychain.refuse(SettingsKeys.anthropicApiKey)
        await state.configureAIProviders()
        let refused = await send(state)
        #expect(refused.asked && refused.hosts.isEmpty, "\(refused)")
        keychain.refuse(nil)
        let sent = await send(state)
        #expect(!sent.asked && sent.hosts == [Self.anthropic], "\(sent)")
    }

    /// As today: a key that was never saved, or was deleted, does not count.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func anAbsentKeyGoesOnToTheNextProvider(wasDeleted: Bool) async throws {
        let sandbox = try ResetSandbox()
        defer { sandbox.close() }
        let state = try await app(sandbox, KeychainWithARefusedItem(), saved: wasDeleted
            ? [SettingsKeys.anthropicApiKey, SettingsKeys.openAIApiKey] : [SettingsKeys.openAIApiKey])
        if wasDeleted { try await state.settingsManager.setString(key: SettingsKeys.anthropicApiKey, value: nil) }
        await state.configureAIProviders()
        let sent = await send(state)
        #expect(!sent.asked && sent.hosts == [Self.openAI], "\(sent)")
    }

    /// Only the provider that would have answered matters.
    @Test(.timeLimit(.minutes(1)))
    func aLostKeyFurtherDownDoesNotAsk() async throws {
        let sandbox = try ResetSandbox()
        defer { sandbox.close() }
        let keychain = KeychainWithARefusedItem()
        let state = try await app(sandbox, keychain)
        keychain.refuse(SettingsKeys.openAIApiKey)
        await state.configureAIProviders()
        let sent = await send(state)
        #expect(!sent.asked && sent.hosts == [Self.anthropic], "\(sent)")
    }

    /// A chosen provider answers whatever became of the others. If it is its own key that is lost, the app asks.
    @Test(.timeLimit(.minutes(1)), arguments: [AIProviderKind.openAI, .anthropic])
    func aChosenProviderIsKept(chosen: AIProviderKind) async throws {
        let sandbox = try ResetSandbox()
        defer { sandbox.close() }
        let keychain = KeychainWithARefusedItem()
        let state = try await app(sandbox, keychain)
        try await state.settingsManager.setString(key: SettingsKeys.defaultAIProvider, value: chosen.rawValue)
        keychain.refuse(SettingsKeys.anthropicApiKey)
        await state.configureAIProviders()
        let sent = await send(state)
        #expect(sent.asked == (chosen == .anthropic), "\(sent)")
        #expect(sent.hosts == (chosen == .openAI ? [Self.openAI] : []), "\(sent)")
    }

    /// A request that names its provider: its own key counts, no other one.
    @Test(.timeLimit(.minutes(1)), arguments: [AIProviderKind.openAI, .anthropic])
    func aNamedProviderWhoseKeyIsUnreadSaysSo(named: AIProviderKind) async throws {
        let sandbox = try ResetSandbox()
        defer { sandbox.close() }
        let keychain = KeychainWithARefusedItem()
        let state = try await app(sandbox, keychain)
        keychain.refuse(SettingsKeys.anthropicApiKey)
        await state.configureAIProviders()
        let sent = await send(state, to: named)
        #expect(sent.asked == (named == .anthropic), "\(sent)")
        #expect(sent.hosts == (named == .openAI ? [Self.openAI] : []), "\(sent)")
        // Its key can be read by now: the same request finds it.
        keychain.refuse(nil)
        let again = await send(state, to: named)
        #expect(!again.asked && again.hosts == [named == .openAI ? Self.openAI : Self.anthropic], "\(again)")
    }

    /// With no other key, the app still offers what it offered, and the answer is the question.
    @Test(.timeLimit(.minutes(1)))
    func theOnlyKeyLostIsNotAnAppWithoutAI() async throws {
        let sandbox = try ResetSandbox()
        defer { sandbox.close() }
        let keychain = KeychainWithARefusedItem()
        let state = try await app(sandbox, keychain, saved: [SettingsKeys.anthropicApiKey])
        keychain.refuse(SettingsKeys.anthropicApiKey)
        await state.configureAIProviders()
        #expect(state.hasConfiguredAIProvider)
        let sent = await send(state)
        #expect(sent.asked && sent.hosts.isEmpty, "\(sent)")
    }

    /// A page that closes while the keys are read has found nothing out, least of all that there are keys.
    @Test(.timeLimit(.minutes(1)))
    func aReadThatWasCancelledIsNotAKeyThatCannotBeRead() async throws {
        let sandbox = try ResetSandbox()
        defer { sandbox.close() }
        let state = try await app(sandbox, KeychainWithARefusedItem(), saved: [])
        let reading = Task { await state.configureAIProviders() }
        reading.cancel()
        await reading.value
        #expect(!state.hasConfiguredAIProvider)
    }
}

/// The app's own keychain store, on a keychain that holds everything and refuses to hand out one item.
final class KeychainWithARefusedItem: Sendable {
    private let items = FakeKeychain()
    private let refused = OSAllocatedUnfairLock<(account: String, status: OSStatus)?>(initialState: nil)

    func refuse(_ setting: String?, _ status: OSStatus = errSecInteractionNotAllowed) {
        refused.withLock { $0 = setting.map { (account: SecretKey.setting($0), status: status) } }
    }

    var store: KeychainSecretStore {
        var calls = items.calls
        let copy = calls.copy
        calls.copy = { [refused] query in
            let account = (query as NSDictionary)[kSecAttrAccount as String] as? String
            if let item = refused.withLock({ $0 }), item.account == account { return (item.status, nil) }
            return copy(query)
        }
        return KeychainSecretStore(serviceName: "unreadable-key-test", keychain: calls)
    }
}
