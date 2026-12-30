import Foundation
import Observation

/// Browser-owned download intent. Previewing or leaving a room does not
/// cancel an install; leaving the browser or resetting its data does.
@MainActor @Observable
final class EnvironmentBrowserPresetDownloads {
    enum RowState: Equatable {
        case available, downloading, waiting
        case failed(String)
    }

    private struct Request {
        let id = UUID()
        let presetID: String
    }

    private var request: Request?
    private var failure: (presetID: String, message: String)?
    @ObservationIgnored private var task: Task<Void, Never>?

    func state(for presetID: String) -> RowState {
        if let request { return request.presetID == presetID ? .downloading : .waiting }
        if let failure, failure.presetID == presetID { return .failed(failure.message) }
        return .available
    }

    @discardableResult
    func start(presetID: String, canInstall: @escaping @MainActor () -> Bool,
               install: @escaping @MainActor () async throws -> Void,
               errorMessage: @escaping @MainActor (Error) -> String,
               onInstalled: @escaping @MainActor () async -> Void) -> Task<Void, Never>? {
        guard request == nil, canInstall() else { return nil }
        let request = Request(presetID: presetID)
        self.request = request
        failure = nil
        let task = Task { [weak self] in
            defer {
                if let self, self.request?.id == request.id {
                    self.request = nil
                    self.task = nil
                }
            }
            guard !Task.isCancelled, self?.request?.id == request.id, canInstall() else { return }
            do {
                try await install()
                guard !Task.isCancelled, self?.request?.id == request.id, canInstall() else { return }
                await onInstalled()
            } catch is CancellationError {
                // Cancellation is not a failed download.
            } catch {
                guard !Task.isCancelled, self?.request?.id == request.id, canInstall() else { return }
                self?.failure = (presetID, errorMessage(error))
            }
        }
        self.task = task
        return task
    }

    func cancel(presetID: String) {
        guard request?.presetID == presetID else { return }
        reset()
    }

    func reset() {
        request = nil
        failure = nil
        task?.cancel()
        task = nil
    }
}
