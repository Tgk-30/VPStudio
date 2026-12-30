import Foundation
import GRDB
import Testing
@testable import VPStudio

@MainActor
@Suite("Continue Watching after an episode edit")
struct EpisodeMarkContinuityTests {
    private let series = "series-tmdb-420"

    private func database() async throws -> DatabaseManager {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        return db
    }

    private func episode(_ number: Int, id: String? = nil) -> Episode {
        Episode(id: id ?? "420-s2e\(number)", mediaId: series, seasonNumber: 2, episodeNumber: number)
    }

    private func next(_ number: Int) -> PlayerSessionRequest.NextEpisodeCandidate {
        .init(episodeId: episode(number).id, seasonNumber: 2, episodeNumber: number, title: "Orbit")
    }

    @discardableResult
    private func save(_ number: Int, in db: DatabaseManager, at time: Double, progress: Double = 327,
                      completed: Bool = false) async throws -> WatchHistory {
        let item = episode(number)
        return try await db.saveWatchHistory(.init(id: "save-\(number)-\(time)", mediaId: series, episodeId: item.id,
            title: "Orbit", progress: completed ? 1200 : progress, duration: 1200,
            watchedAt: Date(timeIntervalSince1970: time), isCompleted: completed),
            catalogEpisode: item, nextEpisode: completed ? next(number + 1) : nil)
    }

    private func mark(_ numbers: [Int], in db: DatabaseManager, at time: Double, successor: Int? = nil) async throws {
        let edits = numbers.map { number in
            let item = episode(number)
            return WatchEpisodeCompletion(episodeId: item.id, title: "Orbit", catalogEpisode: item)
        }
        try await db.markEpisodesWatched(mediaId: series, episodes: edits, reviewedAt: Date(timeIntervalSince1970: time),
                                         nextEpisode: successor.map(next))
    }

