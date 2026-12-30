import AVFoundation
import Foundation

/// A finite source cannot display a picture at or beyond its end. This is a
/// position failure, not a codec failure or a reason to refresh the link.
struct PlayerSourcePositionMismatch: LocalizedError, Equatable, Sendable {
    let requested: TimeInterval
    let duration: TimeInterval
    var authoredEpisodeStart: TimeInterval? = nil

    static func validate(_ requested: TimeInterval?, duration: TimeInterval) throws {
        guard let requested, requested.isFinite, requested > 0,
              duration.isFinite, duration > 0, requested >= duration else { return }
        throw Self(requested: requested, duration: duration)
    }

    var title: String { authoredEpisodeStart == nil ? "Can’t resume this copy" : "Can’t use this bookmark" }

    var errorDescription: String? {
        if authoredEpisodeStart != nil {
            return "It points to another episode in this file. Your saved position hasn’t changed."
        }
        // Don't format a malformed multi-century checkpoint as a clock.
        guard requested < 1_000 * 3_600, duration < 1_000 * 3_600 else {
            return "The saved position is at or beyond the end of this copy."
        }
        return "Saved at \(requested.formattedDuration). This copy ends at \(duration.formattedDuration)."
    }

    var sourceSwitchMessage: String {
        guard requested < 1_000 * 3_600, duration < 1_000 * 3_600 else {
            return "This copy ends before your playback position. Your video hasn’t changed."
        }
        return "This copy ends at \(duration.formattedDuration) and can’t reach your position (\(requested.formattedDuration)). Your video hasn’t changed."
    }

    struct CheckedLocalDuration: Sendable {
        private struct FileVersion: Equatable, Sendable {
            let device: UInt64
            let inode: UInt64
            let bytes: Int64
            let modified: Date

            init?(_ url: URL) {
                guard let values = try? FileManager.default.attributesOfItem(atPath: url.path),
                      values[.type] as? FileAttributeType == .typeRegular,
                      let device = values[.systemNumber] as? NSNumber, let inode = values[.systemFileNumber] as? NSNumber,
                      let bytes = values[.size] as? NSNumber, bytes.int64Value > 0,
                      let modified = values[.modificationDate] as? Date else { return nil }
                self.device = device.uint64Value
                self.inode = inode.uint64Value
                self.bytes = bytes.int64Value
                self.modified = modified
            }
        }

        private let sourceID: String
        private let file: URL
        private let copyIdentity: String
        private let version: FileVersion
        private let duration: TimeInterval

        /// Do not probe a network or bridge URL. This is a bounded hint for
        /// a managed, self-contained download for which the native asset can
        /// report an end without constructing or replacing a player.
        static func read(for stream: StreamInfo, budget: Duration = .milliseconds(550),
                         loadDuration: @escaping @Sendable (URL) async throws -> TimeInterval = movieDuration) async -> Self? {
            let file = stream.streamURL
            let fileExtension = (stream.fileName as NSString).pathExtension.lowercased()
            guard !Task.isCancelled, let copyIdentity = stream.localCheckpointFingerprint,
                  ["mp4", "m4v", "mov"].contains(fileExtension),
                  file.pathExtension.lowercased() == fileExtension,
                  let version = FileVersion(file) else { return nil }
            let deadline = ContinuousClock.now + budget
            guard let duration = try? await AutomaticPlaybackSourceBudget.resolveLink(until: deadline, operation: {
                try await loadDuration(file)
            }), !Task.isCancelled, duration.isFinite, duration > 0, FileVersion(file) == version else { return nil }
            return .init(sourceID: stream.id, file: file, copyIdentity: copyIdentity, version: version, duration: duration)
        }

        func mismatch(position: TimeInterval?, destination: StreamInfo) -> PlayerSourcePositionMismatch? {
            guard let position, position.isFinite, position >= duration, destination.id == sourceID,
                  destination.streamURL == file, destination.localCheckpointFingerprint == copyIdentity,
                  FileVersion(file) == version else { return nil }
            return .init(requested: position, duration: duration)
        }

        private static func movieDuration(_ file: URL) async throws -> TimeInterval {
            let asset = AVURLAsset(url: file, options: [
                AVURLAssetPreferPreciseDurationAndTimingKey: true,
                AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue,
            ])
            return try await withTaskCancellationHandler {
                try Task.checkCancellation()
                return try await asset.load(.duration).seconds
            } onCancel: {
                asset.cancelLoading()
            }
        }
    }
}

struct PlayerSourcePositionRecovery: Equatable {
    let owner: PlaybackCheckpointIdentity
    let mismatch: PlayerSourcePositionMismatch
    /// The failed UI clears transport intent. A replacement should inherit
    /// the request that got us here, rather than that temporary stopped state.
    let requestsPlayback: Bool

    func handoff(to streamID: String) -> PlayerSourceSwitchHandoff? {
        guard streamID != owner.streamID, mismatch.authoredEpisodeStart == nil else { return nil }
        return .init(destinationStreamID: streamID, episodeID: owner.episodeID,
                     position: mismatch.requested, requestsPlayback: requestsPlayback)
    }
}
