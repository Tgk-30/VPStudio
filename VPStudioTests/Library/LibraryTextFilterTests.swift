import Foundation
import Testing
#if os(visionOS)
import SwiftUI
#endif
@testable import VPStudio

@Suite("Local Library search")
struct LibraryTextFilterTests {
    @Test func titleTokensFoldAccentsCasePunctuationWidthAndApostrophes() {
        let query = LibraryTextFilter.Query("Ｃafe OBrien 2024")
        #expect(query.matches(titles: ["O’Brien: Café at Midnight"], year: 2024))
        #expect(!query.matches(titles: ["O’Brien: Café at Midnight"], year: 2025))
        #expect(LibraryTextFilter.Query("1917").matches(titles: ["1917"], year: 2019))
        #expect(!LibraryTextFilter.Query("1917").matches(titles: ["119170"], year: 2019))
        #expect(LibraryTextFilter.Query("   … — ").isEmpty)
    }

    @Test func filteringOnlyUsesTheAlreadySelectedFolderAndKeepsItsSortOrder() {
        let now = Date()
        let rows = ["three", "one", "two"].map {
            UserLibraryEntry(id: $0, mediaId: $0, folderId: "folder", listType: .watchlist, addedAt: now)
        }
        let media: [String: MediaItem] = [
            "one": MediaItem(id: "canonical-title", type: .movie, title: "Dune: Part Two"),
            "two": MediaItem(id: "two", type: .movie, title: "The Moon"),
            "three": MediaItem(id: "three", type: .series, title: "Dune: Prophecy"),
            "outside": MediaItem(id: "outside", type: .movie, title: "Dune")
        ]
        let result = LibraryTextFilter.entries(rows, metadata: media, query: .init("dune"))
        #expect(result.map(\.id) == ["three", "one"])
        #expect(LibraryTextFilter.entries(rows, metadata: media, query: .init("nonmatch")).isEmpty)
        #expect(LibraryTextFilter.entries(rows, metadata: media, query: .init(" ")) == rows)
    }

    @Test func savedSequelUsesTheSameIdentityAsExploreWithoutMatchingAnImpostor() {
        let title = "Bleach: Thousand-Year Blood War"
        let media: [String: MediaItem] = [
            "saved": .init(id: "series-omdb-tt14986406", type: .series, title: "Localized title", year: 2022),
            "first": .init(id: "series-omdb-tt0434665", type: .series, title: "Bleach", year: 2004),
            "different": .init(id: "series-omdb-tt9998887", type: .series, title: title, year: 2022),
            "film": .init(id: "movie-tmdb-3", type: .movie, title: title, year: 2022),
            "earlier": .init(id: "series-tmdb-4", type: .series, title: title, year: 2004)
        ]
        for list in [UserLibraryEntry.ListType.watchlist, .favorites] {
            let entries = media.keys.map {
                UserLibraryEntry(id: "row-\($0)", mediaId: $0, folderId: "folder", listType: list, addedAt: .now)
            }
            func matches(_ text: String) -> [String] {
                LibraryTextFilter.entries(entries, metadata: media, query: .init(text)).map(\.id)
            }
            for query in [title, "bleach thousand year blood wars", "ＢＬＥＡＣＨ ＴＹＢＷ", "Bleach Sennen Kessen-hen",
                          "Bleach TYBW (2022)", "https://www.imdb.com/title/tt14986406/"] {
                #expect(matches(query) == ["row-saved"])
            }
            #expect(matches("Bleach TYBW (2004)").isEmpty)
            #expect(matches("Bleach TYBW S2E4").isEmpty)
            #expect(matches("tt0434665") == ["row-first"])
        }
    }

    @Test func savedOriginalNameCarriesItsExplanationOnlyWhenThatNameMatched() {
        var item = MediaItem(id: "series-tmdb-89", type: .series, title: "The Lighthouse", year: 2022, tmdbId: 89)
        item.catalogOriginalTitle = "白い灯台"
        let entry = UserLibraryEntry(id: "row", mediaId: "alias", folderId: "folder", listType: .watchlist, addedAt: .now)
        func results(_ text: String) -> LibraryTextFilter.SavedMatches {
            LibraryTextFilter.savedMatches([entry], metadata: ["alias": item], query: .init(text))
        }
        let original = results("白い灯台 2022")
        #expect(original.entries == [entry])
        #expect(original.originalTitles == ["row": "白い灯台"])
        #expect(results("Lighthouse").originalTitles.isEmpty)
        #expect(results("Lighthouse 白い灯台").entries.isEmpty)
        #expect(results("白い灯台 2023").entries.isEmpty)
        #expect(results("https://www.themoviedb.org/tv/89").entries == [entry])
        #expect(results("https://www.themoviedb.org/movie/89").entries.isEmpty)
        item.catalogOriginalTitle = "Bleach: Thousand-Year Blood War"
        #expect(results("Bleach TYBW").originalTitles["row"] == item.catalogOriginalTitle)
    }

