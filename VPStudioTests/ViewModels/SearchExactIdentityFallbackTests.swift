import Foundation
import Testing
@testable import VPStudio

@Suite("Search exact identity across catalogs")
@MainActor
struct SearchExactIdentityFallbackTests {
    private static let sequelID = "series-omdb-tt14986406"
    private static let sequelTitle = "Bleach: Thousand-Year Blood War"
    private static let requestedTitle = "bleach thousand year blood wars"

    @Test(arguments: [false, true])
    func findsTheSequelAndOpensItsDetailsWhenTheIMDbCatalogHasNoEntry(includesEpisode: Bool) async throws {
        let fixture = Fixture(.verified)
        defer { fixture.session.invalidateAndCancel() }
        let model = SearchViewModel(metadataService: fixture.provider)
        let query = Self.requestedTitle + (includesEpisode ? " S02E04" : "")
        model.search(queryText: query)
        let deadline = ContinuousClock.now + .seconds(5)
        while model.isSearching && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(!model.isSearching)
        #expect(model.error == nil && model.titleSearchCoverageIssue == nil)
        #expect(model.queryDraft == query && !model.hasMore)
        #expect(model.results.map(\.id) == [Self.sequelID])
        let row = try #require(model.results.first(where: { $0.id == Self.sequelID }))
        #expect(row.title == Self.sequelTitle && row.year == 2022 && row.imdbRating == nil)
        #expect(row.posterPath == "/sequel.jpg" && row.backdropPath == "/sequel-wide.jpg")
        let destination = model.titleResultDestination(for: row, committedQuery: query) ?? row
        #expect(destination.seasonNumber == (includesEpisode ? 2 : nil))
        #expect(destination.episodeNumber == (includesEpisode ? 4 : nil))
        let detailID = DetailMetadataLookupPolicy.detailID(for: destination, preference: .omdbOrProviderID)
        let detail = try await fixture.provider.getDetail(id: detailID, type: destination.type)
        #expect(detail.id == Self.sequelID && detail.tmdbId == 700_021 && detail.title == Self.sequelTitle)
        #expect(detail.overview == "The separately cataloged sequel.")
        #expect(fixture.ledger.count("/3/find/tt14986406") == 1)
        #expect(fixture.ledger.count("/3/tv/700021") == 1)
        #expect(fixture.ledger.count("text:tmdb") == 1)
        #expect(fixture.ledger.count("/3/search/person") == 0)
    }

    @Test func explicitLookupTreatsAnAbsentCrossReferenceAsNotFound() async throws {
        let fixture = Fixture(.unmapped)
        defer { fixture.session.invalidateAndCancel() }
        let lookup = try await TitleSearchQueryPolicy.search(service: fixture.provider, query: "tt14986406",
            type: .series, page: 1, year: nil, language: nil)
        #expect(lookup.result.items.isEmpty && lookup.result.titleSearchCoverageIssue == nil)
        #expect(fixture.ledger.count("/3/find/tt14986406") == 1)
        #expect(fixture.ledger.count("/3/tv/700021") == 0)
    }

