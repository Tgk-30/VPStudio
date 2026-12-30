import Foundation
#if os(macOS)
import AppKit
#endif
import Observation

protocol DownloadManaging: Sendable {
    func listDownloads() async throws -> [DownloadTask]
    func playableDownload(id: String) async throws -> DownloadTask?
    func cancelDownload(id: String) async
    func pauseDownload(id: String) async throws
    func resumeDownload(id: String) async throws
    func retryDownload(id: String) async throws
    func removeDownload(id: String) async throws
    func removeReviewedCompletedDownload(_ item: CompletedDownloadsReview.Item) async throws -> Bool
    func removeDownloads(mediaId: String) async throws
}

extension DownloadManaging {
    func removeReviewedCompletedDownload(_ item: CompletedDownloadsReview.Item) async throws -> Bool { false }

    func playableDownload(id: String) async throws -> DownloadTask? {
        guard let task = try await listDownloads().first(where: { $0.id == id && $0.status == .completed }),
              let url = task.destinationURL,
              DownloadPlaybackPolicy.isAvailable(url, expectedBytes: task.expectedPlaybackBytes) else { return nil }
        return task
    }
}

extension DownloadManager: DownloadManaging {}

struct CompletedDownloadsReview: Identifiable, Sendable {
    struct Item: Identifiable, Sendable {
        let id: String
        let title: String
        let detail: String
        let fileName: String
        let bytes: Int64?
        let hasFile: Bool
        private let mediaID: String
        private let episodeID: String?
        private let destinationPath: String?
        private let createdAt: Date
        private let completedRevision: Date

        init?(_ task: DownloadTask) {
            guard task.status == .completed else { return nil }
            id = task.id
            title = task.mediaTitle.isEmpty ? task.displayTitle : task.mediaTitle
            detail = task.displayTitle == title ? "" : task.displayTitle
            fileName = task.fileName
            bytes = task.expectedPlaybackBytes
            hasFile = task.destinationPath != nil
            mediaID = task.mediaId
            episodeID = task.episodeId
            destinationPath = task.destinationPath
            createdAt = task.createdAt
            completedRevision = task.updatedAt
        }

        func matches(_ task: DownloadTask) -> Bool {
            task.status == .completed && task.id == id && task.mediaId == mediaID && task.episodeId == episodeID
                && task.fileName == fileName && task.destinationPath == destinationPath && task.expectedPlaybackBytes == bytes
                && task.createdAt == createdAt && task.updatedAt == completedRevision
        }
    }

    let id = UUID()
    let items: [Item]

    init?(tasks: [DownloadTask]) {
        items = tasks.compactMap(Item.init)
        guard !items.isEmpty else { return nil }
    }

    var deleteTitle: String { items.count == 1 ? "Delete 1 Download" : "Delete \(items.count) Downloads" }
}

enum DownloadProgressPolicy {
    static func clampedUnitProgress(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(max(value, 0), 1)
    }

    static func normalizedProgress(
        progress: Double,
        bytesWritten: Int64,
        totalBytes: Int64?,
        status: DownloadStatus
    ) -> Double {
        if let totalBytes, totalBytes > 0 {
            return clampedUnitProgress(Double(bytesWritten) / Double(totalBytes))
        }

        if status == .completed {
            return 1
        }

        return clampedUnitProgress(progress)
    }

    static func latestUpdatedAt(in tasks: [DownloadTask]) -> Date {
        tasks.map(\.updatedAt).max() ?? .distantPast
    }
}

struct DownloadTransferRateEstimator: Sendable {
    private struct Sample: Sendable {
        let date: Date
        let bytes: Int64
    }
    private var baseline: Sample?
    private var last: Sample?
    private(set) var bytesPerSecond: Double?

    mutating func observe(_ task: DownloadTask) {
        guard task.status == .downloading, task.bytesWritten >= 0,
              task.updatedAt.timeIntervalSinceReferenceDate.isFinite else {
            self = Self()
            return
        }
        let sample = Sample(date: task.updatedAt, bytes: task.bytesWritten)
        guard let baseline, let last else {
            self.baseline = sample
            self.last = sample
            return
        }
        let gap = sample.date.timeIntervalSince(last.date)
        if sample.bytes < last.bytes || gap < 0 || gap > 15 {
            self.baseline = sample
            self.last = sample
            bytesPerSecond = nil
            return
        }
        guard gap > 0 else { return }
        self.last = sample
        let elapsed = sample.date.timeIntervalSince(baseline.date)
        guard elapsed >= 2, sample.bytes > baseline.bytes else { return }
        let rate = Double(sample.bytes - baseline.bytes) / elapsed
        bytesPerSecond = rate.isFinite && rate > 0 ? rate : nil
        if elapsed >= 10 { self.baseline = sample }
    }

