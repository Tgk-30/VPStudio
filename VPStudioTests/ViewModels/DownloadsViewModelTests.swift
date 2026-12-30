import Foundation
import Testing
@testable import VPStudio

@Suite
struct DownloadTransferRateEstimatorTests {
    private func sample(_ bytes: Int64, at seconds: TimeInterval, status: DownloadStatus = .downloading) -> DownloadTask {
        DownloadTask(id: "rate", mediaId: "tt-rate", fileName: "rate.mkv", status: status,
                     bytesWritten: bytes, totalBytes: 1_000,
                     createdAt: Date(timeIntervalSince1970: -100_000), updatedAt: Date(timeIntervalSince1970: seconds))
    }

    @Test func estimatesOnlyFromObservedProgressNotOriginalCreationTime() {
        var rate = DownloadTransferRateEstimator()
        let first = sample(100, at: 100)
        rate.observe(first)
        #expect(rate.remainingSeconds(for: first) == nil)
        let later = sample(300, at: 102)
        rate.observe(later)
        #expect(rate.bytesPerSecond == 100)
        #expect(rate.remainingSeconds(for: later) == 7)
    }

    @Test(arguments: [DownloadStatus.paused, .queued, .failed, .cancelled, .completed])
    func stoppedStatesExcludeTheirEntireWaitFromTheNextEstimate(status: DownloadStatus) {
        var rate = DownloadTransferRateEstimator()
        rate.observe(sample(100, at: 100))
        rate.observe(sample(300, at: 102))
        rate.observe(sample(300, at: 103, status: status))
        #expect(rate.bytesPerSecond == nil)
        let resumed = sample(300, at: 10_000)
        rate.observe(resumed)
        #expect(rate.remainingSeconds(for: resumed) == nil)
        let later = sample(500, at: 10_002)
        rate.observe(later)
        #expect(rate.remainingSeconds(for: later) == 5)
    }

    @Test func restartedCountersAndLongGapsRequireFreshSamples() {
        var rate = DownloadTransferRateEstimator()
        rate.observe(sample(800, at: 100))
        rate.observe(sample(900, at: 102))
        rate.observe(sample(10, at: 103))
        #expect(rate.bytesPerSecond == nil)
        rate.observe(sample(110, at: 105))
        #expect(rate.bytesPerSecond == 50)
        rate.observe(sample(210, at: 200))
        #expect(rate.bytesPerSecond == nil)
        rate.observe(sample(310, at: 202))
        #expect(rate.bytesPerSecond == 50)
        rate.observe(sample(410, at: 201))
        #expect(rate.bytesPerSecond == nil)
    }

    @Test func recentWindowAdaptsWithoutAveragesFromAnOldTransfer() {
        var rate = DownloadTransferRateEstimator()
        rate.observe(sample(0, at: 0))
        rate.observe(sample(1_000, at: 10))
        #expect(rate.bytesPerSecond == 100)
        rate.observe(sample(1_040, at: 12))
        #expect(rate.bytesPerSecond == 20)
    }

    @Test func unknownFinishedInvalidAndPausedValuesDoNotInventAnETA() {
        var rate = DownloadTransferRateEstimator()
        rate.observe(sample(100, at: 100))
        rate.observe(sample(300, at: 102))
        var unknown = sample(400, at: 103)
        unknown.totalBytes = nil
        #expect(rate.remainingSeconds(for: unknown) == nil)
        #expect(rate.remainingSeconds(for: sample(1_000, at: 103)) == nil)
        #expect(rate.remainingSeconds(for: sample(300, at: 103, status: .paused)) == nil)
        var invalid = sample(300, at: 103)
        invalid.bytesWritten = -1
        rate.observe(invalid)
        #expect(rate.bytesPerSecond == nil)
    }

    @Test @MainActor
    func viewModelResetsItsEstimateAcrossRealPauseAndResumeHandlers() async {
        let manager = StubDownloadManager()
        let vm = DownloadsViewModel(appState: IsolatedAppState.make(), downloadManager: manager)
        await manager.setDownloads([sample(100, at: 100)])
        await vm.load()
        let later = sample(300, at: 102)
        await manager.setDownloads([later])
        await vm.load()
        #expect(vm.estimatedTimeRemaining(for: later) == 7)
        await vm.pause(later)
        #expect(vm.estimatedTimeRemaining(for: later) == nil)
        await vm.resume(later)
        let restarted = sample(300, at: 10_000)
        await manager.setDownloads([restarted])
        await vm.load()
        #expect(vm.estimatedTimeRemaining(for: restarted) == nil)
        let progressing = sample(500, at: 10_002)
        await manager.setDownloads([progressing])
        await vm.load()
        #expect(vm.estimatedTimeRemaining(for: progressing) == 5)
    }
}

// MARK: - DownloadMediaGroup Model Tests

@Suite
struct DownloadMediaGroupTests {
    @Test
    func posterURLBuildsFromPath() {
        let group = DownloadMediaGroup(
            mediaId: "tt100",
            mediaTitle: "Movie",
            mediaType: "movie",
            posterPath: "/abc123.jpg",
            tasks: []
        )
        #expect(group.posterURL?.absoluteString == "https://image.tmdb.org/t/p/w342/abc123.jpg")
    }

    @Test
    func posterURLPreservesAbsoluteOMDbURL() {
        let group = DownloadMediaGroup(
            mediaId: "tt100",
            mediaTitle: "Movie",
            mediaType: "movie",
            posterPath: "https://m.media-amazon.com/images/M/poster.jpg",
            tasks: []
        )
        #expect(group.posterURL?.absoluteString == "https://m.media-amazon.com/images/M/poster.jpg")
    }

