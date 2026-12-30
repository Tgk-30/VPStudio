import Foundation
import Testing
@testable import VPStudio

@Suite("Live Search draft supersession", .serialized)
@MainActor
struct SearchDraftSupersessionTests {
    @Test(arguments: [false, true])
    func differentTypingRejectsThePriorFirstPageBeforeTheDebounceFires(fails: Bool) async throws {
        let provider = DraftProvider(holdRequestNumber: 1, fails: fails)
        let clock = DraftGate()
        defer { Task { await provider.release(); await clock.release() } }
        let model = SearchViewModel(metadataService: provider, debounceSleeper: { _ in await clock.wait() })
        model.search(queryText: "Alien")
        try await waitUntil { await provider.hasHeldRequest }

        type(DraftProvider.bleachQuery, in: model)
        try await waitUntil { await clock.isWaiting }
        await provider.release()
        try await waitUntil { await provider.didReturnHeldRequest && !model.isSearching }
        #expect(model.queryDraft == DraftProvider.bleachQuery)
        #expect(model.results.isEmpty && model.totalResults == 0 && model.error == nil)
        #expect(await provider.requests == ["Alien:1"])

        await clock.release()
        try await waitUntil { model.submittedQuery == DraftProvider.bleachQuery && !model.isSearching }
        #expect(model.results.map(\.id) == ["tt14986406"])
        #expect(model.error == nil)
        #expect(await provider.requests == ["Alien:1", "\(DraftProvider.bleachQuery):1"])
    }

    @Test func supersededProvisionalRowsStopBeingActionTargetsImmediately() async throws {
        let provider = DraftProvider(holdRequestNumber: 1, stagesResults: true)
        let clock = DraftGate()
        defer { Task { await provider.release(); await clock.release() } }
        let model = SearchViewModel(metadataService: provider, debounceSleeper: { _ in await clock.wait() })
        model.search(queryText: "Alien")
        try await waitUntil { await provider.hasHeldRequest }
        #expect(model.hasProvisionalTitleResults && model.results.map(\.id) == ["alien-preview"])
        type(DraftProvider.bleachQuery, in: model)
        #expect(model.results.isEmpty && !model.hasProvisionalTitleResults && model.totalResults == 0)

        await provider.release()
        try await waitUntil { await provider.didReturnHeldRequest && !model.isSearching }
        #expect(model.results.isEmpty && model.error == nil)
        await clock.release()
        try await waitUntil { model.submittedQuery == DraftProvider.bleachQuery && !model.isSearching }
        #expect(model.results.map(\.id) == ["tt14986406"])
    }

    @Test func typingDuringARefreshKeepsDeliveredPagesAndReturningToTheTitleDoesNotReload() async throws {
        let provider = DraftProvider(holdRequestNumber: 3)
        let clock = DraftGate()
        defer { Task { await provider.release(); await clock.release() } }
        let model = SearchViewModel(metadataService: provider, debounceSleeper: { _ in await clock.wait() },
                                    paginationCooldown: .zero)
        model.search(queryText: "Alien")
        try await waitUntil { model.hasMore && !model.isSearching }
        model.loadMore()
        try await waitUntil { model.currentPage == 2 && !model.isLoadingMore }
        let ids = model.results.map(\.id)
        let owner = UUID()
        let layout = SearchViewportLayout(width: 760, posterWidth: 180, spacing: 12, textSize: "standard", spotlightID: nil)
        _ = model.attachSearchViewport(owner: owner, layout: layout)
        model.rememberSearchViewport(offset: 360, layout: layout, owner: owner, visibleID: "alien-2")
        let reset = model.scrollToTopTrigger

        model.search(queryText: "Alien")
        try await waitUntil { await provider.hasHeldRequest }
        type(DraftProvider.bleachQuery, in: model)
        try await waitUntil { await clock.isWaiting }
        await provider.release()
        try await waitUntil { await provider.didReturnHeldRequest && !model.isSearching }
        #expect(model.results.map(\.id) == ids && model.currentPage == 2)
        #expect(model.scrollToTopTrigger == reset)
        #expect(model.attachSearchViewport(owner: UUID(), layout: layout) == .point(360))

        type("Alien", in: model)
        await clock.release()
        await Task.yield()
        #expect(model.queryDraft == "Alien" && model.submittedQuery == "Alien")
        #expect(model.results.map(\.id) == ids && model.currentPage == 2)
        #expect(await provider.requests == ["Alien:1", "Alien:2", "Alien:1"])
    }

