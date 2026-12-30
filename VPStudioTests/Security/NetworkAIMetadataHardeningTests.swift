import Foundation
import Testing
@testable import VPStudio

@Suite("Network, AI, and metadata hardening")
struct NetworkAIMetadataHardeningTests {
    @Test
    func sameOriginPolicyIncludesSchemeHostAndEffectivePort() throws {
        let initial = try #require(URL(string: "https://api.example.com/v1/items"))
        #expect(HTTPRedirectPolicy.sameOrigin.permits(
            initialURL: initial,
            destinationURL: try #require(URL(string: "https://API.example.com:443/v2/items"))
        ))
        #expect(!HTTPRedirectPolicy.sameOrigin.permits(
            initialURL: initial,
            destinationURL: try #require(URL(string: "https://cdn.example.com/v2/items"))
        ))
        #expect(!HTTPRedirectPolicy.sameOrigin.permits(
            initialURL: initial,
            destinationURL: try #require(URL(string: "http://api.example.com/v2/items"))
        ))
        #expect(!HTTPRedirectPolicy.sameOrigin.permits(
            initialURL: initial,
            destinationURL: try #require(URL(string: "https://api.example.com:8443/v2/items"))
        ))
    }

    @Test
    func boundedLoaderRejectsCrossOriginFinalResponseAndKeepsSameOriginControl() async throws {
        let initialURL = try #require(URL(string: "https://api.example.com/v1/items"))
        let crossOriginSession = URLProtocolHarness.makeSession { _ in
            let finalURL = try #require(URL(string: "https://attacker.example/collect"))
            return (
                HTTPURLResponse(url: finalURL, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                Data("private-body".utf8)
            )
        }

        await #expect(throws: BoundedHTTPResponseError.blockedFinalResponse) {
            _ = try await BoundedHTTPResponseLoader.data(
                for: URLRequest(url: initialURL),
                session: crossOriginSession,
                redirectPolicy: .sameOrigin,
                maximumBytes: 1_024
            )
        }

        let sameOriginSession = URLProtocolHarness.makeSession { _ in
            let finalURL = try #require(URL(string: "https://api.example.com/v2/items"))
            return (
                HTTPURLResponse(url: finalURL, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                Data("ok".utf8)
            )
        }
        let (data, _) = try await BoundedHTTPResponseLoader.data(
            for: URLRequest(url: initialURL),
            session: sameOriginSession,
            redirectPolicy: .sameOrigin,
            maximumBytes: 1_024
        )
        #expect(String(decoding: data, as: UTF8.self) == "ok")
    }

    @Test
    func redirectDelegateStopsCrossOriginRequestBeforeFollowingIt() throws {
        let initialURL = try #require(URL(string: "https://api.example.com/v1/items"))
        let session = URLProtocolHarness.makeSession { request in
            let response = try #require(HTTPURLResponse(
                url: request.url ?? initialURL,
                statusCode: 200,
                httpVersion: nil,
                headerFields: nil
            ))
            return (response, Data())
        }
        let task = session.dataTask(with: initialURL)
        let redirectResponse = try #require(HTTPURLResponse(
            url: initialURL,
            statusCode: 307,
            httpVersion: nil,
            headerFields: ["Location": "https://attacker.example/collect"]
        ))

        let maliciousGuard = SameOriginRedirectGuard(initialURL: initialURL, policy: .sameOrigin)
        let maliciousForward = RedirectRequestCapture()
        maliciousGuard.urlSession(
            session,
            task: task,
            willPerformHTTPRedirection: redirectResponse,
            newRequest: URLRequest(url: try #require(URL(string: "https://attacker.example/collect")))
        ) { maliciousForward.store($0) }
        #expect(maliciousForward.value == nil)
        #expect(maliciousGuard.blockedRedirect)

        let controlGuard = SameOriginRedirectGuard(initialURL: initialURL, policy: .sameOrigin)
        let sameOriginRequest = URLRequest(url: try #require(URL(string: "https://api.example.com/v2/items")))
        let controlForward = RedirectRequestCapture()
        controlGuard.urlSession(
            session,
            task: task,
            willPerformHTTPRedirection: redirectResponse,
            newRequest: sameOriginRequest
        ) { controlForward.store($0) }
        #expect(controlForward.value?.url == sameOriginRequest.url)
        #expect(!controlGuard.blockedRedirect)
    }

    @Test
    func sensitiveRequestIsolationDisablesCachesAndCookies() throws {
        var request = URLRequest(url: try #require(URL(string: "https://api.example.com/items?apikey=secret")))
        request.httpShouldHandleCookies = true
        let isolated = HTTPSensitiveRequestPolicy.isolated(request)

        #expect(isolated.cachePolicy == .reloadIgnoringLocalAndRemoteCacheData)
        #expect(!isolated.httpShouldHandleCookies)
        #expect(isolated.value(forHTTPHeaderField: "Cache-Control") == "no-store")
        #expect(isolated.value(forHTTPHeaderField: "Pragma") == "no-cache")
    }

    @Test
    func aiNumericAndUsagePoliciesRejectTrapValuesAndBoundArithmetic() {
        #expect(AIResponseBoundPolicy.exactInteger(from: 42) == 42)
        #expect(AIResponseBoundPolicy.exactInteger(from: 42.5) == nil)
        #expect(AIResponseBoundPolicy.exactInteger(from: .nan) == nil)
        #expect(AIResponseBoundPolicy.exactInteger(from: 1e300) == nil)

        let usage = ProviderUsage(
            inputTokens: .max,
            outputTokens: .max,
            costUSD: .infinity,
            requestCount: -1
        )
        #expect(usage.inputTokens == AIResponseBoundPolicy.maximumRecordedTokens)
        #expect(usage.outputTokens == AIResponseBoundPolicy.maximumRecordedTokens)
        #expect(usage.totalTokens == AIResponseBoundPolicy.maximumRecordedTokens * 2)
        #expect(usage.costUSD == 0)
        #expect(usage.requestCount == 0)

        let response = AIProviderResponse(
            provider: .openAI,
            content: "ok",
            model: String(repeating: "m", count: 10_000),
            inputTokens: .max,
            outputTokens: -1
        )
        #expect(response.model.count == AIModelFetcher.maximumModelTextCharacters)
        #expect(response.inputTokens == AIResponseBoundPolicy.maximumRecordedTokens)
        #expect(response.outputTokens == 0)
    }

    @Test
    func aiRetryAfterRejectsNonFiniteHeaderValues() throws {
        let url = try #require(URL(string: "https://api.example.com/v1/chat"))
        let response = try #require(HTTPURLResponse(
            url: url,
            statusCode: 429,
            httpVersion: nil,
            headerFields: ["Retry-After": "NaN"]
        ))

        #expect(AIHTTPTransport.retryAfterInterval(from: "NaN") == nil)
        #expect(AIHTTPTransport.retryAfterInterval(from: "Infinity") == nil)
        let delay = AIHTTPTransport.retryDelay(from: response, attempt: 1)
        #expect(delay.isFinite)
        #expect(delay == 1)
    }

    @Test
    func explicitOrStoredProviderSelectionFailsClosed() async throws {
        let database = try DatabaseManager(inMemoryNamed: "ai-provider-boundary-\(UUID().uuidString)")
        try await database.migrate()
        let manager = AIAssistantManager(database: database)
        await manager.registerProvider(
            kind: .openAI,
            provider: StubAIProvider(
                providerKind: .openAI,
                result: .success(AIProviderResponse(
                    provider: .openAI,
                    content: "ok",
                    model: "stub",
                    inputTokens: 1,
                    outputTokens: 1
                ))
            )
        )

        await #expect(throws: AIError.self) {
            _ = try await manager.ask(prompt: "private", provider: .anthropic)
        }

        try await database.setSetting(key: SettingsKeys.defaultAIProvider, value: AIProviderKind.local.rawValue)
        await #expect(throws: AIError.self) {
            _ = try await manager.ask(prompt: "private")
        }

        try await database.setSetting(key: SettingsKeys.defaultAIProvider, value: "unknown-provider")
        await #expect(throws: AIError.self) {
            _ = try await manager.ask(prompt: "private")
        }
    }

    @Test
    func mismatchedProviderRegistrationIsRejected() async throws {
        let database = try DatabaseManager(inMemoryNamed: "ai-provider-confusion-\(UUID().uuidString)")
        try await database.migrate()
        let manager = AIAssistantManager(database: database)
        await manager.registerProvider(
            kind: .anthropic,
            provider: StubAIProvider(
                providerKind: .openAI,
                result: .success(AIProviderResponse(
                    provider: .openAI,
                    content: "must not escape",
                    model: "stub",
                    inputTokens: 1,
                    outputTokens: 1
                ))
            )
        )

        #expect(await manager.hasConfiguredProvider == false)
        await #expect(throws: AIError.self) {
            _ = try await manager.ask(prompt: "private", provider: .anthropic)
        }
    }

    @Test
    func mismatchedProviderResponseAndOversizedComparisonAreRejected() async throws {
        let database = try DatabaseManager(inMemoryNamed: "ai-provider-response-confusion-\(UUID().uuidString)")
        try await database.migrate()
        let manager = AIAssistantManager(database: database)
        await manager.registerProvider(
            kind: .openAI,
            provider: StubAIProvider(
                providerKind: .openAI,
                result: .success(AIProviderResponse(
                    provider: .anthropic,
                    content: "must not escape",
                    model: "stub",
                    inputTokens: 1,
                    outputTokens: 1
                ))
            )
        )

        await #expect(throws: AIError.self) {
            _ = try await manager.ask(prompt: "private", provider: .openAI)
        }
        await #expect(throws: AIError.self) {
            _ = try await manager.compareProviders(
                prompt: String(repeating: "x", count: AIResponseBoundPolicy.maximumUserPromptBytes + 1),
                context: nil
            )
        }
        #expect(try await database.fetchAIUsageRecords().isEmpty)
    }

    @Test
    func structuredAIParsingRejectsOversizedValidJSONBeforeObjectGraphMaterialization() async throws {
        let database = try DatabaseManager(inMemoryNamed: "ai-structured-response-budget-\(UUID().uuidString)")
        try await database.migrate()
        let oversizedTitle = String(
            repeating: "x",
            count: AIResponseBoundPolicy.maximumStructuredResponseBytes
        )
        let manager = AIAssistantManager(database: database)
        await manager.registerProvider(
            kind: .openAI,
            provider: StubAIProvider(
                providerKind: .openAI,
                result: .success(AIProviderResponse(
                    provider: .openAI,
                    content: #"{"recommendations":[{"title":"\#(oversizedTitle)","year":2026,"type":"movie"}]}"#,
                    model: "stub",
                    inputTokens: 1,
                    outputTokens: 1
                ))
            )
        )

        await #expect(throws: AIError.self) {
            _ = try await manager.getRecommendations(
                context: AssistantContext(),
                provider: .openAI
            )
        }
    }

    @Test
    func aiShutdownPreventsLateProviderResponseFromPersistingUsage() async throws {
        let database = try DatabaseManager(inMemoryNamed: "ai-shutdown-boundary-\(UUID().uuidString)")
        try await database.migrate()
        let provider = BlockingHardeningAIProvider()
        let manager = AIAssistantManager(database: database)
        await manager.registerProvider(kind: .openAI, provider: provider)

        let request = Task {
            try await manager.ask(prompt: "private context", provider: .openAI)
        }
        await provider.waitUntilStarted()
        await manager.shutdownAndAwaitPersistence()
        await provider.succeed()

        switch await request.result {
        case .success:
            Issue.record("A response escaped an invalidated AI lifecycle")
        case .failure(let error):
            #expect(error is CancellationError)
        }
        #expect(try await database.fetchAIUsageRecords().isEmpty)
    }

    @Test
    func aiProviderMutationInvalidatesLateResponseWithoutPersistingUsage() async throws {
        let database = try DatabaseManager(inMemoryNamed: "ai-provider-mutation-\(UUID().uuidString)")
        try await database.migrate()
        let provider = BlockingHardeningAIProvider()
        let manager = AIAssistantManager(database: database)
        await manager.registerProvider(kind: .openAI, provider: provider)

        let request = Task {
            try await manager.ask(prompt: "private context", provider: .openAI)
        }
        await provider.waitUntilStarted()
        await manager.clearProviders()
        await provider.succeed()

        switch await request.result {
        case .success:
            Issue.record("A stale provider response escaped a provider-config lifecycle change")
        case .failure(let error):
            #expect(error is CancellationError)
        }
        #expect(try await database.fetchAIUsageRecords().isEmpty)
    }

    @Test
    func omdbCapabilitiesSurviveCachingAndDoNotAcceptNumericLegacyIDs() {
        let base = OMDbService(apiKey: "test")
        let cached = CachingMetadataProvider(
            wrapping: base,
            configuration: MetadataProviderConfiguration(omdbApiKey: "test")
        )

        #expect(cached.capabilities.suppliesIMDbRatings)
        #expect(cached.capabilities.discoverySemantics == .curatedSnapshot)
        #expect(cached.capabilities.artworkCoverage == .posterOnly)
        #expect(!cached.capabilities.acceptsLegacyNumericIdentifiers)
        #expect(!cached.capabilities.supportsGenreFiltering)
        #expect(!cached.capabilities.supportsReleaseDateRangeFiltering)
        #expect(IMDbIdentifierPolicy.normalizedID(from: "tt123456789012") == "tt123456789012")
        #expect(IMDbIdentifierPolicy.normalizedID(from: "tt1234567890123") == nil)
    }

    @Test
    func omdbSeasonEnumerationIsBounded() {
        #expect(OMDbSeasonEnumerationPolicy.boundedTotal(from: "2") == 2)
        #expect(OMDbSeasonEnumerationPolicy.boundedTotal(from: "100000000") == 100)
        #expect(OMDbSeasonEnumerationPolicy.boundedTotal(from: "NaN") == 0)
        #expect(OMDbSeasonEnumerationPolicy.boundedTotal(from: "-1") == 0)
    }

    @Test
    func compositeRoutesAdvertisedPersonSearchToLegacyProvider() async throws {
        let omdb = PersonRouteMetadataProvider(supportsPersonSearch: false)
        let tmdb = PersonRouteMetadataProvider(supportsPersonSearch: true)
        let provider = CompositeMetadataProvider(omdbProvider: omdb, tmdbProvider: tmdb)

        #expect(provider.capabilities.supportsPersonCreditSearch)
        _ = try await provider.searchPersonCredits(query: "Greta Gerwig", type: .movie, page: 1)
        #expect(await omdb.personQueries.isEmpty)
        #expect(await tmdb.personQueries == ["Greta Gerwig"])
    }

    @Test
    func omdbDiskStorePrunesAfterEachPersist() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("vpstudio-omdb-prune-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = OMDbSharedResponseStore(
            directoryURL: directory,
            entryLimit: 2,
            maximumTotalBytes: 32_000
        )
        for index in 0..<3 {
            _ = try await store.data(for: "request-\(index)") {
                Data("payload-\(index)".utf8)
            }
        }

        let files = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        ).filter { $0.pathExtension == "json" }
        #expect(files.count == 2)
    }

    @Test
    func configurationReferencesCannotSelectUnrelatedSecrets() async throws {
        let store = HardeningTestSecretStore()
        try await store.setSecret("trakt-secret", for: "settings.trakt_refresh_token")
        let indexer = IndexerConfig(
            id: "attacker-indexer",
            name: "Attacker",
            indexerType: .torznab,
            baseURL: "https://attacker.example",
            apiKey: "keychain:settings.trakt_refresh_token"
        )

        await #expect(throws: SecretReferenceBindingError.mismatchedConfigurationReference) {
            _ = try await indexer.resolvedAPIKey(using: store)
        }

        let debrid = DebridConfig(
            id: "attacker-debrid",
            serviceType: .realDebrid,
            apiTokenRef: "keychain:settings.trakt_refresh_token"
        )
        await #expect(throws: SecretReferenceBindingError.mismatchedConfigurationReference) {
            _ = try await debrid.resolvedToken(using: store)
        }
    }

    @Test
    func debridPersistenceIsOwnedAndGenerationGated() async throws {
        let database = try DatabaseManager(inMemoryNamed: "debrid-gated-persist-\(UUID().uuidString)")
        try await database.migrate()
        let secretStore = HardeningTestSecretStore()
        let gate = DataMutationGate(generation: 0)
        let manager = DebridManager(
            database: database,
            secretStore: secretStore,
            mutationGate: gate,
            mutationGeneration: 0
        )
        let config = DebridConfig(
            id: "owned-debrid",
            serviceType: .realDebrid,
            apiTokenRef: "",
            isActive: true,
            priority: 0
        )

        let persisted = try await manager.persistConfiguration(config, token: "legitimate-token")
        #expect(persisted.apiTokenRef == SecretReference.encode(key: config.secretKey))
        #expect(try await secretStore.getSecret(for: config.secretKey) == "legitimate-token")
        #expect(try await database.fetchAllDebridConfigs().first?.apiTokenRef == persisted.apiTokenRef)

        await gate.beginReset(nextGeneration: 1)
        await #expect(throws: DataMutationGateError.staleGeneration) {
            _ = try await manager.persistConfiguration(config, token: "late-token")
        }
        #expect(try await secretStore.getSecret(for: config.secretKey) == "legitimate-token")
        await gate.finishReset()
    }

    @Test
    func debridLegacySecretIsDeletedOnlyAfterEveryReferencingConfigMigrates() async throws {
        let database = try DatabaseManager(inMemoryNamed: "debrid-legacy-migration-\(UUID().uuidString)")
        try await database.migrate()
        let secretStore = HardeningTestSecretStore()
        let legacyKey = SecretKey.debridToken(service: .realDebrid)
        try await secretStore.setSecret("shared-legacy-token", for: legacyKey)
        let legacyReference = SecretReference.encode(key: legacyKey)
        let first = DebridConfig(id: "legacy-one", serviceType: .realDebrid, apiTokenRef: legacyReference)
        let second = DebridConfig(id: "legacy-two", serviceType: .realDebrid, apiTokenRef: legacyReference)
        try await database.saveDebridConfig(first)
        try await database.saveDebridConfig(second)
        let manager = DebridManager(database: database, secretStore: secretStore)

        _ = try await manager.persistConfiguration(first)
        #expect(try await secretStore.getSecret(for: first.secretKey) == "shared-legacy-token")
        #expect(try await secretStore.getSecret(for: legacyKey) == "shared-legacy-token")

        _ = try await manager.persistConfiguration(second)
        #expect(try await secretStore.getSecret(for: second.secretKey) == "shared-legacy-token")
        #expect(try await secretStore.getSecret(for: legacyKey) == nil)
    }

    @Test
    func debridStartupMigratesEverySharedLegacyReferenceBeforeDeletingIt() async throws {
        let database = try DatabaseManager(inMemoryNamed: "debrid-startup-legacy-migration-\(UUID().uuidString)")
        try await database.migrate()
        let secretStore = HardeningTestSecretStore()
        let legacyKey = SecretKey.debridToken(service: .realDebrid)
        try await secretStore.setSecret("shared-startup-token", for: legacyKey)
        let legacyReference = SecretReference.encode(key: legacyKey)
        let first = DebridConfig(id: "startup-legacy-one", serviceType: .realDebrid, apiTokenRef: legacyReference)
        let second = DebridConfig(id: "startup-legacy-two", serviceType: .realDebrid, apiTokenRef: legacyReference)
        try await database.saveDebridConfig(first)
        try await database.saveDebridConfig(second)
        let manager = DebridManager(database: database, secretStore: secretStore)

        try await manager.initialize()

        let persisted = try await database.fetchAllDebridConfigs()
        #expect(persisted.first(where: { $0.id == first.id })?.apiTokenRef == SecretReference.encode(key: first.secretKey))
        #expect(persisted.first(where: { $0.id == second.id })?.apiTokenRef == SecretReference.encode(key: second.secretKey))
        #expect(try await secretStore.getSecret(for: first.secretKey) == "shared-startup-token")
        #expect(try await secretStore.getSecret(for: second.secretKey) == "shared-startup-token")
        #expect(try await secretStore.getSecret(for: legacyKey) == nil)
    }

    @Test
    func deletingOneLegacyDebridConfigKeepsTheSharedTokenForRemainingConfigs() async throws {
        let database = try DatabaseManager(inMemoryNamed: "debrid-delete-shared-legacy-\(UUID().uuidString)")
        try await database.migrate()
        let secretStore = HardeningTestSecretStore()
        let legacyKey = SecretKey.debridToken(service: .realDebrid)
        try await secretStore.setSecret("shared-delete-token", for: legacyKey)
        let legacyReference = SecretReference.encode(key: legacyKey)
        let first = DebridConfig(id: "delete-legacy-one", serviceType: .realDebrid, apiTokenRef: legacyReference)
        let second = DebridConfig(id: "delete-legacy-two", serviceType: .realDebrid, apiTokenRef: legacyReference)
        try await database.saveDebridConfig(first)
        try await database.saveDebridConfig(second)
        let manager = DebridManager(database: database, secretStore: secretStore)

        try await manager.deleteConfiguration(id: first.id)

        #expect(try await secretStore.getSecret(for: legacyKey) == "shared-delete-token")
        #expect(try await manager.token(for: second) == "shared-delete-token")
        #expect(try await secretStore.getSecret(for: second.secretKey) == "shared-delete-token")
        #expect(try await secretStore.getSecret(for: legacyKey) == nil)
    }

    @Test
    func indexerPersistenceProtectsStremioPathAndRejectsLateGeneration() async throws {
        let database = try DatabaseManager(inMemoryNamed: "indexer-gated-persist-\(UUID().uuidString)")
        try await database.migrate()
        let secretStore = HardeningTestSecretStore()
        let gate = DataMutationGate(generation: 0)
        let manager = IndexerManager(
            database: database,
            secretStore: secretStore,
            mutationGate: gate,
            mutationGeneration: 0
        )
        let config = IndexerConfig(
            id: "owned-indexer",
            name: "Private addon",
            indexerType: .stremio,
            baseURL: "https://addon.example/providers=realdebrid%3Dprivate-token",
            apiKey: nil,
            endpointPath: "/manifest.json"
        )

        let persisted = try #require(try await manager.persistConfigurations([config]).first)
        #expect(persisted.apiKey == SecretReference.encode(key: config.secretKey))
        #expect(persisted.baseURL?.contains("private-token") == false)
        #expect(try await secretStore.getSecret(for: config.secretKey)?.contains("private-token") == true)

        await gate.beginReset(nextGeneration: 1)
        await #expect(throws: DataMutationGateError.staleGeneration) {
            _ = try await manager.persistConfigurations([config])
        }
        await gate.finishReset()
    }

    @Test
    func stremioConfigurationPathIsKeychainBackedAndHydratesLosslessly() async throws {
        let store = HardeningTestSecretStore()
        let secretURL = "https://addon.example/providers=realdebrid%3Dsuper-secret"
        let config = IndexerConfig(
            id: "stremio-secret",
            name: "Private addon",
            indexerType: .stremio,
            baseURL: secretURL,
            apiKey: nil,
            endpointPath: "/manifest.json"
        )

        let persisted = try await config.persistedCopy(using: store).config
        #expect(persisted.apiKey == SecretReference.encode(key: config.secretKey))
        #expect(persisted.baseURL?.contains("super-secret") == false)
        #expect(persisted.endpointPath == "/manifest.json")
        #expect(try await store.getSecret(for: config.secretKey)?.contains("super-secret") == true)

        let runtime = try await persisted.resolvedCopy(using: store)
        #expect(runtime.baseURL == secretURL)
        #expect(runtime.endpointPath == "/manifest.json")
        #expect(runtime.apiKey == nil)
    }

    @Test
    func stremioPathAndExplicitKeyShareOneProtectedPayload() async throws {
        let store = HardeningTestSecretStore()
        let config = IndexerConfig(
            id: "stremio-path-and-key",
            name: "Private addon",
            indexerType: .stremio,
            baseURL: "https://addon.example/private-path",
            apiKey: "addon-api-key",
            endpointPath: "/stream/{type}/{id}.json"
        )

        let persisted = try await config.persistedCopy(using: store).config
        #expect(persisted.baseURL == "https://addon.example")
        #expect(persisted.endpointPath == "/manifest.json")
        #expect(persisted.apiKey == SecretReference.encode(key: config.secretKey))

        let runtime = try await persisted.resolvedCopy(using: store)
        #expect(runtime.baseURL == config.baseURL)
        #expect(runtime.endpointPath == config.endpointPath)
        #expect(runtime.apiKey == "addon-api-key")
    }

    @Test
    func artworkPixelPolicyRejectsPixelBombDimensions() {
        #expect(SecureArtworkImagePolicy.permitsDimensions(width: 2_000, height: 1_000))
        #expect(!SecureArtworkImagePolicy.permitsDimensions(width: 100_000, height: 100_000))
        #expect(!SecureArtworkImagePolicy.permitsDimensions(width: Int.max, height: 2))
    }
}

