import Foundation
import Testing
@testable import VPStudio

/// What is left of a removed source or download is deleted later, also by the next launch, and is shown until then.
@Suite("Pending removals", .serialized)
struct PendingRemovalTests {
    private final class Files: FileManager, @unchecked Sendable {
        private let lock = NSLock()
        private var refusesRemoval = false, refusesReturn = false
        func set(removal: Bool = false, putBack: Bool = false) { lock.withLock { refusesRemoval = removal; refusesReturn = putBack } }

        override func removeItem(at url: URL) throws {
            if lock.withLock({ refusesRemoval }), url.lastPathComponent.hasPrefix(".vpstudio-delete-") { throw CocoaError(.fileWriteNoPermission) }
            try super.removeItem(at: url)
        }
        override func moveItem(at source: URL, to destination: URL) throws {
            if lock.withLock({ refusesReturn }), source.lastPathComponent.hasPrefix(".vpstudio-delete-") { throw CocoaError(.fileWriteNoPermission) }
            try super.moveItem(at: source, to: destination)
        }
    }

    private struct Bench {
        let database: DatabaseManager
        let store = SelectiveSecretStore(["downloads.transport.film": "synthetic link", "kept": "synthetic"])
        let files = Files()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        var film: URL { folder.appendingPathComponent("film.mp4") }

        init() async throws {
            database = try await IncompleteRollbackTests.database()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(repeating: 7, count: 8).write(to: film)
            try await database.saveDownloadTask(DownloadTask(id: "film", mediaId: "tt1", streamURL: nil, fileName: "film.mp4",
                status: .completed, progress: 1, bytesWritten: 8, totalBytes: 8, destinationPath: film.path))
        }