    @Test
    func posterURLIsNilWhenPathIsNil() {
        let group = DownloadMediaGroup(
            mediaId: "tt100",
            mediaTitle: "Movie",
            mediaType: "movie",
            posterPath: nil,
            tasks: []
        )
        #expect(group.posterURL == nil)
    }

    @Test
    func completedCountFiltersCorrectly() {
        let group = DownloadMediaGroup(
            mediaId: "tt100",
            mediaTitle: "Movie",
            mediaType: "movie",
            posterPath: nil,
            tasks: [
                makeTask(id: "1", status: .completed),
                makeTask(id: "2", status: .downloading),
                makeTask(id: "3", status: .completed),
                makeTask(id: "4", status: .failed),
            ]
        )
        #expect(group.completedCount == 2)
    }

    @Test
    func totalCountIsTaskCount() {
        let group = DownloadMediaGroup(
            mediaId: "tt100",
            mediaTitle: "Movie",
            mediaType: "movie",
            posterPath: nil,
            tasks: [
                makeTask(id: "1", status: .completed),
                makeTask(id: "2", status: .downloading),
            ]
        )
        #expect(group.totalCount == 2)
    }

    @Test
    func overallProgressAveragesTasks() {
        let group = DownloadMediaGroup(
            mediaId: "tt100",
            mediaTitle: "Movie",
            mediaType: "movie",
            posterPath: nil,
            tasks: [
                makeTask(id: "1", progress: 1.0),
                makeTask(id: "2", progress: 0.5),
            ]
        )
        #expect(abs(group.overallProgress - 0.75) < 0.001)
    }

    @Test
    func overallProgressZeroForEmptyTasks() {
        let group = DownloadMediaGroup(
            mediaId: "tt100",
            mediaTitle: "Movie",
            mediaType: "movie",
            posterPath: nil,
            tasks: []
        )
        #expect(group.overallProgress == 0)
    }

    @Test
    func hasActiveDownloadsDetectsNonTerminal() {
        let groupWithActive = DownloadMediaGroup(
            mediaId: "tt100",
            mediaTitle: "Movie",
            mediaType: "movie",
            posterPath: nil,
            tasks: [
                makeTask(id: "1", status: .completed),
                makeTask(id: "2", status: .downloading),
            ]
        )
        #expect(groupWithActive.hasActiveDownloads == true)

        let groupAllTerminal = DownloadMediaGroup(
            mediaId: "tt101",
            mediaTitle: "Movie 2",
            mediaType: "movie",
            posterPath: nil,
            tasks: [
                makeTask(id: "3", status: .completed),
                makeTask(id: "4", status: .failed),
            ]
        )
        #expect(groupAllTerminal.hasActiveDownloads == false)
        #expect(groupAllTerminal.isFullyDownloaded == false)
        #expect(groupAllTerminal.needsAttention == true)
    }

    @Test
    func fullyDownloadedRequiresEveryTaskToComplete() {
        let complete = DownloadMediaGroup(
            mediaId: "tt-complete",
            mediaTitle: "Complete",
            mediaType: "movie",
            posterPath: nil,
            tasks: [makeTask(status: .completed), makeTask(status: .completed)]
        )
        #expect(complete.isFullyDownloaded)
        #expect(!complete.needsAttention)
    }

    @Test
    func identifiableUsesMediaId() {
        let group = DownloadMediaGroup(
            mediaId: "tt999",
            mediaTitle: "Title",
            mediaType: "movie",
            posterPath: nil,
            tasks: []
        )
        #expect(group.id == "tt999")
    }

    private func makeTask(
        id: String = UUID().uuidString,
        status: DownloadStatus = .queued,
        progress: Double = 0
    ) -> DownloadTask {
        DownloadTask(
            id: id,
            mediaId: "tt100",
            streamURL: "https://cdn.example.com/file.mkv",
            fileName: "file.mkv",
            status: status,
            progress: progress
        )
    }
}

// MARK: - DownloadsViewModel Tests

@Suite(.serialized)
struct DownloadsViewModelTests {
    @Test @MainActor
    func pauseAndResumeReloadAuthoritativeStateAndSeparatePausedGroups() async {
        let manager = StubDownloadManager()
        let task = DownloadTask(id: "pause", mediaId: "tt-pause", fileName: "pause.mkv", status: .downloading,
                                progress: 0.4, bytesWritten: 4, totalBytes: 10)
        await manager.setDownloads([task])
        let vm = DownloadsViewModel(appState: IsolatedAppState.make(), downloadManager: manager)
        await vm.load()
        await vm.pause(task)
        #expect(vm.tasks.first?.status == .paused)
        #expect(vm.pausedTaskCount == 1)
        #expect(vm.pausedGroups.count == 1)
        #expect(vm.activeGroups.isEmpty)
        #expect(vm.attentionGroups.isEmpty)
        #expect(vm.pendingTaskIDs.isEmpty)
        await vm.resume(task)
        #expect(vm.tasks.first?.status == .queued)
        #expect(vm.tasks.first?.bytesWritten == 4)
        #expect(vm.pausedGroups.isEmpty)
        #expect(vm.activeTaskCount == 1)
    }

    @Test @MainActor
    func pauseFailureLeavesTheExistingRowAndExposesRecovery() async {
        let task = DownloadTask(id: "pause", mediaId: "tt-pause", fileName: "pause.mkv", status: .downloading)
        let vm = DownloadsViewModel(appState: IsolatedAppState.make(), downloadManager: FailingDownloadManager(error: URLError(.notConnectedToInternet)))
        vm.tasks = [task]
        await vm.pause(task)
        #expect(vm.tasks == [task])
        #expect(vm.rootError != nil)
        #expect(vm.pendingTaskIDs.isEmpty)
    }

