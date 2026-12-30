import Foundation
import os

protocol TorrentIndexer: Sendable {
    nonisolated var name: String { get }
    func search(imdbId: String, type: MediaType, season: Int?, episode: Int?) async throws -> [TorrentResult]
    func searchByQuery(query: String, type: MediaType) async throws -> [TorrentResult]
    func sources(for query: PlaybackSourceQuery) async throws -> [TorrentResult]
}

extension TorrentIndexer {
    func sources(for query: PlaybackSourceQuery) async throws -> [TorrentResult] {
        try await query.lookup(
            byID: { try await search(imdbId: $0, type: query.type, season: query.season, episode: query.episode) },
            byTitle: { try await searchByQuery(query: $0, type: query.type) })
    }
}

enum IndexerParseError: LocalizedError, Equatable {
    case invalidPayload(indexer: String, reason: String)

    var errorDescription: String? {
        switch self {
        case .invalidPayload(let indexer, let reason):
            return "\(indexer) returned an invalid response: \(reason)"
        }
    }
}

enum IndexerLogSanitizer {
    private static let urlPattern = SensitiveURLQueryPolicy.regularExpression(
        pattern: #"(https?|magnet):\/\/[^\s"']+|magnet:\?[^\s"']+"#,
        options: [.caseInsensitive]
    )
    private static let tokenLikeSegment = SensitiveURLQueryPolicy.regularExpression(
        pattern: #"^[A-Za-z0-9._~-]{16,}$"#,
        options: []
    )
    private static let looseTokenPattern = SensitiveURLQueryPolicy.regularExpression(
        pattern: #"(?<=(^|[\s\(\[\{<:=""'\-]))([A-Za-z0-9._~-]{16,})(?=($|[\s\)\]\}>"'!?.,:;]))"#,
        options: []
    )
    private static let assignmentPattern = SensitiveURLQueryPolicy.regularExpression(
        pattern: #"(?i)(?<![A-Za-z0-9_-])("# + SensitiveURLQueryPolicy.assignmentNameAlternationPattern + #")=([^\s&]+)"#,
        options: []
    )

    static func redactedURLString(_ value: String?) -> String {
        guard let value, !value.isEmpty else { return "nil" }
        guard let url = URL(string: value), isClearlyURLLike(value) else {
            if looksSensitive(value) || containsSuspiciousSeparators(value) {
                return "REDACTED"
            }
            return value.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? value
        }
        return redactedURL(url)
    }

    static func redactedURL(_ url: URL) -> String {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return "<redacted-url>"
        }

        let absolute = url.absoluteString
        if components.scheme == nil,
           components.host == nil,
           !absolute.contains("."),
           !absolute.contains("/"),
           !absolute.lowercased().hasPrefix("magnet:") {
            return "<redacted-url>"
        }

        if components.user?.isEmpty == false {
            components.user = "REDACTED"
        }
        if components.password?.isEmpty == false {
            components.password = "REDACTED"
        }

        components.percentEncodedPath = sanitizedPath(from: components.percentEncodedPath)
        components.queryItems = components.queryItems?.map { item in
            URLQueryItem(
                name: item.name,
                value: shouldRedactQueryItem(named: item.name, value: item.value) ? "REDACTED" : item.value
            )
        }
        components.fragment = nil

