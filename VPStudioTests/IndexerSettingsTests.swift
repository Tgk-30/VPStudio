import Foundation
import Testing
@testable import VPStudio

@Suite(.serialized)
struct IndexerSettingsTests {
    @Test func pendingSaveRejectsOtherActionsAndStaleCompletionCannotClearNewLoad() throws {
        var operation = IndexerSettingsOperation()
        let started = operation.begin(.saving)
        let first = try #require(started)
        #expect(operation.isBusy)
        #expect(operation.begin(.testing("another")) == nil)
        #expect(operation.begin(.updating) == nil)
        #expect(operation.begin(.loading) == nil)
        #expect(operation.kind == .saving)

        operation.clear() // Reset while the save is suspended.
        let restarted = operation.begin(.loading)
        let retry = try #require(restarted)
        let staleCompletion = operation.finish(first)
        #expect(!staleCompletion)
        #expect(operation.kind == .loading)
        let completion = operation.finish(retry)
        #expect(completion)
        #expect(!operation.isBusy)
    }

    @Test func builtInsKeepTheirCanonicalEndpointsButCustomCopiesRemainEditable() throws {
        let sources = IndexerDefaultRanking.defaultConfigs()
        let builtIn = try #require(sources.first(where: { $0.indexerType == .stremio }))
        var customized = builtIn
        customized.baseURL = "https://example.invalid"
        customized.isActive = false
        let afterReload = try #require(IndexerDefaultRanking.canonicalizingKnownDefaults(in: [customized]).first)
        #expect(afterReload.baseURL == builtIn.baseURL)
        #expect(!afterReload.isActive)
        #expect(sources.allSatisfy { !IndexerSettingsView.isEditable($0) })
        #expect(IndexerSettingsView.sourceDescription(builtIn).hasPrefix("Built-in"))

        customized.id = "my-custom-copy"
        #expect(IndexerSettingsView.isEditable(customized))
        #expect(IndexerSettingsView.sourceDescription(customized) == customized.indexerType.displayName)
        #expect(IndexerSettingsView.enabledSourceSummary([builtIn, customized]) == "1 of 2 enabled")
    }

