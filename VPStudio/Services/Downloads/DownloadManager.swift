import Foundation

final class DownloadCancellationController: @unchecked Sendable {
    private let lock = NSLock()
    private var isCancelledFlag = false
    private var callbacks: [@Sendable () -> Void] = []

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isCancelledFlag
    }

    func register(_ callback: @escaping @Sendable () -> Void) {
        let shouldInvokeImmediately: Bool
        lock.lock()
        if isCancelledFlag {
            shouldInvokeImmediately = true
        } else {
            callbacks.append(callback)
            shouldInvokeImmediately = false
        }
        lock.unlock()

        if shouldInvokeImmediately {
            callback()
        }
    }

    func cancel() {
        let pendingCallbacks: [@Sendable () -> Void]
        lock.lock()
        guard !isCancelledFlag else {
            lock.unlock()
            return
        }
        isCancelledFlag = true
        pendingCallbacks = callbacks
        callbacks.removeAll()
        lock.unlock()

        for callback in pendingCallbacks {
            callback()
        }
    }
}

enum DownloadTransferError: LocalizedError {
    case badHTTPStatus(Int)
    case blockedRedirect(URL?)
    case blockedFinalURL(URL?)
    case insufficientDiskSpace(required: Int64, available: Int64)
    case diskSpaceUnavailable
    case transferTooLarge(maximumBytes: Int64, actualBytes: Int64?)
    case unexpectedFileSize
    case unsupportedMediaType(String)
    case managerShutDown
    case resumeDataProduced(Data)

    var errorDescription: String? {
        switch self {
        case .badHTTPStatus(let statusCode):
            return "Download failed with HTTP \(statusCode)."
        case .blockedRedirect:
            return "Download redirect was blocked because the destination is not a public HTTP(S) URL."
        case .blockedFinalURL:
            return "Download response was blocked because the final destination is not a public HTTP(S) URL."
        case .insufficientDiskSpace(let required, let available):
            let formatter = ByteCountFormatter()
            formatter.countStyle = .file
            return "Not enough free space to start this download. Need \(formatter.string(fromByteCount: required)), only \(formatter.string(fromByteCount: max(available, 0))) is available."
        case .diskSpaceUnavailable:
            return "Free space could not be verified, so this unknown-size download was stopped for safety."
        case .transferTooLarge(let maximumBytes, let actualBytes):
            let formatter = ByteCountFormatter()
            formatter.countStyle = .file
            if let actualBytes {
                return "Download stopped at \(formatter.string(fromByteCount: max(actualBytes, 0))) because the safe limit is \(formatter.string(fromByteCount: maximumBytes))."
            }
            return "Download exceeds the safe per-file limit of \(formatter.string(fromByteCount: maximumBytes))."
        case .unexpectedFileSize:
            return "The downloaded file does not match the expected size. Try downloading it again."
        case .unsupportedMediaType(let fileName):
            return "\(fileName) is not a supported video file type."
        case .managerShutDown:
            return "Downloads were stopped because app data is being reset."
        case .resumeDataProduced:
            return "Download paused."
        }
    }
}

/// Whether Retry can help a failed download (Turn AB). A refused address, a
/// version with no file for the episode, an invalid or withdrawn version and
/// a file too large or of an unsupported type fail the same way every time:
/// no Retry, Delete instead, and choose another version. A network or HTTP
/// failure, missing space or an expired link can succeed on a retry.
enum DownloadRetryPolicy {
    enum Outcome: Equatable { case retryHelps, chooseAnotherVersion }

    static let cannotRetryNote = "Retrying won’t change this. Delete the download, then choose another version on the title page."
    /// The same answer on the title page's own version row.
    static let cannotRetryVersionNote = "Retrying won’t change this. Choose another version."

    static func outcome(for error: Error) -> Outcome {
        if let transfer = error as? DownloadTransferError {
            switch transfer {
            case .blockedRedirect, .blockedFinalURL, .transferTooLarge, .unsupportedMediaType: return .chooseAnotherVersion
            case .badHTTPStatus, .insufficientDiskSpace, .diskSpaceUnavailable, .unexpectedFileSize,
                 .managerShutDown, .resumeDataProduced: return .retryHelps
            }
        }
        if let debrid = error as? DebridError {
            switch debrid {
            case .noEpisodeFile, .invalidHash, .unavailableForLegalReasons, .fileUnmatched: return .chooseAnotherVersion
            case .fileNotReady where debrid == DebridReadyTransferReference.unavailable: return .chooseAnotherVersion
            default: return .retryHelps
            }
        }
        if let url = error as? URLError, url.code == .badURL { return .chooseAnotherVersion }
        return .retryHelps
    }

    /// The same answer for the reason a failed task stored: the text
    /// `DownloadManager.storedMessage(for:)` wrote for one of the errors above.
    static func outcome(forStoredMessage message: String?) -> Outcome {
        guard let message, !message.isEmpty else { return .retryHelps }
        let fixed: [any Error] = [DownloadTransferError.blockedRedirect(nil), DownloadTransferError.blockedFinalURL(nil),
                                  DebridError.invalidHash(""), DebridError.unavailableForLegalReasons(""),
                                  DebridError.fileUnmatched, DebridReadyTransferReference.unavailable, URLError(.badURL)]
        for error in fixed where DownloadManager.storedMessage(for: error) == message { return .chooseAnotherVersion }
        if message.hasPrefix("Download stopped at ") || message.hasPrefix("Download exceeds the safe per-file limit")
            || message.hasSuffix(" is not a supported video file type.")
            || message.contains("tell which file in this version is the episode you chose") {
            return .chooseAnotherVersion
        }
        return .retryHelps
    }
}

/// A retry asked for a download Retry can't help: the stored reason again.
struct DownloadRetryRefusal: LocalizedError, Equatable {
    let reason: String
    var errorDescription: String? { reason }
}

enum DownloadRedirectPolicy {
    /// Validates a download destination.
    ///
    /// `trustedServerOrigin` is the origin of a capability minted by a server the user
    /// explicitly configured (currently YAWF Stream). Without it, downloads applied only the
    /// public-internet rules — which reject private/reserved hosts — so a self-hosted server on
    /// a LAN address, `.local`, or Tailscale played fine but could never be downloaded from.
    /// Playback already carries this exemption (`PlayerStreamURLPolicy.permitsResolvedDestination`);
    /// this restores parity. The exemption is strictly same-origin: it widens trust to exactly
    /// the server the user configured and nothing else.
    static func allowsDownloadURL(_ url: URL?, trustedServerOrigin: URL? = nil) -> Bool {
        guard let url else { return false }
        if let trustedServerOrigin {
            return PlayerStreamURLPolicy.isTrustedConfiguredServerURL(
                url,
                sameOriginAs: trustedServerOrigin
            )
        }
        return TorrentResult.normalizedDirectStreamURLString(url.absoluteString) != nil
            && PublicNetworkHostResolver.allowsResolvedDestination(for: url)
    }

    static func allowsRedirect(to request: URLRequest, trustedServerOrigin: URL? = nil) -> Bool {
        allowsDownloadURL(request.url, trustedServerOrigin: trustedServerOrigin)
    }
}

private struct LiveDiskSpaceBreach: Sendable {
    /// `nil` means the filesystem stopped providing a trustworthy capacity measurement.
    let availableBytes: Int64?
}

