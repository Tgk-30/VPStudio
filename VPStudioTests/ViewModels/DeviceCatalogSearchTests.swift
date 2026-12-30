import Foundation
import GRDB
import Testing
#if os(visionOS)
import SwiftUI
import UIKit
#endif
@testable import VPStudio

@Suite("On-device title search")
struct DeviceCatalogSearchTests {
    @Test func indexesSavedTitlesWithoutAStoredQueryOrProviderAndRanksExactFirst() async throws {
        let items: [MediaItem] = [
            .init(id: "bleach-original", type: .series, title: "Bleach", year: 2004),
            .init(id: "bleach-tybw", type: .series, title: "BLEACH: Thousand-Year Blood War", year: 2022),
            .init(id: "amelie", type: .movie, title: "Amélie", year: 2001),
            .init(id: "amelie-diner", type: .movie, title: "Amélie Diner", year: 2018),
            .init(id: "a-night", type: .movie, title: "A Night with Amélie", year: 2020),
            .init(id: "chosen-jp", type: .series, title: "千と千尋の神隠し")
        ]
        let db = try await seed(items)
        let search = DeviceCatalogSearch(database: db)
        #expect(try await search.search(query("bleach thousand year blood wars")).titles.map(\.id) == ["bleach-tybw"])
        #expect(try await search.search(query("blood bleach thousand")).titles.map(\.id) == ["bleach-tybw"])
        #expect(try await search.search(query("ＡＭＥＬＩＥ")).titles.map(\.id) == ["amelie", "amelie-diner", "a-night"])
        #expect(try await search.search(query("千尋")).titles.map(\.id) == ["chosen-jp"])
        #expect(try await search.search(query("bleach", .movie)).titles.isEmpty)
        #expect(try await search.search(query("%_'")).titles.isEmpty)
        let count = try await db.readSnapshot { try MediaItem.fetchCount($0) }
        #expect(count == items.count)
    }

    @Test func keysetRetainsEqualNamesAndDifferentTypesAcrossPages() async throws {
        let items = (0..<69).map { index in
            MediaItem(id: String(format: "%03d", index), type: index.isMultiple(of: 2) ? .movie : .series,
                      title: index.isMultiple(of: 2) ? "Window" : "WINDOW", year: 1902 + index)
        }
        let search = DeviceCatalogSearch(database: try await seed(items))
        var cursor: DeviceCatalogCursor?
        var collected: [String] = []
        var pageSizes: [Int] = []
        for _ in 0..<4 {
            let page = try await search.search(query("window"), after: cursor)
            pageSizes.append(page.titles.count)
            collected += page.titles.map(\.id)
            cursor = page.next
            if cursor == nil { break }
        }
        #expect(pageSizes == [30, 30, 9])
        #expect(collected == items.map(\.id))
        #expect(cursor == nil)
    }

