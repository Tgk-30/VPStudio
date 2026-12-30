import Foundation
import SwiftUI
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import VPStudio

@Suite("Library title organizer")
struct LibraryTitleOrganizerTests {
    private func withDatabase(_ run: (DatabaseManager) async throws -> Void) async throws {
        let db = try DatabaseManager(inMemoryNamed: "LibraryOrganizer-\(UUID())")
        try await db.migrate()
        try await run(db)
    }

    private func add(_ id: String, to folder: String, in list: UserLibraryEntry.ListType,
                     db: DatabaseManager) async throws {
        try await db.addToLibrary(.init(id: id, mediaId: "organizer-\(id)", folderId: folder,
            listType: list, addedAt: Date(timeIntervalSince1970: 1_710_000_000),
            customListName: "Keep metadata", releaseDateHint: "2030-06-01"))
    }

    @Test(arguments: [UserLibraryEntry.ListType.watchlist, .favorites])
    func movesOnlySelectedMembershipsToNestedFolder(list: UserLibraryEntry.ListType) async throws {
        try await withDatabase { db in
            let root = LibraryFolder.systemFolderID(for: list)
            let parent = try await db.createLibraryFolder(name: "Weekend", listType: list)
            let nested = try await db.createLibraryFolder(name: "Animation", listType: list, parentId: parent.id)
            for id in ["one", "two", "untouched"] { try await add(id, to: root, in: list, db: db) }
            try await add("alreadyThere", to: nested.id, in: list, db: db)
            let before = try await db.fetchLibraryEntries(listType: list)
            let selection = before.filter { $0.id != "untouched" }
            #expect(try await db.moveSelectedLibraryEntries(selection, toFolderID: nested.id) == 2)
            for row in try await db.fetchLibraryEntries(listType: list) {
                var expected = try #require(before.first { $0.id == row.id })
                if expected.id != "untouched" { expected.folderId = nested.id }
                #expect(row == expected)
            }
            #expect(try await db.fetchLibraryEntries(listType: list).count == 4)
            #expect(try await db.fetchAllLibraryFolders(listType: list).first { $0.id == nested.id }?.parentId == parent.id)
        }
    }

