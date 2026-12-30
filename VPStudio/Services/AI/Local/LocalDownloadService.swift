import Foundation
import CryptoKit
import Hub
import os

/// Actor managing HuggingFace model downloads with resume, integrity checks, and stall detection.
actor LocalDownloadService {
    typealias SnapshotDownloader = @Sendable (
        _ repo: String,
        _ revision: String,
        _ limits: LocalModelSnapshotLimits,
        _ progressHandler: @escaping @Sendable (Progress) -> Void
    ) async throws -> URL
    typealias RevisionResolver = @Sendable (_ repo: String, _ revision: String) async throws -> String
    typealias DiskSpaceProvider = @Sendable (URL) -> Int64?

    private let catalogStore: LocalModelCatalogStore
    private let snapshotDownloader: SnapshotDownloader
    private let revisionResolver: RevisionResolver
    private let diskSpaceProvider: DiskSpaceProvider?
    private let fileManager: FileManager
    private let appSupportDirectory: URL?
    private let cachesDirectory: URL?
    private let allowsDownloads: Bool
    private let logger = Logger(subsystem: "com.vpstudio", category: "local-download")

    private var activeTask: Task<Void, Never>?
    private var activeModelID: String?
    private var activeTaskToken: UUID?
    private var lifecycleGeneration: UInt64 = 0
    private var isShuttingDown = false

    init(
        catalogStore: LocalModelCatalogStore,
        fileManager: FileManager = .default,
        appSupportDirectory: URL? = nil,
        cachesDirectory: URL? = nil,
        diskSpaceProvider: DiskSpaceProvider? = nil,
        allowsDownloads: Bool = LocalCoreMLReleasePolicy.isAvailable
    ) {
        self.catalogStore = catalogStore
        self.snapshotDownloader = Self.defaultSnapshotDownloader
        self.revisionResolver = Self.defaultRevisionResolver
        self.diskSpaceProvider = diskSpaceProvider
        self.fileManager = fileManager
        self.appSupportDirectory = appSupportDirectory
        self.cachesDirectory = cachesDirectory
        self.allowsDownloads = allowsDownloads
    }

    init(
        catalogStore: LocalModelCatalogStore,
        snapshotDownloader: @escaping SnapshotDownloader,
        revisionResolver: @escaping RevisionResolver = LocalDownloadService.defaultRevisionResolver,
        fileManager: FileManager = .default,
        appSupportDirectory: URL? = nil,
        cachesDirectory: URL? = nil,
        diskSpaceProvider: DiskSpaceProvider? = nil,
        allowsDownloads: Bool = LocalCoreMLReleasePolicy.isAvailable
    ) {
        self.catalogStore = catalogStore
        self.snapshotDownloader = snapshotDownloader
        self.revisionResolver = revisionResolver
        self.diskSpaceProvider = diskSpaceProvider
        self.fileManager = fileManager
        self.appSupportDirectory = appSupportDirectory
        self.cachesDirectory = cachesDirectory
        self.allowsDownloads = allowsDownloads
    }

    // MARK: - Models Directory

    static var modelsDirectory: URL {
        modelsDirectoryURL()
    }

    static func modelsDirectoryURL(
        fileManager: FileManager = .default,
        appSupportDirectory: URL? = nil
    ) -> URL {
        let appSupport = appSupportDirectory
            ?? fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        return appSupport.appendingPathComponent("VPStudio/Models", isDirectory: true)
    }

    static func hubCacheRootDirectoryURL(
        fileManager: FileManager = .default,
        cachesDirectory: URL? = nil
    ) -> URL? {
        (cachesDirectory ?? fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first)?
            .appendingPathComponent("huggingface/hub", isDirectory: true)
    }

    static func hubCacheDirectoryURL(
        for repo: String,
        fileManager: FileManager = .default,
        cachesDirectory: URL? = nil
    ) -> URL? {
        hubCacheRootDirectoryURL(fileManager: fileManager, cachesDirectory: cachesDirectory)?
            .appendingPathComponent("models--\(repo.replacingOccurrences(of: "/", with: "--"))")
    }

    // MARK: - Download

    func downloadModel(id: String) async {
        guard allowsDownloads else {
            logger.notice("On-device model downloads are unavailable in this release")
            return
        }
        guard !isShuttingDown else { return }
        let generation = lifecycleGeneration

        guard self.activeTask == nil else {
            self.logger.warning("Download already in progress for \(self.activeModelID ?? "unknown")")
            return
        }

        guard let model = try? await catalogStore.model(id: id) else {
            logger.error("Model not found in catalog: \(id)")
            return
        }
        guard isCurrentLifecycle(generation) else { return }

        let repo = model.huggingFaceRepo.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !repo.isEmpty else {
            logger.error("Refusing to download local model \(id): Hugging Face repo is blank")
            if isCurrentLifecycle(generation) {
                try? await catalogStore.updateStatus(id: id, to: .failed)
            }
            return
        }
        guard Self.permitsRemoteSnapshotDownload(model) else {
            logger.error("Refusing to download local model \(id): mutable revision requires a valid catalog checksum")
            if isCurrentLifecycle(generation) {
                try? await catalogStore.updateStatus(id: id, to: .failed)
            }
            return
        }
        let revision: String
        do {
            revision = try await resolveImmutableRevision(for: model, repo: repo, generation: generation)
        } catch {
            guard isCurrentLifecycle(generation) else { return }
            let reason = IndexerLogSanitizer.redactedErrorMessage(error)
            logger.error("Refusing to download local model \(id): \(reason)")
            try? await catalogStore.updateStatus(id: id, to: .failed)
            return
        }
        guard isCurrentLifecycle(generation) else { return }

        // Preflight: check disk space
        let maximumSnapshotBytes = Self.maximumSnapshotBytes(forDiskSizeMB: model.diskSizeMB)
        let snapshotLimits = LocalModelSnapshotLimits(
            maximumBytes: maximumSnapshotBytes,
            maximumFileCount: Self.maximumSnapshotFileCount(expectedFileCount: model.expectedFileCount)
        )
        let requiredBytes = Self.requiredFreeDiskBytes(maximumSnapshotBytes: maximumSnapshotBytes)
        if let available = diskSpaceAvailable(), available < requiredBytes {
            logger.error("Insufficient disk space for the bounded model snapshot and safety reserve")
            if isCurrentLifecycle(generation) {
                try? await catalogStore.updateStatus(id: id, to: .failed)
            }
            return
        }

        guard isCurrentLifecycle(generation) else { return }
        activeModelID = id
        let taskToken = UUID()
        activeTaskToken = taskToken
        try? await catalogStore.updateStatus(id: id, to: .downloading)
        guard isActiveDownload(token: taskToken, generation: generation) else { return }
        await postDidChange() // Notify UI immediately so status shows "downloading"
        guard isActiveDownload(token: taskToken, generation: generation) else { return }

        let catalogStore = self.catalogStore
        let throttle = ProgressNotifyThrottle()
        let expectedChecksum = model.checksumSHA256

        let task = Task {
            do {
                try Task.checkCancellation()

                // Download model snapshot from HuggingFace Hub
                let localDir = try await self.snapshotDownloader(
                    repo,
                    revision,
                    snapshotLimits,
                    { progress in
                        Task {
                            // Drop writes from a download that was cancelled or superseded
                            // (cancelDownload/deleteModel nil out activeTaskToken), so a stale
                            // tick can't resurrect cancelled progress or regress the percentage.
                            guard await self.isActiveDownload(token: taskToken, generation: generation) else { return }
                            try? await catalogStore.updateProgress(
                                id: id,
                                progress: progress.fractionCompleted,
                                downloadedBytes: Int64(progress.completedUnitCount),
                                totalBytes: Int64(progress.totalUnitCount)
                            )
                            if await throttle.shouldNotify() {
                                await MainActor.run {
                                    NotificationCenter.default.post(name: .localModelsDidChange, object: nil)
                                }
                            }
                        }
                    }
                )

                guard self.isActiveDownload(token: taskToken, generation: generation) else {
                    throw CancellationError()
                }

                try LocalModelSnapshotIntegrity.verifySnapshotSize(
                    at: localDir,
                    maximumBytes: maximumSnapshotBytes,
                    maximumFileCount: snapshotLimits.maximumFileCount,
                    fileManager: self.fileManager
                )
                try LocalModelSnapshotIntegrity.verifySnapshot(
                    at: localDir,
                    expectedSHA256: expectedChecksum,
                    maximumFileCount: snapshotLimits.maximumFileCount,
                    fileManager: self.fileManager
                )
                guard self.isActiveDownload(token: taskToken, generation: generation) else {
                    throw CancellationError()
                }
                try await catalogStore.updateStatus(id: id, to: .downloaded, localPath: localDir.path)
                guard self.isActiveDownload(token: taskToken, generation: generation) else { return }
                self.clearActiveTaskIfCurrent(token: taskToken, modelID: id)
                await self.postDidChange()
            } catch is CancellationError {
                guard self.isActiveDownload(token: taskToken, generation: generation) else { return }
                try? await catalogStore.resetToAvailable(id: id)
                guard self.isActiveDownload(token: taskToken, generation: generation) else { return }
                self.clearActiveTaskIfCurrent(token: taskToken, modelID: id)
                await self.postDidChange()
            } catch {
                guard self.isActiveDownload(token: taskToken, generation: generation) else { return }
                if LocalModelSnapshotIntegrity.requiresCleanup(after: error) {
                    self.removeSnapshotArtifacts(for: repo)
                }
                try? await catalogStore.updateStatus(id: id, to: .failed)
                guard self.isActiveDownload(token: taskToken, generation: generation) else { return }
                self.clearActiveTaskIfCurrent(token: taskToken, modelID: id)
                await self.postDidChange()
            }
        }
        activeTask = task
    }

    /// True while `token` is still the in-flight download's token. Progress callbacks that
    /// fire after the download was cancelled or superseded (which nil out `activeTaskToken`)
    /// use this to drop stale writes.
    func isActiveToken(_ token: UUID) -> Bool {
        activeTaskToken == token
    }

    private func isCurrentLifecycle(_ generation: UInt64) -> Bool {
        !isShuttingDown && lifecycleGeneration == generation
    }

    private func isActiveDownload(token: UUID, generation: UInt64) -> Bool {
        isCurrentLifecycle(generation) && activeTaskToken == token
    }

    // MARK: - Cancel

    func cancelDownload(id: String) async {
        guard activeModelID == id else { return }
        let task = activeTask
        activeTaskToken = nil
        task?.cancel()
        await task?.value

        guard !isShuttingDown else { return }
        activeTask = nil
        activeModelID = nil
        try? await catalogStore.resetToAvailable(id: id)
        guard !isShuttingDown else { return }
        await postDidChange()
    }

    /// Invalidates all in-flight download callbacks, cancels the active snapshot,
    /// and waits for its task to return. Unlike user cancellation this deliberately
    /// performs no catalog write: reset owns the durable state transition.
    func shutdownAndAwaitActiveDownload() async {
        if !isShuttingDown {
            isShuttingDown = true
            lifecycleGeneration &+= 1
        }

        let task = activeTask
        activeTaskToken = nil
        activeModelID = nil
        activeTask = nil
        task?.cancel()
        await task?.value
    }

    // MARK: - Delete

    func deleteModel(id: String) async {
        // Cancel if actively downloading
        if activeModelID == id {
            await cancelDownload(id: id)
        }

        let model = try? await catalogStore.model(id: id)

        // Remove files
        let modelDir = Self.modelsDirectoryURL(
            fileManager: fileManager,
            appSupportDirectory: appSupportDirectory
        ).appendingPathComponent(
            id.replacingOccurrences(of: "/", with: "_"),
            isDirectory: true
        )
        try? fileManager.removeItem(at: modelDir)

        // Also clean up MLXLLM's default cache location
        let repo = model?.huggingFaceRepo ?? id
        if let repoDir = Self.hubCacheDirectoryURL(
            for: repo,
            fileManager: fileManager,
            cachesDirectory: cachesDirectory
        ) {
            try? fileManager.removeItem(at: repoDir)
        }

        try? await catalogStore.resetToAvailable(id: id)
        await postDidChange()
    }

    // MARK: - Helpers

    private func diskSpaceAvailable() -> Int64? {
        let url = Self.modelsDirectoryURL(
            fileManager: fileManager,
            appSupportDirectory: appSupportDirectory
        )
        try? fileManager.createDirectory(at: url, withIntermediateDirectories: true)
        if let diskSpaceProvider {
            return diskSpaceProvider(url)
        }
        if let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let capacity = values.volumeAvailableCapacityForImportantUsage,
           capacity > 0 {
            return capacity
        }
        if let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityKey]),
           let capacity = values.volumeAvailableCapacity {
            return Int64(capacity)
        }
        return nil
    }

    private static func hubCacheDirectory(for repo: String) -> URL? {
        hubCacheDirectoryURL(for: repo)
    }

    private func postDidChange() async {
        await MainActor.run {
            NotificationCenter.default.post(name: .localModelsDidChange, object: nil)
        }
    }

    private func resolveImmutableRevision(
        for model: LocalModelDescriptor,
        repo: String,
        generation: UInt64
    ) async throws -> String {
        if let immutableRevision = LocalModelRevisionPolicy.normalizedImmutableRevision(model.revision) {
            return immutableRevision
        }

        let requestedRevision = model.revision.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !requestedRevision.isEmpty else {
            throw LocalModelDownloadPreflightError.blankRevision
        }

        let resolvedRevision = try await revisionResolver(repo, requestedRevision)
        guard let immutableRevision = LocalModelRevisionPolicy.normalizedImmutableRevision(resolvedRevision) else {
            throw LocalModelDownloadPreflightError.mutableRevision(requestedRevision)
        }

        guard isCurrentLifecycle(generation) else { throw CancellationError() }
        try await catalogStore.updateRevision(id: model.id, to: immutableRevision)
        return immutableRevision
    }

    private static func maximumSnapshotBytes(forDiskSizeMB diskSizeMB: Int) -> Int64 {
        let megabytes = Int64(max(1, diskSizeMB))
        let (expectedBytes, overflowed) = megabytes.multipliedReportingOverflow(by: 1_048_576)
        guard !overflowed else { return Int64.max }
        let tolerance = max(Int64(64 * 1_048_576), expectedBytes / 5)
        let (maximumBytes, additionOverflowed) = expectedBytes.addingReportingOverflow(tolerance)
        return additionOverflowed ? Int64.max : maximumBytes
    }

    static func maximumSnapshotFileCount(expectedFileCount: Int) -> Int {
        let expected = min(512, max(1, expectedFileCount))
        let tolerance = max(16, expected)
        return min(512, expected + tolerance)
    }

    private static func requiredFreeDiskBytes(maximumSnapshotBytes: Int64) -> Int64 {
        let reserve = Int64(256 * 1_048_576)
        let (required, overflowed) = maximumSnapshotBytes.addingReportingOverflow(reserve)
        return overflowed ? Int64.max : required
    }

    static func permitsRemoteSnapshotDownload(_ model: LocalModelDescriptor) -> Bool {
        if LocalModelRevisionPolicy.normalizedImmutableRevision(model.revision) != nil {
            return true
        }
        return LocalModelSnapshotIntegrity.normalizedSHA256(model.checksumSHA256) != nil
    }

    private func clearActiveTaskIfCurrent(token: UUID, modelID: String) {
        guard activeTaskToken == token, activeModelID == modelID else { return }
        activeTask = nil
        activeModelID = nil
        activeTaskToken = nil
    }

    private static func defaultSnapshotDownloader(
        repo: String,
        revision: String,
        limits: LocalModelSnapshotLimits,
        progressHandler: @escaping @Sendable (Progress) -> Void
    ) async throws -> URL {
        let hubRepo = Hub.Repo(id: repo)
        let hub = HubApi.shared
        let patterns = LocalModelDownloader.snapshotMatchingPatterns + ["*.safetensors"]
        let filenames = try await defaultSnapshotFilenames(
            repo: repo,
            revision: revision,
            limits: limits
        )

        var remoteBytes: Int64 = 0
        for filename in filenames {
            try Task.checkCancellation()
            let metadataURL = try LocalModelRemoteSnapshotPolicy.fileURL(
                repo: repo,
                revision: revision,
                relativeFilename: filename
            )
            let metadata = try await hub.getFileMetadata(url: metadataURL)
            try LocalModelRemoteSnapshotPolicy.accumulate(
                metadataSize: metadata.size,
                commitHash: metadata.commitHash,
                expectedRevision: revision,
                totalBytes: &remoteBytes,
                limits: limits
            )
        }

        let destination = hub.localRepoLocation(hubRepo)
        return try await withThrowingTaskGroup(of: URL.self) { group in
            group.addTask {
                let downloadRepo = Hub.Repo(id: repo)
                return try await hub.snapshot(
                    from: downloadRepo,
                    revision: revision,
                    matching: patterns,
                    progressHandler: progressHandler
                )
            }
            group.addTask {
                try await monitorSnapshotTransfer(at: destination, limits: limits)
                throw LocalModelDownloadPreflightError.snapshotTransferFailed
            }

            do {
                guard let result = try await group.next() else {
                    throw LocalModelDownloadPreflightError.snapshotTransferFailed
                }
                group.cancelAll()
                return result
            } catch {
                group.cancelAll()
                throw error
            }
        }
    }

    /// Fetches the immutable revision manifest through the app's bounded transport
    /// before handing the same commit to Hub. This prevents a malicious repository
    /// from making `HubApi.getFilenames` materialize an unbounded siblings response
    /// before the file-count control can run.
    private static func defaultSnapshotFilenames(
        repo: String,
        revision: String,
        limits: LocalModelSnapshotLimits
    ) async throws -> [String] {
        guard let url = HuggingFaceRevisionAPI.modelRevisionURL(repo: repo, revision: revision) else {
            throw LocalModelDownloadPreflightError.invalidRevisionURL
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await BoundedHTTPResponseLoader.data(
                from: url,
                session: .shared,
                redirectPolicy: .sameOrigin,
                isolatesSensitiveRequest: true,
                maximumBytes: LocalModelRemoteSnapshotPolicy.maximumManifestBytes
            )
        } catch {
            throw LocalModelDownloadPreflightError.snapshotManifestUnavailable
        }
        guard let httpResponse = response as? HTTPURLResponse,
              (200..<300).contains(httpResponse.statusCode) else {
            throw LocalModelDownloadPreflightError.snapshotManifestUnavailable
        }
        return try LocalModelRemoteSnapshotPolicy.approvedFilenames(
            fromManifest: data,
            expectedRevision: revision,
            limits: limits
        )
    }

    /// Enforces the byte and inode budgets while Hub is still writing. Metadata
    /// preflight avoids ordinary oversize transfers; this live check remains the
    /// independent control when a server lies about Content-Length/LFS size.
    static func monitorSnapshotTransfer(
        at destination: URL,
        limits: LocalModelSnapshotLimits,
        pollInterval: Duration = .milliseconds(125),
        fileManager: FileManager = .default
    ) async throws {
        while true {
            try Task.checkCancellation()
            try LocalModelSnapshotIntegrity.verifySnapshotSize(
                at: destination,
                maximumBytes: limits.maximumBytes,
                maximumFileCount: limits.maximumFileCount,
                fileManager: fileManager
            )
            try await Task.sleep(for: pollInterval)
        }
    }

    private func removeSnapshotArtifacts(for repo: String) {
        let hubDestination = HubApi.shared.localRepoLocation(Hub.Repo(id: repo))
        try? fileManager.removeItem(at: hubDestination)
        if let legacyCache = Self.hubCacheDirectoryURL(
            for: repo,
            fileManager: fileManager,
            cachesDirectory: cachesDirectory
        ), legacyCache.standardizedFileURL != hubDestination.standardizedFileURL {
            try? fileManager.removeItem(at: legacyCache)
        }
    }

    private static func defaultRevisionResolver(repo: String, revision: String) async throws -> String {
        guard let url = HuggingFaceRevisionAPI.modelRevisionURL(repo: repo, revision: revision) else {
            throw LocalModelDownloadPreflightError.invalidRevisionURL
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await BoundedHTTPResponseLoader.data(
                from: url,
                session: .shared,
                redirectPolicy: .sameOrigin,
                isolatesSensitiveRequest: true,
                maximumBytes: HTTPResponseBudget.modelRevisionMetadata
            )
        } catch is BoundedHTTPResponseError {
            throw LocalModelDownloadPreflightError.revisionResolutionFailed
        }
        guard let httpResponse = response as? HTTPURLResponse,
              (200..<300).contains(httpResponse.statusCode) else {
            throw LocalModelDownloadPreflightError.revisionResolutionFailed
        }

        let payload = try JSONDecoder().decode(HuggingFaceRevisionAPI.Response.self, from: data)
        return payload.sha
    }

