#if os(visionOS)
import Foundation
import GRDB
import Synchronization
import Testing
@testable import VPStudio

/// Posters that come on screen together read their Watchlist and Favourites
/// state in one snapshot, and follow library changes through one subscription.
@MainActor @Suite("Poster membership reads")
struct PosterMembershipReadsTests {
    private func preview(_ number: Int) -> MediaPreview {
        MediaPreview(id: "movie-tmdb-\(7_000 + number)", type: .movie, title: "Title \(number)", tmdbId: 7_000 + number)
    }

    private func library() async throws -> (DatabaseManager, AppState) {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        return (database, AppState(database: database, secretStore: TestSecretStore()))
    }

    @Test func postersThatAskTogetherShareOneSnapshotReadAndEachGetsItsOwnAnswer() async throws {
        let (database, app) = try await library()
        let items = (0..<12).map(preview)
        for (index, item) in items.enumerated() {
            if index % 3 == 0 { try await database.addToLibraryIfMissing(mediaId: item.id, listType: .watchlist) }
            if index % 4 == 0 { try await database.addToLibraryIfMissing(mediaId: item.id, listType: .favorites) }
        }
        let reads = PosterMembershipReads()
        let posters = items.map { _ in PosterLibraryActions(reads: reads) }

        // Statements are counted so the test says what sharing a read changes and what it does not.
        let statements = Mutex(0)
        try await database.readSnapshot { db in
            db.trace { event in
                let sql = event.description
                if sql.contains("SELECT"), sql.contains(UserLibraryEntry.databaseTableName) { statements.withLock { $0 += 1 } }
            }
        }
        await withTaskGroup(of: Void.self) { group in
            for (poster, item) in zip(posters, items) {
                group.addTask { @MainActor in await poster.load(item, app: app) }
            }
        }
        try await database.readSnapshot { $0.trace() }

        #expect(reads.readCount == 1, "twelve posters, one snapshot read")
        #expect(statements.withLock { $0 } == 12, "still one membership query for each poster")
        for (index, (poster, item)) in zip(posters, items).enumerated() {
            let adds = poster.actions(for: item, app: app).map(\.add)
            #expect(adds == [index % 3 != 0, index % 4 != 0], "poster \(index)")
            #expect(!poster.readFailed)
        }

        // A poster that asks later starts a read of its own, and sees a change made since.
        try await database.addToLibraryIfMissing(mediaId: items[1].id, listType: .watchlist)
        await posters[1].load(items[1], app: app)
        #expect(reads.readCount == 2)
        #expect(posters[1].actions(for: items[1], app: app).map(\.add) == [false, true])
    }

    @Test func twoPostersOfOneTitleAreBothAnsweredByTheSameRead() async throws {
        let (database, app) = try await library()
        let item = preview(1)
        try await database.addToLibraryIfMissing(mediaId: item.id, listType: .favorites)
        let reads = PosterMembershipReads()
        let first = PosterLibraryActions(reads: reads), second = PosterLibraryActions(reads: reads)
        async let a: Void = first.load(item, app: app)
        async let b: Void = second.load(item, app: app)
        _ = await (a, b)
        #expect(reads.readCount == 1)
        #expect(first.actions(for: item, app: app).map(\.add) == [true, false])
        #expect(second.actions(for: item, app: app) == first.actions(for: item, app: app))
    }

    @Test func eachLibraryIsReadFromItsOwnDatabase() async throws {
        let (saved, savedApp) = try await library()
        let (_, emptyApp) = try await library()
        let item = preview(2)
        try await saved.addToLibraryIfMissing(mediaId: item.id, listType: .watchlist)
        let reads = PosterMembershipReads()
        let inSaved = PosterLibraryActions(reads: reads), inEmpty = PosterLibraryActions(reads: reads)
        async let a: Void = inSaved.load(item, app: savedApp)
        async let b: Void = inEmpty.load(item, app: emptyApp)
        _ = await (a, b)
        #expect(reads.readCount == 2)
        #expect(inSaved.actions(for: item, app: savedApp).map(\.add) == [false, true])
        #expect(inEmpty.actions(for: item, app: emptyApp).map(\.add) == [true, true])
    }

    @Test func aFailedReadReachesEveryWaitingPosterAndTheNextReadRecovers() async throws {
        let (database, app) = try await library()
        let items = (0..<4).map(preview)
        try await database.addToLibraryIfMissing(mediaId: items[0].id, listType: .watchlist)
        let reads = PosterMembershipReads()
        let posters = items.map { _ in PosterLibraryActions(reads: reads) }
        func loadAll() async {
            await withTaskGroup(of: Void.self) { group in
                for (poster, item) in zip(posters, items) {
                    group.addTask { @MainActor in await poster.load(item, app: app) }
                }
            }
        }
        try await database.writeInTransaction { try $0.execute(sql: "ALTER TABLE user_library RENAME TO user_library_away") }
        await loadAll()
        let failed = posters.filter { $0.readFailed }.count
        #expect(failed == posters.count, "nobody is left waiting, nobody is shown a guess")
        for (poster, item) in zip(posters, items) { #expect(poster.actions(for: item, app: app).isEmpty) }

        try await database.writeInTransaction { try $0.execute(sql: "ALTER TABLE user_library_away RENAME TO user_library") }
        await loadAll()
        let stillFailed = posters.filter { $0.readFailed }.count
        #expect(stillFailed == 0)
        #expect(posters[0].actions(for: items[0], app: app).map(\.add) == [false, true])
        #expect(posters[3].actions(for: items[3], app: app).map(\.add) == [true, true])
    }

    @Test func aLibraryChangeIsCountedOnceForEveryPoster() async throws {
        let changes = PosterLibraryChanges.shared
        let before = changes.revision
        NotificationCenter.default.post(name: .libraryDidChange, object: nil)
        // Other suites post the same notification, so the count may rise by more than one.
        for _ in 0..<200 where changes.revision == before { try await Task.sleep(for: .milliseconds(5)) }
        #expect(changes.revision != before)
    }
}
#endif
