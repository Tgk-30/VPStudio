import Foundation
import GRDB

struct LibraryHistoryCursor: Equatable, Sendable {
    // Preserve the exact SQLite timestamp for the next boundary. A decoded
    // Date can round/reformat a timestamp, especially on imported rows.
    let watchedAt: DatabaseValue
    let id: String
}

struct LibraryHistoryBatch: Sendable {
    struct Entry: Sendable {
        let record: WatchHistory
        let cursor: LibraryHistoryCursor
    }

    let entries: [Entry]
    let metadata: [String: MediaItem]
    let episodes: [String: Episode]
    let hasMore: Bool
    var editedSeriesBookmarks: [WatchHistory] = []

    static let readSize = 64

    static func readRecords(
        in db: Database, after cursor: LibraryHistoryCursor?, continueWatchingOnly: Bool = false, pageSize: Int = readSize
    ) throws -> [Entry] {
        var clauses: [String] = []
        var arguments: StatementArguments = []
        if continueWatchingOnly {
            // Filter progress before LIMIT so a long run of brief starts
            // doesn't need a separate read and record decode for each page.
            let duration = WatchHistory.viewingDurationSQL
            let elapsed = WatchHistory.viewedSecondsSQL
            let fraction = "CAST(\(elapsed) AS REAL) / \(duration)"
            let episode = "NULLIF(episodeId, '') IS NOT NULL"
            clauses.append("""
                isCompleted = 0 AND \(elapsed) >= CASE WHEN \(episode) THEN ? ELSE ? END
                AND (\(duration) <= 0 OR ((\(episode) OR \(fraction) > ?) AND \(fraction) < ?))
                """)
            arguments += [WatchProgressResumePolicy.minimumEpisodeResumeSeconds, WatchProgressResumePolicy.minimumResumeSeconds,
                          WatchProgressResumePolicy.minimumContinueWatchingFraction,
                          PlayerWatchProgressPolicy.completionThreshold]
            // Rank before excluding completions and hidden rows: finishing
            // E6 must not put an unfinished E5 back on Home. A later rewatch
            // wins by date, not by the highest episode number.
            clauses.append("""
                (NULLIF(episodeId, '') IS NULL OR id IN (
                    SELECT id FROM (
                        SELECT id, ROW_NUMBER() OVER (
                            PARTITION BY mediaId ORDER BY watchedAt DESC, id DESC
                        ) AS recency FROM watch_history
                        WHERE NULLIF(episodeId, '') IS NOT NULL AND \(WatchHistory.seriesPositionSQL)
                    ) WHERE recency = 1
                ))
                """)
            arguments += [WatchProgressResumePolicy.minimumEpisodeResumeSeconds]
        }
        if let cursor {
            clauses.append("(watchedAt, id) < (?, ?)")
            arguments += [cursor.watchedAt, cursor.id]
        }
        let condition = clauses.isEmpty ? "" : " WHERE " + clauses.joined(separator: " AND ")
        let selection = "SELECT * FROM watch_history" + condition + " ORDER BY watchedAt DESC, id DESC LIMIT ?"
        arguments += [pageSize + 1]
        let rows = try Row.fetchAll(db, sql: selection, arguments: arguments)
        return rows.map { row in
            let record = WatchHistory(row: row)
            return Entry(record: record, cursor: .init(watchedAt: row["watchedAt"], id: record.id))
        }
    }
}

/// Keep one row store for paging and two chronological indexed views of it
/// for rendering. Transport, sheet and notice state must not repartition a
/// deep history on the UI actor.
struct LibraryHistoryPresentation: Sendable {
    struct ViewportRevision: Equatable, Sendable {
        fileprivate let snapshot: UUID
        fileprivate let count: Int
    }

    struct Section: RandomAccessCollection, Sendable {
        fileprivate let rows: [LibraryHistoryPolicy.Row]
        fileprivate let offsets: [Int]

        var startIndex: Int { offsets.startIndex }
        var endIndex: Int { offsets.endIndex }
        subscript(index: Int) -> LibraryHistoryPolicy.Row { rows[offsets[index]] }
    }

    private struct DisplayPosition: Comparable, Sendable {
        let section: Int
        let offset: Int

        static func < (lhs: Self, rhs: Self) -> Bool {
            lhs.section == rhs.section ? lhs.offset < rhs.offset : lhs.section < rhs.section
        }
    }