#if DEBUG
    func activeDownloadStateForTesting() -> (modelID: String?, token: UUID?) {
        (activeModelID, activeTaskToken)
    }

    func clearActiveTaskIfCurrentForTesting(token: UUID, modelID: String) {
        clearActiveTaskIfCurrent(token: token, modelID: modelID)
    }
#endif
}

// MARK: - Revision and Integrity Guards

enum LocalModelRevisionPolicy {
    private static let fullGitSHARegex = SensitiveURLQueryPolicy.regularExpression(pattern: #"^[0-9a-fA-F]{40}$"#)

    static func normalizedImmutableRevision(_ revision: String) -> String? {
        let trimmed = revision.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let fullGitSHARegex else { return nil }
        let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        guard fullGitSHARegex.firstMatch(in: trimmed, range: range) != nil else { return nil }
        return trimmed.lowercased()
    }
}

struct LocalModelSnapshotLimits: Sendable, Equatable {
    let maximumBytes: Int64
    let maximumFileCount: Int
}

enum LocalModelRemoteSnapshotPolicy {
    static let maximumManifestBytes = 1 * 1_048_576
    private static let maximumRelativePathBytes = 4_096
    private static let maximumPathComponentBytes = 255

    private struct Manifest: Decodable {
        struct Sibling: Decodable {
            let rfilename: String
        }