    @Test @MainActor
    func bulkPauseAndResumeDoNotChangeFailedCompletedOrCancelledRows() async {
        let manager = StubDownloadManager()
        let statuses: [DownloadStatus] = [.downloading, .queued, .resolving, .failed, .completed, .cancelled]
        let tasks = statuses.map { DownloadTask(id: $0.rawValue, mediaId: "tt-\($0.rawValue)", fileName: "video.mkv", status: $0) }
        await manager.setDownloads(tasks)
        let vm = DownloadsViewModel(appState: IsolatedAppState.make(), downloadManager: manager)
        await vm.load()
        await vm.pauseAllActive()
        #expect(vm.pausedTaskCount == 3)
        #expect(vm.activeTaskCount == 0)
        #expect(vm.tasks.filter { [.failed, .completed, .cancelled].contains($0.status) } == Array(tasks.suffix(3)))
        await vm.resumeAllPaused()
        #expect(vm.pausedTaskCount == 0)
        #expect(vm.activeTaskCount == 3)
        #expect(vm.tasks.filter { [.failed, .completed, .cancelled].contains($0.status) } == Array(tasks.suffix(3)))
    }

    // MARK: - Load & Grouping

    @Test
    @MainActor
    func loadPopulatesGroupsAndTasks() async {
        let appState = IsolatedAppState.make()
        let stubManager = StubDownloadManager()
        let task1 = DownloadTask(mediaId: "tt100", streamURL: "https://cdn.example.com/1.mkv", fileName: "1.mkv", mediaTitle: "Movie A", mediaType: "movie")
        let task2 = DownloadTask(mediaId: "tt100", streamURL: "https://cdn.example.com/2.mkv", fileName: "2.mkv", mediaTitle: "Movie A", mediaType: "movie")
        let task3 = DownloadTask(mediaId: "tt200", streamURL: "https://cdn.example.com/3.mkv", fileName: "3.mkv", mediaTitle: "Movie B", mediaType: "movie")
        await stubManager.setDownloads([task1, task2, task3])

        let vm = DownloadsViewModel(appState: appState, downloadManager: stubManager)
        await vm.load()

        #expect(vm.tasks.count == 3)
        #expect(vm.groups.count == 2)

        let groupA = vm.groups.first(where: { $0.mediaId == "tt100" })
        #expect(groupA?.tasks.count == 2)
        #expect(groupA?.mediaTitle == "Movie A")

        let groupB = vm.groups.first(where: { $0.mediaId == "tt200" })
        #expect(groupB?.tasks.count == 1)
    }

    @Test
    @MainActor
    func loadGroupsSeriesEpisodesBySortKey() async {
        let appState = IsolatedAppState.make()
        let stubManager = StubDownloadManager()
        // Episodes out of order: S02E01, S01E03, S01E01
        let ep1 = DownloadTask(mediaId: "tt300", streamURL: "https://cdn.example.com/s02e01.mkv", fileName: "s02e01.mkv", mediaTitle: "Show", mediaType: "series", seasonNumber: 2, episodeNumber: 1, episodeTitle: "Ep 1")
        let ep2 = DownloadTask(mediaId: "tt300", streamURL: "https://cdn.example.com/s01e03.mkv", fileName: "s01e03.mkv", mediaTitle: "Show", mediaType: "series", seasonNumber: 1, episodeNumber: 3, episodeTitle: "Ep 3")
        let ep3 = DownloadTask(mediaId: "tt300", streamURL: "https://cdn.example.com/s01e01.mkv", fileName: "s01e01.mkv", mediaTitle: "Show", mediaType: "series", seasonNumber: 1, episodeNumber: 1, episodeTitle: "Ep 1")
        await stubManager.setDownloads([ep1, ep2, ep3])

        let vm = DownloadsViewModel(appState: appState, downloadManager: stubManager)
        await vm.load()

        #expect(vm.groups.count == 1)
        let group = vm.groups[0]
        #expect(group.mediaType == "series")

        // Should be sorted: S01E01, S01E03, S02E01
        let sortKeys = group.tasks.map(\.episodeSortKey)
        #expect(sortKeys == [10001, 10003, 20001])
    }

    @Test
    @MainActor
    func loadSortsTasksWithSameEpisodeSortKeyByCreationDate() async {
        let appState = IsolatedAppState.make()
        let stubManager = StubDownloadManager()
        let older = DownloadTask(
            mediaId: "tt301",
            streamURL: "https://cdn.example.com/s01e01-a.mkv",
            fileName: "s01e01-a.mkv",
            mediaTitle: "Show",
            mediaType: "series",
            seasonNumber: 1,
            episodeNumber: 1,
            episodeTitle: "Ep 1",
            createdAt: Date(timeIntervalSinceReferenceDate: 100)
        )
        let newer = DownloadTask(
            mediaId: "tt301",
            streamURL: "https://cdn.example.com/s01e01-b.mkv",
            fileName: "s01e01-b.mkv",
            mediaTitle: "Show",
            mediaType: "series",
            seasonNumber: 1,
            episodeNumber: 1,
            episodeTitle: "Ep 1",
            createdAt: Date(timeIntervalSinceReferenceDate: 200)
        )
        await stubManager.setDownloads([newer, older])

        let vm = DownloadsViewModel(appState: appState, downloadManager: stubManager)
        await vm.load()

        #expect(vm.groups.first?.tasks.map(\.id) == [older.id, newer.id])
    }

