import Foundation
import Testing
@testable import VPStudio

private actor ShutdownSecuritySecretStore: SecretStore {
    private var values: [String: String] = [:]

    func setSecret(_ secret: String, for key: String) async throws {
        values[key] = secret
    }

    func getSecret(for key: String) async throws -> String? {
        values[key]
    }

    func deleteSecret(for key: String) async throws {
        values.removeValue(forKey: key)
    }

    func deleteAllSecrets() async throws {
        values.removeAll()
    }
}

private enum BlockingDebridPhase: Hashable, Sendable {
    case addMagnet
    case selectFiles
    case getStream
    case unrestrict
}

private actor LifecycleBlockingDebridService: DebridServiceProtocol {
    let serviceType: DebridServiceType = .realDebrid

    private let blockedPhase: BlockingDebridPhase
    private var entered: Set<BlockingDebridPhase> = []
    private var released: Set<BlockingDebridPhase> = []
    private var enteredWaiters: [BlockingDebridPhase: [CheckedContinuation<Void, Never>]] = [:]
    private var releaseWaiters: [BlockingDebridPhase: [CheckedContinuation<Void, Never>]] = [:]

    private(set) var addMagnetCalls = 0
    private(set) var selectFilesCalls = 0
    private(set) var getStreamCalls = 0
    private(set) var unrestrictCalls = 0
    private(set) var cleanupCalls = 0

    init(blockedPhase: BlockingDebridPhase) {
        self.blockedPhase = blockedPhase
    }

    func validateToken() async throws -> Bool { true }

    func getAccountInfo() async throws -> DebridAccountInfo {
        DebridAccountInfo(username: "lifecycle-probe")
    }

    func checkCache(hashes: [String]) async throws -> [String: CacheStatus] {
        Dictionary(uniqueKeysWithValues: hashes.map { ($0, CacheStatus.notCached) })
    }

    func addMagnet(hash: String) async throws -> String {
        try await addMagnet(hash: hash, magnetURI: nil)
    }

    func addMagnet(hash: String, magnetURI: String?) async throws -> String {
        addMagnetCalls += 1
        await pauseIfNeeded(at: .addMagnet)
        return "remote-torrent"
    }

    func selectFiles(torrentId: String, fileIds: [Int]) async throws {
        selectFilesCalls += 1
        await pauseIfNeeded(at: .selectFiles)
    }

    func getStreamURL(torrentId: String) async throws -> StreamInfo {
        getStreamCalls += 1
        await pauseIfNeeded(at: .getStream)
        return StreamInfo(
            streamURL: URL(string: "https://cdn.example.com/signed-stream.mkv")!,
            quality: .unknown,
            codec: .unknown,
            audio: .unknown,
            source: .unknown,
            hdr: .sdr,
            fileName: "signed-stream.mkv",
            sizeBytes: nil,
            debridService: serviceType.rawValue
        )
    }

    func unrestrict(link: String) async throws -> URL {
        unrestrictCalls += 1
        await pauseIfNeeded(at: .unrestrict)
        return URL(string: "https://cdn.example.com/unrestricted.mkv")!
    }

    func cleanupRemoteTransfer(torrentId: String) async throws {
        cleanupCalls += 1
    }

    func waitUntilEntered(_ phase: BlockingDebridPhase) async {
        guard !entered.contains(phase) else { return }
        await withCheckedContinuation { continuation in
            enteredWaiters[phase, default: []].append(continuation)
        }
    }

    func release(_ phase: BlockingDebridPhase) {
        released.insert(phase)
        let waiters = releaseWaiters.removeValue(forKey: phase) ?? []
        for waiter in waiters {
            waiter.resume()
        }
    }

    func callCounts() -> (add: Int, select: Int, stream: Int, unrestrict: Int, cleanup: Int) {
        (addMagnetCalls, selectFilesCalls, getStreamCalls, unrestrictCalls, cleanupCalls)
    }

    private func pauseIfNeeded(at phase: BlockingDebridPhase) async {
        entered.insert(phase)
        let waiters = enteredWaiters.removeValue(forKey: phase) ?? []
        for waiter in waiters {
            waiter.resume()
        }

        guard phase == blockedPhase, !released.contains(phase) else { return }
        await withCheckedContinuation { continuation in
            releaseWaiters[phase, default: []].append(continuation)
        }
    }
}

@Suite("DebridManager shutdown security", .serialized)
struct DebridManagerShutdownSecurityTests {
    private let validInfoHash = "0123456789abcdef0123456789abcdef01234567"

