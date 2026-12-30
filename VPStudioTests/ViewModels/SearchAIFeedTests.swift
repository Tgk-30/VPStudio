import Foundation
import SwiftUI
import Testing
@testable import VPStudio

/// Asking the AI about a phrase puts its answer in the place of the title search it was asked over: nothing of the old
/// search may come back under it, and an old error may not cover it.
@Suite("Search: the AI answer and the title search", .serialized)
@MainActor
struct SearchAIFeedTests {
    private static let phrase = "slow films about the sea"

    @Test func aPageThatWasOnOfferIsGoneOnceTheAIAnswers() async throws {
        let catalog = Catalog(totalPages: 3), model = SearchViewModel(metadataService: catalog)
        let (ai, _) = try await assistant()
        try await searchFirstPage(model)
        try #require(model.hasMore)
        model.fetchNaturalLanguageRecommendations(query: Self.phrase, aiManager: ai)
        #expect(!model.hasMore && model.failedPage == nil && !model.needsExplicitPageContinuation)
        try await waitUntil { !model.isLoadingAI }
        #expect(model.aiRecommendations.map(\.title) == ["AI Pick"] && model.explorePhase == .results)
        let calls = await catalog.pages.count
        model.loadMore()
        try await Task.sleep(for: .milliseconds(150))
        #expect(await catalog.pages.count == calls)
        #expect(model.results.isEmpty && !model.isLoadingMore)
        #expect(model.queryDraft == Self.phrase)

        // The same words can still be searched as a title.
        model.search(queryText: Self.phrase)
        try await waitUntil { !model.isSearching }
        #expect(!model.results.isEmpty && model.aiRecommendations.isEmpty && model.hasMore)
    }

    @Test func aPageThatArrivesAfterTheSwitchIsNotShown() async throws {
        let catalog = Catalog(totalPages: 3, heldPage: 2), model = SearchViewModel(metadataService: catalog)
        let (ai, _) = try await assistant()
        try await searchFirstPage(model)
        model.loadMore()
        try await waitUntil { await catalog.isHolding }
        model.fetchNaturalLanguageRecommendations(query: Self.phrase, aiManager: ai)
        #expect(!model.isLoadingMore)
        try await waitUntil { !model.isLoadingAI }
        await catalog.release()
        try await waitUntil { await catalog.heldPageReturned }
        try await Task.sleep(for: .milliseconds(150))
        #expect(model.results.isEmpty && model.currentPage == 1 && !model.hasMore)
        #expect(model.aiRecommendations.count == 1 && model.explorePhase == .results)
    }

    @Test func aFailedPageDoesNotOfferItsRetryUnderTheAIAnswer() async throws {
        let catalog = Catalog(totalPages: 3, failingPages: [2]), model = SearchViewModel(metadataService: catalog)
        let (ai, _) = try await assistant()
        try await searchFirstPage(model)
        model.loadMore()
        try await waitUntil { model.failedPage != nil }
        let failure = try #require(model.failedPage)
        model.fetchNaturalLanguageRecommendations(query: Self.phrase, aiManager: ai)
        #expect(model.failedPage == nil && model.error == nil)
        try await waitUntil { !model.isLoadingAI }
        let calls = await catalog.pages.count
        model.retryFailedPage(failure)
        try await Task.sleep(for: .milliseconds(150))
        #expect(await catalog.pages.count == calls)
        #expect(model.results.isEmpty && model.explorePhase == .results)
    }

    /// The menu is open beside a failed search, so each of its choices must be able to show its answer.
    @Test(arguments: [0, 1, 2]) func anOlderSearchErrorDoesNotCoverTheAIAnswer(choice: Int) async throws {
        let model = SearchViewModel(metadataService: Catalog(totalPages: 1, failingPages: [1]))
        let (ai, _) = try await assistant()
        model.search(queryText: Self.phrase)
        try await waitUntil { !model.isSearching }
        try #require(model.explorePhase == .error)
        ask(choice, model, ai)
        #expect(model.explorePhase == .results)
        try await waitUntil { !model.isLoadingAI }
        #expect(model.aiRecommendations.count == 1 && model.explorePhase == .results)

        // The answer put away, a search that still stands says again that it failed.
        model.clearAIRecommendations()
        #expect(model.explorePhase == (choice == 1 ? .idle : .error))
    }