    func remainingSeconds(for task: DownloadTask) -> TimeInterval? {
        guard task.status == .downloading,
              let total = task.totalBytes, total > task.bytesWritten,
              task.bytesWritten >= 0, let bytesPerSecond, bytesPerSecond > 0 else { return nil }
        let seconds = Double(total - task.bytesWritten) / bytesPerSecond
        return seconds.isFinite && seconds > 0 && seconds < 86_400 ? seconds : nil
    }
}

struct DownloadMediaGroup: Identifiable, Sendable {
    var id: String { mediaId }
    let mediaId: String
    let mediaTitle: String
    let mediaType: String
    let posterPath: String?
    var tasks: [DownloadTask]

    var posterURL: URL? {
        MediaArtworkURLPolicy.url(for: posterPath, legacyTMDBSizePath: "w342")
    }

    var completedCount: Int {
        tasks.filter { $0.status == .completed }.count
    }

    var totalCount: Int { tasks.count }

    var overallProgress: Double {
        guard !tasks.isEmpty else { return 0 }
        let normalizedSum = tasks.reduce(0.0) { partial, task in
            partial + DownloadProgressPolicy.normalizedProgress(
                progress: task.progress,
                bytesWritten: task.bytesWritten,
                totalBytes: task.totalBytes,
                status: task.status
            )
        }
        return DownloadProgressPolicy.clampedUnitProgress(normalizedSum / Double(tasks.count))
    }

    var hasActiveDownloads: Bool {
        tasks.contains { !$0.status.isTerminal }
    }

    var isFullyDownloaded: Bool {
        !tasks.isEmpty && tasks.allSatisfy { $0.status == .completed }
    }

    var needsAttention: Bool {
        !hasActiveDownloads && !isFullyDownloaded && !isPaused
    }

    var isPaused: Bool {
        tasks.contains { $0.status == .paused }
            && tasks.allSatisfy { $0.status == .paused || $0.status == .completed }
    }
}

/// Presentation only. A selection still goes through the manager's live file check.
struct DownloadWatchCatalog: Sendable {
    let ready: [DownloadTask]
    let unavailableCount: Int
    let groups: [DownloadMediaGroup]

    func matching(_ query: LibraryTextFilter.Query) -> [DownloadMediaGroup] {
        query.isEmpty ? groups : matching(query, including: { _ in true })
    }

    func matching(_ query: LibraryTextFilter.Query, including includes: (DownloadTask) -> Bool) -> [DownloadMediaGroup] {
        Self.filteredGroups(in: groups, matching: query, including: includes)
    }

    static func isReady(_ task: DownloadTask) -> Bool {
        task.status == .completed && task.destinationURL.map(DownloadedMediaTypePolicy.allows(fileURL:)) == true
    }

    static func isUnavailable(_ task: DownloadTask) -> Bool {
        task.status == .completed && !isReady(task)
    }

    static func isSameCopy(_ lhs: DownloadTask, _ rhs: DownloadTask) -> Bool {
        lhs.id == rhs.id && lhs.mediaId == rhs.mediaId && lhs.mediaType == rhs.mediaType
            && lhs.episodeId == rhs.episodeId && lhs.seasonNumber == rhs.seasonNumber
            && lhs.episodeNumber == rhs.episodeNumber && lhs.fileName == rhs.fileName
            && lhs.destinationURL == rhs.destinationURL && lhs.expectedPlaybackBytes == rhs.expectedPlaybackBytes
    }

    static func fileCountLabel(_ count: Int) -> String {
        count == 1 ? "1 saved file" : "\(count) saved files"
    }

    static func combinedLabel(for task: DownloadTask) -> String? {
        guard task.mediaType == MediaType.series.rawValue else { return nil }
        // If the row has a coordinate, the filename cannot override it.
        if let season = task.seasonNumber, let episode = task.episodeNumber,
           EpisodeTokenMatcher.combinedEpisodePlacement(in: task.fileName,
                for: .init(season: season, episode: episode)) == nil { return nil }
        return EpisodeTokenMatcher.combinedEpisodeLabel(inFileName: task.fileName)
    }

