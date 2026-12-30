import Foundation
import Testing
@testable import VPStudio

@Suite("Download queue updates")
struct DownloadQueueProjectionTests {
    private func task(_ id: String, status: DownloadStatus, title: String = "Series",
                      mediaID: String = "series", bytes: Int64? = 20, time: TimeInterval = 1) -> DownloadTask {
        let date = Date(timeIntervalSince1970: time)
        return DownloadTask(id: id, mediaId: mediaID, fileName: "\(id).mp4", status: status, totalBytes: bytes,
                            destinationPath: status == .completed ? "/fixtures/\(id).mp4" : nil,
                            mediaTitle: title, mediaType: "series", createdAt: date, updatedAt: date)
    }

    @Test func aMissingCompletionRecordIsNotPresentedAsDownloaded() {
        var lost = task("missing", status: .completed)
        lost.destinationPath = nil
        let available = task("available", status: .completed)
        let result = DownloadQueueProjection(groups: [group("lost", "Missing Copy", [lost]),
            group("ready", "Still Saved", [available]), group("mixed", "Two Episodes", [available, lost])])
        #expect(result.completed.map(\.id) == ["ready"])
        #expect(Set(result.attention.map(\.id)) == Set(["lost", "mixed"]))
        #expect(result.attention.first?.tasks.contains { $0.id == lost.id } == true)
    }

    private func group(_ id: String, _ title: String, _ tasks: [DownloadTask]) -> DownloadMediaGroup {
        DownloadMediaGroup(mediaId: id, mediaTitle: title, mediaType: "series", posterPath: nil, tasks: tasks)
    }

    @Test func watchUsesOnlyAvailableEpisodesWithoutHidingMixedTitlesFromManage() async throws {
        var first = task("first", status: .completed, title: "Étoile", time: 1)
        first.seasonNumber = 2
        first.episodeNumber = 1
        first.fileName = "Étoile.S02E01E04.H264.mp4"
        var second = task("second", status: .completed, title: "Étoile", time: 4)
        second.seasonNumber = 2
        second.episodeNumber = 2
        var missing = task("missing", status: .completed, title: "Étoile")
        missing.destinationPath = nil
        var invalid = task("bad", status: .completed, mediaID: "unavailable")
        invalid.destinationPath = "/fixtures/other.app"
        let active = task("transfer", status: .downloading, title: "Étoile", time: 9)
        let other = task("other", status: .completed, title: "Alpha", mediaID: "other", time: 3)
        let rows = [active, second, other, first, invalid, missing]
        let snapshot = try await DownloadQueueSnapshot.prepare(rows, .recent, [:])
        let catalog = snapshot.projection.watch
        #expect(catalog.unavailableCount == 2)
        #expect(catalog.ready.map(\.id) == ["second", "other", "first"])
        #expect(catalog.groups.map(\.id) == ["series", "other"])
        #expect(catalog.groups.first?.tasks.map(\.id) == ["first", "second"])
        #expect(snapshot.projection.active.first?.tasks.count == 4)
        #expect(snapshot.projection.attention.map(\.id) == ["unavailable"])
        #expect(catalog.matching(.init("etoile s02e04")).flatMap(\.tasks).map(\.id) == ["first"])
        #expect(catalog.matching(.init("etoile s02e03")).isEmpty)
        #expect(catalog.matching(.init("")) { $0.id == "second" }.flatMap(\.tasks).map(\.id) == ["second"])
        #expect(catalog.matching(.init("Alpha")) { $0.id == "second" }.isEmpty)

        for sort in DownloadSortOption.allCases {
            let sorted = try await snapshot.reordering(by: sort).projection
            #expect(sorted.watch.ready == catalog.ready)
            #expect(sorted.watch.unavailableCount == 2)
            for text in ["", "Alpha", "S2E4", "S2E3", "Étoile"] {
                let query = LibraryTextFilter.Query(text)
                let expected = DownloadWatchCatalog.readyGroups(in: sorted.sorted, matching: query)
                let actual = sorted.watch.matching(query)
                #expect(actual.map(\.id) == expected.map(\.id))
                #expect(actual.map(\.tasks) == expected.map(\.tasks))
            }
        }
    }

    @Test func watchReplacesMissingAndRecoveredCopiesWithTheSameID() async throws {
        var current = task("copy", status: .completed)
        let old = try await DownloadQueueSnapshot.prepare([current], .recent, [:])
        current.destinationPath = nil
        let lost = try await DownloadQueueSnapshot.prepare([current], .recent, [:])
        current.destinationPath = "/fixtures/recovered.mkv"
        let restored = try await DownloadQueueSnapshot.prepare([current], .recent, [:])
        #expect(lost.projection.watch.unavailableCount == 1)
        #expect(lost.projection.watch.ready.isEmpty && lost.projection.watch.groups.isEmpty)
        #expect(restored.projection.watch.unavailableCount == 0)
        #expect(restored.projection.watch.ready != old.projection.watch.ready)
        #expect(restored.projection.watch.groups.first?.tasks.first?.destinationPath == current.destinationPath)
    }

