import CryptoKit
import Foundation
import GRDB

enum DownloadStatus: String, Codable, Sendable, CaseIterable {
    case queued
    case resolving
    case downloading
    case paused
    case completed
    case failed
    case cancelled

    /// Stops automatic scheduling; paused/failed/cancelled rows require explicit user action.
    var isTerminal: Bool {
        switch self {
        case .completed, .failed, .cancelled, .paused:
            return true
        default:
            return false
        }
    }

    /// Paused transfers can still be explicitly cancelled.
    var canCancel: Bool { self == .paused || !isTerminal }
}

enum DownloadedMediaTypePolicy {
    /// Types the built-in players and macOS media handlers are expected to open as media.
    /// Keeping this list explicit prevents a remote filename from turning the Play action into
    /// a Launch Services trampoline for packages, scripts, disk images, or internet shortcuts.
    static let allowedExtensions: Set<String> = [
        "3g2", "3gp", "avi", "divx", "flv", "m2ts", "m4v", "mkv", "mov", "mp4",
        "mpeg", "mpg", "mts", "ogv", "ts", "webm", "wmv",
    ]

    static func allows(fileName: String) -> Bool {
        let ext = URL(fileURLWithPath: fileName).pathExtension.lowercased()
        return !ext.isEmpty && allowedExtensions.contains(ext)
    }

    static func allows(fileURL: URL) -> Bool {
        fileURL.isFileURL && allows(fileName: fileURL.lastPathComponent)
    }
}

enum DownloadPlaybackPolicy {
    struct CombinedEpisodeResume: Sendable {
        let mediaID: String
        let episodeID: String
        let fingerprint: String
        let position: TimeInterval
        let interval: Range<TimeInterval>

        init?(_ history: WatchHistory?, fingerprint: String?) {
            guard let history, let episodeID = history.episodeId, !episodeID.isEmpty,
                  let fingerprint, fingerprint == history.downloadedCopyFingerprint,
                  let interval = history.episodeInterval, interval.lowerBound > 0,
                  let position = WatchProgressResumePolicy.resumeTime(for: history),
                  interval.contains(position) else { return nil }
            mediaID = history.mediaId
            self.episodeID = episodeID
            self.fingerprint = fingerprint
            self.position = position
            self.interval = interval
        }

        func verifiesChapters(in task: DownloadTask, coordinate: EpisodePlaybackCoordinate) async throws -> Bool {
            guard let inventory = try await DownloadPlaybackPolicy.combinedChapterInventory(in: task),
                  let actual = inventory.interval(for: coordinate, in: task.fileName),
                  abs(actual.lowerBound - interval.lowerBound) < 0.005,
                  abs(actual.upperBound - interval.upperBound) < 0.05 else { return false }
            return actual.contains(position)
        }
    }

    private struct CombinedChapterInventory: Sendable {
        let duration: TimeInterval
        let chapters: [VPPlayerEngine.ChapterInfo]

        func interval(for coordinate: EpisodePlaybackCoordinate, in fileName: String) -> Range<TimeInterval>? {
            guard let placement = EpisodeTokenMatcher.combinedEpisodePlacement(in: fileName,
                      for: .init(season: coordinate.season, episode: coordinate.episode)),
                  let bounds = bounds(for: coordinate, in: fileName),
                  placement.following == nil || bounds.followingStart != nil,
                  let start = bounds.start, start < (bounds.followingStart ?? duration) else { return nil }
            return start..<(bounds.followingStart ?? duration)
        }

        func bounds(for coordinate: EpisodePlaybackCoordinate, in fileName: String) -> PlayerEpisodeChapterBounds? {
            PlayerEpisodeChapterBounds.resolve(coordinate: coordinate, fileName: fileName,
                                               chapters: chapters, duration: duration)
        }
    }