    @Test
    func shutdownWhileAddIsSuspendedPreventsEveryLaterRemoteMutation() async throws {
        let (manager, service) = try await makeManager(blockedAt: .addMagnet)
        let resolution = Task {
            try await manager.resolveStream(hash: validInfoHash)
        }
        await service.waitUntilEntered(.addMagnet)

        await manager.shutdown()
        await service.release(.addMagnet)

        switch await resolution.result {
        case .success:
            Issue.record("A resolve admitted before shutdown returned a stale stream")
        case .failure(let error):
            #expect(error is CancellationError)
        }
        let counts = await service.callCounts()
        #expect(counts.add == 1)
        #expect(counts.select == 0)
        #expect(counts.stream == 0)
        #expect(counts.cleanup == 0)
    }

    @Test
    func shutdownWhileSelectionIsSuspendedPreventsPollingAndCleanup() async throws {
        let (manager, service) = try await makeManager(blockedAt: .selectFiles)
        let resolution = Task {
            try await manager.resolveStream(hash: validInfoHash)
        }
        await service.waitUntilEntered(.selectFiles)

        await manager.shutdown()
        await service.release(.selectFiles)

        switch await resolution.result {
        case .success:
            Issue.record("A resolve crossed shutdown after selecting remote files")
        case .failure(let error):
            #expect(error is CancellationError)
        }
        let counts = await service.callCounts()
        #expect(counts.add == 1)
        #expect(counts.select == 1)
        #expect(counts.stream == 0)
        #expect(counts.cleanup == 0)
    }

    @Test
    func shutdownWhileStreamPollIsSuspendedRejectsRetiredSignedURL() async throws {
        let (manager, service) = try await makeManager(blockedAt: .getStream)
        let resolution = Task {
            try await manager.resolveStream(hash: validInfoHash)
        }
        await service.waitUntilEntered(.getStream)

        await manager.shutdown()
        await service.release(.getStream)

        switch await resolution.result {
        case .success:
            Issue.record("A signed stream produced with a retired credential escaped shutdown")
        case .failure(let error):
            #expect(error is CancellationError)
        }
        let counts = await service.callCounts()
        #expect(counts.add == 1)
        #expect(counts.select == 1)
        #expect(counts.stream == 1)
        #expect(counts.cleanup == 0)
    }

    @Test
    func shutdownWhileUnrestrictIsSuspendedRejectsRetiredSignedURL() async throws {
        let (manager, service) = try await makeManager(blockedAt: .unrestrict)
        let unrestrict = Task {
            try await manager.unrestrict(
                link: "https://provider.example.com/file/1",
                serviceType: .realDebrid
            )
        }
        await service.waitUntilEntered(.unrestrict)

        await manager.shutdown()
        await service.release(.unrestrict)

        switch await unrestrict.result {
        case .success:
            Issue.record("An unrestricted URL produced with a retired credential escaped shutdown")
        case .failure(let error):
            #expect(error is CancellationError)
        }
        let counts = await service.callCounts()
        #expect(counts.unrestrict == 1)
    }

    @Test
    func admittedResolveStillCompletesWhenLifecycleRemainsCurrent() async throws {
        let (manager, service) = try await makeManager(blockedAt: .addMagnet)
        let resolution = Task {
            try await manager.resolveStream(hash: validInfoHash)
        }
        await service.waitUntilEntered(.addMagnet)
        await service.release(.addMagnet)

        let stream = try await resolution.value

        #expect(stream.streamURL.absoluteString == "https://cdn.example.com/signed-stream.mkv")
        let counts = await service.callCounts()
        #expect(counts.add == 1)
        #expect(counts.select == 1)
        #expect(counts.stream == 1)
        #expect(counts.cleanup == 0)
    }

    private func makeManager(
        blockedAt phase: BlockingDebridPhase
    ) async throws -> (DebridManager, LifecycleBlockingDebridService) {
        let database = try DatabaseManager(inMemoryNamed: "debrid-shutdown-\(UUID().uuidString)")
        try await database.migrate()
        let secretStore = ShutdownSecuritySecretStore()
        let service = LifecycleBlockingDebridService(blockedPhase: phase)
        let configID = "shutdown-security"
        let secretKey = SecretKey.debridToken(service: .realDebrid, configId: configID)
        try await secretStore.setSecret("test-token", for: secretKey)
        try await database.saveDebridConfig(
            DebridConfig(
                id: configID,
                serviceType: .realDebrid,
                apiTokenRef: SecretReference.encode(key: secretKey),
                isActive: true,
                priority: 0
            )
        )
        let manager = DebridManager(
            database: database,
            secretStore: secretStore,
            serviceFactory: { _, _ in service },
            resolveStreamMaxAttempts: 1,
            resolveStreamInitialDelayNanoseconds: 0,
            resolveStreamMaxDelayNanoseconds: 0
        )
        try await manager.initialize()
        return (manager, service)
    }
}