    @Test func projectionPreservesMixedTitleSectionsAndSortsEquallyRecentRowsStably() {
        let active = group("A", "Zoo", [task("a1", status: .queued), task("a2", status: .completed)])
        let paused = group("P", "Again", [task("p1", status: .paused), task("p2", status: .completed)])
        let attention = group("F", "Again", [task("f1", status: .failed, time: 2), task("f2", status: .paused)])
        let done = group("D", "Funny", [task("d1", status: .completed)])
        let sample = [active, paused, attention, done]
        for sort in DownloadSortOption.allCases {
            let view = DownloadQueueProjection(groups: sample, sort: sort)
            #expect(view.recent.map(\.id) == ["F", "A", "D", "P"])
            #expect(view.active.map(\.id) == ["A"])
            #expect(view.attention.map(\.id) == ["F"])
            #expect(view.paused.map(\.id) == ["P"])
            #expect(view.completed.map(\.id) == ["D"])
            #expect(view.active.first?.tasks.map(\.id) == ["a1", "a2"])
        }
        #expect(DownloadQueueProjection(groups: sample, sort: .name).sorted.map(\.id) == ["F", "P", "D", "A"])
        #expect(DownloadQueueProjection(groups: sample, sort: .status).sorted.map(\.id) == ["A", "F", "D", "P"])
    }

    @Test func sizeSortDoesNotOverflowOrTreatNegativeSizesAsReal() {
        let huge = group("huge", "Large", [task("a", status: .queued, bytes: Int64.max),
                                         task("b", status: .queued, bytes: Int64.max)])
        var invalid = task("d", status: .queued)
        invalid.totalBytes = -100
        let real = group("normal", "Normal", [task("c", status: .queued, bytes: 42),
                                             invalid])
        let unknown = group("unknown", "Unknown", [task("e", status: .queued, bytes: nil)])
        let result = DownloadQueueProjection(groups: [unknown, real, huge], sort: .size)
        #expect(result.sorted.map(\.id) == ["huge", "normal", "unknown"])
    }

    @Test func activeControlsDoNotReorderWhenTransfersAlternateProgress() {
        var earlier = task("a", status: .downloading, time: 1)
        var later = task("b", status: .downloading, time: 2)
        for sort in [DownloadSortOption.recent, .status] {
            earlier.updatedAt = Date(timeIntervalSince1970: 20)
            var showing = DownloadQueueProjection(groups: [group("A", "First", [earlier]), group("B", "Second", [later])], sort: sort)
            #expect(showing.recent.map(\.id) == ["A", "B"])
            #expect(showing.active.map(\.id) == ["B", "A"])
            later.updatedAt = Date(timeIntervalSince1970: 30)
            showing = DownloadQueueProjection(groups: [group("A", "First", [earlier]), group("B", "Second", [later])], sort: sort)
            #expect(showing.recent.map(\.id) == ["B", "A"])
            #expect(showing.active.map(\.id) == ["B", "A"])
            later.updatedAt = later.createdAt
        }
    }

    @Test @MainActor
    func rapidProgressLetsTheCurrentSnapshotPublishAndSchedulesOnlyOneTrailingRead() async throws {
        let queue = DownloadRefreshCoordinator()
        let manager = HeldDownloadQueue()
        let model = DownloadsViewModel(appState: AppState(testHooks: .init()), downloadManager: manager)
        defer { queue.cancel(); Task { await manager.releaseAll() } }
        let operation = { @MainActor in await model.load() }
        let first = queue.request(operation)
        try await manager.waitForRead(1)
        for _ in 0..<200 { queue.request(operation) }
        #expect(await manager.readCount == 1)

        let progress = task("video", status: .downloading)
        await manager.deliver([progress], at: 1)
        try await manager.waitForRead(2)
        #expect(model.activeGroups.first?.tasks.first?.id == "video")
        #expect(model.completedGroups.isEmpty)
        #expect(model.watchCatalog.ready.isEmpty)

        let ready = task("video", status: .completed)
        await manager.deliver([ready], at: 2)
        await first.value
        #expect(await manager.readCount == 2)
        #expect(model.activeGroups.isEmpty)
        #expect(model.completedGroups.first?.tasks.map(\.id) == ["video"])
        #expect(model.watchCatalog.ready.map(\.id) == ["video"])
        #expect(!model.isLoading)
    }