    @Test func staleSnapshotRejectsEveryMoveInTheBatch() async throws {
        try await withDatabase { db in
            let list: UserLibraryEntry.ListType = .watchlist
            let root = LibraryFolder.systemFolderID(for: list)
            let other = try await db.createLibraryFolder(name: "Another editor's choice", listType: list)
            let destination = try await db.createLibraryFolder(name: "Destination", listType: list)
            try await add("first", to: root, in: list, db: db)
            try await add("second", to: root, in: list, db: db)
            let selected = try await db.fetchLibraryEntries(listType: list)
            try await db.moveLibraryEntry(mediaId: "organizer-second", listType: list, toFolderId: other.id)
            await #expect(throws: LibraryTitleMoveError.selectionChanged) {
                try await db.moveSelectedLibraryEntries(selected, toFolderID: destination.id)
            }
            let current = try await db.fetchLibraryEntries(listType: list)
            #expect(current.first { $0.id == "first" }?.folderId == root)
            #expect(current.first { $0.id == "second" }?.folderId == other.id)
        }
    }

    @Test func emptyMixedDuplicateAndCrossListChoicesNeverWrite() async throws {
        try await withDatabase { db in
            let watchlist = LibraryFolder.systemFolderID(for: .watchlist)
            let favorites = LibraryFolder.systemFolderID(for: .favorites)
            try await add("watch", to: watchlist, in: .watchlist, db: db)
            try await add("favorite", to: favorites, in: .favorites, db: db)
            let watch = try await db.fetchLibraryEntries(listType: .watchlist)
            let favorite = try await db.fetchLibraryEntries(listType: .favorites)
            for invalid in [[], watch + watch, watch + favorite] {
                await #expect(throws: LibraryTitleMoveError.invalidSelection) {
                    try await db.moveSelectedLibraryEntries(invalid, toFolderID: watchlist)
                }
            }
            await #expect(throws: LibraryTitleMoveError.destinationUnavailable) {
                try await db.moveSelectedLibraryEntries(watch, toFolderID: favorites)
            }
            #expect(try await db.fetchLibraryEntries(listType: .watchlist) == watch)
            #expect(try await db.fetchLibraryEntries(listType: .favorites) == favorite)
        }
    }

    @Test(arguments: [UserLibraryEntry.ListType.watchlist, .favorites])
    func selectAllOnlyMovesRenderedMatchesInTheCurrentFolder(list: UserLibraryEntry.ListType) async throws {
        try await withDatabase { db in
            let root = LibraryFolder.systemFolderID(for: list)
            let source = try await db.createLibraryFolder(name: "To sort", listType: list)
            let destination = try await db.createLibraryFolder(name: "Weekend", listType: list)
            let otherList: UserLibraryEntry.ListType = list == .watchlist ? .favorites : .watchlist
            for (id, title, folder) in [
                ("north", "North Harbor", source.id), ("south", "South Harbor", source.id),
                ("hidden", "Field Notes", source.id), ("otherFolder", "West Harbor", root),
            ] {
                try await db.saveMediaItem(.init(id: "organizer-\(id)", type: .movie, title: title))
                try await add(id, to: folder, in: list, db: db)
            }
            try await add("notRenderable", to: source.id, in: list, db: db)
            try await db.addToLibrary(.init(id: "otherMembership", mediaId: "organizer-north",
                folderId: LibraryFolder.systemFolderID(for: otherList), listType: otherList, addedAt: .distantPast))
            let before = try await db.fetchLibraryEntries(listType: list)
            let otherBefore = try await db.fetchLibraryEntries(listType: otherList)
            let snapshot = try await db.fetchSavedLibrarySnapshot(list: list, folderID: source.id, sort: .titleAsc)
            let scope = LibraryTitleOrganization.Scope(list: list, folderID: source.id, query: .init("harbor"))
            let matched = LibraryTextFilter.entries(snapshot.entries, metadata: snapshot.media, query: scope.query)
            var organization = LibraryTitleOrganization(scope: scope)
            let shown = organization.shownEntries(in: matched) { snapshot.media[$0] != nil }
            #expect(shown.map(\.id) == ["north", "south"])

            let accepted = organization.selectAllShown(shown)
            #expect(accepted)
            #expect(organization.selection(in: shown) == shown)
            #expect(try await db.fetchLibraryEntries(listType: list) == before)
            organization.clear()
            #expect(organization.selection(in: shown).isEmpty)
            #expect(try await db.fetchLibraryEntries(listType: list) == before)

            _ = organization.selectAllShown(shown)
            #expect(try await db.moveSelectedLibraryEntries(organization.selection(in: shown), toFolderID: destination.id) == 2)
            var expectedByID = Dictionary(uniqueKeysWithValues: before.map { ($0.id, $0) })
            for id in ["north", "south"] { expectedByID[id]?.folderId = destination.id }
            let after = try await db.fetchLibraryEntries(listType: list)
            #expect(Dictionary(uniqueKeysWithValues: after.map { ($0.id, $0) }) == expectedByID)
            #expect(try await db.fetchLibraryEntries(listType: otherList) == otherBefore)
        }
    }

    @Test func filtersOutDuplicateWrongListUnrenderableAndWrongFolderCards() {
        let scope = LibraryTitleOrganization.Scope(list: .watchlist, folderID: "source", query: .init(""))
        var organization = LibraryTitleOrganization(scope: scope)
        let first = entry("first")
        let shown = organization.shownEntries(in: [
            first, first, entry("otherFolder", folder: "other"), entry("favorite", list: .favorites),
            entry("missing"), entry("second"),
        ]) { $0 != "missing" }
        #expect(shown.map(\.id) == ["first", "second"])
        let hidden = organization.toggle("otherFolder", in: shown)
        #expect(!hidden)
        let selected = organization.toggle("second", in: shown)
        #expect(selected)
        #expect(organization.selection(in: shown).map(\.id) == ["second"])
    }

    @Test func selectAllNeverSilentlyTakesOnlyTheFirst256() {
        let limit = LibraryTitleMoveError.maximumCount
        let rows = (0...limit).map { entry(String($0)) }
        var organization = LibraryTitleOrganization(scope: .init(list: .watchlist, folderID: "source", query: .init("")))
        _ = organization.toggle("1", in: rows)
        let overflow = organization.selectAllShown(rows)
        let empty = organization.selectAllShown([])
        #expect(!overflow && !empty)
        #expect(organization.selectedIDs == ["1"])
        let accepted = organization.selectAllShown(Array(rows.prefix(limit)))
        #expect(accepted)
        #expect(organization.selectedIDs.count == limit)
        let extra = organization.toggle(String(limit), in: rows)
        #expect(!extra)
        let deselected = organization.toggle("1", in: rows)
        #expect(deselected)
        #expect(organization.selectedIDs.count == limit - 1)
    }

    @Test func selectionDoesNotAbsorbNewRowsAndScopeChangesRequireStartingOver() {
        let scope = LibraryTitleOrganization.Scope(list: .watchlist, folderID: "source", query: .init("North Harbor"))
        var organization = LibraryTitleOrganization(scope: scope)
        _ = organization.selectAllShown([entry("one"), entry("two")])
        #expect(organization.selection(in: [entry("two"), entry("new")]).map(\.id) == ["two"])
        #expect(scope == .init(list: .watchlist, folderID: "source", query: .init("north harbor")))
        #expect(scope != .init(list: .watchlist, folderID: "source", query: .init("south")))
        #expect(scope != .init(list: .watchlist, folderID: "other", query: scope.query))
        #expect(scope != .init(list: .favorites, folderID: "source", query: scope.query))
    }

    @Test func staleOrPendingBrowseSnapshotsCannotStartOrConfirmABatch() {
        #expect(LibraryTitleOrganization.canUseSnapshot(.current, isLoading: false, resultsPending: false))
        #expect(!LibraryTitleOrganization.canUseSnapshot(.current, isLoading: true, resultsPending: false))
        #expect(!LibraryTitleOrganization.canUseSnapshot(.current, isLoading: false, resultsPending: true))
        for presentation in [LibraryReadPresentation.loading, .retained, .unavailable] {
            #expect(!LibraryTitleOrganization.canUseSnapshot(presentation, isLoading: false, resultsPending: false))
        }
    }

    @MainActor
    @Test func selectionControlsRenderAtStandardAndLargestText() throws {
        let portraits: [(name: String, width: CGFloat, size: DynamicTypeSize, selected: Int, shown: Int)] = [
            ("standard", 1024, .large, 2, 3),
            ("largest", 360, .accessibility5, 2, 3),
            ("largest-selected", 360, .accessibility5, 3, 3),
            ("largest-limit", 360, .accessibility5, 0, 257),
        ]
        for (name, width, size, selected, shown) in portraits {
            let view = LibraryTitleSelectionBar(selectedCount: selected, shownCount: shown,
                canSelect: true, canClear: selected > 0, canMove: selected > 0,
                selectAll: {}, clear: {}, move: {}, done: {})
            let renderer = ImageRenderer(content: view.padding(12).frame(width: width)
                .background(.black).environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, size))
            renderer.scale = 2
            let image = try #require(renderer.cgImage)
            #expect(image.width == Int(width * renderer.scale))
            #expect(image.height > Int(60 * renderer.scale))
            #if canImport(UIKit)
            if let output = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_LIBRARY_SELECTION_OUTPUT"] {
                let folder = URL(fileURLWithPath: output, isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let data = try #require(UIImage(cgImage: image).pngData())
                try data.write(to: folder.appending(path: name + ".png"))
            }
            #endif
        }
    }

    private func entry(_ id: String, folder: String = "source", list: UserLibraryEntry.ListType = .watchlist) -> UserLibraryEntry {
        .init(id: id, mediaId: id, folderId: folder, listType: list, addedAt: .distantPast)
    }
}

