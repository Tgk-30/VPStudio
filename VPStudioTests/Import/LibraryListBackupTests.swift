import Foundation
import GRDB
import Testing
@testable import VPStudio

@Suite("Watchlist and Favorites backup")
struct LibraryListBackupTests {
    private let movie = "movie-omdb-tt1234567"
    private let show = "series-tmdb-126"
    private let moment = Date(timeIntervalSince1970: 1_774_000_000.125)

    @Test func fileRoundTripKeepsSiblingOrderNestedEmptyFoldersAndExactMemberships() async throws {
        let original = try await database()
        let titles = [MediaItem(id: movie, type: .movie, title: "Long Weekend", year: 2024, posterPath: "/safe-archive-poster.jpg",
                          overview: "fixture-only-detail"),
                      MediaItem(id: show, type: .series, title: "Against the Tide",
                          backdropPath: "https://image.tmdb.org/t/p/w1280/hidden.jpg?signature=fixture-secret")]
        let folders = [
            folder("north", "North", parent: root(.watchlist), order: 0),
            folder("south", "South", parent: root(.watchlist), order: 1),
            folder("north-queue", "Queue", parent: "north", order: 9),
            folder("north-empty", "Empty Later", parent: "north-queue", order: 10),
            folder("south-queue", "Queue", parent: "south", order: 11),
            folder("empty-favorites", "Empty Favorites", list: .favorites, parent: root(.favorites), order: 12)
        ]
        let memberships = [
            entry("e1", movie, folder: "north-queue"),
            entry("e2", movie, folder: root(.watchlist)),
            entry("e3", show, folder: "south-queue"),
            entry("e4", movie, list: .favorites, folder: root(.favorites))
        ]
        try await seed(db: original, titles: titles, folders: folders, entries: memberships)
        let data = try await backupService(original).export()
        let text = try #require(String(data: data, encoding: .utf8))
        #expect(text.contains("safe-archive-poster.jpg"))
        #expect(!text.contains("fixture-secret") && !text.contains("fixture-only-detail"))
        #expect(!text.contains("north-queue"))

        let file = try fixtureFile(data, name: "backup.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let archived = try LibraryListBackup.read(file)
        #expect(archived.folders.count == 6)
        #expect(archived.count(.watchlist) == 3 && archived.count(.favorites) == 1)

        let restored = try await database()
        #expect(try await restored.fetchLibraryEntries(listType: .watchlist).isEmpty)
        let report = try await backupService(restored).restore(archived, reviewedAt: 0)
        #expect(report == .init(createdFolders: 6, addedEntries: 4, existingEntries: 0))
        #expect(try Data(contentsOf: file) == data)
        let saved = try await restored.fetchAllLibraryFolders()
        let north = try #require(saved.first { $0.name == "North" })
        let south = try #require(saved.first { $0.name == "South" })
        #expect(north.sortOrder < south.sortOrder)
        let northQueue = try #require(saved.first { $0.name == "Queue" && $0.parentId == north.id })
        let southQueue = try #require(saved.first { $0.name == "Queue" && $0.parentId == south.id })
        #expect(saved.contains { $0.name == "Empty Later" && $0.parentId == northQueue.id })
        #expect(saved.contains { $0.name == "Empty Favorites" && $0.listType == .favorites })
        let watchlist = try await restored.fetchLibraryEntries(listType: .watchlist)
        #expect(watchlist.count == 3)
        #expect(watchlist.filter { $0.mediaId == movie }.map(\.folderId).sorted() == [root(.watchlist), northQueue.id].sorted())
        #expect(watchlist.first { $0.mediaId == show }?.folderId == southQueue.id)
        #expect(watchlist.allSatisfy { $0.addedAt == moment && $0.releaseDateHint == "2027-01-17" })
        #expect(try await restored.fetchMediaItem(id: movie)?.title == "Long Weekend")
        #expect(try await restored.fetchMediaItem(id: show)?.backdropPath == nil)
        #expect(try await restored.fetchLibraryEntries(listType: .history).isEmpty)
        #expect(try await original.fetchLibraryEntries(listType: .watchlist).count == 3)
    }

    @Test func mergingDoesNotOverwriteExistingFoldersEntriesMetadataOrSettings() async throws {
        let db = try await database()
        let keptFolder = folder("keep", "NORTH", parent: root(.watchlist), order: 30)
        let otherFolder = folder("other", "Elsewhere", parent: root(.watchlist), order: 40)
        let keptRow = UserLibraryEntry(id: "kept-row", mediaId: movie, folderId: keptFolder.id, listType: .watchlist,
            addedAt: moment.addingTimeInterval(-10), customListName: "Local note")
        let kept = MediaItem(id: movie, type: .movie, title: "Retained Metadata", overview: "Retained synopsis")
        try await seed(db: db, titles: [kept], folders: [keptFolder, otherFolder], entries: [keptRow])
        try await db.setSetting(key: "backup-isolation-fixture", value: "Keep this setting")

        let document = LibraryListBackup(exportedAt: moment,
            folders: [
                .init(key: "1", list: .watchlist, parent: nil, name: "North"),
                .init(key: "2", list: .watchlist, parent: "1", name: "New Nested Folder")
            ],
            titles: [.init(id: movie, item: .init(id: movie, type: .movie, title: "Do Not Replace"))],
            entries: [archiveEntry(movie, folder: "1"), archiveEntry(movie, folder: "2")])
        let service = backupService(db)
        let summary = try await service.restore(document, reviewedAt: 0)
        #expect(summary == .init(createdFolders: 1, addedEntries: 1, existingEntries: 1))
        let folderSnapshot = try await db.fetchAllLibraryFolders()
        #expect(folderSnapshot.contains(keptFolder) && folderSnapshot.contains(otherFolder))
        let new = try #require(folderSnapshot.first { $0.name == "New Nested Folder" })
        #expect(new.parentId == keptFolder.id && new.sortOrder > otherFolder.sortOrder)
        let entrySnapshot = try await db.fetchLibraryEntries(listType: .watchlist)
        #expect(entrySnapshot.contains(keptRow))
        #expect(try await db.fetchMediaItem(id: movie) == kept)
        let repeated = try await service.restore(document, reviewedAt: 0)
        #expect(repeated == .init(createdFolders: 0, addedEntries: 0, existingEntries: 2))
        #expect(try await db.fetchAllLibraryFolders() == folderSnapshot)
        #expect(try await db.fetchLibraryEntries(listType: .watchlist) == entrySnapshot)
        #expect(try await db.getSetting(key: "backup-isolation-fixture") == "Keep this setting")
    }

    @Test func validLargeArchiveRestoresBeyondTheCSVImportFolderLimit() async throws {
        let source = try await database()
        let count = LibraryCSVImportService.maximumFoldersPerList + 1
        let parent = root(.watchlist)
        let folders = (0..<count).map { folder("filed-\($0)", "Folder \($0)", parent: parent, order: $0) }
        let lateFolder = try #require(folders.last)
        try await seed(db: source, titles: [], folders: folders, entries: [entry("latest", movie, folder: lateFolder.id)])
        let backup = try LibraryListBackup.decode(await backupService(source).export())
        #expect(backup.folders.count == count)

        let destination = try await database()
        let report = try await backupService(destination).restore(backup, reviewedAt: 0)
        #expect(report == .init(createdFolders: count, addedEntries: 1, existingEntries: 0))
        let restoredFolders = try await destination.fetchAllLibraryFolders()
        let restoredFolder = try #require(restoredFolders.first { $0.name == lateFolder.name })
        #expect(restoredFolder.parentId == parent && restoredFolder.sortOrder == lateFolder.sortOrder)
        #expect(try await destination.fetchLibraryEntries(listType: .watchlist).first?.folderId == restoredFolder.id)
    }

    @Test func closedLoopAndCrossListReferencesAreRejectedBeforeRestore() async throws {
        let db = try await database()
        let cyclic = LibraryListBackup(exportedAt: moment,
            folders: [.init(key: "1", list: .watchlist, parent: "2", name: "Parent"),
                      .init(key: "2", list: .watchlist, parent: "1", name: "Child")],
            titles: [], entries: [archiveEntry(movie, folder: "1")])
        let crossList = LibraryListBackup(exportedAt: moment,
            folders: [.init(key: "1", list: .favorites, parent: nil, name: "Favorites folder")],
            titles: [], entries: [archiveEntry(movie, folder: "1")])
        await #expect(throws: LibraryListBackupError.invalidContents) { try await backupService(db).restore(cyclic, reviewedAt: 0) }
        await #expect(throws: LibraryListBackupError.invalidContents) { try await backupService(db).restore(crossList, reviewedAt: 0) }
        #expect(try await db.fetchLibraryEntries(listType: .watchlist).isEmpty)
        #expect(try await db.fetchAllLibraryFolders().allSatisfy(\.isSystem))
    }

    @Test func staleReviewAndSecondInsertFailureCannotCommitPartialLists() async throws {
        let db = try await database()
        let service = backupService(db, generation: 7)
        let document = LibraryListBackup(exportedAt: moment,
            folders: [.init(key: "1", list: .watchlist, parent: nil, name: "Rollback folder")],
            titles: [.init(id: movie, item: .init(id: movie, type: .movie, title: "First insertion"))],
            entries: [archiveEntry(movie, folder: "1"), archiveEntry(show, folder: nil)])
        await #expect(throws: LibraryListBackupError.staleReview) {
            try await service.restore(document, reviewedAt: 6)
        }
        let forbidden = show
        try await db.writeInTransaction { db in
            try db.execute(sql: """
                CREATE TRIGGER refuse_second_backup_row BEFORE INSERT ON user_library
                WHEN NEW.mediaId = '\(forbidden)'
                BEGIN SELECT RAISE(ABORT, 'test fixture failure'); END
                """)
        }
        await #expect(throws: DatabaseError.self) { try await service.restore(document, reviewedAt: 7) }
        #expect(try await db.fetchMediaItem(id: movie) == nil)
        #expect(try await db.fetchAllLibraryFolders().allSatisfy(\.isSystem))
        #expect(try await db.fetchLibraryEntries(listType: .watchlist).isEmpty)
    }