    static func searchedCombinedEpisode(in task: DownloadTask, matching query: LibraryTextFilter.Query) -> EpisodePlaybackCoordinate? {
        let terms = query.terms.filter { if case .episode = $0 { true } else { false } }
        guard let term = terms.first, terms.allSatisfy({ $0 == term }), case let .episode(season, number) = term,
              let coordinate = EpisodePlaybackCoordinate(season: season, episode: number),
              includesCombinedEpisode(coordinate, in: task) else { return nil }
        return coordinate
    }

    static func includesCombinedEpisode(_ coordinate: EpisodePlaybackCoordinate, in task: DownloadTask) -> Bool {
        guard task.mediaType == MediaType.series.rawValue,
              task.seasonNumber.map({ $0 == coordinate.season }) ?? true,
              EpisodeTokenMatcher.combinedEpisodePlacement(in: task.fileName,
                for: .init(season: coordinate.season, episode: coordinate.episode)) != nil else { return false }
        if let original = task.episodeNumber {
            return EpisodeTokenMatcher.combinedEpisodePlacement(in: task.fileName,
                for: .init(season: coordinate.season, episode: original)) != nil
        }
        return true
    }

    static func readyGroups(in groups: [DownloadMediaGroup], matching query: LibraryTextFilter.Query,
                            including includes: (DownloadTask) -> Bool = { _ in true }) -> [DownloadMediaGroup] {
        filteredGroups(in: groups, matching: query) { isReady($0) && includes($0) }
    }

    private static func filteredGroups(in groups: [DownloadMediaGroup], matching query: LibraryTextFilter.Query,
                                       including includes: (DownloadTask) -> Bool) -> [DownloadMediaGroup] {
        groups.compactMap { group in
            let ready = group.tasks.filter { task in
                guard includes(task) else { return false }
                if query.isEmpty { return true }
                let preview = MediaPreview(id: task.mediaId, type: MediaType(rawValue: task.mediaType) ?? .movie,
                    title: group.mediaTitle, seasonNumber: task.seasonNumber, episodeNumber: task.episodeNumber)
                return query.matches(preview, additionalTitles: [task.episodeTitle ?? ""], downloadName: task.fileName) { season, episode in
                    guard let coordinate = EpisodePlaybackCoordinate(season: season, episode: episode) else { return false }
                    return includesCombinedEpisode(coordinate, in: task)
                }
            }
            guard !ready.isEmpty else { return nil }
            var result = group
            result.tasks = ready
            return result
        }
    }
}

struct DownloadWatchResume: Equatable, Sendable {
    let task: DownloadTask
    let title: String
    let episode: Episode?
    let time: TimeInterval
    let duration: TimeInterval
    let savedFrame: SavedFrameArtworkReference?
    let checkpoint: WatchHistory

    var episodeTitle: String? { episode?.displayTitle }
    var isCombinedEpisode: Bool { episode.map { $0.id != task.episodeId } ?? false }
    var displayTime: TimeInterval { checkpoint.viewedSeconds(at: time) }
    var offeredStart: PlayerSessionRequest.DownloadedStart {
        .offerResume(time: time, duration: duration, episodeInterval: checkpoint.episodeInterval)
    }
    var progress: Double? {
        if checkpoint.episodeInterval != nil { return checkpoint.viewingFraction(at: time) }
        return duration > 0 ? min(time / duration, 1) : nil
    }

    func matches(_ current: Self) -> Bool {
        DownloadWatchCatalog.isSameCopy(task, current.task) && checkpoint == current.checkpoint
            && episode?.id == current.episode?.id && episode?.seasonNumber == current.episode?.seasonNumber
            && episode?.episodeNumber == current.episode?.episodeNumber
    }
}

struct DownloadWatchPlaybackSnapshot: Sendable {
    var suggestion: DownloadWatchSuggestion?
    var resumesByID: [String: DownloadWatchResume] = [:]
    var nextBySeries: [String: DownloadWatchPlayNext] = [:]

    mutating func invalidateNext(_ item: DownloadWatchPlayNext) {
        if suggestion == .playNext(item) { suggestion = nil }
        if nextBySeries[item.task.mediaId] == item { nextBySeries[item.task.mediaId] = nil }
    }
}

enum DownloadWatchFileAction: Sendable {
    case play
    case openEpisode(EpisodePlaybackCoordinate)
    case startOver
    case startOverEpisode(DownloadWatchResume)
    case resume(DownloadWatchResume)
}

enum DownloadWatchPlaybackError: LocalizedError {
    case copyChanged
    case episodeChapterUnavailable
    case checkpointChanged
    case checkpointUnavailable
    case playerBusy
    case route(EmbeddedPlaybackAdmission)

