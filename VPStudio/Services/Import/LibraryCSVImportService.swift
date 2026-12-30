import Foundation
import CryptoKit
import GRDB

enum LibraryCSVImportError: LocalizedError, Equatable {
    case unreadableFile
    case fileTooLarge
    case unsupportedEncoding
    case emptyFile
    case missingHeader
    case malformedCSV
    case resourceLimitExceeded
    case staleImport

    var errorDescription: String? {
        switch self {
        case .unreadableFile:
            return "Could not read the selected CSV file."
        case .fileTooLarge:
            return "CSV file is too large to import."
        case .unsupportedEncoding:
            return "CSV file encoding is unsupported."
        case .emptyFile:
            return "CSV file is empty."
        case .missingHeader:
            return "CSV file is missing a valid header row or required columns."
        case .malformedCSV:
            return "A quoted CSV field wasn’t closed. Fix the export and try again."
        case .resourceLimitExceeded:
            return "CSV structure exceeds the safe import limits. Reduce the number of rows, columns, or field size."
        case .staleImport:
            return "Import was cancelled because app data changed or was reset."
        }
    }
}

enum LibraryCSVFallbackIdentityPolicy {
    static func mediaID(title: String, year: Int?, mediaType: MediaType) -> String {
        let normalizedTitle = title
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .precomposedStringWithCompatibilityMapping
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .lowercased()
        let yearPart = year.map(String.init) ?? "unknown"
        let canonicalIdentity = "vpstudio-csv-v2\u{0}\(mediaType.rawValue)\u{0}\(yearPart)\u{0}\(normalizedTitle)"
        let digest = SHA256.hash(data: Data(canonicalIdentity.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        return "csv-v2-\(mediaType.rawValue)-\(yearPart)-\(digest)"
    }
}

enum LibraryCSVImportDestination: String, CaseIterable, Sendable, Identifiable {
    case auto
    case watchlist
    case favorites
    case history

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .auto:
            return "Auto"
        case .watchlist:
            return "Watchlist"
        case .favorites:
            return "Favorites"
        case .history:
            return "History"
        }
    }
}

enum LibraryCSVDetectedFormat: String, Sendable, Equatable {
    case vpstudioHistory = "vpstudio_history"
    case imdbWatchlist = "imdb_watchlist"
    case imdbRatings = "imdb_ratings"
    case generic = "generic"

    var displayName: String {
        switch self {
        case .vpstudioHistory:
            return "VPStudio History"
        case .imdbWatchlist:
            return "IMDb Watchlist"
        case .imdbRatings:
            return "IMDb Ratings"
        case .generic:
            return "Generic CSV"
        }
    }
}

struct LibraryCSVImportOptions: Sendable, Equatable {
    var destination: LibraryCSVImportDestination
    var importRatings: Bool
    var promoteLikedRatingsToFavorites: Bool
    var userId: String
    /// The Library file picker historically routes external files by name.
    /// The IMDb importer instead uses rating sentiment for Auto.
    var inferLegacyDestinationFromFilename: Bool
    /// If set, create or find a manual folder with this name and import entries into it
    /// instead of the default system root folders.
    var targetFolderName: String?

    init(
        destination: LibraryCSVImportDestination = .auto,
        importRatings: Bool = true,
        promoteLikedRatingsToFavorites: Bool = true,
        userId: String = "default",
        targetFolderName: String? = nil,
        inferLegacyDestinationFromFilename: Bool = false
    ) {
        self.destination = destination
        self.importRatings = importRatings
        self.promoteLikedRatingsToFavorites = promoteLikedRatingsToFavorites
        self.userId = userId
        self.targetFolderName = targetFolderName
        self.inferLegacyDestinationFromFilename = inferLegacyDestinationFromFilename
    }
}

struct LibraryCSVImportSummary: Sendable, Equatable {
    var detectedFormat: LibraryCSVDetectedFormat
    var rowsRead: Int
    var rowsImported: Int
    var rowsSkipped: Int
    var mediaItemsCreated: Int
    var mediaItemsUpdated: Int
    var watchlistImported: Int
    var favoritesImported: Int
    var historyImported: Int
    var ratingsImported: Int
    /// The folder ID items were imported into, if a target folder was used.
    var targetFolderID: String?
    /// The resolved folder name, if a target folder was used.
    var targetFolderName: String?
}

