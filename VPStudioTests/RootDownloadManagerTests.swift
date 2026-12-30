import Foundation
import Testing
@testable import VPStudio

private enum DownloadManagerTestError: Error {
    case timeout
    case diskProbeUnavailable
}

private func waitForFile(at url: URL, timeoutSeconds: TimeInterval = 10) async throws {
    let deadline = Date().addingTimeInterval(timeoutSeconds)

    while Date() < deadline {
        if FileManager.default.fileExists(atPath: url.path) {
            return
        }
        try await Task.sleep(for: .milliseconds(25))
    }

    throw DownloadManagerTestError.timeout
}

private func replaceDirectoryWithBlockingFile(at url: URL) async throws {
    let fileManager = FileManager.default
    let fileURL = URL(fileURLWithPath: url.path)

    for _ in 0..<50 {
        if fileManager.fileExists(atPath: url.path) {
            try? fileManager.removeItem(at: url)
        }

        if fileManager.createFile(atPath: fileURL.path, contents: Data([0x00])) {
            return
        }

        try await Task.sleep(for: .milliseconds(20))
    }

    try Data([0x00]).write(to: fileURL)
}

private actor AttemptCounter {
    private var count = 0

    func next() -> Int {
        count += 1
        return count
    }

    func snapshot() -> Int {
        count
    }
}

private enum DiskProbeError: Error {
    case unavailable
}

private final class SyncCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }

    func snapshot() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}

private actor RetryCancellationRecorder {
    private var firstAttemptCancelledAt: Date?
    private var secondAttemptStartedAt: Date?

    func markFirstAttemptCancelled() {
        firstAttemptCancelledAt = Date()
    }

    func markSecondAttemptStarted() {
        secondAttemptStartedAt = Date()
    }

    func snapshot() -> (Date?, Date?) {
        (firstAttemptCancelledAt, secondAttemptStartedAt)
    }
}

private actor BlockingDownloadGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var isResumed = false

    func wait() async {
        if isResumed {
            isResumed = false
            return
        }

        await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
    }

    func resume() {
        if let continuation {
            continuation.resume()
            self.continuation = nil
        } else {
            isResumed = true
        }
    }
}

private actor MultiDownloadGate {
    private var continuations: [CheckedContinuation<Void, Never>] = []
    private var bufferedReleases = 0

    func wait() async {
        if bufferedReleases > 0 {
            bufferedReleases -= 1
            return
        }

        await withCheckedContinuation { continuation in
            continuations.append(continuation)
        }
    }

    func resumeOne() {
        if !continuations.isEmpty {
            continuations.removeFirst().resume()
        } else {
            bufferedReleases += 1
        }
    }

    func resumeAll() {
        let pending = continuations
        continuations.removeAll()
        for continuation in pending {
            continuation.resume()
        }
    }
}

private actor ResumeDataRecorder {
    private var sawResumeData = false

    func record(_ resumeData: Data?) {
        if resumeData != nil {
            sawResumeData = true
        }
    }

    func snapshot() -> Bool {
        sawResumeData
    }
}

private actor TransferRequestRecorder {
    struct Snapshot: Equatable {
        let usedResumeData: Bool
        let url: String?
        let requestHeaders: [String: String]?

        init(usedResumeData: Bool, url: String?, requestHeaders: [String: String]? = nil) {
            self.usedResumeData = usedResumeData
            self.url = url
            self.requestHeaders = requestHeaders
        }
    }

    private var snapshots: [Snapshot] = []

    func record(request: DownloadManager.TransferRequest) {
        snapshots.append(
            Snapshot(
                usedResumeData: request.resumeData != nil,
                url: request.url?.absoluteString,
                requestHeaders: request.requestHeaders
            )
        )
    }

    func snapshot() -> [Snapshot] {
        snapshots
    }
}

private actor RemoteCleanupRecorder {
    private var cleanedContexts: [StreamRecoveryContext] = []

    func record(_ context: StreamRecoveryContext) {
        cleanedContexts.append(context)
    }

    func snapshot() -> [StreamRecoveryContext] {
        cleanedContexts
    }
}

@Suite(.serialized)
struct DownloadManagerTestsRootdownloadmanagertests {
    @Test func downloadTransferErrorDescriptionsRemainUserFacing() {
        let badStatus = DownloadTransferError.badHTTPStatus(429)
        let insufficientSpace = DownloadTransferError.insufficientDiskSpace(required: 10_000, available: -1)
        let paused = DownloadTransferError.resumeDataProduced(Data("resume".utf8))

        #expect(badStatus.errorDescription == "Download failed with HTTP 429.")
        #expect(insufficientSpace.errorDescription?.contains("Not enough free space to start this download.") == true)
        #expect(insufficientSpace.errorDescription?.contains("only") == true)
        #expect(insufficientSpace.errorDescription?.contains("is available.") == true)
        #expect(paused.errorDescription == "Download paused.")
    }

    @Test func retryingTaskWithInvalidPersistedStreamURLFailsWithoutPerformerInvocation() async throws {
        let (database, rootDir) = try await makeDatabase(named: "download-manager-retry-invalid-stream-url.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        let callCounter = AttemptCounter()
        let performer: DownloadManager.DownloadPerformer = { _, _, _ in
            _ = await callCounter.next()
            throw URLError(.timedOut)
        }

        let persisted = DownloadTask(
            id: "invalid-url-task",
            mediaId: "tt-invalid-url",
            streamURL: ":::/not a valid url",
            fileName: "invalid-stream-url.mkv",
            totalBytes: 1_024
        )
        try await database.saveDownloadTask(persisted)

        let manager = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: performer,
            resumePersistedDownloadsOnInit: false
        )

        try await manager.retryDownload(id: persisted.id)

        let failed = try await waitForStatus(database: database, id: persisted.id, expected: .failed)
        #expect(failed.errorMessage != nil)
        #expect(failed.errorMessage?.contains("bad URL") == true)
        #expect(await callCounter.snapshot() == 0)
    }

    @Test func retryingHostlessPersistedStreamURLWithoutResumeDataSkipsPerformer() async throws {
        let (database, rootDir) = try await makeDatabase(named: "download-manager-retry-hostless-stream-url-no-resume.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        let callCounter = AttemptCounter()
        let performer: DownloadManager.DownloadPerformer = { _, _, _ in
            _ = await callCounter.next()
            throw URLError(.timedOut)
        }

        let persisted = DownloadTask(
            id: "hostless-no-resume-task",
            mediaId: "tt-hostless-no-resume",
            streamURL: "http://",
            fileName: "hostless-no-resume.mkv",
            status: .failed,
            progress: 0.15,
            bytesWritten: 150,
            totalBytes: 1_000
        )
        try await database.saveDownloadTask(persisted)

        let manager = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: performer,
            resumePersistedDownloadsOnInit: false
        )

        try await manager.retryDownload(id: persisted.id)

        let failed = try await waitForStatus(database: database, id: persisted.id, expected: .failed)
        #expect(failed.errorMessage != nil)
        #expect(failed.errorMessage?.contains("bad URL") == true)
        #expect(await callCounter.snapshot() == 0)
    }

    @Test func retryingMissingPersistedStreamURLWithoutRefresherFailsWithoutPerformerInvocation() async throws {
        let (database, rootDir) = try await makeDatabase(named: "download-manager-retry-missing-stream-url-no-refresher.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        let callCounter = AttemptCounter()
        let performer: DownloadManager.DownloadPerformer = { _, _, _ in
            _ = await callCounter.next()
            throw URLError(.timedOut)
        }

        let recoveryContext = try #require(
            StreamRecoveryContext(
                infoHash: "missing-stream-no-refresher-context",
                preferredService: .realDebrid,
                seasonNumber: 1,
                episodeNumber: 1
            )
        )

        let persisted = DownloadTask(
            id: "missing-no-refresher-task",
            mediaId: "tt-missing-refresher",
            streamURL: nil,
            fileName: "missing-stream-no-refresher.mkv",
            status: .failed,
            progress: 0.11,
            bytesWritten: 110,
            totalBytes: 1_000,
            mediaTitle: "Missing Stream",
            mediaType: "movie",
            recoveryContextJSON: try recoveryContext.jsonString()
        )
        try await database.saveDownloadTask(persisted)

        let manager = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: performer,
            resumePersistedDownloadsOnInit: false
        )

        try await manager.retryDownload(id: persisted.id)

