import Foundation
import GRDB
import Testing
@testable import VPStudio

@MainActor
@Suite("Continue Watching removal")
struct ContinueWatchingVisibilityTests {
    @Test func coldShelfRemovalKeepsExactHistoryWithoutBackfillingAnotherEpisode() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("shelf.sqlite").path
        let db = try DatabaseManager(path: path)
        try await db.migrate()
        try await db.saveWatchHistory(checkpoint(id: "episode-one", episode: "s1e1", time: 52))
        try await db.saveWatchHistory(checkpoint(id: "episode-two", episode: "s1e2", time: 83))
        let current = try await db.fetchWatchHistory()
        let snapshot = try #require(current.first { $0.id == "episode-two" })
        let removal = try #require(try await db.removeFromContinueWatching(snapshot))

        // Reopen SQLite and regenerate the shelf without an in-memory hiding flag.
        let reopened = try DatabaseManager(path: path)
        try await reopened.migrate()
        let model = DiscoverViewModel(database: reopened)
        await model.loadContinueWatching()
        #expect(model.continueWatching.isEmpty)
        let saved = try await reopened.fetchWatchHistory()
        #expect(saved == current)
        #expect(saved.first { $0.id == "episode-one" }?.progress == 52)
        #expect(try await reopened.undoContinueWatchingRemoval(removal))
        await model.loadContinueWatching()
        #expect(model.continueWatching.map(\.history) == [snapshot])
    }

    @Test func staleCardCannotHideNewerPlaybackAndSavedPlaybackReturnsToShelf() async throws {
        let db = try await makeDatabase()
        try await db.saveWatchHistory(checkpoint(id: "movie", time: 117))
        let old = try #require(try await db.fetchWatchHistory().first)
        _ = try #require(try await db.removeFromContinueWatching(old))
        let model = DiscoverViewModel(database: db)
        await model.loadContinueWatching()
        #expect(model.continueWatching.isEmpty)

        // Include a change with the same timestamp: hiding must test the
        // checkpoint version, not only chronology.
        var newer = old
        newer.progress = 128
        try await db.saveWatchHistory(newer)
        #expect(try await db.removeFromContinueWatching(old) == nil)
        await model.loadContinueWatching()
        #expect(model.continueWatching.map(\.history.progress) == [128])
    }

    @Test func hiddenNewestClaimsTheEpisodeBeforeDeduplicatingOlderCheckpoints() async throws {
        let db = try await makeDatabase()
        let old = checkpoint(id: "old-duplicate", episode: "s1e1", time: 91)
        var newest = checkpoint(id: "newer-duplicate", episode: "s1e1", time: 160)
        newest.watchedAt = old.watchedAt.addingTimeInterval(5)
        let currentVersion = newest
        try await db.writeInTransaction { database in
            // Legacy rows that predate checkpoint deduplication.
            try old.insert(database)
            try currentVersion.insert(database)
        }
        let history = try await db.fetchWatchHistory()
        let snapshot = try #require(history.first { $0.id == currentVersion.id })
        _ = try #require(try await db.removeFromContinueWatching(snapshot))
        let model = DiscoverViewModel(database: db)
        await model.loadContinueWatching()
        #expect(model.continueWatching.isEmpty)
        #expect(try await db.fetchWatchHistory().count == 2)
    }

    @Test func undoDoesNotEraseAnotherRemovalAndMarkersFollowDeletedHistory() async throws {
        let db = try await makeDatabase()
        try await db.saveWatchHistory(checkpoint(id: "movie", time: 140))
        let snapshot = try #require(try await db.fetchWatchHistory().first)
        let first = try #require(try await db.removeFromContinueWatching(snapshot))
        let second = try #require(try await db.removeFromContinueWatching(snapshot))
        #expect(try await db.undoContinueWatchingRemoval(first) == false)
        let hidden = try await db.fetchUnfinishedWatchHistoryBatch(after: nil)
        #expect(hidden.removedIDs == [snapshot.id])
        #expect(try await db.removeWatchHistorySnapshot(snapshot))
        let count = try await db.writeInTransaction { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM continue_watching_removals")
        }
        #expect(count == 0)
        #expect(try await db.undoContinueWatchingRemoval(second) == false)
    }

    private func makeDatabase() async throws -> DatabaseManager {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        return db
    }

    private func checkpoint(id: String, episode: String? = nil, time: Double) -> WatchHistory {
        WatchHistory(id: id, mediaId: episode == nil ? "movie-local-fixture" : "series-local-fixture",
                     episodeId: episode, title: "Local fixture", progress: time,
                     duration: 1800, watchedAt: Date(timeIntervalSince1970: 1_700_000_000), isCompleted: false)
    }
}
