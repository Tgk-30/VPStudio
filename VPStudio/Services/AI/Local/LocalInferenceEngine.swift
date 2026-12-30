import Foundation
import os

private func defaultLocalInferenceAvailableMemoryBytes() -> UInt64 {
#if os(macOS)
    ProcessInfo.processInfo.physicalMemory
#else
    UInt64(os_proc_available_memory())
#endif
}

/// Actor owning model load/unload/generate lifecycle with memory-aware management.
actor LocalInferenceEngine {

    private let catalogStore: LocalModelCatalogStore
    private let adapter: any LocalInferenceAdapting
    private let availableMemoryProvider: @Sendable () -> UInt64
    private let logger = Logger(subsystem: "com.vpstudio", category: "local-inference")

    private var loadedModel: LoadedLocalModel?
    private var loadedModelID: String?
    private var lastUsed: Date?
    private var idleUnloadTask: Task<Void, Never>?
    private var activeLoadTask: Task<LoadedLocalModel, Error>?
    private var activeLoadToken: UUID?
    private var activeGenerationTask: Task<LocalGenerationResult, Error>?
    private var activeGenerationToken: UUID?
    private var lifecycleGeneration: UInt64 = 0
    private var isShuttingDown = false
    private var isRelievingPressure = false

    /// Serializes `generate` so a second call can't reuse the same loaded model
    /// (which is `@unchecked Sendable` and not proven thread-safe) while the first
    /// is still streaming. The actor only guarantees mutual exclusion between
    /// suspension points; this flag enforces it across the awaits in `generate`.
    private var isGenerating = false

    private static let idleTimeout: Duration = .seconds(300)       // 5 minutes
    private static let warmWindow: TimeInterval = 120              // keep warm if used in last 2 min
    private static let generationTimeout: Duration = .seconds(300) // 5 min max per generation (excludes load time)

    private var memoryPressureSource: DispatchSourceMemoryPressure?
    private var thermalObserver: NSObjectProtocol?

    init(
        catalogStore: LocalModelCatalogStore,
        adapter: any LocalInferenceAdapting = CoreMLInferenceAdapter(),
        availableMemoryProvider: @escaping @Sendable () -> UInt64 = defaultLocalInferenceAvailableMemoryBytes
    ) {
        self.catalogStore = catalogStore
        self.adapter = adapter
        self.availableMemoryProvider = availableMemoryProvider
    }

    // MARK: - Memory Pressure Monitoring

    /// Start listening for memory/thermal pressure. Idempotent: cancels any prior source/observer
    /// first so a repeat call (e.g. re-arming after resetAllData) can't leak a DispatchSource +
    /// NotificationCenter observer.
    func startMonitoring() {
        guard !isShuttingDown else { return }
        stopMonitoring()
        // Memory pressure via GCD
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global())
        source.setEventHandler { [weak self] in
            guard let self else { return }
            Task { await self.forceUnload() }
        }
        source.resume()
        memoryPressureSource = source

        // Thermal state changes
        thermalObserver = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            let state = ProcessInfo.processInfo.thermalState
            if state == .serious || state == .critical {
                guard let self else { return }
                Task { await self.forceUnload() }
            }
        }

        logger.info("Memory pressure and thermal monitoring started")
    }

    func stopMonitoring() {
        memoryPressureSource?.cancel()
        memoryPressureSource = nil
        if let thermalObserver {
            NotificationCenter.default.removeObserver(thermalObserver)
        }
        thermalObserver = nil
    }

    // MARK: - Memory Check

    enum MemoryAvailability: Sendable {
        case ok
        case tight(availableMB: Int, requiredMB: Int)
        case insufficient(availableMB: Int, requiredMB: Int)
    }

    func checkMemory(for modelID: String) async -> MemoryAvailability {
        guard let model = try? await catalogStore.model(id: modelID) else { return .insufficient(availableMB: 0, requiredMB: 0) }
        let availableBytes = availableMemoryBytes()
        let availableMB = Int(availableBytes / 1_048_576)
        let requiredMB = model.minMemoryMB

        if availableMB >= requiredMB * 2 {
            return .ok
        } else if availableMB >= requiredMB {
            return .tight(availableMB: availableMB, requiredMB: requiredMB)
        } else {
            return .insufficient(availableMB: availableMB, requiredMB: requiredMB)
        }
    }

    // MARK: - Load / Unload

    func loadModel(id: String) async throws {
        guard !isShuttingDown, !isRelievingPressure else { throw CancellationError() }
        let generation = lifecycleGeneration

        // Already loaded
        if loadedModelID == id { return }

        guard activeLoadTask == nil else {
            throw LocalInferenceError.busy
        }

        // Unload previous
        if loadedModel != nil {
            await unloadModel()
        }

        // Loading native model weights after the process has already reported less
        // memory than the descriptor's minimum turns a recoverable preflight into an
        // OOM/termination path. Tight-but-sufficient devices remain supported; only
        // the explicitly insufficient state fails closed.
        let memCheck = await checkMemory(for: id)
        guard isCurrentLifecycle(generation) else { throw CancellationError() }
        switch memCheck {
        case .insufficient(let avail, let req):
            logger.warning("Refusing to load local model with insufficient memory: \(avail)MB available, \(req)MB required")
            throw LocalInferenceError.insufficientMemory(availableMB: avail, requiredMB: req)
        case .tight(let avail, let req):
            logger.info("Memory adequate but tight: \(avail)MB available, \(req)MB preferred")
        case .ok:
            break
        }

        guard let descriptor = try? await catalogStore.model(id: id),
              descriptor.status == .downloaded else {
            throw LocalInferenceError.modelNotDownloaded
        }
        guard isCurrentLifecycle(generation) else { throw CancellationError() }

        logger.info("Loading model: \(descriptor.displayName)")
        guard let localPath = descriptor.localPath else {
            throw LocalInferenceError.modelNotDownloaded
        }
        let loadToken = UUID()
        let adapter = self.adapter
        let loadTask = Task {
            try await adapter.loadModel(from: URL(fileURLWithPath: localPath))
        }
        activeLoadToken = loadToken
        activeLoadTask = loadTask

        let loaded: LoadedLocalModel
        do {
            loaded = try await withTaskCancellationHandler {
                try await loadTask.value
            } onCancel: {
                loadTask.cancel()
            }
        } catch {
            clearActiveLoadIfCurrent(loadToken)
            throw error
        }

        try Task.checkCancellation()
        guard isCurrentLifecycle(generation), activeLoadToken == loadToken else {
            clearActiveLoadIfCurrent(loadToken)
            throw CancellationError()
        }
        clearActiveLoadIfCurrent(loadToken)
        loadedModel = loaded
        loadedModelID = id
        lastUsed = Date()
        resetIdleTimer()
        logger.info("Model loaded: \(descriptor.displayName)")
    }

    func unloadModel() async {
        guard loadedModel != nil else { return }
        let name = loadedModelID ?? "unknown"
        loadedModel = nil
        loadedModelID = nil
        lastUsed = nil
        idleUnloadTask?.cancel()
        idleUnloadTask = nil
        // CoreML handles its own memory cleanup on model dealloc
        logger.info("Model unloaded: \(name)")
    }

    private func availableMemoryBytes() -> UInt64 {
        availableMemoryProvider()
    }

    /// Force unload on memory pressure — no hysteresis check. Active native work
    /// retains the model independently of `loadedModel`, so invalidate, cancel, and
    /// drain it before releasing the actor's reference.
    func forceUnload() async {
        guard !isRelievingPressure else { return }
        isRelievingPressure = true
        defer { isRelievingPressure = false }

        lifecycleGeneration &+= 1
        idleUnloadTask?.cancel()
        idleUnloadTask = nil

        let loadTask = activeLoadTask
        let generationTask = activeGenerationTask
        activeLoadToken = nil
        activeGenerationToken = nil
        activeLoadTask = nil
        activeGenerationTask = nil

        loadTask?.cancel()
        generationTask?.cancel()
        _ = await loadTask?.result
        _ = await generationTask?.result

        await unloadModel()
    }

    // MARK: - Generate

    func generate(
        modelID: String,
        system: String,
        userMessage: String,
        maxTokens: Int = 4096
    ) async throws -> LocalGenerationResult {
        guard !isShuttingDown, !isRelievingPressure else { throw CancellationError() }
        let generation = lifecycleGeneration

        // Reject overlapping generations. The check-and-set runs with no `await`
        // in between, so the actor executes it atomically: a reentrant call that
        // slips in while the first is suspended will observe `isGenerating == true`.
        guard !isGenerating else {
            throw LocalInferenceError.busy
        }
        isGenerating = true
        defer { isGenerating = false }

        // Load model separately — not subject to generation timeout.
        // First load mmaps weights from disk which can take 30-60s.
        if loadedModelID != modelID {
            logger.info("Model not loaded, loading before generation...")
            try await loadModel(id: modelID)
        }
        guard isCurrentLifecycle(generation) else { throw CancellationError() }

        guard let model = loadedModel else {
            throw LocalInferenceError.modelNotDownloaded
        }

        let descriptor = try? await catalogStore.model(id: modelID)
        guard isCurrentLifecycle(generation) else { throw CancellationError() }
        let effectiveMax = max(0, min(maxTokens, descriptor?.effectiveOutputCap ?? maxTokens))

        lastUsed = Date()
        logger.info("Starting generation (max \(effectiveMax) tokens)...")

        // Timeout applies only to generation, not model loading
        let generationToken = UUID()
        let adapter = self.adapter
        let generationTask = Task {
            try await withThrowingTaskGroup(of: LocalGenerationResult.self) { group in
                group.addTask {
                    try await adapter.generate(
                        model: model,
                        system: system,
                        userMessage: userMessage,
                        maxTokens: effectiveMax
                    )
                }

                group.addTask {
                    try await Task.sleep(for: Self.generationTimeout)
                    throw LocalInferenceError.generationTimeout
                }

                let result = try await group.next()!
                group.cancelAll()
                return result
            }
        }
        activeGenerationToken = generationToken
        activeGenerationTask = generationTask

        let result: LocalGenerationResult
        do {
            result = try await withTaskCancellationHandler {
                try await generationTask.value
            } onCancel: {
                generationTask.cancel()
            }
        } catch {
            clearActiveGenerationIfCurrent(generationToken)
            throw error
        }

        try Task.checkCancellation()
        guard isCurrentLifecycle(generation), activeGenerationToken == generationToken else {
            clearActiveGenerationIfCurrent(generationToken)
            throw CancellationError()
        }
        clearActiveGenerationIfCurrent(generationToken)

        logger.info("Generation complete: \(result.outputTokens) tokens")
        resetIdleTimer()
        return result
    }

    /// Stops monitors, invalidates the lifecycle, cancels and drains model work,
    /// then releases the loaded model. AppState calls this before database reset.
    func shutdown() async {
        if !isShuttingDown {
            isShuttingDown = true
            lifecycleGeneration &+= 1
        }

        stopMonitoring()
        idleUnloadTask?.cancel()
        idleUnloadTask = nil

        let loadTask = activeLoadTask
        let generationTask = activeGenerationTask
        activeLoadToken = nil
        activeGenerationToken = nil
        activeLoadTask = nil
        activeGenerationTask = nil

        loadTask?.cancel()
        generationTask?.cancel()
        _ = await loadTask?.result
        _ = await generationTask?.result

        loadedModel = nil
        loadedModelID = nil
        lastUsed = nil
        isGenerating = false
    }

    private func isCurrentLifecycle(_ generation: UInt64) -> Bool {
        !isShuttingDown && lifecycleGeneration == generation
    }

    private func clearActiveLoadIfCurrent(_ token: UUID) {
        guard activeLoadToken == token else { return }
        activeLoadToken = nil
        activeLoadTask = nil
    }

    private func clearActiveGenerationIfCurrent(_ token: UUID) {
        guard activeGenerationToken == token else { return }
        activeGenerationToken = nil
        activeGenerationTask = nil
    }

    // MARK: - Idle Timer

    private func resetIdleTimer() {
        idleUnloadTask?.cancel()
        idleUnloadTask = Task { [weak self] in
            try? await Task.sleep(for: Self.idleTimeout)
            guard let self else { return }
            // Hysteresis: skip unload if recently used
            if let lastUsed = await self.lastUsed,
               Date().timeIntervalSince(lastUsed) < Self.warmWindow {
                await self.resetIdleTimer()
                return
            }
            await self.unloadModel()
        }
    }
}

// MARK: - Errors

enum LocalInferenceError: LocalizedError, Equatable {
    case modelNotDownloaded
    case insufficientMemory(availableMB: Int, requiredMB: Int)
    case generationTimeout
    case busy
    case inferenceError(String)

    var errorDescription: String? {
        switch self {
        case .modelNotDownloaded:
            return "Model not downloaded."
        case .insufficientMemory(let avail, let req):
            return "Insufficient memory: \(avail)MB available, \(req)MB required."
        case .generationTimeout:
            return "Generation timed out."
        case .busy:
            return "A local generation is already in progress. Try again when it finishes."
        case .inferenceError(let msg):
            return msg
        }
    }
}
