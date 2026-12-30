import Foundation
import GRDB

/// Where a film opened from Sources is. Its history keeps only a digest of that, which cannot be opened again.
/// Goes with the saved location, and with the film's last history entry.
struct SourcePlace: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable {
    static let databaseTableName = "source_places"

    let mediaID: String
    let sourceID: String
    /// The folder, or the server's collection, that lists the film.
    let folder: String
    let item: String

    static func migrate(_ db: Database) throws {
        try db.execute(sql: """
            CREATE TABLE source_places (
                mediaID TEXT NOT NULL PRIMARY KEY,
                sourceID TEXT NOT NULL REFERENCES media_sources(id) ON DELETE CASCADE,
                folder TEXT NOT NULL,
                item TEXT NOT NULL
            )
            """)
    }

    /// After a removal of history. Not a trigger: playback itself replaces a film's unfinished entry with a finished one.
    static func forgetWithoutHistory(_ db: Database, mediaID: String) throws {
        try db.execute(sql: """
            DELETE FROM source_places WHERE mediaID = ?1
            AND NOT EXISTS (SELECT 1 FROM watch_history WHERE mediaId = ?1)
            """, arguments: [mediaID])
    }

    /// Every place whose film left no history, or whose history has gone. `current` has only just been opened.
    static func forgetWithoutHistory(_ db: Database, except current: String? = nil) throws {
        try db.execute(sql: """
            DELETE FROM source_places WHERE mediaID IS NOT ?
            AND mediaID NOT IN (SELECT mediaId FROM watch_history)
            """, arguments: [current])
    }
}

extension MediaSourceStore {
    /// Guest viewing leaves no trace here either.
    func remember(_ item: SourceItem, in folder: String, of source: MediaSource) async throws {
        let place = SourcePlace(mediaID: source.mediaID(for: item.id), sourceID: source.id, folder: folder, item: item.id)
        try await gate.withPermit(generation: generation) {
            try await database.writeInTransaction { db in
                guard try DatabaseManager.playbackTrackingAuthority(in: db) != nil else { return }
                try SourcePlace.forgetWithoutHistory(db, except: place.mediaID)
                try place.save(db)
            }
        }
    }

    func place(of mediaID: String) async throws -> (source: MediaSource, folder: String, item: String)? {
        try await database.readSnapshot { db in
            if let place = try SourcePlace.fetchOne(db, key: mediaID),
               let source = try MediaSource.fetchOne(db, key: place.sourceID) {
                return (source, place.folder, place.item)
            }
            // Watched before places were kept: a single picked file is its own place.
            return try MediaSource.fetchAll(db).first { $0.kind == .file && $0.mediaID(for: "") == mediaID }
                .map { ($0, "", "") }
        }
    }
}

extension SourceBrowser {
    /// Opens exactly the film this history belongs to, or nil when its place was never kept.
    func reopen(mediaID: String) async throws -> SourcePlayback? {
        guard let (source, folder, id) = try await store.place(of: mediaID) else { return nil }
        // A folder's list leaves out what it can't open, and with it the reason.
        if source.address == nil { return try await open(source, item: files.item(source, path: id)) }
        var page = try await listing(source, path: folder, order: .name, videosOnly: true, refresh: true)
        while true {
            if let item = page.items.first(where: { $0.id == id }) { return try await open(source, item: item) }
            guard let offset = page.nextOffset else { throw SourceIssue.missing }
            page = try await listing(source, path: folder, order: .name, videosOnly: true, refresh: false, offset: offset)
        }
    }
}
