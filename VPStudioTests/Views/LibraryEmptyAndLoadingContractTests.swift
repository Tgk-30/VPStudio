import Foundation
import GRDB
import Testing
@testable import VPStudio

@Suite("Saved Library Snapshot")
struct SavedLibrarySnapshotTests {
    @Test func committedFoldersAndTitlesShareOneScope() async throws {
        let db = try DatabaseManager(inMemoryNamed: "saved-library-snapshot-\(UUID())")
        try await db.migrate()
        let root = try await db.fetchSystemLibraryFolderID(listType: .watchlist)
        let folder = try await db.saveManualLibraryFolder(name: "Weekends", listType: .watchlist, parentID: root, maximumFolderCount: 20)
        let other = try await db.fetchSystemLibraryFolderID(listType: .favorites)
        let first = MediaItem(id: "movie-omdb-tt1234567", type: .movie, title: "Harbor", year: 2022)
        let second = MediaItem(id: "movie-omdb-tt2345678", type: .movie, title: "Mountain", year: 2024)
        try await db.saveMediaItem(first)
        try await db.saveMediaItem(second)
        try await db.addToLibrary(.init(id: "first", mediaId: first.id, folderId: folder.id, listType: .watchlist, addedAt: .distantPast))
        try await db.addToLibrary(.init(id: "second", mediaId: second.id, folderId: root, listType: .watchlist, addedAt: .distantPast))
        try await db.addToLibrary(.init(id: "favorites", mediaId: second.id, folderId: other, listType: .favorites, addedAt: .distantPast))

        let subset = try await db.fetchSavedLibrarySnapshot(list: .watchlist, folderID: folder.id, sort: .titleAsc)
        #expect(subset.selectedFolderID == folder.id)
        #expect(subset.folders.map(\.id) == [root, folder.id])
        #expect(subset.entries.map(\.id) == ["first"])
        #expect(subset.media[first.id]?.title == "Harbor")

        let all = try await db.fetchSavedLibrarySnapshot(list: .watchlist, folderID: other, sort: .yearDesc, knownMediaIDs: [first.id])
        #expect(all.selectedFolderID == nil)
        #expect(all.entries.map(\.id) == ["second", "first"])
        #expect(Set(all.media.keys) == [second.id])
    }

    @Test func failedSQLReadIsNotAnEmptySelectionAndCanBeRetried() async throws {
        let db = try DatabaseManager(inMemoryNamed: "saved-library-retry-\(UUID())")
        try await db.migrate()
        let root = try await db.fetchSystemLibraryFolderID(listType: .favorites)
        let title = MediaItem(id: "movie-omdb-tt1234567", type: .movie, title: "Harbor")
        try await db.saveMediaItem(title)
        try await db.addToLibrary(.init(id: "saved", mediaId: title.id, folderId: root, listType: .favorites, addedAt: .distantPast))
        try await db.writeInTransaction { try $0.execute(sql: "ALTER TABLE user_library RENAME TO fixture_paused_library") }
        await #expect(throws: DatabaseError.self) {
            try await db.fetchSavedLibrarySnapshot(list: .favorites, folderID: root, sort: .dateAddedDesc)
        }
        try await db.writeInTransaction { try $0.execute(sql: "ALTER TABLE fixture_paused_library RENAME TO user_library") }
        let restored = try await db.fetchSavedLibrarySnapshot(list: .favorites, folderID: root, sort: .dateAddedDesc)
        #expect(restored.selectedFolderID == root)
        #expect(restored.entries.map(\.id) == ["saved"])
        #expect(restored.media[title.id]?.title == "Harbor")
    }

    @Test func refreshKeepsSameScopeWhileColdFailureDoesNotClaimAnEmptyList() {
        #expect(LibraryReadPresentation(hasSnapshot: true, isLoading: true, failed: false) == .current)
        #expect(LibraryReadPresentation(hasSnapshot: true, isLoading: true, failed: true) == .retained)
        #expect(LibraryReadPresentation(hasSnapshot: true, isLoading: false, failed: true) == .retained)
        #expect(LibraryReadPresentation(hasSnapshot: false, isLoading: false, failed: true) == .unavailable)
        #expect(LibraryReadPresentation(hasSnapshot: false, isLoading: true, failed: true) == .loading)
    }
}

@Suite("Library Empty And Loading Policies")
struct LibraryEmptyAndLoadingPolicyTests {
    @Test
    func emptyLoadedWatchlistShowsEmptyState() {
        #expect(
            LibraryLayoutPolicy.showsEmptyState(
                for: .watchlist,
                entryCount: 0,
                historyCount: 3
            )
        )

        #expect(
            !LibraryLayoutPolicy.showsEmptyState(
                for: .watchlist,
                entryCount: 1,
                historyCount: 0
            )
        )
    }

    @Test
    func loadingSurfaceStopsMaskingContentOnceSelectionLoadCompletes() {
        #expect(LibraryLoadingSurfacePolicy.shouldShowLoadingSurface(isLoadingSelection: true))
        #expect(!LibraryLoadingSurfacePolicy.shouldShowLoadingSurface(isLoadingSelection: false))
    }

    @Test
    func emptyStateLibraryCTAsRouteToDiscover() {
        let discoverLists: [LibraryEmptyStateCTAPolicy.ListType] = [
            .favorites,
            .watchlist,
            .history,
        ]

        for listType in discoverLists {
            #expect(
                LibraryEmptyStateCTAPolicy.ctaAction(for: listType) == .switchToDiscover,
                "\(listType) should route empty-state CTA to Discover"
            )
        }
    }
}

@Suite("Library Empty And Loading Contracts")
struct LibraryEmptyAndLoadingContractTests {
}
