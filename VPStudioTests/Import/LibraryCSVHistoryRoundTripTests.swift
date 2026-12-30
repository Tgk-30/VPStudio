import Foundation
import GRDB
import Testing
@testable import VPStudio

@Suite("Library History CSV round trip")
struct LibraryCSVHistoryRoundTripTests {
    private let series = "series-omdb-tt1000001"
    private let secondSeries = "series-tmdb-31001"
    private let episodeA = "episode-omdb-tt2000011"
    private let episodeB = "episode-omdb-tt2000012"
    private let date = Date(timeIntervalSince1970: 1_750_000_000.125)

    @Test func renamedExportPreservesEpisodesAndRewatchesWithoutAddingToWatchlist() async throws {
        let source = try await makeDatabase()
        let destination = try await makeDatabase()
        let a = history(id: "a", episode: episodeA, time: date, progress: 123.125)
        let rewatch = history(id: "rewatch", episode: episodeA, time: date.addingTimeInterval(0.5), progress: 222.75)
        let b = history(id: "b", episode: episodeB, time: date, progress: 223.25)
        let tmdb = WatchHistory(id: "tmdb", mediaId: secondSeries, episodeId: "31001-s0e3",
            title: "TMDb-only series", progress: 88.625, duration: 250, watchedAt: date, isCompleted: true)
        let episodicIDs = [a, rewatch, b, tmdb]
        let ongoing = history(id: "resume", episode: episodeB, time: date.addingTimeInterval(100),
            progress: 61, completed: false)

        try await source.writeInTransaction { db in
            try MediaItem(id: series, type: .series, title: "Series, The").insert(db)
            try Episode(id: episodeA, mediaId: series, seasonNumber: 1, episodeNumber: 1).insert(db)
            try Episode(id: episodeB, mediaId: series, seasonNumber: 2, episodeNumber: 1).insert(db)
            for row in episodicIDs + [ongoing] { try row.insert(db) }
        }
        try await destination.writeInTransaction { db in try ongoing.insert(db) }

        let (directory, export) = try await LibraryCSVExportService(database: source).exportAll()
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(export.filesWritten == 1 && export.totalItemsExported == 4)
        let original = directory.appendingPathComponent("History.csv")
        let renamed = directory.appendingPathComponent("Favorites - December.csv")
        let csv = try String(contentsOf: original, encoding: .utf8)
        #expect(!csv.contains("private-stream.invalid") && !csv.contains("not-for-export") && !csv.contains("resume-frame"))
        try FileManager.default.moveItem(at: original, to: renamed)

        let importer = LibraryCSVImportService(database: destination)
        let options = LibraryCSVImportOptions(importRatings: false, targetFolderName: "No folder",
            inferLegacyDestinationFromFilename: true)
        let result = try await importer.importCSV(from: renamed, options: options)
        #expect(result.detectedFormat == .vpstudioHistory)
        #expect(result.historyImported == 4 && result.rowsSkipped == 0)
        #expect(result.watchlistImported == 0 && result.favoritesImported == 0 && result.targetFolderID == nil)

        let records = try await destination.fetchWatchHistory()
        #expect(records.count == 5)
        for expected in episodicIDs {
            let restored = try #require(records.first {
                $0.mediaId == expected.mediaId && $0.episodeId == expected.episodeId &&
                    abs($0.watchedAt.timeIntervalSince(expected.watchedAt)) < 0.0015
            })
            #expect(restored.isCompleted && restored.progress == expected.progress && restored.duration == expected.duration)
            #expect(restored.streamURL == nil && restored.recoveryContextJSON == nil && restored.lastFrameImagePath == nil)
        }
        #expect(records.first { $0.id == ongoing.id } == ongoing)
        let cached = try await destination.cachedEpisodesForWatchHistory(records)
        let secondEpisode = try #require(records.first { $0.episodeId == episodeB && $0.isCompleted })
        #expect(cached[secondEpisode.id]?.seasonNumber == 2 && cached[secondEpisode.id]?.episodeNumber == 1)
        #expect(try await destination.fetchMediaItem(id: secondSeries)?.type == .series)
        #expect(try await destination.fetchLibraryEntries(listType: .watchlist).isEmpty)
        #expect(try await destination.fetchLibraryEntries(listType: .favorites).isEmpty)
        let repeatResult = try await importer.importCSV(from: renamed, options: options)
        #expect(repeatResult.historyImported == 0)
        #expect(try await destination.fetchWatchHistory() == records)
        let reimportOnOriginal = try await LibraryCSVImportService(database: source).importCSV(from: renamed, options: options)
        #expect(reimportOnOriginal.historyImported == 0)
    }

    @Test func explicitDestinationAndLegacyAutoRoutingRetainTheirMeaning() async throws {
        let source = try await makeDatabase()
        let database = try await makeDatabase()
        let watch = history(id: "watch", episode: episodeA, time: date, progress: 180)
        try await source.writeInTransaction { db in try watch.insert(db) }
        let (directory, _) = try await LibraryCSVExportService(database: source).exportAll()
        defer { try? FileManager.default.removeItem(at: directory) }
        let historyFile = directory.appendingPathComponent("History.csv")
        let importer = LibraryCSVImportService(database: database)
        let result = try await importer.importCSV(from: historyFile, options: .init(destination: .favorites))
        #expect(result.favoritesImported == 1 && result.historyImported == 0)
        #expect(try await database.fetchWatchHistory().isEmpty)

        let ratingsFile = directory.appendingPathComponent("Ratings.csv")
        try "Const,Title,Title Type,Your Rating\ntt2356911,Not a favorite,movie,2\n"
            .write(to: ratingsFile, atomically: true, encoding: .utf8)
        let settingsAuto = try await importer.importCSV(from: ratingsFile)
        #expect(settingsAuto.watchlistImported == 1 && settingsAuto.favoritesImported == 0)
        let libraryAuto = try await importer.importCSV(from: ratingsFile, options: .init(inferLegacyDestinationFromFilename: true))
        #expect(libraryAuto.watchlistImported == 0 && libraryAuto.favoritesImported == 1)
    }

    @Test func rejectsWrongSeriesAndCorruptRowsWithoutWritingFallbackCompletions() async throws {
        let database = try await makeDatabase()
        let time = Int64(date.timeIntervalSince1970 * 1_000)
        let header = "Const,Title,Title Type," + LibraryCSVHistory.Column.allCases.map(\.rawValue).joined(separator: ",")
        let rows = [
            "tt1000001,Conflicts with catalog,tvSeries,1,\(episodeA),1,1,\(time),30,180,",
            "tt1000001,Wrong format,tvSeries,2,\(episodeB),2,1,\(time),30,180,",
            "tt1000001,Bad timestamp,tvSeries,1,\(episodeB),2,1,,30,180,",
            "tt1000001,Wrong coordinate,tvSeries,1,vp-s0e2,2,1,\(time),30,180,",
            "tt1000001,Nonfinite,tvSeries,1,\(episodeB),2,1,\(time),nan,180,",
            "tt1000001,Unsafe ID,tvSeries,1,https://private-stream.invalid/,2,1,\(time),30,180,",
            "tt1000001,Missing type,,1,,,,\(time),30,180,",
            "tt1000001,Good row,tvSeries,1,\(episodeB),2,1,\(time),62.25,180,"
        ]
        let csv = try writeCSV(([header] + rows).joined(separator: "\r\n"))
        defer { try? FileManager.default.removeItem(at: csv) }
        try await database.writeInTransaction { db in
            try Episode(id: episodeA, mediaId: secondSeries, seasonNumber: 1, episodeNumber: 1).insert(db)
        }
        let service = LibraryCSVImportService(database: database)
        let result = try await service.importCSV(from: csv)
        #expect(result.rowsSkipped == 7 && result.historyImported == 1)
        let history = try await database.fetchWatchHistory()
        #expect(history.map(\.episodeId) == [episodeB])
        let existingEpisodeID = episodeA
        let owner = try await database.writeInTransaction { db in
            try Episode.fetchOne(db, key: existingEpisodeID)?.mediaId
        }
        #expect(owner == secondSeries)

        let partial = try writeCSV("Const,Title,Title Type,VPStudio History Version\ntt1000001,Title,tvSeries,1")
        defer { try? FileManager.default.removeItem(at: partial) }
        await #expect(throws: LibraryCSVHistory.FormatError.self) { try await service.importCSV(from: partial) }
        #expect(try await database.fetchWatchHistory() == history)
    }

    @Test func writeFailureRollsBackEpisodeCatalogAndMediaAsWellAsActivity() async throws {
        let database = try await makeDatabase()
        let time = Int64(date.timeIntervalSince1970 * 1_000)
        let header = "Const,Title,Title Type," + LibraryCSVHistory.Column.allCases.map(\.rawValue).joined(separator: ",")
        let csv = try writeCSV("""
        \(header)
        tt1000001,First,tvSeries,1,\(episodeA),1,1,\(time),30,180,
        tt1000001,Second,tvSeries,1,\(episodeB),2,1,\(time),30,180,
        """)
        defer { try? FileManager.default.removeItem(at: csv) }
        try await database.writeInTransaction { db in
            try db.execute(sql: """
                CREATE TRIGGER reject_second BEFORE INSERT ON watch_history WHEN NEW.title = 'Second'
                BEGIN SELECT RAISE(ABORT, 'injected history failure'); END
                """)
        }
        let service = LibraryCSVImportService(database: database)
        await #expect(throws: DatabaseError.self) { try await service.importCSV(from: csv) }
        #expect(try await database.fetchWatchHistory().isEmpty)
        #expect(try await database.fetchMediaItem(id: series) == nil)
        #expect(try await database.writeInTransaction { try Episode.fetchCount($0) } == 0)
    }

    private func makeDatabase() async throws -> DatabaseManager {
        let database = try DatabaseManager(inMemoryNamed: "csv-history-\(UUID())")
        try await database.migrate()
        return database
    }

    private func history(id: String, episode: String, time: Date, progress: Double, completed: Bool = true) -> WatchHistory {
        WatchHistory(id: id, mediaId: series, episodeId: episode, title: "The episode",
            progress: progress, duration: 300, streamURL: "https://private-stream.invalid/",
            lastFrameImagePath: "/tmp/resume-frame.jpg", recoveryContextJSON: "not-for-export",
            watchedAt: time, isCompleted: completed)
    }

    private func writeCSV(_ text: String) throws -> URL {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).csv")
        try text.write(to: file, atomically: true, encoding: .utf8)
        return file
    }
}