actor DownloadManager {
    struct TransferRequest: Sendable {
        let url: URL?
        let resumeData: Data?
        let requestHeaders: [String: String]?
        let maximumBytes: Int64?
        /// Origin of a user-configured server that minted this capability, when one did.
        ///
        /// Runtime-only, exactly like `StreamInfo.isTrustedConfiguredServerURL` it comes from:
        /// a request rebuilt from persisted state after relaunch has to re-earn the exemption
        /// rather than inherit it from disk.
        let trustedServerOrigin: URL?

        init(
            url: URL?,
            resumeData: Data?,
            requestHeaders: [String: String]? = nil,
            maximumBytes: Int64? = nil,
            trustedServerOrigin: URL? = nil
        ) {
            self.url = url
            self.resumeData = resumeData
            self.requestHeaders = StreamInfo.normalizedRequestHeaders(requestHeaders)
            self.maximumBytes = maximumBytes.flatMap { $0 > 0 ? $0 : nil }
            self.trustedServerOrigin = trustedServerOrigin
        }

        var hasTransportState: Bool {
            url != nil || resumeData != nil || requestHeaders != nil
        }
    }

    typealias DownloadPerformer = @Sendable (TransferRequest, @escaping @Sendable (Int64, Int64, Int64) -> Void, DownloadCancellationController) async throws -> (URL, URLResponse)
    typealias LinkRefresher = @Sendable (StreamRecoveryContext) async throws -> URL
    typealias StreamRefresher = @Sendable (StreamRecoveryContext) async throws -> StreamInfo
    typealias RemoteTransferCleaner = @Sendable (StreamRecoveryContext) async -> Void
    typealias SleepClosure = @Sendable (Duration) async throws -> Void
    typealias AvailableDiskSpaceProvider = @Sendable (URL) throws -> Int64?

    private static let defaultMaxConcurrentTransfers = 2
    private static let defaultMaximumTransferBytes: Int64 = 256 * 1_024 * 1_024 * 1_024
    /// Unknown-length responses need real writable headroom before they are allowed to start.
    /// This reservation is not an artificial file-size cap: live capacity probes continue to
    /// protect the configured free-space floor while a legitimate larger movie downloads.
    private static let unknownSizeReservationFloorBytes: Int64 = 512 * 1_024 * 1_024
    private static let declaredSizeToleranceFloorBytes: Int64 = 64 * 1_024 * 1_024
    private static let badStreamURLMessage = "Invalid stream URL: bad URL."

    private let database: DatabaseManager
    private let fileManager: FileManager
    let downloadsDirectory: URL
    private let performer: DownloadPerformer
    private let linkRefresher: LinkRefresher?
    private let streamRefresher: StreamRefresher?
    private let remoteTransferCleaner: RemoteTransferCleaner?
    private let secretStore: (any SecretStore)?
    private let sleep: SleepClosure
    private let availableDiskSpace: AvailableDiskSpaceProvider
    private let maxConcurrentTransfers: Int
    private let minimumFreeSpaceBufferBytes: Int64
    private let maximumTransferBytes: Int64

    private struct PersistedTransportState: Codable, Sendable {
        let urlString: String?
        let resumeDataBase64: String?
        let requestHeaders: [String: String]?
    }

    private struct RefreshedTransfer: Sendable {
        let request: TransferRequest
        let recoveryContext: StreamRecoveryContext?
    }

    private struct DownloadJob {
        let task: Task<Void, Never>
        let cancellationController: DownloadCancellationController
    }

    private var jobs: [String: DownloadJob] = [:]
    private var isSchedulingQueuedJobs: Bool = false
    private var shouldRescheduleQueuedJobs: Bool = false
    private var startingJobIDs: Set<String> = []
    private var removalBatchDepth: Int = 0
    private var retryPreparationDepth: Int = 0
    private var retryPreparationGeneration: UInt64 = 0
    private var inMemoryReplayableRequestsByTaskID: [String: TransferRequest] = [:]
    private var reservedDestinationByTaskID: [String: URL] = [:]
    private var reservedDestinationPaths: Set<String> = []
    private var reservedExpectedBytesByTaskID: [String: Int64] = [:]
    private var lifecycleGeneration: UInt64 = 0
    private var isShuttingDown = false
    private var persistedResumeTask: Task<Void, Never>?
    private var controlledTaskIDs: Set<String> = []
    private var controlWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]
    private var pausingTaskIDs: Set<String> = []
    private var cancellingTaskIDs: Set<String> = []
    /// Files a removal has set aside right now. The retry leaves them to that removal.
    private var filesBeingRemoved: Set<String> = []

    init(
        database: DatabaseManager,
        fileManager: FileManager = .default,
        downloadsDirectory: URL? = nil,
        performer: DownloadPerformer? = nil,
        linkRefresher: LinkRefresher? = nil,
        streamRefresher: StreamRefresher? = nil,
        remoteTransferCleaner: RemoteTransferCleaner? = nil,
        secretStore: (any SecretStore)? = nil,
        maxConcurrentTransfers: Int = DownloadManager.defaultMaxConcurrentTransfers,
        minimumFreeSpaceBufferBytes: Int64 = 128 * 1_024 * 1_024,
        maximumTransferBytes: Int64 = DownloadManager.defaultMaximumTransferBytes,
        availableDiskSpace: @escaping AvailableDiskSpaceProvider = DownloadManager.defaultAvailableDiskSpace,
        resumePersistedDownloadsOnInit: Bool = true,
        sleep: @escaping SleepClosure = { duration in
            try await Task.sleep(for: duration)
        }
    ) {
        self.database = database
        self.fileManager = fileManager
        self.linkRefresher = linkRefresher
        self.streamRefresher = streamRefresher
        self.remoteTransferCleaner = remoteTransferCleaner
        self.secretStore = secretStore
        self.sleep = sleep

        self.downloadsDirectory = downloadsDirectory ?? DownloadPlaybackPolicy.downloadsDirectory(fileManager: fileManager)

        self.performer = performer ?? Self.makeDefaultPerformer()
        self.maxConcurrentTransfers = max(1, maxConcurrentTransfers)
        self.minimumFreeSpaceBufferBytes = max(0, minimumFreeSpaceBufferBytes)
        self.maximumTransferBytes = max(1, maximumTransferBytes)
        self.availableDiskSpace = availableDiskSpace

        if resumePersistedDownloadsOnInit {
            // Retain the manager through bootstrap. Once queued jobs start they retain their
            // actor naturally; without this short-lived owner, callers that intentionally rely
            // on init-time resume can drop their reference before the bootstrap task is scheduled.
            Task { await self.beginPersistedResume() }
        }
    }

    private func beginPersistedResume() async {
        guard !isShuttingDown, persistedResumeTask == nil else { return }
        let task: Task<Void, Never> = Task { [weak self] in
            guard let self else { return }
            await self.resumePersistedDownloads()
        }
        persistedResumeTask = task
        await task.value
    }

    func enqueueDownload(stream: StreamInfo, mediaId: String, episodeId: String?, mediaTitle: String = "", mediaType: String = "movie", posterPath: String? = nil, seasonNumber: Int? = nil, episodeNumber: Int? = nil, episodeTitle: String? = nil) async throws -> DownloadTask {
        guard !isShuttingDown else { throw DownloadTransferError.managerShutDown }
        let safeFileName = sanitizedFileName(stream.fileName)
        guard DownloadedMediaTypePolicy.allows(fileName: safeFileName) else {
            throw DownloadTransferError.unsupportedMediaType(stream.fileName)
        }
        try ensureTransferSizeAllowed(stream.sizeBytes)
        let hasDeclaredSize = (stream.sizeBytes ?? 0) > 0
        try ensureSufficientDiskSpace(
            requiredBytes: hasDeclaredSize ? stream.sizeBytes : unknownSizeReservationBytes,
            forTaskID: nil,
            requiresMeasurableCapacity: !hasDeclaredSize
        )
        let persistReplayableState = shouldPersistReplayableState(for: stream)

        var recoveryJSON: String?
        if let ctx = persistedRecoveryContext(for: stream),
           let data = try? JSONEncoder().encode(ctx) {
            recoveryJSON = String(data: data, encoding: .utf8)
        }

        let task = DownloadTask(
            mediaId: mediaId,
            episodeId: episodeId,
            streamURL: persistReplayableState ? stream.streamURL.absoluteString : nil,
            fileName: safeFileName,
            totalBytes: stream.sizeBytes,
            mediaTitle: mediaTitle,
            mediaType: mediaType,
            posterPath: posterPath,
            seasonNumber: seasonNumber,
            episodeNumber: episodeNumber,
            episodeTitle: episodeTitle,
            recoveryContextJSON: recoveryJSON,
            expectedBytes: stream.sizeBytes
        )

        let replayableRequest = TransferRequest(
            url: stream.streamURL,
            resumeData: nil,
            requestHeaders: stream.requestHeaders,
            maximumBytes: transferByteLimit(expectedBytes: stream.sizeBytes),
            trustedServerOrigin: stream.isTrustedConfiguredServerURL ? stream.streamURL : nil
        )
        // A newly issued stream is already usable. Keep it in memory only;
        // resolving it again on enqueue can destroy the provider transfer.
        if !persistReplayableState, streamRefresher != nil {
            inMemoryReplayableRequestsByTaskID[task.id] = replayableRequest
        } else {
            cacheReplayableTransferRequestIfNeeded(
                id: task.id,
                taskHasRecoveryContext: task.recoveryContext != nil,
                request: replayableRequest
            )
        }
        if persistReplayableState {
            do {
                try await persistSecureTransportState(replayableRequest, id: task.id)
            } catch {
                inMemoryReplayableRequestsByTaskID[task.id] = nil
                await forgetSecureTransportState(id: task.id)
                throw error
            }
        }
        do {
            try await database.saveDownloadTask(persistenceReadyTask(task))
        } catch {
            inMemoryReplayableRequestsByTaskID[task.id] = nil
            await forgetSecureTransportState(id: task.id)
            throw error
        }
        reserveDestinationIfNeeded(for: task.id, fileName: task.fileName)
        notifyDownloadsChanged()
        await maybeStartQueuedJobs()
        return task
    }

    func listDownloads() async throws -> [DownloadTask] {
        try await database.fetchDownloadTasks().map(completedPresentationSnapshot)
    }

    func downloadStatuses(for taskIDs: Set<String>) async throws -> [String: DownloadStatus] {
        try await database.downloadStatuses(for: taskIDs)
    }

    /// Failed tasks Retry can't help, with the reason the Downloads page shows.
    func downloadRetryRefusals(for taskIDs: Set<String>) async throws -> [String: String] {
        try await database.downloadRetryRefusals(for: taskIDs).mapValues(Self.displayErrorMessage)
    }

    private func completedPresentationSnapshot(_ task: DownloadTask) -> DownloadTask {
        var snapshot = task
        // Older rows could contain the provider's entire HTTP response.
        if let message = task.errorMessage {
            snapshot.errorMessage = Self.displayErrorMessage(message)
        }
        guard task.status == .completed else { return snapshot }
        // Keep the original persisted path for retries and container relocation.
        snapshot.destinationPath = DownloadPlaybackPolicy.validatedCopy(task, in: downloadsDirectory)?.destinationPath
        return snapshot
    }

    func playableDownload(id: String) async throws -> DownloadTask? {
        guard let task = try await database.fetchDownloadTask(id: id) else { return nil }
        return DownloadPlaybackPolicy.validatedCopy(task, in: downloadsDirectory)
    }

    /// Stops every active transfer and waits until no job can move a file or write download
    /// state. AppState must call this before deleting managed downloads or resetting the DB.
    func shutdownAndAwaitAllJobs() async {
        guard !isShuttingDown else {
            for job in jobs.values { await job.task.value }
            while !controlledTaskIDs.isEmpty {
                try? await sleep(.milliseconds(25))
            }
            return
        }

        isShuttingDown = true
        lifecycleGeneration &+= 1
        let resumeTask = persistedResumeTask
        resumeTask?.cancel()
        let activeJobs = Array(jobs.values)
        for job in activeJobs {
            job.cancellationController.cancel()
            job.task.cancel()
        }
        for job in activeJobs {
            await job.task.value
        }
        await resumeTask?.value
        while !controlledTaskIDs.isEmpty {
            try? await sleep(.milliseconds(25))
        }
        persistedResumeTask = nil
        jobs.removeAll(keepingCapacity: false)
        startingJobIDs.removeAll(keepingCapacity: false)
        inMemoryReplayableRequestsByTaskID.removeAll(keepingCapacity: false)
        reservedDestinationByTaskID.removeAll(keepingCapacity: false)
        reservedDestinationPaths.removeAll(keepingCapacity: false)
        reservedExpectedBytesByTaskID.removeAll(keepingCapacity: false)
    }

    func cancelDownload(id: String) async {
        await acquireControl(id: id)
        defer { releaseControl(id: id) }
        guard !isShuttingDown else { return }
        cancellingTaskIDs.insert(id)
        defer { cancellingTaskIDs.remove(id) }
        guard let existingTask = try? await database.fetchDownloadTask(id: id),
              existingTask.status.canCancel else { return }
        if let job = jobs[id] {
            await requestJobCancellation(id: id, job: job, allowGracefulResume: true)
        }
        guard !isShuttingDown,
              let cancelled = try? await database.cancelDownloadTaskIfEligible(id: id),
              cancelled.status == .cancelled else { return }
        releaseReservedDestination(for: id)
        await clearReplayableTransferStateIfNeeded(for: cancelled, id: id)
        await cleanupRemoteTransferIfNeeded(for: cancelled)
        notifyDownloadsChanged()
    }

    func retryDownload(id: String) async throws {
        await acquireControl(id: id)
        defer { releaseControl(id: id) }
        try await retryControlledDownload(id: id)
    }

    func pauseDownload(id: String) async throws {
        await acquireControl(id: id)
        defer { releaseControl(id: id) }
        guard !isShuttingDown else { throw DownloadTransferError.managerShutDown }
        guard let existing = try await database.fetchDownloadTask(id: id),
              !existing.status.isTerminal else { return }

        pausingTaskIDs.insert(id)
        defer { pausingTaskIDs.remove(id) }
        // Persist intent before yielding to cancellation so a queued task cannot
        // be claimed while its transfer is being drained.
        try await database.updateDownloadTaskStatus(id: id, status: .paused)
        notifyDownloadsChanged()
        if let job = jobs[id] {
            await requestJobCancellation(id: id, job: job, allowGracefulResume: true)
        } else {
            releaseReservedDestination(for: id)
        }
        guard !isShuttingDown else { return }
        guard let current = try await database.fetchDownloadTask(id: id),
              current.status != .completed else { return }
        try await database.updateDownloadTaskStatus(id: id, status: .paused)
        notifyDownloadsChanged()
    }

    func resumeDownload(id: String) async throws {
        await acquireControl(id: id)
        defer { releaseControl(id: id) }
        guard !isShuttingDown else { throw DownloadTransferError.managerShutDown }
        guard try await database.fetchDownloadTask(id: id)?.status == .paused else { return }
        try await retryControlledDownload(id: id)
    }

    private func acquireControl(id: String) async {
        if controlledTaskIDs.insert(id).inserted { return }
        await withCheckedContinuation { controlWaiters[id, default: []].append($0) }
    }

    private func releaseControl(id: String) {
        if var waiters = controlWaiters[id], !waiters.isEmpty {
            let next = waiters.removeFirst()
            controlWaiters[id] = waiters.isEmpty ? nil : waiters
            next.resume()
        } else {
            controlledTaskIDs.remove(id)
        }
    }

    private func retryControlledDownload(id: String) async throws {
        guard !isShuttingDown else { throw DownloadTransferError.managerShutDown }
        // Preparing a retry awaits persistence and the secret store. Admit all
        // overlapping retries before choosing the oldest queued transfer.
        retryPreparationDepth += 1
        retryPreparationGeneration &+= 1
        defer {
            retryPreparationDepth -= 1
            if retryPreparationDepth == 0 {
                Task { await self.maybeStartQueuedJobs() }
            }
        }
        if let job = jobs[id] {
            await requestJobCancellation(id: id, job: job, allowGracefulResume: true)
        }

        guard let existing = try await database.fetchDownloadTask(id: id) else { return }
        // The cause can't change by retrying: give the same reason, don't
        // renew the link into an unrelated failure (Turn AB).
        if existing.status == .failed,
           DownloadRetryPolicy.outcome(forStoredMessage: existing.errorMessage) == .chooseAnotherVersion {
            throw DownloadRetryRefusal(reason: existing.errorMessage ?? "")
        }

        if await finalizeIfDestinationAlreadyExists(existing, generation: lifecycleGeneration) {
            releaseReservedDestination(for: id)
            notifyDownloadsChanged()
            return
        }

        let persistReplayableState = shouldPersistReplayableState(for: existing)
        var replayableRequest = try await replayableTransferRequest(for: existing)

        if persistReplayableState,
           let refreshedURLString = existing.persistedStreamURL,
           let refreshedURL = URL(string: refreshedURLString),
           replayableRequest.url != refreshedURL {
            replayableRequest = TransferRequest(
                url: refreshedURL,
                resumeData: replayableRequest.resumeData,
                requestHeaders: replayableRequest.requestHeaders,
                maximumBytes: transferByteLimit(expectedBytes: existing.expectedBytes ?? existing.totalBytes),
                trustedServerOrigin: replayableRequest.trustedServerOrigin
            )
        }

        let canResumePartially = replayableRequest.resumeData != nil

        let resetTask = DownloadTask(
            id: existing.id,
            mediaId: existing.mediaId,
            episodeId: existing.episodeId,
            streamURL: persistReplayableState ? replayableRequest.url?.absoluteString : nil,
            fileName: sanitizedFileName(existing.fileName),
            status: .queued,
            progress: normalizedRestartProgress(existing.progress, canResumePartially: canResumePartially),
            bytesWritten: normalizedRestartBytesWritten(existing.bytesWritten, canResumePartially: canResumePartially),
            totalBytes: existing.expectedBytes ?? existing.totalBytes,
            destinationPath: nil,
            errorMessage: nil,
            mediaTitle: existing.mediaTitle,
            mediaType: existing.mediaType,
            posterPath: existing.posterPath,
            seasonNumber: existing.seasonNumber,
            episodeNumber: existing.episodeNumber,
            episodeTitle: existing.episodeTitle,
            recoveryContextJSON: existing.recoveryContextJSON,
            expectedBytes: existing.expectedBytes ?? existing.totalBytes,
            resumeDataBase64: persistReplayableState ? replayableRequest.resumeData?.base64EncodedString() : nil,
            createdAt: existing.createdAt,
            updatedAt: Date()
        )

        cacheReplayableTransferRequestIfNeeded(
            id: existing.id,
            taskHasRecoveryContext: existing.recoveryContext != nil,
            request: replayableRequest
        )
        if persistReplayableState {
            try await persistSecureTransportState(replayableRequest, id: existing.id)
        }
        try await database.saveDownloadTask(persistenceReadyTask(resetTask))
        reserveDestinationIfNeeded(for: id, fileName: resetTask.fileName)
        notifyDownloadsChanged()
        await maybeStartQueuedJobs()
    }

    func removeDownload(id: String) async throws {
        _ = try await removeDownload(id: id, reviewed: nil)
    }

    func removeReviewedCompletedDownload(_ item: CompletedDownloadsReview.Item) async throws -> Bool {
        try await removeDownload(id: item.id, reviewed: item)
    }

    private func removeDownload(id: String, reviewed: CompletedDownloadsReview.Item?) async throws -> Bool {
        await acquireControl(id: id)
        defer { releaseControl(id: id) }
        guard !isShuttingDown else { throw DownloadTransferError.managerShutDown }
        let existing: DownloadTask?
        let destination: URL?
        if let reviewed {
            // Recheck the exact completed revision under this item's control
            // permit, before touching its file, database row, or transfer.
            guard let current = try await database.fetchDownloadTask(id: id),
                  !isShuttingDown, jobs[id] == nil, !startingJobIDs.contains(id) else { return false }
            let copy = completedPresentationSnapshot(current)
            guard reviewed.matches(copy) else { return false }
            existing = current
            destination = copy.destinationURL
        } else {
            if let job = jobs[id] {
                await requestJobCancellation(id: id, job: job, allowGracefulResume: false)
            } else {
                releaseReservedDestination(for: id)
            }
            existing = try await database.fetchDownloadTask(id: id)
            destination = managedDestinationURL(fromStoredPath: existing?.destinationPath,
                expectedBytes: existing.flatMap { $0.bytesWritten > 0 ? $0.bytesWritten : $0.totalBytes })
        }

        let stagedDestination: (original: URL, staged: URL, note: String)?
        if let destination, fileManager.fileExists(atPath: destination.path) {
            let stagedURL = destination
                .deletingLastPathComponent()
                .appendingPathComponent(Self.stagedName(for: destination.lastPathComponent))
            // Noted before the move, so that the file is found again whatever happens next.
            let note = try stagedFileNote(for: stagedURL)
            filesBeingRemoved.insert(note)
            do {
                try await database.addPendingRemoval(file: note, owner: id)
                try fileManager.moveItem(at: destination, to: stagedURL)
            } catch {
                filesBeingRemoved.remove(note)
                try? await database.clearPendingRemoval(file: note)
                throw error
            }
            stagedDestination = (destination, stagedURL, note)
        } else {
            stagedDestination = nil
        }
        defer { if let stagedDestination { filesBeingRemoved.remove(stagedDestination.note) } }

        do {
            try await database.deleteDownloadTask(id: id, leavingSecret: secretStore == nil ? nil : secureTransportKey(for: id))
        } catch {
            if let stagedDestination,
               fileManager.fileExists(atPath: stagedDestination.staged.path) {
                do {
                    try fileManager.moveItem(at: stagedDestination.staged, to: stagedDestination.original)
                } catch {
                    // The note stays, and the row does too: the next start puts the file back.
                    throw IncompleteRollbackError(message: "The download wasn’t removed, and its file couldn’t be put back yet. VPStudio tries again the next time it opens.")
                }
                try? await database.clearPendingRemoval(file: stagedDestination.note)
            }
            throw error
        }

        if let stagedDestination { await finishRemoval(of: stagedDestination.staged, note: stagedDestination.note) }
        inMemoryReplayableRequestsByTaskID[id] = nil
        if let secretStore { await database.finishRemoval(ofSecret: secureTransportKey(for: id), from: secretStore) }
        releaseReservedDestination(for: id)
        if let existing {
            await cleanupRemoteTransferIfNeeded(for: existing)
        }
        notifyDownloadsChanged()
        return true
    }

    private static let stagedPrefix = ".vpstudio-delete-"

    private static func stagedName(for fileName: String) -> String { "\(stagedPrefix)\(UUID().uuidString)-\(fileName)" }

    /// The name before it was set aside, or nil for a name `stagedName(for:)` did not make.
    private static func originalName(ofStaged name: String) -> String? {
        guard name.hasPrefix(stagedPrefix) else { return nil }
        let rest = name.dropFirst(stagedPrefix.count)
        guard UUID(uuidString: String(rest.prefix(36))) != nil, rest.dropFirst(36).first == "-" else { return nil }
        let original = String(rest.dropFirst(37))
        return original.isEmpty ? nil : original
    }

    /// Relative to the downloads folder, whose own path changes with an update of the app.
    private func stagedFileNote(for url: URL) throws -> String {
        let folder = downloadsDirectory.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        let file = url.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath().pathComponents
        guard file.starts(with: folder) else { throw CocoaError(.fileWriteInvalidFileName) }
        return (file.dropFirst(folder.count) + [url.lastPathComponent]).joined(separator: "/")
    }

    @discardableResult
    private func finishRemoval(of staged: URL, note: String) async -> Bool {
        do {
            if fileManager.fileExists(atPath: staged.path) { try fileManager.removeItem(at: staged) }
            try await database.clearPendingRemoval(file: note)
            return true
        } catch {
            return false
        }
    }

    /// Finishes earlier removals and says how many files are still in the way. Only a noted file is touched, and it is
    /// deleted only when its download is gone; a download that is still listed gets its file back.
    func retryFileRemovals() async -> Int {
        guard !isShuttingDown, let pending = try? await database.pendingFileRemovals() else { return 0 }
        var left = 0
        for item in pending where !filesBeingRemoved.contains(item.name) {
            let staged = downloadsDirectory.appendingPathComponent(item.name)
            guard !item.name.split(separator: "/").contains(".."),
                  let name = Self.originalName(ofStaged: staged.lastPathComponent) else { continue }
            filesBeingRemoved.insert(item.name)
            defer { filesBeingRemoved.remove(item.name) }
            do {
                guard try await database.fetchDownloadTask(id: item.value) != nil else {
                    if await !finishRemoval(of: staged, note: item.name) { left += 1 }
                    continue
                }
                if fileManager.fileExists(atPath: staged.path) {
                    try fileManager.moveItem(at: staged, to: staged.deletingLastPathComponent().appendingPathComponent(name))
                }
                try await database.clearPendingRemoval(file: item.name)
            } catch {
                left += 1
            }
        }
        return left
    }

    func removeDownloads(mediaId: String) async throws {
        removalBatchDepth += 1
        defer {
            removalBatchDepth -= 1
            Task { await self.maybeStartQueuedJobs() }
        }

        let tasks = try await database.fetchDownloadTasks()
        let matching = tasks.filter { $0.mediaId == mediaId }
        for task in matching {
            try await removeDownload(id: task.id)
        }
    }

    private func startJob(for id: String) -> Bool {
        guard !isShuttingDown else { return false }
        guard jobs[id] == nil else { return false }
        guard !startingJobIDs.contains(id) else { return false }
        guard !cancellingTaskIDs.contains(id) else { return false }

        startingJobIDs.insert(id)

        let cancellationController = DownloadCancellationController()
        let generation = lifecycleGeneration
        let task = Task {
            await self.processDownload(
                id: id,
                generation: generation,
                cancellationController: cancellationController
            )
        }
        jobs[id] = DownloadJob(task: task, cancellationController: cancellationController)
        return true
    }

    private func waitForJobTeardown(id: String) async {
        while jobs[id] != nil {
            try? await sleep(.milliseconds(25))
        }
    }

    private func waitForJobTeardown(id: String, timeout: Duration) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while jobs[id] != nil {
            if ContinuousClock.now >= deadline {
                return false
            }
            try? await sleep(.milliseconds(25))
        }
        return true
    }

    private func requestJobCancellation(id: String, job: DownloadJob, allowGracefulResume: Bool) async {
        job.cancellationController.cancel()

        let cancelledGracefully = allowGracefulResume
            ? await waitForJobTeardown(id: id, timeout: .seconds(1))
            : false

        if !cancelledGracefully {
            job.task.cancel()
            await waitForJobTeardown(id: id)
        }
    }

    private func escalateCancellationIfNeeded(id: String, job: DownloadJob) async {
        let cancelledGracefully = await waitForJobTeardown(id: id, timeout: .seconds(1))
        guard !cancelledGracefully else {
            return
        }
        job.task.cancel()
    }

    private func resumePersistedDownloads() async {
        guard !isShuttingDown else { return }
        let generation = lifecycleGeneration
        defer { persistedResumeTask = nil }
        _ = await retryFileRemovals()
        guard let tasks = try? await database.fetchDownloadTasks() else { return }
        guard !Task.isCancelled,
              !isShuttingDown,
              generation == lifecycleGeneration else { return }

        var didNormalizeState = false
        for task in tasks where task.status != .completed {
            guard !Task.isCancelled,
                  !isShuttingDown,
                  generation == lifecycleGeneration else { return }
            if await finalizeIfDestinationAlreadyExists(task, generation: generation) {
                didNormalizeState = true
                continue
            }
            guard !task.status.isTerminal else { continue }

            let persistReplayableState = shouldPersistReplayableState(for: task)
            let replayableRequest: TransferRequest
            do {
                replayableRequest = try await replayableTransferRequest(for: task)
            } catch {
                // This one waits for Retry with everything it had saved. The others go on.
                try? await database.updateDownloadTaskStatus(id: task.id, status: .failed, errorMessage: Self.errorMessage(for: error))
                didNormalizeState = true
                continue
            }
            let canResumePartially = replayableRequest.resumeData != nil
            let normalized = DownloadTask(
                id: task.id,
                mediaId: task.mediaId,
                episodeId: task.episodeId,
                streamURL: persistReplayableState ? replayableRequest.url?.absoluteString : nil,
                fileName: sanitizedFileName(task.fileName),
                status: .queued,
                progress: normalizedRestartProgress(task.progress, canResumePartially: canResumePartially),
                bytesWritten: normalizedRestartBytesWritten(task.bytesWritten, canResumePartially: canResumePartially),
                totalBytes: task.expectedBytes ?? task.totalBytes,
                destinationPath: nil,
                errorMessage: nil,
                mediaTitle: task.mediaTitle,
                mediaType: task.mediaType,
                posterPath: task.posterPath,
                seasonNumber: task.seasonNumber,
                episodeNumber: task.episodeNumber,
                episodeTitle: task.episodeTitle,
                recoveryContextJSON: task.recoveryContextJSON,
                expectedBytes: task.expectedBytes ?? task.totalBytes,
                resumeDataBase64: persistReplayableState ? replayableRequest.resumeData?.base64EncodedString() : nil,
                createdAt: task.createdAt,
                updatedAt: Date()
            )

            cacheReplayableTransferRequestIfNeeded(
                id: normalized.id,
                taskHasRecoveryContext: task.recoveryContext != nil,
                request: replayableRequest
            )
            guard !Task.isCancelled,
                  !isShuttingDown,
                  generation == lifecycleGeneration else { return }
            if persistReplayableState {
                try? await persistSecureTransportState(replayableRequest, id: normalized.id)
            }
            guard !Task.isCancelled,
                  !isShuttingDown,
                  generation == lifecycleGeneration else {
                await forgetSecureTransportState(id: normalized.id)
                return
            }
            try? await database.saveDownloadTask(persistenceReadyTask(normalized))
            guard !Task.isCancelled,
                  !isShuttingDown,
                  generation == lifecycleGeneration else { return }
            reserveDestinationIfNeeded(for: normalized.id, fileName: normalized.fileName)
            didNormalizeState = true
        }

        if didNormalizeState {
            notifyDownloadsChanged()
        }

        await maybeStartQueuedJobs()
    }

    private func processDownload(
        id: String,
        generation: UInt64,
        cancellationController: DownloadCancellationController
    ) async {
        defer {
            jobs[id] = nil
            startingJobIDs.remove(id)
            releaseReservedDestination(for: id)
            reservedExpectedBytesByTaskID[id] = nil
            if !isShuttingDown {
                Task { await self.maybeStartQueuedJobs() }
            }
        }

        guard generation == lifecycleGeneration, !isShuttingDown else { return }

        guard var task = try? await database.fetchDownloadTask(id: id) else {
            try? await database.updateDownloadTaskStatus(
                id: id,
                status: .failed,
                errorMessage: "Invalid stream URL"
            )
            notifyDownloadsChanged()
            return
        }

        guard task.status == .downloading else {
            notifyDownloadsChanged()
            return
        }

        let request: TransferRequest
        do {
            request = try await startingRequest(for: task, id: id)
            if let refreshedTask = try? await database.fetchDownloadTask(id: id) {
                task = refreshedTask
            }
        } catch {
            try? await database.updateDownloadTaskStatus(
                id: id,
                status: .failed,
                errorMessage: Self.errorMessage(for: error)
            )
            notifyDownloadsChanged()
            return
        }

        let hasDeclaredSize = ((task.expectedBytes ?? task.totalBytes) ?? 0) > 0
        let reservedBytes = requiredBytesToReserve(
            for: task,
            hasResumeData: request.resumeData != nil
        )
        do {
            try ensureTransferSizeAllowed(task.expectedBytes ?? task.totalBytes)
            try ensureSufficientDiskSpace(
                requiredBytes: reservedBytes,
                forTaskID: id,
                requiresMeasurableCapacity: !hasDeclaredSize
            )
        } catch {
            try? await database.updateDownloadTaskStatus(
                id: id,
                status: .failed,
                errorMessage: Self.errorMessage(for: error)
            )
            notifyDownloadsChanged()
            return
        }

        if let reservedBytes, reservedBytes > 0 {
            reservedExpectedBytesByTaskID[id] = reservedBytes
        }

        reserveDestinationIfNeeded(for: id, fileName: task.fileName)
        guard generation == lifecycleGeneration, !isShuttingDown else { return }
        try? await database.updateDownloadTaskStatus(id: id, status: .downloading, errorMessage: nil)
        notifyDownloadsChanged()

        var currentRequest = request
        do {
            guard Self.isViableDownloadRequest(currentRequest) else { throw URLError(.badURL) }
            let tempURL: URL
            do {
                tempURL = try await attemptDownload(
                    request: currentRequest, id: id, expectedBytes: task.expectedBytes ?? task.totalBytes,
                    cancellationController: cancellationController
                )
            } catch let DownloadTransferError.badHTTPStatus(code)
                where [403, 410, 451].contains(code) && canRefreshTransfer {
                guard let context = task.recoveryContext else { throw DownloadTransferError.badHTTPStatus(code) }
                await invalidateReplayableTransferState(id: id)
                try? await database.updateDownloadTaskStatus(id: id, status: .resolving, errorMessage: nil)
                notifyDownloadsChanged()

                let refreshed = try await refreshedTransfer(
                    from: context, existingRequest: currentRequest, expectedBytes: task.expectedBytes ?? task.totalBytes
                )
                currentRequest = refreshed.request
                task = try await taskReplacingRecoveryContext(task, with: refreshed.recoveryContext, id: id)
                try Task.checkCancellation()
                try? await database.updateDownloadTaskStatus(id: id, status: .downloading, errorMessage: nil)
                notifyDownloadsChanged()

                // A second failure is terminal for this attempt, even if it is also expiry.
                tempURL = try await attemptDownload(
                    request: currentRequest, id: id, expectedBytes: task.expectedBytes ?? task.totalBytes,
                    cancellationController: cancellationController
                )
            }
            defer { try? fileManager.removeItem(at: tempURL) }
            try Task.checkCancellation()
            try await completeDownload(tempURL: tempURL, task: task, id: id, generation: generation)
        } catch let DownloadTransferError.resumeDataProduced(resumeData) {
            await persistCancelledTransfer(id: id, fallbackTask: task, resumeData: resumeData)
        } catch is CancellationError {
            await persistCancelledTransfer(
                id: id,
                fallbackTask: task,
                resumeData: resumeDataToPersistOnCancellation(request: currentRequest, fallbackTask: task)
            )
        } catch {
            try? await database.updateDownloadTaskStatus(
                id: id, status: .failed, errorMessage: Self.errorMessage(for: error)
            )
            notifyDownloadsChanged()
        }
    }

    private func startingRequest(for task: DownloadTask, id: String) async throws -> TransferRequest {
        if shouldPersistReplayableState(for: task) {
            if let inMemoryRequest = inMemoryReplayableRequestsByTaskID[id] {
                let persistedRequestURL = task.persistedStreamURL.flatMap(URL.init(string:))
                let merged = TransferRequest(
                    url: inMemoryRequest.url ?? persistedRequestURL,
                    resumeData: task.resumeData ?? inMemoryRequest.resumeData,
                    requestHeaders: inMemoryRequest.requestHeaders,
                    maximumBytes: transferByteLimit(expectedBytes: task.expectedBytes ?? task.totalBytes),
                    trustedServerOrigin: inMemoryRequest.trustedServerOrigin
                )

                if merged.hasTransportState {
                    return merged
                }
            }

            if let secureRequest = try await secureTransportState(id: id) {
                let bounded = requestApplyingTransferLimit(
                    secureRequest,
                    expectedBytes: task.expectedBytes ?? task.totalBytes
                )
                cacheReplayableTransferRequestIfNeeded(
                    id: id,
                    taskHasRecoveryContext: false,
                    request: bounded
                )
                return bounded
            }

            return TransferRequest(
                url: task.persistedStreamURL.flatMap(URL.init(string:)),
                resumeData: task.resumeData,
                maximumBytes: transferByteLimit(expectedBytes: task.expectedBytes ?? task.totalBytes)
            )
        }

        if let inMemoryRequest = inMemoryReplayableRequestsByTaskID[id] {
            let merged = TransferRequest(
                url: inMemoryRequest.url ?? task.persistedStreamURL.flatMap(URL.init(string:)),
                resumeData: inMemoryRequest.resumeData ?? task.resumeData,
                requestHeaders: inMemoryRequest.requestHeaders,
                maximumBytes: transferByteLimit(expectedBytes: task.expectedBytes ?? task.totalBytes),
                trustedServerOrigin: inMemoryRequest.trustedServerOrigin
            )

            if Self.isViableDownloadRequest(merged) {
                return merged
            }
        }

        if !shouldPersistReplayableState(for: task),
           canRefreshTransfer,
           let context = task.recoveryContext {
            let requestHeaders = inMemoryReplayableRequestsByTaskID[id]?.requestHeaders
            await clearReplayableTransferStateIfNeeded(for: task, id: id)
            try? await database.updateDownloadTaskStatus(id: id, status: .resolving, errorMessage: nil)
            notifyDownloadsChanged()
            let refreshed = try await refreshedTransfer(
                from: context,
                existingRequest: TransferRequest(
                    url: nil,
                    resumeData: nil,
                    requestHeaders: requestHeaders
                ),
                expectedBytes: task.expectedBytes ?? task.totalBytes
            )
            _ = try await taskReplacingRecoveryContext(task, with: refreshed.recoveryContext, id: id)
            return refreshed.request
        }

        if let resumeData = task.resumeData {
            return TransferRequest(
                url: task.persistedStreamURL.flatMap(URL.init(string:)),
                resumeData: resumeData,
                maximumBytes: transferByteLimit(expectedBytes: task.expectedBytes ?? task.totalBytes)
            )
        }

        if let persistedURL = task.persistedStreamURL,
           let streamURL = URL(string: persistedURL) {
            return TransferRequest(
                url: streamURL,
                resumeData: nil,
                maximumBytes: transferByteLimit(expectedBytes: task.expectedBytes ?? task.totalBytes)
            )
        }

        guard canRefreshTransfer,
              let context = task.recoveryContext else {
            throw URLError(.badURL)
        }

        try? await database.updateDownloadTaskStatus(id: id, status: .resolving, errorMessage: nil)
        notifyDownloadsChanged()
        let refreshed = try await refreshedTransfer(
            from: context,
            existingRequest: TransferRequest(
                url: nil,
                resumeData: nil,
                requestHeaders: inMemoryReplayableRequestsByTaskID[id]?.requestHeaders
            ),
            expectedBytes: task.expectedBytes ?? task.totalBytes
        )
        _ = try await taskReplacingRecoveryContext(task, with: refreshed.recoveryContext, id: id)
        return refreshed.request
    }

    private func attemptDownload(
        request: TransferRequest,
        id: String,
        expectedBytes: Int64?,
        cancellationController: DownloadCancellationController
    ) async throws -> URL {
        let requiresMeasurableCapacity = (expectedBytes ?? 0) <= 0
        let lastUpdateTime = ManagedAtomic<UInt64>(0)
        let lastDiskProbeTime = ManagedAtomic<UInt64>(0)
        let updateInFlight = ManagedAtomic<Bool>(false)
        let exceededTransferLimit = ManagedAtomic<Bool>(false)
        let diskSpaceBreach = ManagedAtomic<LiveDiskSpaceBreach?>(nil)
        let diskSpaceProvider = availableDiskSpace
        let diskProbeURL = downloadsDirectory
        let reservedByOtherTransfers = reservedExpectedBytesByTaskID.reduce(into: Int64(0)) { total, entry in
            guard entry.key != id else { return }
            let (sum, overflow) = total.addingReportingOverflow(entry.value)
            total = overflow ? Int64.max : sum
        }
        let (requiredFreeBytes, requiredFreeBytesOverflowed) = minimumFreeSpaceBufferBytes
            .addingReportingOverflow(reservedByOtherTransfers)
        let liveDiskFloorBytes = requiredFreeBytesOverflowed ? Int64.max : requiredFreeBytes

        let downloadResult: (URL, URLResponse)
        do {
            downloadResult = try await withTaskCancellationHandler(
                operation: {
                    try await performer(request, { bytesWritten, totalBytesWritten, totalBytesExpected in
                    guard !cancellationController.isCancelled else { return }

                    if let maximumBytes = request.maximumBytes,
                       totalBytesWritten > maximumBytes {
                        exceededTransferLimit.store(true)
                        cancellationController.cancel()
                        return
                    }

                    if liveDiskFloorBytes > 0 || requiresMeasurableCapacity {
                        let now = DispatchTime.now().uptimeNanoseconds
                        let lastProbe = lastDiskProbeTime.load()
                        let shouldProbeDisk = lastProbe == 0
                            || now - lastProbe >= 250_000_000
                            || totalBytesWritten == totalBytesExpected
                        if shouldProbeDisk {
                            lastDiskProbeTime.store(now)
                            do {
                                guard let availableBytes = try diskSpaceProvider(diskProbeURL) else {
                                    diskSpaceBreach.store(
                                        LiveDiskSpaceBreach(availableBytes: nil)
                                    )
                                    cancellationController.cancel()
                                    return
                                }
                                if availableBytes <= liveDiskFloorBytes {
                                    diskSpaceBreach.store(
                                        LiveDiskSpaceBreach(availableBytes: availableBytes)
                                    )
                                    cancellationController.cancel()
                                    return
                                }
                            } catch {
                                diskSpaceBreach.store(LiveDiskSpaceBreach(availableBytes: nil))
                                cancellationController.cancel()
                                return
                            }
                        }
                    }

                    let now = DispatchTime.now().uptimeNanoseconds
                    let last = lastUpdateTime.load()
                    let elapsed = now - last
                    guard elapsed > 1_000_000_000 || totalBytesWritten == totalBytesExpected else { return }

                    let total = expectedBytes ?? totalBytesExpected
                    let progress = total > 0
                        ? Double(totalBytesWritten) / Double(total)
                        : 0.0
                    guard !updateInFlight.load() else { return }
                    // Advance the throttle clock only once a write is actually committed. Storing it
                    // above the in-flight guard meant a skipped tick still reset the clock, deferring
                    // the next progress write by an extra ~1s and making the progress bar choppy.
                    lastUpdateTime.store(now)
                    updateInFlight.store(true)
                    let db = self.database
                    Task {
                        defer { updateInFlight.store(false) }
                        guard !cancellationController.isCancelled else { return }
                        try? await db.updateDownloadTaskProgress(
                            id: id,
                            progress: min(progress, 0.99),
                            bytesWritten: totalBytesWritten,
                            totalBytes: total > 0 ? total : nil,
                            destinationPath: nil
                        )
                        self.notifyDownloadsChanged()
                    }
                    }, cancellationController)
                },
                onCancel: {
                    cancellationController.cancel()
                }
            )
        } catch {
            if let breach = diskSpaceBreach.load() {
                throw Self.diskSpaceError(for: breach, requiredBytes: liveDiskFloorBytes)
            }
            if exceededTransferLimit.load(), let maximumBytes = request.maximumBytes {
                throw DownloadTransferError.transferTooLarge(maximumBytes: maximumBytes, actualBytes: nil)
            }
            // URLSession can produce a new checkpoint on a transport failure.
            // Recovery-backed requests must never be serialized to disk.
            let failure = error as NSError
            if !isShuttingDown, !cancellationController.isCancelled,
               failure.domain == NSURLErrorDomain || failure.domain == "kCFErrorDomainCFNetwork",
               let data = (failure.userInfo[NSURLSessionDownloadTaskResumeData] as? Data) ?? request.resumeData,
               !data.isEmpty {
                let resumable = TransferRequest(
                    url: request.url, resumeData: data, requestHeaders: request.requestHeaders,
                    maximumBytes: request.maximumBytes, trustedServerOrigin: request.trustedServerOrigin
                )
                inMemoryReplayableRequestsByTaskID[id] = resumable
                if let task = try? await database.fetchDownloadTask(id: id), shouldPersistReplayableState(for: task) {
                    try? await persistSecureTransportState(resumable, id: id)
                }
            }
            throw error
        }
        if let breach = diskSpaceBreach.load() {
            try? fileManager.removeItem(at: downloadResult.0)
            throw Self.diskSpaceError(for: breach, requiredBytes: liveDiskFloorBytes)
        }
        let (tempURL, response) = downloadResult
        var shouldCleanupTempURL: URL? = tempURL
        defer {
            if let tempURL = shouldCleanupTempURL {
                try? fileManager.removeItem(at: tempURL)
            }
        }
        // Must carry the same exemption as the pre-flight and redirect checks: a self-hosted
        // origin that was allowed to start the transfer has to be allowed to finish it.
        try Self.validateSuccessfulDownloadResponse(
            response,
            trustedServerOrigin: request.trustedServerOrigin
        )
        let actualBytes = try fileSize(at: tempURL)
        if let maximumBytes = request.maximumBytes, actualBytes > maximumBytes {
            throw DownloadTransferError.transferTooLarge(maximumBytes: maximumBytes, actualBytes: actualBytes)
        }
        guard actualBytes > 0, expectedBytes == nil || expectedBytes == actualBytes else {
            throw DownloadTransferError.unexpectedFileSize
        }
        shouldCleanupTempURL = nil
        return tempURL
    }

    private func completeDownload(
        tempURL: URL,
        task: DownloadTask,
        id: String,
        generation: UInt64
    ) async throws {
        defer { try? fileManager.removeItem(at: tempURL) }

        guard generation == lifecycleGeneration, !isShuttingDown else {
            throw DownloadTransferError.managerShutDown
        }
        guard DownloadedMediaTypePolicy.allows(fileName: task.fileName) else {
            throw DownloadTransferError.unsupportedMediaType(task.fileName)
        }

        try ensureDownloadsDirectory()

        let destination = reservedDestinationURL(for: id, fileName: task.fileName)
        let finalBytes = max(0, (try? fileSize(at: tempURL)) ?? task.bytesWritten)
        let preCompletionBytes = finalBytes > 0 ? finalBytes : max(0, task.bytesWritten)

        try await database.updateDownloadTaskProgress(
            id: id,
            progress: 0.99,
            bytesWritten: preCompletionBytes,
            totalBytes: preCompletionBytes > 0 ? preCompletionBytes : task.totalBytes,
            destinationPath: destination.path
        )

        guard generation == lifecycleGeneration, !isShuttingDown else {
            throw DownloadTransferError.managerShutDown
        }

        do {
            try fileManager.moveItem(at: tempURL, to: destination)
        } catch {
            if var rollback = try? await database.fetchDownloadTask(id: id) {
                rollback.destinationPath = nil
                rollback.progress = 0
                rollback.bytesWritten = 0
                rollback.updatedAt = Date()
                try? await database.saveDownloadTask(rollback)
            }
            throw error
        }

        let completedBytes = max(0, (try? fileSize(at: destination)) ?? preCompletionBytes)

        try await database.completeDownloadTask(
            id: id,
            bytesWritten: completedBytes,
            totalBytes: completedBytes > 0 ? completedBytes : nil,
            destinationPath: destination.path
        )
        await forgetSecureTransportState(id: id)
        inMemoryReplayableRequestsByTaskID[id] = nil
        await cleanupRemoteTransferIfNeeded(for: task)
        notifyDownloadsChanged()
    }

    private func persistCancelledTransfer(id: String, fallbackTask: DownloadTask, resumeData: Data?) async {
        guard !isShuttingDown else {
            inMemoryReplayableRequestsByTaskID[id] = nil
            await forgetSecureTransportState(id: id)
            return
        }
        var updatedTask = (try? await database.fetchDownloadTask(id: id)) ?? fallbackTask
        updatedTask.status = pausingTaskIDs.contains(id) ? .paused : .cancelled
        updatedTask.errorMessage = nil
        let shouldPersistReplayableState = shouldPersistReplayableState(for: updatedTask)
        let persistedResumeData = shouldPersistReplayableState ? resumeData : nil
        let shouldCacheReplayState = shouldPersistReplayableState || !canRefreshTransfer
        let cachedResumeData = shouldCacheReplayState ? resumeData : nil
        updatedTask.resumeData = persistedResumeData
        if shouldPersistReplayableState {
            let fallbackRequest = inMemoryReplayableRequestsByTaskID[id]
            let fallbackURL = fallbackRequest?.url ?? fallbackTask.persistedStreamURL.flatMap(URL.init(string:))
            cacheReplayableTransferRequestIfNeeded(
                id: id,
                taskHasRecoveryContext: false,
                request: TransferRequest(
                    url: fallbackURL,
                    resumeData: cachedResumeData,
                    requestHeaders: fallbackRequest?.requestHeaders,
                    trustedServerOrigin: fallbackRequest?.trustedServerOrigin
                )
            )
        } else {
            let fallbackRequest = inMemoryReplayableRequestsByTaskID[id]
            let fallbackURL = shouldCacheReplayState
                ? (fallbackRequest?.url ?? fallbackTask.persistedStreamURL.flatMap(URL.init(string:)))
                : nil
            cacheReplayableTransferRequestIfNeeded(
                id: id,
                taskHasRecoveryContext: true,
                request: TransferRequest(
                    url: fallbackURL,
                    resumeData: cachedResumeData,
                    requestHeaders: fallbackRequest?.requestHeaders,
                    trustedServerOrigin: fallbackRequest?.trustedServerOrigin
                )
            )
        }
        updatedTask.updatedAt = Date()
        if shouldPersistReplayableState,
           let cachedRequest = inMemoryReplayableRequestsByTaskID[id] {
            try? await persistSecureTransportState(
                requestApplyingTransferLimit(
                    cachedRequest,
                    expectedBytes: updatedTask.expectedBytes ?? updatedTask.totalBytes
                ),
                id: id
            )
        }
        try? await database.saveDownloadTask(persistenceReadyTask(updatedTask))
        notifyDownloadsChanged()
    }

    private func cleanupRemoteTransferIfNeeded(for task: DownloadTask) async {
        guard let remoteTransferCleaner,
              let context = task.recoveryContext else {
            return
        }
        await remoteTransferCleaner(context)
    }

    private func normalizedRestartProgress(_ progress: Double, canResumePartially: Bool) -> Double {
        guard canResumePartially else {
            return 0
        }
        return min(max(progress, 0), 0.99)
    }

    private func normalizedRestartBytesWritten(_ bytesWritten: Int64, canResumePartially: Bool) -> Int64 {
        guard canResumePartially else {
            return 0
        }
        return max(0, bytesWritten)
    }

    private func requiredBytesToReserve(for task: DownloadTask, hasResumeData: Bool) -> Int64? {
        guard let expected = task.expectedBytes ?? task.totalBytes,
              expected > 0 else {
            return unknownSizeReservationBytes
        }

        let alreadyDownloaded = max(0, task.bytesWritten)
        if hasResumeData {
            return max(0, expected - alreadyDownloaded)
        }

        return expected
    }

    private var unknownSizeReservationBytes: Int64 {
        min(maximumTransferBytes, max(minimumFreeSpaceBufferBytes, Self.unknownSizeReservationFloorBytes))
    }

    private nonisolated static func diskSpaceError(
        for breach: LiveDiskSpaceBreach,
        requiredBytes: Int64
    ) -> DownloadTransferError {
        guard let availableBytes = breach.availableBytes else {
            return .diskSpaceUnavailable
        }
        return .insufficientDiskSpace(required: requiredBytes, available: availableBytes)
    }

    private func resumeDataToPersistOnCancellation(
        request: TransferRequest,
        fallbackTask: DownloadTask
    ) -> Data? {
        guard shouldPersistReplayableState(for: fallbackTask) else {
            return nil
        }
        if let resumeData = request.resumeData {
            return resumeData
        }
        guard request.url?.absoluteString == fallbackTask.persistedStreamURL else {
            return nil
        }
        return fallbackTask.resumeData
    }

    private static func validateSuccessfulDownloadResponse(
        _ response: URLResponse,
        trustedServerOrigin: URL? = nil
    ) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard DownloadRedirectPolicy.allowsDownloadURL(
            http.url,
            trustedServerOrigin: trustedServerOrigin
        ) else {
            throw DownloadTransferError.blockedFinalURL(http.url)
        }
        guard (200...299).contains(http.statusCode) else {
            throw DownloadTransferError.badHTTPStatus(http.statusCode)
        }
    }

    private static func isViableDownloadRequest(_ request: TransferRequest) -> Bool {
        guard request.url != nil || request.resumeData != nil else {
            return false
        }

        if request.resumeData != nil {
            return true
        }

        guard let url = request.url else {
            return true
        }

        if url.isFileURL {
            return true
        }

        guard let host = url.host, !host.isEmpty else {
            return false
        }
        return true
    }

    /// The reason a failed task stores and shows.
    nonisolated static func storedMessage(for error: Error) -> String { errorMessage(for: error) }

    private static func errorMessage(for error: Error) -> String {
        if let urlError = error as? URLError, urlError.code == .badURL {
            return badStreamURLMessage
        }

        return Self.displayErrorMessage(error.localizedDescription)
    }

    private static func displayErrorMessage(_ message: String) -> String {
        if message.hasPrefix("Unavailable for legal or regional reasons:") {
            return DebridError.unavailableForLegalReasons("").localizedDescription
        }
        if message.hasPrefix("HTTP "), message.contains(":"),
           let code = Int(message.dropFirst(5).prefix { $0 != ":" }), (100...599).contains(code) {
            return DebridError.httpError(code, "").localizedDescription
        }
        return IndexerLogSanitizer.displayText(message)
    }

    private func persistedRecoveryContext(for stream: StreamInfo) -> StreamRecoveryContext? {
        stream.recoveryContext?.enrichedForDownloadPersistence(
            fileName: stream.fileName,
            sizeBytes: stream.sizeBytes,
            debridService: stream.debridService
        )
    }

    private var canRefreshTransfer: Bool {
        streamRefresher != nil || linkRefresher != nil
    }

    private func refreshedTransfer(
        from context: StreamRecoveryContext,
        existingRequest: TransferRequest,
        expectedBytes: Int64?
    ) async throws -> RefreshedTransfer {
        var renewal = context
        renewal.reuseExistingTransferOnly = true
        if let streamRefresher {
            let stream = try await streamRefresher(renewal)
            guard let renewed = stream.recoveryContext,
                  renewed.effectiveResolutionAuthority == context.effectiveResolutionAuthority,
                  renewed.infoHash == context.infoHash,
                  renewed.torrentId == context.torrentId,
                  stream.debridService == context.resolvedDebridService,
                  stream.fileName == context.resolvedFileName,
                  renewed.resolvedDebridService == nil || renewed.resolvedDebridService == stream.debridService,
                  renewed.resolvedFileName == nil || renewed.resolvedFileName == stream.fileName,
                  renewed.resolvedFileSizeBytes == nil || renewed.resolvedFileSizeBytes == stream.sizeBytes,
                  context.resolvedFileSizeBytes == nil || stream.sizeBytes == context.resolvedFileSizeBytes,
                  expectedBytes == nil || stream.sizeBytes == expectedBytes else {
                throw DebridReadyTransferReference.unavailable
            }
            try ensureTransferSizeAllowed(stream.sizeBytes)
            let resolvedExpectedBytes = stream.sizeBytes ?? expectedBytes
            return RefreshedTransfer(
                request: TransferRequest(
                    url: stream.streamURL,
                    resumeData: nil,
                    requestHeaders: stream.requestHeaders ?? existingRequest.requestHeaders,
                    maximumBytes: transferByteLimit(expectedBytes: resolvedExpectedBytes),
                    trustedServerOrigin: stream.isTrustedConfiguredServerURL ? stream.streamURL : nil
                ),
                // Renewal borrows the transfer; it doesn't change ownership.
                recoveryContext: context.enrichedForDownloadPersistence(
                    fileName: stream.fileName, sizeBytes: resolvedExpectedBytes, debridService: stream.debridService
                )
            )
        }

        // The URL-only adapter cannot attest to a particular provider transfer.
        guard let linkRefresher, context.torrentId == nil else { throw URLError(.badURL) }
        return RefreshedTransfer(
            request: TransferRequest(
                url: try await linkRefresher(renewal),
                resumeData: nil,
                requestHeaders: existingRequest.requestHeaders,
                maximumBytes: transferByteLimit(expectedBytes: expectedBytes)
            ),
            recoveryContext: context
        )
    }

    private func taskReplacingRecoveryContext(
        _ task: DownloadTask,
        with refreshedContext: StreamRecoveryContext?,
        id: String
    ) async throws -> DownloadTask {
        guard task.id == id else { throw URLError(.cannotParseResponse) }
        guard let refreshedContext, refreshedContext != task.recoveryContext else { return task }
        var updated = task
        updated.recoveryContext = refreshedContext
        if updated.expectedBytes == nil, let size = refreshedContext.resolvedFileSizeBytes {
            updated.expectedBytes = size
            updated.totalBytes = size
        }
        updated.updatedAt = Date()
        try await database.saveDownloadTask(persistenceReadyTask(updated))
        return updated
    }

    private func requestApplyingTransferLimit(
        _ request: TransferRequest,
        expectedBytes: Int64?
    ) -> TransferRequest {
        TransferRequest(
            url: request.url,
            resumeData: request.resumeData,
            requestHeaders: request.requestHeaders,
            maximumBytes: transferByteLimit(expectedBytes: expectedBytes),
            trustedServerOrigin: request.trustedServerOrigin
        )
    }

    private func transferByteLimit(expectedBytes: Int64?) -> Int64 {
        guard let expectedBytes, expectedBytes > 0 else { return maximumTransferBytes }
        let proportionalTolerance = max(1, expectedBytes / 100)
        let tolerance = max(Self.declaredSizeToleranceFloorBytes, proportionalTolerance)
        let (declaredLimit, overflow) = expectedBytes.addingReportingOverflow(tolerance)
        return min(maximumTransferBytes, overflow ? Int64.max : declaredLimit)
    }

    private func ensureTransferSizeAllowed(_ expectedBytes: Int64?) throws {
        guard let expectedBytes, expectedBytes > 0 else { return }
        guard expectedBytes <= maximumTransferBytes else {
            throw DownloadTransferError.transferTooLarge(
                maximumBytes: maximumTransferBytes,
                actualBytes: expectedBytes
            )
        }
    }

    private func secureTransportKey(for id: String) -> String {
        "downloads.transport.\(id)"
    }

    private func persistSecureTransportState(_ request: TransferRequest, id: String) async throws {
        guard let secretStore else { return }
        let state = PersistedTransportState(
            urlString: request.url?.absoluteString,
            resumeDataBase64: request.resumeData?.base64EncodedString(),
            requestHeaders: request.requestHeaders
        )
        guard state.urlString != nil || state.resumeDataBase64 != nil || state.requestHeaders != nil else {
            try await secretStore.deleteSecret(for: secureTransportKey(for: id))
            return
        }
        let data = try JSONEncoder().encode(state)
        guard let encoded = String(data: data, encoding: .utf8) else {
            throw SecretStoreError.invalidSecretData
        }
        // A download that is used again keeps its new state: an old note must not delete it.
        try await database.clearPendingRemoval(secret: secureTransportKey(for: id))
        try await secretStore.setSecret(encoded, for: secureTransportKey(for: id))
    }

    private func secureTransportState(id: String) async throws -> TransferRequest? {
        guard let secretStore,
              let encoded = try await secretStore.getSecret(for: secureTransportKey(for: id)),
              let data = encoded.data(using: .utf8) else {
            return nil
        }
        let state = try JSONDecoder().decode(PersistedTransportState.self, from: data)
        let resumeData = state.resumeDataBase64.flatMap { Data(base64Encoded: $0) }
        guard state.resumeDataBase64 == nil || resumeData != nil else {
            throw SecretStoreError.invalidSecretData
        }
        return TransferRequest(
            url: state.urlString.flatMap(URL.init(string:)),
            resumeData: resumeData,
            requestHeaders: state.requestHeaders
        )
    }

    /// The link, headers and resume data of a download that no longer needs them. Never an error for the caller:
    /// what the keychain keeps is noted and deleted later.
    private func forgetSecureTransportState(id: String) async {
        guard let secretStore else { return }
        let key = secureTransportKey(for: id)
        try? await database.addPendingRemoval(secret: key)
        await database.finishRemoval(ofSecret: key, from: secretStore)
    }

    private func shouldPersistReplayableState(for stream: StreamInfo) -> Bool {
        stream.recoveryContext == nil
    }

    private func shouldPersistReplayableState(for task: DownloadTask) -> Bool {
        task.recoveryContext == nil
    }

    private func clearReplayableTransferStateIfNeeded(for task: DownloadTask, id: String) async {
        guard !shouldPersistReplayableState(for: task) else { return }
        await clearPersistedReplayableTransferState(id: id)
    }

    private func invalidateReplayableTransferState(id: String) async {
        inMemoryReplayableRequestsByTaskID[id] = nil
        await clearPersistedReplayableTransferState(id: id)
    }

    private func clearPersistedReplayableTransferState(id: String) async {
        try? await database.clearDownloadTaskReplayableTransportState(id: id)
        await forgetSecureTransportState(id: id)
    }

    private func finalizeIfDestinationAlreadyExists(_ task: DownloadTask, generation: UInt64) async -> Bool {
        guard !Task.isCancelled,
              !isShuttingDown,
              generation == lifecycleGeneration else { return false }
        guard let destination = managedDestinationURL(fromStoredPath: task.destinationPath,
                                                     expectedBytes: task.expectedBytes ?? task.totalBytes),
              fileManager.fileExists(atPath: destination.path) else {
            return false
        }

        let finalBytes = max(0, (try? fileSize(at: destination)) ?? task.bytesWritten)
        if let expectedBytes = task.expectedBytes ?? task.totalBytes, expectedBytes > 0, finalBytes != expectedBytes {
            return false
        }

        do {
            try await database.completeDownloadTask(
                id: task.id,
                bytesWritten: finalBytes,
                totalBytes: finalBytes > 0 ? finalBytes : task.totalBytes,
                destinationPath: destination.path
            )
        } catch {
            return false
        }
        guard !Task.isCancelled,
              !isShuttingDown,
              generation == lifecycleGeneration else { return false }
        await forgetSecureTransportState(id: task.id)
        inMemoryReplayableRequestsByTaskID[task.id] = nil
        await cleanupRemoteTransferIfNeeded(for: task)
        return true
    }

    private func persistenceReadyTask(_ task: DownloadTask) -> DownloadTask {
        // URLSession resume data can embed the original request URL and headers. Keep every
        // replayable transport detail out of SQLite; direct transfers use SecretStore instead.
        return task.redactedForRecoveryBackedPersistence
    }

    private func replayableTransferRequest(for task: DownloadTask) async throws -> TransferRequest {
        if task.recoveryContext != nil,
           canRefreshTransfer,
           task.resumeData != nil {
            return TransferRequest(
                url: nil,
                resumeData: nil,
                maximumBytes: transferByteLimit(expectedBytes: task.expectedBytes ?? task.totalBytes)
            )
        }

        let persistedURL = task.persistedStreamURL.flatMap(URL.init(string:))
        let persistedResumeData = task.resumeData

        if let inMemoryRequest = inMemoryReplayableRequestsByTaskID[task.id], let _ = task.recoveryContext, canRefreshTransfer {
            if let persistedURL = task.persistedStreamURL,
               inMemoryRequest.url?.absoluteString != persistedURL {
                return TransferRequest(
                    url: URL(string: persistedURL),
                    resumeData: inMemoryRequest.resumeData ?? persistedResumeData,
                    requestHeaders: inMemoryRequest.requestHeaders,
                    maximumBytes: transferByteLimit(expectedBytes: task.expectedBytes ?? task.totalBytes),
                    trustedServerOrigin: inMemoryRequest.trustedServerOrigin
                )
            }

            if task.status == .queued || task.status == .downloading || task.status == .resolving {
                return TransferRequest(
                    url: inMemoryRequest.url ?? persistedURL,
                    resumeData: inMemoryRequest.resumeData ?? persistedResumeData,
                    requestHeaders: inMemoryRequest.requestHeaders,
                    maximumBytes: transferByteLimit(expectedBytes: task.expectedBytes ?? task.totalBytes),
                    trustedServerOrigin: inMemoryRequest.trustedServerOrigin
                )
            }
        }

        if let inMemoryRequest = inMemoryReplayableRequestsByTaskID[task.id] {
            return TransferRequest(
                url: inMemoryRequest.url ?? persistedURL,
                resumeData: inMemoryRequest.resumeData ?? persistedResumeData,
                requestHeaders: inMemoryRequest.requestHeaders,
                maximumBytes: transferByteLimit(expectedBytes: task.expectedBytes ?? task.totalBytes),
                trustedServerOrigin: inMemoryRequest.trustedServerOrigin
            )
        }
        // Saved state that can't be read is an error, not "none": the callers write back what they get here.
        if let secureRequest = try await secureTransportState(id: task.id) {
            return requestApplyingTransferLimit(
                secureRequest,
                expectedBytes: task.expectedBytes ?? task.totalBytes
            )
        }
        return TransferRequest(
            url: persistedURL,
            resumeData: persistedResumeData,
            maximumBytes: transferByteLimit(expectedBytes: task.expectedBytes ?? task.totalBytes)
        )
    }

    private func cacheReplayableTransferRequestIfNeeded(id: String, taskHasRecoveryContext: Bool, request: TransferRequest) {
        if taskHasRecoveryContext && canRefreshTransfer && request.resumeData == nil {
            inMemoryReplayableRequestsByTaskID[id] = request.requestHeaders.map {
                TransferRequest(
                    url: nil,
                    resumeData: nil,
                    requestHeaders: $0,
                    maximumBytes: request.maximumBytes
                )
            }
            return
        }

        guard request.hasTransportState else {
            inMemoryReplayableRequestsByTaskID[id] = nil
            return
        }
        inMemoryReplayableRequestsByTaskID[id] = request
    }

    // MARK: - Default Performer (delegate-based URLSession)

    /// A transfer sends the headers of its own request and nothing a store of the app or an earlier
    /// response holds: no cookies, no saved credentials, no cache. One session per transfer, as before.
    private static func transferConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral.gated(.streaming)
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpMaximumConnectionsPerHost = 4    // limit per-host concurrency
        return configuration
    }

    private static func makeDefaultPerformer() -> DownloadPerformer {
        { request, progressHandler, cancellationController in
            let delegate = DownloadProgressDelegate(
                maximumBytes: request.maximumBytes,
                onProgress: progressHandler,
                trustedServerOrigin: request.trustedServerOrigin
            )
            let session = URLSession(configuration: transferConfiguration(), delegate: delegate, delegateQueue: nil)

            guard request.resumeData != nil || request.url != nil else {
                throw URLError(.badURL)
            }

            return try await withCheckedThrowingContinuation { continuation in
                let task: URLSessionDownloadTask
                if let resumeData = request.resumeData {
                    guard let url = request.url,
                          DownloadRedirectPolicy.allowsDownloadURL(
                            url,
                            trustedServerOrigin: request.trustedServerOrigin
                          ) else {
                        continuation.resume(throwing: DownloadTransferError.blockedRedirect(request.url))
                        return
                    }
                    task = session.downloadTask(withResumeData: resumeData)
                } else {
                    guard let url = request.url else {
                        continuation.resume(throwing: URLError(.badURL))
                        return
                    }
                    guard DownloadRedirectPolicy.allowsDownloadURL(
                        url,
                        trustedServerOrigin: request.trustedServerOrigin
                    ) else {
                        continuation.resume(throwing: DownloadTransferError.blockedRedirect(url))
                        return
                    }

                    var urlRequest = URLRequest(url: url)
                    for (name, value) in request.requestHeaders ?? [:] {
                        urlRequest.setValue(value, forHTTPHeaderField: name)
                    }
                    task = session.downloadTask(with: urlRequest)
                }
                delegate.setContinuation(continuation)
                cancellationController.register {
                    task.cancel(byProducingResumeData: { resumeData in
                        session.invalidateAndCancel()
                        if let resumeData, !resumeData.isEmpty {
                            delegate.resumeIfNeeded(throwing: DownloadTransferError.resumeDataProduced(resumeData))
                        } else {
                            delegate.resumeIfNeeded(throwing: CancellationError())
                        }
                    })
                }
                task.resume()
            }
        }
    }

    private static func defaultAvailableDiskSpace(at url: URL) throws -> Int64? {
        let targetDirectory = url.hasDirectoryPath ? url : url.deletingLastPathComponent()
        let existingDirectory = targetDirectory.path.isEmpty ? FileManager.default.temporaryDirectory : targetDirectory

        if let resourceValues = try? existingDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let capacity = resourceValues.volumeAvailableCapacityForImportantUsage,
           capacity > 0 {
            return capacity
        }

        if let resourceValues = try? existingDirectory.resourceValues(forKeys: [.volumeAvailableCapacityKey]),
           let capacity = resourceValues.volumeAvailableCapacity {
            return Int64(capacity)
        }

        let fileSystemAttributes = try FileManager.default.attributesOfFileSystem(forPath: existingDirectory.path)
        if let freeSize = fileSystemAttributes[.systemFreeSize] as? NSNumber {
            return freeSize.int64Value
        }
        return nil
    }

    // MARK: - Directory Helpers

    private func ensureDownloadsDirectory() throws {
        try fileManager.createDirectory(at: downloadsDirectory, withIntermediateDirectories: true)
    }

    private func reserveDestinationIfNeeded(for id: String, fileName: String) {
        guard reservedDestinationByTaskID[id] == nil else { return }

        let destination = uniqueDestinationURL(for: fileName)
        reservedDestinationByTaskID[id] = destination
        reservedDestinationPaths.insert(destination.path)
    }

    private func reservedDestinationURL(for id: String, fileName: String) -> URL {
        if let destination = reservedDestinationByTaskID[id] {
            return destination
        }

        let destination = uniqueDestinationURL(for: fileName)
        reservedDestinationByTaskID[id] = destination
        reservedDestinationPaths.insert(destination.path)
        return destination
    }

    private func releaseReservedDestination(for id: String) {
        guard let destination = reservedDestinationByTaskID.removeValue(forKey: id) else { return }
        reservedDestinationPaths.remove(destination.path)
    }

    private func isDestinationAvailable(_ candidate: URL) -> Bool {
        !reservedDestinationPaths.contains(candidate.path) && !fileManager.fileExists(atPath: candidate.path)
    }

    private func uniqueDestinationURL(for fileName: String) -> URL {
        let safeFileName = sanitizedFileName(fileName)
        let candidate = downloadsDirectory.appendingPathComponent(safeFileName, isDirectory: false)
        if isDestinationAvailable(candidate) {
            return candidate
        }

        let ext = candidate.pathExtension
        let base = candidate.deletingPathExtension().lastPathComponent
        var index = 1
        while true {
            let suffix = " (\(index))"
            let name = ext.isEmpty ? "\(base)\(suffix)" : "\(base)\(suffix).\(ext)"
            let next = downloadsDirectory.appendingPathComponent(name, isDirectory: false)
            if isDestinationAvailable(next) {
                return next
            }
            index += 1
        }
    }

    private func managedDestinationURL(fromStoredPath storedPath: String?, expectedBytes: Int64? = nil) -> URL? {
        DownloadPlaybackPolicy.managedDestination(fromStoredPath: storedPath, in: downloadsDirectory,
                                                  expectedBytes: expectedBytes)
    }

    private func sanitizedFileName(_ raw: String) -> String {
        let cleaned = raw.replacingOccurrences(
            of: "[^a-zA-Z0-9._ -]",
            with: "_",
            options: .regularExpression
        )
        let trimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = trimmed.drop { character in
            character == "." || character == "_" || character == " "
        }
        let safeName = String(normalized)
        if safeName.isEmpty || safeName == "." || safeName == ".." {
            return "download-\(UUID().uuidString).mp4"
        }
        return safeName
    }

    private func fileSize(at url: URL) throws -> Int64 {
        let values = try url.resourceValues(forKeys: [.fileSizeKey])
        return Int64(values.fileSize ?? 0)
    }

    private func ensureSufficientDiskSpace(
        requiredBytes: Int64?,
        forTaskID id: String?,
        requiresMeasurableCapacity: Bool = false
    ) throws {
        let normalizedRequiredBytes = max(0, requiredBytes ?? 0)
        guard normalizedRequiredBytes > 0 || minimumFreeSpaceBufferBytes > 0 else { return }

        try ensureDownloadsDirectory()
        guard let availableBytes = try availableDiskSpace(downloadsDirectory) else {
            if requiresMeasurableCapacity {
                throw DownloadTransferError.diskSpaceUnavailable
            }
            return
        }

        let reservedBytes = reservedExpectedBytesByTaskID.reduce(into: Int64(0)) { total, entry in
            guard entry.key != id else { return }
            let (sum, overflow) = total.addingReportingOverflow(entry.value)
            total = overflow ? Int64.max : sum
        }
        let effectiveAvailableBytes: Int64
        if availableBytes <= 0 || reservedBytes >= availableBytes {
            effectiveAvailableBytes = 0
        } else {
            effectiveAvailableBytes = availableBytes - reservedBytes
        }
        let (requiredWithBuffer, overflow) = normalizedRequiredBytes.addingReportingOverflow(minimumFreeSpaceBufferBytes)
        let totalRequiredBytes = overflow ? Int64.max : requiredWithBuffer
        guard effectiveAvailableBytes >= totalRequiredBytes else {
            throw DownloadTransferError.insufficientDiskSpace(
                required: totalRequiredBytes,
                available: effectiveAvailableBytes
            )
        }
    }

    private func maybeStartQueuedJobs() async {
        guard !isShuttingDown else { return }
        guard retryPreparationDepth == 0 else { return }
        guard removalBatchDepth == 0 else {
            shouldRescheduleQueuedJobs = true
            return
        }

        guard !isSchedulingQueuedJobs else {
            shouldRescheduleQueuedJobs = true
            return
        }

        guard jobs.count < maxConcurrentTransfers else {
            return
        }

        isSchedulingQueuedJobs = true
        let retryGeneration = retryPreparationGeneration
        defer {
            isSchedulingQueuedJobs = false

            if shouldRescheduleQueuedJobs {
                shouldRescheduleQueuedJobs = false
                Task { await self.maybeStartQueuedJobs() }
            }
        }

        guard let tasks = try? await database.fetchDownloadTasks() else {
            return
        }
        guard retryPreparationDepth == 0,
              retryGeneration == retryPreparationGeneration else {
            shouldRescheduleQueuedJobs = true
            return
        }

        let activeIDs = Set(jobs.keys).union(cancellingTaskIDs)
        let queued = tasks
            .filter { $0.status == .queued && !activeIDs.contains($0.id) }
            .sorted { lhs, rhs in
                if lhs.createdAt == rhs.createdAt {
                    return lhs.id < rhs.id
                }
                return lhs.createdAt < rhs.createdAt
            }

        let availableSlots = maxConcurrentTransfers - jobs.count
        guard availableSlots > 0 else { return }

        for task in queued.prefix(availableSlots) {
            guard let currentTask = try? await database.fetchDownloadTask(id: task.id),
                  currentTask.status == .queued else {
                continue
            }
            guard retryPreparationDepth == 0,
                  retryGeneration == retryPreparationGeneration else {
                shouldRescheduleQueuedJobs = true
                return
            }

            let wasClaimed = (try? await database.claimDownloadTaskForDownloadStart(id: task.id)) ?? false
            guard wasClaimed else {
                continue
            }

            guard startJob(for: task.id) else { continue }
        }
    }

    nonisolated private func notifyDownloadsChanged() {
        Task { @MainActor in
            NotificationCenter.default.post(name: .downloadsDidChange, object: nil)
        }
    }
}

