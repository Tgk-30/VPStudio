import Foundation
import Testing
@testable import VPStudio

@MainActor
@Suite("Browser Resume history validation")
struct ResumeHistoryCommitFenceTests {
    @Test(arguments: [false, true])
    func writeDuringTheReadRequiresAFreshSnapshotOnlyForCommit(sameTitle: Bool) async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let title = "movie-omdb-tt1000001"
        let other = "movie-omdb-tt1000002"
        func save(mediaID: String, time: Double) async throws {
            _ = try await database.saveWatchHistory(.init(id: "\(mediaID)-\(time)", mediaId: mediaID, title: "Fixture",
                progress: time, duration: 600, watchedAt: Date(timeIntervalSince1970: time), isCompleted: false))
        }
        try await save(mediaID: title, time: 42)
        let fence = ResumeHistoryCommitFence()
        var attempts = 0
        let verified = try await fence.readForCommit {
            attempts += 1
            let checkpoint = try await database.fetchTitlePlaybackCheckpoint(mediaID: title, type: .movie)
            if attempts == 1 {
                // A write can publish after SQLite produced the first reply,
                // but before the opening action has accepted that reply.
                try await save(mediaID: sameTitle ? title : other, time: 83)
                fence.recordHistoryChange()
                #expect(fence.hasUnconfirmedChanges && !fence.isConfirmed)
            }
            return checkpoint
        }
        #expect(attempts == 2)
        #expect(verified?.progress == (sameTitle ? 83 : 42))
        #expect(fence.isConfirmed && !fence.hasUnconfirmedChanges)
        fence.recordHistoryChange()
        #expect(!fence.isConfirmed && fence.hasUnconfirmedChanges)
    }

    @Test func repeatedHistoryChangesHaveABoundedRetryAndNeverConfirm() async {
        let fence = ResumeHistoryCommitFence()
        var attempts = 0
        await #expect(throws: ResumeHistoryCommitFence.Failure.changing) {
            try await fence.readForCommit {
                attempts += 1
                fence.recordHistoryChange()
                return 42
            }
        }
        #expect(attempts == 3)
        #expect(!fence.isConfirmed && fence.hasUnconfirmedChanges)
    }

    @Test func unchangedHistoryCanConfirmWithoutAnotherRead() async throws {
        let fence = ResumeHistoryCommitFence()
        var attempts = 0
        let checkpoint = try await fence.readForCommit {
            attempts += 1
            return 42
        }
        #expect(attempts == 1 && checkpoint == 42)
        #expect(fence.isConfirmed)
    }

    @Test func cancelledOpenerCannotConfirmALateRead() async {
        let fence = ResumeHistoryCommitFence()
        let task = Task { @MainActor in
            await #expect(throws: CancellationError.self) {
                try await fence.readForCommit {
                    withUnsafeCurrentTask { $0?.cancel() }
                    return 42
                }
            }
        }
        await task.value
        #expect(!fence.isConfirmed)
        #expect(!fence.hasUnconfirmedChanges)
    }

    @Test(arguments: ["stable", "atomically-replaced", "edited-in-place", "before-final-file-read", "after-handoff", "legacy"])
    func savedResumeKeepsTheFileItActuallyChecked(change: String) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("resume-file-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let mediaID = "movie-omdb-tt1000042"
        let file = folder.appendingPathComponent("Night Shift.mp4")
        let original = Data(repeating: 1, count: 8)
        let replacement = Data(repeating: 7, count: original.count)
        try original.write(to: file)
        let download = DownloadTask(id: "night-shift", mediaId: mediaID, fileName: file.lastPathComponent,
            status: .completed, bytesWritten: 8, totalBytes: 8, destinationPath: file.path, mediaTitle: "Night Shift", mediaType: "movie")
        try await db.saveDownloadTask(download)
        let fingerprint = try #require(DownloadPlaybackPolicy.fingerprint(for: download))
        try await db.saveWatchHistory(.init(id: "night-shift-resume", mediaId: mediaID, title: "Night Shift",
            progress: 75.5, duration: 600, downloadedCopyFingerprint: change == "legacy" ? nil : fingerprint,
            watchedAt: .now, isCompleted: false))
        let saved = try #require(try await db.fetchWatchHistory(mediaId: mediaID, episodeId: nil))
        let storedDownload = try #require(try await db.fetchDownloadTask(id: download.id))
        let preview = MediaPreview(id: mediaID, type: .movie, title: "Night Shift")
        let manager = DownloadManager(database: db, downloadsDirectory: folder, resumePersistedDownloadsOnInit: false)
        let app = AppState(database: db, secretStore: TestSecretStore(), downloadManager: manager,
            testHooks: .init(beforeFinalResumeCopyRead: {
                if change == "before-final-file-read" {
                    do { try replacement.write(to: file, options: .atomic) }
                    catch { Issue.record(error) }
                }
            }, afterFinalResumeCheckpointRead: {
                do {
                    switch change {
                    case "atomically-replaced", "legacy":
                        try replacement.write(to: file, options: .atomic)
                    case "edited-in-place":
                        let old = try FileManager.default.attributesOfItem(atPath: file.path)
                        let handle = try FileHandle(forWritingTo: file)
                        try handle.write(contentsOf: replacement)
                        try handle.close()
                        if let modified = old[.modificationDate] {
                            try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: file.path)
                        }
                    default: break
                    }
                } catch { Issue.record(error) }
            }))
        let fence = ResumeHistoryCommitFence()
        func request() async throws -> PlayerSessionRequest? {
            try await app.resolveContinueWatchingSession(history: saved, preview: preview,
                requiresCurrentCheckpoint: true, historyCommitFence: fence)
        }
        if change == "stable" || change == "after-handoff" {
            let result = try #require(try await request())
            try fence.requireConfirmationForHandoff()
            #expect(result.continueWatchingResume(for: result.stream, episodeID: nil) == 75.5)
            #expect(result.stream.localCheckpointFingerprint == fingerprint)
            #expect(PlayerStreamURLPolicy.isLaunchable(result.stream))
            if change == "after-handoff" {
                try replacement.write(to: file, options: .atomic)
                #expect(!PlayerStreamURLPolicy.isLaunchable(result.stream))
                #if !VPSTUDIO_SAVED_RESUME_FILE_BASELINE
                #expect(result.stream.pinningSavedResumeFile() == nil, "A stale admitted stream cannot pin the replacement.")
                #endif
            }
            #if !VPSTUDIO_SAVED_RESUME_FILE_BASELINE
            #expect(result.stream.savedResumeRepresentation != nil)
            let restored = try JSONDecoder().decode(StreamInfo.self, from: JSONEncoder().encode(result.stream))
            #expect(restored.savedResumeRepresentation == nil)
            #expect(result.stream.withStreamURL(folder.appendingPathComponent("other.mp4")).savedResumeRepresentation == nil)
            #endif
        } else {
            await #expect(throws: ContinueWatchingResumeError.savedDownloadUnavailable) { try await request() }
        }
        #expect(DownloadPlaybackPolicy.isAvailable(URL(fileURLWithPath: file.path), expectedBytes: 8))
        #expect(try Data(contentsOf: file) == (change == "stable" ? original : replacement))
        #expect(try await db.fetchWatchHistory(mediaId: mediaID, episodeId: nil) == saved)
        #expect(try await db.fetchDownloadTask(id: download.id) == storedDownload)
        #expect(app.activePlayerSession == nil)
        await manager.shutdownAndAwaitAllJobs()
    }

    @Test(arguments: ["unfenced", "new-cut", "sibling", "burst"])
    func savedCopyHandoffChecksChangesAfterSQLiteAnswered(_ change: String) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("browser-resume-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let mediaID = "series-tmdb-900777"
        let episode = Episode(id: "opaque-e4", mediaId: mediaID, seasonNumber: 2, episodeNumber: 4, title: "The Last Stop")
        let sibling = Episode(id: "opaque-e5", mediaId: mediaID, seasonNumber: 2, episodeNumber: 5)
        let title = "Night Shift"
        func saveCopy(_ cut: String) async throws -> DownloadTask {
            let file = root.appendingPathComponent("\(cut).mp4")
            // Admission needs an existing managed file, but the harness
            // must not decode or start media.
            try Data(repeating: 1, count: 8).write(to: file)
            let task = DownloadTask(id: cut, mediaId: mediaID, episodeId: episode.id, fileName: file.lastPathComponent,
                status: .completed, bytesWritten: 8, totalBytes: 8, destinationPath: file.path,
                mediaTitle: title, mediaType: "series", seasonNumber: 2, episodeNumber: 4, episodeTitle: episode.title)
            try await database.saveDownloadTask(task)
            return task
        }
        let original = try await saveCopy("original-cut")
        let replacement = try await saveCopy("replacement-cut")
        let originalFingerprint = try #require(DownloadPlaybackPolicy.fingerprint(for: original))
        let replacementFingerprint = try #require(DownloadPlaybackPolicy.fingerprint(for: replacement))
        let displayed = try await database.saveWatchHistory(.init(id: "exact-resume", mediaId: mediaID, episodeId: episode.id,
            title: title, progress: 75, duration: 600, downloadedCopyFingerprint: originalFingerprint,
            watchedAt: Date(timeIntervalSince1970: 1_000), isCompleted: false), catalogEpisode: episode)
        var update = displayed
        update.progress = 173.5
        update.downloadedCopyFingerprint = replacementFingerprint
        update.watchedAt.addTimeInterval(5)
        let newCut = update
        let anotherEpisode = WatchHistory(id: "sibling-resume", mediaId: mediaID, episodeId: sibling.id, title: title,
            progress: 108, duration: 602, watchedAt: Date(timeIntervalSince1970: 1_007), isCompleted: false)
        let preview = MediaPreview(id: mediaID, type: .series, title: title, episodeId: episode.id,
            seasonNumber: 2, episodeNumber: 4)
        let reads = FinalResumeReadCounter()
        let fence = ResumeHistoryCommitFence()
        let downloads = DownloadManager(database: database, downloadsDirectory: root, resumePersistedDownloadsOnInit: false)
        let app = AppState(database: database, secretStore: TestSecretStore(), downloadManager: downloads,
            testHooks: .init(afterFinalResumeCheckpointRead: {
                let pass = await reads.next()
                guard pass == 1 || change == "burst" else { return }
                do {
                    if change == "new-cut" || change == "unfenced" {
                        try await database.saveWatchHistory(newCut, catalogEpisode: episode)
                    } else {
                        var activity = anotherEpisode
                        activity.progress += Double(pass)
                        activity.watchedAt.addTimeInterval(Double(pass))
                        try await database.saveWatchHistory(activity, catalogEpisode: sibling)
                    }
                    await fence.recordHistoryChange()
                } catch { Issue.record(error) }
            }))

        func resolve(_ history: WatchHistory, using fence: ResumeHistoryCommitFence?) async throws -> PlayerSessionRequest? {
            try await app.resolveContinueWatchingSession(history: history, preview: preview, historyCommitFence: fence)
        }
        switch change {
        case "new-cut":
            await #expect(throws: ContinueWatchingResumeError.checkpointChanged) { try await resolve(displayed, using: fence) }
            #expect(await reads.count == 2)
            let fresh = try #require(try await database.fetchWatchHistory(mediaId: mediaID, episodeId: episode.id))
            #expect(fresh.progress == 173.5 && fresh.downloadedCopyFingerprint == replacementFingerprint)
            let retry = try #require(try await resolve(fresh, using: fence))
            try fence.requireConfirmationForHandoff()
            #expect(retry.episodeId == episode.id)
            #expect(retry.stream.localCheckpointFingerprint == replacementFingerprint)
            #expect(retry.continueWatchingResume(for: retry.stream, episodeID: episode.id) == 173.5)
        case "burst":
            await #expect(throws: ContinueWatchingResumeError.checkpointUnconfirmed) { try await resolve(displayed, using: fence) }
            #expect(await reads.count == 3)
            #expect(!fence.isConfirmed)
        default:
            let enabled = change != "unfenced"
            let result = try #require(try await resolve(displayed, using: enabled ? fence : nil))
            #expect(result.episodeId == episode.id)
            #expect(result.stream.localCheckpointFingerprint == originalFingerprint)
            #expect(result.continueWatchingResume(for: result.stream, episodeID: episode.id) == 75)
            #expect(await reads.count == (enabled ? 2 : 1))
            if enabled {
                try fence.requireConfirmationForHandoff()
                // Delivery can also occur after the resolver returns but
                // before SwiftUI acts on the action's result.
                fence.recordHistoryChange()
                #expect(throws: ContinueWatchingResumeError.checkpointUnconfirmed) {
                    try fence.requireConfirmationForHandoff()
                }
            } else {
                // The former Home/History call shape would have admitted the
                // old file and clock while the newer cut was already saved.
                let current = try await database.fetchWatchHistory(mediaId: mediaID, episodeId: episode.id)
                #expect(current?.downloadedCopyFingerprint == replacementFingerprint)
                #expect(current?.progress == 173.5)
            }
        }
        #expect(app.activePlayerSession == nil)
        #expect(try await database.fetchDownloadTask(id: original.id)?.status == .completed)
        #expect(try await database.fetchDownloadTask(id: replacement.id)?.status == .completed)
        await downloads.shutdownAndAwaitAllJobs()
    }

    @Test func homeAndHistoryKeepTheirFencesThroughTheFinalUIAdmission() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("VPStudio/Views/Windows")
        for (file, property, handler, end) in [
            ("Discover/DiscoverView.swift", "continueWatchingResumeFence", "private func handleContinueWatchingTap",
                "private func openDiscoverPlayNext"),
            ("Library/LibraryView.swift", "historyResumeFence", "private func resumeHistory",
                "private func confirmHistoryRemoval")
        ] {
            let source = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
            #expect(source.contains(".onBrowserWatchHistoryChange {\n            \(property)?.recordHistoryChange()"))
            #expect(source.contains("\(property) = nil"))
            let start = try #require(source.range(of: handler))
            let stop = try #require(source.range(of: end, range: start.upperBound..<source.endIndex))
            let body = source[start.lowerBound..<stop.lowerBound]
            let created = try #require(body.range(of: "\(property) = fence"))
            let resolve = try #require(body.range(of: "historyCommitFence: fence"))
            let confirm = try #require(body.range(of: "try fence.requireConfirmationForHandoff()"))
            let open = try #require(body.range(of: "appState.beginEmbeddedPlayerSession(request)"))
            #expect(created.lowerBound < resolve.lowerBound && resolve.lowerBound < confirm.lowerBound)
            #expect(confirm.lowerBound < open.lowerBound)
            #expect(body.contains("error == .checkpointChanged || error == .checkpointUnconfirmed"))
        }
    }

    @Test(arguments: ["unfenced", "new-cut", "sibling", "burst"])
    func detailResumeKeepsItsEpisodeAndRechecksTheCommittedPosition(_ change: String) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("detail-resume-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let mediaID = "series-tmdb-900329"
        let episode = Episode(id: "opaque-rail-stop", mediaId: mediaID, seasonNumber: 2, episodeNumber: 4, title: "The Last Stop")
        let sibling = Episode(id: "opaque-rail-sibling", mediaId: mediaID, seasonNumber: 2, episodeNumber: 5)
        let preview = MediaPreview(id: mediaID, type: .series, title: "Night Shift")
        func copy(_ name: String) async throws -> String {
            let file = root.appendingPathComponent("\(name).mp4")
            try Data(repeating: 1, count: 8).write(to: file)
            let task = DownloadTask(id: name, mediaId: mediaID, episodeId: episode.id, fileName: file.lastPathComponent,
                status: .completed, bytesWritten: 8, totalBytes: 8, destinationPath: file.path,
                mediaTitle: preview.title, mediaType: "series", seasonNumber: 2, episodeNumber: 4)
            try await db.saveDownloadTask(task)
            return try #require(DownloadPlaybackPolicy.fingerprint(for: task))
        }
        let currentCut = try await copy("current-cut")
        let alternateCut = try await copy("alternate-cut")
        let checkpoint = try await db.saveWatchHistory(.init(id: "run", mediaId: mediaID, episodeId: episode.id,
            title: preview.title, progress: 42.5, duration: 600, downloadedCopyFingerprint: currentCut,
            watchedAt: Date(timeIntervalSince1970: 1_000), isCompleted: false), catalogEpisode: episode)
        var advanced = checkpoint
        advanced.progress = 86.75
        advanced.downloadedCopyFingerprint = alternateCut
        advanced.watchedAt.addTimeInterval(10)
        let updated = advanced
        let fence = ResumeHistoryCommitFence()
        let reads = FinalResumeReadCounter()
        let downloads = DownloadManager(database: db, downloadsDirectory: root, resumePersistedDownloadsOnInit: false)
        let app = AppState(database: db, secretStore: TestSecretStore(), downloadManager: downloads,
            testHooks: .init(afterFinalResumeCheckpointRead: {
                let pass = await reads.next()
                guard pass == 1 || change == "burst" else { return }
                do {
                    if change == "sibling" || change == "burst" {
                        _ = try await db.saveWatchHistory(.init(id: "sibling", mediaId: mediaID, episodeId: sibling.id,
                            title: preview.title, progress: Double(101 + pass), duration: 600,
                            watchedAt: Date(timeIntervalSince1970: Double(2_000 + pass)), isCompleted: false), catalogEpisode: sibling)
                    } else {
                        _ = try await db.saveWatchHistory(updated, catalogEpisode: episode)
                    }
                    await fence.recordHistoryChange()
                } catch { Issue.record(error) }
            }))
        let detail = DetailViewModel(appState: app)
        detail.mediaItem = MediaItem(id: mediaID, type: .series, title: preview.title)
        detail.setPreviewContext(preview)
        detail.selectedSeason = episode.seasonNumber
        detail.episodes = [episode, sibling]
        detail.selectedEpisode = episode
        await detail.reloadWatchHistoryState()
        try #require(detail.primaryPlaybackIdentity?.episodeID == episode.id && detail.primaryPlaybackResumeTime == 42.5)

        let first = await detail.resolvePrimaryPlaybackSource(isExplicitResume: true,
            historyCommitFence: change == "unfenced" ? nil : fence)
        switch (change, first) {
        case ("new-cut", .savedResumeFailed(.checkpointChanged)):
            #expect(await reads.count == 2)
            await detail.reloadWatchHistoryState()
            let retryFence = ResumeHistoryCommitFence()
            let retry = await detail.resolvePrimaryPlaybackSource(isExplicitResume: true, historyCommitFence: retryFence)
            guard case let .savedResume(stream, time) = retry else { Issue.record("No resume for the refreshed cut."); return }
            #expect(stream.localCheckpointFingerprint == alternateCut && time == 86.75)
            #expect(detail.makePlayerSessionRequest(stream: stream, preview: preview).episodeId == episode.id)
            try retryFence.requireConfirmationForHandoff()
            retryFence.recordHistoryChange()
            #expect(throws: ContinueWatchingResumeError.checkpointUnconfirmed) { try retryFence.requireConfirmationForHandoff() }
        case ("burst", .savedResumeFailed(.checkpointUnconfirmed)):
            #expect(await reads.count == 3 && !fence.isConfirmed)
        case ("sibling", .savedResume(let stream, let time)), ("unfenced", .savedResume(let stream, let time)):
            #expect(stream.localCheckpointFingerprint == currentCut && time == 42.5)
            #expect(await reads.count == (change == "sibling" ? 2 : 1))
            if change == "sibling" {
                try fence.requireConfirmationForHandoff()
            } else {
                let saved = try #require(try await db.fetchWatchHistory(mediaId: mediaID, episodeId: episode.id))
                #expect(saved.progress == 86.75 && saved.downloadedCopyFingerprint == alternateCut)
            }
        default:
            Issue.record("Unexpected saved-episode resume outcome for \(change)")
        }
        #expect(detail.selectedEpisode?.id == episode.id && detail.selectedSeason == 2 && app.activePlayerSession == nil)
        await downloads.shutdownAndAwaitAllJobs()
    }
}

private actor FinalResumeReadCounter {
    private(set) var count = 0

    func next() -> Int {
        count += 1
        return count
    }
}