        return components.string ?? "\(components.scheme ?? "unknown")://\(components.host ?? "<unknown-host>")"
    }

    static func redactedErrorMessage(_ error: Error) -> String {
        let localized = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        return redactedMessage(localized)
    }

    /// For text a person reads: redacted, then any hidden value or address
    /// left out of the sentence rather than shown as "REDACTED" (batch 53).
    static func displayMessage(for error: Error) -> String {
        if let error = error as? SecretStoreError, error == .restorePending { return SecretStoreError.restorePendingMessage }
        if let error = error as? SecretStoreError, error.isStorageFailure { return SecretStoreError.storageFailureMessage }
        return AppError.readable(redactedErrorMessage(error))
    }

    /// The one way an error's text reaches the screen (batch 53c): every
    /// view and policy that shows provider or engine text uses this or
    /// `displayMessage(for:)`. `redactedMessage` is for logs and traces.
    static func displayText(_ text: String) -> String {
        AppError.readable(redactedMessage(text))
    }

    static func redactedMessage(_ value: String) -> String {
        redactLooseString(value)
    }

    private static func shouldRedactQueryItem(named name: String, value: String?) -> Bool {
        if SensitiveURLQueryPolicy.isSensitiveName(name) {
            return true
        }
        guard let value else { return false }
        return looksSensitive(value)
    }

    private static func sanitizedPath(from path: String) -> String {
        let segments = path.split(separator: "/", omittingEmptySubsequences: false)
        return segments.map { segment in
            let value = String(segment)
            let decoded = value.removingPercentEncoding ?? value
            return looksSensitive(decoded)
                || SensitiveURLQueryPolicy.containsSensitiveAssignment(in: decoded)
                ? "REDACTED"
                : value
        }
        .joined(separator: "/")
    }

    private static func redactLooseString(_ value: String) -> String {
        guard let urlPattern else {
            return redactStandaloneSecrets(from: value)
        }
        let nsRange = NSRange(value.startIndex..<value.endIndex, in: value)
        let matches = urlPattern.matches(in: value, options: [], range: nsRange)
        if matches.isEmpty {
            return redactStandaloneSecrets(from: value)
        }

        var redacted = value
        for match in matches.reversed() {
            guard let range = Range(match.range, in: redacted) else { continue }
            let candidate = String(redacted[range])
            redacted.replaceSubrange(range, with: redactedURLString(candidate))
        }
        return redactStandaloneSecrets(from: redacted)
    }

    private static func redactStandaloneSecrets(from value: String) -> String {
        let bearerRedacted = SensitiveURLQueryPolicy.redactedBearerTokens(in: value)
        guard let assignmentPattern else {
            return redactStandaloneTokens(from: bearerRedacted)
        }
        let nsRange = NSRange(bearerRedacted.startIndex..<bearerRedacted.endIndex, in: bearerRedacted)
        let assignmentRedacted = assignmentPattern.stringByReplacingMatches(
            in: bearerRedacted,
            options: [],
            range: nsRange,
            withTemplate: "$1=REDACTED"
        )
        return redactStandaloneTokens(from: assignmentRedacted)
    }

    private static func redactStandaloneTokens(from value: String) -> String {
        guard let looseTokenPattern else { return value }
        let nsRange = NSRange(value.startIndex..<value.endIndex, in: value)
        let matches = looseTokenPattern.matches(in: value, options: [], range: nsRange)
        guard !matches.isEmpty else { return value }

        var redacted = value
        for match in matches.reversed() {
            guard let range = Range(match.range, in: redacted) else { continue }
            // "name=value" is a value wherever it appears; elsewhere judge the shape.
            let isAssignedValue = range.lowerBound > redacted.startIndex
                && redacted[redacted.index(before: range.lowerBound)] == "="
            guard isAssignedValue || looksLikeLooseCredential(redacted[range]) else { continue }
            redacted.replaceSubrange(range, with: "REDACTED")
        }
        return redacted
    }

    /// A long run in prose (not right after "=") is hidden only when it is
    /// shaped like a credential: it has a digit, an underscore or tilde, a
    /// capital after its first letter, or a long piece joined to others by "-"
    /// or ".". A run of plain letters is a word ("deterministically") and stays
    /// readable (batch 50).
    static func looksLikeLooseCredential(_ run: Substring) -> Bool {
        if run.contains(where: { $0.isNumber || $0 == "_" || $0 == "~" }) { return true }
        if run.dropFirst().contains(where: \.isUppercase) { return true }
        let pieces = run.split(whereSeparator: { $0 == "-" || $0 == "." })
        return pieces.count > 1 && pieces.contains { $0.count >= 12 }
    }

    private static func looksSensitive(_ value: String) -> Bool {
        guard value.count >= 16 else { return false }
        guard let tokenLikeSegment else { return false }
        let range = NSRange(value.startIndex..<value.endIndex, in: value)
        return tokenLikeSegment.firstMatch(in: value, options: [], range: range) != nil
    }

    private static func isClearlyURLLike(_ value: String) -> Bool {
        value.contains("://")
            || value.lowercased().hasPrefix("magnet:")
            || value.contains("/")
            || value.contains("?")
            || value.contains("#")
            || value.contains(".")
    }

    private static func containsSuspiciousSeparators(_ value: String) -> Bool {
        value.contains(where: { $0.isWhitespace })
            || value.contains("-")
            || value.contains(":")
            || value.contains("@")
            || value.contains("[")
            || value.contains("]")
            || value.contains("=")
    }
}

