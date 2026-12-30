import Foundation
import Testing
#if os(visionOS)
import SwiftUI
import UIKit
#endif
@testable import VPStudio

@Suite("Filtered text search pagination")
@MainActor
struct SearchFilteredPaginationTests {
    @Test func wideningAnExhaustedSearchKeepsTheTitleAndOtherPreferences() async throws {
        let title = "night signal"
        let exact = MediaPreview(id: "night-signal-series", type: .series, title: "Night Signal", year: 2022)
        let other = MediaPreview(id: "night-signal-film", type: .movie, title: "Night Signal", year: 2000)
        let service = PageProvider(pages: [:], totalPages: 1, supportsLanguage: true) { _, type, page in
            let items = type == .movie ? [other] : [exact, other]
            return .init(items: items, page: page, totalPages: 1, totalResults: items.count)
        }
        let model = SearchViewModel(metadataService: service)
        model.selectedType = .movie
        model.yearRangePreset = .tens
        model.sortOption = .releaseDateDesc
        model.languageFilters = ["fr-FR"]
        model.minimumRating = 8
        model.search(queryText: title)
        try await waitUntil { !model.isSearching }
        let scope = try #require(model.emptyTitleScope)
        #expect(scope.type == .movie && scope.range == .tens && scope.query == title)
        let calls = await service.searchInputs().count

        model.widenEmptyTitleSearch(scope)
        try await waitUntil { !model.isSearching }
        let retried = Array(await service.searchInputs().dropFirst(calls))
        #expect(retried.count == 1)
        #expect(retried.first?.query == title && retried.first?.page == 1)
        #expect(retried.first?.type == nil && retried.first?.year == nil && retried.first?.language == "fr-FR")
        #expect(model.selectedType == nil && model.yearRangePreset == nil && model.yearFilter == nil)
        #expect(model.sortOption == .releaseDateDesc && model.languageFilters == ["fr-FR"] && model.minimumRating == 8)
        #expect(model.submittedQuery == title && model.queryDraft == title)
        #expect(model.results.map(\.id) == [exact.id, other.id])
        #expect(model.titleResultDestination(for: exact, committedQuery: title) == exact)
        #expect(model.emptyTitleScope == nil)
    }

    @Test func removingAYearDoesNotRemoveTheEpisodeTypeImpliedByTheQuery() async throws {
        let title = "night signal 2x04"
        let exact = MediaPreview(id: "night-signal-series", type: .series, title: "Night Signal", year: 2022)
        let service = PageProvider(pages: [:], totalPages: 1, enforcesTypedYear: true) { _, _, page in
            .init(items: [exact], page: page, totalPages: 1, totalResults: 1)
        }
        let model = SearchViewModel(metadataService: service)
        model.selectedType = .series
        model.yearFilter = 2017
        model.search(queryText: title)
        try await waitUntil { !model.isSearching }
        let scope = try #require(model.emptyTitleScope)
        #expect(scope.type == nil && scope.year == 2017)
        model.widenEmptyTitleSearch(scope)
        try await waitUntil { !model.isSearching }
        #expect(model.selectedType == .series && model.yearFilter == nil && model.submittedQuery == title)
        let result = try #require(model.results.first)
        let destination = try #require(model.titleResultDestination(for: result, committedQuery: title))
        #expect(destination.id == exact.id && destination.seasonNumber == 2 && destination.episodeNumber == 4)
        #expect(await service.searchInputs().allSatisfy { $0.type == .series })
    }

    @Test func staleRecoveryCannotResetANewDraftOrRefreshedSearch() async throws {
        let service = PageProvider(pages: [:], totalPages: 1)
        let model = SearchViewModel(metadataService: service)
        let title = "night signal"
        model.yearFilter = 2005
        model.search(queryText: title)
        try await waitUntil { !model.isSearching }
        let scope = try #require(model.emptyTitleScope)

        model.queryDraft = "another title"
        model.widenEmptyTitleSearch(scope)
        #expect(model.yearFilter == 2005 && model.queryDraft == "another title" && !model.isSearching)

        model.search(queryText: title)
        try await waitUntil { !model.isSearching }
        let newScope = try #require(model.emptyTitleScope)
        #expect(newScope != scope)
        let calls = await service.requests().count
        model.widenEmptyTitleSearch(scope)
        #expect(model.yearFilter == 2005 && model.emptyTitleScope == newScope && !model.isSearching)
        #expect(await service.requests().count == calls)
    }