    @Test @MainActor
    func closingAndReopeningDoesNotLetTheOldRefreshOverwriteOrCancelTheNewOne() async throws {
        let queue = DownloadRefreshCoordinator()
        let manager = HeldDownloadQueue()
        let model = DownloadsViewModel(appState: AppState(testHooks: .init()), downloadManager: manager)
        defer { queue.cancel(); Task { await manager.releaseAll() } }
        let operation = { @MainActor in await model.load() }
        let old = queue.request(operation)
        try await manager.waitForRead(1)
        queue.request(operation)
        queue.cancel()

        let replacement = queue.request(operation)
        try await manager.waitForRead(2)
        await manager.deliver([task("old", status: .completed)], at: 1)
        await old.value
        #expect(model.groups.isEmpty)
        queue.request(operation)
        #expect(await manager.readCount == 2)
        await manager.deliver([task("new", status: .downloading)], at: 2)
        try await manager.waitForRead(3)
        #expect(model.activeGroups.first?.tasks.first?.id == "new")
        await manager.deliver([task("new", status: .completed)], at: 3)
        await replacement.value
        #expect(await manager.readCount == 3)
        #expect(model.completedGroups.first?.tasks.first?.id == "new")
    }

    @Test @MainActor
    func pendingSnapshotCannotPutASuccessfullyRemovedVideoBack() async throws {
        let queue = DownloadRefreshCoordinator()
        let manager = HeldDownloadQueue()
        let model = DownloadsViewModel(appState: AppState(testHooks: .init()), downloadManager: manager)
        defer { queue.cancel(); Task { await manager.releaseAll() } }
        let operation = { @MainActor in await model.load() }
        let video = task("video", status: .completed)
        let first = queue.request(operation)
        try await manager.waitForRead(1)
        await manager.deliver([video], at: 1)
        await first.value
        #expect(model.completedTaskCount == 1)

        let old = queue.request(operation)
        try await manager.waitForRead(2)
        await model.remove(video)
        #expect(model.tasks.isEmpty)
        await manager.deliver([video], at: 2)
        await old.value
        #expect(model.completedGroups.isEmpty)
        #expect(model.watchCatalog.ready.isEmpty && model.watchCatalog.groups.isEmpty)
        #expect(!model.isLoading)
    }

    @Test(arguments: [DownloadSortOption.recent, .name]) @MainActor
    func largeDownloadRefreshReportsMainActorWait(sort: DownloadSortOption) async throws {
        let manager = HeldDownloadQueue()
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let app = AppState(database: database, secretStore: TestSecretStore())
        let model = DownloadsViewModel(appState: app, downloadManager: manager)
        model.sortOption = sort
        defer { Task { await manager.releaseAll() } }
        let records = (0..<240).flatMap { group in
            (0..<32).reversed().map { episode -> DownloadTask in
                var row = task("\(group)-\(episode)", status: episode == 0 ? .downloading : .completed,
                               title: "Library \(239 - group)", mediaID: "series-\(group)", bytes: 10_000,
                               time: Double(group * 32 + episode))
                row.episodeId = "s01e\(episode + 1)"
                return row
            }
        }
        struct Measurement {
            var longestGap = Duration.zero
            var ticks = 0
        }
        func milliseconds(_ time: Duration) -> Double {
            let components = time.components
            return Double(components.seconds) * 1_000 + Double(components.attoseconds) / 1e15
        }

        let clock = ContinuousClock()
        var waits: [Double] = [], elapsed: [Double] = []
        for attempt in 1...8 {
            let refresh = Task { await model.load() }
            try await manager.waitForRead(attempt)
            let probe = Task { @MainActor () -> Measurement in
                var measurement = Measurement()
                while !Task.isCancelled {
                    let scheduledAt = clock.now
                    try? await Task.sleep(for: .milliseconds(1))
                    let wait = scheduledAt.duration(to: clock.now)
                    measurement.longestGap = max(measurement.longestGap, wait)
                    measurement.ticks += 1
                }
                return measurement
            }
            await Task.yield()
            let started = clock.now
            await manager.deliver(records, at: attempt)
            await refresh.value
            elapsed.append(milliseconds(started.duration(to: clock.now)))
            probe.cancel()
            let measurement = await probe.value
            #expect(measurement.ticks > 0 && measurement.longestGap > .zero)
            waits.append(milliseconds(measurement.longestGap))
            #expect(model.activeGroups.count == 240 && model.tasks.count == 7_680)
            #expect(model.sortedGroups.allSatisfy { $0.tasks.first?.episodeId == "s01e1" })
        }
        print("QA_DOWNLOAD_QUEUE sort=\(sort.rawValue) records=\(records.count) maxWaitMS=\(waits) deliveryMS=\(elapsed)")
    }