actor LibraryCSVImportService {
    static let maximumFileSizeBytes = 64 * 1024 * 1024
    static let maximumDataRowCount = 50_000
    static let maximumColumnsPerRow = 128
    static let maximumFieldCharacters = 16 * 1024
    static let maximumTotalParsedFields = 1_000_000
    static let maximumPreviewBytes = 256 * 1024
    static let maximumFolderCSVFiles = 128
    static let maximumFoldersPerList = 256

    typealias MutationGenerationProvider = @Sendable () -> UInt64

    private struct ParsedRow: Sendable {
        var mediaID: String
        var title: String
        var mediaType: MediaType
        var year: Int?
        var imdbRating: Double?
        var userRating: Double?
        var userRatingScale: FeedbackScaleMode?
        var occurredAt: Date
        var history: LibraryCSVHistory?
    }

    private enum HeaderKeys {
        static let mediaID: Set<String> = [
            "const", "tconst", "imdbid", "imdbconst", "titleconst", "id", "imdb"
        ]
        static let url: Set<String> = [
            "url", "imdburl", "link", "titleurl"
        ]
        static let title: Set<String> = [
            "title", "name", "primarytitle", "originaltitle", "movie", "show"
        ]
        static let mediaType: Set<String> = [
            "type", "titletype", "mediatype", "kind"
        ]
        static let year: Set<String> = [
            "year", "releaseyear", "startyear"
        ]
        static let userRating: Set<String> = [
            "yourrating", "userrating", "rating", "myscore", "myrating", "score", "yourscore", "you rated"
        ]
        static let imdbRating: Set<String> = [
            "imdbrating", "imdbscore"
        ]
        static let liked: Set<String> = [
            "liked", "favorite", "favourite", "isliked"
        ]
        static let disliked: Set<String> = [
            "disliked", "isdisliked"
        ]
        static let date: Set<String> = [
            "created", "daterated", "dateadded", "watcheddate", "watchedat", "added", "date"
        ]
    }

    private let database: DatabaseManager
    private let mutationGeneration: MutationGenerationProvider?

    init(
        database: DatabaseManager,
        mutationGeneration: MutationGenerationProvider? = nil
    ) {
        self.database = database
        self.mutationGeneration = mutationGeneration
    }

    func importCSV(
        from fileURL: URL,
        options: LibraryCSVImportOptions = .init()
    ) async throws -> LibraryCSVImportSummary {
        try Task.checkCancellation()
        let startingMutationGeneration = mutationGeneration?()
        let generationProvider = mutationGeneration
        let text = try Self.readCSVText(from: fileURL)
        var normalizedHeaders: [String]?
        var format: LibraryCSVDetectedFormat = .generic
        var preparedRows: [ParsedRow] = []
        preparedRows.reserveCapacity(min(Self.maximumDataRowCount, 4_096))
        var rowsRead = 0
        var rowsSkipped = 0

        try Self.forEachCSVRecord(in: text) { recordIndex, record in
            if recordIndex == 0 {
                let headers = record.map(Self.normalizeHeader)
                guard !headers.isEmpty else { throw LibraryCSVImportError.missingHeader }
                let historyColumns = LibraryCSVHistory.Column.allCases.map(\.key)
                if historyColumns.contains(where: headers.contains) {
                    let present = Set(headers)
                    guard present.count == headers.count, present.contains("title"),
                          present.contains("titletype"), Set(historyColumns).isSubset(of: present) else {
                        throw LibraryCSVHistory.FormatError.invalidHeader
                    }
                    format = .vpstudioHistory
                } else {
                    format = Self.detectedFormat(from: headers)
                }
                normalizedHeaders = headers
                return true
            }

            rowsRead += 1
            if rowsRead % 256 == 0 {
                try Task.checkCancellation()
            }
            guard let headers = normalizedHeaders,
                  let mapped = Self.mappedRow(headers: headers, values: record),
                  let parsed = Self.parse(row: mapped, portableHistory: format == .vpstudioHistory) else {
                rowsSkipped += 1
                return true
            }
            guard preparedRows.count < Self.maximumDataRowCount else {
                throw LibraryCSVImportError.resourceLimitExceeded
            }
            preparedRows.append(parsed)
            return true
        }

        guard normalizedHeaders != nil else { throw LibraryCSVImportError.emptyFile }

        var summary = LibraryCSVImportSummary(
            detectedFormat: format,
            rowsRead: rowsRead,
            rowsImported: 0,
            rowsSkipped: rowsSkipped,
            mediaItemsCreated: 0,
            mediaItemsUpdated: 0,
            watchlistImported: 0,
            favoritesImported: 0,
            historyImported: 0,
            ratingsImported: 0
        )

        // Resolve target folder if requested — only for list types that support folders
        // and that match the destination to avoid creating phantom folders everywhere.
        let resolvedFolderName = Self.resolvedFolderName(
            from: options.targetFolderName,
            fileURL: fileURL
        )

        // Parse and preflight the full CSV before any database writes begin.
        if rowsRead > 0 && preparedRows.isEmpty {
            if format == .vpstudioHistory { throw LibraryCSVHistory.FormatError.invalidRows }
            throw LibraryCSVImportError.missingHeader
        }

        try Task.checkCancellation()
        try Self.ensureMutationGenerationMatches(startingMutationGeneration, current: generationProvider)
        let preflightSummary = summary
        let preparedRowsSnapshot = preparedRows
        let detectedFormat = format
        let destination: LibraryCSVImportDestination
        if options.destination != .auto {
            destination = options.destination
        } else if format == .vpstudioHistory {
            destination = .history
        } else if options.inferLegacyDestinationFromFilename {
            destination = Self.inferredDestination(from: fileURL) ?? .auto
        } else {
            destination = .auto
        }
        summary = try await database.writeInTransaction { db in
            try Self.ensureMutationGenerationMatches(
                startingMutationGeneration,
                current: generationProvider
            )
            var transactionalSummary = preflightSummary
            // Resolve a named folder only when the first new row will use it.
            // A duplicate, history-only or empty file must not create folders
            // that would later need to be swept out of the user's Library.
            var usedFolderIDs: [UserLibraryEntry.ListType: String] = [:]
            let entryFolderName = destination == .history ? nil : resolvedFolderName
            var assignedHistoryRatings: Set<String> = []

            for (index, parsed) in preparedRowsSnapshot.enumerated() {
                if index % 256 == 0 {
                    if Task.isCancelled { throw CancellationError() }
                    try Self.ensureMutationGenerationMatches(
                        startingMutationGeneration,
                        current: generationProvider
                    )
                }
                if destination == .history, let history = parsed.history,
                   try !Self.catalogAccepts(history, mediaID: parsed.mediaID, in: db) {
                    transactionalSummary.rowsSkipped += 1
                    continue
                }
                try Self.upsertMediaItem(from: parsed, summary: &transactionalSummary, in: db)

                var importedSentiment: FeedbackSentiment?
                if options.importRatings,
                   let rawRating = parsed.userRating,
                   let ratingScale = parsed.userRatingScale,
                   (parsed.history == nil || assignedHistoryRatings.insert(parsed.mediaID).inserted) {
                    importedSentiment = try Self.importRating(
                        for: parsed,
                        rawRating: rawRating,
                        scale: ratingScale,
                        options: options,
                        in: db
                    )
                    transactionalSummary.ratingsImported += 1
                }

                let importPlan = Self.destinationPlan(
                    format: detectedFormat,
                    destination: destination,
                    sentiment: importedSentiment,
                    promoteLikedRatingsToFavorites: options.promoteLikedRatingsToFavorites
                )

                if importPlan.importWatchlist {
                    let isNew = try Self.addLibraryEntryIfNeeded(
                        mediaID: parsed.mediaID,
                        listType: .watchlist,
                        targetFolderName: entryFolderName,
                        usedFolderIDs: &usedFolderIDs,
                        addedAt: parsed.occurredAt,
                        in: db
                    )
                    if isNew {
                        transactionalSummary.watchlistImported += 1
                    }
                }

                if importPlan.importFavorites {
                    let isNew = try Self.addLibraryEntryIfNeeded(
                        mediaID: parsed.mediaID,
                        listType: .favorites,
                        targetFolderName: entryFolderName,
                        usedFolderIDs: &usedFolderIDs,
                        addedAt: parsed.occurredAt,
                        in: db
                    )
                    if isNew {
                        transactionalSummary.favoritesImported += 1
                    }
                }

                if importPlan.importHistory {
                    let isNew: Bool
                    if let history = parsed.history {
                        isNew = try Self.savePortableHistory(history, row: parsed, in: db)
                    } else {
                        isNew = try Self.saveHistoryIfNeeded(for: parsed, in: db)
                    }
                    if isNew {
                        transactionalSummary.historyImported += 1
                    }
                }

                transactionalSummary.rowsImported += 1
            }

            if transactionalSummary.ratingsImported > 0 {
                _ = try DatabaseManager.applyTasteEventsRetentionPolicy(in: db, userId: options.userId)
            }

            if let entryFolderName, !usedFolderIDs.isEmpty {
                transactionalSummary.targetFolderName = entryFolderName
                if usedFolderIDs.count == 1 {
                    transactionalSummary.targetFolderID = usedFolderIDs.values.first
                }
            }
            try Task.checkCancellation()
            try Self.ensureMutationGenerationMatches(
                startingMutationGeneration,
                current: generationProvider
            )
            return transactionalSummary
        }

        return summary
    }

    /// Saves only titles explicitly selected after a catalog lookup. This uses
    /// the same folder/entry transaction as CSV import without synthetic IDs.
    func importMatchedTitles(
        _ selections: [MediaPreview], folderName: String?, expectedGeneration: UInt64
    ) async throws -> LibraryTitleListImportSummary {
        let generationProvider = mutationGeneration
        let targetFolder = folderName.flatMap(LibraryTitleListImport.sanitizedFolderName)
        guard selections.count <= LibraryTitleListImport.maxRows else { throw LibraryTitleListImportError.tooManyRows }
        try Task.checkCancellation()
        try Self.ensureMutationGenerationMatches(expectedGeneration, current: generationProvider)
        return try await database.writeInTransaction { db in
            var added = 0, alreadySaved = 0
            var folders: [UserLibraryEntry.ListType: String] = [:]
            for selection in selections {
                try Task.checkCancellation()
                try Self.ensureMutationGenerationMatches(expectedGeneration, current: generationProvider)
                guard let title = LibraryTitleListImport.canonicalCandidate(selection) else {
                    throw LibraryTitleListImportError.staleReview
                }
                var aliases = try DatabaseManager.mediaIDLookupCandidates(in: db, for: title.id)
                if let tmdbID = title.tmdbId, tmdbID > 0 {
                    let typedTMDbID = "\(title.type.rawValue)-tmdb-\(tmdbID)"
                    aliases.formUnion(try DatabaseManager.mediaIDLookupCandidates(in: db, for: typedTMDbID))
                    let legacyID = "tmdb-\(tmdbID)"
                    if let legacy = try MediaItem.fetchOne(db, key: legacyID), legacy.type != title.type {
                        aliases.remove(legacyID)
                    }
                }
                if try UserLibraryEntry
                    .filter(Array(aliases).contains(UserLibraryEntry.Columns.mediaId))
                    .filter(UserLibraryEntry.Columns.listType == UserLibraryEntry.ListType.watchlist.rawValue)
                    .fetchCount(db) > 0 {
                    alreadySaved += 1
                    continue
                }

                // A partial preview must never overwrite fuller cached metadata.
                if try MediaItem.fetchOne(db, key: title.id) == nil {
                    try MediaItem(id: title.id, type: title.type, title: title.title, year: title.year,
                        posterPath: title.posterPath, backdropPath: title.backdropPath,
                        imdbRating: MediaRatingPolicy.normalizedIMDbRating(title.imdbRating), tmdbId: title.tmdbId,
                        lastFetched: nil).insert(db)
                }
                if try Self.addLibraryEntryIfNeeded(mediaID: title.id, listType: .watchlist,
                    targetFolderName: targetFolder, usedFolderIDs: &folders, addedAt: Date(),
                    rootManualFolderOnly: true, in: db) {
                    added += 1
                }
            }
            try Task.checkCancellation()
            try Self.ensureMutationGenerationMatches(expectedGeneration, current: generationProvider)
            let savedFolder = try folders[.watchlist].flatMap { try LibraryFolder.fetchOne(db, key: $0) }
            return .init(added: added, alreadySaved: alreadySaved,
                folderName: savedFolder.flatMap { $0.isSystem ? nil : $0.name })
        }
    }

    /// Resolves the folder name: uses the explicit name if provided, otherwise
    /// derives it from the CSV filename (without extension). Returns nil if
    /// no folder targeting should be applied.
    static func resolvedFolderName(from explicitName: String?, fileURL: URL) -> String? {
        if let explicitName {
            let trimmed = explicitName.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        return nil
    }

    /// Derives a default folder name from the CSV file URL (filename without extension).
    static func defaultFolderName(from fileURL: URL) -> String {
        let name = fileURL.deletingPathExtension().lastPathComponent
        if let prefix = exportedFolderPrefix(in: name) {
            let folder = name.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
            if !folder.isEmpty { return folder }
        }
        return name
    }

    /// Infers the best import destination from the CSV filename.
    /// Returns nil when the filename doesn't map to any obvious list type.
    static func inferredDestination(from fileURL: URL) -> LibraryCSVImportDestination? {
        let name = fileURL.deletingPathExtension().lastPathComponent.lowercased()

        // The list prefix of our own export outranks words in the folder name
        // (e.g. “Favorites - Release Plans” is not a Watchlist).
        if let prefix = exportedFolderPrefix(in: name) {
            return prefix == "favorites - " ? .favorites : .watchlist
        }

        // Watchlist / to-watch / currently watching / other planning lists
        if name.contains("watchlist")
            || name.contains("to watch") || name.contains("currently watching")
            || name.contains("plan") || name.contains("release") || name.contains("break") {
            return .watchlist
        }
        // Favorites / ratings
        if name.contains("favorite") || name.contains("favourite") || name.contains("ratings") {
            return .favorites
        }
        // History / completed (including IMDb WatchHistory exports)
        if name.contains("watchhistory") || name.contains("watch history")
            || name == "history" || name.contains("completed") || name == "watched" {
            return .history
        }
        return nil
    }

    private static func exportedFolderPrefix(in name: String) -> String? {
        let lowercased = name.lowercased()
        return ["watchlist - ", "favorites - "].first(where: { lowercased.hasPrefix($0) })
    }

    /// Finds an existing manual folder by name and list type, or creates a new one.
    private static func resolveOrCreateFolder(
        named name: String,
        listType: UserLibraryEntry.ListType,
        rootManualOnly: Bool = false,
        in db: Database
    ) throws -> String {
        let normalized = name.trimmingCharacters(in: .whitespacesAndNewlines)
        try DatabaseManager.ensureSystemLibraryFoldersForImport(in: db)

        // Never create manual folders that duplicate system root names.
        // Route "Watchlist"/"Favorites" back to their system roots.
        if listType.supportsFolders,
           normalized.caseInsensitiveCompare(LibraryFolder.systemFolderName(for: listType)) == .orderedSame {
            return LibraryFolder.systemFolderID(for: listType)
        }

        let existingFolders = try LibraryFolder
            .filter(LibraryFolder.Columns.listType == listType.rawValue)
            .order(
                LibraryFolder.Columns.isSystem.desc,
                LibraryFolder.Columns.sortOrder.asc,
                LibraryFolder.Columns.name.asc
            )
            .fetchAll(db)
        let rootID = LibraryFolder.systemFolderID(for: listType)
        if let existing = existingFolders.first(where: {
            !$0.isSystem && $0.name.caseInsensitiveCompare(normalized) == .orderedSame
                && (!rootManualOnly || ($0.parentId == rootID && $0.folderKind == .manual))
        }) {
            return existing.id
        }
        guard existingFolders.count < maximumFoldersPerList else {
            throw LibraryCSVImportError.resourceLimitExceeded
        }

        let maxSortOrder = try Int.fetchOne(
            db,
            sql: """
            SELECT COALESCE(MAX(sortOrder), -1) FROM library_folders
            WHERE listType = ? AND isSystem = 0
            """,
            arguments: [listType.rawValue]
        ) ?? -1
        let nextSortOrder = maxSortOrder == Int.max ? Int.max : maxSortOrder + 1
        let folder = LibraryFolder(
            id: UUID().uuidString,
            name: normalized,
            parentId: LibraryFolder.systemFolderID(for: listType),
            listType: listType,
            folderKind: .manual,
            isSystem: false,
            sortOrder: nextSortOrder,
            createdAt: Date(),
            updatedAt: Date()
        )
        try folder.save(db)
        return folder.id
    }

    private static func upsertMediaItem(
        from row: ParsedRow,
        summary: inout LibraryCSVImportSummary,
        in db: Database
    ) throws {
        if var existing = try MediaItem.fetchOne(db, key: row.mediaID) {
            var didUpdate = false

            if existing.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                existing.title = row.title
                didUpdate = true
            }
            if existing.year == nil, let year = row.year {
                existing.year = year
                didUpdate = true
            }
            if existing.imdbRating == nil, let imdbRating = row.imdbRating {
                existing.imdbRating = imdbRating
                didUpdate = true
            }

            if didUpdate {
                try existing.save(db)
                summary.mediaItemsUpdated += 1
            }
        } else {
            let item = MediaItem(
                id: row.mediaID,
                type: row.mediaType,
                title: row.title,
                year: row.year,
                imdbRating: row.imdbRating,
                tmdbId: row.mediaID.hasPrefix("\(row.mediaType.rawValue)-tmdb-") ? row.history?.tmdbID : nil,
                lastFetched: Date()
            )
            try item.save(db)
            summary.mediaItemsCreated += 1
        }
    }

    private static func importRating(
        for row: ParsedRow,
        rawRating: Double,
        scale: FeedbackScaleMode,
        options: LibraryCSVImportOptions,
        in db: Database
    ) throws -> FeedbackSentiment {
        guard rawRating.isFinite else { throw LibraryCSVImportError.resourceLimitExceeded }
        let canonicalScale = scale.canonicalMode
        let clamped = canonicalScale.clamp(rawRating)
        let normalized = canonicalScale.normalizedValue(clamped)
        let sentiment = canonicalScale.sentiment(for: clamped)

        let event = TasteEvent(
            id: Self.tasteEventID(mediaID: row.mediaID, value: clamped, occurredAt: row.occurredAt),
            userId: options.userId,
            mediaId: row.mediaID,
            episodeId: nil,
            eventType: .rated,
            signalStrength: normalized,
            watchedState: nil,
            feedbackScale: canonicalScale,
            feedbackValue: clamped,
            source: .manual,
            metadata: [
                "title": row.title,
                "imported": "true",
                "source": "csv"
            ],
            createdAt: row.occurredAt
        )
        try event.save(db)

        return sentiment
    }

    private static func addLibraryEntryIfNeeded(
        mediaID: String,
        listType: UserLibraryEntry.ListType,
        targetFolderName: String?,
        usedFolderIDs: inout [UserLibraryEntry.ListType: String],
        addedAt: Date,
        rootManualFolderOnly: Bool = false,
        in db: Database
    ) throws -> Bool {
        let exists = try UserLibraryEntry
            .filter(UserLibraryEntry.Columns.mediaId == mediaID)
            .filter(UserLibraryEntry.Columns.listType == listType.rawValue)
            .fetchCount(db) > 0
        guard !exists else { return false }

        let folderID: String
        if let knownID = usedFolderIDs[listType] {
            folderID = knownID
        } else {
            if let targetFolderName {
                folderID = try resolveOrCreateFolder(named: targetFolderName, listType: listType,
                    rootManualOnly: rootManualFolderOnly, in: db)
            } else {
                try DatabaseManager.ensureSystemLibraryFoldersForImport(in: db)
                folderID = LibraryFolder.systemFolderID(for: listType)
            }
            usedFolderIDs[listType] = folderID
        }

        let entry = UserLibraryEntry(
            id: "\(mediaID)-\(listType.rawValue)",
            mediaId: mediaID,
            folderId: folderID,
            listType: listType,
            addedAt: addedAt
        )
        try entry.save(db)
        return true
    }

    private static func saveHistoryIfNeeded(
        for row: ParsedRow,
        in db: Database
    ) throws -> Bool {
        let lowerBound = row.occurredAt.addingTimeInterval(-1)
        let upperBound = row.occurredAt.addingTimeInterval(1)
        let isDuplicate = try WatchHistory
            .filter(WatchHistory.Columns.mediaId == row.mediaID)
            .filter(WatchHistory.Columns.episodeId == nil)
            .filter(WatchHistory.Columns.isCompleted == true)
            .filter(WatchHistory.Columns.watchedAt >= lowerBound)
            .filter(WatchHistory.Columns.watchedAt <= upperBound)
            .fetchCount(db) > 0

        if !isDuplicate {
            var history = WatchHistory(
                id: Self.historyID(mediaID: row.mediaID, occurredAt: row.occurredAt),
                mediaId: row.mediaID,
                episodeId: nil,
                title: row.title,
                progress: 1,
                duration: 1,
                quality: nil,
                debridService: nil,
                streamURL: nil,
                watchedAt: row.occurredAt,
                isCompleted: true
            )
            history = history.normalizedForPersistence
            history.streamURL = nil
            try history.save(db)
        }
        return !isDuplicate
    }

    private static func catalogAccepts(_ history: LibraryCSVHistory, mediaID: String, in db: Database) throws -> Bool {
        guard let id = history.episodeID, let cached = try Episode.fetchOne(db, key: id) else { return true }
        let aliases = try DatabaseManager.mediaIDLookupCandidates(in: db, for: mediaID)
        let expected = history.coordinate ?? EpisodePlaybackCoordinate(episodeID: id)
        return aliases.contains(cached.mediaId)
            && (expected.map { $0.season == cached.seasonNumber && $0.episode == cached.episodeNumber } ?? true)
    }

    private static func savePortableHistory(_ history: LibraryCSVHistory, row: ParsedRow, in db: Database) throws -> Bool {
        let aliasIDs = try DatabaseManager.mediaIDLookupCandidates(in: db, for: row.mediaID)
        let duplicate = try WatchHistory.filter(aliasIDs.contains(WatchHistory.Columns.mediaId))
            .filter(WatchHistory.Columns.episodeId == history.episodeID)
            .filter(WatchHistory.Columns.watchedAt == history.watchedAt)
            .filter(WatchHistory.Columns.isCompleted == true).fetchCount(db) > 0
        if duplicate { return false }

        let identity = "\(row.mediaID)/\(history.episodeID ?? "")/\(history.watchedAtMilliseconds)"
        let id = "csv-history-v1-" + SHA256.hash(data: Data(identity.utf8))
            .map { String(format: "%02x", $0) }.joined()
        guard try !WatchHistory.exists(db, key: id) else { return false }
        if let episodeID = history.episodeID, let coordinate = history.coordinate,
           try !Episode.exists(db, key: episodeID) {
            try Episode(id: episodeID, mediaId: row.mediaID, seasonNumber: coordinate.season,
                        episodeNumber: coordinate.episode).insert(db)
        }
        // Importing a past completion must not purge a current rewatch's
        // checkpoint or replace an existing row's private source metadata.
        try WatchHistory(id: id, mediaId: row.mediaID, episodeId: history.episodeID, title: row.title,
                         progress: history.progress, duration: history.duration, watchedAt: history.watchedAt,
                         isCompleted: true).insert(db)
        return true
    }

    private struct DestinationPlan {
        var importWatchlist: Bool
        var importFavorites: Bool
        var importHistory: Bool
    }

    private static func destinationPlan(
        format: LibraryCSVDetectedFormat,
        destination: LibraryCSVImportDestination,
        sentiment: FeedbackSentiment?,
        promoteLikedRatingsToFavorites: Bool
    ) -> DestinationPlan {
        switch destination {
        case .watchlist:
            return DestinationPlan(importWatchlist: true, importFavorites: false, importHistory: false)
        case .favorites:
            return DestinationPlan(importWatchlist: false, importFavorites: true, importHistory: false)
        case .history:
            if format == .vpstudioHistory {
                return DestinationPlan(importWatchlist: false, importFavorites: false, importHistory: true)
            }
            // Also add to watchlist so items are visible in the main library grid
            return DestinationPlan(importWatchlist: true, importFavorites: false, importHistory: true)
        case .auto:
            if let sentiment, promoteLikedRatingsToFavorites, sentiment == .liked {
                return DestinationPlan(importWatchlist: false, importFavorites: true, importHistory: false)
            }
            // All imported items should appear somewhere — default to watchlist
            return DestinationPlan(importWatchlist: true, importFavorites: false, importHistory: false)
        }
    }

    static func readCSVText(from fileURL: URL, maximumBytes: Int = maximumFileSizeBytes) throws -> String {
        try validateCSVFileForImport(fileURL, maximumBytes: maximumBytes)
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: fileURL)
        } catch {
            throw LibraryCSVImportError.unreadableFile
        }
        defer { try? handle.close() }

        var data = Data()
        data.reserveCapacity(min(maximumBytes, 1 * 1_024 * 1_024))
        do {
            while data.count <= maximumBytes {
                try Task.checkCancellation()
                let remaining = maximumBytes + 1 - data.count
                guard remaining > 0 else { break }
                let chunk = try handle.read(upToCount: min(remaining, 1 * 1_024 * 1_024)) ?? Data()
                guard !chunk.isEmpty else { break }
                data.append(chunk)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw LibraryCSVImportError.unreadableFile
        }
        guard data.count <= maximumBytes else {
            throw LibraryCSVImportError.fileTooLarge
        }
        return try decodeCSVData(data)
    }

    static func previewRecords(from fileURL: URL, dataRowCount: Int = 3) throws -> [[String]] {
        try validateCSVFileForImport(fileURL)
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: fileURL)
        } catch {
            throw LibraryCSVImportError.unreadableFile
        }
        defer { try? handle.close() }

        let data: Data
        do {
            data = try handle.read(upToCount: maximumPreviewBytes) ?? Data()
        } catch {
            throw LibraryCSVImportError.unreadableFile
        }
        let text = try decodeCSVData(data)
        var records: [[String]] = []
        let maximumRecords = max(1, min(dataRowCount + 1, 11))
        try forEachCSVRecord(in: text) { _, record in
            records.append(record)
            return records.count < maximumRecords
        }
        return records
    }

    static func validatedFileSizeForImport(_ fileURL: URL) throws -> Int {
        try validateCSVFileForImport(fileURL)
        return try fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
    }

    private static func validateCSVFileForImport(_ fileURL: URL, maximumBytes: Int = maximumFileSizeBytes) throws {
        let values: URLResourceValues
        do {
            values = try fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        } catch {
            throw LibraryCSVImportError.unreadableFile
        }

        guard values.isRegularFile == true else {
            throw LibraryCSVImportError.unreadableFile
        }

        guard (values.fileSize ?? 0) <= maximumBytes else {
            throw LibraryCSVImportError.fileTooLarge
        }
    }

    private static func decodeCSVData(_ data: Data) throws -> String {
        if looksLikeUTF16(data), let utf16 = String(data: data, encoding: .utf16) {
            return utf16
        }
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8
        }
        if let latin = String(data: data, encoding: .isoLatin1) {
            return latin
        }
        throw LibraryCSVImportError.unsupportedEncoding
    }

    private static func looksLikeUTF16(_ data: Data) -> Bool {
        guard data.count >= 2 else { return false }

        let prefix = Array(data.prefix(64))
        if prefix.starts(with: [0xFF, 0xFE]) || prefix.starts(with: [0xFE, 0xFF]) {
            return true
        }

        let nullCount = prefix.filter { $0 == 0 }.count
        return nullCount >= max(2, prefix.count / 4)
    }

    static func forEachCSVRecord(
        in text: String,
        rejectsUnclosedQuotes: Bool = false,
        _ body: (_ recordIndex: Int, _ record: [String]) throws -> Bool
    ) throws {
        var currentRecord: [String] = []
        var currentField = ""
        var currentFieldLength = 0
        var currentRecordHasContent = false
        var isInsideQuotes = false
        var recordIndex = 0
        var totalFields = 0

        func appendScalar(_ scalar: UnicodeScalar) throws {
            currentFieldLength += 1
            guard currentFieldLength <= maximumFieldCharacters else {
                throw LibraryCSVImportError.resourceLimitExceeded
            }
            currentField.unicodeScalars.append(scalar)
            if !CharacterSet.whitespacesAndNewlines.contains(scalar) {
                currentRecordHasContent = true
            }
        }

        func appendField() throws {
            guard currentRecord.count < maximumColumnsPerRow else {
                throw LibraryCSVImportError.resourceLimitExceeded
            }
            totalFields += 1
            guard totalFields <= maximumTotalParsedFields else {
                throw LibraryCSVImportError.resourceLimitExceeded
            }
            currentRecord.append(currentField)
            currentField = ""
            currentFieldLength = 0
        }

        func finishRecord() throws -> Bool {
            try appendField()
            defer {
                currentRecord.removeAll(keepingCapacity: true)
                currentRecordHasContent = false
            }
            guard currentRecordHasContent else { return true }
            guard recordIndex <= maximumDataRowCount else {
                throw LibraryCSVImportError.resourceLimitExceeded
            }
            let shouldContinue = try body(recordIndex, currentRecord)
            recordIndex += 1
            return shouldContinue
        }

        let scalars = text.unicodeScalars
        var index = scalars.startIndex
        while index < scalars.endIndex {
            let scalar = scalars[index]

            if scalar == "\"" {
                let next = scalars.index(after: index)
                if isInsideQuotes, next < scalars.endIndex, scalars[next] == "\"" {
                    try appendScalar("\"")
                    index = next
                } else {
                    isInsideQuotes.toggle()
                }
            } else if scalar == ",", !isInsideQuotes {
                try appendField()
            } else if scalar == "\r" || scalar == "\n" {
                let next = scalars.index(after: index)
                if scalar == "\r", next < scalars.endIndex, scalars[next] == "\n" {
                    index = next
                }
                if isInsideQuotes {
                    try appendScalar("\n")
                } else if try finishRecord() == false {
                    return
                }
            } else {
                try appendScalar(scalar)
            }

            index = scalars.index(after: index)
        }

        if rejectsUnclosedQuotes && isInsideQuotes { throw LibraryCSVImportError.malformedCSV }
        if currentRecordHasContent || !currentRecord.isEmpty || !currentField.isEmpty {
            _ = try finishRecord()
        }
    }

    private static func detectedFormat(from headers: [String]) -> LibraryCSVDetectedFormat {
        let hasConst = headers.contains("const") || headers.contains("tconst")
        let hasTitle = headers.contains("title")
        let hasCreated = headers.contains("created")
        let hasYourRating = headers.contains("yourrating") || headers.contains("yourated")
        let hasDateRated = headers.contains("daterated")

        if hasConst, hasTitle {
            if hasDateRated {
                return .imdbRatings
            }
            if hasCreated {
                return .imdbWatchlist
            }
            if hasYourRating {
                return .imdbRatings
            }
        }
        return .generic
    }

    private static func mappedRow(headers: [String], values: [String]) -> [String: String]? {
        if values.allSatisfy({ $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            return nil
        }

        var mapped: [String: String] = [:]
        mapped.reserveCapacity(min(headers.count, values.count))
        for (index, header) in headers.enumerated() where !header.isEmpty {
            let value = index < values.count ? values[index] : ""
            mapped[header] = value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return mapped
    }

    private static func parse(row: [String: String], portableHistory: Bool) -> ParsedRow? {
        let title = normalizedText(firstValue(in: row, keys: HeaderKeys.title))
        let year = parseYear(firstValue(in: row, keys: HeaderKeys.year))
        let mediaType: MediaType
        if portableHistory {
            switch row["titletype"]?.lowercased() {
            case "tvseries": mediaType = .series
            case "movie": mediaType = .movie
            default: return nil
            }
        } else {
            mediaType = parseMediaType(firstValue(in: row, keys: HeaderKeys.mediaType))
        }
        let history = portableHistory ? LibraryCSVHistory(row: row, type: mediaType) : nil
        if portableHistory && history == nil { return nil }

        let imdbIDFromColumn = parseIMDbID(
            firstValue(in: row, keys: HeaderKeys.mediaID)
        )
        let imdbIDFromURL = parseIMDbID(
            firstValue(in: row, keys: HeaderKeys.url)
        )

        let resolvedTitle = title ?? imdbIDFromColumn ?? imdbIDFromURL ?? ""
        if resolvedTitle.isEmpty {
            return nil
        }

        let resolvedMediaID = imdbIDFromColumn
            ?? imdbIDFromURL
            ?? history?.tmdbID.map { "\(mediaType.rawValue)-tmdb-\($0)" }
            ?? fallbackMediaID(title: resolvedTitle, year: year, mediaType: mediaType)
        let mediaID = IMDbIdentifierPolicy.canonicalMediaID(
            from: resolvedMediaID,
            type: mediaType
        ) ?? resolvedMediaID

        let imdbRating = parseDouble(firstValue(in: row, keys: HeaderKeys.imdbRating))
        let occurredAt = history?.watchedAt ?? parseDate(firstValue(in: row, keys: HeaderKeys.date)) ?? Date()

        var userRating = parseDouble(firstValue(in: row, keys: HeaderKeys.userRating))
        var userRatingScale: FeedbackScaleMode?
        if let userRating {
            userRatingScale = inferredScale(for: userRating)
        } else {
            let liked = parseBool(firstValue(in: row, keys: HeaderKeys.liked))
            let disliked = parseBool(firstValue(in: row, keys: HeaderKeys.disliked))
            if liked == true {
                userRating = 1
                userRatingScale = .likeDislike
            } else if disliked == true {
                userRating = 0
                userRatingScale = .likeDislike
            }
        }

        return ParsedRow(
            mediaID: mediaID,
            title: resolvedTitle,
            mediaType: mediaType,
            year: year,
            imdbRating: imdbRating,
            userRating: userRating,
            userRatingScale: userRatingScale,
            occurredAt: occurredAt,
            history: history
        )
    }

    private static func parseIMDbID(_ raw: String?) -> String? {
        IMDbIdentifierPolicy.appScopedID(in: raw)
    }

    private static func parseMediaType(_ raw: String?) -> MediaType {
        guard let raw = normalizedText(raw)?.lowercased() else { return .movie }
        if raw.contains("tv") || raw.contains("series") || raw.contains("show") || raw.contains("episode") {
            return .series
        }
        return .movie
    }

    private static func parseYear(_ raw: String?) -> Int? {
        guard let raw = normalizedText(raw) else { return nil }
        if let parsed = Int(raw), parsed >= 1800, parsed <= 3000 {
            return parsed
        }

        let digits = raw.filter(\.isNumber)
        if digits.count >= 4 {
            let candidate = String(digits.prefix(4))
            if let parsed = Int(candidate), parsed >= 1800, parsed <= 3000 {
                return parsed
            }
        }
        return nil
    }

    private static func parseDouble(_ raw: String?) -> Double? {
        guard let raw = normalizedText(raw) else { return nil }

        if raw.contains("/"), let numerator = raw.split(separator: "/").first {
            guard let value = Double(String(numerator).trimmingCharacters(in: .whitespacesAndNewlines)),
                  value.isFinite else { return nil }
            return value
        }

        let sanitized = raw.replacingOccurrences(of: ",", with: ".")
        guard let value = Double(sanitized), value.isFinite else { return nil }
        return value
    }

    private static func parseBool(_ raw: String?) -> Bool? {
        guard let raw = normalizedText(raw)?.lowercased() else { return nil }
        switch raw {
        case "1", "true", "yes", "y", "liked", "favorite", "favourite":
            return true
        case "0", "false", "no", "n", "disliked":
            return false
        default:
            return nil
        }
    }

    private static func parseDate(_ raw: String?) -> Date? {
        guard let raw = normalizedText(raw), !raw.isEmpty else { return nil }

        let dateFormats = [
            "yyyy-MM-dd",
            "yyyy/MM/dd",
            "MM/dd/yyyy",
            "M/d/yyyy",
            "dd/MM/yyyy",
            "dd-MM-yyyy",
            "yyyy-MM-dd HH:mm:ss",
            "yyyy-MM-dd'T'HH:mm:ss",
            "yyyy-MM-dd'T'HH:mm:ssZ"
        ]

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")

        for format in dateFormats {
            formatter.dateFormat = format
            formatter.timeZone = format.contains("H") ? TimeZone(secondsFromGMT: 0) : .current
            if let date = formatter.date(from: raw) {
                return date
            }
        }

        let isoFormatter = ISO8601DateFormatter()
        if let date = isoFormatter.date(from: raw) {
            return date
        }

        return nil
    }

    private static func inferredScale(for rawRating: Double) -> FeedbackScaleMode {
        if rawRating <= 0 {
            return .likeDislike
        }
        if rawRating <= 10 {
            return .oneToTen
        }
        return .oneToHundred
    }

    private static func firstValue(
        in row: [String: String],
        keys: Set<String>
    ) -> String? {
        // Set iteration order is randomized per launch; when a CSV carries two
        // synonym columns (e.g. "Rating" and "My Score") the winner must not
        // depend on the hash seed. Sort for a stable, launch-independent pick.
        for key in keys.sorted() {
            if let raw = row[normalizeHeader(key)],
               !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return raw
            }
        }
        return nil
    }

    private static func normalizedText(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let value = raw
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    static func normalizeHeader(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .lowercased()
            .filter { $0.isLetter || $0.isNumber }
    }

    private static func fallbackMediaID(title: String, year: Int?, mediaType: MediaType) -> String {
        LibraryCSVFallbackIdentityPolicy.mediaID(title: title, year: year, mediaType: mediaType)
    }

    private static func tasteEventID(mediaID: String, value: Double, occurredAt: Date) -> String {
        let seconds = safeRoundedInt64(occurredAt.timeIntervalSince1970) ?? 0
        let score = safeRoundedInt64(value * 100) ?? 0
        return "csv-rating-\(mediaID)-\(seconds)-\(score)"
    }

    private static func historyID(mediaID: String, occurredAt: Date) -> String {
        let seconds = safeRoundedInt64(occurredAt.timeIntervalSince1970) ?? 0
        return "csv-history-\(mediaID)-\(seconds)"
    }

    private static func safeRoundedInt64(_ value: Double) -> Int64? {
        guard value.isFinite else { return nil }
        let rounded = value.rounded()
        guard rounded >= Double(Int64.min), rounded < Double(Int64.max) else { return nil }
        return Int64(rounded)
    }

    private static func ensureMutationGenerationMatches(
        _ startingGeneration: UInt64?,
        current: MutationGenerationProvider?
    ) throws {
        guard let startingGeneration, let current else { return }
        guard current() == startingGeneration else {
            throw LibraryCSVImportError.staleImport
        }
    }
}
