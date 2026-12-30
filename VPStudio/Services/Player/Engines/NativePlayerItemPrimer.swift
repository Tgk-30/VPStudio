import Foundation

/// First use is process-wide. A playback request can leave the wait without
/// cancelling the initializer or retaining that request until it finishes.
@MainActor
final class NativePlayerItemPrimer {
    private var initialized = false
    private var completion: Task<Void, Never>?
    private var donatedPriority = false
    private var waiters: [UUID: CheckedContinuation<Void, Error>] = [:]

    @discardableResult
    func start(priority: TaskPriority, initialize: @escaping @Sendable () async -> Void) -> Task<Void, Never>? {
        if let completion { return completion }
        guard !initialized else { return nil }
        let work = Task.detached(priority: priority) { await initialize() }
        let completion = Task { [weak self] in
            await work.value
            self?.finish()
        }
        self.completion = completion
        return completion
    }

    func markInitialized() {
        initialized = true
    }

    func waitUntilReady() async throws {
        try Task.checkCancellation()
        guard let completion else { return }
        if !donatedPriority {
            donatedPriority = true
            // Preserve priority donation from foreground Play to the
            // browsing primer, without retaining a waiter per Play.
            Task.detached(priority: .userInitiated) { await completion.value }
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (waiter: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    waiter.resume(throwing: CancellationError())
                } else if self.completion == nil {
                    waiter.resume()
                } else {
                    waiters[id] = waiter
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.waiters.removeValue(forKey: id)?.resume(throwing: CancellationError())
            }
        }
        try Task.checkCancellation()
    }

    private func finish() {
        initialized = true
        completion = nil
        let ready = waiters.values
        waiters = [:]
        for waiter in ready { waiter.resume() }
    }
}
