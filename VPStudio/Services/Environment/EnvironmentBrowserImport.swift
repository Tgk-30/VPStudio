import Foundation
import Observation

/// Owns the file chooser's accepted result, not a selected or previewed room.
@MainActor @Observable
final class EnvironmentBrowserImport {
    typealias CommitCheck = @Sendable () async throws -> Void

    enum State: Equatable {
        case idle, preparing(UUID), adding(UUID)

        var cancellableID: UUID? {
            guard case .preparing(let id) = self else { return nil }
            return id
        }

        fileprivate var requestID: UUID? {
            switch self {
            case .idle: nil
            case .preparing(let id), .adding(let id): id
            }
        }
    }

    private(set) var state: State = .idle
    @ObservationIgnored private var task: Task<Void, Never>?

    @discardableResult
    func start(importAsset: @escaping @MainActor (@escaping CommitCheck) async throws -> EnvironmentAsset?,
               onImported: @escaping @MainActor (EnvironmentAsset) -> Void,
               onFailure: @escaping @MainActor (Error) -> Void) -> Task<Void, Never>? {
        guard state == .idle else { return nil }
        let id = UUID()
        state = .preparing(id)
        let check: CommitCheck = { [weak self] in
            try Task.checkCancellation()
            guard let self else { throw CancellationError() }
            try await self.beginCommit(id)
        }
        let task = Task { [weak self] in
            defer {
                if let self, self.state.requestID == id {
                    self.state = .idle
                    self.task = nil
                }
            }
            guard !Task.isCancelled, self?.state == .preparing(id) else { return }
            do {
                guard let asset = try await importAsset(check),
                      !Task.isCancelled, self?.state == .adding(id) else { return }
                onImported(asset)
            } catch is CancellationError {
                // A cancelled chooser or read does not turn into a failed import.
            } catch {
                guard !Task.isCancelled, self?.state.requestID == id else { return }
                onFailure(error)
            }
        }
        self.task = task
        return task
    }

    private func beginCommit(_ id: UUID) throws {
        guard !Task.isCancelled, state == .preparing(id) else { throw CancellationError() }
        state = .adding(id)
    }

    func cancel(id: UUID) {
        guard state == .preparing(id) else { return }
        reset()
    }

    func reset() {
        state = .idle
        task?.cancel()
        task = nil
    }
}
