import Foundation
import os

typealias DebridServiceFactory = @Sendable (DebridServiceType, String) -> any DebridServiceProtocol

private final class QADebridFixtureProvider: @unchecked Sendable {
    private let lock = NSLock()
    private var provider: @Sendable () -> QADebridFixture? = QADebridFixtureProvider.defaultFixtureProvider

    func currentFixture() -> QADebridFixture? {
        lock.lock()
        defer { lock.unlock() }
        return provider()
    }

    func setFixtureProvider(_ next: @escaping @Sendable () -> QADebridFixture?) {
        lock.lock()
        provider = next
        lock.unlock()
    }

    func resetFixtureProvider() {
        lock.lock()
        provider = QADebridFixtureProvider.defaultFixtureProvider
        lock.unlock()
    }

    private static func defaultFixtureProvider() -> QADebridFixture? {
        QARuntimeOptions.debridFixture
    }
}

actor QADebridService: DebridServiceProtocol {
    let serviceType: DebridServiceType

    private let fixture: QADebridFixture
    private var torrentHashesByID: [String: String] = [:]

    /// Whether `url` is, character for character, one of this fixture's own
    /// configured links.
    nonisolated func ownsFixtureLink(_ url: URL) -> Bool {
        fixture.streamURLs.contains { $0.absoluteString == url.absoluteString }
    }

    /// Whether `torrentID` is the transfer of one of this fixture's hashes.
    nonisolated func ownsFixtureTransfer(_ torrentID: String) -> Bool {
        torrentID.hasPrefix("qa-") && knowsHash(String(torrentID.dropFirst(3)))
    }

    private nonisolated func knowsHash(_ hash: String) -> Bool {
        hash == fixture.hash || fixture.file(for: hash) != nil
    }
    private var streamRequestCountsByHash: [String: Int] = [:]

    init(fixture: QADebridFixture) {
        self.serviceType = fixture.serviceType
        self.fixture = fixture
    }

    func validateToken() async throws -> Bool { true }

    func getAccountInfo() async throws -> DebridAccountInfo {
        DebridAccountInfo(username: "qa-fixture", email: nil, premiumExpiry: nil, isPremium: true)
    }

    func checkCache(hashes: [String]) async throws -> [String: CacheStatus] {
        hashes.reduce(into: [String: CacheStatus]()) { result, hash in
            let normalizedHash = DebridHashValidator.normalizedInfoHash(hash)
            let lookupKey = normalizedHash ?? hash.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if normalizedHash == fixture.hash {
                result[lookupKey] = .cached(fileId: nil, fileName: fixture.fileName, fileSize: nil)
            } else if let normalizedHash, let file = fixture.file(for: normalizedHash) {
                result[lookupKey] = .cached(fileId: nil, fileName: file.fileName, fileSize: nil)
            } else {
                result[lookupKey] = .notCached
            }
        }
    }

    func addMagnet(hash: String) async throws -> String {
        let normalizedHash = try DebridHashValidator.validatedInfoHash(hash)
        // A valid hash the fixture doesn't hold is a version the service
        // doesn't have ready, as a real provider would report it; not an
        // invalid hash (Turn AB).
        guard knowsHash(normalizedHash) else {
            throw DebridError.fileNotReady("This version isn’t on the debrid service yet.")
        }

        let torrentId = "qa-\(normalizedHash)"
        torrentHashesByID[torrentId] = normalizedHash
        return torrentId
    }

    func selectFiles(torrentId: String, fileIds: [Int]) async throws {}

    /// Each hash holds one file. Choose it for an episode only if its name
    /// claims that episode, with the matcher the provider services use
    /// (batch 50: without this every episode was refused).
    func selectMatchingEpisodeFile(torrentId: String, seasonNumber: Int, episodeNumber: Int,
                                   resolvedFileNameHint: String?, resolvedFileSizeHint: Int64?) async throws -> Bool {
        guard let hash = torrentHashesByID[torrentId], knowsHash(hash) else {
            throw DebridError.torrentNotFound(torrentId)
        }
        let name = fixture.file(for: hash)?.fileName ?? fixture.fileName
        switch EpisodeTokenMatcher.fileClaim(title: name, season: seasonNumber, episode: episodeNumber) {
        case .standalone, .bundle, .episodeOnly: return true
        case .unlabeled, .conflicts: return false
        }
    }

    func getStreamURL(torrentId: String) async throws -> StreamInfo {
        guard let hash = torrentHashesByID[torrentId], knowsHash(hash) else {
            throw DebridError.torrentNotFound(torrentId)
        }

        let streamURL: URL
        let fileName: String
        if let file = fixture.file(for: hash) {
            // Each further hash keeps its own link and name.
            streamURL = file.streamURL
            fileName = file.fileName
        } else if !fixture.moreFiles.isEmpty {
            // With further hashes the links are theirs: the first hash keeps the first.
            streamURL = fixture.streamURLs[0]
            fileName = fixture.fileName
        } else {
            let requestCount = streamRequestCountsByHash[hash, default: 0]
            streamRequestCountsByHash[hash] = requestCount + 1
            streamURL = fixture.streamURLs[min(requestCount, fixture.streamURLs.count - 1)]
            fileName = fixture.fileName
        }

        return StreamInfo(
            streamURL: streamURL,
            quality: VideoQuality.parse(from: fileName),
            codec: VideoCodec.parse(from: fileName),
            audio: AudioFormat.parse(from: fileName),
            source: SourceType.parse(from: fileName),
            hdr: HDRFormat.parse(from: fileName),
            fileName: fileName,
            sizeBytes: nil,
            debridService: serviceType.rawValue
        )
    }

    func unrestrict(link: String) async throws -> URL {
        guard let url = URL(string: link) else {
            throw DebridError.networkError("Invalid QA fixture URL")
        }
        return url
    }
}

/// Resume reopens the fixture's own transfer, as Real-Debrid and TorBox
/// reopen theirs (batch 48, J38). Only the fixture's hashes, each with its own transfer.
extension QADebridService: DebridReadyTransferProviding {
    func getReadyStream(for reference: DebridReadyTransferReference) async throws -> StreamInfo {
        let transfer = "qa-\(reference.hash)"
        guard reference.service == serviceType, knowsHash(reference.hash), reference.torrentID == transfer else {
            throw DebridError.torrentNotFound(reference.torrentID)
        }
        torrentHashesByID[transfer] = reference.hash
        return try await getStreamURL(torrentId: transfer)
    }
}

#if DEBUG && targetEnvironment(simulator)
private struct QACloudDebridService: DebridCloudTransferProviding {
    private static let transferID = "92041"
    let fixture: QADebridFixture
    var serviceType: DebridServiceType { fixture.serviceType }

    func validateToken() async throws -> Bool { isCloudFixture }
    func getAccountInfo() async throws -> DebridAccountInfo {
        .init(username: "quiet-cloud-fixture", email: nil, premiumExpiry: nil, isPremium: true)
    }
    func checkCache(hashes: [String]) async throws -> [String: CacheStatus] { throw unexpectedOperation() }
    func addMagnet(hash: String) async throws -> String { throw unexpectedOperation() }
    func selectFiles(torrentId: String, fileIds: [Int]) async throws { throw unexpectedOperation() }
    func cleanupRemoteTransfer(torrentId: String) async throws { throw unexpectedOperation() }
    func getStreamURL(torrentId: String) async throws -> StreamInfo { throw unexpectedOperation() }
    func unrestrict(link: String) async throws -> URL { throw unexpectedOperation() }

