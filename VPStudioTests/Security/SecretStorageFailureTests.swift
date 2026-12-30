import Foundation
import Security
import Testing
@testable import VPStudio

/// S2 of the review of candidate 100: a keychain that refuses is a failure the caller sees, never a store in
/// memory, and never "deleted". Synthetic values in a stand-in keychain; the device's own is not touched.
@Suite("Secret storage failures", .serialized)
struct SecretStorageFailureTests {
    static let service = "com.vpstudio.tests.fake"

    /// No keychain at all, no entitlement, locked, and access refused.
    static let refusals: [OSStatus] = [errSecNotAvailable, errSecMissingEntitlement, errSecInteractionNotAllowed, errSecAuthFailed]

    private func refused(_ what: Comment, at location: SourceLocation = #_sourceLocation,
                         _ work: () async throws -> Void) async {
        do {
            try await work()
            Issue.record(what, sourceLocation: location)
        } catch {
            #expect(error is SecretStoreError, sourceLocation: location)
        }
    }

    @Test(arguments: refusals)
    func aStoreMadeWhileTheKeychainRefusesSaysSoAndThenWorks(status: OSStatus) async throws {
        let keychain = FakeKeychain()
        keychain.put("saved before", account: "kept", service: Self.service)
        keychain.refuse(status)
        let store = KeychainSecretStore(serviceName: Self.service, keychain: keychain.calls)
        await refused("a refused save was reported as saved") { try await store.setSecret("typed", for: "new") }
        await refused("a refused read was reported as no value") { _ = try await store.getSecret(for: "kept") }
        await refused("a refused deletion was reported as done") { try await store.deleteSecret(for: "kept") }
        await refused("a refused bulk deletion was reported as done") { try await store.deleteAllSecrets() }

        keychain.refuse(nil)
        #expect(try await store.getSecret(for: "kept") == "saved before")
        try await store.setSecret("typed again", for: "new")
        let nextLaunch = KeychainSecretStore(serviceName: Self.service, keychain: keychain.calls)
        #expect(try await nextLaunch.getSecret(for: "new") == "typed again")
        #expect(try await nextLaunch.getSecret(for: "kept") == "saved before")
    }

    @Test(arguments: refusals)
    func aRefusalWhileRunningIsNotTurnedIntoMemory(status: OSStatus) async throws {
        let keychain = FakeKeychain()
        let store = KeychainSecretStore(serviceName: Self.service, keychain: keychain.calls)
        try await store.setSecret("first", for: "key")
        keychain.refuse(status)
        await refused("a refusal was reported as success") { try await store.setSecret("second", for: "key") }
        await refused("a refusal was reported as success") { try await store.deleteSecret(for: "key") }
        keychain.refuse(nil)
        #expect(try await store.getSecret(for: "key") == "first")
        #expect(keychain.values(service: Self.service) == ["key": "first"])
    }

    @Test func aValueTheKeychainAcceptsAndLosesIsNotSaved() async throws {
        let keychain = FakeKeychain()
        let store = KeychainSecretStore(serviceName: Self.service, keychain: keychain.calls)
        keychain.loseWrites(true)
        await refused("a refusal was reported as success") { try await store.setSecret("lost", for: "new") }
        keychain.put("old", account: "key", service: Self.service)
        await refused("a refusal was reported as success") { try await store.setSecret("new", for: "key") }
        #expect(try await store.getSecret(for: "key") == "old")
    }

    @Test(arguments: [errSecInvalidOwnerEdit, errSecInvalidRecord, errSecInteractionNotAllowed] as [OSStatus])
    func bulkDeletionTriesEveryItemAndSaysWhatIsLeft(status: OSStatus) async throws {
        let keychain = FakeKeychain()
        for account in ["a", "b", "c"] { keychain.put(account, account: account, service: Self.service) }
        keychain.put("other", account: "a", service: "another service")
        keychain.keep("a", status: status)
        let store = KeychainSecretStore(serviceName: Self.service, keychain: keychain.calls)
        await refused("an item was kept and the deletion called complete") { try await store.deleteAllSecrets() }
        #expect(keychain.values(service: Self.service) == ["a": "a"])
        keychain.keep("a", status: nil)
        try await store.deleteAllSecrets()
        #expect(keychain.values(service: Self.service).isEmpty)
        #expect(keychain.values(service: "another service") == ["a": "other"])
    }

    @MainActor
    @Test func aNamespaceThatWasNotEmptiedKeepsItsRetryMarker() async throws {
        let suiteName = "SecretStorageFailureTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(4, forKey: "app.secret_store_namespace")
        AppState.setPendingSecretCleanupNamespaces([3], defaults: defaults)
        let keychain = FakeKeychain()
        keychain.put("retired", account: "token", service: Self.service)
        keychain.keep("token", status: errSecInvalidOwnerEdit)
        let state = AppState(database: DatabaseManager.unavailable(message: "not needed"), secretStore: TestSecretStore(),
                             testHooks: .init(cleanupRetiredSecretNamespace: { _ in
            try await KeychainSecretStore(serviceName: Self.service, keychain: keychain.calls).deleteAllSecrets()
        }))
        await state.retryDeferredResetCleanup(defaults: defaults)
        #expect(AppState.pendingSecretCleanupNamespaces(defaults: defaults) == [3])
        #expect(state.resetCleanupWarning == AppState.deferredResetCleanupMessage)
        keychain.keep("token", status: nil)
        await state.retryDeferredResetCleanup(defaults: defaults)
        #expect(AppState.pendingSecretCleanupNamespaces(defaults: defaults).isEmpty)
        #expect(state.resetCleanupWarning == nil)
    }

