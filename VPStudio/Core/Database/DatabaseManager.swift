import Foundation
import GRDB
import os

struct WatchEpisodeCompletion: Sendable, Equatable {
    let episodeId: String
    let title: String
    let catalogEpisode: Episode?

    init(episodeId: String, title: String, catalogEpisode: Episode? = nil) {
        self.episodeId = episodeId
        self.title = title
        self.catalogEpisode = catalogEpisode
    }
}

struct SavedLibrarySnapshot: Sendable {
    let folders: [LibraryFolder]
    let selectedFolderID: String?
    let entries: [UserLibraryEntry]
    let media: [String: MediaItem]
}

/// One local History projection and one saved list, not a cache per search
/// or folder. Saving the selected tab changes SQLite's totalChangesCount on
/// every switch, so observe the tables these two reads actually depend on.
private final class LibraryReturnCache: TransactionObserver, Sendable {
    struct Snapshot: Sendable {
        let revision = UUID()
        var history: (query: LibraryTextFilter.Query, page: LibraryHistoryPage)?
        var saved: (list: UserLibraryEntry.ListType, sort: LibrarySortOption, value: SavedLibrarySnapshot)?
    }

    private struct State: Sendable {
        var attached = false
        var dataVersion: Int?
        var schemaVersion: Int?
        var snapshot = Snapshot()
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    /// Always on the same writer: data_version is connection-local. The
    /// subscription covers same-connection edits, the PRAGMAs other writers
    /// and schema changes (including a table temporarily going away).
    func read(in db: Database) throws -> Snapshot {
        if !state.withLock({ $0.attached }) {
            db.add(transactionObserver: self)
            state.withLock { $0.attached = true }
        }
        guard let data = try Int.fetchOne(db, sql: "PRAGMA data_version"),
              let schema = try Int.fetchOne(db, sql: "PRAGMA schema_version") else {
            throw DatabaseError(message: "Cannot verify Library data")
        }
        return state.withLock { value in
            if value.dataVersion != data || value.schemaVersion != schema {
                value.snapshot = Snapshot()
                value.dataVersion = data
                value.schemaVersion = schema
            }
            return value.snapshot
        }
    }

    func publish(ifCurrent revision: UUID, _ update: @Sendable (inout Snapshot) -> Void) {
        state.withLock { value in
            guard value.snapshot.revision == revision else { return }
            update(&value.snapshot)
        }
    }

    func rememberExtension(of prefix: LibraryHistoryPage, matching query: LibraryTextFilter.Query,
                           page: LibraryHistoryPage) {
        state.withLock { value in
            guard let stored = value.snapshot.history, stored.query == query,
                  stored.page.presentation.viewportRevision == prefix.presentation.viewportRevision else { return }
            value.snapshot.history = (query, page)
        }
    }

    func observes(eventsOfKind eventKind: DatabaseEventKind) -> Bool {
        switch eventKind.tableName.lowercased() {
        case "watch_history", "episodes", "media_cache", "user_library", "library_folders": true
        default: false
        }
    }

    func databaseDidChange(with event: DatabaseEvent) {
        databaseDidChange()
        stopObservingDatabaseChangesUntilNextTransaction()
    }

    func databaseDidChange() {
        // Evict immediately, also dropping any result still being assembled.
        // A rollback can cost a reread but never exposes uncommitted data.
        state.withLock { $0.snapshot = Snapshot() }
    }

    func databaseDidCommit(_ db: Database) {}
    func databaseDidRollback(_ db: Database) {}
}

enum WatchHistoryBatchPolicy {
    static let maximumEpisodeCompletions = 2_000
    static let maximumEpisodeAliasDeletions = maximumEpisodeCompletions * 4
    static let deletionChunkSize = 500
}

enum WatchHistoryScopeError: Error { case ambiguousEpisode }

actor DatabaseManager {
    private static let logger = Logger(subsystem: "com.vpstudio", category: "database")
    private let libraryReturns = LibraryReturnCache()
    private let databaseWriter: AnyDatabaseWriter?
    private let unavailableMessage: String?
    /// Noted for removal until their rows are saved (`SecretChange`). A cleanup in between leaves them alone.
    nonisolated let secretsBeingAdded = OSAllocatedUnfairLock(initialState: Set<String>())
    private static let watchHistoryRetentionCap = 2_000
    private static let watchHistoryRetentionTTL: TimeInterval = 365 * 24 * 60 * 60
    private static let tasteEventsRetentionCap = 4_000
    private static let tasteEventsRetentionTTL: TimeInterval = 365 * 24 * 60 * 60
    private var lastRetentionSweepDate: Date?

    private var dbPool: AnyDatabaseWriter {
        get throws {
            guard let databaseWriter else {
                throw DatabaseError(message: unavailableMessage ?? "Database unavailable")
            }
            return databaseWriter
        }
    }

    private static func resumeCheckpointID(mediaId: String, episodeId: String?) -> String {
        let episodeComponent = episodeId ?? "movie"
        return "resume::\(mediaId)::\(episodeComponent)"
    }

    private static func legacyProgressID(mediaId: String, episodeId: String?) -> String {
        episodeId.map { "\(mediaId)-\($0)-progress" } ?? "\(mediaId)-progress"
    }

    private static func legacyWatchedID(mediaId: String, episodeId: String?) -> String {
        guard let episodeId else { return "\(mediaId)-watched" }
        return "\(mediaId)-\(episodeId)-watched"
    }

    private static func completionEntryID(mediaId: String, episodeId: String?, watchedAt: Date) -> String {
        let episodeComponent = episodeId ?? "movie"
        let timestamp = Int(watchedAt.timeIntervalSince1970.rounded())
        return "watch::\(mediaId)::\(episodeComponent)::\(timestamp)::\(UUID().uuidString)"
    }

    private struct WatchCheckpointStamp: FetchableRecord {
        let id: String
        let watchedAt: Date?
        let isCompleted: Bool

        init(row: Row) {
            id = row[WatchHistory.Columns.id]
            watchedAt = Date.fromDatabaseValue(row[WatchHistory.Columns.watchedAt])
            isCompleted = Bool.fromDatabaseValue(row[WatchHistory.Columns.isCompleted]) ?? false
        }
    }

    private static func watchCheckpointStamps(in db: Database, mediaIDs: Set<String>, episodeIDs: Set<String>?,
                                              unfinishedOnly: Bool = false) throws -> [WatchCheckpointStamp] {
        guard !mediaIDs.isEmpty else { return [] }
        let scoped = WatchHistory.filter(mediaIDs.contains(WatchHistory.Columns.mediaId))
        let request = unfinishedOnly ? scoped.filter(WatchHistory.Columns.isCompleted == false) : scoped
        let stamps = request.select(WatchHistory.Columns.id, WatchHistory.Columns.watchedAt, WatchHistory.Columns.isCompleted)
            .asRequest(of: WatchCheckpointStamp.self)
        if let episodeIDs {
            let ids = episodeIDs.sorted()
            return try stride(from: 0, to: ids.count, by: 256).flatMap { offset in
                let chunk = Array(ids[offset..<min(offset + 256, ids.count)])
                return try stamps.filter(chunk.contains(WatchHistory.Columns.episodeId)).fetchAll(db)
            }
        }
        return try stamps.filter(WatchHistory.Columns.episodeId == nil).fetchAll(db)
    }

    /// A completion imported today can describe a watch from months ago.
    /// Date authority, not arrival order, governs which resume rows it clears.
    private static func deleteInProgressWatchCheckpoints(in db: Database, stamps: [WatchCheckpointStamp],
                                                         through watchedAt: Date, excludingID: String? = nil) throws {
        let ids = stamps.compactMap { stamp -> String? in
            guard !stamp.isCompleted, stamp.id != excludingID,
                  let date = stamp.watchedAt, date <= watchedAt else { return nil }
            return stamp.id
        }
        for offset in stride(from: 0, to: ids.count, by: 256) {
            let chunk = Array(ids[offset..<min(offset + 256, ids.count)])
            try WatchHistory.filter(chunk.contains(WatchHistory.Columns.id)).deleteAll(db)
        }
    }

    private static func mediaIDLookupCandidates(for mediaId: String) -> Set<String> {
        let trimmed = mediaId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        var candidates = Set([trimmed])
        if let imdbID = IMDbIdentifierPolicy.appScopedID(in: trimmed) {
            var imdbCandidates: Set<String> = [
                imdbID,
                "imdb-\(imdbID)",
                "omdb-\(imdbID)",
            ]
            if let hintedType = mediaTypeHint(from: trimmed) {
                imdbCandidates.formUnion([
                    "\(hintedType.rawValue)-imdb-\(imdbID)",
                    "\(hintedType.rawValue)-omdb-\(imdbID)",
                ])
            } else {
                imdbCandidates.formUnion([
                    "movie-imdb-\(imdbID)",
                    "series-imdb-\(imdbID)",
                    "movie-omdb-\(imdbID)",
                    "series-omdb-\(imdbID)",
                ])
            }
            candidates.formUnion(imdbCandidates)
        }
        if let tmdbID = MetadataProviderIdentifierPolicy.tmdbID(from: trimmed) {
            if let hintedType = mediaTypeHint(from: trimmed) {
                candidates.formUnion([
                    "tmdb-\(tmdbID)",
                    "\(hintedType.rawValue)-tmdb-\(tmdbID)",
                ])
            } else {
                candidates.formUnion([
                    "tmdb-\(tmdbID)",
                    "movie-tmdb-\(tmdbID)",
                    "series-tmdb-\(tmdbID)",
                ])
            }
        }
        return candidates
    }

    /// Candidate set for DESTRUCTIVE operations. TMDb movie and TV numeric
    /// namespaces overlap, so a bare (untyped) `tmdb-N` id expands to both
    /// `movie-tmdb-N` and `series-tmdb-N` and a delete would remove BOTH titles.
    /// For the destructive path, when the id carries no type hint, resolve it to
    /// the single concrete stored type; if genuinely both a movie and a series
    /// exist under that number, fall back to the exact id only rather than
    /// guessing and deleting the wrong one. Typed ids (the normal detail-view
    /// path) are unaffected.
    private static func destructiveMediaIDCandidates(in db: Database, for mediaId: String) throws -> Set<String> {
        let trimmed = mediaId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard mediaTypeHint(from: trimmed) == nil,
              let tmdbID = MetadataProviderIdentifierPolicy.tmdbID(from: trimmed) else {
            return try mediaIDLookupCandidates(in: db, for: mediaId)
        }
        let storedTypes = Set(try MediaItem
            .filter(MediaItem.Columns.tmdbId == tmdbID)
            .fetchAll(db)
            .map(\.type))
        guard storedTypes.count == 1, let resolvedType = storedTypes.first else {
            // Zero or ambiguous → match only the exact bare id, never both types.
            return [trimmed]
        }
        return try mediaIDLookupCandidates(in: db, for: "\(resolvedType.rawValue)-tmdb-\(tmdbID)")
    }

    static func mediaIDLookupCandidates(in db: Database, for mediaId: String) throws -> Set<String> {
        var candidates = mediaIDLookupCandidates(for: mediaId)
        guard !candidates.isEmpty else { return [] }

        let requestedType = mediaTypeHint(from: mediaId)
        func isCompatible(_ item: MediaItem) -> Bool {
            guard let requestedType else { return true }
            return item.type == requestedType
        }

        var linkedItems: [MediaItem] = []
        linkedItems.append(contentsOf: try MediaItem
            .filter(candidates.contains(MediaItem.Columns.id))
            .fetchAll(db)
            .filter(isCompatible))

        let imdbIDs = Set(candidates.compactMap { IMDbIdentifierPolicy.appScopedID(in: $0) })
        if !imdbIDs.isEmpty {
            let imdbAliasCandidates = imdbIDs.reduce(into: Set<String>()) { partial, imdbID in
                partial.formUnion(mediaIDLookupCandidates(for: imdbID))
            }
            linkedItems.append(contentsOf: try MediaItem
                .filter(Array(imdbAliasCandidates).contains(MediaItem.Columns.id))
                .fetchAll(db)
                .filter(isCompatible))
        }

        let tmdbIDs = Set(candidates.compactMap { MetadataProviderIdentifierPolicy.tmdbID(from: $0) })
        if !tmdbIDs.isEmpty {
            linkedItems.append(contentsOf: try MediaItem
                .filter(Array(tmdbIDs).contains(MediaItem.Columns.tmdbId))
                .fetchAll(db)
                .filter(isCompatible))
            // A bare completion must not clear a checkpoint in either
            // typed namespace when the same TMDB number identifies both.
            if requestedType == nil, Set(linkedItems.map(\.type)).count > 1 {
                return [mediaId.trimmingCharacters(in: .whitespacesAndNewlines)]
            }
        }

        for item in linkedItems {
            addMediaAliases(to: &candidates, id: item.id, type: item.type, tmdbID: item.tmdbId,
                requestedType: requestedType)
        }

        return candidates
    }

    private static func addMediaAliases(to candidates: inout Set<String>, id: String, type: MediaType,
                                        tmdbID: Int?, requestedType: MediaType?) {
        candidates.formUnion(mediaIDLookupCandidates(for: id))
        if let tmdbID {
            let identifier = requestedType == nil ? "tmdb-\(tmdbID)" : "\(type.rawValue)-tmdb-\(tmdbID)"
            candidates.formUnion(mediaIDLookupCandidates(for: identifier))
        }
    }

    private static func mediaTypeHint(from mediaId: String) -> MediaType? {
        let normalized = mediaId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return nil }

        for mediaType in MediaType.allCases {
            let prefix = "\(mediaType.rawValue)-"
            if normalized.hasPrefix(prefix) {
                return mediaType
            }
        }

        return nil
    }

    private static func canonicalMediaID(
        in db: Database,
        for mediaId: String,
        typeHint: MediaType? = nil
    ) throws -> String {
        let trimmed = mediaId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let imdbID = IMDbIdentifierPolicy.appScopedID(in: trimmed) else { return trimmed }

        if let type = typeHint ?? mediaTypeHint(from: trimmed) {
            return IMDbIdentifierPolicy.canonicalMediaID(imdbID: imdbID, type: type) ?? trimmed
        }

        let candidates = mediaIDLookupCandidates(for: trimmed)
        if let item = try MediaItem
            .filter(candidates.contains(MediaItem.Columns.id))
            .order(MediaItem.Columns.lastFetched.desc)
            .fetchOne(db) {
            return IMDbIdentifierPolicy.canonicalMediaID(imdbID: imdbID, type: item.type) ?? item.id
        }
        return trimmed
    }

    private static func canonicalEpisodeID(_ episodeId: String?) -> String? {
        guard let episodeId else { return nil }
        return IMDbIdentifierPolicy.canonicalEpisodeID(from: episodeId)
            ?? episodeId.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func rekeyMediaReferences(
        in db: Database,
        from oldID: String,
        to newID: String
    ) throws {
        guard oldID != newID else { return }
        for table in ["episodes", "watch_history", "user_library", "taste_events", "download_tasks"] {
            guard try db.tableExists(table) else { continue }
            try db.execute(
                sql: "UPDATE \"\(table)\" SET mediaId = ? WHERE mediaId = ?",
                arguments: [newID, oldID]
            )
        }
    }

    // MARK: - TMDb Identity Fold

    /// Forensic child-row tallies captured immediately before a stub is rekeyed
    /// into its canonical row. Never read by product code — recovery only.
    private struct IdentityFoldChildCounts: Sendable {
        var watchHistory = 0
        var library = 0
        var taste = 0
        var download = 0
        var episode = 0
    }

    /// Merge for a converging fold: the canonical (IMDb-shaped) row wins every
    /// field; the tmdb-shaped stub only backfills columns the canonical left NULL.
    /// `imdbRating` is deliberately excluded — stub ratings carry TMDb
    /// `vote_average` provenance (v19 spirit), so they are never copied onto the
    /// canonical, even when the canonical rating is NULL.
    private static func foldMergedMediaItem(canonical: MediaItem, stub: MediaItem) -> MediaItem {
        var merged = canonical
        if merged.title.isEmpty { merged.title = stub.title }
        merged.year = merged.year ?? stub.year
        merged.posterPath = merged.posterPath ?? stub.posterPath
        merged.backdropPath = merged.backdropPath ?? stub.backdropPath
        merged.overview = merged.overview ?? stub.overview
        if merged.genres.isEmpty { merged.genres = stub.genres }
        // imdbRating intentionally NOT filled from the stub (TMDb-sourced provenance).
        merged.runtime = merged.runtime ?? stub.runtime
        merged.status = merged.status ?? stub.status
        merged.tmdbId = merged.tmdbId ?? stub.tmdbId
        merged.lastFetched = merged.lastFetched ?? stub.lastFetched
        return merged
    }

    private static func foldChildCounts(in db: Database, mediaID: String) throws -> IdentityFoldChildCounts {
        func count(_ table: String) throws -> Int {
            guard try db.tableExists(table) else { return 0 }
            return try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM \"\(table)\" WHERE mediaId = ?",
                arguments: [mediaID]
            ) ?? 0
        }
        return IdentityFoldChildCounts(
            watchHistory: try count("watch_history"),
            library: try count("user_library"),
            taste: try count("taste_events"),
            download: try count("download_tasks"),
            episode: try count("episodes")
        )
    }

    private static func appendIdentityFoldLog(
        in db: Database,
        from oldID: String,
        to newID: String,
        counts: IdentityFoldChildCounts
    ) throws {
        guard try db.tableExists("identity_fold_log") else { return }
        try db.execute(
            sql: """
            INSERT INTO identity_fold_log
            (from_id, to_id, folded_at, watch_history_count, library_count, taste_count, download_count, episode_count)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            """,
            arguments: [
                oldID, newID, Date(),
                counts.watchHistory, counts.library, counts.taste, counts.download, counts.episode,
            ]
        )
        // Bounded forensic log: keep only the newest 500 rows.
        try db.execute(
            sql: """
            DELETE FROM identity_fold_log
            WHERE id NOT IN (SELECT id FROM identity_fold_log ORDER BY id DESC LIMIT 500)
            """
        )
    }

    /// Folds every tmdb-shaped stub carrying `tmdbID` into the canonical
    /// IMDb-shaped row `canonicalID`, inside an already-open write transaction.
    /// All guards are re-read here so a racing writer that already folded the
    /// stub simply finds nothing and returns 0 (never aborts the outer write).
    ///
    /// Guards (all mandatory): canonical is IMDb-shaped and matches `type`;
    /// stub is tmdb-shaped carrying `tmdbID`; stub.type == canonical.type; BOTH
    /// years non-nil with |Δ| <= 1; normalized-title equality; self-exclusion.
    /// Years outside this range are treated as corrupt/hostile input (remote
    /// APIs are not trusted): the fold refuses to run rather than risk merging
    /// on garbage, and the bounded range makes the |Δ| subtraction below
    /// mathematically incapable of overflowing.
    private static let plausibleFoldYears = 1800...3000

    private static func foldYearsCorroborate(_ a: Int?, _ b: Int?) -> Bool {
        guard let a, let b,
              plausibleFoldYears.contains(a), plausibleFoldYears.contains(b) else { return false }
        return abs(a - b) <= 1
    }

    @discardableResult
    private static func foldTMDbStub(
        in db: Database,
        intoCanonicalID canonicalID: String,
        tmdbID: Int,
        type: MediaType
    ) throws -> Int {
        // Re-read the canonical row inside the transaction.
        guard var canonical = try MediaItem.fetchOne(db, key: canonicalID) else { return 0 }
        // Never fold into another stub — the destination must be IMDb-shaped.
        guard IMDbIdentifierPolicy.appScopedID(in: canonical.id) != nil else { return 0 }
        guard canonical.type == type else { return 0 }
        // The canonical row's OWN persisted tmdbId must match. A remote
        // imdb/tmdb pair (Trakt response) is a claim, not identity proof — a
        // crafted pair must never steer a destructive merge between same-title
        // works. tmdbId is populated by our own detail/external-id hydration.
        guard canonical.tmdbId == tmdbID else { return 0 }

        let canonicalTitleKey = normalizedTitleEquivalenceKey(canonical.title)
        guard !canonicalTitleKey.isEmpty else { return 0 }
        guard let canonicalYear = canonical.year else { return 0 }

        // Candidate stubs: three exact keys + tmdbId-column scan.
        var stubsByID: [String: MediaItem] = [:]
        let exactKeys: Set<String> = ["tmdb-\(tmdbID)", "movie-tmdb-\(tmdbID)", "series-tmdb-\(tmdbID)"]
        for row in try MediaItem.filter(exactKeys.contains(MediaItem.Columns.id)).fetchAll(db) {
            stubsByID[row.id] = row
        }
        for row in try MediaItem.filter(MediaItem.Columns.tmdbId == tmdbID).fetchAll(db) {
            stubsByID[row.id] = row
        }

        var foldedCount = 0
        for (stubID, stub) in stubsByID.sorted(by: { $0.key < $1.key }) {
            guard stubID != canonicalID else { continue }                          // self-exclusion
            guard IMDbIdentifierPolicy.appScopedID(in: stubID) == nil,             // stub is tmdb-shaped
                  MetadataProviderIdentifierPolicy.tmdbID(from: stubID) == tmdbID else { continue }
            guard stub.type == canonical.type else { continue }                    // type equality
            guard Self.foldYearsCorroborate(stub.year, canonicalYear) else { continue } // both years plausible, |Δ|<=1
            let stubTitleKey = normalizedTitleEquivalenceKey(stub.title)           // title corroboration
            guard !stubTitleKey.isEmpty, stubTitleKey == canonicalTitleKey else { continue }

            let counts = try foldChildCounts(in: db, mediaID: stubID)
            canonical = foldMergedMediaItem(canonical: canonical, stub: stub)
            try canonical.save(db)
            try rekeyMediaReferences(in: db, from: stubID, to: canonical.id)
            _ = try MediaItem.deleteOne(db, key: stubID)
            try appendIdentityFoldLog(in: db, from: stubID, to: canonical.id, counts: counts)
            foldedCount += 1
        }
        return foldedCount
    }

    /// Backlog variant: given a tmdb-shaped stub, discover its unambiguous
    /// canonical row (exactly one IMDb-shaped row sharing tmdbId + type + year
    /// sanity + normalized title) and fold it. 0 or 2+ canonicals → no-op.
    @discardableResult
    private static func foldStubIntoCanonicalIfUnambiguous(in db: Database, stubID: String) throws -> Int {
        guard let stub = try MediaItem.fetchOne(db, key: stubID) else { return 0 }
        guard IMDbIdentifierPolicy.appScopedID(in: stub.id) == nil,
              let tmdbID = MetadataProviderIdentifierPolicy.tmdbID(from: stub.id) else { return 0 }
        guard let stubYear = stub.year, plausibleFoldYears.contains(stubYear) else { return 0 } // NULL/implausible year → never fold
        let stubTitleKey = normalizedTitleEquivalenceKey(stub.title)
        guard !stubTitleKey.isEmpty else { return 0 }

        let candidates = try MediaItem
            .filter(MediaItem.Columns.tmdbId == tmdbID)
            .fetchAll(db)
            .filter { row in
                row.id != stubID
                    && IMDbIdentifierPolicy.appScopedID(in: row.id) != nil
                    && row.type == stub.type
                    && foldYearsCorroborate(row.year, stubYear)
                    && normalizedTitleEquivalenceKey(row.title) == stubTitleKey
            }
        let uniqueCanonicalIDs = Set(candidates.map { $0.id })
        guard uniqueCanonicalIDs.count == 1, let canonicalID = uniqueCanonicalIDs.first else { return 0 }
        return try foldTMDbStub(in: db, intoCanonicalID: canonicalID, tmdbID: tmdbID, type: stub.type)
    }

    /// Collapses duplicate child rows that the historical tmdb-primary leak
    /// created once convergence keys them onto one media id. `taste_events` is
    /// intentionally untouched (recency-based readers govern rating multiplicity).
    private static func deduplicateConvergedRows(in db: Database) throws -> (library: Int, watchHistory: Int) {
        var libraryRemoved = 0
        var watchHistoryRemoved = 0

        if try db.tableExists("user_library") {
            let before = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM user_library") ?? 0
            // Within (mediaId, listType, folderId) groups identical in every other
            // non-PK column except addedAt, keep the earliest addedAt (rowid tiebreak).
            try db.execute(sql: """
                DELETE FROM user_library
                WHERE EXISTS (
                    SELECT 1 FROM user_library AS keeper
                    WHERE keeper.mediaId = user_library.mediaId
                      AND keeper.listType = user_library.listType
                      AND keeper.folderId = user_library.folderId
                      AND IFNULL(keeper.customListName, '') = IFNULL(user_library.customListName, '')
                      AND IFNULL(keeper.releaseDateHint, '') = IFNULL(user_library.releaseDateHint, '')
                      AND IFNULL(keeper.renewalStatus, '') = IFNULL(user_library.renewalStatus, '')
                      AND (
                          keeper.addedAt < user_library.addedAt
                          OR (keeper.addedAt = user_library.addedAt AND keeper.rowid < user_library.rowid)
                      )
                )
                """)
            let after = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM user_library") ?? 0
            libraryRemoved = max(0, before - after)
        }

        if try db.tableExists("watch_history") {
            let before = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM watch_history") ?? 0
            // Delete only rows byte-identical in ALL non-PK columns; rows that
            // differ in progress/position are distinct and preserved.
            try db.execute(sql: """
                DELETE FROM watch_history
                WHERE EXISTS (
                    SELECT 1 FROM watch_history AS keeper
                    WHERE keeper.mediaId = watch_history.mediaId
                      AND IFNULL(keeper.episodeId, '') = IFNULL(watch_history.episodeId, '')
                      AND keeper.title = watch_history.title
                      AND keeper.progress = watch_history.progress
                      AND keeper.duration = watch_history.duration
                      AND IFNULL(keeper.quality, '') = IFNULL(watch_history.quality, '')
                      AND IFNULL(keeper.debridService, '') = IFNULL(watch_history.debridService, '')
                      AND IFNULL(keeper.streamURL, '') = IFNULL(watch_history.streamURL, '')
                      AND IFNULL(keeper.lastFrameImagePath, '') = IFNULL(watch_history.lastFrameImagePath, '')
                      AND IFNULL(keeper.recoveryContextJSON, '') = IFNULL(watch_history.recoveryContextJSON, '')
                      AND keeper.watchedAt = watch_history.watchedAt
                      AND keeper.isCompleted = watch_history.isCompleted
                      AND keeper.rowid < watch_history.rowid
                )
                """)
            let after = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM watch_history") ?? 0
            watchHistoryRemoved = max(0, before - after)
        }

        return (libraryRemoved, watchHistoryRemoved)
    }

    /// Cheap existence probe: does any duplicate group the dedup pass would
    /// collapse actually exist? A `GROUP BY … HAVING COUNT(*) > 1` short-circuits
    /// on the first duplicate, so a steady-state library (no dupes) skips the
    /// heavier correlated-EXISTS deletes entirely rather than scanning on every
    /// launch. Historical duplicates left by the tmdb-primary leak are still
    /// caught even when no new fold happened this session.
    private static func convergedDuplicatesExist(in db: Database) throws -> Bool {
        if try db.tableExists("user_library") {
            let exists = try Bool.fetchOne(db, sql: """
                SELECT EXISTS(
                    SELECT 1 FROM user_library
                    GROUP BY mediaId, listType, folderId,
                             IFNULL(customListName, ''), IFNULL(releaseDateHint, ''), IFNULL(renewalStatus, '')
                    HAVING COUNT(*) > 1
                )
                """) ?? false
            if exists { return true }
        }
        if try db.tableExists("watch_history") {
            let exists = try Bool.fetchOne(db, sql: """
                SELECT EXISTS(
                    SELECT 1 FROM watch_history
                    GROUP BY mediaId, IFNULL(episodeId, ''), title, progress, duration,
                             IFNULL(quality, ''), IFNULL(debridService, ''), IFNULL(streamURL, ''),
                             IFNULL(lastFrameImagePath, ''), IFNULL(recoveryContextJSON, ''),
                             watchedAt, isCompleted
                    HAVING COUNT(*) > 1
                )
                """) ?? false
            if exists { return true }
        }
        return false
    }

    private static func mediaIDAliasPreferenceRank(_ candidate: String, requestedMediaId: String) -> Int {
        let normalizedCandidate = candidate.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedRequested = requestedMediaId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        if let requestedIMDbID = IMDbIdentifierPolicy.appScopedID(in: normalizedRequested) {
            let canonicalOMDbID = IMDbIdentifierPolicy.canonicalMediaID(
                imdbID: requestedIMDbID,
                type: .series
            )
            if normalizedCandidate == canonicalOMDbID {
                return 0
            }
        }

        if normalizedCandidate == normalizedRequested {
            return 10
        }

        if let requestedIMDbID = IMDbIdentifierPolicy.appScopedID(in: normalizedRequested),
           IMDbIdentifierPolicy.appScopedID(in: normalizedCandidate) == requestedIMDbID {
            return 20
        }

        if let requestedTMDBID = MetadataProviderIdentifierPolicy.tmdbID(from: normalizedRequested),
           MetadataProviderIdentifierPolicy.tmdbID(from: normalizedCandidate) == requestedTMDBID {
            return 30
        }

        return 100
    }

    private static func deduplicatedEpisodesForAliasLookup(
        _ episodes: [Episode],
        requestedMediaId: String
    ) -> [Episode] {
        var seenEpisodes = Set<String>()
        return episodes.enumerated()
            .sorted { lhsEntry, rhsEntry in
                let lhs = lhsEntry.element
                let rhs = rhsEntry.element
                if lhs.episodeNumber != rhs.episodeNumber {
                    return lhs.episodeNumber < rhs.episodeNumber
                }

                let lhsRank = mediaIDAliasPreferenceRank(lhs.mediaId, requestedMediaId: requestedMediaId)
                let rhsRank = mediaIDAliasPreferenceRank(rhs.mediaId, requestedMediaId: requestedMediaId)
                if lhsRank != rhsRank {
                    return lhsRank < rhsRank
                }

                // fetchEpisodes supplies newest storage rows first. Preserve
                // that deterministic order instead of choosing an alias by an
                // unrelated lexical episode id comparison.
                return lhsEntry.offset < rhsEntry.offset
            }
            .map(\.element)
            .filter { episode in
                seenEpisodes.insert("\(episode.seasonNumber)::\(episode.episodeNumber)").inserted
            }
    }

    private static func databaseConfiguration() -> Configuration {
        var config = Configuration()
        #if DEBUG
        if ProcessInfo.processInfo.environment["VPSTUDIO_SQL_TRACE"] != nil {
            config.prepareDatabase { db in
                db.trace { statement in
                    Self.logger.debug("SQL: \(statement, privacy: .public)")
                }
            }
        }
        #endif
        return config
    }

    private init(writer: any DatabaseWriter) {
        databaseWriter = AnyDatabaseWriter(writer)
        unavailableMessage = nil
    }

    private init(unavailableMessage: String) {
        databaseWriter = nil
        self.unavailableMessage = unavailableMessage
    }

    init(path: String? = nil) throws {
        let dbPath: String
        if let path {
            dbPath = path
        } else {
            guard let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
                throw CocoaError(.fileNoSuchFile, userInfo: [NSLocalizedDescriptionKey: "Application Support directory unavailable"])
            }
            let dbDir = appSupport.appendingPathComponent("VPStudio", isDirectory: true)
            try? FileManager.default.createDirectory(at: dbDir, withIntermediateDirectories: true)
            dbPath = dbDir.appendingPathComponent("vpstudio.sqlite").path
        }