    var errorDescription: String? {
        switch self {
        case .copyChanged: "This saved file changed or is no longer available."
        case .episodeChapterUnavailable: "This file doesn’t have a verified chapter for that episode. Clear the episode search to open the whole file."
        case .checkpointChanged: "The saved position for this copy changed. Choose an updated action."
        case .checkpointUnavailable: "Couldn’t check your saved position. Try again before playing."
        case .playerBusy: "Close the current video before starting another."
        case .route(let admission): admission.message
        }
    }
}

struct DownloadWatchPlayNext: Equatable, Sendable {
    let task: DownloadTask
    let title: String
    let episode: Episode
    let completion: WatchHistory
    var combinedInterval: Range<TimeInterval>? = nil

    var availabilityMessage: String {
        combinedInterval == nil ? "Next episode is saved to this device" : "Next episode is in the same download"
    }

    func isInReadyGroup(_ tasks: [DownloadTask]) -> Bool {
        tasks.contains { DownloadWatchCatalog.isReady($0) && DownloadWatchCatalog.isSameCopy(task, $0) }
    }

    func matchesEpisode(_ other: Episode) -> Bool {
        episode.id == other.id && episode.mediaId == other.mediaId
            && episode.seasonNumber == other.seasonNumber && episode.episodeNumber == other.episodeNumber
    }
}

enum DownloadWatchSuggestion: Equatable, Sendable {
    case resume(DownloadWatchResume)
    case playNext(DownloadWatchPlayNext)

    var task: DownloadTask {
        switch self {
        case .resume(let item): item.task
        case .playNext(let item): item.task
        }
    }

    var artwork: DownloadWatchArtwork {
        switch self {
        case .resume(let item):
            .init(episode: item.episode, frame: item.savedFrame, poster: item.task.posterURL)
        case .playNext(let item):
            // The last frame belongs to the completed episode, not its sequel.
            .init(episode: item.episode, frame: nil, poster: item.task.posterURL)
        }
    }
}

struct DownloadWatchArtwork: Equatable, Sendable {
    let episode: Episode?
    let frame: SavedFrameArtworkReference?
    let poster: URL?

    var still: URL? { episode?.stillURL }

    static func savedFrame(for history: WatchHistory) -> SavedFrameArtworkReference? {
        guard let frame = SavedFrameArtworkReference(history: history),
              (frame.path as NSString).lastPathComponent == FrameCaptureService.fileName(
                mediaId: history.mediaId, episodeId: history.episodeId
              ) else { return nil }
        return frame
    }
}

enum DownloadSortOption: String, CaseIterable, Identifiable, Sendable {
    case recent, size, name, status
    var id: String { rawValue }
    var label: String {
        switch self {
        case .recent: return "Recent"
        case .size:   return "Size"
        case .name:   return "Name"
        case .status: return "Status"
        }
    }
    var systemImage: String {
        switch self {
        case .recent: return "clock"
        case .size:   return "externaldrive"
        case .name:   return "textformat"
        case .status: return "circle.lefthalf.filled"
        }
    }
}

@MainActor
final class DownloadRefreshCoordinator {
    private var task: Task<Void, Never>?
    private var generation = 0
    private var needsRefresh = false

    @discardableResult
    func request(_ refresh: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        needsRefresh = true
        if let task { return task }
        let owner = generation
        let task = Task {
            defer {
                if generation == owner { self.task = nil }
            }
            // Keep one read in flight. Updates during it need one trailing
            // read, not a cancellation that can starve the visible queue.
            while !Task.isCancelled, generation == owner, needsRefresh {
                needsRefresh = false
                await refresh()
            }
        }
        self.task = task
        return task
    }

    func cancel() {
        generation &+= 1
        needsRefresh = false
        task?.cancel()
        task = nil
    }
}

struct DownloadQueueProjection: Sendable {
    private struct GroupKey: Sendable {
        let group: DownloadMediaGroup
        let watchGroup: DownloadMediaGroup?
        let unavailableCount: Int
        let updatedAt: Date
        let latestActiveAddedAt: Date?
        let bytes: Int64
        let allCompleted: Bool
        let isPaused: Bool
        var hasActive: Bool { latestActiveAddedAt != nil }
        var visibleDate: Date { latestActiveAddedAt ?? updatedAt }

