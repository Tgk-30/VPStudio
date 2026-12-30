import Foundation
import Testing
@testable import VPStudio

private actor ResetBlockingIndexerState {
    private var continuation: CheckedContinuation<Void, any Error>?
    private var startedWaiters: [CheckedContinuation<Void, Never>] = []
    private var cancellationWaiters: [CheckedContinuation<Void, Never>] = []
    private(set) var invocationCount = 0
    private(set) var didObserveCancellation = false
    private(set) var didFinish = false

    func blockUntilCancelled() async throws {
        invocationCount += 1
        startedWaiters.forEach { $0.resume() }
        startedWaiters.removeAll()

        defer { didFinish = true }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                if didObserveCancellation {
                    self.continuation = nil
                    continuation.resume(throwing: CancellationError())
                }
            }
        } onCancel: {
            Task { await self.cancel() }
        }
    }

    func waitUntilStarted() async {
        guard invocationCount == 0 else { return }
        await withCheckedContinuation { startedWaiters.append($0) }
    }

    func waitUntilCancellationObserved() async {
        guard !didObserveCancellation else { return }
        await withCheckedContinuation { cancellationWaiters.append($0) }
    }

    private func cancel() {
        guard !didObserveCancellation else { return }
        didObserveCancellation = true
        continuation?.resume(throwing: CancellationError())
        continuation = nil
        cancellationWaiters.forEach { $0.resume() }
        cancellationWaiters.removeAll()
    }
}

private struct ResetBlockingTorrentIndexer: TorrentIndexer {
    nonisolated let name = "Reset blocking indexer"
    let state: ResetBlockingIndexerState

    func search(
        imdbId: String,
        type: MediaType,
        season: Int?,
        episode: Int?
    ) async throws -> [TorrentResult] {
        try await state.blockUntilCancelled()
        return []
    }

    func searchByQuery(query: String, type: MediaType) async throws -> [TorrentResult] {
        try await state.blockUntilCancelled()
        return []
    }
}

@Suite("Indexer Manager Reset Lifecycle Security", .serialized)
struct IndexerManagerResetLifecycleSecurityTests {
    @Test
    func shutdownCancelsAndDrainsActiveCredentialedSearch() async throws {
        let database = try DatabaseManager(inMemoryNamed: "indexer-reset-security-\(UUID().uuidString)")
        try await database.migrate()
        let state = ResetBlockingIndexerState()
        let manager = IndexerManager(
            database: database,
            indexers: [ResetBlockingTorrentIndexer(state: state)],
            hasInitialized: true,
            perIndexerSearchTimeout: .seconds(30)
        )

        let search = Task {
            try await manager.searchByQuery(query: "private search", type: .movie)
        }
        await state.waitUntilStarted()

        let shutdown = Task { await manager.shutdown() }
        await state.waitUntilCancellationObserved()
        await shutdown.value

        await #expect(throws: CancellationError.self) {
            _ = try await search.value
        }
        #expect(await state.invocationCount == 1)
        #expect(await state.didObserveCancellation)
        #expect(await state.didFinish)
        #expect(await manager.lastSearchErrors.isEmpty)

        await #expect(throws: CancellationError.self) {
            _ = try await manager.searchByQuery(query: "post-reset", type: .movie)
        }
        #expect(await state.invocationCount == 1)
    }
}
