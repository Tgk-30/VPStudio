import Foundation

/// Summary of a CSV export operation.
struct LibraryCSVExportSummary: Sendable, Equatable {
    var filesWritten: Int = 0
    var totalItemsExported: Int = 0
    var folderNames: [String] = []
}

/// Exports library entries as IMDb-compatible CSV files.
/// Each folder/list becomes a separate CSV file inside an output directory.
actor LibraryCSVExportService {
    private let database: DatabaseManager

    init(database: DatabaseManager) {
        self.database = database
    }

    /// Exports all library lists and folders as IMDb-compatible CSVs into a temporary directory.
    /// Returns the directory URL containing all CSV files and a summary.
    func exportAll() async throws -> (directoryURL: URL, summary: LibraryCSVExportSummary) {
        let outputDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("VPStudio-Export-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
        var complete = false
        defer {
            if !complete { try? FileManager.default.removeItem(at: outputDir) }
        }

        var summary = LibraryCSVExportSummary()
        var reservedFileNames: Set<String> = []

        // Export each list type
        for listType in UserLibraryEntry.ListType.allCases {
            let folders = try await database.fetchAllLibraryFolders(listType: listType)

            if listType == .history {
                // History has no folders — export as a single file
                let (csv, count) = try await exportHistory()
                if count > 0 {
                    let fileName = uniqueFileName(baseName: "History", reserved: &reservedFileNames)
                    let fileURL = outputDir.appendingPathComponent(fileName)
                    try csv.write(to: fileURL, atomically: true, encoding: .utf8)
                    summary.filesWritten += 1
                    summary.totalItemsExported += count
                    summary.folderNames.append("History")
                }
                continue
            }

            // For watchlist/favorites, export each folder separately
            for folder in folders {
                let entries = try await database.fetchLibraryEntries(
                    listType: listType,
                    folderId: folder.id
                )
                guard !entries.isEmpty else { continue }

                let mediaIds = entries.map(\.mediaId)
                let mediaItems = try await fetchMediaItems(for: mediaIds)
                let ratings = try await fetchRatings(for: mediaIds, mediaItems: mediaItems)

                let csv = buildLibraryCSV(
                    entries: entries,
                    mediaItems: mediaItems,
                    ratings: ratings,
                    listType: listType
                )

                let displayName = folder.isSystem ? listType.displayName : folder.name
                let baseName = folder.isSystem ? displayName : "\(listType.displayName) - \(displayName)"
                let fileName = uniqueFileName(baseName: baseName, reserved: &reservedFileNames)
                let fileURL = outputDir.appendingPathComponent(fileName)
                try csv.write(to: fileURL, atomically: true, encoding: .utf8)
                summary.filesWritten += 1
                summary.totalItemsExported += entries.count
                summary.folderNames.append(displayName)
            }
        }

        complete = true
        return (outputDir, summary)
    }

    /// Exports a single list/folder as an IMDb-compatible CSV string.
    func exportFolder(
        listType: UserLibraryEntry.ListType,
        folderId: String?
    ) async throws -> (csv: String, itemCount: Int) {
        if listType == .history {
            return try await exportHistory()
        }

        let entries = try await database.fetchLibraryEntries(
            listType: listType,
            folderId: folderId
        )
        let mediaIds = entries.map(\.mediaId)
        let mediaItems = try await fetchMediaItems(for: mediaIds)
        let ratings = try await fetchRatings(for: mediaIds, mediaItems: mediaItems)
        let csv = buildLibraryCSV(
            entries: entries,
            mediaItems: mediaItems,
            ratings: ratings,
            listType: listType
        )
        return (csv, entries.count)
    }

    // MARK: - CSV Building

    /// IMDb watchlist CSV headers
    private static let watchlistHeaders = [
        "Position", "Const", "Created", "Modified", "Description",
        "Title", "URL", "Title Type", "IMDb Rating", "Runtime (mins)",
        "Year", "Genres", "Num Votes", "Release Date", "Directors"
    ]

    /// IMDb ratings CSV headers
    private static let ratingsHeaders = [
        "Const", "Your Rating", "Date Rated", "Title", "URL",
        "Title Type", "IMDb Rating", "Runtime (mins)", "Year",
        "Genres", "Num Votes", "Release Date", "Directors"
    ]

    private func buildLibraryCSV(
        entries: [UserLibraryEntry],
        mediaItems: [String: MediaItem],
        ratings: [String: TasteEvent],
        listType: UserLibraryEntry.ListType
    ) -> String {
        let hasRatings = !ratings.isEmpty
        let headers = hasRatings ? Self.ratingsHeaders : Self.watchlistHeaders

        var lines: [String] = [headers.joined(separator: ",")]

        for (index, entry) in entries.enumerated() {
            let item = mediaItems[entry.mediaId]
            let rating = ratings[entry.mediaId]

            let imdbId = Self.imdbID(requestedMediaID: entry.mediaId, item: item)
            let title = escapeCSV(item?.title ?? "")
            let url = imdbId.isEmpty ? "" : "https://www.imdb.com/title/\(imdbId)/"
            let titleType = imdbTitleType(for: item?.type ?? .movie)
            let imdbRating = item?.imdbRating.map { String(format: "%.1f", $0) } ?? ""
            let runtime = item?.runtime.map(String.init) ?? ""
            let year = item?.year.map(String.init) ?? ""
            let genres = escapeCSV((item?.genres ?? []).joined(separator: ", "))
            let dateStr = Self.dateFormatter.string(from: entry.addedAt)

            if hasRatings {
                let yourRating = ratingValue(from: rating)
                let row = [
                    imdbId, yourRating, dateStr, title, url,
                    titleType, imdbRating, runtime, year,
                    genres, "", "", ""
                ]
                lines.append(row.joined(separator: ","))
            } else {
                let row = [
                    String(index + 1), imdbId, dateStr, dateStr, "",
                    title, url, titleType, imdbRating, runtime,
                    year, genres, "", "", ""
                ]
                lines.append(row.joined(separator: ","))
            }
        }

        return lines.joined(separator: "\r\n") + "\r\n"
    }

    private func exportHistory() async throws -> (csv: String, itemCount: Int) {
        let entries = try await fetchAllWatchHistory()
        let ids = entries.map(\.mediaId)
        let mediaItems = try await fetchMediaItems(for: ids)
        let ratings = try await fetchRatings(for: ids, mediaItems: mediaItems)
        let header = Self.ratingsHeaders + LibraryCSVHistory.Column.allCases.map(\.rawValue)
        var lines: [String] = [header.joined(separator: ",")]
        // Keep the bound parameters of the episode-cache lookup below
        // SQLite's variable limit even for long histories.
        for start in stride(from: 0, to: entries.count, by: 500) {
            try Task.checkCancellation()
            let batch = Array(entries[start..<min(start + 500, entries.count)])
            let episodes = try await database.cachedEpisodesForWatchHistory(batch, includeCoordinateIDs: true)
            for entry in batch {
                lines.append(try historyCSVRow(entry, item: mediaItems[entry.mediaId],
                    rating: ratings[entry.mediaId], episode: episodes[entry.id]))
            }
        }
        return (lines.joined(separator: "\r\n") + "\r\n", entries.count)
    }

    private func historyCSVRow(_ entry: WatchHistory, item: MediaItem?, rating: TasteEvent?, episode: Episode?) throws -> String {
        let type: MediaType = entry.episodeId != nil || entry.mediaId.hasPrefix("series-") ? .series : (item?.type ?? .movie)
        let tmdb = item?.tmdbId ?? MetadataProviderIdentifierPolicy.tmdbID(from: entry.mediaId)
        guard let history = LibraryCSVHistory(record: entry, catalogEpisode: episode, tmdbID: tmdb) else {
            throw LibraryCSVHistory.FormatError.unsupportedIdentity
        }

        let imdbId = Self.imdbID(requestedMediaID: entry.mediaId, item: item)
        let title = escapeCSV(item?.title ?? entry.title)
        let url = imdbId.isEmpty ? "" : "https://www.imdb.com/title/\(imdbId)/"
        let titleType = imdbTitleType(for: type)
        let imdbRating = item?.imdbRating.map { String(format: "%.1f", $0) } ?? ""
        let runtime = item?.runtime.map(String.init) ?? ""
        let year = item?.year.map(String.init) ?? ""
        let genres = escapeCSV((item?.genres ?? []).joined(separator: ", "))
        let row = [
            imdbId, ratingValue(from: rating), Self.dateFormatter.string(from: entry.watchedAt), title, url,
            titleType, imdbRating, runtime, year, genres, "", "", ""
        ]
        return (row + history.csvFields).joined(separator: ",")
    }

    // MARK: - Helpers

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    private func fetchAllWatchHistory() async throws -> [WatchHistory] {
        let pageSize = 1000
        var offset = 0
        var allEntries: [WatchHistory] = []

        while true {
            let page = try await database.fetchCompletedWatchHistory(limit: pageSize, offset: offset)
            if page.isEmpty { break }
            allEntries.append(contentsOf: page)
            if page.count < pageSize { break }
            offset += page.count
        }

        return allEntries
    }

    private func fetchMediaItems(for mediaIds: [String]) async throws -> [String: MediaItem] {
        try await database.fetchMediaItemsResolvingAliases(ids: mediaIds)
    }

    private func fetchRatings(
        for mediaIds: [String],
        mediaItems: [String: MediaItem]
    ) async throws -> [String: TasteEvent] {
        let relevant = Set(mediaIds)
        guard !relevant.isEmpty else { return [:] }

        var dict: [String: TasteEvent] = [:]
        let pageSize = 1000
        var offset = 0

        while true {
            let events = try await database.fetchTasteEvents(
                eventType: .rated,
                limit: pageSize,
                offset: offset
            )
            if events.isEmpty { break }

            let pageLookup = TasteRatingLookupPolicy.lookup(
                from: events,
                mediaItems: Array(mediaItems.values)
            )
            for mediaId in relevant where dict[mediaId] == nil {
                let item = mediaItems[mediaId]
                dict[mediaId] = TasteRatingLookupPolicy.rating(
                    in: pageLookup,
                    mediaId: mediaId,
                    type: item?.type,
                    tmdbId: item?.tmdbId,
                    resolvedMediaId: item?.id
                )
            }

            if events.count < pageSize || dict.count == relevant.count { break }
            offset += events.count
        }

        return dict
    }

    private static func imdbID(requestedMediaID: String, item: MediaItem?) -> String {
        IMDbIdentifierPolicy.appScopedID(in: requestedMediaID)
            ?? item.flatMap { IMDbIdentifierPolicy.appScopedID(in: $0.id) }
            ?? ""
    }

    private func ratingValue(from event: TasteEvent?) -> String {
        guard let event, let value = event.feedbackValue, value.isFinite else { return "" }
        let scale = (event.feedbackScale ?? .oneToTen).canonicalMode
        switch scale {
        case .oneToTen:
            return String(Int(scale.clamp(value).rounded()))
        case .oneToHundred, .zeroToHundred:
            // Convert the authored hundred-point scale to IMDb's 1–10.
            let normalized = scale.normalizedValue(value)
            let imdbScale = 1.0 + (normalized * 9.0)
            return String(Int(imdbScale.rounded()))
        case .likeDislike:
            return value >= 0.5 ? "8" : "3"
        default:
            return String(Int(value.rounded()))
        }
    }

    private func imdbTitleType(for type: MediaType) -> String {
        switch type {
        case .movie: return "movie"
        case .series: return "tvSeries"
        }
    }

    /// Escapes a field for CSV: wraps in quotes if it contains commas, quotes, or newlines.
    static func escapeCSV(_ value: String) -> String {
        let sanitized = neutralizeSpreadsheetFormula(in: value)
        if sanitized.contains(",") || sanitized.contains("\"") || sanitized.contains("\n") || sanitized.contains("\r") {
            return "\"" + sanitized.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return sanitized
    }

    /// Prefixes text-like cells that spreadsheet apps may evaluate as formulas.
    static func neutralizeSpreadsheetFormula(in value: String) -> String {
        guard !value.isEmpty else { return value }
        guard !value.hasPrefix("'") else { return value }

        let dangerousPrefixes: Set<UnicodeScalar> = [
            "=", "+", "-", "@", "\t", "\r", "\n",
            "\u{FF1D}", // full-width equals
            "\u{FF0B}", // full-width plus
            "\u{FF0D}", // full-width hyphen-minus
            "\u{FF20}", // full-width at sign
        ]
        var firstMeaningfulScalar: UnicodeScalar?
        for scalar in value.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) || scalar == "\u{FEFF}" {
                if dangerousPrefixes.contains(scalar) { return "'" + value }
                continue
            }
            firstMeaningfulScalar = scalar
            break
        }
        guard let firstMeaningfulScalar,
              dangerousPrefixes.contains(firstMeaningfulScalar) else { return value }

        return "'" + value
    }

    private func escapeCSV(_ value: String) -> String {
        Self.escapeCSV(value)
    }

    private func sanitizeFileName(_ name: String) -> String {
        let cleaned = name.replacingOccurrences(of: "[/\\\\:*?\"<>|]", with: "-", options: .regularExpression)
        let trimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Export" : String(trimmed.prefix(100))
    }

    private func uniqueFileName(baseName: String, reserved: inout Set<String>) -> String {
        let sanitizedBase = sanitizeFileName(baseName)
        var candidate = sanitizedBase
        var index = 1
        while reserved.contains(candidate.lowercased()) {
            candidate = "\(sanitizedBase) (\(index))"
            index += 1
        }
        reserved.insert(candidate.lowercased())
        return candidate + ".csv"
    }
}