    @Test func newerOrUnrelatedFilesCannotMasqueradeAsListBackups() throws {
        let data = Data(#"{"format":"vpstudio.saved-lists","version":2}"#.utf8)
        #expect(throws: LibraryListBackupError.unsupportedVersion) { try LibraryListBackup.decode(data) }
        #expect(throws: LibraryListBackupError.wrongFormat) { try LibraryListBackup.decode(Data(#"{"version":1,"entries":[]}"#.utf8)) }
        let file = try fixtureFile(Data(repeating: 0, count: LibraryListBackup.maximumBytes + 1), name: "too-big.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        #expect(throws: LibraryListBackupError.tooLarge) { try LibraryListBackup.read(file) }
    }

    @Test func exactLegacyRootAndBuiltInFolderMembershipsAreNotLost() async throws {
        let db = try await database()
        let old = entry("old-root", movie, folder: "")
        try await seed(db: db, titles: [], folders: [], entries: [old])
        let document = LibraryListBackup(exportedAt: moment, folders: [], titles: [], entries: [
            archiveEntry(movie, folder: nil),
            .init(mediaID: show, list: .favorites, folder: LibraryListBackup.watched, addedAt: moment,
                  customListName: nil, releaseDateHint: nil, renewalStatus: nil)
        ])
        let report = try await backupService(db).restore(document, reviewedAt: 0)
        #expect(report == .init(createdFolders: 0, addedEntries: 1, existingEntries: 1))
        #expect(try await db.fetchLibraryEntries(listType: .watchlist) == [old])
        #expect(try await db.fetchLibraryEntries(listType: .favorites).first?.folderId == LibraryFolder.watchedFolderID)
        let reexport = try LibraryListBackup.decode(await backupService(db).export())
        #expect(reexport.entries.count == 2 && reexport.entries.contains { $0.folder == LibraryListBackup.watched })
    }

    private func root(_ list: UserLibraryEntry.ListType) -> String {
        LibraryFolder.systemFolderID(for: list)
    }

    private func entry(_ id: String, _ title: String, list: UserLibraryEntry.ListType = .watchlist,
                       folder: String) -> UserLibraryEntry {
        .init(id: id, mediaId: title, folderId: folder, listType: list, addedAt: moment, releaseDateHint: "2027-01-17")
    }

    private func folder(_ id: String, _ name: String, list: UserLibraryEntry.ListType = .watchlist,
                        parent: String, order: Int) -> LibraryFolder {
        .init(id: id, name: name, parentId: parent, listType: list, sortOrder: order, createdAt: moment, updatedAt: moment)
    }

    private func archiveEntry(_ title: String, folder: String?) -> LibraryListBackup.Entry {
        .init(mediaID: title, list: .watchlist, folder: folder, addedAt: moment, customListName: nil,
            releaseDateHint: nil, renewalStatus: nil)
    }

    private func database() async throws -> DatabaseManager {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        return db
    }

    private func backupService(_ db: DatabaseManager, generation: UInt64 = 0) -> LibraryListBackupService {
        .init(database: db, mutationGeneration: { generation })
    }

    private func seed(db: DatabaseManager, titles: [MediaItem], folders: [LibraryFolder], entries: [UserLibraryEntry]) async throws {
        try await db.writeInTransaction { db in
            for title in titles { try title.insert(db) }
            for folder in folders { try folder.insert(db) }
            for entry in entries { try entry.insert(db) }
        }
    }

    private func fixtureFile(_ data: Data, name: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("VPStudio-ListBackup-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(name)
        try data.write(to: url, options: .atomic)
        return url
    }
}