    @Test(arguments: [Fixture.Outcome.wrongIMDb, .noIMDb, .wrongTMDb, .missingTitle])
    func anUnconfirmedDetailCannotBecomeAnExactMatch(outcome: Fixture.Outcome) async throws {
        let fixture = Fixture(outcome)
        defer { fixture.session.invalidateAndCancel() }
        // The only other row is the 2004 original, which is not what was
        // asked for. An unfinished check is an error, never "no results".
        await #expect(throws: (any Error).self) {
            try await TitleSearchQueryPolicy.search(service: fixture.provider, query: Self.requestedTitle,
                type: .series, page: 1, year: nil, language: nil)
        }
        #expect(fixture.ledger.count("/3/tv/700021") == 1)
    }

    @Test func anExplicitYearStillRejectsTheOtherEdition() async throws {
        let fixture = Fixture(.wrongYear)
        defer { fixture.session.invalidateAndCancel() }
        let lookup = try await TitleSearchQueryPolicy.search(service: fixture.provider, query: "tt14986406 (2022)",
            type: .series, page: 1, year: nil, language: nil)
        #expect(lookup.result.items.isEmpty && lookup.result.titleSearchCoverageIssue == nil)
        #expect(fixture.ledger.count("/3/tv/700021") == 1)
    }

    /// A refused OMDb key is not an absent title. Since candidate 53 (lead's
    /// rule) the page still loads from TMDB, the refusal is remembered for the
    /// session, and OMDb is not asked again with that key; Settings warns.
    @Test func confirmedAbsenceIsNotTheSameAsAuthenticationFailure() async throws {
        let fixture = Fixture(.denied)
        defer { fixture.session.invalidateAndCancel() }
        let detail = try await fixture.provider.getDetail(id: Self.sequelID, type: .series)
        #expect(detail.id == Self.sequelID && detail.tmdbId == 700_021 && detail.imdbRating == nil)
        #expect(fixture.ledger.count("/3/tv/700021") == 1)
        #expect(fixture.ledger.count("omdb:i") == 1)
        // The refusal is kept as a refusal, not a miss, and the key isn't sent again.
        let again = OMDbService(apiKey: "exact-id-fixture", session: fixture.session, requestGate: .init(limit: 2))
        await #expect(throws: OMDbError.unauthorized) {
            try await again.getDetail(id: Self.sequelID, type: .series)
        }
        #expect(fixture.ledger.count("omdb:i") == 1, "a refused key is not sent for every title")
    }

    @Test func anAvailableIMDbDetailRemainsAuthoritative() async throws {
        let fixture = Fixture(.authoritative)
        defer { fixture.session.invalidateAndCancel() }
        let detail = try await fixture.provider.getDetail(id: Self.sequelID, type: .series)
        #expect(detail.id == Self.sequelID && detail.imdbRating == 8.6)
        #expect(fixture.ledger.count("/3/tv/700021") == 0)
    }

    @Test func failedEnglishAliasDoesNotBlockTheOriginalLanguageTitleOrItsNextPage() async throws {
        let fixture = Fixture(.aliasRecovered)
        defer { fixture.session.invalidateAndCancel() }
        let model = SearchViewModel(metadataService: fixture.provider, paginationCooldown: .zero)
        let query = Self.requestedTitle + " [2022] S02E04"
        model.search(queryText: query)
        let deadline = ContinuousClock.now + .seconds(8)
        while model.isSearching && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(!model.isSearching)
        #expect(model.error == nil && model.titleSearchCoverageIssue == nil)
        #expect(model.queryDraft == query && model.matchedTitleQuery == "Bleach Sennen Kessen-hen")
        let row = try #require(model.results.first)
        #expect(row.title == Self.sequelTitle && row.posterPath == "/sequel.jpg" && row.year == 2022)
        #expect(row.tmdbId == 700_021 && model.results.count == 1)
        let destination = try #require(model.titleResultDestination(for: row, committedQuery: query))
        #expect(destination.seasonNumber == 2 && destination.episodeNumber == 4)
        model.loadMore()
        while model.isLoadingMore && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(!model.isLoadingMore && model.currentPage == 2)
        #expect(model.results.map(\.tmdbId) == [700_021, 700_022])
        #expect(fixture.ledger.count("tmdb:Bleach Sennen Kessen-hen:1") == 1)
        #expect(fixture.ledger.count("tmdb:Bleach Sennen Kessen-hen:2") == 1)
        #expect(fixture.ledger.count("/3/find/tt14986406") == 1)
    }

    @Test func failedAliasWithNoRecoveryIsNotReportedAsAnEmptyCatalog() async throws {
        let fixture = Fixture(.aliasExhausted)
        defer { fixture.session.invalidateAndCancel() }
        do {
            _ = try await TitleSearchQueryPolicy.search(service: fixture.provider, query: Self.requestedTitle,
                type: .series, page: 1, year: 2022, language: nil)
            Issue.record("An incomplete lookup must not look like a confirmed miss")
        } catch {
            guard case .httpError(503, _) = error as? OMDbError else {
                Issue.record("Expected the original provider outage")
                return
            }
        }
        #expect(fixture.ledger.count("tmdb:Bleach Sennen Kessen-hen:1") == 1)
    }

    @Test func failedAliasAuthorizationStopsRecovery() async {
        let fixture = Fixture(.aliasDenied)
        defer { fixture.session.invalidateAndCancel() }
        await #expect(throws: OMDbError.unauthorized) {
            try await TitleSearchQueryPolicy.search(service: fixture.provider, query: Self.requestedTitle,
                type: .series, page: 1, year: 2022, language: nil)
        }
        #expect(fixture.ledger.count("tmdb:Bleach Sennen Kessen-hen:1") == 0)
        #expect(fixture.ledger.count("tmdb:Bleach Thousand-Year Blood War:1") == 1)
    }

    final class Ledger: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [String: Int] = [:]

        func record(_ value: String) { lock.withLock { entries[value, default: 0] += 1 } }
        func count(_ value: String) -> Int { lock.withLock { entries[value, default: 0] } }
    }

    struct Fixture {
        enum Outcome: Sendable {
            case verified, unmapped, wrongIMDb, noIMDb, wrongTMDb, missingTitle, wrongYear, denied, authoritative
            case aliasRecovered, aliasExhausted, aliasDenied

            var checksAliasFailure: Bool {
                self == .aliasRecovered || self == .aliasExhausted || self == .aliasDenied
            }
        }

        let session: URLSession
        let ledger = Ledger()
        let provider: CachingMetadataProvider

        init(_ outcome: Outcome) {
            let ledger = self.ledger
            let configuration = MetadataProviderConfiguration(omdbApiKey: "exact-id-fixture", tmdbApiKey: "exact-id-fixture")
            session = URLProtocolHarness.makeSession { request in
                let url = try #require(request.url)
                let params = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                func value(_ key: String) -> String? { params.first { $0.name == key }?.value }
                func respond(_ object: [String: Any], status: Int = 200) throws -> (HTTPURLResponse, Data) {
                    let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                        headerFields: ["Content-Type": "application/json"]))
                    return (response, try JSONSerialization.data(withJSONObject: object))
                }
                switch (url.host, url.path) {
                case ("api.themoviedb.org", "/3/find/tt14986406"):
                    ledger.record(url.path)
                    #expect(value("external_source") == "imdb_id")
                    let rows = outcome == .unmapped || outcome.checksAliasFailure
                        ? [] : [["id": 700_021, "name": "Bleach: Thousand-Year Blood War"]]
                    return try respond(["tv_results": rows, "movie_results": []])
                case ("api.themoviedb.org", "/3/tv/700021"):
                    ledger.record(url.path)
                    #expect(value("append_to_response")?.contains("external_ids") == true)
                    var detail: [String: Any] = [
                        "id": outcome == .wrongTMDb ? 700_022 : 700_021,
                        "first_air_date": outcome == .wrongYear ? "2004-10-05" : "2022-10-11",
                        "overview": "The separately cataloged sequel.",
                        "poster_path": "/sequel.jpg", "backdrop_path": "/sequel-wide.jpg", "vote_average": 9.7
                    ]
                    if outcome != .missingTitle { detail["name"] = "Bleach: Thousand-Year Blood War" }
                    if outcome != .noIMDb {
                        detail["external_ids"] = ["imdb_id": outcome == .wrongIMDb ? "tt0434665" : "tt14986406"]
                    }
                    return try respond(detail)
                case ("api.themoviedb.org", "/3/search/multi"), ("api.themoviedb.org", "/3/search/tv"):
                    ledger.record("text:tmdb")
                    if outcome.checksAliasFailure {
                        let query = try #require(value("query"))
                        let page = try #require(value("page").flatMap(Int.init))
                        ledger.record("tmdb:\(query):\(page)")
                        #expect(value("first_air_date_year") == "2022")
                        if query == "Bleach Sennen Kessen-hen", outcome == .aliasRecovered {
                            let row: [String: Any] = ["id": page == 1 ? 700_021 : 700_022,
                                "name": page == 1 ? "Bleach: Thousand-Year Blood War" : "Bleach: The Making Of",
                                "first_air_date": "2022-10-11", "poster_path": "/sequel.jpg"]
                            return try respond(["page": page, "results": [row], "total_pages": 2, "total_results": 2])
                        }
                    }
                    return try respond(["page": 1, "results": [], "total_pages": 1, "total_results": 0])
                case ("api.themoviedb.org", "/3/search/person"):
                    ledger.record(url.path)
                    return try respond(["page": 1, "results": [], "total_pages": 1, "total_results": 0])
                case ("www.omdbapi.com", _):
                    if let id = value("i") {
                        ledger.record("omdb:i")
                        #expect(id == "tt14986406")
                        if outcome == .authoritative {
                            return try respond(["Response": "True", "Title": "Bleach: Thousand-Year Blood War",
                                "imdbID": id, "Type": "series", "Year": "2022", "imdbRating": "8.6"])
                        }
                        return try respond(["Response": "False",
                            "Error": outcome == .denied ? "Invalid API key!" : "Movie not found!"])
                    }
                    let query = try #require(value("s"))
                    if outcome.checksAliasFailure {
                        if query == "Bleach Thousand-Year Blood War" {
                            if outcome == .aliasDenied {
                                return try respond(["Response": "False", "Error": "Invalid API key!"])
                            }
                            return try respond(["Response": "False", "Error": "Unavailable"], status: 503)
                        }
                        return try respond(["Response": "False", "Error": "Movie not found!"])
                    }
                    return try respond(["Response": "True", "Search": [
                        ["Title": "Bleach", "imdbID": "tt0434665", "Type": "series", "Year": "2004"]
                    ], "totalResults": "1"])
                default:
                    Issue.record("Unexpected metadata request path: \(url.path)")
                    throw URLError(.unsupportedURL)
                }
            }
            let omdb = OMDbService(apiKey: "exact-id-fixture", session: session, requestGate: .init(limit: 2))
            let tmdb = TMDBService(apiKey: "exact-id-fixture", session: session)
            let cachedTMDb = CachingMetadataProvider(wrapping: tmdb, configuration: configuration,
                namespace: .legacyTMDb, cache: MetadataResponseCache())
            provider = CachingMetadataProvider(
                wrapping: CompositeMetadataProvider(omdbProvider: omdb, tmdbProvider: cachedTMDb,
                    legacyArtworkLatencyBudget: .zero),
                configuration: configuration, cache: MetadataResponseCache())
        }
    }
}

