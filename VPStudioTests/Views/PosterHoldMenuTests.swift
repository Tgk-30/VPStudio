#if os(visionOS)
import SwiftUI
import GRDB
import Synchronization
import Testing
import UIKit
@testable import VPStudio

@MainActor @Suite("Poster hold menu", .serialized)
struct PosterHoldMenuTests {
    private let item = MediaPreview(id: "movie-tmdb-183", type: .movie, title: "Copper Harbor", tmdbId: 183)

    @Test func oneMembershipQueryPerPosterReturnsBothActionsAcrossAliases() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        try await database.addToLibraryIfMissing(mediaId: "movie-omdb-tt9900000", listType: .watchlist)
        try await database.addToLibraryIfMissing(mediaId: "series-omdb-tt9900000", listType: .favorites)
        let app = AppState(database: database, secretStore: TestSecretStore())
        let library = PosterLibraryActions()
        let movie = MediaPreview(id: "movie-imdb-tt9900000", type: .movie, title: "Island")
        let series = MediaPreview(id: "series-imdb-tt9900000", type: .series, title: "Island")

        let reads = Mutex(0)
        try await database.readSnapshot { db in
            db.trace { event in
                let sql = event.description
                if sql.contains("SELECT"), sql.contains(UserLibraryEntry.databaseTableName) {
                    reads.withLock { $0 += 1 }
                }
            }
        }
        await library.load(movie, app: app)
        let movieActions = library.actions(for: movie, app: app)
        let movieReads = reads.withLock { $0 }
        await library.load(series, app: app)
        let seriesActions = library.actions(for: series, app: app)
        try await database.readSnapshot { $0.trace() }

        #expect(movieActions.map(\.add) == [false, true])
        #expect(seriesActions.map(\.add) == [true, false])
        #expect(movieReads == 1)
        #expect(reads.withLock { $0 } == 2)
    }

    @Test func aRetainedActionCannotUndoANewerChangeOrEditAnotherPoster() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let app = AppState(database: db, secretStore: TestSecretStore())
        let library = PosterLibraryActions()
        await library.load(item, app: app)
        let add = try #require(library.actions(for: item, app: app).first)
        try await db.addToLibraryIfMissing(mediaId: item.id, listType: .watchlist)
        await library.load(item, app: app)
        let remove = try #require(library.actions(for: item, app: app).first)
        #expect(remove.label == "Remove from Watchlist")
        let stale = library.start(add, item: item, app: app)
        #expect(stale == nil)
        let other = MediaPreview(id: "movie-tmdb-184", type: .movie, title: "Island")
        await library.load(other, app: app)
        let misplaced = library.start(remove, item: other, app: app)
        #expect(misplaced == nil)
        #expect(try await db.isInLibrary(mediaId: item.id, listType: .watchlist))
    }

    @Test func failedWritesRestoreBothLabelsAndASecondPressCannotReverseTheFirst() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        try await db.addToLibraryIfMissing(mediaId: item.id, listType: .favorites)
        try await db.writeInTransaction { db in
            try db.execute(sql: """
                CREATE TRIGGER reject_add BEFORE INSERT ON user_library
                BEGIN SELECT RAISE(ABORT, 'fixture rejected'); END;
                CREATE TRIGGER reject_remove BEFORE DELETE ON user_library
                BEGIN SELECT RAISE(ABORT, 'fixture rejected'); END;
                """)
        }
        let app = AppState(database: db, secretStore: TestSecretStore())
        let library = PosterLibraryActions()
        await library.load(item, app: app)
        let original = library.actions(for: item, app: app)
        #expect(original.map(\.label) == ["Add to Watchlist", "Remove from Favorites"])
        for action in original {
            let task = library.start(action, item: item, app: app)
            let inverse = try #require(library.actions(for: item, app: app).first { $0.list == action.list })
            #expect(library.isSaving(action.list) && inverse.add != action.add)
            let repeatPress = library.start(inverse, item: item, app: app)
            #expect(repeatPress == nil)
            await task?.value
            #expect(!library.isSaving(action.list))
            #expect(library.actions(for: item, app: app) == original)
            #expect(library.feedback == "Couldn’t update " + action.list.displayName)
        }
    }

    @Test func firstActivationAndAccessibleActionsAtLargestType() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        try await db.addToLibraryIfMissing(mediaId: item.id, listType: .favorites)
        let app = AppState(database: db, secretStore: TestSecretStore())
        var opened: [String] = []
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            MediaRow(title: "Popular", items: [item], allowsEntranceAnimation: false,
                     allowsPosterLibrary: true, onSelect: { opened.append($0.id) })
                .environment(app).environment(\.dynamicTypeSize, .accessibility5),
            width: 920, height: 1200)
        defer { host.close() }
        func names() -> [String] {
            SwiftUIViewDiagnosticHost.elements(host.rootView)
                .filter { $0.accessibilityLabel?.hasPrefix(item.title) == true }
                .flatMap { ($0.accessibilityCustomActions ?? []).map(\.name) }
        }
        let ready = await SwiftUIViewDiagnosticHost.waitUntil {
            host.accessibleText().contains { $0.hasPrefix(item.title) }
        }
        try #require(ready)
        let activated = host.activate(item.title)
        #expect(activated && opened == [item.id])
        let populated = await SwiftUIViewDiagnosticHost.waitUntil {
            names().contains("Add to Watchlist") && names().contains("Remove from Favorites")
        }
        try #require(populated, "Actions: \(names())")
        #expect(names().contains("More Info") && !names().contains("Download"))
        let info = host.perform("More Info", on: item.title)
        #expect(info && opened == [item.id, item.id])
        for (list, included) in [(UserLibraryEntry.ListType.watchlist, true), (.favorites, false)] {
            let action = (included ? "Add to " : "Remove from ") + list.displayName
            let inverse = (included ? "Remove from " : "Add to ") + list.displayName
            let performed = host.perform(action, on: item.title)
            try #require(performed)
            let changed = await SwiftUIViewDiagnosticHost.waitUntil { names().contains(inverse) }
            #expect(changed)
            let deadline = ContinuousClock.now + .seconds(3)
            while try await db.isInLibrary(mediaId: item.id, listType: list) != included, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(try await db.isInLibrary(mediaId: item.id, listType: list) == included)
        }
        #expect(opened == [item.id, item.id])
        #expect(try await db.fetchMediaItemResolvingAliases(id: item.id)?.title == item.title)
    }
}
#endif