    enum Fault: CaseIterable, Sendable { case refused, lost }

    private func set(_ fault: Fault?, on keychain: FakeKeychain) {
        keychain.refuse(fault == .refused ? errSecNotAvailable : nil)
        keychain.loseWrites(fault == .lost)
    }

    @Test(arguments: Fault.allCases)
    func aPlaintextSettingStaysUntilTheKeychainHasIt(fault: Fault) async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let key = SettingsKeys.tmdbApiKey
        try await database.setSetting(key: key, value: "synthetic-key")
        let keychain = FakeKeychain()
        set(fault, on: keychain)
        let settings = SettingsManager(database: database,
                                       secretStore: KeychainSecretStore(serviceName: Self.service, keychain: keychain.calls))
        #expect(try await settings.getString(key: key) == "synthetic-key")
        #expect(try await database.getSetting(key: key) == "synthetic-key", "the only copy was replaced by a reference")
        set(nil, on: keychain)
        #expect(try await settings.getString(key: key) == "synthetic-key")
        #expect(try await database.getSetting(key: key) == SecretReference.encode(key: SecretKey.setting(key)))
        #expect(keychain.values(service: Self.service) == [SecretKey.setting(key): "synthetic-key"])
    }

    @Test(arguments: Fault.allCases)
    func plaintextAccountsStayUntilTheKeychainHasThem(fault: Fault) async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        try await database.saveDebridConfig(DebridConfig(id: "account", serviceType: .torBox, apiTokenRef: "synthetic-token"))
        try await database.saveIndexerConfigs([IndexerConfig(id: "indexer", name: "One", indexerType: .torznab,
                                                             baseURL: "https://example.test", apiKey: "synthetic-indexer")])
        let keychain = FakeKeychain()
        set(fault, on: keychain)
        let store = KeychainSecretStore(serviceName: Self.service, keychain: keychain.calls)
        let debrid = DebridManager(database: database, secretStore: store)
        let indexers = IndexerManager(database: database, secretStore: store)
        let accounts = try await database.fetchAllDebridConfigs(), sources = try await database.fetchAllIndexerConfigs()
        await refused("a refusal was reported as success") { _ = try await debrid.persistConfigurations(accounts) }
        await refused("a refusal was reported as success") { _ = try await indexers.persistConfigurations(sources) }
        #expect(try await database.fetchAllDebridConfigs().map(\.apiTokenRef) == ["synthetic-token"])
        #expect(try await database.fetchAllIndexerConfigs().map(\.apiKey) == ["synthetic-indexer"])
        set(nil, on: keychain)
        _ = try await debrid.persistConfigurations(accounts)
        _ = try await indexers.persistConfigurations(sources)
        #expect(Set(keychain.values(service: Self.service).values) == ["synthetic-token", "synthetic-indexer"])
        #expect(try await database.fetchAllDebridConfigs().allSatisfy { SecretReference.decode($0.apiTokenRef) != nil })
    }

    @MainActor
    @Test(arguments: refusals)
    func aLockedKeychainAtLaunchDoesNotAskForSetupAndLosesNothing(status: OSStatus) async throws {
        let install = try await Install()
        let before = try await install.rows()
        install.keychain.refuse(status)
        let state = install.launch()
        await state.bootstrap()
        #expect(!state.isShowingSetup)
        #expect(!state.setupRecommendationNeeded)
        #expect(!state.isBootstrapping)
        #expect(try await install.rows() == before)
        #expect(install.keychain.values(service: Self.service) == install.secrets)
    }

    /// An install as it is after setup: one debrid account and one TMDB key, both in the keychain.
    @MainActor
    struct Install {
        let database: DatabaseManager
        let keychain = FakeKeychain()
        let account = DebridConfig(id: "account", serviceType: .torBox, apiTokenRef: SecretReference.encode(
            key: SecretKey.debridToken(service: .torBox, configId: "account")))
        let secrets = [SecretKey.debridToken(service: .torBox, configId: "account"): "synthetic-token",
                       SecretKey.setting(SettingsKeys.tmdbApiKey): "synthetic-key"]

        init() async throws {
            database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
            try await database.migrate()
            try await database.saveDebridConfig(account)
            try await database.setSetting(key: SettingsKeys.tmdbApiKey,
                                          value: SecretReference.encode(key: SecretKey.setting(SettingsKeys.tmdbApiKey)))
            for (account, value) in secrets { keychain.put(value, account: account, service: SecretStorageFailureTests.service) }
        }

        func launch() -> AppState {
            IsolatedAppState.make(database: database,
                                  secretStore: KeychainSecretStore(serviceName: SecretStorageFailureTests.service, keychain: keychain.calls),
                                  testHooks: .init(bootstrapEnvironments: {}, fetchActiveEnvironment: { nil }))
        }

        func rows() async throws -> [String] {
            let accounts = try await database.fetchAllDebridConfigs().map { "\($0.id) \($0.apiTokenRef) \($0.isActive)" }
            let key = try await database.getSetting(key: SettingsKeys.tmdbApiKey) ?? "none"
            return accounts + [key]
        }
    }
}