    @Test func completeTitleWordsLeadPartialMatchesWithoutLosingLaterPages() async throws {
        let items: [MediaItem] = [
            .init(id: "sequel", type: .series, title: "BLEACH: Thousand-Year Blood War", year: 2022),
            .init(id: "contained", type: .series, title: "A Guide to Bleach Thousand-Year Blood Battles"),
            .init(id: "reordered", type: .series, title: "Blood Before the Thousand Year of Bleach")
        ] + (0..<35).map { n in
            .init(id: "word-internal-\(n)", type: .series, title: String(format: "Bleach Thousand-Year Bloodline %02d", n))
        }
        let search = DeviceCatalogSearch(database: try await seed(items))
        let request = query("Bleach Thousand-Year Blood", .series)
        let first = try await search.search(request)
        let second = try await search.search(request, after: try #require(first.next))
        #expect(Array(first.titles.prefix(3)).map(\.id) == ["sequel", "contained", "reordered"])
        #expect(first.titles.count == 30 && second.titles.count == 8 && second.next == nil)
        let all = first.titles + second.titles
        #expect(Set(all.map(\.id)) == Set(items.map(\.id)))
        #expect(all.count == items.count)
    }

    @Test func incompleteFinalWordsRemainSearchableWithoutPromotingAnInteriorSubstring() async throws {
        let search = DeviceCatalogSearch(database: try await seed([
            .init(id: "lead", type: .movie, title: "Dark Star"),
            .init(id: "inside", type: .movie, title: "A Film About Dark Star")
        ]))
        #expect(try await search.search(query("Dark Sta")).titles.map(\.id) == ["lead", "inside"])
    }

    @Test func findsSavedOriginalTitlesWithoutReplacingTheDisplayTitleOrIgnoringFilters() async throws {
        var localized = MediaItem(id: "local-series", type: .series, title: "The Indigo Station", year: 2022, tmdbId: 91)
        localized.catalogOriginalTitle = "群青の駅"
        let db = try await seed([
            localized,
            .init(id: "display-exact", type: .movie, title: "群青の駅", year: 1982, tmdbId: 91),
            .init(id: "related", type: .series, title: "群青の駅 Guide", year: 2024, tmdbId: 92),
            .init(id: "wrong-binding", type: .series, title: "Another Station", year: 2022, tmdbId: 93)
        ])
        try await db.writeInTransaction {
            try $0.execute(sql: "UPDATE media_cache SET catalogOriginalTitle = ? WHERE id = ?",
                           arguments: ["91:群青の駅", "wrong-binding"])
        }
        let search = DeviceCatalogSearch(database: db)
        let ranked = try await search.search(query("群青の駅"))
        #expect(ranked.titles.map(\.id) == ["display-exact", "local-series", "related"])
        let exact = try await search.search(query("群青の駅 (2022) S02E04"))
        #expect(exact.titles.map(\.id) == ["local-series"])
        #expect(exact.titles.first?.title == "The Indigo Station")
        #expect(try await search.search(query("群青の駅 (2022)", .movie)).titles.isEmpty)
        #if !VPSTUDIO_DEVICE_CATALOG_ORIGINAL_BEFORE
        #expect(ranked.originalTitleMatchIDs == ["local-series"])
        #expect(exact.originalTitleMatchIDs == ["local-series"])
        #expect(try await search.search(query("The Indigo Station")).originalTitleMatchIDs.isEmpty)
        #expect(try await search.search(query("")).originalTitleMatchIDs.isEmpty)
        #endif
    }

    #if !VPSTUDIO_DEVICE_CATALOG_ORIGINAL_BEFORE
    @Test @MainActor func originalTitleMatchesKeepTheirRankAndReasonAcrossPagesAndQueryReplacement() async throws {
        var alias = MediaItem(id: "alias", type: .series, title: "The Indigo Station", year: 2022, tmdbId: 912001)
        alias.catalogOriginalTitle = "La gare indigo"
        let literal = (0..<31).map { index in
            MediaItem(id: String(format: "literal-%02d", index), type: .series, title: "La gare indigo", year: 2022)
        }
        let search = DeviceCatalogSearch(database: try await seed(literal + [alias,
            .init(id: "weaker", type: .series, title: "La Gare Indigo Guide", year: 2022)]))
        let model = DeviceCatalogWorkspace { try await search.search($0, after: $1) }
        await model.reload(query("La gare indigo"), debounce: false)
        #expect(model.titles.count == 30 && model.originalTitleMatchIDs.isEmpty)
        await model.loadMore()
        #expect(model.titles.count == 33 && model.next == nil)
        #expect(model.titles.suffix(3).map(\.id) == ["literal-30", "alias", "weaker"])
        #expect(model.originalTitleMatchIDs == ["alias"])
        let matched = try #require(model.titles.first { model.originalTitleMatchIDs.contains($0.id) })

        await model.reload(query("The Indigo Station"), debounce: false)
        let displayed = try #require(model.titles.first)
        #expect(model.titles.map(\.id) == ["alias"] && model.originalTitleMatchIDs.isEmpty)
        #expect(matched == displayed)
        #if os(visionOS)
        if let directory = ProcessInfo.processInfo.environment["VPSTUDIO_DEVICE_CATALOG_ORIGINAL_RENDER"] {
            for (name, type, width) in [("standard", DynamicTypeSize.large, 520.0),
                                        ("largest", DynamicTypeSize.accessibility5, 380.0)] {
                for (variant, item, reason) in [("original", matched, true), ("displayed", displayed, false)] {
                    let view = DeviceCatalogResultRow(item: item, matchedOriginalTitle: reason)
                        .environment(\.dynamicTypeSize, type)
                        .frame(width: width)
                        .fixedSize(horizontal: false, vertical: true)
                        .background(.black)
                        .environment(\.colorScheme, .dark)
                    let renderer = ImageRenderer(content: view)
                    renderer.scale = 2
                    let png = try #require(renderer.uiImage?.pngData())
                    try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(variant)-\(name).png"))
                }
            }
        }
        #endif
    }
    #endif

    @Test func episodeQueriesKeepTheExactSavedTitleIdentityAndReleaseYear() async throws {
        let db = try await seed([
            .init(id: "series-omdb-tt0434665", type: .series, title: "Bleach", year: 2004),
            .init(id: "series-omdb-tt14986406", type: .series, title: "BLEACH: Thousand-Year Blood War", year: 2022),
            .init(id: "series-omdb-tt9991234", type: .series, title: "BLEACH: Thousand-Year Blood War", year: 2022),
            .init(id: "movie-omdb-tt14986406", type: .movie, title: "BLEACH: Thousand-Year Blood War", year: 2022),
            .init(id: "series-quiet-2020", type: .series, title: "Quiet Harbor", year: 2020),
            .init(id: "series-quiet-2025", type: .series, title: "Quiet Harbor", year: 2025)
        ])
        let search = DeviceCatalogSearch(database: db)
        for text in ["bleach thousand year blood wars S02E04", "Bleach TYBW [2022] S02E04",
                     "Bleach Sennen Kessen-hen season 2, episode 4", "https://www.imdb.com/title/tt14986406/ S02E04"] {
            let result = try await search.search(query(text))
            #expect(result.titles.map(\.id) == ["series-omdb-tt14986406"], Comment(rawValue: text))
        }
        #expect(try await search.search(query("Bleach TYBW [2004] S02E04")).titles.isEmpty)
        #expect(try await search.search(query("Bleach TYBW S02E04", .movie)).titles.isEmpty)
        #expect(try await search.search(query("Quiet Harbor season 2 episode 4 [2025]")).titles.map(\.id) == ["series-quiet-2025"])
        #expect(try await search.search(query("tt9990001")).titles.isEmpty)
        #expect(try await search.search(query("Bleach")).titles.contains { $0.id == "series-omdb-tt0434665" })
    }

    @Test func savedTitleSearchKeepsTheCoordinateAfterALongTMDbSlug() async throws {
        let row = MediaItem(id: "series-omdb-tt14986406", type: .series, title: "The exact edition", year: 2022, tmdbId: 996542)
        let alternate = MediaItem(id: "series-tmdb-42", type: .series, title: row.title, year: 2004, tmdbId: 42)
        let movie = MediaItem(id: "movie-tmdb-996542", type: .movie, title: row.title, year: 2022, tmdbId: 996542)
        let db = try await seed([row, alternate, movie])
        let search = DeviceCatalogSearch(database: db)
        let slug = String(repeating: "long-share-slug-", count: 18)
        let text = "https://www.themoviedb.org/tv/996542-\(slug)/season/2?ref=ignore"
        let result = try await search.search(query(text))
        #expect(result.titles.map(\.id) == [row.id])
        #expect(query(text).titleIntent.requestedSeason == 2)
        #expect(try await search.search(query(text, .movie)).titles.isEmpty)
        #expect(try await search.search(query("\(text) (2004)")).titles.isEmpty)
        #expect(try await search.search(query("\(text) S03E04")).titles.isEmpty)
    }

    @Test func aWideSavedEpisodeQueryStillUsesTheBoundSequelIdentity() async throws {
        var localized = MediaItem(id: "series-tmdb-88", type: .series, title: "La guerre sanglante de mille ans",
                                  year: 2022, tmdbId: 88)
        localized.catalogOriginalTitle = "Ｂｌｅａｃｈ Ｓｅｎｎｅｎ Ｋｅｓｓｅｎ－ｈｅｎ"
        let db = try await seed([
            localized,
            .init(id: "series-omdb-tt0434665", type: .series, title: "Bleach", year: 2004),
            .init(id: "series-omdb-tt9991234", type: .series, title: "Bleach: Thousand-Year Blood War", year: 2022),
            .init(id: "movie-tmdb-89", type: .movie, title: "Bleach: Thousand-Year Blood War", year: 2022, tmdbId: 89)
        ])
        let search = DeviceCatalogSearch(database: db)
        let request = query("Ｂｌｅａｃｈ ＴＹＢＷ ２０２２　Ｓ０２Ｅ０４")
        #expect(request.titleIntent.year == 2022 && request.titleIntent.episodeLabel == "S02E04")
        let result = try await search.search(request)
        #expect(result.titles.map(\.id) == [localized.id])
        #expect(result.originalTitleMatchIDs == [localized.id])
        #expect(try await search.search(query("Ｂｌｅａｃｈ ＴＹＢＷ （２００４） Ｓ０２Ｅ０４")).titles.isEmpty)
    }

    @Test func verifiedBleachAliasFindsTheLocalizedSavedSeriesThroughItsBoundOriginalTitle() async throws {
        let original = "Bleach Sennen Kessen-hen"
        func localized(_ id: String, _ type: MediaType, _ year: Int, _ tmdb: Int) -> MediaItem {
            var item = MediaItem(id: id, type: type, title: "La guerre sanglante de mille ans",
                                 year: year, tmdbId: tmdb)
            item.catalogOriginalTitle = original
            return item
        }
        let expected = localized("series-tmdb-88", .series, 2022, 88)
        let db = try await seed([
            expected,
            localized("series-tmdb-89", .series, 2004, 89),
            localized("movie-tmdb-90", .movie, 2022, 90),
            localized("series-omdb-tt9991234", .series, 2022, 91),
            localized("series-tmdb-92", .series, 2022, 92)
        ])
        try await db.writeInTransaction {
            try $0.execute(sql: "UPDATE media_cache SET catalogOriginalTitle = ? WHERE id = ?",
                           arguments: ["88:" + original, "series-tmdb-92"])
        }
        let search = DeviceCatalogSearch(database: db)
        for text in ["bleach thousand year blood wars", "Bleach TYBW [2022] S02E04", original] {
            let page = try await search.search(query(text))
            #expect(page.titles.map(\.id) == [expected.id], Comment(rawValue: text))
            #expect(page.titles.first?.title == expected.title)
            #expect(page.originalTitleMatchIDs == [expected.id])
        }
        #expect(try await search.search(query("Bleach TYBW [2004] S02E04")).titles.isEmpty)
        #expect(try await search.search(query("Bleach TYBW", .movie)).titles.isEmpty)
        // A text alias must not pretend to prove an explicit IMDb identifier.
        #expect(try await search.search(query("tt14986406 S02E04")).titles.isEmpty)
    }

    @Test func aliasesCollapseOnlyWithinTheirTypedCatalogIdentity() async throws {
        let db = try await seed([
            .init(id: "movie-tmdb-1", type: .movie, title: "After Midnight", year: 1989, tmdbId: 1),
            .init(id: "legacy-1", type: .movie, title: "Midnight", year: 1989, tmdbId: 1),
            .init(id: "series-tmdb-1", type: .series, title: "Midnight", year: 2021, tmdbId: 1),
            .init(id: "movie-tmdb-2", type: .movie, title: "Midnight", year: 2025, tmdbId: 2),
            .init(id: "festival-cut", type: .movie, title: "Midnight", year: 2003)
        ])
        let search = DeviceCatalogSearch(database: db)
        let titles = try await search.search(query("Midnight")).titles
        #expect(Set(titles.map(\.id)) == ["legacy-1", "series-tmdb-1", "movie-tmdb-2", "festival-cut"])
        #expect(try await search.search(query("After Midnight")).titles.map(\.id) == ["movie-tmdb-1"])
    }

    @Test func parallelRequestsKeepFiltersSeparateOnFileBackedReaders() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let db = try DatabaseManager(path: directory.appendingPathComponent("catalog.sqlite").path)
        try await db.migrate()
        try await db.writeInTransaction { db in
            try MediaItem(id: "lost", type: .series, title: "Lost in Space").insert(db)
            try MediaItem(id: "moon", type: .movie, title: "Moon").insert(db)
        }
        let search = DeviceCatalogSearch(database: db)
        async let moon = search.search(query("moon", .movie))
        async let lost = search.search(query("Lost"))
        async let absent = search.search(query("Moon", .series))
        let results = try await [moon, lost, absent]
        #expect(results.map { $0.titles.map(\.id) } == [["moon"], ["lost"], []])
    }

