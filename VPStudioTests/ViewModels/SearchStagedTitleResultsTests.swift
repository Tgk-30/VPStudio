import Foundation
import SwiftUI
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import VPStudio

@Suite("Early title results without early pagination")
@MainActor
struct SearchStagedTitleResultsTests {
    @Test func twoWorkspacesShareRequestsAndCanReadTheFirstCatalogBeforeTheSecondReturns() async throws {
        let related = Fixtures.mediaPreview(id: "related", title: "Severance: Behind the Scenes")
        let exact = Fixtures.mediaPreview(id: "exact", type: .series, title: "Severance")
        let next = Fixtures.mediaPreview(id: "page-two", title: "Related on page two")
        let primary = EarlyTitleProvider(items: ["severance": [related]], next: [next])
        let secondary = EarlyTitleProvider(items: ["severance": [exact, related]], hold: "severance")
        let service = cachedComposite(primary: primary, secondary: secondary)
        let first = SearchViewModel(metadataService: service, paginationCooldown: .zero)
        let second = SearchViewModel(metadataService: service, paginationCooldown: .zero)
        first.search(queryText: "severance")
        second.search(queryText: "severance")
        do {
            try await waitUntil { await secondary.isHeld }
            try await waitUntil { first.hasProvisionalTitleResults && second.hasProvisionalTitleResults }
            let scrollReset = first.scrollToTopTrigger
            for model in [first, second] {
                #expect(model.results.map(\.id) == [related.id])
                #expect(model.isSearching && model.titleCountIsPartial)
                #expect(model.currentPage == 1 && !model.hasMore && model.totalResults == 1)
                #expect(model.matchedTitleQuery == nil && model.exactTitleSpotlight == nil)
                #expect(model.displayedTitleSpotlight == nil)
                model.loadMore()
                #expect(!model.isLoadingMore)
            }
            #expect(await primary.calls == [1])
            #expect(await secondary.calls == [1])
            await secondary.release()
            try await waitUntil { !first.isSearching && !second.isSearching }
            #expect(first.scrollToTopTrigger == scrollReset)
            for model in [first, second] {
                #expect(!model.hasProvisionalTitleResults)
                #expect(model.results.map(\.id) == [exact.id, related.id])
                #expect(model.exactTitleSpotlight?.id == exact.id)
                #expect(model.displayedTitleSpotlight?.id == exact.id)
                #expect(model.hasMore && model.currentPage == 1)
            }
            first.loadMore()
            try await waitUntil { !first.isLoadingMore }
            #expect(first.currentPage == 2 && first.results.map(\.id) == [exact.id, related.id, next.id])
            #expect(await primary.calls == [1, 2])
            #expect(await secondary.calls == [1])
        } catch {
            await secondary.release()
            throw error
        }
    }

    @Test func aDifferentQueryRetiresTheHeldSpellingRecovery() async throws {
        let related = Fixtures.mediaPreview(id: "related", title: "Knives Out: The Making Of")
        let exact = Fixtures.mediaPreview(id: "old-exact", title: "Knives Out")
        let other = Fixtures.mediaPreview(id: "other", title: "Dune")
        let provider = EarlyTitleProvider(items: ["knives outs": [related], "knives out": [exact], "Dune": [other]],
                                          hold: "knives out")
        let model = SearchViewModel(metadataService: provider)
        model.search(queryText: "knives outs")
        do {
            try await waitUntil { await provider.isHeld }
            #expect(model.results.map(\.id) == [related.id] && model.hasProvisionalTitleResults)
            model.search(queryText: "Dune")
            try await waitUntil { !model.isSearching }
            #expect(model.results.map(\.id) == [other.id])
            await provider.release()
            try await waitUntil { await provider.finishedHeldRequest }
            #expect(model.results.map(\.id) == [other.id] && !model.hasProvisionalTitleResults)
        } catch {
            await provider.release()
            throw error
        }
    }

