import Foundation
import os

/// Actor owning DB reads/writes for LocalModelDescriptor.
/// Enforces status state machine and batches progress writes.
actor LocalModelCatalogStore {

    private let database: DatabaseManager
    private let logger = Logger(subsystem: "com.vpstudio", category: "local-catalog")

    /// Reset is a lifecycle boundary for this actor. Database writes are admitted
    /// through this small drain gate so AppState can reject new writes and wait for
    /// an already-admitted write to finish before wiping the database.
    private var acceptsWrites = true
    private var activeWriteCount = 0
    private var writeDrainWaiters: [CheckedContinuation<Void, Never>] = []

    private static let catalogVersion = 1

    init(database: DatabaseManager) {
        self.database = database
    }

    // MARK: - Catalog Seeding

    /// Inserts the hardcoded model catalog into the DB on first launch.
    /// Skips models that already exist. Called during bootstrap().
    func seedCatalog() async {
        guard beginWriteIfAllowed() else { return }
        defer { finishWrite() }

        let isVisionPro: Bool = {
            #if os(visionOS)
            return true
            #else
            return false
            #endif
        }()

        let descriptors = Self.builtInModels(isVisionPro: isVisionPro)

        for descriptor in descriptors {
            do {
                let existing = try await database.fetchLocalModel(id: descriptor.id)
                if existing == nil {
                    try await database.saveLocalModel(descriptor)
                    logger.info("Seeded local model: \(descriptor.displayName)")
                }
            } catch {
                let reason = IndexerLogSanitizer.redactedErrorMessage(error)
                logger.error("Failed to seed model \(descriptor.id): \(reason)")
            }
        }
    }

    // MARK: - Queries

    func availableModels() async throws -> [LocalModelDescriptor] {
        try await database.fetchLocalModels()
    }

    func downloadedModels() async throws -> [LocalModelDescriptor] {
        try await database.fetchDownloadedLocalModels()
    }

    func model(id: String) async throws -> LocalModelDescriptor? {
        try await database.fetchLocalModel(id: id)
    }

    // MARK: - State Machine Updates

    func updateStatus(id: String, to newStatus: LocalModelStatus, localPath: String? = nil) async throws {
        guard beginWriteIfAllowed() else { throw CancellationError() }
        defer { finishWrite() }

        guard let current = try await database.fetchLocalModel(id: id) else { return }
        guard LocalModelDescriptor.canTransition(from: current.status, to: newStatus) else {
            logger.warning("Illegal transition \(current.status.rawValue) → \(newStatus.rawValue) for \(id)")
            return
        }
        try await database.updateLocalModelStatus(id: id, status: newStatus, localPath: localPath)
    }

    func updateRevision(id: String, to revision: String) async throws {
        guard beginWriteIfAllowed() else { throw CancellationError() }
        defer { finishWrite() }
        try await database.updateLocalModelRevision(id: id, revision: revision)
    }

    func updateProgress(id: String, progress: Double, downloadedBytes: Int64, totalBytes: Int64) async throws {
        guard beginWriteIfAllowed() else { throw CancellationError() }
        defer { finishWrite() }
        try await database.updateLocalModelProgress(
            id: id,
            progress: progress,
            downloadedBytes: downloadedBytes,
            totalBytes: totalBytes
        )
    }

    func resetToAvailable(id: String) async throws {
        guard beginWriteIfAllowed() else { throw CancellationError() }
        defer { finishWrite() }

        guard var model = try await database.fetchLocalModel(id: id) else { return }
        model.resetToAvailable()
        try await database.saveLocalModel(model)
    }

    /// Pauses rows left in an in-flight state after process termination or a
    /// reset that was cancelled after the downloader had already been drained.
    /// Resume metadata must survive this recovery boundary; erasing the partial
    /// path and progress can orphan storage and makes a resumable transfer look
    /// like a fresh catalog entry.
    @discardableResult
    func reconcileInterruptedDownloads() async throws -> Int {
        guard beginWriteIfAllowed() else { throw CancellationError() }
        defer { finishWrite() }

        let models = try await database.fetchLocalModels()
        var repairedCount = 0
        for var model in models where model.status == .downloading {
            model.status = .paused
            model.updatedAt = Date()
            try await database.saveLocalModel(model)
            repairedCount += 1
        }
        return repairedCount
    }

    /// Permanently closes this store to writes and waits until every write that
    /// entered before the close has returned. The owning AppState must discard the
    /// store afterward (including on reset failure) and create a fresh instance.
    func shutdownAndAwaitWrites() async {
        acceptsWrites = false
        guard activeWriteCount > 0 else { return }
        await withCheckedContinuation { continuation in
            writeDrainWaiters.append(continuation)
        }
    }

    private func beginWriteIfAllowed() -> Bool {
        guard acceptsWrites else { return false }
        activeWriteCount += 1
        return true
    }

    private func finishWrite() {
        precondition(activeWriteCount > 0, "Unbalanced local-model catalog write gate")
        activeWriteCount -= 1
        guard activeWriteCount == 0, !writeDrainWaiters.isEmpty else { return }
        let waiters = writeDrainWaiters
        writeDrainWaiters.removeAll(keepingCapacity: false)
        for waiter in waiters {
            waiter.resume()
        }
    }

    // MARK: - Built-in Models

    private static func builtInModels(isVisionPro: Bool) -> [LocalModelDescriptor] {
        guard LocalCoreMLReleasePolicy.isAvailable else { return [] }

        let now = Date()

        let smolCaps = LocalModelDescriptor.effectiveCaps(nativeContext: 2_048, isVisionPro: isVisionPro)
        let phiCaps = LocalModelDescriptor.effectiveCaps(nativeContext: 4_096, isVisionPro: isVisionPro)
        let elmCaps = LocalModelDescriptor.effectiveCaps(nativeContext: 2_048, isVisionPro: isVisionPro)

        return [
            LocalModelDescriptor(
                id: "apple/SmolLM2-360M-Instruct-CoreML",
                displayName: "SmolLM2 360M",
                huggingFaceRepo: "apple/SmolLM2-360M-Instruct-CoreML",
                revision: "main",
                parameterCount: "360M",
                quantization: "float16",
                diskSizeMB: 700,
                minMemoryMB: 800,
                expectedFileCount: 5,
                maxContextTokens: 2_048,
                effectivePromptCap: smolCaps.promptCap,
                effectiveOutputCap: smolCaps.outputCap,
                status: .available,
                downloadProgress: 0,
                downloadedBytes: 0,
                totalBytes: 0,
                lastProgressAt: nil,
                checksumSHA256: nil,
                validationState: .pending,
                localPath: nil,
                partialDownloadPath: nil,
                isDefault: true,
                createdAt: now,
                updatedAt: now
            ),
            LocalModelDescriptor(
                id: "apple/Phi-3-mini-128k-instruct-CoreML",
                displayName: "Phi-3 Mini",
                huggingFaceRepo: "apple/Phi-3-mini-128k-instruct-CoreML",
                revision: "main",
                parameterCount: "3.8B",
                quantization: "float16",
                diskSizeMB: 7600,
                minMemoryMB: 4000,
                expectedFileCount: 5,
                maxContextTokens: 4_096,
                effectivePromptCap: phiCaps.promptCap,
                effectiveOutputCap: phiCaps.outputCap,
                status: .available,
                downloadProgress: 0,
                downloadedBytes: 0,
                totalBytes: 0,
                lastProgressAt: nil,
                checksumSHA256: nil,
                validationState: .pending,
                localPath: nil,
                partialDownloadPath: nil,
                isDefault: false,
                createdAt: now,
                updatedAt: now
            ),
            LocalModelDescriptor(
                id: "apple/OpenELM-3B-Instruct-CoreML",
                displayName: "OpenELM 3B",
                huggingFaceRepo: "apple/OpenELM-3B-Instruct-CoreML",
                revision: "main",
                parameterCount: "3B",
                quantization: "float16",
                diskSizeMB: 6000,
                minMemoryMB: 3500,
                expectedFileCount: 5,
                maxContextTokens: 2_048,
                effectivePromptCap: elmCaps.promptCap,
                effectiveOutputCap: elmCaps.outputCap,
                status: .available,
                downloadProgress: 0,
                downloadedBytes: 0,
                totalBytes: 0,
                lastProgressAt: nil,
                checksumSHA256: nil,
                validationState: .pending,
                localPath: nil,
                partialDownloadPath: nil,
                isDefault: false,
                createdAt: now,
                updatedAt: now
            ),
        ]
    }
}