    @Test func spellingCheckDoesNotBlockOrReplaceTheOriginalSearch() async throws {
        let provider = DraftProvider(holdRequestNumber: 2)
        defer { Task { await provider.release() } }
        let model = SearchViewModel(metadataService: provider)
        model.search(queryText: "Oppenhemier (2023)")
        try await waitUntil { await provider.hasHeldRequest }
        #expect(!model.isSearching && model.results.isEmpty && model.spellingSuggestion == nil)
        #expect(await provider.requests == ["Oppenhemier:1", "oppenh:1"])

        await provider.release()
        try await waitUntil { model.spellingSuggestion == "Oppenheimer (2023)" }
        #expect(model.queryDraft == "Oppenhemier (2023)" && model.results.isEmpty && !model.hasMore)

        model.search(queryText: try #require(model.spellingSuggestion))
        try await waitUntil { !model.isSearching && model.results.count == 1 }
        #expect(model.spellingSuggestion == nil && model.results.first?.title == "Oppenheimer")
        #expect(await provider.requests == ["Oppenhemier:1", "oppenh:1", "Oppenheimer:1"])
    }

    @Test(arguments: [false, true])
    func aLateSpellingResponseCannotFollowAChangedDraft(fails: Bool) async throws {
        let provider = DraftProvider(holdRequestNumber: 2, fails: fails)
        defer { Task { await provider.release() } }
        let model = SearchViewModel(metadataService: provider)
        model.search(queryText: "Oppenhemier (2023)")
        try await waitUntil { await provider.hasHeldRequest }
        model.queryDraft = "Alien"
        await provider.release()
        try await waitUntil { await provider.didReturnHeldRequest }
        await Task.yield()
        #expect(model.spellingSuggestion == nil && model.error == nil && model.queryDraft == "Alien")
        #expect(await provider.requests == ["Oppenhemier:1", "oppenh:1"])
    }

    @Test func acceptingAnEpisodeTitleCorrectionKeepsTheRequestedYearAndEpisode() async throws {
        let provider = DraftProvider(holdRequestNumber: 2)
        defer { Task { await provider.release() } }
        let model = SearchViewModel(metadataService: provider)
        let original = "\(DraftProvider.bleachTypo) (2022) season 2 episode 4"
        let corrected = "\(DraftProvider.bleachTitle) (2022) S02E04"
        model.search(queryText: original)
        try await waitUntil { await provider.hasHeldRequest }
        #expect(!model.isSearching && model.results.isEmpty && model.spellingSuggestion == nil)
        #expect(await provider.requests == ["\(DraftProvider.bleachTypo):1", "thousa:1"])
        await provider.release()
        try await waitUntil { model.spellingSuggestion == corrected }
        #expect(model.queryDraft == original && model.submittedQuery == original && model.results.isEmpty)

        model.search(queryText: try #require(model.spellingSuggestion))
        try await waitUntil { !model.isSearching && model.results.count == 1 }
        let series = try #require(model.results.first)
        #expect(series.id == "series-omdb-tt14986406")
        #expect(model.spellingSuggestion == nil && model.submittedQuery == corrected)
        let target = try #require(model.titleResultDestination(for: series, committedQuery: corrected))
        #expect(target.seasonNumber == 2 && target.episodeNumber == 4 && target.episodeId == nil)
        #expect(await provider.requests == ["\(DraftProvider.bleachTypo):1", "thousa:1", "\(DraftProvider.bleachTitle):1"])
        let requestContext = await provider.requestContext
        #expect(requestContext == Array(repeating: "series:2022", count: 3))
    }

    @Test func aTypoInsideTheFirstStemCanRecoverFromAnIntactWord() async throws {
        let provider = DraftProvider(holdRequestNumber: 3)
        defer { Task { await provider.release() } }
        let model = SearchViewModel(metadataService: provider)
        let original = "\(DraftProvider.earlyBleachTypo) (2022) S02E04"
        let corrected = "\(DraftProvider.bleachTitle) (2022) S02E04"
        model.search(queryText: original)
        try await waitUntil { await provider.hasHeldRequest }
        #expect(await provider.requests == ["\(DraftProvider.earlyBleachTypo):1", "thuosa:1", "bleach:1"])
        #expect(!model.isSearching && model.submittedQuery == original && model.results.isEmpty)
        #expect(model.spellingSuggestion == nil)

        await provider.release()
        try await waitUntil { model.spellingSuggestion == corrected }
        #expect(model.queryDraft == original && model.submittedQuery == original && model.results.isEmpty)
        model.search(queryText: try #require(model.spellingSuggestion))
        try await waitUntil { !model.isSearching && model.results.count == 1 }
        let series = try #require(model.results.first)
        let target = try #require(model.titleResultDestination(for: series, committedQuery: corrected))
        #expect(series.id == "series-omdb-tt14986406")
        #expect(target.seasonNumber == 2 && target.episodeNumber == 4 && target.episodeId == nil)
        #expect(await provider.requestContext == Array(repeating: "series:2022", count: 4))
    }

    @Test func aReplacementDraftDisownsTheSecondSpellingProbe() async throws {
        let provider = DraftProvider(holdRequestNumber: 3)
        defer { Task { await provider.release() } }
        let model = SearchViewModel(metadataService: provider)
        model.search(queryText: "\(DraftProvider.earlyBleachTypo) (2022) S02E04")
        try await waitUntil { await provider.hasHeldRequest }
        model.queryDraft = "Alien"
        await provider.release()
        try await waitUntil { await provider.didReturnHeldRequest }
        await Task.yield()
        #expect(model.spellingSuggestion == nil && model.queryDraft == "Alien" && model.error == nil)
        #expect(await provider.requests == ["\(DraftProvider.earlyBleachTypo):1", "thuosa:1", "bleach:1"])
    }

    @Test(arguments: ["exact", "ambiguous", "unqualified"])
    func aSecondWordCannotBypassAnUnresolvedOrUnqualifiedProbe(lane: String) async throws {
        let provider = DraftProvider(holdRequestNumber: 2, damagedStemReply: lane)
        defer { Task { await provider.release() } }
        let model = SearchViewModel(metadataService: provider)
        let query = DraftProvider.earlyBleachTypo + (lane == "unqualified" ? "" : " (2022) S02E04")
        model.search(queryText: query)
        try await waitUntil { await provider.hasHeldRequest }
        await provider.release()
        try await waitUntil { await provider.didReturnHeldRequest && !model.isSearching }
        // Give the noncooperative provider's resumed task a chance to
        // publish either an answer or an erroneous third request.
        try await Task.sleep(for: .milliseconds(40))
        #expect(model.spellingSuggestion == nil && model.submittedQuery == query)
        #expect(await provider.requests == ["\(DraftProvider.earlyBleachTypo):1", "thuosa:1"])
    }

    @Test func relatedResultsDoNotHideACorrectionForTheRequestedEpisode() async throws {
        let provider = DraftProvider(holdRequestNumber: 2, hasRelatedResults: true)
        defer { Task { await provider.release() } }
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        let original = "\(DraftProvider.bleachTypo) (2022) S02E04"
        let corrected = "\(DraftProvider.bleachTitle) (2022) S02E04"
        model.search(queryText: original)
        try await waitUntil { !model.isSearching }
        #expect(model.results.map(\.id) == ["related-bleach"])
        #expect(model.hasMore && model.currentPage == 1 && model.totalResults == 2)
        let owner = UUID()
        let layout = SearchViewportLayout(width: 760, posterWidth: 180, spacing: 12, textSize: "standard", spotlightID: nil)
        _ = model.attachSearchViewport(owner: owner, layout: layout)
        model.rememberSearchViewport(offset: 260, layout: layout, owner: owner, visibleID: "related-bleach")
        let reset = model.scrollToTopTrigger
        let generation = model.searchGeneration

        await provider.release()
        try await waitUntil { model.spellingSuggestion == corrected }
        #expect(model.submittedQuery == original && model.queryDraft == original)
        #expect(model.results.map(\.id) == ["related-bleach"] && model.hasMore)
        #expect(model.totalResults == 2 && model.scrollToTopTrigger == reset)
        #expect(model.attachSearchViewport(owner: UUID(), layout: layout) == .point(260))
        #expect(model.canSubmitSpellingSuggestion(corrected, generation: generation))
        #expect(!model.canSubmitSpellingSuggestion(corrected, generation: generation - 1))
        model.search(queryText: try #require(model.spellingSuggestion))
        try await waitUntil { !model.isSearching && model.results.first?.id == "series-omdb-tt14986406" }
        let result = try #require(model.results.first)
        let destination = try #require(model.titleResultDestination(for: result, committedQuery: corrected))
        #expect(destination.seasonNumber == 2 && destination.episodeNumber == 4 && model.spellingSuggestion == nil)
        #expect(await provider.requests == ["\(DraftProvider.bleachTypo):1", "thousa:1", "\(DraftProvider.bleachTitle):1"])
    }

    @Test(arguments: [false, true])
    func anActualTitleOnTheNextPageRetiresACorrection(probeStillWaiting: Bool) async throws {
        let provider = DraftProvider(holdRequestNumber: 2, hasRelatedResults: true)
        defer { Task { await provider.release() } }
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        model.search(queryText: "\(DraftProvider.bleachTypo) (2022) S02E04")
        try await waitUntil { await provider.hasHeldRequest }
        if !probeStillWaiting {
            await provider.release()
            try await waitUntil { model.spellingSuggestion != nil }
        }
        model.loadMore()
        try await waitUntil { !model.isLoadingMore && model.currentPage == 2 }
        await provider.release()
        try await waitUntil { await provider.didReturnHeldRequest }
        await Task.yield()
        #expect(model.spellingSuggestion == nil)
        #expect(!model.canSubmitSpellingSuggestion("\(DraftProvider.bleachTitle) (2022) S02E04",
            generation: model.searchGeneration))
        #expect(model.results.map(\.id) == ["related-bleach", "literal-title"])
        #expect(await provider.requests == ["\(DraftProvider.bleachTypo):1", "thousa:1", "\(DraftProvider.bleachTypo):2"])
    }

    @Test(arguments: [false, true])
    func aPlainRelatedSearchOrQualifiedExactTitleNeedsNoExtraProbe(hasQualifier: Bool) async throws {
        let provider = DraftProvider(holdRequestNumber: 0, hasRelatedResults: true)
        let model = SearchViewModel(metadataService: provider)
        model.search(queryText: hasQualifier ? "Oppenheimer (2023)" : DraftProvider.bleachTypo)
        try await waitUntil { !model.isSearching && !model.results.isEmpty }
        #expect(model.spellingSuggestion == nil)
        #expect(await provider.requests == [hasQualifier ? "Oppenheimer:1" : "\(DraftProvider.bleachTypo):1"])
    }

    @Test(arguments: [true, false])
    func aWholeTitlePhraseDefersTheOptionalProbeUntilItsCatalogIsExhausted(wholePhrase: Bool) async throws {
        let relatedTitle = wholePhrase ? "Inside Oppenhemier: The Archives" : "Inside Oppenhemiers"
        let provider = DraftProvider(holdRequestNumber: 0, relatedOppenheimerTitle: relatedTitle)
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        let query = "Oppenhemier (2023)"
        model.search(queryText: query)
        try await waitUntil { !model.isSearching && model.results.count == 1 }
        #expect(model.hasMore && model.currentPage == 1)
        if wholePhrase {
            // The same instant-response fixture offers a correction before
            // pagination on the word-prefix-only control.
            try await Task.sleep(for: .milliseconds(80))
            #expect(model.spellingSuggestion == nil)
            #expect(await provider.requests == ["Oppenhemier:1"])
        } else {
            try await waitUntil { model.spellingSuggestion == "Oppenheimer (2023)" }
            #expect(await provider.requests == ["Oppenhemier:1", "oppenh:1"])
        }

        let reset = model.scrollToTopTrigger
        model.loadMore()
        try await waitUntil { !model.isLoadingMore && model.spellingSuggestion == "Oppenheimer (2023)" }
        #expect(model.currentPage == 2 && !model.hasMore && model.queryDraft == query)
        #expect(model.results.map(\.id) == ["archives-1", "archives-2"] && model.scrollToTopTrigger == reset)
        let expected = wholePhrase ? ["Oppenhemier:1", "Oppenhemier:2", "oppenh:1"]
                                    : ["Oppenhemier:1", "oppenh:1", "Oppenhemier:2"]
        #expect(await provider.requests == expected)
    }

    @Test func spellingRequiresOneUnambiguousCatalogTitleAndNeverGuessesAnEpisode() throws {
        let probe = try #require(TitleSearchQueryPolicy.spellingProbe(for: .init(title: "Oppenhemier", year: nil)))
        func row(_ title: String) -> MediaPreview { Fixtures.mediaPreview(id: title, title: title) }
        #expect(TitleSearchQueryPolicy.spellingSuggestion(in: [row("Oppenheimer")], for: probe) == "Oppenheimer")
        #expect(TitleSearchQueryPolicy.spellingSuggestion(in: [row("Oppenheimer"), row("Oppenhemies")], for: probe) == nil)
        #expect(TitleSearchQueryPolicy.spellingSuggestion(in: [row("Oppenheimer"), row("Oppenhemier")], for: probe) == nil)
        #expect(TitleSearchQueryPolicy.spellingSuggestion(in: [row("Oppenheim")], for: probe) == nil)
        for query in ["Dun", DraftProvider.bleachQuery, "tt15398776", "\(DraftProvider.bleachQuery) S02E04",
                      "tt14986406 S02E04", "https://example.com/Oppenhemier"] {
            #expect(TitleSearchQueryPolicy.spellingProbe(for: TitleSearchQueryPolicy.intent(for: query)) == nil)
        }
    }

    @Test func episodeSpellingDoesNotUseAMovieAWrongYearOrAmbiguousCandidates() throws {
        let intent = TitleSearchQueryPolicy.intent(for: "\(DraftProvider.bleachTypo) [2022] S02E04")
        let probe = try #require(TitleSearchQueryPolicy.spellingProbe(for: intent))
        let movie = Fixtures.mediaPreview(id: "movie", type: .movie, title: DraftProvider.bleachTitle, year: 2022)
        let wrongYear = Fixtures.mediaPreview(id: "series-2004", type: .series, title: DraftProvider.bleachTitle, year: 2004)
        #expect(TitleSearchQueryPolicy.spellingSuggestion(in: [movie, wrongYear], for: probe) == nil)
        let correct = Fixtures.mediaPreview(id: "series-omdb-tt14986406", type: .series,
            title: DraftProvider.bleachTitle, year: 2022)
        let competing = Fixtures.mediaPreview(id: "series-ambiguous", type: .series,
            title: "Bleach Thousand Year Blood Wro", year: 2022)
        #expect(TitleSearchQueryPolicy.spellingSuggestion(in: [correct, competing], for: probe) == nil)
        let text = try #require(TitleSearchQueryPolicy.spellingSuggestion(in: [movie, wrongYear, correct], for: probe))
        let corrected = TitleSearchQueryPolicy.intent(for: text)
        #expect(corrected.title == DraftProvider.bleachTitle && corrected.year == intent.year && corrected.episode == intent.episode)
    }

    private func type(_ text: String, in model: SearchViewModel) {
        model.queryDraft = text
        model.debouncedSearch(queryText: text)
    }

    private func waitUntil(_ condition: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !(await condition()), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try await #require(await condition())
    }
}

private actor DraftGate {
    private var open = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    var isWaiting: Bool { !waiters.isEmpty }
    func wait() async {
        guard !open else { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func release() {
        open = true
        for waiter in waiters { waiter.resume() }
        waiters.removeAll()
    }
}

private actor DraftProvider: MetadataProvider {
    static let bleachQuery = "bleach thousand year blood wars"
    static let bleachTypo = "Bleach Thousand Year Blood Wra"
    static let earlyBleachTypo = "Bleach Thuosand Year Blood War"
    static let bleachTitle = "Bleach: Thousand-Year Blood War"
    nonisolated let supportsEarlyTitleResults: Bool
    let holdRequestNumber: Int
    let fails: Bool
    let hasRelatedResults: Bool
    let damagedStemReply: String?
    let relatedOppenheimerTitle: String?
    private let gate = DraftGate()
    private(set) var requests: [String] = []
    private(set) var requestContext: [String] = []
    private(set) var didReturnHeldRequest = false
    var hasHeldRequest: Bool { get async { await gate.isWaiting } }

    init(holdRequestNumber: Int, fails: Bool = false, stagesResults: Bool = false, hasRelatedResults: Bool = false,
         damagedStemReply: String? = nil, relatedOppenheimerTitle: String? = nil) {
        self.holdRequestNumber = holdRequestNumber
        self.fails = fails
        self.hasRelatedResults = hasRelatedResults
        self.damagedStemReply = damagedStemReply
        self.relatedOppenheimerTitle = relatedOppenheimerTitle
        supportsEarlyTitleResults = stagesResults
    }

    func release() async { await gate.release() }

    func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
        try await search(query: query, type: type, page: page, year: nil, language: nil, onCatalogPreview: nil)
    }

    func search(query: String, type: MediaType?, page: Int, year: Int?, language: String?) async throws -> MetadataSearchResult {
        try await search(query: query, type: type, page: page, year: year, language: language, onCatalogPreview: nil)
    }

    func search(query: String, type: MediaType?, page: Int, year: Int?, language: String?,
                onCatalogPreview: MetadataTitlePreviewDelivery?) async throws -> MetadataSearchResult {
        requests.append("\(query):\(page)")
        requestContext.append("\(type?.rawValue ?? "any"):\(year.map(String.init) ?? "any")")
        if requests.count == holdRequestNumber {
            if let onCatalogPreview {
                await onCatalogPreview([Fixtures.mediaPreview(id: "alien-preview", title: "The Making of Alien")])
            }
            // Deliberately noncooperative: the view-model must reject a
            // response even if the provider delivers it after cancellation.
            await gate.wait()
            didReturnHeldRequest = true
            if fails { throw TMDBError.httpError(503, "Fixture first page failed.") }
        }
        if query == Self.bleachQuery {
            return .init(items: [Fixtures.mediaPreview(id: "tt14986406", type: .series,
                title: "Bleach: Thousand-Year Blood War", year: 2022)], page: page, totalPages: 1, totalResults: 1)
        }
        if query == Self.bleachTypo {
            guard hasRelatedResults else { return empty(page) }
            let row = page == 1
                ? Fixtures.mediaPreview(id: "related-bleach", type: .series, title: "Behind the Scenes of Bleach", year: 2022)
                : Fixtures.mediaPreview(id: "literal-title", type: .series, title: Self.bleachTypo, year: 2022)
            return .init(items: [row], page: page, totalPages: 2, totalResults: 2)
        }
        if query == Self.earlyBleachTypo { return empty(page) }
        if query == "thuosa" {
            let rows: [MediaPreview]
            switch damagedStemReply {
            case "exact":
                rows = [Fixtures.mediaPreview(id: "verbatim", type: .series, title: Self.earlyBleachTypo, year: 2022)]
            case "ambiguous":
                rows = [Fixtures.mediaPreview(id: "near", type: .series, title: "Bleach Thuosend Year Blood War", year: 2022),
                        Fixtures.mediaPreview(id: "series-omdb-tt14986406", type: .series, title: Self.bleachTitle, year: 2022)]
            default:
                return empty(page)
            }
            return .init(items: rows, page: page, totalPages: 1, totalResults: rows.count)
        }
        if query == "bleach" || query == "thousa" || query == Self.bleachTitle {
            let title = Fixtures.mediaPreview(id: "series-omdb-tt14986406", type: .series,
                title: Self.bleachTitle, year: 2022)
            let wrongYear = Fixtures.mediaPreview(id: "series-2004", type: .series,
                title: "Bleach Thousand Year Blood Wro", year: 2004)
            let movie = Fixtures.mediaPreview(id: "movie-2022", type: .movie,
                title: "Bleach Thousand Year Blood Wre", year: 2022)
            let rows = query == Self.bleachTitle ? [title] : [wrongYear, movie, title]
            return .init(items: rows, page: page, totalPages: 1, totalResults: rows.count)
        }
        if query == "Oppenhemier" {
            guard let relatedOppenheimerTitle else { return empty(page) }
            let row = Fixtures.mediaPreview(id: "archives-\(page)", title: "\(relatedOppenheimerTitle) \(page)", year: 2023)
            return .init(items: [row], page: page, totalPages: 2, totalResults: 2)
        }
        if query == "oppenh" || query == "Oppenheimer" {
            let title = Fixtures.mediaPreview(id: "tt15398776", title: "Oppenheimer", year: 2023)
            // A prefix request can ignore the requested year. The model
            // must exclude the competing spelling before suggesting one.
            let old = Fixtures.mediaPreview(id: "tt0000001", title: "Oppenhemies", year: 1900)
            let rows = query == "oppenh" ? [old, title] : [title]
            return .init(items: rows, page: page, totalPages: 1, totalResults: rows.count)
        }
        return .init(items: [Fixtures.mediaPreview(id: "alien-\(page)", title: page == 1 ? "Alien" : "Aliens")],
                     page: page, totalPages: 2, totalResults: 2)
    }

    func getDetail(id: String, type: MediaType) async throws -> MediaItem { throw TMDBError.notFound(id) }
    func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult { empty(page) }
    func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult { empty(page) }
    func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult { empty(filters.page) }
    func getGenres(type: MediaType) async throws -> [Genre] { [] }
    func getSeasons(tmdbId: Int) async throws -> [Season] { [] }
    func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] { [] }
    func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds { .init(imdbId: nil, tvdbId: nil) }
    private func empty(_ page: Int) -> MetadataSearchResult { .init(items: [], page: page, totalPages: 1, totalResults: 0) }
}