    @Test func historySearchFindsTheOlderLocalizedEpisodeWithoutChangingItsPosition() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let id = "series-tmdb-99"
        var series = MediaItem(id: id, type: .series, title: "Localized", year: 2022, tmdbId: 99)
        series.catalogOriginalTitle = "Bleach: Thousand-Year Blood War"
        try await db.saveMediaItem(series)
        let now = Date()
        for n in 0...LibraryHistoryBatch.readSize {
            try await db.saveWatchHistory(.init(id: "r\(n)", mediaId: "movie-\(n)", title: "Other", progress: 55,
                duration: 1400, watchedAt: now, isCompleted: false))
        }
        let saved = Episode(id: "episode-omdb-tt22212345", mediaId: id, seasonNumber: 2, episodeNumber: 4, title: "Rain")
        try await db.saveEpisodes([saved])
        for episode in [saved.id, "s2e40", "s3e4"] {
            try await db.saveWatchHistory(.init(id: episode, mediaId: id, episodeId: episode, title: "Localized",
                progress: 317.25, duration: 1400, watchedAt: now.addingTimeInterval(-600), isCompleted: false))
        }
        let q = LibraryTextFilter.Query("bleach thousand year blood wars Season 2 Episode 4", acceptsEpisodeLabels: true)
        let page = try await LibraryHistoryPage().appending(matching: q) { try await db.fetchLibraryHistoryBatch(after: $0) }
        let row = try #require(page.rows.first)
        #expect(!page.hasMore && page.rows.count == 1)
        #expect(row.history.episodeId == saved.id && row.resume == 317.25)
        #expect(row.preview.catalogOriginalTitle == series.catalogOriginalTitle)
        var scope = LibraryBrowseScope(text: "Bleach TYBW S2E4", historyVisibleCount: 96, historyAnchor: row.id)
        scope.changeText(to: "Bleach Thousand Year Blood Wars 2x04", isHistory: true)
        #expect(scope.historyAnchor == row.id && scope.historyVisibleCount == 96)
        scope.changeText(to: "Bleach TYBW S02E40", isHistory: true)
        #expect(scope.historyAnchor == nil && scope.historyVisibleCount == 0)
    }

    @Test func downloadedSeriesAliasesRetainTheExactEpisodeWithinACombinedFile() throws {
        let id = "series-omdb-tt14986406"
        let tasks = [1, 40].map { (n: Int) in
            DownloadTask(id: "ep\(n)", mediaId: id, episodeId: "s2e\(n)",
                fileName: n == 1 ? "Show.2022.S02E01E04.mkv" : "Show.S02E40.mkv", status: .completed,
                bytesWritten: 8, destinationPath: "/local/\(n).mkv", mediaTitle: "Localized", mediaType: "series",
                seasonNumber: 2, episodeNumber: n, episodeTitle: "2004")
        }
        let group = DownloadMediaGroup(mediaId: id, mediaTitle: "Localized", mediaType: "series", posterPath: nil, tasks: tasks)
        func ids(_ text: String) -> [String] {
            DownloadWatchCatalog.readyGroups(in: [group], matching: .init(text, acceptsEpisodeLabels: true))
                .flatMap(\.tasks).map(\.id)
        }
        let query = LibraryTextFilter.Query("Bleach TYBW S2E4", acceptsEpisodeLabels: true)
        #expect(DownloadWatchCatalog.searchedCombinedEpisode(in: tasks[0], matching: query)?.episode == 4)
        #expect(ids("Bleach TYBW Season 2") == ["ep1", "ep40"])
        #expect(ids("Bleach TYBW 2x04") == ["ep1"])
        #expect(ids("bleach thousand year blood wars (2022) S02E04") == ["ep1"])
        #expect(ids("Bleach TYBW S2E3").isEmpty)
        #expect(ids("Bleach TYBW (2004) S02E04").isEmpty)
        #expect(ids("Bleach TYBW S3E04").isEmpty)
    }

    #if os(visionOS)
    @Test @MainActor func originalNameFitsThePosterAtStandardAndLargestText() throws {
        let preview = MediaPreview(id: "series-tmdb-89", type: .series, title: "The Lighthouse", year: 2022,
                                   tmdbId: 89, catalogOriginalTitle: "白い灯台")
        for (size, label, width) in [(DynamicTypeSize.large, "standard", 190.0), (.accessibility5, "largest", 300.0)] {
            var heights = [CGFloat]()
            var pictures = [Data]()
            for (name, text) in [("local", "lighthouse"), ("original", "白い灯台")] {
                let match = LibraryTextFilter.Query(text).match(preview)
                let original: String? = if case .original(let title) = match { title } else { nil }
                let card = MediaCardView(item: preview, posterWidth: width, matchedOriginalTitle: original)
                    .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
                    .padding(12).background(.black)
                let image = try #require(ImageRenderer(content: card).uiImage)
                heights.append(image.size.height)
                pictures.append(try #require(image.pngData()))
                #expect(image.size.width <= width + 32)
                if let output = ProcessInfo.processInfo.environment["VPSTUDIO_SAVED_TITLE_MATCH_RENDER"] {
                    try #require(image.pngData()).write(to: URL(fileURLWithPath: output)
                        .appendingPathComponent("\(name)-\(label).png"))
                }
            }
            // The original name is drawn, and the card never shrinks for it. At the standard
            // size a one-line title leaves the caption block's reserved second line free (the
            // block keeps a fixed height since journey J22, so rows stay level), and the name
            // takes that line: the same 381 pt, a different picture. At the largest size the
            // name adds a line under the three reserved for the title, so the card is taller.
            #expect(pictures[1] != pictures[0], "\(label): the original name isn't drawn")
            if size.isAccessibilitySize {
                #expect(heights[1] > heights[0], "\(label): \(heights)")
            } else {
                #expect(heights[1] >= heights[0], "\(label): \(heights)")
            }
        }
    }
    #endif

    @Test func historySearchUsesActualEpisodeDataAndExactCoordinates() throws {
        let media = MediaItem(id: "series", type: .series, title: "The Long Orbit", year: 2024)
        let data = (id: "four", episode: "opaque-id")
        let rows = LibraryHistoryPolicy.rows(from: [
            WatchHistory(id: data.id, mediaId: "series", episodeId: data.episode, title: "Old Title",
                progress: 120, duration: 600, watchedAt: Date(), isCompleted: false),
            WatchHistory(id: "forty", mediaId: "series", episodeId: "s2e40", title: "The Long Orbit",
                progress: 0, duration: 600, watchedAt: Date(), isCompleted: true)
        ], metadata: ["series": media],
           cachedEpisodes: [data.id: Episode(id: data.episode, mediaId: "series", seasonNumber: 2, episodeNumber: 4, title: "Éclipse")])
        for term in ["orbit s02:e04", "orbit s2e4", "2024 eclipse", "old title"] {
            #expect(LibraryTextFilter.history(rows, query: .init(term)).map(\.history.id) == ["four"])
        }
        let matched = try #require(LibraryTextFilter.history(rows, query: .init("eclipse")).first)
        #expect(matched.resume == 120 && matched.history.episodeId == "opaque-id")
        #expect(LibraryTextFilter.history(rows, query: .init("s3e4")).isEmpty)
    }

    @Test func largeLocalSearchFindsEveryMatchWithoutReordering() {
        let now = Date()
        let rows = (0..<5_000).map {
            UserLibraryEntry(id: "entry-\($0)", mediaId: "media-\($0)", folderId: "root", listType: .favorites, addedAt: now)
        }
        let metadata = Dictionary(uniqueKeysWithValues: rows.enumerated().map { index, entry in
            (entry.mediaId, MediaItem(id: entry.mediaId, type: .movie,
                title: index.isMultiple(of: 13) ? "Épisode \(index)" : "Title \(index)"))
        })
        let actual = LibraryTextFilter.entries(rows.reversed(), metadata: metadata, query: .init("episode"))
        #expect(actual.map(\.id) == rows.indices.reversed().filter { $0.isMultiple(of: 13) }.map { "entry-\($0)" })
    }
}
