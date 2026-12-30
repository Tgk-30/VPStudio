import Foundation
import Testing
@testable import VPStudio

private actor MemorySecretStore: SecretStore {
    var secrets: [String: String] = [:]

    func setSecret(_ secret: String, for key: String) async throws {
        secrets[key] = secret
    }

    func getSecret(for key: String) async throws -> String? {
        secrets[key]
    }

    func deleteSecret(for key: String) async throws {
        secrets.removeValue(forKey: key)
    }

    func deleteAllSecrets() async throws {
        secrets.removeAll()
    }
}

private func makeInMemoryDB() throws -> DatabaseManager {
    try DatabaseManager(inMemoryNamed: "test-\(UUID().uuidString)")
}

private func makeDebridConfig(
    id: String,
    type: DebridServiceType,
    priority: Int = 0,
    tokenRef: String = "token"
) -> DebridConfig {
    DebridConfig(
        id: id,
        serviceType: type,
        apiTokenRef: tokenRef,
        isActive: true,
        priority: priority
    )
}

private actor BatchCapturingCacheService: DebridServiceProtocol {
    let serviceType: DebridServiceType
    private let fixtureResponse: [String: CacheStatus]?
    private let beforeResponse: (@Sendable () async -> Void)?
    private var checkCacheCalls: [[String]] = []

    init(serviceType: DebridServiceType, response: [String: CacheStatus]? = nil,
         beforeResponse: (@Sendable () async -> Void)? = nil) {
        self.serviceType = serviceType
        self.fixtureResponse = response
        self.beforeResponse = beforeResponse
    }

    func validateToken() async throws -> Bool { true }

    func getAccountInfo() async throws -> DebridAccountInfo {
        DebridAccountInfo(
            username: "batch-\(serviceType.rawValue)",
            email: nil,
            premiumExpiry: nil,
            isPremium: true
        )
    }

    func checkCache(hashes: [String]) async throws -> [String: CacheStatus] {
        checkCacheCalls.append(hashes)
        await beforeResponse?()
        if let fixtureResponse { return fixtureResponse }
        return hashes.reduce(into: [String: CacheStatus]()) { result, hash in
            result[hash] = .notCached
        }
    }

    func addMagnet(hash: String) async throws -> String { "torrent-\(hash)" }

    func addMagnet(hash: String, magnetURI: String?) async throws -> String {
        "torrent-\(hash)"
    }

    func selectFiles(torrentId: String, fileIds: [Int]) async throws {}

    func selectMatchingEpisodeFile(
        torrentId: String,
        seasonNumber: Int,
        episodeNumber: Int,
        resolvedFileNameHint: String?,
        resolvedFileSizeHint: Int64?
    ) async throws -> Bool {
        true
    }

    func cleanupRemoteTransfer(torrentId: String) async throws {}

    func getStreamURL(torrentId: String) async throws -> StreamInfo {
        StreamInfo(
            streamURL: URL(string: "https://cdn.example.com/\(serviceType.rawValue).mkv")!,
            quality: .unknown,
            codec: .unknown,
            audio: .unknown,
            source: .unknown,
            hdr: .sdr,
            fileName: "\(torrentId).mkv",
            sizeBytes: nil,
            debridService: serviceType.rawValue
        )
    }

    func unrestrict(link: String) async throws -> URL {
        URL(string: "https://cdn.example.com/unrestrict.mkv")!
    }

    func checkCacheCallCount() async -> Int {
        checkCacheCalls.count
    }

    func checkCacheCallBatches() async -> [[String]] {
        checkCacheCalls
    }
}

@Suite("Progressive debrid cache checks")
struct DebridManagerProgressiveCacheTests {
    private let ready = String(repeating: "a", count: 40)
    private let other = String(repeating: "b", count: 40)
    private let primaryHit = CacheStatus.cached(fileId: "preferred", fileName: "Preferred.mp4", fileSize: 100)
    private let backupHit = CacheStatus.cached(fileId: "backup", fileName: "Backup.mp4", fileSize: 200)