        let sha: String
        let siblings: [Sibling]
    }

    static func approvedFilenames(
        fromManifest data: Data,
        expectedRevision: String,
        limits: LocalModelSnapshotLimits
    ) throws -> [String] {
        let manifest: Manifest
        do {
            manifest = try JSONDecoder().decode(Manifest.self, from: data)
        } catch {
            throw LocalModelDownloadPreflightError.snapshotManifestUnavailable
        }
        guard LocalModelRevisionPolicy.normalizedImmutableRevision(manifest.sha)
                == LocalModelRevisionPolicy.normalizedImmutableRevision(expectedRevision) else {
            throw LocalModelDownloadPreflightError.snapshotCommitMismatch
        }

        let filenames = manifest.siblings
            .map(\.rfilename)
            .filter(isApprovedArtifactPath)
        try validateFilenames(filenames, limits: limits)
        return filenames
    }

    static func validateFilenames(
        _ filenames: [String],
        limits: LocalModelSnapshotLimits
    ) throws {
        guard !filenames.isEmpty else {
            throw LocalModelDownloadPreflightError.emptySnapshot
        }
        guard filenames.count <= limits.maximumFileCount else {
            throw LocalModelDownloadPreflightError.snapshotFileCountExceeded(
                limit: limits.maximumFileCount,
                actual: filenames.count
            )
        }

        var uniqueFilenames: Set<String> = []
        for filename in filenames {
            try validateRelativePath(filename)
            guard uniqueFilenames.insert(filename).inserted else {
                throw LocalModelDownloadPreflightError.unsafeSnapshotPath(filename)
            }
        }
    }