    @Test
    @MainActor
    func loadNormalizesTaskProgressFromByteCountsBeforeGrouping() async {
        let appState = IsolatedAppState.make()
        let stubManager = StubDownloadManager()
        let task = DownloadTask(
            mediaId: "tt302",
            streamURL: "https://cdn.example.com/movie.mkv",
            fileName: "movie.mkv",
            status: .downloading,
            progress: 0.1,
            bytesWritten: 750,
            totalBytes: 1_000,
            mediaTitle: "Movie"
        )
        await stubManager.setDownloads([task])

        let vm = DownloadsViewModel(appState: appState, downloadManager: stubManager)
        await vm.load()

        #expect(vm.tasks.first?.progress == 0.75)
        #expect(vm.groups.first?.overallProgress == 0.75)
    }

    @Test
    @MainActor
    func loadWithEmptyResultsSetsEmptyGroupsAndTasks() async {
        let appState = IsolatedAppState.make()
        let stubManager = StubDownloadManager()
        await stubManager.setDownloads([])

        let vm = DownloadsViewModel(appState: appState, downloadManager: stubManager)
        await vm.load()

        #expect(vm.tasks.isEmpty)
        #expect(vm.groups.isEmpty)
        #expect(vm.rootError == nil)
        #expect(vm.errorMessage == nil)
    }

    @Test
    @MainActor
    func loadErrorSetsTypedRootError() async {
        let appState = IsolatedAppState.make()
        let manager = FailingDownloadManager(error: NSError(domain: "test", code: 42, userInfo: [NSLocalizedDescriptionKey: "load-failed"]))

        let vm = DownloadsViewModel(appState: appState, downloadManager: manager)
        await vm.load()

        #expect(vm.rootError == .unknown("load-failed"))
        #expect(vm.errorMessage == "load-failed")
    }

    @Test
    @MainActor
    func loadFailureRetainsExistingContent() async {
        let appState = IsolatedAppState.make()
        let manager = FailingDownloadManager(error: NSError(domain: "test", code: 43, userInfo: [NSLocalizedDescriptionKey: "refresh-failed"]))
        let retainedTask = DownloadTask(mediaId: "tt100", streamURL: "https://cdn.example.com/1.mkv", fileName: "1.mkv", mediaTitle: "Retained")

        let vm = DownloadsViewModel(appState: appState, downloadManager: manager)
        vm.tasks = [retainedTask]
        vm.groups = [
            DownloadMediaGroup(
                mediaId: retainedTask.mediaId,
                mediaTitle: retainedTask.mediaTitle,
                mediaType: retainedTask.mediaType,
                posterPath: retainedTask.posterPath,
                tasks: [retainedTask]
            )
        ]

        await vm.load()

        #expect(vm.tasks.map(\.id) == [retainedTask.id])
        #expect(vm.groups.map(\.mediaId) == [retainedTask.mediaId])
        #expect(vm.rootError == .unknown("refresh-failed"))
    }

    @Test
    @MainActor
    func successfulLoadClearsPriorRootError() async {
        let appState = IsolatedAppState.make()
        let stubManager = StubDownloadManager()
        let task = DownloadTask(mediaId: "tt100", streamURL: "https://cdn.example.com/1.mkv", fileName: "1.mkv")
        await stubManager.setDownloads([task])

        let vm = DownloadsViewModel(appState: appState, downloadManager: stubManager)
        vm.rootError = .unknown("stale-error")

        await vm.load()

        #expect(vm.rootError == nil)
        #expect(vm.tasks.map(\.id) == [task.id])
    }

    // MARK: - Cancel

    @Test
    @MainActor
    func cancelUpdatesTaskStatus() async {
        let appState = IsolatedAppState.make()
        let stubManager = StubDownloadManager()
        let task = DownloadTask(mediaId: "tt100", streamURL: "https://cdn.example.com/1.mkv", fileName: "1.mkv", status: .downloading)
        await stubManager.setDownloads([task])

        let vm = DownloadsViewModel(appState: appState, downloadManager: stubManager)
        await vm.load()
        await vm.cancel(task)

        #expect(vm.tasks.first?.status == .cancelled)
    }

    // MARK: - Retry

    @Test
    @MainActor
    func retryRequeuesTask() async {
        let appState = IsolatedAppState.make()
        let stubManager = StubDownloadManager()
        let task = DownloadTask(mediaId: "tt100", streamURL: "https://cdn.example.com/1.mkv", fileName: "1.mkv", status: .failed)
        await stubManager.setDownloads([task])

        let vm = DownloadsViewModel(appState: appState, downloadManager: stubManager)
        await vm.load()
        vm.rootError = .unknown("stale retry error")
        await vm.retry(task)

        #expect(vm.tasks.first?.status == .queued)
        #expect(vm.rootError == nil)
    }