    @Test @MainActor func aPageFromTheOldQueryCannotReplaceCurrentResults() async throws {
        let oldPage = Hold<DeviceCatalogPage>()
        let first = snapshot(["old"], next: cursor)
        let replacement = snapshot(["new"])
        let model = DeviceCatalogWorkspace { query, after in
            if query.text == "fresh" { return replacement }
            if after == nil { return first }
            return await oldPage.wait()
        }
        await model.reload(query("older"), debounce: false)
        let paging = Task { await model.loadMore() }
        await oldPage.waitUntilHeld()
        await model.reload(query("fresh"), debounce: false)
        var stale = snapshot(["stale"])
        #if !VPSTUDIO_DEVICE_CATALOG_ORIGINAL_BEFORE
        stale.originalTitleMatchIDs = ["stale"]
        #endif
        await oldPage.release(stale)
        await paging.value
        #expect(model.query == query("fresh"))
        #expect(model.titles.map(\.id) == ["new"] && model.next == nil && !model.isLoadingMore)
        #if !VPSTUDIO_DEVICE_CATALOG_ORIGINAL_BEFORE
        #expect(model.originalTitleMatchIDs.isEmpty)
        #endif
    }

    @Test @MainActor func closingInvalidatesEvenAnUncooperativeLoader() async throws {
        let opening = Hold<DeviceCatalogPage>()
        let model = DeviceCatalogWorkspace { _, _ in await opening.wait() }
        let work = Task { await model.reload(query("private"), debounce: false) }
        await opening.waitUntilHeld()
        model.invalidate()
        await opening.release(snapshot(["private"]))
        await work.value
        #expect(model.query == nil && model.titles.isEmpty)
    }