    static func fileURL(
        repo: String,
        revision: String,
        relativeFilename: String
    ) throws -> URL {
        guard LocalModelRevisionPolicy.normalizedImmutableRevision(revision) != nil else {
            throw LocalModelDownloadPreflightError.mutableRevision(revision)
        }
        let repoComponents = repo.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard repoComponents.count == 2 else {
            throw LocalModelDownloadPreflightError.invalidRepository
        }
        for component in repoComponents {
            try validatePathComponent(component, originalPath: repo)
        }
        try validateRelativePath(relativeFilename)

        var url = URL(string: "https://huggingface.co")!
        for component in repoComponents {
            url.appendPathComponent(component, isDirectory: true)
        }
        url.appendPathComponent("resolve", isDirectory: true)
        url.appendPathComponent(revision, isDirectory: true)
        for component in relativeFilename.split(separator: "/", omittingEmptySubsequences: false) {
            url.appendPathComponent(String(component), isDirectory: false)
        }
        return url
    }

    static func accumulate(
        metadataSize: Int?,
        commitHash: String?,
        expectedRevision: String,
        totalBytes: inout Int64,
        limits: LocalModelSnapshotLimits
    ) throws {
        guard let metadataSize, metadataSize >= 0 else {
            throw LocalModelDownloadPreflightError.snapshotMetadataUnavailable
        }
        guard LocalModelRevisionPolicy.normalizedImmutableRevision(commitHash ?? "") == expectedRevision else {
            throw LocalModelDownloadPreflightError.snapshotCommitMismatch
        }

        let size = Int64(metadataSize)
        let (nextTotal, overflowed) = totalBytes.addingReportingOverflow(size)
        guard !overflowed, nextTotal <= limits.maximumBytes else {
            throw LocalModelDownloadPreflightError.snapshotTooLarge(
                limitBytes: limits.maximumBytes,
                actualBytes: overflowed ? Int64.max : nextTotal
            )
        }
        totalBytes = nextTotal
    }