        self.init(writer: try DatabasePool(path: dbPath, configuration: Self.databaseConfiguration()))
    }

    init(inMemoryNamed name: String) throws {
        self.init(writer: try DatabaseQueue(named: name, configuration: Self.databaseConfiguration()))
    }

    nonisolated static func unavailable(message: String) -> DatabaseManager {
        DatabaseManager(unavailableMessage: message)
    }

    func migrate() async throws {
        var migrator = DatabaseMigrator()

        migrator.registerMigration("v1_initial") { db in
            try db.create(table: "media_cache") { t in
                t.primaryKey("id", .text)
                t.column("type", .text).notNull()
                t.column("title", .text).notNull()
                t.column("year", .integer)
                t.column("posterPath", .text)
                t.column("backdropPath", .text)
                t.column("overview", .text)
                t.column("genres", .blob)
                t.column("imdbRating", .double)
                t.column("runtime", .integer)
                t.column("status", .text)
                t.column("tmdbId", .integer)
                t.column("lastFetched", .datetime)
            }

            try db.create(table: "episodes") { t in
                t.primaryKey("id", .text)
                t.column("mediaId", .text).notNull().indexed()
                t.column("seasonNumber", .integer).notNull()
                t.column("episodeNumber", .integer).notNull()
                t.column("title", .text)
                t.column("overview", .text)
                t.column("airDate", .text)
                t.column("stillPath", .text)
                t.column("runtime", .integer)
            }

            try db.create(table: "watch_history") { t in
                t.primaryKey("id", .text)
                t.column("mediaId", .text).notNull().indexed()
                t.column("episodeId", .text)
                t.column("title", .text).notNull()
                t.column("progress", .double).notNull().defaults(to: 0)
                t.column("duration", .double).notNull().defaults(to: 0)
                t.column("quality", .text)
                t.column("debridService", .text)
                t.column("streamURL", .text)
                t.column("watchedAt", .datetime).notNull()
                t.column("isCompleted", .boolean).notNull().defaults(to: false)
            }

            try db.create(table: "user_library") { t in
                t.primaryKey("id", .text)
                t.column("mediaId", .text).notNull().indexed()
                t.column("folderId", .text).notNull()
                t.column("listType", .text).notNull()
                t.column("addedAt", .datetime).notNull()
                t.column("customListName", .text)
                t.column("releaseDateHint", .text)
                t.column("renewalStatus", .text)
            }

            try db.create(table: "library_folders") { t in
                t.primaryKey("id", .text)
                t.column("name", .text).notNull()
                t.column("parentId", .text)
                t.column("listType", .text).notNull()
                t.column("folderKind", .text).notNull().defaults(to: "manual")
                t.column("isSystem", .boolean).notNull().defaults(to: false)
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
            }

            try db.create(table: "debrid_configs") { t in
                t.primaryKey("id", .text)
                t.column("serviceType", .text).notNull()
                t.column("apiTokenRef", .text).notNull()
                t.column("isActive", .boolean).notNull().defaults(to: true)
                t.column("priority", .integer).notNull().defaults(to: 0)
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
            }

            try db.create(table: "indexer_configs") { t in
                t.primaryKey("id", .text)
                t.column("name", .text).notNull()
                t.column("indexerType", .text).notNull()
                t.column("baseURL", .text)
                t.column("apiKey", .text)
                t.column("isActive", .boolean).notNull().defaults(to: true)
                t.column("priority", .integer).notNull().defaults(to: 0)
                t.column("providerSubtype", .text).notNull().defaults(to: IndexerConfig.ProviderSubtype.builtIn.rawValue)
                t.column("endpointPath", .text).notNull().defaults(to: "")
                t.column("categoryFilter", .text)
                t.column("apiKeyTransport", .text).notNull().defaults(to: IndexerConfig.APIKeyTransport.header.rawValue)
            }

            try db.create(table: "user_taste_profiles") { t in
                t.primaryKey("id", .text)
                t.column("likedGenres", .blob)
                t.column("dislikedGenres", .blob)
                t.column("preferredDecades", .blob)
                t.column("preferredLanguages", .blob)
                t.column("eventCount", .integer).notNull().defaults(to: 0)
                t.column("updatedAt", .datetime).notNull()
            }

            try db.create(table: "taste_events") { t in
                t.primaryKey("id", .text)
                t.column("userId", .text).notNull().defaults(to: "default")
                t.column("mediaId", .text)
                t.column("episodeId", .text)
                t.column("eventType", .text).notNull()
                t.column("signalStrength", .double).notNull().defaults(to: 1.0)
                t.column("watchedState", .text)
                t.column("feedbackScale", .text)
                t.column("feedbackValue", .double)
                t.column("source", .text)
                t.column("metadata", .blob)
                t.column("createdAt", .datetime).notNull()
            }

            try db.create(table: "app_settings") { t in
                t.primaryKey("key", .text)
                t.column("value", .text)
            }
        }

        migrator.registerMigration("v2_downloads_and_environments") { db in
            try db.create(table: "download_tasks", ifNotExists: true) { t in
                t.primaryKey("id", .text)
                t.column("mediaId", .text).notNull().indexed()
                t.column("episodeId", .text)
                t.column("streamURL", .text).notNull()
                t.column("fileName", .text).notNull()
                t.column("status", .text).notNull().defaults(to: DownloadStatus.queued.rawValue)
                t.column("progress", .double).notNull().defaults(to: 0)
                t.column("bytesWritten", .integer).notNull().defaults(to: 0)
                t.column("totalBytes", .integer)
                t.column("destinationPath", .text)
                t.column("errorMessage", .text)
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull().indexed()
            }

            try db.create(table: "environment_assets", ifNotExists: true) { t in
                t.primaryKey("id", .text)
                t.column("name", .text).notNull()
                t.column("sourceType", .text).notNull()
                t.column("assetPath", .text).notNull()
                t.column("thumbnailPath", .text)
                t.column("licenseName", .text)
                t.column("sourceAttributionURL", .text)
                t.column("previewImagePath", .text)
                t.column("createdAt", .datetime).notNull()
                t.column("isActive", .boolean).notNull().defaults(to: false).indexed()
            }
        }

        migrator.registerMigration("v3_indexers_and_environment_metadata") { db in
            func addColumnIfMissing(
                table: String,
                column: String,
                definition: String
            ) throws {
                let columns = try db.columns(in: table)
                let hasColumn = columns.contains { $0.name.caseInsensitiveCompare(column) == .orderedSame }
                if !hasColumn {
                    let quotedTable = "\"\(table.replacingOccurrences(of: "\"", with: "\"\""))\""
                    let quotedColumn = "\"\(column.replacingOccurrences(of: "\"", with: "\"\""))\""
                    try db.execute(sql: "ALTER TABLE \(quotedTable) ADD COLUMN \(quotedColumn) \(definition)")
                }
            }

            try addColumnIfMissing(
                table: "indexer_configs",
                column: "providerSubtype",
                definition: "TEXT NOT NULL DEFAULT '\(IndexerConfig.ProviderSubtype.builtIn.rawValue)'"
            )
            try addColumnIfMissing(
                table: "indexer_configs",
                column: "endpointPath",
                definition: "TEXT NOT NULL DEFAULT ''"
            )
            try addColumnIfMissing(
                table: "indexer_configs",
                column: "categoryFilter",
                definition: "TEXT"
            )
            try addColumnIfMissing(
                table: "indexer_configs",
                column: "apiKeyTransport",
                definition: "TEXT NOT NULL DEFAULT '\(IndexerConfig.APIKeyTransport.header.rawValue)'"
            )

            try addColumnIfMissing(
                table: "environment_assets",
                column: "licenseName",
                definition: "TEXT"
            )
            try addColumnIfMissing(
                table: "environment_assets",
                column: "sourceAttributionURL",
                definition: "TEXT"
            )
            try addColumnIfMissing(
                table: "environment_assets",
                column: "previewImagePath",
                definition: "TEXT"
            )

            try addColumnIfMissing(
                table: "environment_assets",
                column: "hdriYawOffset",
                definition: "REAL"
            )
        }

        // v4: no-op, column already added in v3
        migrator.registerMigration("v4_hdri_yaw_offset") { _ in }

        migrator.registerMigration("v5_ai_usage_log") { db in
            try db.create(table: "ai_usage_log", ifNotExists: true) { t in
                t.primaryKey("id", .text)
                t.column("provider", .text).notNull()
                t.column("model", .text).notNull()
                t.column("inputTokens", .integer).notNull().defaults(to: 0)
                t.column("outputTokens", .integer).notNull().defaults(to: 0)
                t.column("estimatedCostUSD", .double).notNull().defaults(to: 0)
                t.column("requestType", .text).notNull()
                t.column("createdAt", .datetime).notNull()
            }
        }

        migrator.registerMigration("v6_ai_context_snapshots") { db in
            try db.create(table: "ai_context_snapshots", ifNotExists: true) { t in
                t.primaryKey("id", .text)
                t.column("snapshotJSON", .text).notNull()
                t.column("createdAt", .datetime).notNull()
            }
        }

        migrator.registerMigration("v7_library_folder_sort_order") { db in
            try db.alter(table: "library_folders") { t in
                t.add(column: "sortOrder", .integer).notNull().defaults(to: 0)
            }

            // Backfill existing manual folders with alphabetical rank per listType.
            let listTypes = ["watchlist", "favorites"]
            for listType in listTypes {
                let rows = try Row.fetchAll(db, sql: """
                    SELECT id FROM library_folders
                    WHERE listType = ? AND isSystem = 0
                    ORDER BY name COLLATE NOCASE ASC
                    """, arguments: [listType])
                for (index, row) in rows.enumerated() {
                    let folderId: String = row["id"]
                    try db.execute(
                        sql: "UPDATE library_folders SET sortOrder = ? WHERE id = ?",
                        arguments: [index, folderId]
                    )
                }
            }
        }

        migrator.registerMigration("v8_download_metadata") { db in
            func addColumnIfMissing(table: String, column: String, definition: String) throws {
                let columns = try db.columns(in: table)
                let hasColumn = columns.contains { $0.name.caseInsensitiveCompare(column) == .orderedSame }
                if !hasColumn {
                    let quotedTable = "\"\(table.replacingOccurrences(of: "\"", with: "\"\""))\""
                    let quotedColumn = "\"\(column.replacingOccurrences(of: "\"", with: "\"\""))\""
                    try db.execute(sql: "ALTER TABLE \(quotedTable) ADD COLUMN \(quotedColumn) \(definition)")
                }
            }

            try addColumnIfMissing(table: "download_tasks", column: "mediaTitle", definition: "TEXT NOT NULL DEFAULT ''")
            try addColumnIfMissing(table: "download_tasks", column: "mediaType", definition: "TEXT NOT NULL DEFAULT 'movie'")
            try addColumnIfMissing(table: "download_tasks", column: "posterPath", definition: "TEXT")
            try addColumnIfMissing(table: "download_tasks", column: "seasonNumber", definition: "INTEGER")
            try addColumnIfMissing(table: "download_tasks", column: "episodeNumber", definition: "INTEGER")
            try addColumnIfMissing(table: "download_tasks", column: "episodeTitle", definition: "TEXT")
        }

        migrator.registerMigration("v9_trakt_list_mappings") { db in
            try db.create(table: "trakt_list_mappings", ifNotExists: true) { t in
                t.column("id", .text).primaryKey()
                t.column("traktListId", .integer).notNull()
                t.column("traktListSlug", .text)
                t.column("localFolderId", .text).notNull()
                t.column("listType", .text).notNull().defaults(to: "watchlist")
                t.column("lastSyncedAt", .datetime).notNull()
            }
            try db.create(
                index: "idx_trakt_list_mappings_trakt_id",
                on: "trakt_list_mappings",
                columns: ["traktListId"],
                unique: true,
                ifNotExists: true
            )
            try db.create(
                index: "idx_trakt_list_mappings_folder_id",
                on: "trakt_list_mappings",
                columns: ["localFolderId"],
                unique: true,
                ifNotExists: true
            )
        }

        migrator.registerMigration("v10_local_models") { db in
            try db.create(table: "local_models", ifNotExists: true) { t in
                t.primaryKey("id", .text)
                t.column("displayName", .text).notNull()
                t.column("huggingFaceRepo", .text).notNull()
                t.column("revision", .text).notNull().defaults(to: "main")
                t.column("parameterCount", .text).notNull()
                t.column("quantization", .text).notNull()
                t.column("diskSizeMB", .integer).notNull()
                t.column("minMemoryMB", .integer).notNull()
                t.column("expectedFileCount", .integer).notNull().defaults(to: 0)
                t.column("maxContextTokens", .integer).notNull()
                t.column("effectivePromptCap", .integer).notNull()
                t.column("effectiveOutputCap", .integer).notNull()
                t.column("status", .text).notNull().defaults(to: "available")
                t.column("downloadProgress", .double).notNull().defaults(to: 0)
                t.column("downloadedBytes", .integer).notNull().defaults(to: 0)
                t.column("totalBytes", .integer).notNull().defaults(to: 0)
                t.column("lastProgressAt", .datetime)
                t.column("checksumSHA256", .text)
                t.column("validationState", .text).notNull().defaults(to: "pending")
                t.column("localPath", .text)
                t.column("partialDownloadPath", .text)
                t.column("isDefault", .boolean).notNull().defaults(to: false)
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
            }
        }

        migrator.registerMigration("v11_download_recovery_context") { db in
            let columns = try db.columns(in: "download_tasks")
            let hasColumn = columns.contains { $0.name.caseInsensitiveCompare("recoveryContextJSON") == .orderedSame }
            if !hasColumn {
                try db.execute(sql: "ALTER TABLE \"download_tasks\" ADD COLUMN \"recoveryContextJSON\" TEXT")
            }
        }

        migrator.registerMigration("v12_history_and_query_indices") { db in
            try db.create(
                index: "idx_watch_history_media_episode_watched_at",
                on: "watch_history",
                columns: ["mediaId", "episodeId", "watchedAt"],
                ifNotExists: true
            )
            try db.create(
                index: "idx_watch_history_completed_watched_at",
                on: "watch_history",
                columns: ["isCompleted", "watchedAt"],
                ifNotExists: true
            )
            try db.create(
                index: "idx_user_library_list_folder_added_at",
                on: "user_library",
                columns: ["listType", "folderId", "addedAt"],
                ifNotExists: true
            )
            try db.create(
                index: "idx_taste_events_user_created_at",
                on: "taste_events",
                columns: ["userId", "createdAt"],
                ifNotExists: true
            )
            try db.create(
                index: "idx_taste_events_user_media_event_created_at",
                on: "taste_events",
                columns: ["userId", "mediaId", "eventType", "createdAt"],
                ifNotExists: true
            )
        }

        migrator.registerMigration("v13_download_task_storage_hardening") { db in
            try db.create(table: "download_tasks_v13") { t in
                t.primaryKey("id", .text)
                t.column("mediaId", .text).notNull()
                t.column("episodeId", .text)
                t.column("streamURL", .text)
                t.column("fileName", .text).notNull()
                t.column("status", .text).notNull().defaults(to: DownloadStatus.queued.rawValue)
                t.column("progress", .double).notNull().defaults(to: 0)
                t.column("bytesWritten", .integer).notNull().defaults(to: 0)
                t.column("totalBytes", .integer)
                t.column("destinationPath", .text)
                t.column("errorMessage", .text)
                t.column("mediaTitle", .text).notNull().defaults(to: "")
                t.column("mediaType", .text).notNull().defaults(to: "movie")
                t.column("posterPath", .text)
                t.column("seasonNumber", .integer)
                t.column("episodeNumber", .integer)
                t.column("episodeTitle", .text)
                t.column("recoveryContextJSON", .text)
                t.column("expectedBytes", .integer)
                t.column("resumeDataBase64", .text)
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
            }

            try db.execute(sql: """
                INSERT INTO download_tasks_v13 (
                    id,
                    mediaId,
                    episodeId,
                    streamURL,
                    fileName,
                    status,
                    progress,
                    bytesWritten,
                    totalBytes,
                    destinationPath,
                    errorMessage,
                    mediaTitle,
                    mediaType,
                    posterPath,
                    seasonNumber,
                    episodeNumber,
                    episodeTitle,
                    recoveryContextJSON,
                    expectedBytes,
                    resumeDataBase64,
                    createdAt,
                    updatedAt
                )
                SELECT
                    id,
                    mediaId,
                    episodeId,
                    NULLIF(TRIM(streamURL), ''),
                    fileName,
                    status,
                    progress,
                    bytesWritten,
                    totalBytes,
                    destinationPath,
                    errorMessage,
                    COALESCE(mediaTitle, ''),
                    COALESCE(mediaType, 'movie'),
                    posterPath,
                    seasonNumber,
                    episodeNumber,
                    episodeTitle,
                    recoveryContextJSON,
                    CASE
                        WHEN totalBytes IS NOT NULL AND totalBytes > 0 THEN totalBytes
                        ELSE NULL
                    END,
                    NULL,
                    createdAt,
                    updatedAt
                FROM download_tasks
                """)

            try db.drop(table: "download_tasks")
            try db.rename(table: "download_tasks_v13", to: "download_tasks")
            try db.create(
                index: "idx_download_tasks_media_id",
                on: "download_tasks",
                columns: ["mediaId"],
                ifNotExists: true
            )
            try db.create(
                index: "idx_download_tasks_updated_at",
                on: "download_tasks",
                columns: ["updatedAt"],
                ifNotExists: true
            )
        }

        migrator.registerMigration("v14_recovery_download_transport_redaction") { db in
            try db.execute(
                sql: """
                UPDATE download_tasks
                SET streamURL = NULL,
                    resumeDataBase64 = NULL
                WHERE recoveryContextJSON IS NOT NULL
                """
            )
        }

        migrator.registerMigration("v15_indexer_header_auth_defaults") { db in
            try db.execute(
                sql: """
                UPDATE indexer_configs
                SET apiKeyTransport = ?
                WHERE apiKeyTransport = ?
                  AND indexerType IN (?, ?, ?)
                """,
                arguments: [
                    IndexerConfig.APIKeyTransport.header.rawValue,
                    IndexerConfig.APIKeyTransport.query.rawValue,
                    IndexerConfig.IndexerType.jackett.rawValue,
                    IndexerConfig.IndexerType.prowlarr.rawValue,
                    IndexerConfig.IndexerType.torznab.rawValue,
                ]
            )
        }

        migrator.registerMigration("v16_watch_history_resume_artwork") { db in
            let columns = try db.columns(in: "watch_history")
            func hasColumn(_ name: String) -> Bool {
                columns.contains { $0.name.caseInsensitiveCompare(name) == .orderedSame }
            }
            if !hasColumn("lastFrameImagePath") {
                try db.execute(sql: "ALTER TABLE \"watch_history\" ADD COLUMN \"lastFrameImagePath\" TEXT")
            }
            if !hasColumn("recoveryContextJSON") {
                try db.execute(sql: "ALTER TABLE \"watch_history\" ADD COLUMN \"recoveryContextJSON\" TEXT")
            }
        }

        migrator.registerMigration("v17_environment_tag") { db in
            let columns = try db.columns(in: "environment_assets")
            let hasColumn = columns.contains { $0.name.caseInsensitiveCompare("environmentTag") == .orderedSame }
            if !hasColumn {
                try db.execute(sql: "ALTER TABLE \"environment_assets\" ADD COLUMN \"environmentTag\" TEXT")
            }
        }

        migrator.registerMigration("v18_canonical_omdb_identity") { db in
            func updateMediaReferences(from oldID: String, to newID: String) throws {
                guard oldID != newID else { return }
                for table in ["episodes", "watch_history", "user_library", "taste_events", "download_tasks"] {
                    guard try db.tableExists(table) else { continue }
                    try db.execute(
                        sql: "UPDATE \"\(table)\" SET mediaId = ? WHERE mediaId = ?",
                        arguments: [newID, oldID]
                    )
                }
            }

            func mergedMediaItem(canonical: MediaItem, legacy: MediaItem) -> MediaItem {
                let canonicalIsNewest = (canonical.lastFetched ?? .distantPast)
                    >= (legacy.lastFetched ?? .distantPast)
                let newest = canonicalIsNewest ? canonical : legacy
                let other = canonicalIsNewest ? legacy : canonical
                return MediaItem(
                    id: canonical.id,
                    type: canonical.type,
                    title: newest.title.isEmpty ? other.title : newest.title,
                    year: newest.year ?? other.year,
                    posterPath: newest.posterPath ?? other.posterPath,
                    backdropPath: newest.backdropPath ?? other.backdropPath,
                    overview: newest.overview ?? other.overview,
                    genres: newest.genres.isEmpty ? other.genres : newest.genres,
                    imdbRating: newest.imdbRating ?? other.imdbRating,
                    runtime: newest.runtime ?? other.runtime,
                    status: newest.status ?? other.status,
                    tmdbId: newest.tmdbId ?? other.tmdbId,
                    lastFetched: max(newest.lastFetched ?? .distantPast, other.lastFetched ?? .distantPast)
                )
            }

            let cachedItems = try MediaItem.fetchAll(db)
            var migratedMediaIDs: [String: String] = [:]
            for legacy in cachedItems {
                guard let canonicalID = IMDbIdentifierPolicy.canonicalMediaID(
                    from: legacy.id,
                    type: legacy.type
                ), canonicalID != legacy.id else { continue }

                migratedMediaIDs[legacy.id] = canonicalID
                var canonicalLegacy = legacy.withID(canonicalID)
                if legacy.tmdbId != nil,
                   !legacy.id.lowercased().contains("-omdb-") {
                    // Older TMDb detail rows used vote_average in the
                    // `imdbRating` column. Its provenance cannot be repaired,
                    // so clear it and let the next OMDb detail fetch repopulate
                    // a genuine IMDb rating.
                    canonicalLegacy.imdbRating = nil
                }
                if let existing = try MediaItem.fetchOne(db, key: canonicalID) {
                    try mergedMediaItem(canonical: existing, legacy: canonicalLegacy).save(db)
                } else {
                    try canonicalLegacy.save(db)
                }
                try updateMediaReferences(from: legacy.id, to: canonicalID)
                _ = try MediaItem.deleteOne(db, key: legacy.id)
            }

            // Canonicalize scoped legacy references even if their media-cache
            // row was previously evicted. Bare ids without a media row remain
            // readable through alias compatibility because their media type is
            // unknowable; the next metadata/sync write upgrades them.
            for table in ["episodes", "watch_history", "user_library", "taste_events", "download_tasks"] {
                guard try db.tableExists(table) else { continue }
                let rows = try Row.fetchAll(db, sql: "SELECT DISTINCT mediaId FROM \"\(table)\"")
                for row in rows {
                    let oldID: String = row["mediaId"]
                    if let mapped = migratedMediaIDs[oldID] {
                        try updateMediaReferences(from: oldID, to: mapped)
                        continue
                    }

                    let explicitType: MediaType?
                    if table == "episodes" {
                        explicitType = .series
                    } else if table == "download_tasks" {
                        explicitType = try String.fetchOne(
                            db,
                            sql: "SELECT mediaType FROM download_tasks WHERE mediaId = ? LIMIT 1",
                            arguments: [oldID]
                        ).flatMap(MediaType.init(rawValue:))
                    } else {
                        explicitType = Self.mediaTypeHint(from: oldID)
                    }

                    guard let explicitType,
                          let canonicalID = IMDbIdentifierPolicy.canonicalMediaID(
                            from: oldID,
                            type: explicitType
                          ), canonicalID != oldID else { continue }
                    try updateMediaReferences(from: oldID, to: canonicalID)
                }
            }

            func updateEpisodeReferences(from oldID: String, to newID: String) throws {
                guard oldID != newID else { return }
                for table in ["watch_history", "taste_events", "download_tasks"] {
                    guard try db.tableExists(table) else { continue }
                    try db.execute(
                        sql: "UPDATE \"\(table)\" SET episodeId = ? WHERE episodeId = ?",
                        arguments: [newID, oldID]
                    )
                }
            }

            if try db.tableExists("episodes") {
                let episodeRows = try Row.fetchAll(db, sql: "SELECT id FROM episodes")
                for row in episodeRows {
                    let oldID: String = row["id"]
                    guard let canonicalID = IMDbIdentifierPolicy.canonicalEpisodeID(from: oldID),
                          canonicalID != oldID else { continue }
                    try updateEpisodeReferences(from: oldID, to: canonicalID)
                    if try Episode.fetchOne(db, key: canonicalID) == nil {
                        try db.execute(
                            sql: "UPDATE episodes SET id = ? WHERE id = ?",
                            arguments: [canonicalID, oldID]
                        )
                    } else {
                        _ = try Episode.deleteOne(db, key: oldID)
                    }
                }
            }

            for table in ["watch_history", "taste_events", "download_tasks"] {
                guard try db.tableExists(table) else { continue }
                let rows = try Row.fetchAll(
                    db,
                    sql: "SELECT DISTINCT episodeId FROM \"\(table)\" WHERE episodeId IS NOT NULL"
                )
                for row in rows {
                    let oldID: String = row["episodeId"]
                    guard let canonicalID = IMDbIdentifierPolicy.canonicalEpisodeID(from: oldID),
                          canonicalID != oldID else { continue }
                    try updateEpisodeReferences(from: oldID, to: canonicalID)
                }
            }
        }

        migrator.registerMigration("v19_clear_ambiguous_legacy_ratings") { db in
            // Before the OMDb-first cutover, TMDb vote_average values were stored in the
            // column now reserved for IMDb ratings. Rows with TMDb identity cannot prove
            // which provider supplied the value, so discard only that ambiguous aggregate
            // rating. Artwork, aliases, user ratings, and watch state remain intact; the
            // library hydration pass repopulates a genuine OMDb IMDb rating independently
            // of whether artwork is already present.
            try db.execute(
                sql: """
                UPDATE media_cache
                SET imdbRating = NULL
                WHERE imdbRating IS NOT NULL
                  AND (tmdbId IS NOT NULL OR lower(id) LIKE '%-tmdb-%')
                """
            )
        }

        migrator.registerMigration("v20_quarantine_unavailable_local_coreml") { db in
            // The public Core ML catalog is intentionally unavailable until the
            // runtime and model profiles are release-verified. Preserve every
            // descriptor and the user's explicit provider/model selection so a
            // future compatible release can recover them without silently
            // redirecting private local requests to a cloud provider.
            try db.execute(
                sql: "UPDATE app_settings SET value = '0' WHERE key = ?",
                arguments: [SettingsKeys.localModelEnabled]
            )

            // App bootstrap does not run the download reconciler while the
            // release surface is quarantined. Pause interrupted rows directly
            // without clearing their resumable path, progress, or integrity
            // metadata and without touching downloaded/custom models.
            try db.execute(
                sql: """
                    UPDATE local_models
                    SET status = ?, updatedAt = ?
                    WHERE status = ?
                    """,
                arguments: [
                    LocalModelStatus.paused.rawValue,
                    Date(),
                    LocalModelStatus.downloading.rawValue,
                ]
            )
        }

        migrator.registerMigration("v21_identity_fold_index_and_log") { db in
            // Index the tmdbId column that fold candidate scans (and the existing
            // alias resolution) filter on; it is unindexed prior to this.
            try db.execute(
                sql: "CREATE INDEX IF NOT EXISTS idx_media_cache_tmdb_id ON media_cache(tmdbId)"
            )

            // Forensic-only audit trail for identity folds. Never read by product
            // code; a recovery path can reconstruct pre-fold identities from it.
            // The backlog fold + dedup themselves run as a resumable background
            // maintenance task (runIdentityFoldMaintenance) OUTSIDE this
            // migration, one stub per transaction, to avoid a launch-watchdog
            // risk from a single mega-transaction over the whole stub backlog.
            try db.create(table: "identity_fold_log", ifNotExists: true) { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("from_id", .text).notNull()
                t.column("to_id", .text).notNull()
                t.column("folded_at", .datetime).notNull()
                t.column("watch_history_count", .integer).notNull().defaults(to: 0)
                t.column("library_count", .integer).notNull().defaults(to: 0)
                t.column("taste_count", .integer).notNull().defaults(to: 0)
                t.column("download_count", .integer).notNull().defaults(to: 0)
                t.column("episode_count", .integer).notNull().defaults(to: 0)
            }
        }

        migrator.registerMigration("v22_watch_history_chronology") { db in
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS idx_watch_history_chronology ON watch_history(watchedAt DESC, id DESC)
                """)
        }

        migrator.registerMigration("v23_continue_watching_removals") { db in
            try ContinueWatchingVisibility.migrate(db)
        }
        migrator.registerMigration("v24_discover_episode_continuations") { db in
            try DiscoverEpisodeContinuation.migrate(db)
        }
        migrator.registerMigration("v25_watch_history_downloaded_copy") { db in
            try db.alter(table: "watch_history") { table in
                table.add(column: "downloadedCopyFingerprint", .text)
            }
        }
        migrator.registerMigration("v26_catalog_original_title") { db in
            try db.alter(table: "media_cache") { table in
                table.add(column: "catalogOriginalTitle", .text)
            }
        }
        migrator.registerMigration("v27_watch_history_episode_interval") { db in
            try db.alter(table: "watch_history") { table in
                table.add(column: "episodeStartTime", .double)
                table.add(column: "episodeEndTime", .double)
            }
        }
        migrator.registerMigration("v28_saved_download_subtitles") { db in
            try db.create(table: "saved_download_subtitles") { table in
                table.primaryKey("downloadID", .text)
                    .references("download_tasks", onDelete: .cascade)
                table.column("fingerprint", .text).notNull()
                table.column("episodeID", .text)
                table.column("subtitleID", .text).notNull()
                table.column("fileName", .text).notNull()
                table.column("language", .text).notNull()
                table.column("format", .text).notNull()
                table.column("body", .blob).notNull()
            }
        }
        migrator.registerMigration("v29_saved_subtitle_timing") { db in
            try db.alter(table: "saved_download_subtitles") { table in
                table.add(column: "timing", .text).notNull().defaults(to: LocalSubtitleFileTiming.fullVideo.rawValue)
            }
        }
        migrator.registerMigration("v30_saved_subtitles_per_episode") { db in
            try db.execute(sql: """
                CREATE TABLE saved_download_subtitles_by_episode (
                    downloadID TEXT NOT NULL REFERENCES download_tasks(id) ON DELETE CASCADE,
                    episodeID TEXT NOT NULL,
                    fingerprint TEXT NOT NULL,
                    subtitleID TEXT NOT NULL,
                    fileName TEXT NOT NULL,
                    language TEXT NOT NULL,
                    format TEXT NOT NULL,
                    body BLOB NOT NULL,
                    timing TEXT NOT NULL DEFAULT 'fullVideo',
                    PRIMARY KEY (downloadID, episodeID)
                )
                """)
            try db.execute(sql: """
                INSERT INTO saved_download_subtitles_by_episode
                    (downloadID, episodeID, fingerprint, subtitleID, fileName, language, format, body, timing)
                SELECT downloadID, COALESCE(episodeID, ''), fingerprint, subtitleID, fileName, language, format, body, timing
                FROM saved_download_subtitles
                """)
            try db.drop(table: "saved_download_subtitles")
            try db.rename(table: "saved_download_subtitles_by_episode", to: "saved_download_subtitles")
        }
        migrator.registerMigration("v31_episode_mark_context") { db in
            try db.alter(table: "watch_history") { table in
                table.add(column: "isSiblingEpisodeMark", .boolean)
            }
        }

        migrator.registerMigration("v32_media_sources") { db in
            try db.create(table: "media_sources") { table in
                table.primaryKey("id", .text)
                table.column("kind", .text).notNull()
                table.column("name", .text).notNull()
                table.column("address", .text)
                table.column("bookmark", .blob)
                table.column("requiresAccount", .boolean).notNull()
            }
        }
        migrator.registerMigration("v33_source_places") { db in try SourcePlace.migrate(db) }

        let writer = try dbPool
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            migrator.asyncMigrate(writer) { result in
                switch result {
                case .success:
                    continuation.resume()
                case .failure(let error):
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func writeInTransaction<T: Sendable>(
        _ updates: @escaping @Sendable (Database) throws -> T
    ) async throws -> T {
        return try await dbPool.writeWithoutTransaction { db in
            var result: Result<T, Error>?
            try db.inTransaction {
                result = .success(try updates(db))
                return .commit
            }
            guard let result else {
                throw DatabaseError(message: "Database transaction completed without producing a result.")
            }
            return try result.get()
        }
    }

    func readSnapshot<T: Sendable>(_ read: @escaping @Sendable (Database) throws -> T) async throws -> T {
        try await dbPool.read(read)
    }

    static func ensureSystemLibraryFoldersForImport(in db: Database) throws {
        try Self.ensureSystemLibraryFolders(in: db)
    }

    // MARK: - Media Cache

    func saveMediaItem(_ item: MediaItem) async throws {
        let normalized: MediaItem = {
            guard let canonicalID = IMDbIdentifierPolicy.canonicalMediaID(from: item.id, type: item.type) else {
                return item
            }
            return item.withID(canonicalID)
        }()
        try await dbPool.write { db in
            try normalized.save(db)
            if item.id != normalized.id {
                try Self.rekeyMediaReferences(in: db, from: item.id, to: normalized.id)
                _ = try MediaItem.deleteOne(db, key: item.id)
            }
        }
    }

    /// Explicit, opt-in convergence: folds tmdb-shaped stub rows carrying
    /// `tmdbID` into the canonical IMDb-shaped row `canonicalID`. NEVER wired
    /// into `saveMediaItem`. Every guard is re-read inside the write
    /// transaction, so a concurrent racer that already folded finds no stub and
    /// this returns 0 without disturbing any other write. Returns the number of
    /// stubs folded.
    @discardableResult
    func foldTMDbStub(intoCanonicalID canonicalID: String, tmdbID: Int, type: MediaType) async throws -> Int {
        try await dbPool.write { db in
            try Self.foldTMDbStub(in: db, intoCanonicalID: canonicalID, tmdbID: tmdbID, type: type)
        }
    }

    struct IdentityFoldMaintenanceResult: Sendable, Equatable {
        var stubsFolded = 0
        var libraryDuplicatesRemoved = 0
        var watchHistoryDuplicatesRemoved = 0
    }

    /// Resumable background maintenance that folds the historical tmdb-stub
    /// backlog one stub per transaction, then collapses the duplicate child
    /// rows the leak produced. Runs off the launch-critical path (invoked
    /// fire-and-forget from `AppState.bootstrap`). Each fold commits
    /// independently, so a mid-run termination leaves completed folds durable
    /// and a rerun resumes on the shrunken stub set. Idempotent by
    /// construction: reruns find fewer stubs and the dedup passes are
    /// naturally re-runnable.
    @discardableResult
    func runIdentityFoldMaintenance(
        maxStubs: Int = 10_000,
        timeBudget: Duration = .seconds(5)
    ) async throws -> IdentityFoldMaintenanceResult {
        var result = IdentityFoldMaintenanceResult()
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeBudget)

        // Select only stubs that HAVE a canonical partner sharing tmdbId — a
        // remote party can seed unlimited orphan tmdb-only rows, and rescanning
        // them every launch would make maintenance a standing cost lever. The
        // per-stub fold re-checks every guard inside its own write transaction;
        // this is purely a work-set pre-filter.
        let stubIDs = try await dbPool.read { db in
            try String.fetchAll(
                db,
                sql: """
                SELECT s.id FROM media_cache s
                WHERE (s.id LIKE 'tmdb-%' OR s.id LIKE 'movie-tmdb-%' OR s.id LIKE 'series-tmdb-%')
                  AND s.tmdbId IS NOT NULL
                  AND EXISTS (
                    SELECT 1 FROM media_cache c
                    WHERE c.tmdbId = s.tmdbId
                      AND c.id <> s.id
                      AND (c.id LIKE 'movie-omdb-%' OR c.id LIKE 'series-omdb-%')
                  )
                ORDER BY s.id
                LIMIT ?
                """,
                arguments: [max(0, maxStubs)]
            )
        }

        for stubID in stubIDs {
            // Deadline keeps a hostile or enormous backlog from monopolizing
            // SQLite write bandwidth: completed folds are durable and the next
            // launch resumes on the shrunken set.
            if clock.now >= deadline { break }
            if Task.isCancelled { break }
            let folded = try await dbPool.write { db in
                try Self.foldStubIntoCanonicalIfUnambiguous(in: db, stubID: stubID)
            }
            result.stubsFolded += folded
        }

        // Run the dedup pass when a fold just rekeyed rows onto a shared media
        // id, OR when a cheap existence probe finds historical duplicates the
        // leak left behind (they must converge even if nothing folded this
        // session). A steady-state library with no duplicates pays only the
        // short-circuiting probe, never the heavier correlated-EXISTS deletes.
        if clock.now < deadline, !Task.isCancelled {
            let foldedThisRun = result.stubsFolded > 0
            let needsDedup = try await dbPool.read { db in
                foldedThisRun ? true : try Self.convergedDuplicatesExist(in: db)
            }
            if needsDedup, !Task.isCancelled {
                let dedup = try await dbPool.write { db in
                    try Self.deduplicateConvergedRows(in: db)
                }
                result.libraryDuplicatesRemoved = dedup.library
                result.watchHistoryDuplicatesRemoved = dedup.watchHistory
            }
        }

        return result
    }

    func fetchMediaItem(id: String) async throws -> MediaItem? {
        try await dbPool.read { db in try MediaItem.fetchOne(db, key: id) }
    }

    func fetchMediaItemResolvingAliases(id: String) async throws -> MediaItem? {
        try await fetchMediaItemsResolvingAliases(ids: [id])[id]
    }

    func fetchMediaItems(ids: [String]) async throws -> [MediaItem] {
        let uniqueIDs = Array(Set(ids))
        guard !uniqueIDs.isEmpty else { return [] }
        return try await dbPool.read { db in
            try MediaItem
                .filter(uniqueIDs.contains(MediaItem.Columns.id))
                .fetchAll(db)
        }
    }

    func fetchMediaItems(tmdbId: Int) async throws -> [MediaItem] {
        try await dbPool.read { db in
            try MediaItem
                .filter(MediaItem.Columns.tmdbId == tmdbId)
                .fetchAll(db)
        }
    }

    func fetchBrowserTasteRatings() async throws -> [String: TasteEvent] {
        try await dbPool.read { db in
            let events = try TasteEvent
                .filter(TasteEvent.Columns.userId == "default")
                .filter(TasteEvent.Columns.eventType == TasteEvent.EventType.rated.rawValue)
                .order(TasteEvent.Columns.createdAt.desc)
                .limit(500)
                .fetchAll(db)
            let ratedIDs = Set(events.compactMap(\.mediaId))
            guard !ratedIDs.isEmpty else { return [:] }

            // Look up the saved identities rather than sampling recently
            // cached titles. An old rating must still bridge both providers.
            var aliases: [String: TasteRatingLookupPolicy.Alias] = [:]
            func collect<Key: DatabaseValueConvertible>(_ keys: [Key], by column: MediaItem.Columns) throws {
                // Keep exact-key and numeric lookups on their existing indexes,
                // without exceeding SQLite's binding limit on a large library.
                let batchSize = 256
                for offset in stride(from: 0, to: keys.count, by: batchSize) {
                    try Task.checkCancellation()
                    let batch = Array(keys[offset..<min(offset + batchSize, keys.count)])
                    for alias in try TasteRatingLookupPolicy.Alias.filter(batch.contains(column)).fetchAll(db) {
                        aliases[alias.id] = alias
                    }
                }
            }
            let ids = ratedIDs.reduce(into: Set<String>()) {
                $0.formUnion(Self.mediaIDLookupCandidates(for: $1))
            }
            let tmdbIDs = Set(ratedIDs.compactMap { MetadataProviderIdentifierPolicy.tmdbID(from: $0) })
            try collect(Array(ids), by: .id)
            try collect(Array(tmdbIDs), by: .tmdbId)
            return TasteRatingLookupPolicy.lookup(from: events, aliases: Array(aliases.values))
        }
    }

    func fetchMediaItemsResolvingAliases(ids: [String]) async throws -> [String: MediaItem] {
        guard !ids.isEmpty else { return [:] }
        return try await dbPool.read { db in
            try Self.resolveMediaItems(ids: ids, in: db)
        }
    }

    private static func resolveMediaItems(ids: [String], in db: Database) throws -> [String: MediaItem] {
        try resolveCachedMediaAliases(ids: ids, as: MediaItem.self, in: db)
    }

    func fetchDiscoverRecommendationExclusions() async throws -> DiscoverRecommendationExclusions {
        try await dbPool.read { db in
            var snapshot = DiscoverRecommendationExclusions()
            let ratings = try Row.fetchCursor(db, sql: """
                SELECT mediaId, metadata FROM taste_events WHERE userId = ? AND eventType = ?
                ORDER BY createdAt DESC LIMIT 500
                """, arguments: ["default", TasteEvent.EventType.rated.rawValue])
            let decoder = JSONDecoder()
            while let row = try ratings.next() {
                if let id: String = row[TasteEvent.Columns.mediaId] { snapshot.rated.mediaIDs.insert(id) }
                if let data: Data = row[TasteEvent.Columns.metadata],
                   let tags = try? decoder.decode([String: String].self, from: data), let title = tags["title"] {
                    snapshot.rated.titles.insert(title.lowercased())
                }
            }
            let history = try Row.fetchCursor(db, sql: """
                SELECT mediaId, title FROM watch_history ORDER BY watchedAt DESC LIMIT 500
                """)
            while let row = try history.next() {
                let id: String = row[WatchHistory.Columns.mediaId]
                let title: String = row[WatchHistory.Columns.title]
                snapshot.watched.mediaIDs.insert(id)
                snapshot.watched.titles.insert(title.lowercased())
            }
            snapshot.library.mediaIDs = Set(try String.fetchAll(db, sql: """
                SELECT DISTINCT mediaId FROM user_library WHERE listType IN (?, ?, ?)
                """, arguments: [UserLibraryEntry.ListType.watchlist.rawValue,
                                 UserLibraryEntry.ListType.favorites.rawValue, UserLibraryEntry.ListType.history.rawValue]))
            let ids = snapshot.rated.mediaIDs.union(snapshot.watched.mediaIDs).union(snapshot.library.mediaIDs)
            let cached = try Self.resolveCachedMediaAliases(ids: Array(ids), as: DiscoverRecommendationTitle.self,
                                                            in: db, batchSize: 128)
            snapshot.rated.includeCachedMetadata(cached)
            snapshot.watched.includeCachedMetadata(cached)
            snapshot.library.includeCachedMetadata(cached)
            return snapshot
        }
    }

    private static func resolveCachedMediaAliases<Record: CachedMediaAliasRow>(
        ids: [String], as record: Record.Type, in db: Database, batchSize: Int = .max
    ) throws -> [String: Record] {
        let uniqueIDs = Array(Set(ids))
        guard !uniqueIDs.isEmpty else { return [:] }

        func readByBatch<Key>(_ keys: [Key], fetch: ([Key]) throws -> [Record]) throws -> [Record] {
            let size = min(batchSize, max(1, keys.count))
            return try stride(from: 0, to: keys.count, by: size).flatMap { offset in
                try Task.checkCancellation()
                let batch = Array(keys[offset..<min(offset + size, keys.count)])
                return try fetch(batch)
            }
        }

        let directItems = try readByBatch(uniqueIDs) { batch in
            try record.filter(batch.contains(MediaItem.Columns.id)).fetchAll(db)
        }

        var resolved: [String: Record] = [:]
        for item in directItems {
            resolved[item.id] = item
        }

        var unresolvedIDs = uniqueIDs.filter { resolved[$0] == nil }
        guard !unresolvedIDs.isEmpty else { return resolved }

        let tmdbAliasMap = unresolvedIDs.reduce(into: [Int: [String]]()) { partial, id in
            guard let tmdbID = Self.extractTMDBID(from: id) else { return }
            partial[tmdbID, default: []].append(id)
        }

        if !tmdbAliasMap.isEmpty {
            let aliasTMDBIDs = Array(tmdbAliasMap.keys)
            let aliasItems = try readByBatch(aliasTMDBIDs) { batch in
                try record.filter(batch.contains(MediaItem.Columns.tmdbId)).fetchAll(db)
            }

            // Resolve only after seeing every matching type. A direct cache
            // key above still wins; only ambiguous alias expansion is refused.
            let byNumber = Dictionary(grouping: aliasItems, by: \.tmdbId)
            for (number, aliases) in tmdbAliasMap {
                guard let matches = byNumber[number], let first = matches.first else { continue }
                let unambiguous = matches.allSatisfy { $0.type == first.type }
                for alias in aliases {
                    if let type = Self.extractMediaType(fromAlias: alias) {
                        resolved[alias] = matches.first { $0.type == type }
                    } else if unambiguous {
                        resolved[alias] = first
                    }
                }
            }
        }

        unresolvedIDs = uniqueIDs.filter { resolved[$0] == nil }
        let imdbAliasMap = unresolvedIDs.reduce(into: [String: [String]]()) { partial, id in
            guard let imdbID = IMDbIdentifierPolicy.appScopedID(in: id) else { return }
            partial[imdbID, default: []].append(id)
        }

        if !imdbAliasMap.isEmpty {
            let imdbIDs = Array(imdbAliasMap.keys)
            // Keep every spelling of a given IMDb ID in the same batch.
            let aliasItems = try readByBatch(imdbIDs) { batch in
                let candidates = batch.reduce(into: Set<String>()) { partial, imdbID in
                    partial.formUnion(Self.mediaIDLookupCandidates(for: imdbID))
                }
                return try record.filter(Array(candidates).contains(MediaItem.Columns.id)).fetchAll(db)
            }

            for item in aliasItems {
                guard let imdbID = IMDbIdentifierPolicy.appScopedID(in: item.id),
                      let aliases = imdbAliasMap[imdbID] else { continue }
                for alias in aliases where resolved[alias] == nil {
                    if let expectedType = Self.extractMediaType(fromAlias: alias),
                       expectedType != item.type {
                        continue
                    }
                    resolved[alias] = item
                }
            }
        }

        return resolved
    }

    private static func extractTMDBID(from id: String) -> Int? {
        MetadataProviderIdentifierPolicy.tmdbID(from: id)
    }

    private static func extractMediaType(fromAlias alias: String) -> MediaType? {
        mediaTypeHint(from: alias)
    }

    // MARK: - Watch History

    /// Persist the coordinate that came from the played or explicitly marked
    /// catalog episode. An opaque ID must not overwrite a different title or
    /// season/episode already recorded for that ID.
    private static func retainWatchEpisodeCoordinate(in db: Database, episode: Episode?, episodeID: String?,
                                                      mediaID: String, mediaIDs: Set<String>) throws -> Episode? {
        guard let episodeID, var episode, Self.canonicalEpisodeID(episode.id) == episodeID,
              mediaIDs.contains(episode.mediaId),
              let coordinate = EpisodePlaybackCoordinate(season: episode.seasonNumber, episode: episode.episodeNumber),
              EpisodePlaybackCoordinate(episodeID: episodeID).map({ $0 == coordinate }) ?? true else { return nil }
        if let existing = try Episode.fetchOne(db, key: episodeID) {
            guard mediaIDs.contains(existing.mediaId),
                  existing.seasonNumber == coordinate.season, existing.episodeNumber == coordinate.episode else { return nil }
        } else {
            episode.id = episodeID
            episode.mediaId = mediaID
            try episode.insert(db)
        }
        episode.id = episodeID
        episode.mediaId = mediaID
        return episode
    }

    @discardableResult
    func saveWatchHistory(_ history: WatchHistory, catalogEpisode: Episode? = nil,
                          nextEpisode: PlayerSessionRequest.NextEpisodeCandidate? = nil,
                          trackingAuthority: PlaybackTrackingAuthority? = nil) async throws -> WatchHistory {
        try await dbPool.write { db in
            if let trackingAuthority, try Self.playbackTrackingAuthority(in: db) != trackingAuthority {
                throw PlaybackTrackingAuthority.Revoked()
            }
            var sanitized = history.normalizedForPersistence
            sanitized.mediaId = try Self.canonicalMediaID(in: db, for: sanitized.mediaId)
            sanitized.episodeId = Self.canonicalEpisodeID(sanitized.episodeId)
            let existingWithSameID = try WatchHistory.fetchOne(db, key: sanitized.id)

            sanitized.streamURL = nil

            let mediaIDCandidates = try Self.mediaIDLookupCandidates(in: db, for: sanitized.mediaId)
            let verifiedCurrent = try Self.retainWatchEpisodeCoordinate(in: db, episode: catalogEpisode,
                episodeID: sanitized.episodeId, mediaID: sanitized.mediaId, mediaIDs: mediaIDCandidates)
            var episodeIDs: Set<String>?
            if let id = sanitized.episodeId {
                // Imports don't carry a catalog row. Resolve them against an
                // unambiguous token or cached coordinate, just like reads.
                if catalogEpisode == nil || verifiedCurrent != nil {
                    episodeIDs = try Self.episodePlaybackAliases(in: db, mediaIDs: mediaIDCandidates,
                        requested: [id], catalogEpisodes: verifiedCurrent.map { [$0] } ?? [])[id] ?? [id]
                } else {
                    episodeIDs = [id]
                }
            }
            let resumeCheckpointID = Self.resumeCheckpointID(mediaId: sanitized.mediaId, episodeId: sanitized.episodeId)
            let legacyProgressID = Self.legacyProgressID(mediaId: sanitized.mediaId, episodeId: sanitized.episodeId)
            let legacyWatchedID = Self.legacyWatchedID(mediaId: sanitized.mediaId, episodeId: sanitized.episodeId)
            guard sanitized.watchedAt.timeIntervalSince1970.isFinite,
                  let watchedAt = Date.fromDatabaseValue(sanitized.watchedAt.databaseValue) else {
                throw DatabaseError(message: "Invalid watch history timestamp.")
            }
            let authority = try Self.watchCheckpointStamps(in: db, mediaIDs: mediaIDCandidates,
                episodeIDs: episodeIDs, unfinishedOnly: sanitized.isCompleted)

            if sanitized.isCompleted {
                try Self.deleteInProgressWatchCheckpoints(in: db, stamps: authority, through: watchedAt)

                if sanitized.id == resumeCheckpointID
                    || sanitized.id == legacyProgressID
                    || sanitized.id == legacyWatchedID
                    || existingWithSameID?.isCompleted == false
                {
                    // An archived watch may share an old stable checkpoint
                    // ID. Store the event separately from a newer rewatch.
                    sanitized.id = Self.completionEntryID(
                        mediaId: sanitized.mediaId,
                        episodeId: sanitized.episodeId,
                        watchedAt: sanitized.watchedAt
                    )
                }
            } else if sanitized.id == legacyProgressID
                        || sanitized.id == legacyWatchedID
                        || existingWithSameID?.isCompleted == true
            {
                sanitized.id = resumeCheckpointID
            }

            if !sanitized.isCompleted {
                let newer = authority.filter { stamp in
                    guard let date = stamp.watchedAt else { return stamp.id == sanitized.id }
                    return date > watchedAt || (date == watchedAt && stamp.isCompleted)
                }.max { lhs, rhs in
                    let a = lhs.watchedAt ?? .distantFuture, b = rhs.watchedAt ?? .distantFuture
                    if a != b { return a < b }
                    if lhs.isCompleted != rhs.isCompleted { return !lhs.isCompleted }
                    return lhs.id < rhs.id
                }
                if let newer { return try WatchHistory.find(db, key: newer.id) }
                // A quick return can save a new cursor before the player
                // captures usable artwork. Keep the image reference only
                // on the same canonical checkpoint for the same local copy.
                if sanitized.id == resumeCheckpointID, sanitized.lastFrameImagePath == nil,
                   sanitized.debridService == "local",
                   let fingerprint = sanitized.downloadedCopyFingerprint, !fingerprint.isEmpty {
                    let previous = try existingWithSameID?.id == sanitized.id
                        ? existingWithSameID : WatchHistory.fetchOne(db, key: sanitized.id)
                    if let previous, !previous.isCompleted, previous.debridService == "local",
                       previous.mediaId == sanitized.mediaId, previous.episodeId == sanitized.episodeId,
                       previous.downloadedCopyFingerprint == fingerprint {
                        sanitized.lastFrameImagePath = previous.lastFrameImagePath
                    }
                }
                try Self.deleteInProgressWatchCheckpoints(in: db, stamps: authority, through: watchedAt,
                                                          excludingID: sanitized.id)
            }

            try sanitized.save(db)
            if sanitized.isCompleted, var nextEpisode, catalogEpisode == nil || verifiedCurrent != nil {
                nextEpisode.episodeId = Self.canonicalEpisodeID(nextEpisode.episodeId) ?? nextEpisode.episodeId
                if let continuation = DiscoverEpisodeContinuation(history: sanitized, catalogEpisode: verifiedCurrent, next: nextEpisode) {
                    try continuation.save(db)
                }
            }
            // Completion changes the event ID and SQLite can round its date.
            // Return the stored row so a later catalog result can compare the
            // exact event without saving playback progress a second time.
            if sanitized.isCompleted { return try WatchHistory.find(db, key: sanitized.id) }
            return sanitized
        }
    }

    func fetchWatchHistory(limit: Int = 50, offset: Int = 0) async throws -> [WatchHistory] {
        try await dbPool.read { db in
            let effectiveLimit = max(limit, 0)
            let effectiveOffset = max(offset, 0)
            return try WatchHistory
                .order(WatchHistory.Columns.watchedAt.desc)
                .limit(effectiveLimit, offset: effectiveOffset)
                .fetchAll(db)
        }
    }

    /// Numeric candidates only; title, visibility and exact episode identity
    /// still belong to the Discover shelf.
    func fetchUnfinishedWatchHistoryBatch(
        after cursor: LibraryHistoryCursor?
    ) async throws -> (records: [WatchHistory], next: LibraryHistoryCursor?, removedIDs: Set<String>) {
        try await dbPool.read { db in
            let pageSize = 20
            let scanned = try LibraryHistoryBatch.readRecords(
                in: db, after: cursor, continueWatchingOnly: true, pageSize: pageSize
            )
            let entries = scanned.prefix(pageSize)
            let records = entries.map(\.record)
            let removedIDs = try ContinueWatchingVisibility.removedIDs(for: records, in: db)
            return (records, scanned.count > entries.count ? entries.last?.cursor : nil, removedIDs)
        }
    }

    struct DiscoverShelfReadVersion: Equatable, Sendable {
        let writerChanges: Int
        let externalChanges: Int
        let schema: Int
    }

    /// Compare only stamps from this writer. SQLite's data_version is
    /// connection-local and misses writes done by that same connection.
    /// The paired total and schema changes cover local edits and DDL too.
    func discoverShelfReadVersion() async throws -> DiscoverShelfReadVersion {
        try await dbPool.writeWithoutTransaction { db in
            guard let external = try Int.fetchOne(db, sql: "PRAGMA data_version"),
                  let schema = try Int.fetchOne(db, sql: "PRAGMA schema_version") else {
                throw DatabaseError(message: "Discover shelf version unavailable")
            }
            return .init(writerChanges: db.totalChangesCount, externalChanges: external, schema: schema)
        }
    }

    func removeFromContinueWatching(_ snapshot: WatchHistory) async throws -> ContinueWatchingRemoval? {
        try await dbPool.write { db in
            try ContinueWatchingVisibility.remove(snapshot, in: db)
        }
    }

    func attachLateDiscoverEpisodeContinuation(
        to snapshot: WatchHistory,
        nextEpisode: PlayerSessionRequest.NextEpisodeCandidate,
        trackingAuthority: PlaybackTrackingAuthority? = nil
    ) async throws -> Bool {
        try await dbPool.write { db in
            if let trackingAuthority, try Self.playbackTrackingAuthority(in: db) != trackingAuthority { return false }
            guard try Self.allowsDiscoverEpisodeContinuations(in: db),
                  let current = try WatchHistory.fetchOne(db, key: snapshot.id), current == snapshot, current.isCompleted,
                  let episodeID = current.episodeId,
                  try DiscoverEpisodeContinuation.fetchOne(db, key: current.id) == nil else { return false }
            let mediaIDs = try Self.mediaIDLookupCandidates(in: db, for: current.mediaId)
            let episode = try Episode.fetchOne(db, key: episodeID)
            guard episode.map({ mediaIDs.contains($0.mediaId) }) ?? true else { return false }
            var candidate = nextEpisode
            candidate.episodeId = Self.canonicalEpisodeID(candidate.episodeId) ?? candidate.episodeId
            guard let hint = DiscoverEpisodeContinuation(history: current, catalogEpisode: episode, next: candidate),
                  let target = hint.target(after: current),
                  try Self.currentDiscoverEpisodeTarget(in: db, history: current, target: target, mediaIDs: mediaIDs) != nil else {
                return false
            }
            try hint.insert(db)
            return true
        }
    }

    private static func allowsDiscoverEpisodeContinuations(in db: Database) throws -> Bool {
        let guest = try String.fetchOne(db, sql: "SELECT value FROM app_settings WHERE key = ?",
                                        arguments: [SettingsKeys.guestModeEnabled])
        return guest != "1" && guest?.lowercased() != "true"
    }

    private static func seriesEpisodeHistory(mediaIDs: Set<String>) -> QueryInterfaceRequest<WatchHistory> {
        WatchHistory.filter(mediaIDs.contains(WatchHistory.Columns.mediaId))
            .filter(WatchHistory.Columns.episodeId != nil && WatchHistory.Columns.episodeId != "")
            .order(WatchHistory.Columns.watchedAt.desc, WatchHistory.Columns.id.desc)
    }

    private static func currentDiscoverEpisodeTarget(
        in db: Database, history: WatchHistory, target: Episode, mediaIDs: Set<String>,
        additionalCatalogEpisode: Episode? = nil
    ) throws -> Episode? {
        var hydrated = target
        if let cached = try Episode.fetchOne(db, key: target.id) {
            guard mediaIDs.contains(cached.mediaId), cached.seasonNumber == target.seasonNumber,
                  cached.episodeNumber == target.episodeNumber else { return nil }
            hydrated.title = PlayerMetadataTextPolicy.text(cached.title, limit: 240) ?? target.title
            hydrated.stillPath = cached.stillPath
        }
        let titleHistory = seriesEpisodeHistory(mediaIDs: mediaIDs)
        // A sibling mark counts as watched when checking the target below,
        // but cannot become the series' latest playback or displace it.
        let recent = try titleHistory.filter(sql: WatchHistory.seriesActivitySQL).limit(2).fetchAll(db)
        guard let latest = recent.first else { return nil }
        // Reject a superseded hint before resolving aliases across a long
        // series. Only a brief opening of the exact successor can keep it.
        if latest.id != history.id {
            guard recent.dropFirst().first?.id == history.id,
                  !latest.isCompleted, latest.hasFiniteNumericValues,
                  latest.viewedSeconds < WatchProgressResumePolicy.minimumEpisodeResumeSeconds,
                  latest.progressPercent < PlayerWatchProgressPolicy.completionThreshold else { return nil }
        }
        let catalogEpisodes = additionalCatalogEpisode.map { [target, $0] } ?? [target]
        let aliases = try Self.episodePlaybackAliases(in: db, mediaIDs: mediaIDs,
            requested: [target.id], catalogEpisodes: catalogEpisodes)[target.id] ?? [target.id]
        var priorTargetHistory = titleHistory.filter(aliases.contains(WatchHistory.Columns.episodeId))
        if latest.id != history.id {
            // Opening this exact successor and leaving before its first
            // resumable checkpoint must not send Home back to an older episode.
            // Any intervening episode or previous watch of this one still wins.
            guard let latestEpisode = latest.episodeId, aliases.contains(latestEpisode) else { return nil }
            priorTargetHistory = priorTargetHistory.filter(WatchHistory.Columns.id != latest.id)
        }
        guard try priorTargetHistory.fetchOne(db) == nil else { return nil }
        return hydrated
    }

    func isCurrentDiscoverPlayNext(_ selection: DiscoverPlayNextSelection, selectedEpisode: Episode) async throws -> Bool {
        try await dbPool.read { db in
            guard try Self.allowsDiscoverEpisodeContinuations(in: db),
                  let current = try WatchHistory.fetchOne(db, key: selection.completion.id),
                  current == selection.completion,
                  try ContinueWatchingVisibility.removedIDs(for: [current], in: db).isEmpty,
                  let hint = try DiscoverEpisodeContinuation.fetchOne(db, key: current.id),
                  let target = hint.target(after: current), target.id == selection.episodeID,
                  EpisodePlaybackCoordinate(season: target.seasonNumber, episode: target.episodeNumber) == selection.coordinate,
                  EpisodePlaybackCoordinate(season: selectedEpisode.seasonNumber, episode: selectedEpisode.episodeNumber) == selection.coordinate,
                  EpisodePlaybackCoordinate(episodeID: selectedEpisode.id).map({ $0 == selection.coordinate }) ?? true
            else { return false }
            let mediaIDs = try Self.mediaIDLookupCandidates(in: db, for: current.mediaId)
            guard mediaIDs.contains(selection.mediaID), mediaIDs.contains(selectedEpisode.mediaId) else { return false }

            let selectedID = Self.canonicalEpisodeID(selectedEpisode.id) ?? selectedEpisode.id
            guard selectedID != current.episodeId else { return false }
            // Another provider may supply a different ID for this exact catalog
            // coordinate. Reject it if stored evidence disagrees.
            if selectedID != target.id, let cached = try Episode.fetchOne(db, key: selectedID) {
                guard mediaIDs.contains(cached.mediaId), cached.seasonNumber == selectedEpisode.seasonNumber,
                      cached.episodeNumber == selectedEpisode.episodeNumber else { return false }
            }
            return try Self.currentDiscoverEpisodeTarget(in: db, history: current, target: target,
                mediaIDs: mediaIDs, additionalCatalogEpisode: selectedEpisode) != nil
        }
    }

    /// A series-scoped read for Downloads. The global Discover shelf has a
    /// display limit; that limit must not decide which downloaded show can continue.
    func fetchDownloadedPlayNextTarget(mediaID: String) async throws -> (history: WatchHistory, episode: Episode)? {
        guard let scopedID = Self.scopedDownloadMediaID(mediaID, type: .series) else { return nil }
        return try await dbPool.read { try Self.savedSeriesPlayNextTarget(in: $0, scopedID: scopedID) }
    }

    /// The exact finale's stored catalog proof, not Home's latest-activity
    /// offer. The opener may already have its own saved playback position.
    func retainedDownloadedSeasonBoundary(mediaID: String, episodeID: String, from coordinate: EpisodePlaybackCoordinate)
        async throws -> (proof: PlayerSessionRequest.NextEpisodeCandidate.RetainedSeasonBoundary, opener: Episode)? {
        guard (1..<999).contains(coordinate.season),
              let scopedID = Self.scopedDownloadMediaID(mediaID, type: .series),
              let episodeID = Self.canonicalEpisodeID(episodeID),
              DiscoverEpisodeContinuation.isCatalogID(episodeID) else { return nil }
        return try await dbPool.read { db in
            guard try Self.allowsDiscoverEpisodeContinuations(in: db) else { return nil }
            let mediaIDs = try Self.mediaIDLookupCandidates(in: db, for: scopedID)
                .filter { Self.mediaTypeHint(from: $0).map { $0 == .series } ?? true }
            let encoded = EpisodePlaybackCoordinate(episodeID: episodeID)
            guard encoded.map({ $0 == coordinate }) ?? true else { return nil }
            if let cached = try Episode.fetchOne(db, key: episodeID) {
                guard mediaIDs.contains(cached.mediaId), cached.seasonNumber == coordinate.season,
                      cached.episodeNumber == coordinate.episode else { return nil }
            } else if encoded == nil {
                return nil
            }
            let completions = Self.seriesEpisodeHistory(mediaIDs: mediaIDs)
                .filter(WatchHistory.Columns.episodeId == episodeID && WatchHistory.Columns.isCompleted == true)
                .filter(sql: "id IN (SELECT historyID FROM discover_episode_continuations)")
            guard let history = try completions.fetchOne(db),
                  let hint = try DiscoverEpisodeContinuation.fetchOne(db, key: history.id),
                  var opener = hint.target(after: history),
                  opener.seasonNumber == coordinate.season + 1, opener.episodeNumber == 1 else { return nil }
            // Later cached evidence can disprove an older finale. Never skip
            // an intervening episode even if the season opener is downloaded.
            let laterInSeason = Episode.filter(mediaIDs.contains(Episode.Columns.mediaId))
                .filter(Episode.Columns.seasonNumber == coordinate.season && Episode.Columns.episodeNumber > coordinate.episode)
            guard try laterInSeason.limit(1).fetchOne(db) == nil else { return nil }
            if let cached = try Episode.fetchOne(db, key: opener.id) {
                guard mediaIDs.contains(cached.mediaId), cached.seasonNumber == opener.seasonNumber,
                      cached.episodeNumber == opener.episodeNumber else { return nil }
                opener = cached
            }
            return (.init(predecessorID: episodeID, predecessor: coordinate, catalogOpenerID: opener.id), opener)
        }
    }

    /// Keep just the latest activity per managed file, including completions.
    /// A newer episode in a combined file must not expose an older Resume
    /// merely because the original download row belongs to that older episode.
    func latestDownloadedEpisodeActivity(mediaID: String, fingerprints: Set<String>) async throws -> [String: WatchHistory] {
        guard !fingerprints.isEmpty, let scopedID = Self.scopedDownloadMediaID(mediaID, type: .series) else { return [:] }
        let ordered = fingerprints.sorted()
        return try await dbPool.read { db in
            let mediaIDs = try Self.mediaIDLookupCandidates(in: db, for: scopedID)
                .filter { Self.mediaTypeHint(from: $0).map { $0 == .series } ?? true }
            var result: [String: WatchHistory] = [:]
            for start in stride(from: 0, to: ordered.count, by: 256) {
                try Task.checkCancellation()
                let keys = Array(ordered[start..<min(start + 256, ordered.count)])
                var remaining = keys.count
                let rows = try Self.seriesEpisodeHistory(mediaIDs: mediaIDs)
                    .filter(keys.contains(WatchHistory.Columns.downloadedCopyFingerprint)).fetchCursor(db)
                while let row = try rows.next() {
                    try Task.checkCancellation()
                    if let key = row.downloadedCopyFingerprint, result[key] == nil {
                        result[key] = row
                        remaining -= 1
                        if remaining == 0 { break }
                    }
                }
            }
            return result
        }
    }

    /// Search reads the same completion and exact successor as Downloads,
    /// without requiring a downloaded copy or applying Home's shelf limit.
    /// A saved coordinate alone does not establish an air date.
    func fetchSearchEpisodeContinuation(mediaID: String) async throws -> (history: WatchHistory, savedSuccessor: Episode?)? {
        guard let scopedID = Self.scopedDownloadMediaID(mediaID, type: .series) else { return nil }
        return try await dbPool.read { db in
            if var saved = try Self.savedSeriesPlayNextTarget(in: db, scopedID: scopedID) {
                // The shared validator has already checked the same cached
                // row's catalog ownership and coordinate in this snapshot.
                saved.episode.airDate = try Episode.fetchOne(db, key: saved.episode.id)?.airDate
                return (saved.history, saved.episode)
            }
            let mediaIDs = try Self.mediaIDLookupCandidates(in: db, for: scopedID)
            let history = Self.seriesEpisodeHistory(mediaIDs: mediaIDs).filter(sql: WatchHistory.seriesActivitySQL)
            guard let latest = try history.fetchOne(db), latest.isCompleted else { return nil }
            // A one-second manual mark without an approved successor is
            // not evidence of real playback in that episode.
            let completion = SeriesViewingPosition.hasPlaybackProgress(latest) ? latest
                : try history.filter(sql: "\(WatchHistory.viewedSecondsSQL) > ?",
                    arguments: [SeriesViewingPosition.minimumPlayedSeconds]).fetchOne(db)
            guard let completion, completion.isCompleted, SeriesViewingPosition.hasPlaybackProgress(completion) else { return nil }
            return (completion, nil)
        }
    }

    private static func savedSeriesPlayNextTarget(in db: Database, scopedID: String)
        throws -> (history: WatchHistory, episode: Episode)? {
        guard try allowsDiscoverEpisodeContinuations(in: db) else { return nil }
        let mediaIDs = try mediaIDLookupCandidates(in: db, for: scopedID)
            .filter { mediaTypeHint(from: $0).map { $0 == .series } ?? true }
        let recent = try seriesEpisodeHistory(mediaIDs: mediaIDs)
            .filter(sql: WatchHistory.seriesActivitySQL).limit(2).fetchAll(db)
        guard let history = recent.first(where: \.isCompleted),
              try ContinueWatchingVisibility.removedIDs(for: [history], in: db).isEmpty,
              let saved = try DiscoverEpisodeContinuation.fetchOne(db, key: history.id),
              let target = saved.target(after: history),
              let episode = try currentDiscoverEpisodeTarget(in: db, history: history, target: target,
                                                             mediaIDs: mediaIDs) else { return nil }
        return (history, episode)
    }

    /// Re-read both the eligible episode and its completed editions in one
    /// database snapshot. An intact path isn't proof that a copy is still in
    /// Downloads or is still the only available edition.
    func fetchDownloadedPlayNextSelection(mediaID: String, directory: URL)
        async throws -> (history: WatchHistory, episode: Episode, copy: DownloadTask, combinedInterval: Range<TimeInterval>?)? {
        guard let scopedID = Self.scopedDownloadMediaID(mediaID, type: .series) else { return nil }
        typealias CombinedFallback = (copy: DownloadTask, preceding: EpisodePlaybackCoordinate, bounds: Range<TimeInterval>)
        let snapshot = try await dbPool.read { db -> (
            history: WatchHistory, episode: Episode, rows: [DownloadTask], fallback: CombinedFallback?
        )? in
            guard let target = try Self.savedSeriesPlayNextTarget(in: db, scopedID: scopedID) else { return nil }
            let rows = try Self.completedDownloadCandidatesForResume(in: db, scopedID: scopedID,
                mediaType: .series, episodeID: target.episode.id, cachedEpisode: target.episode)
            let fallback = try Self.combinedDownloadAfterCompletion(in: db, scopedID: scopedID,
                history: target.history, successor: target.episode)
            return (target.history, target.episode, rows, fallback)
        }
        try Task.checkCancellation()
        guard let snapshot else { return nil }
        var ordinaryCopy: DownloadTask?
        for row in snapshot.rows {
            try Task.checkCancellation()
            guard let copy = DownloadPlaybackPolicy.validatedCopy(row, in: directory) else { continue }
            guard ordinaryCopy == nil else { return nil }
            ordinaryCopy = copy
        }
        if let ordinaryCopy { return (snapshot.history, snapshot.episode, ordinaryCopy, nil) }
        guard let fallback = snapshot.fallback,
              let target = EpisodePlaybackCoordinate(season: snapshot.episode.seasonNumber, episode: snapshot.episode.episodeNumber),
              let copy = DownloadPlaybackPolicy.validatedCopy(fallback.copy, in: directory),
              let interval = try await DownloadPlaybackPolicy.combinedSuccessorInterval(in: copy,
                from: fallback.preceding, to: target, completedBounds: fallback.bounds) else { return nil }
        try Task.checkCancellation()
        return (snapshot.history, snapshot.episode, copy, interval)
    }

    private static func combinedDownloadAfterCompletion(in db: Database, scopedID: String,
        history: WatchHistory, successor: Episode
    ) throws -> (copy: DownloadTask, preceding: EpisodePlaybackCoordinate, bounds: Range<TimeInterval>)? {
        guard history.isCompleted, let savedBounds = history.episodeInterval,
              let finishedID = canonicalEpisodeID(history.episodeId),
              let fingerprint = history.downloadedCopyFingerprint else { return nil }
        let mediaIDs = try mediaIDLookupCandidates(in: db, for: scopedID)
            .filter { mediaTypeHint(from: $0).map { $0 == .series } ?? true }
        guard mediaIDs.contains(history.mediaId) else { return nil }
        let cached = try Episode.fetchOne(db, key: finishedID)
        guard cached.map({ mediaIDs.contains($0.mediaId) }) ?? true else { return nil }
        let known = cached.flatMap { EpisodePlaybackCoordinate(season: $0.seasonNumber, episode: $0.episodeNumber) }
        let encoded = EpisodePlaybackCoordinate(episodeID: finishedID)
        guard let preceding = encoded ?? known,
              encoded == nil || known == nil || encoded == known,
              preceding.season == successor.seasonNumber, preceding.episode < 10_000,
              preceding.episode + 1 == successor.episodeNumber else { return nil }
        let rows = try DownloadTask.filter(mediaIDs.contains(DownloadTask.Columns.mediaId))
            .filter(DownloadTask.Columns.mediaType == MediaType.series.rawValue)
            .filter(DownloadTask.Columns.status == DownloadStatus.completed.rawValue)
            .filter(DownloadTask.Columns.episodeId != nil).fetchAll(db)
        guard let copy = rows.first(where: { DownloadPlaybackPolicy.fingerprint(for: $0) == fingerprint }),
              EpisodeTokenMatcher.combinedEpisodePlacement(in: copy.fileName,
                for: .init(season: preceding.season, episode: preceding.episode))?.following == successor.episodeNumber,
              let originalID = canonicalEpisodeID(copy.episodeId) else { return nil }
        let original = try Episode.fetchOne(db, key: originalID)
        guard original.map({ mediaIDs.contains($0.mediaId) }) ?? true,
              let file = PlayerSavedEpisode(download: copy, cachedEpisodes: original.map { [originalID: $0] } ?? [:]),
              file.episode.seasonNumber == preceding.season,
              EpisodeTokenMatcher.combinedEpisodePlacement(in: copy.fileName,
                for: .init(season: preceding.season, episode: file.episode.episodeNumber)) != nil else { return nil }
        return (copy, preceding, savedBounds)
    }

    func fetchDiscoverEpisodeContinuations(notBefore oldestVisible: Date? = nil) async throws -> [(history: WatchHistory, episode: Episode)] {
        try await dbPool.read { db in
            guard try Self.allowsDiscoverEpisodeContinuations(in: db),
                  try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM discover_episode_continuations)") == true
            else { return [] }
            // Newer rows alone can supersede a completion. Keep the boundary
            // inclusive and leave tie-breaking to the shelf merge.
            let boundary = oldestVisible == nil ? "" : "AND watchedAt >= ?"
            var arguments: StatementArguments = []
            if let oldestVisible { arguments += [oldestVisible] }
            // Rank once per snapshot, not once per finished episode. Include
            // starts without hints in that ranking: only the latest completion
            // or its immediate predecessor after a quick close can qualify.
            let cursor = try WatchHistory.fetchCursor(db, sql: """
                WITH recent AS (
                    SELECT id, ROW_NUMBER() OVER (
                        PARTITION BY mediaId ORDER BY watchedAt DESC, id DESC
                    ) AS recency
                    FROM watch_history WHERE episodeId IS NOT NULL AND episodeId != ''
                        AND \(WatchHistory.seriesActivitySQL) \(boundary)
                )
                SELECT history.* FROM recent
                JOIN discover_episode_continuations AS next ON next.historyID = recent.id
                JOIN watch_history AS history ON history.id = recent.id
                WHERE recent.recency <= 2 AND history.isCompleted = 1
                ORDER BY history.watchedAt DESC, history.id DESC
                """, arguments: arguments)
            let pageSize = 40
            var result: [(history: WatchHistory, episode: Episode)] = []
            // The shelf limit counts playable suggestions, not hidden
            // completions or hints that no longer match the catalog.
            while true {
                try Task.checkCancellation()
                var histories: [WatchHistory] = []
                while histories.count < pageSize, let history = try cursor.next() {
                    histories.append(history)
                }
                let hidden = try ContinueWatchingVisibility.removedIDs(for: histories, in: db)
                for history in histories where !hidden.contains(history.id) {
                    try Task.checkCancellation()
                    guard let hint = try DiscoverEpisodeContinuation.fetchOne(db, key: history.id),
                          let target = hint.target(after: history) else { continue }
                    let mediaIDs = try Self.mediaIDLookupCandidates(in: db, for: history.mediaId)
                    // Older hints must not resurface after newer playback,
                    // including a checkpoint recorded under a proven series alias.
                    guard let current = try Self.currentDiscoverEpisodeTarget(in: db, history: history, target: target,
                                                                              mediaIDs: mediaIDs) else { continue }
                    result.append((history, current))
                    if result.count == 10 { return result }
                }
                if histories.count < pageSize { return result }
            }
        }
    }

    /// Keep already displayed cards only as read-only context when the
    /// continuation lookup failed. This never confirms a new Play Next action.
    func revalidateRetainedDiscoverNextCards(_ selections: [DiscoverPlayNextSelection]) async throws -> Set<String> {
        guard !selections.isEmpty else { return [] }
        return try await dbPool.read { db in
            guard try Self.allowsDiscoverEpisodeContinuations(in: db) else { return [] }
            let hidden = try ContinueWatchingVisibility.removedIDs(for: selections.map(\.completion), in: db)
            var retained = Set<String>()
            for selection in selections {
                try Task.checkCancellation()
                guard !hidden.contains(selection.completion.id),
                      let current = try WatchHistory.fetchOne(db, key: selection.completion.id),
                      current == selection.completion else { continue }
                let mediaIDs = try Self.mediaIDLookupCandidates(in: db, for: current.mediaId)
                guard mediaIDs.contains(selection.mediaID) else { continue }
                let target = Episode(id: selection.episodeID, mediaId: current.mediaId,
                    seasonNumber: selection.coordinate.season, episodeNumber: selection.coordinate.episode)
                if try Self.currentDiscoverEpisodeTarget(in: db, history: current, target: target, mediaIDs: mediaIDs) != nil {
                    retained.insert(current.id)
                }
            }
            return retained
        }
    }

    func undoContinueWatchingRemoval(_ removal: ContinueWatchingRemoval) async throws -> Bool {
        try await dbPool.write { db in
            try ContinueWatchingVisibility.undo(removal, in: db)
        }
    }

    private func libraryReturnSnapshot() async throws -> LibraryReturnCache.Snapshot {
        try Task.checkCancellation()
        let snapshot = try await dbPool.writeWithoutTransaction { [libraryReturns] db in
            try libraryReturns.read(in: db)
        }
        try Task.checkCancellation()
        return snapshot
    }

    func libraryHistoryReturn(matching query: LibraryTextFilter.Query, count: Int,
                              restoring anchor: LibraryHistoryPolicy.Identity?) async throws -> LibraryHistoryPage {
        let prior = try await libraryReturnSnapshot()
        if let stored = prior.history, stored.query == query {
            let page = stored.page
            // A shorter requested depth must not inherit the previous rows.
            // A displaced anchor still needs the bounded look-ahead below.
            if page.rows.count == count || (!page.hasMore && page.rows.count < count),
               anchor.map({ page.presentation.contains($0) }) ?? true { return page }
        }
        let page = try await LibraryHistoryPage.reloading(matching: query, count: count, restoring: anchor) {
            try await self.fetchLibraryHistoryBatch(after: $0)
        }
        try Task.checkCancellation()
        if page.rows.count <= Self.watchHistoryRetentionCap {
            libraryReturns.publish(ifCurrent: prior.revision) { $0.history = (query, page) }
        }
        return page
    }

    func extendLibraryHistory(_ prefix: LibraryHistoryPage, matching query: LibraryTextFilter.Query) async throws -> LibraryHistoryPage {
        // Continue from the mounted cursor even if artwork hydration has
        // invalidated the return snapshot. Never reread page one on scroll.
        let page = try await prefix.appending(matching: query) {
            try await self.fetchLibraryHistoryBatch(after: $0)
        }
        try Task.checkCancellation()
        if page.rows.count <= Self.watchHistoryRetentionCap {
            libraryReturns.rememberExtension(of: prefix, matching: query, page: page)
        }
        return page
    }

    func fetchLibraryHistoryBatch(after cursor: LibraryHistoryCursor?) async throws -> LibraryHistoryBatch {
        try await dbPool.read { db in
            try Self.readLibraryHistoryBatch(in: db, after: cursor)
        }
    }

    static func readLibraryHistoryBatch(in db: Database, after cursor: LibraryHistoryCursor?) throws -> LibraryHistoryBatch {
        // History, aliases, and episode artwork must describe the same cache
        // snapshot. Do not join results from independent readers during writes.
        let scanned = try LibraryHistoryBatch.readRecords(in: db, after: cursor)
        let entries = Array(scanned.prefix(LibraryHistoryBatch.readSize))
        let records = entries.map(\.record)
        var metadata = try resolveMediaItems(ids: records.map(\.mediaId), in: db)
        var bookmarks: [WatchHistory] = []
        if cursor == nil, records.count > LibraryHistoryPage.size {
            // A single season edit can fill many pages. Look up the affected
            // shows together, using the same alias and recency rules as the
            // saved posters, without walking the rest of the activity log.
            let marks = records.prefix(LibraryHistoryPage.size).filter { $0.isSiblingEpisodeMark == true }
            if !marks.isEmpty {
                var titles = metadata
                for mark in marks where titles[mark.mediaId] == nil {
                    titles[mark.mediaId] = MediaItem(id: mark.mediaId, type: .series, title: mark.title)
                }
                let latest = try LibraryPosterWatchRead.latestRecords(in: db, savedIDs: marks.map(\.mediaId), metadata: titles)
                var seen: Set<String> = []
                for (id, record) in latest where titles[id]?.type == .series && seen.insert(record.id).inserted {
                    guard WatchProgressResumePolicy.resumeTime(for: record) != nil else { continue }
                    if metadata[record.mediaId] == nil { metadata[record.mediaId] = metadata[id] }
                    bookmarks.append(record)
                }
            }
        }
        let requests = historyEpisodeLookups(records + bookmarks, includeCoordinateIDs: true)
        let episodes = try readHistoryEpisodes(requests, in: db)
        return LibraryHistoryBatch(entries: entries, metadata: metadata, episodes: episodes,
                                   hasMore: scanned.count > entries.count, editedSeriesBookmarks: bookmarks)
    }

    func fetchLibraryPosterActivity(
        savedIDs: [String], metadata: [String: MediaItem]
    ) async throws -> [String: LibraryPosterActivity] {
        guard !savedIDs.isEmpty else { return [:] }
        return try await dbPool.read { db in
            try LibraryPosterWatchRead.fetch(in: db, savedIDs: savedIDs, metadata: metadata)
        }
    }

    func fetchLibraryViewingStats(
        now: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent
    ) async throws -> LibraryViewingStats {
        try Task.checkCancellation()
        return try await dbPool.read { db in
            let activity = try LibraryViewingStats.readActivity(in: db)
            let ratings = try LibraryViewingStats.readRatingChanges(in: db)
            let media = try Self.resolveMediaItems(ids: ratings.map(\.mediaID), in: db)
            return LibraryViewingStats.summarize(
                activity: activity, ratingChanges: ratings, mediaByID: media, now: now, calendar: calendar
            )
        }
    }

    func fetchCompletedWatchHistory(limit: Int = 1000, offset: Int = 0) async throws -> [WatchHistory] {
        try await dbPool.read { db in
            let effectiveLimit = max(limit, 0)
            let effectiveOffset = max(offset, 0)
            return try WatchHistory
                .filter(WatchHistory.Columns.isCompleted == true)
                .order(WatchHistory.Columns.watchedAt.desc)
                .limit(effectiveLimit, offset: effectiveOffset)
                .fetchAll(db)
        }
    }

    /// Remove exactly the confirmed activity. Refuse to delete a checkpoint
    /// updated by another playback while the confirmation was on screen.
    func removeWatchHistorySnapshot(_ snapshot: WatchHistory) async throws -> Bool {
        try await dbPool.write { db in
            guard let current = try WatchHistory.fetchOne(db, key: snapshot.id),
                  current == snapshot else { return false }
            let removed = try WatchHistory.deleteOne(db, key: snapshot.id)
            try SourcePlace.forgetWithoutHistory(db, mediaID: snapshot.mediaId)
            return removed
        }
    }

    func fetchWatchHistory(mediaId: String, episodeId: String? = nil) async throws -> WatchHistory? {
        try await dbPool.read { db in
            let mediaIDCandidates = try Self.mediaIDLookupCandidates(in: db, for: mediaId)
            var request = WatchHistory
                .filter(mediaIDCandidates.contains(WatchHistory.Columns.mediaId))
            if let episodeId {
                request = request.filter(WatchHistory.Columns.episodeId == episodeId)
            }
            return try request
                .order(WatchHistory.Columns.watchedAt.desc)
                .fetchOne(db)
        }
    }

    func fetchMoviePlaybackCheckpoint(mediaID: String) async throws -> WatchHistory? {
        try await fetchTitlePlaybackCheckpoint(mediaID: mediaID, type: .movie)
    }

    /// A completed watch and a more recent, unfinished rewatch can coexist.
    /// Read both facts from the same snapshot rather than using the newest
    /// watch row as the authority for the Mark Watched button.
    func fetchMovieWatchState(mediaID: String) async throws -> (history: WatchHistory?, hasMark: Bool) {
        guard let scopedID = Self.scopedDownloadMediaID(mediaID, type: .movie) else { return (nil, false) }
        return try await dbPool.read { db in
            let ids = try Self.movieWatchAliases(in: db, for: scopedID)
            let rows = WatchHistory.filter(ids.contains(WatchHistory.Columns.mediaId))
                .filter(WatchHistory.Columns.episodeId == nil)
            let latest = try rows.order(WatchHistory.Columns.watchedAt.desc, WatchHistory.Columns.id.desc).fetchOne(db)
            let hasMark = try latest?.isCompleted == true || rows.filter(WatchHistory.Columns.isCompleted == true).fetchCount(db) > 0
            return (latest, hasMark)
        }
    }

    private static func movieWatchAliases(in db: Database, for scopedID: String) throws -> Set<String> {
        try mediaIDLookupCandidates(in: db, for: scopedID).filter { mediaTypeHint(from: $0) != .series }
    }

    /// Filter the row kind before ordering. A newer summary/import row must
    /// not hide the movie or episode checkpoint used by the title's actions.
    func fetchTitlePlaybackCheckpoint(mediaID: String, type: MediaType) async throws -> WatchHistory? {
        try await fetchTitlePlaybackCheckpoint(mediaID: mediaID, type: type, progressAfter: nil)
    }

    /// Mark Watched also writes a history row, but must not advance the guide.
    /// Filter before ordering so the marker cannot hide an older real watch.
    func fetchSeriesNavigationCheckpoint(mediaID: String) async throws -> WatchHistory? {
        try await fetchTitlePlaybackCheckpoint(mediaID: mediaID, type: .series,
                                                progressAfter: SeriesViewingPosition.minimumPlayedSeconds)
    }

    func fetchSeriesLastWatchedEpisode(mediaID: String) async throws -> SeriesLastWatchedRead {
        guard let scopedID = Self.scopedDownloadMediaID(mediaID, type: .series) else { return .unverified }
        return try await dbPool.read { db in
            guard let authority = try Self.playbackTrackingAuthority(in: db) else { return .guest }
            let seriesIDs = try Self.mediaIDLookupCandidates(in: db, for: scopedID)
            guard var history = try Self.seriesEpisodeHistory(mediaIDs: seriesIDs)
                .filter(sql: "\(WatchHistory.viewedSecondsSQL) > ?", arguments: [SeriesViewingPosition.minimumPlayedSeconds])
                .fetchOne(db) else { return .noHistory }
            let key = Self.canonicalEpisodeID(history.episodeId)
            history.episodeId = key
            let cached = try key.flatMap { try Episode.fetchOne(db, key: $0) }.flatMap { row in
                seriesIDs.contains(row.mediaId) ? row : nil
            }
            guard let checkpoint = SeriesLastWatchedEpisode(history: history, cachedEpisode: cached, authority: authority)
            else { return .unverified }
            return .episode(checkpoint)
        }
    }

    /// A manual mark on a sibling episode is not a change to Search's Resume
    /// point. Keep marks authoritative for the episode they actually complete.
    func fetchSearchSeriesPlaybackCheckpoint(mediaID: String) async throws -> WatchHistory? {
        guard let scopedID = Self.scopedDownloadMediaID(mediaID, type: .series) else { return nil }
        return try await dbPool.read { db in
            let mediaIDs = try Self.mediaIDLookupCandidates(in: db, for: scopedID)
            let history = Self.seriesEpisodeHistory(mediaIDs: mediaIDs).filter(sql: WatchHistory.seriesActivitySQL)
            // Only legacy marks need the one-second heuristic. A known
            // current-episode mark must not reveal a previous episode's save.
            let markerSeconds = SeriesViewingPosition.minimumPlayedSeconds
            guard let latest = try history.fetchOne(db) else { return nil }
            guard latest.isSiblingEpisodeMark == nil, latest.isCompleted,
                  latest.progress == markerSeconds, latest.duration == markerSeconds else { return latest }
            let marker = WatchHistory.Columns.isSiblingEpisodeMark == nil && WatchHistory.Columns.isCompleted == true
                && WatchHistory.Columns.progress == markerSeconds && WatchHistory.Columns.duration == markerSeconds
            guard let prior = try history.filter(!marker).fetchOne(db),
                  let episodeID = prior.episodeId, WatchProgressResumePolicy.resumeTime(for: prior) != nil else { return latest }
            // Imported records can still contain the older playing row after
            // completion under a different catalog ID. Check both identities
            // within this same snapshot before publishing the older point.
            let aliases = try Self.episodePlaybackAliases(in: db, mediaIDs: mediaIDs,
                requested: [episodeID], catalogEpisodes: [])[episodeID] ?? [episodeID]
            return try history.filter(aliases.contains(WatchHistory.Columns.episodeId)).fetchOne(db)
        }
    }

    private func fetchTitlePlaybackCheckpoint(mediaID: String, type: MediaType,
                                              progressAfter: Double?) async throws -> WatchHistory? {
        guard let scopedID = Self.scopedDownloadMediaID(mediaID, type: type) else { return nil }
        return try await dbPool.read { db in
            let aliases = try Self.mediaIDLookupCandidates(in: db, for: scopedID)
            var title = WatchHistory.filter(aliases.contains(WatchHistory.Columns.mediaId))
            if let progressAfter {
                title = title.filter(sql: "\(WatchHistory.viewedSecondsSQL) > ?", arguments: [progressAfter])
            }
            let checkpoint = switch type {
            case .movie: title.filter(WatchHistory.Columns.episodeId == nil)
            case .series: title.filter(WatchHistory.Columns.episodeId != nil && WatchHistory.Columns.episodeId != "")
                .filter(sql: WatchHistory.seriesActivitySQL)
            }
            return try checkpoint.order(WatchHistory.Columns.watchedAt.desc, WatchHistory.Columns.id.desc).fetchOne(db)
        }
    }

    func hasCompletedWatchHistoryEntry(
        mediaId: String,
        episodeId: String? = nil,
        watchedAt: Date,
        tolerance: TimeInterval = 1
    ) async throws -> Bool {
        try await dbPool.read { db in
            let mediaIDCandidates = try Self.mediaIDLookupCandidates(in: db, for: mediaId)
            var request = WatchHistory
                .filter(mediaIDCandidates.contains(WatchHistory.Columns.mediaId))
                .filter(WatchHistory.Columns.isCompleted == true)

            if let episodeId {
                request = request.filter(WatchHistory.Columns.episodeId == episodeId)
            } else {
                request = request.filter(WatchHistory.Columns.episodeId == nil)
            }

            let lowerBound = watchedAt.addingTimeInterval(-tolerance)
            let upperBound = watchedAt.addingTimeInterval(tolerance)
            return try request
                .filter(WatchHistory.Columns.watchedAt >= lowerBound)
                .filter(WatchHistory.Columns.watchedAt <= upperBound)
                .fetchCount(db) > 0
        }
    }

    func fetchCompletedWatchHistory(
        mediaId: String,
        watchedAt: Date,
        tolerance: TimeInterval = 1
    ) async throws -> [WatchHistory] {
        try await dbPool.read { db in
            let mediaIDCandidates = try Self.mediaIDLookupCandidates(in: db, for: mediaId)
            let lowerBound = watchedAt.addingTimeInterval(-tolerance)
            let upperBound = watchedAt.addingTimeInterval(tolerance)
            return try WatchHistory
                .filter(mediaIDCandidates.contains(WatchHistory.Columns.mediaId))
                .filter(WatchHistory.Columns.isCompleted == true)
                .filter(WatchHistory.Columns.watchedAt >= lowerBound)
                .filter(WatchHistory.Columns.watchedAt <= upperBound)
                .fetchAll(db)
        }
    }

    /// Fetches all watch history entries for a given media (series), returning a dictionary keyed by episodeId.
    func fetchEpisodeWatchStates(mediaId: String) async throws -> [String: WatchHistory] {
        try await dbPool.read { db in
            let mediaIDCandidates = try Self.mediaIDLookupCandidates(in: db, for: mediaId)
            let entries = try WatchHistory
                .filter(mediaIDCandidates.contains(WatchHistory.Columns.mediaId))
                .filter(WatchHistory.Columns.episodeId != nil)
                .filter(WatchHistory.Columns.isCompleted == true)
                .order(WatchHistory.Columns.watchedAt.desc)
                .fetchAll(db)
            var dict: [String: WatchHistory] = [:]
            for entry in entries {
                guard let episodeId = entry.episodeId else { continue }
                // Keep the most recent entry per episode (already ordered desc)
                if dict[episodeId] == nil {
                    dict[episodeId] = entry
                }
            }
            return dict
        }
    }

    /// Match only checkpoint identities already submitted to the player FIFO.
    /// Reuse the same catalog proof as the eventual Resume row read, including
    /// an episode coordinate carried by a not-yet-committed checkpoint.
    func matchSubmittedPlaybackCheckpoints(_ keys: Set<PlaybackCheckpointReadKey>,
                                           mediaID targetMediaID: String, scope: PlaybackCheckpointReadScope,
                                           catalogEpisodes: [Episode]) async throws -> Set<PlaybackCheckpointReadKey> {
        let mediaID: String = switch scope {
        case .movie: Self.scopedDownloadMediaID(targetMediaID, type: .movie) ?? ""
        case .series: Self.scopedDownloadMediaID(targetMediaID, type: .series) ?? ""
        case .episodes: targetMediaID
        }
        guard !mediaID.isEmpty else { return [] }
        return try await dbPool.read { db in
            let mediaIDs = try Self.mediaIDLookupCandidates(in: db, for: mediaID)
            let candidates = keys.filter { key in
                mediaIDs.contains(key.mediaID) || key.matchesExact(mediaID: targetMediaID, scope: scope)
            }
            guard case .episodes(let episodeIDs) = scope else {
                return candidates.filter { scope.contains($0.episodeID) }
            }
            let ids = candidates.compactMap(\.episodeID)
            guard !ids.isEmpty, !episodeIDs.isEmpty else { return [] }
            let aliases = try Self.episodePlaybackAliases(in: db, mediaIDs: mediaIDs,
                requested: episodeIDs.sorted(), catalogEpisodes: catalogEpisodes, additionalCandidateIDs: ids)
            let matching = Set(aliases.values.joined())
            return candidates.filter { $0.episodeID.map(matching.contains) == true }
        }
    }

    /// Latest playback state for the displayed episodes, including unfinished checkpoints.
    func fetchEpisodePlaybackStates(mediaId: String, episodeIDs: [String],
                                    catalogEpisodes: [Episode] = []) async throws -> [String: WatchHistory] {
        let identifiers = Array(Set(episodeIDs.filter { !$0.isEmpty })).sorted()
        guard !identifiers.isEmpty else { return [:] }
        return try await dbPool.read { db in
            let mediaIDs = try Self.mediaIDLookupCandidates(in: db, for: mediaId)
            let aliases = try Self.episodePlaybackAliases(in: db, mediaIDs: mediaIDs,
                requested: identifiers, catalogEpisodes: catalogEpisodes)
            let candidates = Array(Set(aliases.values.flatMap { $0 })).sorted()
            var states: [String: WatchHistory] = [:]
            for offset in stride(from: 0, to: candidates.count, by: 256) {
                let chunk = Array(candidates[offset..<min(offset + 256, candidates.count)])
                let entries = try WatchHistory.filter(mediaIDs.contains(WatchHistory.Columns.mediaId))
                    .filter(chunk.contains(WatchHistory.Columns.episodeId))
                    .order(WatchHistory.Columns.watchedAt.desc, WatchHistory.Columns.id.desc).fetchAll(db)
                for entry in entries {
                    if let id = entry.episodeId, states[id] == nil { states[id] = entry }
                }
            }
            return aliases.compactMapValues { keys in
                keys.compactMap { states[$0] }.max {
                    if $0.watchedAt != $1.watchedAt { return $0.watchedAt < $1.watchedAt }
                    return $0.id < $1.id
                }
            }
        }
    }

    /// Resolve only within the already verified series. A coordinate can be
    /// established by a complete ID token, a cached row, or the current catalog;
    /// disagreement leaves that ID exact-only. Never infer from a source hint.
    private static func episodePlaybackAliases(in db: Database, mediaIDs: Set<String>,
                                               requested: [String], catalogEpisodes: [Episode],
                                               additionalCandidateIDs: [String] = [],
                                               requiresUnambiguousCoordinate: Bool = false) throws -> [String: Set<String>] {
        let normalized = requested.map { Self.canonicalEpisodeID($0) ?? $0 }
        let exactIDs = Set(requested + normalized + additionalCandidateIDs
            + additionalCandidateIDs.compactMap(Self.canonicalEpisodeID))
        var proof: [String: Set<EpisodePlaybackCoordinate>] = [:]
        func include(_ episode: Episode) {
            guard mediaIDs.contains(episode.mediaId),
                  let coordinate = EpisodePlaybackCoordinate(season: episode.seasonNumber, episode: episode.episodeNumber),
                  let id = Self.canonicalEpisodeID(episode.id) else { return }
            proof[id, default: []].insert(coordinate)
        }
        func coordinate(for id: String) -> EpisodePlaybackCoordinate? {
            var candidates = proof[Self.canonicalEpisodeID(id) ?? id] ?? []
            if let encoded = EpisodePlaybackCoordinate(episodeID: id) { candidates.insert(encoded) }
            return candidates.count == 1 ? candidates.first : nil
        }
        catalogEpisodes.forEach(include)
        let sortedIDs = exactIDs.sorted()
        for offset in stride(from: 0, to: sortedIDs.count, by: 256) {
            let chunk = Array(sortedIDs[offset..<min(offset + 256, sortedIDs.count)])
            try Episode.filter(mediaIDs.contains(Episode.Columns.mediaId))
                .filter(chunk.contains(Episode.Columns.id)).fetchAll(db).forEach(include)
        }

        let coordinates = Set(requested.compactMap { coordinate(for: $0) })
        var groups: [EpisodePlaybackCoordinate: Set<String>] = [:]
        if !coordinates.isEmpty {
            let seasons = Set(coordinates.map(\.season)).sorted()
            for offset in stride(from: 0, to: seasons.count, by: 256) {
                let chunk = Array(seasons[offset..<min(offset + 256, seasons.count)])
                try Episode.filter(mediaIDs.contains(Episode.Columns.mediaId))
                    .filter(chunk.contains(Episode.Columns.seasonNumber)).fetchAll(db).forEach(include)
            }
            // Read only distinct IDs, not the full watch rows, for this series.
            // Full history is fetched below only for the proven episode keys.
            let savedIDs = try WatchHistory.filter(mediaIDs.contains(WatchHistory.Columns.mediaId))
                .filter(WatchHistory.Columns.episodeId != nil)
                .select(WatchHistory.Columns.episodeId, as: String.self).distinct().fetchAll(db)
            for id in savedIDs + additionalCandidateIDs {
                if let key = coordinate(for: id), coordinates.contains(key) { groups[key, default: []].insert(id) }
            }
        }
        return Dictionary(uniqueKeysWithValues: zip(requested, normalized).map { id, canonical in
            let key = coordinate(for: id)
            if requiresUnambiguousCoordinate, key == nil { return (id, []) }
            let aliases = key.flatMap { groups[$0] } ?? []
            return (id, aliases.union([id, canonical]))
        })
    }

    /// Runs the retention policy if it hasn't been run recently.
    /// Call this periodically (e.g. on app launch, after sync) rather than on every save.
    func runRetentionSweepIfNeeded(
        interval: TimeInterval = 3600,
        maxEntries: Int = DatabaseManager.watchHistoryRetentionCap,
        ttl: TimeInterval = DatabaseManager.watchHistoryRetentionTTL,
        playing: String? = nil
    ) async throws -> Int {
        let now = Date()
        let lastSweep = lastRetentionSweepDate ?? .distantPast
        guard now.timeIntervalSince(lastSweep) >= interval else { return 0 }
        lastRetentionSweepDate = now
        return try await applyWatchHistoryRetentionPolicy(maxEntries: maxEntries, ttl: ttl, now: now, playing: playing)
    }

    /// Marks an episode as watched (creates a completed WatchHistory entry).
    func markEpisodeWatched(
        mediaId: String, episodeId: String, title: String, catalogEpisode: Episode? = nil,
        nextEpisode: PlayerSessionRequest.NextEpisodeCandidate? = nil, reviewedAt: Date? = nil
    ) async throws {
        guard Self.canonicalEpisodeID(episodeId)?.isEmpty == false else { return }
        try await recordEpisodeMarks(mediaId: mediaId,
            episodes: [.init(episodeId: episodeId, title: title, catalogEpisode: catalogEpisode)],
            reviewedAt: reviewedAt, nextEpisode: nextEpisode, appendRewatch: true)
    }

    /// Commits a bounded series/season completion set in one database transaction.
    /// The caller performs network/catalog work before acquiring its mutation-gate
    /// permit, so Reset All Data either drains this complete transaction before the
    /// wipe or rejects it as stale before any row can be recreated.
    func markEpisodesWatched(
        mediaId: String,
        episodes: [WatchEpisodeCompletion],
        reviewedAt: Date? = nil,
        nextEpisode: PlayerSessionRequest.NextEpisodeCandidate? = nil
    ) async throws {
        try await recordEpisodeMarks(mediaId: mediaId, episodes: episodes, reviewedAt: reviewedAt,
                                     nextEpisode: nextEpisode, appendRewatch: false)
    }

    // Read the position before deleting any checkpoints. Once E6 has
    // been marked watched, a surviving E5 save isn't proof E5 was current.
    private static func editsOtherEpisodes(
        in db: Database, mediaID: String, mediaIDs: Set<String>, affected: Set<String>
    ) throws -> Bool {
        let current = try seriesEpisodeHistory(mediaIDs: mediaIDs)
            .filter(sql: WatchHistory.seriesPositionSQL, arguments: [WatchProgressResumePolicy.minimumEpisodeResumeSeconds])
            .fetchOne(db)
        guard let current, let episodeID = current.episodeId else { return false }
        if WatchProgressResumePolicy.resumeTime(for: current) != nil {
            return !affected.contains(episodeID)
        }
        guard current.isCompleted, !affected.contains(episodeID),
              let next = try savedSeriesPlayNextTarget(in: db, scopedID: mediaID)?.episode else { return false }
        let targets = try episodePlaybackAliases(in: db, mediaIDs: mediaIDs,
            requested: [next.id], catalogEpisodes: [next])[next.id] ?? [next.id]
        return affected.isDisjoint(with: targets)
    }

    private func recordEpisodeMarks(
        mediaId: String, episodes: [WatchEpisodeCompletion], reviewedAt: Date?,
        nextEpisode: PlayerSessionRequest.NextEpisodeCandidate?, appendRewatch: Bool
    ) async throws {
        guard episodes.count <= WatchHistoryBatchPolicy.maximumEpisodeCompletions else {
            throw DatabaseError(message: "Episode completion batch exceeds the safe limit.")
        }

        // Use the review's time as the completion's authority. Progress
        // saved while a confirmation or network fetch is open stays newer.
        let watchedAt = reviewedAt ?? Date()
        try await dbPool.write { db in
            guard let persistedWatchTime = Date.fromDatabaseValue(watchedAt.databaseValue) else {
                throw DatabaseError(message: "Invalid watch history timestamp.")
            }
            let canonicalMediaId = try Self.canonicalMediaID(in: db, for: mediaId)
            let mediaIDCandidates = try Self.mediaIDLookupCandidates(in: db, for: canonicalMediaId)
            var seenEpisodeIDs: Set<String> = []
            var rows: [(id: String, title: String, catalogEpisode: Episode?)] = []
            var aliasCandidates: [String] = []
            var catalog: [Episode] = []

            for completion in episodes {
                guard let episodeId = Self.canonicalEpisodeID(completion.episodeId),
                      !episodeId.isEmpty,
                      seenEpisodeIDs.insert(episodeId).inserted else {
                    continue
                }

                let verified = try Self.retainWatchEpisodeCoordinate(in: db, episode: completion.catalogEpisode,
                    episodeID: episodeId, mediaID: canonicalMediaId, mediaIDs: mediaIDCandidates)
                rows.append((episodeId, completion.title, verified))
                if let verified { catalog.append(verified) }
                if completion.catalogEpisode == nil || verified != nil { aliasCandidates.append(episodeId) }
            }
            // Resolve the entire batch together, not by repeatedly reading
            // the same season's catalog and history for each completion.
            let aliases = try Self.episodePlaybackAliases(in: db, mediaIDs: mediaIDCandidates,
                requested: aliasCandidates, catalogEpisodes: catalog)
            let affectedIDs = aliases.values.reduce(into: seenEpisodeIDs) { $0.formUnion($1) }.sorted()
            let completed = WatchHistory.filter(mediaIDCandidates.contains(WatchHistory.Columns.mediaId))
                .filter(WatchHistory.Columns.isCompleted == true)
                .select(WatchHistory.Columns.episodeId, as: String.self).distinct()
            var watchedIDs: Set<String> = []
            for offset in stride(from: 0, to: affectedIDs.count, by: WatchHistoryBatchPolicy.deletionChunkSize) {
                let end = min(offset + WatchHistoryBatchPolicy.deletionChunkSize, affectedIDs.count)
                let chunk = Array(affectedIDs[offset..<end])
                watchedIDs.formUnion(try completed.filter(chunk.contains(WatchHistory.Columns.episodeId)).fetchAll(db))
            }

            // Manual marks aren't new plays. Decide against persisted aliases
            // inside the write, not against a potentially stale guide badge.
            var episodeIDsToClear: Set<String> = []
            let unwatched = rows.filter { row in
                let equivalents = aliases[row.id] ?? [row.id]
                guard appendRewatch || watchedIDs.isDisjoint(with: equivalents) else { return false }
                watchedIDs.formUnion(equivalents)
                episodeIDsToClear.formUnion(equivalents)
                return true
            }
            guard !unwatched.isEmpty else { return }
            let sibling = try Self.editsOtherEpisodes(in: db, mediaID: canonicalMediaId,
                mediaIDs: mediaIDCandidates, affected: episodeIDsToClear)
            let authority = try Self.watchCheckpointStamps(in: db, mediaIDs: mediaIDCandidates,
                episodeIDs: episodeIDsToClear, unfinishedOnly: true)
            try Self.deleteInProgressWatchCheckpoints(in: db, stamps: authority, through: persistedWatchTime)

            for (episodeId, title, catalogEpisode) in unwatched {
                let history = WatchHistory(
                    id: Self.completionEntryID(
                        mediaId: canonicalMediaId,
                        episodeId: episodeId,
                        watchedAt: watchedAt
                    ),
                    mediaId: canonicalMediaId,
                    episodeId: episodeId,
                    title: title,
                    progress: 1.0,
                    duration: 1.0,
                    watchedAt: watchedAt,
                    isCompleted: true,
                    isSiblingEpisodeMark: sibling
                )
                try history.save(db)
                if !sibling, episodes.count == 1, var nextEpisode,
                   catalogEpisode != nil || (appendRewatch && episodes.first?.catalogEpisode == nil) {
                    nextEpisode.episodeId = Self.canonicalEpisodeID(nextEpisode.episodeId) ?? nextEpisode.episodeId
                    let stored = try WatchHistory.find(db, key: history.id)
                    if let continuation = DiscoverEpisodeContinuation(history: stored, catalogEpisode: catalogEpisode, next: nextEpisode) {
                        try continuation.save(db)
                    }
                }
            }
        }
    }

    /// Deletes a bounded set of canonical and legacy episode aliases in one
    /// transaction, chunking the SQL `IN` values below SQLite variable limits.
    func markEpisodesUnwatched(mediaId: String, episodeIds: [String]) async throws {
        try await deleteEpisodeWatchHistory(mediaId: mediaId, episodeIds: episodeIds, completedOnly: false)
    }

    /// Removing a watched mark is not a reset of an unfinished episode.
    /// A nil list scopes the operation to all episode marks for this series.
    func clearEpisodeWatchCompletions(mediaId: String, episodes: [Episode]?, reviewedAt: Date) async throws {
        let ids = episodes.map { Array(Set($0.map(\.id))).sorted() }
        try await deleteEpisodeWatchHistory(mediaId: mediaId, episodeIds: ids, completedOnly: true,
                                            through: reviewedAt, catalogEpisodes: episodes)
    }

    private func deleteEpisodeWatchHistory(mediaId: String, episodeIds: [String]?, completedOnly: Bool,
                                           through: Date? = nil, catalogEpisodes: [Episode]? = nil) async throws {
        guard (episodeIds?.count ?? 0) <= WatchHistoryBatchPolicy.maximumEpisodeAliasDeletions else {
            throw DatabaseError(message: "Episode removal batch exceeds the safe limit.")
        }

        try await dbPool.write { db in
            let mediaIDCandidates = try Self.mediaIDLookupCandidates(in: db, for: mediaId)
            var request = WatchHistory.filter(mediaIDCandidates.contains(WatchHistory.Columns.mediaId))
                .filter(WatchHistory.Columns.episodeId != nil)
            if completedOnly { request = request.filter(WatchHistory.Columns.isCompleted == true) }
            if let through { request = request.filter(WatchHistory.Columns.watchedAt <= through) }
            guard let episodeIds else {
                try request.deleteAll(db)
                return
            }
            let normalizedEpisodeIDs: [String]
            if let catalogEpisodes {
                let aliases = try Self.episodePlaybackAliases(in: db, mediaIDs: mediaIDCandidates,
                    requested: episodeIds, catalogEpisodes: catalogEpisodes, requiresUnambiguousCoordinate: true)
                guard aliases.values.allSatisfy({ !$0.isEmpty }) else { throw WatchHistoryScopeError.ambiguousEpisode }
                normalizedEpisodeIDs = Array(aliases.values.reduce(into: Set<String>()) { $0.formUnion($1) })
            } else {
                normalizedEpisodeIDs = Array(Set(episodeIds.compactMap(Self.canonicalEpisodeID)))
            }
            guard normalizedEpisodeIDs.count <= WatchHistoryBatchPolicy.maximumEpisodeAliasDeletions else {
                throw DatabaseError(message: "Episode removal batch exceeds the safe limit.")
            }
            guard !normalizedEpisodeIDs.isEmpty else { return }

            for start in stride(
                from: 0,
                to: normalizedEpisodeIDs.count,
                by: WatchHistoryBatchPolicy.deletionChunkSize
            ) {
                let end = min(start + WatchHistoryBatchPolicy.deletionChunkSize, normalizedEpisodeIDs.count)
                let chunk = Array(normalizedEpisodeIDs[start..<end])
                try request.filter(chunk.contains(WatchHistory.Columns.episodeId)).deleteAll(db)
            }
        }
    }

    /// Marks a movie as watched (creates a completed WatchHistory entry).
    func markMovieWatched(mediaId: String, title: String) async throws {
        let watchedAt = Date()
        let history = WatchHistory(
            id: Self.completionEntryID(mediaId: mediaId, episodeId: nil, watchedAt: watchedAt),
            mediaId: mediaId,
            episodeId: nil,
            title: title,
            progress: 1.0,
            duration: 1.0,
            watchedAt: watchedAt,
            isCompleted: true
        )
        try await saveWatchHistory(history)
    }

    /// A stale Mark Watched action must not finish a newer rewatch. Clearing
    /// a mark removes only completions that existed when the action began.
    func setMovieWatchMark(mediaID: String, title: String, marked: Bool, at reviewedAt: Date) async throws -> Bool {
        guard let scopedID = Self.scopedDownloadMediaID(mediaID, type: .movie),
              reviewedAt.timeIntervalSince1970.isFinite,
              let persistedTime = Date.fromDatabaseValue(reviewedAt.databaseValue) else { return false }
        return try await dbPool.write { db in
            let ids = try Self.movieWatchAliases(in: db, for: scopedID)
            let completions = WatchHistory.filter(ids.contains(WatchHistory.Columns.mediaId))
                .filter(WatchHistory.Columns.episodeId == nil && WatchHistory.Columns.isCompleted == true)
            guard marked else {
                let removed = try completions.filter(WatchHistory.Columns.watchedAt <= persistedTime).deleteAll(db) > 0
                try SourcePlace.forgetWithoutHistory(db, mediaID: scopedID)
                return removed
            }
            guard try completions.fetchCount(db) == 0 else { return false }
            let checkpoints = try Self.watchCheckpointStamps(in: db, mediaIDs: ids, episodeIDs: nil, unfinishedOnly: true)
            try Self.deleteInProgressWatchCheckpoints(in: db, stamps: checkpoints, through: persistedTime)
            let mark = WatchHistory(id: Self.completionEntryID(mediaId: scopedID, episodeId: nil, watchedAt: reviewedAt),
                mediaId: scopedID, title: title, progress: 1, duration: 1, watchedAt: reviewedAt, isCompleted: true)
            try mark.save(db)
            return true
        }
    }

    /// Marks an episode as unwatched by deleting its watch history entry.
    func markEpisodeUnwatched(mediaId: String, episodeId: String) async throws {
        _ = try await dbPool.write { db in
            let mediaIDCandidates = try Self.mediaIDLookupCandidates(in: db, for: mediaId)
            try WatchHistory
                .filter(mediaIDCandidates.contains(WatchHistory.Columns.mediaId))
                .filter(WatchHistory.Columns.episodeId == episodeId)
                .deleteAll(db)
        }
    }

    /// Marks a movie as unwatched by deleting all movie-level watch history entries.
    func markMovieUnwatched(mediaId: String) async throws {
        _ = try await dbPool.write { db in
            let mediaIDCandidates = try Self.mediaIDLookupCandidates(in: db, for: mediaId)
            try WatchHistory
                .filter(mediaIDCandidates.contains(WatchHistory.Columns.mediaId))
                .filter(WatchHistory.Columns.episodeId == nil)
                .deleteAll(db)
            try SourcePlace.forgetWithoutHistory(db, mediaID: mediaId)
        }
    }

    /// Clears all episode-level watch history entries for a series.
    func markSeriesUnwatched(mediaId: String) async throws {
        try await deleteEpisodeWatchHistory(mediaId: mediaId, episodeIds: nil, completedOnly: false)
    }

    @discardableResult
    public func applyWatchHistoryRetentionPolicy(
        maxEntries: Int = DatabaseManager.watchHistoryRetentionCap,
        ttl: TimeInterval = DatabaseManager.watchHistoryRetentionTTL,
        now: Date = Date(),
        playing: String? = nil
    ) async throws -> Int {
        try await dbPool.write { db in
            let effectiveMaxEntries = max(maxEntries, 0)
            let effectiveTTL = max(ttl, 0)
            let cutoffDate = now.addingTimeInterval(-effectiveTTL)

            let beforeCount = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM watch_history WHERE isCompleted = 1"
            ) ?? 0

            try db.execute(
                sql: """
                DELETE FROM watch_history
                WHERE isCompleted = 1
                  AND watchedAt < ?
                """,
                arguments: [cutoffDate]
            )

            try db.execute(
                sql: """
                DELETE FROM watch_history
                WHERE id IN (
                    SELECT stale.id
                    FROM watch_history AS stale
                    WHERE stale.isCompleted = 1
                      AND stale.id NOT IN (
                        SELECT retained.id
                        FROM watch_history AS retained
                        WHERE retained.isCompleted = 1
                        ORDER BY retained.watchedAt DESC, retained.id DESC
                        LIMIT ?
                    )
                )
                """,
                arguments: [effectiveMaxEntries]
            )

            // The film that is playing may not have been saved to history yet.
            try SourcePlace.forgetWithoutHistory(db, except: playing)

            let afterCount = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM watch_history WHERE isCompleted = 1"
            ) ?? 0
            return max(beforeCount - afterCount, 0)
        }
    }

    // MARK: - Library

    func fetchLibraryEntries(listType: UserLibraryEntry.ListType) async throws -> [UserLibraryEntry] {
        try await fetchLibraryEntries(listType: listType, folderId: nil)
    }

    /// Bounded Home shelves read saved membership and cached metadata in a
    /// single snapshot. Do not resolve missing titles over the network.
    func fetchSavedHomeShelves(lists: Set<UserLibraryEntry.ListType>) async throws -> [UserLibraryEntry.ListType: [MediaPreview]] {
        let lists = lists.filter(\.supportsFolders)
        guard !lists.isEmpty else { return [:] }
        return try await dbPool.read { db in
            var shelves: [UserLibraryEntry.ListType: [MediaPreview]] = [:]
            for list in lists {
                let rows = try MediaItem.fetchAll(db, sql: """
                    SELECT m.* FROM user_library AS l
                    JOIN media_cache AS m ON m.id = l.mediaId
                    WHERE l.listType = ? AND length(trim(m.title)) > 0
                    GROUP BY m.id
                    ORDER BY max(l.addedAt) DESC, m.id ASC
                    LIMIT 12
                    """, arguments: [list.rawValue])
                shelves[list] = rows.map { item in
                    MediaPreview(id: item.id, type: item.type, title: item.title, year: item.year,
                        posterPath: item.posterPath, backdropPath: item.backdropPath,
                        imdbRating: item.imdbRating, tmdbId: item.tmdbId)
                }
            }
            return shelves
        }
    }

    func fetchLibraryEntries(
        listType: UserLibraryEntry.ListType,
        folderId: String?,
        sortOption: LibrarySortOption = .dateAddedDesc
    ) async throws -> [UserLibraryEntry] {
        try await dbPool.read { db in
            try Self.libraryEntries(in: db, listType: listType, folderID: folderId, sort: sortOption)
        }
    }

    /// Folder selection, membership and missing metadata must agree on the same
    /// read. In particular, a failed membership query is not an empty folder.
    func fetchSavedLibrarySnapshot(
        list: UserLibraryEntry.ListType, folderID: String?, sort: LibrarySortOption,
        knownMediaIDs: Set<String> = []
    ) async throws -> SavedLibrarySnapshot {
        // A mounted grid asks for missing metadata only. Never retain that
        // partial response for a newly mounted grid with no metadata yet.
        let prior = knownMediaIDs.isEmpty ? try await libraryReturnSnapshot() : nil
        if let saved = prior?.saved, saved.list == list, saved.sort == sort,
           saved.value.selectedFolderID == folderID { return saved.value }
        let snapshot = try await dbPool.read { db in
            let folders = try Self.libraryFolders(in: db, list: list)
            let currentFolder = folderID.flatMap { id in folders.contains { $0.id == id } ? id : nil }
            let entries = try Self.libraryEntries(in: db, listType: list, folderID: currentFolder, sort: sort)
            let ids = entries.lazy.map(\.mediaId).filter { !knownMediaIDs.contains($0) }
            let media = try Self.resolveCachedMediaAliases(ids: Array(ids), as: MediaItem.self, in: db, batchSize: 128)
            return SavedLibrarySnapshot(folders: folders, selectedFolderID: currentFolder,
                                        entries: entries, media: media)
        }
        try Task.checkCancellation()
        if let prior, snapshot.entries.count <= 2_000 {
            libraryReturns.publish(ifCurrent: prior.revision) { $0.saved = (list, sort, snapshot) }
        }
        return snapshot
    }

    private static func libraryEntries(
        in db: Database, listType: UserLibraryEntry.ListType, folderID: String?, sort: LibrarySortOption
    ) throws -> [UserLibraryEntry] {
        switch sort {
        case .dateAddedDesc, .dateAddedAsc:
            let ordering: SQLOrderingTerm = sort == .dateAddedDesc
                ? UserLibraryEntry.Columns.addedAt.desc
                : UserLibraryEntry.Columns.addedAt.asc
            var request = UserLibraryEntry
                .filter(UserLibraryEntry.Columns.listType == listType.rawValue)
                .order(ordering)
            if let folderID {
                request = request.filter(UserLibraryEntry.Columns.folderId == folderID)
            }
            return try request.fetchAll(db)
        case .titleAsc, .titleDesc, .yearAsc, .yearDesc:
            return try libraryEntriesSortedByMedia(in: db, listType: listType, folderID: folderID, sort: sort)
        }
    }

    private static func libraryEntriesSortedByMedia(
        in db: Database, listType: UserLibraryEntry.ListType, folderID: String?, sort: LibrarySortOption
    ) throws -> [UserLibraryEntry] {
        let orderClause: String
        switch sort {
        case .titleAsc: orderClause = "m.title COLLATE NOCASE ASC"
        case .titleDesc: orderClause = "m.title COLLATE NOCASE DESC"
        case .yearAsc: orderClause = "CASE WHEN m.year IS NULL THEN 1 ELSE 0 END, m.year ASC, m.title COLLATE NOCASE ASC"
        case .yearDesc: orderClause = "CASE WHEN m.year IS NULL THEN 1 ELSE 0 END, m.year DESC, m.title COLLATE NOCASE ASC"
        default: orderClause = "ul.addedAt DESC"
        }

        var sql = """
            SELECT ul.* FROM user_library ul
            LEFT JOIN media_cache m ON m.id = ul.mediaId
            WHERE ul.listType = ?
            """
        var arguments: [any DatabaseValueConvertible] = [listType.rawValue]

        if let folderID {
            sql += " AND ul.folderId = ?"
            arguments.append(folderID)
        }
        sql += " ORDER BY \(orderClause)"
        return try UserLibraryEntry.fetchAll(db, sql: sql, arguments: StatementArguments(arguments))
    }

    func addToLibrary(_ entry: UserLibraryEntry) async throws {
        try await dbPool.write { db in
            try Self.ensureSystemLibraryFolders(in: db)

            var normalized = entry
            normalized.mediaId = try Self.canonicalMediaID(in: db, for: normalized.mediaId)
            if normalized.folderId.isEmpty {
                normalized.folderId = LibraryFolder.systemFolderID(for: normalized.listType)
            }
            try normalized.save(db)
        }
    }

    /// An Add button expresses membership, not a move or replacement. Check
    /// and insert in one transaction so another window or sync cannot lose its row.
    func addToLibraryIfMissing(mediaId: String, listType: UserLibraryEntry.ListType) async throws {
        try await dbPool.write { db in
            let candidates = try Self.mediaIDLookupCandidates(in: db, for: mediaId)
            let existing = try UserLibraryEntry
                .filter(candidates.contains(UserLibraryEntry.Columns.mediaId))
                .filter(UserLibraryEntry.Columns.listType == listType.rawValue)
                .fetchCount(db) > 0
            guard !existing else { return }
            let canonical = try Self.canonicalMediaID(in: db, for: mediaId)
            try Self.ensureSystemLibraryFolders(in: db)
            try UserLibraryEntry(
                id: "\(canonical)-\(listType.rawValue)", mediaId: canonical,
                folderId: LibraryFolder.systemFolderID(for: listType), listType: listType, addedAt: Date()
            ).insert(db)
        }
    }

    func removeFromLibrary(
        mediaId: String,
        listType: UserLibraryEntry.ListType,
        folderId: String? = nil
    ) async throws {
        try await dbPool.write { db in
            let canonicalMediaId = try Self.canonicalMediaID(in: db, for: mediaId)
            let mediaIDCandidates = try Self.destructiveMediaIDCandidates(in: db, for: mediaId)
            var request = UserLibraryEntry
                .filter(mediaIDCandidates.contains(UserLibraryEntry.Columns.mediaId))
                .filter(UserLibraryEntry.Columns.listType == listType.rawValue)
            if let folderId {
                request = request.filter(UserLibraryEntry.Columns.folderId == folderId)
            }
            let deletedCount = try request.deleteAll(db)
            if deletedCount > 0, listType == .watchlist {
                let hasRemainingWatchlistEntry = try UserLibraryEntry
                    .filter(mediaIDCandidates.contains(UserLibraryEntry.Columns.mediaId))
                    .filter(UserLibraryEntry.Columns.listType == listType.rawValue)
                    .fetchCount(db) > 0
                if !hasRemainingWatchlistEntry {
                    let tombstone = TasteEvent(
                        mediaId: canonicalMediaId,
                        eventType: .removed,
                        signalStrength: 0,
                        source: .manual,
                        metadata: [
                            TasteEventSyncTombstone.metadataKey: TasteEventSyncTombstone.watchlist,
                        ]
                    )
                    try tombstone.save(db)
                }
            }
        }
        _ = try await applyTasteEventsRetentionPolicy()
    }

    /// Post-import cleanup: collapses duplicate entries in a list based on
    /// normalized title equivalence (name-only match), keeping the "best" row.
    /// Ranking preference: latest user rating, then IMDb rating, then newest add date.
    func dedupeLibraryEntriesByTitleEquivalence(listType: UserLibraryEntry.ListType) async throws -> Int {
        struct Candidate {
            let entryID: String
            let mediaID: String
            let key: String
            let userRating: Double?
            let hasExactUserRating: Bool
            let imdbRating: Double?
            let addedAt: Date
        }

        return try await dbPool.write { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                SELECT
                    ul.id AS entryId,
                    ul.mediaId AS mediaId,
                    ul.addedAt AS addedAt,
                    m.title AS mediaTitle,
                    m.imdbRating AS imdbRating
                FROM user_library ul
                LEFT JOIN media_cache m ON m.id = ul.mediaId
                WHERE ul.listType = ?
                """,
                arguments: [listType.rawValue]
            )

            var candidates: [Candidate] = []
            candidates.reserveCapacity(rows.count)
            for row in rows {
                guard let entryID: String = row["entryId"],
                      let mediaID: String = row["mediaId"],
                      let addedAt: Date = row["addedAt"] else {
                    continue
                }

                let title: String = row["mediaTitle"] ?? mediaID
                let key = Self.normalizedTitleEquivalenceKey(title)
                if key.isEmpty {
                    continue
                }

                let exactRating = try Self.fetchLatestExactTasteRating(in: db, mediaId: mediaID, userId: "default")
                let aliasRating: TasteEvent?
                if let exactRating {
                    aliasRating = exactRating
                } else {
                    aliasRating = try Self.fetchLatestTasteRating(in: db, mediaId: mediaID, userId: "default")
                }
                let userRating = aliasRating?.feedbackValue
                let imdbRating: Double? = row["imdbRating"]

                candidates.append(Candidate(
                    entryID: entryID,
                    mediaID: mediaID,
                    key: key,
                    userRating: userRating,
                    hasExactUserRating: exactRating != nil,
                    imdbRating: imdbRating,
                    addedAt: addedAt
                ))
            }

            var grouped: [String: [Candidate]] = [:]
            for candidate in candidates {
                grouped[candidate.key, default: []].append(candidate)
            }

            var idsToDelete: [String] = []
            idsToDelete.reserveCapacity(max(0, candidates.count / 4))

            for group in grouped.values where group.count > 1 {
                let ranked = group.sorted { lhs, rhs in
                    let lhsUser = lhs.userRating ?? -Double.greatestFiniteMagnitude
                    let rhsUser = rhs.userRating ?? -Double.greatestFiniteMagnitude
                    if lhsUser != rhsUser { return lhsUser > rhsUser }

                    if lhs.hasExactUserRating != rhs.hasExactUserRating {
                        return lhs.hasExactUserRating
                    }

                    let lhsIMDb = lhs.imdbRating ?? -Double.greatestFiniteMagnitude
                    let rhsIMDb = rhs.imdbRating ?? -Double.greatestFiniteMagnitude
                    if lhsIMDb != rhsIMDb { return lhsIMDb > rhsIMDb }

                    if lhs.addedAt != rhs.addedAt { return lhs.addedAt > rhs.addedAt }

                    return lhs.mediaID.localizedCaseInsensitiveCompare(rhs.mediaID) == .orderedAscending
                }

                idsToDelete.append(contentsOf: ranked.dropFirst().map(\.entryID))
            }

            for entryID in idsToDelete {
                try db.execute(
                    sql: "DELETE FROM user_library WHERE id = ?",
                    arguments: [entryID]
                )
            }

            return idsToDelete.count
        }
    }

    // Both poster actions need the same aliases and a consistent view of folder membership.
    static func posterMembership(in db: Database, mediaID: String) throws -> [UserLibraryEntry.ListType: Bool] {
        typealias List = UserLibraryEntry.ListType
        let ids = try mediaIDLookupCandidates(in: db, for: mediaID)
        let lists = try String.fetchAll(db, UserLibraryEntry
            .select(UserLibraryEntry.Columns.listType)
            .filter(ids.contains(UserLibraryEntry.Columns.mediaId))
            .filter([List.watchlist.rawValue, List.favorites.rawValue].contains(UserLibraryEntry.Columns.listType))
            .distinct())
        return [.watchlist: lists.contains(List.watchlist.rawValue), .favorites: lists.contains(List.favorites.rawValue)]
    }

    func isInLibrary(
        mediaId: String,
        listType: UserLibraryEntry.ListType,
        folderId: String? = nil
    ) async throws -> Bool {
        try await dbPool.read { db in
            let mediaIDCandidates = try Self.mediaIDLookupCandidates(in: db, for: mediaId)
            var request = UserLibraryEntry
                .filter(mediaIDCandidates.contains(UserLibraryEntry.Columns.mediaId))
                .filter(UserLibraryEntry.Columns.listType == listType.rawValue)
            if let folderId {
                request = request.filter(UserLibraryEntry.Columns.folderId == folderId)
            }
            return try request.fetchCount(db) > 0
        }
    }

    func fetchSystemLibraryFolderID(listType: UserLibraryEntry.ListType) async throws -> String {
        try await dbPool.write { db in
            try Self.ensureSystemLibraryFolders(in: db)
            return LibraryFolder.systemFolderID(for: listType)
        }
    }

    func fetchAllLibraryFolders(listType: UserLibraryEntry.ListType? = nil) async throws -> [LibraryFolder] {
        try await dbPool.write { db in
            try Self.ensureSystemLibraryFolders(in: db)
            return try Self.libraryFolders(in: db, list: listType)
        }
    }

    private static func libraryFolders(in db: Database, list: UserLibraryEntry.ListType?) throws -> [LibraryFolder] {
        var request = LibraryFolder.order(
            LibraryFolder.Columns.isSystem.desc,
            LibraryFolder.Columns.sortOrder.asc,
            LibraryFolder.Columns.name.asc,
            LibraryFolder.Columns.id.asc
        )
        if let list { request = request.filter(LibraryFolder.Columns.listType == list.rawValue) }
        return try request.fetchAll(db)
    }

    func createLibraryFolder(
        name: String,
        listType: UserLibraryEntry.ListType,
        parentId: String? = nil
    ) async throws -> LibraryFolder {
        try await dbPool.write { db in
            try Self.ensureSystemLibraryFolders(in: db)

            let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedName.isEmpty else {
                throw DatabaseError(message: "Folder name cannot be empty.")
            }
            guard listType.supportsFolders else {
                throw DatabaseError(message: "Folders are not supported for this library list.")
            }

            // Enforce no duplicate folder names (case-insensitive) — merge with existing
            let existing = try LibraryFolder
                .filter(LibraryFolder.Columns.listType == listType.rawValue)
                .filter(LibraryFolder.Columns.isSystem == false)
                .fetchAll(db)
            if let match = existing.first(where: {
                $0.name.caseInsensitiveCompare(trimmedName) == .orderedSame
            }) {
                return match
            }

            let maxSortOrder = try Int.fetchOne(db, sql: """
                SELECT COALESCE(MAX(sortOrder), -1) FROM library_folders
                WHERE listType = ? AND isSystem = 0
                """, arguments: [listType.rawValue]) ?? -1

            let resolvedParentID = parentId ?? LibraryFolder.systemFolderID(for: listType)
            let folder = LibraryFolder(
                id: UUID().uuidString,
                name: trimmedName,
                parentId: resolvedParentID,
                listType: listType,
                folderKind: .manual,
                isSystem: false,
                sortOrder: maxSortOrder + 1,
                createdAt: Date(),
                updatedAt: Date()
            )
            try folder.save(db)
            return folder
        }
    }

    /// Edits a specific folder without touching entries, descendants or sync
    /// mappings. Legacy sync/import creation keeps its own match-by-name policy.
    func saveManualLibraryFolder(id: String? = nil, name: String, listType: UserLibraryEntry.ListType,
                                 parentID: String, maximumFolderCount: Int) async throws -> LibraryFolder {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 512 else { throw LibraryFolderEditError.invalidName }
        guard listType.supportsFolders else { throw LibraryFolderEditError.invalidLocation }
        return try await dbPool.write { db in
            try Self.ensureSystemLibraryFolders(in: db)
            let all = try LibraryFolder.filter(LibraryFolder.Columns.listType == listType.rawValue).fetchAll(db)
            let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
            let existing = id.flatMap { byID[$0] }
            if id != nil {
                guard let existing, !existing.isSystem, existing.folderKind == .manual else {
                    throw LibraryFolderEditError.unavailableFolder
                }
            }
            guard LibraryFolderEditPolicy.canUseParent(parentID, of: id, listType: listType, foldersByID: byID) else {
                throw LibraryFolderEditError.invalidLocation
            }
            let root = LibraryFolder.systemFolderID(for: listType)
            let previousParent = existing.map { $0.parentId ?? root }
            if let existing, existing.name == trimmed, previousParent == parentID { return existing }
            guard !all.contains(where: {
                $0.id != id && !$0.isSystem && ($0.parentId ?? root) == parentID
                    && $0.name.caseInsensitiveCompare(trimmed) == .orderedSame
            }) else { throw LibraryFolderEditError.duplicateName }

            if var edited = existing {
                edited.name = trimmed
                if previousParent != parentID { edited.parentId = parentID }
                edited.updatedAt = Date()
                try edited.update(db, columns: [LibraryFolder.Columns.name, .parentId, .updatedAt])
                return edited
            }

            guard all.count < maximumFolderCount else { throw LibraryFolderEditError.folderLimit }
            let (sortOrder, overflow) = (all.filter { !$0.isSystem }.map(\.sortOrder).max() ?? -1).addingReportingOverflow(1)
            guard !overflow else { throw LibraryFolderEditError.folderLimit }
            let folder = LibraryFolder(id: UUID().uuidString, name: trimmed, parentId: parentID,
                listType: listType, sortOrder: sortOrder)
            try folder.insert(db)
            return folder
        }
    }

    func deleteLibraryFolder(
        id folderId: String,
        listType: UserLibraryEntry.ListType
    ) async throws {
        try await dbPool.write { db in
            try Self.ensureSystemLibraryFolders(in: db)

            guard listType.supportsFolders else {
                throw DatabaseError(message: "Folders are not supported for this library list.")
            }

            guard let folder = try LibraryFolder.fetchOne(db, key: folderId) else { return }

            guard folder.listType == listType else {
                throw DatabaseError(message: "Folder does not belong to the selected list.")
            }

            guard folder.isSystem == false else {
                throw DatabaseError(message: "System folders cannot be deleted.")
            }

            let rootFolderID = LibraryFolder.systemFolderID(for: listType)

            try db.execute(
                sql: """
                UPDATE user_library
                SET folderId = ?
                WHERE listType = ? AND folderId = ?
                """,
                arguments: [rootFolderID, listType.rawValue, folderId]
            )

            try db.execute(
                sql: """
                UPDATE library_folders
                SET parentId = ?, updatedAt = ?
                WHERE listType = ? AND parentId = ?
                """,
                arguments: [rootFolderID, Date(), listType.rawValue, folderId]
            )

            // Drop any Trakt list mapping for this folder in the same
            // transaction. Without this the mapping dangles: the next sync still
            // treats the remote list as mapped and inserts entries referencing
            // the deleted folder id, producing invisible orphan rows and never
            // recreating the folder. (No FK on the mapping table.)
            try db.execute(
                sql: "DELETE FROM trakt_list_mappings WHERE localFolderId = ?",
                arguments: [folderId]
            )

            _ = try LibraryFolder.deleteOne(db, key: folderId)
        }
    }

    /// Removes manual folders that contain zero library entries.
    /// Returns the number of deleted folders so callers can decide whether UI should refresh.
    func pruneEmptyManualFolders() async throws -> Int {
        try await dbPool.write { db in
            var deletedFolderCount = 0

            while true {
                let emptyFolderIDs = try String.fetchAll(db, sql: """
                    SELECT f.id
                    FROM library_folders f
                    WHERE f.isSystem = 0
                    AND NOT EXISTS (
                        SELECT 1 FROM user_library ul
                        WHERE ul.folderId = f.id AND ul.listType = f.listType
                    )
                    AND NOT EXISTS (
                        SELECT 1 FROM library_folders child
                        WHERE child.parentId = f.id AND child.listType = f.listType
                    )
                    """)

                guard !emptyFolderIDs.isEmpty else {
                    break
                }

                for folderID in emptyFolderIDs {
                    try db.execute(
                        sql: "DELETE FROM trakt_list_mappings WHERE localFolderId = ?",
                        arguments: [folderID]
                    )
                    try db.execute(sql: "DELETE FROM library_folders WHERE id = ?", arguments: [folderID])
                }
                deletedFolderCount += emptyFolderIDs.count
            }

            return deletedFolderCount
        }
    }

    func reorderLibraryFolders(
        ids: [String],
        listType: UserLibraryEntry.ListType,
        expectedOrder: [String]? = nil
    ) async throws {
        let proposed = Set(ids)
        guard listType.supportsFolders, ids.count >= 2, proposed.count == ids.count else {
            throw LibraryFolderOrderError.invalidOrder
        }
        try await dbPool.write { db in
            let current = try LibraryFolder
                .filter(LibraryFolder.Columns.listType == listType.rawValue && LibraryFolder.Columns.isSystem == false)
                .order(LibraryFolder.Columns.sortOrder.asc, LibraryFolder.Columns.name.asc, LibraryFolder.Columns.id.asc)
                .limit(ids.count + 1)
                .fetchAll(db)
            let visible = current.prefix(ids.count)
            let visibleIDs = visible.map(\.id)
            guard visible.count == ids.count, Set(visibleIDs) == proposed,
                  expectedOrder == nil || expectedOrder == visibleIDs else {
                throw LibraryFolderOrderError.foldersChanged
            }
            guard ids != visibleIDs else { return }

            var ranks = visible.map(\.sortOrder)
            let nextRank = current.dropFirst(ids.count).first?.sortOrder
            if Set(ranks).count != ranks.count || ranks.last == nextRank {
                // Old data can have tied ranks. Reserve distinct ranks below
                // the untouched tail instead of rewriting hidden folders.
                if let nextRank {
                    let (firstRank, overflow) = nextRank.subtractingReportingOverflow(ids.count)
                    guard !overflow else { throw LibraryFolderOrderError.invalidOrder }
                    ranks = Array(firstRank..<nextRank)
                } else {
                    ranks = Array(0..<ids.count)
                }
            }
            let oldRanks = Dictionary(uniqueKeysWithValues: visible.map { ($0.id, $0.sortOrder) })
            let updatedAt = Date()
            for (folderId, rank) in zip(ids, ranks) where oldRanks[folderId] != rank {
                try db.execute(
                    sql: """
                    UPDATE library_folders
                    SET sortOrder = ?, updatedAt = ?
                    WHERE id = ? AND listType = ? AND isSystem = 0
                    """,
                    arguments: [rank, updatedAt, folderId, listType.rawValue]
                )
            }
        }
    }

    func moveLibraryEntry(
        mediaId: String,
        listType: UserLibraryEntry.ListType,
        toFolderId folderId: String
    ) async throws {
        try await dbPool.write { db in
            guard listType.supportsFolders else { return }

            guard let destination = try LibraryFolder.fetchOne(db, key: folderId),
                  destination.listType == listType else {
                throw DatabaseError(message: "Destination folder is invalid for the selected list.")
            }

            let mediaIDCandidates = try Self.mediaIDLookupCandidates(in: db, for: mediaId).sorted()
            guard !mediaIDCandidates.isEmpty else { return }

            let placeholders = Array(repeating: "?", count: mediaIDCandidates.count).joined(separator: ", ")
            var arguments: [any DatabaseValueConvertible] = [folderId]
            arguments.append(contentsOf: mediaIDCandidates)
            arguments.append(listType.rawValue)

            try db.execute(
                sql: """
                UPDATE user_library
                SET folderId = ?
                WHERE mediaId IN (\(placeholders)) AND listType = ?
                """,
                arguments: StatementArguments(arguments)
            )
        }
    }

    /// Move the exact saved rows selected by the viewer, not all aliases of
    /// the same title. Validate every snapshot before writing any membership.
    func moveSelectedLibraryEntries(_ selection: [UserLibraryEntry], toFolderID folderID: String) async throws -> Int {
        guard let list = selection.first?.listType, list.supportsFolders,
              selection.count <= LibraryTitleMoveError.maximumCount,
              selection.allSatisfy({ $0.listType == list }),
              Set(selection.map(\.id)).count == selection.count else {
            throw LibraryTitleMoveError.invalidSelection
        }
        let ids = selection.map(\.id)
        return try await dbPool.write { db in
            guard let destination = try LibraryFolder.fetchOne(db, key: folderID),
                  destination.listType == list,
                  (!destination.isSystem || destination.id == LibraryFolder.systemFolderID(for: list)) else {
                throw LibraryTitleMoveError.destinationUnavailable
            }
            let latest = try UserLibraryEntry.filter(ids.contains(UserLibraryEntry.Columns.id)).fetchAll(db)
            let rows = Dictionary(uniqueKeysWithValues: latest.map { ($0.id, $0) })
            guard selection.allSatisfy({ snapshot in
                guard let row = rows[snapshot.id] else { return false }
                return row.mediaId == snapshot.mediaId && row.folderId == snapshot.folderId
                    && row.listType == list && row.addedAt == snapshot.addedAt
            }) else { throw LibraryTitleMoveError.selectionChanged }

            let moving = latest.filter { $0.folderId != folderID }.map(\.id)
            guard !moving.isEmpty else { return 0 }
            return try UserLibraryEntry.filter(moving.contains(UserLibraryEntry.Columns.id))
                .updateAll(db, UserLibraryEntry.Columns.folderId.set(to: folderID))
        }
    }

    // MARK: - Trakt List Mappings

    func saveTraktListMapping(_ mapping: TraktListMapping) async throws {
        try await dbPool.write { db in try mapping.save(db) }
    }

    func fetchTraktListMapping(traktListId: Int) async throws -> TraktListMapping? {
        try await dbPool.read { db in
            try TraktListMapping.filter(TraktListMapping.Columns.traktListId == traktListId).fetchOne(db)
        }
    }

    func fetchTraktListMapping(localFolderId: String) async throws -> TraktListMapping? {
        try await dbPool.read { db in
            try TraktListMapping.filter(TraktListMapping.Columns.localFolderId == localFolderId).fetchOne(db)
        }
    }

    func fetchAllTraktListMappings() async throws -> [TraktListMapping] {
        try await dbPool.read { db in
            try TraktListMapping.fetchAll(db)
        }
    }

    func deleteTraktListMapping(id: String) async throws {
        try await dbPool.write { db in
            _ = try TraktListMapping.deleteOne(db, key: id)
        }
    }

    func deleteTraktListMapping(traktListId: Int) async throws {
        try await dbPool.write { db in
            _ = try TraktListMapping.filter(TraktListMapping.Columns.traktListId == traktListId).deleteAll(db)
        }
    }

    // MARK: - Debrid Configs

    func saveDebridConfig(_ config: DebridConfig) async throws {
        try await dbPool.write { db in try config.save(db) }
    }

    func fetchDebridConfigs() async throws -> [DebridConfig] {
        try await dbPool.read { db in
            try DebridConfig
                .filter(DebridConfig.Columns.isActive == true)
                .order(DebridConfig.Columns.priority.asc)
                .fetchAll(db)
        }
    }

    func fetchAllDebridConfigs() async throws -> [DebridConfig] {
        try await dbPool.read { db in
            try DebridConfig.order(DebridConfig.Columns.priority.asc).fetchAll(db)
        }
    }

    func deleteDebridConfig(id: String) async throws {
        try await dbPool.write { db in _ = try DebridConfig.deleteOne(db, key: id) }
    }

    // MARK: - Indexer Configs

    func saveIndexerConfig(_ config: IndexerConfig) async throws {
        try await dbPool.write { db in try config.save(db) }
    }

    func saveIndexerConfigs(_ configs: [IndexerConfig]) async throws {
        try await dbPool.write { db in
            for config in configs {
                try config.save(db)
            }
        }
    }

    func fetchIndexerConfigs() async throws -> [IndexerConfig] {
        try await dbPool.read { db in
            try IndexerConfig
                .filter(IndexerConfig.Columns.isActive == true)
                .order(IndexerConfig.Columns.priority.asc)
                .fetchAll(db)
        }
    }

    func fetchAllIndexerConfigs() async throws -> [IndexerConfig] {
        try await dbPool.read { db in
            try IndexerConfig
                .order(IndexerConfig.Columns.priority.asc)
                .fetchAll(db)
        }
    }

    /// Navigation needs presence/counts, not provider records or secret fields.
    func rootNavigationSourceCounts() async throws -> (debrid: Int, indexers: Int) {
        try await dbPool.read { db in
            let debrid = try DebridConfig.filter(DebridConfig.Columns.isActive == true).fetchCount(db)
            let indexers = try IndexerConfig.filter(IndexerConfig.Columns.isActive == true).fetchCount(db)
            return (debrid, indexers)
        }
    }

    func deleteIndexerConfig(id: String) async throws {
        try await dbPool.write { db in
            _ = try IndexerConfig.deleteOne(db, key: id)
        }
    }

    // MARK: - Downloads

    func saveDownloadTask(_ task: DownloadTask) async throws {
        let sanitizedSource = task.sanitizedForPersistence
        try await dbPool.write { db in
            var sanitized = sanitizedSource
            sanitized.mediaId = try Self.canonicalMediaID(
                in: db,
                for: sanitized.mediaId,
                typeHint: MediaType(rawValue: sanitized.mediaType)
            )
            sanitized.episodeId = Self.canonicalEpisodeID(sanitized.episodeId)
            try sanitized.save(db)
        }
    }

    func fetchDownloadTask(id: String) async throws -> DownloadTask? {
        try await dbPool.read { db in try DownloadTask.fetchOne(db, key: id) }
    }

    func fetchDownloadTasks() async throws -> [DownloadTask] {
        try await dbPool.read { db in
            try DownloadTask
                .order(DownloadTask.Columns.updatedAt.desc)
                .fetchAll(db)
        }
    }

    func downloadStatuses(for taskIDs: Set<String>) async throws -> [String: DownloadStatus] {
        guard !taskIDs.isEmpty else { return [:] }
        return try await dbPool.read { db in
            try DownloadStatusSnapshot.read(in: db, taskIDs: taskIDs)
        }
    }

    func downloadRetryRefusals(for taskIDs: Set<String>) async throws -> [String: String] {
        guard !taskIDs.isEmpty else { return [:] }
        return try await dbPool.read { db in
            try DownloadStatusSnapshot.retryRefusals(in: db, taskIDs: taskIDs)
        }
    }

    /// Unlike the Downloads screen, a badge never needs paths, metadata,
    /// or a filesystem check of each completed download.
    func activeDownloadCount() async throws -> Int {
        let activeStatuses = DownloadStatus.allCases.filter { !$0.isTerminal }.map(\.rawValue)
        return try await dbPool.read { db in
            try DownloadTask.filter(activeStatuses.contains(DownloadTask.Columns.status)).fetchCount(db)
        }
    }

    /// Only completed files for this series, using the same typed identity as
    /// local Resume. Never initialize the transfer manager to read Downloads.
    func playableSeriesDownloads(mediaID: String, directory: URL, downloadID: String? = nil,
                                 coordinate: EpisodePlaybackCoordinate? = nil, fileName: String? = nil) async throws -> [DownloadTask] {
        try await playableTitleDownloads(mediaID: mediaID, type: .series, directory: directory,
                                         downloadID: downloadID, coordinate: coordinate, fileName: fileName)
    }

    func playableTitleDownloads(mediaID: String, type: MediaType, directory: URL, downloadID: String? = nil,
                                coordinate: EpisodePlaybackCoordinate? = nil, fileName: String? = nil) async throws -> [DownloadTask] {
        guard let scopedID = Self.scopedDownloadMediaID(mediaID, type: type) else { return [] }
        let rows = try await dbPool.read { db in
            let aliases = try Self.mediaIDLookupCandidates(in: db, for: scopedID).filter { id in
                Self.mediaTypeHint(from: id).map { $0 == type } ?? true
            }
            var query = DownloadTask.filter(aliases.contains(DownloadTask.Columns.mediaId))
                .filter(DownloadTask.Columns.mediaType == type.rawValue)
                .filter(DownloadTask.Columns.status == DownloadStatus.completed.rawValue)
            if type == .series {
                query = query.filter(DownloadTask.Columns.episodeId != nil)
            } else {
                query = query.filter(DownloadTask.Columns.episodeId == nil)
            }
            if let downloadID { query = query.filter(DownloadTask.Columns.id == downloadID) }
            if let fileName { query = query.filter(DownloadTask.Columns.fileName == fileName) }
            if let coordinate {
                // Nil persisted coordinates still allow a scoped cached
                // episode or a canonical episode ID to prove the position.
                query = query.filter(DownloadTask.Columns.seasonNumber == nil || DownloadTask.Columns.seasonNumber == coordinate.season)
                    .filter(DownloadTask.Columns.episodeNumber == nil || DownloadTask.Columns.episodeNumber == coordinate.episode)
            }
            return try query.fetchAll(db)
        }
        var playable: [DownloadTask] = []
        for row in rows {
            try Task.checkCancellation()
            if let file = DownloadPlaybackPolicy.validatedCopy(row, in: directory) {
                playable.append(file)
            }
        }
        return playable
    }

    func cachedEpisodesForSeriesDownloads(mediaID: String, episodeIDs: [String]) async throws -> [String: Episode] {
        guard let scopedID = Self.scopedDownloadMediaID(mediaID, type: .series) else { return [:] }
        let ids = Array(Set(episodeIDs.compactMap(Self.canonicalEpisodeID).filter { !$0.isEmpty })).sorted()
        guard !ids.isEmpty else { return [:] }
        return try await dbPool.read { db in
            let aliases = try Self.mediaIDLookupCandidates(in: db, for: scopedID)
            var result: [String: Episode] = [:]
            for offset in stride(from: 0, to: ids.count, by: 256) {
                let batch = Array(ids[offset..<min(offset + 256, ids.count)])
                let rows = try Episode.filter(aliases.contains(Episode.Columns.mediaId))
                    .filter(batch.contains(Episode.Columns.id)).fetchAll(db)
                for row in rows { result[row.id] = row }
            }
            return result
        }
    }

    private static func scopedDownloadMediaID(_ mediaID: String, type: MediaType) -> String? {
        let id = mediaID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, Self.mediaTypeHint(from: id).map({ $0 == type }) ?? true else { return nil }
        if let imdb = IMDbIdentifierPolicy.appScopedID(in: id),
           let canonical = IMDbIdentifierPolicy.canonicalMediaID(imdbID: imdb, type: type) {
            return canonical
        }
        if let tmdb = MetadataProviderIdentifierPolicy.tmdbID(from: id) {
            return "\(type.rawValue)-tmdb-\(tmdb)"
        }
        return id
    }

    /// Read a finished local copy without starting the download manager or
    /// consulting an indexer/provider. Episode proof is scoped to this title.
    func localDownloadForResume(mediaID: String, mediaType: MediaType, episodeID: String?,
                                cachedEpisode: Episode?, directory: URL,
                                savedFileName: String?, savedFileSize: Int64?,
                                savedCopyFingerprint: String? = nil, savedReleaseHash: String? = nil) async throws -> DownloadTask? {
        guard let scopedID = Self.scopedDownloadMediaID(mediaID, type: mediaType) else { return nil }
        switch (mediaType, episodeID) {
        case (.movie, nil): break
        case (.series, .some(let episodeID)) where !episodeID.isEmpty: break
        default: return nil
        }

        let matches = try await dbPool.read { db in
            try Self.completedDownloadCandidatesForResume(in: db, scopedID: scopedID,
                mediaType: mediaType, episodeID: episodeID, cachedEpisode: cachedEpisode)
        }
        try Task.checkCancellation()
        return DownloadPlaybackPolicy.unambiguousResumeCopy(matches, in: directory,
            savedFileName: savedFileName, savedFileSize: savedFileSize, savedCopyFingerprint: savedCopyFingerprint,
            savedReleaseHash: savedReleaseHash)
    }

    /// A shared copy can have one original download row and several saved
    /// episodes. Only a verified existing bookmark can opt into this lookup.
    func combinedDownloadForResume(mediaID: String, episodeID: String, catalogEpisode: Episode?, directory: URL,
                                  bookmark: DownloadPlaybackPolicy.CombinedEpisodeResume) async throws
        -> (copy: DownloadTask, coordinate: EpisodePlaybackCoordinate)? {
        guard let scopedID = Self.scopedDownloadMediaID(mediaID, type: .series) else { return nil }
        let matched = try await dbPool.read { db -> (DownloadTask, EpisodePlaybackCoordinate)? in
            let mediaIDs = try Self.mediaIDLookupCandidates(in: db, for: scopedID)
                .filter { Self.mediaTypeHint(from: $0).map { $0 == .series } ?? true }
            guard mediaIDs.contains(bookmark.mediaID) else { return nil }
            let catalog = catalogEpisode.flatMap {
                mediaIDs.contains($0.mediaId) && Self.canonicalEpisodeID($0.id) == Self.canonicalEpisodeID(episodeID) ? $0 : nil
            }
            let encoded = EpisodePlaybackCoordinate(episodeID: episodeID)
            let catalogCoordinate = catalog.flatMap { EpisodePlaybackCoordinate(season: $0.seasonNumber, episode: $0.episodeNumber) }
            guard let target = encoded ?? catalogCoordinate,
                  encoded == nil || catalogCoordinate == nil || encoded == catalogCoordinate else { return nil }
            let aliases = try Self.episodePlaybackAliases(in: db, mediaIDs: mediaIDs, requested: [episodeID],
                catalogEpisodes: catalog.map { [$0] } ?? [], additionalCandidateIDs: [bookmark.episodeID])[episodeID] ?? []
            guard aliases.contains(bookmark.episodeID) else { return nil }
            let candidates = try DownloadTask.filter(mediaIDs.contains(DownloadTask.Columns.mediaId))
                .filter(DownloadTask.Columns.mediaType == MediaType.series.rawValue)
                .filter(DownloadTask.Columns.status == DownloadStatus.completed.rawValue)
                .filter(DownloadTask.Columns.episodeId != nil)
                .fetchAll(db)
            guard let source = candidates.first(where: { DownloadPlaybackPolicy.fingerprint(for: $0) == bookmark.fingerprint }),
                  let sourceEpisode = source.episodeId, !aliases.contains(sourceEpisode),
                  let placement = EpisodeTokenMatcher.combinedEpisodePlacement(in: source.fileName,
                    for: .init(season: target.season, episode: target.episode)), placement.first != target.episode else { return nil }

            // The download row's declared season/episode cannot mint an
            // identity. It must agree with the ID or a scoped cached row.
            let originID = Self.canonicalEpisodeID(sourceEpisode) ?? sourceEpisode
            let knownOrigins = try Episode.filter(mediaIDs.contains(Episode.Columns.mediaId))
                .filter(Episode.Columns.id == originID).fetchAll(db)
            var origins = Set(knownOrigins.compactMap {
                EpisodePlaybackCoordinate(season: $0.seasonNumber, episode: $0.episodeNumber)
            })
            if let encodedOrigin = EpisodePlaybackCoordinate(episodeID: sourceEpisode) { origins.insert(encodedOrigin) }
            guard origins.count == 1, let origin = origins.first, origin != target, origin.season == target.season,
                  source.seasonNumber.map({ $0 == origin.season }) ?? true,
                  source.episodeNumber.map({ $0 == origin.episode }) ?? true,
                  EpisodeTokenMatcher.combinedEpisodePlacement(in: source.fileName,
                      for: .init(season: origin.season, episode: origin.episode)) != nil else { return nil }
            return (source, target)
        }
        try Task.checkCancellation()
        guard let (task, coordinate) = matched, let file = DownloadPlaybackPolicy.validatedCopy(task, in: directory),
              try await bookmark.verifiesChapters(in: file, coordinate: coordinate) else { return nil }
        try Task.checkCancellation()
        return (file, coordinate)
    }

    private static func completedDownloadCandidatesForResume(in db: Database, scopedID: String,
        mediaType: MediaType, episodeID: String?, cachedEpisode: Episode?) throws -> [DownloadTask] {
        let mediaIDs = try mediaIDLookupCandidates(in: db, for: scopedID)
        let completed = DownloadTask.filter(mediaIDs.contains(DownloadTask.Columns.mediaId))
            .filter(DownloadTask.Columns.mediaType == mediaType.rawValue)
            .filter(DownloadTask.Columns.status == DownloadStatus.completed.rawValue)
        guard let episodeID else {
            return try completed.filter(DownloadTask.Columns.episodeId == nil).fetchAll(db)
        }
        let candidates = try completed.filter(DownloadTask.Columns.episodeId != nil).fetchAll(db)
        guard !candidates.isEmpty else { return [] }
        let verifiedEpisode = cachedEpisode.flatMap { item in
            mediaIDs.contains(item.mediaId) && canonicalEpisodeID(item.id) == canonicalEpisodeID(episodeID)
                ? item : nil
        }
        let aliases = try episodePlaybackAliases(in: db, mediaIDs: mediaIDs, requested: [episodeID],
            catalogEpisodes: verifiedEpisode.map { [$0] } ?? [],
            additionalCandidateIDs: candidates.compactMap(\.episodeId))[episodeID] ?? []
        let coordinate = EpisodePlaybackCoordinate(episodeID: episodeID) ?? verifiedEpisode.flatMap {
            EpisodePlaybackCoordinate(season: $0.seasonNumber, episode: $0.episodeNumber)
        }
        return candidates.filter { task in
            guard let candidate = task.episodeId, aliases.contains(candidate) else { return false }
            guard let coordinate else { return true }
            // The persisted task's coordinates can reject a disagreement;
            // they cannot prove an identity that the catalog or ID didn't.
            return (task.seasonNumber.map { $0 == coordinate.season } ?? true)
                && (task.episodeNumber.map { $0 == coordinate.episode } ?? true)
        }
    }

    func updateDownloadTaskStreamURL(id: String, streamURL: String?) async throws {
        let normalizedURL = streamURL?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nonEmpty
        try await dbPool.write { db in
            try db.execute(
                sql: """
                UPDATE download_tasks
                SET streamURL = CASE
                        WHEN status = ? THEN NULL
                        ELSE ?
                    END,
                    updatedAt = ?
                WHERE id = ?
                """,
                arguments: [DownloadStatus.completed.rawValue, normalizedURL, Date(), id]
            )
        }
    }

    func clearDownloadTaskStreamURL(id: String) async throws {
        try await updateDownloadTaskStreamURL(id: id, streamURL: nil)
    }

    func clearDownloadTaskReplayableTransportState(id: String) async throws {
        try await dbPool.write { db in
            try db.execute(
                sql: """
                UPDATE download_tasks
                SET streamURL = NULL,
                    resumeDataBase64 = NULL,
                    updatedAt = ?
                WHERE id = ?
                """,
                arguments: [Date(), id]
            )
        }
    }

    func updateDownloadTaskResumeData(id: String, resumeDataBase64: String?) async throws {
        let normalizedResumeData = resumeDataBase64?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nonEmpty
        let validatedResumeData: String?
        if let normalizedResumeData, Data(base64Encoded: normalizedResumeData) != nil {
            validatedResumeData = normalizedResumeData
        } else {
            validatedResumeData = nil
        }
        try await dbPool.write { db in
            try db.execute(
                sql: """
                UPDATE download_tasks
                SET resumeDataBase64 = CASE
                        WHEN status = ? THEN NULL
                        ELSE ?
                    END,
                    updatedAt = ?
                WHERE id = ?
                """,
                arguments: [DownloadStatus.completed.rawValue, validatedResumeData, Date(), id]
            )
        }
    }

    func clearDownloadTaskResumeData(id: String) async throws {
        try await updateDownloadTaskResumeData(id: id, resumeDataBase64: nil)
    }

    func updateDownloadTaskStatus(id: String, status: DownloadStatus, errorMessage: String? = nil) async throws {
        try await dbPool.write { db in
            let now = Date()
            try db.execute(
                sql: """
                UPDATE download_tasks
                SET status = ?,
                    errorMessage = ?,
                    progress = CASE
                        WHEN ? = ? THEN 1
                        ELSE progress
                    END,
                    streamURL = CASE
                        WHEN ? = ? THEN NULL
                        ELSE streamURL
                    END,
                    resumeDataBase64 = CASE
                        WHEN ? = ? THEN NULL
                        ELSE resumeDataBase64
                    END,
                    updatedAt = ?
                WHERE id = ?
                """,
                arguments: [
                    status.rawValue,
                    errorMessage,
                    status.rawValue, DownloadStatus.completed.rawValue,
                    status.rawValue, DownloadStatus.completed.rawValue,
                    status.rawValue, DownloadStatus.completed.rawValue,
                    now,
                    id,
                ]
            )
        }
    }

    /// Recheck eligibility in the write transaction so a commit finishing
    /// between a tap and cancellation cannot lose the downloaded state.
    func cancelDownloadTaskIfEligible(id: String) async throws -> DownloadTask? {
        try await dbPool.write { db in
            guard var task = try DownloadTask.fetchOne(db, key: id) else { return nil }
            guard task.status.canCancel else { return task }
            task.status = .cancelled
            task.errorMessage = nil
            task.updatedAt = Date()
            try task.sanitizedForPersistence.save(db)
            return task
        }
    }

    func claimDownloadTaskForDownloadStart(id: String) async throws -> Bool {
        try await dbPool.write { db in
            guard var task = try DownloadTask.fetchOne(db, key: id) else {
                return false
            }
            guard task.status == .queued else {
                return false
            }

            task.status = .downloading
            task.errorMessage = nil
            task.updatedAt = Date()
            try task.sanitizedForPersistence.save(db)
            return true
        }
    }

    func updateDownloadTaskProgress(
        id: String,
        progress: Double,
        bytesWritten: Int64,
        totalBytes: Int64?,
        destinationPath: String? = nil
    ) async throws {
        try await dbPool.write { db in
            let now = Date()
            try db.execute(
                sql: """
                UPDATE download_tasks
                SET progress = ?, bytesWritten = ?, totalBytes = ?, destinationPath = COALESCE(?, destinationPath), updatedAt = ?
                WHERE id = ?
                  AND status NOT IN (?, ?, ?, ?)
                """,
                arguments: [
                    progress,
                    bytesWritten,
                    totalBytes,
                    destinationPath,
                    now,
                    id,
                    DownloadStatus.completed.rawValue,
                    DownloadStatus.failed.rawValue,
                    DownloadStatus.cancelled.rawValue,
                    DownloadStatus.paused.rawValue,
                ]
            )
        }
    }

    /// Commits the durable completion state in one database write. This intentionally updates
    /// terminal rows too so startup repair can recover a file that was moved before an earlier
    /// completion write failed.
    func completeDownloadTask(
        id: String,
        bytesWritten: Int64,
        totalBytes: Int64?,
        destinationPath: String
    ) async throws {
        let normalizedBytes = max(0, bytesWritten)
        let normalizedTotal = totalBytes.map { max(0, $0) }
        try await dbPool.write { db in
            try db.execute(
                sql: """
                UPDATE download_tasks
                SET status = ?,
                    progress = 1,
                    bytesWritten = ?,
                    totalBytes = ?,
                    destinationPath = ?,
                    errorMessage = NULL,
                    streamURL = NULL,
                    resumeDataBase64 = NULL,
                    updatedAt = ?
                WHERE id = ?
                """,
                arguments: [
                    DownloadStatus.completed.rawValue,
                    normalizedBytes,
                    normalizedTotal,
                    destinationPath,
                    Date(),
                    id,
                ]
            )
        }
    }

    func deleteDownloadTask(id: String) async throws {
        try await dbPool.write { db in
            _ = try DownloadTask.deleteOne(db, key: id)
        }
    }

    // MARK: - Saved download subtitles

    private static func checkedSubtitleEpisode(in db: Database, scope: SavedDownloadSubtitleScope) throws -> String {
        let guest = try String.fetchOne(db, sql: "SELECT value FROM app_settings WHERE key = ?",
                                        arguments: [SettingsKeys.guestModeEnabled])
        let episodeID = canonicalEpisodeID(scope.episodeID)
        guard guest != "1", guest?.lowercased() != "true",
              let download = try DownloadTask.fetchOne(db, key: scope.downloadID),
              DownloadPlaybackPolicy.fingerprint(for: download) == scope.fingerprint,
              episodeID?.isEmpty != true,
              download.mediaType != MediaType.series.rawValue || episodeID != nil else {
            throw SavedDownloadSubtitle.Failure.unavailable
        }
        if canonicalEpisodeID(download.episodeId) == episodeID { return episodeID ?? "" }
        // Other episodes may use this exact copy only when the player had a
        // verified chapter window and the live download still covers it.
        guard let episodeID, let combined = scope.combinedEpisode,
              canonicalEpisodeID(combined.episodeID) == episodeID,
              DownloadWatchCatalog.includesCombinedEpisode(combined.coordinate, in: download) else {
            throw SavedDownloadSubtitle.Failure.unavailable
        }
        return episodeID
    }

    private static func savedDownloadSubtitleEntry(_ row: Row) throws -> SavedDownloadSubtitle {
        let rawFormat: String = row["format"]
        let rawTiming: String = row["timing"]
        guard let timing = LocalSubtitleFileTiming(rawValue: rawTiming) else { throw SavedDownloadSubtitle.Failure.unavailable }
        return SavedDownloadSubtitle(subtitle: Subtitle(
            id: row["subtitleID"], language: row["language"], fileName: row["fileName"], url: "",
            format: SubtitleFormat(rawValue: rawFormat) ?? .unknown
        ), timing: timing)
    }

    func savedDownloadSubtitle(in scope: SavedDownloadSubtitleScope) async throws -> SavedDownloadSubtitle? {
        try await dbPool.read { db in
            let episodeID = try Self.checkedSubtitleEpisode(in: db, scope: scope)
            let row = try Row.fetchOne(db, sql: """
                SELECT subtitleID, fileName, language, format, timing FROM saved_download_subtitles
                WHERE downloadID = ? AND fingerprint = ? AND episodeID = ?
                """, arguments: [scope.downloadID, scope.fingerprint, episodeID])
            return try row.map(Self.savedDownloadSubtitleEntry)
        }
    }

    func readSavedDownloadSubtitle(in scope: SavedDownloadSubtitleScope,
                                   expectedID: String) async throws -> SavedDownloadSubtitle.File {
        try await dbPool.read { db in
            let episodeID = try Self.checkedSubtitleEpisode(in: db, scope: scope)
            guard let row = try Row.fetchOne(db, sql: """
                SELECT subtitleID, fileName, language, format, body, timing FROM saved_download_subtitles
                WHERE downloadID = ? AND fingerprint = ? AND episodeID = ? AND subtitleID = ?
                AND length(body) BETWEEN 1 AND ?
                """, arguments: [scope.downloadID, scope.fingerprint, episodeID, expectedID,
                                  SubtitleParser.maximumInputBytes]) else {
                throw SavedDownloadSubtitle.Failure.changed
            }
            return try SavedDownloadSubtitle.File(entry: Self.savedDownloadSubtitleEntry(row), body: row["body"],
                                                   episodeID: episodeID.isEmpty ? nil : episodeID)
        }
    }

    func saveDownloadSubtitle(_ prepared: PreparedExternalSubtitle, in scope: SavedDownloadSubtitleScope,
                               replacing expectedID: String?) async throws {
        let subtitle = prepared.subtitle
        guard let body = prepared.localFileBody, !body.isEmpty, body.count <= SubtitleParser.maximumInputBytes else {
            throw SavedDownloadSubtitle.Failure.unavailable
        }
        try await dbPool.write { db in
            try Task.checkCancellation()
            let episodeID = try Self.checkedSubtitleEpisode(in: db, scope: scope)
            if let clock = prepared.localEpisodeClock,
               episodeID.isEmpty || Self.canonicalEpisodeID(clock.episodeID) != episodeID
                    || (scope.combinedEpisode != nil && scope.combinedEpisode != clock) {
                throw SavedDownloadSubtitle.Failure.unavailable
            }
            let currentID = try String.fetchOne(db, sql: """
                SELECT subtitleID FROM saved_download_subtitles
                WHERE downloadID = ? AND fingerprint = ? AND episodeID = ?
                """, arguments: [scope.downloadID, scope.fingerprint, episodeID])
            guard currentID == expectedID else { throw SavedDownloadSubtitle.Failure.changed }
            let bytes = try Int.fetchOne(db, sql: """
                SELECT COALESCE(SUM(length(body)), 0) FROM saved_download_subtitles WHERE downloadID != ? OR episodeID != ?
                """, arguments: [scope.downloadID, episodeID]) ?? 0
            guard bytes + body.count <= 24 * 1024 * 1024 else { throw SavedDownloadSubtitle.Failure.storageFull }
            try db.execute(sql: """
                INSERT INTO saved_download_subtitles
                    (downloadID, fingerprint, episodeID, subtitleID, fileName, language, format, body, timing)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(downloadID, episodeID) DO UPDATE SET
                    fingerprint = excluded.fingerprint, subtitleID = excluded.subtitleID,
                    fileName = excluded.fileName, language = excluded.language, format = excluded.format, body = excluded.body,
                    timing = excluded.timing
                """, arguments: [scope.downloadID, scope.fingerprint, episodeID, subtitle.id,
                                  subtitle.fileName, subtitle.language, subtitle.format.rawValue, body, prepared.localFileTiming.rawValue])
        }
    }

    func forgetDownloadSubtitle(in scope: SavedDownloadSubtitleScope, expectedID: String) async throws {
        try await dbPool.write { db in
            try Task.checkCancellation()
            let episodeID = try Self.checkedSubtitleEpisode(in: db, scope: scope)
            try db.execute(sql: """
                DELETE FROM saved_download_subtitles WHERE
                downloadID = ? AND fingerprint = ? AND episodeID = ? AND subtitleID = ?
                """, arguments: [scope.downloadID, scope.fingerprint, episodeID, expectedID])
            guard db.changesCount == 1 else { throw SavedDownloadSubtitle.Failure.changed }
        }
    }

    // MARK: - Environment Assets

    func saveEnvironmentAsset(_ asset: EnvironmentAsset) async throws {
        try await dbPool.write { db in
            try asset.save(db)
        }
    }

    func renameImportedEnvironmentAsset(id: String, expectedName: String, name: String) async throws -> EnvironmentAsset? {
        guard let name = EnvironmentRenamePolicy.normalizedName(name) else {
            throw EnvironmentRenamePolicy.Failure.invalidName
        }
        return try await dbPool.write { db in
            // An editor can outlive another edit or removal. Never upsert
            // from its old row or rewrite the current selection.
            try db.execute(sql: """
                UPDATE environment_assets SET name = ?
                WHERE id = ? AND sourceType = ? AND name = ?
                """, arguments: [name, id, EnvironmentAssetSourceType.imported.rawValue, expectedName])
            guard db.changesCount == 1 else { return nil }
            return try EnvironmentAsset.fetchOne(db, key: id)
        }
    }

    /// Settings displays saved entries, not verified playback availability.
    /// A tab visit must never inspect files or prune the environment catalog.
    func savedEnvironmentAssetCount() async throws -> Int {
        try await dbPool.read { db in try EnvironmentAsset.fetchCount(db) }
    }

    func fetchEnvironmentAssets() async throws -> [EnvironmentAsset] {
        try await dbPool.read { db in
            try EnvironmentAsset
                .order(EnvironmentAsset.Columns.isActive.desc, EnvironmentAsset.Columns.name.asc)
                .fetchAll(db)
        }
    }

    func fetchActiveEnvironmentAsset() async throws -> EnvironmentAsset? {
        try await dbPool.read { db in
            try EnvironmentAsset
                .filter(EnvironmentAsset.Columns.isActive == true)
                .fetchOne(db)
        }
    }

    @discardableResult
    func setActiveEnvironmentAsset(id: String) async throws -> Bool {
        try await dbPool.write { db in
            let targetExists = try EnvironmentAsset
                .filter(EnvironmentAsset.Columns.id == id)
                .fetchCount(db) > 0
            guard targetExists else { return false }

            try db.execute(sql: "UPDATE environment_assets SET isActive = 0")
            try db.execute(
                sql: "UPDATE environment_assets SET isActive = 1 WHERE id = ?",
                arguments: [id]
            )
            return true
        }
    }

    func clearActiveEnvironmentAsset() async throws {
        try await dbPool.write { db in
            try db.execute(sql: "UPDATE environment_assets SET isActive = 0")
        }
    }

    /// A saved playback environment owns the catalog flag and the two
    /// startup preferences as one choice. Never publish a partial choice.
    func saveEnvironmentSelection(assetID: String?) async throws -> Bool {
        try await dbPool.write { db in
            if let assetID {
                guard try EnvironmentAsset.fetchOne(db, key: assetID) != nil else { return false }
                try db.execute(sql: "UPDATE environment_assets SET isActive = (id = ?) WHERE isActive != (id = ?)",
                               arguments: [assetID, assetID])
                try db.execute(sql: "DELETE FROM app_settings WHERE key = ?",
                               arguments: [SettingsKeys.activeEnvironmentSelectionCleared])
                try db.execute(sql: "INSERT OR REPLACE INTO app_settings (key, value) VALUES (?, ?)",
                               arguments: [SettingsKeys.preferredEnvironment, assetID])
            } else {
                // Explicit Use Movie Window overrides Cinema, but pruning a
                // missing import below must not change a built-in room choice.
                if try Self.environmentPlaybackDefaults(in: db).start == .cinema {
                    try db.execute(sql: "DELETE FROM app_settings WHERE key = ?",
                                   arguments: [SettingsKeys.autoOpenCinema])
                    try db.execute(sql: "INSERT OR REPLACE INTO app_settings (key, value) VALUES (?, ?)",
                                   arguments: [SettingsKeys.autoOpenEnvironment, "0"])
                }
                try Self.saveMovieWindowSelection(in: db)
            }
            return true
        }
    }

    private static func saveMovieWindowSelection(in db: Database) throws {
        try db.execute(sql: "UPDATE environment_assets SET isActive = 0 WHERE isActive != 0")
        try db.execute(sql: "DELETE FROM app_settings WHERE key = ?",
                       arguments: [SettingsKeys.preferredEnvironment])
        try db.execute(sql: "INSERT OR REPLACE INTO app_settings (key, value) VALUES (?, ?)",
                       arguments: [SettingsKeys.activeEnvironmentSelectionCleared, "1"])
    }

    @discardableResult
    func deleteEnvironmentAsset(id: String) async throws -> Bool {
        try await dbPool.write { db in
            guard let deleting = try EnvironmentAsset.fetchOne(db, key: id) else { return false }
            let savedID = try String.fetchOne(db, sql: "SELECT value FROM app_settings WHERE key = ?",
                arguments: [SettingsKeys.preferredEnvironment])?.trimmingCharacters(in: .whitespacesAndNewlines)
            let preferenceID = savedID?.isEmpty == false ? savedID : nil
            guard try EnvironmentAsset.deleteOne(db, key: id) else { return false }

            if preferenceID == id || (preferenceID == nil && deleting.isActive) {
                try Self.saveMovieWindowSelection(in: db)
            } else if deleting.isActive, let preferenceID,
                      try EnvironmentAsset.fetchOne(db, key: preferenceID) != nil {
                // A legacy active flag does not outrank a different saved choice.
                try db.execute(sql: "UPDATE environment_assets SET isActive = (id = ?) WHERE isActive != (id = ?)",
                               arguments: [preferenceID, preferenceID])
            }
            return true
        }
    }

    // MARK: - Settings

    private static let recentSearchHistoryAuthorityKey = "recent_search_history_authority"

    /// The existing Guest Mode epoch also invalidates player captures. Read
    /// the mode and epoch together, and recheck both in the write transaction.
    func playbackTrackingAuthority() async throws -> PlaybackTrackingAuthority? {
        try await dbPool.read { db in try Self.playbackTrackingAuthority(in: db) }
    }

    func savePlayerSubtitleTimingSettings(_ milliseconds: Int, forTitleKey key: String,
                                          expectedAuthority: PlaybackTrackingAuthority?) async throws -> Bool {
        try await dbPool.write { db in
            guard let authority = try Self.playbackTrackingAuthority(in: db),
                  expectedAuthority == nil || expectedAuthority == authority else { return false }
            func value(_ key: String) throws -> String? {
                try String.fetchOne(db, sql: "SELECT value FROM app_settings WHERE key = ?", arguments: [key])
            }
            let storageKey = PlayerSubtitleSyncPolicy.perTitleStorageKey
            let global = SubtitleSettingsPolicy.resolvedOffsetMilliseconds(try value(SettingsKeys.subtitleOffsetMilliseconds))
            let stored = try PlayerSubtitleSyncPolicy.decodeStoredOffsets(try value(storageKey))
            let clamped = PlayerSubtitleSyncPolicy.clamped(milliseconds)
            guard PlayerSubtitleSyncPolicy.canStore(clamped, forTitleKey: key, in: stored,
                                                     defaultMilliseconds: global) else { return false }
            let next = PlayerSubtitleSyncPolicy.storing(clamped, forTitleKey: key, in: stored,
                                                        defaultMilliseconds: global)
            if next != stored {
                try db.execute(sql: "INSERT OR REPLACE INTO app_settings (key, value) VALUES (?, ?)",
                               arguments: [storageKey, PlayerSubtitleSyncPolicy.encodeOffsets(next)])
            }
            return true
        }
    }

    static func playbackTrackingAuthority(in db: Database) throws -> PlaybackTrackingAuthority? {
        let mode = try String.fetchOne(db, sql: "SELECT value FROM app_settings WHERE key = ?",
                                       arguments: [SettingsKeys.guestModeEnabled])
        guard mode == nil || mode == "0" || mode?.lowercased() == "false" else { return nil }
        let epoch = try String.fetchOne(db, sql: "SELECT value FROM app_settings WHERE key = ?",
                                        arguments: [Self.recentSearchHistoryAuthorityKey])
        return PlaybackTrackingAuthority(guestModeEpoch: epoch)
    }

    private static func guestModeIsEnabled(in db: Database) throws -> Bool {
        let value = try String.fetchOne(db, sql: "SELECT value FROM app_settings WHERE key = ?",
                                        arguments: [SettingsKeys.guestModeEnabled])
        return value == "1" || value?.lowercased() == "true"
    }

    func savePlayerDimForOwner(_ enabled: Bool) async throws -> Bool {
        try await dbPool.write { db in
            guard try !Self.guestModeIsEnabled(in: db) else { return false }
            try db.execute(sql: "INSERT OR REPLACE INTO app_settings (key, value) VALUES (?, ?)",
                           arguments: [SettingsKeys.playerDimPassthrough, enabled ? "1" : "0"])
            return true
        }
    }

    func setGuestModeAndUpdateSearchHistoryAuthority(_ value: String?) async throws -> Bool {
        try await dbPool.write { db in
            let before = try Self.guestModeIsEnabled(in: db)
            if let value {
                try db.execute(sql: "INSERT OR REPLACE INTO app_settings (key, value) VALUES (?, ?)",
                               arguments: [SettingsKeys.guestModeEnabled, value])
            } else {
                try db.execute(sql: "DELETE FROM app_settings WHERE key = ?", arguments: [SettingsKeys.guestModeEnabled])
            }
            guard try Self.guestModeIsEnabled(in: db) != before else { return false }
            // A queued edit from before an on/off cycle must not write into
            // the ordinary workspace after the original authority has expired.
            try db.execute(sql: "INSERT OR REPLACE INTO app_settings (key, value) VALUES (?, ?)",
                           arguments: [Self.recentSearchHistoryAuthorityKey, UUID().uuidString])
            return true
        }
    }

    func recentSearchHistorySnapshot() async throws -> RecentSearchHistorySnapshot {
        try await dbPool.read { db in
            guard try !Self.guestModeIsEnabled(in: db) else { return .guest }
            let authority = try String.fetchOne(db, sql: "SELECT value FROM app_settings WHERE key = ?",
                                                arguments: [Self.recentSearchHistoryAuthorityKey])
            let json = try String.fetchOne(db, sql: "SELECT value FROM app_settings WHERE key = ?",
                                           arguments: [SettingsKeys.recentSearches])
            return .available(json: json, authority: authority)
        }
    }

    func saveRecentSearchHistory(_ json: String, authority: String?) async throws -> Bool {
        try await dbPool.write { db in
            guard try !Self.guestModeIsEnabled(in: db),
                  try String.fetchOne(db, sql: "SELECT value FROM app_settings WHERE key = ?",
                                      arguments: [Self.recentSearchHistoryAuthorityKey]) == authority else { return false }
            try db.execute(sql: "INSERT OR REPLACE INTO app_settings (key, value) VALUES (?, ?)",
                           arguments: [SettingsKeys.recentSearches, json])
            return true
        }
    }

    func environmentPlaybackDefaults() async throws -> EnvironmentPlaybackDefaults {
        try await dbPool.read { db in try Self.environmentPlaybackDefaults(in: db) }
    }

    func saveEnvironmentPlaybackStart(_ start: EnvironmentPlaybackStart) async throws -> EnvironmentPlaybackDefaults {
        try await dbPool.write { db in
            try db.execute(sql: "INSERT OR REPLACE INTO app_settings (key, value) VALUES (?, ?)",
                           arguments: [SettingsKeys.autoOpenEnvironment, start == .movieWindow ? "0" : "1"])
            // Cinema isn't a catalog asset. Keep the previous import and
            // suggestion settings intact for a later switch back to them.
            if start == .cinema {
                try db.execute(sql: "INSERT OR REPLACE INTO app_settings (key, value) VALUES (?, ?)",
                               arguments: [SettingsKeys.autoOpenCinema, "1"])
            } else {
                try db.execute(sql: "DELETE FROM app_settings WHERE key = ?",
                               arguments: [SettingsKeys.autoOpenCinema])
            }
            if start == .smartRoom || start == .savedRoom {
                try db.execute(sql: "INSERT OR REPLACE INTO app_settings (key, value) VALUES (?, ?)",
                               arguments: [SettingsKeys.autoSuggestEnvironmentByGenre, start == .smartRoom ? "1" : "0"])
            }
            if start == .smartRoom {
                // An explicit Smart Room choice re-enables suggestions after
                // the viewer previously cleared the saved room. Keep the asset itself.
                try db.execute(sql: "DELETE FROM app_settings WHERE key = ?",
                               arguments: [SettingsKeys.activeEnvironmentSelectionCleared])
            }
            return try Self.environmentPlaybackDefaults(in: db)
        }
    }

    private static func environmentPlaybackDefaults(in db: Database) throws -> EnvironmentPlaybackDefaults {
        func setting(_ key: String) throws -> String? {
            try String.fetchOne(db, sql: "SELECT value FROM app_settings WHERE key = ?", arguments: [key])
        }
        return try EnvironmentPlaybackDefaults(autoOpen: setting(SettingsKeys.autoOpenEnvironment),
                                               suggestByGenre: setting(SettingsKeys.autoSuggestEnvironmentByGenre),
                                               cleared: setting(SettingsKeys.activeEnvironmentSelectionCleared),
                                               cinema: setting(SettingsKeys.autoOpenCinema))
    }

    func subtitleTextAppearanceSettings() async throws -> SubtitleTextAppearance {
        let keys = SubtitleTextAppearance.default.storageValues.keys.sorted()
        return try await dbPool.read { db in
            let rows = try Row.fetchAll(db, sql: "SELECT key, value FROM app_settings WHERE key IN (?, ?)",
                                       arguments: StatementArguments(keys))
            return SubtitleTextAppearance(storage: Dictionary(uniqueKeysWithValues:
                rows.map { row in (row["key"] as String, row["value"] as String) }))
        }
    }

    func playerTrackPreferenceSettings(titleKey: String?) async throws -> [String: String] {
        let key = titleKey.flatMap { PlayerTitlePreferences.isStorageKey($0) ? $0 : nil }
        return try await dbPool.read { db in
            let query = "SELECT key, value FROM app_settings WHERE key IN (?, ?, ?, ?, ?)"
            var arguments: StatementArguments = [SettingsKeys.audioLanguage, SettingsKeys.subtitleLanguage,
                SettingsKeys.defaultPlaybackSpeed, SettingsKeys.startSubtitlesOff, SettingsKeys.rememberTitleChoices]
            let rows: [Row]
            if let key {
                arguments += [key, SettingsKeys.guestModeEnabled, SettingsKeys.rememberTitleChoices]
                // Don't fetch the personal row for guests or when memory is off.
                rows = try Row.fetchAll(db, sql: query + """
                     OR (key = ? AND NOT EXISTS (
                        SELECT 1 FROM app_settings
                        WHERE (key = ? AND LOWER(value) IN ('1', 'true'))
                           OR (key = ? AND LOWER(value) NOT IN ('1', 'true'))
                     ))
                    """, arguments: arguments)
            } else {
                rows = try Row.fetchAll(db, sql: query, arguments: arguments)
            }
            return Dictionary(uniqueKeysWithValues: rows.map { ($0["key"] as String, $0["value"] as String) })
        }
    }

    func savePlayerTitleChoices(_ preferences: PlayerTitlePreferences, key: String) async throws {
        guard PlayerTitlePreferences.isStorageKey(key) else { return }
        // Check at commit, not just on entry: a delayed player write must not
        // overwrite an old choice after the viewer turns remembering off.
        try await dbPool.write { db in
            guard try !Self.guestModeIsEnabled(in: db) else { return }
            let memory = try String.fetchOne(db, sql: "SELECT value FROM app_settings WHERE key = ?",
                                             arguments: [SettingsKeys.rememberTitleChoices])
            guard memory == nil || memory == "1" || memory?.lowercased() == "true" else { return }
            if let encoded = preferences.encoded {
                try db.execute(sql: "INSERT OR REPLACE INTO app_settings (key, value) VALUES (?, ?)",
                               arguments: [key, encoded])
            } else if preferences == .empty {
                try db.execute(sql: "DELETE FROM app_settings WHERE key = ?", arguments: [key])
            }
        }
    }

    func saveSubtitleTextAppearanceSettings(_ appearance: SubtitleTextAppearance) async throws {
        let values = appearance.storageValues
        try await dbPool.write { db in
            for (key, value) in values.sorted(by: { $0.key < $1.key }) {
                try db.execute(sql: "INSERT OR REPLACE INTO app_settings (key, value) VALUES (?, ?)",
                               arguments: [key, value])
            }
        }
    }

    func sourceFilterSettings(includingRanking: Bool = false, includingPlaybackMode: Bool = false) async throws -> [String: String] {
        let rankingKeys = [SettingsKeys.preferredQuality, SettingsKeys.preferCachedStreams,
                           SettingsKeys.preferAtmosAudio, SettingsKeys.preferredHDRFormat]
        var requested = Array(SourceFilterOptions.default.storageValues.keys)
        if includingRanking { requested += rankingKeys }
        if includingPlaybackMode { requested.append(SettingsKeys.playerPlaybackMode) }
        let keys = requested.sorted()
        return try await dbPool.read { db in
            let placeholders = Array(repeating: "?", count: keys.count).joined(separator: ",")
            let rows = try Row.fetchAll(db, sql: "SELECT key, value FROM app_settings WHERE key IN (\(placeholders))",
                                        arguments: StatementArguments(keys))
            return Dictionary(uniqueKeysWithValues: rows.map { row in (row["key"] as String, row["value"] as String) })
        }
    }

    func readSetupPlaybackDefaults() async throws -> SetupPlaybackDefaults {
        try await dbPool.read { db in
            let rows = try Row.fetchAll(db, sql: "SELECT key, value FROM app_settings WHERE key IN (?, ?, ?)",
                arguments: [SettingsKeys.preferredQuality, SettingsKeys.sourceFilterPreset, SettingsKeys.subtitleLanguage])
            let values = Dictionary(uniqueKeysWithValues: rows.map { ($0["key"] as String, $0["value"] as String) })
            return SetupPlaybackDefaults(quality: values[SettingsKeys.preferredQuality].flatMap(VideoQuality.init(rawValue:)) ?? .hd1080p,
                sourcePreset: values[SettingsKeys.sourceFilterPreset].flatMap(SourceFilterPreset.init(rawValue:)) ?? .balanced,
                subtitleLanguages: values[SettingsKeys.subtitleLanguage])
        }
    }

    func applySetupPlaybackDefaults(_ edits: SetupPlaybackDefaults.Edits) async throws {
        try await dbPool.write { db in
            let values = [
                (SettingsKeys.preferredQuality, edits.quality?.rawValue),
                (SettingsKeys.sourceFilterPreset, edits.sourcePreset?.rawValue),
                (SettingsKeys.subtitleLanguage, edits.subtitleLanguage)
            ]
            for (key, value) in values {
                guard let value else { continue }
                try db.execute(sql: "INSERT OR REPLACE INTO app_settings (key, value) VALUES (?, ?)",
                               arguments: [key, value])
            }
        }
    }

    func automaticEpisodeAdvanceSettings() async throws -> [String: String] {
        try await dbPool.read { db in
            let rows = try Row.fetchAll(db, sql: "SELECT key, value FROM app_settings WHERE key IN (?, ?)",
                arguments: [SettingsKeys.autoPlayNext, SettingsKeys.dataSaverEnabled])
            return Dictionary(uniqueKeysWithValues: rows.map { row in (row["key"] as String, row["value"] as String) })
        }
    }

    func saveSourceFilterSettings(_ options: SourceFilterOptions) async throws {
        let values = options.storageValues
        try await dbPool.write { db in
            for (key, value) in values {
                try db.execute(sql: "INSERT OR REPLACE INTO app_settings (key, value) VALUES (?, ?)", arguments: [key, value])
            }
        }
    }

    func setSetting(key: String, value: String?) async throws {
        try await dbPool.write { db in
            if let value {
                try db.execute(sql: "INSERT OR REPLACE INTO app_settings (key, value) VALUES (?, ?)", arguments: [key, value])
            } else {
                try db.execute(sql: "DELETE FROM app_settings WHERE key = ?", arguments: [key])
            }
        }
    }

    func getSetting(key: String) async throws -> String? {
        try await dbPool.read { db in
            try String.fetchOne(db, sql: "SELECT value FROM app_settings WHERE key = ?", arguments: [key])
        }
    }

    // MARK: - Series browsing continuity

    func saveSeriesViewingPosition(_ position: SeriesViewingPosition, mediaId: String,
                                   scope: SeriesGuideScope = .device) async throws {
        guard position.isValid, !mediaId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let encoded = String(decoding: try JSONEncoder().encode(position), as: UTF8.self)
        try await dbPool.write { db in
            guard let storage = try Self.seriesPositionKeys(in: db, scope: scope) else { return }
            if scope == .device, try Self.playbackTrackingAuthority(in: db) == nil { return }
            let canonicalID = try Self.canonicalMediaID(in: db, for: mediaId, typeHint: .series)
            let ids = try Self.mediaIDLookupCandidates(in: db, for: canonicalID)
            let overallPositions = try Self.readSeriesPositions(in: db, keys: ids.map(storage.title))
            let previous = overallPositions.first

            func rememberEpisode(_ choice: SeriesViewingPosition) throws {
                guard choice.episodeNumber != nil else { return }
                // A legacy overall bookmark can be the latest known episode
                // for this season even before its dedicated key exists.
                if let overallEpisode = overallPositions.first(where: {
                    $0.seasonNumber == choice.seasonNumber && $0.episodeNumber != nil
                }), overallEpisode != choice, overallEpisode.updatedAt >= choice.updatedAt { return }
                let keys = ids.map { storage.episode($0, season: choice.seasonNumber) }
                let existing = try Self.readSeriesPositions(in: db, keys: keys)
                    .first { $0.seasonNumber == choice.seasonNumber && $0.episodeNumber != nil }
                // A tie cannot prove a new choice; keep the one already stored.
                if let existing, existing.updatedAt >= choice.updatedAt { return }
                try db.execute(sql: "INSERT OR REPLACE INTO app_settings (key, value) VALUES (?, ?)",
                    arguments: [storage.episode(canonicalID, season: choice.seasonNumber),
                                String(decoding: try JSONEncoder().encode(choice), as: UTF8.self)])
            }
            // A late save cannot move the viewer back to an old season, but
            // it can still be the newest episode choice within that season.
            if let previous, previous.updatedAt >= position.updatedAt {
                try rememberEpisode(position)
                return
            }
            // Preserve a legacy episode even when the very next action is
            // opening another season. Both bookmarks advance atomically.
            if let previous, previous.seasonNumber != position.seasonNumber || position.episodeNumber == nil {
                try rememberEpisode(previous)
            }
            try rememberEpisode(position)
            try db.execute(sql: "INSERT OR REPLACE INTO app_settings (key, value) VALUES (?, ?)",
                           arguments: [storage.title(canonicalID), encoded])
        }
    }

    func fetchSeriesViewingPosition(mediaId: String, scope: SeriesGuideScope = .device) async throws -> SeriesViewingPosition? {
        try await dbPool.read { db in
            guard let storage = try Self.seriesPositionKeys(in: db, scope: scope) else { return nil }
            let ids = try Self.mediaIDLookupCandidates(in: db, for: mediaId)
            return try Self.readSeriesPositions(in: db, keys: ids.map(storage.title)).first
        }
    }

    func fetchSeriesEpisodeSelection(mediaId: String, season: Int,
                                     scope: SeriesGuideScope = .device) async throws -> SeriesViewingPosition? {
        guard (0...9_999).contains(season),
              let scopedID = Self.scopedDownloadMediaID(mediaId, type: .series) else { return nil }
        return try await dbPool.read { db in
            guard let storage = try Self.seriesPositionKeys(in: db, scope: scope) else { return nil }
            let ids = try Self.mediaIDLookupCandidates(in: db, for: scopedID)
            let keys = ids.map { storage.episode($0, season: season) } + ids.map(storage.title)
            return try Self.readSeriesPositions(in: db, keys: keys)
                .first { $0.seasonNumber == season && $0.episodeNumber != nil }
        }
    }

    private struct SeriesPositionKeys {
        let prefix: String
        func title(_ id: String) -> String { "\(prefix)series.viewingPosition.v1.\(id)" }
        func episode(_ id: String, season: Int) -> String { "\(prefix)series.episodeSelectionBySeason.v1.\(id).\(season)" }
    }

    private static func seriesPositionKeys(in db: Database, scope: SeriesGuideScope) throws -> SeriesPositionKeys? {
        switch scope {
        case .device: return SeriesPositionKeys(prefix: "")
        case .unavailable: return nil
        case .profile(let viewer):
            guard try playbackTrackingAuthority(in: db) == viewer.privacy else { return nil }
            return SeriesPositionKeys(prefix: "yawf.\(viewer.storageID).")
        }
    }

    private static func readSeriesPositions(in db: Database, keys: [String]) throws -> [SeriesViewingPosition] {
        let decoder = JSONDecoder()
        return try keys.compactMap { key -> SeriesViewingPosition? in
            guard let value = try String.fetchOne(db, sql: "SELECT value FROM app_settings WHERE key = ?", arguments: [key]),
                  let position = try? decoder.decode(SeriesViewingPosition.self, from: Data(value.utf8)), position.isValid
            else { return nil }
            return position
        }.sorted { $0.updatedAt > $1.updatedAt }
    }

    // MARK: - Episodes

    func saveEpisodes(_ episodes: [Episode]) async throws {
        try await dbPool.write { db in
            for episode in episodes {
                var normalized = episode
                normalized.mediaId = try Self.canonicalMediaID(
                    in: db,
                    for: normalized.mediaId,
                    typeHint: .series
                )
                normalized.id = Self.canonicalEpisodeID(normalized.id) ?? normalized.id
                try normalized.save(db)
            }
        }
    }

    func fetchEpisodes(mediaId: String, season: Int) async throws -> [Episode] {
        try await dbPool.read { db in
            let mediaIDCandidates = try Self.mediaIDLookupCandidates(in: db, for: mediaId)
            guard !mediaIDCandidates.isEmpty else { return [] }

            let episodes = try Episode
                .filter(mediaIDCandidates.contains(Episode.Columns.mediaId))
                .filter(Episode.Columns.seasonNumber == season)
                .order(Episode.Columns.episodeNumber.asc, Column.rowID.desc)
                .fetchAll(db)
            return Self.deduplicatedEpisodesForAliasLookup(
                episodes,
                requestedMediaId: mediaId
            )
        }
    }

    /// Metadata for a direct episode search, without reading a full season
    /// or inspecting viewing history.
    func cachedEpisodeForSearch(mediaID: String, coordinate: EpisodePlaybackCoordinate) async throws -> Episode? {
        guard let scopedID = Self.scopedDownloadMediaID(mediaID, type: .series) else { return nil }
        return try await dbPool.read { db in
            let aliases = try Self.mediaIDLookupCandidates(in: db, for: scopedID)
            let rows = try Episode.filter(aliases.contains(Episode.Columns.mediaId))
                .filter(Episode.Columns.seasonNumber == coordinate.season)
                .filter(Episode.Columns.episodeNumber == coordinate.episode)
                .order(Column.rowID.desc).fetchAll(db)
            let approved = rows.filter {
                (EpisodePlaybackCoordinate(episodeID: $0.id).map { $0 == coordinate } ?? true)
            }
            func preferred(_ matches: [Episode]) -> Episode? {
                Self.deduplicatedEpisodesForAliasLookup(matches, requestedMediaId: scopedID).first
            }
            guard var selected = preferred(approved.filter { $0.stillURL != nil }) ?? preferred(approved) else { return nil }
            if PlayerEpisodeDisplayPolicy.normalized(selected.title) == nil {
                selected.title = preferred(approved.filter { PlayerEpisodeDisplayPolicy.normalized($0.title) != nil })?.title
            }
            return selected
        }
    }

    /// OMDb episode IDs are opaque IMDb IDs. Match the stored ID to its local
    /// catalog row, and require the row to belong to the recorded series.
    func fetchCachedEpisode(mediaId: String, episodeId: String?) async throws -> Episode? {
        guard let id = Self.canonicalEpisodeID(episodeId) else { return nil }
        return try await dbPool.read { db in
            guard let episode = try Episode.fetchOne(db, key: id) else { return nil }
            let aliases = try Self.mediaIDLookupCandidates(in: db, for: mediaId)
            return aliases.contains(episode.mediaId) ? episode : nil
        }
    }

    func cachedEpisodesForWatchHistory(_ records: [WatchHistory], includeCoordinateIDs: Bool = false) async throws -> [String: Episode] {
        let requests = Self.historyEpisodeLookups(records, includeCoordinateIDs: includeCoordinateIDs)
        guard !requests.isEmpty else { return [:] }
        return try await dbPool.read { db in
            try Self.readHistoryEpisodes(requests, in: db)
        }
    }

    static func readOpaqueHistoryEpisodes(_ records: [WatchHistory], in db: Database) throws -> [String: Episode] {
        try readHistoryEpisodes(historyEpisodeLookups(records, includeCoordinateIDs: false), in: db)
    }

    private struct HistoryEpisodeLookup: Sendable {
        let historyID: String
        let mediaID: String
        let episodeID: String
        let requiredCoordinate: (season: Int, episode: Int)?
    }

    private static func historyEpisodeLookups(_ records: [WatchHistory], includeCoordinateIDs: Bool) -> [HistoryEpisodeLookup] {
        records.compactMap { record in
            guard let id = Self.canonicalEpisodeID(record.episodeId), !id.isEmpty else { return nil }
            let coordinate = TraktEpisodeIdentifierPolicy.seasonEpisode(from: id)
            guard includeCoordinateIDs || coordinate == nil else { return nil }
            return HistoryEpisodeLookup(historyID: record.id, mediaID: record.mediaId, episodeID: id,
                requiredCoordinate: coordinate)
        }
    }

    private static func readHistoryEpisodes(_ requests: [HistoryEpisodeLookup], in db: Database) throws -> [String: Episode] {
        guard !requests.isEmpty else { return [:] }
        let stored = try readHistoryIdentityBatches(Set(requests.map(\.episodeID))) {
            try Episode.filter($0.contains(Episode.Columns.id)).fetchAll(db)
        }
        let byID = Dictionary(uniqueKeysWithValues: stored.map { ($0.id, $0) })
        let matched = requests.compactMap { request -> (HistoryEpisodeLookup, Episode)? in
            guard let episode = byID[request.episodeID] else { return nil }
            if let coordinate = request.requiredCoordinate,
               (episode.seasonNumber != coordinate.season || episode.episodeNumber != coordinate.episode) {
                return nil
            }
            return (request, episode)
        }
        let aliases = try historyEpisodeMediaAliases(for: Set(matched.map(\.0.mediaID)), in: db)
        var result: [String: Episode] = [:]
        for (request, episode) in matched where aliases[request.mediaID]?.contains(episode.mediaId) == true {
            result[request.historyID] = episode
        }
        return result
    }

    private static func historyEpisodeMediaAliases(for mediaIDs: Set<String>, in db: Database) throws -> [String: Set<String>] {
        typealias Alias = TasteRatingLookupPolicy.Alias
        let seeds = mediaIDs.map { id in
            let candidates = mediaIDLookupCandidates(for: id)
            let imdbIDs = Set(candidates.compactMap { IMDbIdentifierPolicy.appScopedID(in: $0) })
            let matchingIDs = imdbIDs.reduce(into: candidates) { ids, imdbID in
                ids.formUnion(mediaIDLookupCandidates(for: imdbID))
            }
            let tmdbIDs = Set(candidates.compactMap { MetadataProviderIdentifierPolicy.tmdbID(from: $0) })
            return (id: id, candidates: candidates, matchingIDs: matchingIDs, tmdbIDs: tmdbIDs)
        }
        let matchingIDs = seeds.reduce(into: Set<String>()) { $0.formUnion($1.matchingIDs) }
        let tmdbIDs = seeds.reduce(into: Set<Int>()) { $0.formUnion($1.tmdbIDs) }
        let direct = try readHistoryIdentityBatches(matchingIDs) {
            try Alias.filter($0.contains(MediaItem.Columns.id)).fetchAll(db)
        }
        let numeric = try readHistoryIdentityBatches(tmdbIDs) {
            try Alias.filter($0.contains(MediaItem.Columns.tmdbId)).fetchAll(db)
        }
        let byID = Dictionary(uniqueKeysWithValues: direct.map { ($0.id, $0) })
        let byTMDB = Dictionary(grouping: numeric, by: \.tmdbId)
        var result: [String: Set<String>] = [:]
        for seed in seeds {
            try Task.checkCancellation()
            let requestedType = mediaTypeHint(from: seed.id)
            var aliases = seed.candidates
            let linked = seed.matchingIDs.compactMap { byID[$0] } + seed.tmdbIDs.flatMap { byTMDB[$0] ?? [] }
            for item in linked where requestedType == nil || item.type == requestedType {
                addMediaAliases(to: &aliases, id: item.id, type: item.type, tmdbID: item.tmdbId, requestedType: requestedType)
            }
            result[seed.id] = aliases
        }
        return result
    }

    private static func readHistoryIdentityBatches<Key: Hashable, Row>(_ keys: Set<Key>,
                                                                       read: ([Key]) throws -> [Row]) throws -> [Row] {
        let keys = Array(keys)
        let batchSize = 256
        return try stride(from: 0, to: keys.count, by: batchSize).flatMap { offset in
            try Task.checkCancellation()
            return try read(Array(keys[offset..<min(offset + batchSize, keys.count)]))
        }
    }

    // MARK: - Taste Profile

    func saveUserTasteProfile(_ profile: UserTasteProfile) async throws {
        try await dbPool.write { db in try profile.save(db) }
    }

    func fetchUserTasteProfile(userId: String = "default") async throws -> UserTasteProfile? {
        try await dbPool.read { db in try UserTasteProfile.fetchOne(db, key: userId) }
    }

    func saveTasteEvent(_ event: TasteEvent) async throws {
        try await dbPool.write { db in
            var normalized = event
            if let mediaId = normalized.mediaId {
                normalized.mediaId = try Self.canonicalMediaID(in: db, for: mediaId)
            }
            normalized.episodeId = Self.canonicalEpisodeID(normalized.episodeId)
            try normalized.save(db)
        }
        _ = try await applyTasteEventsRetentionPolicy(userId: event.userId)
    }

    func replaceTasteRating(_ event: TasteEvent, aliasMediaIds: [String] = [],
                            expectation: TasteRatingExpectation = .unconditional) async throws {
        try await dbPool.write { db in
            if let mediaID = event.mediaId {
                try Self.checkTasteRatingExpectation(expectation, in: db, mediaID: mediaID, userID: event.userId)
            }
            var normalizedEvent = event
            if let mediaId = normalizedEvent.mediaId {
                normalizedEvent.mediaId = try Self.canonicalMediaID(in: db, for: mediaId)
            }
            normalizedEvent.episodeId = Self.canonicalEpisodeID(normalizedEvent.episodeId)

            let mediaIds = ([normalizedEvent.mediaId, event.mediaId] + aliasMediaIds.map(Optional.some))
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            var deletedAliasMediaIds = Set<String>()
            for mediaId in mediaIds where deletedAliasMediaIds.insert(mediaId).inserted {
                _ = try Self.deleteTasteRatings(in: db, mediaId: mediaId, userId: normalizedEvent.userId)
            }
            try normalizedEvent.save(db)
            _ = try Self.applyTasteEventsRetentionPolicy(in: db, userId: event.userId)
        }
    }

    @discardableResult
    func applyTasteEventsRetentionPolicy(
        userId: String = "default",
        maxEntries: Int = DatabaseManager.tasteEventsRetentionCap,
        ttl: TimeInterval = DatabaseManager.tasteEventsRetentionTTL,
        now: Date = Date()
    ) async throws -> Int {
        try await dbPool.write { db in
            try Self.applyTasteEventsRetentionPolicy(
                in: db,
                userId: userId,
                maxEntries: maxEntries,
                ttl: ttl,
                now: now
            )
        }
    }

    @discardableResult
    static func applyTasteEventsRetentionPolicy(
        in db: Database,
        userId: String = "default",
        maxEntries: Int = DatabaseManager.tasteEventsRetentionCap,
        ttl: TimeInterval = DatabaseManager.tasteEventsRetentionTTL,
        now: Date = Date()
    ) throws -> Int {
        let effectiveMaxEntries = max(maxEntries, 0)
        let effectiveTTL = max(ttl, 0)
        let cutoffDate = now.addingTimeInterval(-effectiveTTL)

        let beforeCount = try Int.fetchOne(
            db,
            sql: "SELECT COUNT(*) FROM taste_events WHERE userId = ?",
            arguments: [userId]
        ) ?? 0

        try db.execute(
            sql: """
            DELETE FROM taste_events
            WHERE userId = ? AND createdAt < ?
            """,
            arguments: [userId, cutoffDate]
        )

        try db.execute(
            sql: """
            DELETE FROM taste_events
            WHERE userId = ?
              AND id IN (
                SELECT id
                FROM taste_events
                WHERE userId = ?
                ORDER BY createdAt DESC, id DESC
                LIMIT -1 OFFSET ?
              )
            """,
            arguments: [userId, userId, effectiveMaxEntries]
        )

        let afterCount = try Int.fetchOne(
            db,
            sql: "SELECT COUNT(*) FROM taste_events WHERE userId = ?",
            arguments: [userId]
        ) ?? 0
        return max(beforeCount - afterCount, 0)
    }

    func fetchTasteEvents(
        userId: String = "default",
        eventType: TasteEvent.EventType? = nil,
        limit: Int = 200,
        offset: Int = 0
    ) async throws -> [TasteEvent] {
        try await dbPool.read { db in
            let effectiveLimit = max(limit, 0)
            let effectiveOffset = max(offset, 0)
            var request = TasteEvent
                .filter(TasteEvent.Columns.userId == userId)
                .order(TasteEvent.Columns.createdAt.desc)
                .limit(effectiveLimit, offset: effectiveOffset)
            if let eventType {
                request = request.filter(TasteEvent.Columns.eventType == eventType.rawValue)
            }
            return try request.fetchAll(db)
        }
    }

    func fetchLatestTasteRating(
        mediaId: String,
        userId: String = "default"
    ) async throws -> TasteEvent? {
        try await dbPool.read { db in
            try Self.fetchLatestTasteRating(in: db, mediaId: mediaId, userId: userId)
        }
    }

    func deleteLatestTasteRating(
        mediaId: String,
        userId: String = "default"
    ) async throws {
        try await dbPool.write { db in
            let canonicalMediaId = try Self.canonicalMediaID(in: db, for: mediaId)
            if let event = try Self.fetchLatestTasteRating(in: db, mediaId: mediaId, userId: userId) {
                try event.delete(db)
                let tombstone = TasteEvent(
                    userId: userId,
                    mediaId: canonicalMediaId,
                    eventType: .removed,
                    signalStrength: 0,
                    source: .manual,
                    metadata: [
                        TasteEventSyncTombstone.metadataKey: TasteEventSyncTombstone.rating,
                    ]
                )
                try tombstone.save(db)
            }
        }
        _ = try await applyTasteEventsRetentionPolicy(userId: userId)
    }

    @discardableResult
    func deleteTasteRatings(
        mediaId: String,
        userId: String = "default",
        expectation: TasteRatingExpectation = .unconditional
    ) async throws -> Int {
        try await dbPool.write { db in
            try Self.checkTasteRatingExpectation(expectation, in: db, mediaID: mediaId, userID: userId)
            let canonicalMediaId = try Self.canonicalMediaID(in: db, for: mediaId)
            let deletedCount = try Self.deleteTasteRatings(in: db, mediaId: mediaId, userId: userId)
            let tombstone = TasteEvent(
                userId: userId,
                mediaId: canonicalMediaId,
                eventType: .removed,
                signalStrength: 0,
                source: .manual,
                metadata: [
                    TasteEventSyncTombstone.metadataKey: TasteEventSyncTombstone.rating,
                ]
            )
            try tombstone.save(db)
            _ = try Self.applyTasteEventsRetentionPolicy(in: db, userId: userId)
            return deletedCount
        }
    }

    private static func checkTasteRatingExpectation(_ expectation: TasteRatingExpectation,
        in db: Database, mediaID: String, userID: String) throws {
        guard case .matchingEvent(let id) = expectation else { return }
        let current = try Self.fetchLatestTasteRating(in: db, mediaId: mediaID, userId: userID)
        guard current?.id == id else { throw TasteRatingWriteError.savedRatingChanged }
    }

    func fetchLatestSyncTombstone(
        mediaId: String,
        collection: String,
        userId: String = "default"
    ) async throws -> TasteEvent? {
        try await dbPool.read { db in
            let mediaIDCandidates = try Self.mediaIDLookupCandidates(in: db, for: mediaId)
            let requestedIMDbID = IMDbIdentifierPolicy.appScopedID(in: mediaId)
            let requestedType = Self.mediaTypeHint(from: mediaId)
            let candidates = try TasteEvent
                .filter(TasteEvent.Columns.userId == userId)
                .filter(TasteEvent.Columns.eventType == TasteEvent.EventType.removed.rawValue)
                .order(TasteEvent.Columns.createdAt.desc, TasteEvent.Columns.id.desc)
                .fetchAll(db)

            return candidates.first { event in
                TasteEventSyncTombstone.matches(event, collection: collection)
                    && Self.tasteRatingMatchesMediaIdentity(
                        event,
                        requestedMediaId: mediaId,
                        mediaIDCandidates: mediaIDCandidates,
                        requestedIMDbID: requestedIMDbID,
                        requestedType: requestedType
                    )
            }
        }
    }

    @discardableResult
    private static func deleteTasteRatings(
        in db: Database,
        mediaId: String,
        userId: String
    ) throws -> Int {
        let mediaIDCandidates = try mediaIDLookupCandidates(in: db, for: mediaId)
        let requestedIMDbID = IMDbIdentifierPolicy.appScopedID(in: mediaId)
        let requestedType = mediaTypeHint(from: mediaId)
        let candidates = try TasteEvent
            .filter(TasteEvent.Columns.userId == userId)
            .filter(TasteEvent.Columns.eventType == TasteEvent.EventType.rated.rawValue)
            .order(TasteEvent.Columns.createdAt.desc, TasteEvent.Columns.id.desc)
            .fetchAll(db)

        var deletedCount = 0
        for event in candidates where tasteRatingMatchesMediaIdentity(
            event,
            requestedMediaId: mediaId,
            mediaIDCandidates: mediaIDCandidates,
            requestedIMDbID: requestedIMDbID,
            requestedType: requestedType
        ) {
            try event.delete(db)
            deletedCount += 1
        }
        return deletedCount
    }

    private static func fetchLatestTasteRating(
        in db: Database,
        mediaId: String,
        userId: String
    ) throws -> TasteEvent? {
        let eventType = TasteEvent.EventType.rated.rawValue
        let mediaIDCandidates = try mediaIDLookupCandidates(in: db, for: mediaId)
        let requestedIMDbID = IMDbIdentifierPolicy.appScopedID(in: mediaId)
        let requestedType = mediaTypeHint(from: mediaId)
        let candidates = try TasteEvent
            .filter(TasteEvent.Columns.userId == userId)
            .filter(TasteEvent.Columns.eventType == eventType)
            .order(TasteEvent.Columns.createdAt.desc, TasteEvent.Columns.id.desc)
            .fetchAll(db)

        return candidates.first { event in
            tasteRatingMatchesMediaIdentity(
                event,
                requestedMediaId: mediaId,
                mediaIDCandidates: mediaIDCandidates,
                requestedIMDbID: requestedIMDbID,
                requestedType: requestedType
            )
        }
    }

    private static func tasteRatingMatchesMediaIdentity(
        _ event: TasteEvent,
        requestedMediaId: String,
        mediaIDCandidates: Set<String>,
        requestedIMDbID: String?,
        requestedType: MediaType?
    ) -> Bool {
        guard let candidateMediaID = event.mediaId else { return false }
        if let requestedType,
           let candidateType = mediaTypeHint(from: candidateMediaID),
           candidateType != requestedType {
            return false
        }
        if mediaIDCandidates.contains(candidateMediaID) {
            return true
        }
        guard let requestedIMDbID else {
            return candidateMediaID == requestedMediaId
        }
        guard IMDbIdentifierPolicy.appScopedID(in: candidateMediaID) == requestedIMDbID else {
            return false
        }
        return true
    }

    private static func fetchLatestExactTasteRating(
        in db: Database,
        mediaId: String,
        userId: String
    ) throws -> TasteEvent? {
        try TasteEvent
            .filter(TasteEvent.Columns.userId == userId)
            .filter(TasteEvent.Columns.eventType == TasteEvent.EventType.rated.rawValue)
            .filter(TasteEvent.Columns.mediaId == mediaId)
            .order(TasteEvent.Columns.createdAt.desc, TasteEvent.Columns.id.desc)
            .fetchOne(db)
    }

    // MARK: - AI Usage Log

    func saveAIUsageRecord(_ record: AIUsageRecord) async throws {
        try await dbPool.write { db in try record.save(db) }
    }

    func fetchAIUsageRecords(since: Date? = nil, limit: Int = 200) async throws -> [AIUsageRecord] {
        try await dbPool.read { db in
            var request = AIUsageRecord
                .order(AIUsageRecord.Columns.createdAt.desc)
                .limit(limit)
            if let since {
                request = request.filter(AIUsageRecord.Columns.createdAt >= since)
            }
            return try request.fetchAll(db)
        }
    }

    func fetchAIUsageSummary(since: Date? = nil) async throws -> AIUsageSummary {
        try await dbPool.read { db in
            var sql = """
                SELECT
                    COALESCE(SUM(inputTokens), 0) AS totalInput,
                    COALESCE(SUM(outputTokens), 0) AS totalOutput,
                    COALESCE(SUM(estimatedCostUSD), 0.0) AS totalCost,
                    COUNT(*) AS requestCount
                FROM ai_usage_log
                """
            var arguments: StatementArguments = []
            if let since {
                sql += " WHERE createdAt >= ?"
                arguments = [since]
            }

            let row = try Row.fetchOne(db, sql: sql, arguments: arguments)
            let totalInput: Int = row?["totalInput"] ?? 0
            let totalOutput: Int = row?["totalOutput"] ?? 0
            let totalCost: Double = row?["totalCost"] ?? 0
            let requestCount: Int = row?["requestCount"] ?? 0

            // Provider breakdown
            var breakdownSQL = """
                SELECT provider,
                    COALESCE(SUM(inputTokens), 0) AS provInput,
                    COALESCE(SUM(outputTokens), 0) AS provOutput,
                    COALESCE(SUM(estimatedCostUSD), 0.0) AS provCost,
                    COUNT(*) AS provCount
                FROM ai_usage_log
                """
            var breakdownArgs: StatementArguments = []
            if let since {
                breakdownSQL += " WHERE createdAt >= ?"
                breakdownArgs = [since]
            }
            breakdownSQL += " GROUP BY provider"

            let rows = try Row.fetchAll(db, sql: breakdownSQL, arguments: breakdownArgs)
            var byProvider: [AIProviderKind: ProviderUsage] = [:]
            for provRow in rows {
                let providerRaw: String = provRow["provider"]
                guard let providerKind = AIProviderKind(rawValue: providerRaw) else { continue }
                byProvider[providerKind] = ProviderUsage(
                    inputTokens: provRow["provInput"],
                    outputTokens: provRow["provOutput"],
                    costUSD: provRow["provCost"],
                    requestCount: provRow["provCount"]
                )
            }

            return AIUsageSummary(
                totalInputTokens: totalInput,
                totalOutputTokens: totalOutput,
                totalCostUSD: totalCost,
                byProvider: byProvider,
                requestCount: requestCount
            )
        }
    }

    func deleteAllAIUsageRecords() async throws {
        try await dbPool.write { db in
            try db.execute(sql: "DELETE FROM ai_usage_log")
        }
    }

    // MARK: - AI Context Snapshots

    func saveContextSnapshot(_ snapshot: AIContextSnapshot) async throws {
        try await dbPool.write { db in
            // Only keep one row — delete any existing before inserting
            try db.execute(sql: "DELETE FROM ai_context_snapshots")
            try snapshot.save(db)
        }
    }

    func fetchLatestContextSnapshot() async throws -> AIContextSnapshot? {
        try await dbPool.read { db in
            try AIContextSnapshot
                .order(AIContextSnapshot.Columns.createdAt.desc)
                .fetchOne(db)
        }
    }

    func deleteContextSnapshots() async throws {
        try await dbPool.write { db in
            try db.execute(sql: "DELETE FROM ai_context_snapshots")
        }
    }

    // MARK: - Local Models

    func fetchLocalModels() async throws -> [LocalModelDescriptor] {
        try await dbPool.read { db in
            try LocalModelDescriptor.order(Column("isDefault").desc, Column("displayName")).fetchAll(db)
        }
    }

    func fetchDownloadedLocalModels() async throws -> [LocalModelDescriptor] {
        try await dbPool.read { db in
            try LocalModelDescriptor
                .filter(Column("status") == LocalModelStatus.downloaded.rawValue)
                .order(Column("isDefault").desc, Column("displayName"))
                .fetchAll(db)
        }
    }

    func fetchLocalModel(id: String) async throws -> LocalModelDescriptor? {
        try await dbPool.read { db in try LocalModelDescriptor.fetchOne(db, key: id) }
    }

    func saveLocalModel(_ model: LocalModelDescriptor) async throws {
        try await dbPool.write { db in try model.save(db) }
    }

    func deleteLocalModel(id: String) async throws {
        try await dbPool.write { db in
            try db.execute(sql: "DELETE FROM local_models WHERE id = ?", arguments: [id])
        }
    }

    func updateLocalModelStatus(
        id: String,
        status: LocalModelStatus,
        localPath: String? = nil,
        errorMessage: String? = nil
    ) async throws {
        try await dbPool.write { db in
            guard var model = try LocalModelDescriptor.fetchOne(db, key: id) else { return }
            guard LocalModelDescriptor.canTransition(from: model.status, to: status) else { return }
            model.status = status
            if let localPath { model.localPath = localPath }
            model.updatedAt = Date()
            try model.update(db)
        }
    }

    func updateLocalModelRevision(id: String, revision: String) async throws {
        try await dbPool.write { db in
            guard var model = try LocalModelDescriptor.fetchOne(db, key: id) else { return }
            model.revision = revision
            model.updatedAt = Date()
            try model.update(db)
        }
    }

    func updateLocalModelProgress(id: String, progress: Double, downloadedBytes: Int64, totalBytes: Int64) async throws {
        try await dbPool.write { db in
            try db.execute(
                // MAX(...) keeps progress monotonic: download ticks fire from unordered detached
                // Tasks, so an out-of-order write must not regress the displayed percentage.
                // A genuine restart resets progress to 0 via updateStatus(.downloading), a
                // separate statement, so this never blocks a real reset.
                sql: """
                    UPDATE local_models
                    SET downloadProgress = MAX(downloadProgress, ?), downloadedBytes = MAX(downloadedBytes, ?), totalBytes = ?, lastProgressAt = ?, updatedAt = ?
                    WHERE id = ?
                    """,
                arguments: [progress, downloadedBytes, totalBytes, Date(), Date(), id]
            )
        }
    }

    /// Deletes all user data from every table. Used by the "Reset All Data" flow.
    func resetAllData() async throws {
        libraryReturns.databaseDidChange()
        try await dbPool.write { db in
            let tables = [
                "source_places",
                "media_sources",
                "local_models",
                "ai_context_snapshots",
                "ai_usage_log",
                "environment_assets",
                "saved_download_subtitles",
                "download_tasks",
                "app_settings",
                "taste_events",
                "user_taste_profiles",
                "indexer_configs",
                "debrid_configs",
                "trakt_list_mappings",
                "library_folders",
                "user_library",
                "continue_watching_removals",
                "watch_history",
                "episodes",
                "media_cache",
                // Forensic fold history maps media IDs to watch/library/taste
                // activity — it must not survive "Reset All Data".
                "identity_fold_log",
            ]
            for table in tables {
                if try db.tableExists(table) {
                    try db.execute(sql: "DELETE FROM \(table)")
                }
            }
        }
        // The transactional table wipe above is the reset commit point. WAL
        // truncation and VACUUM are maintenance only; reporting their failure as
        // a failed reset would be false because user rows are already gone and
        // cannot be rolled back at that point.
        do {
            try await dbPool.barrierWriteWithoutTransaction { db in
                try db.execute(sql: "PRAGMA wal_checkpoint(TRUNCATE)")
                try db.execute(sql: "VACUUM")
            }
        } catch {
            Self.logger.warning("Post-reset database compaction was deferred: \(error.localizedDescription, privacy: .private(mask: .hash))")
        }
        lastRetentionSweepDate = nil
    }

    private static func ensureSystemLibraryFolders(in db: Database) throws {
        for listType in UserLibraryEntry.ListType.allCases {
            let folderID = LibraryFolder.systemFolderID(for: listType)
            let existing = try LibraryFolder.fetchOne(db, key: folderID)
            if existing != nil {
                continue
            }

            let folder = LibraryFolder(
                id: folderID,
                name: LibraryFolder.systemFolderName(for: listType),
                parentId: nil,
                listType: listType,
                folderKind: .systemRoot,
                isSystem: true,
                createdAt: Date(),
                updatedAt: Date()
            )
            try folder.save(db)
        }
    }

    private static func normalizedTitleEquivalenceKey(_ title: String) -> String {
        let folded = title
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()

        var normalized = ""
        normalized.reserveCapacity(folded.count)
        var lastWasSeparator = false

        for scalar in folded.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                normalized.unicodeScalars.append(scalar)
                lastWasSeparator = false
            } else if !lastWasSeparator {
                normalized.append(" ")
                lastWasSeparator = true
            }
        }

        return normalized.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private extension String {
    var nonEmpty: String? {
        isEmpty ? nil : self
    }
}

private struct DatabaseError: LocalizedError, Sendable {
    let message: String

    var errorDescription: String? { message }
}
