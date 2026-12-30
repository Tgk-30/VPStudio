import Foundation
import Testing
#if canImport(UIKit)
import SwiftUI
import UIKit
#endif
@testable import VPStudio

@Suite("Local saved titles on Home")
@MainActor
struct DiscoverSavedHomeShelvesTests {
    @Test func shelvesUseActualMembershipAcrossFoldersAndBoundCachedRows() async throws {
        let db = try DatabaseManager(inMemoryNamed: "home-saved-\(UUID())")
        try await db.migrate()
        let weekend = try await db.createLibraryFolder(name: "Weekend", listType: .watchlist)
        for index in 0..<15 {
            let item = media("saved-\(index)", title: "Saved \(index)")
            try await db.saveMediaItem(item)
            try await db.addToLibrary(entry(item.id, list: .watchlist, time: Double(index),
                folder: index.isMultiple(of: 2) ? weekend.id : ""))
        }
        try await db.addToLibrary(entry("no-cached-title", list: .watchlist, time: 40))
        try await db.addToLibrary(entry("saved-2", list: .favorites, time: 1))
        let snapshot = try await db.fetchSavedHomeShelves(lists: [.watchlist, .favorites, .history])
        #expect(snapshot[.watchlist]?.map(\.id) == (3...14).reversed().map { "saved-\($0)" })
        #expect(snapshot[.favorites]?.map(\.id) == ["saved-2"])
        #expect(snapshot[.history] == nil)
        #expect(snapshot[.watchlist]?.first?.year == 2024)
        #expect(snapshot[.watchlist]?.first?.imdbRating == 8.1)
    }