    @Test(arguments: [0, 1, 2]) func aFailedAIRequestStaysInSightUntilItIsRetriedOrPutAway(choice: Int) async throws {
        let model = SearchViewModel(metadataService: Catalog(totalPages: 1))
        let (ai, provider) = try await assistant(failures: 2)
        model.queryDraft = Self.phrase
        ask(choice, model, ai)
        try await waitUntil { !model.isLoadingAI }
        try #require(model.aiError != nil)
        #expect(model.explorePhase == .results)
        let first = try #require(await provider.messages.last)

        // Again: the same request, whatever the field says by now.
        model.queryDraft = "something else entirely"
        #expect(model.explorePhase == .results)
        model.retryAIRecommendations(aiManager: ai)
        try await waitUntil { !model.isLoadingAI }
        #expect(await provider.messages.last == first && model.aiError != nil)
        model.retryAIRecommendations(aiManager: ai)
        try await waitUntil { !model.isLoadingAI }
        #expect(await provider.messages.count == 3)
        #expect(model.aiError == nil && model.aiRecommendations.count == 1)
        // Nothing failed, so there is nothing to ask again.
        model.retryAIRecommendations(aiManager: ai)
        #expect(!model.isLoadingAI)
        model.clearAIRecommendations()
        #expect(model.explorePhase == .idle)
    }

    /// Opening a pick and coming back is no new search.
    @Test(arguments: [0, 2]) func theAIAnswerIsStillThereAfterBack(choice: Int) async throws {
        let catalog = Catalog(totalPages: 1, failingPages: [1]), model = SearchViewModel(metadataService: catalog)
        let (ai, _) = try await assistant()
        model.search(queryText: Self.phrase)
        try await waitUntil { !model.isSearching }
        ask(choice, model, ai)
        try await waitUntil { !model.isLoadingAI }
        let calls = await catalog.pages.count
        model.cancelInFlightWork()
        model.restoreAfterNavigation(configuration: MetadataProviderConfiguration())
        try await Task.sleep(for: .milliseconds(150))
        #expect(model.aiRecommendations.count == 1 && model.explorePhase == .results)
        #expect(await catalog.pages.count == calls)
        // Without an answer on the page a return still asks the catalog again.
        model.clearAIRecommendations()
        model.cancelInFlightWork()
        model.restoreAfterNavigation(configuration: MetadataProviderConfiguration())
        try await waitUntil { await catalog.pages.count > calls }
    }

    @Test func aPhraseThatLeavingStoppedIsSaidAndCanBeAskedAgain() async throws {
        let model = SearchViewModel(metadataService: Catalog(totalPages: 3))
        let (ai, provider) = try await assistant()
        model.queryDraft = Self.phrase
        ask(1, model, ai)
        model.cancelInFlightWork()
        #expect(model.aiError == nil)
        model.restoreAfterNavigation(configuration: MetadataProviderConfiguration())
        #expect(model.aiError != nil && model.explorePhase == .results)
        model.retryAIRecommendations(aiManager: ai)
        try await waitUntil { !model.isLoadingAI }
        #expect(await provider.messages.count == 1)
        #expect(model.aiError == nil && model.aiRecommendations.count == 1)
    }

    /// Erasing the field stops a search too, but nobody left: a later return must not take it for an interruption.
    @Test func aSearchStoppedByErasingDoesNotCostALaterAnswer() async throws {
        let catalog = Catalog(totalPages: 1, failingPages: [1]), model = SearchViewModel(metadataService: catalog)
        let (ai, _) = try await assistant()
        model.query = "the first title"
        model.search()
        try await waitUntil { model.isSearching }
        model.queryDraft = ""
        #expect(!model.isSearching)
        model.search(queryText: Self.phrase)
        try await waitUntil { !model.isSearching }
        try #require(model.explorePhase == .error)
        ask(0, model, ai)
        try await waitUntil { !model.isLoadingAI }
        model.cancelInFlightWork()
        model.restoreAfterNavigation(configuration: MetadataProviderConfiguration())
        try await Task.sleep(for: .milliseconds(150))
        #expect(model.aiRecommendations.count == 1 && model.explorePhase == .results)
    }

    /// Asking the AI takes the words from the field; they need never have been searched as a title.
    @Test(arguments: [true, false]) func aPhraseStoppedByErasingIsNotBlamedOnLeaving(searchedAsTitle: Bool) async throws {
        let model = SearchViewModel(metadataService: Catalog(totalPages: 1))
        let (ai, _) = try await assistant()
        if searchedAsTitle { model.query = Self.phrase } else { model.queryDraft = Self.phrase }
        ask(1, model, ai)
        model.clearSearchText()
        #expect(!model.isLoadingAI)
        model.cancelInFlightWork()
        model.restoreAfterNavigation(configuration: MetadataProviderConfiguration())
        #expect(model.aiError == nil && model.explorePhase == .idle)
        try await Task.sleep(for: .milliseconds(150))
        #expect(model.aiRecommendations.isEmpty && !model.isLoadingAI)
    }