    @Test(arguments: [false, true])
    func explicitSortAndNonOptInCatalogWaitForAuthoritativeResults(isLocal: Bool) async throws {
        let related = Fixtures.mediaPreview(id: "related", title: "Severance: Behind the Scenes")
        let exact = Fixtures.mediaPreview(id: "exact", type: .series, title: "Severance")
        let primary = EarlyTitleProvider(items: ["severance": [related]], mayStage: isLocal)
        let secondary = EarlyTitleProvider(items: ["severance": [exact]], hold: "severance", mayStage: isLocal)
        let model = SearchViewModel(metadataService: cachedComposite(primary: primary, secondary: secondary))
        if isLocal { model.sortOption = .titleAsc }
        model.search(queryText: "severance")
        do {
            try await waitUntil { await secondary.isHeld }
            #expect(model.results.isEmpty && model.isSearching && !model.hasProvisionalTitleResults)
            await secondary.release()
            try await waitUntil { !model.isSearching }
            #expect(Set(model.results.map(\.id)) == [exact.id, related.id])
        } catch {
            await secondary.release()
            throw error
        }
    }

    @Test func interruptedPreviewRemainsHonestAndRetryCanFinishTheSameWorkspace() async throws {
        let related = Fixtures.mediaPreview(id: "related", title: "Severance: Behind the Scenes")
        let exact = Fixtures.mediaPreview(id: "exact", type: .series, title: "Severance")
        let primary = EarlyTitleProvider(items: ["severance": [related]])
        let secondary = EarlyTitleProvider(items: ["severance": [exact]], hold: "severance")
        let model = SearchViewModel(metadataService: cachedComposite(primary: primary, secondary: secondary))
        model.search(queryText: "severance")
        do {
            try await waitUntil { await secondary.isHeld }
            let ids = model.results.map(\.id)
            #expect(ids == [related.id])
            model.cancelInFlightWork()
            #expect(model.results.map(\.id) == ids)
            #expect(!model.isSearching && !model.hasProvisionalTitleResults && !model.hasMore)
            #expect(model.titleSearchCoverageIssue != nil && model.titleCountIsPartial)
            await secondary.release()
            model.retry()
            try await waitUntil { !model.isSearching }
            #expect(model.results.map(\.id) == [exact.id, related.id])
            #expect(model.titleSearchCoverageIssue == nil)
        } catch {
            await secondary.release()
            throw error
        }
    }