@Suite("Library Action Row Policy")
struct LibraryActionRowPolicyTests {
    @Test
    func actionOrderIsStable() {
        let actions = LibraryActionRowPolicy.actions(selectedList: .watchlist, isRefreshing: false)
        #expect(actions.map(\.kind) == [.sort, .export, .import, .refresh])
    }

    @Test
    func refreshIsAvailableForWatchlistWhenIdle() {
        let refresh = LibraryActionRowPolicy.actions(selectedList: .watchlist, isRefreshing: false).last

        #expect(refresh?.kind == .refresh)
        #expect(refresh?.title == "Refresh")
        #expect(refresh?.systemImage == "arrow.clockwise")
        #expect(refresh?.isEnabled == true)
    }

    @Test
    func refreshIsDisabledForHistory() {
        let refresh = LibraryActionRowPolicy.actions(selectedList: .history, isRefreshing: false).last

        #expect(refresh?.kind == .refresh)
        #expect(refresh?.title == "Refresh")
        #expect(refresh?.isEnabled == false)
    }

    @Test
    func refreshShowsProgressStateWhileRefreshing() {
        let refresh = LibraryActionRowPolicy.actions(selectedList: .favorites, isRefreshing: true).last

        #expect(refresh?.kind == .refresh)
        #expect(refresh?.title == "Refreshing...")
        #expect(refresh?.systemImage == "hourglass")
        #expect(refresh?.isEnabled == false)
    }
}

@Suite("Library Title Refresh Policy")
struct LibraryTitleRefreshPolicyTests {
    @Test
    func refreshingMessageIncludesSelectedListName() {
        #expect(
            LibraryTitleRefreshPolicy.refreshingMessage(for: .watchlist)
                == "Refreshing Watchlist..."
        )
        #expect(
            LibraryTitleRefreshPolicy.refreshingMessage(for: .favorites)
                == "Refreshing Favorites..."
        )
    }

    @Test
    func completionMessageMakesIdentityPreservationExplicit() {
        #expect(
            LibraryTitleRefreshPolicy.completionMessage(for: .watchlist, removedCount: 0)
                == "Watchlist refreshed. Titles with different IDs were kept separate."
        )
        #expect(
            LibraryTitleRefreshPolicy.completionMessage(for: .watchlist, removedCount: 1)
                == "Watchlist refreshed. Titles with different IDs were kept separate."
        )
    }
}

