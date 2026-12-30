import CryptoKit
import Foundation

struct SavedDownloadSubtitleScope: Hashable, Sendable {
    let downloadID: String
    let fingerprint: String
    let episodeID: String?
    let combinedEpisode: LocalSubtitleEpisodeClock?

    init?(stream: StreamInfo, episodeID: String?, combinedEpisode: LocalSubtitleEpisodeClock? = nil) {
        guard let downloadID = stream.managedDownloadID, !downloadID.isEmpty,
              let fingerprint = stream.localCheckpointFingerprint else { return nil }
        self.downloadID = downloadID
        self.fingerprint = fingerprint
        self.episodeID = episodeID
        if let combinedEpisode, let episodeID, combinedEpisode.episodeID == episodeID,
           EpisodePlaybackCoordinate(episodeID: episodeID).map({ $0 == combinedEpisode.coordinate }) ?? true,
           EpisodeTokenMatcher.combinedEpisodePlacement(in: stream.fileName,
                for: .init(season: combinedEpisode.coordinate.season, episode: combinedEpisode.coordinate.episode)) != nil {
            self.combinedEpisode = combinedEpisode
        } else {
            self.combinedEpisode = nil
        }
    }

    fileprivate var resumeBinding: String {
        let identity = [downloadID, fingerprint, episodeID ?? ""].map { "\($0.utf8.count):\($0)" }.joined()
        return SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

struct SavedDownloadSubtitle: Equatable, Sendable {
    let subtitle: Subtitle
    var timing: LocalSubtitleFileTiming = .fullVideo

    /// An explicit choice of one saved row, not permission to pick another
    /// subtitle or reuse this choice for another cut or episode.
    struct RememberedChoice: Codable, Hashable, Sendable {
        private let binding: String
        let subtitleID: String
        let requiresEpisodeClock: Bool

        init(scope: SavedDownloadSubtitleScope, entry: SavedDownloadSubtitle) {
            binding = scope.resumeBinding
            subtitleID = entry.subtitle.id
            requiresEpisodeClock = scope.combinedEpisode != nil || entry.timing == .episode
        }

        var isValid: Bool {
            binding.utf8.count == 64 && binding.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
                && UUID(uuidString: subtitleID) != nil
        }

        func matches(_ scope: SavedDownloadSubtitleScope) -> Bool { isValid && binding == scope.resumeBinding }

        func canRead(in scope: SavedDownloadSubtitleScope, episodeClock: LocalSubtitleEpisodeClock?) -> Bool {
            matches(scope) && (!requiresEpisodeClock || (scope.combinedEpisode != nil && scope.combinedEpisode == episodeClock))
        }

        @MainActor
        func prepare(in scope: SavedDownloadSubtitleScope, episodeClock: LocalSubtitleEpisodeClock?,
                     stillCurrent: () -> Bool,
                     read: @escaping @MainActor () async throws -> File) async throws -> PreparedExternalSubtitle {
            guard !Task.isCancelled, stillCurrent(), canRead(in: scope, episodeClock: episodeClock) else {
                throw CancellationError()
            }
            let file = try await PlayerPlaybackSettingsRead.value(read: read)
            guard !Task.isCancelled, stillCurrent() else { throw CancellationError() }
            guard file.entry.subtitle.id == subtitleID else { throw Failure.changed }
            let prepared = try await file.prepare(episodeClock: episodeClock)
            guard !Task.isCancelled, stillCurrent() else { throw CancellationError() }
            return prepared
        }
    }

    struct File: Sendable {
        let entry: SavedDownloadSubtitle
        let body: Data
        let episodeID: String?

        func prepare(episodeClock: LocalSubtitleEpisodeClock? = nil) async throws -> PreparedExternalSubtitle {
            if entry.timing == .episode {
                guard let episodeClock, let episodeID,
                      (IMDbIdentifierPolicy.canonicalEpisodeID(from: episodeClock.episodeID)
                        ?? episodeClock.episodeID.trimmingCharacters(in: .whitespacesAndNewlines)) == episodeID else {
                    throw ExternalSubtitlePreparationError.episodeClockChanged
                }
            }
            let work = Task.detached(priority: .userInitiated) {
                try PreparedExternalSubtitle.parseBody(body, source: entry.subtitle)
                    .usingLocalFileTiming(entry.timing, episodeClock: episodeClock)
            }
            return try await withTaskCancellationHandler {
                try await work.value
            } onCancel: {
                work.cancel()
            }
        }
    }

    enum Failure: LocalizedError {
        case unavailable, changed, storageFull

        var errorDescription: String? {
            switch self {
            case .unavailable: "Saving subtitles is unavailable for this download right now."
            case .changed: "The saved subtitle changed. Review it and try again."
            case .storageFull: "Saved subtitle storage is full. Forget another saved subtitle, or add this file for this session only."
            }
        }
    }
}
