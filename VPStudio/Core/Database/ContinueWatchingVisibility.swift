import Foundation
import GRDB

struct ContinueWatchingRemoval: Sendable, Equatable {
    let historyID: String
    let token: UUID
}

/// A Home shelf preference, not a change to watch history or watch status.
enum ContinueWatchingVisibility {
    static func migrate(_ db: Database) throws {
        try db.execute(sql: """
            CREATE TABLE continue_watching_removals (
                historyID TEXT NOT NULL PRIMARY KEY REFERENCES watch_history(id) ON DELETE CASCADE ON UPDATE CASCADE,
                watchedAt DATETIME NOT NULL,
                progress DOUBLE NOT NULL,
                token TEXT NOT NULL
            )
            """)
    }

    static func remove(_ snapshot: WatchHistory, in db: Database) throws -> ContinueWatchingRemoval? {
        guard let current = try WatchHistory.fetchOne(db, key: snapshot.id), current == snapshot else { return nil }
        if snapshot.isCompleted {
            guard try DiscoverEpisodeContinuation.fetchOne(db, key: snapshot.id)?.target(after: current) != nil else { return nil }
        } else {
            guard WatchProgressResumePolicy.resumeTime(for: snapshot) != nil else { return nil }
        }
        let removal = ContinueWatchingRemoval(historyID: snapshot.id, token: UUID())
        // Copy the stored timestamp verbatim instead of re-encoding a decoded Date.
        try db.execute(sql: """
            INSERT INTO continue_watching_removals (historyID, watchedAt, progress, token)
            SELECT id, watchedAt, progress, ? FROM watch_history WHERE id = ?
            ON CONFLICT(historyID) DO UPDATE SET watchedAt = excluded.watchedAt,
                progress = excluded.progress, token = excluded.token
            """, arguments: [removal.token.uuidString, removal.historyID])
        return removal
    }

    static func undo(_ removal: ContinueWatchingRemoval, in db: Database) throws -> Bool {
        try db.execute(sql: "DELETE FROM continue_watching_removals WHERE historyID = ? AND token = ?",
                       arguments: [removal.historyID, removal.token.uuidString])
        return db.changesCount > 0
    }

    static func removedIDs(for records: [WatchHistory], in db: Database) throws -> Set<String> {
        guard !records.isEmpty else { return [] }
        let ids = records.map(\.id)
        let bindings = ids.map { _ in "?" }.joined(separator: ",")
        return try Set(String.fetchAll(db, sql: """
            SELECT removals.historyID FROM continue_watching_removals AS removals
            JOIN watch_history AS history ON history.id = removals.historyID
                AND history.watchedAt = removals.watchedAt AND history.progress = removals.progress
            WHERE removals.historyID IN (\(bindings))
            """, arguments: StatementArguments(ids)))
    }
}