@Suite("Library Feedback Presentation Policy")
struct LibraryFeedbackPresentationPolicyTests {
    @Test
    func actionErrorTakesPrecedenceOverStatusCopy() {
        let appError = AppError.unknown("Couldn't move this title right now.")

        #expect(
            LibraryFeedbackPresentationPolicy.message(
                statusMessage: "Moved to Sci-Fi.",
                actionError: appError
            ) == .error(appError)
        )
    }

    @Test
    func statusCopyShowsWhenNoActionErrorExists() {
        #expect(
            LibraryFeedbackPresentationPolicy.message(
                statusMessage: "Folder order updated.",
                actionError: nil
            ) == .status("Folder order updated.")
        )

        #expect(
            LibraryFeedbackPresentationPolicy.message(
                statusMessage: nil,
                actionError: nil
            ) == nil
        )
    }

    @Test
    func libraryActionFailurePolicyProvidesReadableFallbackCopy() {
        let sampleError = NSError(domain: "VPStudioTests", code: 1)

        #expect(
            LibraryActionFailurePolicy.appError(
                for: sampleError,
                action: .createFolder
            ).errorDescription == "Couldn't create the folder."
        )

        #expect(
            LibraryActionFailurePolicy.appError(
                for: sampleError,
                action: .refreshTitles(listName: "Watchlist")
            ).errorDescription == "Couldn't refresh duplicate titles in Watchlist."
        )

        #expect(
            LibraryActionFailurePolicy.appError(
                for: sampleError,
                action: .removeTitle(listName: "Favorites")
            ).errorDescription == "Couldn't remove this title from Favorites."
        )

        #expect(
            LibraryActionFailurePolicy.appError(
                for: sampleError,
                action: .moveTitle
            ).errorDescription == "Couldn't move this title right now."
        )

        #expect(
            LibraryActionFailurePolicy.appError(
                for: sampleError,
                action: .reorderFolders
            ).errorDescription == "Couldn't save the new folder order."
        )

        #expect(
            LibraryActionFailurePolicy.appError(
                for: sampleError,
                action: .deleteFolder
            ).errorDescription == "Couldn't delete this folder."
        )
    }

    @Test
    func libraryHeaderActionKindIDsMatchRawValues() {
        for kind in LibraryHeaderActionKind.allCases {
            #expect(kind.id == kind.rawValue)
        }
    }
}

@Suite("Library Rating Alias Loading")
struct LibraryRatingAliasLoadingTests {
    @Test
    func tasteRatingAliasesReadOnlyIdentityColumns() throws {
        // Older rated titles surviving catalog growth is checked against SQLite in
        // BrowserTasteRatingAliasTests; this pins the narrow projection that read uses.
        let columns = try #require(TasteRatingLookupPolicy.Alias.databaseSelection as? [MediaItem.Columns])
        #expect(columns == [.id, .type, .tmdbId])
    }


}

@Suite("Library Import Outcome Policy")
struct LibraryImportOutcomePolicyTests {
    @Test
    func displayedHistoryMediaIDsDeduplicatesWhilePreservingFirstOccurrence() {
        let history = [
            makeHistory(id: "h1", mediaId: "tt001"),
            makeHistory(id: "h2", mediaId: "tt002"),
            makeHistory(id: "h3", mediaId: "tt001"),
            makeHistory(id: "h4", mediaId: "tt003"),
        ]

        #expect(LibraryImportOutcomePolicy.displayedHistoryMediaIDs(from: history) == ["tt001", "tt002", "tt003"])
    }

    @Test
    func preferredListTypePrefersWatchlistThenFavoritesThenHistory() {
        #expect(
            LibraryImportOutcomePolicy.preferredListType(
                after: makeSummary(watchlist: 1, favorites: 1, history: 1)
            ) == .watchlist
        )
        #expect(
            LibraryImportOutcomePolicy.preferredListType(
                after: makeSummary(watchlist: 0, favorites: 2, history: 1)
            ) == .favorites
        )
        #expect(
            LibraryImportOutcomePolicy.preferredListType(
                after: makeSummary(watchlist: 0, favorites: 0, history: 3)
            ) == .history
        )
        #expect(
            LibraryImportOutcomePolicy.preferredListType(
                after: makeSummary(watchlist: 0, favorites: 0, history: 0)
            ) == nil
        )
    }

    @Test
    func importStatusMessageReportsRatingsOnlyWhenNoLibraryRowsChanged() {
        #expect(
            LibraryImportOutcomePolicy.importStatusMessage(
                from: makeSummary(watchlist: 0, favorites: 0, history: 0, ratings: 4)
            ) == "Import finished: no new library items, but 4 ratings were imported."
        )
    }

    @Test
    func importStatusMessageReportsNoLibraryRowsChanged() {
        #expect(
            LibraryImportOutcomePolicy.importStatusMessage(
                from: makeSummary(watchlist: 0, favorites: 0, history: 0, ratings: 0)
            ) == "Import finished: no new library items were added."
        )
    }

    @Test
    func importStatusMessageReportsMergedLibraryCounts() {
        #expect(
            LibraryImportOutcomePolicy.importStatusMessage(
                from: makeSummary(watchlist: 2, favorites: 3, history: 4, rowsImported: 9)
            ) == "Import added W:2 F:3 H:4 from 9 rows. Repeated IMDb IDs across files were merged."
        )
    }

    private func makeHistory(id: String, mediaId: String) -> WatchHistory {
        WatchHistory(
            id: id,
            mediaId: mediaId,
            title: "Title \(mediaId)",
            progress: 10,
            duration: 100,
            watchedAt: Date(timeIntervalSince1970: 0),
            isCompleted: false
        )
    }

    private func makeSummary(
        watchlist: Int,
        favorites: Int,
        history: Int,
        ratings: Int = 0,
        rowsImported: Int = 0
    ) -> LibraryCSVImportSummary {
        LibraryCSVImportSummary(
            detectedFormat: .generic,
            rowsRead: rowsImported,
            rowsImported: rowsImported,
            rowsSkipped: 0,
            mediaItemsCreated: 0,
            mediaItemsUpdated: 0,
            watchlistImported: watchlist,
            favoritesImported: favorites,
            historyImported: history,
            ratingsImported: ratings,
            targetFolderID: nil,
            targetFolderName: nil
        )
    }
}