    @Test func changingProvidersDoesNotReuseHiddenFieldsButExistingProtectedAddonKeepsItsKey() {
        let torznab = makeTorznab(id: "custom", name: "Custom", priority: 2, isActive: true)
        var draft = IndexerSettingsView.IndexerDraft.from(torznab)
        draft.apiKey = "old-fixture-key"
        draft.categoryFilter = "5000"
        draft.indexerType = .stremio
        draft.applyDefaults(for: .stremio)
        let newConfig = draft.configuration(id: "custom", priority: 2)
        #expect(newConfig.apiKey == nil)
        #expect(newConfig.categoryFilter == nil)
        #expect(newConfig.endpointPath == "/manifest.json")
        #expect(draft.configuration(id: "custom", priority: 2,
                                    hiddenStremioKey: "legacy-fixture-key").apiKey == "legacy-fixture-key")
    }

    private actor InMemorySecretStore: SecretStore {
        private var secrets: [String: String] = [:]

        func setSecret(_ secret: String, for key: String) async throws {
            secrets[key] = secret
        }

        func getSecret(for key: String) async throws -> String? {
            secrets[key]
        }

        func deleteSecret(for key: String) async throws {
            secrets[key] = nil
        }

        func deleteAllSecrets() async throws {
            secrets.removeAll()
        }
    }

    @Test func addEditDeleteToggleAndPriorityPersistence() async throws {
        let (database, rootDir) = try await makeDatabase(named: "indexer-settings-crud.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        var first = makeTorznab(id: "a", name: "First", priority: 0, isActive: true)
        var second = makeTorznab(id: "b", name: "Second", priority: 1, isActive: true)

        try await database.saveIndexerConfigs([first, second])

        var fetched = try await database.fetchAllIndexerConfigs()
        #expect(fetched.map(\.id) == ["a", "b"])

        first.baseURL = "https://first-updated.example"
        second.isActive = false
        first.priority = 1
        second.priority = 0

        try await database.saveIndexerConfigs([first, second])
        fetched = try await database.fetchAllIndexerConfigs()

        #expect(fetched.map(\.id) == ["b", "a"])
        #expect(fetched.first(where: { $0.id == "b" })?.isActive == false)
        #expect(fetched.first(where: { $0.id == "a" })?.baseURL == "https://first-updated.example")

        try await database.deleteIndexerConfig(id: "b")
        fetched = try await database.fetchAllIndexerConfigs()

        #expect(fetched.count == 1)
        #expect(fetched.first?.id == "a")
    }

    @Test func reorderNormalizationPreservesMovedOrderWithStalePriorities() async throws {
        let (database, rootDir) = try await makeDatabase(named: "indexer-settings-move-normalization.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let first = makeTorznab(id: "first", name: "First", priority: 0, isActive: true)
        let second = makeTorznab(id: "second", name: "Second", priority: 1, isActive: true)

        let movedOrder = [second, first]
        let normalized = IndexerSettingsView.normalizePrioritiesPreservingOrder(movedOrder)

        #expect(normalized.map(\.id) == ["second", "first"])
        #expect(normalized.map(\.priority) == [0, 1])

        try await database.saveIndexerConfigs(normalized)
        let fetched = try await database.fetchAllIndexerConfigs()

        #expect(fetched.map(\.id) == ["second", "first"])
    }

    @Test func managerInitializeUsesActiveIndexersInPriorityOrder() async throws {
        let (database, rootDir) = try await makeDatabase(named: "indexer-settings-manager-order.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let inactive = makeTorznab(id: "inactive", name: "Inactive", priority: 0, isActive: false)
        let second = makeTorznab(id: "second", name: "Second", priority: 2, isActive: true)
        let first = makeTorznab(id: "first", name: "First", priority: 1, isActive: true)

        try await database.saveIndexerConfigs([inactive, second, first])

        let manager = IndexerManager(database: database, secretStore: InMemorySecretStore())
        try await manager.initialize()

        let names = await manager.configuredIndexerNames()
        // Only the active custom configs in priority order — no auto-added built-ins.
        #expect(names == ["First", "Second"])
    }

    @Test func managerDoesNotAutoEnableBuiltInsWhenConfigsExistButAllAreDisabled() async throws {
        let (database, rootDir) = try await makeDatabase(named: "indexer-settings-fallback.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let inactive = makeTorznab(id: "inactive", name: "Inactive", priority: 0, isActive: false)
        try await database.saveIndexerConfig(inactive)

        let manager = IndexerManager(database: database, secretStore: InMemorySecretStore())
        try await manager.initialize()

        let names = await manager.configuredIndexerNames()
        #expect(names.isEmpty)
    }

    @Test func managerUsesBuiltInsWhenNoConfigsExist() async throws {
        let (database, rootDir) = try await makeDatabase(named: "indexer-settings-builtins-default.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let manager = IndexerManager(database: database, secretStore: InMemorySecretStore())
        try await manager.initialize()

        let names = await manager.configuredIndexerNames()
        // Only the 3 active-by-default indexers should be loaded
        #expect(names == ["Stremio Torrentio", "YTS", "APiBay"])
    }

    @Test func plaintextApiKeyMigratesToKeychainReferenceAndResolvesForRuntimeUse() async throws {
        let (database, rootDir) = try await makeDatabase(named: "indexer-settings-secret-migration.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let secretStore = InMemorySecretStore()
        let config = makeTorznab(id: "secret-migrate", name: "Secret", priority: 0, isActive: true)
        var plaintext = config
        plaintext.apiKey = "  super-secret-key  "

        try await database.saveIndexerConfig(plaintext)

        let manager = IndexerManager(database: database, secretStore: secretStore)
        try await manager.initialize()

        let stored = try await database.fetchAllIndexerConfigs()
        #expect(stored.first?.apiKey?.hasPrefix("keychain:") == true)

        let expectedKey = IndexerConfig.secretKey(for: config.id)
        let storedSecret = try await secretStore.getSecret(for: expectedKey)
        #expect(storedSecret == "super-secret-key")

        let storedConfig = try #require(stored.first)
        let runtimeKey = try await storedConfig.resolvedAPIKey(using: secretStore)
        #expect(runtimeKey == "super-secret-key")
    }

    @Test func persistedCopyClearsOrPersistsSecretBackedKeys() async throws {
        let secretStore = InMemorySecretStore()
        var config = makeTorznab(id: "persist-copy", name: "Persist", priority: 0, isActive: true)
        config.apiKey = "secret-value"

        let persisted = try await config.persistedCopy(using: secretStore)
        #expect(persisted.changed)
        #expect(persisted.config.apiKey?.hasPrefix("keychain:") == true)
        let persistedSecret = try await secretStore.getSecret(for: IndexerConfig.secretKey(for: config.id))
        #expect(persistedSecret == "secret-value")

        let resolved = try await persisted.config.resolvedCopy(using: secretStore)
        #expect(resolved.apiKey == "secret-value")
    }

    @Test func deleteStoredSecretRemovesSecretFromStore() async throws {
        let secretStore = InMemorySecretStore()
        let config = makeTorznab(id: "delete-secret", name: "Delete", priority: 0, isActive: true)
        let key = IndexerConfig.secretKey(for: config.id)
        try await secretStore.setSecret("secret-value", for: key)

        try await config.deleteStoredSecret(using: secretStore)

        let remaining = try await secretStore.getSecret(for: key)
        #expect(remaining == nil)
    }

    @Test func draftDefaultsNormalizeCustomIndexerFields() {
        var draft = IndexerSettingsView.IndexerDraft.new()

        #expect(draft.editingID == nil)
        #expect(draft.indexerType == .jackett)
        #expect(draft.isActive)
        #expect(draft.showsAPIKeyField)
        #expect(draft.showsAPIKeyTransportField)
        #expect(draft.showsEndpointPathField)
        #expect(draft.showsCategoryField)
        #expect(draft.providerSubtype == .jackett)
        #expect(draft.normalizedURL == nil)
        #expect(draft.normalizedAPIKey == nil)
        #expect(draft.normalizedEndpointPath == "/api/v2.0/indexers/all/results/torznab/api")
        #expect(draft.normalizedCategoryFilter == nil)
        #expect(draft.validationError == "Indexer name is required.")

        draft.name = "  Jackett  "
        draft.baseURL = "  https://jackett.example  "
        draft.apiKey = "  token  "
        draft.endpointPath = "api/custom"
        draft.categoryFilter = "  2000,5000  "

        #expect(draft.normalizedURL == "https://jackett.example")
        #expect(draft.normalizedAPIKey == "token")
        #expect(draft.normalizedEndpointPath == "/api/custom")
        #expect(draft.normalizedCategoryFilter == "2000,5000")
        #expect(draft.validationError == nil)
    }

    @Test func indexerURLSecurityPolicyAllowsOnlyHTTPSOrLocalHTTP() {
        #expect(IndexerURLSecurityPolicy.permitsBaseURL("https://indexer.example"))
        #expect(IndexerURLSecurityPolicy.permitsBaseURL("http://localhost:9696"))
        #expect(IndexerURLSecurityPolicy.permitsBaseURL("http://127.0.0.1:9117"))
        #expect(IndexerURLSecurityPolicy.permitsBaseURL("http://192.168.1.50:9696"))
        #expect(IndexerURLSecurityPolicy.permitsBaseURL("http://10.0.0.25:9696"))
        #expect(IndexerURLSecurityPolicy.permitsBaseURL("http://172.16.4.20:9696"))
        #expect(IndexerURLSecurityPolicy.permitsBaseURL("http://jackett.local:9117"))

        #expect(!IndexerURLSecurityPolicy.permitsBaseURL("http://indexer.example"))
        #expect(!IndexerURLSecurityPolicy.permitsBaseURL("http://prowlarr:9696"))
        #expect(!IndexerURLSecurityPolicy.permitsBaseURL("http://jackett:9117"))
        #expect(!IndexerURLSecurityPolicy.permitsBaseURL("http://[2001:db8::1]:9696"))
        #expect(!IndexerURLSecurityPolicy.permitsBaseURL("ftp://localhost:9696"))
        #expect(!IndexerURLSecurityPolicy.permitsBaseURL("not a url"))
        #expect(!IndexerURLSecurityPolicy.permitsBaseURL("https://user:pass@indexer.example"))
        #expect(!IndexerURLSecurityPolicy.permitsBaseURL("https://indexer.example?apikey=secret"))
        #expect(!IndexerURLSecurityPolicy.permitsBaseURL("https://indexer.example#token"))
    }

    @Test func indexerURLSecurityPolicyRequiresConfidentialAPIKeyTransport() {
        #expect(IndexerURLSecurityPolicy.permitsAPIKeyTransport(baseURL: "https://indexer.example", apiKey: "key"))
        #expect(IndexerURLSecurityPolicy.permitsAPIKeyTransport(baseURL: "http://localhost:9696", apiKey: "key"))
        #expect(IndexerURLSecurityPolicy.permitsAPIKeyTransport(baseURL: "http://127.0.0.1:9696", apiKey: "key"))
        #expect(IndexerURLSecurityPolicy.permitsAPIKeyTransport(baseURL: "http://[::1]:9696", apiKey: "key"))
        #expect(IndexerURLSecurityPolicy.permitsAPIKeyTransport(baseURL: "http://192.168.1.50:9696", apiKey: nil))
        #expect(IndexerURLSecurityPolicy.permitsAPIKeyTransport(baseURL: "http://192.168.1.50:9696", apiKey: "   "))

        #expect(!IndexerURLSecurityPolicy.permitsAPIKeyTransport(baseURL: "http://192.168.1.50:9696", apiKey: "key"))
        #expect(!IndexerURLSecurityPolicy.permitsAPIKeyTransport(baseURL: "http://10.0.0.25:9696", apiKey: "key"))
        #expect(!IndexerURLSecurityPolicy.permitsAPIKeyTransport(baseURL: "http://jackett.local:9117", apiKey: "key"))
        #expect(!IndexerURLSecurityPolicy.permitsAPIKeyTransport(baseURL: "http://[fd12::1]:9696", apiKey: "key"))
    }

    /// Public names and odd spellings that only look like a local address.
    @Test(arguments: ["127.0.0.1.example.com", "10.0.0.1.example.com", "192.168.1.5.example.com",
                      "localhost.example.com", "nas.local.example.com", "fd12.example.com", "134744072", "010.0.0.1"])
    func lookAlikesOfALocalAddressNeedHTTPS(host: String) {
        #expect(!IndexerURLSecurityPolicy.permitsBaseURL("http://\(host):9696"))
        #expect(!IndexerURLSecurityPolicy.permitsAPIKeyTransport(baseURL: "http://\(host):9696", apiKey: "key"))
        #expect(!IndexerURLSecurityPolicy.permitsStremioEndpointTransport(
            baseURL: "http://\(host):7000/config/user-token", endpointPath: "/manifest.json"))
        #expect(!IndexerURLSecurityPolicy.isLocalOrPrivateHost(host))
        #expect(IndexerURLSecurityPolicy.permitsAPIKeyTransport(baseURL: "https://\(host):9696", apiKey: "key"))
    }

    /// An API key goes without encryption to this device only, and an indexer
    /// without one to the addresses the system lets through.
    @Test(arguments: [("127.0.0.9", true, true), ("[::ffff:127.0.0.1]", true, true), ("192.168.1.50", true, false),
                      ("müller.local", true, false), ("prowlarr", false, false), ("100.64.0.1", false, false),
                      ("nas.lan", false, false)])
    func plainHTTPByKindOfAddress(host: String, withoutKey: Bool, withKey: Bool) {
        #expect(IndexerURLSecurityPolicy.permitsBaseURL("http://\(host):9696") == withoutKey)
        #expect(IndexerURLSecurityPolicy.permitsAPIKeyTransport(baseURL: "http://\(host):9696", apiKey: "key") == withKey)
    }

    @Test func stremioSecretPathsRequireConfidentialTransport() {
        #expect(IndexerURLSecurityPolicy.permitsStremioEndpointTransport(
            baseURL: "https://addon.example/config/user-token",
            endpointPath: "/manifest.json"
        ))
        #expect(IndexerURLSecurityPolicy.permitsStremioEndpointTransport(
            baseURL: "http://localhost:7000/config/user-token",
            endpointPath: "/manifest.json"
        ))
        #expect(IndexerURLSecurityPolicy.permitsStremioEndpointTransport(
            baseURL: "http://192.168.1.20:7000",
            endpointPath: "/manifest.json"
        ))

        #expect(!IndexerURLSecurityPolicy.permitsStremioEndpointTransport(
            baseURL: "http://192.168.1.20:7000/config/user-token",
            endpointPath: "/manifest.json"
        ))
        #expect(!IndexerURLSecurityPolicy.permitsStremioEndpointTransport(
            baseURL: "http://addon.local:7000",
            endpointPath: "/configure/user-token/manifest.json"
        ))
    }

    @Test func stremioSecretEndpointRowsUseARedactedDisplayProjection() {
        let protected = IndexerConfig(
            id: "stremio-protected-display",
            name: "Protected Addon",
            indexerType: .stremio,
            baseURL: "https://addon.example/config/user-token",
            apiKey: nil,
            isActive: true,
            priority: 0,
            providerSubtype: .stremioAddon,
            endpointPath: "/manifest.json",
            categoryFilter: nil,
            apiKeyTransport: .query
        )
        let protectedDisplay = IndexerSettingsView.displayEndpoint(for: protected)
        #expect(protectedDisplay.baseURL == "https://addon.example")
        #expect(protectedDisplay.endpointPath == "Protected addon configuration")
        #expect(protectedDisplay.baseURL?.contains("user-token") == false)

        var ordinary = protected
        ordinary.baseURL = "https://addon.example"
        ordinary.endpointPath = "/manifest.json"
        let ordinaryDisplay = IndexerSettingsView.displayEndpoint(for: ordinary)
        #expect(ordinaryDisplay.baseURL == ordinary.baseURL)
        #expect(ordinaryDisplay.endpointPath == ordinary.endpointPath)
    }

    @Test func legacyOversizedStremioNamesAreReplacedBeforePersistenceAndDisplay() {
        let oversized = IndexerConfig(
            id: "stremio-legacy-oversized-name",
            name: String(repeating: "A", count: 10_000),
            indexerType: .stremio,
            baseURL: "https://addon.example",
            apiKey: nil,
            isActive: true,
            priority: 0,
            providerSubtype: .stremioAddon,
            endpointPath: "/manifest.json",
            categoryFilter: nil,
            apiKeyTransport: .query
        )

        let sanitized = IndexerSettingsView.sanitizedStremioNamesForPersistence([oversized])
        #expect(sanitized.first?.name == StremioRemoteContentPolicy.recoveredManifestName)

        var bounded = oversized
        bounded.name = "  Torrentio  "
        let normalized = IndexerSettingsView.sanitizedStremioNamesForPersistence([bounded])
        #expect(normalized.first?.name == "Torrentio")
    }

    @Test func stremioDraftRejectsOversizedNameAndPersistsTrimmedLegitimateName() {
        var draft = IndexerSettingsView.IndexerDraft.new()
        draft.name = String(repeating: "A", count: 121)
        draft.indexerType = .stremio
        draft.baseURL = "https://addon.example"
        draft.endpointPath = "/manifest.json"
        #expect(draft.validationError == "Stremio addon names must be 120 characters or fewer.")

        draft.name = "  Torrentio  "
        #expect(draft.validationError == nil)
        #expect(draft.normalizedName == "Torrentio")
    }

    @Test func indexerURLSecurityPolicyCoversPrivateHostEdges() {
        #expect(IndexerURLSecurityPolicy.permitsBaseURL("http://[::1]:9696"))
        #expect(IndexerURLSecurityPolicy.permitsBaseURL("http://[fe80::1]:9696"))
        #expect(IndexerURLSecurityPolicy.permitsBaseURL("http://[fc00::1]:9696"))
        #expect(IndexerURLSecurityPolicy.permitsBaseURL("http://[fd12::1]:9696"))
        #expect(IndexerURLSecurityPolicy.permitsBaseURL("http://169.254.10.20:9696"))
        #expect(IndexerURLSecurityPolicy.permitsBaseURL("http://172.31.255.255:9696"))

        #expect(!IndexerURLSecurityPolicy.permitsBaseURL("http://172.15.0.1:9696"))
        #expect(!IndexerURLSecurityPolicy.permitsBaseURL("http://192.169.0.1:9696"))
        #expect(!IndexerURLSecurityPolicy.permitsBaseURL("http://999.1.1.1:9696"))
        #expect(!IndexerURLSecurityPolicy.permits(scheme: nil, host: "localhost"))
        #expect(!IndexerURLSecurityPolicy.permits(scheme: "http", host: nil))
        #expect(!IndexerURLSecurityPolicy.permits(scheme: "http", host: ""))
    }

    @Test func indexerURLSecurityPolicyNormalizesCaseAndLocalhostSuffixes() {
        #expect(IndexerURLSecurityPolicy.permits(scheme: "HTTPS", host: "Indexer.Example"))
        #expect(IndexerURLSecurityPolicy.permits(scheme: "HTTP", host: "JACKETT.LOCALHOST"))
        #expect(IndexerURLSecurityPolicy.permits(scheme: "http", host: "[FD12::1]"))

        #expect(!IndexerURLSecurityPolicy.permitsBaseURL("https:///missing-host"))
        #expect(!IndexerURLSecurityPolicy.permitsBaseURL("http://nas:9696"))
        #expect(!IndexerURLSecurityPolicy.permitsBaseURL("http://172.32.0.1:9696"))
    }

    @Test func draftValidationCoversUrlApiKeyAndStremioManifestRules() {
        var draft = IndexerSettingsView.IndexerDraft.new()
        draft.name = "Custom"
        draft.baseURL = "http://insecure.example"
        draft.apiKey = "token"
        #expect(draft.validationError == IndexerURLSecurityPolicy.validationMessage)

        draft.baseURL = "http://localhost:9117"
        #expect(draft.validationError == nil)

        draft.baseURL = "http://192.168.50.10:9696"
        #expect(draft.validationError == IndexerURLSecurityPolicy.apiKeyTransportValidationMessage)

        draft.baseURL = "https://secure.example"
        draft.apiKey = "   "
        #expect(draft.validationError == "API key is required for Jackett.")

        draft.indexerType = .stremio
        draft.applyDefaults(for: .stremio)
        draft.apiKey = ""
        draft.baseURL = "https://stremio.example"
        #expect(draft.showsAPIKeyField == false)
        #expect(draft.showsAPIKeyTransportField == false)
        #expect(draft.showsCategoryField == false)
        #expect(draft.providerSubtype == .stremioAddon)
        #expect(draft.normalizedEndpointPath == "/manifest.json")
        #expect(draft.validationError == nil)

        draft.baseURL = " stremio://stremio.example/config/user-token/manifest.json "
        #expect(draft.normalizedURL == "https://stremio.example/config/user-token/manifest.json")
        #expect(draft.validationError == nil)

        draft.baseURL = "http://192.168.50.10:7000/config/user-token"
        #expect(draft.validationError == IndexerURLSecurityPolicy.protectedStremioTransportValidationMessage)

        draft.baseURL = "http://localhost:7000/config/user-token"
        #expect(draft.validationError == nil)

        draft.endpointPath = "/catalog/movie/top.json"
        #expect(draft.validationError == "Stremio endpoint should usually point to /manifest.json.")
    }

    @Test func draftProviderMatrixAppliesDefaultsAndFieldVisibility() {
        var draft = IndexerSettingsView.IndexerDraft.new()

        let cases: [(IndexerConfig.IndexerType, String, IndexerConfig.APIKeyTransport, Bool, Bool, IndexerConfig.ProviderSubtype)] = [
            (.jackett, "/api/v2.0/indexers/all/results/torznab/api", .header, true, true, .jackett),
            (.prowlarr, "/api/v1/search", .header, true, false, .prowlarr),
            (.torznab, "/api", .header, true, true, .customTorznab),
            (.zilean, "/api", .query, false, false, .customTorznab),
            (.stremio, "/manifest.json", .query, false, false, .stremioAddon),
            (.apiBay, "", .query, false, false, .builtIn),
            (.yts, "", .query, false, false, .builtIn),
            (.eztv, "", .query, false, false, .builtIn),
        ]

        for (type, endpointPath, transport, showsKey, showsCategory, subtype) in cases {
            draft.indexerType = type
            draft.categoryFilter = "2000"
            draft.applyDefaults(for: type)

            #expect(draft.normalizedEndpointPath == endpointPath)
            #expect(draft.apiKeyTransport == transport)
            #expect(draft.showsAPIKeyField == showsKey)
            #expect(draft.showsAPIKeyTransportField == showsKey)
            #expect(draft.showsCategoryField == showsCategory)
            #expect(draft.providerSubtype == subtype)
            #expect(showsCategory ? draft.categoryFilter == "2000" : draft.categoryFilter.isEmpty)
        }
    }

    @Test func draftFromExistingConfigPreservesEditableFields() {
        var config = makeTorznab(id: "edit-me", name: "Editable", priority: 3, isActive: false)
        config.baseURL = "https://torznab.example"
        config.apiKey = "secret"
        config.endpointPath = "/torznab/api"
        config.categoryFilter = "5000"
        config.apiKeyTransport = .query

        let draft = IndexerSettingsView.IndexerDraft.from(config)

        #expect(draft.editingID == "edit-me")
        #expect(draft.name == "Editable")
        #expect(draft.indexerType == .torznab)
        #expect(draft.baseURL == "https://torznab.example")
        #expect(draft.apiKey == "secret")
        #expect(draft.isActive == false)
        #expect(draft.endpointPath == "/torznab/api")
        #expect(draft.categoryFilter == "5000")
        #expect(draft.apiKeyTransport == .query)
        #expect(draft.validationError == nil)
    }

    private func makeDatabase(named fileName: String) async throws -> (DatabaseManager, URL) {
        let rootDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        let database = try DatabaseManager(inMemoryNamed: "\(fileName)-\(UUID().uuidString)")
        try await database.migrate()
        return (database, rootDir)
    }

    private func makeTorznab(id: String, name: String, priority: Int, isActive: Bool) -> IndexerConfig {
        IndexerConfig(
            id: id,
            name: name,
            indexerType: .torznab,
            baseURL: "https://\(name.lowercased()).example",
            apiKey: "api-key",
            isActive: isActive,
            priority: priority
        )
    }
}