    private let snapshot = UUID()
    private(set) var rows: [LibraryHistoryPolicy.Row] = []
    private var resumableOffsets: [Int] = []
    private var recentOffsets: [Int] = []
    private var positions: [LibraryHistoryPolicy.Identity: DisplayPosition] = [:]
    private var representedSeries: Set<String> = []
    fileprivate private(set) var hasPromotedBookmarks = false

    init(rows: [LibraryHistoryPolicy.Row] = []) {
        for row in rows { append(row) }
    }

    var unfinished: Section { Section(rows: rows, offsets: resumableOffsets) }
    var recent: Section { Section(rows: rows, offsets: recentOffsets) }
    // Replacements can reorder the same identities, and an older page can
    // grow either section. Metadata hydration leaves the display order intact.
    var viewportRevision: ViewportRevision { .init(snapshot: snapshot, count: rows.count) }

    fileprivate func representsSeries(_ mediaID: String) -> Bool { representedSeries.contains(mediaID) }

    mutating func append(_ row: LibraryHistoryPolicy.Row, matchesQuery: Bool = true, promoted: Bool = false) {
        // Rows arrive newest first. A real start or completion claims the
        // series even if a filter hides it. Keep each older episode's exact
        // Resume action in activity, never infer completion from its number.
        let record = row.history
        var continuesSeries = true
        if row.id.episode != .movie, !row.id.mediaID.isEmpty, record.isSiblingEpisodeMark != true,
           record.isCompleted || (record.hasFiniteNumericValues
               && record.viewedSeconds >= WatchProgressResumePolicy.minimumEpisodeResumeSeconds) {
            continuesSeries = representedSeries.insert(row.id.mediaID).inserted
        }
        guard matchesQuery else { return }
        let offset = rows.count
        let resumable = row.resume != nil && continuesSeries
        let position: DisplayPosition
        if resumable {
            // Normally an append. Only a bookmark brought forward across a
            // large edit can sit behind a newer row on a subsequent page.
            var index = resumableOffsets.count
            if promoted { hasPromotedBookmarks = true }
            while hasPromotedBookmarks, index > 0 {
                let prior = rows[resumableOffsets[index - 1]].history
                guard prior.watchedAt < record.watchedAt ||
                    (prior.watchedAt == record.watchedAt && prior.id < record.id) else { break }
                index -= 1
                positions[rows[resumableOffsets[index]].id] = .init(section: 0, offset: index + 1)
            }
            resumableOffsets.insert(offset, at: index)
            position = .init(section: 0, offset: index)
        } else {
            position = .init(section: 1, offset: recentOffsets.count)
            recentOffsets.append(offset)
        }
        if positions[row.id].map({ position < $0 }) ?? true { positions[row.id] = position }
        rows.append(row)
    }

    func firstVisible(_ visible: [LibraryHistoryPolicy.Identity]) -> LibraryHistoryPolicy.Identity? {
        var first: (id: LibraryHistoryPolicy.Identity, position: DisplayPosition)?
        for id in visible {
            guard let position = positions[id], first.map({ position < $0.position }) ?? true else { continue }
            first = (id, position)
        }
        return first?.id
    }

    func contains(_ id: LibraryHistoryPolicy.Identity) -> Bool {
        positions[id] != nil
    }

    mutating func updateMetadata(for mediaID: String, with item: MediaItem) {
        for index in rows.indices where rows[index].history.mediaId == mediaID {
            let row = rows[index]
            let episodes = row.cachedEpisode.map { [row.history.id: $0] } ?? [:]
            let updated = LibraryHistoryPolicy.row(for: row.history, metadata: [mediaID: item], cachedEpisodes: episodes)
            // The same record can gain artwork, not a new identity or section.
            if updated.id == row.id, updated.resume == row.resume { rows[index] = updated }
        }
    }
}

struct LibraryHistoryPage: Sendable {
    static let size = 48
    private static let bookmarkLimit = 10
    private(set) var presentation = LibraryHistoryPresentation()
    var rows: [LibraryHistoryPolicy.Row] { presentation.rows }
    private(set) var metadata: [String: MediaItem] = [:]
    private(set) var hasMore = true
    private var cursor: LibraryHistoryCursor?
    private var seen: Set<LibraryHistoryPolicy.Identity> = []