@Suite("Library Metadata Hydration Policy")
struct LibraryMetadataHydrationPolicyTests {
    @Test
    func candidatesDeduplicateRequestedIDsAndUseTMDBForLegacyTMDBItems() {
        let movie = mediaItem(
            id: "movie-local",
            type: .movie,
            title: "Fight Club",
            tmdbId: 550
        )

        let candidates = LibraryMetadataHydrationPolicy.candidates(
            for: ["movie-local", "movie-local"],
            mediaItems: ["movie-local": movie]
        )

        #expect(candidates == [
            .init(requestedID: "movie-local", detailID: "tmdb-550", type: .movie, knownTMDBID: 550),
        ])
    }

    @Test
    func candidatesPreferOMDbTitleLookupWhenOMDbIsConfigured() {
        let movie = mediaItem(
            id: "movie-local",
            type: .movie,
            title: "Fight Club",
            year: 1999,
            tmdbId: 550
        )

        let candidates = LibraryMetadataHydrationPolicy.candidates(
            for: ["movie-local"],
            mediaItems: ["movie-local": movie],
            allowsTMDbIdentifier: true,
            prefersOMDbTitleLookup: true
        )

        #expect(candidates == [
            .init(requestedID: "movie-local", detailID: "Fight Club (1999)", type: .movie, knownTMDBID: 550),
        ])
    }

    @Test
    func candidatesUseTitleForLegacyTMDBItemsWhenTMDBIsUnavailable() {
        let movie = mediaItem(
            id: "movie-local",
            type: .movie,
            title: "Fight Club",
            tmdbId: 550
        )

        let candidates = LibraryMetadataHydrationPolicy.candidates(
            for: ["movie-local"],
            mediaItems: ["movie-local": movie],
            allowsTMDbIdentifier: false
        )

        #expect(candidates == [
            .init(requestedID: "movie-local", detailID: "Fight Club", type: .movie, knownTMDBID: 550),
        ])
    }

    @Test
    func candidatesPreferEmbeddedIMDbIDOverTitleAndTMDBID() {
        let movie = mediaItem(
            id: "movie-imdb-tt0133093",
            type: .movie,
            title: "The Matrix",
            tmdbId: 603
        )

        let candidates = LibraryMetadataHydrationPolicy.candidates(
            for: ["local-matrix"],
            mediaItems: ["local-matrix": movie]
        )

        #expect(candidates == [
            .init(requestedID: "local-matrix", detailID: "tt0133093", type: .movie, knownTMDBID: 603),
        ])
    }

    @Test
    func candidatesHydrateMissingRatingsEvenWhenArtworkAlreadyExists() {
        let withPoster = mediaItem(
            id: "movie-with-poster",
            posterPath: "/poster.jpg",
            tmdbId: 550
        )
        let withBackdrop = mediaItem(
            id: "movie-with-backdrop",
            backdropPath: "/backdrop.jpg",
            tmdbId: 551
        )

        let candidates = LibraryMetadataHydrationPolicy.candidates(
            for: ["movie-with-poster", "movie-with-backdrop"],
            mediaItems: [
                "movie-with-poster": withPoster,
                "movie-with-backdrop": withBackdrop,
            ]
        )

        #expect(candidates == [
            .init(requestedID: "movie-with-poster", detailID: "tmdb-550", type: .movie, knownTMDBID: 550),
            .init(requestedID: "movie-with-backdrop", detailID: "tmdb-551", type: .movie, knownTMDBID: 551),
        ])
    }

    @Test
    func candidatesSkipItemsWithRenderableArtworkAndIMDbRating() {
        let complete = mediaItem(
            id: "movie-complete",
            posterPath: "/poster.jpg",
            imdbRating: 8.2,
            tmdbId: 550
        )

        let candidates = LibraryMetadataHydrationPolicy.candidates(
            for: [complete.id],
            mediaItems: [complete.id: complete]
        )

        #expect(candidates.isEmpty)
    }

    @Test
    func candidatesFallbackToIMDbItemIDThenRequestedIDThenTitle() {
        let imdbItem = mediaItem(id: "tt0133093", type: .movie)
        let aliasItem = mediaItem(id: "local-alias", type: .series)
        let tmdbAliasItem = mediaItem(id: "series-tmdb-1399", type: .series)

        let candidates = LibraryMetadataHydrationPolicy.candidates(
            for: ["tt0133093", "tt-series-alias", "series-tmdb-1399"],
            mediaItems: [
                "tt0133093": imdbItem,
                "tt-series-alias": aliasItem,
                "series-tmdb-1399": tmdbAliasItem,
            ]
        )

        #expect(candidates == [
            .init(requestedID: "tt0133093", detailID: "tt0133093", type: .movie),
            .init(requestedID: "tt-series-alias", detailID: "Title local-alias", type: .series),
            .init(requestedID: "series-tmdb-1399", detailID: "tmdb-1399", type: .series, knownTMDBID: 1399),
        ])
    }

    @Test
    func candidatesIgnoreMissingAndUnresolvableItems() {
        // Genuinely unresolvable: no IMDb/TMDb id AND no title to search by
        // (a title is itself a resolution path — see candidatesFallbackTo…Title).
        let localItem = mediaItem(id: "local-only", type: .movie, title: "")

        let candidates = LibraryMetadataHydrationPolicy.candidates(
            for: ["missing", "local-only"],
            mediaItems: ["local-only": localItem]
        )

        #expect(candidates.isEmpty)
    }

    @Test
    func shouldPersistWhenTypeMatchesAndTMDBIDAgrees() {
        #expect(LibraryMetadataHydrationPolicy.shouldPersist(
            hydratedType: .series,
            hydratedTMDBID: 276161,
            requestedType: .series,
            knownTMDBID: 276161
        ))
    }

    @Test
    func shouldPersistWhenNoTMDBIDIsKnownYet() {
        #expect(LibraryMetadataHydrationPolicy.shouldPersist(
            hydratedType: .movie,
            hydratedTMDBID: 438631,
            requestedType: .movie,
            knownTMDBID: nil
        ))
    }

    @Test
    func shouldRejectCrossTypeHydrationOverwrite() {
        #expect(!LibraryMetadataHydrationPolicy.shouldPersist(
            hydratedType: .movie,
            hydratedTMDBID: 896977,
            requestedType: .series,
            knownTMDBID: 276161
        ))
    }

    @Test
    func shouldRejectConflictingTMDBIdentity() {
        #expect(!LibraryMetadataHydrationPolicy.shouldPersist(
            hydratedType: .series,
            hydratedTMDBID: 896977,
            requestedType: .series,
            knownTMDBID: 276161
        ))
    }

    @Test
    func hydratedItemPreservingKnownAliasesCarriesLegacyTMDBBridgeForOMDbResults() {
        let omdbItem = mediaItem(
            id: "movie-omdb-tt1160419",
            type: .movie,
            title: "Dune",
            year: 2021
        )

        let bridged = LibraryMetadataHydrationPolicy.hydratedItemPreservingKnownAliases(
            omdbItem,
            requestedItem: mediaItem(
                id: "movie-tmdb-438631",
                type: .movie,
                title: "Dune",
                year: 2021,
                tmdbId: 438631
            ),
            knownTMDBID: 438631
        )

        #expect(bridged.id == "movie-omdb-tt1160419")
        #expect(bridged.tmdbId == 438631)
    }

    @Test
    func hydratedItemPreservingKnownAliasesDoesNotOverwriteProviderTMDBIdentity() {
        let tmdbItem = mediaItem(
            id: "movie-tmdb-550",
            type: .movie,
            tmdbId: 550
        )

        let bridged = LibraryMetadataHydrationPolicy.hydratedItemPreservingKnownAliases(
            tmdbItem,
            requestedItem: tmdbItem,
            knownTMDBID: 438631
        )

        #expect(bridged.tmdbId == 550)
    }

    @Test
    func ratingHydrationPreservesExistingArtworkAndPresentationFields() {
        let requested = MediaItem(
            id: "movie-tmdb-438631",
            type: .movie,
            title: "Dune",
            year: 2021,
            posterPath: "/legacy-poster.jpg",
            backdropPath: "/legacy-backdrop.jpg",
            overview: "Existing overview",
            genres: ["Science Fiction"],
            imdbRating: nil,
            runtime: 155,
            tmdbId: 438_631,
            lastFetched: Date(timeIntervalSince1970: 200)
        )
        let hydrated = MediaItem(
            id: "movie-omdb-tt1160419",
            type: .movie,
            title: "Dune",
            year: 2021,
            imdbRating: 8.0,
            lastFetched: Date(timeIntervalSince1970: 100)
        )

        let merged = LibraryMetadataHydrationPolicy.hydratedItemPreservingKnownAliases(
            hydrated,
            requestedItem: requested,
            knownTMDBID: 438_631
        )

        #expect(merged.id == hydrated.id)
        #expect(merged.imdbRating == 8.0)
        #expect(merged.posterPath == requested.posterPath)
        #expect(merged.backdropPath == requested.backdropPath)
        #expect(merged.overview == requested.overview)
        #expect(merged.genres == requested.genres)
        #expect(merged.runtime == requested.runtime)
        #expect(merged.tmdbId == requested.tmdbId)
        #expect(merged.lastFetched == requested.lastFetched)
    }

    @Test
    func itemsToPersistKeepsCanonicalOMDbItemAndRequestedAlias() {
        let item = mediaItem(
            id: "movie-omdb-tt1160419",
            type: .movie,
            title: "Dune",
            tmdbId: 438631
        )

        let persisted = LibraryMetadataHydrationPolicy.itemsToPersist(
            hydrated: item,
            requestedID: "movie-tmdb-438631"
        )

        #expect(persisted.map(\.id) == ["movie-omdb-tt1160419", "movie-tmdb-438631"])
        #expect(persisted.map(\.tmdbId) == [438631, 438631])
    }

    @Test
    func itemsToPersistDoesNotDuplicateWhenRequestedIDIsCanonicalID() {
        let item = mediaItem(id: "movie-omdb-tt1160419", tmdbId: 438631)

        let persisted = LibraryMetadataHydrationPolicy.itemsToPersist(
            hydrated: item,
            requestedID: "movie-omdb-tt1160419"
        )

        #expect(persisted.map(\.id) == ["movie-omdb-tt1160419"])
    }

    private func mediaItem(
        id: String,
        type: MediaType = .movie,
        title: String? = nil,
        year: Int? = nil,
        posterPath: String? = nil,
        backdropPath: String? = nil,
        imdbRating: Double? = nil,
        tmdbId: Int? = nil
    ) -> MediaItem {
        MediaItem(
            id: id,
            type: type,
            title: title ?? "Title \(id)",
            year: year,
            posterPath: posterPath,
            backdropPath: backdropPath,
            imdbRating: imdbRating,
            tmdbId: tmdbId
        )
    }
}