    @Test @MainActor func aFailedPageRetriesTheSameCursorAndKeepsTheFirstPage() async {
        struct ReadError: Error {}
        var requests: [DeviceCatalogCursor?] = []
        let firstCursor = cursor
        let model = DeviceCatalogWorkspace { _, cursor in
            requests.append(cursor)
            switch requests.count {
            case 1: return snapshot(["one"], next: firstCursor)
            case 2: throw ReadError()
            default: return snapshot(["one", "two"])
            }
        }
        await model.reload(query("test"), debounce: false)
        await model.loadMore()
        #expect(model.pageFailed && model.titles.map(\.id) == ["one"] && model.next == cursor)
        await model.loadMore()
        #expect(requests == [nil, cursor, cursor])
        #expect(!model.pageFailed && model.titles.map(\.id) == ["one", "two"] && model.next == nil)
    }

    @Test @MainActor func returningFromASavedTitleKeepsPagesAndContinuesFromTheirKeyset() async throws {
        let items = (0..<95).map { index in
            MediaItem(id: String(format: "moon-%03d", index), type: .movie,
                title: String(format: "Moon %03d", index), year: 1930 + index)
        }
        let catalog = DeviceCatalogSearch(database: try await seed(items))
        let scope = query("Moon", .movie)
        var requests: [DeviceCatalogCursor?] = []
        func workspace() -> DeviceCatalogWorkspace {
            DeviceCatalogWorkspace { query, after in
                requests.append(after)
                return try await catalog.search(query, after: after)
            }
        }
        let original = workspace()
        await original.reload(scope, debounce: false)
        let firstCursor = try #require(original.next)
        await original.loadMore()
        let secondCursor = try #require(original.next)
        let inspected = try #require(original.titles.last)
        let returned = workspace()
        #if VPSTUDIO_DEVICE_LIST_RETURN_BASELINE
        // The earlier sheet retained the query and inspected title only.
        original.invalidate()
        await returned.reload(scope, debounce: false)
        #else
        let list = try #require(original.bookmark(for: scope, visibleTitleID: "moon-044"))
        let playback = DeviceCatalogPlaybackBookmark(query: scope, title: inspected, list: list)
        original.invalidate()
        #expect(playback.title.id == "moon-059" && playback.list?.visibleTitleID == "moon-044")
        let restoredList = try #require(playback.list)
        #expect(returned.restore(restoredList, for: scope))
        #endif
        try #require(returned.titles.map(\.id) == items.prefix(60).map(\.id) && returned.next == secondCursor)
        #expect(requests == [nil, firstCursor])
        await returned.loadMore()
        #expect(requests == [nil, firstCursor, secondCursor])
        #expect(returned.titles.map(\.id) == items.prefix(90).map(\.id))
    }

