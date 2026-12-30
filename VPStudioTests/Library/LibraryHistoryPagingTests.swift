import Foundation
import GRDB
import Testing
@testable import VPStudio

@Suite("Full History paging and search")
struct LibraryHistoryPagingTests {
    @Test func continueWatchingUsesNewestEpisodeAcrossPagesAndLeavesEveryResumeInHistory() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let now = Date()
        try await db.writeInTransaction { writer in
            try record("e6", media: "show", episode: "s02e06", title: "Harbor", date: now).insert(writer)
            for i in 1...47 {
                try record("movie\(i)", title: "Other", date: now.addingTimeInterval(-Double(i))).insert(writer)
            }
            try record("e5", media: "show", episode: "s02e05", title: "Harbor", date: now.addingTimeInterval(-60)).insert(writer)
            try record("other", media: "remake", episode: "s02e05", title: "Harbor", date: now.addingTimeInterval(-61)).insert(writer)
        }
        let query = LibraryTextFilter.Query("")
        let first = try await db.libraryHistoryReturn(matching: query, count: 48, restoring: nil)
        let next = try await db.extendLibraryHistory(first, matching: query)
        #expect(first.presentation.unfinished.count == 48 && first.presentation.recent.isEmpty)
        #expect(next.presentation.unfinished.map(\.history.id) == first.rows.map(\.history.id) + ["other"])
        let earlier = try #require(next.presentation.recent.first)
        #expect(earlier.history.id == "e5" && earlier.resume == 73 && !earlier.history.isCompleted)
        #expect(next.presentation.firstVisible([earlier.id, next.rows[49].id]) == next.rows[49].id)
        let back = try await db.libraryHistoryReturn(matching: query, count: 50, restoring: earlier.id)
        #expect(back.presentation.recent.map(\.history.id) == ["e5"])

