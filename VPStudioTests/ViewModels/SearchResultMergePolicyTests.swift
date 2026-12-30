import Foundation
import Testing
@testable import VPStudio

@Suite("SearchResultMergePolicy")
struct SearchResultMergePolicyTests {
    @Test func fastTitleKeysAgreeWithTheOriginalFoundationRules() {
        let locale = Locale(identifier: "en_US_POSIX")
        let separators = CharacterSet.alphanumerics.inverted
        let everyASCIIByte = (0...127).map { "  A'\(UnicodeScalar(UInt8($0)))'z  42_\r\nNext  " }
        let mixed = [
            "", " ''-- ", "Anne's  Bush--Journal", "One' ' Two", "I İ ı i",
            "Le fabuleux destin d’Amélie Poulain", "Lumière 42", "Lumi\u{0065}\u{0300}re 42",
            "Bleach 千年血戦篇 · 訣別譚", "Tokyo 東京 (2022)", "María & Zoë", "Æon/冒険",
            "Straße Straße", "ＡＢＣ １２３", "The 2️⃣ Part", "🎞️",
        ]
        for title in everyASCIIByte + mixed {
            let folded = title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: locale)
            let compact = folded.components(separatedBy: separators).filter { !$0.isEmpty }.joined()
            let readable = folded.replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "’", with: "")
                .components(separatedBy: separators).filter { !$0.isEmpty }.joined(separator: " ")
            #expect(TitleSearchQueryPolicy.titleKey(title) == compact)
            #expect(TitleSearchQueryPolicy.presentationKey(title) == readable)
        }
    }

    @Test func foldedUnicodeKeysKeepTheExactFoundationBytes() throws {
        let locale = Locale(identifier: "en_US_POSIX")
        let separators = CharacterSet.alphanumerics.inverted
        let mixed = ["Dès l’aube — 東京", "  A ’B   İ ' e\u{0301}\u{1AB0}", "か\u{3099} [甲]",
                     "หนังไทย तस्वीर امتحان", "𐐀𐐨 𠮷 🧑🏽‍🚀 0️⃣ Ⅹ ²", "א\u{05B7} א\u{05C1}",
                     "\u{202F}A’\u{FF07}Ｂ\u{FE0F}\u{200D}C ", "É\0 ß / 🄰 ⓝ ㊿"]
        let sampledScalars = stride(from: 0, through: 0x10ffff, by: 251).compactMap(UnicodeScalar.init)
        for title in mixed + sampledScalars.map({ "Ô\($0)’ß" }) {
            let folded = title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: locale)
            let compact = folded.components(separatedBy: separators).filter { !$0.isEmpty }.joined()
            let readable = folded.replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "’", with: "")
                .components(separatedBy: separators).filter { !$0.isEmpty }.joined(separator: " ")
            try #require(TitleSearchQueryPolicy.titleKey(title).utf8.elementsEqual(compact.utf8), "Compact key for \(title.debugDescription)")
            try #require(TitleSearchQueryPolicy.presentationKey(title).utf8.elementsEqual(readable.utf8), "Word key for \(title.debugDescription)")
        }
    }

    @Test func sameNewPageArtworkCannotReplaceAnExistingCoverOrCrossReleaseIdentity() {
        let first = MediaPreview(id: "same-id", type: .movie, title: "Harbor", year: 2024, tmdbId: 42)
        var wrongYear = first
        wrongYear.year = 1980
        wrongYear.posterPath = "/wrong-release.jpg"
        var matched = first
        matched.posterPath = "/approved.jpg"
        matched.title = "Changed presentation text"
        var later = first
        later.posterPath = "/later.jpg"
        let page = SearchResultMergePolicy.gatherPageRows([first, wrongYear, matched, later], displayedIDs: [])
        #expect(page.newIDs == [first.id])
        #expect(page.additions.count == 1 && page.additions.first?.posterPath == "/approved.jpg")
        #expect(page.additions.first?.title == first.title && page.additions.first?.year == first.year)
        #expect(page.retainedArtwork.isEmpty)
    }

    @Test func catalogAliasCandidatesAreBoundedAndRequireTheSameKnownYear() {
        let primary = (1...4).map { (number: Int) in
            MediaPreview(id: "movie-tmdb-\(number)", type: .movie,
                         title: "Harbor \(number)", year: 2022, tmdbId: number)
        }
        let secondary = (1...4).map { number in
            MediaPreview(id: "movie-omdb-tt123456\(number)", type: .movie,
                         title: "Harbor \(number)", year: number == 1 ? 2021 : 2022)
        }
        let probes = SearchTitleAliasPolicy.probes(primary: primary, secondary: secondary)
        #expect(probes.map(\.tmdbID) == [2, 3])
        #expect(probes.map(\.imdbID) == ["tt1234562", "tt1234563"])
    }

    @Test(arguments: [false, true])
    func deepAliasPageKeepsPrimaryOrderAndRejectsAmbiguousReleases(largePrimary: Bool) {
        let tmdb = (1...6).map { (index: Int) in
            MediaPreview(id: "movie-tmdb-\(index)", type: .movie,
                title: "Lumière \(index)", year: 2024, tmdbId: index)
        }
        let imdb = (1...6).map { index in
            MediaPreview(id: "movie-omdb-tt123456\(index)", type: .movie,
                title: "Lumiere \(index)", year: 2024)
        }
        // Other IDs count as duplicate release claims too. A name match
        // must not pick one of two rows even if only one has a provider ID.
        let otherPrimary = MediaPreview(id: "local-title", type: .movie, title: tmdb[1].title, year: 2024)
        let otherSecondary = MediaPreview(id: "unknown-title", type: .movie, title: imdb[0].title, year: 2024)
        let offScope = (0..<480).map { index in
            MediaPreview(id: "series-tmdb-\(100 + index)", type: .series,
                title: "Harbor \(index)", year: 2024, tmdbId: 100 + index)
        }
        let primary = (largePrimary ? offScope : []) + tmdb + [otherPrimary]
        let secondary = [otherSecondary] + imdb.reversed() + (largePrimary ? [] : offScope)
        let probes = SearchTitleAliasPolicy.probes(primary: primary, secondary: secondary)
        #expect(probes.map(\.tmdbID) == [3, 4])
        #expect(probes.map(\.imdbID) == ["tt1234563", "tt1234564"])
        #expect(probes.map(\.primaryIndex) == (largePrimary ? [482, 483] : [2, 3]))
        #expect(probes.map(\.secondaryIndex) == [4, 3])
        let sameCatalog = SearchTitleAliasPolicy.probes(primary: primary, secondary: tmdb)
        #expect(sameCatalog.isEmpty)
    }

    @Test func explicitYearFindsOneAdaptationWithoutTreatingBareNumberAsAFilter() {
        #expect(TitleSearchQueryPolicy.intent(for: "Dune (2021)") == .init(title: "Dune", year: 2021))
        #expect(TitleSearchQueryPolicy.intent(for: "Dune [1984] ") == .init(title: "Dune", year: 1984))
        for title in ["1917", "Blade Runner 2049", "Wonder Woman 1984", "Dune (21)", "Dune [9999]", "(2021)"] {
            #expect(TitleSearchQueryPolicy.intent(for: title) == .init(title: title, year: nil))
        }
        let older = Fixtures.mediaPreview(id: "movie-1", title: "Dune", year: 1984)
        let current = Fixtures.mediaPreview(id: "movie-2", title: "Dune", year: 2021)
        #expect(TitleSearchQueryPolicy.exactSpotlight(in: [older, current], query: "Dune") == nil)
        #expect(TitleSearchQueryPolicy.exactSpotlight(in: [older, current], query: "Dune (2021)") == current)
    }

    @Test func apostrophesDoNotSplitWordsInTheLiteralMatch() {
        let title = Fixtures.mediaPreview(id: "movie-1", title: "Schindler’s List", year: 1993)
        let unrelated = Fixtures.mediaPreview(id: "movie-2", title: "Schindler List", year: 1993)
        for query in ["Schindlers List", "Schindler's List", "Schindlers List (1993)"] {
            #expect(TitleSearchQueryPolicy.exactSpotlight(in: [unrelated, title], query: query) == title)
        }
        #expect(TitleSearchQueryPolicy.candidates(for: "Schindler’s List") == ["Schindler’s List", "schindlers list"])
    }

    @Test func spotlightRequiresOneLiteralMatchRatherThanAFranchiseOrSingularGuess() {
        let literal = Fixtures.mediaPreview(id: "series-1", type: .series, title: "Les Misérables")
        let related = Fixtures.mediaPreview(id: "movie-2", title: "Les Misérables: The Musical")
        let laterAdaptation = Fixtures.mediaPreview(id: "movie-3", title: "Les Miserables", year: 2012)
        #expect(TitleSearchQueryPolicy.exactSpotlight(in: [related, literal], query: " les-MISERABLES ") == literal)
        #expect(TitleSearchQueryPolicy.exactSpotlight(in: [literal, related, laterAdaptation], query: "Les Miserables") == nil)
        #expect(TitleSearchQueryPolicy.exactSpotlight(in: [related], query: "Les Miserables") == nil)
        #expect(TitleSearchQueryPolicy.exactSpotlight(in: [Fixtures.mediaPreview(title: "Alien")], query: "Aliens") == nil)
        #expect(TitleSearchQueryPolicy.exactSpotlight(in: [Fixtures.mediaPreview(title: "Inside")], query: "In Side") == nil)
    }

    @Test func localizedCatalogRowMatchesItsOriginalTitleWithoutGoingToTheWrongEdition() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let payload = #"""
        [
          {"id":21,"media_type":"tv","name":"The Indigo Station","original_name":"群青の駅","first_air_date":"2022-10-03"},
          {"id":22,"media_type":"movie","title":"群青の駅","release_date":"2022-06-10"},
          {"id":23,"media_type":"tv","name":"The Indigo Station: 1982","original_name":"群青の駅","first_air_date":"1982-01-10"},
          {"id":24,"media_type":"tv","name":"群青の駅 Guide","first_air_date":"2022-10-03"}
        ]
        """#
        let rows = try decoder.decode([TMDBSearchResult].self, from: Data(payload.utf8)).compactMap { $0.toMediaPreview() }
        try #require(rows.count == 4)
        let localized = rows[0], displayed = rows[1], older = rows[2], related = rows[3]
        #expect(TitleSearchQueryPolicy.rankedItems([related, older, localized, displayed], query: "群青の駅")
                == [displayed, older, localized, related])
        #expect(TitleSearchQueryPolicy.exactSpotlight(in: rows, query: "群青の駅") == nil)

        let query = "群青の駅 (2022) S02E04"
        let page = MetadataSearchResult(items: rows, page: 1, totalPages: 3, totalResults: 17)
        #expect(!TitleSearchQueryPolicy.shouldSupplement(page, query: query))
        #expect(TitleSearchQueryPolicy.shouldSupplement(page, query: "群青の駅 (2014) S02E04"))
        let exact = try #require(TitleSearchQueryPolicy.exactSpotlight(in: rows, query: query))
        #expect(exact.id == "series-tmdb-21" && exact.title == "The Indigo Station")
        #expect(TitleSearchQueryPolicy.matchingOriginalTitle(for: exact, query: query) == "群青の駅")
        #expect(TitleSearchQueryPolicy.matchingOriginalTitle(for: exact, query: "The Indigo Station (2022) S02E04") == nil)
        #expect(TitleSearchQueryPolicy.matchingOriginalTitle(for: older, query: query) == nil)
        #expect(TitleSearchQueryPolicy.matchingOriginalTitle(for: displayed, query: query) == nil)
        let destination = try #require(TitleSearchQueryPolicy.episodeDestination(for: exact, query: query))
        #expect(destination.id == exact.id && destination.title == exact.title)
        #expect(destination.seasonNumber == 2 && destination.episodeNumber == 4)
        #expect(TitleSearchQueryPolicy.episodeDestination(for: older, query: query) == nil)
        #expect(TitleSearchQueryPolicy.episodeDestination(for: displayed, query: query) == nil)
    }

    @Test func originalTitleEvidenceUsesTheCorrectCatalogFieldAndAValidProviderID() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let payload = #"""
        [
          {"id":32,"media_type":"movie","title":"The Last Light","original_title":" La Dernière Lumière "},
          {"id":33,"media_type":"tv","name":"Out of Scope","original_title":"La Dernière Lumière"},
          {"id":0,"media_type":"movie","title":"Invalid ID","original_title":"La Dernière Lumière"},
          {"id":34,"media_type":"movie","title":"Invalid Name","original_title":"{La Dernière Lumière}"}
        ]
        """#
        let rows = try decoder.decode([TMDBSearchResult].self, from: Data(payload.utf8)).compactMap { $0.toMediaPreview() }
        let exact = try #require(TitleSearchQueryPolicy.exactSpotlight(in: rows, query: "la derniere lumiere"))
        #expect(exact.id == "movie-tmdb-32" && exact.title == "The Last Light")
        #expect(TitleSearchQueryPolicy.matchingOriginalTitle(for: exact, query: "la derniere lumiere") == "La Dernière Lumière")
        #expect(TitleSearchQueryPolicy.matchingOriginalTitle(for: exact, query: "Dernière Lumière") == nil)
        #expect(TitleSearchQueryPolicy.exactSpotlight(in: rows, query: "The Last Light") == exact)
        #expect(TitleSearchQueryPolicy.exactSpotlight(in: rows, query: "Dernière Lumière") == nil)
    }

    @Test func knownTitleSpotlightUsesCanonicalIdentityForExplicitAliases() {
        let exact = Fixtures.mediaPreview(id: "series-omdb-tt14986406", type: .series,
            title: "Bleach: Thousand-Year Blood War", year: 2022)
        let different = Fixtures.mediaPreview(id: "series-omdb-tt0434665", type: .series,
            title: "Bleach: Thousand-Year Blood War", year: 2004)
        #expect(TitleSearchQueryPolicy.exactSpotlight(in: [different, exact], query: "bleach thousand year blood wars") == exact)
        #expect(TitleSearchQueryPolicy.exactSpotlight(in: [different], query: "bleach tybw") == nil)
    }

    @Test func literalPluralRanksAheadOfSingularRecovery() {
        let singular = Fixtures.mediaPreview(id: "movie-1", title: "The Boy")
        let literal = Fixtures.mediaPreview(id: "series-2", type: .series, title: "The Boys")
        let result = MetadataSearchResult(items: [singular, literal], page: 1, totalPages: 2, totalResults: 12)
        let ranked = TitleSearchQueryPolicy.ranked(result, query: "The Boys")
        #expect(ranked.items == [literal, singular])
        #expect(ranked.totalPages == 2 && ranked.totalResults == 12)
    }

    @Test func compactedWordsCannotOutrankTheLiteralTitle() {
        let compact = Fixtures.mediaPreview(id: "movie-1", title: "Inside")
        let literal = Fixtures.mediaPreview(id: "movie-2", title: "In Side")
        let result = MetadataSearchResult(items: [compact, literal], page: 1, totalPages: 1, totalResults: 2)
        #expect(TitleSearchQueryPolicy.ranked(result, query: "In Side").items == [literal, compact])
    }

    @Test
    func mergeReturnsPrimaryWhenSecondaryHasNoItems() {
        let primary = MetadataSearchResult(
            items: [
                Fixtures.mediaPreview(id: "movie-1", title: "Primary"),
            ],
            page: 2,
            totalPages: 5,
            totalResults: 50
        )
        let secondary = MetadataSearchResult(
            items: [],
            page: 1,
            totalPages: 10,
            totalResults: 100
        )

        let merged = SearchResultMergePolicy.merge(primary: primary, secondary: secondary)

        #expect(merged.items.map(\.id) == ["movie-1"])
        #expect(merged.page == primary.page)
        #expect(merged.totalPages == primary.totalPages)
        #expect(merged.totalResults == primary.totalResults)
    }

    @Test
    func mergeAppendsPersonCreditResultsAfterPrimaryResults() {
        let primary = MetadataSearchResult(
            items: [
                Fixtures.mediaPreview(id: "movie-1", title: "Primary"),
            ],
            page: 1,
            totalPages: 3,
            totalResults: 20
        )
        let secondary = MetadataSearchResult(
            items: [
                Fixtures.mediaPreview(id: "movie-2", title: "Credit"),
            ],
            page: 1,
            totalPages: 1,
            totalResults: 1
        )

        let merged = SearchResultMergePolicy.merge(primary: primary, secondary: secondary)

        #expect(merged.items.map(\.id) == ["movie-1", "movie-2"])
        #expect(merged.page == 1)
        #expect(merged.totalPages == 3)
        #expect(merged.totalResults == 20)
    }

    @Test
    func mergeDeduplicatesByStableMediaID() {
        let primary = MetadataSearchResult(
            items: [Fixtures.mediaPreview(id: "movie-1", title: "Primary")],
            page: 1,
            totalPages: 1,
            totalResults: 1
        )
        let secondary = MetadataSearchResult(
            items: [
                Fixtures.mediaPreview(id: "movie-1", title: "Duplicate"),
                Fixtures.mediaPreview(id: "movie-2", title: "Credit"),
            ],
            page: 1,
            totalPages: 1,
            totalResults: 2
        )

        let merged = SearchResultMergePolicy.merge(primary: primary, secondary: secondary)

        #expect(merged.items.map(\.id) == ["movie-1", "movie-2"])
        #expect(merged.totalResults == 2)
    }

    @Test func artworkFillsOnlyMissingApprovedSlotsForAnExactIdentity() {
        let exact = MediaPreview(id: "movie-tmdb-101", type: .movie, title: "Arc Light", year: 2024,
                                 posterPath: "N/A", backdropPath: "/approved-wide.jpg", tmdbId: 101)
        var unsafe = exact
        unsafe.posterPath = "http://image.tmdb.org/t/p/w342/not-https.jpg"
        var conflicting = exact
        conflicting.tmdbId = 200
        conflicting.posterPath = "/wrong-release.jpg"
        var valid = exact
        valid.title = "Localized title"
        valid.posterPath = "/approved-portrait.jpg"
        valid.backdropPath = "/different-wide.jpg"
        let primary = MetadataSearchResult(items: [exact], page: 2, totalPages: 4, totalResults: 70)
        let secondary = MetadataSearchResult(items: [unsafe, conflicting, valid], page: 1, totalPages: 8, totalResults: 200)

        let merged = SearchResultMergePolicy.merge(primary: primary, secondary: secondary)
        var expected = exact
        expected.posterPath = valid.posterPath
        #expect(merged.items == [expected])
        #expect(merged.page == primary.page && merged.totalPages == primary.totalPages && merged.totalResults == primary.totalResults)
    }

    @Test
    func mergeUsesSecondaryPagingMetadataWhenPrimaryIsEmpty() {
        let primary = MetadataSearchResult(
            items: [],
            page: 1,
            totalPages: 1,
            totalResults: 0
        )
        let secondary = MetadataSearchResult(
            items: [
                Fixtures.mediaPreview(id: "movie-1", title: "Credit 1"),
                Fixtures.mediaPreview(id: "movie-2", title: "Credit 2"),
            ],
            page: 1,
            totalPages: 4,
            totalResults: 40
        )

        let merged = SearchResultMergePolicy.merge(primary: primary, secondary: secondary)

        #expect(merged.items.map(\.id) == ["movie-1", "movie-2"])
        #expect(merged.page == 1)
        #expect(merged.totalPages == 4)
        #expect(merged.totalResults == 40)
    }
}