    static func combinedWatchInterval(in task: DownloadTask, for coordinate: EpisodePlaybackCoordinate) async throws
        -> Range<TimeInterval>? {
        guard let inventory = try await combinedChapterInventory(in: task) else { return nil }
        if let interval = inventory.interval(for: coordinate, in: task.fileName) { return interval }
        // The first episode is the only one allowed to use file zero.
        // Even then require its named opening and the next named boundary.
        guard let bounds = inventory.bounds(for: coordinate, in: task.fileName),
              !bounds.hasEarlierEpisode, bounds.chapter.startTime == 0, let end = bounds.followingStart,
              EpisodeTokenMatcher.combinedEpisodePlacement(in: task.fileName,
                for: .init(season: coordinate.season, episode: coordinate.episode))?.first == coordinate.episode
        else { return nil }
        return 0..<end
    }

    /// A completed file can prove its immediate neighbor, not a jump over
    /// missing episode numbers or a season boundary.
    static func combinedSuccessorInterval(in task: DownloadTask, from: EpisodePlaybackCoordinate,
                                          to target: EpisodePlaybackCoordinate,
                                          completedBounds: Range<TimeInterval>? = nil) async throws -> Range<TimeInterval>? {
        guard from.season == target.season, from.episode < 10_000, from.episode + 1 == target.episode,
              EpisodeTokenMatcher.combinedEpisodePlacement(in: task.fileName,
                  for: .init(season: from.season, episode: from.episode))?.following == target.episode,
              let inventory = try await combinedChapterInventory(in: task),
              let interval = inventory.interval(for: target, in: task.fileName),
              let preceding = inventory.bounds(for: from, in: task.fileName),
              preceding.followingStart == interval.lowerBound else { return nil }
        if let completedBounds {
            guard abs((preceding.start ?? 0) - completedBounds.lowerBound) < 0.005,
                  abs(interval.lowerBound - completedBounds.upperBound) < 0.05 else { return nil }
        }
        return interval
    }

