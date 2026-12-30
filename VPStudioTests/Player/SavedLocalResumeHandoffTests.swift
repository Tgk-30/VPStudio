import Foundation
import Testing
@testable import VPStudio

@Suite("Saved position is checked after local copy validation")
@MainActor
struct SavedLocalResumeHandoffTests {
    @Test(arguments: ["home", "detail", "download-resume", "download-play"],
        ["updated", "removed", "steady", "copy-lost", "short-steady", "short-updated"])
    func rejectsALateCheckpointChangeWithoutLosingTheFileOrPosition(route: String, change: String) async throws {
        let gate = FinalResumeCopyReadGate()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("resume-handoff-\(UUID())", isDirectory: true)
        let directory = root.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let db = try DatabaseManager(path: root.appendingPathComponent("watch.sqlite").path)
        try await db.migrate()
        let mediaID = "movie-omdb-tt7123456"
        let file = directory.appendingPathComponent("saved-cut.mp4")
        let source = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/NativeMedia/ForegroundResumeSilent.mp4")
        try FileManager.default.copyItem(at: source, to: file)
        let expectedBytes = Int64(try #require(try file.resourceValues(forKeys: [.fileSizeKey]).fileSize))
        let task = DownloadTask(id: "exact-copy", mediaId: mediaID, fileName: "saved-cut.mp4",
            status: .completed, bytesWritten: expectedBytes, totalBytes: expectedBytes,
            destinationPath: file.path, mediaTitle: "Saved Cut")
        try await db.saveDownloadTask(task)
        let storedCopy = try #require(try await db.fetchDownloadTask(id: task.id))
        let fingerprint = try #require(DownloadPlaybackPolicy.fingerprint(for: task))
        let short = change.hasPrefix("short-")
        let initialPosition: TimeInterval = short ? 18.25 : 18.5
        let updatedPosition: TimeInterval = short ? 18.5 : 25.625
        let duration: TimeInterval = short ? 21 : 36
        try await db.saveWatchHistory(.init(id: "initial", mediaId: mediaID, title: "Saved Cut", progress: initialPosition,
            duration: duration, downloadedCopyFingerprint: fingerprint, watchedAt: Date(timeIntervalSince1970: 1_000),
            isCompleted: false))
        let checkpoint = try #require(try await db.fetchMoviePlaybackCheckpoint(mediaID: mediaID))
        let preview = MediaPreview(id: mediaID, type: .movie, title: "Saved Cut")

        let downloads = DownloadManager(database: db, downloadsDirectory: directory, resumePersistedDownloadsOnInit: false)
        let app = AppState(database: db, secretStore: TestSecretStore(), downloadManager: downloads,
            testHooks: .init(beforeFinalResumeCopyRead: { await gate.suspend() }))
        let detail = DetailViewModel(appState: app)
        detail.mediaItem = MediaItem(id: mediaID, type: .movie, title: preview.title)
        detail.setPreviewContext(preview)
        await detail.reloadWatchHistoryState()
        let shown = try #require(try await app.downloadWatchResume(in: [task]))
        let operation = Task { @MainActor in
            do {
                let request: PlayerSessionRequest?
                switch route {
                case "download-resume": request = try await app.prepareDownloadWatchPlayback(task, action: .resume(shown))
                case "download-play": request = try await app.prepareDownloadWatchPlayback(task, action: .play)
                case "detail":
                    switch await detail.resolvePrimaryPlaybackSource(isExplicitResume: true) {
                    case let .savedResume(stream, position):
                        var session = detail.makePlayerSessionRequest(stream: stream, preview: preview, availableStreams: [stream])
                        session.resumeOnOpen = true
                        session.initialContinueWatchingResume = position
                        request = session
                    case .savedDownloadUnavailable(mode: nil): throw ContinueWatchingResumeError.savedDownloadUnavailable
                    case .savedResumeFailed(let error): throw error
                    default: request = nil
                    }
                default: request = try await app.resolveContinueWatchingSession(history: checkpoint, preview: preview)
                }
                return Result<PlayerSessionRequest?, Error>.success(request)
            } catch {
                return .failure(error)
            }
        }

        let deadline = ContinuousClock.now + .seconds(3)
        while !(await gate.entered) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let entered = await gate.entered
        // Always release the producer, including when the assertion fails.
        if !entered {
            await gate.release()
            _ = await operation.value
            Issue.record("\(route) never reached the final copy read")
            return
        }
        do {
            switch change {
            case "updated", "short-updated":
                var updated = checkpoint
                updated.progress = updatedPosition
                updated.watchedAt.addTimeInterval(2)
                try await db.saveWatchHistory(updated)
            case "removed":
                #expect(try await db.removeWatchHistorySnapshot(checkpoint))
            case "copy-lost":
                try FileManager.default.removeItem(at: file)
            default:
                break
            }
        } catch {
            await gate.release()
            _ = await operation.value
            throw error
        }
        await gate.release()
        let result = await operation.value
        let savedAfter = try await db.fetchMoviePlaybackCheckpoint(mediaID: mediaID)
        print("QA_HANDOFF route=\(route) change=\(change) issued=\(((try? result.get()) ?? nil) != nil) saved=\(savedAfter?.progress ?? -1)")
        #expect(app.activePlayerSession == nil)
        #expect(try await db.fetchDownloadTask(id: task.id) == storedCopy)
        let usesHistoryResume = route == "home" || route == "detail"
        switch change {
        case "updated", "short-updated", "removed":
            switch result {
            case .failure(ContinueWatchingResumeError.checkpointChanged) where usesHistoryResume: break
            case .failure(DownloadWatchPlaybackError.checkpointChanged) where !usesHistoryResume: break
            default: Issue.record("A retired saved position was not rejected as changed")
            }
            #expect(savedAfter?.progress == (change == "removed" ? nil : updatedPosition))
            #expect(FileManager.default.fileExists(atPath: file.path))
        case "copy-lost":
            switch result {
            case .failure(ContinueWatchingResumeError.savedDownloadUnavailable) where usesHistoryResume: break
            case .failure(DownloadWatchPlaybackError.copyChanged) where !usesHistoryResume: break
            default: Issue.record("The action did not explain why the original download couldn't open")
            }
            #expect(savedAfter == checkpoint)
        default:
            let request = try #require(try result.get())
            #expect(request.stream.streamURL.standardizedFileURL == file.standardizedFileURL)
            #expect(request.stream.localCheckpointFingerprint == fingerprint)
            if usesHistoryResume {
                #expect(request.continueWatchingResume(for: request.stream, episodeID: nil) == initialPosition)
            } else {
                let start = request.downloadedStart(for: request.stream, episodeID: nil)
                #expect(start == (route == "download-resume" ? .resume(initialPosition) : .offerResume(time: initialPosition, duration: duration)))
            }
            #expect(savedAfter == checkpoint)
        }
        await downloads.shutdownAndAwaitAllJobs()
    }
}

private actor FinalResumeCopyReadGate {
    private(set) var entered = false
    private var released = false
    private var waiting: CheckedContinuation<Void, Never>?

    func suspend() async {
        entered = true
        guard !released else { return }
        await withCheckedContinuation { waiting = $0 }
    }

    func release() {
        released = true
        waiting?.resume()
        waiting = nil
    }
}