@Suite("Library Folder Label Policy")
struct LibraryFolderLabelPolicyTests {
    @Test
    func systemRootUsesTopLevelTitle() {
        let root = makeFolder(
            id: LibraryFolder.systemFolderID(for: .watchlist),
            name: "Watchlist",
            parentId: nil,
            listType: .watchlist,
            folderKind: .systemRoot,
            isSystem: true
        )

        #expect(LibraryFolderLabelPolicy.chipTitle(for: root, in: [root]) == "Unsorted")
        #expect(LibraryFolderLabelPolicy.fullPath(for: root, in: [root]) == "Unsorted")
    }

    @Test
    func manualFolderUnderSystemRootKeepsSimpleName() {
        let root = makeFolder(
            id: LibraryFolder.systemFolderID(for: .favorites),
            name: "Favorites",
            parentId: nil,
            listType: .favorites,
            folderKind: .systemRoot,
            isSystem: true
        )
        let child = makeFolder(
            id: "manual-sci-fi",
            name: "Sci-Fi",
            parentId: root.id,
            listType: .favorites
        )

        #expect(LibraryFolderLabelPolicy.chipTitle(for: child, in: [root, child]) == "Sci-Fi")
    }

    @Test
    func manualChildFolderIncludesParentBreadcrumb() {
        let root = makeFolder(
            id: LibraryFolder.systemFolderID(for: .watchlist),
            name: "Watchlist",
            parentId: nil,
            listType: .watchlist,
            folderKind: .systemRoot,
            isSystem: true
        )
        let parent = makeFolder(
            id: "anime",
            name: "Anime",
            parentId: root.id,
            listType: .watchlist
        )
        let child = makeFolder(
            id: "spring-2026",
            name: "Spring 2026",
            parentId: parent.id,
            listType: .watchlist
        )

        #expect(LibraryFolderLabelPolicy.chipTitle(for: child, in: [root, parent, child]) == "Anime › Spring 2026")
    }