enum IndexerManagerError: LocalizedError {
    case allIndexersFailed(String)
    case incompleteSearch(String)

    var errorDescription: String? {
        switch self {
        case .allIndexersFailed(let details):
            return "All indexers failed: \(details)"
        case .incompleteSearch(let details):
            return "Some search sources couldn’t be checked: \(details)"
        }
    }
}

private struct IndexerSearchTimeoutError: LocalizedError {
    var errorDescription: String? {
        "Timed out waiting for indexer response."
    }
}

actor IndexerManager {
    private struct SecretValueSnapshot: Sendable {
        let key: String
        let value: String?
    }

    private struct SearchFailure: Sendable {
        let indexer: String
        let error: String
    }

    private struct SearchBatch: Sendable {
        let results: [TorrentResult]
        let failures: [SearchFailure]
        let successfulResponses: Int
    }

    nonisolated static let bootstrapSettingKey = "indexer_defaults_seeded"
    private static let logger = Logger(subsystem: "com.vpstudio", category: "indexer-manager")

    private let database: DatabaseManager
    private let secretStore: any SecretStore
    private let mutationGate: DataMutationGate?
    private let mutationGeneration: UInt64?
    private let perIndexerSearchTimeout: Duration
    private var indexers: [any TorrentIndexer] = []
    private(set) var lastSearchErrors: [(indexer: String, error: String)] = []
    private var hasInitialized = false
    private var acceptsWork = true
    private var activeSearchTasks: [UUID: Task<SearchBatch, Never>] = [:]

    init(
        database: DatabaseManager,
        secretStore: any SecretStore = KeychainSecretStore(serviceName: "com.vpstudio.credentials"),
        mutationGate: DataMutationGate? = nil,
        mutationGeneration: UInt64? = nil,
        indexers: [any TorrentIndexer] = [],
        hasInitialized: Bool = false,
        // Aggregating indexers (Jackett/Prowlarr/Torrentio) that scrape many
        // trackers can legitimately take >12s; a tighter cap silently discarded
        // their (successful) results. Concurrency means this only extends the
        // worst-case overall wait, not the common case.
        perIndexerSearchTimeout: Duration = .seconds(20)
    ) {
        self.database = database
        self.secretStore = secretStore
        self.mutationGate = mutationGate
        self.mutationGeneration = mutationGeneration
        self.perIndexerSearchTimeout = perIndexerSearchTimeout
        self.indexers = indexers
        self.hasInitialized = hasInitialized
    }

    func initialize() async throws {
        try await requireCurrentLifecycle()
        var fetchedConfigs = try await database.fetchAllIndexerConfigs().sorted { $0.priority < $1.priority }
        try await requireCurrentLifecycle()

        if fetchedConfigs.isEmpty,
           (try await database.getSetting(key: Self.bootstrapSettingKey)) == nil {
            try await requireCurrentLifecycle()
            let seededDefaults = IndexerDefaultRanking.defaultConfigs()
            try await withMutationPermit {
                try await self.database.saveIndexerConfigs(seededDefaults)
                try await self.database.setSetting(key: Self.bootstrapSettingKey, value: "true")
            }
            fetchedConfigs = seededDefaults
        }

        // persistedCopy can write Keychain. Keep secret hydration, its matching DB
        // reference write, and stale-secret cleanup in one reset-drained permit.
        let configsToHydrate = fetchedConfigs
        let canonicalizedConfigs = IndexerDefaultRanking.canonicalizingKnownDefaults(in: configsToHydrate)
        let hydratedConfigs = try await persistConfigurations(canonicalizedConfigs)

        let runtimeConfigs = try await Self.runtimeConfigs(from: hydratedConfigs, secretStore: secretStore)
        try await requireCurrentLifecycle()
        let activeConfigs = runtimeConfigs.filter(\.isActive)
        indexers = activeConfigs.compactMap { IndexerFactory.create(from: $0) }

        #if DEBUG
        let createdIndexerCount = self.indexers.count
        Self.logger.debug("Fetched configs=\(fetchedConfigs.count, privacy: .public) hydrated=\(hydratedConfigs.count, privacy: .public) active=\(activeConfigs.count, privacy: .public) created=\(createdIndexerCount, privacy: .public)")
        for config in activeConfigs {
            let created = IndexerFactory.create(from: config) != nil
            let baseURL: String
            if config.indexerType == .stremio,
               let rawURL = config.baseURL,
               let url = URL(string: rawURL),
               let host = url.host {
                baseURL = "\(url.scheme ?? "https")://\(host)/<redacted-addon-path>"
            } else {
                baseURL = IndexerLogSanitizer.redactedURLString(config.baseURL)
            }
            Self.logger.debug("\(config.name, privacy: .public) (\(config.indexerType.rawValue, privacy: .public)) baseURL=\(baseURL, privacy: .public) created=\(created, privacy: .public)")
        }
        #endif

        hasInitialized = true
    }

    func ensureInitialized() async throws {
        try await requireCurrentLifecycle()
        if !hasInitialized {
            try await initialize()
        }
    }

    func search(imdbId: String, type: MediaType, season: Int? = nil, episode: Int? = nil) async throws -> [TorrentResult] {
        try await requireCurrentLifecycle()
        let normalizedIMDbID = IMDbIdentifierPolicy.appScopedID(in: imdbId) ?? imdbId
        return try await runConcurrentSearch { indexer in
            let results = try await indexer.search(imdbId: normalizedIMDbID, type: type, season: season, episode: episode)
            if type == .series, let season, let episode {
                return results.filter {
                    EpisodeTokenMatcher.matchesIfPresent(title: $0.title, season: season, episode: episode)
                }
            }
            return results
        }
    }

    func searchByQuery(query: String, type: MediaType) async throws -> [TorrentResult] {
        try await requireCurrentLifecycle()
        return try await runConcurrentSearch { indexer in
            let results = try await indexer.searchByQuery(query: query, type: type)
            if type == .series, let context = EpisodeTokenMatcher.context(fromQuery: query) {
                return results.filter {
                    EpisodeTokenMatcher.matches(title: $0.title, season: context.season, episode: context.episode)
                }
            }
            return results
        }
    }

    func searchSources(_ query: PlaybackSourceQuery, onBatch: PlaybackSourceBatchHandler?) async throws -> [TorrentResult] {
        try await ensureInitialized()
        return try await runConcurrentSearch(onBatch: onBatch) { indexer in
            try await indexer.sources(for: query)
        }
    }

    private func runConcurrentSearch(
        onBatch: PlaybackSourceBatchHandler? = nil,
        _ fetch: @escaping @Sendable (any TorrentIndexer) async throws -> [TorrentResult]
    ) async throws -> [TorrentResult] {
        try await requireCurrentLifecycle()
        let searchID = UUID()
        let indexers = self.indexers
        let perIndexerSearchTimeout = self.perIndexerSearchTimeout
        let task = Task {
            await Self.collectSearchResults(
                from: indexers,
                perIndexerSearchTimeout: perIndexerSearchTimeout,
                onBatch: onBatch,
                fetch: fetch
            )
        }
        activeSearchTasks[searchID] = task

        let batch = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        activeSearchTasks[searchID] = nil

        try Task.checkCancellation()
        try await requireCurrentLifecycle()
        let errors = batch.failures.map { (indexer: $0.indexer, error: $0.error) }
        lastSearchErrors = errors

        #if DEBUG
        if !errors.isEmpty {
            for e in errors {
                Self.logger.error("\(e.indexer, privacy: .public) failed: \(e.error, privacy: .public)")
            }
        }
        Self.logger.debug("Search complete results=\(batch.results.count, privacy: .public) indexers=\(indexers.count, privacy: .public) errors=\(errors.count, privacy: .public)")
        #endif

        if batch.results.isEmpty, let firstError = errors.first {
            let details = "\(firstError.indexer): \(firstError.error)"
            if batch.successfulResponses > 0 {
                throw IndexerManagerError.incompleteSearch(details)
            }
            throw IndexerManagerError.allIndexersFailed(details)
        }

        return Self.deduplicateAndSort(batch.results)
    }

    nonisolated private static func collectSearchResults(
        from indexers: [any TorrentIndexer],
        perIndexerSearchTimeout: Duration,
        onBatch: PlaybackSourceBatchHandler?,
        fetch: @escaping @Sendable (any TorrentIndexer) async throws -> [TorrentResult]
    ) async -> SearchBatch {
        var allResults: [TorrentResult] = []
        var errors: [SearchFailure] = []
        var successfulResponses = 0

        await withTaskGroup(of: ([TorrentResult], String?, String?).self) { group in
            for indexer in indexers {
                group.addTask { [indexer] in
                    #if DEBUG
                    Self.logger.debug("Dispatching \(indexer.name, privacy: .public)")
                    #endif
                    do {
                        let results = try await Self.withTimeout(after: perIndexerSearchTimeout) {
                            try await fetch(indexer)
                        }
                        #if DEBUG
                        Self.logger.debug("\(indexer.name, privacy: .public) returned \(results.count, privacy: .public) results")
                        #endif
                        return (results, indexer.name, nil)
                    } catch is CancellationError {
                        // Cancelling the whole search is not an indexer failure.
                        // A provider stopping on its own is not an empty answer.
                        return Task.isCancelled ? ([], nil, nil) : ([], indexer.name, "Search was interrupted.")
                    } catch {
                        let sanitizedError = IndexerLogSanitizer.redactedErrorMessage(error)
                        #if DEBUG
                        Self.logger.error("\(indexer.name, privacy: .public) error: \(sanitizedError, privacy: .public)")
                        #endif
                        return ([], indexer.name, sanitizedError)
                    }
                }
            }
            for await (results, indexerName, errorMessage) in group {
                allResults.append(contentsOf: results)
                if !Task.isCancelled, !results.isEmpty { await onBatch?(results) }
                if let indexerName {
                    if let errorMessage {
                        errors.append(SearchFailure(indexer: indexerName, error: errorMessage))
                    } else {
                        successfulResponses += 1
                    }
                }
            }
        }
        return SearchBatch(results: allResults, failures: errors, successfulResponses: successfulResponses)
    }

    nonisolated private static func withTimeout<T: Sendable>(
        after timeout: Duration,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try await operation()
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw IndexerSearchTimeoutError()
            }

            guard let result = try await group.next() else {
                throw CancellationError()
            }
            group.cancelAll()
            return result
        }
    }

    func configuredIndexerNames() -> [String] {
        indexers.map(\.name)
    }

    /// Persists config-owned secrets and their DB references under one reset-
    /// drained permit, with compensating rollback if either side fails.
    @discardableResult
    func persistConfigurations(_ configs: [IndexerConfig]) async throws -> [IndexerConfig] {
        try await requireCurrentLifecycle()
        let inputs = configs

        return try await withMutationPermit {
            let originals = try await self.database.fetchAllIndexerConfigs()
            let originalByID = Dictionary(uniqueKeysWithValues: originals.map { ($0.id, $0) })
            var keysToSnapshot = Set(inputs.map(\.secretKey))
            for input in inputs {
                if let original = originalByID[input.id] {
                    keysToSnapshot.insert(original.secretKey)
                }
            }

            var snapshots: [SecretValueSnapshot] = []
            snapshots.reserveCapacity(keysToSnapshot.count)
            for key in keysToSnapshot {
                snapshots.append(SecretValueSnapshot(
                    key: key,
                    value: try await self.secretStore.getSecret(for: key)
                ))
            }

            let change = SecretChange(database: self.database, store: self.secretStore)
            do {
                var persisted: [IndexerConfig] = []
                persisted.reserveCapacity(inputs.count)
                for config in inputs {
                    persisted.append(try await config.persistedCopy(using: change).config)
                }
                try await self.database.saveIndexerConfigs(persisted)

                for config in persisted where config.shouldDeleteStoredSecretAfterPersisting {
                    try await config.deleteStoredSecret(using: self.secretStore)
                }
                for input in inputs {
                    if let original = originalByID[input.id], original.secretKey != input.secretKey {
                        try await self.secretStore.deleteSecret(for: original.secretKey)
                    }
                }
                try await change.commit()
                return persisted
            } catch {
                var rollback = Rollback()
                await rollback.step { try await change.undo() }
                for input in inputs {
                    let original = originalByID[input.id]
                    await rollback.step {
                        guard try await self.database.fetchAllIndexerConfigs().first(where: { $0.id == input.id }) != original else { return }
                        if let original { try await self.database.saveIndexerConfig(original) }
                        else { try await self.database.deleteIndexerConfig(id: input.id) }
                    }
                }
                for snapshot in snapshots {
                    await rollback.step {
                        guard try await self.secretStore.getSecret(for: snapshot.key) != snapshot.value else { return }
                        if let value = snapshot.value { try await self.secretStore.setSecret(value, for: snapshot.key) }
                        else { try await self.secretStore.deleteSecret(for: snapshot.key) }
                    }
                }
                throw rollback.error(after: error)
            }
        }
    }

    /// Returns display-ready configs after safely canonicalizing any legacy
    /// plaintext/path secret storage through `persistConfigurations`.
    func resolvedConfigurationsForDisplay(_ configs: [IndexerConfig]) async throws -> [IndexerConfig] {
        let persisted = try await persistConfigurations(configs)
        var resolved: [IndexerConfig] = []
        resolved.reserveCapacity(persisted.count)
        for config in persisted {
            resolved.append(try await config.resolvedCopy(using: secretStore))
        }
        try await requireCurrentLifecycle()
        return resolved
    }

    /// Deletes an indexer, its owned secret, and records that an intentionally
    /// empty list must not be re-seeded. All three mutations roll back together.
    func deleteConfiguration(id: String) async throws {
        try await requireCurrentLifecycle()
        try await withMutationPermit {
            let original = try await self.database.fetchAllIndexerConfigs().first { $0.id == id }
            guard let original else { return }
            let previousBootstrapValue = try await self.database.getSetting(key: Self.bootstrapSettingKey)
            let previousSecret = try await self.secretStore.getSecret(for: original.secretKey)

            do {
                try await self.database.setSetting(key: Self.bootstrapSettingKey, value: "true")
                try await self.database.deleteIndexerConfig(id: id)
                try await original.deleteStoredSecret(using: self.secretStore)
            } catch {
                var rollback = Rollback()
                await rollback.step { try await self.database.saveIndexerConfig(original) }
                await rollback.step {
                    try await self.database.setSetting(key: Self.bootstrapSettingKey, value: previousBootstrapValue)
                }
                if let previousSecret {
                    await rollback.step { try await self.secretStore.setSecret(previousSecret, for: original.secretKey) }
                }
                throw rollback.error(after: error)
            }
        }
    }

    /// Invalidates an old manager before AppState rotates its database/Keychain
    /// generation. Durable commits are independently drained by DataMutationGate.
    func shutdown() async {
        acceptsWork = false
        hasInitialized = false
        indexers.removeAll()
        lastSearchErrors.removeAll()
        let searches = Array(activeSearchTasks.values)
        for search in searches {
            search.cancel()
        }
        for search in searches {
            _ = await search.value
        }
        activeSearchTasks.removeAll(keepingCapacity: false)
        // A finishing search is forbidden from publishing after acceptsWork flips,
        // but clear again after the drain to make the reset boundary explicit.
        lastSearchErrors.removeAll()
    }

    private func requireCurrentLifecycle() async throws {
        guard acceptsWork else { throw CancellationError() }
        if let mutationGate, let mutationGeneration,
           !(await mutationGate.isCurrent(generation: mutationGeneration)) {
            throw DataMutationGateError.staleGeneration
        }
    }

    private func withMutationPermit<T: Sendable>(
        _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        guard acceptsWork else { throw CancellationError() }
        guard let mutationGate, let mutationGeneration else {
            return try await operation()
        }
        return try await mutationGate.withPermit(
            generation: mutationGeneration,
            operation: operation
        )
    }

    nonisolated static func deduplicateAndSort(_ results: [TorrentResult]) -> [TorrentResult] {
        var seen: [PlaybackSourceIdentity: TorrentResult] = [:]
        for result in results {
            let identity = PlaybackSourceIdentity(result)
            if let existing = seen[identity], !shouldPrefer(result, over: existing) { continue }
            seen[identity] = result
        }

        return seen.values.sorted(by: shouldPrefer)
    }

    private static func shouldPrefer(_ lhs: TorrentResult, over rhs: TorrentResult) -> Bool {
        let left = TorrentRanking.availabilityPriority(lhs, preferCached: true)
        let right = TorrentRanking.availabilityPriority(rhs, preferCached: true)
        if left != right { return left > right }
        if lhs.quality != rhs.quality { return lhs.quality > rhs.quality }
        if lhs.seeders != rhs.seeders { return lhs.seeders > rhs.seeders }
        if lhs.infoHash != rhs.infoHash { return lhs.infoHash < rhs.infoHash }
        if lhs.indexerName != rhs.indexerName { return lhs.indexerName < rhs.indexerName }
        if lhs.resolutionAuthority != rhs.resolutionAuthority {
            return lhs.resolutionAuthority.rawValue < rhs.resolutionAuthority.rawValue
        }
        return PlaybackSourceIdentity(lhs).key < PlaybackSourceIdentity(rhs).key
    }

    private static func defaultBuiltInIndexers() -> [any TorrentIndexer] {
        IndexerDefaultRanking.defaultConfigs().compactMap { config in
            IndexerFactory.create(from: config)
        }
    }

    private static func runtimeConfigs(from configs: [IndexerConfig], secretStore: any SecretStore) async throws -> [IndexerConfig] {
        var runtime: [IndexerConfig] = []
        runtime.reserveCapacity(configs.count)

        for config in configs {
            runtime.append(try await config.resolvedCopy(using: secretStore))
        }

        return runtime
    }
}