    private static func validateRelativePath(_ path: String) throws {
        guard !path.isEmpty,
              path.utf8.count <= maximumRelativePathBytes,
              !path.hasPrefix("/"),
              !path.hasSuffix("/") else {
            throw LocalModelDownloadPreflightError.unsafeSnapshotPath(path)
        }
        for component in path.split(separator: "/", omittingEmptySubsequences: false).map(String.init) {
            try validatePathComponent(component, originalPath: path)
        }
    }

    private static func validatePathComponent(_ component: String, originalPath: String) throws {
        guard !component.isEmpty,
              component.utf8.count <= maximumPathComponentBytes,
              component != ".",
              component != "..",
              !component.hasPrefix("."),
              !component.contains("\\"),
              !component.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw LocalModelDownloadPreflightError.unsafeSnapshotPath(originalPath)
        }
    }

    private static func isApprovedArtifactPath(_ path: String) -> Bool {
        if path.hasSuffix(".json")
            || path.hasSuffix(".jinja")
            || path.hasSuffix(".safetensors")
            || path.hasPrefix("tokenizer") {
            return true
        }

        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard components.count > 1 else { return false }
        return components.dropLast().contains { component in
            component.hasSuffix(".mlmodelc") || component.hasSuffix(".mlpackage")
        }
    }
}

