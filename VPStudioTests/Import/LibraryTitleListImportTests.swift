import Foundation
import GRDB
import Testing
@testable import VPStudio

@Suite("Matched Watchlist import")
@MainActor
struct LibraryTitleListImportTests {
    @Test func realLetterboxdFilePreservesQuotedNamesAndDoesNotUseItsURLs() throws {
        let file = try writeList(#"""
        \#u{FEFF}Name,Year,Letterboxd URI,List Name
        "Lost, Found ""Again""",2022,https://letterboxd.com/not-used,Cinema Week
        "Lost, Found ""Again""",2022,https://letterboxd.com/duplicate,Cinema Week
        Sunshine,2007,https://letterboxd.com/film/sunshine,Cinema Week
        Wrong year,0001,https://letterboxd.com/not-used,Cinema Week
        """#, name: "Letters.csv")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let before = try Data(contentsOf: file)
        let draft = try LibraryTitleListImport.parse(LibraryTitleListImport.loadFile(file), fileName: file.lastPathComponent)
        #expect(draft.entries.map(\.title) == ["Lost, Found \"Again\"", "Sunshine"])
        #expect(draft.entries.map(\.year) == [2022, 2007])
        #expect(draft.entries.allSatisfy { $0.type == nil })
        #expect(draft.skippedRows == 2 && draft.suggestedFolderName == "Cinema Week")
        #expect(try Data(contentsOf: file) == before)
    }

    @Test func plainTitlesKeepCommasAndDoNotMistakeANumberedTitleForAHeader() throws {
        let draft = try LibraryTitleListImport.parse("""
        Title, 2001
        Dune (2021)
        DUNE, 2021
        One, Two, Three
        Bleach: Thousand-Year Blood War [2022]
        1917
        """)
        #expect(draft.entries.map(\.title) == ["Title", "Dune", "One, Two, Three", "Bleach: Thousand-Year Blood War", "1917"])
        #expect(draft.entries.map(\.year) == [2001, 2021, nil, 2022, nil])
        #expect(draft.skippedRows == 1 && draft.suggestedFolderName == nil)
    }

    @Test func malformedAndOversizeInputsAreNotPartiallyImported() throws {
        #expect(throws: LibraryCSVImportError.malformedCSV) {
            try LibraryTitleListImport.parse("Name,Year,Letterboxd URI\nSunshine,2007,\n\"unfinished", fileName: "Movies.csv")
        }
        #expect(throws: LibraryTitleListImportError.self) {
            try LibraryTitleListImport.parse((1...501).map { "Distinct title \($0)" }.joined(separator: "\n"))
        }
        let file = try writeList(String(repeating: "a", count: LibraryTitleListImport.maxInputBytes + 1), name: "Oversize.csv")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        #expect(throws: LibraryCSVImportError.fileTooLarge) { try LibraryTitleListImport.loadFile(file) }
    }

    @Test func reviewNeverDefaultsToAPopularLookalikeOrAnAmbiguousRemake() throws {
        let candidates = [
            movie("movie-tmdb-339", "Dune: Part Two", year: 2024),
            movie("movie-tmdb-842", "Dune", year: 1984),
            movie("tmdb-438", "Dune", year: 2021),
            movie("movie-tmdb-438", "Dune", year: 2021),
            movie("csv-fake-dune", "Dune", year: 2021)
        ]
        let draft = try LibraryTitleListImport.parse("Dune (2021)\nDune\nDune (2025)\nUnknown title")
        let decisions = draft.entries.map { LibraryTitleListImport.review($0, candidates: candidates) }
        #expect(decisions.map { $0.selected?.id } == ["movie-tmdb-438", nil, nil, nil])
        #expect(decisions[1].options.map(\.id) == ["movie-tmdb-842", "movie-tmdb-438", "movie-tmdb-339"])
    }

    @Test func theSearchLimitIsBoundedAndCompletionOrderDoesNotChangeReviewOrder() async throws {
        let actor = TestCatalog()
        let draft = try LibraryTitleListImport.parse((1...17).map { "Film \($0)" }.joined(separator: "\n"))
        var progress: [Int] = []
        let result = try await LibraryTitleListImport.match(draft.entries,
            lookup: { try await actor.lookup($0) }, onProgress: { progress.append($0) })
        #expect(await actor.maximumActive == LibraryTitleListImport.maxConcurrentLookups)
        #expect(result.map(\.id) == draft.entries.map(\.id))
        #expect(result.allSatisfy { $0.selected?.title == $0.entry.title })
        #expect(progress == Array(1...17))
    }

    @Test func retryOnlyChecksFailuresAndKeepsReviewedSelectionsThenSavesExactChoice() async throws {
        let actor = TestCatalog(fails: ["Try again"])
        let model = LibraryTitleListImportModel()
        model.text = "Dune\nTry again\nAlready decided"
        await model.match(generation: 7) { { try await actor.lookup($0) } }
        #expect(model.phase == .review && model.failedCount == 1)
        let first = try #require(model.matches.first)
        model.select(nil, for: first.id)
        await actor.allowAll()
        await model.match(generation: 7) { { try await actor.lookup($0) } }
        #expect(model.failedCount == 0 && model.matches.first?.selected == nil)
        #expect(await actor.calls.filter { $0 == "Dune" }.count == 1)
        #expect(await actor.calls.filter { $0 == "Try again" }.count == 2)

        let db = try await makeDatabase()
        #expect(try await db.fetchLibraryEntries(listType: .watchlist).isEmpty)
        let service = LibraryCSVImportService(database: db, mutationGeneration: { 7 })
        model.folderName = "Weekend"
        await model.save { try await service.importMatchedTitles($0, folderName: $1, expectedGeneration: $2) }
        #expect(model.phase == .finished && model.summary == .init(added: 2, alreadySaved: 0, folderName: "Weekend"))
        #expect(Set(try await db.fetchLibraryEntries(listType: .watchlist).map(\.mediaId)) == ["movie-tmdb-2", "movie-tmdb-3"])
    }

    @Test func aLateLookupCannotReplaceAnEditedInput() async throws {
        let gate = LookupGate()
        let model = LibraryTitleListImportModel()
        model.text = "Old input"
        let first = Task { await model.match(generation: 7) { { try await gate.lookup($0) } } }
        await gate.waitForLookup()
        model.editInput()
        model.replaceInput("New input", fileName: nil)
        await gate.release()
        await first.value
        #expect(model.phase == .editing && model.text == "New input" && model.matches.isEmpty)
        #expect(!model.canSave)
    }

    @Test func aliasesStayInTheirFoldersAndMovieAndSeriesAreNotMergedByNumber() async throws {
        let db = try await makeDatabase()
        let root = LibraryFolder.systemFolderID(for: .watchlist)
        let parent = try await db.createLibraryFolder(name: "Existing", listType: .watchlist)
        let nested = try await db.createLibraryFolder(name: "Weekend", listType: .watchlist, parentId: parent.id)
        try await db.saveMediaItem(.init(id: "movie-omdb-tt1000001", type: .movie, title: "Already saved", tmdbId: 11))
        try await db.addToLibrary(.init(id: "original", mediaId: "movie-omdb-tt1000001", folderId: nested.id,
            listType: .watchlist, addedAt: Date()))
        try await db.saveMediaItem(.init(id: "tmdb-42", type: .series, title: "Series", tmdbId: 42))
        try await db.addToLibrary(.init(id: "series", mediaId: "tmdb-42", folderId: nested.id,
            listType: .watchlist, addedAt: Date()))

        let service = LibraryCSVImportService(database: db, mutationGeneration: { 7 })
        let resolved = [
            movie("movie-tmdb-11", "Already saved", year: nil),
            movie("movie-tmdb-42", "Movie", year: 2024)
        ]
        let summary = try await service.importMatchedTitles(resolved, folderName: "Weekend", expectedGeneration: 7)
        #expect(summary == .init(added: 1, alreadySaved: 1, folderName: "Weekend"))
        let folders = try await db.fetchAllLibraryFolders(listType: .watchlist)
        let importedFolder = try #require(folders.first { $0.name == "Weekend" && $0.parentId == root })
        #expect(importedFolder.id != nested.id)
        let rows = try await db.fetchLibraryEntries(listType: .watchlist)
        #expect(rows.first { $0.id == "original" }?.folderId == nested.id)
        #expect(rows.first { $0.id == "series" }?.folderId == nested.id)
        #expect(rows.first { $0.mediaId == "movie-tmdb-42" }?.folderId == importedFolder.id)
        #expect(rows.count == 3)

        let repeated = try await service.importMatchedTitles(resolved, folderName: "Should not appear", expectedGeneration: 7)
        #expect(repeated == .init(added: 0, alreadySaved: 2, folderName: nil))
        #expect(try await db.fetchAllLibraryFolders(listType: .watchlist) == folders)
    }

    @Test func rejectedWriteAndStaleReviewDoNotLeaveMediaOrFolderDebris() async throws {
        let db = try await makeDatabase()
        let service = LibraryCSVImportService(database: db, mutationGeneration: { 7 })
        let before = try await db.fetchAllLibraryFolders(listType: .watchlist)
        try await db.writeInTransaction { db in
            try db.execute(sql: """
                CREATE TRIGGER refuse_second_match BEFORE INSERT ON user_library WHEN NEW.mediaId = 'movie-tmdb-22'
                BEGIN SELECT RAISE(ABORT, 'fixture rejected'); END;
                """)
        }
        let selected = [movie("movie-tmdb-21", "First", year: 2003), movie("movie-tmdb-22", "Second", year: 2004)]
        await #expect(throws: DatabaseError.self) {
            try await service.importMatchedTitles(selected, folderName: "New", expectedGeneration: 7)
        }
        await #expect(throws: LibraryCSVImportError.staleImport) {
            try await service.importMatchedTitles(selected, folderName: "New", expectedGeneration: 6)
        }
        #expect(try await db.fetchLibraryEntries(listType: .watchlist).isEmpty)
        #expect(try await db.fetchMediaItem(id: "movie-tmdb-21") == nil)
        #expect(try await db.fetchAllLibraryFolders(listType: .watchlist) == before)
    }

    private func makeDatabase() async throws -> DatabaseManager {
        let db = try DatabaseManager(inMemoryNamed: "matched-import-\(UUID())")
        try await db.migrate()
        return db
    }

    private func writeList(_ text: String, name: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(name)
        try text.write(to: file, atomically: true, encoding: .utf8)
        return file
    }

    private func movie(_ id: String, _ title: String, year: Int?) -> MediaPreview {
        .init(id: id, type: .movie, title: title, year: year)
    }

    private actor TestCatalog {
        var calls: [String] = []
        var maximumActive = 0
        var active = 0
        var fails: Set<String>
        init(fails: Set<String> = []) { self.fails = fails }
        func allowAll() { fails = [] }
        func lookup(_ entry: LibraryTitleListEntry) async throws -> [MediaPreview] {
            calls.append(entry.title)
            active += 1
            maximumActive = max(maximumActive, active)
            defer { active -= 1 }
            try await Task.sleep(for: .milliseconds(entry.id.isMultiple(of: 2) ? 15 : 30))
            if fails.contains(entry.title) { throw URLError(.timedOut) }
            return [.init(id: "movie-tmdb-\(entry.id)", type: .movie, title: entry.title)]
        }
    }

    private actor LookupGate {
        var suspended: CheckedContinuation<Void, Never>?
        var entered: CheckedContinuation<Void, Never>?
        func lookup(_ entry: LibraryTitleListEntry) async throws -> [MediaPreview] {
            await withCheckedContinuation { suspended = $0; entered?.resume(); entered = nil }
            return [.init(id: "movie-tmdb-91", type: .movie, title: entry.title)]
        }
        func waitForLookup() async {
            if suspended == nil { await withCheckedContinuation { entered = $0 } }
        }
        func release() { suspended?.resume(); suspended = nil }
    }
}