    private func unexpectedOperation() -> DebridCloudTransferError {
        PlaybackTrace.emit("QA cloud unexpected provider operation")
        return .fileUnavailable
    }

    private var isCloudFixture: Bool {
        FunctionalSimulatorQA.verifiesCloudPlaybackReturn && fixture.serviceType == .torBox
            && fixture.streamURLs.count == 2 && fixture.streamURLs.allSatisfy(\.isFileURL)
    }

    private func cloudFixtureTransfer() throws -> DebridCloudTransfer {
        try DebridCloudTransfer(id: Self.transferID, title: "Harbor Shorts", sizeBytes: nil,
                               status: .finished, fraction: 1, hash: fixture.hash)
    }

    func cloudTransfers(offset: Int) async throws -> DebridCloudTransferPage {
        guard isCloudFixture, offset == 0 else { throw DebridCloudTransferError.invalidPage }
        PlaybackTrace.emit("QA cloud list transfer page")
        return try DebridCloudTransferPage(transfers: [cloudFixtureTransfer()], offset: offset)
    }

    func cloudVideoFiles(in transfer: DebridCloudTransfer) async throws -> [DebridCloudVideoFile] {
        guard isCloudFixture, transfer == (try cloudFixtureTransfer()) else {
            throw DebridCloudTransferError.transferChanged
        }
        PlaybackTrace.emit("QA cloud read file list")
        return cloudFixtureChoices()
    }

    func getReadyStream(for reference: DebridReadyTransferReference) async throws -> StreamInfo {
        let choices = cloudFixtureChoices()
        guard isCloudFixture, let index = choices.firstIndex(where: { $0.reference == reference }) else {
            throw DebridCloudTransferError.fileUnavailable
        }
        PlaybackTrace.emit("QA cloud exact file issued id=\(choices[index].id)")
        return StreamInfo(streamURL: fixture.streamURLs[index], quality: .hd1080p, codec: .h264,
                          audio: .unknown, source: .unknown, hdr: .sdr, fileName: choices[index].name,
                          sizeBytes: nil, debridService: serviceType.rawValue)
    }

    private func cloudFixtureChoices() -> [DebridCloudVideoFile] {
        DebridCloudVideoFile.choices(in: [
            .init(id: 41, path: "Northern Cut.mp4", matchName: "Northern Cut.mp4", size: nil),
            .init(id: 73, path: "Southern Cut.mp4", matchName: "Southern Cut.mp4", size: nil)
        ], service: serviceType, torrentID: Self.transferID, hash: fixture.hash)
    }
}
#endif