    #if os(visionOS)
    /// On the real page, a filtered title search that found nothing offers to
    /// drop the filter, and taking it searches the same title again without it.
    @Test func theEmptyFilteredLaneOffersToRemoveTheFilterAndSearchesAgain() async throws {
        let service = PageProvider(pages: [:], totalPages: 1)
        let model = SearchViewModel(metadataService: service)
        model.yearFilter = 2005
        model.search(queryText: "night signal")
        try await waitUntil { !model.isSearching }
        try #require(model.emptyTitleScope != nil)
        let database = try DatabaseManager(inMemoryNamed: "search-widen-\(UUID().uuidString)")
        try await database.migrate()
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            SearchView(initialViewModel: model, initialSearchDraft: "night signal", disablesAutomaticTasks: true)
        }.environment(AppState(database: database, secretStore: TestSecretStore())), height: 1_200)
        defer { host.close() }
        try await Task.sleep(for: .milliseconds(600))
        let text = host.accessibleText()
        #expect(text.contains { $0.contains("No matches with these filters") }, "\(text)")
        let calls = await service.requests().count
        // The card's words are one VoiceOver element; its action is a button of its own, named as
        // it is drawn, so it can be found and pressed by that name.
        #expect(text.contains { $0.hasPrefix("No matches with these filters") }, "\(text)")
        #expect(text.contains("Remove Year Filter"), "\(text)")
        #expect(host.activate("Remove Year Filter"), "\(text)")
        try await waitUntil { await service.requests().count > calls && !model.isSearching }
        let year = model.yearFilter, submitted = model.submittedQuery
        #expect(year == nil)
        #expect(submitted == "night signal")
    }

    /// Page 1 of 16 had nothing: the page says only the pages checked had no
    /// match (not that nothing exists) and offers the next page, which it
    /// then requests without changing the search.
    @Test func anEmptyFirstPageWithMorePagesOffersTheNextPage() async throws {
        let service = PageProvider(pages: [:], totalPages: 16)
        let model = SearchViewModel(metadataService: service)
        model.search(queryText: "Night Signal")
        try await waitUntil { !model.isSearching }
        try #require(model.results.isEmpty && model.hasMore)
        let database = try DatabaseManager(inMemoryNamed: "search-next-page-\(UUID().uuidString)")
        try await database.migrate()
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            SearchView(initialViewModel: model, initialSearchDraft: "Night Signal", disablesAutomaticTasks: true)
        }.environment(AppState(database: database, secretStore: TestSecretStore())), height: 1_200)
        defer { host.close() }
        try await waitUntil { host.accessibleText().contains { $0.contains("No matches on the pages checked") } }
        let text = host.accessibleText()
        // The card's words are one VoiceOver element; its action is a button of its own.
        #expect(text.contains { $0.hasPrefix("No matches on the pages checked") }, "\(text)")
        #expect(text.contains("Check Next Page"), "\(text)")
        #expect(text.contains { $0.contains("\"Night Signal\"") }, "\(text)")
        #expect(!text.contains { $0.hasPrefix("Nothing matched") }, "\(text)")
        #expect(host.activate("Check Next Page"), "\(text)")
        try await waitUntil { await service.requests().contains { $0.page == 2 } }
        let submitted = model.submittedQuery
        #expect(submitted == "Night Signal")
    }

    /// A genre browse that found nothing names the genre, not an empty query.
    @Test func anEmptyGenreBrowseNamesTheGenre() async throws {
        let model = SearchViewModel(metadataService: GenreBrowseProvider())
        model.browseGenre(Genre(id: 9_648, name: "Film Noir"))
        try await waitUntil { !model.isSearching }
        try #require(model.isGenreBrowsing && model.results.isEmpty)
        let database = try DatabaseManager(inMemoryNamed: "search-genre-empty-\(UUID().uuidString)")
        try await database.migrate()
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            SearchView(initialViewModel: model, disablesAutomaticTasks: true)
        }.environment(AppState(database: database, secretStore: TestSecretStore())), height: 1_200)
        defer { host.close() }
        try await waitUntil { host.accessibleText().contains { $0.contains("Nothing matched") } }
        let text = host.accessibleText()
        #expect(text.contains { $0.contains("Nothing matched \"Film Noir\"") }, "\(text)")
        #expect(!text.contains { $0.contains("Nothing matched \"\"") }, "\(text)")
    }
    #endif

    @Test func userSuppliedYearAndTypeDoNotOfferAnIneffectiveRetry() async throws {
        let service = PageProvider(pages: [:], totalPages: 1)
        let model = SearchViewModel(metadataService: service)
        model.selectedType = .series
        model.yearRangePreset = .twenties
        model.search(queryText: "night signal (2022) S02E04")
        try await waitUntil { !model.isSearching }
        #expect(model.explorePhase == .empty && model.titleSearchFilterConflict == nil)
        #expect(model.emptyTitleScope == nil)
    }

    @Test func exhaustedTitleLaneOpensADeviceSheetWithTheOwnedQuery() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let url = root.appendingPathComponent("VPStudio/Views/Windows/Search/SearchView.swift")
        let source = try String(contentsOf: url, encoding: .utf8)
        let online = try #require(source.range(of: "private var onlineSearch:"))
        let error = try #require(source.range(of: "case .error:", range: online.upperBound..<source.endIndex))
        let empty = source[online.lowerBound..<error.lowerBound]
        #expect(empty.contains("let savedTitles = viewModel.emptySavedTitlesScope"))
        #expect(empty.contains("scrollableEmptyTitleStage(savedTitles)"))
        #expect(source.contains("scope.map { scope in { openDeviceCatalog(for: scope) } }"))
        let open = try #require(source.range(of: "private func openDeviceCatalog(for scope: SearchSavedTitlesScope)"))
        let guardQuery = try #require(source.range(of: "let query = viewModel.deviceCatalogQuery(for: scope)",
                                                   range: open.upperBound..<source.endIndex))
        let seed = try #require(source.range(of: "deviceCatalogSeed = query", range: guardQuery.upperBound..<source.endIndex))
        let present = try #require(source.range(of: "isShowingDeviceCatalog = true", range: seed.upperBound..<source.endIndex))
        #expect(seed.lowerBound < present.lowerBound)
        #expect(source.contains("restoredDeviceCatalog?.bookmark.query ?? deviceCatalogSeed ?? .init("))
    }

    #if !QA_BEFORE_SAVED_TITLE_SEARCH
    @Test func deviceRecoveryRequiresTheExhaustedSameSearchAndKeepsTheTypedEpisode() async throws {
        let service = PageProvider(pages: [:], totalPages: 1)
        let model = SearchViewModel(metadataService: service)
        let query = "Night Signal (2022) S02E04"
        model.search(queryText: query)
        try await waitUntil { !model.isSearching }
        let scope = try #require(model.emptySavedTitlesScope)
        let transferred = try #require(model.deviceCatalogQuery(for: scope))
        #expect(transferred.text == query && transferred.type == .series)
        #expect(transferred.titleIntent.year == 2022 && transferred.titleIntent.episode?.episode == 4)
        let requests = await service.requests()
        model.queryDraft = "another title"
        #expect(model.deviceCatalogQuery(for: scope) == nil && model.emptySavedTitlesScope == nil)
        #expect(await service.requests() == requests)
        model.search(queryText: query)
        try await waitUntil { !model.isSearching }
        #expect(model.deviceCatalogQuery(for: scope) == nil && model.emptySavedTitlesScope != nil)
        model.selectedType = .movie
        model.search(queryText: query)
        try await waitUntil { !model.isSearching }
        #expect(model.titleSearchFilterConflict != nil && model.emptySavedTitlesScope == nil)
    }

    @Test func moreOnlinePagesAndErrorsDoNotAdvertiseAnExhaustedSearch() async throws {
        let more = SearchViewModel(metadataService: PageProvider(pages: [:], totalPages: 16))
        more.search(queryText: "Night Signal")
        try await waitUntil { !more.isSearching }
        #expect(more.results.isEmpty && more.hasMore && more.emptySavedTitlesScope == nil)
        let failed = SearchViewModel(metadataService: PageProvider(pages: [:], totalPages: 1, failOncePage: 1))
        failed.search(queryText: "Night Signal")
        try await waitUntil { !failed.isSearching }
        #expect(failed.error != nil && failed.emptySavedTitlesScope == nil)
    }

    #if os(visionOS)
    @Test(arguments: [false, true], [false, true])
    func savedTitleActionFitsBelowThePrimaryRecovery(filtered: Bool, largest: Bool) throws {
        var actions = 0
        let width: CGFloat = largest ? 440 : 620
        let query = "Bleach Thousand-Year Blood Wars"
        let scope = SearchEmptyTitleScope(query: query, generation: 1, type: .series, year: 2022, range: nil)
        let recovery = SearchSavedTitlesRecovery(onSearchSavedTitles: { actions += 1 }) {
            if filtered {
                SearchEmptyFilteredTitleNotice(scope: scope, suggestion: nil,
                    onWiden: { actions += 1 }, onSearchSuggestion: { _ in actions += 1 })
            } else {
                ExploreEmptyView(query: query)
            }
        }
        let renderer = ImageRenderer(content: recovery.padding(.vertical, 24).padding(.horizontal, 20)
            .frame(width: width)
            .background(Color(red: 0.08, green: 0.12, blue: 0.19))
            .environment(\.colorScheme, .dark)
            .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large))
        renderer.scale = 2
        let bitmap = try #require(renderer.uiImage)
        #expect(bitmap.size.width == width && bitmap.size.height > 240 && actions == 0)
        if let folder = ProcessInfo.processInfo.environment["VPSTUDIO_SAVED_TITLE_SEARCH_RENDER"] {
            let name = [filtered ? "filtered" : "plain", largest ? "largest" : "standard"].joined(separator: "-")
            let file = URL(fileURLWithPath: folder).appendingPathComponent(name + ".png")
            try #require(bitmap.pngData()).write(to: file)
        }
        print("QA_SAVED_TITLE_SEARCH filtered=\(filtered) largest=\(largest) size=\(bitmap.size)")
    }
    #endif
    #endif

    #if os(visionOS)
    @Test func recoveryCardAndSeparateSpellingActionRenderAtLargestText() throws {
        let scope = SearchEmptyTitleScope(query: "Nght Signal", generation: 1, type: .movie, year: nil, range: .tens)
        var actions = 0
        for size: DynamicTypeSize in [.large, .accessibility5] {
            let view = SearchEmptyFilteredTitleNotice(scope: scope, suggestion: "Night Signal",
                onWiden: { actions += 1 }, onSearchSuggestion: { _ in actions += 1 })
                .padding(28)
                .frame(width: 580)
                .background(Color(red: 0.08, green: 0.12, blue: 0.19))
                .environment(\.dynamicTypeSize, size)
                .environment(\.colorScheme, .dark)
            let bitmap = try #require(ImageRenderer(content: view).uiImage)
            #expect(Int(bitmap.size.width.rounded()) == 580 && bitmap.size.height > 250)
            if let folder = ProcessInfo.processInfo.environment["VPSTUDIO_SEARCH_SCOPE_RENDER"] {
                let file = URL(fileURLWithPath: folder).appendingPathComponent(size.isAccessibilitySize ? "ax5.png" : "standard.png")
                try #require(bitmap.pngData()).write(to: file)
            }
        }
        #expect(actions == 0)
    }
    #endif

    @Test(arguments: [false, true])
    func initialSearchFindsLaterMatchingPage(useRangePreset: Bool) async throws {
        let service = PageProvider(pages: [1: [2004], 2: [2018], 3: [2024]], totalPages: 4)
        let model = SearchViewModel(metadataService: service)
        if useRangePreset {
            model.yearRangePreset = .twenties
            model.selectedType = .series
        } else {
            model.yearFilter = 2024
        }

        model.search(queryText: "Apollo")
        try await waitUntil { !model.isSearching }

        #expect(model.currentPage == 3)
        #expect(model.results.map(\.year) == [2024])
        #expect(model.explorePhase == .results)
        #expect(model.hasMore)
        #expect(await service.requests().map(\.page) == [1, 2, 3])
    }

    @Test func lookaheadStopsAtBudgetAndCanContinueWithoutResettingFilters() async throws {
        let service = PageProvider(pages: [1: [2004], 2: [2015], 3: [2018], 4: [2024]], totalPages: 4)
        let model = SearchViewModel(metadataService: service, paginationCooldown: .zero)
        model.yearFilter = 2026
        model.search(queryText: "Apollo")
        try await waitUntil { !model.isSearching }

        #expect(model.explorePhase == .empty)
        #expect(model.hasMore && model.currentPage == 3)
        #expect(model.emptyTitleScope == nil)
        #expect(await service.requests().map(\.page) == [1, 2, 3])
        let scrollResetCount = model.scrollToTopTrigger

        model.loadMore()
        try await waitUntil { !model.isLoadingMore }

        #expect(model.explorePhase == .empty)
        #expect(!model.hasMore && model.currentPage == 4)
        #expect(model.yearFilter == 2026 && model.queryDraft == "Apollo")
        #expect(model.emptyTitleScope?.year == 2026)
        #expect(model.scrollToTopTrigger == scrollResetCount)
        #expect(await service.requests().map(\.page) == [1, 2, 3, 4])
        model.currentPage = SearchViewModel.maxPageLimit
        model.totalPages = model.currentPage + 1
        #expect(!model.hasMore && model.titleCountIsPartial && model.emptyTitleScope == nil)
    }

    @Test func failedLookaheadRetriesTheFailedPageRatherThanPageOne() async throws {
        let service = PageProvider(pages: [1: [2004], 2: [2018], 3: [2024]], totalPages: 3, failOncePage: 3)
        let model = SearchViewModel(metadataService: service, paginationCooldown: .zero)
        model.yearFilter = 2024
        model.search(queryText: "Apollo")
        try await waitUntil { !model.isSearching }

        #expect(model.explorePhase == .error)
        #expect(model.currentPage == 2)
        #expect(model.emptyTitleScope == nil)
        let scrollResetCount = model.scrollToTopTrigger
        model.retry()
        try await waitUntil { !model.isLoadingMore && !model.isSearching }

        #expect(model.explorePhase == .results)
        #expect(model.currentPage == 3 && model.results.map(\.year) == [2024])
        #expect(model.scrollToTopTrigger == scrollResetCount)
        #expect(await service.requests().map(\.page) == [1, 2, 3, 3])
    }

    @Test func filteredLookaheadUsesTheSuccessfulAliasCursor() async throws {
        let service = PageProvider(pages: [1: [2004], 2: [2024]], totalPages: 2)
        let model = SearchViewModel(metadataService: service)
        model.yearFilter = 2024
        model.search(queryText: "Variant:Q")
        try await waitUntil { !model.isSearching }

        #expect(model.queryDraft == "Variant:Q")
        #expect(model.matchedTitleQuery == "variant q")
        #expect(model.results.map(\.year) == [2024])
        let issued = await service.requests()
        #expect(issued.map(\.query) == ["Variant:Q", "variant q", "variant q"])
        #expect(issued.map(\.page) == [1, 1, 2])
    }

    @Test func ratingSortDoesNotRequestDetailsForExcludedYears() async throws {
        let service = PageProvider(pages: [1: [2004], 2: [2024]], totalPages: 2, providesRatings: true)
        let model = SearchViewModel(metadataService: service)
        model.yearFilter = 2024
        model.sortOption = .ratingDesc
        model.search(queryText: "Apollo")
        try await waitUntil { !model.isSearching }

        #expect(model.explorePhase == .results)
        #expect(model.results.map(\.imdbRating) == [8.1])
        #expect(await service.detailRequests() == ["Apollo-2-2024"])
    }

    @Test(arguments: ["unfiltered", "range", "exact"])
    func releaseRangeDoesNotLetAnExcludedEditionWinTheSearch(filter: String) async throws {
        let literal = "Harbor: After Dark"
        let alternative = "harbor after dark"
        let service = PageProvider(pages: [:], totalPages: 1, scripted: { query, type, page in
            let year = query == literal ? 1988 : (filter == "exact" || page == 1 ? 2024 : 2026)
            let id = query == literal ? "older-edition" : page == 1 ? "new-edition" : "next-title"
            let title = page == 2 ? "Harbor After Dark: The Making Of" : literal
            let preview = MediaPreview(id: id, type: type ?? .movie, title: title, year: year)
            let count = query == literal ? 1 : 2
            return .init(items: [preview], page: page, totalPages: count, totalResults: count)
        })
        let model = SearchViewModel(metadataService: service, paginationCooldown: .zero)
        if filter == "range" {
            model.selectedType = .movie
            model.yearRangePreset = .twenties
        } else if filter == "exact" {
            model.yearFilter = 2024
        }
        model.search(queryText: literal)
        try await waitUntil { !model.isSearching }
        #expect(model.queryDraft == literal && model.submittedQuery == literal)
        #expect(model.error == nil && model.explorePhase == .results)
        if filter != "unfiltered" {
            #expect(model.results.map(\.id) == ["new-edition"])
            #expect(filter == "range" ? model.yearRangePreset == .twenties : model.yearFilter == 2024)
            #expect(model.matchedTitleQuery == alternative && model.hasMore && model.currentPage == 1)
            #expect(await service.requests() == [.init(query: literal, page: 1), .init(query: alternative, page: 1)])
            let scroll = model.scrollToTopTrigger
            model.loadMore()
            try await waitUntil { !model.isLoadingMore }
            #expect(model.results.map(\.id) == ["new-edition", "next-title"] && !model.hasMore)
            #expect(model.scrollToTopTrigger == scroll && model.queryDraft == literal)
            #expect(await service.requests().last == .init(query: alternative, page: 2))
        } else {
            #expect(model.results.map(\.id) == ["older-edition"] && !model.hasMore)
            #expect(await service.requests() == [.init(query: literal, page: 1)])
        }
    }

    @Test func newQueryCancelsOldLookaheadWithoutReplacingNewRows() async throws {
        let service = PageProvider(pages: [1: [2004], 2: [2024]], totalPages: 3, gatedPage: 2)
        let model = SearchViewModel(metadataService: service)
        model.yearFilter = 2024
        model.search(queryText: "Apollo")
        try await waitUntil { await service.requests().contains { $0.query == "Apollo" && $0.page == 2 } }
        model.search(queryText: "New title")
        do {
            try await waitUntil { !model.isSearching }
        } catch {
            await service.releaseGate()
            throw error
        }
        await service.releaseGate()
        try await waitUntil { await service.didReturnFromGate }

        #expect(model.queryDraft == "New title")
        #expect(model.results.map(\.title) == ["New title"])
        #expect(model.currentPage == 1)
        #expect(await service.requests().map(\.page) == [1, 2, 1])
    }

    @Test func sparseUnfilteredFirstPageCanStillReachLaterResults() async throws {
        let service = PageProvider(pages: [2: [2024]], totalPages: 2)
        let model = SearchViewModel(metadataService: service)
        model.search(queryText: "Apollo")
        try await waitUntil { !model.isSearching }

        #expect(model.explorePhase == .results && !model.hasMore)
        #expect(model.results.map(\.year) == [2024] && model.currentPage == 2)
        #expect(await service.requests().map(\.page) == [1, 2])
    }

    @Test func aNonemptyUnfilteredFirstPageDoesNotSpeculativelyLoadTheNextPage() async throws {
        let service = PageProvider(pages: [1: [2024], 2: [2018]], totalPages: 2)
        let model = SearchViewModel(metadataService: service)
        model.search(queryText: "Apollo")
        try await waitUntil { !model.isSearching }

        #expect(model.explorePhase == .results && model.hasMore)
        #expect(model.results.map(\.year) == [2024] && model.currentPage == 1)
        #expect(await service.requests().map(\.page) == [1])
    }

    @Test(arguments: ["default", "explicit-sort", "initial-lookahead"])
    func laterExactTitlesLeadTheirPageWithoutResettingVisibleSearch(_ scenario: String) async throws {
        let query = "Night Signal S02E04 [2022]"
        let first = MediaPreview(id: "first", type: .series, title: "Dark Roots", year: 2022)
        let anchored = MediaPreview(id: "anchor", type: .series, title: "Early Light", year: 2022)
        let unrelated = MediaPreview(id: "unrelated", type: .series, title: "Before Dawn", year: 2022)
        let secondOther = MediaPreview(id: "related", type: .series, title: "Night Signal: The Archive", year: 2022)
        let localized = MediaPreview(id: "localized", type: .series, title: "Le Signal de Nuit", year: 2022,
            tmdbId: 81, catalogOriginalTitle: "Night Signal")
        let literal = MediaPreview(id: "literal", type: .series, title: "Night Signal", year: 2022, tmdbId: 82)
        let excluded = MediaPreview(id: "older", type: .series, title: literal.title, year: 1982)
        let firstRows = scenario == "initial-lookahead" ? [excluded] : [first, anchored]
        let provider = PageProvider(pages: [:], totalPages: 2) { _, _, page in
            let items = page == 1 ? firstRows : [unrelated, localized, secondOther, excluded, literal]
            return .init(items: items, page: page, totalPages: 2, totalResults: 6)
        }
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        if scenario == "explicit-sort" { model.sortOption = .titleAsc }
        model.search(queryText: query)
        try await waitUntil { !model.isSearching }
        if scenario != "initial-lookahead" {
            try #require(model.results == [first, anchored] && model.currentPage == 1)
            let layout = SearchViewportLayout(width: 900, posterWidth: 170, spacing: 16,
                textSize: "large", spotlightID: nil, gridOrigin: 96)
            let owner = UUID()
            #expect(model.attachSearchViewport(owner: owner, layout: layout, allowsAutomaticPaging: false) == .start)
            model.rememberSearchViewport(offset: 260, layout: layout, owner: owner, visibleID: anchored.id)
            let reset = model.scrollToTopTrigger
            let bookmark = model.searchViewportBookmark
            model.loadMore()
            try await waitUntil { !model.isLoadingMore }
            #expect(model.scrollToTopTrigger == reset)
            if scenario == "explicit-sort" {
                #expect(model.results == [unrelated, first, anchored, localized, literal, secondOther])
                #expect(model.attachSearchViewport(owner: UUID(), layout: layout, allowsAutomaticPaging: false) == .result(anchored.id))
            } else {
                #expect(model.results == [first, anchored, literal, localized, unrelated, secondOther])
                #expect(model.searchViewportBookmark == bookmark)
                #expect(model.attachSearchViewport(owner: UUID(), layout: layout, allowsAutomaticPaging: false) == .point(260))
            }
        } else {
            #expect(model.results == [literal, localized, unrelated, secondOther])
        }
        #expect(model.exactTitleSpotlight == nil)
        #expect(model.currentPage == 2 && !model.hasMore && model.error == nil)
        #expect(model.submittedQuery == query && model.queryDraft == query)
        #expect(await provider.requests() == [.init(query: "Night Signal", page: 1), .init(query: "Night Signal", page: 2)])
        for match in [literal, localized] {
            let episode = try #require(model.titleResultDestination(for: match, committedQuery: query))
            #expect(episode.id == match.id && episode.seasonNumber == 2 && episode.episodeNumber == 4)
        }
        #expect(model.titleResultDestination(for: secondOther, committedQuery: query)?.episodeNumber == nil)
    }

    @Test(arguments: [DiscoverFilters.SortOption.popularityDesc, .titleAsc])
    func laterArtworkReachesTheExistingCardWhilePaginationContinues(sort: DiscoverFilters.SortOption) async throws {
        let original = MediaPreview(id: "apollo", type: .movie, title: "Apollo", year: 2024, tmdbId: 41)
        let neighbor = MediaPreview(id: "another", type: .movie, title: "Apollo: Legacy", year: 2020,
                                    posterPath: "/keep.jpg", tmdbId: 42)
        var completion = original
        completion.title = "Alternate title"
        completion.posterPath = "/correct.jpg"
        completion.backdropPath = "/correct-wide.jpg"
        let artwork = completion
        let mismatch = MediaPreview(id: neighbor.id, type: .movie, title: neighbor.title, year: 2015,
                                    posterPath: "/replace.jpg", backdropPath: "/wrong-year.jpg", tmdbId: 42)
        let next = MediaPreview(id: "next", type: .movie, title: "Apollo: The Archive", year: 2026)
        let provider = PageProvider(pages: [:], totalPages: 3, gatedPage: 3) { _, _, page in
            let items = page == 1 ? [original, neighbor] : page == 2 ? [artwork, mismatch] : [next]
            return .init(items: items, page: page, totalPages: 3, totalResults: 3)
        }
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        model.sortOption = sort
        model.search(queryText: "Apollo")
        try await waitUntil { !model.isSearching }
        try #require(model.results == [original, neighbor])
        let reset = model.scrollToTopTrigger
        let spotlight = model.exactTitleSpotlight?.id
        model.loadMore()
        do {
            try await waitUntil { await provider.requests().contains { $0.page == 3 } }
        } catch {
            await provider.releaseGate()
            throw error
        }
        var expected = original
        expected.posterPath = artwork.posterPath
        expected.backdropPath = artwork.backdropPath
        // A duplicate-only page improves the existing card but is not a new visible page.
        #expect(model.results == [expected, neighbor])
        #expect(model.exactTitleSpotlight == (spotlight == original.id ? expected : nil))
        #expect(model.titleResultDestination(for: original, committedQuery: "Apollo") == expected)
        #expect(model.currentPage == 2 && model.scrollToTopTrigger == reset)
        await provider.releaseGate()
        try await waitUntil { !model.isLoadingMore }
        #expect(model.results == [expected, neighbor, next])
        #expect(model.currentPage == 3 && !model.hasMore && model.error == nil)
        #expect(model.scrollToTopTrigger == reset && model.queryDraft == "Apollo")
        #expect(await provider.requests().map(\.page) == [1, 2, 3])
    }

    private func waitUntil(_ predicate: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !(await predicate()), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(4))
        }
        try #require(await predicate())
    }

    /// A catalog that supports genre browsing and has nothing in any genre.
    private actor GenreBrowseProvider: MetadataProvider {
        nonisolated let capabilities: MetadataProviderCapabilities = {
            var capabilities = MetadataProviderCapabilities.conservative
            capabilities.supportsGenreFiltering = true
            return capabilities
        }()
        func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult { empty(page) }
        func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult { empty(filters.page) }
        func getGenres(type: MediaType) async throws -> [Genre] { [Genre(id: 9_648, name: "Film Noir")] }
        func getDetail(id: String, type: MediaType) async throws -> MediaItem { throw URLError(.fileDoesNotExist) }
        func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult { empty(page) }
        func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult { empty(page) }
        func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds { .init(imdbId: nil, tvdbId: nil) }
        private func empty(_ page: Int) -> MetadataSearchResult { .init(items: [], page: page, totalPages: 1, totalResults: 0) }
    }

    private actor PageProvider: MetadataProvider {
        struct Request: Equatable {
            let query: String
            let page: Int
        }

        struct SearchInput {
            let query: String
            let type: MediaType?
            let page: Int
            let year: Int?
            let language: String?
        }

        private let pages: [Int: [Int]]
        private let totalPages: Int
        private let scripted: (@Sendable (String, MediaType?, Int) -> MetadataSearchResult)?
        private let enforcesTypedYear: Bool
        nonisolated let capabilities: MetadataProviderCapabilities
        private var failOncePage: Int?
        private let gatedPage: Int?
        private var gate: CheckedContinuation<Void, Never>?
        private var isGateReleased = false
        private(set) var didReturnFromGate = false
        private var issued: [Request] = []
        private var inputs: [SearchInput] = []
        private var detailIDs: [String] = []

        init(pages: [Int: [Int]], totalPages: Int, failOncePage: Int? = nil, gatedPage: Int? = nil,
             providesRatings: Bool = false, supportsLanguage: Bool = false, enforcesTypedYear: Bool = false,
             scripted: (@Sendable (String, MediaType?, Int) -> MetadataSearchResult)? = nil) {
            self.pages = pages
            self.totalPages = totalPages
            self.failOncePage = failOncePage
            self.gatedPage = gatedPage
            self.scripted = scripted
            self.enforcesTypedYear = enforcesTypedYear
            var capabilities = MetadataProviderCapabilities.conservative
            capabilities.suppliesIMDbRatings = providesRatings
            capabilities.supportsYearFiltering = providesRatings || enforcesTypedYear
            capabilities.supportsOriginalLanguageFiltering = supportsLanguage
            self.capabilities = capabilities
        }

        func requests() -> [Request] { issued }
        func searchInputs() -> [SearchInput] { inputs }
        func detailRequests() -> [String] { detailIDs }

        func releaseGate() {
            isGateReleased = true
            gate?.resume()
            gate = nil
        }

        func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
            issued.append(.init(query: query, page: page))
            if page == failOncePage {
                failOncePage = nil
                throw URLError(.notConnectedToInternet)
            }
            if page == gatedPage {
                if !isGateReleased { await withCheckedContinuation { gate = $0 } }
                // Emulate a provider that finishes an already-started request
                // despite the parent cancellation; the old page must not publish.
                didReturnFromGate = true
            }
            if let scripted { return scripted(query, type, page) }
            let years = query == "New title" ? [2024] : pages[page, default: []]
            let title = query == "Variant:Q" ? "Another title" : query
            let previews = years.map {
                MediaPreview(id: "\(query)-\(page)-\($0)", type: type ?? .movie, title: title, year: $0,
                             posterPath: nil, backdropPath: nil, imdbRating: nil, tmdbId: nil)
            }
            return MetadataSearchResult(items: previews, page: page, totalPages: query == "New title" ? 1 : totalPages,
                                        totalResults: 10)
        }

        func search(query: String, type: MediaType?, page: Int, year: Int?, language: String?) async throws -> MetadataSearchResult {
            inputs.append(.init(query: query, type: type, page: page, year: year, language: language))
            var result = try await search(query: query, type: type, page: page)
            if enforcesTypedYear, type != nil, let year {
                // Typed exact-year requests are enforced by the provider;
                // unlike a range, Search does not filter these again locally.
                result.items = result.items.filter { $0.year == year }
                result.totalResults = result.items.count
            }
            return result
        }

        func getDetail(id: String, type: MediaType) async throws -> MediaItem {
            detailIDs.append(id)
            guard id.hasSuffix("-2024") else { throw URLError(.notConnectedToInternet) }
            return MediaItem(id: id, type: type, title: "Apollo", year: 2024, imdbRating: 8.1)
        }
        func getGenres(type: MediaType) async throws -> [Genre] { [] }
        func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult { empty(page) }
        func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult { empty(page) }
        func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult { empty(filters.page) }
        func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds { .init(imdbId: nil, tvdbId: nil) }
        private func empty(_ page: Int) -> MetadataSearchResult { .init(items: [], page: page, totalPages: 1, totalResults: 0) }
    }
}
