import Foundation

/// VPStudio's extension to the IMDb-style columns in History.csv.
/// Only completed activity is portable here; playback links, source
/// recovery, credentials, and local frame paths never enter the format.
struct LibraryCSVHistory: Sendable {
    enum Column: String, CaseIterable {
        case version = "VPStudio History Version"
        case episodeID = "VPStudio Episode ID"
        case season = "VPStudio Season"
        case episode = "VPStudio Episode"
        case watchedAt = "VPStudio Watched At Milliseconds"
        case progress = "VPStudio Progress Seconds"
        case duration = "VPStudio Duration Seconds"
        case tmdbID = "VPStudio TMDb ID"

        var key: String { rawValue.lowercased().filter { !$0.isWhitespace } }
    }

    enum FormatError: LocalizedError {
        case invalidHeader, invalidRows, unsupportedIdentity

        var errorDescription: String? {
            switch self {
            case .invalidHeader: "This VPStudio History CSV is missing columns or contains duplicate columns."
            case .invalidRows: "No valid VPStudio History entries were found. Check the file version and contents."
            case .unsupportedIdentity: "History includes an entry with an episode ID or watch time that can’t be exported safely."
            }
        }
    }

    let episodeID: String?
    let coordinate: EpisodePlaybackCoordinate?
    let watchedAtMilliseconds: Int64
    let progress: Double
    let duration: Double
    let tmdbID: Int?

    var watchedAt: Date { Date(timeIntervalSince1970: Double(watchedAtMilliseconds) / 1_000) }

    init?(row: [String: String], type: MediaType) {
        func value(_ column: Column) -> String { row[column.key] ?? "" }
        let rawID = value(.episodeID)
        let season = value(.season), episode = value(.episode)
        let rawTMDb = value(.tmdbID)
        guard value(.version) == "1",
              let milliseconds = Int64(value(.watchedAt)),
              let progress = Double(value(.progress)), let duration = Double(value(.duration)),
              rawID.isEmpty || type == .series,
              rawTMDb.isEmpty || (Int(rawTMDb) ?? 0) > 0 else { return nil }
        let coordinate: EpisodePlaybackCoordinate?
        if season.isEmpty, episode.isEmpty {
            coordinate = nil
        } else {
            guard !rawID.isEmpty, let seasonNumber = Int(season), let episodeNumber = Int(episode),
                  let pair = EpisodePlaybackCoordinate(season: seasonNumber, episode: episodeNumber) else { return nil }
            coordinate = pair
        }
        self.init(episodeID: rawID.isEmpty ? nil : rawID, coordinate: coordinate, milliseconds: milliseconds,
                  progress: progress, duration: duration, tmdbID: Int(rawTMDb))
    }

    init?(record: WatchHistory, catalogEpisode: Episode?, tmdbID: Int?) {
        let rawTimestamp = (record.watchedAt.timeIntervalSince1970 * 1_000).rounded()
        guard record.hasFiniteNumericValues, rawTimestamp.isFinite,
              rawTimestamp >= 0, rawTimestamp <= Double(Self.latestTimestamp) else { return nil }
        let coordinate = catalogEpisode.flatMap {
            EpisodePlaybackCoordinate(season: $0.seasonNumber, episode: $0.episodeNumber)
        }
        self.init(episodeID: record.episodeId, coordinate: coordinate, milliseconds: Int64(rawTimestamp),
                  progress: record.progress, duration: record.duration, tmdbID: tmdbID)
    }

    private init?(episodeID: String?, coordinate: EpisodePlaybackCoordinate?, milliseconds: Int64,
                  progress: Double, duration: Double, tmdbID: Int?) {
        guard (0...Self.latestTimestamp).contains(milliseconds),
              duration.isFinite, (0...Double(Int32.max)).contains(duration),
              progress.isFinite, (0...Double(Int32.max)).contains(progress),
              duration == 0 || progress <= duration else { return nil }
        if let episodeID {
            let bytes = episodeID.utf8
            guard (1...256).contains(bytes.count), let first = bytes.first, Self.isAlphanumeric(first),
                  bytes.allSatisfy({ Self.isAlphanumeric($0) || $0 == 45 || $0 == 46 || $0 == 95 }) else { return nil }
            if let coordinate, let encoded = EpisodePlaybackCoordinate(episodeID: episodeID),
               coordinate != encoded { return nil }
        }
        self.episodeID = episodeID.flatMap { IMDbIdentifierPolicy.canonicalEpisodeID(from: $0) ?? $0 }
        self.coordinate = coordinate
        watchedAtMilliseconds = milliseconds
        self.progress = progress
        self.duration = duration
        self.tmdbID = tmdbID.flatMap { $0 > 0 ? $0 : nil }
    }

    var csvFields: [String] {
        ["1", episodeID ?? "", coordinate.map { String($0.season) } ?? "", coordinate.map { String($0.episode) } ?? "",
         String(watchedAtMilliseconds), String(progress), String(duration), tmdbID.map(String.init) ?? ""]
    }

    private static let latestTimestamp: Int64 = 253_402_300_799_999

    private static func isAlphanumeric(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
    }
}