    private static func combinedChapterInventory(in task: DownloadTask) async throws -> CombinedChapterInventory? {
        guard let url = task.destinationURL, url.isFileURL else { return nil }
        let container: NativeMediaInput.Container
        switch url.pathExtension.lowercased() {
        case "mkv", "webm": container = .matroska
        case "mp4", "m4v", "mov": container = .isoBaseMedia
        default: return nil
        }
        do {
            return try await AutomaticPlaybackSourceBudget.resolveLink(until: ContinuousClock.now + .seconds(2)) {
                try await readChapterInventory(url, container: container)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
    }

    @concurrent
    private static func readChapterInventory(_ url: URL, container: NativeMediaInput.Container) async throws
        -> CombinedChapterInventory? {
        let reader = try NativeMediaFileReader(url: url)
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let input = try NativeMediaInput(reader: reader, container: container)
            guard let inventory = try input.completeEpisodeChapters() else { return nil }
            try Task.checkCancellation()
            return .init(duration: inventory.duration, chapters: inventory.chapters)
        } onCancel: {
            reader.cancel()
        }
    }

    enum RecordedRelease: Equatable, Sendable {
        case torrent(String)
        case direct

        init?(_ context: StreamRecoveryContext?) {
            guard let context else { return nil }
            if context.directResumeDigest != nil { self = .direct }
            else if let hash = DebridHashValidator.normalizedInfoHash(context.infoHash) { self = .torrent(hash) }
            else { return nil }
        }
    }

    static func downloadsDirectory(fileManager: FileManager = .default) -> URL {
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        return appSupport.appendingPathComponent("VPStudio", isDirectory: true)
            .appendingPathComponent("Downloads", isDirectory: true)
    }

    static func managedDestination(fromStoredPath storedPath: String?, in directory: URL,
                                   expectedBytes: Int64?) -> URL? {
        guard let path = storedPath?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty else { return nil }
        let url = URL(fileURLWithPath: path)
        let fileComponents = url.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        let directoryComponents = directory.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        if fileComponents.count > directoryComponents.count,
           zip(directoryComponents, fileComponents).allSatisfy({ $0 == $1 }) {
            return url.standardizedFileURL
        }
        return DownloadContainerRelocationPolicy.relocatedURL(
            for: url, downloadsDirectory: directory, expectedBytes: expectedBytes
        )
    }

    static func validatedCopy(_ task: DownloadTask, in directory: URL) -> DownloadTask? {
        guard task.status == .completed,
              let url = managedDestination(fromStoredPath: task.destinationPath, in: directory,
                                          expectedBytes: task.expectedPlaybackBytes),
              isAvailable(url, expectedBytes: task.expectedPlaybackBytes) else { return nil }
        var copy = task
        copy.destinationPath = url.path
        return copy
    }

    /// A known release remains the preferred cut. Without a saved release,
    /// don't silently pick one of several available files for the checkpoint.
    static func unambiguousResumeCopy(_ candidates: [DownloadTask], in directory: URL,
                                      savedFileName: String?, savedFileSize: Int64?,
                                      savedCopyFingerprint: String? = nil, savedReleaseHash: String? = nil) -> DownloadTask? {
        var result: DownloadTask?
        for task in candidates {
            if let savedCopyFingerprint, fingerprint(for: task) != savedCopyFingerprint { continue }
            if let savedFileName, task.fileName != savedFileName { continue }
            if let savedFileSize, savedFileSize > 0, task.expectedPlaybackBytes != savedFileSize { continue }
            // Older downloads may have no provenance. But a recorded
            // different release outweighs matching filenames and bytes.
            if let savedReleaseHash, let recorded = RecordedRelease(task.recoveryContext),
               recorded != .torrent(savedReleaseHash) { continue }
            guard let copy = validatedCopy(task, in: directory) else { continue }
            guard result == nil else { return nil }
            result = copy
        }
        return result
    }

    /// Persist the identity of the selected managed download without storing
    /// its URL or depending on the container's potentially relocated path.
    static func fingerprint(for task: DownloadTask) -> String? {
        guard task.status == .completed, !task.id.isEmpty, let destination = task.destinationURL,
              DownloadedMediaTypePolicy.allows(fileURL: destination) else { return nil }
        let fields = ["download-copy-v1", task.id, task.fileName, destination.lastPathComponent,
                      task.expectedPlaybackBytes.map(String.init) ?? ""]
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        guard let data = try? encoder.encode(fields) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func isAvailable(_ url: URL, expectedBytes: Int64?) -> Bool {
        guard DownloadedMediaTypePolicy.allows(fileURL: url),
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size > 0 else { return false }
        guard let expectedBytes, expectedBytes > 0 else { return true }
        return Int64(size) == expectedBytes
    }

    static func sessionRequest(for task: DownloadTask, cachedEpisodes: [String: Episode] = [:]) -> PlayerSessionRequest? {
        guard task.status == .completed, let url = task.destinationURL,
              DownloadedMediaTypePolicy.allows(fileURL: url) else { return nil }
        var stream = StreamInfo(
            streamURL: url, quality: .unknown, codec: .unknown, audio: .unknown,
            source: .unknown, hdr: .sdr, fileName: task.fileName,
            sizeBytes: task.totalBytes, debridService: "local"
        )
        stream.downloadedCopyFingerprint = fingerprint(for: task)
        stream.managedDownloadID = task.id
        let verified = PlayerSavedEpisode(download: task, cachedEpisodes: cachedEpisodes)
        let episodeDetails: PlayerEpisodeDetails?
        if let verified {
            episodeDetails = PlayerEpisodeDetails(verified.episode)
        } else if let id = task.episodeId, let season = task.seasonNumber, let episode = task.episodeNumber,
           let coordinate = EpisodePlaybackCoordinate(season: season, episode: episode),
           EpisodePlaybackCoordinate(episodeID: id).map({ $0 == coordinate }) ?? true {
            episodeDetails = PlayerEpisodeDetails(Episode(id: id, mediaId: task.mediaId,
                seasonNumber: season, episodeNumber: episode, title: task.episodeTitle))
        } else {
            episodeDetails = nil
        }
        return PlayerSessionRequest(
            stream: stream,
            mediaTitle: task.mediaTitle.isEmpty ? task.displayTitle : task.mediaTitle,
            mediaId: task.mediaId, posterPath: task.posterPath, episodeId: task.episodeId,
            episodeDisplayTitle: verified?.episode.displayTitle ?? PlayerEpisodeDisplayPolicy.label(
                season: task.seasonNumber, episode: task.episodeNumber, title: task.episodeTitle
            ),
            pendingNextEpisodeLookup: verified.flatMap {
                EpisodePlaybackCoordinate(season: $0.episode.seasonNumber, episode: $0.episode.episodeNumber)
            },
            episodeDetails: episodeDetails
        )
    }
}

enum DownloadContainerRelocationPolicy {
    /// Resolve only a preserved managed media file, never a basename search or an old-container read.
    static func relocatedURL(for storedURL: URL, downloadsDirectory: URL, expectedBytes: Int64?) -> URL? {
        guard storedURL.isFileURL, downloadsDirectory.isFileURL,
              let expectedBytes, expectedBytes > 0,
              DownloadedMediaTypePolicy.allows(fileName: storedURL.lastPathComponent),
              !FileManager.default.fileExists(atPath: storedURL.path) else { return nil }
        let directory = downloadsDirectory.standardizedFileURL.resolvingSymlinksInPath()
        let storedDirectory = storedURL.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath()
        guard let currentContainer = container(for: directory),
              let oldContainer = container(for: storedDirectory),
              oldContainer.pathComponents != currentContainer.pathComponents,
              oldContainer.deletingLastPathComponent().pathComponents == currentContainer.deletingLastPathComponent().pathComponents else { return nil }

        let candidate = directory.appendingPathComponent(storedURL.lastPathComponent)
        guard let values = try? candidate.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, Int64(size) == expectedBytes,
              candidate.resolvingSymlinksInPath().deletingLastPathComponent().pathComponents == directory.pathComponents else { return nil }
        return candidate
    }

    private static func container(for directory: URL) -> URL? {
        guard Array(directory.pathComponents.suffix(4)) == ["Library", "Application Support", "VPStudio", "Downloads"] else { return nil }
        var root = directory
        for _ in 0..<4 { root.deleteLastPathComponent() }
        let family = root.deletingLastPathComponent()
        guard UUID(uuidString: root.lastPathComponent) != nil,
              Array(family.pathComponents.suffix(3)) == ["Containers", "Data", "Application"] else { return nil }
        return root
    }
}

struct DownloadTask: Codable, Sendable, Identifiable, Equatable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "download_tasks"

    var id: String
    var mediaId: String
    var episodeId: String?
    private var persistedStreamURLStorage: String?
    var fileName: String
    var status: DownloadStatus
    var progress: Double
    var bytesWritten: Int64
    var totalBytes: Int64?
    var destinationPath: String?
    var errorMessage: String?
    var mediaTitle: String
    var mediaType: String
    var posterPath: String?
    var seasonNumber: Int?
    var episodeNumber: Int?
    var episodeTitle: String?
    var recoveryContextJSON: String?
    var expectedBytes: Int64?
    var resumeDataBase64: String?
    var createdAt: Date
    var updatedAt: Date

    var streamURL: String {
        get { persistedStreamURLStorage ?? "" }
        set { persistedStreamURLStorage = Self.normalizedStreamURL(newValue, status: status) }
    }

    var persistedStreamURL: String? {
        persistedStreamURLStorage
    }

    var destinationURL: URL? {
        guard let destinationPath else { return nil }
        return URL(fileURLWithPath: destinationPath)
    }

    var expectedPlaybackBytes: Int64? {
        expectedBytes ?? (bytesWritten > 0 ? bytesWritten : totalBytes)
    }

    var displayTitle: String {
        if let s = seasonNumber, let e = episodeNumber {
            let epLabel = "S\(String(format: "%02d", s))E\(String(format: "%02d", e))"
            if let epTitle = episodeTitle, !epTitle.isEmpty {
                return "\(epLabel) - \(epTitle)"
            }
            return epLabel
        }
        return mediaTitle.isEmpty ? fileName : mediaTitle
    }

    var posterURL: URL? {
        MediaArtworkURLPolicy.url(for: posterPath, legacyTMDBSizePath: "w342")
    }

    var episodeSortKey: Int {
        let season = seasonNumber ?? 0
        let episode = episodeNumber ?? 0
        let (seasonComponent, multipliedOverflow) = season.multipliedReportingOverflow(by: 10_000)
        guard !multipliedOverflow else {
            return season >= 0 ? Int.max : Int.min
        }
        let (key, addedOverflow) = seasonComponent.addingReportingOverflow(episode)
        guard !addedOverflow else {
            return episode >= 0 ? Int.max : Int.min
        }
        return key
    }

    var episodeSortCoordinates: (season: Int, episode: Int) {
        (seasonNumber ?? 0, episodeNumber ?? 0)
    }

    var recoveryContext: StreamRecoveryContext? {
        get {
            guard let json = recoveryContextJSON,
                  let data = json.data(using: .utf8) else { return nil }
            return try? JSONDecoder().decode(StreamRecoveryContext.self, from: data)
        }
        set {
            guard let value = newValue,
                  let data = try? JSONEncoder().encode(value) else {
                recoveryContextJSON = nil
                return
            }
            recoveryContextJSON = String(data: data, encoding: .utf8)
        }
    }

    var resumeData: Data? {
        get {
            guard let resumeDataBase64,
                  let data = Data(base64Encoded: resumeDataBase64) else { return nil }
            return data
        }
        set {
            resumeDataBase64 = Self.normalizedResumeDataBase64(
                newValue?.base64EncodedString(),
                status: status
            )
        }
    }

    enum Columns: String, ColumnExpression {
        case id, mediaId, episodeId, streamURL, fileName
        case status, progress, bytesWritten, totalBytes
        case destinationPath, errorMessage
        case mediaTitle, mediaType, posterPath
        case seasonNumber, episodeNumber, episodeTitle
        case recoveryContextJSON, expectedBytes, resumeDataBase64
        case createdAt, updatedAt
    }

    enum CodingKeys: String, CodingKey {
        case id
        case mediaId
        case episodeId
        case streamURL
        case fileName
        case status
        case progress
        case bytesWritten
        case totalBytes
        case destinationPath
        case errorMessage
        case mediaTitle
        case mediaType
        case posterPath
        case seasonNumber
        case episodeNumber
        case episodeTitle
        case recoveryContextJSON
        case expectedBytes
        case resumeDataBase64
        case createdAt
        case updatedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedStatus = try container.decode(DownloadStatus.self, forKey: .status)
        let decodedProgress = try container.decode(Double.self, forKey: .progress)
        let decodedBytesWritten = try container.decode(Int64.self, forKey: .bytesWritten)
        let decodedTotalBytes = try container.decodeIfPresent(Int64.self, forKey: .totalBytes)
        let decodedExpectedBytes = try container.decodeIfPresent(Int64.self, forKey: .expectedBytes)

        id = try container.decode(String.self, forKey: .id)
        mediaId = try container.decode(String.self, forKey: .mediaId)
        episodeId = try container.decodeIfPresent(String.self, forKey: .episodeId)
        status = decodedStatus
        persistedStreamURLStorage = Self.normalizedStreamURL(
            try container.decodeIfPresent(String.self, forKey: .streamURL),
            status: decodedStatus
        )
        fileName = try container.decode(String.self, forKey: .fileName)
        progress = Self.normalizedProgress(for: decodedProgress, status: decodedStatus)
        bytesWritten = Self.normalizedByteCount(decodedBytesWritten) ?? 0
        totalBytes = Self.normalizedByteCount(decodedTotalBytes)
        destinationPath = try container.decodeIfPresent(String.self, forKey: .destinationPath)
        errorMessage = try container.decodeIfPresent(String.self, forKey: .errorMessage)
        mediaTitle = try container.decode(String.self, forKey: .mediaTitle)
        mediaType = try container.decode(String.self, forKey: .mediaType)
        posterPath = try container.decodeIfPresent(String.self, forKey: .posterPath)
        seasonNumber = try container.decodeIfPresent(Int.self, forKey: .seasonNumber)
        episodeNumber = try container.decodeIfPresent(Int.self, forKey: .episodeNumber)
        episodeTitle = try container.decodeIfPresent(String.self, forKey: .episodeTitle)
        recoveryContextJSON = try container.decodeIfPresent(String.self, forKey: .recoveryContextJSON)
        expectedBytes = Self.normalizedByteCount(decodedExpectedBytes)
        resumeDataBase64 = Self.normalizedResumeDataBase64(
            try container.decodeIfPresent(String.self, forKey: .resumeDataBase64),
            status: decodedStatus
        )
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
    }

    func encode(to encoder: Encoder) throws {
        let sanitized = sanitizedForPersistence
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(sanitized.id, forKey: .id)
        try container.encode(sanitized.mediaId, forKey: .mediaId)
        try container.encodeIfPresent(sanitized.episodeId, forKey: .episodeId)
        try container.encodeIfPresent(sanitized.persistedStreamURLStorage, forKey: .streamURL)
        try container.encode(sanitized.fileName, forKey: .fileName)
        try container.encode(sanitized.status, forKey: .status)
        try container.encode(sanitized.progress, forKey: .progress)
        try container.encode(sanitized.bytesWritten, forKey: .bytesWritten)
        try container.encodeIfPresent(sanitized.totalBytes, forKey: .totalBytes)
        try container.encodeIfPresent(sanitized.destinationPath, forKey: .destinationPath)
        try container.encodeIfPresent(sanitized.errorMessage, forKey: .errorMessage)
        try container.encode(sanitized.mediaTitle, forKey: .mediaTitle)
        try container.encode(sanitized.mediaType, forKey: .mediaType)
        try container.encodeIfPresent(sanitized.posterPath, forKey: .posterPath)
        try container.encodeIfPresent(sanitized.seasonNumber, forKey: .seasonNumber)
        try container.encodeIfPresent(sanitized.episodeNumber, forKey: .episodeNumber)
        try container.encodeIfPresent(sanitized.episodeTitle, forKey: .episodeTitle)
        try container.encodeIfPresent(sanitized.recoveryContextJSON, forKey: .recoveryContextJSON)
        try container.encodeIfPresent(sanitized.expectedBytes, forKey: .expectedBytes)
        try container.encodeIfPresent(sanitized.resumeDataBase64, forKey: .resumeDataBase64)
        try container.encode(sanitized.createdAt, forKey: .createdAt)
        try container.encode(sanitized.updatedAt, forKey: .updatedAt)
    }

    func encode(to container: inout PersistenceContainer) {
        let sanitized = sanitizedForPersistence
        container[Columns.id] = sanitized.id
        container[Columns.mediaId] = sanitized.mediaId
        container[Columns.episodeId] = sanitized.episodeId
        container[Columns.streamURL] = sanitized.persistedStreamURLStorage
        container[Columns.fileName] = sanitized.fileName
        container[Columns.status] = sanitized.status.rawValue
        container[Columns.progress] = sanitized.progress
        container[Columns.bytesWritten] = sanitized.bytesWritten
        container[Columns.totalBytes] = sanitized.totalBytes
        container[Columns.destinationPath] = sanitized.destinationPath
        container[Columns.errorMessage] = sanitized.errorMessage
        container[Columns.mediaTitle] = sanitized.mediaTitle
        container[Columns.mediaType] = sanitized.mediaType
        container[Columns.posterPath] = sanitized.posterPath
        container[Columns.seasonNumber] = sanitized.seasonNumber
        container[Columns.episodeNumber] = sanitized.episodeNumber
        container[Columns.episodeTitle] = sanitized.episodeTitle
        container[Columns.recoveryContextJSON] = sanitized.recoveryContextJSON
        container[Columns.expectedBytes] = sanitized.expectedBytes
        container[Columns.resumeDataBase64] = sanitized.resumeDataBase64
        container[Columns.createdAt] = sanitized.createdAt
        container[Columns.updatedAt] = sanitized.updatedAt
    }

    init(row: Row) {
        let decodedID: String? = row[Columns.id]
        let decodedMediaId: String? = row[Columns.mediaId]
        let decodedFileName = (row[Columns.fileName] as String?)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let parsedStatusValue = (row[Columns.status] as String?) ?? DownloadStatus.queued.rawValue
        let parsedStatus = DownloadStatus(rawValue: parsedStatusValue) ?? .queued
        let parsedProgress = Self.normalizedProgress(for: Self.valueAsDouble(row[Columns.progress]), status: parsedStatus)
        let parsedBytesWritten = max(0, Self.valueAsInt64(row[Columns.bytesWritten]))
        let parsedStreamURL = Self.normalizedStreamURL(row[Columns.streamURL] as String?, status: parsedStatus)
        let parsedMediaTitle = (row[Columns.mediaTitle] as String?) ?? ""
        let parsedMediaType = (row[Columns.mediaType] as String?) ?? "movie"
        let parsedFileName = {
            if let decodedFileName, !decodedFileName.isEmpty {
                return decodedFileName
            }
            return "download-\(decodedID ?? UUID().uuidString).mp4"
        }()
        let parsedResumeData = Self.normalizedResumeDataBase64(row[Columns.resumeDataBase64] as String?, status: parsedStatus)
        let parsedExpectedBytes = Self.normalizedByteCount(row[Columns.expectedBytes] as Int64?)
        let parsedTotalBytes = Self.normalizedByteCount(row[Columns.totalBytes] as Int64?)
        let parsedDestinationPath = row[Columns.destinationPath] as String?
        let parsedErrorMessage = row[Columns.errorMessage] as String?
        let parsedEpisodeID: String? = row[Columns.episodeId]
        let parsedPosterPath: String? = row[Columns.posterPath]
        let parsedSeasonNumber: Int? = row[Columns.seasonNumber]
        let parsedEpisodeNumber: Int? = row[Columns.episodeNumber]
        let parsedEpisodeTitle: String? = row[Columns.episodeTitle]
        let parsedRecoveryContext: String? = row[Columns.recoveryContextJSON]
        let parsedCreatedAt = Self.valueAsDate(row[Columns.createdAt.rawValue]) ?? Date()
        let parsedUpdatedAt = Self.valueAsDate(row[Columns.updatedAt.rawValue]) ?? parsedCreatedAt

        id = decodedID ?? UUID().uuidString
        mediaId = decodedMediaId ?? ""
        episodeId = parsedEpisodeID
        persistedStreamURLStorage = parsedStreamURL
        fileName = parsedFileName
        status = parsedStatus
        progress = parsedProgress
        bytesWritten = parsedBytesWritten
        totalBytes = parsedTotalBytes
        destinationPath = parsedDestinationPath
        errorMessage = parsedErrorMessage
        mediaTitle = parsedMediaTitle
        mediaType = parsedMediaType
        posterPath = parsedPosterPath
        seasonNumber = parsedSeasonNumber
        episodeNumber = parsedEpisodeNumber
        episodeTitle = parsedEpisodeTitle
        recoveryContextJSON = parsedRecoveryContext
        expectedBytes = parsedExpectedBytes
        resumeDataBase64 = parsedResumeData
        createdAt = parsedCreatedAt
        updatedAt = parsedUpdatedAt
    }

    private static func valueAsDouble(_ value: DatabaseValueConvertible?) -> Double {
        if let value = value as? Double {
            return value
        }
        if let value = value as? Int64 {
            return Double(value)
        }
        if let value = value as? Int {
            return Double(value)
        }
        if let value = value as? Float {
            return Double(value)
        }
        return 0
    }

    private static func valueAsInt64(_ value: DatabaseValueConvertible?) -> Int64 {
        if let value = value as? Int64 {
            return value
        }
        if let value = value as? Int {
            return Int64(value)
        }
        return 0
    }

    private static func valueAsDate(_ value: DatabaseValueConvertible?) -> Date? {
        guard let value else { return nil }
        return Date.fromDatabaseValue(value.databaseValue)
    }

    init(
        id: String = UUID().uuidString,
        mediaId: String,
        episodeId: String? = nil,
        streamURL: String? = nil,
        fileName: String,
        status: DownloadStatus = .queued,
        progress: Double = 0,
        bytesWritten: Int64 = 0,
        totalBytes: Int64? = nil,
        destinationPath: String? = nil,
        errorMessage: String? = nil,
        mediaTitle: String = "",
        mediaType: String = "movie",
        posterPath: String? = nil,
        seasonNumber: Int? = nil,
        episodeNumber: Int? = nil,
        episodeTitle: String? = nil,
        recoveryContextJSON: String? = nil,
        expectedBytes: Int64? = nil,
        resumeDataBase64: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date? = nil
    ) {
        self.id = id
        self.mediaId = mediaId
        self.episodeId = episodeId
        self.persistedStreamURLStorage = Self.normalizedStreamURL(streamURL, status: status)
        self.fileName = fileName
        self.status = status
        self.progress = Self.normalizedProgress(for: progress, status: status)
        self.bytesWritten = Self.normalizedByteCount(bytesWritten) ?? 0
        self.totalBytes = Self.normalizedByteCount(totalBytes)
        self.destinationPath = destinationPath
        self.errorMessage = errorMessage
        self.mediaTitle = mediaTitle
        self.mediaType = mediaType
        self.posterPath = posterPath
        self.seasonNumber = seasonNumber
        self.episodeNumber = episodeNumber
        self.episodeTitle = episodeTitle
        self.recoveryContextJSON = recoveryContextJSON
        self.expectedBytes = Self.normalizedByteCount(expectedBytes)
        self.resumeDataBase64 = Self.normalizedResumeDataBase64(resumeDataBase64, status: status)
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
    }

    var sanitizedForPersistence: DownloadTask {
        DownloadTask(
            id: id,
            mediaId: mediaId,
            episodeId: episodeId,
            streamURL: persistedStreamURLStorage,
            fileName: fileName,
            status: status,
            progress: progress,
            bytesWritten: bytesWritten,
            totalBytes: totalBytes,
            destinationPath: destinationPath,
            errorMessage: errorMessage,
            mediaTitle: mediaTitle,
            mediaType: mediaType,
            posterPath: posterPath,
            seasonNumber: seasonNumber,
            episodeNumber: episodeNumber,
            episodeTitle: episodeTitle,
            recoveryContextJSON: recoveryContextJSON,
            expectedBytes: expectedBytes,
            resumeDataBase64: resumeDataBase64,
            createdAt: createdAt,
            updatedAt: updatedAt
        )
    }

    var redactedForRecoveryBackedPersistence: DownloadTask {
        var redacted = sanitizedForPersistence
        redacted.persistedStreamURLStorage = nil
        redacted.resumeDataBase64 = nil
        return redacted
    }

    private static func normalizedStreamURL(_ raw: String?, status: DownloadStatus) -> String? {
        guard status != .completed else { return nil }
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func normalizedProgress(for value: Double, status: DownloadStatus) -> Double {
        if status == .completed {
            return 1
        }
        return min(max(value, 0), 1)
    }

    private static func normalizedResumeDataBase64(_ raw: String?, status: DownloadStatus) -> String? {
        guard status != .completed else { return nil }
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        guard Data(base64Encoded: trimmed) != nil else {
            return nil
        }
        return trimmed
    }

    private static func normalizedByteCount(_ value: Int64?) -> Int64? {
        guard let value, value > 0 else { return nil }
        return value
    }
}