        init(_ group: DownloadMediaGroup) {
            self.group = group
            var total: Int64 = 0
            var newest = group.tasks.first?.updatedAt ?? .distantPast
            var available: [DownloadTask] = []
            var missing = 0
            var pauseOnly = true
            var paused = false
            var recentActive: Date?
            for task in group.tasks {
                newest = max(newest, task.updatedAt)
                let size = max(0, task.totalBytes ?? task.expectedBytes ?? 0)
                total = total > Int64.max - size ? Int64.max : total + size
                if !task.status.isTerminal {
                    recentActive = max(recentActive ?? task.createdAt, task.createdAt)
                }
                // The manager removes an unavailable path from this read-only
                // snapshot without losing the original completion record.
                let ready = DownloadWatchCatalog.isReady(task)
                if ready { available.append(task) }
                else if task.status == .completed { missing += 1 }
                pauseOnly = pauseOnly && (task.status == .paused || ready)
                paused = paused || task.status == .paused
            }
            updatedAt = newest
            latestActiveAddedAt = recentActive
            bytes = total
            unavailableCount = missing
            allCompleted = !available.isEmpty && available.count == group.tasks.count
            if available.isEmpty {
                watchGroup = nil
            } else if allCompleted {
                watchGroup = group
            } else {
                var subset = group
                subset.tasks = available
                watchGroup = subset
            }
            isPaused = pauseOnly && paused
        }
    }

    private let recentKeys: [GroupKey]
    let watch: DownloadWatchCatalog
    let recent: [DownloadMediaGroup]
    let sorted: [DownloadMediaGroup]
    let active: [DownloadMediaGroup]
    let paused: [DownloadMediaGroup]
    let attention: [DownloadMediaGroup]
    let completed: [DownloadMediaGroup]

    init(groups: [DownloadMediaGroup] = [], sort: DownloadSortOption = .recent) {
        let byRecent = groups.map(GroupKey.init).sorted { lhs, rhs in
            if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
            return lhs.group.id < rhs.group.id
        }
        // Match the manager's newest-first order independently of the visible
        // sort. A progress tick in a mixed group isn't a new saved copy.
        let ready = byRecent.compactMap(\.watchGroup).flatMap(\.tasks).sorted {
            if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
            return $0.id < $1.id
        }
        self.init(byRecent: byRecent, ready: ready, sort: sort)
    }

    func reordering(by sort: DownloadSortOption) -> Self {
        Self(byRecent: recentKeys, ready: watch.ready, sort: sort)
    }

    private init(byRecent: [GroupKey], ready: [DownloadTask], sort: DownloadSortOption) {
        recentKeys = byRecent
        recent = byRecent.map(\.group)
        let ordered = byRecent.sorted { lhs, rhs in
            switch sort {
            case .recent: break
            case .size:
                if lhs.bytes != rhs.bytes { return lhs.bytes > rhs.bytes }
            case .name:
                let result = lhs.group.mediaTitle.localizedCaseInsensitiveCompare(rhs.group.mediaTitle)
                if result != .orderedSame { return result == .orderedAscending }
            case .status:
                if lhs.hasActive != rhs.hasActive { return lhs.hasActive }
            }
            // Progress writes advance updatedAt. Don't move an active
            // Pause or Cancel target just to show a new tick.
            if lhs.visibleDate != rhs.visibleDate { return lhs.visibleDate > rhs.visibleDate }
            return lhs.group.id < rhs.group.id
        }
        var active: [DownloadMediaGroup] = [], paused: [DownloadMediaGroup] = []
        var attention: [DownloadMediaGroup] = [], completed: [DownloadMediaGroup] = []
        for key in ordered {
            if key.hasActive { active.append(key.group) }
            else if key.allCompleted { completed.append(key.group) }
            else if key.isPaused { paused.append(key.group) }
            else { attention.append(key.group) }
        }
        sorted = ordered.map(\.group)
        watch = DownloadWatchCatalog(ready: ready, unavailableCount: byRecent.reduce(0) { $0 + $1.unavailableCount },
                                     groups: ordered.compactMap(\.watchGroup))
        self.active = active
        self.paused = paused
        self.attention = attention
        self.completed = completed
    }
}

/// Immutable presentation work for a full queue read. SwiftUI publishes
/// the finished snapshot once; it doesn't group and sort on a progress tick.
struct DownloadQueueSnapshot: Sendable {
    typealias Rates = [String: DownloadTransferRateEstimator]
    let tasks: [DownloadTask]
    let sort: DownloadSortOption
    let rates: Rates
    let projection: DownloadQueueProjection

