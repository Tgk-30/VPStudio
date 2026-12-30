import Foundation
import GRDB

struct LibraryListRestoreSummary: Equatable, Sendable {
    var createdFolders = 0
    var addedEntries = 0
    var existingEntries = 0
    var changed: Bool { createdFolders > 0 || addedEntries > 0 }
}

struct LibraryListBackupService: Sendable {
    let database: DatabaseManager
    let mutationGeneration: @Sendable () -> UInt64

    private static let storedLists = ["watchlist", "favorites", "custom"]

    func export() async throws -> Data {
        try await database.readSnapshot { db in
            let folders = try LibraryFolder.filter(Self.storedLists.contains(LibraryFolder.Columns.listType))
                .order(LibraryFolder.Columns.sortOrder, LibraryFolder.Columns.name, LibraryFolder.Columns.id)
                .limit(LibraryListBackup.maximumFolders + 5).fetchAll(db)
            let entries = try UserLibraryEntry.filter(Self.storedLists.contains(UserLibraryEntry.Columns.listType))
                .order(UserLibraryEntry.Columns.addedAt, UserLibraryEntry.Columns.id)
                .limit(LibraryListBackup.maximumEntries + 1).fetchAll(db)
            guard folders.count < LibraryListBackup.maximumFolders + 5,
                  entries.count <= LibraryListBackup.maximumEntries else { throw LibraryListBackupError.tooLarge }
            let document = try Self.makeBackup(folders: folders, entries: entries) { ids in
                try MediaItem.filter(ids.contains(MediaItem.Columns.id)).fetchAll(db)
            }
            return try document.encoded()
        }
    }

    private struct FolderLocation: Hashable {
        let list: UserLibraryEntry.ListType
        let parent: String
    }

    private struct FolderIdentity: Hashable {
        let location: FolderLocation
        let nameKey: String

        init(list: UserLibraryEntry.ListType, parent: String, name: String) {
            location = .init(list: list, parent: parent)
            nameKey = LibraryListBackup.folderNameKey(name)
        }
    }

    private static func makeBackup(
        folders: [LibraryFolder], entries: [UserLibraryEntry], readTitles: ([String]) throws -> [MediaItem]
    ) throws -> LibraryListBackup {
        let roots = LibraryListBackup.List.allCases.map { LibraryFolder.systemFolderID(for: $0.type) }
        let named = folders.filter {
            !roots.contains($0.id) && $0.id != LibraryFolder.watchedFolderID && $0.id != LibraryFolder.releaseWaitFolderID
        }
        guard named.count <= LibraryListBackup.maximumFolders,
              named.allSatisfy({ !$0.isSystem && $0.folderKind == .manual }) else {
            throw LibraryListBackupError.invalidContents
        }
        let children = Dictionary(grouping: named) {
            FolderLocation(list: $0.listType, parent: $0.parentId ?? LibraryFolder.systemFolderID(for: $0.listType))
        }
        var references: [String: LibraryListBackup.Folder] = [:]
        var output: [LibraryListBackup.Folder] = []
        for list in LibraryListBackup.List.allCases {
            var queue = [LibraryFolder.systemFolderID(for: list.type)]
            var cursor = 0
            while cursor < queue.count {
                let parent = queue[cursor]
                for folder in children[.init(list: list.type, parent: parent)] ?? [] {
                    let row = LibraryListBackup.Folder(key: String(output.count + 1), list: list,
                        parent: references[parent]?.key, name: folder.name)
                    references[folder.id] = row
                    output.append(row)
                    queue.append(folder.id)
                }
                cursor += 1
            }
        }
        guard output.count == named.count else { throw LibraryListBackupError.invalidContents }

        let archivedEntries = try entries.map { entry -> LibraryListBackup.Entry in
            guard let list = LibraryListBackup.List(rawValue: entry.listType.rawValue) else {
                throw LibraryListBackupError.invalidContents
            }
            let folder: String?
            switch entry.folderId {
            case LibraryFolder.systemFolderID(for: list.type), "": folder = nil
            case LibraryFolder.watchedFolderID where list == .favorites: folder = LibraryListBackup.watched
            case LibraryFolder.releaseWaitFolderID where list == .favorites: folder = LibraryListBackup.releaseWait
            default:
                guard let reference = references[entry.folderId], reference.list == list else {
                    throw LibraryListBackupError.invalidContents
                }
                folder = reference.key
            }
            return .init(mediaID: entry.mediaId, list: list, folder: folder, addedAt: entry.addedAt,
                customListName: entry.customListName, releaseDateHint: entry.releaseDateHint, renewalStatus: entry.renewalStatus)
        }
        let ids = Set(archivedEntries.map(\.mediaID)).sorted()
        var titles: [LibraryListBackup.Title] = []
        for start in stride(from: 0, to: ids.count, by: 400) {
            let batch = Array(ids[start..<min(start + 400, ids.count)])
            titles += try readTitles(batch).map { .init(id: $0.id, item: $0) }
        }
        return .init(folders: output, titles: titles.sorted { $0.id < $1.id }, entries: archivedEntries)
    }