// MARK: - Download Progress Delegate

/// Bridges `URLSessionDownloadDelegate` callbacks into the async performer closure.
private final class DownloadProgressDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let onProgress: @Sendable (Int64, Int64, Int64) -> Void
    private let maximumBytes: Int64?
    /// Same-origin exemption for a user-configured server, or nil for ordinary public hosts.
    private let trustedServerOrigin: URL?

    private let lock = NSLock()
    private var continuation: CheckedContinuation<(URL, URLResponse), any Error>?
    private var didRejectOversizedTransfer = false

    init(
        maximumBytes: Int64?,
        onProgress: @escaping @Sendable (Int64, Int64, Int64) -> Void,
        trustedServerOrigin: URL? = nil
    ) {
        self.maximumBytes = maximumBytes
        self.onProgress = onProgress
        self.trustedServerOrigin = trustedServerOrigin
    }

    func setContinuation(_ continuation: CheckedContinuation<(URL, URLResponse), any Error>) {
        lock.lock()
        self.continuation = continuation
        lock.unlock()
    }

    func resumeIfNeeded(returning value: (URL, URLResponse)) {
        let continuation = takeContinuation()
        continuation?.resume(returning: value)
    }

    func resumeIfNeeded(throwing error: any Error) {
        let continuation = takeContinuation()
        continuation?.resume(throwing: error)
    }

    private func takeContinuation() -> CheckedContinuation<(URL, URLResponse), any Error>? {
        lock.lock()
        defer { lock.unlock() }
        let continuation = continuation
        self.continuation = nil
        return continuation
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard DownloadRedirectPolicy.allowsRedirect(
            to: request,
            trustedServerOrigin: trustedServerOrigin
        ) else {
            completionHandler(nil)
            task.cancel()
            resumeIfNeeded(throwing: DownloadTransferError.blockedRedirect(request.url))
            session.invalidateAndCancel()
            return
        }

        completionHandler(request)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        if let maximumBytes, totalBytesWritten > maximumBytes {
            lock.lock()
            let shouldReject = !didRejectOversizedTransfer
            didRejectOversizedTransfer = true
            lock.unlock()
            if shouldReject {
                downloadTask.cancel()
                resumeIfNeeded(throwing: DownloadTransferError.transferTooLarge(
                    maximumBytes: maximumBytes,
                    actualBytes: totalBytesWritten
                ))
                session.invalidateAndCancel()
            }
            return
        }
        onProgress(bytesWritten, totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        if let maximumBytes,
           let fileSize = try? location.resourceValues(forKeys: [.fileSizeKey]).fileSize,
           Int64(fileSize) > maximumBytes {
            resumeIfNeeded(throwing: DownloadTransferError.transferTooLarge(
                maximumBytes: maximumBytes,
                actualBytes: Int64(fileSize)
            ))
            session.invalidateAndCancel()
            return
        }
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + "-" + location.lastPathComponent)
        do {
            try FileManager.default.moveItem(at: location, to: tmp)
            resumeIfNeeded(returning: (tmp, downloadTask.response ?? URLResponse()))
        } catch {
            resumeIfNeeded(throwing: error)
        }
        session.finishTasksAndInvalidate()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        if let error {
            resumeIfNeeded(throwing: error)
        }
        session.finishTasksAndInvalidate()
    }
}

// MARK: - Atomic helper (lock-based access)

private final class ManagedAtomic<Value>: @unchecked Sendable {
    private var _value: Value
    private let lock = NSLock()

    init(_ value: Value) {
        _value = value
    }

    func load(ordering: Void = ()) -> Value {
        lock.lock()
        defer { lock.unlock() }
        return _value
    }

    func store(_ value: Value, ordering: Void = ()) {
        lock.lock()
        defer { lock.unlock() }
        _value = value
    }
}