    /// The provider answers although it was cancelled.
    @Test func anAnswerToErasedWordsIsNotShownNowOrAfterBack() async throws {
        let model = SearchViewModel(metadataService: Catalog(totalPages: 1))
        let (ai, provider) = try await assistant(holds: 1)
        model.queryDraft = Self.phrase
        ask(1, model, ai)
        try await waitUntil { await provider.isHolding }
        model.clearSearchText()
        #expect(!model.isLoadingAI && model.explorePhase == .idle)
        await provider.release()
        try await waitUntil { await provider.heldAnswerReturned }
        try await Task.sleep(for: .milliseconds(150))
        #expect(model.aiRecommendations.isEmpty && model.aiError == nil && model.explorePhase == .idle)
        model.cancelInFlightWork()
        model.restoreAfterNavigation(configuration: MetadataProviderConfiguration())
        try await Task.sleep(for: .milliseconds(150))
        #expect(model.aiRecommendations.isEmpty && model.aiError == nil && !model.isLoadingAI)
        #expect(await provider.messages.count == 1)
    }

    @Test func theNextPhraseIsAnsweredAfterTheFirstWasErased() async throws {
        let model = SearchViewModel(metadataService: Catalog(totalPages: 1))
        let (ai, provider) = try await assistant(holds: 1)
        model.queryDraft = Self.phrase
        ask(1, model, ai)
        try await waitUntil { await provider.isHolding }
        model.clearSearchText()
        model.queryDraft = "quiet films about trains"
        model.fetchNaturalLanguageRecommendations(query: "quiet films about trains", aiManager: ai)
        try await waitUntil { !model.isLoadingAI }
        #expect(model.aiRecommendations.count == 1)
        model.clearAIRecommendations()
        await provider.release()
        try await waitUntil { await provider.heldAnswerReturned }
        try await Task.sleep(for: .milliseconds(150))
        #expect(model.aiRecommendations.isEmpty)
    }

    /// Curated and personal picks were not asked from the field.
    @Test(arguments: [0, 2]) func erasingADraftLeavesOtherPicksRunning(choice: Int) async throws {
        let model = SearchViewModel(metadataService: Catalog(totalPages: 1))
        let (ai, provider) = try await assistant(holds: 1)
        model.queryDraft = "sea"
        ask(choice, model, ai)
        try await waitUntil { await provider.isHolding }
        model.clearSearchText()
        #expect(model.isLoadingAI)
        await provider.release()
        try await waitUntil { !model.isLoadingAI }
        #expect(model.aiRecommendations.count == 1 && model.explorePhase == .results)
    }

    @Test func aNewPhraseDoesNotStandOverOlderPicks() async throws {
        let model = SearchViewModel(metadataService: Catalog(totalPages: 1))
        let (ai, _) = try await assistant()
        ask(0, model, ai)
        try await waitUntil { model.aiRecommendations.count == 1 }
        ask(1, model, ai)
        #expect(model.aiRecommendations.isEmpty && model.isLoadingAI)
        model.cancelInFlightWork()
        model.restoreAfterNavigation(configuration: MetadataProviderConfiguration())
        #expect(model.aiError != nil && model.explorePhase == .results)
    }