    init(tasks: [DownloadTask], sort: DownloadSortOption, previousRates: Rates) {
        let normalized = tasks.map { task in
            var row = task
            row.progress = DownloadProgressPolicy.normalizedProgress(progress: task.progress,
                bytesWritten: task.bytesWritten, totalBytes: task.totalBytes, status: task.status)
            return row
        }
        var rates: Rates = [:]
        for task in normalized where task.status == .downloading {
            var rate = previousRates[task.id] ?? DownloadTransferRateEstimator()
            rate.observe(task)
            rates[task.id] = rate
        }
        self.init(tasks: normalized, sort: sort, rates: rates,
                  projection: .init(groups: Self.groups(from: normalized), sort: sort))
    }

    private init(tasks: [DownloadTask], sort: DownloadSortOption, rates: Rates, projection: DownloadQueueProjection) {
        self.tasks = tasks
        self.sort = sort
        self.rates = rates
        self.projection = projection
    }

    @concurrent
    static func prepare(_ tasks: [DownloadTask], _ sort: DownloadSortOption, _ rates: Rates) async throws -> Self {
        try Task.checkCancellation()
        let snapshot = Self(tasks: tasks, sort: sort, previousRates: rates)
        try Task.checkCancellation()
        return snapshot
    }

    @concurrent
    func reordering(by sort: DownloadSortOption) async throws -> Self {
        try Task.checkCancellation()
        let ordered = projection.reordering(by: sort)
        try Task.checkCancellation()
        return Self(tasks: tasks, sort: sort, rates: rates, projection: ordered)
    }

    private static func groups(from tasks: [DownloadTask]) -> [DownloadMediaGroup] {
        Dictionary(grouping: tasks, by: \.mediaId).compactMap { mediaID, members in
            guard let first = members.first else { return nil }
            let ordered = members.map { ($0, $0.episodeSortCoordinates) }.sorted { lhs, rhs in
                let lhsCoordinates = lhs.1
                let rhsCoordinates = rhs.1
                if lhsCoordinates.season != rhsCoordinates.season {
                    return lhsCoordinates.season < rhsCoordinates.season
                }
                if lhsCoordinates.episode != rhsCoordinates.episode {
                    return lhsCoordinates.episode < rhsCoordinates.episode
                }
                if lhs.0.createdAt != rhs.0.createdAt { return lhs.0.createdAt < rhs.0.createdAt }
                return lhs.0.id < rhs.0.id
            }
            return DownloadMediaGroup(mediaId: mediaID, mediaTitle: first.mediaTitle, mediaType: first.mediaType,
                posterPath: first.posterPath, tasks: ordered.map(\.0))
        }
    }
}

@Observable
@MainActor
final class DownloadsViewModel {
    typealias QueuePreparation = @Sendable ([DownloadTask], DownloadSortOption, DownloadQueueSnapshot.Rates) async throws -> DownloadQueueSnapshot
    var groups: [DownloadMediaGroup] {
        get { projection.recent }
        set { projection = DownloadQueueProjection(groups: newValue, sort: sortOption) }
    }
    var tasks: [DownloadTask] = []
    var isLoading = false
    var rootError: AppError?
    private(set) var pendingTaskIDs: Set<String> = []
    private(set) var isClearingCompleted = false
    private var projection = DownloadQueueProjection()

    var errorMessage: String? {
        rootError?.errorDescription
    }

    private let appState: AppState
    private let downloadManager: any DownloadManaging
    private let prepareQueue: QueuePreparation
    private var loadGeneration = 0
    private var transferRates: DownloadQueueSnapshot.Rates = [:]

    init(appState: AppState, downloadManager: (any DownloadManaging)? = nil,
         prepareQueue: @escaping QueuePreparation = DownloadQueueSnapshot.prepare) {
        self.appState = appState
        self.downloadManager = downloadManager ?? appState.downloadManager
        self.prepareQueue = prepareQueue
    }

