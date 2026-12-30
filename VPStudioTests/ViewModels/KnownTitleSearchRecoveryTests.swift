import Foundation
import Testing
@testable import VPStudio

@Suite("Verified title recovery")
struct KnownTitleSearchRecoveryTests {
    private static let query = "bleach thousand year blood wars [2022] S02E04"
    private static let literal = "bleach thousand year blood wars"
    private static let firstAlias = "Bleach Thousand-Year Blood War"
    private static let alternate = "Bleach Sennen Kessen-hen"
    private static let sequel = MediaPreview(id: "series-omdb-tt14986406", type: .series,
        title: "Bleach: Thousand-Year Blood War", year: 2022)
    private static let related = MediaPreview(id: "series-omdb-tt0434665", type: .series,
        title: "Bleach", year: 2004)

    @Test(arguments: [FirstFailure.gateway, .timeout])
    func exactIdentityCanRecoverBeforeProbingOtherSpellings(_ failure: FirstFailure) async throws {
        let provider = Catalog(firstFailure: failure, detail: .exact)
        let lookup = try await search(provider)
        #expect(lookup.isExactIdentityMatch && lookup.result.items == [Self.sequel])
        let destination = try #require(TitleSearchQueryPolicy.episodeDestination(for: Self.sequel, query: Self.query))
        #expect(destination.seasonNumber == 2 && destination.episodeNumber == 4)
        #expect(await provider.requests == [.text(Self.literal, .series, 2022, 1), .identity(Self.sequel.id, .series)])
    }

