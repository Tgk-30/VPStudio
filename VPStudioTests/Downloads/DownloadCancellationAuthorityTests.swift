import Foundation
import Testing
@testable import VPStudio

@MainActor
@Suite("Download cancellation respects the current queue")
struct DownloadCancellationAuthorityTests {
    @Test func staleCancelLeavesCompletedFileAndOfflinePlayAvailable() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("cancel-download-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("completed.mp4")
        let bytes = Data(repeating: 42, count: 16)
        try bytes.write(to: file)

        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let snapshot = DownloadTask(id: "finished", mediaId: "movie", fileName: file.lastPathComponent,
                                    status: .completed, bytesWritten: 16, totalBytes: 16, destinationPath: file.path)
        try await database.saveDownloadTask(snapshot)
        let saved = try await database.fetchDownloadTask(id: snapshot.id)
        let manager = DownloadManager(database: database, downloadsDirectory: directory,
                                      resumePersistedDownloadsOnInit: false)
        await manager.cancelDownload(id: snapshot.id)
        #expect(try await database.fetchDownloadTask(id: snapshot.id) == saved)
        #expect(try await manager.playableDownload(id: snapshot.id)?.destinationURL?.resolvingSymlinksInPath()
                == file.resolvingSymlinksInPath())
        #expect(try Data(contentsOf: file) == bytes)
        await manager.shutdownAndAwaitAllJobs()
    }

    @Test func activeBatchDoesNotPaintNewTransfersCancelledOrHideAJustFinishedFile() async throws {
        let first = task("first", .downloading)
        let second = task("second", .resolving)
        let paused = task("paused", .paused)
        let queue = WaitingCancellationQueue([first, second, paused])
        let model = DownloadsViewModel(appState: AppState(), downloadManager: queue)
        await model.load()
        let cancellation = Task { await model.cancelAllActive() }
        defer { cancellation.cancel(); Task { await queue.release() } }
        try await queue.waitForFirstCancellation()
        #expect(model.pendingTaskIDs == [first.id, second.id])

        var finished = second
        finished.status = .completed
        finished.progress = 1
        let newcomer = task("new", .queued)
        await queue.replace([first, finished, paused, newcomer])
        await model.load()
        #expect(model.tasks.last?.id == newcomer.id)
        await queue.release()
        await cancellation.value

        #expect(await queue.attemptedIDs == [first.id, second.id])
        #expect(model.tasks.map(\.status) == [.cancelled, .completed, .paused, .queued])
        #expect(model.tasks == (try await queue.listDownloads()))
        #expect(model.pendingTaskIDs.isEmpty)
    }

    @Test func perRowCancelPublishesCompletionWhenTheCancelLosesTheRace() async throws {
        let working = task("first", .downloading)
        let queue = WaitingCancellationQueue([working])
        let model = DownloadsViewModel(appState: AppState(), downloadManager: queue)
        await model.load()
        let cancellation = Task { await model.cancel(working) }
        defer { cancellation.cancel(); Task { await queue.release() } }
        try await queue.waitForFirstCancellation()
        var finished = working
        finished.status = .completed
        finished.progress = 1
        await queue.replace([finished])
        await model.load()
        await queue.release()
        await cancellation.value
        #expect(model.tasks == [finished])
    }

    @Test(arguments: [DownloadStatus.queued, .resolving, .downloading, .paused, .completed, .failed, .cancelled])
    func databaseCommitPreservesProtectedStatuses(status: DownloadStatus) async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        var row = task("held", status)
        row.errorMessage = status == .failed ? "File unavailable" : nil
        try await database.saveDownloadTask(row)
        let before = try #require(try await database.fetchDownloadTask(id: row.id))
        let result = try #require(try await database.cancelDownloadTaskIfEligible(id: row.id))
        let persisted = try #require(try await database.fetchDownloadTask(id: row.id))
        // SQLite rounds Date to milliseconds on persistence.
        #expect(abs(result.updatedAt.timeIntervalSince(persisted.updatedAt)) <= 0.001)
        var normalizedResult = result
        normalizedResult.updatedAt = persisted.updatedAt
        #expect(normalizedResult == persisted)
        switch status {
        case .queued, .resolving, .downloading, .paused:
            #expect(persisted.status == .cancelled)
            #expect(persisted.errorMessage == nil)
        case .completed, .failed, .cancelled:
            #expect(persisted == before)
        }
        #expect(try await database.cancelDownloadTaskIfEligible(id: "missing") == nil)
    }

    private func task(_ id: String, _ status: DownloadStatus) -> DownloadTask {
        DownloadTask(id: id, mediaId: id, fileName: "\(id).mp4", status: status)
    }
}

/// Delivers changes while Cancel is suspended, and refuses to change a
/// completed row just like the production service is expected to.
private actor WaitingCancellationQueue: DownloadManaging {
    private var tasks: [DownloadTask]
    private var gate: CheckedContinuation<Void, Never>?
    private var released = false
    private(set) var attemptedIDs: [String] = []

    init(_ tasks: [DownloadTask]) { self.tasks = tasks }

    func replace(_ snapshot: [DownloadTask]) { tasks = snapshot }
    func listDownloads() async throws -> [DownloadTask] { tasks }

    func cancelDownload(id: String) async {
        attemptedIDs.append(id)
        if attemptedIDs.count == 1, !released {
            await withCheckedContinuation { gate = $0 }
        }
        if let index = tasks.firstIndex(where: { $0.id == id }), !tasks[index].status.isTerminal {
            tasks[index].status = .cancelled
        }
    }

    func waitForFirstCancellation() async throws {
        for _ in 0..<500 {
            if gate != nil { return }
            try await Task.sleep(for: .milliseconds(4))
        }
        try #require(gate != nil)
    }

    func release() {
        released = true
        gate?.resume()
        gate = nil
    }

    func pauseDownload(id: String) async throws {}
    func resumeDownload(id: String) async throws {}
    func retryDownload(id: String) async throws {}
    func removeDownload(id: String) async throws {}
    func removeDownloads(mediaId: String) async throws {}
}