    func load() async {
        // The browser coalesces passive refreshes, but direct action reads
        // can still overlap. Only the newest snapshot may publish.
        loadGeneration &+= 1
        let generation = loadGeneration
        isLoading = true
        defer {
            if loadGeneration == generation {
                isLoading = false
            }
        }

        do {
            let latestTasks = try await downloadManager.listDownloads()
            guard !Task.isCancelled, loadGeneration == generation else { return }
            var snapshot = try await prepareQueue(latestTasks, sortOption, transferRates)
            while !Task.isCancelled, loadGeneration == generation {
                if snapshot.sort == sortOption {
                    publish(snapshot)
                    return
                }
                // A sort change during the build belongs to the viewer.
                // Reuse the grouped input instead of publishing stale order.
                snapshot = try await snapshot.reordering(by: sortOption)
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, loadGeneration == generation else { return }
            rootError = AppError(error)
        }
    }

    func cancel(_ task: DownloadTask) async {
        guard pendingTaskIDs.insert(task.id).inserted else { return }
        defer { pendingTaskIDs.remove(task.id) }
        await downloadManager.cancelDownload(id: task.id)
        await load()
    }

    func retry(_ task: DownloadTask) async {
        guard tasks.contains(where: { $0.id == task.id && ($0.status == .failed || $0.status == .cancelled) }),
              pendingTaskIDs.insert(task.id).inserted else { return }
        defer { pendingTaskIDs.remove(task.id) }
        do {
            try await downloadManager.retryDownload(id: task.id)
            // The manager can recover an already-complete file, or the
            // transfer can advance before Retry returns. Read, don't guess.
            await load()
        } catch is CancellationError {
            return
        } catch {
            rootError = AppError(error)
        }
    }

    func checkFile(_ task: DownloadTask) async {
        guard tasks.contains(where: { $0.id == task.id && DownloadWatchCatalog.isUnavailable($0) }),
              pendingTaskIDs.insert(task.id).inserted else { return }
        defer { pendingTaskIDs.remove(task.id) }
        // listDownloads revalidates managed paths without altering the
        // completion record, saved position, or transfer state.
        await load()
    }

    func pause(_ task: DownloadTask) async {
        guard pendingTaskIDs.insert(task.id).inserted else { return }
        defer { pendingTaskIDs.remove(task.id) }
        do {
            try await downloadManager.pauseDownload(id: task.id)
            await load()
        } catch {
            rootError = AppError(error)
        }
    }

    func resume(_ task: DownloadTask) async {
        guard pendingTaskIDs.insert(task.id).inserted else { return }
        defer { pendingTaskIDs.remove(task.id) }
        do {
            try await downloadManager.resumeDownload(id: task.id)
            await load()
        } catch {
            rootError = AppError(error)
        }
    }

    func remove(_ task: DownloadTask) async {
        guard pendingTaskIDs.insert(task.id).inserted else { return }
        defer { pendingTaskIDs.remove(task.id) }
        do {
            try await downloadManager.removeDownload(id: task.id)
            applyLocalChange(tasks.filter { $0.id != task.id })
        } catch {
            rootError = AppError(error)
        }
    }

    func removeAll(mediaId: String) async {
        do {
            try await downloadManager.removeDownloads(mediaId: mediaId)
            applyLocalChange(tasks.filter { $0.mediaId != mediaId })
        } catch {
            rootError = AppError(error)
        }
    }

    func playFile(_ task: DownloadTask) {
        guard task.status == .completed, let fileURL = task.destinationURL else { return }
        guard DownloadedMediaTypePolicy.allows(fileURL: fileURL) else {
            rootError = .unknown("This downloaded file is not a supported video type.")
            return
        }
        #if os(macOS)
        NSWorkspace.shared.open(fileURL)
        #else
        guard let request = DownloadPlaybackPolicy.sessionRequest(for: task) else { return }
        appState.beginEmbeddedPlayerSession(request)
        #endif
    }

    func playableDownload(id: String) async throws -> DownloadTask? {
        try await downloadManager.playableDownload(id: id)
    }

    // MARK: - Sections, summary, sorting (UX revamp)

    var sortOption: DownloadSortOption = .recent {
        didSet {
            if sortOption != oldValue { projection = projection.reordering(by: sortOption) }
        }
    }

    var sortedGroups: [DownloadMediaGroup] { projection.sorted }
    var watchCatalog: DownloadWatchCatalog { projection.watch }
    var activeGroups: [DownloadMediaGroup] { projection.active }
    var completedGroups: [DownloadMediaGroup] { projection.completed }
    var pausedGroups: [DownloadMediaGroup] { projection.paused }
    var attentionGroups: [DownloadMediaGroup] { projection.attention }

    var activeTaskCount: Int { tasks.filter { !$0.status.isTerminal }.count }
    var completedTaskCount: Int { tasks.filter { $0.status == .completed }.count }
    var unavailableFileCount: Int { watchCatalog.unavailableCount }
    var failedTaskCount: Int { tasks.filter { $0.status == .failed }.count }
    var pausedTaskCount: Int { tasks.filter { $0.status == .paused }.count }

    /// Recorded completion bytes for fixtures and transfer summaries; not disk usage.
    var totalDownloadedBytes: Int64 {
        tasks.filter { $0.status == .completed }.reduce(into: Int64.zero) { total, task in
            // Some servers omit Content-Length. Once a download is complete, bytesWritten is the
            // authoritative fallback and must not disappear from the storage summary.
            let taskBytes = max(0, max(task.totalBytes ?? 0, task.bytesWritten))
            total = total > Int64.max - taskBytes ? Int64.max : total + taskBytes
        }
    }

    /// Aggregate progress across all active downloads (for the summary progress bar).
    var aggregateActiveProgress: Double {
        let active = tasks.filter { !$0.status.isTerminal }
        guard !active.isEmpty else { return 0 }
        let sum = active.reduce(0.0) {
            $0 + DownloadProgressPolicy.normalizedProgress(
                progress: $1.progress, bytesWritten: $1.bytesWritten, totalBytes: $1.totalBytes, status: $1.status
            )
        }
        return DownloadProgressPolicy.clampedUnitProgress(sum / Double(active.count))
    }

    var hasActiveTasks: Bool { activeTaskCount > 0 }
    var hasCompletedTasks: Bool { completedTaskCount > 0 }
    var hasFailedTasks: Bool { failedTaskCount > 0 }

    // MARK: - Bulk actions

    func pauseAllActive() async {
        for task in tasks where !task.status.isTerminal { await pause(task) }
    }

    func resumeAllPaused() async {
        for task in tasks where task.status == .paused { await resume(task) }
    }

    func reviewCompletedDownloads() -> CompletedDownloadsReview? {
        guard !isClearingCompleted else { return nil }
        return CompletedDownloadsReview(tasks: tasks)
    }

    func clearCompleted(_ review: CompletedDownloadsReview) async {
        guard !isClearingCompleted else { return }
        isClearingCompleted = true
        defer { isClearingCompleted = false }
        var removed: [String: CompletedDownloadsReview.Item] = [:]
        var skipped = 0
        var firstError: Error?
        for item in review.items {
            do {
                if try await downloadManager.removeReviewedCompletedDownload(item) {
                    removed[item.id] = item
                } else {
                    skipped += 1
                }
            } catch {
                if firstError == nil { firstError = error }
            }
        }
        applyLocalChange(tasks.filter { removed[$0.id]?.matches($0) != true })
        if let firstError {
            rootError = AppError(firstError)
        } else if skipped > 0 {
            rootError = .unknown("Some reviewed downloads changed or were already removed. Review the current list before deleting again.")
        }
    }

    func retryAllFailed() async {
        // Only failures Retry can help (Turn AB).
        let ids = tasks.filter { $0.status == .failed && !pendingTaskIDs.contains($0.id)
            && DownloadRetryPolicy.outcome(forStoredMessage: $0.errorMessage) == .retryHelps }.map(\.id)
        guard !ids.isEmpty else { return }
        pendingTaskIDs.formUnion(ids)
        defer { pendingTaskIDs.subtract(ids) }
        var firstError: Error?
        for id in ids {
            guard !Task.isCancelled else { return }
            guard tasks.contains(where: { $0.id == id && $0.status == .failed }) else { continue }
            do {
                try await downloadManager.retryDownload(id: id)
            } catch is CancellationError {
                return
            } catch {
                if firstError == nil { firstError = error }
            }
        }
        await load()
        if let firstError, !Task.isCancelled { rootError = AppError(firstError) }
    }

    func cancelAllActive() async {
        let ids = tasks.filter { !$0.status.isTerminal && !pendingTaskIDs.contains($0.id) }.map(\.id)
        guard !ids.isEmpty else { return }
        pendingTaskIDs.formUnion(ids)
        defer { pendingTaskIDs.subtract(ids) }
        for id in ids {
            guard !Task.isCancelled else { return }
            await downloadManager.cancelDownload(id: id)
        }
        await load()
    }

    private func applyLocalChange(_ updatedTasks: [DownloadTask]) {
        if updatedTasks != tasks {
            loadGeneration &+= 1
            isLoading = false
        }
        publish(DownloadQueueSnapshot(tasks: updatedTasks, sort: sortOption, previousRates: transferRates))
    }

    private func publish(_ snapshot: DownloadQueueSnapshot) {
        transferRates = snapshot.rates
        tasks = snapshot.tasks
        projection = snapshot.projection
        rootError = nil
    }

    func estimatedTimeRemaining(for task: DownloadTask) -> TimeInterval? {
        transferRates[task.id]?.remainingSeconds(for: task)
    }

}