    @Test func missingIdentityAndAnotherTemporaryFailureDoNotHideTheLastAlias() async throws {
        let provider = Catalog(firstFailure: .gateway, detail: .missing, alternate: .exact)
        let lookup = try await search(provider)
        #expect(lookup.result.items == [Self.sequel] && lookup.query == Self.alternate)
        #expect(!lookup.isExactIdentityMatch && lookup.result.totalPages == 3)
        #expect(await provider.requests == [.text(Self.literal, .series, 2022, 1), .identity(Self.sequel.id, .series),
            .text(Self.firstAlias, .series, 2022, 1), .text(Self.alternate, .series, 2022, 1)])
    }

    @Test func aDifferentIdentityDoesNotTurnTheOriginalOutageIntoNoResults() async {
        let provider = Catalog(firstFailure: .gateway, detail: .different)
        await #expect(throws: TMDBError.httpError(503, "fixture outage")) { try await search(provider) }
        #expect(await provider.requests.count == 4)
    }

    @Test(arguments: [Alias.ambiguous, .wrongIdentity])
    func anUnverifiedAliasDoesNotTurnTheOutageIntoASuccess(_ alias: Alias) async {
        let provider = Catalog(firstFailure: .gateway, detail: .missing, alternate: alias)
        await #expect(throws: TMDBError.httpError(503, "fixture outage")) { try await search(provider) }
        #expect(await provider.requests.count == 4)
    }

    @Test func unresolvedTimedOutRecoveryPreservesTheInitialOutage() async {
        let provider = Catalog(firstFailure: .gateway, detail: .heldExact)
        let watchdog = unblockIfRecoveryStalls(provider)
        defer { watchdog.cancel() }
        await #expect(throws: TMDBError.httpError(503, "fixture outage")) { try await search(provider) }
        #expect(await provider.finishHeldRequest() == true)
        #expect(await provider.requests == [.text(Self.literal, .series, 2022, 1), .identity(Self.sequel.id, .series),
            .text(Self.firstAlias, .series, 2022, 1), .text(Self.alternate, .series, 2022, 1)])
    }

    @Test(arguments: [true, false])
    func aStalledOutageRecoveryStepCannotBlockTheLastSpelling(holdsIdentity: Bool) async throws {
        let provider = Catalog(firstFailure: .gateway, detail: holdsIdentity ? .heldExact : .missing,
            alternate: .exact, holdsFirstAlias: !holdsIdentity)
        let watchdog = unblockIfRecoveryStalls(provider)
        defer { watchdog.cancel() }
        let lookup = try await search(provider)
        #expect(lookup.query == Self.alternate && lookup.result.items == [Self.sequel])
        #expect(!lookup.isExactIdentityMatch && lookup.result.totalPages == 3)
        let destination = try #require(TitleSearchQueryPolicy.episodeDestination(for: Self.sequel, query: Self.query))
        #expect(destination.seasonNumber == 2 && destination.episodeNumber == 4)
        #expect(await provider.finishHeldRequest() == true)
        #expect(await provider.requests.count == 4)
    }

    @Test func profileDenialDoesNotFallBackToOtherQueriesOrAnIdentityLookup() async {
        let provider = Catalog(firstFailure: .denied, detail: .exact)
        await #expect(throws: YAWFCatalogError.accessDenied) { try await search(provider) }
        #expect(await provider.requests == [.text(Self.literal, .series, 2022, 1)])
    }

    @Test func credentialDenialFromTheIdentityEndpointIsNotHiddenByRecovery() async {
        let provider = Catalog(firstFailure: .gateway, detail: .denied)
        await #expect(throws: TMDBError.unauthorized) { try await search(provider) }
        #expect(await provider.requests == [.text(Self.literal, .series, 2022, 1), .identity(Self.sequel.id, .series)])
    }

    @Test(arguments: ["another series [2022] S02E04", "bleach thousand year blood wars [2004] S02E04"])
    func unrelatedOrWrongYearRequestsDoNotUseTheVerifiedSequelRecovery(_ query: String) async {
        let provider = Catalog(firstFailure: .gateway, detail: .exact)
        await #expect(throws: TMDBError.httpError(503, "fixture outage")) { try await search(provider, query: query) }
        let requests = await provider.requests
        #expect(requests.count == 1)
    }

    @Test func healthyLiteralResultsKeepTheirProviderCursorWithoutAnIdentityProbe() async throws {
        let provider = Catalog(firstFailure: nil, detail: .denied)
        let lookup = try await search(provider)
        #expect(lookup.result.items == [Self.sequel] && lookup.query == Self.literal && lookup.result.totalPages == 3)
        #expect(!lookup.isExactIdentityMatch)
        #expect(await provider.requests == [.text(Self.literal, .series, 2022, 1)])
    }

    @Test func reportedBleachQueryKeepsTheLocalizedResultAndRejectsConflictingIdentity() async throws {
        let provider = Catalog(firstFailure: nil, detail: .denied, initialPage: .localized)
        let lookup = try await search(provider)
        let first = try #require(lookup.result.items.first)
        #expect(first == Self.localized && lookup.result.totalPages == 3 && lookup.query == Self.literal)
        #expect(await provider.requests == [.text(Self.literal, .series, 2022, 1)])
        let exact = TitleSearchQueryPolicy.exactPresentationMatcher(for: Self.query)
        #expect(lookup.result.items.filter(exact) == [Self.localized])
        let destination = try #require(TitleSearchQueryPolicy.episodeDestination(for: first, query: Self.query))
        #expect(destination.id == first.id && destination.seasonNumber == 2 && destination.episodeNumber == 4)
    }

    @Test func verifiedIMDbDetailDoesNotDropTheCatalogOriginalName() async throws {
        let provider = Catalog(firstFailure: .gateway, detail: .localized)
        let lookup = try await search(provider)
        let first = try #require(lookup.result.items.first)
        #expect(lookup.isExactIdentityMatch && first.id == Self.sequel.id)
        #expect(first.title == Self.localized.title && first.catalogOriginalTitle == Self.localized.catalogOriginalTitle)
        #expect(await provider.requests == [.text(Self.literal, .series, 2022, 1), .identity(Self.sequel.id, .series)])
    }

    @Test(arguments: [true, false])
    @MainActor func aStalledFirstPageCannotHideTheVerifiedEpisode(resolvesByIdentity: Bool) async throws {
        let provider = Catalog(firstFailure: nil, detail: resolvesByIdentity ? .exact : .missing,
            alternate: .exact, initialPage: .related, holdsLiteral: true)
        let watchdog = unblockIfRecoveryStalls(provider)
        defer { watchdog.cancel() }
        var previews: [[MediaPreview]] = []
        let lookup = try await TitleSearchQueryPolicy.search(service: provider, query: Self.query, type: nil,
            page: 1, year: nil, language: "en", onCatalogPreview: { previews.append($0) })
        #expect(lookup.result.items == [Self.sequel])
        #expect(lookup.isExactIdentityMatch == resolvesByIdentity)
        #expect(lookup.query == (resolvesByIdentity ? Self.sequel.title : Self.alternate))
        #expect(lookup.result.totalPages == (resolvesByIdentity ? 1 : 3))
        let destination = try #require(TitleSearchQueryPolicy.episodeDestination(for: Self.sequel, query: Self.query))
        #expect(destination.seasonNumber == 2 && destination.episodeNumber == 4)
        // Release the original request after the result. The fixture tries
        // to emit a preview and return a stale page even when cancelled.
        #expect(await provider.finishHeldRequest() == true)
        #expect(previews.isEmpty)
        #expect(await provider.requests.count == (resolvesByIdentity ? 2 : 4))
    }

    @Test func stalledFirstPageWithoutVerifiedRecoveryRemainsATimeout() async {
        let provider = Catalog(firstFailure: nil, detail: .missing, initialPage: .related, holdsLiteral: true)
        let watchdog = unblockIfRecoveryStalls(provider)
        defer { watchdog.cancel() }
        await #expect(throws: URLError(.timedOut)) { try await search(provider) }
        #expect(await provider.finishHeldRequest() == true)
        #expect(await provider.requests.count == 4)
    }

    @Test func anAuthoritativeDenialStillStopsRecoveryAfterAStalledFirstPage() async {
        let provider = Catalog(firstFailure: nil, detail: .denied, initialPage: .empty, holdsLiteral: true)
        let watchdog = unblockIfRecoveryStalls(provider)
        defer { watchdog.cancel() }
        await #expect(throws: TMDBError.unauthorized) { try await search(provider) }
        #expect(await provider.finishHeldRequest() == true)
        #expect(await provider.requests == [.text(Self.literal, .series, 2022, 1), .identity(Self.sequel.id, .series)])
    }

    @Test func aPastedIMDbLinkCanFindTheSeriesBeforeTheMovieProbeReturns() async throws {
        let provider = Catalog(firstFailure: nil, detail: .exact, movieDetail: .heldExact)
        let watchdog = unblockIfRecoveryStalls(provider)
        defer { watchdog.cancel() }
        let result = try await search(provider, query: "https://www.imdb.com/title/tt14986406/")
        #expect(result.isExactIdentityMatch && result.query == Self.sequel.title)
        #expect(result.result.items == [Self.sequel] && result.result.totalPages == 1)
        #expect(await provider.finishHeldRequest() == true)
        #expect(await provider.requests == [
            .identity("movie-omdb-tt14986406", .movie), .identity(Self.sequel.id, .series)
        ])
    }

    @Test(arguments: [false, true])
    func anotherMediaTypeCannotHideADeniedIMDbLookup(omdb: Bool) async {
        let provider = Catalog(firstFailure: nil, detail: .exact, movieDetail: omdb ? .omdbDenied : .denied)
        if omdb {
            await #expect(throws: OMDbError.unauthorized) {
                try await search(provider, query: "tt14986406")
            }
        } else {
            await #expect(throws: TMDBError.unauthorized) {
                try await search(provider, query: "tt14986406")
            }
        }
        #expect(await provider.requests == [.identity("movie-omdb-tt14986406", .movie)])
    }

    @Test func verifiedIMDbTimeoutDoesNotMasqueradeAsAnEmptyCatalog() async {
        let provider = Catalog(firstFailure: nil, detail: .heldExact)
        let watchdog = unblockIfRecoveryStalls(provider)
        defer { watchdog.cancel() }
        await #expect(throws: URLError(.timedOut)) {
            try await search(provider, query: "tt14986406 S02E04")
        }
        #expect(await provider.finishHeldRequest() == true)
        #expect(await provider.requests == [.identity(Self.sequel.id, .series)])
    }

    @Test func aHeldIdentityLeavesTimeForTheLastVerifiedSpelling() async throws {
        let provider = Catalog(firstFailure: nil, detail: .heldExact, alternate: .exact, initialPage: .related)
        let watchdog = unblockIfRecoveryStalls(provider)
        defer { watchdog.cancel() }
        let lookup = try await search(provider, query: Self.literal)
        #expect(lookup.query == Self.alternate && lookup.result.items == [Self.sequel])
        #expect(lookup.result.totalPages == 3 && lookup.result.titleSearchCoverageIssue == nil)
        #expect(await provider.finishHeldRequest() == true)
        #expect(await provider.requests == [.text(Self.literal, .series, 2022, 1), .identity(Self.sequel.id, .series),
            .text(Self.firstAlias, .series, 2022, 1), .text(Self.alternate, .series, 2022, 1)])
    }

    @Test func aHeldFirstAliasCannotBlockTheLastVerifiedSpelling() async throws {
        let provider = Catalog(firstFailure: nil, detail: .missing, alternate: .exact,
            initialPage: .related, holdsFirstAlias: true)
        let watchdog = unblockIfRecoveryStalls(provider)
        defer { watchdog.cancel() }
        let lookup = try await search(provider, query: Self.literal)
        #expect(lookup.query == Self.alternate && lookup.result.items == [Self.sequel])
        #expect(await provider.finishHeldRequest() == true)
        #expect(await provider.requests.count == 4)
    }

    @Test func timedOutRecoveryFiltersTheWrongReleaseButKeepsItsCatalogCursor() async throws {
        let provider = Catalog(firstFailure: nil, detail: .heldExact, initialPage: .related)
        let watchdog = unblockIfRecoveryStalls(provider)
        defer { watchdog.cancel() }
        let lookup = try await search(provider, query: Self.literal)
        #expect(!lookup.isExactIdentityMatch && lookup.query == Self.literal)
        #expect(lookup.result.items.isEmpty && lookup.result.totalPages == 3)
        #expect(lookup.result.titleSearchCoverageIssue == .titleRecovery(.network(.timeout)))
        #expect(await provider.finishHeldRequest() == true)
    }

    @Test func anEmptyLiteralWithUnfinishedRecoveryIsNotACompleteMiss() async {
        let provider = Catalog(firstFailure: nil, detail: .missing, initialPage: .empty, holdsFirstAlias: true)
        let watchdog = unblockIfRecoveryStalls(provider)
        defer { watchdog.cancel() }
        await #expect(throws: URLError(.timedOut)) { try await search(provider) }
        #expect(await provider.finishHeldRequest() == true)
        #expect(await provider.requests.count == 4)
    }

    private func unblockIfRecoveryStalls(_ catalog: Catalog) -> Task<Void, Error> {
        Task {
            try await Task.sleep(for: .seconds(5))
            await catalog.unblockDetail()
        }
    }

    private func search(_ catalog: Catalog, query: String = KnownTitleSearchRecoveryTests.query) async throws -> TitleSearchQueryPolicy.Lookup {
        try await TitleSearchQueryPolicy.search(service: catalog, query: query, type: nil,
            page: 1, year: nil, language: "en")
    }

    enum FirstFailure { case gateway, timeout, denied }
    enum Alias { case absent, exact, ambiguous, wrongIdentity }
    private enum Detail { case exact, localized, missing, different, denied, omdbDenied, heldExact }
    private enum InitialPage { case exact, localized, related, empty }
    private static let localized = MediaPreview(id: "series-tmdb-81002", type: .series, title: "Bleach : La guerre sanglante",
        year: 2022, tmdbId: 81002, catalogOriginalTitle: "Bleach Sennen Kessen-hen")

    private actor Catalog: MetadataProvider {
        enum Request: Equatable {
            case text(String, MediaType?, Int?, Int)
            case identity(String, MediaType)
        }

        private(set) var requests: [Request] = []
        let firstFailure: FirstFailure?
        let detail: Detail
        let movieDetail: Detail?
        let alternate: Alias
        let initialPage: InitialPage
        let holdsFirstAlias: Bool
        let holdsLiteral: Bool
        nonisolated var supportsEarlyTitleResults: Bool { true }
        private var heldRequest: CheckedContinuation<Void, Never>?
        private var requestWasCancelled: CheckedContinuation<Bool, Never>?

        init(firstFailure: FirstFailure?, detail: Detail, alternate: Alias = .absent,
             initialPage: InitialPage = .exact, holdsFirstAlias: Bool = false, holdsLiteral: Bool = false,
             movieDetail: Detail? = nil) {
            self.firstFailure = firstFailure
            self.detail = detail
            self.movieDetail = movieDetail
            self.alternate = alternate
            self.initialPage = initialPage
            self.holdsFirstAlias = holdsFirstAlias
            self.holdsLiteral = holdsLiteral
        }

        func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
            try await search(query: query, type: type, page: page, year: nil, language: nil)
        }

        func search(query: String, type: MediaType?, page: Int, year: Int?, language: String?) async throws -> MetadataSearchResult {
            try await search(query: query, type: type, page: page, year: year, language: language, onCatalogPreview: nil)
        }

        func search(query: String, type: MediaType?, page: Int, year: Int?, language: String?,
                    onCatalogPreview: MetadataTitlePreviewDelivery?) async throws -> MetadataSearchResult {
            requests.append(.text(query, type, year, page))
            if requests.count == 1 {
                if holdsLiteral {
                    await holdRequest(then: {
                        await onCatalogPreview?([KnownTitleSearchRecoveryTests.related])
                    })
                }
                switch firstFailure {
                case .gateway: throw TMDBError.httpError(503, "fixture outage")
                case .timeout: throw URLError(.timedOut)
                case .denied: throw YAWFCatalogError.accessDenied
                case nil:
                    switch initialPage {
                    case .exact: return found(page)
                    case .localized:
                        let exact = KnownTitleSearchRecoveryTests.localized
                        var conflict = exact
                        conflict.id = KnownTitleSearchRecoveryTests.related.id
                        var older = exact
                        older.id = "series-tmdb-81193"
                        older.year = 2004
                        return .init(items: [conflict, older, exact], page: page, totalPages: 3, totalResults: 5)
                    case .related:
                        return .init(items: [KnownTitleSearchRecoveryTests.related], page: page, totalPages: 3, totalResults: 3)
                    case .empty: return empty(page)
                    }
                }
            }
            if query == KnownTitleSearchRecoveryTests.firstAlias {
                guard holdsFirstAlias else { throw URLError(.timedOut) }
                await holdRequest()
                return found(page)
            }
            guard query == KnownTitleSearchRecoveryTests.alternate else { return empty(page) }
            let exact = KnownTitleSearchRecoveryTests.sequel
            var matchingTitle = exact
            switch alternate {
            case .absent: return empty(page)
            case .exact: return found(page)
            case .ambiguous:
                matchingTitle.id = "series-tmdb-1042"
                return .init(items: [exact, matchingTitle], page: page, totalPages: 1, totalResults: 2)
            case .wrongIdentity:
                matchingTitle.id = "series-omdb-tt0434665"
                return .init(items: [matchingTitle], page: page, totalPages: 1, totalResults: 1)
            }
        }

        func getDetail(id: String, type: MediaType) async throws -> MediaItem {
            requests.append(.identity(id, type))
            let exact = KnownTitleSearchRecoveryTests.sequel
            switch type == .movie ? movieDetail ?? detail : detail {
            case .exact: break
            case .localized:
                let row = KnownTitleSearchRecoveryTests.localized
                var item = MediaItem(id: exact.id, type: row.type, title: row.title, year: row.year, tmdbId: row.tmdbId)
                item.catalogOriginalTitle = row.catalogOriginalTitle
                return item
            case .heldExact: await holdRequest()
            case .missing: throw TMDBError.notFound(id)
            case .denied: throw TMDBError.unauthorized
            case .omdbDenied: throw OMDbError.unauthorized
            case .different:
                return MediaItem(id: "series-omdb-tt0434665", type: .series, title: "Bleach", year: 2004)
            }
            return MediaItem(id: exact.id, type: exact.type, title: exact.title, year: exact.year)
        }

        private func holdRequest(then: @Sendable () async -> Void = {}) async {
            await withCheckedContinuation { heldRequest = $0 }
            await then()
            requestWasCancelled?.resume(returning: Task.isCancelled)
            requestWasCancelled = nil
        }

        func finishHeldRequest() async -> Bool? {
            guard heldRequest != nil else { return nil }
            return await withCheckedContinuation { continuation in
                requestWasCancelled = continuation
                unblockDetail()
            }
        }

        func unblockDetail() {
            let pending = heldRequest
            heldRequest = nil
            pending?.resume()
        }

        func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult { empty(page) }
        func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult { empty(page) }
        func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult { empty(filters.page) }
        func getGenres(type: MediaType) async throws -> [Genre] { [] }
        func getSeasons(tmdbId: Int, type: MediaType) async throws -> [Season] { [] }
        func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] { [] }
        func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds { .init(imdbId: nil, tvdbId: nil) }

        private func found(_ page: Int) -> MetadataSearchResult {
            .init(items: [KnownTitleSearchRecoveryTests.sequel], page: page, totalPages: 3, totalResults: 3)
        }

        private func empty(_ page: Int) -> MetadataSearchResult {
            .init(items: [], page: page, totalPages: 1, totalResults: 0)
        }
    }
}