    @MainActor @Test(arguments: [false, true])
    func retryUsesTheManagersCompletedResultWithoutCreatingAnotherTransfer(bulk: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("retry-recovered-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let file = root.appendingPathComponent("RECOVERED.mp4")
        let bytes = Data(repeating: 42, count: 16)
        try bytes.write(to: file)
        let failed = DownloadTask(id: "recoverable", mediaId: "tt-recovered", fileName: file.lastPathComponent,
            status: .failed, bytesWritten: 8, totalBytes: 16, destinationPath: file.path,
            errorMessage: "Interrupted", mediaTitle: "Exact Saved Copy", expectedBytes: 16)
        try await database.saveDownloadTask(failed)
        let manager = DownloadManager(database: database, downloadsDirectory: root, performer: { _, _, _ in
            Issue.record("A verified completed file must not start a new transfer")
            throw CancellationError()
        }, resumePersistedDownloadsOnInit: false)
        let app = AppState(database: database, secretStore: TestSecretStore(), downloadManager: manager)
        let vm = DownloadsViewModel(appState: app, downloadManager: manager)
        await vm.load()
        let displayed = try #require(vm.tasks.first)
        #expect(displayed.status == .failed)
        if bulk {
            await vm.retryAllFailed()
        } else {
            await vm.retry(displayed)
        }
        let persisted = try #require(try await database.fetchDownloadTask(id: failed.id))
        #expect(persisted.status == .completed && persisted.bytesWritten == 16)
        #expect(vm.tasks.first?.status == .completed)
        #expect(vm.tasks.first?.destinationURL?.standardizedFileURL == file.standardizedFileURL)
        #expect(vm.tasks.first?.bytesWritten == 16)
        #expect(vm.completedGroups.first?.tasks.map(\.id) == [failed.id])
        #expect(vm.activeGroups.isEmpty && vm.pendingTaskIDs.isEmpty && app.activePlayerSession == nil)
        #expect(try Data(contentsOf: file) == bytes)
        await manager.shutdownAndAwaitAllJobs()
    }

    @Test
    @MainActor
    func retryErrorSurfacesMessage() async {
        let appState = IsolatedAppState.make()
        let stubManager = StubDownloadManager()
        let task = DownloadTask(mediaId: "tt100", streamURL: "https://cdn.example.com/1.mkv", fileName: "1.mkv", status: .failed)
        await stubManager.setDownloads([task])
        await stubManager.setRetryError(NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "retry-error"]))

        let vm = DownloadsViewModel(appState: appState, downloadManager: stubManager)
        await vm.load()
        await vm.retry(task)