        /// A new launch: a new manager on the same database, folder and keychain.
        func manager() -> DownloadManager {
            DownloadManager(database: database, fileManager: files, downloadsDirectory: folder, secretStore: store,
                            resumePersistedDownloadsOnInit: false)
        }
        func names() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() }
        func close() { try? FileManager.default.removeItem(at: folder) }
    }

    @Test func aFilmThatCouldNotBeDeletedGoesOnTheNextLaunch() async throws {
        let bench = try await Bench()
        defer { bench.close() }
        bench.files.set(removal: true)
        try await bench.manager().removeDownload(id: "film")
        #expect(try await bench.database.fetchDownloadTask(id: "film") == nil)
        #expect(try bench.names().count == 1, "the test's own refusal did not work")
        #expect(await bench.manager().retryFileRemovals() == 1)
        bench.files.set()
        #expect(await bench.manager().retryFileRemovals() == 0)
        #expect(try bench.names().isEmpty)
        #expect(try await bench.database.pendingFileRemovals().isEmpty)
    }

    @Test func aFilmThatIsStillListedComesBack() async throws {
        let bench = try await Bench()
        defer { bench.close() }
        try await IncompleteRollbackTests.refuse("DELETE", on: "download_tasks", in: bench.database)
        bench.files.set(putBack: true)
        var said = ""
        do { try await bench.manager().removeDownload(id: "film") } catch { said = error.localizedDescription }
        #expect(said.contains("couldn’t be put back"))
        #expect(try bench.names() != ["film.mp4"])
        bench.files.set()
        #expect(await bench.manager().retryFileRemovals() == 0)
        #expect(try bench.names() == ["film.mp4"])
        #expect(try Data(contentsOf: bench.film) == Data(repeating: 7, count: 8))
        #expect(try await bench.manager().playableDownload(id: "film") != nil)
    }

    /// The app ends between setting the file aside and changing the list.
    @Test func aRemovalCutShortNeverCostsAListedFilm() async throws {
        let bench = try await Bench()
        defer { bench.close() }
        let staged = ".vpstudio-delete-\(UUID().uuidString)-film.mp4"
        try await bench.database.addPendingRemoval(file: staged, owner: "film")
        try FileManager.default.moveItem(at: bench.film, to: bench.folder.appendingPathComponent(staged))
        #expect(await bench.manager().retryFileRemovals() == 0)
        #expect(try bench.names() == ["film.mp4"])
    }

    @Test func onlyNotedFilesAreTouched() async throws {
        let bench = try await Bench()
        defer { bench.close() }
        let stranger = ".vpstudio-delete-\(UUID().uuidString)-other.mp4"
        try Data([1]).write(to: bench.folder.appendingPathComponent(stranger))
        try await bench.database.addPendingRemoval(file: "film.mp4", owner: "gone")
        _ = await bench.manager().retryFileRemovals()
        #expect(try bench.names() == [stranger, "film.mp4"].sorted())
    }

    @MainActor
    @Test func aSecretThatStaysIsShownAndGoesOnTheNextLaunch() async throws {
        let bench = try await Bench()
        defer { bench.close() }
        await bench.store.refuse([.delete])
        try await bench.manager().removeDownload(id: "film")
        #expect(try await bench.database.pendingSecretRemovals() == ["downloads.transport.film"])
        #expect(await bench.store.values.count == 2)

        let state = IsolatedAppState.make(database: bench.database, secretStore: bench.store, downloadManager: bench.manager())
        await state.refreshPendingRemovals()
        #expect(state.resetCleanupWarning == AppState.pendingRemovalMessage)
        await state.retryPendingRemovals()
        #expect(state.resetCleanupWarning == AppState.pendingRemovalMessage)
        await bench.store.refuse([])
        await state.retryPendingRemovals()
        #expect(state.resetCleanupWarning == nil)
        #expect(await bench.store.values == ["kept": "synthetic"])
        #expect(try await bench.database.pendingSecretRemovals().isEmpty)
    }

    @Test func aForgottenSourceIsGoneAndItsSignInFollows() async throws {
        let database = try await IncompleteRollbackTests.database()
        let store = SelectiveSecretStore()
        let sources = MediaSourceStore(database: database, secrets: store)
        let source = MediaSource(id: UUID().uuidString, kind: .webDAV, name: "Home", address: "https://127.0.0.1/library",
                                 bookmark: nil, requiresAccount: true)
        try await sources.add(source, account: SourceAccount(username: "synthetic", password: "synthetic"))
        await store.refuse([.delete])
        try await sources.forget(source)
        #expect(try await sources.all().isEmpty)
        #expect(try await database.pendingSecretRemovals() == [source.secretKey])
        #expect(try await database.retrySecretRemovals(from: store) == 1)
        await store.refuse([])
        #expect(try await database.retrySecretRemovals(from: store) == 0)
        #expect(await store.values.isEmpty)
    }

    /// A note from an earlier removal must not take the state of a download that is used again.
    @Test func aDownloadUsedAgainKeepsItsNewState() async throws {
        let bench = try await Bench()
        defer { bench.close() }
        try await bench.database.saveDownloadTask(DownloadTask(id: "again", mediaId: "tt2", streamURL: "https://8.8.8.8/again.mp4",
            fileName: "again.mp4", status: .paused, expectedBytes: 8))
        try await bench.database.addPendingRemoval(secret: "downloads.transport.again")
        let manager = DownloadManager(database: bench.database, downloadsDirectory: bench.folder, performer: { _, _, _ in
            try await Task.sleep(for: .seconds(30))
            throw CancellationError()
        }, secretStore: bench.store, minimumFreeSpaceBufferBytes: 0, availableDiskSpace: { _ in 1_000_000 }, resumePersistedDownloadsOnInit: false)
        try await manager.resumeDownload(id: "again")
        #expect(try await bench.database.retrySecretRemovals(from: bench.store) == 0)
        #expect(await bench.store.values["downloads.transport.again"] != nil)
        await manager.shutdownAndAwaitAllJobs()
    }
}