    #if !VPSTUDIO_DEVICE_LIST_RETURN_BASELINE
    @Test @MainActor func aListBookmarkKeepsTheFailedCursorOnlyForItsExactFilters() async throws {
        struct ReadError: Error {}
        let scope = query("A title", .series)
        let firstCursor = cursor
        let original = DeviceCatalogWorkspace { _, after in
            if after != nil { throw ReadError() }
            return .init(titles: [.init(id: "one", type: .series, title: "The Series")], next: firstCursor,
                         originalTitleMatchIDs: ["one"])
        }
        await original.reload(scope, debounce: false)
        await original.loadMore()
        let bookmark = try #require(original.bookmark(for: scope, visibleTitleID: "not-in-list"))
        #expect(bookmark.visibleTitleID == nil)
        #expect(original.bookmark(for: query("another title", .series), visibleTitleID: "one") == nil)
        var requests: [DeviceCatalogCursor?] = []
        let copy = DeviceCatalogWorkspace { _, after in
            requests.append(after)
            return .init(titles: [.init(id: "two", type: .series, title: "Another Series")], next: nil)
        }
        #expect(!copy.restore(bookmark, for: query(scope.text, .movie)))
        #expect(copy.query == nil && copy.titles.isEmpty)
        #expect(copy.restore(bookmark, for: scope))
        #expect(copy.pageFailed && copy.originalTitleMatchIDs == ["one"])
        await copy.loadMore()
        #expect(!copy.pageFailed && copy.titles.map(\.id) == ["one", "two"])
        #expect(requests == [firstCursor])
    }

    #endif

    private func seed(_ items: [MediaItem]) async throws -> DatabaseManager {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        try await db.writeInTransaction { db in
            for item in items { try item.insert(db) }
        }
        return db
    }

    private func query(_ text: String, _ type: MediaType? = nil) -> DeviceCatalogQuery {
        .init(text: text, type: type)
    }

    private var cursor: DeviceCatalogCursor { .init(score: 1, title: "one", id: "one") }

    private func snapshot(_ ids: [String], next: DeviceCatalogCursor? = nil) -> DeviceCatalogPage {
        .init(titles: ids.map { MediaItem(id: $0, type: .movie, title: $0) }, next: next)
    }

    private actor Hold<Value: Sendable> {
        private var continuation: CheckedContinuation<Value, Never>?
        private var observers: [CheckedContinuation<Void, Never>] = []

        func wait() async -> Value {
            await withCheckedContinuation {
                continuation = $0
                observers.forEach { $0.resume() }
                observers.removeAll()
            }
        }

        func waitUntilHeld() async {
            if continuation == nil {
                await withCheckedContinuation { observers.append($0) }
            }
        }

        func release(_ value: Value) {
            continuation?.resume(returning: value)
            continuation = nil
        }
    }
}