    @Test func aTimedOutFinalCatalogKeepsRealPreviewRowsUntilRetryFindsTheExactEpisode() async throws {
        let query = "bleach thousand year blood wars S02E04"
        let title = "bleach thousand year blood wars"
        let original = Fixtures.mediaPreview(id: "series-omdb-tt0434665", type: .series, title: "Bleach", year: 2004)
        let recap = Fixtures.mediaPreview(id: "series-tmdb-117721", type: .series, title: "Bleach: The Recap", year: 2022)
        let exact = Fixtures.mediaPreview(id: "series-omdb-tt14986406", type: .series,
                                         title: "Bleach: Thousand-Year Blood War", year: 2022)
        let primary = EarlyTitleProvider(items: [title: [original, recap]])
        let secondary = EarlyTitleProvider(items: [title: [exact]], hold: title)
        let model = SearchViewModel(metadataService: cachedComposite(primary: primary, secondary: secondary),
                                    paginationCooldown: .zero)
        model.search(queryText: query)
        do {
            // The alias carries an implied 2022 release. The held catalog
            // must leave behind a genuinely eligible related preview.
            try await waitUntil { model.hasProvisionalTitleResults && model.results == [recap] }
            let reset = model.scrollToTopTrigger
            try await waitUntil { !model.isSearching }
            let state = "results \(model.results.map(\.id)), error \(String(describing: model.error)), hasMore \(model.hasMore), page \(model.currentPage), coverage \(String(describing: model.titleSearchCoverageIssue)), held finished \(await secondary.finishedHeldRequest)"
            #expect(model.results == [recap], "Keep the eligible preview without admitting the 2004 series. \(state)")
            #expect(!model.hasProvisionalTitleResults && model.titleCountIsPartial, "\(state)")
            #expect(model.titleSearchCoverageIssue?.error == .network(.timeout), "\(state)")
            #expect(model.error == nil && !model.hasMore && model.currentPage == 1, "\(state)")
            #expect(model.matchedTitleQuery == nil && model.displayedTitleSpotlight == nil)
            #expect(TitleSearchQueryPolicy.episodeDestination(for: original, query: query) == nil)
            #expect(TitleSearchQueryPolicy.episodeDestination(for: recap, query: query) == nil)
            #expect(model.scrollToTopTrigger == reset)
            model.loadMore()
            #expect(!model.isLoadingMore)
            #expect(await primary.calls.allSatisfy { $0 == 1 })

            await secondary.release()
            model.retry()
            try await waitUntil { !model.isSearching }
            #expect(model.titleSearchCoverageIssue == nil && model.error == nil)
            #expect(model.queryDraft == query && model.submittedQuery == query)
            #expect(model.results.first == exact)
            let destination = try #require(model.displayedTitleSpotlight.flatMap {
                TitleSearchQueryPolicy.episodeDestination(for: $0, query: model.submittedQuery)
            })
            #expect(destination.seasonNumber == 2 && destination.episodeNumber == 4)
        } catch {
            await secondary.release()
            throw error
        }
    }

    @Test func credentialsRejectedOnRetryRetireTheUnconfirmedRows() async throws {
        let query = "Severance"
        let preview = Fixtures.mediaPreview(id: "related", title: "Severance: Behind the Scenes")
        let provider = EarlyTitleProvider(items: [query: [preview]], stagedFailures: [.timeout, .unauthorized])
        let model = SearchViewModel(metadataService: provider)
        model.search(queryText: query)
        try await waitUntil { !model.isSearching }
        #expect(model.results == [preview])
        #expect(model.titleSearchCoverageIssue?.error == .network(.timeout))
        #expect(!model.hasMore && model.matchedTitleQuery == nil)
        model.retry()
        try await waitUntil { !model.isSearching }
        #expect(model.results.isEmpty && model.totalResults == 0)
        #expect(model.error == .network(.unauthorized) && model.titleSearchCoverageIssue == nil)
        #expect(!model.hasMore && model.displayedTitleSpotlight == nil)
        #expect(await provider.queries == [query, query])
    }

    @Test func firstPageKeepsApprovedArtworkFromTheSameEditionInPreviewAndSpotlight() async throws {
        let query = "Night Flight"
        let first = MediaPreview(id: "movie-tmdb-101", type: .movie, title: query, year: 2024,
                                 posterPath: "N/A", tmdbId: 101)
        var wrong = first
        wrong.year = 2017
        wrong.posterPath = "/wrong-edition.jpg"
        wrong.backdropPath = "/wrong-wide.jpg"
        var unapproved = first
        unapproved.posterPath = "https://example.invalid/not-approved.jpg"
        var valid = first
        valid.posterPath = "/portrait.jpg"
        valid.backdropPath = "/banner.jpg"
        let neighbor = Fixtures.mediaPreview(id: "extra", title: "The Making of Night Flight")
        let next = Fixtures.mediaPreview(id: "later", title: "Life after Night Flight")
        let provider = EarlyTitleProvider(items: [query: [first, neighbor, wrong, unapproved, valid]],
                                          next: [first, next], stagedFailures: [.timeout])
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        model.search(queryText: query)
        try await waitUntil { !model.isSearching }
        #expect(model.titleCountIsPartial && model.displayedTitleSpotlight == nil && !model.hasMore)
        #expect(model.results == [valid, neighbor])
        let scrollReset = model.scrollToTopTrigger

        model.retry()
        try await waitUntil { !model.isSearching }
        #expect(model.results == [valid, neighbor])
        #expect(model.displayedTitleSpotlight == valid && model.titleSearchCoverageIssue == nil)
        #expect(model.currentPage == 1 && model.hasMore)

        model.loadMore()
        try await waitUntil { !model.isLoadingMore }
        #expect(model.results == [valid, neighbor, next] && model.displayedTitleSpotlight == valid)
        #expect(model.currentPage == 2 && !model.hasMore)
        #expect(model.scrollToTopTrigger == scrollReset + 1)
        #expect(await provider.queries == [query, query, query])
        #expect(await provider.calls == [1, 1, 2])
    }

    @Test func anOrderedTitlePrefixSurfacesBeforeFranchiseExtrasInThePreviewAndCompletedPage() async throws {
        // A partial title search should be useful before the last word is typed.
        let query = "Bleach Thousand Year Blood"
        let original = Fixtures.mediaPreview(id: "original", type: .series, title: "Bleach", year: 2004)
        let similar = Fixtures.mediaPreview(id: "different", type: .series, title: "Bleach Thousand Year Bloodline")
        let sequel = Fixtures.mediaPreview(id: "series-omdb-tt14986406", type: .series,
                                           title: "Bleach: Thousand-Year Blood War", year: 2022)
        let credits = Fixtures.mediaPreview(id: "credit", title: "Making of a Thousand Years")
        let nextExtra = Fixtures.mediaPreview(id: "next-extra", title: "Bleach Shorts")
        let nextMatch = Fixtures.mediaPreview(id: "next-match", type: .series, title: "Bleach: Thousand Year Blood War Recap")
        let primary = EarlyTitleProvider(items: [query: [original, similar, sequel]], next: [nextExtra, nextMatch])
        let secondary = EarlyTitleProvider(items: [query: [credits]], hold: query)
        let model = SearchViewModel(metadataService: cachedComposite(primary: primary, secondary: secondary),
                                    paginationCooldown: .zero)
        // SearchResultMergePolicy.wordMatchOrdered (2026-12-20): after exact and leading-phrase
        // titles, a title whose words start with every query word ("Bloodline" for the
        // still-being-typed "Blood") ranks above one that lacks some of them ("Bleach").
        let expected = [sequel.id, similar.id, original.id]
        model.search(queryText: query)
        do {
            try await waitUntil { await secondary.isHeld }
            try await waitUntil { model.hasProvisionalTitleResults }
            #expect(model.results.map(\.id) == expected)
            #expect(model.exactTitleSpotlight == nil && !model.hasMore)
            let reset = model.scrollToTopTrigger
            await secondary.release()
            try await waitUntil { !model.isSearching }
            let firstPage = expected + [credits.id]
            #expect(model.results.map(\.id) == firstPage)
            #expect(model.exactTitleSpotlight == nil)
            #expect(model.matchedTitleQuery == query && model.hasMore)
            model.loadMore()
            try await waitUntil { !model.isLoadingMore }
            #expect(model.results.map(\.id) == firstPage + [nextMatch.id, nextExtra.id])
            #expect(model.currentPage == 2 && model.scrollToTopTrigger == reset)
        } catch {
            await secondary.release()
            throw error
        }
    }

    @Test func aNormalizedTitlePrefixKeepsTheSearchRouteThatActuallyFoundIt() async throws {
        let query = "Bleach Thousand-Year Blood"
        let normalized = "bleach thousand year blood"
        let original = Fixtures.mediaPreview(id: "old-series", type: .series, title: "Bleach", year: 2004)
        let sequel = Fixtures.mediaPreview(id: "sequel", type: .series, title: "Bleach: Thousand-Year Blood War", year: 2022)
        let next = Fixtures.mediaPreview(id: "paged", title: "Another catalog result")
        let provider = EarlyTitleProvider(items: [query: [original], normalized: [original, sequel]], next: [next])
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        model.search(queryText: query)
        try await waitUntil { !model.isSearching }
        #expect(model.results.map(\.id) == [sequel.id, original.id])
        #expect(model.matchedTitleQuery == normalized)
        #expect(model.exactTitleSpotlight == nil && model.hasMore)
        model.loadMore()
        try await waitUntil { !model.isLoadingMore }
        #expect(await provider.queries == [query, normalized, normalized])
        #expect(model.results.map(\.id) == [sequel.id, original.id, next.id])
    }

    @Test func anExhaustedFranchiseDecoyDoesNotHideAnAliasPageWithTheRequestedEpisode() async throws {
        let literal = "bleach thousand year blood wars"
        let alias = "Bleach Thousand-Year Blood War"
        let alternate = "Bleach Sennen Kessen-hen"
        let query = "\(literal) S02E04"
        let original = Fixtures.mediaPreview(id: "series-omdb-tt0434665", type: .series, title: "Bleach", year: 2004)
        let recap = Fixtures.mediaPreview(id: "series-recap", type: .series, title: "Bleach: Recap", year: 2022)
        let sequel = Fixtures.mediaPreview(id: "series-omdb-tt14986406", type: .series,
            title: "Bleach: Thousand-Year Blood War", year: 2022)
        let provider = EarlyTitleProvider(items: [:], pagesByQuery: [
            literal: [[original]], alias: [[recap], [recap], [sequel]], alternate: [[]]
        ])
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        model.search(queryText: query)
        try await waitUntil { !model.isSearching }
        #expect(model.matchedTitleQuery == alias)
        #expect(model.queryDraft == query && model.currentPage == 1 && model.totalPages == 3)
        #expect(model.results == [recap] && model.hasMore)
        let firstReset = model.scrollToTopTrigger
        model.loadMore()
        try await waitUntil { !model.isLoadingMore }
        #expect(model.currentPage == 3 && !model.hasMore)
        #expect(model.results == [recap, sequel] && model.scrollToTopTrigger == firstReset)
        #expect(await provider.queries == [literal, alias, alternate, alias, alias])
        #expect(await provider.calls == [1, 1, 1, 2, 3])
        let destination = try #require(model.titleResultDestination(for: sequel, committedQuery: query))
        #expect(destination.id == sequel.id && destination.seasonNumber == 2 && destination.episodeNumber == 4)
    }

    @Test func editingTheRequestedEpisodeRetiresTheGuideBeforeDebounce() async throws {
        let title = "bleach thousand year blood wars"
        let query = "\(title) S02E04"
        let original = Fixtures.mediaPreview(id: "series-omdb-tt0434665", type: .series, title: "Bleach", year: 2004)
        let sequel = Fixtures.mediaPreview(id: "series-omdb-tt14986406", type: .series,
            title: "Bleach: Thousand-Year Blood War", year: 2022)
        let provider = EarlyTitleProvider(items: [title: [original, sequel]])
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        model.search(queryText: title)
        try await waitUntil { !model.isSearching }
        #expect(model.results == [sequel] && model.displayedTitleSpotlight == sequel)
        model.search(queryText: query)
        try await waitUntil { !model.isSearching }
        let item = try #require(model.displayedTitleSpotlight)
        let generation = model.searchGeneration
        model.queryDraft = "\(title) S02E05"
        model.debouncedSearch()
        #expect(model.episodeGuideDestination(for: item, committedQuery: query, generation: generation) == nil)
        model.queryDraft = " \(query) "
        model.debouncedSearch()
        #expect(model.episodeGuideDestination(for: item, committedQuery: query, generation: generation)?.episodeNumber == 4)
        #expect(await provider.calls == [1, 1])
    }

    @Test(arguments: [true, false])
    func aLateGuideMatchGetsAnExplicitActionWithoutMovingTheGrid(isEpisode: Bool) async throws {
        let title = "North Harbor"
        let query = isEpisode ? "North Harbor S02E04" : "North Harbor · Season 2"
        let related = Fixtures.mediaPreview(id: "series-archive", type: .series, title: "North Harbor Archive", year: 2024)
        let exact = Fixtures.mediaPreview(id: "series-exact", type: .series, title: title, year: 2024)
        let alternate = Fixtures.mediaPreview(id: "series-alt", type: .series, title: title, year: 2008)
        let provider = EarlyTitleProvider(items: [:], pagesByQuery: [title: [[related], [exact], [alternate]]])
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        model.search(queryText: query)
        try await waitUntil { !model.isSearching }
        try #require(model.results == [related] && model.currentPage == 1 && model.hasMore)
        #if !VPSTUDIO_LATE_GUIDE_BASELINE
        #expect(model.lateGuideShortcut == nil)
        #endif
        let scrollRequest = model.scrollToTopTrigger
        model.loadMore()
        try await waitUntil { !model.isLoadingMore }
        try #require(model.results == [related, exact] && model.currentPage == 2)
        #expect(model.scrollToTopTrigger == scrollRequest && model.displayedTitleSpotlight == nil)
        #if !VPSTUDIO_LATE_GUIDE_BASELINE
        let shortcut = try #require(model.lateGuideShortcut)
        let destination = try #require(model.lateGuideDestination(for: shortcut))
        #expect(destination.id == exact.id && destination.seasonNumber == 2)
        #expect(destination.episodeNumber == (isEpisode ? 4 : nil))
        model.queryDraft = "North Harbor S03E01"
        model.debouncedSearch()
        #expect(model.lateGuideShortcut == nil && model.lateGuideDestination(for: shortcut) == nil)
        model.queryDraft = query
        model.debouncedSearch()
        #expect(model.lateGuideDestination(for: shortcut) == destination && model.currentPage == 2)
        #endif
        model.loadMore()
        try await waitUntil { !model.isLoadingMore }
        #expect(model.results == [related, exact, alternate] && model.scrollToTopTrigger == scrollRequest)
        #if !VPSTUDIO_LATE_GUIDE_BASELINE
        #expect(model.lateGuideShortcut == nil && model.lateGuideDestination(for: shortcut) == nil)
        #expect(model.comparableExactTitles.map(\.id) == [exact.id, alternate.id])
        #endif
    }

    #if os(visionOS) && !VPSTUDIO_LATE_GUIDE_BASELINE
    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func theGuideActionUsesTheReservedHeaderRowAtBothTextSizes(size: DynamicTypeSize) throws {
        let width: CGFloat = size.isAccessibilitySize ? 400 : 720
        let shortcut = SearchViewModel.LateGuideShortcut(itemID: "series-exact", query: "North Harbor S02E04",
            generation: 1, label: "Open S02E04", title: "North Harbor")
        func capture(_ guide: SearchViewModel.LateGuideShortcut?, name: String) throws -> CGImage {
            let content = SearchRetainedResultsHeader(title: "2 results", subtitle: "Requested episode: S02E04",
                isRefreshing: false, reservesGuideAction: true, guideShortcut: guide) {
                Issue.record("Rendering opened the guide.")
            }
            .frame(width: width)
            .environment(\.dynamicTypeSize, size)
            .environment(\.colorScheme, .dark)
            .background(VPColor.abyss)
            let renderer = ImageRenderer(content: content)
            renderer.scale = 2
            let image = try #require(renderer.uiImage)
            if let dir = ProcessInfo.processInfo.environment["VPSTUDIO_LATE_GUIDE_RENDER"] {
                let file = URL(fileURLWithPath: dir).appendingPathComponent("\(name)-\(size.isAccessibilitySize ? "largest" : "standard").png")
                try #require(image.pngData()).write(to: file)
            }
            return try #require(image.cgImage)
        }
        let pending = try capture(nil, name: "requested")
        let ready = try capture(shortcut, name: "guide-action")
        #expect(pending.width == Int(width * 2) && ready.width == pending.width)
        #expect(ready.height == pending.height)
    }
    #endif

    @Test func anEmptyButContinuingLiteralPageIsNotReplacedByAnExhaustedNormalizedDecoy() async throws {
        let query = "Morrow’s Lanterns"
        let normalized = "morrows lanterns"
        let singular = "morrows lantern"
        let exact = Fixtures.mediaPreview(id: "movie-lanterns", title: query, year: 2024)
        let decoy = Fixtures.mediaPreview(id: "movie-lantern", title: "When the Lantern Goes Out", year: 2010)
        #expect(TitleSearchQueryPolicy.candidates(for: query) == [query, normalized, singular])
        let provider = EarlyTitleProvider(items: [:], pagesByQuery: [
            query: [[], [exact]], normalized: [[decoy]], singular: [[]]
        ])
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        model.search(queryText: query)
        try await waitUntil { !model.isSearching }
        #expect(model.results == [exact] && model.error == nil)
        #expect(model.matchedTitleQuery == query && model.currentPage == 2 && !model.hasMore)
        #expect(await provider.queries == [query, normalized, singular, query])
        #expect(await provider.calls == [1, 1, 1, 2])
    }

    @Test(arguments: ["open-alternate", "both-open", "unrelated-alternate"])
    func equallyStrongTitlePhrasesKeepTheCursorThatCanStillFindTheExactTitle(_ scenario: String) async throws {
        let query = "Morrow’s Lanterns"
        let normalized = "morrows lanterns"
        let singular = "morrows lantern"
        let bonus = Fixtures.mediaPreview(id: "bonus", title: "Morrow’s Lanterns: Behind the Scenes")
        let alternate = Fixtures.mediaPreview(id: "alt", title: scenario == "unrelated-alternate"
            ? "A History of Lanterns" : "Morrow's Lanterns: A Look Inside")
        let exact = Fixtures.mediaPreview(id: "exact", title: query)
        let related = Fixtures.mediaPreview(id: "later-related", title: "Summer Lanterns")
        let useAlternate = scenario == "open-alternate"
        let mayContinue = scenario != "unrelated-alternate"
        let winningTerm = useAlternate ? normalized : query
        let first = useAlternate ? alternate : bonus
        let provider = EarlyTitleProvider(items: [:], pagesByQuery: [
            query: scenario == "both-open" ? [[bonus], [bonus], [related, exact]] : [[bonus]],
            normalized: [[alternate], [alternate], [related, exact]],
            singular: [[]],
        ])
        let model = SearchViewModel(metadataService: provider, paginationCooldown: .zero)
        model.search(queryText: query)
        try await waitUntil { !model.isSearching }
        #expect(model.queryDraft == query && model.submittedQuery == query)
        #expect(model.matchedTitleQuery == winningTerm && model.hasMore == mayContinue)
        #expect(model.currentPage == 1 && model.results == [first])
        #expect(model.exactTitleSpotlight == nil)
        #expect(model.displayedTitleSpotlight == (mayContinue ? nil : first))
        #expect(await provider.queries == [query, normalized, singular])
        guard mayContinue else { return }

        let reset = model.scrollToTopTrigger
        model.loadMore()
        try await waitUntil { !model.isLoadingMore }
        #expect(model.currentPage == 3 && !model.hasMore)
        #expect(model.results == [first, exact, related])
        #expect(model.scrollToTopTrigger == reset && model.displayedTitleSpotlight == nil)
        #expect(model.titleResultDestination(for: exact, committedQuery: query) == exact)
        #expect(await provider.queries == [query, normalized, singular, winningTerm, winningTerm])
        #expect(await provider.calls == [1, 1, 1, 2, 3])
    }

    private func cachedComposite(primary: EarlyTitleProvider, secondary: EarlyTitleProvider) -> CachingMetadataProvider {
        let cache = MetadataResponseCache()
        let configuration = MetadataProviderConfiguration(omdbApiKey: "fixture-omdb", tmdbApiKey: "fixture-tmdb")
        let base = CompositeMetadataProvider(
            omdbProvider: CachingMetadataProvider(wrapping: secondary, configuration: configuration,
                                                 namespace: .authoritativeOMDb, cache: cache),
            tmdbProvider: CachingMetadataProvider(wrapping: primary, configuration: configuration,
                                                 namespace: .legacyTMDb, cache: cache))
        return CachingMetadataProvider(wrapping: base, configuration: configuration, cache: cache)
    }

    private func waitUntil(_ condition: () async -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(3)
        while !(await condition()), clock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try await #require(await condition())
    }
}

