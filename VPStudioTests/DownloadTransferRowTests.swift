import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@Suite
struct DownloadTransferRowTests {
    typealias Action = DownloadTransferPresentation.Action

    @Test func transferAndPlaybackActionsHaveDistinctMeaning() {
        let expected: [(DownloadStatus, Action?, [Action], Bool)] = [
            (.queued, .pause, [.cancel, .delete], true),
            (.resolving, .pause, [.cancel, .delete], true),
            (.downloading, .pause, [.cancel, .delete], true),
            (.paused, .resume, [.cancel, .delete], true),
            (.completed, .play, [.delete], false),
            (.failed, .retry, [.delete], false),
            (.cancelled, .retry, [.delete], false),
        ]
        #expect(Set(expected.map(\.0)) == Set(DownloadStatus.allCases))
        for (status, primary, secondary, showsProgress) in expected {
            let row = presentation(status)
            #expect(row.primaryAction == primary)
            #expect(row.secondaryActions == secondary)
            #expect(row.showsTransferProgress == showsProgress)
        }
        #expect(Action.play.title == "Play file")
        #expect(Action.resume.title == "Resume transfer")
        #expect(Action.play.icon != Action.resume.icon)
        #expect(Set(Action.allCases.map(\.accessibilityTitle)).count == Action.allCases.count)
    }

    @Test func unavailableCopyOffersAFileCheckButNoPlayOrSpeculativeRetry() {
        var task = presentation(.completed).task
        for path in [nil, "/unused/copy.zip"] {
            task.destinationPath = path
            let row = DownloadTransferPresentation(task: task, groupTitle: task.mediaTitle)
            #expect(row.statusTitle == "File unavailable")
            #expect(row.primaryAction == .checkFile)
            #expect(row.secondaryActions == [.delete])
            #expect(row.isEnabled(.checkFile, pending: false, preparingPlayback: true))
            #expect(!row.isEnabled(.play, pending: false, preparingPlayback: false))
            #expect(!row.isEnabled(.retry, pending: false, preparingPlayback: false))
        }
    }

    @Test func pausedProgressUsesTransferredBytesAndKeepsExactReleaseName() {
        let row = presentation(.paused)
        #expect(row.progress == 0.42)
        #expect(row.individualTitle == "S02E08 - The Lights Go Out")
        #expect(row.task.fileName.hasSuffix(".Copy.B.mkv"))

        var movie = row.task
        movie.seasonNumber = nil
        movie.episodeNumber = nil
        let movieRow = DownloadTransferPresentation(task: movie, groupTitle: movie.mediaTitle)
        #expect(movieRow.individualTitle == nil)
        #expect(movieRow.task.fileName == row.task.fileName)
    }

    @Test func pendingCopyBlocksItsActionsButPlaybackPreparationOnlyBlocksPlay() {
        let paused = presentation(.paused)
        let ready = presentation(.completed)
        for action in Action.allCases {
            #expect(!paused.isEnabled(action, pending: true, preparingPlayback: false))
        }
        #expect(paused.isEnabled(.resume, pending: false, preparingPlayback: true))
        #expect(paused.isEnabled(.cancel, pending: false, preparingPlayback: true))
        #expect(!ready.isEnabled(.play, pending: false, preparingPlayback: true))
        #expect(ready.isEnabled(.delete, pending: false, preparingPlayback: true))
        #expect(ready.isEnabled(.play, pending: false, preparingPlayback: false))
    }

