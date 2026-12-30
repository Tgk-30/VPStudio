import Foundation
import Observation

enum EnvironmentPlaybackStart: String, CaseIterable, Identifiable, Sendable {
    case movieWindow, cinema, savedRoom, smartRoom

    var id: String { rawValue }
    var title: String {
        switch self {
        case .movieWindow: "Movie Window"
        case .cinema: "VPStudio Cinema"
        case .savedRoom: "Saved Room"
        case .smartRoom: "Smart Room"
        }
    }

    var symbol: String {
        switch self {
        case .movieWindow: "play.rectangle"
        case .cinema: "chair.lounge"
        case .savedRoom: "theatermasks"
        case .smartRoom: "sparkles"
        }
    }

    var summary: String {
        switch self {
        case .movieWindow: "Start without a VPStudio room. You can still choose one while watching."
        case .cinema: "Open the theater at your saved seat with Apple's player. VPStudio Player stays in the window."
        case .savedRoom: "Open your chosen VPStudio room. If none is saved, stay in the window."
        case .smartRoom: "Use your saved room first, or match the genre to an installed room."
        }
    }
}

struct EnvironmentPlaybackDefaults: Equatable, Sendable {
    let start: EnvironmentPlaybackStart
    let roomWasCleared: Bool

    nonisolated init(autoOpen: String?, suggestByGenre: String?, cleared: String?, cinema: String? = nil) {
        func flag(_ value: String?, default fallback: Bool) -> Bool {
            guard let value else { return fallback }
            return value == "1" || value.lowercased() == "true"
        }
        start = !flag(autoOpen, default: true) ? .movieWindow
            : flag(cinema, default: false) ? .cinema
            : flag(suggestByGenre, default: true) ? .smartRoom : .savedRoom
        roomWasCleared = flag(cleared, default: false)
    }
}

/// Shared by Settings and the player so closing Settings does not retire a tap
/// or allow startup to consume the previous choice during that save.
@MainActor @Observable
final class EnvironmentPlaybackPreference {
    enum Failure: Equatable {
        case load, save(EnvironmentPlaybackStart)
    }

    private(set) var confirmed: EnvironmentPlaybackDefaults?
    private(set) var pending: EnvironmentPlaybackStart?
    private(set) var failure: Failure?
    private(set) var isLoading = false
    private(set) var revision: UInt64 = 0
    @ObservationIgnored private var loadID: UInt64 = 0
    @ObservationIgnored private var write: Task<Bool, Never>?

    init(confirmed: EnvironmentPlaybackDefaults? = nil) {
        self.confirmed = confirmed
    }

    func refresh(read: () async throws -> EnvironmentPlaybackDefaults) async {
        let requestedRevision = revision
        if let write { _ = await write.value }
        guard !Task.isCancelled, revision == requestedRevision else { return }
        loadID &+= 1
        let request = loadID
        isLoading = true
        defer { if loadID == request { isLoading = false } }
        do {
            let result = try await read()
            guard !Task.isCancelled, request == loadID, revision == requestedRevision else { return }
            confirmed = result
            if failure == .load { failure = nil }
        } catch is CancellationError {
            // Leaving Settings does not replace a saved choice with a default.
        } catch {
            guard !Task.isCancelled, request == loadID, revision == requestedRevision else { return }
            failure = .load
        }
    }

    @discardableResult
    func choose(_ choice: EnvironmentPlaybackStart,
                save: @escaping (EnvironmentPlaybackStart) async throws -> EnvironmentPlaybackDefaults) -> Task<Bool, Never>? {
        guard let confirmed, !isLoading, pending == nil, failure != .load,
              choice != confirmed.start || (choice == .smartRoom && confirmed.roomWasCleared) else { return nil }
        revision &+= 1
        let request = revision
        pending = choice
        failure = nil
        let task = Task { [weak self] in
            do {
                try Task.checkCancellation()
                let saved = try await save(choice)
                guard let self, self.revision == request else { return false }
                self.confirmed = saved
                self.pending = nil
                self.write = nil
                return true
            } catch {
                guard let self, self.revision == request else { return false }
                self.failure = .save(choice)
                self.pending = nil
                self.write = nil
                return false
            }
        }
        write = task
        return task
    }

    func automaticOpenRevision() async -> UInt64? {
        let request = revision
        if pending == .movieWindow { return nil }
        if let write, await write.value == false { return nil }
        return !Task.isCancelled && request == revision ? request : nil
    }

    func invalidate() {
        revision &+= 1
        loadID &+= 1
        write?.cancel()
        write = nil
        confirmed = nil
        pending = nil
        failure = nil
        isLoading = false
    }
}