        let onlyFive = LibraryTextFilter.Query("Harbor S2E5", acceptsEpisodeLabels: true)
        let search = try await db.libraryHistoryReturn(matching: onlyFive, count: 48, restoring: nil)
        #expect(search.presentation.unfinished.map(\.history.id) == ["other"])
        #expect(search.presentation.recent.map(\.history.id) == ["e5"])
        #expect(search.presentation.recent.first?.resume == 73)
    }

    @Test func newerCompletionRetiresOlderBookmarksButATinyStartDoesNotAndRewatchCanWin() {
        let now = Date()
        let e5 = record("e5", media: "show", episode: "s02e05", title: "Harbor", date: now)
        var e6 = record("e6", media: "show", episode: "s02e06", title: "Harbor", date: now.addingTimeInterval(1))
        func shelf(_ history: [WatchHistory]) -> LibraryHistoryPresentation {
            LibraryHistoryPresentation(rows: LibraryHistoryPolicy.rows(from: history, metadata: [:]))
        }
        e6.progress = 0.25
        #expect(shelf([e5, e6]).unfinished.first?.history.id == "e5")
        e6.progress = 600
        e6.isCompleted = true
        let finished = shelf([e5, e6])
        #expect(finished.unfinished.isEmpty)
        #expect(finished.recent.map(\.history.id) == ["e6", "e5"])
        #expect(finished.recent.last?.resume == 73)
        let rewatch = record("again", media: "alias", episode: "s01e01", title: "Harbor", date: now.addingTimeInterval(2))
        let metadata = ["alias": MediaItem(id: "show", type: .series, title: "Harbor")]
        let replay = LibraryHistoryPresentation(rows: LibraryHistoryPolicy.rows(from: [e5, rewatch, e6], metadata: metadata))
        #expect(replay.unfinished.map(\.history.id) == ["again"])
        #expect(replay.recent.map(\.history.id) == ["e6", "e5"])
    }

    @Test func returningToDeepHistoryKeepsTheExactPageUntilTheDataChanges() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let now = Date()
        let query = LibraryTextFilter.Query("Harbor S02E06", acceptsEpisodeLabels: true)
        try await db.writeInTransaction { writer in
            for i in 0..<103 {
                try record("h\(i)", episode: "s02e06", title: "Harbor",
                           date: now.addingTimeInterval(-Double(i))).insert(writer)
            }
        }
        let first = try await db.libraryHistoryReturn(matching: query, count: 48, restoring: nil)
        let second = try await db.extendLibraryHistory(first, matching: query)
        let anchor = try #require(second.rows.last?.id)
        #expect(second.rows.count == 96 && second.hasMore)
        try await db.setSetting(key: SettingsKeys.lastSelectedTab, value: SidebarTab.search.rawValue)
        try await db.setSetting(key: SettingsKeys.lastSelectedTab, value: SidebarTab.library.rawValue)
        let back = try await db.libraryHistoryReturn(matching: query, count: 96, restoring: anchor)
        #expect(back.presentation.viewportRevision == second.presentation.viewportRevision)
        #expect(back.rows.last?.history.id == "h95")

        let newer = record("later", episode: "s02e06", title: "Harbor", date: now.addingTimeInterval(30))
        try await db.writeInTransaction { try newer.insert($0) }
        // A callback from the previous viewport may finish after invalidation.
        // It must not promote its older 103 rows to the next Library mount.
        let stale = try await db.extendLibraryHistory(second, matching: query)
        #expect(stale.rows.count == 103)
        let updated = try await db.libraryHistoryReturn(matching: query, count: 96, restoring: anchor)
        #expect(updated.rows.count == 97 && updated.rows.first?.history.id == "later")
        #expect(updated.rows.last?.id == anchor)
        let end = try await db.extendLibraryHistory(updated, matching: query)
        #expect(!end.hasMore && Set(end.rows.map(\.id)).count == 104)
        let shorter = try await db.libraryHistoryReturn(matching: query, count: 48, restoring: nil)
        #expect(shorter.rows.count == 48 && shorter.hasMore)
        let other = LibraryTextFilter.Query("Harbor S02E60", acceptsEpisodeLabels: true)
        let empty = try await db.libraryHistoryReturn(matching: other, count: 48, restoring: nil)
        #expect(empty.rows.isEmpty && !empty.hasMore)
        try await db.writeInTransaction { try $0.execute(sql: "DELETE FROM watch_history") }
        let cleared = try await db.libraryHistoryReturn(matching: query, count: 48, restoring: nil)
        #expect(cleared.rows.isEmpty)
    }

    @Test func historyReturnDetectsAnotherWriterAndCannotMaskMissingTables() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("library.sqlite").path
        let db = try DatabaseManager(path: path)
        try await db.migrate()
        let query = LibraryTextFilter.Query("")
        let item = record("show", episode: "s02e06", title: "Evening", date: Date())
        try await db.writeInTransaction { try item.insert($0) }
        let page = try await db.libraryHistoryReturn(matching: query, count: 48, restoring: nil)
        #expect(page.rows.first?.resume == 73)
        let other = try DatabaseQueue(path: path)
        try await other.write { try $0.execute(sql: "UPDATE watch_history SET progress = 212 WHERE id = 'show'") }
        let updated = try await db.libraryHistoryReturn(matching: query, count: 48, restoring: nil)
        #expect(updated.rows.first?.resume == 212)
        try await db.writeInTransaction { try $0.execute(sql: "ALTER TABLE watch_history RENAME TO paused_history") }
        await #expect(throws: DatabaseError.self) {
            try await db.libraryHistoryReturn(matching: query, count: 48, restoring: nil)
        }
        try await db.writeInTransaction { try $0.execute(sql: "ALTER TABLE paused_history RENAME TO watch_history") }
        let retry = try await db.libraryHistoryReturn(matching: query, count: 48, restoring: nil)
        #expect(retry.rows.first?.resume == 212)
        try await db.writeInTransaction { try $0.execute(sql: "DELETE FROM watch_history") }
        let empty = try await db.libraryHistoryReturn(matching: query, count: 48, restoring: nil)
        #expect(empty.rows.isEmpty)
    }

    @Test func returningToSavedListsSeparatesScopeAndRefreshesTitlesAndFolders() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let root = try await db.fetchSystemLibraryFolderID(listType: .watchlist)
        for name in ["B", "A"] {
            let id = "movie-\(name)"
            try await db.saveMediaItem(.init(id: id, type: .movie, title: name))
            try await db.addToLibrary(.init(id: name, mediaId: id, folderId: root, listType: .watchlist, addedAt: Date()))
        }
        let saved = try await db.fetchSavedLibrarySnapshot(list: .watchlist, folderID: nil, sort: .titleAsc)
        #expect(saved.entries.map(\.id) == ["A", "B"])
        let reversed = try await db.fetchSavedLibrarySnapshot(list: .watchlist, folderID: nil, sort: .titleDesc)
        #expect(reversed.entries.map(\.id) == ["B", "A"])
        let partial = try await db.fetchSavedLibrarySnapshot(list: .watchlist, folderID: nil, sort: .titleDesc, knownMediaIDs: ["movie-A"])
        #expect(partial.media["movie-A"] == nil)
        let back = try await db.fetchSavedLibrarySnapshot(list: .watchlist, folderID: nil, sort: .titleDesc)
        #expect(back.media["movie-A"]?.title == "A")
        try await db.saveMediaItem(.init(id: "movie-A", type: .movie, title: "Z"))
        let changed = try await db.fetchSavedLibrarySnapshot(list: .watchlist, folderID: nil, sort: .titleDesc)
        #expect(changed.entries.map(\.id) == ["A", "B"] && changed.media["movie-A"]?.title == "Z")
        let folder = try await db.createLibraryFolder(name: "Later", listType: .watchlist)
        let withFolder = try await db.fetchSavedLibrarySnapshot(list: .watchlist, folderID: nil, sort: .titleDesc)
        #expect(withFolder.folders.contains { $0.id == folder.id })
        let subset = try await db.fetchSavedLibrarySnapshot(list: .watchlist, folderID: folder.id, sort: .titleDesc)
        #expect(subset.entries.isEmpty)
        let favorites = try await db.fetchSavedLibrarySnapshot(list: .favorites, folderID: nil, sort: .titleDesc)
        #expect(favorites.entries.isEmpty)
        _ = try await db.fetchSavedLibrarySnapshot(list: .watchlist, folderID: nil, sort: .titleDesc)
        try await db.writeInTransaction { try $0.execute(sql: "DELETE FROM user_library") }
        let emptied = try await db.fetchSavedLibrarySnapshot(list: .watchlist, folderID: nil, sort: .titleDesc)
        #expect(emptied.entries.isEmpty)
    }

    @Test func resetRetiresTheRememberedHistoryAndSavedList() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let watch = record("recent", title: "Harbor", date: Date())
        try await db.writeInTransaction { try watch.insert($0) }
        let root = try await db.fetchSystemLibraryFolderID(listType: .watchlist)
        try await db.addToLibrary(.init(id: "one", mediaId: watch.mediaId, folderId: root, listType: .watchlist, addedAt: Date()))
        let query = LibraryTextFilter.Query("")
        let before = try await db.libraryHistoryReturn(matching: query, count: 48, restoring: nil)
        let list = try await db.fetchSavedLibrarySnapshot(list: .watchlist, folderID: nil, sort: .titleAsc)
        #expect(before.rows.count == 1 && list.entries.count == 1)
        try await db.resetAllData()
        let after = try await db.libraryHistoryReturn(matching: query, count: 48, restoring: nil)
        let cleared = try await db.fetchSavedLibrarySnapshot(list: .watchlist, folderID: nil, sort: .titleAsc)
        #expect(after.rows.isEmpty && cleared.entries.isEmpty)
    }

    @Test func onlyTypingIntoAnOpenHistorySearchDelaysItsReload() {
        let saved = LibraryTextFilter.Query("Harbor")
        let cleared = LibraryTextFilter.Query("")
        #expect(LibrarySelectionTransitionPolicy.historyEditDelay(from: nil, to: saved) == nil)
        #expect(LibrarySelectionTransitionPolicy.historyEditDelay(from: saved, to: nil) == nil)
        #expect(LibrarySelectionTransitionPolicy.historyEditDelay(from: saved, to: saved) == nil)
        #expect(LibrarySelectionTransitionPolicy.historyEditDelay(from: saved, to: cleared) == .zero)
        #expect(LibrarySelectionTransitionPolicy.historyEditDelay(from: cleared, to: saved) == .milliseconds(180))
    }

    @Test func pageBatchesAliasProofWithoutCrossingSeriesOrLosingTheCursor() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "history-alias-\(UUID().uuidString)",
            directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appending(path: "fixture.sqlite").path
        let manager = try DatabaseManager(path: path)
        try await manager.migrate()
        let queue = try DatabaseQueue(path: path)
        let windowSize = LibraryHistoryBatch.readSize
        try await queue.write { db in
            for index in 0...windowSize {
                let numericID = 900_000 + index
                let imdbID = "tt\(8_000_000 + index)"
                let cachedID = "series-omdb-\(imdbID)"
                let numericSeries = "series-tmdb-\(numericID)"
                let wrongMovie = "movie-tmdb-\(numericID)"
                let fromTMDB = index.isMultiple(of: 2)
                let requestedID = fromTMDB ? numericSeries : "series-imdb-\(imdbID)"
                let episodeID = "history-fixture-\(index)-s2e4"
                try MediaItem(id: cachedID, type: .series, title: "Cached title \(index)",
                    posterPath: "/series-\(index).jpg", tmdbId: numericID).insert(db)
                try MediaItem(id: wrongMovie, type: .movie, title: "Unrelated film", tmdbId: numericID).insert(db)
                let episodeOwner = index == windowSize - 1 ? wrongMovie : (fromTMDB ? cachedID : numericSeries)
                try Episode(id: episodeID, mediaId: episodeOwner,
                    seasonNumber: index == windowSize - 2 ? 1 : 2, episodeNumber: 4,
                    title: "Catalog episode \(index)", stillPath: "/episode-\(index).jpg").insert(db)
                try record("history-\(index)", media: requestedID, episode: episodeID, title: "Saved title",
                           date: Date(timeIntervalSince1970: 1_000_000 - Double(index))).insert(db)
            }
        }

        let (batch, next, legacyEpisodeCacheReads, batchCacheReads) = try await queue.read { db in
            // Exercise the real single-identity resolver used by the old
            // episode lookup; exclude the coordinate mismatch it skipped.
            let scanned = try LibraryHistoryBatch.readRecords(in: db, after: nil)
            let entries = scanned.prefix(windowSize)
            var legacyReads: [String] = []
            db.trace { legacyReads.append($0.description) }
            var legacy: [String: Episode] = [:]
            for entry in entries {
                let saved = entry.record
                guard let id = saved.episodeId, let episode = try Episode.fetchOne(db, key: id),
                      let coordinate = TraktEpisodeIdentifierPolicy.seasonEpisode(from: id),
                      coordinate.season == episode.seasonNumber, coordinate.episode == episode.episodeNumber else { continue }
                let aliases = try DatabaseManager.mediaIDLookupCandidates(in: db, for: saved.mediaId)
                if aliases.contains(episode.mediaId) { legacy[saved.id] = episode }
            }
            db.trace()

            var batchReads: [String] = []
            db.trace { batchReads.append($0.description) }
            let batch = try DatabaseManager.readLibraryHistoryBatch(in: db, after: nil)
            db.trace()
            #expect(batch.episodes == legacy)
            let tail = try #require(batch.entries.last?.cursor)
            let next = try DatabaseManager.readLibraryHistoryBatch(in: db, after: tail)
            func readsOfMediaCache(_ statements: [String]) -> Int {
                statements.filter { $0.contains(#"FROM "media_cache""#) }.count
            }
            #expect(batchReads.filter { $0.contains(#"FROM "episodes""#) }.count == 1)
            return (batch, next, readsOfMediaCache(legacyReads), readsOfMediaCache(batchReads))
        }
        #expect(legacyEpisodeCacheReads == 2 * (windowSize - 1))
        #expect(batchCacheReads <= 7)
        print("HISTORY_ALIAS_SQL old_episode_cache=\(legacyEpisodeCacheReads) new_entire_page_cache=\(batchCacheReads)")
        #expect(batch.entries.count == windowSize && batch.hasMore)
        #expect(batch.metadata.count == windowSize)
        #expect(batch.episodes.count == windowSize - 2)
        #expect(batch.episodes["history-\(windowSize - 1)"] == nil)
        #expect(batch.episodes["history-\(windowSize - 2)"] == nil)
        #expect(next.entries.map(\.record.id) == ["history-\(windowSize)"] && !next.hasMore)

        // Match the actual app API, not only the connection-level helper.
        let production = try await manager.fetchLibraryHistoryBatch(after: nil)
        #expect(production.episodes == batch.episodes && production.metadata == batch.metadata)
        let first = try #require(production.entries.first?.record)
        let row = LibraryHistoryPolicy.row(for: first, metadata: production.metadata, cachedEpisodes: production.episodes)
        #expect(row.resume == 73 && row.preview.seasonNumber == 2 && row.preview.episodeNumber == 4)
        #expect(row.preview.title == "Cached title 0" && row.preview.episodeStillPath == "/episode-0.jpg")
    }

    @Test func fullHistoryIsReachableAndOlderEpisodeSearchKeepsItsCheckpoint() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let date = Date()
        for index in 0..<243 {
            try await database.saveWatchHistory(record("recent-\(index)", title: "Recent title", date: date))
        }
        let series = "series-omdb-tt14986406"
        let episode = Episode(id: "episode-omdb-tt22212345", mediaId: series, seasonNumber: 2,
                              episodeNumber: 4, title: "Hidden Épisode")
        let older = record("older", media: series, episode: episode.id, title: "Older title",
                           date: date.addingTimeInterval(-900))
        try await database.saveEpisodes([episode])
        try await database.saveWatchHistory(older)

        let read: @Sendable (LibraryHistoryCursor?) async throws -> LibraryHistoryBatch = {
            try await database.fetchLibraryHistoryBatch(after: $0)
        }
        let first = try await LibraryHistoryPage().appending(matching: .init(""), read: read)
        #expect(first.rows.count == LibraryHistoryPage.size && first.hasMore)
        #expect(first.rows.allSatisfy { $0.history.id != older.id })
        var all = first
        for _ in 0..<6 where all.hasMore {
            all = try await all.appending(matching: .init(""), read: read)
        }
        #expect(!all.hasMore)
        #expect(all.rows.count == 244)
        #expect(all.presentation.unfinished.map(\.id) == all.rows.map(\.id))
        #expect(all.presentation.recent.isEmpty)
        #expect(first.presentation.unfinished.count == LibraryHistoryPage.size)
        #expect(Set(all.rows.map(\.id)).count == all.rows.count)
        #expect(all.rows.last?.history.id == older.id)

        let previousHistory = try await database.fetchWatchHistory(limit: 200)
        #expect(!previousHistory.contains { $0.id == older.id })
        let search = try await LibraryHistoryPage().appending(matching: .init("hidden episode s02 e04"), read: read)
        let match = try #require(search.rows.first)
        #expect(search.rows.count == 1 && !search.hasMore)
        #expect(search.presentation.firstVisible([match.id]) == match.id)
        #expect(match.history.id == older.id)
        #expect(match.preview.seasonNumber == 2 && match.preview.episodeNumber == 4)
        #expect(match.resume == 73)
    }

    @Test func sameTimestampAndExactStoredBoundaryDoNotSkipEntries() throws {
        let db = try DatabaseQueue()
        try db.write { conn in
            try conn.execute(sql: """
                CREATE TABLE watch_history (
                    id TEXT PRIMARY KEY, mediaId TEXT, episodeId TEXT, title TEXT,
                    progress DOUBLE, duration DOUBLE, quality TEXT, debridService TEXT, streamURL TEXT,
                    lastFrameImagePath TEXT, recoveryContextJSON TEXT, downloadedCopyFingerprint TEXT,
                    watchedAt DATETIME, isCompleted BOOLEAN
                )
                """)
            for index in 0..<70 {
                try conn.execute(sql: """
                    INSERT INTO watch_history(id, mediaId, title, watchedAt)
                    VALUES (?, ?, 'Fixture', '2026-01-01 01:02:03.123456')
                    """, arguments: [String(format: "%03d", index), "media-\(index)"])
            }
            let next = try LibraryHistoryBatch.readRecords(in: conn, after: nil)
            let last = next[LibraryHistoryBatch.readSize - 1]
            #expect(last.cursor.watchedAt == "2026-01-01 01:02:03.123456".databaseValue)
            #expect(next.count == LibraryHistoryBatch.readSize + 1 && last.record.id == "006")
            let older = try LibraryHistoryBatch.readRecords(in: conn, after: last.cursor)
            #expect(older.map(\.record.id) == ["005", "004", "003", "002", "001", "000"])
        }
    }

    @Test func olderAliasesCannotReplaceTheLatestEpisodeOrMatchObsoleteTitle() async throws {
        let media = MediaItem(id: "show", type: .series, title: "Current Name")
        let now = Date()
        let newest = record("new", media: media.id, episode: "s02e04", title: "Current Name", date: now)
        let duplicate = record("old", media: "alias", episode: "show-s2e4", title: "Obsolete Name",
                               date: now.addingTimeInterval(-3))
        let sibling = record("sibling", media: media.id, episode: "s2e5", title: "Other Episode",
                             date: now.addingTimeInterval(-3))
        let read: @Sendable (LibraryHistoryCursor?) async throws -> LibraryHistoryBatch = { cursor in
            if cursor == nil {
                return .init(entries: [entry(newest)], metadata: [media.id: media], episodes: [:], hasMore: true)
            }
            return .init(entries: [entry(duplicate), entry(sibling)], metadata: ["alias": media, media.id: media],
                         episodes: [:], hasMore: false)
        }
        let first = try await LibraryHistoryPage().appending(matching: .init(""), count: 1, read: read)
        let second = try await first.appending(matching: .init(""), count: 1, read: read)
        #expect(second.rows.map(\.history.id) == ["new", "sibling"])
        #expect(!second.hasMore)
        let search = try await LibraryHistoryPage().appending(matching: .init("obsolete"), read: read)
        #expect(search.rows.isEmpty && !search.hasMore)
    }

    @Test func failedReadLeavesDeliveredPageAndRetryAtTheSameBoundary() async throws {
        enum TestError: Error { case unavailable }
        let firstRecord = record("first", title: "First", date: .now)
        let olderRecord = record("older", title: "Older", date: .distantPast)
        let first = try await LibraryHistoryPage().appending(matching: .init(""), count: 1) { _ in
            .init(entries: [entry(firstRecord)], metadata: [:], episodes: [:], hasMore: true)
        }
        await #expect(throws: TestError.unavailable) {
            _ = try await first.appending(matching: .init("")) { _ in throw TestError.unavailable }
        }
        #expect(first.rows.map(\.history.id) == ["first"] && first.hasMore)
        let retried = try await first.appending(matching: .init("")) { cursor in
            #expect(cursor?.id == "first")
            return .init(entries: [entry(olderRecord)], metadata: [:], episodes: [:], hasMore: false)
        }
        #expect(retried.rows.map(\.history.id) == ["first", "older"] && !retried.hasMore)
    }

    @Test func cancelledReadCannotDeliverItsLateBatch() async {
        let result = record("stale", title: "Stale", date: .now)
        let task = Task {
            try await LibraryHistoryPage().appending(matching: .init("")) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
                return .init(entries: [entry(result)], metadata: [:], episodes: [:], hasMore: false)
            }
        }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }

    @Test func failedHistoryRefreshDoesNotReplaceLastGoodSearchOrLoseItsDepth() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let date = Date()
        for index in 0..<103 {
            try await database.saveWatchHistory(record("harbor-\(index)", title: "Harbor \(index)",
                date: date.addingTimeInterval(Double(-index))))
        }
        let query = LibraryTextFilter.Query("harbor")
        let read: @Sendable (LibraryHistoryCursor?) async throws -> LibraryHistoryBatch = {
            try await database.fetchLibraryHistoryBatch(after: $0)
        }
        let current = try await LibraryHistoryPage().appending(matching: query, count: 96, read: read)
        let anchor = try #require(current.rows.last)
        #expect(current.rows.count == 96 && current.hasMore)
        #expect(anchor.history.id == "harbor-95")
        #expect(LibraryReadPresentation(hasSnapshot: true, isLoading: true, failed: false) == .current)

        try await database.writeInTransaction {
            try $0.execute(sql: "ALTER TABLE watch_history RENAME TO fixture_paused_history")
        }
        await #expect(throws: DatabaseError.self) {
            _ = try await LibraryHistoryPage().appending(matching: query, count: current.rows.count, read: read)
        }
        let differentQuery = LibraryTextFilter.Query("summit")
        await #expect(throws: DatabaseError.self) {
            _ = try await LibraryHistoryPage().appending(matching: differentQuery, read: read)
        }
        #expect(LibraryReadPresentation(hasSnapshot: true, isLoading: false, failed: true) == .retained)
        #expect(LibraryReadPresentation(hasSnapshot: query == differentQuery, isLoading: false, failed: true) == .unavailable)
        #expect(current.rows.last?.id == anchor.id && anchor.resume == 73)

        try await database.writeInTransaction {
            try $0.execute(sql: "ALTER TABLE fixture_paused_history RENAME TO watch_history")
        }
        var updated = anchor.history
        updated.progress = 92
        try await database.saveWatchHistory(updated)
        let retried = try await LibraryHistoryPage().appending(matching: query, count: current.rows.count, read: read)
        #expect(retried.rows.map(\.id) == current.rows.map(\.id))
        #expect(retried.rows.last?.resume == 92)
        let older = try await retried.appending(matching: query, read: read)
        #expect(older.rows.count == 103 && Set(older.rows.map(\.id)).count == 103 && !older.hasMore)
        let empty = try await LibraryHistoryPage().appending(matching: differentQuery, read: read)
        #expect(empty.rows.isEmpty && !empty.hasMore)
        #expect(LibraryReadPresentation(hasSnapshot: true, isLoading: false, failed: false) == .current)
    }

    @Test func historyRestorationDepthAndAnchorOnlyResetForANewQuery() {
        var scope = LibraryBrowseScope(text: "Hidden Épisode S02E04")
        let anchor = LibraryHistoryPolicy.Identity(mediaID: "show", episode: .coordinate(season: 2, episode: 4))
        scope.historyVisibleCount = 144
        scope.historyAnchor = anchor
        scope.changeText(to: "hidden episode s02 e04", isHistory: true)
        #expect(scope.historyVisibleCount == 144 && scope.historyAnchor == anchor)
        scope.changeText(to: "hidden episode s02e05", isHistory: true)
        #expect(scope.historyVisibleCount == 0 && scope.historyAnchor == nil)
    }

    @Test func newPlaybackCanDisplaceTheAnchorBeyondTheRestoredPage() async throws {
        let database = try DatabaseQueue()
        let date = Date()
        try await database.write { db in
            try db.execute(sql: """
                CREATE TABLE watch_history (
                    id TEXT PRIMARY KEY, mediaId TEXT, episodeId TEXT, title TEXT,
                    progress DOUBLE, duration DOUBLE, quality TEXT, debridService TEXT, streamURL TEXT,
                    lastFrameImagePath TEXT, recoveryContextJSON TEXT, downloadedCopyFingerprint TEXT,
                    watchedAt DATETIME, isCompleted BOOLEAN, episodeStartTime DOUBLE, episodeEndTime DOUBLE,
                    isSiblingEpisodeMark BOOLEAN
                )
                """)
            for index in 0..<100 {
                try record("harbor-\(index)", title: "Harbor \(index)",
                    date: date.addingTimeInterval(Double(-index))).insert(db)
            }
        }
        let query = LibraryTextFilter.Query("harbor")
        let read: @Sendable (LibraryHistoryCursor?) async throws -> LibraryHistoryBatch = {
            let cursor = $0
            let scanned = try await database.read { db in
                try LibraryHistoryBatch.readRecords(in: db, after: cursor)
            }
            let entries = Array(scanned.prefix(LibraryHistoryBatch.readSize))
            return .init(entries: entries, metadata: [:], episodes: [:], hasMore: scanned.count > entries.count)
        }
        let original = try await LibraryHistoryPage().appending(matching: query, count: 96, read: read)
        let anchor = try #require(original.rows.last)
        #expect(anchor.history.id == "harbor-95" && anchor.resume == 73)
        try await database.write { db in
            try record("just-played", title: "Harbor Special", date: date.addingTimeInterval(1)).insert(db)
        }

        let returned = try await LibraryHistoryPage.reloading(matching: query, count: original.rows.count,
                                                              restoring: anchor.id, read: read)
        #expect(returned.rows.count == 97 && returned.hasMore)
        #expect(returned.rows.first?.history.id == "just-played")
        #expect(returned.rows.last?.id == anchor.id && returned.rows.last?.resume == 73)

        let older = try await returned.appending(matching: query, read: read)
        #expect(older.rows.count == 101 && !older.hasMore)
        #expect(Set(older.rows.map(\.id)).count == 101)
        #expect(older.rows.suffix(4).map(\.history.id) == ["harbor-96", "harbor-97", "harbor-98", "harbor-99"])
    }

    @Test func anAbsentAnchorGetsOneProbeAndKeepsTheOriginalCursor() async throws {
        let newest = record("first", title: "Harbor", date: .now)
        let older = record("second", title: "Harbor", date: .distantPast)
        let excluded = record("unrelated", title: "Summit", date: .distantPast)
        let query = LibraryTextFilter.Query("harbor")
        let missing = LibraryHistoryPolicy.Identity(mediaID: "removed", episode: .movie)
        let reads = ReadLog()
        let read: @Sendable (LibraryHistoryCursor?) async throws -> LibraryHistoryBatch = { cursor in
            await reads.record(cursor?.id)
            switch cursor?.id {
            case nil:
                return .init(entries: [entry(newest)], metadata: [:], episodes: [:], hasMore: true)
            case "first":
                return .init(entries: [entry(older), entry(excluded)], metadata: [:], episodes: [:], hasMore: true)
            default:
                Issue.record("Anchor recovery must not scan another raw batch")
                return .init(entries: [], metadata: [:], episodes: [:], hasMore: false)
            }
        }
        let page = try await LibraryHistoryPage.reloading(matching: query, count: 1, restoring: missing, read: read)
        #expect(await reads.cursors == [nil, "first"])
        #expect(page.rows.map(\.history.id) == ["first"] && page.hasMore)
        let next = try await page.appending(matching: query, count: 1, read: read)
        #expect(await reads.cursors == [nil, "first", "first"])
        #expect(next.rows.map(\.history.id) == ["first", "second"])
    }

    @Test func aVisibleOrUnrequestedAnchorSkipsTheProbeAndAFailedProbeKeepsThePrefix() async throws {
        enum ReadFailure: Error { case unavailable }
        let newest = record("first", title: "Harbor", date: .now)
        let row = LibraryHistoryPolicy.row(for: newest, metadata: [:], cachedEpisodes: [:])
        let missing = LibraryHistoryPolicy.Identity(mediaID: "missing", episode: .movie)
        let reads = ReadLog()
        let read: @Sendable (LibraryHistoryCursor?) async throws -> LibraryHistoryBatch = { cursor in
            await reads.record(cursor?.id)
            guard cursor == nil else { throw ReadFailure.unavailable }
            return .init(entries: [entry(newest)], metadata: [:], episodes: [:], hasMore: true)
        }
        for anchor in [row.id, nil, missing] {
            let loaded = try await LibraryHistoryPage.reloading(matching: .init(""), count: 1, restoring: anchor, read: read)
            #expect(loaded.rows.map(\.id) == [row.id] && loaded.hasMore)
        }
        #expect(await reads.cursors == [nil, nil, nil, "first"])
    }

    @Test func aCancelledRestorationCannotDeliverItsPrefixOrLateAnchor() async {
        let newest = record("first", title: "Harbor", date: .now)
        let target = record("target", title: "Harbor", date: .distantPast)
        let anchor = LibraryHistoryPolicy.row(for: target, metadata: [:], cachedEpisodes: [:]).id
        let task = Task {
            try await LibraryHistoryPage.reloading(matching: .init(""), count: 1, restoring: anchor) { cursor in
                if cursor != nil { withUnsafeCurrentTask { $0?.cancel() } }
                return .init(entries: [entry(cursor == nil ? newest : target)], metadata: [:], episodes: [:], hasMore: cursor == nil)
            }
        }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }

    private actor ReadLog {
        private(set) var cursors: [String?] = []

        func record(_ value: String?) { cursors.append(value) }
    }

    private func record(_ id: String, media: String? = nil, episode: String? = nil,
                        title: String, date: Date) -> WatchHistory {
        WatchHistory(id: id, mediaId: media ?? "media-\(id)", episodeId: episode, title: title,
                     progress: 73, duration: 600, watchedAt: date, isCompleted: false)
    }

    private func entry(_ history: WatchHistory) -> LibraryHistoryBatch.Entry {
        .init(record: history, cursor: .init(watchedAt: history.watchedAt.databaseValue, id: history.id))
    }
}
