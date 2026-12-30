import Foundation
import Testing
@testable import VPStudio

@Suite("Filmography search and order")
struct FilmographyPolicyTests {
    private let film = MediaPreview(id: "m1", type: .movie, title: "L’Étoile 10", year: 2023)
    private let earlier = MediaPreview(id: "m2", type: .movie, title: "L’Etoile 2", year: 1980)
    private let tv = MediaPreview(id: "s1", type: .series, title: "L’Etoile Archive", year: 2023)
    private let unknown = MediaPreview(id: "m3", type: .movie, title: "A Night at the Library")

    @Test func categoryAndTitleYearRefinementKeepExactIdentity() {
        let credits = [earlier, tv, unknown, film]
        #expect(FilmographyPolicy.visibleCredits(credits, category: .movie, order: .newest,
                                                text: "l'etoile 2023").map(\.id) == [film.id])
        #expect(FilmographyPolicy.visibleCredits(credits, category: .series, order: .credits,
                                                text: "ETOILE").map(\.id) == [tv.id])
        #expect(FilmographyPolicy.visibleCredits(credits, category: .all, order: .credits, text: "absent").isEmpty)
        #expect(FilmographyPolicy.visibleCredits(credits, category: .all, order: .credits, text: " ") == credits)
    }

    @Test func newestPlacesUnknownDatesLastAndTitleUsesNaturalOrder() {
        let credits = [earlier, tv, unknown, film]
        #expect(FilmographyPolicy.visibleCredits(credits, category: .all, order: .newest, text: "") == [tv, film, earlier, unknown])
        #expect(FilmographyPolicy.visibleCredits(credits, category: .movie, order: .title, text: "") == [unknown, earlier, film])
    }

    @Test func originalTitleQueriesStillRespectCategoryAndReleaseYear() {
        var remake = earlier
        var localized = film
        var spinOff = tv
        localized.catalogOriginalTitle = "白い灯台"
        remake.catalogOriginalTitle = "白い灯台"
        spinOff.catalogOriginalTitle = "白い灯台"
        let credits = [remake, spinOff, localized]
        #expect(FilmographyPolicy.visibleCredits(credits, category: .movie, order: .newest,
                                                text: "白い灯台 ２０２３") == [localized])
        #expect(FilmographyPolicy.visibleCredits(credits, category: .series, order: .title,
                                                text: "白い灯台 2023") == [spinOff])
        #expect(FilmographyPolicy.visibleCredits(credits, category: .all, order: .title,
                                                text: "etoile 白い灯台").isEmpty)
        #expect(FilmographyPolicy.visibleCredits(credits, category: .movie, order: .title,
                                                text: "l'etoile 2023") == [localized])
    }
}

@Suite("Title cast and exact person filmography")
struct TitlePeopleTests {
    @Test func castDecodingPreservesBillingAndSkipsInvalidRowsWithoutConflatingNames() throws {
        let result = try decodeCast("""
        {"cast":[
          {"id":12,"name":"Alex Rivera","character":"Second Officer","order":2},
          {"id":9,"name":" Alex Rivera ","character":" Pilot ","profile_path":"/pilot.jpg","order":0},
          {"id":"bad","name":"Malformed"},
          {"id":9,"name":"Alex Rivera","order":3},
          {"id":0,"name":"Invalid"},
          {"id":11,"name":" "},
          {"id":22,"name":"Shore Guide","profile_path":"https://unapproved.example/a.jpg"}
        ]}
        """)
        #expect(result.map(\.id) == [9, 12, 22])
        #expect(result.map(\.name) == ["Alex Rivera", "Alex Rivera", "Shore Guide"])
        #expect(result[0].character == "Pilot")
        #expect(result[0].profileURL?.absoluteString == "https://image.tmdb.org/t/p/w185/pilot.jpg")
        #expect(result[2].profileURL == nil)
    }