private actor EarlyTitleProvider: MetadataProvider {
    enum StagedFailure { case timeout, unauthorized }

    nonisolated let supportsEarlyTitleResults: Bool
    let items: [String: [MediaPreview]]
    let next: [MediaPreview]
    let pagesByQuery: [String: [[MediaPreview]]]
    var hold: String?
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var stagedFailures: [StagedFailure]
    private(set) var calls: [Int] = []
    private(set) var queries: [String] = []
    private(set) var finishedHeldRequest = false
    var isHeld: Bool { !waiters.isEmpty }

    init(items: [String: [MediaPreview]], next: [MediaPreview] = [], hold: String? = nil, mayStage: Bool = true,
         stagedFailures: [StagedFailure] = [], pagesByQuery: [String: [[MediaPreview]]] = [:]) {
        self.items = items
        self.next = next
        self.pagesByQuery = pagesByQuery
        self.hold = hold
        supportsEarlyTitleResults = mayStage
        self.stagedFailures = stagedFailures
    }

    func release() {
        hold = nil
        for waiter in waiters { waiter.resume() }
        waiters.removeAll()
    }

    func search(query: String, type: MediaType?, page: Int, year: Int?, language: String?,
                onCatalogPreview: MetadataTitlePreviewDelivery?) async throws -> MetadataSearchResult {
        if page == 1, !stagedFailures.isEmpty {
            calls.append(page)
            queries.append(query)
            let failure = stagedFailures.removeFirst()
            await onCatalogPreview?(items[query] ?? [])
            switch failure {
            case .timeout: throw URLError(.timedOut)
            case .unauthorized: throw TMDBError.unauthorized
            }
        }
        return try await search(query: query, type: type, page: page)
    }

    func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
        calls.append(page)
        queries.append(query)
        if hold == query {
            await withCheckedContinuation { waiters.append($0) }
            finishedHeldRequest = true
        }
        try Task.checkCancellation()
        if let pages = pagesByQuery[query], pages.indices.contains(page - 1) {
            return .init(items: pages[page - 1], page: page, totalPages: pages.count,
                totalResults: pages.reduce(0) { $0 + $1.count })
        }
        return .init(items: page == 1 ? items[query] ?? [] : next, page: page, totalPages: 2, totalResults: 200)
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