        let failed = try await waitForStatus(database: database, id: persisted.id, expected: .failed)
        #expect(failed.errorMessage != nil)
        #expect(failed.errorMessage?.contains("bad URL") == true)
        #expect(await callCounter.snapshot() == 0)
    }

    @Test func invalidPersistedStreamURLOnStartupDoesNotInvokePerformer() async throws {
        let (database, rootDir) = try await makeDatabase(named: "download-manager-startup-invalid-stream-url.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        let callCounter = AttemptCounter()
        let performer: DownloadManager.DownloadPerformer = { _, _, _ in
            _ = await callCounter.next()
            throw URLError(.timedOut)
        }

        let persisted = DownloadTask(
            id: "startup-invalid-url-task",
            mediaId: "tt-startup-invalid-url",
            streamURL: ":::///@@@",
            fileName: "startup-invalid-stream-url.mkv",
            status: .downloading,
            progress: 0.42,
            bytesWritten: 420,
            totalBytes: 1_024
        )
        try await database.saveDownloadTask(persisted)

        _ = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: performer
        )

        let failed = try await waitForStatus(database: database, id: persisted.id, expected: .failed)
        #expect(failed.errorMessage?.contains("bad URL") == true)
        #expect(await callCounter.snapshot() == 0)
    }

    @Test func startupWithHostlessPersistedStreamURLWithoutResumeDataSkipsPerformer() async throws {
        let (database, rootDir) = try await makeDatabase(named: "download-manager-startup-hostless-stream-url-no-resume.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        let callCounter = AttemptCounter()
        let performer: DownloadManager.DownloadPerformer = { _, _, _ in
            _ = await callCounter.next()
            throw URLError(.timedOut)
        }

        let persisted = DownloadTask(
            id: "startup-hostless-no-resume-url-task",
            mediaId: "tt-startup-hostless-no-resume",
            streamURL: "http://",
            fileName: "startup-hostless-no-resume.mkv",
            status: .downloading,
            progress: 0.3,
            bytesWritten: 300,
            totalBytes: 1_000
        )
        try await database.saveDownloadTask(persisted)

        _ = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: performer
        )

        let failed = try await waitForStatus(database: database, id: persisted.id, expected: .failed)
        #expect(failed.errorMessage?.contains("bad URL") == true)
        #expect(await callCounter.snapshot() == 0)
    }

    @Test func missingPersistedStreamURLOnStartupUsesRefresherForResolution() async throws {
        let (database, rootDir) = try await makeDatabase(named: "download-manager-startup-missing-stream-url.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        let recoveryContext = try #require(
            StreamRecoveryContext(
                infoHash: "streamless-startup-context",
                preferredService: .realDebrid,
                seasonNumber: 4,
                episodeNumber: 8
            )
        )
        let refresherCallCounter = AttemptCounter()

        let persisted = DownloadTask(
            id: "startup-missing-stream-url",
            mediaId: "tt-startup-missing-url",
            streamURL: nil,
            fileName: "startup-missing-stream-url.mkv",
            status: .downloading,
            progress: 0.5,
            bytesWritten: 500,
            totalBytes: 1_000,
            mediaTitle: "Startup Missing Stream URL",
            mediaType: "series",
            seasonNumber: 4,
            episodeNumber: 8,
            recoveryContextJSON: try recoveryContext.jsonString()
        )
        try await database.saveDownloadTask(persisted)

        let manager = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: makeSuccessfulPerformer(bytes: 1_000),
            linkRefresher: { _ in
                _ = await refresherCallCounter.next()
                return URL(string: "https://cdn.example.com/resolved-startup.mkv")!
            }
        )

        _ = manager

        let completed = try await waitForStatus(database: database, id: persisted.id, expected: .completed)
        #expect(completed.recoveryContext?.infoHash == recoveryContext.infoHash)
        #expect(await refresherCallCounter.snapshot() == 1)
    }

    @Test func retryingTaskWithoutPersistedStreamURLUsesRefresher() async throws {
        let (database, rootDir) = try await makeDatabase(named: "download-manager-retry-missing-stream-url.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        let recoveryContext = try #require(
            StreamRecoveryContext(
                infoHash: "streamless-retry-context",
                preferredService: .realDebrid,
                seasonNumber: 2,
                episodeNumber: 11
            )
        )
        let refresherCallCounter = AttemptCounter()

        let persisted = DownloadTask(
            id: "retry-missing-stream-url",
            mediaId: "tt-retry-missing-url",
            streamURL: nil,
            fileName: "retry-missing-stream-url.mkv",
            status: .failed,
            progress: 0.25,
            bytesWritten: 250,
            totalBytes: 1_000,
            mediaTitle: "Retry Missing Stream URL",
            mediaType: "series",
            seasonNumber: 2,
            episodeNumber: 11,
            recoveryContextJSON: try recoveryContext.jsonString()
        )
        try await database.saveDownloadTask(persisted)

        let manager = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: makeSuccessfulPerformer(bytes: 1_000),
            linkRefresher: { _ in
                _ = await refresherCallCounter.next()
                return URL(string: "https://cdn.example.com/resolved-retry.mkv")!
            },
            resumePersistedDownloadsOnInit: false
        )

        try await manager.retryDownload(id: persisted.id)

        let completed = try await waitForStatus(database: database, id: persisted.id, expected: .completed)
        #expect(completed.recoveryContext?.infoHash == recoveryContext.infoHash)
        #expect(await refresherCallCounter.snapshot() == 1)
    }

    @Test func retryingTaskWithHostlessPersistedStreamURLAndResumeDataUsesPerformer() async throws {
        let (database, rootDir) = try await makeDatabase(named: "download-manager-retry-resume-hostless-url.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        let attemptCounter = AttemptCounter()
        let resumeDataRecorder = ResumeDataRecorder()

        let persisted = DownloadTask(
            id: "hostless-resume-url-task",
            mediaId: "tt-resume-hostless",
            streamURL: "http://",
            fileName: "hostless-resume.mkv",
            status: .failed,
            progress: 0.15,
            bytesWritten: 150,
            totalBytes: 1_000,
            resumeDataBase64: Data("resume-data".utf8).base64EncodedString()
        )

        try await database.saveDownloadTask(persisted)

        let manager = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: { _, _, _ in
                _ = await attemptCounter.next()
                await resumeDataRecorder.record(Data("resume-data".utf8))
                let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                let data = Data(repeating: 0x55, count: 1_000)
                try data.write(to: tempURL)
                let response = URLResponse(
                    url: URL(string: "https://cdn.example.com/resumed-hostless.mkv")!,
                    mimeType: "video/x-matroska",
                    expectedContentLength: data.count,
                    textEncodingName: nil
                )
                return (tempURL, response)
            }
        )

        try await manager.retryDownload(id: persisted.id)
        let completed = try await waitForStatus(database: database, id: persisted.id, expected: .completed, timeoutSeconds: 10)

        #expect(await attemptCounter.snapshot() == 1)
        #expect(await resumeDataRecorder.snapshot())
        #expect(completed.status == .completed)
    }

    @Test func startupWithHostlessPersistedStreamURLAndResumeDataUsesPerformer() async throws {
        let (database, rootDir) = try await makeDatabase(named: "download-manager-startup-resume-hostless-url.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        let attemptCounter = AttemptCounter()
        let resumeDataRecorder = ResumeDataRecorder()

        let persisted = DownloadTask(
            id: "startup-hostless-resume-url-task",
            mediaId: "tt-startup-resume-hostless",
            streamURL: "http://",
            fileName: "startup-hostless-resume.mkv",
            status: .downloading,
            progress: 0.3,
            bytesWritten: 300,
            totalBytes: 1_000,
            resumeDataBase64: Data("resume-data".utf8).base64EncodedString()
        )
        try await database.saveDownloadTask(persisted)

        let performer: DownloadManager.DownloadPerformer = { _, _, _ in
            _ = await attemptCounter.next()
            await resumeDataRecorder.record(Data("resume-data".utf8))
            let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let data = Data(repeating: 0x66, count: 1_000)
            try data.write(to: tempURL)
            let response = URLResponse(
                url: URL(string: "https://cdn.example.com/resumed-hostless.mkv")!,
                mimeType: "video/x-matroska",
                expectedContentLength: data.count,
                textEncodingName: nil
            )
            return (tempURL, response)
        }

        _ = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: performer
        )

        let completed = try await waitForStatus(database: database, id: persisted.id, expected: .completed)

        #expect(await attemptCounter.snapshot() == 1)
        #expect(await resumeDataRecorder.snapshot())
        #expect(completed.status == .completed)
    }

    @Test func retryingTaskWithFileStreamURLInvokesPerformer() async throws {
        let (database, rootDir) = try await makeDatabase(named: "download-manager-retry-file-url.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        let attemptCounter = AttemptCounter()

        let persisted = DownloadTask(
            id: "file-url-task",
            mediaId: "tt-file-url",
            streamURL: "file:///tmp/example.mkv",
            fileName: "file-url.mkv",
            status: .failed,
            progress: 0.2,
            bytesWritten: 200,
            totalBytes: 1_000
        )

        try await database.saveDownloadTask(persisted)

        let manager = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: { _, _, _ in
                _ = await attemptCounter.next()
                let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                let data = Data(repeating: 0x77, count: 1_000)
                try data.write(to: tempURL)
                let response = URLResponse(
                    url: URL(string: "file:///tmp/example.mkv")!,
                    mimeType: "video/x-matroska",
                    expectedContentLength: data.count,
                    textEncodingName: nil
                )
                return (tempURL, response)
            }
        )

        try await manager.retryDownload(id: persisted.id)
        _ = try await waitForStatus(database: database, id: persisted.id, expected: .completed)
        #expect(await attemptCounter.snapshot() == 1)
    }

    @Test func retryWaitsForCancelledTransferTeardownBeforeRestarting() async throws {
        let (database, rootDir) = try await makeDatabase(named: "download-manager-retry-cancel.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let attemptCounter = AttemptCounter()
        let recorder = RetryCancellationRecorder()
        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)

        let performer: DownloadManager.DownloadPerformer = { _, _, cancellationController in
            let attempt = await attemptCounter.next()
            if attempt == 1 {
                _ = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    cancellationController.register {
                        Task { await recorder.markFirstAttemptCancelled() }
                        continuation.resume(throwing: CancellationError())
                    }
                }
            }

            await recorder.markSecondAttemptStarted()
            let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let data = Data(repeating: 0x3C, count: 256)
            try data.write(to: tempURL)
            let response = URLResponse(
                url: URL(string: "https://cdn.example.com/restart.mkv")!,
                mimeType: "video/x-matroska",
                expectedContentLength: 256,
                textEncodingName: nil
            )
            return (tempURL, response)
        }

        let manager = DownloadManager(database: database, downloadsDirectory: downloadsDir, performer: performer)
        let task = try await manager.enqueueDownload(stream: makeStream(name: "restart.mkv", sizeBytes: 256), mediaId: "tt107", episodeId: nil)
        _ = try await waitForStatus(database: database, id: task.id, expected: .downloading)

        try await manager.retryDownload(id: task.id)

        let completed = try await waitForStatus(database: database, id: task.id, expected: .completed)
        let (cancelledAt, secondStartedAt) = await recorder.snapshot()
        #expect(completed.status == .completed)
        #expect(cancelledAt != nil)
        #expect(secondStartedAt != nil)
        if let cancelledAt, let secondStartedAt {
            #expect(secondStartedAt >= cancelledAt)
        }
    }

    @Test func retryPreservesProgressWhenResumeDataIsProduced() async throws {
        let (database, rootDir) = try await makeDatabase(named: "download-manager-retry-resume-data.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        let secondAttemptGate = BlockingDownloadGate()
        let resumeRecorder = ResumeDataRecorder()
        let producedResumeData = Data("resume-point".utf8)
        let performer: DownloadManager.DownloadPerformer = { request, progressHandler, cancellationController in
            await resumeRecorder.record(request.resumeData)
            if request.resumeData == nil {
                progressHandler(200, 200, 1_000)
                return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(URL, URLResponse), Error>) in
                    cancellationController.register {
                        continuation.resume(throwing: DownloadTransferError.resumeDataProduced(producedResumeData))
                    }
                }
            }

            await secondAttemptGate.wait()
            let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let data = Data(repeating: 0x7C, count: 1_000)
            try data.write(to: tempURL)
            let response = URLResponse(
                url: URL(string: "https://cdn.example.com/resume-produced.mkv")!,
                mimeType: "video/x-matroska",
                expectedContentLength: data.count,
                textEncodingName: nil
            )
            return (tempURL, response)
        }

        let manager = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: performer
        )

        let task = try await manager.enqueueDownload(
            stream: makeStream(name: "resume-produced.mkv", sizeBytes: 1_000),
            mediaId: "tt108",
            episodeId: nil
        )
        _ = try await waitForStatus(database: database, id: task.id, expected: .downloading)
        _ = try await waitForProgress(database: database, id: task.id, minimum: 0.2)

        try await manager.retryDownload(id: task.id)

        let resumed = try await waitForStatus(database: database, id: task.id, expected: .downloading)
        #expect(abs(resumed.progress - 0.2) < 0.001)
        #expect(resumed.bytesWritten == 200)
        #expect(resumed.resumeData == nil) // replay data is retained outside SQLite

        var sawResumeData = false
        for _ in 0..<20 {
            if await resumeRecorder.snapshot() {
                sawResumeData = true
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(sawResumeData)

        await secondAttemptGate.resume()
        let completed = try await waitForStatus(database: database, id: task.id, expected: .completed)
        #expect(completed.resumeData == nil)
    }

    @Test func recoveryBackedDownloadsRetryInSameSessionWithoutPersistingReplayableTransportState() async throws {
        let (database, rootDir) = try await makeDatabase(named: "download-manager-recovery-runtime-retry.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let recorder = TransferRequestRecorder()
        let attempts = AttemptCounter()
        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        let replayableURL = URL(string: "https://cdn.example.com/runtime-retry.mkv?token=abc123")!
        let recoveryContext = try #require(
            StreamRecoveryContext(
                infoHash: "abababababababababababababababababababab",
                preferredService: .realDebrid,
                seasonNumber: 1,
                episodeNumber: 6
            )
        )

        let performer: DownloadManager.DownloadPerformer = { request, _, _ in
            await recorder.record(request: request)
            let attempt = await attempts.next()
            if attempt == 1 {
                throw DownloadManagerTestError.timeout
            }

            let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let data = Data(repeating: 0x44, count: 512)
            try data.write(to: tempURL)
            let response = URLResponse(
                url: replayableURL,
                mimeType: "video/x-matroska",
                expectedContentLength: data.count,
                textEncodingName: nil
            )
            return (tempURL, response)
        }

        let manager = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: performer
        )

        let task = try await manager.enqueueDownload(
            stream: StreamInfo(
                streamURL: replayableURL,
                quality: .hd1080p,
                codec: .h264,
                audio: .aac,
                source: .webDL,
                hdr: .sdr,
                fileName: "RuntimeRetry.S01E06.mkv",
                sizeBytes: 512,
                debridService: DebridServiceType.realDebrid.rawValue,
                recoveryContext: recoveryContext
            ),
            mediaId: "tt-runtime-retry",
            episodeId: "ep-6"
        )

        let failed = try await waitForStatus(database: database, id: task.id, expected: .failed)
        #expect(failed.persistedStreamURL == nil)
        #expect(failed.resumeData == nil)

        try await manager.retryDownload(id: task.id)

        let completed = try await waitForStatus(database: database, id: task.id, expected: .completed)
        #expect(completed.persistedStreamURL == nil)
        #expect(completed.resumeData == nil)

        let requests = await recorder.snapshot()
        #expect(requests == [
            .init(usedResumeData: false, url: replayableURL.absoluteString),
            .init(usedResumeData: false, url: replayableURL.absoluteString),
        ])
    }

    @Test func invalidFileNamesAreSanitizedBeforeSaving() async throws {
        let (database, rootDir) = try await makeDatabase(named: "download-manager-sanitized-filename.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        let manager = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: makeSuccessfulPerformer(bytes: 128),
            resumePersistedDownloadsOnInit: false
        )

        let task = try await manager.enqueueDownload(
            stream: makeStream(name: "bad/file:name*?.mkv", sizeBytes: 128),
            mediaId: "tt-invalid-name",
            episodeId: nil
        )

        let completed = try await waitForStatus(database: database, id: task.id, expected: .completed)
        let expectedFileName = "bad_file_name__.mkv"
        #expect(completed.fileName == expectedFileName)
        let storedPath = try #require(completed.destinationPath)
        #expect(URL(fileURLWithPath: storedPath).lastPathComponent == expectedFileName)
        #expect(!storedPath.contains("bad/file"))
        #expect(!storedPath.contains(":"))
        #expect(!storedPath.contains("*"))
        #expect(!storedPath.contains("?"))
    }

    @Test func filenameFromWhitespaceSanitizesToRandomDownloadName() async throws {
        let (database, rootDir) = try await makeDatabase(named: "download-manager-whitespace-filename.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        let manager = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: makeSuccessfulPerformer(bytes: 256),
            resumePersistedDownloadsOnInit: false
        )

        let task = try await manager.enqueueDownload(stream: makeStream(name: "   ", sizeBytes: 256), mediaId: "tt-whitespace", episodeId: nil)
        let completed = try await waitForStatus(database: database, id: task.id, expected: .completed)
        let sanitized = completed.fileName

        #expect(sanitized.hasPrefix("download-"))
        #expect(sanitized.hasSuffix(".mp4"))
        #expect(sanitized.contains(" ") == false)
        #expect(!sanitized.isEmpty)
        #expect(FileManager.default.fileExists(atPath: try #require(completed.destinationPath)))
    }

    @Test func dotFileNamesSanitizeToRandomDownloadName() async throws {
        let names = [".", ".."]
        let (database, rootDir) = try await makeDatabase(named: "download-manager-dot-filename.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        let manager = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: makeSuccessfulPerformer(bytes: 64),
            resumePersistedDownloadsOnInit: false
        )

        for name in names {
            let task = try await manager.enqueueDownload(
                stream: makeStream(name: name, sizeBytes: 64),
                mediaId: "tt-dot-\(name == "." ? "single" : "double")",
                episodeId: nil
            )
            let completed = try await waitForStatus(database: database, id: task.id, expected: .completed)
            let sanitized = completed.fileName

            #expect(sanitized.hasPrefix("download-"))
            #expect(sanitized.hasSuffix(".mp4"))
            #expect(sanitized.contains(" ") == false)
            #expect(sanitized.contains("/") == false)
            #expect(sanitized.contains("\\") == false)
            #expect(!sanitized.isEmpty)
        }
    }

    @Test func distinctInvalidFileNamesCanStillCollideAfterSanitization() async throws {
        let (database, rootDir) = try await makeDatabase(named: "download-manager-sanitized-collision.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        let expectedFirstName = "same_name_.mkv"
        let expectedSecondName = "same_name_ (1).mkv"

        let firstAttemptGate = BlockingDownloadGate()
        let attemptCounter = AttemptCounter()
        let performer: DownloadManager.DownloadPerformer = { _, _, _ in
            if await attemptCounter.next() == 1 {
                await firstAttemptGate.wait()
            }

            let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let data = Data(repeating: 0x22, count: 256)
            try data.write(to: tempURL)
            let response = URLResponse(
                url: URL(string: "https://cdn.example.com/video.mkv")!,
                mimeType: "video/x-matroska",
                expectedContentLength: data.count,
                textEncodingName: nil
            )
            return (tempURL, response)
        }

        let manager = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: performer,
            resumePersistedDownloadsOnInit: false
        )

        let first = try await manager.enqueueDownload(
            stream: makeStream(name: "same/name?.mkv", sizeBytes: 256),
            mediaId: "tt-sanitized-a",
            episodeId: nil
        )
        let second = try await manager.enqueueDownload(
            stream: makeStream(name: "same:name?.mkv", sizeBytes: 256),
            mediaId: "tt-sanitized-b",
            episodeId: nil
        )
        await firstAttemptGate.resume()

        let firstCompleted = try await waitForStatus(database: database, id: first.id, expected: .completed)
        let secondCompleted = try await waitForStatus(database: database, id: second.id, expected: .completed)

        let firstName = URL(fileURLWithPath: try #require(firstCompleted.destinationPath)).lastPathComponent
        let secondName = URL(fileURLWithPath: try #require(secondCompleted.destinationPath)).lastPathComponent

        #expect(firstName == expectedFirstName)
        #expect(secondName == expectedSecondName)
        #expect(firstName != secondName)
    }

    @Test func existingDestinationFileForcesCollisionSuffix() async throws {
        let (database, rootDir) = try await makeDatabase(named: "download-manager-existing-file-collision.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloadsDir, withIntermediateDirectories: true)
        let preExisting = downloadsDir.appendingPathComponent("already-used.mkv")
        try Data([0x22]).write(to: preExisting)

        let manager = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: makeSuccessfulPerformer(bytes: 256),
            resumePersistedDownloadsOnInit: false
        )

        let task = try await manager.enqueueDownload(
            stream: makeStream(name: "already-used.mkv", sizeBytes: 256),
            mediaId: "tt-existing-file",
            episodeId: nil
        )

        let completed = try await waitForStatus(database: database, id: task.id, expected: .completed)
        let completedPath = URL(fileURLWithPath: try #require(completed.destinationPath))

        #expect(completedPath.lastPathComponent == "already-used (1).mkv")
        #expect(completedPath.path != preExisting.path)
        #expect(FileManager.default.fileExists(atPath: completedPath.path))
        #expect(FileManager.default.fileExists(atPath: preExisting.path))
    }

    private func schedulerCapsConcurrentDownloadsAndStartsQueuedWorkWhenSlotFrees() async throws {
        let (database, rootDir) = try await makeDatabase(named: "download-manager-concurrency.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        let gate = BlockingDownloadGate()
        let attemptCounter = AttemptCounter()
        let manager = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: { _, _, _ in
                let attempt = await attemptCounter.next()
                if attempt == 1 {
                    await gate.wait()
                }
                let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                let data = Data(repeating: 0x21, count: 256)
                try data.write(to: tempURL)
                let response = URLResponse(
                    url: URL(string: "https://cdn.example.com/queued.mkv")!,
                    mimeType: "video/x-matroska",
                    expectedContentLength: data.count,
                    textEncodingName: nil
                )
                return (tempURL, response)
            },
            maxConcurrentTransfers: 1
        )

        let first = try await manager.enqueueDownload(stream: makeStream(name: "first.mkv"), mediaId: "tt201", episodeId: nil)
        let second = try await manager.enqueueDownload(stream: makeStream(name: "second.mkv"), mediaId: "tt202", episodeId: nil)

        var firstStarted = false
        for _ in 0..<200 {
            if await attemptCounter.snapshot() >= 1 {
                firstStarted = true
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        guard firstStarted else { throw DownloadManagerTestError.timeout }

        let queued = try #require(try await database.fetchDownloadTask(id: second.id))
        #expect(queued.status == .queued)

        await gate.resume()
        _ = try await waitForStatus(database: database, id: first.id, expected: .completed, timeoutSeconds: 30)
        _ = try await waitForStatus(database: database, id: second.id, expected: .completed, timeoutSeconds: 30)
        #expect(await attemptCounter.snapshot() == 2)
    }

    @Test func failedDownloadWithCompletedDestinationRepairsOnStartup() async throws {
        let (database, rootDir) = try await makeDatabase(named: "download-manager-failed-startup-repair.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloadsDir, withIntermediateDirectories: true)
        let destinationURL = downloadsDir.appendingPathComponent("failed-startup-repair.mkv")
        try Data(repeating: 0x3A, count: 384).write(to: destinationURL)

        let attempts = AttemptCounter()
        let task = DownloadTask(
            id: "failed-startup-repair",
            mediaId: "tt-failed-repair",
            streamURL: "https://cdn.example.com/failed-startup-repair.mkv",
            fileName: "failed-startup-repair.mkv",
            status: .failed,
            progress: 0.99,
            bytesWritten: 384,
            totalBytes: 384,
            destinationPath: destinationURL.path,
            errorMessage: "Completion persistence interrupted"
        )
        try await database.saveDownloadTask(task)

        _ = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: { _, _, _ in
                _ = await attempts.next()
                throw DownloadManagerTestError.timeout
            }
        )

        let repaired = try await waitForStatus(database: database, id: task.id, expected: .completed)
        #expect(await attempts.snapshot() == 0)
        #expect(repaired.progress == 1)
        #expect(repaired.destinationURL?.path == destinationURL.path)
        #expect(repaired.errorMessage == nil)
    }

    @Test func persistedInFlightDownloadResumesAfterManagerRecreate() async throws {
        let (database, rootDir) = try await makeDatabase(named: "download-manager-resume.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        let recoveryContext = StreamRecoveryContext(
            infoHash: "abcdefabcdefabcdefabcdefabcdefabcdefabcd",
            preferredService: .realDebrid,
            seasonNumber: 3,
            episodeNumber: 7
        )!
        let persisted = DownloadTask(
            mediaId: "tt150",
            episodeId: "tmdb-123-s3e7",
            streamURL: "https://cdn.example.com/resume.mkv",
            fileName: "resume.mkv",
            status: .downloading,
            progress: 0.42,
            bytesWritten: 420,
            totalBytes: 1_000,
            destinationPath: nil,
            errorMessage: "stale",
            mediaTitle: "Resume Test",
            mediaType: "series",
            seasonNumber: 3,
            episodeNumber: 7,
            episodeTitle: "Resume",
            recoveryContextJSON: try recoveryContext.jsonString()
        )
        try await database.saveDownloadTask(persisted)

        _ = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: makeSuccessfulPerformer(bytes: 1_000)
        )

        let completed = try await waitForStatus(database: database, id: persisted.id, expected: .completed)
        #expect(completed.status == .completed)
        #expect(completed.progress == 1.0)
        #expect(completed.errorMessage == nil)
        #expect(completed.recoveryContext?.infoHash == recoveryContext.infoHash)
        #expect(completed.recoveryContext?.preferredService == recoveryContext.preferredService)
        #expect(completed.recoveryContext?.seasonNumber == recoveryContext.seasonNumber)
        #expect(completed.recoveryContext?.episodeNumber == recoveryContext.episodeNumber)
    }

    @Test func refreshedRecoveryDownloadCompletesAfterExpiredHTTPStatus() async throws {
        let (database, rootDir) = try await makeDatabase(named: "download-manager-refresh-http-success.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let recorder = TransferRequestRecorder()
        let attemptCounter = AttemptCounter()
        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        let freshURL = URL(string: "https://cdn.example.com/fresh-http-success.mkv?token=fresh")!
        let recoveryContext = StreamRecoveryContext(
            infoHash: "abcdefabcdefabcdefabcdefabcdefabcdef1234",
            preferredService: .realDebrid
        )!

        let persisted = DownloadTask(
            id: "refresh-http-success",
            mediaId: "tt-refresh-http-success",
            streamURL: "https://cdn.example.com/stale-http-success.mkv?token=stale",
            fileName: "refresh-http-success.mkv",
            status: .failed,
            progress: 0.5,
            bytesWritten: 500,
            totalBytes: 1_000,
            mediaTitle: "Refresh HTTP Success",
            recoveryContextJSON: try recoveryContext.jsonString(),
            expectedBytes: 1_000,
            resumeDataBase64: Data("stale-resume".utf8).base64EncodedString()
        )
        try await database.saveDownloadTask(persisted)

        let performer: DownloadManager.DownloadPerformer = { request, _, _ in
            await recorder.record(request: request)
            let attempt = await attemptCounter.next()
            if attempt == 1 {
                throw DownloadTransferError.badHTTPStatus(403)
            }

            let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let data = Data(repeating: 0x52, count: 1_000)
            try data.write(to: tempURL)
            let response = URLResponse(
                url: freshURL,
                mimeType: "video/x-matroska",
                expectedContentLength: data.count,
                textEncodingName: nil
            )
            return (tempURL, response)
        }

        let manager = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: performer,
            linkRefresher: { _ in freshURL },
            resumePersistedDownloadsOnInit: false
        )

        try await manager.retryDownload(id: persisted.id)

        let completed = try await waitForStatus(database: database, id: persisted.id, expected: .completed)
        #expect(completed.persistedStreamURL == nil)
        #expect(completed.resumeData == nil)
        #expect(completed.destinationURL != nil)
        if let destination = completed.destinationURL {
            #expect(FileManager.default.fileExists(atPath: destination.path))
        }

        let requests = await recorder.snapshot()
        #expect(requests == [
            .init(usedResumeData: false, url: freshURL.absoluteString),
            .init(usedResumeData: false, url: freshURL.absoluteString),
        ])
    }

    @Test func completedDownloadClearsPersistedStreamURL() async throws {
        let (database, rootDir) = try await makeDatabase(named: "download-manager-redacts-completed-url.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        let manager = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: makeSuccessfulPerformer(bytes: 512)
        )

        let task = try await manager.enqueueDownload(stream: makeStream(name: "redact-on-complete.mkv", sizeBytes: 512), mediaId: "tt151", episodeId: nil)
        let completed = try await waitForStatus(database: database, id: task.id, expected: .completed)

        #expect(completed.streamURL.isEmpty)
        #expect(completed.persistedStreamURL == nil)
    }

    @Test func moveFailureCleansTemporaryFile() async throws {
        let (database, rootDir) = try await makeDatabase(named: "download-manager-move-failure.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloadsDir, withIntermediateDirectories: true)

        let gate = BlockingDownloadGate()
        let tempURL = rootDir.appendingPathComponent("move-failure-temp.bin")
        let fileName = "move-failure.mkv"
        let destinationPath = downloadsDir.appendingPathComponent(fileName)

        let performer: DownloadManager.DownloadPerformer = { _, _, _ in
            await gate.wait()
            let data = Data(repeating: 0x33, count: 256)
            try data.write(to: tempURL)
            let response = URLResponse(
                url: URL(string: "https://cdn.example.com/move-failure.mkv")!,
                mimeType: "video/x-matroska",
                expectedContentLength: data.count,
                textEncodingName: nil
            )
            return (tempURL, response)
        }

        let manager = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: performer
        )

        let task = try await manager.enqueueDownload(stream: makeStream(name: fileName), mediaId: "tt152", episodeId: nil)
        _ = try await waitForStatus(database: database, id: task.id, expected: .downloading)

        try FileManager.default.createDirectory(at: destinationPath, withIntermediateDirectories: true)
        Task { await gate.resume() }

        let failed = try await waitForStatus(database: database, id: task.id, expected: .failed)
        #expect(failed.status == .failed)
        #expect(!FileManager.default.fileExists(atPath: tempURL.path))
    }

    @Test func retryDownloadWithoutTransportStateFailsWithoutInvokingPerformer() async throws {
        let (database, rootDir) = try await makeDatabase(named: "download-manager-root-retry-no-transport-state.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        let attemptCounter = AttemptCounter()

        let persisted = DownloadTask(
            id: "retry-no-transport-state",
            mediaId: "tt-retry-no-transport-state",
            fileName: "retry-no-transport-state.mkv",
            status: .failed,
            mediaTitle: "Retry no transport",
            mediaType: "movie"
        )
        try await database.saveDownloadTask(persisted)

        let manager = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: { _, _, _ in
                _ = await attemptCounter.next()
                let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try Data(repeating: 0x55, count: 1).write(to: tempURL)
                let response = URLResponse(
                    url: URL(string: "https://cdn.example.com/no-transport-retry.mkv")!,
                    mimeType: "video/x-matroska",
                    expectedContentLength: 1,
                    textEncodingName: nil
                )
                return (tempURL, response)
            },
            resumePersistedDownloadsOnInit: false
        )

        try await manager.retryDownload(id: persisted.id)
        let failed = try await waitForStatus(database: database, id: persisted.id, expected: .failed)

        #expect(failed.errorMessage != nil)
        #expect(await attemptCounter.snapshot() == 0)
    }

    @Test func retryHeaderedDirectDownloadUsesMutatedPersistedURLFromDatabase() async throws {
        let (database, rootDir) = try await makeDatabase(named: "download-manager-retry-direct-headers-mutate-persisted-url.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        let requestRecorder = TransferRequestRecorder()
        let attemptCounter = AttemptCounter()
        let originalURL = "https://cdn.example.com/direct-retry-headered-original.mkv"
        let mutatedURL = "https://cdn.example.com/direct-retry-headered-mutated.mkv"

        let performer: DownloadManager.DownloadPerformer = { request, _, _ in
            await requestRecorder.record(request: request)
            let attempt = await attemptCounter.next()
            if attempt == 1 {
                throw DownloadManagerTestError.timeout
            }

            guard let requestURL = request.url, requestURL.absoluteString == mutatedURL else {
                throw DownloadManagerTestError.timeout
            }

            let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let data = Data(repeating: 0x8D, count: 1_024)
            try data.write(to: tempURL)
            let response = URLResponse(
                url: request.url!,
                mimeType: "video/x-matroska",
                expectedContentLength: data.count,
                textEncodingName: nil
            )
            return (tempURL, response)
        }

        let manager = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: performer,
            resumePersistedDownloadsOnInit: false
        )

        let task = try await manager.enqueueDownload(
            stream: StreamInfo(
                streamURL: URL(string: originalURL)!,
                quality: .hd1080p,
                codec: .h264,
                audio: .aac,
                source: .webDL,
                hdr: .sdr,
                fileName: "direct-retry-headered.mkv",
                sizeBytes: 1_024,
                debridService: DebridServiceType.realDebrid.rawValue,
                requestHeaders: [
                    "User-Agent": "VPStudio",
                    "Referer": "https://app.example.com/"
                ]
            ),
            mediaId: "tt-retry-direct-headers-mutate",
            episodeId: nil
        )

        _ = try await waitForStatus(database: database, id: task.id, expected: .failed)

        var failedTask = try #require(await database.fetchDownloadTask(id: task.id))
        failedTask.streamURL = mutatedURL
        try await database.saveDownloadTask(failedTask)

        try await manager.retryDownload(id: task.id)

        let completed = try await waitForStatus(database: database, id: task.id, expected: .completed)
        let requests = await requestRecorder.snapshot()

        #expect(completed.status == .completed)
        let expectedHeaders = [
            "User-Agent": "VPStudio",
            "Referer": "https://app.example.com/"
        ]
        #expect(requests == [
            .init(usedResumeData: false, url: originalURL, requestHeaders: expectedHeaders),
            .init(usedResumeData: false, url: mutatedURL, requestHeaders: expectedHeaders),
        ])
        #expect(await attemptCounter.snapshot() == 2)
    }

    @Test func concurrentDownloadRejectsWhenEffectiveRemainingSpaceIsZero() async throws {
        let (database, rootDir) = try await makeDatabase(named: "download-manager-disk-space-concurrent-root.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        let attemptCounter = AttemptCounter()
        let gate = BlockingDownloadGate()

        let performer: DownloadManager.DownloadPerformer = { _, _, _ in
            let attempt = await attemptCounter.next()

            if attempt == 1 {
                await gate.wait()
            }

            let bytes = attempt == 1 ? 100 : 1
            let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let data = Data(repeating: 0x01, count: bytes)
            try data.write(to: tempURL)
            let response = URLResponse(
                url: URL(string: "https://cdn.example.com/concurrent-space-test.mkv")!,
                mimeType: "video/x-matroska",
                expectedContentLength: data.count,
                textEncodingName: nil
            )
            return (tempURL, response)
        }

        let manager = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: performer,
            maxConcurrentTransfers: 2,
            minimumFreeSpaceBufferBytes: 0,
            availableDiskSpace: { _ in 100 }
        )

        let firstTask = try await manager.enqueueDownload(
            stream: makeStream(name: "first.mkv", sizeBytes: 100),
            mediaId: "tt-concurrent-disk-space",
            episodeId: nil as String?
        )
        var firstStarted = false
        for _ in 0..<200 {
            if await attemptCounter.snapshot() >= 1 {
                firstStarted = true
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        guard firstStarted else { throw DownloadManagerTestError.timeout }

        do {
            _ = try await manager.enqueueDownload(
                stream: makeStream(name: "second.mkv", sizeBytes: 1),
                mediaId: "tt-concurrent-disk-space-2",
                episodeId: nil as String?
            )
            #expect(Bool(false))
        } catch let error as DownloadTransferError {
            if case let .insufficientDiskSpace(required, available) = error {
                #expect(required > 0)
                #expect(available == 0)
            } else {
                Issue.record("Expected insufficientDiskSpace, got \(error)")
            }
        }

        Task { await gate.resume() }
        _ = try await waitForStatus(database: database, id: firstTask.id, expected: .completed)
        #expect(await attemptCounter.snapshot() == 1)
    }

    @Test func retryDownloadFailsWhenDiskSpaceProviderThrowsDuringRetry() async throws {
        let (database, rootDir) = try await makeDatabase(named: "download-manager-retry-disk-space-provider-throw-root.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        let attemptCounter = AttemptCounter()

        let persisted = DownloadTask(
            id: "retry-disk-space-provider-throw",
            mediaId: "tt-retry-disk-space-provider",
            streamURL: "https://cdn.example.com/retry-space-provider.mkv",
            fileName: "retry-space-provider.mkv",
            status: .failed,
            expectedBytes: 1_000
        )
        try await database.saveDownloadTask(persisted)

        let manager = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: { _, _, _ in
                _ = await attemptCounter.next()
                let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                let data = Data(repeating: 0x11, count: 1)
                try data.write(to: tempURL)
                let response = URLResponse(
                    url: URL(string: "https://cdn.example.com/retry-space-provider.mkv")!,
                    mimeType: "video/x-matroska",
                    expectedContentLength: data.count,
                    textEncodingName: nil
                )
                return (tempURL, response)
            },
            availableDiskSpace: { _ in throw DownloadManagerTestError.timeout },
            resumePersistedDownloadsOnInit: false
        )

        try await manager.retryDownload(id: persisted.id)
        let failed = try await waitForStatus(database: database, id: persisted.id, expected: .failed)
        #expect(await attemptCounter.snapshot() == 0)
        #expect(failed.errorMessage != nil)
    }

    @Test func startupRecoveryBackedQueuedTaskWithInvalidHostFailsWithoutRefresherOrPerformer() async throws {
        let (database, rootDir) = try await makeDatabase(named: "download-manager-startup-recovery-invalid-host-no-refresher-root.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        let attemptCounter = AttemptCounter()

        let recoveryContext = try #require(
            StreamRecoveryContext(
                infoHash: "startup-recovery-invalid-host-99999999999999999999999999999999999999",
                preferredService: .realDebrid
            )
        )
        let persisted = DownloadTask(
            id: "startup-recovery-invalid-host",
            mediaId: "tt-startup-recovery-invalid-host",
            streamURL: "https:///invalid-host",
            fileName: "startup-recovery-invalid-host.mkv",
            status: .queued,
            recoveryContextJSON: try recoveryContext.jsonString()
        )
        try await database.saveDownloadTask(persisted)

        let manager = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: { _, _, _ in
                let _ = await attemptCounter.next()
                let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                let data = Data(repeating: 0xAA, count: 1)
                try data.write(to: tempURL)
                let response = URLResponse(
                    url: URL(string: "https://cdn.example.com/startup-recovery-invalid-host.mkv")!,
                    mimeType: "video/x-matroska",
                    expectedContentLength: data.count,
                    textEncodingName: nil
                )
                return (tempURL, response)
            },
            resumePersistedDownloadsOnInit: true
        )

        let failed = try await waitForStatus(database: database, id: persisted.id, expected: .failed)

        #expect(failed.errorMessage != nil)
        #expect(await attemptCounter.snapshot() == 0)
        _ = manager
    }

    @Test func removeDownloadSucceedsWhenCompletedFileIsMissing() async throws {
        let (database, rootDir) = try await makeDatabase(named: "download-manager-remove-missing-file-root.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloadsDir, withIntermediateDirectories: true)

        let fileURL = downloadsDir.appendingPathComponent("ghost.mkv")
        let task = DownloadTask(
            mediaId: "tt153",
            streamURL: "https://cdn.example.com/ghost.mkv",
            fileName: "ghost.mkv",
            status: .completed,
            progress: 1.0,
            bytesWritten: 64,
            totalBytes: 64,
            destinationPath: fileURL.path,
            mediaTitle: "Missing File",
            mediaType: "movie"
        )
        try await database.saveDownloadTask(task)

        let manager = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: makeSuccessfulPerformer(bytes: 1)
        )

        try await manager.removeDownload(id: task.id)

        #expect(try await database.fetchDownloadTask(id: task.id) == nil)
    }

    @Test func retryDirectDownloadUsesMutatedPersistedURLWhenNoCachedReplayStateExists() async throws {
        let (database, rootDir) = try await makeDatabase(named: "download-manager-retry-direct-mutate-persisted-url-root.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        let requestRecorder = TransferRequestRecorder()
        let attemptCounter = AttemptCounter()
        let originalURL = "https://cdn.example.com/direct-retry-original.mkv"
        let mutatedURL = "https://cdn.example.com/direct-retry-mutated.mkv"

        let performer: DownloadManager.DownloadPerformer = { request, _, _ in
            await requestRecorder.record(request: request)
            let attempt = await attemptCounter.next()
            if attempt == 1 {
                throw DownloadManagerTestError.timeout
            }

            let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let data = Data(repeating: 0x8C, count: 1_024)
            try data.write(to: tempURL)
            let response = URLResponse(
                url: request.url ?? URL(string: originalURL)!,
                mimeType: "video/x-matroska",
                expectedContentLength: data.count,
                textEncodingName: nil
            )
            return (tempURL, response)
        }

        let manager = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: performer,
            resumePersistedDownloadsOnInit: false
        )

        let task = try await manager.enqueueDownload(
            stream: StreamInfo(
                streamURL: URL(string: originalURL)!,
                quality: .hd1080p,
                codec: .h264,
                audio: .aac,
                source: .webDL,
                hdr: .sdr,
                fileName: "direct-retry-mutate.mkv",
                sizeBytes: 1_024,
                debridService: DebridServiceType.realDebrid.rawValue
            ),
            mediaId: "tt-retry-direct-mutate",
            episodeId: nil
        )

        _ = try await waitForStatus(database: database, id: task.id, expected: .failed)

        var failed = try await database.fetchDownloadTask(id: task.id)
        #expect(failed != nil)
        failed?.streamURL = mutatedURL
        if let updated = failed {
            try await database.saveDownloadTask(updated)
        }

        try await manager.retryDownload(id: task.id)
        let completed = try await waitForStatus(database: database, id: task.id, expected: .completed)
        let requests = await requestRecorder.snapshot()

        #expect(completed.status == .completed)
        #expect(requests == [
            .init(usedResumeData: false, url: originalURL),
            .init(usedResumeData: false, url: mutatedURL),
        ])
        #expect(await attemptCounter.snapshot() == 2)
    }

    @Test func startupQueuedTaskWithoutTransportStateFailsWithoutInvokingPerformer() async throws {
        let (database, rootDir) = try await makeDatabase(named: "download-manager-startup-no-transport-root.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        let performer = AttemptCounter()

        let persisted = DownloadTask(
            id: "startup-no-transport",
            mediaId: "tt-startup-no-transport",
            fileName: "startup-no-transport.mkv",
            status: .queued
        )
        try await database.saveDownloadTask(persisted)

        let manager = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: { _, _, _ in
                let _ = await performer.next()
                let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                let data = Data(repeating: 0x22, count: 1)
                try data.write(to: tempURL)
                let response = URLResponse(
                    url: URL(string: "https://cdn.example.com/startup-no-transport.mkv")!,
                    mimeType: "video/x-matroska",
                    expectedContentLength: data.count,
                    textEncodingName: nil
                )
                return (tempURL, response)
            }
        )

        let failed = try await waitForStatus(database: database, id: persisted.id, expected: .failed)
        #expect(failed.errorMessage != nil)
        #expect(await performer.snapshot() == 0)
        _ = manager
    }

    @Test func startupQueuedTaskWithInvalidHostFailsAsBadURLWithoutPerformer() async throws {
        let (database, rootDir) = try await makeDatabase(named: "download-manager-startup-invalid-host-root.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        let attemptCounter = AttemptCounter()

        let persisted = DownloadTask(
            id: "startup-invalid-host",
            mediaId: "tt-startup-invalid-host",
            streamURL: "https:///invalid-host",
            fileName: "startup-invalid-host.mkv",
            status: .queued
        )
        try await database.saveDownloadTask(persisted)

        let manager = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: { _, _, _ in
                let _ = await attemptCounter.next()
                let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                let data = Data(repeating: 0x3A, count: 1)
                try data.write(to: tempURL)
                let response = URLResponse(
                    url: URL(string: "https://cdn.example.com/invalid-host.mkv")!,
                    mimeType: "video/x-matroska",
                    expectedContentLength: data.count,
                    textEncodingName: nil
                )
                return (tempURL, response)
            }
        )

        let failed = try await waitForStatus(database: database, id: persisted.id, expected: .failed)
        #expect(failed.errorMessage != nil)
        #expect(await attemptCounter.snapshot() == 0)
        _ = manager
    }

    @Test func cancelDownloadForMissingTaskDoesNotThrowOrCreateRows() async throws {
        let (database, rootDir) = try await makeDatabase(named: "download-manager-cancel-missing-task-root.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        let manager = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: makeSuccessfulPerformer(bytes: 10)
        )

        await manager.cancelDownload(id: "missing-task-id")
        let tasks = try await manager.listDownloads()
        #expect(tasks.isEmpty)
    }

    @Test func cancelDirectDownloadDoesNotInvokeRemoteCleanup() async throws {
        let (database, rootDir) = try await makeDatabase(named: "download-manager-cancel-direct-no-cleanup-root.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        let cleanupCounter = AttemptCounter()

        let manager = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: makeDelayedPerformer(),
            remoteTransferCleaner: { _ in
                _ = await cleanupCounter.next()
            }
        )

        let task = try await manager.enqueueDownload(
            stream: makeStream(name: "cancel-direct-no-cleanup.mkv"),
            mediaId: "tt-cancel-direct-no-cleanup",
            episodeId: nil
        )
        _ = try await waitForStatus(database: database, id: task.id, expected: .downloading, timeoutSeconds: 10)

        await manager.cancelDownload(id: task.id)
        _ = try await waitForStatus(database: database, id: task.id, expected: .cancelled)
        #expect(await cleanupCounter.snapshot() == 0)
    }

    @Test func retryDownloadWithServerErrorDoesNotCallRefresher() async throws {
        let (database, rootDir) = try await makeDatabase(named: "download-manager-retry-server-error-no-refresh-root.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        let requestRecorder = TransferRequestRecorder()
        let attemptCounter = AttemptCounter()
        let refreshCounter = AttemptCounter()
        let staleURL = "https://cdn.example.com/non-recovery-non-expired-error.mkv?token=stale"

        let persisted = DownloadTask(
            id: "retry-server-error-no-refresh",
            mediaId: "tt-retry-server-error",
            streamURL: staleURL,
            fileName: "retry-recovery-server-error.mkv",
            status: .failed
        )
        try await database.saveDownloadTask(persisted)

        let manager = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: { request, _, _ in
                await requestRecorder.record(request: request)
                _ = await attemptCounter.next()
                throw DownloadTransferError.badHTTPStatus(500)
            },
            linkRefresher: { _ in
                _ = await refreshCounter.next()
                return URL(string: "https://cdn.example.com/retry-refresh-on-server-error.mkv")!
            },
            resumePersistedDownloadsOnInit: false
        )

        try await manager.retryDownload(id: persisted.id)
        let failed = try await waitForStatus(database: database, id: persisted.id, expected: .failed)
        let requests = await requestRecorder.snapshot()

        #expect(requests == [.init(usedResumeData: false, url: staleURL, requestHeaders: nil)])
        #expect(await attemptCounter.snapshot() == 1)
        #expect(await refreshCounter.snapshot() == 0)
        #expect(failed.errorMessage != nil)
        #expect(failed.status == .failed)
    }

    @Test func genericTransferErrorDoesNotTriggerAdditionalLinkRefresh() async throws {
        let (database, rootDir) = try await makeDatabase(named: "download-manager-retry-generic-error-no-refresh-root.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        let attemptCounter = AttemptCounter()
        let refreshCounter = AttemptCounter()
        let recoveryContext = try #require(
            StreamRecoveryContext(
                infoHash: "retry-generic-error-no-refresh-11111111111111111111111111111111",
                preferredService: .realDebrid
            )
        )

        let persisted = DownloadTask(
            id: "retry-generic-error-no-refresh",
            mediaId: "tt-retry-generic-error",
            streamURL: "https://cdn.example.com/retry-generic-error.mkv",
            fileName: "retry-generic-error.mkv",
            status: .failed,
            recoveryContextJSON: try recoveryContext.jsonString(),
            expectedBytes: 256
        )
        try await database.saveDownloadTask(persisted)

        let manager = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: { _, _, _ in
                _ = await attemptCounter.next()
                throw NSError(domain: "com.vpstudio.unit-test", code: 1001, userInfo: nil)
            },
            linkRefresher: { _ in
                _ = await refreshCounter.next()
                return URL(string: "https://cdn.example.com/retry-generic-fresh.mkv")!
            },
            resumePersistedDownloadsOnInit: false
        )

        try await manager.retryDownload(id: persisted.id)
        let failed = try await waitForStatus(database: database, id: persisted.id, expected: .failed)

        #expect(failed.errorMessage != nil)
        #expect(await attemptCounter.snapshot() == 1)
        #expect(await refreshCounter.snapshot() == 1)
    }

    @Test func retryPersistedDownloadUsesPersistedResumeDataFromDatabase() async throws {
        let (database, rootDir) = try await makeDatabase(named: "download-manager-retry-persisted-resume-data-root.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        let requestRecorder = TransferRequestRecorder()
        let resumeData = Data("persisted-resume".utf8)
        let persisted = DownloadTask(
            id: "retry-persisted-resume-data",
            mediaId: "tt-retry-persisted-resume-data",
            streamURL: "https://cdn.example.com/persisted-resume.mkv",
            fileName: "retry-persisted-resume.mkv",
            status: .failed,
            resumeDataBase64: resumeData.base64EncodedString()
        )
        try await database.saveDownloadTask(persisted)

        let manager = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: { request, _, _ in
                await requestRecorder.record(request: request)
                let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                let data = Data(repeating: 0x65, count: 512)
                try data.write(to: tempURL)
                let response = URLResponse(
                    url: request.url ?? URL(string: "https://cdn.example.com/persisted-resume.mkv")!,
                    mimeType: "video/x-matroska",
                    expectedContentLength: data.count,
                    textEncodingName: nil
                )
                return (tempURL, response)
            },
            resumePersistedDownloadsOnInit: false
        )

        try await manager.retryDownload(id: persisted.id)
        let completed = try await waitForStatus(database: database, id: persisted.id, expected: .completed)
        let requests = await requestRecorder.snapshot()

        #expect(requests == [.init(usedResumeData: true, url: persisted.streamURL, requestHeaders: nil)])
        #expect(completed.resumeData == nil)
        #expect(completed.destinationURL != nil)
    }

    @Test func directStreamRequestHeadersReachDownloadPerformer() async throws {
        let (database, rootDir) = try await makeDatabase(named: "download-manager-direct-stream-headers-root.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let recorder = TransferRequestRecorder()
        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        let streamURL = URL(string: "https://cdn.example.com/protected.mkv")!
        let stream = StreamInfo(
            streamURL: streamURL,
            quality: .hd1080p,
            codec: .h264,
            audio: .aac,
            source: .webDL,
            hdr: .sdr,
            fileName: "Protected.mkv",
            sizeBytes: 512,
            debridService: "Stremio",
            requestHeaders: [
                "User-Agent": "Stremio",
                "Referer": "https://app.strem.io/",
                "Bad\nHeader": "ignored"
            ]
        )

        let performer: DownloadManager.DownloadPerformer = { request, _, _ in
            await recorder.record(request: request)
            let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let data = Data(repeating: 0x44, count: 512)
            try data.write(to: tempURL)
            let response = URLResponse(
                url: streamURL,
                mimeType: "video/x-matroska",
                expectedContentLength: data.count,
                textEncodingName: nil
            )
            return (tempURL, response)
        }

        let manager = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: performer
        )

        let task = try await manager.enqueueDownload(stream: stream, mediaId: "tt-headers", episodeId: nil)
        _ = try await waitForStatus(database: database, id: task.id, expected: .completed)

        let requests = await recorder.snapshot()
        #expect(requests == [
            .init(
                usedResumeData: false,
                url: streamURL.absoluteString,
                requestHeaders: [
                    "User-Agent": "Stremio",
                    "Referer": "https://app.strem.io/"
                ]
            )
        ])
    }

    @Test func directStreamRequestHeadersSurviveRetry() async throws {
        let (database, rootDir) = try await makeDatabase(named: "download-manager-direct-stream-retry-headers-root.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let recorder = TransferRequestRecorder()
        let attemptCounter = AttemptCounter()
        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        let streamURL = URL(string: "https://cdn.example.com/protected.mkv")!
        let stream = StreamInfo(
            streamURL: streamURL,
            quality: .hd1080p,
            codec: .h264,
            audio: .aac,
            source: .webDL,
            hdr: .sdr,
            fileName: "Protected.Retry.mkv",
            sizeBytes: 512,
            debridService: "Stremio",
            requestHeaders: [
                "User-Agent": "Stremio",
                "Referer": "https://app.strem.io/",
                "Bad\nHeader": "ignored"
            ]
        )

        let performer: DownloadManager.DownloadPerformer = { request, _, _ in
            await recorder.record(request: request)
            let attempt = await attemptCounter.next()
            if attempt == 1 {
                throw DownloadManagerTestError.timeout
            }

            let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let data = Data(repeating: 0x58, count: 512)
            try data.write(to: tempURL)
            let response = URLResponse(
                url: streamURL,
                mimeType: "video/x-matroska",
                expectedContentLength: data.count,
                textEncodingName: nil
            )
            return (tempURL, response)
        }

        let manager = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: performer
        )

        let task = try await manager.enqueueDownload(stream: stream, mediaId: "tt-retry-headers", episodeId: nil)
        let failed = try await waitForStatus(database: database, id: task.id, expected: .failed)
        #expect(failed.errorMessage != nil)

        try await manager.retryDownload(id: task.id)

        _ = try await waitForStatus(database: database, id: task.id, expected: .completed)

        let expectedHeaders = [
            "User-Agent": "Stremio",
            "Referer": "https://app.strem.io/"
        ]
        let requests = await recorder.snapshot()
        #expect(requests == [
            .init(usedResumeData: false, url: streamURL.absoluteString, requestHeaders: expectedHeaders),
            .init(usedResumeData: false, url: streamURL.absoluteString, requestHeaders: expectedHeaders),
        ])
    }

    @Test func directStreamRequestHeadersSurviveLinkRefreshRetry() async throws {
        let (database, rootDir) = try await makeDatabase(named: "download-manager-direct-stream-refresh-headers-root.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let recorder = TransferRequestRecorder()
        let attemptCounter = AttemptCounter()
        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        let staleURL = URL(string: "https://cdn.example.com/protected-stale.mkv")!
        let freshURL = URL(string: "https://cdn.example.com/protected-fresh.mkv")!
        let recoveryContext = try #require(
            StreamRecoveryContext(
                infoHash: "0123456789abcdef0123456789abcdef01234567",
                preferredService: .realDebrid
            )
        )
        let stream = StreamInfo(
            streamURL: staleURL,
            quality: .hd1080p,
            codec: .h264,
            audio: .aac,
            source: .webDL,
            hdr: .sdr,
            fileName: "Protected.Refresh.mkv",
            sizeBytes: 512,
            debridService: "Stremio",
            recoveryContext: recoveryContext,
            requestHeaders: [
                "User-Agent": "Stremio",
                "Referer": "https://app.strem.io/",
                "Bad\nHeader": "ignored"
            ]
        )

        let performer: DownloadManager.DownloadPerformer = { request, _, _ in
            await recorder.record(request: request)
            let attempt = await attemptCounter.next()
            if attempt == 1 {
                throw DownloadTransferError.badHTTPStatus(451)
            }

            let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let data = Data(repeating: 0x52, count: 512)
            try data.write(to: tempURL)
            let response = URLResponse(
                url: freshURL,
                mimeType: "video/x-matroska",
                expectedContentLength: data.count,
                textEncodingName: nil
            )
            return (tempURL, response)
        }

        let manager = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: performer,
            linkRefresher: { _ in freshURL }
        )

        let task = try await manager.enqueueDownload(stream: stream, mediaId: "tt-refresh-headers", episodeId: nil)
        _ = try await waitForStatus(database: database, id: task.id, expected: .completed)

        let expectedHeaders = [
            "User-Agent": "Stremio",
            "Referer": "https://app.strem.io/"
        ]
        let requests = await recorder.snapshot()
        #expect(requests == [
            .init(usedResumeData: false, url: freshURL.absoluteString, requestHeaders: expectedHeaders),
            .init(usedResumeData: false, url: freshURL.absoluteString, requestHeaders: expectedHeaders)
        ])
    }

    @Test func startupQueuedTaskFailsWhenDiskSpaceProviderThrows() async throws {
        let (database, rootDir) = try await makeDatabase(named: "download-manager-startup-disk-space-throw-root.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        let attemptCounter = AttemptCounter()

        let task = DownloadTask(
            id: "startup-disk-fail",
            mediaId: "tt-startup-disk-fail",
            streamURL: "https://cdn.example.com/startup-disk-fail.mkv",
            fileName: "startup-disk-fail.mkv",
            status: .queued,
            totalBytes: 1_024,
            expectedBytes: 1_024
        )
        try await database.saveDownloadTask(task)

        let manager = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: { _, _, _ in
                let _ = await attemptCounter.next()
                let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                let data = Data(repeating: 0x12, count: 512)
                try data.write(to: tempURL)
                let response = URLResponse(
                    url: URL(string: "https://cdn.example.com/startup-disk-fail.mkv")!,
                    mimeType: "video/x-matroska",
                    expectedContentLength: data.count,
                    textEncodingName: nil
                )
                return (tempURL, response)
            },
            availableDiskSpace: { _ in throw DownloadManagerTestError.timeout }
        )

        let failed = try await waitForStatus(database: database, id: task.id, expected: .failed)
        #expect(failed.status == .failed)
        #expect(await attemptCounter.snapshot() == 0)
        _ = manager
    }

    @Test func startupRecoveryBackedQueuedTaskFailsWhenRefresherThrows() async throws {
        enum StartupRefresherError: Error {
            case expired
        }

        let (database, rootDir) = try await makeDatabase(named: "download-manager-startup-refresher-fail-root.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        let recoveryContext = try #require(
            StreamRecoveryContext(
                infoHash: "0123456789abcdef0123456789abcdef01234567",
                preferredService: .realDebrid
            )
        )
        let recoveryContextJSON = try String(decoding: JSONEncoder().encode(recoveryContext), as: UTF8.self)
        let attemptCounter = AttemptCounter()
        let persisted = DownloadTask(
            id: "startup-refresher-fails",
            mediaId: "tt-startup-refresher-fails",
            streamURL: "https://cdn.example.com/stale.mkv?token=stale",
            fileName: "startup-refresher-fails.mkv",
            status: .queued,
            recoveryContextJSON: recoveryContextJSON,
            expectedBytes: 256
        )
        try await database.saveDownloadTask(persisted)

        let manager = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: { _, _, _ in
                _ = await attemptCounter.next()
                throw StartupRefresherError.expired
            },
            linkRefresher: { _ in
                throw StartupRefresherError.expired
            }
        )

        let failed = try await waitForStatus(database: database, id: persisted.id, expected: .failed)
        let attempts = await attemptCounter.snapshot()

        #expect(attempts == 0)
        #expect(failed.errorMessage != nil)
        _ = manager
    }

    @Test func fileURLStreamIsConsideredViableAndDownloads() async throws {
        let (database, rootDir) = try await makeDatabase(named: "download-manager-file-url-root.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        let source = rootDir.appendingPathComponent("local-file-source.mkv")
        let sourceData = Data(repeating: 0x5A, count: 256)
        try sourceData.write(to: source)
        let requestRecorder = TransferRequestRecorder()

        let manager = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: { request, _, _ in
                await requestRecorder.record(request: request)

                let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try sourceData.write(to: tempURL)
                let response = URLResponse(
                    url: request.url ?? source,
                    mimeType: "video/x-matroska",
                    expectedContentLength: sourceData.count,
                    textEncodingName: nil
                )
                return (tempURL, response)
            }
        )

        let stream = StreamInfo(
            streamURL: source,
            quality: .hd1080p,
            codec: .h264,
            audio: .aac,
            source: .webDL,
            hdr: .sdr,
            fileName: "file-url.mkv",
            sizeBytes: Int64(sourceData.count),
            debridService: DebridServiceType.realDebrid.rawValue
        )

        let task = try await manager.enqueueDownload(
            stream: stream,
            mediaId: "tt-file-url",
            episodeId: nil as String?
        )
        let completed = try await waitForStatus(database: database, id: task.id, expected: .completed)
        let requests = await requestRecorder.snapshot()
        let completedRequest = try #require(requests.first)
        let requestURL = try #require(completedRequest.url)
        let destinationURL = try #require(completed.destinationURL)

        #expect(requests.count == 1)
        #expect(completedRequest.usedResumeData == false)
        #expect(URL(string: requestURL)?.isFileURL == true)
        #expect(completed.status == .completed)
        #expect(destinationURL.path != source.path)
        #expect(FileManager.default.fileExists(atPath: destinationURL.path))
    }

    @Test func zeroAvailableDiskSpaceDoesNotBlockDownloadWhenProviderCannotMeasureSpace() async throws {
        let (database, rootDir) = try await makeDatabase(named: "download-manager-disk-space-unknown.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        let performer: DownloadManager.DownloadPerformer = { _, _, _ in
            let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let data = Data(repeating: 0x11, count: 128 * 1024)
            try data.write(to: tempURL)
            let response = URLResponse(
                url: URL(string: "https://cdn.example.com/unknown-space.mkv")!,
                mimeType: "video/x-matroska",
                expectedContentLength: data.count,
                textEncodingName: nil
            )
            return (tempURL, response)
        }

        let manager = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: performer,
            availableDiskSpace: { _ in nil }
        )

        let task = try await manager.enqueueDownload(
            stream: makeStream(name: "zero-space.mkv", sizeBytes: 128 * 1024),
            mediaId: "tt-zero-space",
            episodeId: nil
        )

        let completed = try await waitForStatus(database: database, id: task.id, expected: .completed)
        #expect(completed.status == .completed)
    }
    @Test func zeroByteDownloadStillVerifiesMinimumFreeSpaceBuffer() async throws {
        let (database, rootDir) = try await makeDatabase(named: "download-manager-disk-space-zero-bytes.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        let diskProbeCounter = SyncCounter()

        let manager = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: makeSuccessfulPerformer(bytes: 100),
            availableDiskSpace: { _ in
                diskProbeCounter.increment()
                throw DiskProbeError.unavailable
            }
        )

        await #expect(throws: DiskProbeError.unavailable) {
            _ = try await manager.enqueueDownload(
                stream: makeStream(name: "zero-size.mkv", sizeBytes: 0),
                mediaId: "tt-zero-size",
                episodeId: nil
            )
        }
        #expect(diskProbeCounter.snapshot() == 1)
        #expect(try await database.fetchDownloadTasks().isEmpty)
    }
    @Test func wrappedNetworkErrorDoesNotRenewLink() async throws {
        let (database, rootDir) = try await makeDatabase(named: "download-manager-cfnetwork-refresh-retry.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        let attemptCounter = AttemptCounter()
        let refreshCounter = AttemptCounter()
        let requestRecorder = TransferRequestRecorder()
        let recoveryContext = try #require(
            StreamRecoveryContext(
                infoHash: "cfnetworkrefresh1234567890abcdef",
                preferredService: .realDebrid
            )
        )
        let freshURL = URL(string: "https://cdn.example.com/cfnetwork-fresh.mkv")!

        let performer: DownloadManager.DownloadPerformer = { request, _, _ in
            await requestRecorder.record(request: request)
            let attempt = await attemptCounter.next()
            if attempt == 1 {
                throw NSError(
                    domain: "kCFErrorDomainCFNetwork",
                    code: 303,
                    userInfo: [NSUnderlyingErrorKey: NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)]
                )
            }

            let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let data = Data(repeating: 0x5D, count: 256)
            try data.write(to: tempURL)
            let response = URLResponse(
                url: freshURL,
                mimeType: "video/x-matroska",
                expectedContentLength: data.count,
                textEncodingName: nil
            )
            return (tempURL, response)
        }

        let manager = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: performer,
            linkRefresher: { _ in
                _ = await refreshCounter.next()
                return freshURL
            }
        )

        let task = try await manager.enqueueDownload(
            stream: makeStream(name: "cfnetwork-refresh.mkv", recoveryContext: recoveryContext),
            mediaId: "tt-cfnetwork-refresh",
            episodeId: nil
        )

        let failed = try await waitForStatus(database: database, id: task.id, expected: .failed)
        #expect(await attemptCounter.snapshot() == 1)
        #expect(await refreshCounter.snapshot() == 1)
        #expect(failed.status == .failed)

        let requests = await requestRecorder.snapshot()
        #expect(requests.count == 1)
        #expect(requests.allSatisfy { $0.usedResumeData == false })
        #expect(requests.first?.url == freshURL.absoluteString)
        #expect(requests.last?.url == freshURL.absoluteString)
    }
    @Test func startupRecoveryBackedQueuedTaskDoesNotRenewAfterDNSFailure() async throws {
        let (database, rootDir) = try await makeDatabase(named: "download-manager-startup-cannot-find-host.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        let attemptCounter = AttemptCounter()
        let refreshCounter = AttemptCounter()
        let requestRecorder = TransferRequestRecorder()

        let recoveryContext = try #require(
            StreamRecoveryContext(
                infoHash: "11112222333344445555666677778888999900001111",
                preferredService: .realDebrid
            )
        )
        let staleURL = "https://cdn.example.com/cannot-find-host.mkv"
        let freshURL = URL(string: "https://cdn.example.com/fresh-host.mkv")!

        let performer: DownloadManager.DownloadPerformer = { request, _, _ in
            await requestRecorder.record(request: request)
            let attempt = await attemptCounter.next()
            if attempt == 1 {
                throw URLError(.cannotFindHost)
            }

            let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let data = Data(repeating: 0x79, count: 256)
            try data.write(to: tempURL)
            let response = URLResponse(
                url: freshURL,
                mimeType: "video/x-matroska",
                expectedContentLength: data.count,
                textEncodingName: nil
            )
            return (tempURL, response)
        }

        let persisted = DownloadTask(
            id: "startup-cannot-find-host",
            mediaId: "tt-startup-cannot-find-host",
            streamURL: staleURL,
            fileName: "startup-cannot-find-host.mkv",
            status: .queued,
            recoveryContextJSON: try recoveryContext.jsonString(),
            expectedBytes: 256
        )
        try await database.saveDownloadTask(persisted)

        _ = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: performer,
            linkRefresher: { _ in
                _ = await refreshCounter.next()
                return freshURL
            }
        )

        let failed = try await waitForStatus(database: database, id: persisted.id, expected: .failed)
        let requests = await requestRecorder.snapshot()
        let refreshes = await refreshCounter.snapshot()

        #expect(failed.status == .failed)
        #expect(failed.persistedStreamURL == nil)
        #expect(refreshes == 1)
        #expect(requests == [
            .init(usedResumeData: false, url: freshURL.absoluteString),
        ])
    }
    @Test func retryRecoveryBackedTaskWithHeadersRetainsHeadersAcrossRetryWhenNoRefresher() async throws {
        let (database, rootDir) = try await makeDatabase(named: "download-manager-retry-recovery-headers.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        let requestRecorder = TransferRequestRecorder()
        let recoveryContext = try #require(
            StreamRecoveryContext(
                infoHash: "retry-recovery-headers-11111111111111111111111111111111111111",
                preferredService: .realDebrid,
                seasonNumber: 1,
                episodeNumber: 1
            )
        )
        let expectedHeaders = [
            "User-Agent": "Stremio",
            "Referer": "https://app.strem.io/"
        ]
        let stream = StreamInfo(
            streamURL: URL(string: "https://cdn.example.com/retry-recovery-headered.mkv")!,
            quality: .hd1080p,
            codec: .h264,
            audio: .aac,
            source: .webDL,
            hdr: .sdr,
            fileName: "retry-recovery-headered.mkv",
            sizeBytes: 256,
            debridService: DebridServiceType.realDebrid.rawValue,
            recoveryContext: recoveryContext,
            requestHeaders: expectedHeaders
        )
        let attemptCounter = AttemptCounter()

        let performer: DownloadManager.DownloadPerformer = { request, _, _ in
            await requestRecorder.record(request: request)
            let attempt = await attemptCounter.next()
            if attempt == 1 {
                throw DownloadManagerTestError.timeout
            }

            let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let data = Data(repeating: 0x64, count: 256)
            try data.write(to: tempURL)
            let response = URLResponse(
                url: request.url ?? stream.streamURL,
                mimeType: "video/x-matroska",
                expectedContentLength: data.count,
                textEncodingName: nil
            )
            return (tempURL, response)
        }

        let manager = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: performer,
            resumePersistedDownloadsOnInit: false
        )

        let task = try await manager.enqueueDownload(stream: stream, mediaId: "tt-retry-recovery-headered", episodeId: nil)
        _ = try await waitForStatus(database: database, id: task.id, expected: .failed)

        try await manager.retryDownload(id: task.id)

        let completed = try await waitForStatus(database: database, id: task.id, expected: .completed)
        let requests = await requestRecorder.snapshot()

        #expect(completed.status == .completed)
        #expect(requests == [
            .init(usedResumeData: false, url: stream.streamURL.absoluteString, requestHeaders: expectedHeaders),
            .init(usedResumeData: false, url: stream.streamURL.absoluteString, requestHeaders: expectedHeaders),
        ])
        #expect(await attemptCounter.snapshot() == 2)
    }
    @Test func retryRecoveryBackedTaskWithoutRefresherCachesTransportStateAcrossRetries() async throws {
        let (database, rootDir) = try await makeDatabase(named: "download-manager-retry-recovery-no-refresher-cache.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        let requestRecorder = TransferRequestRecorder()
        let attemptCounter = AttemptCounter()
        let recoveryContext = StreamRecoveryContext(
            infoHash: "recovery-cache-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            preferredService: .realDebrid
        )!
        let originalURL = "https://cdn.example.com/retry-cache-original.mkv"
        let mutatedURL = "https://cdn.example.com/retry-cache-mutated.mkv"

        let performer: DownloadManager.DownloadPerformer = { request, _, _ in
            await requestRecorder.record(request: request)
            let attempt = await attemptCounter.next()

            if let requestURL = request.url?.absoluteString,
               requestURL == mutatedURL {
                throw DownloadManagerTestError.timeout
            }

            if attempt == 1 {
                throw DownloadManagerTestError.timeout
            }

            let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let data = Data(repeating: 0x6E, count: 512)
            try data.write(to: tempURL)
            let response = URLResponse(
                url: URL(string: originalURL)!,
                mimeType: "video/x-matroska",
                expectedContentLength: data.count,
                textEncodingName: nil
            )
            return (tempURL, response)
        }

        var persisted = DownloadTask(
            id: "retry-recovery-no-refresher-cache",
            mediaId: "tt-retry-recovery-no-refresher-cache",
            streamURL: originalURL,
            fileName: "retry-cache.mkv",
            status: .failed,
            recoveryContextJSON: try recoveryContext.jsonString(),
            expectedBytes: 512
        )
        try await database.saveDownloadTask(persisted)

        let manager = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: performer,
            resumePersistedDownloadsOnInit: false
        )

        try await manager.retryDownload(id: persisted.id)
        _ = try await waitForStatus(database: database, id: persisted.id, expected: .failed)

        persisted.streamURL = mutatedURL
        try await database.saveDownloadTask(persisted)

        try await manager.retryDownload(id: persisted.id)
        let completed = try await waitForStatus(database: database, id: persisted.id, expected: .completed)
        let requests = await requestRecorder.snapshot()

        #expect(completed.status == .completed)
        #expect(await attemptCounter.snapshot() == 2)
        #expect(requests.compactMap(\.url) == [originalURL, originalURL])
    }
    @Test func retryRecoveryBackedTaskWithRefresherDoesNotCacheTransportStateAcrossRetries() async throws {
        let (database, rootDir) = try await makeDatabase(named: "download-manager-retry-recovery-refresher-no-cache.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        let requestRecorder = TransferRequestRecorder()
        let attemptCounter = AttemptCounter()
        let refreshCounter = AttemptCounter()
        let recoveryContext = StreamRecoveryContext(
            infoHash: "recovery-no-cache-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
            preferredService: .realDebrid
        )!
        let originalURL = "https://cdn.example.com/retry-nocache-original.mkv"
        let mutatedURL = "https://cdn.example.com/retry-nocache-mutated.mkv"

        let performer: DownloadManager.DownloadPerformer = { request, _, _ in
            await requestRecorder.record(request: request)
            _ = await attemptCounter.next()

            throw DownloadManagerTestError.timeout
        }

        var persisted = DownloadTask(
            id: "retry-recovery-refresher-nocache",
            mediaId: "tt-retry-recovery-refresher-nocache",
            streamURL: originalURL,
            fileName: "retry-nocache.mkv",
            status: .failed,
            recoveryContextJSON: try recoveryContext.jsonString(),
            expectedBytes: 256
        )
        try await database.saveDownloadTask(persisted)

        let manager = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: performer,
            linkRefresher: { _ in
                let attempt = await refreshCounter.next()
                return URL(string: attempt == 1 ? originalURL : mutatedURL)!
            },
            resumePersistedDownloadsOnInit: false
        )

        try await manager.retryDownload(id: persisted.id)
        _ = try await waitForStatus(database: database, id: persisted.id, expected: .failed)

        persisted.streamURL = mutatedURL
        try await database.saveDownloadTask(persisted)

        try await manager.retryDownload(id: persisted.id)
        let secondAttemptFailed = try await waitForStatus(database: database, id: persisted.id, expected: .failed)
        let requests = await requestRecorder.snapshot()

        #expect(secondAttemptFailed.status == .failed)
        #expect(await attemptCounter.snapshot() == 2)
        #expect(await refreshCounter.snapshot() == 2)
        #expect(requests.compactMap(\.url) == [originalURL, mutatedURL])
    }
    @Test func retryRecoveryBackedTaskWithInvalidHostRefreshesUsingRefresher() async throws {
        let (database, rootDir) = try await makeDatabase(named: "download-manager-retry-recovery-invalid-host-refresher.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        let requestRecorder = TransferRequestRecorder()
        let refreshCounter = AttemptCounter()
        let recoveryContext = try #require(
            StreamRecoveryContext(
                infoHash: "retry-recovery-invalid-host-refresher-11111111111111111111111111111111",
                preferredService: .realDebrid
            )
        )
        let freshURL = URL(string: "https://cdn.example.com/retry-recovery-invalid-host-fresh.mkv")!

        let persisted = DownloadTask(
            id: "retry-recovery-invalid-host-refresher",
            mediaId: "tt-retry-recovery-invalid-host-refresher",
            streamURL: "https://",
            fileName: "retry-recovery-invalid-host.mkv",
            status: .failed,
            recoveryContextJSON: try recoveryContext.jsonString(),
            expectedBytes: 256
        )
        try await database.saveDownloadTask(persisted)

        let manager = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: { request, _, _ in
                await requestRecorder.record(request: request)
                let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                let data = Data(repeating: 0x55, count: 256)
                try data.write(to: tempURL)
                let response = URLResponse(
                    url: freshURL,
                    mimeType: "video/x-matroska",
                    expectedContentLength: data.count,
                    textEncodingName: nil
                )
                return (tempURL, response)
            },
            linkRefresher: { _ in
                _ = await refreshCounter.next()
                return freshURL
            },
            resumePersistedDownloadsOnInit: false
        )

        try await manager.retryDownload(id: persisted.id)
        let completed = try await waitForStatus(database: database, id: persisted.id, expected: .completed)
        let requests = await requestRecorder.snapshot()

        #expect(completed.status == .completed)
        #expect(requests == [.init(usedResumeData: false, url: freshURL.absoluteString, requestHeaders: nil)])
        #expect(await refreshCounter.snapshot() == 1)
    }
    @Test func retryRecoveryBackedDownloadUsesCachedResumeDataWithoutRefresher() async throws {
        let (database, rootDir) = try await makeDatabase(named: "download-manager-retry-recovery-resume-cache.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        let requestRecorder = TransferRequestRecorder()
        let attemptCounter = AttemptCounter()
        let recoveredData = Data("checkpoint-data".utf8)
        let recoveryContext = try #require(
            StreamRecoveryContext(
                infoHash: "99998888777766665555444433332222111100000000",
                preferredService: .realDebrid,
                seasonNumber: 1,
                episodeNumber: 2
            )
        )
        let stream = makeStream(name: "retry-recovery-cache.mkv", sizeBytes: 256, recoveryContext: recoveryContext)

        let performer: DownloadManager.DownloadPerformer = { request, _, _ in
            let attempt = await attemptCounter.next()
            await requestRecorder.record(request: request)

            if request.resumeData == nil {
                if attempt == 1 {
                    throw DownloadTransferError.resumeDataProduced(recoveredData)
                }
                throw DownloadManagerTestError.timeout
            }

            let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let data = Data(repeating: 0x7D, count: 256)
            try data.write(to: tempURL)
            let response = URLResponse(
                url: request.url ?? stream.streamURL,
                mimeType: "video/x-matroska",
                expectedContentLength: data.count,
                textEncodingName: nil
            )
            return (tempURL, response)
        }

        let manager = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: performer
        )

        let task = try await manager.enqueueDownload(stream: stream, mediaId: "tt-retry-recovery-cache", episodeId: nil)
        _ = try await waitForStatus(database: database, id: task.id, expected: .cancelled)

        try await manager.retryDownload(id: task.id)
        let completed = try await waitForStatus(database: database, id: task.id, expected: .completed)
        let requests = await requestRecorder.snapshot()

        #expect(completed.status == .completed)
        #expect(requests.count == 2)
        #expect(requests == [
            .init(usedResumeData: false, url: stream.streamURL.absoluteString),
            .init(usedResumeData: true, url: stream.streamURL.absoluteString),
        ])
    }
    @Test func removingActiveDownloadReleasesReservedDestinationForSameFilenameReuse() async throws {
        let (database, rootDir) = try await makeDatabase(named: "download-manager-remove-active-releases-slot.sqlite")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        let attemptCounter = AttemptCounter()
        let fileName = "slot-reuse.mkv"

        let performer: DownloadManager.DownloadPerformer = { _, _, cancellationController in
            let attempt = await attemptCounter.next()
            if attempt == 1 {
                _ = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(URL, URLResponse), Error>) in
                    cancellationController.register {
                        continuation.resume(throwing: CancellationError())
                    }
                }
                throw CancellationError()
            }

            let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let data = Data(repeating: 0x44, count: 256)
            try data.write(to: tempURL)
            let response = URLResponse(
                url: URL(string: "https://cdn.example.com/slot-reuse.mkv")!,
                mimeType: "video/x-matroska",
                expectedContentLength: data.count,
                textEncodingName: nil
            )
            return (tempURL, response)
        }

        let manager = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: performer,
            maxConcurrentTransfers: 1
        )

        let first = try await manager.enqueueDownload(stream: makeStream(name: fileName, sizeBytes: 256), mediaId: "tt-slot-reuse-first", episodeId: nil)
        var firstStarted = false
        for _ in 0..<200 {
            if await attemptCounter.snapshot() >= 1 {
                firstStarted = true
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        guard firstStarted else { throw DownloadManagerTestError.timeout }

        try await manager.removeDownload(id: first.id)
        #expect(try await database.fetchDownloadTask(id: first.id) == nil)

        let second = try await manager.enqueueDownload(stream: makeStream(name: fileName, sizeBytes: 256), mediaId: "tt-slot-reuse-second", episodeId: nil)
        var secondStarted = false
        for _ in 0..<200 {
            if await attemptCounter.snapshot() >= 2 {
                secondStarted = true
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        guard secondStarted else { throw DownloadManagerTestError.timeout }

        let completed = try await waitForStatus(database: database, id: second.id, expected: .completed, timeoutSeconds: 30)
        let expectedPathSuffix = "/\(fileName)"
        #expect(completed.destinationPath?.hasSuffix(expectedPathSuffix) == true)
    }

    private func makeDatabase(named fileName: String) async throws -> (DatabaseManager, URL) {
        let rootDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        let database = try DatabaseManager(inMemoryNamed: "\(fileName)-\(UUID().uuidString)")
        try await database.migrate()
        return (database, rootDir)
    }

    private func waitForStatus(
        database: DatabaseManager,
        id: String,
        expected: DownloadStatus,
        timeoutSeconds: TimeInterval = 10
    ) async throws -> DownloadTask {
        let deadline = Date().addingTimeInterval(timeoutSeconds)

        while Date() < deadline {
            if let task = try await database.fetchDownloadTask(id: id), task.status == expected {
                return task
            }
            try await Task.sleep(for: .milliseconds(50))
        }

        throw DownloadManagerTestError.timeout
    }

    private func waitForProgress(
        database: DatabaseManager,
        id: String,
        minimum: Double,
        timeoutSeconds: TimeInterval = 10
    ) async throws -> DownloadTask {
        let deadline = Date().addingTimeInterval(timeoutSeconds)

        while Date() < deadline {
            if let task = try await database.fetchDownloadTask(id: id), task.progress >= minimum {
                return task
            }
            try await Task.sleep(for: .milliseconds(50))
        }

        throw DownloadManagerTestError.timeout
    }

    private func makeSuccessfulPerformer(bytes: Int) -> DownloadManager.DownloadPerformer {
        { _, _, _ in
            let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let data = Data(repeating: 0x01, count: bytes)
            try data.write(to: tempURL)
            let response = URLResponse(
                url: URL(string: "https://cdn.example.com/video.mkv")!,
                mimeType: "video/x-matroska",
                expectedContentLength: bytes,
                textEncodingName: nil
            )
            return (tempURL, response)
        }
    }

    private func makeHTTPErrorPerformer(statusCode: Int, tempURL: URL, bytes: Int = 512) -> DownloadManager.DownloadPerformer {
        { _, _, _ in
            let data = Data(repeating: 0x45, count: bytes)
            try data.write(to: tempURL)
            let response = HTTPURLResponse(
                url: URL(string: "https://cdn.example.com/error-page.mkv")!,
                statusCode: statusCode,
                httpVersion: nil,
                headerFields: [
                    "Content-Type": "text/html; charset=utf-8",
                ]
            ) ?? URLResponse(
                url: URL(string: "https://cdn.example.com/error-page.mkv")!,
                mimeType: "text/html",
                expectedContentLength: bytes,
                textEncodingName: "utf-8"
            )
            return (tempURL, response)
        }
    }

    private func assertHTTPErrorResponseDoesNotComplete(
        statusCode: Int,
        fileName: String,
        databaseName: String
    ) async throws {
        let (database, rootDir) = try await makeDatabase(named: databaseName)
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let downloadsDir = rootDir.appendingPathComponent("downloads", isDirectory: true)
        let tempURL = rootDir.appendingPathComponent("error-source-\(statusCode).bin")
        let manager = DownloadManager(
            database: database,
            downloadsDirectory: downloadsDir,
            performer: makeHTTPErrorPerformer(statusCode: statusCode, tempURL: tempURL)
        )

        let task = try await manager.enqueueDownload(
            stream: makeStream(name: fileName),
            mediaId: "tt-http-\(statusCode)",
            episodeId: nil
        )

        let finished = try await waitForStatus(database: database, id: task.id, expected: .failed)
        #expect(finished.status == .failed)
        #expect(finished.destinationURL == nil)
        #expect(finished.errorMessage != nil)
        #expect(!FileManager.default.fileExists(atPath: tempURL.path))
    }

    private func makeDelayedPerformer() -> DownloadManager.DownloadPerformer {
        { _, _, _ in
            try await Task.sleep(for: .seconds(5))
            try Task.checkCancellation()

            let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try Data([0]).write(to: tempURL)
            let response = URLResponse(
                url: URL(string: "https://cdn.example.com/delayed.mkv")!,
                mimeType: "video/x-matroska",
                expectedContentLength: 1,
                textEncodingName: nil
            )
            return (tempURL, response)
        }
    }

    private func makeStream(name: String, sizeBytes: Int64 = 100, recoveryContext: StreamRecoveryContext? = nil) -> StreamInfo {
        StreamInfo(
            streamURL: URL(string: "https://cdn.example.com/\(UUID().uuidString).mkv")!,
            quality: .hd1080p,
            codec: .h264,
            audio: .aac,
            source: .webDL,
            hdr: .sdr,
            fileName: name,
            sizeBytes: sizeBytes,
            debridService: DebridServiceType.realDebrid.rawValue,
            recoveryContext: recoveryContext
        )
    }

    private func waitForRemoteCleanup(
        _ recorder: RemoteCleanupRecorder,
        expected: [StreamRecoveryContext],
        timeoutSeconds: TimeInterval = 5
    ) async throws {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if await recorder.snapshot() == expected {
                return
            }
            try await Task.sleep(for: .milliseconds(25))
        }

        #expect(await recorder.snapshot() == expected)
    }
}
