import Foundation

struct PlaybackCheckpointIdentity: Equatable, Sendable {
    let streamID: String
    let episodeID: String?
    let preparationID: UUID
}

struct PlaybackCheckpointReadKey: Hashable, Sendable {
    let mediaID: String
    let episodeID: String?

    func matchesExact(mediaID: String, scope: PlaybackCheckpointReadScope) -> Bool {
        self.mediaID == mediaID && scope.contains(episodeID)
    }
}

enum PlaybackCheckpointReadScope: Sendable {
    case movie
    case episodes(Set<String>)
    case series

    var isMovie: Bool {
        if case .movie = self { return true }
        return false
    }

    func contains(_ episodeID: String?) -> Bool {
        switch self {
        case .movie: episodeID == nil
        case .episodes(let ids): episodeID.map { ids.contains($0) } ?? false
        case .series: episodeID?.isEmpty == false
        }
    }
}

struct PlaybackTrackingAuthority: Equatable, Sendable {
    struct Revoked: Error {}
    let guestModeEpoch: String?
}

struct PlayerDiscoverCompletionReceipt: Sendable {
    let history: WatchHistory
    let completionSessionID: UUID
    let episodeID: String
    let dataGeneration: UInt64
    let trackingAuthority: PlaybackTrackingAuthority

    func belongs(to session: UUID, episode: String?, generation: UInt64) -> Bool {
        completionSessionID == session && episodeID == episode && dataGeneration == generation
    }
}

/// A guide selection may arrive while the previous episode's completion is
/// still being written. Both jobs hold this same slot in the checkpoint FIFO;
/// a failed write leaves it empty and the next episode gets a different slot.
@MainActor
final class PlayerPendingDiscoverCompletion {
    var receipt: PlayerDiscoverCompletionReceipt?
}

/// Commits immutable player checkpoints in capture order, including across
/// player windows, without making episode changes or Close wait for storage.
@MainActor
final class PlaybackCheckpointQueue {
    private struct Write {
        let id: UUID
        let order: UInt64
        let task: Task<Void, Never>
        let key: PlaybackCheckpointReadKey?
        let catalogEpisode: Episode?
    }

    private var pending: [UUID: Write] = [:]
    private var readers: [UUID: [UUID: AsyncStream<Void>.Continuation]] = [:]
    private var tailID: UUID?
    private var order: UInt64 = 0
    private let readTimeout: Duration

    init(readTimeout: Duration = PlayerPlaybackSettingsRead.budget) {
        self.readTimeout = readTimeout
    }

    func enqueue(checkpoint: PlaybackCheckpointReadKey? = nil, catalogEpisode: Episode? = nil,
                 _ commit: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let predecessor = tailID.flatMap { pending[$0]?.task }
        let id = UUID()
        let task = Task { @MainActor [weak self] in
            defer { self?.finished(id) }
            // Even a cancelled job stays in the chain until its predecessor
            // retires, so a new job cannot overtake an admitted database write.
            await predecessor?.value
            guard !Task.isCancelled else { return }
            await commit()
        }
        order &+= 1
        pending[id] = Write(id: id, order: order, task: task, key: checkpoint, catalogEpisode: catalogEpisode)
        tailID = id
        return task
    }

    /// Capture only already-submitted writes. The latest matching one also
    /// owns the earlier writes in the FIFO; a different title or episode
    /// cannot hold up an unrelated playback decision.
    func settleSubmittedWrites(for key: PlaybackCheckpointReadKey, catalogEpisode: Episode?,
                               in database: DatabaseManager) async throws {
        try await settleSubmittedWrites(mediaID: key.mediaID, scope: key.episodeID.map { .episodes([$0]) } ?? .movie,
            catalogEpisodes: catalogEpisode.map { [$0] } ?? [], in: database)
    }

    func settleSubmittedEpisodeWrites(mediaID: String, episodeIDs: [String], catalogEpisodes: [Episode],
                                      in database: DatabaseManager) async throws {
        try await settleSubmittedWrites(mediaID: mediaID, scope: .episodes(Set(episodeIDs.filter { !$0.isEmpty })),
            catalogEpisodes: catalogEpisodes, in: database)
    }

    func settleSubmittedSeriesWrites(mediaID: String, in database: DatabaseManager) async throws {
        try await settleSubmittedWrites(mediaID: mediaID, scope: .series, catalogEpisodes: [], in: database)
    }

    private func settleSubmittedWrites(mediaID: String, scope: PlaybackCheckpointReadScope, catalogEpisodes: [Episode],
                                       in database: DatabaseManager) async throws {
        try Task.checkCancellation()
        if case .episodes(let ids) = scope, ids.isEmpty { return }
        let snapshot = pending.values.filter { write in
            guard let other = write.key else { return false }
            return scope.isMovie == (other.episodeID == nil)
        }
        let keys = Set(snapshot.compactMap(\.key))
        guard !keys.isEmpty else { return }
        // Keep the original snapshot even if a later Close arrives while
        // resolving aliases. Time out this reader, never the queued saves.
        do {
            try await PlayerPlaybackSettingsRead.value(timeout: readTimeout) {
                try await self.waitForMatch(in: snapshot, keys: keys, mediaID: mediaID, scope: scope,
                                            catalogEpisodes: catalogEpisodes, database: database)
            }
        } catch let error as URLError where error.code == .timedOut {
            throw ContinueWatchingResumeError.historyUnavailable
        }
    }

    private func waitForMatch(in snapshot: [Write], keys: Set<PlaybackCheckpointReadKey>, mediaID: String,
                              scope: PlaybackCheckpointReadScope, catalogEpisodes: [Episode],
                              database: DatabaseManager) async throws {
        let matching = if keys.allSatisfy({ $0.matchesExact(mediaID: mediaID, scope: scope) }) {
            keys
        } else {
            try await database.matchSubmittedPlaybackCheckpoints(keys, mediaID: mediaID, scope: scope,
                catalogEpisodes: catalogEpisodes + snapshot.compactMap(\.catalogEpisode))
        }
        try Task.checkCancellation()
        guard let last = snapshot.filter({ $0.key.map(matching.contains) == true })
            .max(by: { $0.order < $1.order }), pending[last.id] != nil else { return }
        let readerID = UUID()
        let (events, signal) = AsyncStream<Void>.makeStream()
        readers[last.id, default: [:]][readerID] = signal
        defer {
            readers[last.id]?.removeValue(forKey: readerID)
            if readers[last.id]?.isEmpty == true { readers[last.id] = nil }
            signal.finish()
        }
        // AsyncStream wakes a cancelled reader without cancelling or waiting
        // for the storage write it was observing.
        var iterator = events.makeAsyncIterator()
        _ = await iterator.next()
        try Task.checkCancellation()
    }

    func cancelAll() {
        for write in pending.values { write.task.cancel() }
    }

    private func finished(_ id: UUID) {
        pending.removeValue(forKey: id)
        if tailID == id { tailID = nil }
        if let waiting = readers.removeValue(forKey: id) {
            for signal in waiting.values { signal.finish() }
        }
    }
}