        #expect(vm.rootError == .unknown("retry-error"))
        #expect(vm.errorMessage == "retry-error")
        #expect(vm.tasks.map(\.id) == [task.id])
        #expect(vm.tasks.first?.status == .failed)
    }

    // MARK: - Remove Single

    @Test
    @MainActor
    func removeDeletesTask() async {
        let appState = IsolatedAppState.make()
        let stubManager = StubDownloadManager()
        let task = DownloadTask(mediaId: "tt100", streamURL: "https://cdn.example.com/1.mkv", fileName: "1.mkv")
        await stubManager.setDownloads([task])

        let vm = DownloadsViewModel(appState: appState, downloadManager: stubManager)
        await vm.load()
        #expect(vm.tasks.count == 1)

        await vm.remove(task)
        #expect(vm.tasks.isEmpty)
        #expect(vm.groups.isEmpty)
    }

    @Test
    @MainActor
    func removeErrorSurfacesMessage() async {
        let appState = IsolatedAppState.make()
        let stubManager = StubDownloadManager()
        let task = DownloadTask(mediaId: "tt100", streamURL: "https://cdn.example.com/1.mkv", fileName: "1.mkv")
        await stubManager.setDownloads([task])
        await stubManager.setRemoveError(NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "remove-error"]))

        let vm = DownloadsViewModel(appState: appState, downloadManager: stubManager)
        await vm.load()
        await vm.remove(task)

        #expect(vm.rootError == .unknown("remove-error"))
        #expect(vm.errorMessage == "remove-error")
        #expect(vm.tasks.map(\.id) == [task.id])
        #expect(vm.groups.map(\.mediaId) == [task.mediaId])
    }

    // MARK: - Remove All (Group Delete)

    @Test
    @MainActor
    func removeAllDeletesEntireMediaGroup() async {
        let appState = IsolatedAppState.make()
        let stubManager = StubDownloadManager()
        let task1 = DownloadTask(mediaId: "tt100", streamURL: "https://cdn.example.com/1.mkv", fileName: "1.mkv", mediaTitle: "Movie A")
        let task2 = DownloadTask(mediaId: "tt100", streamURL: "https://cdn.example.com/2.mkv", fileName: "2.mkv", mediaTitle: "Movie A")
        let task3 = DownloadTask(mediaId: "tt200", streamURL: "https://cdn.example.com/3.mkv", fileName: "3.mkv", mediaTitle: "Movie B")
        await stubManager.setDownloads([task1, task2, task3])

        let vm = DownloadsViewModel(appState: appState, downloadManager: stubManager)
        await vm.load()
        #expect(vm.groups.count == 2)

        await vm.removeAll(mediaId: "tt100")
        #expect(vm.groups.count == 1)
        #expect(vm.groups.first?.mediaId == "tt200")
        #expect(vm.tasks.count == 1)
    }

    @Test
    @MainActor
    func removeAllErrorSurfacesMessage() async {
        let appState = IsolatedAppState.make()
        let stubManager = StubDownloadManager()
        let task = DownloadTask(mediaId: "tt100", streamURL: "https://cdn.example.com/1.mkv", fileName: "1.mkv")
        await stubManager.setDownloads([task])
        // Use a spaced message: the log/secret redaction that AppError.errorDescription
        // applies intentionally masks contiguous 16+char tokens (which "remove-all-error"
        // coincidentally is). This test verifies error *surfacing*, not redaction.
        await stubManager.setRemoveError(NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "remove all failed"]))

        let vm = DownloadsViewModel(appState: appState, downloadManager: stubManager)
        await vm.load()
        await vm.removeAll(mediaId: "tt100")

        #expect(vm.rootError == .unknown("remove all failed"))
        #expect(vm.errorMessage == "remove all failed")
        #expect(vm.tasks.map(\.id) == [task.id])
        #expect(vm.groups.map(\.mediaId) == [task.mediaId])
    }

    // MARK: - Play File

    @Test
    @MainActor
    func playFileIgnoresNonCompletedTask() async {
        let appState = IsolatedAppState.make()
        let stubManager = StubDownloadManager()
        let task = DownloadTask(mediaId: "tt100", streamURL: "https://cdn.example.com/1.mkv", fileName: "1.mkv", status: .downloading)

        let vm = DownloadsViewModel(appState: appState, downloadManager: stubManager)
        vm.playFile(task)

        // Should not crash or set a session for non-completed downloads
        #expect(appState.activePlayerSession == nil)
    }

    @Test
    @MainActor
    func playFileIgnoresTaskWithNoDestination() async {
        let appState = IsolatedAppState.make()
        let stubManager = StubDownloadManager()
        let task = DownloadTask(mediaId: "tt100", streamURL: "https://cdn.example.com/1.mkv", fileName: "1.mkv", status: .completed, destinationPath: nil)

        let vm = DownloadsViewModel(appState: appState, downloadManager: stubManager)
        vm.playFile(task)

        #expect(appState.activePlayerSession == nil)
    }

    // MARK: - Group Ordering

    #if !os(macOS)
    @Test @MainActor
    func localEpisodeSessionKeepsTheSeriesTitleAndEpisodeContextSeparate() throws {
        let appState = IsolatedAppState.make(testHooks: .init())
        let task = DownloadTask(mediaId: "series", episodeId: "series-s2e3", fileName: "episode.mp4", status: .completed,
                                destinationPath: "/tmp/vpstudio-episode-context.mp4", mediaTitle: "Series", mediaType: "series",
                                seasonNumber: 2, episodeNumber: 3, episodeTitle: "Three")
        let vm = DownloadsViewModel(appState: appState, downloadManager: StubDownloadManager())
        vm.playFile(task)
        let session = try #require(appState.activePlayerSession)
        #expect(session.mediaTitle == "Series")
        #expect(session.episodeId == "series-s2e3")
        #expect(session.episodeDisplayTitle == "S02E03 - Three")
        #expect(session.stream.streamURL.path == "/tmp/vpstudio-episode-context.mp4")
    }
    #endif

    @Test
    @MainActor
    func groupsOrderedByMostRecentUpdate() async {
        let appState = IsolatedAppState.make()
        let stubManager = StubDownloadManager()
        let oldDate = Date(timeIntervalSinceReferenceDate: 1000)
        let newDate = Date(timeIntervalSinceReferenceDate: 2000)

        let task1 = DownloadTask(mediaId: "tt100", streamURL: "https://cdn.example.com/1.mkv", fileName: "1.mkv", mediaTitle: "Old Movie", updatedAt: oldDate)
        let task2 = DownloadTask(mediaId: "tt200", streamURL: "https://cdn.example.com/2.mkv", fileName: "2.mkv", mediaTitle: "New Movie", updatedAt: newDate)
        await stubManager.setDownloads([task1, task2])

        let vm = DownloadsViewModel(appState: appState, downloadManager: stubManager)
        await vm.load()

        #expect(vm.groups.count == 2)
        #expect(vm.groups[0].mediaId == "tt200") // newer first
        #expect(vm.groups[1].mediaId == "tt100")
    }

    @Test
    @MainActor
    func groupUsesFirstTaskPosterPath() async {
        let appState = IsolatedAppState.make()
        let stubManager = StubDownloadManager()
        let task1 = DownloadTask(mediaId: "tt100", streamURL: "https://cdn.example.com/1.mkv", fileName: "1.mkv", mediaTitle: "Movie", posterPath: "/poster.jpg")
        await stubManager.setDownloads([task1])

        let vm = DownloadsViewModel(appState: appState, downloadManager: stubManager)
        await vm.load()

        #expect(vm.groups.first?.posterPath == "/poster.jpg")
        #expect(vm.groups.first?.posterURL?.absoluteString == "https://image.tmdb.org/t/p/w342/poster.jpg")
    }

    // MARK: - Cancellation Safety

    @Test
    @MainActor
    func cancelledLoadDoesNotPublishCancellationAsError() async {
        let appState = IsolatedAppState.make()
        let manager = CancellableBlockingDownloadManager()
        let vm = DownloadsViewModel(appState: appState, downloadManager: manager)
        let baselineTask = DownloadTask(mediaId: "baseline", streamURL: "https://cdn.example.com/baseline.mkv", fileName: "baseline.mkv")
        vm.tasks = [baselineTask]

        let loadTask = Task { await vm.load() }
        await manager.waitForFirstListStart()
        loadTask.cancel()
        await loadTask.value

        #expect(vm.tasks.map(\.id) == [baselineTask.id])
        #expect(vm.errorMessage == nil)
    }

    @Test
    @MainActor
    func cancelledOlderLoadCannotOverwriteNewerLoadResults() async {
        let appState = IsolatedAppState.make()
        let staleTask = DownloadTask(mediaId: "stale", streamURL: "https://cdn.example.com/stale.mkv", fileName: "stale.mkv")
        let freshTask = DownloadTask(mediaId: "fresh", streamURL: "https://cdn.example.com/fresh.mkv", fileName: "fresh.mkv")
        let manager = NonCooperativeBlockingDownloadManager(
            firstResult: [staleTask],
            secondResult: [freshTask]
        )
        let vm = DownloadsViewModel(appState: appState, downloadManager: manager)

        let olderLoad = Task { await vm.load() }
        await manager.waitForFirstListStart()
        olderLoad.cancel()

        let newerLoad = Task { await vm.load() }
        await newerLoad.value

        await manager.unblockFirstList()
        await olderLoad.value

        #expect(vm.tasks.map(\.id) == [freshTask.id])
        #expect(vm.errorMessage == nil)
    }

    // MARK: - Mixed Media Types

    @Test
    @MainActor
    func mixedMovieAndSeriesGroupsSeparately() async {
        let appState = IsolatedAppState.make()
        let stubManager = StubDownloadManager()

        let movie = DownloadTask(mediaId: "tt100", streamURL: "https://cdn.example.com/movie.mkv", fileName: "movie.mkv", mediaTitle: "Movie", mediaType: "movie")
        let ep1 = DownloadTask(mediaId: "tt200", streamURL: "https://cdn.example.com/s01e01.mkv", fileName: "s01e01.mkv", mediaTitle: "Series", mediaType: "series", seasonNumber: 1, episodeNumber: 1)
        let ep2 = DownloadTask(mediaId: "tt200", streamURL: "https://cdn.example.com/s01e02.mkv", fileName: "s01e02.mkv", mediaTitle: "Series", mediaType: "series", seasonNumber: 1, episodeNumber: 2)
        await stubManager.setDownloads([movie, ep1, ep2])

        let vm = DownloadsViewModel(appState: appState, downloadManager: stubManager)
        await vm.load()

        #expect(vm.groups.count == 2)
        let movieGroup = vm.groups.first(where: { $0.mediaType == "movie" })
        let seriesGroup = vm.groups.first(where: { $0.mediaType == "series" })

        #expect(movieGroup?.tasks.count == 1)
        #expect(seriesGroup?.tasks.count == 2)
    }

    // MARK: - Exhaustive Mutation Tests (preserved from original)

    @Test(arguments: ExhaustiveMode.choose(fast: Array(0..<30), full: Array(0..<30)))
    @MainActor
    func loadAndMutationsReloadState(index: Int) async {
        let appState = IsolatedAppState.make()
        let stubManager = StubDownloadManager()
        let task = DownloadTask(mediaId: "tt\(index)", streamURL: "https://cdn.example.com/\(index).mkv", fileName: "\(index).mkv")
        await stubManager.setDownloads([task])

        let viewModel = DownloadsViewModel(appState: appState, downloadManager: stubManager)
        await viewModel.load()
        #expect(viewModel.tasks.count == 1)
        #expect(viewModel.groups.count == 1)

        await viewModel.cancel(task)
        #expect(viewModel.tasks.first?.status == .cancelled)

        await viewModel.retry(task)
        #expect(viewModel.tasks.first?.status == .queued)

        await viewModel.remove(task)
        #expect(viewModel.tasks.isEmpty)
        #expect(viewModel.groups.isEmpty)
    }

    @Test(arguments: ExhaustiveMode.choose(fast: Array(0..<30), full: Array(0..<30)))
    @MainActor
    func retryAndRemoveErrorsSurface(index: Int) async {
        let sampleError = NSError(domain: "test", code: index, userInfo: [NSLocalizedDescriptionKey: "sample-\(index)"])

        let appState = IsolatedAppState.make()
        let stubManager = StubDownloadManager()
        let task = DownloadTask(mediaId: "tt\(index)", streamURL: "https://cdn.example.com/\(index).mkv",
            fileName: "\(index).mkv", status: .failed)
        await stubManager.setDownloads([task])
        await stubManager.setRetryError(sampleError)

        let viewModel = DownloadsViewModel(appState: appState, downloadManager: stubManager)
        await viewModel.load()
        await viewModel.retry(task)
        #expect(viewModel.errorMessage?.contains("sample-") == true)

        await stubManager.setRetryError(nil)
        await stubManager.setRemoveError(sampleError)
        await viewModel.remove(task)
        #expect(viewModel.errorMessage?.contains("sample-") == true)
    }
}