    func restore(_ backup: LibraryListBackup, reviewedAt generation: UInt64) async throws -> LibraryListRestoreSummary {
        try Task.checkCancellation()
        let current = mutationGeneration
        guard current() == generation else { throw LibraryListBackupError.staleReview }
        return try await database.writeInTransaction { db in
            func checkCurrent() throws {
                try Task.checkCancellation()
                guard current() == generation else { throw LibraryListBackupError.staleReview }
            }
            try checkCurrent()
            try backup.validate()
            try DatabaseManager.ensureSystemLibraryFoldersForImport(in: db)
            let folders = try LibraryFolder.filter(Self.storedLists.contains(LibraryFolder.Columns.listType))
                .filter(LibraryFolder.Columns.isSystem == false).fetchAll(db)
            var byIdentity = Dictionary(grouping: folders) {
                FolderIdentity(list: $0.listType, parent: $0.parentId ?? LibraryFolder.systemFolderID(for: $0.listType),
                               name: $0.name)
            }
            let byList = Dictionary(grouping: folders, by: \.listType)
            var counts = byList.mapValues(\.count)
            var highest = byList.mapValues { $0.map(\.sortOrder).max() ?? -1 }
            var destinations: [String: String] = [:]
            var summary = LibraryListRestoreSummary()

            for folder in backup.folders {
                try checkCurrent()
                let list = folder.list.type
                let root = LibraryFolder.systemFolderID(for: list)
                let parent = folder.parent.flatMap { destinations[$0] } ?? root
                let identity = FolderIdentity(list: list, parent: parent, name: folder.name)
                if let matches = byIdentity[identity], let existing = matches.first {
                    guard matches.count == 1, existing.folderKind == .manual else {
                        throw LibraryListBackupError.folderConflict
                    }
                    destinations[folder.key] = existing.id
                    continue
                }
                guard counts[list, default: 0] < LibraryListBackup.maximumFolders else {
                    throw LibraryListBackupError.tooLarge
                }
                let (nextOrder, overflow) = (highest[list] ?? -1).addingReportingOverflow(1)
                guard !overflow else { throw LibraryListBackupError.folderConflict }
                let created = LibraryFolder(id: UUID().uuidString, name: folder.name, parentId: parent,
                    listType: list, sortOrder: nextOrder)
                try created.insert(db)
                byIdentity[identity] = [created]
                counts[list, default: 0] += 1
                highest[list] = nextOrder
                destinations[folder.key] = created.id
                summary.createdFolders += 1
            }

            let titles = Dictionary(uniqueKeysWithValues: backup.titles.map { ($0.id, $0) })
            for (index, entry) in backup.entries.enumerated() {
                if index % 64 == 0 { try checkCurrent() }
                let list = entry.list.type
                let folderID: String
                switch entry.folder {
                case LibraryListBackup.watched?:
                    folderID = try Self.systemFolder(.watched, in: db)
                case LibraryListBackup.releaseWait?:
                    folderID = try Self.systemFolder(.releaseWait, in: db)
                case let key?:
                    guard let target = destinations[key] else { throw LibraryListBackupError.invalidContents }
                    folderID = target
                case nil:
                    folderID = LibraryFolder.systemFolderID(for: list)
                }

                let mediaID = entry.mediaID
                let listValues = list == .favorites ? [list.rawValue, "custom"] : [list.rawValue]
                let folderValues = folderID == LibraryFolder.systemFolderID(for: list) ? [folderID, ""] : [folderID]
                if try UserLibraryEntry
                    .filter(UserLibraryEntry.Columns.mediaId == mediaID)
                    .filter(listValues.contains(UserLibraryEntry.Columns.listType))
                    .filter(folderValues.contains(UserLibraryEntry.Columns.folderId))
                    .fetchCount(db) > 0 {
                    summary.existingEntries += 1
                    continue
                }
                if let title = titles[mediaID], try MediaItem.fetchOne(db, key: mediaID) == nil {
                    try title.mediaItem.insert(db)
                }
                try UserLibraryEntry(id: UUID().uuidString, mediaId: mediaID, folderId: folderID,
                    listType: list, addedAt: entry.addedAt, customListName: entry.customListName,
                    releaseDateHint: entry.releaseDateHint, renewalStatus: entry.renewalStatus).insert(db)
                summary.addedEntries += 1
            }
            try checkCurrent()
            return summary
        }
    }

    private static func systemFolder(_ kind: LibraryFolder.FolderKind, in db: Database) throws -> String {
        let watched = kind == .watched
        let id = watched ? LibraryFolder.watchedFolderID : LibraryFolder.releaseWaitFolderID
        if let folder = try LibraryFolder.fetchOne(db, key: id) {
            guard folder.listType == .favorites && folder.folderKind == kind else { throw LibraryListBackupError.folderConflict }
        } else {
            try LibraryFolder(id: id, name: watched ? "Watched" : "Release Wait",
                parentId: LibraryFolder.systemFolderID(for: .favorites), listType: .favorites,
                folderKind: kind, isSystem: true).insert(db)
        }
        return id
    }
}
