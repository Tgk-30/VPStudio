import Foundation
import Testing
@testable import VPStudio

@Suite("Detail Library Actions", .serialized)
struct WatchlistToggleTests {
    private func makePreview(id: String = "preview-\(UUID().uuidString)", title: String = "Fallback Movie") -> MediaPreview {
        MediaPreview(
            id: id,
            type: .movie,
            title: title,
            year: 2025,
            posterPath: nil,
            imdbRating: nil,
            tmdbId: nil
        )
    }

    @MainActor private func withIsolatedAppState<T>(
        _ body: (AppState) async throws -> T
    ) async throws -> T {
        let database = try DatabaseManager(inMemoryNamed: "watchlist-test-\(UUID().uuidString)")
        let appState = AppState(database: database)
        try await appState.database.migrate()
        return try await body(appState)
    }

    @MainActor
    @Test func watchlistActionsWorkWithPreviewFallbackWhenMediaItemIsUnavailable() async throws {
        try await withIsolatedAppState { appState in
            let preview = makePreview()

            let viewModel = DetailViewModel(appState: appState)
            viewModel.setPreviewContext(preview)

            await viewModel.applyLibraryMembership(viewModel.libraryMembershipIntent(for: .watchlist, included: true))

            let inserted = try await appState.database.isInLibrary(mediaId: preview.id, listType: .watchlist)
            #expect(inserted)
            #expect(viewModel.isInWatchlist == true)

            await viewModel.applyLibraryMembership(viewModel.libraryMembershipIntent(for: .watchlist, included: false))

            let removed = try await appState.database.isInLibrary(mediaId: preview.id, listType: .watchlist)
            #expect(removed == false)
            #expect(viewModel.isInWatchlist == false)
        }
    }

    @MainActor
    @Test func favoritesActionsWorkWithPreviewFallbackWhenMediaItemIsUnavailable() async throws {
        try await withIsolatedAppState { appState in
            let preview = makePreview(title: "Favorite Candidate")
            let viewModel = DetailViewModel(appState: appState)
            viewModel.setPreviewContext(preview)

            await viewModel.applyLibraryMembership(viewModel.libraryMembershipIntent(for: .favorites, included: true))

            let inserted = try await appState.database.isInLibrary(mediaId: preview.id, listType: .favorites)
            #expect(inserted)
            #expect(viewModel.isInFavorites == true)

            await viewModel.applyLibraryMembership(viewModel.libraryMembershipIntent(for: .favorites, included: false))

            let removed = try await appState.database.isInLibrary(mediaId: preview.id, listType: .favorites)
            #expect(removed == false)
            #expect(viewModel.isInFavorites == false)
        }
    }

    @MainActor
    @Test func renderedAddPreservesAnEntryThatArrivedThroughSync() async throws {
        try await withIsolatedAppState { appState in
            let preview = makePreview()
            let viewModel = DetailViewModel(appState: appState)
            viewModel.setPreviewContext(preview)
            let add = viewModel.libraryMembershipIntent(for: .watchlist, included: true)
            let folder = try await appState.database.createLibraryFolder(name: "Weekend", listType: .watchlist)
            let synced = UserLibraryEntry(id: "synced-entry", mediaId: preview.id,
                folderId: folder.id, listType: .watchlist, addedAt: Date(timeIntervalSince1970: 1_700_000_000),
                releaseDateHint: "2027-02-05", renewalStatus: "renewed")
            try await appState.database.addToLibrary(synced)

            await viewModel.applyLibraryMembership(add)
            let entries = try await appState.database.fetchLibraryEntries(listType: .watchlist)
            #expect(entries == [synced])
            #expect(viewModel.isInWatchlist)
            #expect(viewModel.pendingLibraryMembership.isEmpty)
        }
    }

    @MainActor
    @Test func renderedRemoveDoesNotRestoreAFavoriteAlreadyRemovedElsewhere() async throws {
        try await withIsolatedAppState { appState in
            let preview = makePreview()
            let viewModel = DetailViewModel(appState: appState)
            viewModel.setPreviewContext(preview)
            await viewModel.applyLibraryMembership(viewModel.libraryMembershipIntent(for: .favorites, included: true))
            #expect(viewModel.isInFavorites)
            let remove = viewModel.libraryMembershipIntent(for: .favorites, included: false)
            try await appState.database.removeFromLibrary(mediaId: preview.id, listType: .favorites)

            await viewModel.applyLibraryMembership(remove)
            let present = try await appState.database.isInLibrary(mediaId: preview.id, listType: .favorites)
            #expect(!present)
            #expect(!viewModel.isInFavorites)
        }
    }