enum LocalModelDownloadPreflightError: LocalizedError {
    case blankRevision
    case invalidRepository
    case invalidRevisionURL
    case revisionResolutionFailed
    case mutableRevision(String)
    case emptySnapshot
    case snapshotManifestUnavailable
    case unsafeSnapshotPath(String)
    case snapshotMetadataUnavailable
    case snapshotCommitMismatch
    case snapshotFileCountExceeded(limit: Int, actual: Int)
    case snapshotTooLarge(limitBytes: Int64, actualBytes: Int64)
    case checksumMismatch(expected: String, actual: String)
    case snapshotTransferFailed

    var errorDescription: String? {
        switch self {
        case .blankRevision:
            return "local model revision is blank"
        case .invalidRepository:
            return "local model repository identifier is invalid"
        case .invalidRevisionURL:
            return "local model revision could not be encoded for Hugging Face"
        case .revisionResolutionFailed:
            return "Hugging Face did not return an immutable commit revision"
        case .mutableRevision(let revision):
            return "revision '\(revision)' did not resolve to an immutable commit"
        case .emptySnapshot:
            return "model snapshot did not contain any approved artifacts"
        case .snapshotManifestUnavailable:
            return "model snapshot manifest was unavailable or exceeded its response budget"
        case .unsafeSnapshotPath:
            return "model snapshot contained an unsafe or hidden path"
        case .snapshotMetadataUnavailable:
            return "model snapshot metadata did not include a trustworthy file size"
        case .snapshotCommitMismatch:
            return "model snapshot metadata did not match the catalogued commit"
        case .snapshotFileCountExceeded(let limit, let actual):
            return "snapshot exceeded local file-count budget; limit \(limit), got \(actual)"
        case .snapshotTooLarge(let limitBytes, let actualBytes):
            return "snapshot exceeded local size budget; limit \(limitBytes) bytes, got \(actualBytes) bytes"
        case .checksumMismatch(let expected, let actual):
            return "snapshot checksum mismatch; expected \(expected), got \(actual)"
        case .snapshotTransferFailed:
            return "model snapshot transfer ended without a completed snapshot"
        }
    }
}