    @Test func publishesBackupWhilePreferredIsStillHeldWithoutSwitchingItsRouteLater() async throws {
        let gate = ReplyGate()
        let ledger = DeliveryLedger()
        let preferred = BatchCapturingCacheService(serviceType: .realDebrid, response: [ready: primaryHit, other: primaryHit],
                                                  beforeResponse: { await gate.wait() })
        let backup = BatchCapturingCacheService(serviceType: .torBox, response: [ready: backupHit, other: .notCached])
        let manager = try await makeManager(preferred: preferred, backup: backup)
        let operation = Task {
            try await manager.checkCacheAcrossServices(hashes: [ready, other]) { await ledger.receive($0) }
        }
        let deliveredBeforeRelease = await waitFor { await ledger.providers(for: ready) == [.torBox] }
        #expect(await ledger.providers(for: other).isEmpty)
        await gate.release()
        let final = try await operation.value

        #expect(deliveredBeforeRelease)
        #expect(await preferred.checkCacheCallBatches() == [[ready, other]])
        #expect(await backup.checkCacheCallBatches() == [[ready, other]])
        #expect(await ledger.providers(for: ready) == [.torBox])
        #expect(await ledger.providers(for: other) == [.realDebrid])
        #expect(final[ready]?.0 == backupHit && final[ready]?.1 == .torBox)
        #expect(final[other]?.0 == primaryHit && final[other]?.1 == .realDebrid)
    }

    @Test func fastPreferredKeepsItsPriorityAndBackupOnlyChecksUnresolvedHashes() async throws {
        let ledger = DeliveryLedger()
        let preferred = BatchCapturingCacheService(serviceType: .realDebrid, response: [ready: primaryHit, other: .notCached])
        // Unrequested values from the backup must not change a confirmed route.
        let backup = BatchCapturingCacheService(serviceType: .torBox, response: [ready: backupHit, other: backupHit])
        let manager = try await makeManager(preferred: preferred, backup: backup)
        let final = try await manager.checkCacheAcrossServices(hashes: [ready, other]) { await ledger.receive($0) }

        #expect(await preferred.checkCacheCallBatches() == [[ready, other]])
        #expect(await backup.checkCacheCallBatches() == [[other]])
        #expect(await ledger.providers(for: ready) == [.realDebrid])
        #expect(await ledger.providers(for: other) == [.torBox])
        #expect(final[ready]?.0 == primaryHit && final[ready]?.1 == .realDebrid)
        #expect(final[other]?.0 == backupHit && final[other]?.1 == .torBox)
    }

    @Test func resetWhileBothCacheReadsAreHeldDoesNotPublishEitherReply() async throws {
        let primaryGate = ReplyGate(), backupGate = ReplyGate()
        let ledger = DeliveryLedger()
        let preferred = BatchCapturingCacheService(serviceType: .realDebrid, response: [ready: primaryHit],
                                                  beforeResponse: { await primaryGate.wait() })
        let backup = BatchCapturingCacheService(serviceType: .torBox, response: [ready: backupHit],
                                               beforeResponse: { await backupGate.wait() })
        let manager = try await makeManager(preferred: preferred, backup: backup)
        let operation = Task {
            try await manager.checkCacheAcrossServices(hashes: [ready]) { await ledger.receive($0) }
        }
        let bothStarted = await waitFor {
            let primary = await preferred.checkCacheCallCount()
            let secondary = await backup.checkCacheCallCount()
            return primary == 1 && secondary == 1
        }
        await manager.shutdown()
        await primaryGate.release()
        await backupGate.release()
        #expect(bothStarted)
        await #expect(throws: CancellationError.self) { try await operation.value }
        #expect(await ledger.providers(for: ready).isEmpty)
    }

    private func makeManager(preferred: BatchCapturingCacheService, backup: BatchCapturingCacheService) async throws -> DebridManager {
        let db = try makeInMemoryDB()
        try await db.migrate()
        let secrets = MemorySecretStore()
        for (priority, type) in [DebridServiceType.realDebrid, .torBox].enumerated() {
            let id = "progressive-cache-\(priority)"
            let key = SecretKey.debridToken(service: type, configId: id)
            try await secrets.setSecret("fixture-token", for: key)
            try await db.saveDebridConfig(makeDebridConfig(id: id, type: type, priority: priority,
                tokenRef: SecretReference.encode(key: key)))
        }
        return DebridManager(database: db, secretStore: secrets, serviceFactory: { type, _ in
            type == .realDebrid ? preferred : backup
        })
    }

