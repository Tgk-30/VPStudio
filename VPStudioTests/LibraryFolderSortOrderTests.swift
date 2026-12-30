import Testing
import Foundation
import GRDB
@testable import VPStudio

private func makeTemporaryDatabase(named fileName: String) async throws -> (DatabaseManager, URL) {
    let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    let database = try DatabaseManager(inMemoryNamed: "\(fileName)-\(UUID().uuidString)")
    try await database.migrate()
    return (database, tempDir)
}

@Suite(.serialized)
struct LibraryFolderSortOrderTests {
    @Test(arguments: [UserLibraryEntry.ListType.watchlist, .favorites])
    func movingAndRenamingAFolderKeepsEntriesChildrenAndOrdering(listType: UserLibraryEntry.ListType) async throws {
        let db = try DatabaseManager(inMemoryNamed: "folder-edit-\(UUID())")
        try await db.migrate()
        let root = try await db.fetchSystemLibraryFolderID(listType: listType)
        let branch = try await db.saveManualLibraryFolder(name: "Movie Night", listType: listType, parentID: root, maximumFolderCount: 256)
        let destination = try await db.saveManualLibraryFolder(name: "Collections", listType: listType, parentID: root, maximumFolderCount: 256)
        let child = try await db.saveManualLibraryFolder(name: "Science Fiction", listType: listType, parentID: branch.id, maximumFolderCount: 256)
        let sample = UserLibraryEntry(id: "nested-title", mediaId: "tt0123456", folderId: child.id, listType: listType,
            addedAt: Date(timeIntervalSince1970: 1_700_000_000), customListName: "Preserve me")
        try await db.addToLibrary(sample)

        let before = try #require(try await db.fetchAllLibraryFolders(listType: listType).first { $0.id == branch.id })
        let renamed = try await db.saveManualLibraryFolder(id: branch.id, name: "  Weekend Cinema  ", listType: listType,
            parentID: destination.id, maximumFolderCount: 256)
        let after = try await db.fetchAllLibraryFolders(listType: listType)
        #expect(renamed.id == branch.id && renamed.name == "Weekend Cinema" && renamed.parentId == destination.id)
        #expect(renamed.createdAt == before.createdAt && renamed.sortOrder == before.sortOrder)
        #expect(after.first { $0.id == child.id }?.parentId == branch.id)
        #expect(LibraryFolderLabelPolicy.fullPathsByID(in: after)[child.id] == "Collections › Weekend Cinema › Science Fiction")
        #expect(try await db.fetchLibraryEntries(listType: listType, folderId: child.id) == [sample])
    }