actor DebridManager {
    private struct SecretValueSnapshot: Sendable {
        let key: String
        let value: String?
    }

    private static let logger = Logger(subsystem: "com.vpstudio", category: "debrid-manager")
    private static let qaDebridFixtureProvider = QADebridFixtureProvider()
    private let database: DatabaseManager
    private let secretStore: any SecretStore
    private let mutationGate: DataMutationGate?
    private let mutationGeneration: UInt64?
    private let serviceFactory: DebridServiceFactory
    private let resolveStreamMaxAttempts: Int
    private let resolveStreamInitialDelayNanoseconds: UInt64
    private let resolveStreamMaxDelayNanoseconds: UInt64
    private var services: [DebridServiceType: any DebridServiceProtocol] = [:]
    private var servicePriority: [DebridServiceType: Int] = [:]
    private var hasInitialized = false
    private var acceptsWork = true
    private var lifecycleGeneration: UInt64 = 0

    private static func sanitizedErrorDescription(_ error: Error) -> String {
        IndexerLogSanitizer.redactedErrorMessage(error)
    }

    init(
        database: DatabaseManager,
        secretStore: any SecretStore,
        mutationGate: DataMutationGate? = nil,
        mutationGeneration: UInt64? = nil,
        serviceFactory: @escaping DebridServiceFactory = DebridManager.liveServiceFactory,
        resolveStreamMaxAttempts: Int = 30,
        resolveStreamInitialDelayNanoseconds: UInt64 = 500_000_000,
        resolveStreamMaxDelayNanoseconds: UInt64 = 5_000_000_000
    ) {
        self.database = database
        self.secretStore = secretStore
        self.mutationGate = mutationGate
        self.mutationGeneration = mutationGeneration
        self.serviceFactory = serviceFactory
        self.resolveStreamMaxAttempts = max(1, resolveStreamMaxAttempts)
        self.resolveStreamInitialDelayNanoseconds = resolveStreamInitialDelayNanoseconds
        self.resolveStreamMaxDelayNanoseconds = resolveStreamMaxDelayNanoseconds
    }

    func initialize() async throws {
        try await requireCurrentLifecycle()
        var newServices: [DebridServiceType: any DebridServiceProtocol] = [:]
        var newPriority: [DebridServiceType: Int] = [:]

        let configs = try await database.fetchDebridConfigs()
        try await requireCurrentLifecycle()
        for config in configs {
            guard config.supportsSharedMagnetResolveFlow else { continue }
            do {
                guard let token = try await resolveToken(for: config) else { continue }
                let service = serviceFactory(config.serviceType, token)
                newServices[config.serviceType] = service
                newPriority[config.serviceType] = config.priority
            } catch {
                let sanitizedError = Self.sanitizedErrorDescription(error)
                Self.logger.error("Failed to initialize \(config.serviceType.rawValue, privacy: .public) debrid service: \(sanitizedError, privacy: .private)")
            }
        }

        // Swap atomically after all configs are resolved successfully.
        try await requireCurrentLifecycle()
        services = newServices
        servicePriority = newPriority
        hasInitialized = true
    }

    func getService(_ type: DebridServiceType) -> (any DebridServiceProtocol)? {
        services[type]
    }

    /// More than one saved account can use the same provider. Cloud browsing
    /// binds the chosen configuration, not the streaming manager's type slot.
    func cloudTransferConnection(for account: DebridCloudTransferAccount) async throws -> DebridCloudTransferConnection {
        try await requireCurrentLifecycle()
        guard let config = try await database.fetchAllDebridConfigs().first(where: { $0.id == account.id }),
              DebridCloudTransferAccount(config: config) == account,
              let token = try await config.resolvedToken(using: secretStore),
              let provider = serviceFactory(account.service, token) as? any DebridCloudTransferProviding,
              provider.serviceType == account.service else { throw DebridCloudTransferError.disconnected }
        try Task.checkCancellation()
        try await requireCurrentLifecycle()
        return DebridCloudTransferConnection(account: account, token: token, provider: provider)
    }

    func confirmCloudFileBrowser(_ browser: DebridCloudFileBrowser) async throws -> DebridCloudTransferConnection {
        let connection = try await cloudTransferConnection(for: browser.identity.account)
        guard connection.identity == browser.identity else { throw DebridCloudTransferError.changedAccount }
        return connection
    }

    func cloudVideoFiles(for browser: DebridCloudFileBrowser) async throws -> [DebridCloudVideoFile] {
        let connection = try await confirmCloudFileBrowser(browser)
        let files = try await connection.provider.cloudVideoFiles(in: browser.transfer)
        _ = try await confirmCloudFileBrowser(browser)
        return files
    }

    func removeCloudTransfer(_ request: DebridCloudRemovalRequest,
                             confirmBatchOwnership: (@Sendable () async throws -> Void)? = nil) async throws {
        let generation = try await captureCurrentLifecycle()
        let connection = try await cloudTransferConnection(for: request.identity.account)
        guard connection.identity == request.identity else { throw DebridCloudTransferError.changedAccount }
        guard let provider = connection.provider as? any DebridCloudTransferRemoving else {
            throw DebridCloudTransferError.removalUnavailable
        }
        try await provider.removeCloudTransfer(request.transfer) {
            // A token/config may change while the provider detail read waits.
            // Do not hand the destructive request to a replacement account.
            let latest = try await self.cloudTransferConnection(for: request.identity.account)
            guard latest.identity == request.identity else { throw DebridCloudTransferError.changedAccount }
            try await self.requireCurrentLifecycle(generation: generation)
            try await confirmBatchOwnership?()
            try Task.checkCancellation()
        }
    }

    func cloudPlaybackRequest(for file: DebridCloudVideoFile, in browser: DebridCloudFileBrowser) async throws -> PlayerSessionRequest {
        let reference = file.reference
        guard browser.transfer.canBrowseVideoFiles, reference.torrentID == browser.transfer.id, reference.fileID == file.id,
              browser.transfer.hash == reference.hash, reference.service == browser.identity.account.service else {
            throw DebridCloudTransferError.fileUnavailable
        }
        let connection = try await confirmCloudFileBrowser(browser)
        try Task.checkCancellation()
        let stream = try await connection.provider.getReadyStream(for: reference)
        _ = try await confirmCloudFileBrowser(browser)
        try Task.checkCancellation()
        guard stream.debridService == reference.service.rawValue,
              reference.matches(fileName: stream.fileName, size: stream.sizeBytes),
              stream.recoveryContext == nil, PlayerStreamURLPolicy.isLaunchable(stream) else {
            throw DebridCloudTransferError.fileUnavailable
        }
        // Do not hand this account-owned transfer to catalog recovery or
        // cleanup. The ephemeral request carries only the already minted URL.
        var request = PlayerSessionRequest(stream: stream.markingTrustedDebridDirectURL().confirmingDebridFile(reference),
            mediaTitle: file.name, mediaId: "cloud-file-\(UUID().uuidString)")
        request.playbackScope = .cloudTransfer
        return request
    }

    func availableServices() -> [DebridServiceType] {
        Array(services.keys).sorted { $0.rawValue < $1.rawValue }
    }

    /// Persists one configuration and its token in the same reset-drained
    /// mutation permit. The token is stored only under the config-owned key.
    @discardableResult
    func persistConfiguration(
        _ config: DebridConfig,
        token: String? = nil
    ) async throws -> DebridConfig {
        let persisted = try await persistConfigurations(
            [config],
            tokenOverrides: token.map { [config.id: $0] } ?? [:]
        )
        guard let first = persisted.first else { throw CancellationError() }
        return first
    }

    /// Persists a batch with compensating rollback for both Keychain and DB rows.
    /// This is the settings/onboarding write API; callers should not split the
    /// secret and database operations themselves.
    @discardableResult
    func persistConfigurations(
        _ configs: [DebridConfig],
        tokenOverrides: [String: String] = [:]
    ) async throws -> [DebridConfig] {
        try await requireCurrentLifecycle()
        let inputs = configs
        let overrides = tokenOverrides

        return try await withMutationPermit {
            let originals = try await self.database.fetchAllDebridConfigs()
            let originalByID = Dictionary(uniqueKeysWithValues: originals.map { ($0.id, $0) })
            let inputIDs = Set(inputs.map(\.id))
            var snapshots: [SecretValueSnapshot] = []
            var persisted: [DebridConfig] = []
            persisted.reserveCapacity(inputs.count)

            var keysToSnapshot = Set(inputs.map(\.secretKey))
            var candidateLegacyKeysToDelete = Set<String>()
            for input in inputs {
                let inputLegacyKey = SecretKey.debridToken(service: input.serviceType)
                if SecretReference.decode(input.apiTokenRef) == inputLegacyKey,
                   inputLegacyKey != input.secretKey {
                    candidateLegacyKeysToDelete.insert(inputLegacyKey)
                }
                if let original = originalByID[input.id] {
                    keysToSnapshot.insert(original.secretKey)
                    let originalLegacyKey = SecretKey.debridToken(service: original.serviceType)
                    if SecretReference.decode(original.apiTokenRef) == originalLegacyKey,
                       originalLegacyKey != original.secretKey {
                        candidateLegacyKeysToDelete.insert(originalLegacyKey)
                    }
                }
            }
            // A legacy service-wide key can still back another configuration
            // that is not part of this commit. Keep it until every referencing
            // row is migrated, otherwise editing one config could break another.
            let legacyKeysToDelete = candidateLegacyKeysToDelete.filter { legacyKey in
                !originals.contains { original in
                    !inputIDs.contains(original.id)
                        && SecretReference.decode(original.apiTokenRef) == legacyKey
                }
            }
            keysToSnapshot.formUnion(legacyKeysToDelete)
            for key in keysToSnapshot {
                snapshots.append(SecretValueSnapshot(
                    key: key,
                    value: try await self.secretStore.getSecret(for: key)
                ))
            }

            let change = SecretChange(database: self.database, store: self.secretStore)
            do {
                for input in inputs {
                    let canonicalKey = input.secretKey

                    let storedValue = (overrides[input.id] ?? input.apiTokenRef)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    var copy = input

                    if storedValue.isEmpty {
                        copy.apiTokenRef = ""
                        try await self.secretStore.deleteSecret(for: canonicalKey)
                    } else {
                        let token: String
                        if let referencedKey = SecretReference.decode(storedValue) {
                            let legacyKey = SecretKey.debridToken(service: input.serviceType)
                            guard referencedKey == canonicalKey || referencedKey == legacyKey else {
                                throw SecretReferenceBindingError.mismatchedConfigurationReference
                            }
                            guard let resolved = try await change.getSecret(for: referencedKey) else {
                                throw SecretStoreError.invalidSecretData
                            }
                            token = resolved
                        } else {
                            token = storedValue
                        }

                        try await change.setSecret(token, for: canonicalKey)
                        copy.apiTokenRef = SecretReference.encode(key: canonicalKey)
                    }

                    try await self.database.saveDebridConfig(copy)
                    persisted.append(copy)
                }

                for input in inputs {
                    if let original = originalByID[input.id], original.secretKey != input.secretKey {
                        try await self.secretStore.deleteSecret(for: original.secretKey)
                    }
                }
                for legacyKey in legacyKeysToDelete {
                    try await self.secretStore.deleteSecret(for: legacyKey)
                }
                try await change.commit()
                return persisted
            } catch {
                var rollback = Rollback()
                await rollback.step { try await change.undo() }
                for input in inputs {
                    let original = originalByID[input.id]
                    await rollback.step {
                        guard try await self.database.fetchAllDebridConfigs().first(where: { $0.id == input.id }) != original else { return }
                        if let original { try await self.database.saveDebridConfig(original) }
                        else { try await self.database.deleteDebridConfig(id: input.id) }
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

    /// Deletes a config and its owned secret as one rollback-capable commit.
    func deleteConfiguration(id: String) async throws {
        try await requireCurrentLifecycle()
        try await withMutationPermit {
            let original = try await self.database.fetchAllDebridConfigs().first { $0.id == id }
            guard let original else { return }
            let canonicalKey = original.secretKey
            let canonicalValue = try await self.secretStore.getSecret(for: canonicalKey)
            let referencedKey = SecretReference.decode(original.apiTokenRef)
            if let referencedKey {
                let legacyKey = SecretKey.debridToken(service: original.serviceType)
                guard referencedKey == canonicalKey || referencedKey == legacyKey else {
                    throw SecretReferenceBindingError.mismatchedConfigurationReference
                }
            }
            let referencedValue = if let referencedKey, referencedKey != canonicalKey {
                try await self.secretStore.getSecret(for: referencedKey)
            } else {
                Optional<String>.none
            }

            do {
                try await self.database.deleteDebridConfig(id: id)
                try await self.secretStore.deleteSecret(for: canonicalKey)
                if let referencedKey, referencedKey != canonicalKey {
                    let stillReferenced = try await self.database.fetchAllDebridConfigs().contains { config in
                        SecretReference.decode(config.apiTokenRef) == referencedKey
                    }
                    if !stillReferenced {
                        try await self.secretStore.deleteSecret(for: referencedKey)
                    }
                }
            } catch {
                var rollback = Rollback()
                await rollback.step { try await self.database.saveDebridConfig(original) }
                if let canonicalValue {
                    await rollback.step { try await self.secretStore.setSecret(canonicalValue, for: canonicalKey) }
                }
                if let referencedKey, referencedKey != canonicalKey, let referencedValue {
                    await rollback.step { try await self.secretStore.setSecret(referencedValue, for: referencedKey) }
                }
                throw rollback.error(after: error)
            }
        }
    }

    /// Resolves a token using the same strict config-to-secret binding as manager
    /// initialization. Legacy storage is migrated through the gated API.
    func token(for config: DebridConfig) async throws -> String? {
        try await requireCurrentLifecycle()
        return try await resolveToken(for: config)
    }

    func checkCacheAcrossServices(hashes: [String]) async throws -> [String: (CacheStatus, DebridServiceType)] {
        try await checkCacheAcrossServices(hashes: hashes, onCachedBatch: nil)
    }

    private enum CacheProbeEvent: Sendable {
        case allowBackup
        case reply(providerIndex: Int, requested: Set<String>, result: Result<[String: CacheStatus], Error>)
    }

    /// Deliver confirmed hits as each provider batch returns. Give the
    /// preferred provider a head start, but don't make a foreground search
    /// wait out its network timeout before checking for another ready copy.
    func checkCacheAcrossServices(
        hashes: [String], onCachedBatch: PlaybackSourceCacheBatchHandler?
    ) async throws -> PlaybackSourceCacheResults {
        try Task.checkCancellation()
        try await ensureServicesInitializedIfNeeded()
        let lifecycle = try await captureCurrentLifecycle()

        let normalizedHashes = Self.normalizedCacheHashes(
            hashes.compactMap(DebridHashValidator.normalizedInfoHash)
        )
        let orderedServices = orderedServiceTypes()
        guard !orderedServices.isEmpty else { return [:] }
        let cacheBatchSize = 48

        var results: [String: (CacheStatus, DebridServiceType)] = [:]
        var unconfirmedHashes = Set<String>()
        var firstFailure: (providerIndex: Int, error: Error)?
        var firstSuccess: Int?

        for batch in Self.chunked(normalizedHashes, size: cacheBatchSize) {
            try await withThrowingTaskGroup(of: CacheProbeEvent.self) { group in
                var pending = Set(batch)
                var nextProvider = 0
                var active = 0
                var parallelism = 1
                if onCachedBatch != nil, orderedServices.count > 1 {
                    group.addTask {
                        try await Task.sleep(for: .milliseconds(450))
                        return .allowBackup
                    }
                }

                while !pending.isEmpty {
                    while active < parallelism, nextProvider < orderedServices.count {
                        try await requireCurrentLifecycle(generation: lifecycle)
                        try Task.checkCancellation()
                        let index = nextProvider
                        nextProvider += 1
                        guard let service = services[orderedServices[index]] else { continue }
                        let hashes = batch.filter { pending.contains($0) }
                        active += 1
                        group.addTask {
                            let result: Result<[String: CacheStatus], Error>
                            do {
                                try Task.checkCancellation()
                                result = .success(try await service.checkCache(hashes: hashes))
                            } catch {
                                result = .failure(error)
                            }
                            return .reply(providerIndex: index, requested: Set(hashes), result: result)
                        }
                    }
                    guard active > 0, let event = try await group.next() else { break }
                    try await requireCurrentLifecycle(generation: lifecycle)
                    try Task.checkCancellation()
                    guard case let .reply(index, requested, result) = event else {
                        parallelism = 2
                        continue
                    }
                    active -= 1
                    let serviceType = orderedServices[index]
                    switch result {
                    case .success(let cacheResult):
                        firstSuccess = min(firstSuccess ?? index, index)
                        var confirmedMisses = Set<String>()
                        var hits: PlaybackSourceCacheResults = [:]
                        for (hash, status) in cacheResult {
                            guard let normalized = DebridHashValidator.normalizedInfoHash(hash),
                                  requested.contains(normalized), pending.contains(normalized) else { continue }
                            if case .cached = status {
                                let hit = (status, serviceType)
                                results[normalized] = hit
                                hits[normalized] = hit
                                // Keep the first published route for this search
                                // even if a higher-priority reply arrives later.
                                pending.remove(normalized)
                            } else if status == .notCached {
                                confirmedMisses.insert(normalized)
                            }
                        }
                        unconfirmedHashes.formUnion(requested.subtracting(confirmedMisses).subtracting(hits.keys))
                        if !hits.isEmpty { await onCachedBatch?(hits) }
                    case .failure(let error):
                        if index < (firstFailure?.providerIndex ?? Int.max) { firstFailure = (index, error) }
                        unconfirmedHashes.formUnion(requested)
                        let sanitizedError = Self.sanitizedErrorDescription(error)
                        Self.logger.error("Cache check failed for \(serviceType.rawValue, privacy: .public): \(sanitizedError, privacy: .private)")
                    }
                }
                group.cancelAll()
            }
        }

        try await requireCurrentLifecycle(generation: lifecycle)
        try Task.checkCancellation()
        if firstSuccess == nil, let firstFailure { throw firstFailure.error }

        let fallback = cacheFallbackService(
            firstSuccessfulService: firstSuccess.map { orderedServices[$0] },
            orderedServices: orderedServices,
            firstFailure: firstFailure?.error
        )
        let fallbackService = fallback.service
        for hash in normalizedHashes where results[hash] == nil {
            results[hash] = (unconfirmedHashes.contains(hash) ? .unknown : .notCached, fallbackService)
        }

        return results
    }

    func resolveStream(
        hash: String,
        preferredService: DebridServiceType? = nil,
        magnetURI: String? = nil,
        seasonNumber: Int? = nil,
        episodeNumber: Int? = nil
    ) async throws -> StreamInfo {
        return try await resolveStream(
            hash: hash,
            preferredService: preferredService,
            magnetURI: magnetURI,
            seasonNumber: seasonNumber,
            episodeNumber: episodeNumber,
            resolvedFileNameHint: nil,
            resolvedFileSizeHint: nil
        )
    }

    func resolveInstantStream(
        hash: String,
        preferredService: DebridServiceType?,
        magnetURI: String?,
        seasonNumber: Int?,
        episodeNumber: Int?
    ) async throws -> StreamInfo {
        try await resolveInstantStream(hash: hash, preferredService: preferredService, magnetURI: magnetURI,
            seasonNumber: seasonNumber, episodeNumber: episodeNumber, preferringReadyFile: nil)
    }

    func resolveInstantStream(
        hash: String,
        preferredService: DebridServiceType?,
        magnetURI: String?,
        seasonNumber: Int?,
        episodeNumber: Int?,
        preferringReadyFile: (@MainActor @Sendable (StreamInfo) -> Bool)?
    ) async throws -> StreamInfo {
        try await resolveStream(hash: hash, preferredService: preferredService, magnetURI: magnetURI,
            seasonNumber: seasonNumber, episodeNumber: episodeNumber,
            resolvedFileNameHint: nil, resolvedFileSizeHint: nil, instantOnly: true, preferringReadyFile: preferringReadyFile)
    }

    /// A concurrent backup may recheck the provider that reported the hit,
    /// but must not fail over to other providers or wait for a transfer.
    func resolveConfirmedInstantStream(
        hash: String, service: DebridServiceType, magnetURI: String?,
        seasonNumber: Int?, episodeNumber: Int?
    ) async throws -> StreamInfo {
        try Task.checkCancellation()
        try await ensureServicesInitializedIfNeeded()
        let lifecycle = try await captureCurrentLifecycle()
        return try await resolveStreamForServices(hash: hash, candidateServices: [service],
            magnetURI: magnetURI, seasonNumber: seasonNumber, episodeNumber: episodeNumber,
            instantOnly: true, lifecycle: lifecycle)
    }

    func resolveStream(from context: StreamRecoveryContext) async throws -> StreamInfo {
        if context.reuseExistingTransferOnly == true {
            return try await resumeExistingStream(from: context)
        }
        try Task.checkCancellation()
        try await ensureServicesInitializedIfNeeded()
        let lifecycle = try await captureCurrentLifecycle()
        try Task.checkCancellation()
        await cleanupRemoteTransfer(using: context, lifecycle: lifecycle)
        try await requireCurrentLifecycle(generation: lifecycle)
        try Task.checkCancellation()
        let preferredService = context.resolvedDebridService
            .flatMap(DebridServiceType.init(rawValue:))
            ?? context.preferredService
        return try await resolveStream(
            hash: context.infoHash,
            preferredService: preferredService,
            magnetURI: context.magnetURI,
            seasonNumber: context.mediaType == .series
                ? YAWFEpisodeGuide.sequelSeason(mediaID: context.mediaID, season: context.seasonNumber) ?? context.seasonNumber
                : context.seasonNumber,
            episodeNumber: context.episodeNumber,
            resolvedFileNameHint: context.resolvedFileName,
            resolvedFileSizeHint: context.resolvedFileSizeBytes
        )
    }

    func resumeExistingStream(from context: StreamRecoveryContext) async throws -> StreamInfo {
        try Task.checkCancellation()
        guard let reference = DebridReadyTransferReference(context: context),
              let borrowed = context.borrowingReadyTransfer(mediaID: nil, mediaType: nil) else {
            throw DebridReadyTransferReference.unavailable(because: "no ready reference")
        }
        try await ensureServicesInitializedIfNeeded()
        let lifecycle = try await captureCurrentLifecycle()
        guard let service = services[reference.service] as? any DebridReadyTransferProviding else {
            throw DebridReadyTransferReference.unavailable(because: "provider not configured")
        }
        try Task.checkCancellation()
        let stream = try await service.getReadyStream(for: reference)
        try await requireCurrentLifecycle(generation: lifecycle)
        try Task.checkCancellation()
        guard stream.debridService == reference.service.rawValue,
              reference.matches(fileName: stream.fileName, size: stream.sizeBytes) else {
            throw DebridReadyTransferReference.unavailable(because: "renewed file differs")
        }
        // The same boundary as the first resolve, including its one QA
        // allowance (the fixture service's own configured link, DEBUG QA launch).
        return try Self.validatedRemoteStream(stream, from: service, errorMessage: "Invalid saved stream URL")
            .withRecoveryContext(borrowed)
            .confirmingDebridFile(reference)
    }

    func unrestrict(link: String, serviceType: DebridServiceType) async throws -> StreamInfo {
        try await ensureServicesInitializedIfNeeded()
        let lifecycle = try await captureCurrentLifecycle()
        guard let service = services[serviceType] else {
            throw DebridError.networkError("\(serviceType.displayName) is not configured. Add it in Settings > Debrid Services.")
        }

        let remoteURL = try await service.unrestrict(link: link)
        try await requireCurrentLifecycle(generation: lifecycle)
        let streamURL = try DebridRemoteStreamURLPolicy.validatedURL(
            remoteURL,
            errorMessage: "Invalid unrestrict URL"
        )
        let fileName = Self.fileName(for: streamURL, fallbackLink: link)
        return StreamInfo(
            streamURL: streamURL,
            quality: VideoQuality.parse(from: fileName),
            codec: VideoCodec.parse(from: fileName),
            audio: AudioFormat.parse(from: fileName),
            source: SourceType.parse(from: fileName),
            hdr: HDRFormat.parse(from: fileName),
            fileName: fileName,
            sizeBytes: nil,
            debridService: serviceType.rawValue
        )
    }

    func cacheFallbackService(
        firstSuccessfulService: DebridServiceType?,
        orderedServices: [DebridServiceType],
        firstFailure: Error?
    ) -> (service: DebridServiceType, status: CacheStatus) {
        let fallbackService: DebridServiceType
        if let firstSuccessfulService {
            fallbackService = firstSuccessfulService
        } else if let firstOrderedService = orderedServices.first {
            fallbackService = firstOrderedService
        } else {
            fallbackService = .realDebrid
        }
        let unresolvedStatus: CacheStatus = firstFailure == nil ? .notCached : .unknown
        return (service: fallbackService, status: unresolvedStatus)
    }

    private func resolveStream(
        hash: String,
        preferredService: DebridServiceType? = nil,
        magnetURI: String?,
        seasonNumber: Int? = nil,
        episodeNumber: Int? = nil,
        resolvedFileNameHint: String?,
        resolvedFileSizeHint: Int64?,
        instantOnly: Bool = false,
        preferringReadyFile: (@MainActor @Sendable (StreamInfo) -> Bool)? = nil
    ) async throws -> StreamInfo {
        try Task.checkCancellation()
        try await ensureServicesInitializedIfNeeded()
        let lifecycle = try await captureCurrentLifecycle()
        try Task.checkCancellation()

        let candidateServices = orderedServiceTypes(preferredService: preferredService)
        guard !candidateServices.isEmpty else {
            throw DebridError.networkError("No debrid services configured. Add one in Settings > Debrid Services.")
        }

        return try await resolveStreamForServices(
            hash: hash,
            candidateServices: candidateServices,
            magnetURI: magnetURI,
            seasonNumber: seasonNumber,
            episodeNumber: episodeNumber,
            resolvedFileNameHint: resolvedFileNameHint,
            resolvedFileSizeHint: resolvedFileSizeHint,
            instantOnly: instantOnly,
            preferringReadyFile: preferringReadyFile,
            lifecycle: lifecycle
        )
    }

    private func resolveStreamForServices(
        hash: String,
        candidateServices: [DebridServiceType],
        magnetURI: String?,
        seasonNumber: Int? = nil,
        episodeNumber: Int? = nil,
        resolvedFileNameHint: String? = nil,
        resolvedFileSizeHint: Int64? = nil,
        instantOnly: Bool = false,
        preferringReadyFile: (@MainActor @Sendable (StreamInfo) -> Bool)? = nil,
        lifecycle suppliedLifecycle: UInt64? = nil
    ) async throws -> StreamInfo {
        guard !candidateServices.isEmpty else {
            throw DebridError.networkError("No debrid services configured. Add one in Settings > Debrid Services.")
        }

        let lifecycle: UInt64
        if let suppliedLifecycle {
            try await requireCurrentLifecycle(generation: suppliedLifecycle)
            lifecycle = suppliedLifecycle
        } else {
            lifecycle = try await captureCurrentLifecycle()
        }

        var firstFailure: Error?
        var firstNonPreferredFile: StreamInfo?
        for serviceType in candidateServices {
            try Task.checkCancellation()
            try await requireCurrentLifecycle(generation: lifecycle)
            guard let service = services[serviceType] else { continue }
            if let firstNonPreferredFile, let preferringReadyFile,
               await preferringReadyFile(firstNonPreferredFile) {
                try Task.checkCancellation()
                try await requireCurrentLifecycle(generation: lifecycle)
                return firstNonPreferredFile
            }

            let stream: StreamInfo
            do {
                stream = try await resolveStream(
                    using: service,
                    hash: hash,
                    magnetURI: magnetURI,
                    seasonNumber: seasonNumber,
                    episodeNumber: episodeNumber,
                    resolvedFileNameHint: resolvedFileNameHint,
                    resolvedFileSizeHint: resolvedFileSizeHint,
                    instantOnly: instantOnly,
                    lifecycle: lifecycle
                )
            } catch {
                try await requireCurrentLifecycle(generation: lifecycle)
                if !shouldFailover(from: error) {
                    throw error
                }

                firstFailure = firstFailure ?? error
                let sanitizedError = Self.sanitizedErrorDescription(error)
                Self.logger.error("Stream resolve failed for \(serviceType.rawValue, privacy: .public): \(sanitizedError, privacy: .private)")
                continue
            }

            guard let preferringReadyFile else { return stream }
            // Preserve the original reply for the caller's refusal message if
            // no other provider can deliver a suitable ready file. The usual
            // cache/one-shot guards still apply to every alternate provider.
            if let firstNonPreferredFile, await preferringReadyFile(firstNonPreferredFile) {
                try Task.checkCancellation()
                try await requireCurrentLifecycle(generation: lifecycle)
                return firstNonPreferredFile
            }
            let preferred = await preferringReadyFile(stream)
            try Task.checkCancellation()
            try await requireCurrentLifecycle(generation: lifecycle)
            if preferred { return stream }
            firstNonPreferredFile = firstNonPreferredFile ?? stream
        }

        try Task.checkCancellation()
        try await requireCurrentLifecycle(generation: lifecycle)
        if let firstNonPreferredFile { return firstNonPreferredFile }
        if let firstFailure {
            throw firstFailure
        }

        throw DebridError.networkError("No debrid services configured. Add one in Settings > Debrid Services.")
    }

#if DEBUG
    func _testCacheFallbackService(
        firstSuccessfulService: DebridServiceType? = nil,
        orderedServices: [DebridServiceType],
        hasFirstFailure: Bool = false
    ) -> (service: DebridServiceType, status: CacheStatus) {
        cacheFallbackService(
            firstSuccessfulService: firstSuccessfulService,
            orderedServices: orderedServices,
            firstFailure: hasFirstFailure ? DebridError.networkError("test") : nil
        )
    }

    func _testResolveStreamForServices(
        hash: String,
        candidateServices: [DebridServiceType],
        magnetURI: String? = nil,
        seasonNumber: Int? = nil,
        episodeNumber: Int? = nil,
        resolvedFileNameHint: String? = nil,
        resolvedFileSizeHint: Int64? = nil
    ) async throws -> StreamInfo {
        try await resolveStreamForServices(
            hash: hash,
            candidateServices: candidateServices,
            magnetURI: magnetURI,
            seasonNumber: seasonNumber,
            episodeNumber: episodeNumber,
            resolvedFileNameHint: resolvedFileNameHint,
            resolvedFileSizeHint: resolvedFileSizeHint
        )
    }
#endif

    private func resolveStream(
        using service: any DebridServiceProtocol,
        hash: String,
        magnetURI: String?,
        seasonNumber: Int?,
        episodeNumber: Int?,
        resolvedFileNameHint: String?,
        resolvedFileSizeHint: Int64?,
        instantOnly: Bool,
        lifecycle: UInt64
    ) async throws -> StreamInfo {
        let sanitizedMagnetURI = try DebridManager.sanitizedMagnetURI(hash: hash, magnetURI: magnetURI)
        try await requireCurrentLifecycle(generation: lifecycle)
        try Task.checkCancellation()
        let torrentId: String
        if instantOnly {
            guard let normalized = DebridHashValidator.normalizedInfoHash(hash) else { throw DebridError.invalidHash(hash) }
            if let guarded = service as? any DebridCachedMagnetAdding {
                torrentId = try await guarded.addCachedMagnet(hash: normalized, magnetURI: sanitizedMagnetURI)
            } else {
                // Search readiness is a hint, not authorization to add an
                // unchecked transfer on this particular provider.
                let cache = try await service.checkCache(hashes: [normalized])
                try await requireCurrentLifecycle(generation: lifecycle)
                try Task.checkCancellation()
                guard case .cached? = cache[normalized] else {
                    throw DebridError.fileNotReady("This provider did not confirm a ready copy.")
                }
                torrentId = try await service.addMagnet(hash: normalized, magnetURI: sanitizedMagnetURI)
            }
        } else {
            torrentId = try await service.addMagnet(hash: hash, magnetURI: sanitizedMagnetURI)
        }
        try await requireCurrentLifecycle(generation: lifecycle)
        let scopedLink = service as? any DebridScopedLinkProviding
        let selection: DebridLinkFileSelection
        if let seasonNumber, let episodeNumber {
            selection = .episode(season: seasonNumber, number: episodeNumber,
                                 fileNameHint: resolvedFileNameHint, fileSizeHint: resolvedFileSizeHint)
        } else {
            selection = .movie
        }
        do {
            try Task.checkCancellation()
            if scopedLink == nil {
                switch selection {
                case .episode(let season, let number, let name, let size):
                    let selected = try await service.selectMatchingEpisodeFile(torrentId: torrentId,
                        seasonNumber: season, episodeNumber: number,
                        resolvedFileNameHint: name, resolvedFileSizeHint: size)
                    try await requireCurrentLifecycle(generation: lifecycle)
                    guard selected else {
                        throw DebridError.noEpisodeFile(service: nil)
                    }
                case .movie:
                    try await service.selectFiles(torrentId: torrentId, fileIds: [])
                    try await requireCurrentLifecycle(generation: lifecycle)
                }
            }

            // Only an explicit wait/download flow polls for transfer completion.
            var delay = resolveStreamInitialDelayNanoseconds
            let maxAttempts = instantOnly ? 1 : resolveStreamMaxAttempts
            let maxDelay = resolveStreamMaxDelayNanoseconds
            for attempt in 0..<maxAttempts {
                try Task.checkCancellation()
                try await requireCurrentLifecycle(generation: lifecycle)
                do {
                    let link = if let scopedLink {
                        try await scopedLink.getStreamURL(torrentId: torrentId, selection: selection)
                    } else {
                        try await service.getStreamURL(torrentId: torrentId)
                    }
                    let stream = try Self.validatedRemoteStream(link, from: service, errorMessage: "Invalid stream URL")
                    try await requireCurrentLifecycle(generation: lifecycle)
                    return stream.withRecoveryContext(
                        StreamRecoveryContext(
                            infoHash: hash,
                            preferredService: service.serviceType,
                            // Persist only the canonical hash-derived magnet. The
                            // supplied query may contain attacker-controlled tracker,
                            // source, display-name, or credential-bearing parameters.
                            magnetURI: sanitizedMagnetURI,
                            seasonNumber: seasonNumber,
                            episodeNumber: episodeNumber,
                            torrentId: torrentId,
                            resolvedDebridService: service.serviceType.rawValue,
                            resolvedFileName: stream.fileName,
                            resolvedFileSizeBytes: stream.sizeBytes
                        )
                    )
                } catch DebridError.fileNotReady(let message) {
                    if instantOnly { throw DebridError.fileNotReady(message) }
                    try await requireCurrentLifecycle(generation: lifecycle)
                    if attempt < maxAttempts - 1 {
                        try await Task.sleep(nanoseconds: delay)
                        try await requireCurrentLifecycle(generation: lifecycle)
                        delay = min(delay * 2, maxDelay)
                    }
                }
            }

            throw DebridError.timeout
        } catch {
            // Cleanup is useful for ordinary failures, but must never begin with
            // a service/token captured before reset. An already-started provider
            // request may finish, yet no subsequent authenticated mutation is
            // admitted after lifecycle invalidation.
            // A ready-link or scoped TorBox request can return an existing provider transfer.
            // Without ownership proof, don't remove it to make failover faster.
            if !instantOnly, scopedLink == nil, await isCurrentLifecycle(generation: lifecycle) {
                await cleanupRemoteTransfer(
                    torrentId: torrentId,
                    on: service,
                    serviceType: service.serviceType,
                    reason: error,
                    lifecycle: lifecycle
                )
            }
            throw error
        }
    }

    func cleanupRemoteTransfer(from context: StreamRecoveryContext) async {
        guard context.reuseExistingTransferOnly != true else { return }
        let lifecycle: UInt64
        do {
            try await ensureServicesInitializedIfNeeded()
            lifecycle = try await captureCurrentLifecycle()
        } catch {
            return
        }
        await cleanupRemoteTransfer(using: context, lifecycle: lifecycle)
    }

    private func resolveToken(for config: DebridConfig) async throws -> String? {
        let storedRef = config.apiTokenRef.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !storedRef.isEmpty else {
            return nil
        }

        let canonicalSecretKey = config.secretKey
        let legacySecretKey = SecretKey.debridToken(service: config.serviceType)

        if let referencedSecretKey = SecretReference.decode(storedRef) {
            guard referencedSecretKey == canonicalSecretKey || referencedSecretKey == legacySecretKey else {
                throw SecretReferenceBindingError.mismatchedConfigurationReference
            }
            guard let token = try await secretStore.getSecret(for: referencedSecretKey) else {
                return nil
            }
            if referencedSecretKey != canonicalSecretKey {
                try await persistTokenMigration(
                    token: token,
                    for: config,
                    canonicalSecretKey: canonicalSecretKey,
                    legacySecretKeyToDelete: referencedSecretKey
                )
            }
            return token
        }

        try await persistTokenMigration(
            token: storedRef,
            for: config,
            canonicalSecretKey: canonicalSecretKey,
            legacySecretKeyToDelete: nil
        )
        return storedRef
    }

    private func persistTokenMigration(
        token: String,
        for config: DebridConfig,
        canonicalSecretKey: String,
        legacySecretKeyToDelete: String?
    ) async throws {
        let migratedConfig = DebridConfig(
            id: config.id,
            serviceType: config.serviceType,
            apiTokenRef: SecretReference.encode(key: canonicalSecretKey),
            isActive: config.isActive,
            priority: config.priority,
            createdAt: config.createdAt,
            updatedAt: Date()
        )
        try await withMutationPermit {
            let change = SecretChange(database: self.database, store: self.secretStore)
            do {
                try await change.setSecret(token, for: canonicalSecretKey)
                try await self.database.saveDebridConfig(migratedConfig)
                try await change.commit()
            } catch {
                var rollback = Rollback()
                await rollback.step { try await change.undo() }
                throw rollback.error(after: error)
            }

            if let legacySecretKeyToDelete,
               legacySecretKeyToDelete != canonicalSecretKey {
                // Service-wide legacy keys can back more than one historical
                // configuration. Keep the shared value until every DB row has
                // been rewritten to its config-owned reference.
                if let remainingConfigs = try? await self.database.fetchAllDebridConfigs(),
                   !remainingConfigs.contains(where: { remaining in
                       SecretReference.decode(remaining.apiTokenRef) == legacySecretKeyToDelete
                   }) {
                    try? await self.secretStore.deleteSecret(for: legacySecretKeyToDelete)
                }
            }
        }
    }

    private func ensureServicesInitializedIfNeeded() async throws {
        try await requireCurrentLifecycle()
        if !hasInitialized {
            try await initialize()
        }
    }

    /// Invalidates the manager before reset. Any admitted token migration is
    /// independently drained by DataMutationGate before the database wipe.
    func shutdown() {
        if acceptsWork {
            acceptsWork = false
            lifecycleGeneration &+= 1
        }
        hasInitialized = false
        services.removeAll()
        servicePriority.removeAll()
    }

    private func requireCurrentLifecycle() async throws {
        let generation = lifecycleGeneration
        try await requireCurrentLifecycle(generation: generation)
    }

    private func captureCurrentLifecycle() async throws -> UInt64 {
        let generation = lifecycleGeneration
        try await requireCurrentLifecycle(generation: generation)
        return generation
    }

    /// Checks both sides of the mutation-gate actor hop. Reset can re-enter this
    /// actor while the gate is being queried, so a pre-await check alone is not
    /// a lifecycle boundary.
    private func requireCurrentLifecycle(generation: UInt64) async throws {
        guard acceptsWork, lifecycleGeneration == generation else {
            throw CancellationError()
        }
        if let mutationGate, let mutationGeneration,
           !(await mutationGate.isCurrent(generation: mutationGeneration)) {
            throw DataMutationGateError.staleGeneration
        }
        guard acceptsWork, lifecycleGeneration == generation else {
            throw CancellationError()
        }
    }

    private func isCurrentLifecycle(generation: UInt64) async -> Bool {
        do {
            try await requireCurrentLifecycle(generation: generation)
            return true
        } catch {
            return false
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

    private func cleanupRemoteTransfer(
        using context: StreamRecoveryContext,
        lifecycle: UInt64
    ) async {
        guard await isCurrentLifecycle(generation: lifecycle) else { return }
        guard let torrentId = context.torrentId else { return }

        // A transfer id means something only on the account that issued it.
        // Sent to another provider it can never remove the right transfer,
        // and a matching number there would remove an unrelated one. So the
        // provider that delivered the file is the only one asked; contexts
        // saved before that was recorded name it as the preferred service.
        guard let serviceType = Self.cleanupOwner(of: context), let service = services[serviceType] else { return }
        await cleanupRemoteTransfer(
            torrentId: torrentId,
            on: service,
            serviceType: serviceType,
            reason: nil,
            lifecycle: lifecycle
        )
    }

    /// The provider whose account holds `context.torrentId`. A recorded
    /// provider is final even when it is no longer set up; the preference
    /// stands in only when no provider was recorded.
    static func cleanupOwner(of context: StreamRecoveryContext) -> DebridServiceType? {
        context.resolvedDebridService.flatMap(DebridServiceType.init(rawValue:)) ?? context.preferredService
    }

    private func cleanupRemoteTransfer(
        torrentId: String,
        on service: any DebridServiceProtocol,
        serviceType: DebridServiceType,
        reason: Error?,
        lifecycle: UInt64
    ) async {
        guard await isCurrentLifecycle(generation: lifecycle) else { return }
        do {
            try await service.cleanupRemoteTransfer(torrentId: torrentId)
        } catch {
            let sanitizedError = Self.sanitizedErrorDescription(error)
            if let reason {
                let sanitizedReason = Self.sanitizedErrorDescription(reason)
                Self.logger.error("Remote cleanup failed for \(serviceType.rawValue, privacy: .public) after \(sanitizedReason, privacy: .private): \(sanitizedError, privacy: .private)")
            } else {
                Self.logger.error("Remote cleanup failed for \(serviceType.rawValue, privacy: .public): \(sanitizedError, privacy: .private)")
            }
        }
    }

    private func orderedServiceTypes(preferredService: DebridServiceType? = nil) -> [DebridServiceType] {
        var ordered: [DebridServiceType] = []
        for serviceType in services.keys {
            let serviceTypePriority = servicePriority[serviceType] ?? Int.max
            var insertionIndex = ordered.count
            var index = 0

            while index < ordered.count {
                let other = ordered[index]
                let otherPriority = servicePriority[other] ?? Int.max

                if serviceTypePriority < otherPriority {
                    insertionIndex = index
                    break
                }

                if serviceTypePriority == otherPriority && serviceType.rawValue < other.rawValue {
                    insertionIndex = index
                    break
                }

                index += 1
            }

            ordered.insert(serviceType, at: insertionIndex)
        }

        if let preferredService, let preferredIndex = ordered.firstIndex(of: preferredService) {
            ordered.remove(at: preferredIndex)
            ordered.insert(preferredService, at: 0)
        }

        return ordered
    }

    internal static func normalizedCacheHashes(_ hashes: [String]) -> [String] {
        var orderedHashes: [String] = []
        var seen: Set<String> = []

        for hash in hashes {
            let normalized = hash.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !normalized.isEmpty, seen.insert(normalized).inserted else { continue }
            orderedHashes.append(normalized)
        }

        return orderedHashes
    }

    internal static func chunked(_ hashes: [String], size: Int) -> [[String]] {
        guard size > 0, !hashes.isEmpty else { return [] }

        var batches: [[String]] = []
        batches.reserveCapacity((hashes.count + size - 1) / size)

        var start = 0
        while start < hashes.count {
            let end = min(start + size, hashes.count)
            batches.append(Array(hashes[start..<end]))
            start = end
        }

        return batches
    }

    private static func fileName(for url: URL, fallbackLink: String) -> String {
        let streamPathName = url.lastPathComponent
        if let decodedStreamPathName = streamPathName.removingPercentEncoding,
           !decodedStreamPathName.isEmpty,
           decodedStreamPathName != "/" {
            return decodedStreamPathName
        }
        if !streamPathName.isEmpty, streamPathName != "/" {
            return streamPathName
        }

        if let fallbackURL = URL(string: fallbackLink) {
            let fallbackPathName = fallbackURL.lastPathComponent
            if let decodedFallbackPathName = fallbackPathName.removingPercentEncoding,
               !decodedFallbackPathName.isEmpty,
               decodedFallbackPathName != "/" {
                return decodedFallbackPathName
            }
            if !fallbackPathName.isEmpty, fallbackPathName != "/" {
                return fallbackPathName
            }
        }

        return "Unknown"
    }

    private static func sanitizedMagnetURI(hash: String, magnetURI: String?) throws -> String? {
        guard let magnetURI else { return nil }
        return try DebridMagnetInput.preferredMagnetURI(hash: hash, suppliedMagnetURI: magnetURI)
    }

    private static func validatedRemoteStream(_ stream: StreamInfo, errorMessage: String) throws -> StreamInfo {
        let url = try DebridRemoteStreamURLPolicy.validatedURL(stream.streamURL, errorMessage: errorMessage)
        return stream.withStreamURL(url)
    }

    /// The same check, except for the QA fixture service's own configured
    /// link (DEBUG builds in a QA launch only); everything else still passes
    /// `DebridRemoteStreamURLPolicy`.
    private static func validatedRemoteStream(_ stream: StreamInfo, from service: any DebridServiceProtocol,
                                              errorMessage: String) throws -> StreamInfo {
        if admitsQAFixtureLink(stream.streamURL, from: service, qaEnabled: qaModeIsOn) { return stream }
        return try validatedRemoteStream(stream, errorMessage: errorMessage)
    }

    /// A link the QA debrid fixture returns is admitted only when it is one of
    /// that fixture's own launch-configured URLs, from that fixture service, in
    /// a DEBUG QA launch. No scheme, host or pattern is admitted in general.
    static func admitsQAFixtureLink(_ url: URL, from service: any DebridServiceProtocol, qaEnabled: Bool) -> Bool {
        #if DEBUG
        guard qaEnabled else { return false }
        if let fixtureService = service as? QADebridService { return fixtureService.ownsFixtureLink(url) }
        // The same fixture with the batch 40c cloud library.
        if let libraryService = service as? QACloudLibraryService { return libraryService.ownsFixtureLink(url) }
        return false
        #else
        return false
        #endif
    }

    #if DEBUG
    private static let qaModeOverride = OSAllocatedUnfairLock<Bool?>(initialState: nil)
    /// Tests stand in for a QA launch; nil restores the launch environment's answer.
    internal static func setQAModeOverride(_ value: Bool?) { qaModeOverride.withLock { $0 = value } }
    private static var qaModeIsOn: Bool { qaModeOverride.withLock { $0 } ?? QARuntimeOptions.isEnabled }
    #else
    private static var qaModeIsOn: Bool { false }
    #endif

    private func shouldFailover(from error: Error) -> Bool {
        if error is CancellationError {
            return false
        }

        if let debridError = error as? DebridError {
            switch debridError {
            case .invalidHash:
                return false
            case .noEpisodeFile:
                // Another provider lists the same version's files: this is the
                // version, not an outage. The caller offers other versions.
                return false
            default:
                return true
            }
        }
        return true
    }

    internal static func setQAFixtureProvider(_ provider: @escaping @Sendable () -> QADebridFixture?) {
        qaDebridFixtureProvider.setFixtureProvider(provider)
    }

    internal static func resetQAFixtureProvider() {
        qaDebridFixtureProvider.resetFixtureProvider()
    }

    static func liveServiceFactory(type: DebridServiceType, token: String) -> any DebridServiceProtocol {
        if let fixture = qaDebridFixtureProvider.currentFixture(),
           fixture.serviceType == type {
            #if DEBUG && targetEnvironment(simulator)
            if FunctionalSimulatorQA.verifiesCloudPlaybackReturn, type == .torBox, token == "quiet-cloud-fixture-only" {
                return QACloudDebridService(fixture: fixture)
            }
            #endif
            #if DEBUG
            // Batch 40c: the fixture with a small cloud library (QACloudLibrary).
            if QACloudLibrary.isOn, type == .realDebrid || type == .torBox {
                return QACloudLibraryService(fixture: fixture)
            }
            #endif
            return QADebridService(fixture: fixture)
        }

        switch type {
        case .realDebrid:
            return RealDebridService(apiToken: token)
        case .allDebrid:
            return AllDebridService(apiToken: token)
        case .premiumize:
            return PremiumizeService(apiToken: token)
        case .torBox:
            return TorBoxService(apiToken: token)
        case .debridLink:
            return DebridLinkService(apiToken: token)
        case .offcloud:
            return OffcloudService(apiToken: token)
        case .easyNews:
            return EasyNewsService(apiToken: token)
        }
    }
}