    @Test func aPhraseAskedFromNewReleasesDoesNotKeepItsSortOrder() async throws {
        let model = SearchViewModel(metadataService: Catalog(totalPages: 1))
        let (ai, _) = try await assistant()
        model.selectMoodCard(try #require(ExploreGenreCatalog.cards.first { $0.isNewReleases }))
        try await waitUntil { !model.isSearching }
        try #require(model.sortOption == .releaseDateDesc)
        ask(1, model, ai)
        #expect(model.sortOption == .popularityDesc && model.activeMoodCard == nil)
        try await waitUntil { !model.isLoadingAI }
    }

    #if os(visionOS)
    @Test func thePageShowsTheAIFailureWithItsTwoActionsAndNoOldFooter() async throws {
        let model = SearchViewModel(metadataService: Catalog(totalPages: 3))
        let database = try DatabaseManager(inMemoryNamed: "search-ai-page-\(UUID().uuidString)")
        try await database.migrate()
        let state = AppState(database: database, secretStore: TestSecretStore()), provider = Assistant(failures: 1)
        await state.aiAssistantManager.registerProvider(kind: .openAI, provider: provider)
        try await searchFirstPage(model)
        model.fetchNaturalLanguageRecommendations(query: Self.phrase, aiManager: state.aiAssistantManager)
        try await waitUntil { !model.isLoadingAI }
        let message = try #require(model.aiError)
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            SearchView(initialViewModel: model, initialSearchDraft: Self.phrase, disablesAutomaticTasks: true)
        }.environment(state), height: 1_200)
        defer { host.close() }
        try await waitUntil { host.accessibleText().contains { $0.contains(message) } }
        let text = host.accessibleText()
        #expect(!text.contains("Load More Results") && !text.contains { $0.contains("result shown") }, "\(text)")
        #expect(text.contains("Dismiss the AI message"), "\(text)")
        #expect(host.activate("Try AI recommendations again"), "\(text)")
        try await waitUntil { model.aiRecommendations.count == 1 }
        try await waitUntil { host.accessibleText().contains { $0.contains("AI Pick") } }
        #expect(!host.accessibleText().contains { $0.contains(message) })
    }
    #endif

    // MARK: - Helpers

    private func ask(_ choice: Int, _ model: SearchViewModel, _ ai: AIAssistantManager) {
        switch choice {
        case 0: model.fetchAIRecommendations(aiManager: ai)
        case 1: model.fetchNaturalLanguageRecommendations(query: Self.phrase, aiManager: ai)
        default: model.fetchPersonalizedRecommendations(aiManager: ai)
        }
    }

    private func searchFirstPage(_ model: SearchViewModel) async throws {
        model.search(queryText: Self.phrase)
        try await waitUntil { !model.isSearching }
        try #require(!model.results.isEmpty)
    }

    private func assistant(failures: Int = 0, holds: Int = 0) async throws -> (AIAssistantManager, Assistant) {
        let database = try DatabaseManager(inMemoryNamed: "search-ai-feed-\(UUID().uuidString)")
        try await database.migrate()
        let manager = AIAssistantManager(database: database), provider = Assistant(failures: failures, holds: holds)
        await manager.registerProvider(kind: .openAI, provider: provider)
        return (manager, provider)
    }

    private func waitUntil(_ condition: () async -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(15)
        while !(await condition()), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(10)) }
        try #require(await condition())
    }

    private actor Assistant: AIProvider {
        nonisolated let providerKind = AIProviderKind.openAI
        private(set) var messages: [String] = []
        private(set) var heldAnswerReturned = false
        private var failures: Int, holds: Int
        private var held: CheckedContinuation<Void, Never>?
        var isHolding: Bool { held != nil }
        init(failures: Int, holds: Int = 0) { (self.failures, self.holds) = (failures, holds) }
        func release() {
            held?.resume()
            held = nil
        }
        func complete(system: String, userMessage: String) async throws -> AIProviderResponse {
            messages.append(userMessage)
            if failures > 0 {
                failures -= 1
                throw URLError(.notConnectedToInternet)
            }
            if holds > 0 {
                holds -= 1
                await withCheckedContinuation { held = $0 }
                heldAnswerReturned = true
            }
            return AIProviderResponse(provider: .openAI, content: """
                [{"title":"AI Pick","year":2025,"type":"movie","reason":"Tailored","tmdbId":999}]
                """, model: "test", inputTokens: 0, outputTokens: 0)
        }
    }

    private actor Catalog: MetadataProvider {
        nonisolated let capabilities = MetadataProviderCapabilities.conservative
        private let totalPages: Int, failingPages: Set<Int>, heldPage: Int?
        private(set) var pages: [Int] = []
        private(set) var heldPageReturned = false
        private var held: CheckedContinuation<Void, Never>?
        var isHolding: Bool { held != nil }

        init(totalPages: Int, failingPages: Set<Int> = [], heldPage: Int? = nil) {
            (self.totalPages, self.failingPages, self.heldPage) = (totalPages, failingPages, heldPage)
        }
        func release() {
            held?.resume()
            held = nil
        }
        func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
            pages.append(page)
            if failingPages.contains(page) { throw URLError(.notConnectedToInternet) }
            if page == heldPage {
                // Answers although it was cancelled.
                await withCheckedContinuation { held = $0 }
                heldPageReturned = true
            }
            let rows = (0..<5).map {
                MediaPreview(id: "sea-\(page)-\($0)", type: .movie, title: "\(query) \(page)\($0)", year: 2000 + $0,
                             posterPath: nil, backdropPath: nil, imdbRating: nil, tmdbId: nil)
            }
            return .init(items: rows, page: page, totalPages: totalPages, totalResults: 5 * totalPages)
        }
        func getDetail(id: String, type: MediaType) async throws -> MediaItem { throw URLError(.fileDoesNotExist) }
        func getGenres(type: MediaType) async throws -> [Genre] { [] }
        func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult { empty(page) }
        func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult { empty(page) }
        func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult { empty(filters.page) }
        func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds { .init(imdbId: nil, tvdbId: nil) }
        private func empty(_ page: Int) -> MetadataSearchResult { .init(items: [], page: page, totalPages: 1, totalResults: 0) }
    }
}