    @MainActor
    @Test func previouslyRenderedActionDoesNotSaveAnotherTitle() async throws {
        try await withIsolatedAppState { appState in
            let first = makePreview()
            let second = makePreview()
            let viewModel = DetailViewModel(appState: appState)
            viewModel.setPreviewContext(first)
            let add = viewModel.libraryMembershipIntent(for: .favorites, included: true)
            viewModel.setPreviewContext(second)

            await viewModel.applyLibraryMembership(add)
            let entries = try await appState.database.fetchLibraryEntries(listType: .favorites)
            #expect(entries.isEmpty)
            #expect(!viewModel.isInFavorites)
        }
    }

    @MainActor
    @Test func twoWindowsAddingTheSameTitleCommitOneEntry() async throws {
        try await withIsolatedAppState { appState in
            let preview = makePreview()
            let first = DetailViewModel(appState: appState)
            let second = DetailViewModel(appState: appState)
            first.setPreviewContext(preview)
            second.setPreviewContext(preview)
            let firstAdd = first.libraryMembershipIntent(for: .favorites, included: true)
            let secondAdd = second.libraryMembershipIntent(for: .favorites, included: true)
            async let left: Void = first.applyLibraryMembership(firstAdd)
            async let right: Void = second.applyLibraryMembership(secondAdd)
            _ = await (left, right)

            let entries = try await appState.database.fetchLibraryEntries(listType: .favorites)
            #expect(entries.count == 1)
            #expect(entries.first?.mediaId == preview.id)
            #expect(first.isInFavorites && second.isInFavorites)
        }
    }

    @MainActor
    @Test func addOrMoveToLibraryAddsToSpecificWatchlistFolder() async throws {
        try await withIsolatedAppState { appState in
            let customFolder = try await appState.database.createLibraryFolder(name: "Weekend Picks", listType: .watchlist)

            let preview = makePreview(title: "Folder Test")
            let viewModel = DetailViewModel(appState: appState)
            viewModel.setPreviewContext(preview)

            await viewModel.addOrMoveToLibrary(
                listType: .watchlist,
                folderId: customFolder.id,
                folderName: customFolder.name
            )

            let watchlistInFolder = try await appState.database.fetchLibraryEntries(listType: .watchlist, folderId: customFolder.id)
            #expect(watchlistInFolder.count == 1)
            #expect(watchlistInFolder.first?.mediaId == preview.id)
            #expect(viewModel.isInWatchlist)
            #expect(viewModel.libraryStatusMessage?.contains(customFolder.name) == true)
        }
    }

    @MainActor
    @Test func addOrMoveToLibraryMovesExistingFavoriteEntryToSelectedFolder() async throws {
        try await withIsolatedAppState { appState in
            let sourceFolder = try await appState.database.createLibraryFolder(name: "Primary", listType: .favorites)
            let destinationFolder = try await appState.database.createLibraryFolder(name: "Archive", listType: .favorites)

            let preview = makePreview(title: "Move Test")
            let viewModel = DetailViewModel(appState: appState)
            viewModel.setPreviewContext(preview)

            await viewModel.addOrMoveToLibrary(
                listType: .favorites,
                folderId: sourceFolder.id,
                folderName: sourceFolder.name
            )
            await viewModel.addOrMoveToLibrary(
                listType: .favorites,
                folderId: destinationFolder.id,
                folderName: destinationFolder.name
            )

            let inSource = try await appState.database.fetchLibraryEntries(listType: .favorites, folderId: sourceFolder.id)
            let inDestination = try await appState.database.fetchLibraryEntries(listType: .favorites, folderId: destinationFolder.id)

            #expect(inSource.isEmpty)
            #expect(inDestination.count == 1)
            #expect(inDestination.first?.mediaId == preview.id)
            #expect(viewModel.isInFavorites)
            #expect(viewModel.libraryStatusMessage?.contains("Moved to \(destinationFolder.name)") == true)
        }
    }

    @MainActor
    @Test func addToWatchlistShowsActionableMessageWhenIdentifierIsMissing() async throws {
        try await withIsolatedAppState { appState in
            let viewModel = DetailViewModel(appState: appState)
            await viewModel.applyLibraryMembership(viewModel.libraryMembershipIntent(for: .watchlist, included: true))

            #expect(viewModel.libraryStatusMessage?.contains("missing media identifier") == true)
        }
    }

    @MainActor
    @Test func addOrMoveToLibraryShowsActionableMessageWhenIdentifierIsMissing() async throws {
        try await withIsolatedAppState { appState in
            let viewModel = DetailViewModel(appState: appState)
            await viewModel.addOrMoveToLibrary(listType: .favorites, folderId: "missing", folderName: "Missing")

            #expect(viewModel.libraryStatusMessage?.contains("missing media identifier") == true)
        }
    }
}