    @Test func folderEditorRejectsDuplicateSiblingsButAllowsTheSameNameUnderAnotherParent() async throws {
        let db = try DatabaseManager(inMemoryNamed: "folder-edit-\(UUID())")
        try await db.migrate()
        let root = try await db.fetchSystemLibraryFolderID(listType: .watchlist)
        let parent = try await db.saveManualLibraryFolder(name: "Family", listType: .watchlist, parentID: root, maximumFolderCount: 256)
        let first = try await db.saveManualLibraryFolder(name: "TV", listType: .watchlist, parentID: root, maximumFolderCount: 256)
        let second = try await db.saveManualLibraryFolder(name: "TV", listType: .watchlist, parentID: parent.id, maximumFolderCount: 256)
        #expect(first.id != second.id)
        let before = try await db.fetchAllLibraryFolders(listType: .watchlist)
        await #expect(throws: LibraryFolderEditError.duplicateName) {
            _ = try await db.saveManualLibraryFolder(name: " tv ", listType: .watchlist, parentID: parent.id, maximumFolderCount: 256)
        }
        await #expect(throws: LibraryFolderEditError.duplicateName) {
            _ = try await db.saveManualLibraryFolder(id: second.id, name: "TV", listType: .watchlist, parentID: root, maximumFolderCount: 256)
        }
        #expect(try await db.fetchAllLibraryFolders(listType: .watchlist) == before)
        let caseChange = try await db.saveManualLibraryFolder(id: first.id, name: "Tv", listType: .watchlist,
            parentID: root, maximumFolderCount: 256)
        #expect(caseChange.id == first.id && caseChange.name == "Tv")
    }

    @Test func folderEditorRejectsProtectedMissingCrossListAndCyclicLocations() async throws {
        let db = try DatabaseManager(inMemoryNamed: "folder-edit-\(UUID())")
        try await db.migrate()
        let root = try await db.fetchSystemLibraryFolderID(listType: .watchlist)
        let otherRoot = try await db.fetchSystemLibraryFolderID(listType: .favorites)
        let parent = try await db.saveManualLibraryFolder(name: "Parent", listType: .watchlist, parentID: root, maximumFolderCount: 256)
        let child = try await db.saveManualLibraryFolder(name: "Child", listType: .watchlist, parentID: parent.id, maximumFolderCount: 256)
        let before = try await db.fetchAllLibraryFolders(listType: .watchlist)
        for location in [parent.id, child.id, otherRoot, "already-deleted"] {
            await #expect(throws: LibraryFolderEditError.invalidLocation) {
                _ = try await db.saveManualLibraryFolder(id: parent.id, name: "Moved", listType: .watchlist,
                    parentID: location, maximumFolderCount: 256)
            }
        }
        for id in [root, "already-deleted"] {
            await #expect(throws: LibraryFolderEditError.unavailableFolder) {
                _ = try await db.saveManualLibraryFolder(id: id, name: "Changed", listType: .watchlist,
                    parentID: root, maximumFolderCount: 256)
            }
        }
        #expect(try await db.fetchAllLibraryFolders(listType: .watchlist) == before)
    }

    @Test func folderEditorCapacityDoesNotPreventAnExistingRename() async throws {
        let db = try DatabaseManager(inMemoryNamed: "folder-edit-\(UUID())")
        try await db.migrate()
        let root = try await db.fetchSystemLibraryFolderID(listType: .watchlist)
        let folder = try await db.saveManualLibraryFolder(name: "TV", listType: .watchlist, parentID: root, maximumFolderCount: 2)
        await #expect(throws: LibraryFolderEditError.folderLimit) {
            _ = try await db.saveManualLibraryFolder(name: "Next", listType: .watchlist, parentID: root, maximumFolderCount: 2)
        }
        await #expect(throws: LibraryFolderEditError.invalidName) {
            _ = try await db.saveManualLibraryFolder(name: "  ", listType: .watchlist, parentID: root, maximumFolderCount: 2)
        }
        let edited = try await db.saveManualLibraryFolder(id: folder.id, name: "Films", listType: .watchlist,
            parentID: root, maximumFolderCount: 2)
        #expect(edited.id == folder.id && edited.name == "Films")
    }

    @Test func createFolderAssignsIncrementingSortOrder() async throws {
        let (db, tempDir) = try await makeTemporaryDatabase(named: "folder-sort-create.sqlite")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let folderA = try await db.createLibraryFolder(name: "Alpha", listType: .watchlist)
        let folderB = try await db.createLibraryFolder(name: "Bravo", listType: .watchlist)
        let folderC = try await db.createLibraryFolder(name: "Charlie", listType: .watchlist)

        #expect(folderA.sortOrder == 0)
        #expect(folderB.sortOrder == 1)
        #expect(folderC.sortOrder == 2)
    }

    @Test func fetchAllLibraryFoldersRespectsSortOrder() async throws {
        let (db, tempDir) = try await makeTemporaryDatabase(named: "folder-sort-fetch.sqlite")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Create folders in reverse alphabetical order
        _ = try await db.createLibraryFolder(name: "Zebra", listType: .watchlist)
        _ = try await db.createLibraryFolder(name: "Alpha", listType: .watchlist)
        _ = try await db.createLibraryFolder(name: "Middle", listType: .watchlist)

        let folders = try await db.fetchAllLibraryFolders(listType: .watchlist)
        let manualFolders = folders.filter { !$0.isSystem }

        // Should be in creation order (sortOrder 0, 1, 2), not alphabetical
        #expect(manualFolders.count == 3)
        #expect(manualFolders[0].name == "Zebra")
        #expect(manualFolders[1].name == "Alpha")
        #expect(manualFolders[2].name == "Middle")
    }

    @Test func reorderLibraryFoldersSetsCorrectSortOrderValues() async throws {
        let (db, tempDir) = try await makeTemporaryDatabase(named: "folder-sort-reorder.sqlite")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let folderA = try await db.createLibraryFolder(name: "Alpha", listType: .favorites)
        let folderB = try await db.createLibraryFolder(name: "Bravo", listType: .favorites)
        let folderC = try await db.createLibraryFolder(name: "Charlie", listType: .favorites)

        // Reverse the order: C, B, A
        try await db.reorderLibraryFolders(
            ids: [folderC.id, folderB.id, folderA.id],
            listType: .favorites
        )

        let folders = try await db.fetchAllLibraryFolders(listType: .favorites)
        let manualFolders = folders.filter { !$0.isSystem }

        #expect(manualFolders.count == 3)
        #expect(manualFolders[0].name == "Charlie")
        #expect(manualFolders[1].name == "Bravo")
        #expect(manualFolders[2].name == "Alpha")
    }

    @Test func invalidReorderCannotPartiallyUpdateLegitimateFolders() async throws {
        let db = try DatabaseManager(inMemoryNamed: "folder-order-invalid-\(UUID())")
        try await db.migrate()
        let first = try await db.createLibraryFolder(name: "Alpha", listType: .watchlist)
        let second = try await db.createLibraryFolder(name: "Bravo", listType: .watchlist)
        let other = try await db.createLibraryFolder(name: "Elsewhere", listType: .favorites)
        let before = try await db.fetchAllLibraryFolders()
        for ids in [[second.id, "missing"], [second.id, other.id], [second.id, second.id]] {
            await #expect(throws: (any Error).self) {
                try await db.reorderLibraryFolders(ids: ids, listType: .watchlist)
            }
            #expect(try await db.fetchAllLibraryFolders() == before)
        }
        #expect(before.contains { $0.id == first.id })
    }

    @Test func orderDraftMovesByOnePositionWithoutTouchingItsOriginalOrder() {
        var draft = LibraryFolderOrderDraft(ids: ["a", "nested", "b"])
        #expect(!draft.isChanged && !draft.canMove("a", .earlier) && !draft.canMove("b", .later))
        draft.move("nested", .earlier)
        #expect(draft.ids == ["nested", "a", "b"] && draft.isChanged)
        draft.move("unknown", .later)
        draft.move("nested", .earlier)
        #expect(draft.ids == ["nested", "a", "b"])
        draft.move("nested", .later)
        #expect(draft.ids == draft.originalIDs && !draft.isChanged)
    }

    @Test(arguments: [UserLibraryEntry.ListType.watchlist, .favorites])
    func committedOrderSurvivesReopeningWithoutChangingLocationsOrMemberships(list: UserLibraryEntry.ListType) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("folder-order-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("library.sqlite").path
        let otherList: UserLibraryEntry.ListType = list == .watchlist ? .favorites : .watchlist
        let expected: [String]
        let member: UserLibraryEntry
        let otherBefore: [LibraryFolder]
        let hiddenBefore: LibraryFolder
        let initialParents: [String: String]
        do {
            let db = try DatabaseManager(path: path)
            try await db.migrate()
            let root = try await db.fetchSystemLibraryFolderID(listType: list)
            let alpha = try await db.saveManualLibraryFolder(name: "Alpha", listType: list, parentID: root, maximumFolderCount: 256)
            let branch = try await db.saveManualLibraryFolder(name: "Collections", listType: list, parentID: root, maximumFolderCount: 256)
            let child = try await db.saveManualLibraryFolder(name: "Films", listType: list, parentID: branch.id, maximumFolderCount: 256)
            let hidden = try await db.saveManualLibraryFolder(name: "Hidden", listType: list, parentID: root, maximumFolderCount: 256)
            // Compare stored snapshots on both sides of the write. SQLite
            // normalizes the precision of dates returned by folder creation.
            hiddenBefore = try #require(try await db.fetchAllLibraryFolders(listType: list).first { $0.id == hidden.id })
            _ = try await db.createLibraryFolder(name: "Other List", listType: otherList)
            otherBefore = try await db.fetchAllLibraryFolders(listType: otherList)
            initialParents = [alpha.id: root, branch.id: root, child.id: branch.id, hiddenBefore.id: root]
            member = UserLibraryEntry(id: "nested-title", mediaId: "tt0123456", folderId: child.id, listType: list,
                addedAt: Date(timeIntervalSince1970: 1_700_000_000), customListName: "Keep")
            try await db.addToLibrary(member)
            var draft = LibraryFolderOrderDraft(ids: [alpha.id, branch.id, child.id])
            draft.move(child.id, .earlier)
            draft.move(child.id, .earlier)
            let uncommitted = try await db.fetchAllLibraryFolders(listType: list).filter { !$0.isSystem }
            #expect(uncommitted.map(\.id) == [alpha.id, branch.id, child.id, hiddenBefore.id])
            try await db.reorderLibraryFolders(ids: draft.ids, listType: list, expectedOrder: draft.originalIDs)
            expected = draft.ids + [hiddenBefore.id]
        }
        let reopened = try DatabaseManager(path: path)
        let folders = try await reopened.fetchAllLibraryFolders(listType: list).filter { !$0.isSystem }
        #expect(folders.map(\.id) == expected)
        #expect(folders.last == hiddenBefore)
        #expect(folders.allSatisfy { $0.parentId == initialParents[$0.id] })
        #expect(try await reopened.fetchAllLibraryFolders(listType: otherList) == otherBefore)
        #expect(try await reopened.fetchLibraryEntries(listType: list, folderId: member.folderId) == [member])
    }

    @Test func staleOrderSnapshotCannotOverwriteANewerReorder() async throws {
        let db = try DatabaseManager(inMemoryNamed: "folder-order-stale-\(UUID())")
        try await db.migrate()
        let a = try await db.createLibraryFolder(name: "Alpha", listType: .watchlist)
        let b = try await db.createLibraryFolder(name: "Bravo", listType: .watchlist)
        let c = try await db.createLibraryFolder(name: "Charlie", listType: .watchlist)
        let original = [a.id, b.id, c.id]
        try await db.reorderLibraryFolders(ids: [b.id, a.id, c.id], listType: .watchlist, expectedOrder: original)
        let newer = try await db.fetchAllLibraryFolders(listType: .watchlist)
        await #expect(throws: LibraryFolderOrderError.foldersChanged) {
            try await db.reorderLibraryFolders(ids: [c.id, a.id, b.id], listType: .watchlist, expectedOrder: original)
        }
        #expect(try await db.fetchAllLibraryFolders(listType: .watchlist) == newer)
    }

    @Test func oldTiedRanksCanBeReorderedWithoutRewritingTheHiddenTail() async throws {
        let db = try DatabaseManager(inMemoryNamed: "folder-order-ties-\(UUID())")
        try await db.migrate()
        let a = try await db.createLibraryFolder(name: "Alpha", listType: .watchlist)
        let b = try await db.createLibraryFolder(name: "Bravo", listType: .watchlist)
        let tail = try await db.createLibraryFolder(name: "Charlie", listType: .watchlist)
        try await db.writeInTransaction { db in
            try db.execute(sql: "UPDATE library_folders SET sortOrder = 0 WHERE isSystem = 0")
        }
        let before = try await db.fetchAllLibraryFolders(listType: .watchlist)
        try await db.reorderLibraryFolders(ids: [b.id, a.id], listType: .watchlist, expectedOrder: [a.id, b.id])
        let after = try await db.fetchAllLibraryFolders(listType: .watchlist)
        #expect(after.filter { !$0.isSystem }.map(\.id) == [b.id, a.id, tail.id])
        #expect(after.first { $0.id == tail.id } == before.first { $0.id == tail.id })
    }

    @Test func writeFailureRollsBackTheWholeOrder() async throws {
        let db = try DatabaseManager(inMemoryNamed: "folder-order-rollback-\(UUID())")
        try await db.migrate()
        let a = try await db.createLibraryFolder(name: "Alpha", listType: .watchlist)
        let b = try await db.createLibraryFolder(name: "Bravo", listType: .watchlist)
        let before = try await db.fetchAllLibraryFolders(listType: .watchlist)
        try await db.writeInTransaction { db in
            try db.execute(sql: """
                CREATE TRIGGER reject_second_folder_rank BEFORE UPDATE OF sortOrder ON library_folders
                WHEN NEW.name = 'Alpha'
                BEGIN SELECT RAISE(ABORT, 'fixture rejected second update'); END;
                """)
        }
        await #expect(throws: (any Error).self) {
            try await db.reorderLibraryFolders(ids: [b.id, a.id], listType: .watchlist, expectedOrder: [a.id, b.id])
        }
        #expect(try await db.fetchAllLibraryFolders(listType: .watchlist) == before)
    }

    @Test func reorderPreservesSystemFolders() async throws {
        let (db, tempDir) = try await makeTemporaryDatabase(named: "folder-sort-system.sqlite")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let folderA = try await db.createLibraryFolder(name: "Alpha", listType: .watchlist)
        let folderB = try await db.createLibraryFolder(name: "Bravo", listType: .watchlist)

        // Reorder manual folders
        try await db.reorderLibraryFolders(
            ids: [folderB.id, folderA.id],
            listType: .watchlist
        )

        let folders = try await db.fetchAllLibraryFolders(listType: .watchlist)

        // System folders should still appear first
        #expect(folders.first?.isSystem == true)
        #expect(folders.first?.folderKind == .systemRoot)

        let manualFolders = folders.filter { !$0.isSystem }
        #expect(manualFolders[0].name == "Bravo")
        #expect(manualFolders[1].name == "Alpha")
    }

    @Test func reorderDoesNotAffectOtherListTypes() async throws {
        let (db, tempDir) = try await makeTemporaryDatabase(named: "folder-sort-cross-list.sqlite")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let watchA = try await db.createLibraryFolder(name: "Watch-A", listType: .watchlist)
        let watchB = try await db.createLibraryFolder(name: "Watch-B", listType: .watchlist)
        _ = try await db.createLibraryFolder(name: "Fav-A", listType: .favorites)
        _ = try await db.createLibraryFolder(name: "Fav-B", listType: .favorites)

        // Reorder only watchlist folders
        try await db.reorderLibraryFolders(
            ids: [watchB.id, watchA.id],
            listType: .watchlist
        )

        // Favorites should be unaffected
        let favFolders = try await db.fetchAllLibraryFolders(listType: .favorites)
        let manualFavFolders = favFolders.filter { !$0.isSystem }
        #expect(manualFavFolders[0].name == "Fav-A")
        #expect(manualFavFolders[1].name == "Fav-B")
    }

    @Test func createFolderAfterReorderAppendsCorrectly() async throws {
        let (db, tempDir) = try await makeTemporaryDatabase(named: "folder-sort-append.sqlite")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let folderA = try await db.createLibraryFolder(name: "Alpha", listType: .watchlist)
        let folderB = try await db.createLibraryFolder(name: "Bravo", listType: .watchlist)

        // Reorder: B, A (sortOrder 0, 1)
        try await db.reorderLibraryFolders(
            ids: [folderB.id, folderA.id],
            listType: .watchlist
        )

        // New folder should get sortOrder 2
        let folderC = try await db.createLibraryFolder(name: "Charlie", listType: .watchlist)
        #expect(folderC.sortOrder == 2)

        let folders = try await db.fetchAllLibraryFolders(listType: .watchlist)
        let manualFolders = folders.filter { !$0.isSystem }
        #expect(manualFolders.count == 3)
        #expect(manualFolders[0].name == "Bravo")
        #expect(manualFolders[1].name == "Alpha")
        #expect(manualFolders[2].name == "Charlie")
    }

    @Test func sortOrderModelDefaultIsZero() {
        let folder = LibraryFolder(
            id: "test",
            name: "Test",
            listType: .watchlist
        )
        #expect(folder.sortOrder == 0)
    }

    @Test func sortOrderModelAcceptsCustomValue() {
        let folder = LibraryFolder(
            id: "test",
            name: "Test",
            listType: .watchlist,
            sortOrder: 42
        )
        #expect(folder.sortOrder == 42)
    }

    @Test func fetchLibraryEntriesWithDateAddedDescSort() async throws {
        let (db, tempDir) = try await makeTemporaryDatabase(named: "entries-sort-date-desc.sqlite")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let folderId = try await db.fetchSystemLibraryFolderID(listType: .watchlist)

        let earlier = Date(timeIntervalSince1970: 1_000_000)
        let later = Date(timeIntervalSince1970: 2_000_000)

        try await db.addToLibrary(UserLibraryEntry(
            id: "e1", mediaId: "m1", folderId: folderId, listType: .watchlist, addedAt: earlier
        ))
        try await db.addToLibrary(UserLibraryEntry(
            id: "e2", mediaId: "m2", folderId: folderId, listType: .watchlist, addedAt: later
        ))

        let entries = try await db.fetchLibraryEntries(
            listType: .watchlist,
            folderId: nil,
            sortOption: .dateAddedDesc
        )
        #expect(entries.count == 2)
        #expect(entries[0].mediaId == "m2")
        #expect(entries[1].mediaId == "m1")
    }

    @Test func fetchLibraryEntriesWithDateAddedAscSort() async throws {
        let (db, tempDir) = try await makeTemporaryDatabase(named: "entries-sort-date-asc.sqlite")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let folderId = try await db.fetchSystemLibraryFolderID(listType: .watchlist)

        let earlier = Date(timeIntervalSince1970: 1_000_000)
        let later = Date(timeIntervalSince1970: 2_000_000)

        try await db.addToLibrary(UserLibraryEntry(
            id: "e1", mediaId: "m1", folderId: folderId, listType: .watchlist, addedAt: earlier
        ))
        try await db.addToLibrary(UserLibraryEntry(
            id: "e2", mediaId: "m2", folderId: folderId, listType: .watchlist, addedAt: later
        ))

        let entries = try await db.fetchLibraryEntries(
            listType: .watchlist,
            folderId: nil,
            sortOption: .dateAddedAsc
        )
        #expect(entries.count == 2)
        #expect(entries[0].mediaId == "m1")
        #expect(entries[1].mediaId == "m2")
    }

    @Test func fetchLibraryEntriesWithTitleSort() async throws {
        let (db, tempDir) = try await makeTemporaryDatabase(named: "entries-sort-title.sqlite")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let folderId = try await db.fetchSystemLibraryFolderID(listType: .watchlist)

        // Save media items so the JOIN can find titles
        let itemA = MediaItem(id: "m-a", type: .movie, title: "Alpha", genres: [])
        let itemZ = MediaItem(id: "m-z", type: .movie, title: "Zebra", genres: [])
        try await db.saveMediaItem(itemA)
        try await db.saveMediaItem(itemZ)

        try await db.addToLibrary(UserLibraryEntry(
            id: "e1", mediaId: "m-z", folderId: folderId, listType: .watchlist, addedAt: Date()
        ))
        try await db.addToLibrary(UserLibraryEntry(
            id: "e2", mediaId: "m-a", folderId: folderId, listType: .watchlist, addedAt: Date()
        ))

        let ascending = try await db.fetchLibraryEntries(
            listType: .watchlist,
            folderId: nil,
            sortOption: .titleAsc
        )
        #expect(ascending[0].mediaId == "m-a")
        #expect(ascending[1].mediaId == "m-z")

        let descending = try await db.fetchLibraryEntries(
            listType: .watchlist,
            folderId: nil,
            sortOption: .titleDesc
        )
        #expect(descending[0].mediaId == "m-z")
        #expect(descending[1].mediaId == "m-a")
    }

    @Test func fetchLibraryEntriesWithYearSort() async throws {
        let (db, tempDir) = try await makeTemporaryDatabase(named: "entries-sort-year.sqlite")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let folderId = try await db.fetchSystemLibraryFolderID(listType: .watchlist)

        let itemOld = MediaItem(id: "m-old", type: .movie, title: "Old Movie", year: 1990, genres: [])
        let itemNew = MediaItem(id: "m-new", type: .movie, title: "New Movie", year: 2024, genres: [])
        let itemNil = MediaItem(id: "m-nil", type: .movie, title: "No Year", genres: [])
        try await db.saveMediaItem(itemOld)
        try await db.saveMediaItem(itemNew)
        try await db.saveMediaItem(itemNil)

        try await db.addToLibrary(UserLibraryEntry(
            id: "e1", mediaId: "m-old", folderId: folderId, listType: .watchlist, addedAt: Date()
        ))
        try await db.addToLibrary(UserLibraryEntry(
            id: "e2", mediaId: "m-new", folderId: folderId, listType: .watchlist, addedAt: Date()
        ))
        try await db.addToLibrary(UserLibraryEntry(
            id: "e3", mediaId: "m-nil", folderId: folderId, listType: .watchlist, addedAt: Date()
        ))

        let newest = try await db.fetchLibraryEntries(
            listType: .watchlist,
            folderId: nil,
            sortOption: .yearDesc
        )
        #expect(newest.count == 3)
        // yearDesc: real years descending first, nil-year items last
        #expect(newest[0].mediaId == "m-new")
        #expect(newest[1].mediaId == "m-old")
        #expect(newest[2].mediaId == "m-nil")

        let oldest = try await db.fetchLibraryEntries(
            listType: .watchlist,
            folderId: nil,
            sortOption: .yearAsc
        )
        #expect(oldest.count == 3)
        // yearAsc: real years ascending first, nil-year items last
        #expect(oldest[0].mediaId == "m-old")
        #expect(oldest[1].mediaId == "m-new")
        #expect(oldest[2].mediaId == "m-nil")
    }

    @Test func deleteFolderDoesNotCorruptSortOrder() async throws {
        let (db, tempDir) = try await makeTemporaryDatabase(named: "folder-sort-delete.sqlite")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let folderA = try await db.createLibraryFolder(name: "Alpha", listType: .watchlist)
        _ = try await db.createLibraryFolder(name: "Bravo", listType: .watchlist)
        let folderC = try await db.createLibraryFolder(name: "Charlie", listType: .watchlist)

        // Delete middle folder
        try await db.deleteLibraryFolder(id: folderA.id, listType: .watchlist)

        let folders = try await db.fetchAllLibraryFolders(listType: .watchlist)
        let manualFolders = folders.filter { !$0.isSystem }

        // Remaining folders should still be in sortOrder
        #expect(manualFolders.count == 2)
        #expect(manualFolders[0].name == "Bravo")
        #expect(manualFolders[1].name == "Charlie")
        #expect(manualFolders[1].id == folderC.id)
    }
}