    enum DuringPreparation: String, CaseIterable { case resort, remove, cancel }

    @Test(arguments: DuringPreparation.allCases) @MainActor
    func heldProjectionRespectsTheLatestQueueAction(action: DuringPreparation) async throws {
        let manager = HeldDownloadQueue()
        let preparation = HeldDownloadPreparation()
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let app = AppState(database: database, secretStore: TestSecretStore())
        let model = DownloadsViewModel(appState: app, downloadManager: manager, prepareQueue: {
            await preparation.prepare($0, sort: $1, rates: $2)
        })
        defer { Task { await preparation.release(); await manager.releaseAll() } }

        var first = task("first", status: .downloading, title: "Left", mediaID: "older", bytes: 1_000, time: 1)
        first.bytesWritten = 100
        let second = task("second", status: .completed, title: "Right", mediaID: "newer", bytes: 20, time: 2)
        let initial = Task { await model.load() }
        try await manager.waitForRead(1)
        await manager.deliver([first, second], at: 1)
        await initial.value
        #expect(model.sortedGroups.map(\.id) == ["newer", "older"])
        #expect(model.estimatedTimeRemaining(for: first) == nil)

        var advanced = first
        advanced.bytesWritten = 300
        advanced.updatedAt = Date(timeIntervalSince1970: 3)
        await preparation.holdNext()
        let pending = Task { await model.load() }
        try await manager.waitForRead(2)
        await manager.deliver([advanced, second], at: 2)
        try await preparation.waitForHold()
        #expect(model.isLoading && model.tasks.first?.bytesWritten == 100)
        switch action {
        case .resort: model.sortOption = .size
        case .remove: await model.remove(first)
        case .cancel: pending.cancel()
        }
        // Return the older copy even if its caller was cancelled.
        await preparation.release()
        await pending.value
        #expect(!model.isLoading && model.rootError == nil)
        switch action {
        case .resort:
            #expect(model.sortOption == .size && model.sortedGroups.map(\.id) == ["older", "newer"])
            #expect(model.tasks.first?.progress == 0.3)
            #expect(model.estimatedTimeRemaining(for: advanced) == 7)
        case .remove:
            #expect(model.tasks.map(\.id) == [second.id])
            #expect(model.sortedGroups.map(\.id) == ["newer"] && model.activeGroups.isEmpty)
        case .cancel:
            #expect(model.tasks.first?.progress == 0.1)
            #expect(model.sortedGroups.map(\.id) == ["newer", "older"])
            #expect(model.estimatedTimeRemaining(for: first) == nil)
        }
    }
}

private actor HeldDownloadPreparation {
    private var holdsNext = false
    private var pending: CheckedContinuation<Void, Never>?

    func holdNext() { holdsNext = true }

    func prepare(_ tasks: [DownloadTask], sort: DownloadSortOption, rates: DownloadQueueSnapshot.Rates) async -> DownloadQueueSnapshot {
        if holdsNext {
            holdsNext = false
            await withCheckedContinuation { pending = $0 }
        }
        return .init(tasks: tasks, sort: sort, previousRates: rates)
    }

    func waitForHold() async throws {
        for _ in 0..<500 {
            if pending != nil { return }
            try await Task.sleep(for: .milliseconds(4))
        }
        try #require(pending != nil)
    }

    func release() {
        pending?.resume()
        pending = nil
    }
}

private actor HeldDownloadQueue: DownloadManaging {
    private(set) var readCount = 0
    private var reads: [Int: CheckedContinuation<[DownloadTask], Never>] = [:]
    private var closed = false

    func listDownloads() async throws -> [DownloadTask] {
        guard !closed else { return [] }
        readCount += 1
        let index = readCount
        return await withCheckedContinuation { reads[index] = $0 }
    }

    func waitForRead(_ index: Int) async throws {
        for _ in 0..<500 {
            if reads[index] != nil { return }
            try await Task.sleep(for: .milliseconds(4))
        }
        try #require(reads[index] != nil)
    }

    func deliver(_ tasks: [DownloadTask], at index: Int) {
        reads.removeValue(forKey: index)?.resume(returning: tasks)
    }

    func releaseAll() {
        closed = true
        for read in reads.values { read.resume(returning: []) }
        reads.removeAll()
    }

    func cancelDownload(id: String) async {}
    func pauseDownload(id: String) async throws {}
    func resumeDownload(id: String) async throws {}
    func retryDownload(id: String) async throws {}
    func removeDownload(id: String) async throws {}
    func removeDownloads(mediaId: String) async throws {}
}