/// Ephemeral session for all indexer traffic: no shared cookie jar or URL
/// cache (query API keys must never enter shared cache keys and a hostile
/// indexer must not plant cookies visible to other requests), and no
/// credential storage.
enum IndexerHTTPSession {
    static let hardened: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        _ = configuration.gated(.indexers)
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        return URLSession(configuration: configuration)
    }()
}

enum IndexerFactory {
    static func create(from config: IndexerConfig, session: URLSession? = nil) -> (any TorrentIndexer)? {
        let resolvedEndpointPath: String = {
            guard !config.endpointPath.isEmpty else {
                return config.indexerType.defaultEndpointPath
            }
            return config.endpointPath
        }()

        switch config.indexerType {
        case .apiBay:
            return APIBayIndexer(baseURL: config.baseURL, session: session ?? IndexerHTTPSession.hardened)
        case .yts:
            return YTSIndexer(baseURLs: config.baseURL.map { [$0] }, session: session ?? IndexerHTTPSession.hardened)
        case .eztv:
            return EZTVIndexer(baseURL: config.baseURL ?? "https://eztvx.to/api", session: session ?? IndexerHTTPSession.hardened)
        case .jackett, .prowlarr, .torznab:
            guard let url = config.baseURL else { return nil }
            return TorznabIndexer(
                name: config.name,
                baseURL: url,
                endpointPath: resolvedEndpointPath,
                apiKey: config.apiKey,
                categoryFilter: config.categoryFilter,
                apiKeyTransport: config.apiKeyTransport,
                session: session ?? IndexerHTTPSession.hardened
            )
        case .zilean:
            guard let url = config.baseURL else { return nil }
            return ZileanIndexer(baseURL: url, endpointPath: config.endpointPath, session: session ?? IndexerHTTPSession.hardened)
        case .stremio:
            guard let url = config.baseURL else { return nil }
            return StremioIndexer(
                name: config.name,
                baseURL: url,
                endpointPath: config.endpointPath,
                session: session ?? IndexerHTTPSession.hardened
            )
        }
    }
}