    @Test func detailMembershipUpdatesHomeAndColdReopenWithoutTouchingTheOtherList() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("home-saved-\(UUID())")
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: path) }
        let sqlite = path.appendingPathComponent("fixture.sqlite").path
        let db = try DatabaseManager(path: sqlite)
        try await db.migrate()
        let item = media("home-feature", title: "Harbor at Noon")
        try await db.saveMediaItem(item)
        let state = AppState(database: db)
        let detail = DetailViewModel(appState: state)
        detail.setPreviewContext(.init(id: item.id, type: item.type, title: item.title,
                                       year: item.year, posterPath: nil, imdbRating: nil, tmdbId: nil))
        let home = DiscoverViewModel(database: db)
        await home.load(apiKey: "")
        await detail.applyLibraryMembership(detail.libraryMembershipIntent(for: .watchlist, included: true))
        await detail.applyLibraryMembership(detail.libraryMembershipIntent(for: .favorites, included: true))
        await home.loadSavedHomeShelves(lists: [.watchlist, .favorites])
        #expect(home.savedHomeShelves[.watchlist]?.map(\.title) == ["Harbor at Noon"])
        #expect(home.savedHomeShelves[.favorites]?.map(\.id) == [item.id])
        await detail.applyLibraryMembership(detail.libraryMembershipIntent(for: .watchlist, included: false))
        await home.loadSavedHomeShelves(lists: [.watchlist, .favorites])
        #expect(home.savedHomeShelves[.watchlist]?.isEmpty == true)
        #expect(home.savedHomeShelves[.favorites]?.map(\.id) == [item.id])
        #expect(home.settledSavedHomeShelfLists == [.watchlist, .favorites])
        let reopened = DiscoverViewModel(database: try DatabaseManager(path: sqlite))
        await reopened.load(apiKey: "")
        await reopened.loadSavedHomeShelves(lists: [.favorites])
        #expect(reopened.savedHomeShelves.keys.sorted(by: { $0.rawValue < $1.rawValue }) == [.favorites])
        #expect(reopened.savedHomeShelves[.favorites]?.map(\.title) == ["Harbor at Noon"])
        #expect(reopened.settledSavedHomeShelfLists == [.favorites])
    }

    @Test func invalidationBeforeACatalogChangeRejectsInFlightPersonalRows() async throws {
        let db = try DatabaseManager(inMemoryNamed: "home-saved-guard-\(UUID())")
        try await db.migrate()
        let gate = Gate()
        let preview = MediaPreview(id: "local-only", type: .movie, title: "Local Test",
            year: 2024, posterPath: nil, imdbRating: nil, tmdbId: nil)
        let home = DiscoverViewModel(database: db, savedHomeShelfLoader: { _, _ in
            await gate.wait()
            return [.favorites: [preview]]
        })
        await home.loadSavedHomeShelves(lists: [.favorites])
        #expect(home.savedHomeShelves.isEmpty)
        await home.load(apiKey: "")
        let load = Task { await home.loadSavedHomeShelves(lists: [.favorites]) }
        await gate.waitUntilEntered()
        #expect(home.settledSavedHomeShelfLists.isEmpty)
        home.invalidateLocalSavedShelves()
        await gate.release()
        await load.value
        #expect(!home.allowsLocalSavedShelves && home.savedHomeShelves.isEmpty)
        #expect(home.settledSavedHomeShelfLists.isEmpty)
    }

    @Test(arguments: [false, true])
    func unreadSavedShelfDoesNotBecomeEmptyOrChangeTheReturnTarget(preloaded: Bool) async throws {
        let db = try DatabaseManager(inMemoryNamed: "home-saved-unread-\(UUID())")
        try await db.migrate()
        let item = media("retained-shelf", title: "Harbor at Noon")
        let watch = entry(item.id, list: .watchlist, time: 1)
        let favorite = entry(item.id, list: .favorites, time: 2)
        try await db.saveMediaItem(item)
        try await db.addToLibrary(watch)
        try await db.addToLibrary(favorite)
        let storedWatchlist = try await db.fetchLibraryEntries(listType: .watchlist)
        let storedFavorites = try await db.fetchLibraryEntries(listType: .favorites)
        #expect(storedWatchlist.map(\.mediaId) == [item.id] && storedFavorites.map(\.mediaId) == [item.id])
        let home = DiscoverViewModel(database: db)
        await home.load(apiKey: "")
        if preloaded { await home.loadSavedHomeShelves(lists: [.watchlist, .favorites]) }

        let shelf = DiscoverHomeSection.savedList(.watchlist)
        let neighbor = DiscoverHomeSection.catalog("trending")
        let owner = home.homeViewport.attach()
        if preloaded { home.homeViewport.remember(shelf, in: [.heading, shelf, neighbor], owner: owner) }
        try await db.writeInTransaction { db in
            try db.execute(sql: "ALTER TABLE user_library RENAME TO qa_held_user_library")
        }
        await home.loadSavedHomeShelves(lists: [.watchlist])
        let retainsWatchlist = home.savedHomeShelves[.watchlist]?.first?.id == item.id
        #expect(retainsWatchlist == preloaded)
        #expect(home.failedSavedHomeShelfLists == [.watchlist] && !home.isRefreshingSavedHomeShelves)
        #expect(home.savedHomeShelves[.favorites] == nil)
        #expect(home.settledSavedHomeShelfLists == [.watchlist])
        if preloaded {
            let layout = retainsWatchlist ? [.heading, shelf, neighbor] : [.heading, neighbor]
            #expect(home.homeViewport.target(in: layout, owner: owner) == shelf)
        }

        try await db.writeInTransaction { db in
            try db.execute(sql: "ALTER TABLE qa_held_user_library RENAME TO user_library")
        }
        await home.loadSavedHomeShelves(lists: [.watchlist])
        #expect(home.savedHomeShelves[.watchlist]?.map(\.id) == [item.id])
        #expect(home.failedSavedHomeShelfLists.isEmpty && !home.isRefreshingSavedHomeShelves)
        #expect(try await db.fetchLibraryEntries(listType: .watchlist) == storedWatchlist)
        #expect(try await db.fetchLibraryEntries(listType: .favorites) == storedFavorites)
    }

    @Test func aSuccessfulEmptyRetrySupersedesTheRetainedCardAndNotice() async throws {
        let db = try DatabaseManager(inMemoryNamed: "home-saved-empty-\(UUID())")
        try await db.migrate()
        let item = media("empty-on-retry", title: "After the Ferry")
        try await db.saveMediaItem(item)
        try await db.addToLibrary(entry(item.id, list: .favorites, time: 1))
        let home = DiscoverViewModel(database: db)
        await home.load(apiKey: "")
        await home.loadSavedHomeShelves(lists: [.favorites])
        try await db.writeInTransaction { db in
            try db.execute(sql: "ALTER TABLE user_library RENAME TO qa_held_user_library")
        }
        await home.loadSavedHomeShelves(lists: [.favorites])
        #expect(home.failedSavedHomeShelfLists == [.favorites])
        #expect(home.savedHomeShelves[.favorites]?.map(\.id) == [item.id])
        try await db.writeInTransaction { db in
            try db.execute(sql: "ALTER TABLE qa_held_user_library RENAME TO user_library")
        }
        try await db.removeFromLibrary(mediaId: item.id, listType: .favorites)
        await home.loadSavedHomeShelves(lists: [.favorites])
        #expect(home.savedHomeShelves[.favorites] == [])
        #expect(home.settledSavedHomeShelfLists == [.favorites] && home.failedSavedHomeShelfLists.isEmpty)
    }

    @Test(arguments: [false, true])
    func lateFailedReadCannotReplaceANewerListOrPublishAfterReset(reset: Bool) async throws {
        let db = try DatabaseManager(inMemoryNamed: "home-saved-retired-\(UUID())")
        try await db.migrate()
        let item = media("other-shelf", title: "After the Ferry")
        try await db.saveMediaItem(item)
        try await db.addToLibrary(entry(item.id, list: .favorites, time: 1))
        let gate = Gate()
        let home = DiscoverViewModel(database: db, savedHomeShelfLoader: { database, lists in
            if lists == [.watchlist] {
                await gate.wait()
                throw URLError(.cannotOpenFile)
            }
            return try await database.fetchSavedHomeShelves(lists: lists)
        })
        await home.load(apiKey: "")
        let retired = Task { await home.loadSavedHomeShelves(lists: [.watchlist]) }
        await gate.waitUntilEntered()
        #expect(home.isRefreshingSavedHomeShelves)
        if reset { home.handleSensitiveDataReset() }
        else { await home.loadSavedHomeShelves(lists: [.favorites]) }
        await gate.release()
        await retired.value
        #expect(!home.isRefreshingSavedHomeShelves && home.failedSavedHomeShelfLists.isEmpty)
        if reset {
            #expect(!home.allowsLocalSavedShelves && home.savedHomeShelves.isEmpty)
            #expect(home.settledSavedHomeShelfLists.isEmpty)
        } else {
            #expect(home.savedHomeShelves[.favorites]?.map(\.id) == [item.id])
            #expect(home.savedHomeShelves[.watchlist] == nil && home.settledSavedHomeShelfLists == [.favorites])
        }
    }

    #if canImport(UIKit)
    @Test func savedShelfRecoveryWordingAndActionFitAtStandardAndLargestText() throws {
        guard let output = ProcessInfo.processInfo.environment["VPSTUDIO_RESUME_GEOMETRY_OUTPUT"] else { return }
        for (name, size) in [("regular", DynamicTypeSize.large), ("largest", .accessibility5)] {
            for (state, retainsTitles, isRetrying) in [("retained", true, false), ("cold", false, false), ("retrying", true, true)] {
                let view = DiscoverSavedShelvesRecoveryNotice(retainsTitles: retainsTitles, isRetrying: isRetrying, onRetry: {})
                    .padding(16).frame(width: 440)
                    .background(Color.black)
                    .environment(\.dynamicTypeSize, size)
                    .environment(\.colorScheme, .dark)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                let image = try #require(renderer.uiImage?.pngData())
                try image.write(to: URL(fileURLWithPath: output).appendingPathComponent("\(name)-saved-shelves-\(state).png"))
            }
        }
    }
    #endif

    private func media(_ id: String, title: String) -> MediaItem {
        MediaItem(id: id, type: .movie, title: title, year: 2024, posterPath: nil,
            backdropPath: nil, overview: nil, genres: [], imdbRating: 8.1,
            runtime: nil, status: nil, tmdbId: nil, lastFetched: nil)
    }

    private func entry(_ id: String, list: UserLibraryEntry.ListType, time: Double, folder: String = "") -> UserLibraryEntry {
        UserLibraryEntry(id: "\(id)-\(list.rawValue)", mediaId: id, folderId: folder,
            listType: list, addedAt: Date(timeIntervalSince1970: 1_710_000_000 + time))
    }

    private actor Gate {
        private var held: CheckedContinuation<Void, Never>?
        private var observer: CheckedContinuation<Void, Never>?
        func wait() async {
            await withCheckedContinuation { continuation in
                held = continuation
                observer?.resume()
                observer = nil
            }
        }
        func waitUntilEntered() async {
            if held == nil { await withCheckedContinuation { observer = $0 } }
        }
        func release() { held?.resume(); held = nil }
    }
}