// MARK: - Test Helpers

private actor FailingDownloadManager: DownloadManaging {
    let error: Error

    init(error: Error) {
        self.error = error
    }

    func listDownloads() async throws -> [DownloadTask] {
        throw error
    }

    func cancelDownload(id: String) async {}
    func pauseDownload(id: String) async throws { throw error }
    func resumeDownload(id: String) async throws { throw error }
    func retryDownload(id: String) async throws { throw error }
    func removeDownload(id: String) async throws { throw error }
    func removeDownloads(mediaId: String) async throws { throw error }
}

private actor CancellableBlockingDownloadManager: DownloadManaging {
    private var listCalls = 0
    private var firstListContinuation: CheckedContinuation<[DownloadTask], Error>?
    private var firstListStartedContinuation: CheckedContinuation<Void, Never>?

    func listDownloads() async throws -> [DownloadTask] {
        listCalls += 1
        if listCalls == 1 {
            return try await withTaskCancellationHandler(
                operation: {
                    try await withCheckedThrowingContinuation { continuation in
                        firstListContinuation = continuation
                        firstListStartedContinuation?.resume()
                        firstListStartedContinuation = nil
                    }
                },
                onCancel: {
                    Task { await self.resumeFirstListIfNeeded(throwing: CancellationError()) }
                }
            )
        }

        return []
    }

    func waitForFirstListStart() async {
        if firstListContinuation != nil {
            return
        }

        await withCheckedContinuation { continuation in
            firstListStartedContinuation = continuation
        }
    }

    private func resumeFirstListIfNeeded(throwing error: Error) {
        firstListContinuation?.resume(throwing: error)
        firstListContinuation = nil
    }

    func cancelDownload(id: String) async {}
    func pauseDownload(id: String) async throws {}
    func resumeDownload(id: String) async throws {}
    func retryDownload(id: String) async throws {}
    func removeDownload(id: String) async throws {}
    func removeDownloads(mediaId: String) async throws {}
}

