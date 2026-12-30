import Foundation
import Observation

/// Server progress follows committed checkpoints, including the Guest Mode
/// epoch. It never guesses a playhead from elapsed wall time or a browse tap.
@MainActor
final class ServerWatchReporter {
    private let reporter: ServerCheckpointSink
    private var observer: NSObjectProtocol?
    private var worker: Task<Void, Never>?
    private var pending = false
    private var closing = false

    init(reporter: ServerCheckpointSink) { self.reporter = reporter }

    func start(in appState: AppState, id: UUID) {
        observer = NotificationCenter.default.addObserver(forName: .watchHistoryDidChange, object: nil,
                                                           queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.update() }
        }
        observeSession(in: appState, id: id)
    }

    private func observeSession(in appState: AppState, id: UUID) {
        guard appState.activePlayerSession?.id == id, !appState.isResettingAllData else {
            finish(cancelled: appState.isResettingAllData)
            return
        }
        withObservationTracking {
            _ = appState.activePlayerSession
            _ = appState.isResettingAllData
        } onChange: { [weak appState, self] in
            Task { @MainActor [weak appState] in
                if let appState { observeSession(in: appState, id: id) }
                else { finish(cancelled: true) }
            }
        }
    }

    private func finish(cancelled: Bool) {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        closing = true
        if cancelled {
            pending = false
            worker?.cancel()
        } else {
            update()
        }
    }

    private func update() {
        pending = true
        guard worker == nil else { return }
        worker = Task {
            defer { worker = nil }
            while pending {
                pending = false
                await reporter.update(closing: closing)
            }
        }
    }
}

actor ServerCheckpointSink {
    private let library: ServerLibrary
    private let video: ServerVideo
    private let source: MediaSource
    private let store: MediaSourceStore
    private let authority: PlaybackTrackingAuthority
    private let playID: UUID
    private let mediaID: String
    private let opened = Date()
    private var previous: WatchHistory?
    private var finished = false

    init(library: ServerLibrary, video: ServerVideo, source: MediaSource, store: MediaSourceStore,
         authority: PlaybackTrackingAuthority, request: PlayerSessionRequest) {
        self.library = library
        self.video = video
        self.source = source
        self.store = store
        self.authority = authority
        playID = request.id
        mediaID = request.mediaId
    }

    func update(closing: Bool) async {
        guard !finished else { return }
        do {
            guard let history = try await store.database.fetchWatchHistory(mediaId: mediaID),
                  history.watchedAt >= opened, history.duration > 0 else { return }
            if previous == nil { try await send(.started, history) }
            if previous != history { try await send(.progress, history) }
            previous = history
            if closing || history.isCompleted {
                finished = true
                try await send(.stopped, history)
                if history.isCompleted { try await send(.watched, history) }
            }
        } catch {
            // An expired login, a revoked tracking permit or a server outage
            // must never start a retry loop or interfere with local playback.
            finished = true
        }
    }

    private func send(_ event: ServerLibrary.Event, _ history: WatchHistory) async throws {
        try Task.checkCancellation()
        guard try await store.database.playbackTrackingAuthority() == authority else { throw CancellationError() }
        try await store.requireSaved(source)
        try await library.report(event, video: video, position: history.progress,
                                 duration: history.duration, playID: playID)
    }
}