    @Test func castPageLimitsAndGenuineEmptyDoNotInventPeople() throws {
        let rows = (1...200).map { #"{"id":\#($0),"name":"Actor \#($0)"}"# }.joined(separator: ",")
        #expect(try decodeCast("{\"cast\":[\(rows)]}").map(\.id) == Array(1...24))
        #expect(try decodeCast(#"{"cast":[]}"#).isEmpty)
        #expect(throws: DecodingError.self) { try decodeCast(#"{"cast":{}}"#) }
    }

    @Test func filmographyUsesTypedTitleIDsAcrossCastAndCrew() throws {
        let response = try decoder().decode(TMDBPersonCombinedCreditsResponse.self, from: Data(Self.credits.utf8))
        #expect(response.filmography.map(\.id) == ["series-tmdb-17", "movie-tmdb-17", "movie-tmdb-23"])
        #expect(response.filmography.map(\.title) == ["On the Shore", "The Navigator", "Before Dawn"])
        #expect(response.filmography.allSatisfy { $0.imdbRating == nil })
    }

    @Test func filmographyKeepsOriginalTitleAndFillsOnlyExactCreditGaps() throws {
        let json = """
        {"cast":[
          {"id":17,"media_type":"movie","title":"The White Lighthouse","release_date":"2023-01-01",
           "poster_path":"https://unapproved.example/p.jpg","backdrop_path":"/keep.jpg"},
          {"id":17,"media_type":"tv","name":"Harbor Watch","original_name":"港の見張り","original_title":"Wrong film",
           "first_air_date":"1999-07-01","release_date":"2023-01-01","poster_path":"/series.jpg"},
          {"id":31,"media_type":"tv","original_name":"夜の港","release_date":"2022-01-01"},
          {"id":32,"media_type":"movie","title":"Keep This Film","original_title":["invalid"]},
          {"id":33,"media_type":"movie","title":"Keep This Too","original_title":"https://unapproved.example/"}
        ],"crew":[
          {"id":17,"media_type":"movie","title":"Alternate Display","original_title":"白い灯台","original_name":"Wrong show",
           "release_date":"2020-03-01","poster_path":"/movie.jpg","backdrop_path":"/replace.jpg"}
        ]}
        """
        let response = try decoder().decode(TMDBPersonCombinedCreditsResponse.self, from: Data(json.utf8))
        let titles = response.filmography
        #expect(titles.count == 5)
        let movie = try #require(titles.first { $0.id == "movie-tmdb-17" })
        #expect(movie.title == "The White Lighthouse" && movie.catalogOriginalTitle == "白い灯台")
        #expect(movie.year == 2023 && movie.posterPath == "/movie.jpg" && movie.backdropPath == "/keep.jpg")
        let series = try #require(titles.first { $0.id == "series-tmdb-17" })
        #expect(series.catalogOriginalTitle == "港の見張り" && series.year == 1999 && series.posterPath == "/series.jpg")
        let originalOnly = try #require(titles.first { $0.id == "series-tmdb-31" })
        #expect(originalOnly.title == "夜の港" && originalOnly.catalogOriginalTitle == nil && originalOnly.year == nil)
        #expect(titles.first { $0.id == "movie-tmdb-32" }?.title == "Keep This Film")
        #expect(titles.first { $0.id == "movie-tmdb-33" }?.catalogOriginalTitle == nil)
        #expect(FilmographyPolicy.visibleCredits(titles, category: .all, order: .title,
                                                text: "白い灯台 2023").map(\.id) == ["movie-tmdb-17"])
    }

    @Test func providerUsesExactPersonIDAndSeparatesMovieSeriesAndPersonCacheKeys() async throws {
        let requests = Requests()
        let session = URLProtocolHarness.makeSession { request in
            let path = try #require(request.url?.path)
            requests.record(path)
            let body: String
            switch path {
            case "/3/movie/17/credits":
                body = #"{"cast":[{"id":17,"name":"Alex Rivera"}]}"#
            case "/3/tv/17/credits":
                body = #"{"cast":[{"id":18,"name":"Alex Rivera"}]}"#
            case "/3/person/17/combined_credits":
                body = Self.credits
            case "/3/person/18/combined_credits":
                body = #"{"cast":[{"id":21,"media_type":"movie","title":"A Different Person"}]}"#
            default:
                Issue.record("Unexpected credits request: \(path)")
                throw URLError(.badURL)
            }
            return try Self.response(request: request, body: body)
        }
        let tmdb = TMDBService(apiKey: "fixture", session: session)
        let composite = CompositeMetadataProvider(omdbProvider: OMDbService(apiKey: "unused-fixture"), tmdbProvider: tmdb)
        let provider: any MetadataProvider = CachingMetadataProvider(
            wrapping: composite, configuration: MetadataProviderConfiguration(tmdbApiKey: "fixture"),
            cache: MetadataResponseCache()
        )
        #expect(provider.supportsTitlePeople)
        let movie = try await provider.getTitleCast(tmdbId: 17, type: .movie)
        let series = try await provider.getTitleCast(tmdbId: 17, type: .series)
        #expect(movie.first?.name == series.first?.name)
        #expect(movie.map(\.id) == [17])
        #expect(series.map(\.id) == [18])
        #expect(try await provider.getTitleCast(tmdbId: 17, type: .movie) == movie)
        let credits = try await provider.getPersonFilmography(tmdbId: 17)
        #expect(credits.map(\.tmdbId) == [17, 17, 23])
        #expect(credits.first?.catalogOriginalTitle == "浜辺にて")
        #expect(try await provider.getPersonFilmography(tmdbId: 17) == credits)
        #expect(try await provider.getPersonFilmography(tmdbId: 18).map(\.title) == ["A Different Person"])
        #expect(try await provider.getPersonFilmography(tmdbId: 18).count == 1)
        #expect(requests.paths == ["/3/movie/17/credits", "/3/tv/17/credits",
                                   "/3/person/17/combined_credits", "/3/person/18/combined_credits"])
    }

    @Test func failedCastIsNotCachedAsAnEmptyOrSuccessfulResponse() async throws {
        let requests = Requests()
        let session = URLProtocolHarness.makeSession { request in
            let count = requests.record(try #require(request.url?.path))
            return try Self.response(request: request, body: #"{"cast":[]}"#, status: count == 1 ? 500 : 200)
        }
        let provider = CachingMetadataProvider(
            wrapping: TMDBService(apiKey: "fixture", session: session),
            configuration: MetadataProviderConfiguration(tmdbApiKey: "fixture"),
            cache: MetadataResponseCache()
        )
        await #expect(throws: TMDBError.self) { try await provider.getTitleCast(tmdbId: 17, type: .movie) }
        #expect(try await provider.getTitleCast(tmdbId: 17, type: .movie).isEmpty)
        #expect(requests.paths == ["/3/movie/17/credits", "/3/movie/17/credits"])
    }

    @Test func personSearchPreservesTypedAliasesAndKeepsUntypedKnownForFallback() async throws {
        let requests = Requests()
        let session = URLProtocolHarness.makeSession { request in
            let path = try #require(request.url?.path)
            requests.record(path)
            switch path {
            case "/3/search/person":
                return try Self.response(request: request, body: """
                {"results":[{"id":17,"name":"Alex Rivera"},{"id":18,"name":"Alex Rivera","known_for":[
                    {"id":81,"title":"Fallback film","release_date":"2015-03-03"},
                    {"id":82,"media_type":"person","name":"Not a title"},
                    {"id":0,"title":"Invalid identifier"}
                ]}]}
                """)
            case "/3/person/17/combined_credits":
                return try Self.response(request: request, body: Self.credits)
            case "/3/person/18/combined_credits":
                return try Self.response(request: request, body: "{}", status: 404)
            default:
                Issue.record("Unexpected person search request: \(path)")
                throw URLError(.badURL)
            }
        }
        let provider = TMDBService(apiKey: "fixture", session: session)
        let result = try await provider.searchPersonCredits(query: "Alex Rivera", type: nil)
        #expect(result.items.map(\.id) == ["series-tmdb-17", "movie-tmdb-17", "movie-tmdb-81", "movie-tmdb-23"])
        #expect(result.items.first?.catalogOriginalTitle == "浜辺にて")
        #expect(requests.paths == ["/3/search/person", "/3/person/17/combined_credits", "/3/person/18/combined_credits"])
    }

    @Test func unsupportedProviderAndNonPositiveIdentityCannotStartLookup() async {
        let session = URLProtocolHarness.makeSession { _ in
            Issue.record("No provider request is allowed")
            throw URLError(.badURL)
        }
        let tmdb = TMDBService(apiKey: "fixture", session: session)
        let omdb = OMDbService(apiKey: "fixture", session: session)
        #expect(!omdb.supportsTitlePeople)
        await #expect(throws: MetadataProviderError.self) { try await omdb.getTitleCast(tmdbId: 42, type: .movie) }
        await #expect(throws: TMDBError.self) { try await tmdb.getTitleCast(tmdbId: 0, type: .movie) }
        await #expect(throws: TMDBError.self) { try await tmdb.getPersonFilmography(tmdbId: -1) }
    }

    private static let credits = """
    {"cast":[
       {"id":17,"media_type":"movie","title":"The Navigator","release_date":"2021-04-08"},
       {"id":17,"media_type":"tv","name":"On the Shore","original_name":"浜辺にて","first_air_date":"2023-02-02"},
       {"id":"invalid","media_type":"tv","name":"Malformed"},
       {"id":0,"media_type":"movie","title":"Invalid ID"},
       {"id":28,"media_type":"person","name":"Not a title"},
       {"id":29,"media_type":"movie","title":" "}
    ],"crew":[
       {"id":17,"media_type":"movie","title":"The Navigator","job":"Writer"},
       {"id":23,"media_type":"movie","title":"Before Dawn","release_date":"2010-01-01","job":"Director"}
    ]}
    """

    private func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }

    private func decodeCast(_ json: String) throws -> [TitleCastMember] {
        try decoder().decode(TMDBTitleCastResponse.self, from: Data(json.utf8)).cast
    }

    private static func response(request: URLRequest, body: String, status: Int = 200) throws -> (HTTPURLResponse, Data) {
        let url = try #require(request.url)
        return (try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                             headerFields: ["Content-Type": "application/json"])), Data(body.utf8))
    }

    private final class Requests: @unchecked Sendable {
        private let lock = NSLock()
        private var storedPaths: [String] = []

        var paths: [String] { lock.withLock { storedPaths } }

        @discardableResult
        func record(_ path: String) -> Int {
            lock.withLock {
                storedPaths.append(path)
                return storedPaths.count
            }
        }
    }
}
