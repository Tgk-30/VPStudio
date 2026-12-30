import Foundation
import Security
import Testing
@testable import VPStudio

/// Job 88, point 1: a keychain that answers the first reads of the launch and then refuses. The accounts can't be
/// saved, and the earlier state can't be confirmed either. Synthetic values only.
@Suite("Secret storage lost midway", .serialized)
@MainActor
struct SecretStorageMidwayTests {
    @Test func aKeychainThatStopsAnsweringMidwayDoesNotAskForSetup() async throws {
        let install = try await SecretStorageFailureTests.Install()
        let before = try await install.rows()
        let store = MidwaySecretStore(install.secrets)
        let state = IsolatedAppState.make(database: install.database, secretStore: store,
                                          testHooks: .init(bootstrapEnvironments: {}, fetchActiveEnvironment: { nil }))
        await state.bootstrap()
        // The case itself: the account was read first, and saving it was the first thing refused.
        try #require(await store.firstRefusedWrite == install.account.secretKey)
        #expect(!state.isShowingSetup)
        #expect(!state.setupRecommendationNeeded)
        #expect(state.secretStorageWarning == SecretStoreError.storageFailureMessage)
        #expect(try await install.rows() == before)
        #expect(await store.values == install.secrets)

        await store.answerAgain()
        await state.retrySecretStorage()
        #expect(state.secretStorageWarning == nil)
        #expect(!state.isShowingSetup)
        #expect(await state.debridManager.availableServices() == [.torBox])
        #expect(await store.values == install.secrets)
    }

    /// Reads work until the first write; from then on everything is refused.
    private actor MidwaySecretStore: SecretStore {
        private(set) var values: [String: String]
        private(set) var firstRefusedWrite: String?
        private var answersAgain = false

        init(_ values: [String: String]) { self.values = values }
        func answerAgain() { answersAgain = true }

        private func change(_ key: String, to value: String?) throws {
            if !answersAgain {
                if firstRefusedWrite == nil { firstRefusedWrite = key }
                throw SecretStoreError.unexpectedStatus(errSecInteractionNotAllowed, operation: "update")
            }
            values[key] = value
        }
        func setSecret(_ secret: String, for key: String) async throws { try change(key, to: secret) }
        func deleteSecret(for key: String) async throws { try change(key, to: nil) }
        func getSecret(for key: String) async throws -> String? {
            if firstRefusedWrite != nil, !answersAgain {
                throw SecretStoreError.unexpectedStatus(errSecInteractionNotAllowed, operation: "read")
            }
            return values[key]
        }
        func deleteAllSecrets() async throws { values = [:] }
    }
}