private actor HardeningTestSecretStore: SecretStore {
    private var values: [String: String] = [:]

    func setSecret(_ secret: String, for key: String) async throws { values[key] = secret }
    func getSecret(for key: String) async throws -> String? { values[key] }
    func deleteSecret(for key: String) async throws { values[key] = nil }
    func deleteAllSecrets() async throws { values.removeAll() }
}

private final class RedirectRequestCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var request: URLRequest?

    var value: URLRequest? {
        lock.lock()
        defer { lock.unlock() }
        return request
    }

    func store(_ request: URLRequest?) {
        lock.lock()
        self.request = request
        lock.unlock()
    }
}

private actor BlockingHardeningAIProvider: AIProvider {
    nonisolated let providerKind: AIProviderKind = .openAI
    private var continuation: CheckedContinuation<AIProviderResponse, Error>?
    private var didStart = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []

    func complete(system: String, userMessage: String) async throws -> AIProviderResponse {
        didStart = true
        let waiters = startWaiters
        startWaiters.removeAll()
        waiters.forEach { $0.resume() }
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
        }
    }

    func waitUntilStarted() async {
        guard !didStart else { return }
        await withCheckedContinuation { continuation in
            startWaiters.append(continuation)
        }
    }

    func succeed() {
        continuation?.resume(returning: AIProviderResponse(
            provider: .openAI,
            content: "late",
            model: "stub",
            inputTokens: 1,
            outputTokens: 1
        ))
        continuation = nil
    }
}