private enum HuggingFaceRevisionAPI {
    struct Response: Decodable {
        let sha: String
    }

    static func modelRevisionURL(repo: String, revision: String) -> URL? {
        let repoPath = repo
            .split(separator: "/", omittingEmptySubsequences: true)
            .compactMap { encodePathComponent(String($0)) }
            .joined(separator: "/")
        guard !repoPath.isEmpty,
              let encodedRevision = encodePathComponent(revision.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return nil
        }
        return URL(string: "https://huggingface.co/api/models/\(repoPath)/revision/\(encodedRevision)")
    }

    private static func encodePathComponent(_ component: String) -> String? {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/")
        return component.addingPercentEncoding(withAllowedCharacters: allowed)
    }
}

enum LocalModelSnapshotIntegrity {
    private struct SnapshotMetrics {
        var bytes: Int64 = 0
        var artifactFileCount = 0
    }

    private static let sha256Regex = SensitiveURLQueryPolicy.regularExpression(pattern: #"^[0-9a-fA-F]{64}$"#)

    static func normalizedSHA256(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let sha256Regex else { return nil }
        let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        guard sha256Regex.firstMatch(in: trimmed, range: range) != nil else { return nil }
        return trimmed.lowercased()
    }

    static func verifySnapshotSize(
        at directory: URL,
        maximumBytes: Int64,
        maximumFileCount: Int = .max,
        fileManager: FileManager = .default
    ) throws {
        let metrics = try snapshotMetrics(
            at: directory,
            maximumFileCount: maximumFileCount,
            rejectsUnsafePaths: true,
            fileManager: fileManager
        )
        guard metrics.bytes <= maximumBytes else {
            throw LocalModelDownloadPreflightError.snapshotTooLarge(
                limitBytes: maximumBytes,
                actualBytes: metrics.bytes
            )
        }
    }

    static func verifySnapshot(
        at directory: URL,
        expectedSHA256: String?,
        maximumFileCount: Int = .max,
        fileManager: FileManager = .default
    ) throws {
        guard let normalizedExpected = normalizedSHA256(expectedSHA256) else {
            return
        }

        let actual = try snapshotDigest(
            at: directory,
            maximumFileCount: maximumFileCount,
            fileManager: fileManager
        )
        guard actual == normalizedExpected else {
            throw LocalModelDownloadPreflightError.checksumMismatch(expected: normalizedExpected, actual: actual)
        }
    }

    static func snapshotSizeBytes(at directory: URL, fileManager: FileManager = .default) throws -> Int64 {
        try snapshotMetrics(
            at: directory,
            maximumFileCount: .max,
            rejectsUnsafePaths: false,
            fileManager: fileManager
        ).bytes
    }

    static func snapshotDigest(
        at directory: URL,
        maximumFileCount: Int = .max,
        fileManager: FileManager = .default
    ) throws -> String {
        let resourceKeys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
        guard let enumerator = fileManager.enumerator(
            at: directory,
            includingPropertiesForKeys: Array(resourceKeys),
            options: []
        ) else {
            return ""
        }

        var files: [(url: URL, relativePath: String)] = []
        for item in enumerator {
            try Task.checkCancellation()
            guard let url = item as? URL else { continue }
            let values = try url.resourceValues(forKeys: resourceKeys)
            guard values.isSymbolicLink != true else {
                throw LocalModelDownloadPreflightError.unsafeSnapshotPath(relativePath(for: url, under: directory))
            }
            guard values.isRegularFile == true else { continue }
            let relativePath = relativePath(for: url, under: directory)
            guard !isHubGeneratedMetadata(relativePath) else { continue }
            files.append((url, relativePath))
            guard files.count <= maximumFileCount else {
                throw LocalModelDownloadPreflightError.snapshotFileCountExceeded(
                    limit: maximumFileCount,
                    actual: files.count
                )
            }
        }
        files.sort { $0.relativePath < $1.relativePath }

        var hasher = SHA256()
        for file in files {
            try Task.checkCancellation()
            let fileURL = file.url
            let relativePath = file.relativePath
            hasher.update(data: Data(relativePath.utf8))
            hasher.update(data: Data([0]))

            let handle = try FileHandle(forReadingFrom: fileURL)
            defer { try? handle.close() }
            while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty {
                try Task.checkCancellation()
                hasher.update(data: chunk)
            }
            hasher.update(data: Data([0]))
        }

        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func requiresCleanup(after error: Error) -> Bool {
        guard let error = error as? LocalModelDownloadPreflightError else { return false }
        switch error {
        case .snapshotTooLarge,
             .snapshotFileCountExceeded,
             .checksumMismatch,
             .unsafeSnapshotPath,
             .snapshotCommitMismatch,
             .snapshotTransferFailed:
            return true
        case .blankRevision,
             .invalidRepository,
             .invalidRevisionURL,
             .revisionResolutionFailed,
             .mutableRevision,
             .emptySnapshot,
             .snapshotManifestUnavailable,
             .snapshotMetadataUnavailable:
            return false
        }
    }

    private static func snapshotMetrics(
        at directory: URL,
        maximumFileCount: Int,
        rejectsUnsafePaths: Bool,
        fileManager: FileManager
    ) throws -> SnapshotMetrics {
        let resourceKeys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .isSymbolicLinkKey,
            .fileSizeKey,
            .totalFileAllocatedSizeKey,
        ]
        guard let enumerator = fileManager.enumerator(
            at: directory,
            includingPropertiesForKeys: Array(resourceKeys),
            options: []
        ) else {
            return SnapshotMetrics()
        }

        var metrics = SnapshotMetrics()
        for item in enumerator {
            try Task.checkCancellation()
            guard let url = item as? URL else { continue }
            let relativePath = relativePath(for: url, under: directory)
            let values = try url.resourceValues(forKeys: resourceKeys)
            guard values.isSymbolicLink != true else {
                throw LocalModelDownloadPreflightError.unsafeSnapshotPath(relativePath)
            }
            guard values.isRegularFile == true else { continue }

            let logicalSize = max(0, values.fileSize ?? 0)
            let allocatedSize = max(0, values.totalFileAllocatedSize ?? 0)
            let safeSize = Int64(max(logicalSize, allocatedSize))
            let (nextBytes, overflowed) = metrics.bytes.addingReportingOverflow(safeSize)
            guard !overflowed else {
                throw LocalModelDownloadPreflightError.snapshotTooLarge(
                    limitBytes: Int64.max,
                    actualBytes: Int64.max
                )
            }
            metrics.bytes = nextBytes

            guard !isHubGeneratedMetadata(relativePath) else { continue }
            if rejectsUnsafePaths, containsHiddenPathComponent(relativePath) {
                throw LocalModelDownloadPreflightError.unsafeSnapshotPath(relativePath)
            }
            metrics.artifactFileCount += 1
            guard metrics.artifactFileCount <= maximumFileCount else {
                throw LocalModelDownloadPreflightError.snapshotFileCountExceeded(
                    limit: maximumFileCount,
                    actual: metrics.artifactFileCount
                )
            }
        }
        return metrics
    }

    private static func relativePath(for url: URL, under directory: URL) -> String {
        let root = directory.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        guard path.hasPrefix(root + "/") else { return url.lastPathComponent }
        return String(path.dropFirst(root.count + 1))
    }

    private static func isHubGeneratedMetadata(_ relativePath: String) -> Bool {
        let components = relativePath.split(separator: "/", omittingEmptySubsequences: false)
        return components.count >= 3
            && components[0] == ".cache"
            && components[1] == "huggingface"
            && components[2] == "download"
    }

    private static func containsHiddenPathComponent(_ relativePath: String) -> Bool {
        relativePath.split(separator: "/", omittingEmptySubsequences: false).contains { $0.hasPrefix(".") }
    }
}

// MARK: - Thread-safe Progress Throttle

/// Sendable throttle for progress notifications.
actor ProgressNotifyThrottle {
    private var lastNotifyTime = Date.distantPast

    func shouldNotify(interval: TimeInterval = 2) -> Bool {
        let now = Date()
        if now.timeIntervalSince(lastNotifyTime) >= interval {
            lastNotifyTime = now
            return true
        }
        return false
    }
}