    @Test
    func multiLevelHierarchyProducesFullReadablePath() {
        let root = makeFolder(
            id: LibraryFolder.systemFolderID(for: .favorites),
            name: "Favorites",
            parentId: nil,
            listType: .favorites,
            folderKind: .systemRoot,
            isSystem: true
        )
        let parent = makeFolder(id: "marvel", name: "Marvel", parentId: root.id, listType: .favorites)
        let child = makeFolder(id: "phase-1", name: "Phase 1", parentId: parent.id, listType: .favorites)
        let grandchild = makeFolder(id: "origins", name: "Origins", parentId: child.id, listType: .favorites)

        #expect(
            LibraryFolderLabelPolicy.fullPath(for: grandchild, in: [root, parent, child, grandchild])
                == "Marvel › Phase 1 › Origins"
        )
    }

    @Test
    func duplicateChildNamesAreDisambiguatedByParentPath() {
        let root = makeFolder(
            id: LibraryFolder.systemFolderID(for: .watchlist),
            name: "Watchlist",
            parentId: nil,
            listType: .watchlist,
            folderKind: .systemRoot,
            isSystem: true
        )
        let movies = makeFolder(id: "movies", name: "Movies", parentId: root.id, listType: .watchlist)
        let tv = makeFolder(id: "tv", name: "TV", parentId: root.id, listType: .watchlist)
        let moviesFavorites = makeFolder(id: "movies-favorites", name: "Favorites", parentId: movies.id, listType: .watchlist)
        let tvFavorites = makeFolder(id: "tv-favorites", name: "Favorites", parentId: tv.id, listType: .watchlist)
        let folders = [root, movies, tv, moviesFavorites, tvFavorites]

        #expect(LibraryFolderLabelPolicy.chipTitle(for: moviesFavorites, in: folders) == "Movies › Favorites")
        #expect(LibraryFolderLabelPolicy.chipTitle(for: tvFavorites, in: folders) == "TV › Favorites")
    }

    @Test
    func missingParentFallsBackToFolderName() {
        let orphan = makeFolder(
            id: "orphan",
            name: "Loose Ends",
            parentId: "missing-parent",
            listType: .favorites
        )

        #expect(LibraryFolderLabelPolicy.chipTitle(for: orphan, in: [orphan]) == "Loose Ends")
    }

    @Test
    func cyclicParentChainsDoNotInfiniteLoopAndProvideStableBreadcrumbs() {
        let a = makeFolder(
            id: "a",
            name: "A",
            parentId: "b",
            listType: .watchlist
        )
        let b = makeFolder(
            id: "b",
            name: "B",
            parentId: "a",
            listType: .watchlist
        )

        // The policy intentionally stops when it detects a cycle, so we expect a best-effort path.
        #expect(LibraryFolderLabelPolicy.fullPath(for: a, in: [a, b]) == "B › A")
        #expect(LibraryFolderLabelPolicy.fullPath(for: b, in: [a, b]) == "A › B")
    }

    @Test
    func orderedUserFoldersRespectsManualOrderAndAppendsMissingFolders() {
        let alpha = makeFolder(id: "alpha", name: "Alpha", listType: .watchlist)
        let beta = makeFolder(id: "beta", name: "Beta", listType: .watchlist)
        let gamma = makeFolder(id: "gamma", name: "Gamma", listType: .watchlist)

        let ordered = LibraryFolderSelectionPolicy.orderedUserFolders(
            [alpha, beta, gamma],
            manualFolderOrderIDs: ["gamma", "missing", "alpha"]
        )

        #expect(ordered.map(\.id) == ["gamma", "alpha", "beta"])
    }

    @Test
    func orderedUserFoldersFallsBackToNaturalOrderWhenManualOrderIsEmpty() {
        let alpha = makeFolder(id: "alpha", name: "Alpha", listType: .favorites)
        let beta = makeFolder(id: "beta", name: "Beta", listType: .favorites)

        #expect(
            LibraryFolderSelectionPolicy.orderedUserFolders(
                [alpha, beta],
                manualFolderOrderIDs: []
            ).map(\.id) == ["alpha", "beta"]
        )
    }

    @Test
    func selectedFolderIDAfterReloadKeepsLoadedSelectionAndClearsStaleSelection() {
        let alpha = makeFolder(id: "alpha", name: "Alpha", listType: .watchlist)
        let beta = makeFolder(id: "beta", name: "Beta", listType: .watchlist)

        #expect(
            LibraryFolderSelectionPolicy.selectedFolderIDAfterReload(
                loadedFolders: [alpha, beta],
                currentSelection: "beta"
            ) == "beta"
        )
        #expect(
            LibraryFolderSelectionPolicy.selectedFolderIDAfterReload(
                loadedFolders: [alpha],
                currentSelection: "beta"
            ) == nil
        )
        #expect(
            LibraryFolderSelectionPolicy.selectedFolderIDAfterReload(
                loadedFolders: [alpha],
                currentSelection: nil
            ) == nil
        )
    }

    @Test
    func manualFolderOrderIDsAfterReloadingExcludesSystemFolders() {
        let root = makeFolder(
            id: LibraryFolder.systemFolderID(for: .watchlist),
            name: "Watchlist",
            listType: .watchlist,
            folderKind: .systemRoot,
            isSystem: true
        )
        let alpha = makeFolder(id: "alpha", name: "Alpha", listType: .watchlist)
        let beta = makeFolder(id: "beta", name: "Beta", listType: .watchlist)

        #expect(
            LibraryFolderSelectionPolicy.manualFolderOrderIDs(afterReloading: [root, alpha, beta])
                == ["alpha", "beta"]
        )
    }

    private func makeFolder(
        id: String,
        name: String,
        parentId: String? = nil,
        listType: UserLibraryEntry.ListType,
        folderKind: LibraryFolder.FolderKind = .manual,
        isSystem: Bool = false
    ) -> LibraryFolder {
        LibraryFolder(
            id: id,
            name: name,
            parentId: parentId,
            listType: listType,
            folderKind: folderKind,
            isSystem: isSystem,
            sortOrder: 0,
            createdAt: Date(timeIntervalSince1970: 0),
            updatedAt: Date(timeIntervalSince1970: 0)
        )
    }
}