    @Test(arguments: [[5], [4], [1, 2, 3, 4, 5], [9]])
    func singleAndBulkChangesPreserveTheSameResumeAcrossReopen(numbers: [Int]) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("history.sqlite").path
        let db = try DatabaseManager(path: path)
        try await db.migrate()
        let bookmark = try await save(6, in: db, at: 1000)
        try await mark(numbers, in: db, at: 2000, successor: numbers.count == 1 ? numbers[0] + 1 : nil)
        let reopened = try DatabaseManager(path: path)
        try await reopened.migrate()
        let home = DiscoverViewModel(database: reopened)
        await home.loadContinueWatching()
        #expect(home.continueWatching.map(\.history) == [bookmark])
        #expect(home.continueWatching.first?.preview.episodeNumber == 6)
        #expect(try await reopened.fetchSearchSeriesPlaybackCheckpoint(mediaID: series) == bookmark)
        #expect(try await reopened.fetchSearchEpisodeContinuation(mediaID: series) == nil)
        #expect(try await reopened.fetchDownloadedPlayNextTarget(mediaID: series) == nil)
        let rows = try await reopened.fetchWatchHistory()
        #expect(rows.count == numbers.count + 1)
        #expect(Set(rows.filter(\.isCompleted).compactMap(\.episodeId)) == Set(numbers.map { episode($0).id }))
        #expect(rows.first?.watchedAt == Date(timeIntervalSince1970: 2000))
    }

    @Test func markingTheActualEpisodeAdvancesInsteadOfResurrectingAnOlderBookmark() async throws {
        let db = try await database()
        let earlier = try await save(5, in: db, at: 100)
        try await save(6, in: db, at: 200)
        try await mark([3], in: db, at: 300, successor: 4)
        try await mark([6], in: db, at: 400, successor: 7)
        let home = DiscoverViewModel(database: db)
        await home.loadContinueWatching()
        #expect(home.continueWatching.map(\.preview.episodeNumber) == [7])
        #expect(try await db.fetchSearchSeriesPlaybackCheckpoint(mediaID: series)?.isCompleted == true)
        #expect(try await db.fetchDownloadedPlayNextTarget(mediaID: series)?.episode.id == episode(7).id)
        #expect(try await db.fetchWatchHistory(mediaId: series, episodeId: earlier.episodeId) == earlier)
    }

    @Test func anAliasInTheBatchStillFinishesTheCurrentEpisode() async throws {
        let db = try await database()
        try await save(1, in: db, at: 100)
        try await save(6, in: db, at: 200)
        let edits = [episode(5), episode(6, id: "other-provider")].map {
            WatchEpisodeCompletion(episodeId: $0.id, title: "Orbit", catalogEpisode: $0)
        }
        try await db.markEpisodesWatched(mediaId: series, episodes: edits, reviewedAt: Date(timeIntervalSince1970: 300))
        let home = DiscoverViewModel(database: db)
        await home.loadContinueWatching()
        #expect(home.continueWatching.isEmpty)
        #expect(try await db.fetchSearchSeriesPlaybackCheckpoint(mediaID: series)?.isCompleted == true)
        #expect(try await db.fetchWatchHistory().filter { !$0.isCompleted }.map(\.episodeId) == [episode(1).id])
    }

    @Test func olderEditsCannotReplaceAVerifiedNextButMarkingThatNextCanAdvance() async throws {
        let db = try await database()
        let completion = try await save(6, in: db, at: 100, completed: true)
        for n in 1...4 {
            try await mark([n], in: db, at: Double(100 + n), successor: n + 1)
        }
        let home = DiscoverViewModel(database: db)
        await home.loadContinueWatching()
        #expect(home.continueWatching.map(\.history) == [completion])
        #expect(home.continueWatching.map(\.preview.episodeNumber) == [7])
        #expect(try await db.fetchSearchEpisodeContinuation(mediaID: series)?.history == completion)
        #expect(try await db.fetchDownloadedPlayNextTarget(mediaID: series)?.episode.id == episode(7).id)
        try await mark([7], in: db, at: 200, successor: 8)
        await home.loadContinueWatching()
        #expect(home.continueWatching.map(\.preview.episodeNumber) == [8])
    }

    @Test func briefStartsAndSiblingEditsDoNotPromoteOlderRewatchesOrUnhideTheCurrentSave() async throws {
        let db = try await database()
        try await save(9, in: db, at: 100)
        let rewatch = try await save(4, in: db, at: 200, progress: 1)
        try await save(7, in: db, at: 250, progress: 0.5)
        try await db.markEpisodeWatched(mediaId: series, episodeId: episode(2).id, title: "Orbit",
            catalogEpisode: episode(2), nextEpisode: next(3), reviewedAt: Date(timeIntervalSince1970: 300))
        let home = DiscoverViewModel(database: db)
        await home.loadContinueWatching()
        #expect(home.continueWatching.map(\.history) == [rewatch])
        _ = try await db.removeFromContinueWatching(rewatch)
        try await mark([5], in: db, at: 400, successor: 6)
        await home.loadContinueWatching()
        #expect(home.continueWatching.isEmpty)
        let newer = try await save(3, in: db, at: 500)
        await home.loadContinueWatching()
        #expect(home.continueWatching.map(\.history) == [newer])
    }

    @Test func migrationPreservesLegacyRowsWithoutGuessingWhichWereSiblingEdits() async throws {
        let db = try await database()
        try await save(5, in: db, at: 100)
        try await save(6, in: db, at: 200, completed: true)
        let before = try await db.fetchWatchHistory()
        // Reconstruct the previous schema in this isolated in-memory fixture.
        try await db.writeInTransaction { sqlite in
            try sqlite.execute(sql: "ALTER TABLE watch_history DROP COLUMN isSiblingEpisodeMark")
            try sqlite.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'v31_episode_mark_context'")
        }
        try await db.migrate()
        #expect(try await db.fetchWatchHistory() == before)
        let home = DiscoverViewModel(database: db)
        await home.loadContinueWatching()
        #expect(home.continueWatching.map(\.preview.episodeNumber) == [7])
    }
}