@Suite("Verified Search catalog aliases", .serialized)
struct SearchVerifiedCatalogAliasesTests {
    enum CrossReference: Sendable {
        case verified, otherIMDb, otherCatalogID, missingCatalogID, unavailable, ambiguous, rateLimited
    }

    @Test(arguments: [MediaType.movie, .series])
    func collapsesVerifiedAliasesWithoutReplacingTheCatalogCursor(type: MediaType) async throws {
        let (session, provider, ledger) = fixture(type, .verified)
        defer { session.invalidateAndCancel() }

        let result = try await provider.search(query: "harbor", type: type, page: 1)
        #expect(result.items.map(\.id) == [
            "\(type.rawValue)-omdb-tt0345678",
            "\(type.rawValue)-tmdb-17001",
            "\(type.rawValue)-tmdb-17002",
        ])
        #expect(result.page == 1 && result.totalPages == 4 && result.totalResults == 64)
        #expect(result.titleSearchSource == .catalog && result.titleSearchCoverageIssue == nil)
        let catalogRow = try #require(result.items.first(where: { $0.tmdbId == 17001 }))
        #expect(catalogRow.posterPath == "https://m.media-amazon.com/images/M/HarborLights.jpg")
        #expect(catalogRow.backdropPath == "/original-wide.jpg")
        #expect(catalogRow.imdbRating == nil)
        #expect(ledger.count("omdb:search") == 1)
        #expect(ledger.count("/3/\(type.tmdbPath)/17001/external_ids") == 1)
    }

    @Test(arguments: [
        CrossReference.otherIMDb, .otherCatalogID, .missingCatalogID, .unavailable, .ambiguous
    ])
    func retainsSameNamedRowsWhenTheIdentityIsNotProven(reference: CrossReference) async throws {
        let (session, provider, ledger) = fixture(.movie, reference)
        defer { session.invalidateAndCancel() }

        let result = try await provider.search(query: "harbor", type: .movie, page: 1)
        #expect(result.items.contains(where: { $0.id == "movie-omdb-tt0123456" }))
        let catalogRow = try #require(result.items.first(where: { $0.id == "movie-tmdb-17001" }))
        #expect(catalogRow.posterPath == nil)
        #expect(result.titleSearchCoverageIssue == nil)
        #expect(ledger.count("/3/movie/17001/external_ids") == (reference == .ambiguous ? 0 : 1))
    }

    @Test func optionalCrossReferenceRetryDoesNotHoldTheResults() async throws {
        let (session, provider, ledger) = fixture(.movie, .rateLimited)
        defer { session.invalidateAndCancel() }

        let start = ContinuousClock.now
        let result = try await provider.search(query: "harbor", type: .movie, page: 1)
        #expect(start.duration(to: .now) < .seconds(5))
        #expect(result.items.contains(where: { $0.id == "movie-omdb-tt0123456" }))
        #expect(result.items.contains(where: { $0.id == "movie-tmdb-17001" }))
        let deadline = ContinuousClock.now + .seconds(2)
        while ledger.count("tmdb:retryCancelled") == 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(ledger.count("tmdb:retryCancelled") == 1)
        #expect(ledger.count("/3/movie/17001/external_ids") == 1)
    }

    private func fixture(_ type: MediaType, _ reference: CrossReference)
        -> (URLSession, CompositeMetadataProvider, SearchExactIdentityFallbackTests.Ledger) {
        let ledger = SearchExactIdentityFallbackTests.Ledger()
        let session = URLProtocolHarness.makeSession { request in
            let url = try #require(request.url)
            let params = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            func value(_ key: String) -> String? { params.first { $0.name == key }?.value }
            func respond(_ object: [String: Any], status: Int = 200) throws -> (HTTPURLResponse, Data) {
                let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                    headerFields: ["Content-Type": "application/json"]))
                return (response, try JSONSerialization.data(withJSONObject: object))
            }
            let path = type.tmdbPath
            ledger.record(url.path)
            switch (url.host, url.path) {
            case ("api.themoviedb.org", "/3/search/\(path)"):
                #expect(value("query") == "harbor")
                let nameKey = type == .series ? "name" : "title"
                let dateKey = type == .series ? "first_air_date" : "release_date"
                let rows: [[String: Any]] = [
                    ["id": 17001, nameKey: "Harbor Lights", dateKey: "2004-05-02",
                     "backdrop_path": "/original-wide.jpg"],
                    ["id": 17002, nameKey: reference == .ambiguous ? "Harbor Lights" : "Harbor Nights",
                     dateKey: "2004-09-17"],
                ]
                return try respond(["page": 1, "results": rows, "total_pages": 4, "total_results": 64])
            case ("api.themoviedb.org", "/3/\(path)/17001/external_ids"):
                if reference == .unavailable { return try respond([:], status: 503) }
                if reference == .rateLimited { return try respond([:], status: 429) }
                var externalIDs: [String: Any] = [
                    "imdb_id": reference == .otherIMDb ? "tt0123457" : "tt0123456"
                ]
                if reference != .missingCatalogID {
                    externalIDs["id"] = reference == .otherCatalogID ? 17002 : 17001
                }
                return try respond(externalIDs)
            case ("www.omdbapi.com", _) where value("s") == "harbor" && value("i") == nil:
                ledger.record("omdb:search")
                return try respond(["Response": "True", "Search": [
                    ["Title": "Harbor Lights", "imdbID": "tt0123456", "Type": type.rawValue,
                     "Year": "2004", "Poster": "https://m.media-amazon.com/images/M/HarborLights.jpg"],
                    ["Title": "Harbor", "imdbID": "tt0345678", "Type": type.rawValue, "Year": "2014"],
                ], "totalResults": "2"])
            default:
                Issue.record("Unexpected metadata request path: \(url.path)")
                throw URLError(.unsupportedURL)
            }
        }
        let keys = MetadataProviderConfiguration(omdbApiKey: "alias-fixture", tmdbApiKey: "alias-fixture")
        let client = TMDBService(apiKey: "alias-fixture", session: session) { _ in
            do {
                try await Task.sleep(for: .seconds(10))
            } catch {
                ledger.record("tmdb:retryCancelled")
                throw error
            }
        }
        let tmdb = CachingMetadataProvider(wrapping: client,
            configuration: keys, namespace: .legacyTMDb, cache: MetadataResponseCache())
        let omdb = OMDbService(apiKey: "alias-fixture", session: session, requestGate: .init(limit: 2))
        return (session, CompositeMetadataProvider(omdbProvider: omdb, tmdbProvider: tmdb), ledger)
    }
}