    private func waitFor(_ predicate: () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < deadline {
            if await predicate() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    private actor DeliveryLedger {
        private var delivered: [String: [DebridServiceType]] = [:]
        func receive(_ batch: PlaybackSourceCacheResults) {
            for (hash, result) in batch {
                delivered[hash, default: []].append(result.1)
            }
        }
        func providers(for hash: String) -> [DebridServiceType] { delivered[hash, default: []] }
    }

    private actor ReplyGate {
        private var released = false
        private var waiter: CheckedContinuation<Void, Never>?

        func wait() async {
            guard !released else { return }
            await withCheckedContinuation { waiter = $0 }
        }

        func release() {
            released = true
            waiter?.resume()
            waiter = nil
        }
    }
}

private actor ThrowingCacheService: DebridServiceProtocol {
    let serviceType: DebridServiceType
    let error: Error

    init(serviceType: DebridServiceType, error: Error = DebridError.networkError("cache service unavailable")) {
        self.serviceType = serviceType
        self.error = error
    }

    func validateToken() async throws -> Bool { true }

    func getAccountInfo() async throws -> DebridAccountInfo {
        DebridAccountInfo(
            username: "throwing-\(serviceType.rawValue)",
            email: nil,
            premiumExpiry: nil,
            isPremium: true
        )
    }

    func checkCache(hashes: [String]) async throws -> [String: CacheStatus] {
        throw error
    }

    func addMagnet(hash: String) async throws -> String { "" }

    func addMagnet(hash: String, magnetURI: String?) async throws -> String { "" }

    func selectFiles(torrentId: String, fileIds: [Int]) async throws {}

    func selectMatchingEpisodeFile(
        torrentId: String,
        seasonNumber: Int,
        episodeNumber: Int,
        resolvedFileNameHint: String?,
        resolvedFileSizeHint: Int64?
    ) async throws -> Bool {
        true
    }

    func cleanupRemoteTransfer(torrentId: String) async throws {}

    func getStreamURL(torrentId: String) async throws -> StreamInfo {
        StreamInfo(
            streamURL: URL(string: "https://cache-fail.example/\(serviceType.rawValue)/stream.mkv")!,
            quality: .unknown,
            codec: .unknown,
            audio: .unknown,
            source: .unknown,
            hdr: .sdr,
            fileName: "\(torrentId).mkv",
            sizeBytes: nil,
            debridService: serviceType.rawValue
        )
    }

    func unrestrict(link: String) async throws -> URL {
        URL(string: "https://cache-fail.example/\(serviceType.rawValue).mkv")!
    }
}

private func makeValidInfoHash(_ index: Int) -> String {
    let tail = String(format: "%08x", index)
    return "0123456789abcdef0123456789abcdef\(tail)"
}

@Suite("DebridManager cache batch edge cases")
struct DebridManagerCheckCacheEdgeCaseTests {
    @Test func checkCacheAcrossServicesBatchesLargeInputByConfiguredSize() async throws {
        let db = try makeInMemoryDB()
        try await db.migrate()
        let secretStore = MemorySecretStore()

        let service = BatchCapturingCacheService(serviceType: .realDebrid)
        let factory: DebridServiceFactory = { serviceType, _ in
            serviceType == .realDebrid ? service : BatchCapturingCacheService(serviceType: serviceType)
        }

        let manager = DebridManager(database: db, secretStore: secretStore, serviceFactory: factory)
        let tokenKey = SecretKey.debridToken(service: .realDebrid, configId: "cfg-cache-batches")
        try await secretStore.setSecret("rd-token", for: tokenKey)
        try await db.saveDebridConfig(
            makeDebridConfig(
                id: "cfg-cache-batches",
                type: .realDebrid,
                priority: 0,
                tokenRef: SecretReference.encode(key: tokenKey)
            )
        )

        let hashes = (0..<49).map(makeValidInfoHash)
        let result = try await manager.checkCacheAcrossServices(hashes: hashes)

        let calls = await service.checkCacheCallBatches()
        #expect(calls.count == 2)
        #expect(calls[0].count == 48)
        #expect(calls[1].count == 1)
        #expect(await service.checkCacheCallCount() == 2)
        #expect(result.count == hashes.count)

        for hash in hashes {
            #expect(result[hash]?.0 == .notCached)
            #expect(result[hash]?.1 == .realDebrid)
        }
    }

    @Test func checkCacheAcrossServicesSkipsServiceWhenNoHashesRemainAfterNormalization() async throws {
        let db = try makeInMemoryDB()
        try await db.migrate()
        let secretStore = MemorySecretStore()

        let service = BatchCapturingCacheService(serviceType: .realDebrid)
        let factory: DebridServiceFactory = { serviceType, _ in
            serviceType == .realDebrid ? service : BatchCapturingCacheService(serviceType: serviceType)
        }

        let manager = DebridManager(database: db, secretStore: secretStore, serviceFactory: factory)
        let tokenKey = SecretKey.debridToken(service: .realDebrid, configId: "cfg-cache-empty")
        try await secretStore.setSecret("rd-token", for: tokenKey)
        try await db.saveDebridConfig(
            makeDebridConfig(
                id: "cfg-cache-empty",
                type: .realDebrid,
                priority: 0,
                tokenRef: SecretReference.encode(key: tokenKey)
            )
        )

        let result = try await manager.checkCacheAcrossServices(
            hashes: ["not-a-hash", "   ", "\t\n", "!!!"]
        )

        #expect(result.isEmpty)
        #expect(await service.checkCacheCallCount() == 0)
    }

    @Test func checkCacheAcrossServicesReturnsUnknownWhenLaterServiceFailsAfterSuccesses() async throws {
        let db = try makeInMemoryDB()
        try await db.migrate()
        let secretStore = MemorySecretStore()

        let successService = BatchCapturingCacheService(serviceType: .allDebrid)
        let failureService = ThrowingCacheService(serviceType: .realDebrid, error: DebridError.networkError("simulated cache failure"))
        let factory: DebridServiceFactory = { serviceType, _ in
            switch serviceType {
            case .allDebrid:
                successService
            case .realDebrid:
                failureService
            default:
                BatchCapturingCacheService(serviceType: serviceType)
            }
        }

        let manager = DebridManager(database: db, secretStore: secretStore, serviceFactory: factory)
        let allDebridKey = SecretKey.debridToken(service: .allDebrid, configId: "cfg-cache-all-success")
        let realDebridKey = SecretKey.debridToken(service: .realDebrid, configId: "cfg-cache-real-fail")
        try await secretStore.setSecret("cache-success", for: allDebridKey)
        try await secretStore.setSecret("cache-fail", for: realDebridKey)
        try await db.saveDebridConfig(
            makeDebridConfig(
                id: "cfg-cache-all-success",
                type: .allDebrid,
                priority: 0,
                tokenRef: SecretReference.encode(key: allDebridKey)
            )
        )
        try await db.saveDebridConfig(
            makeDebridConfig(
                id: "cfg-cache-real-fail",
                type: .realDebrid,
                priority: 1,
                tokenRef: SecretReference.encode(key: realDebridKey)
            )
        )

        let hashes = [
            "0123456789abcdef0123456789abcdef01234567",
            "89abcdef0123456789abcdef0123456789abcdef"
        ]
        let result = try await manager.checkCacheAcrossServices(hashes: hashes)

        #expect(await successService.checkCacheCallCount() == 1)
        #expect(result.count == hashes.count)
        for hash in hashes {
            let entry = result[hash.lowercased()]
            #expect(entry != nil)
            if let entry {
                #expect(entry == (.unknown, .allDebrid))
            }
        }
    }

    @Test func onlyExplicitMissesFromEveryServiceProveADownloadIsNeeded() async throws {
        let db = try makeInMemoryDB()
        try await db.migrate()
        let secretStore = MemorySecretStore()
        let omitted = String(repeating: "a", count: 40)
        let unsupported = String(repeating: "b", count: 40)
        let notCached = String(repeating: "c", count: 40)
        let foundElsewhere = String(repeating: "d", count: 40)
        let cached = CacheStatus.cached(fileId: "ready", fileName: "ready.mp4", fileSize: 42)
        let first = BatchCapturingCacheService(serviceType: .realDebrid,
            response: [unsupported: .unknown, notCached: .notCached, foundElsewhere: .unknown])
        let second = BatchCapturingCacheService(serviceType: .torBox,
            response: [omitted: .notCached, unsupported: .notCached, notCached: .notCached, foundElsewhere: cached])
        let manager = DebridManager(database: db, secretStore: secretStore, serviceFactory: { type, _ in
            type == .realDebrid ? first : second
        })
        for (priority, type) in [DebridServiceType.realDebrid, .torBox].enumerated() {
            let id = "mixed-cache-\(priority)"
            let key = SecretKey.debridToken(service: type, configId: id)
            try await secretStore.setSecret("fixture-token", for: key)
            try await db.saveDebridConfig(makeDebridConfig(id: id, type: type, priority: priority,
                tokenRef: SecretReference.encode(key: key)))
        }
        let hashes = [omitted, unsupported, notCached, foundElsewhere]
        let results = try await manager.checkCacheAcrossServices(hashes: hashes)
        #expect(results[omitted]?.0 == .unknown)
        #expect(results[unsupported]?.0 == .unknown)
        #expect(results[notCached]?.0 == .notCached)
        #expect(results[foundElsewhere]?.0 == cached)
        #expect(results[foundElsewhere]?.1 == .torBox)
        #expect(await first.checkCacheCallBatches() == [hashes])
        #expect(await second.checkCacheCallBatches() == [hashes])
    }
}
