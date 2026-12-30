import Foundation
import GRDB

struct WatchHistory: Codable, Sendable, Identifiable, Equatable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "watch_history"

    var id: String
    var mediaId: String
    var episodeId: String?
    var title: String
    var progress: Double
    var duration: Double
    var quality: String?
    var debridService: String?
    var streamURL: String?
    /// Local file path (in caches) of the last video frame shown when the player closed.
    /// Used as the Continue Watching tile artwork. May be evicted by the OS — always have a fallback.
    var lastFrameImagePath: String?
    /// JSON-encoded `StreamRecoveryContext` so a Continue Watching tap can re-resolve the stream
    /// via debrid without re-searching the indexer. Nil when no recoverable source is known.
    var recoveryContextJSON: String?
    /// Optional digest of the actual managed file watched, never a path or URL.
    var downloadedCopyFingerprint: String?
    var watchedAt: Date
    var isCompleted: Bool
    /// Only manual episode marks have a value. After a mark clears a
    /// checkpoint we can no longer infer which episode was current.
    var isSiblingEpisodeMark: Bool?
    var hasFiniteNumericValues: Bool = true
    private(set) var episodeStartTime: TimeInterval?
    private(set) var episodeEndTime: TimeInterval?

    /// The playhead stays in the source's clock. Only presentation and
    /// Resume eligibility use the proven interval of the selected episode.
    var episodeInterval: Range<TimeInterval>? {
        guard episodeId?.isEmpty == false, hasFiniteNumericValues,
              let start = episodeStartTime, let end = episodeEndTime,
              start.isFinite, end.isFinite, start >= 0, end > start, end <= duration else { return nil }
        return start..<end
    }

    var viewingDuration: TimeInterval {
        guard let interval = episodeInterval else { return duration }
        return interval.upperBound - interval.lowerBound
    }

    var viewedSeconds: TimeInterval { viewedSeconds(at: progress) }

    func viewedSeconds(at sourceTime: TimeInterval) -> TimeInterval {
        max(0, sourceTime - (episodeInterval?.lowerBound ?? 0))
    }

    func remainingSeconds(at sourceTime: TimeInterval) -> TimeInterval? {
        guard hasFiniteNumericValues, viewingDuration.isFinite, viewingDuration > 0,
              sourceTime.isFinite, sourceTime >= 0 else { return nil }
        return max(0, viewingDuration - viewedSeconds(at: sourceTime))
    }

    func viewingFraction(at sourceTime: TimeInterval) -> Double? {
        guard hasFiniteNumericValues, viewingDuration.isFinite, viewingDuration > 0, sourceTime.isFinite else { return nil }
        return min(max(0, viewedSeconds(at: sourceTime) / viewingDuration), 1)
    }

    var progressPercent: Double {
        viewingFraction(at: progress) ?? 0
    }

    var progressString: String {
        let progressMin = Int(exactly: (viewedSeconds / 60).rounded(.down)) ?? 0
        let durationMin = Int(exactly: (viewingDuration / 60).rounded(.down)) ?? 0
        return "\(progressMin)m / \(durationMin)m"
    }

    var remainingString: String {
        let remaining = remainingSeconds(at: progress) ?? 0
        let min = Int(exactly: (remaining / 60).rounded(.down)) ?? 0
        return "\(min)m remaining"
    }

    enum Columns: String, ColumnExpression {
        case id, mediaId, episodeId, title, progress, duration
        case quality, debridService, streamURL, watchedAt, isCompleted
        case lastFrameImagePath, recoveryContextJSON, downloadedCopyFingerprint
        case episodeStartTime, episodeEndTime, isSiblingEpisodeMark
    }

    // The shelf and season lookup filter eligibility before LIMIT. Keep
    // their SQL clock consistent with the validated record, including legacy
    // rows that have neither bound.
    private static let validEpisodeIntervalSQL = """
        NULLIF(episodeId, '') IS NOT NULL AND episodeStartTime >= 0
        AND episodeEndTime > episodeStartTime AND episodeEndTime <= duration
        AND duration <= 1.7976931348623157e308
        """
    static let viewedSecondsSQL = "(progress - CASE WHEN \(validEpisodeIntervalSQL) THEN episodeStartTime ELSE 0 END)"
    static let viewingDurationSQL = "(CASE WHEN \(validEpisodeIntervalSQL) THEN episodeEndTime - episodeStartTime ELSE duration END)"
    static let seriesActivitySQL = "isSiblingEpisodeMark IS NOT 1"
    static let seriesPositionSQL = "\(seriesActivitySQL) AND (isCompleted = 1 OR \(viewedSecondsSQL) >= ?)"

    init(
        id: String,
        mediaId: String,
        episodeId: String? = nil,
        title: String,
        progress: Double,
        duration: Double,
        quality: String? = nil,
        debridService: String? = nil,
        streamURL: String? = nil,
        lastFrameImagePath: String? = nil,
        recoveryContextJSON: String? = nil,
        downloadedCopyFingerprint: String? = nil,
        watchedAt: Date,
        isCompleted: Bool,
        episodeInterval: Range<TimeInterval>? = nil,
        isSiblingEpisodeMark: Bool? = nil
    ) {
        let normalizedDuration = Self.normalizedDuration(duration)
        let normalizedProgress = Self.normalizedProgress(progress, duration: normalizedDuration)

        self.id = id
        self.mediaId = mediaId
        self.episodeId = episodeId
        self.title = title
        self.progress = normalizedProgress
        self.duration = normalizedDuration
        self.quality = Self.normalizedOptionalString(quality)
        self.debridService = Self.normalizedOptionalString(debridService)
        self.streamURL = Self.normalizedOptionalString(streamURL)
        self.lastFrameImagePath = Self.normalizedOptionalString(lastFrameImagePath)
        self.recoveryContextJSON = Self.normalizedOptionalString(recoveryContextJSON)
        self.downloadedCopyFingerprint = downloadedCopyFingerprint
        self.watchedAt = watchedAt
        self.isCompleted = isCompleted
        self.isSiblingEpisodeMark = isCompleted && progress == 1 && duration == 1 && episodeId != nil
            ? isSiblingEpisodeMark : nil
        self.hasFiniteNumericValues = progress.isFinite && duration.isFinite
        episodeStartTime = episodeInterval?.lowerBound
        episodeEndTime = episodeInterval?.upperBound
        if self.episodeInterval == nil {
            episodeStartTime = nil
            episodeEndTime = nil
        }
    }

    init(row: Row) {
        let decodedDuration = (row[Columns.duration] as Double?) ?? 0
        let decodedProgress = (row[Columns.progress] as Double?) ?? 0

        id = (row[Columns.id] as String?) ?? UUID().uuidString
        mediaId = (row[Columns.mediaId] as String?) ?? ""
        episodeId = row[Columns.episodeId]
        title = (row[Columns.title] as String?) ?? ""
        duration = Self.normalizedDuration(decodedDuration)
        progress = Self.normalizedProgress(decodedProgress, duration: duration)
        quality = Self.normalizedOptionalString(row[Columns.quality] as String?)
        debridService = Self.normalizedOptionalString(row[Columns.debridService] as String?)
        streamURL = Self.normalizedOptionalString(row[Columns.streamURL] as String?)
        lastFrameImagePath = Self.normalizedOptionalString(row[Columns.lastFrameImagePath] as String?)
        recoveryContextJSON = Self.normalizedOptionalString(row[Columns.recoveryContextJSON] as String?)
        downloadedCopyFingerprint = row[Columns.downloadedCopyFingerprint]
        watchedAt = Self.valueAsDate(row[Columns.watchedAt.rawValue])
        isCompleted = Self.valueAsBool(row[Columns.isCompleted.rawValue])
        isSiblingEpisodeMark = row.hasColumn(Columns.isSiblingEpisodeMark.rawValue) ? row[Columns.isSiblingEpisodeMark] : nil
        hasFiniteNumericValues = decodedDuration.isFinite && decodedProgress.isFinite
        episodeStartTime = row.hasColumn(Columns.episodeStartTime.rawValue) ? row[Columns.episodeStartTime] : nil
        episodeEndTime = row.hasColumn(Columns.episodeEndTime.rawValue) ? row[Columns.episodeEndTime] : nil
        if episodeInterval == nil {
            episodeStartTime = nil
            episodeEndTime = nil
        }
    }

    func encode(to container: inout PersistenceContainer) {
        let normalized = normalizedForPersistence
        container[Columns.id] = normalized.id
        container[Columns.mediaId] = normalized.mediaId
        container[Columns.episodeId] = normalized.episodeId
        container[Columns.title] = normalized.title
        container[Columns.progress] = normalized.progress
        container[Columns.duration] = normalized.duration
        container[Columns.quality] = normalized.quality
        container[Columns.debridService] = normalized.debridService
        container[Columns.streamURL] = normalized.streamURL
        container[Columns.lastFrameImagePath] = normalized.lastFrameImagePath
        container[Columns.recoveryContextJSON] = normalized.recoveryContextJSON
        container[Columns.downloadedCopyFingerprint] = normalized.downloadedCopyFingerprint
        container[Columns.watchedAt] = normalized.watchedAt
        container[Columns.isCompleted] = normalized.isCompleted
        container[Columns.isSiblingEpisodeMark] = normalized.isSiblingEpisodeMark
        container[Columns.episodeStartTime] = normalized.episodeStartTime
        container[Columns.episodeEndTime] = normalized.episodeEndTime
    }

    var normalizedForPersistence: WatchHistory {
        WatchHistory(
            id: id,
            mediaId: mediaId,
            episodeId: episodeId,
            title: title,
            progress: progress,
            duration: duration,
            quality: quality,
            debridService: debridService,
            streamURL: streamURL,
            lastFrameImagePath: lastFrameImagePath,
            recoveryContextJSON: recoveryContextJSON,
            downloadedCopyFingerprint: downloadedCopyFingerprint,
            watchedAt: watchedAt,
            isCompleted: isCompleted,
            episodeInterval: episodeInterval,
            isSiblingEpisodeMark: isSiblingEpisodeMark
        )
    }

    func matchesPlaybackCopy(_ stream: StreamInfo) -> Bool {
        if let downloadedCopyFingerprint {
            return stream.localCheckpointFingerprint == downloadedCopyFingerprint
        }
        if let direct = savedDirectPlaybackContext {
            return !stream.streamURL.isFileURL && direct.matchesDirectResume(stream.recoveryContext)
                && TorrentResult.directResumeDigest(for: stream) == direct.directResumeDigest
        }
        guard let saved = savedReadyTransfer else { return true }
        guard saved.matches(fileName: stream.fileName, size: stream.sizeBytes) else { return false }
        if stream.streamURL.isFileURL { return stream.debridService == "local" }
        guard let context = stream.recoveryContext, context.effectiveResolutionAuthority == .localDebrid else { return false }
        return saved.matchesHash(context.infoHash)
    }

    private static func normalizedDuration(_ duration: Double) -> Double {
        guard duration.isFinite else { return 0 }
        return max(duration, 0)
    }

    private static func normalizedProgress(_ progress: Double, duration: Double) -> Double {
        guard progress.isFinite else { return 0 }
        let normalizedProgress = max(progress, 0)
        guard duration > 0 else { return normalizedProgress }
        return min(normalizedProgress, duration)
    }

    private static func normalizedOptionalString(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func valueAsDate(_ value: (any DatabaseValueConvertible)?) -> Date {
        guard let value else { return Date() }
        return Date.fromDatabaseValue(value.databaseValue) ?? Date()
    }

    private static func valueAsBool(_ value: (any DatabaseValueConvertible)?) -> Bool {
        guard let value else { return false }
        return Bool.fromDatabaseValue(value.databaseValue) ?? false
    }
}