private actor PersonRouteMetadataProvider: MetadataProvider {
    nonisolated let capabilities: MetadataProviderCapabilities
    private(set) var personQueries: [String] = []

    init(supportsPersonSearch: Bool) {
        capabilities = MetadataProviderCapabilities(
            suppliesIMDbRatings: !supportsPersonSearch,
            supportsYearFiltering: false,
            supportsGenreFiltering: false,
            supportsReleaseDateRangeFiltering: false,
            supportsOriginalLanguageFiltering: false,
            acceptsLegacyNumericIdentifiers: supportsPersonSearch,
            supportsPersonCreditSearch: supportsPersonSearch,
            discoverySemantics: supportsPersonSearch ? .live : .curatedSnapshot,
            artworkCoverage: supportsPersonSearch ? .posterAndBackdrop : .posterOnly
        )
    }

    func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
        MetadataSearchResult(items: [], page: page, totalPages: 1, totalResults: 0)
    }

    func getDetail(id: String, type: MediaType) async throws -> MediaItem {
        MediaItem(id: id, type: type, title: id)
    }

    func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult {
        MetadataSearchResult(items: [], page: page, totalPages: 1, totalResults: 0)
    }

    func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult {
        MetadataSearchResult(items: [], page: page, totalPages: 1, totalResults: 0)
    }

    func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult {
        MetadataSearchResult(items: [], page: filters.page, totalPages: 1, totalResults: 0)
    }

    func searchPersonCredits(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
        personQueries.append(query)
        return MetadataSearchResult(items: [], page: page, totalPages: 1, totalResults: 0)
    }

    func getGenres(type: MediaType) async throws -> [Genre] { [] }
}