    @Test @MainActor
    func rowRetryAndDeleteDoNotRaceAnotherActionOnTheSameCopy() async {
        for startWithRetry in [true, false] {
            let row = presentation(.failed).task
            var another = row
            another.id = "different-copy"
            let manager = HeldRowDownloadManager(heldID: row.id, tasks: [row, another])
            let vm = DownloadsViewModel(appState: AppState(), downloadManager: manager)
            await vm.load()
            let operation = Task {
                if startWithRetry { await vm.retry(row) } else { await vm.remove(row) }
            }
            await manager.waitForFirstAction()
            #expect(vm.pendingTaskIDs == [row.id])
            await vm.retry(row)
            await vm.remove(row)
            await vm.retry(another)
            #expect(await manager.calls == [
                "\(startWithRetry ? "retry" : "delete"):\(row.id)", "retry:\(another.id)"
            ])
            await manager.finish()
            await operation.value
            #expect(vm.pendingTaskIDs.isEmpty)
        }
    }

    @MainActor @Test func batchRetryAndRowActionsCannotSubmitTheSameCopyTwice() async {
        let first = presentation(.failed).task
        var second = first
        second.id = "second-failed-copy"
        let manager = HeldRowDownloadManager(heldID: first.id, tasks: [first, second])
        let vm = DownloadsViewModel(appState: AppState(), downloadManager: manager)
        await vm.load()
        let batch = Task { await vm.retryAllFailed() }
        await manager.waitForFirstAction()
        #expect(await manager.calls == ["retry:\(first.id)"])
        #expect(vm.pendingTaskIDs == [first.id, second.id])
        await vm.retry(second)
        await vm.retryAllFailed()
        #expect(await manager.calls == ["retry:\(first.id)"])
        await manager.finish()
        await batch.value
        #expect(await manager.calls == ["retry:\(first.id)", "retry:\(second.id)"])
        #expect(vm.pendingTaskIDs.isEmpty)
    }

    @MainActor @Test func checkFileRestoresOnlyTheExistingVerifiedCopyAndKeepsItsHistory() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("download-recheck-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let file = root.appendingPathComponent("Exact Saved Cut.mp4")
        let stored = DownloadTask(id: "saved-copy", mediaId: "movie-tmdb-711", fileName: file.lastPathComponent,
            status: .completed, progress: 1, bytesWritten: 16, totalBytes: 16, destinationPath: file.path,
            mediaTitle: "Exact Saved Cut", mediaType: "movie")
        try await database.saveDownloadTask(stored)
        let recorded = try #require(try await database.fetchDownloadTask(id: stored.id))
        try await database.saveWatchHistory(.init(id: "saved-position", mediaId: stored.mediaId,
            title: stored.mediaTitle, progress: 64.5, duration: 720,
            downloadedCopyFingerprint: DownloadPlaybackPolicy.fingerprint(for: stored),
            watchedAt: Date(timeIntervalSince1970: 1_000), isCompleted: false))
        let position = try #require(try await database.fetchMoviePlaybackCheckpoint(mediaID: stored.mediaId))
        #expect(position.progress == 64.5 && position.downloadedCopyFingerprint == DownloadPlaybackPolicy.fingerprint(for: stored))
        let manager = DownloadManager(database: database, downloadsDirectory: root, performer: { _, _, _ in
            Issue.record("Check File must not start a transfer")
            throw CancellationError()
        }, resumePersistedDownloadsOnInit: false)
        let app = AppState(database: database, secretStore: TestSecretStore(), downloadManager: manager)
        let model = DownloadsViewModel(appState: app, downloadManager: manager)
        await model.load()
        let unavailable = try #require(model.tasks.first)
        #expect(model.unavailableFileCount == 1)
        #expect(DownloadTransferPresentation(task: unavailable, groupTitle: stored.mediaTitle).primaryAction == .checkFile)
        #expect(model.completedGroups.isEmpty && model.attentionGroups.count == 1)
        try Data(repeating: 1, count: 15).write(to: file)
        await model.checkFile(unavailable)
        #expect(model.unavailableFileCount == 1 && model.tasks.first?.destinationURL == nil)
        try Data(repeating: 1, count: 16).write(to: file)
        await model.checkFile(unavailable)
        let verified = try #require(model.tasks.first)
        #expect(verified.id == stored.id && verified.destinationURL?.standardizedFileURL == file.standardizedFileURL)
        #expect(DownloadTransferPresentation(task: verified, groupTitle: stored.mediaTitle).primaryAction == .play)
        #expect(model.unavailableFileCount == 0 && model.completedGroups.count == 1)
        #expect(model.pendingTaskIDs.isEmpty && app.activePlayerSession == nil)
        #expect(try await database.fetchDownloadTask(id: stored.id) == recorded)
        let positionAfterCheck = try await database.fetchMoviePlaybackCheckpoint(mediaID: stored.mediaId)
        #expect(positionAfterCheck == position)
        await manager.shutdownAndAwaitAllJobs()
    }

    #if canImport(UIKit)
    @Test @MainActor
    func rendersExactRowsWithStandardAndLargestText() throws {
        for (name, size, width) in [
            ("standard", DynamicTypeSize.large, CGFloat(760)),
            ("narrow", .large, 400),
            ("largest", .accessibility5, 420),
        ] {
            let view = VStack(spacing: 5) {
                row(.paused)
                Divider()
                row(.completed)
                Divider()
                row(.failed)
            }
            .frame(width: width)
            .padding(14)
            .background(Color(red: 0.075, green: 0.08, blue: 0.105))
            .environment(\.dynamicTypeSize, size)
            .environment(\.colorScheme, .dark)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let image = try #require(renderer.uiImage)
            #expect(image.size.width == width + 28)
            if let path = ProcessInfo.processInfo.environment["VPSTUDIO_TRANSFER_ROW_RENDERS"] {
                let png = try #require(image.pngData())
                try png.write(to: URL(fileURLWithPath: path).appending(path: "\(name).png"))
            }
        }
    }

    @MainActor @Test(arguments: ["standard", "largest"])
    func missingFileActionsStayReadableWithoutOfferingPlay(_ variant: String) throws {
        var task = presentation(.completed).task
        task.destinationPath = nil
        let model = DownloadTransferPresentation(task: task, groupTitle: task.mediaTitle)
        let largest = variant == "largest"
        let width: CGFloat = largest ? 420 : 650
        let view = VStack(alignment: .leading, spacing: 20) {
            DownloadsWatchMissingFilesNotice(count: 2, manage: { Issue.record("Render invoked navigation") })
            DownloadTransferRow(presentation: model, progressLabel: "", sizeLabel: nil, statusTint: VPColor.warning,
                progressTint: VPColor.info, pending: false, preparingPlayback: false) { _ in
                Issue.record("Render invoked a file action")
            }
        }
        .frame(width: width).padding(16).background(VPColor.abyss)
        .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
        .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try #require(renderer.uiImage)
        #expect(Int(image.size.width.rounded()) == Int(width + 32))
        if let path = ProcessInfo.processInfo.environment["VPSTUDIO_MISSING_DOWNLOAD_RENDER"] {
            try #require(image.pngData()).write(to: URL(fileURLWithPath: path).appendingPathComponent("\(variant).png"))
        }
    }

    @MainActor
    private func row(_ status: DownloadStatus) -> some View {
        DownloadTransferRow(
            presentation: presentation(status), progressLabel: "42% • 840 MB / 2 GB",
            sizeLabel: status == .completed ? "2 GB" : nil,
            statusTint: status == .failed ? VPColor.danger : VPColor.info, progressTint: VPColor.info,
            pending: false, preparingPlayback: false
        ) { _ in Issue.record("Offscreen render must not activate a transfer") }
    }
    #endif

    private func presentation(_ status: DownloadStatus) -> DownloadTransferPresentation {
        let task = DownloadTask(
            id: "selected-copy", mediaId: "show", fileName: "The.Expedition.S02E08.2160p.Dual.Audio.Extended.Cut.Copy.B.mkv",
            status: status, progress: 0.11, bytesWritten: 840, totalBytes: 2_000,
            destinationPath: status == .completed ? "/unused/copy.mkv" : nil,
            errorMessage: status == .failed ? "Source disconnected before the final segment. Retry to fetch the remaining data." : nil,
            mediaTitle: "The Expedition", mediaType: "series", seasonNumber: 2, episodeNumber: 8, episodeTitle: "The Lights Go Out"
        )
        return DownloadTransferPresentation(task: task, groupTitle: task.mediaTitle)
    }
}

private actor HeldRowDownloadManager: DownloadManaging {
    let heldID: String
    let tasks: [DownloadTask]
    private(set) var calls: [String] = []
    private var arrival: CheckedContinuation<Void, Never>?
    private var release: CheckedContinuation<Void, Never>?

    init(heldID: String, tasks: [DownloadTask]) {
        self.heldID = heldID
        self.tasks = tasks
    }

    func waitForFirstAction() async {
        guard calls.isEmpty else { return }
        await withCheckedContinuation { arrival = $0 }
    }

    func finish() {
        release?.resume()
        release = nil
    }

    private func record(_ name: String, id: String) async {
        calls.append("\(name):\(id)")
        guard id == heldID, calls.count == 1 else { return }
        await withCheckedContinuation {
            release = $0
            arrival?.resume()
            arrival = nil
        }
    }

    func listDownloads() async throws -> [DownloadTask] { tasks }
    func cancelDownload(id: String) async {}
    func pauseDownload(id: String) async throws {}
    func resumeDownload(id: String) async throws {}
    func retryDownload(id: String) async throws { await record("retry", id: id) }
    func removeDownload(id: String) async throws { await record("delete", id: id) }
    func removeDownloads(mediaId: String) async throws {}
}