private actor NonCooperativeBlockingDownloadManager: DownloadManaging {
    private let firstResult: [DownloadTask]
    private let secondResult: [DownloadTask]

    private var listCalls = 0
    private var firstListContinuation: CheckedContinuation<[DownloadTask], Never>?
    private var firstListStartedContinuation: CheckedContinuation<Void, Never>?

    init(firstResult: [DownloadTask], secondResult: [DownloadTask]) {
        self.firstResult = firstResult
        self.secondResult = secondResult
    }

    func listDownloads() async throws -> [DownloadTask] {
        listCalls += 1
        if listCalls == 1 {
            return await withCheckedContinuation { continuation in
                firstListContinuation = continuation
                firstListStartedContinuation?.resume()
                firstListStartedContinuation = nil
            }
        }

        return secondResult
    }

    func waitForFirstListStart() async {
        if firstListContinuation != nil {
            return
        }

        await withCheckedContinuation { continuation in
            firstListStartedContinuation = continuation
        }
    }

    func unblockFirstList() {
        firstListContinuation?.resume(returning: firstResult)
        firstListContinuation = nil
    }

    func cancelDownload(id: String) async {}
    func pauseDownload(id: String) async throws {}
    func resumeDownload(id: String) async throws {}
    func retryDownload(id: String) async throws {}
    func removeDownload(id: String) async throws {}
    func removeDownloads(mediaId: String) async throws {}
}

// MARK: - Downloads UX revamp: sections / counts / sort / bulk

@Suite(.serialized)
struct DownloadsSectionsAndBulkTests {
    @Test
    @MainActor
    func sectionsCountsStorageAndBulkClear() async {
        let appState = IsolatedAppState.make()
        let stub = StubDownloadManager()
        let active = DownloadTask(mediaId: "ttA", fileName: "a.mkv", status: .downloading, progress: 0.5, totalBytes: 1_000, mediaTitle: "A", mediaType: "movie")
        let done1 = DownloadTask(mediaId: "ttB", fileName: "b.mkv", status: .completed, progress: 1, totalBytes: 2_000,
            destinationPath: "/fixtures/b.mkv", mediaTitle: "B", mediaType: "movie")
        let done2 = DownloadTask(
            mediaId: "ttC",
            fileName: "c.mkv",
            status: .completed,
            progress: 1,
            bytesWritten: 3_000,
            totalBytes: nil,
            destinationPath: "/fixtures/c.mkv",
            mediaTitle: "C",
            mediaType: "movie"
        )
        let failed = DownloadTask(mediaId: "ttD", fileName: "d.mkv", status: .failed, mediaTitle: "D", mediaType: "movie")
        await stub.setDownloads([active, done1, done2, failed])

        let vm = DownloadsViewModel(appState: appState, downloadManager: stub)
        await vm.load()

        #expect(vm.activeTaskCount == 1)
        #expect(vm.completedTaskCount == 2)
        #expect(vm.failedTaskCount == 1)
        #expect(vm.totalDownloadedBytes == 5_000) // Content-Length plus bytes-written fallback.
        #expect(vm.hasActiveTasks && vm.hasCompletedTasks && vm.hasFailedTasks)

        // Only successful terminal groups belong in Downloaded; failures need attention.
        #expect(vm.activeGroups.map(\.mediaId) == ["ttA"])
        #expect(Set(vm.completedGroups.map(\.mediaId)) == ["ttB", "ttC"])
        #expect(vm.attentionGroups.map(\.mediaId) == ["ttD"])

        guard let review = vm.reviewCompletedDownloads() else {
            Issue.record("Completed downloads were not offered for review")
            return
        }
        await vm.clearCompleted(review)
        #expect(vm.completedTaskCount == 0)
        #expect(vm.tasks.contains { $0.mediaId == "ttA" }) // active kept
        #expect(vm.tasks.contains { $0.mediaId == "ttD" }) // failed not cleared
    }

    @Test
    func sortOptionMetadataIsStable() {
        #expect(DownloadSortOption.allCases.count == 4)
        #expect(DownloadSortOption.recent.label == "Recent")
        #expect(DownloadSortOption.size.label == "Size")
        #expect(Set(DownloadSortOption.allCases.map(\.systemImage)).count == 4)
    }

    @Test
    @MainActor
    func bulkOperationsOnlyPublishSuccessfulMutations() async {
        let appState = IsolatedAppState.make()
        let stub = StubDownloadManager()
        let removed = DownloadTask(id: "removed", mediaId: "tt1", fileName: "one.mkv", status: .completed)
        let retained = DownloadTask(id: "retained", mediaId: "tt2", fileName: "two.mkv", status: .completed)
        await stub.setDownloads([removed, retained])
        await stub.setRemoveFailures([retained.id])

        let vm = DownloadsViewModel(appState: appState, downloadManager: stub)
        await vm.load()
        guard let review = vm.reviewCompletedDownloads() else {
            Issue.record("Completed downloads were not offered for review")
            return
        }
        await vm.clearCompleted(review)

        #expect(vm.tasks.map(\.id) == [retained.id])
        #expect(vm.rootError != nil)

        let retried = DownloadTask(id: "retried", mediaId: "tt3", fileName: "three.mkv", status: .failed)
        let stillFailed = DownloadTask(id: "still-failed", mediaId: "tt4", fileName: "four.mkv", status: .failed)
        await stub.setDownloads([retried, stillFailed])
        await stub.setRetryFailures([stillFailed.id])
        await vm.load()
        await vm.retryAllFailed()

        #expect(vm.tasks.first(where: { $0.id == retried.id })?.status == .queued)
        #expect(vm.tasks.first(where: { $0.id == stillFailed.id })?.status == .failed)
        #expect(vm.rootError != nil)
    }
}