    @concurrent
    static func reloading(
        matching query: LibraryTextFilter.Query, count: Int, restoring anchor: LibraryHistoryPolicy.Identity?,
        read: @Sendable (LibraryHistoryCursor?) async throws -> LibraryHistoryBatch
    ) async throws -> Self {
        let prefix = try await Self().appending(matching: query, count: count, read: read)
        guard let anchor, prefix.hasMore, !prefix.presentation.contains(anchor) else { return prefix }

        // A newly watched title can push the last visible row just past the
        // old page boundary. Look one raw batch ahead, not an unbounded search
        // for a row that might have been removed or might no longer match.
        var restored = prefix
        do {
            let batch = try await read(prefix.cursor)
            try Task.checkCancellation()
            restored.consume(batch, matching: query) { $0.id == anchor }
        } catch {
            try Task.checkCancellation()
            return prefix
        }
        return restored.presentation.contains(anchor) ? restored : prefix
    }

    @concurrent
    func appending(
        matching query: LibraryTextFilter.Query,
        count: Int = Self.size,
        read: @Sendable (LibraryHistoryCursor?) async throws -> LibraryHistoryBatch
    ) async throws -> Self {
        var page = self
        let target = rows.count + max(1, count)
        while page.hasMore, page.rows.count < target {
            try Task.checkCancellation()
            let batch = try await read(page.cursor)
            try Task.checkCancellation()
            page.consume(batch, matching: query, limit: target)
        }
        return page
    }

    private mutating func consume(
        _ batch: LibraryHistoryBatch, matching query: LibraryTextFilter.Query,
        limit: Int = .max, stoppingAt stop: (LibraryHistoryPolicy.Row) -> Bool = { _ in false }
    ) {
        if batch.entries.isEmpty { hasMore = false }
        // Keep the raw cursor on real activity. Reserve a few first-page
        // slots for displaced bookmarks and deduplicate them when scrolling
        // reaches their original position. A search must still match the row.
        var bookmarks = batch.editedSeriesBookmarks.map {
            LibraryHistoryPolicy.row(for: $0, metadata: batch.metadata, cachedEpisodes: batch.episodes)
        }.filter { $0.resume != nil && LibraryTextFilter.matchesHistory($0, query: query) }
        .sorted {
            if $0.history.watchedAt != $1.history.watchedAt { return $0.history.watchedAt > $1.history.watchedAt }
            return $0.history.id > $1.history.id
        }
        let firstPage = min(limit, Self.size)
        for (index, entry) in batch.entries.enumerated() {
            cursor = entry.cursor
            hasMore = batch.hasMore || index < batch.entries.count - 1
            let row = LibraryHistoryPolicy.row(for: entry.record, metadata: batch.metadata, cachedEpisodes: batch.episodes)
            // Even an excluded newest row claims its identity. A search
            // must not resurrect an older checkpoint for the same episode.
            guard seen.insert(row.id).inserted else { continue }
            let matches = LibraryTextFilter.matchesHistory(row, query: query)
            presentation.append(row, matchesQuery: matches)
            guard matches else { continue }
            if let item = batch.metadata[row.history.mediaId] { metadata[row.history.mediaId] = item }
            if rows.count == limit || stop(row) { break }
            let room = firstPage - rows.count
            if !bookmarks.isEmpty, room > 0, room <= min(Self.bookmarkLimit, bookmarks.count) {
                bookmarks.removeAll { seen.contains($0.id) || presentation.representsSeries($0.id.mediaID) }
                guard bookmarks.count >= room else { continue }
                for bookmark in bookmarks.prefix(room) where seen.insert(bookmark.id).inserted {
                    presentation.append(bookmark, promoted: true)
                    let mediaID = bookmark.history.mediaId
                    if let item = batch.metadata[mediaID] { metadata[mediaID] = item }
                }
                bookmarks.removeAll()
                if rows.count == limit { break }
            }
        }
        // At an exact page boundary the only unconsumed entry can be
        // the bookmark already brought forward. Don't offer an empty page.
        if presentation.hasPromotedBookmarks, hasMore, !batch.hasMore,
           let last = batch.entries.lastIndex(where: { $0.cursor == cursor }) {
            hasMore = batch.entries.dropFirst(last + 1).contains { entry in
                let row = LibraryHistoryPolicy.row(for: entry.record, metadata: batch.metadata, cachedEpisodes: batch.episodes)
                return !seen.contains(row.id) && LibraryTextFilter.matchesHistory(row, query: query)
            }
        }
    }

    mutating func updatePresentation(for mediaID: String, with item: MediaItem) {
        presentation.updateMetadata(for: mediaID, with: item)
    }
}
