import Foundation
import Testing
@testable import VPStudio

@Suite("OMDbService")
struct OMDbServiceTests {
    @Test
    func diskCachePruningRejectsExpiredAndOversizedEntriesAndBoundsAggregateBytes() {
        let now = Date()
        #expect(!OMDbDiskCachePruningPolicy.shouldRemoveFile(
            fileSize: 4_096,
            modificationDate: now.addingTimeInterval(-60),
            now: now
        ))
        #expect(OMDbDiskCachePruningPolicy.shouldRemoveFile(
            fileSize: OMDbDiskCachePruningPolicy.maximumEntryBytes + 1,
            modificationDate: now,
            now: now
        ))
        #expect(OMDbDiskCachePruningPolicy.shouldRemoveFile(
            fileSize: 4_096,
            modificationDate: now.addingTimeInterval(-OMDbDiskCachePruningPolicy.ttl),
            now: now
        ))

        let oversizedPopulation = Array(
            repeating: 1_500_000,
            count: 600
        )
        let victims = OMDbDiskCachePruningPolicy.oldestVictimCount(
            fileSizes: oversizedPopulation
        )
        let survivors = oversizedPopulation.dropFirst(victims)
        #expect(survivors.count <= OMDbDiskCachePruningPolicy.entryLimit)
        #expect(survivors.reduce(0, +) <= OMDbDiskCachePruningPolicy.maximumTotalBytes)
    }

    @Test
    func sharedResponseStoreBoundsAggregateMemoryAndEvictsLeastRecentlyUsed() async throws {
        let counter = OMDbResponseStoreFetchCounter()
        let store = OMDbSharedResponseStore(
            directoryURL: URL(fileURLWithPath: "/dev/null/omdb-cache-disabled", isDirectory: true),
            entryLimit: 8,
            maximumMemoryBytes: 10
        )

        _ = try await store.data(for: "a") {
            await counter.fetched(Data("123456".utf8))
        }
        _ = try await store.data(for: "b") {
            await counter.fetched(Data("abcdef".utf8))
        }
        _ = try await store.data(for: "b") {
            await counter.fetched(Data("unexpected".utf8))
        }
        _ = try await store.data(for: "a") {
            await counter.fetched(Data("123456".utf8))
        }

        #expect(await store.retainedMemoryBytes <= 10)
        #expect(await store.memoryEntryCount == 1)
        #expect(await counter.count == 3)
    }

    @Test
    func sharedResponseStorePersistsDecodableProjectionWithoutReflectedCredentials() async throws {
        struct CachedTitle: Decodable {
            let title: String
            let imdbID: String
            let response: String

            enum CodingKeys: String, CodingKey {
                case title = "Title"
                case imdbID
                case response = "Response"
            }
        }

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("vpstudio-omdb-projection-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let apiKey = "secret-reflected-key"
        let requestURL = "https://www.omdbapi.com/?i=tt1160419&apikey=\(apiKey)"
        let payload = Data("""
        {
          "Title": "Dune",
          "imdbID": "tt1160419",
          "Type": "movie",
          "Response": "True",
          "EchoKey": "\(apiKey)",
          "EchoRequest": "\(requestURL)",
          "\(apiKey)": "reflected-key-name"
        }
        """.utf8)
        let projection = OMDbDiskCacheProjection(apiKey: apiKey, requestURL: requestURL)
        let counter = OMDbResponseStoreFetchCounter()
        let firstStore = OMDbSharedResponseStore(directoryURL: directory)

        let first = try await firstStore.data(
            for: "detail-tt1160419",
            persistenceProjection: projection
        ) {
            await counter.fetched(payload)
        }
        #expect(String(decoding: first, as: UTF8.self).contains(apiKey))

        let relaunchedStore = OMDbSharedResponseStore(directoryURL: directory)
        let persisted = try await relaunchedStore.data(for: "detail-tt1160419") {
            await counter.fetched(Data("unexpected-refetch".utf8))
        }
        let persistedString = String(decoding: persisted, as: UTF8.self)
        let decoded = try JSONDecoder().decode(CachedTitle.self, from: persisted)

        #expect(!persistedString.contains(apiKey))
        #expect(!persistedString.contains(requestURL))
        #expect(decoded.title == "Dune")
        #expect(decoded.imdbID == "tt1160419")
        #expect(decoded.response == "True")
        #expect(await counter.count == 1)
    }

    @Test
    func requestIdentityCannotAliasLiteralQueryDelimitersWithTypedParameters() async throws {
        var firstInsertionOrder: [String: String] = [:]
        firstInsertionOrder["s"] = "Dune"
        firstInsertionOrder["page"] = "1"
        var secondInsertionOrder: [String: String] = [:]
        secondInsertionOrder["page"] = "1"
        secondInsertionOrder["s"] = "Dune"
        #expect(
            OMDbRequestIdentityPolicy.cacheKey(for: firstInsertionOrder)
                == OMDbRequestIdentityPolicy.cacheKey(for: secondInsertionOrder)
        )

        let literal = ["page": "1", "s": "x&type=movie"]
        let filtered = ["page": "1", "s": "x", "type": "movie"]
        #expect(OMDbRequestIdentityPolicy.cacheKey(for: literal) != OMDbRequestIdentityPolicy.cacheKey(for: filtered))

        // Swift considers these canonically equivalent even though their UTF-8
        // bytes (and therefore percent-encoded request URLs) are different.
        let combiningAcuteThenDot = "a\u{0301}\u{0323}"
        let combiningDotThenAcute = "a\u{0323}\u{0301}"
        #expect(combiningAcuteThenDot == combiningDotThenAcute)
        #expect(Array(combiningAcuteThenDot.utf8) != Array(combiningDotThenAcute.utf8))
        #expect(
            OMDbRequestIdentityPolicy.cacheKey(for: ["s": combiningAcuteThenDot])
                != OMDbRequestIdentityPolicy.cacheKey(for: ["s": combiningDotThenAcute])
        )

        let capture = RequestCapture()
        let session = URLProtocolHarness.makeSession { request in
            let attempt = capture.record(request)
            let url = try Self.require(request.url)
            let isLiteral = Self.queryValue("s", in: url) == "x&type=movie"
            return try Self.jsonResponse(
                for: request,
                body: """
                {
                  "Search": [{
                    "Title": "\(isLiteral ? "Literal" : "Filtered")",
                    "Year": "2024",
                    "imdbID": "\(isLiteral ? "tt1000001" : "tt1000002")",
                    "Type": "movie"
                  }],
                  "totalResults": "1",
                  "Response": "True",
                  "Attempt": "\(attempt)"
                }
                """
            )
        }
        let service = OMDbService(
            apiKey: "test-key",
            session: session,
            requestGate: OMDbRequestGate(limit: 1)
        )

        let first = try await service.search(query: "x&type=movie", type: nil, page: 1)
        let second = try await service.search(query: "x", type: .movie, page: 1)

        #expect(first.items.first?.id == "movie-omdb-tt1000001")
        #expect(second.items.first?.id == "movie-omdb-tt1000002")
        #expect(capture.urls().count == 2)
    }

    @Test
    func singleFlightKeepsSharedFetchAliveUntilLastWaiterAndWarmsBeforeResume() async throws {
        let singleFlight = OMDbResponseSingleFlight()
        let controlled = OMDbSingleFlightControlledFetch()
        let warmed = OMDbResponseStoreFetchCounter()

        let first = Task {
            try await singleFlight.value(
                for: "shared",
                operation: { try await controlled.fetch() },
                didSucceed: { data in _ = await warmed.fetched(data) }
            )
        }
        let second = Task {
            try await singleFlight.value(
                for: "shared",
                operation: { try await controlled.fetch() },
                didSucceed: { data in _ = await warmed.fetched(data) }
            )
        }

        let deadline = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < deadline {
            if await singleFlight.waiterCount(for: "shared") == 2,
               await controlled.startCount == 1 {
                break
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await singleFlight.waiterCount(for: "shared") == 2)
        #expect(await controlled.startCount == 1)

        first.cancel()
        await #expect(throws: CancellationError.self) { _ = try await first.value }
        #expect(await controlled.cancellationCount == 0)

        await controlled.succeed(Data("shared-result".utf8))
        let secondValue = try await second.value
        #expect(secondValue == Data("shared-result".utf8))
        #expect(await warmed.count == 1)
        #expect(await controlled.cancellationCount == 0)
    }

    @Test
    func singleFlightCancelsUnderlyingFetchWhenFinalWaiterLeaves() async throws {
        let singleFlight = OMDbResponseSingleFlight()
        let controlled = OMDbSingleFlightControlledFetch()
        let waiter = Task {
            try await singleFlight.value(
                for: "last",
                operation: { try await controlled.fetch() }
            )
        }

        let startDeadline = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < startDeadline {
            if await singleFlight.waiterCount(for: "last") == 1,
               await controlled.startCount == 1 {
                break
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        waiter.cancel()
        await #expect(throws: CancellationError.self) { _ = try await waiter.value }

        let cancellationDeadline = ContinuousClock.now + .seconds(2)
        while await controlled.cancellationCount < 1, ContinuousClock.now < cancellationDeadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await controlled.cancellationCount == 1)
        #expect(await singleFlight.waiterCount(for: "last") == 0)
    }

    @Test
    func titleLookupPolicyFormatsAndParsesTitleYearLookupsForOMDb() throws {
        let lookupID = OMDbTitleLookupPolicy.lookupID(title: " Dune ", year: 2021)
        let parsed = try Self.require(OMDbTitleLookupPolicy.titleLookup(from: lookupID))

        #expect(lookupID == "Dune (2021)")
        #expect(parsed.title == "Dune")
        #expect(parsed.year == 2021)
        #expect(OMDbTitleLookupPolicy.lookupID(title: "Dune", year: 999) == "Dune")
        #expect(OMDbTitleLookupPolicy.lookupID(title: "Dune", year: 10_000) == "Dune")
        #expect(OMDbTitleLookupPolicy.lookupID(title: "Doctor Who (2005)", year: 1963) == "Doctor Who (2005)")
        #expect(OMDbTitleLookupPolicy.titleLookup(from: "Doctor Who (2005)")?.title == "Doctor Who")
        #expect(OMDbTitleLookupPolicy.titleLookup(from: "Doctor Who (2005)")?.year == 2005)
    }

    @Test
    func searchUsesOMDbKeyAndReturnsIMDbBackedPreviews() async throws {
        let capture = RequestCapture()
        let session = URLProtocolHarness.makeSession { request in
            capture.record(request)
            return try Self.jsonResponse(
                for: request,
                body: """
                {
                  "Search": [
                    {
                      "Title": "Dune",
                      "Year": "2021",
                      "imdbID": "tt1160419",
                      "Type": "movie",
                      "Poster": "https://m.media-amazon.com/images/M/dune.jpg"
                    }
                  ],
                  "totalResults": "1",
                  "Response": "True"
                }
                """
            )
        }
        let service = OMDbService(apiKey: "  test-key  ", session: session)

        let result = try await service.search(query: "Dune", type: .movie, page: 1)
        let requestURL = try Self.require(capture.firstURL())
        let preview = try Self.require(result.items.first)

        #expect(Self.queryValue("apikey", in: requestURL) == "test-key")
        #expect(Self.queryValue("s", in: requestURL) == "Dune")
        #expect(Self.queryValue("type", in: requestURL) == "movie")
        #expect(preview.id == "movie-omdb-tt1160419")
        #expect(preview.tmdbId == nil)
        #expect(preview.posterPath == "https://m.media-amazon.com/images/M/dune.jpg")
    }

    @Test
    func searchReturnsImmediatelyWithoutPerResultDetailFanOut() async throws {
        let capture = RequestCapture()
        let session = URLProtocolHarness.makeSession { request in
            capture.record(request)
            let url = try Self.require(request.url)
            if Self.queryValue("s", in: url) == "Dune" {
                return try Self.jsonResponse(
                    for: request,
                    body: """
                    {
                      "Search": [
                        {
                          "Title": "Dune",
                          "Year": "2021",
                          "imdbID": "tt1160419",
                          "Type": "movie",
                          "Poster": "https://m.media-amazon.com/images/M/dune-search.jpg"
                        },
                        {
                          "Title": "Dune: Part Two",
                          "Year": "2024",
                          "imdbID": "tt15239678",
                          "Type": "movie",
                          "Poster": "https://m.media-amazon.com/images/M/dune-two-search.jpg"
                        }
                      ],
                      "totalResults": "2",
                      "Response": "True"
                    }
                    """
                )
            }

            switch Self.queryValue("i", in: url) {
            case "tt1160419":
                return try Self.jsonResponse(
                    for: request,
                    body: """
                    {
                      "Title": "Dune",
                      "Year": "2021",
                      "Rated": "PG-13",
                      "Runtime": "155 min",
                      "Genre": "Adventure, Drama, Sci-Fi",
                      "Plot": "A noble family becomes embroiled in a war for control over the galaxy.",
                      "Poster": "https://m.media-amazon.com/images/M/dune-detail.jpg",
                      "imdbRating": "8.0",
                      "imdbID": "tt1160419",
                      "Type": "movie",
                      "Response": "True"
                    }
                    """
                )
            case "tt15239678":
                return try Self.jsonResponse(
                    for: request,
                    body: """
                    {
                      "Title": "Dune: Part Two",
                      "Year": "2024",
                      "Rated": "PG-13",
                      "Runtime": "166 min",
                      "Genre": "Adventure, Drama, Sci-Fi",
                      "Plot": "Paul Atreides unites with Chani and the Fremen.",
                      "Poster": "https://m.media-amazon.com/images/M/dune-two-detail.jpg",
                      "imdbRating": "8.5",
                      "imdbID": "tt15239678",
                      "Type": "movie",
                      "Response": "True"
                    }
                    """
                )
            default:
                return try Self.jsonResponse(
                    for: request,
                    body: """
                    {
                      "Response": "False",
                      "Error": "Title not found!"
                    }
                    """
                )
            }
        }
        let service = OMDbService(apiKey: "test-key", session: session)

        let result = try await service.search(query: "Dune", type: .movie, page: 1)

        #expect(result.items.map(\.id) == ["movie-omdb-tt1160419", "movie-omdb-tt15239678"])
        #expect(result.items.map(\.imdbRating) == [nil, nil])
        #expect(result.items.map(\.posterPath) == [
            "https://m.media-amazon.com/images/M/dune-search.jpg",
            "https://m.media-amazon.com/images/M/dune-two-search.jpg"
        ])
        #expect(capture.urls().count == 1)
    }

    @Test
    func curatedBrowseHydratesOneVisiblePrefixAndRetainsTheCompleteBundledRow() async throws {
        let capture = RequestCapture()
        let session = URLProtocolHarness.makeSession { request in
            capture.record(request)
            let url = try Self.require(request.url)
            let imdbID = try Self.require(Self.queryValue("i", in: url))
            return try Self.jsonResponse(
                for: request,
                body: """
                {
                  "Title": "Live \(imdbID)",
                  "Year": "2026",
                  "Runtime": "100 min",
                  "Genre": "Drama",
                  "Plot": "Fresh OMDb metadata.",
                  "Poster": "https://m.media-amazon.com/images/M/\(imdbID).jpg",
                  "imdbRating": "8.4",
                  "imdbID": "\(imdbID)",
                  "Type": "movie",
                  "Response": "True"
                }
                """
            )
        }
        let service = OMDbService(apiKey: "test-key", session: session)
        let seed = BundledDiscoverSnapshot.current.trendingMovies

        let first = try await service.getTrending(type: .movie, timeWindow: .week, page: 1)
        let second = try await service.getTrending(type: .movie, timeWindow: .week, page: 1)

        let expectedHydratedIDs = seed
            .prefix(OMDbCuratedHydrationPolicy.maximumVisiblePrefix)
            .compactMap { IMDbIdentifierPolicy.appScopedID(in: $0.id) }
        let requestedIDs = capture.urls().compactMap { Self.queryValue("i", in: $0) }
        #expect(OMDbCuratedHydrationPolicy.prefixCount(for: seed.count) == 4)
        #expect(requestedIDs.count == OMDbCuratedHydrationPolicy.maximumVisiblePrefix)
        #expect(Set(requestedIDs) == Set(expectedHydratedIDs))
        #expect(first.items.count == seed.count)
        #expect(first.items.prefix(4).allSatisfy { $0.title.hasPrefix("Live tt") })
        #expect(
            Array(first.items.prefix(4)).map(\.backdropPath)
                == Array(seed.prefix(4)).map(\.backdropPath)
        )
        #expect(Array(first.items.dropFirst(4)) == Array(seed.dropFirst(4)))
        #expect(second.items == first.items)
    }

    @Test
    func detailThenSeasonsReusesTheCanonicalFullPlotResponse() async throws {
        let capture = RequestCapture()
        let session = URLProtocolHarness.makeSession { request in
            capture.record(request)
            return try Self.jsonResponse(
                for: request,
                body: """
                {
                  "Title": "Example Show",
                  "Year": "2024",
                  "Runtime": "50 min",
                  "Genre": "Drama",
                  "Plot": "A complete plot used by both detail and seasons.",
                  "Poster": "https://m.media-amazon.com/images/M/example-show.jpg",
                  "imdbRating": "8.2",
                  "imdbID": "tt7654321",
                  "Type": "series",
                  "totalSeasons": "3",
                  "Response": "True"
                }
                """
            )
        }
        let service = OMDbService(apiKey: "test-key", session: session)

        let detail = try await service.getDetail(id: "series-omdb-tt7654321", type: .series)
        let seasons = try await service.getSeasons(id: detail.id, type: .series)
        let requestURLs = capture.urls()

        #expect(detail.id == "series-omdb-tt7654321")
        #expect(seasons.map(\.seasonNumber) == [1, 2, 3])
        #expect(requestURLs.count == 1)
        #expect(Self.queryValue("i", in: try Self.require(requestURLs.first)) == "tt7654321")
        #expect(Self.queryValue("plot", in: try Self.require(requestURLs.first)) == "full")
    }

    @Test
    func searchEnrichmentUsesPaidOMDbArtworkPlan() async throws {
        let session = URLProtocolHarness.makeSession { request in
            let url = try Self.require(request.url)
            if Self.queryValue("s", in: url) == "paid artwork" {
                return try Self.jsonResponse(
                    for: request,
                    body: """
                    {
                      "Search": [
                        {
                          "Title": "Paid Artwork",
                          "Year": "2024",
                          "imdbID": "tt5555560",
                          "Type": "movie",
                          "Poster": "N/A"
                        }
                      ],
                      "totalResults": "1",
                      "Response": "True"
                    }
                    """
                )
            }

            return try Self.jsonResponse(
                for: request,
                body: """
                {
                  "Title": "Paid Artwork",
                  "Year": "2024",
                  "Runtime": "101 min",
                  "Poster": "N/A",
                  "Backdrop": "https://img.omdbapi.com/?i=tt5555560&h=720",
                  "imdbRating": "6.5",
                  "imdbID": "tt5555560",
                  "Type": "movie",
                  "Response": "True"
                }
                """
            )
        }
        let freeService = OMDbService(apiKey: "test-key", session: session)
        let paidService = OMDbService(apiKey: "test-key", includesPaidArtwork: true, session: session)

        let freeResult = try await freeService.search(query: "paid artwork", type: .movie, page: 1)
        let paidResult = try await paidService.search(query: "paid artwork", type: .movie, page: 1)

        #expect(freeResult.items.first?.backdropPath == nil)
        #expect(paidResult.items.first?.backdropPath == nil)
    }

    @Test
    func detailRejectsMalformedAndOutOfRangeOMDbRatings() async throws {
        let session = URLProtocolHarness.makeSession { request in
            let url = try Self.require(request.url)
            let rating: String
            switch Self.queryValue("i", in: url) {
            case "tt0000001":
                rating = "8.7"
            case "tt0000002":
                rating = "inf"
            case "tt0000003":
                rating = "12"
            case "tt0000004":
                rating = "8e0"
            default:
                rating = "N/A"
            }
            return try Self.jsonResponse(
                for: request,
                body: """
                {
                  "Title": "Rating Fixture",
                  "Year": "2024",
                  "Runtime": "90 min",
                  "Genre": "Drama",
                  "Plot": "Rating fixture.",
                  "Poster": "N/A",
                  "imdbRating": "\(rating)",
                  "imdbID": "\(Self.queryValue("i", in: url) ?? "tt0000000")",
                  "Type": "movie",
                  "Response": "True"
                }
                """
            )
        }
        let service = OMDbService(apiKey: "test-key", session: session)

        let valid = try await service.getDetail(id: "tt0000001", type: .movie)
        let infinity = try await service.getDetail(id: "tt0000002", type: .movie)
        let outOfRange = try await service.getDetail(id: "tt0000003", type: .movie)
        let scientific = try await service.getDetail(id: "tt0000004", type: .movie)

        #expect(valid.imdbRating == 8.7)
        #expect(infinity.imdbRating == nil)
        #expect(outOfRange.imdbRating == nil)
        #expect(scientific.imdbRating == nil)
    }

    @Test
    func detailPropagatesInvalidOMDbAPIKeyForSettingsValidation() async throws {
        let session = URLProtocolHarness.makeSession { request in
            try Self.jsonResponse(
                for: request,
                body: """
                {
                  "Response": "False",
                  "Error": "Invalid API key!"
                }
                """
            )
        }
        let service = OMDbService(apiKey: "bad-key", session: session)

        await #expect(throws: OMDbError.unauthorized) {
            _ = try await service.getDetail(id: MetadataSettingsPolicy.validationProbeIMDbID, type: .movie)
        }
    }

    @Test
    func apiErrorsRedactSecretBearingURLsAndAssignments() async throws {
        let apiKeyName = "api" + "key"
        let clientSecretName = "client" + "Secret"
        let snakeAPIKeyName = "api" + "_key"
        let passwordName = "pass" + "word"
        let bearerPrefix = "Authorization: " + "Bearer "
        let session = URLProtocolHarness.makeSession { request in
            try Self.jsonResponse(
                for: request,
                body: """
                {
                  "Response": "False",
                  "Error": "Proxy failed https://www.omdbapi.com/?i=tt1234567&\(apiKeyName)=secret-key&token=abcdefghijklmnop&\(clientSecretName)=client-secret&secret=bare-secret&x-amz-signature=aws-secret and \(snakeAPIKeyName)=plain-secret \(passwordName)=password-secret jwt=jwt-secret idToken=id-secret \(bearerPrefix)bearer-secret"
                }
                """
            )
        }
        let service = OMDbService(apiKey: "test-key", session: session)

        do {
            _ = try await service.getDetail(id: "tt1234567", type: .movie)
            Issue.record("Expected OMDbError.apiError")
        } catch OMDbError.apiError(let message) {
            #expect(message.contains("\(apiKeyName)=REDACTED"))
            #expect(message.contains("token=REDACTED"))
            #expect(message.contains("\(clientSecretName)=REDACTED"))
            #expect(message.contains("secret=REDACTED"))
            #expect(message.contains("x-amz-signature=REDACTED"))
            #expect(message.contains("\(snakeAPIKeyName)=REDACTED"))
            #expect(message.contains("\(passwordName)=REDACTED"))
            #expect(message.contains("jwt=REDACTED"))
            #expect(message.contains("idToken=REDACTED"))
            #expect(message.contains("Bearer REDACTED"))
            #expect(!message.contains("secret-key"))
            #expect(!message.contains("abcdefghijklmnop"))
            #expect(!message.contains("client-secret"))
            #expect(!message.contains("bare-secret"))
            #expect(!message.contains("aws-secret"))
            #expect(!message.contains("plain-secret"))
            #expect(!message.contains("password-secret"))
            #expect(!message.contains("jwt-secret"))
            #expect(!message.contains("id-secret"))
            #expect(!message.contains("bearer-secret"))
        } catch {
            Issue.record("Expected OMDbError.apiError, got \(error)")
        }
    }

    @Test
    func httpErrorsRedactSecretBearingResponseBodies() async throws {
        let apiKeyName = "api" + "key"
        let session = URLProtocolHarness.makeSession { request in
            try Self.jsonResponse(
                for: request,
                statusCode: 503,
                body: """
                {"error":"failed https://www.omdbapi.com/?\(apiKeyName)=secret-key&signature=signature-secret&refreshToken=refresh-secret&api-key=hyphen-key token=standalone-secret pass=pass-secret session=session-secret sid=sid-secret"}
                """
            )
        }
        let service = OMDbService(apiKey: "test-key", session: session)

        do {
            _ = try await service.search(query: "Dune", type: .movie)
            Issue.record("Expected OMDbError.httpError")
        } catch OMDbError.httpError(let status, let message) {
            #expect(status == 503)
            #expect(message.contains("\(apiKeyName)=REDACTED"))
            #expect(message.contains("signature=REDACTED"))
            #expect(message.contains("refreshToken=REDACTED"))
            #expect(message.contains("api-key=REDACTED"))
            #expect(message.contains("token=REDACTED"))
            #expect(message.contains("pass=REDACTED"))
            #expect(message.contains("session=REDACTED"))
            #expect(message.contains("sid=REDACTED"))
            #expect(!message.contains("secret-key"))
            #expect(!message.contains("signature-secret"))
            #expect(!message.contains("refresh-secret"))
            #expect(!message.contains("hyphen-key"))
            #expect(!message.contains("standalone-secret"))
            #expect(!message.contains("pass-secret"))
            #expect(!message.contains("session-secret"))
            #expect(!message.contains("sid-secret"))
        } catch {
            Issue.record("Expected OMDbError.httpError, got \(error)")
        }
    }

    @Test
    func requestGateAppliesOneCooldownToEveryConcurrentCaller() async throws {
        let gate = OMDbRequestGate(limit: 2)
        let clock = ContinuousClock()
        let startedAt = clock.now
        await gate.registerCooldown(.milliseconds(80))

        async let first = gate.withPermit { clock.now }
        async let second = gate.withPermit { clock.now }
        let (firstStart, secondStart) = try await (first, second)

        #expect(startedAt.duration(to: firstStart) >= .milliseconds(65))
        #expect(startedAt.duration(to: secondStart) >= .milliseconds(65))
    }

    @Test
    func retryAfterPolicyClampsHugeNumericValuesBeforeIntegerConversion() {
        #expect(OMDbRetryAfterPolicy.cooldown(from: "1e300") == .seconds(60))
        #expect(OMDbRetryAfterPolicy.cooldown(from: "inf") == .seconds(1))
    }

    @Test
    func retryAfterHeaderDelaysRetryOnTheSharedGate() async throws {
        let capture = RequestCapture()
        let session = URLProtocolHarness.makeSession { request in
            let attempt = capture.record(request)
            if attempt == 1 {
                return try Self.jsonResponse(
                    for: request,
                    statusCode: 429,
                    headers: ["Retry-After": "0.08"],
                    body: #"{"error":"slow down"}"#
                )
            }
            return try Self.jsonResponse(
                for: request,
                body: """
                {
                  "Title": "Cooldown",
                  "Year": "2024",
                  "imdbID": "tt1000100",
                  "Type": "movie",
                  "Response": "True"
                }
                """
            )
        }
        let service = OMDbService(
            apiKey: "test-key",
            session: session,
            requestGate: OMDbRequestGate(limit: 1)
        )

        let detail = try await service.getDetail(id: "tt1000100", type: .movie)
        let dates = capture.dates()

        #expect(detail.id == "movie-omdb-tt1000100")
        #expect(dates.count == 2)
        if dates.count == 2 {
            #expect(dates[1].timeIntervalSince(dates[0]) >= 0.065)
        }
    }

    @Test
    func discoverSortsEnrichedOMDbResultsByIMDbRating() async throws {
        let capture = RequestCapture()
        let session = URLProtocolHarness.makeSession { request in
            capture.record(request)
            let url = try Self.require(request.url)
            if Self.queryValue("s", in: url) == "drama" {
                return try Self.jsonResponse(
                    for: request,
                    body: """
                    {
                      "Search": [
                        {
                          "Title": "Lower Drama",
                          "Year": "2021",
                          "imdbID": "tt1111111",
                          "Type": "movie",
                          "Poster": "https://m.media-amazon.com/images/M/lower.jpg"
                        },
                        {
                          "Title": "Higher Drama",
                          "Year": "2022",
                          "imdbID": "tt2222222",
                          "Type": "movie",
                          "Poster": "https://m.media-amazon.com/images/M/higher.jpg"
                        }
                      ],
                      "totalResults": "2",
                      "Response": "True"
                    }
                    """
                )
            }

            switch Self.queryValue("i", in: url) {
            case "tt1111111":
                return try Self.jsonResponse(
                    for: request,
                    body: """
                    {
                      "Title": "Lower Drama",
                      "Year": "2021",
                      "Rated": "PG-13",
                      "Runtime": "100 min",
                      "Genre": "Drama",
                      "Plot": "A lower-rated drama.",
                      "Poster": "https://m.media-amazon.com/images/M/lower-detail.jpg",
                      "imdbRating": "6.7",
                      "imdbID": "tt1111111",
                      "Type": "movie",
                      "Response": "True"
                    }
                    """
                )
            case "tt2222222":
                return try Self.jsonResponse(
                    for: request,
                    body: """
                    {
                      "Title": "Higher Drama",
                      "Year": "2022",
                      "Rated": "PG-13",
                      "Runtime": "110 min",
                      "Genre": "Drama",
                      "Plot": "A higher-rated drama.",
                      "Poster": "https://m.media-amazon.com/images/M/higher-detail.jpg",
                      "imdbRating": "8.4",
                      "imdbID": "tt2222222",
                      "Type": "movie",
                      "Response": "True"
                    }
                    """
                )
            default:
                return try Self.jsonResponse(
                    for: request,
                    body: """
                    {
                      "Response": "False",
                      "Error": "Title not found!"
                    }
                    """
                )
            }
        }
        let service = OMDbService(apiKey: "test-key", session: session)
        let filters = DiscoverFilters(genreId: 18, minRating: 8.0, sortBy: .ratingDesc, page: 1)

        let result = try await service.discover(type: .movie, filters: filters)

        #expect(result.items.map(\.id) == ["movie-omdb-tt2222222"])
        #expect(result.items.map(\.imdbRating) == [8.4])
        #expect(Self.queryValue("s", in: try Self.require(capture.urls().first)) == "drama")
    }

    @Test
    func ratingDiscoverSurfacesEnrichmentFailureInsteadOfPublishingFalseEmptyPage() async throws {
        let capture = RequestCapture()
        let session = URLProtocolHarness.makeSession { request in
            capture.record(request)
            let url = try Self.require(request.url)
            if Self.queryValue("s", in: url) == "drama" {
                return try Self.jsonResponse(
                    for: request,
                    body: """
                    {
                      "Search": [{
                        "Title": "Potential Match",
                        "Year": "2024",
                        "imdbID": "tt1000200",
                        "Type": "movie"
                      }],
                      "totalResults": "1",
                      "Response": "True"
                    }
                    """
                )
            }
            return try Self.jsonResponse(
                for: request,
                statusCode: 429,
                headers: ["Retry-After": "0.01"],
                body: #"{"error":"rating temporarily unavailable"}"#
            )
        }
        let service = OMDbService(
            apiKey: "test-key",
            session: session,
            requestGate: OMDbRequestGate(limit: 1)
        )
        let filters = DiscoverFilters(genreId: 18, minRating: 8, sortBy: .ratingDesc, page: 1)

        do {
            _ = try await service.discover(type: .movie, filters: filters)
            Issue.record("A failed rating lookup must not become an empty successful page")
        } catch OMDbError.httpError(let status, _) {
            #expect(status == 429)
        } catch {
            Issue.record("Expected the terminal OMDb 429, got \(error)")
        }
        #expect(capture.urls().count == 4) // one search plus three bounded rating attempts
    }

    /// Dual-provider browse: TMDb owns the catalog because OMDb has no discovery
    /// endpoint, and OMDb is joined back in once per row for the IMDb rating badge
    /// (TMDb's `vote_average` is a different measure and is never used for it).
    ///
    /// The end-to-end budget must stay flat: exactly one TMDb page request plus one
    /// OMDb title+year lookup per row. In particular there is no OMDb `?s=` catalog
    /// search any more, and rows that arrive with both images trigger no legacy
    /// artwork fan-out at all.
    @Test
    func dualProviderRatingDiscoverHasDeterministicEndToEndRequestBudget() async throws {
        let omdbCapture = RequestCapture()
        let omdbSession = URLProtocolHarness.makeSession { request in
            omdbCapture.record(request)
            let url = try Self.require(request.url)
            let title = try Self.require(Self.queryValue("t", in: url))
            let values: (imdbID: String, year: String, rating: String)
            switch title {
            case "One": values = ("tt1000301", "2024", "9.0")
            case "Two": values = ("tt1000302", "2023", "8.0")
            default: values = ("tt1000303", "2022", "7.0")
            }
            return try Self.jsonResponse(
                for: request,
                body: """
                {
                  "Title":"\(title)",
                  "Year":"\(values.year)",
                  "Poster":"https://m.media-amazon.com/images/M/\(values.imdbID).jpg",
                  "imdbRating":"\(values.rating)",
                  "imdbID":"\(values.imdbID)",
                  "Type":"movie",
                  "Response":"True"
                }
                """
            )
        }

        let tmdbCapture = RequestCapture()
        let tmdbSession = URLProtocolHarness.makeSession { request in
            tmdbCapture.record(request)
            return try Self.jsonResponse(
                for: request,
                body: """
                {
                  "page":1,
                  "results":[
                    {"id":301,"title":"One","overview":"","poster_path":"/tmdb-301.jpg","backdrop_path":"/tmdb-301-backdrop.jpg","release_date":"2024-01-01","vote_average":1.0},
                    {"id":302,"title":"Two","overview":"","poster_path":"/tmdb-302.jpg","backdrop_path":"/tmdb-302-backdrop.jpg","release_date":"2023-01-01","vote_average":2.0},
                    {"id":303,"title":"Three","overview":"","poster_path":"/tmdb-303.jpg","backdrop_path":"/tmdb-303-backdrop.jpg","release_date":"2022-01-01","vote_average":3.0}
                  ],
                  "total_pages":1,
                  "total_results":3
                }
                """
            )
        }

        let omdb = OMDbService(
            apiKey: "omdb-test-key",
            session: omdbSession,
            requestGate: OMDbRequestGate(limit: 4)
        )
        let tmdb = TMDBService(apiKey: "tmdb-test-key", session: tmdbSession)
        let provider = CompositeMetadataProvider(
            omdbProvider: omdb,
            tmdbProvider: tmdb,
            legacyArtworkLatencyBudget: .seconds(1),
            maximumBrowseArtworkItems: 2
        )
        let result = try await provider.discover(
            type: .movie,
            filters: DiscoverFilters(genreId: 18, sortBy: .ratingDesc, page: 1)
        )

        #expect(result.items.map(\.imdbRating) == [9, 8, 7])
        // Rows keep TMDb identity and TMDb artwork; only the rating badge is borrowed.
        #expect(result.items.map(\.id) == ["movie-tmdb-301", "movie-tmdb-302", "movie-tmdb-303"])
        #expect(result.items.map(\.tmdbId) == [301, 302, 303])
        #expect(result.items.map(\.backdropPath) == [
            "/tmdb-301-backdrop.jpg",
            "/tmdb-302-backdrop.jpg",
            "/tmdb-303-backdrop.jpg",
        ])
        // One OMDb title+year rating lookup per row — and no `?s=` catalog search.
        #expect(omdbCapture.urls().count == 3)
        #expect(omdbCapture.urls().compactMap { Self.queryValue("t", in: $0) }.sorted() == ["One", "Three", "Two"])
        #expect(omdbCapture.urls().compactMap { Self.queryValue("y", in: $0) }.sorted() == ["2022", "2023", "2024"])
        #expect(omdbCapture.urls().allSatisfy { Self.queryValue("s", in: $0) == nil })
        // One TMDb page request, and no per-row /find artwork fan-out.
        #expect(tmdbCapture.urls().count == 1)
        #expect(tmdbCapture.urls().allSatisfy { $0.path.contains("/discover/movie") })
        #expect(tmdbCapture.urls().allSatisfy { !$0.path.contains("/find/") })
    }

    @Test
    func discoverAppliesReleaseWindowUsingOMDbYears() async throws {
        let capture = RequestCapture()
        let session = URLProtocolHarness.makeSession { request in
            capture.record(request)
            let url = try Self.require(request.url)
            if Self.queryValue("s", in: url) == "movie" {
                return try Self.jsonResponse(
                    for: request,
                    body: """
                    {
                      "Search": [
                        {
                          "Title": "Fresh Movie",
                          "Year": "2026",
                          "imdbID": "tt2026001",
                          "Type": "movie"
                        },
                        {
                          "Title": "Stale Movie",
                          "Year": "2024",
                          "imdbID": "tt2024001",
                          "Type": "movie"
                        },
                        {
                          "Title": "Undated Movie",
                          "Year": "N/A",
                          "imdbID": "tt2026002",
                          "Type": "movie"
                        }
                      ],
                      "totalResults": "3",
                      "Response": "True"
                    }
                    """
                )
            }

            switch Self.queryValue("i", in: url) {
            case "tt2026001":
                return try Self.jsonResponse(
                    for: request,
                    body: """
                    {
                      "Title": "Fresh Movie",
                      "Year": "2026",
                      "imdbID": "tt2026001",
                      "Type": "movie",
                      "Response": "True"
                    }
                    """
                )
            case "tt2024001":
                return try Self.jsonResponse(
                    for: request,
                    body: """
                    {
                      "Title": "Stale Movie",
                      "Year": "2024",
                      "imdbID": "tt2024001",
                      "Type": "movie",
                      "Response": "True"
                    }
                    """
                )
            case "tt2026002":
                return try Self.jsonResponse(
                    for: request,
                    body: """
                    {
                      "Title": "Undated Movie",
                      "Year": "N/A",
                      "imdbID": "tt2026002",
                      "Type": "movie",
                      "Response": "True"
                    }
                    """
                )
            default:
                return try Self.jsonResponse(
                    for: request,
                    body: """
                    {
                      "Response": "False",
                      "Error": "Title not found!"
                    }
                    """
                )
            }
        }
        let service = OMDbService(apiKey: "test-key", session: session)
        let filters = DiscoverFilters(
            sortBy: .releaseDateDesc,
            page: 1,
            releaseDateGte: "2026-01-01",
            releaseDateLte: "2026-12-31"
        )

        let result = try await service.discover(type: .movie, filters: filters)

        #expect(result.items.map(\.id) == ["movie-omdb-tt2026001"])
        #expect(Self.queryValue("s", in: try Self.require(capture.urls().first)) == "movie")
    }

    @Test
    func detailAcceptsCompositeIMDbIDAndPreservesAbsoluteArtwork() async throws {
        let capture = RequestCapture()
        let session = URLProtocolHarness.makeSession { request in
            capture.record(request)
            return try Self.jsonResponse(
                for: request,
                body: """
                {
                  "Title": "Dune",
                  "Year": "2021",
                  "Rated": "PG-13",
                  "Released": "22 Oct 2021",
                  "Runtime": "155 min",
                  "Genre": "Action, Adventure, Drama",
                  "Plot": "A noble family becomes embroiled in a war for control over the galaxy's most valuable asset.",
                  "Poster": "https://m.media-amazon.com/images/M/dune-detail.jpg",
                  "imdbRating": "8.0",
                  "imdbID": "tt1160419",
                  "Type": "movie",
                  "Response": "True"
                }
                """
            )
        }
        let service = OMDbService(apiKey: "test-key", session: session)

        let item = try await service.getDetail(id: "movie-imdb-tt1160419", type: .movie)
        let requestURL = try Self.require(capture.firstURL())

        #expect(Self.queryValue("i", in: requestURL) == "tt1160419")
        #expect(Self.queryValue("t", in: requestURL) == nil)
        #expect(item.id == "movie-omdb-tt1160419")
        #expect(item.tmdbId == nil)
        #expect(item.posterPath == "https://m.media-amazon.com/images/M/dune-detail.jpg")
        #expect(item.runtime == 155)
        #expect(item.imdbRating == 8.0)
        #expect(item.genres == ["Action", "Adventure", "Drama"])
    }

    @Test
    func directIMDbDetailRejectsResponseForDifferentIMDbID() async throws {
        let session = URLProtocolHarness.makeSession { request in
            try Self.jsonResponse(
                for: request,
                body: """
                {
                  "Title": "Wrong title",
                  "Year": "2021",
                  "imdbID": "tt9999999",
                  "Type": "movie",
                  "Response": "True"
                }
                """
            )
        }
        let service = OMDbService(apiKey: "test-key", session: session)

        await #expect(throws: OMDbError.invalidResponse) {
            _ = try await service.getDetail(id: "movie-omdb-tt1160419", type: .movie)
        }
    }

    @Test
    func directIMDbDetailRejectsResponseForDifferentMediaType() async throws {
        let session = URLProtocolHarness.makeSession { request in
            try Self.jsonResponse(
                for: request,
                body: """
                {
                  "Title": "Wrong type",
                  "Year": "2021",
                  "imdbID": "tt1160419",
                  "Type": "series",
                  "Response": "True"
                }
                """
            )
        }
        let service = OMDbService(apiKey: "test-key", session: session)

        await #expect(throws: OMDbError.invalidResponse) {
            _ = try await service.getDetail(id: "TT1160419", type: .movie)
        }
    }

    @Test
    func detailDropsPaidOMDbBackdropFieldsForFreePlan() async throws {
        let session = URLProtocolHarness.makeSession { request in
            try Self.jsonResponse(
                for: request,
                body: """
                {
                  "Title": "Paid Artwork",
                  "Year": "2024",
                  "Runtime": "101 min",
                  "Poster": "N/A",
                  "Backdrop": "https://img.omdbapi.com/?i=tt5555560&h=720",
                  "imdbRating": "6.5",
                  "imdbID": "tt5555560",
                  "Type": "movie",
                  "Response": "True"
                }
                """
            )
        }
        let service = OMDbService(apiKey: "test-key", session: session)

        let item = try await service.getDetail(id: "tt5555560", type: .movie)

        #expect(item.posterPath == nil)
        #expect(item.backdropPath == nil)
        #expect(item.hasArtwork == false)
    }

    @Test
    func detailKeepsPaidOMDbPayloadPosterOnly() async throws {
        let session = URLProtocolHarness.makeSession { request in
            try Self.jsonResponse(
                for: request,
                body: """
                {
                  "Title": "Paid Artwork",
                  "Year": "2024",
                  "Runtime": "101 min",
                  "Poster": "N/A",
                  "Backdrop": "https://img.omdbapi.com/?i=tt5555560&h=720",
                  "imdbRating": "6.5",
                  "imdbID": "tt5555560",
                  "Type": "movie",
                  "Response": "True"
                }
                """
            )
        }
        let service = OMDbService(apiKey: "test-key", includesPaidArtwork: true, session: session)

        let item = try await service.getDetail(id: "tt5555560", type: .movie)

        #expect(item.posterPath == nil)
        #expect(item.backdropPath == nil)
        #expect(item.backdropURL == nil)
        #expect(item.hasArtwork == false)
    }

    @Test
    func detailDropsPaidOMDbBackdropFieldsWithSensitiveQuery() async throws {
        let apiKeyName = "api" + "key"
        let session = URLProtocolHarness.makeSession { request in
            try Self.jsonResponse(
                for: request,
                body: """
                {
                  "Title": "Sensitive Paid Artwork",
                  "Year": "2024",
                  "Runtime": "101 min",
                  "Poster": "N/A",
                  "Banner": "https://img.omdbapi.com/?i=tt5555561&h=720&\(apiKeyName)=secret-key",
                  "imdbRating": "6.5",
                  "imdbID": "tt5555561",
                  "Type": "movie",
                  "Response": "True"
                }
                """
            )
        }
        let service = OMDbService(apiKey: "test-key", includesPaidArtwork: true, session: session)

        let item = try await service.getDetail(id: "tt5555561", type: .movie)

        #expect(item.posterPath == nil)
        #expect(item.backdropPath == nil)
        #expect(item.hasArtwork == false)
    }

    @Test
    func detailDropsPaidOMDbBackdropFieldsWithSensitiveFragment() async throws {
        let session = URLProtocolHarness.makeSession { request in
            try Self.jsonResponse(
                for: request,
                body: """
                {
                  "Title": "Sensitive Fragment Paid Artwork",
                  "Year": "2024",
                  "Runtime": "101 min",
                  "Poster": "N/A",
                  "Backdrop": "https://img.omdbapi.com/?i=tt5555562&h=720#access_token=secret",
                  "imdbRating": "6.5",
                  "imdbID": "tt5555562",
                  "Type": "movie",
                  "Response": "True"
                }
                """
            )
        }
        let service = OMDbService(apiKey: "test-key", includesPaidArtwork: true, session: session)

        let item = try await service.getDetail(id: "tt5555562", type: .movie)

        #expect(item.posterPath == nil)
        #expect(item.backdropPath == nil)
        #expect(item.hasArtwork == false)
    }

    @Test
    func getDetailSplitsTitleYearLookupIntoOMDbTitleAndYearParameters() async throws {
        let capture = RequestCapture()
        let session = URLProtocolHarness.makeSession { request in
            capture.record(request)
            return try Self.jsonResponse(
                for: request,
                body: """
                {
                  "Title": "Dune",
                  "Year": "2021",
                  "Runtime": "155 min",
                  "Poster": "https://m.media-amazon.com/images/M/dune-detail.jpg",
                  "imdbRating": "8.0",
                  "imdbID": "tt1160419",
                  "Type": "movie",
                  "Response": "True"
                }
                """
            )
        }
        let service = OMDbService(apiKey: "test-key", session: session)

        let item = try await service.getDetail(id: " Dune (2021) ", type: .movie)
        let requestURL = try Self.require(capture.firstURL())

        #expect(Self.queryValue("i", in: requestURL) == nil)
        #expect(Self.queryValue("t", in: requestURL) == "Dune")
        #expect(Self.queryValue("y", in: requestURL) == "2021")
        #expect(Self.queryValue("type", in: requestURL) == "movie")
        #expect(item.id == "movie-omdb-tt1160419")
    }

    @Test
    func detailFallbackIDPreservesYearWhenIMDbIDIsMissing() async throws {
        let capture = RequestCapture()
        let session = URLProtocolHarness.makeSession { request in
            capture.record(request)
            return try Self.jsonResponse(
                for: request,
                body: """
                {
                  "Title": "Dune",
                  "Year": "1984",
                  "Runtime": "137 min",
                  "Poster": "N/A",
                  "imdbRating": "6.3",
                  "Type": "movie",
                  "Response": "True"
                }
                """
            )
        }
        let service = OMDbService(apiKey: "test-key", session: session)

        let item = try await service.getDetail(id: "Dune (1984)", type: .movie)
        let requestURL = try Self.require(capture.firstURL())

        #expect(Self.queryValue("t", in: requestURL) == "Dune")
        #expect(Self.queryValue("y", in: requestURL) == "1984")
        #expect(item.id == "Dune (1984)")
        #expect(item.title == "Dune")
        #expect(item.year == 1984)
    }

    @Test
    func searchDropsUnsafePosterURLsFromOMDbResults() async throws {
        let apiKeyName = "api" + "key"
        let passwordName = "pass" + "word"
        let session = URLProtocolHarness.makeSession { request in
            try Self.jsonResponse(
                for: request,
                body: """
                {
                  "Search": [
                    {
                      "Title": "Unsafe Poster",
                      "Year": "2024",
                      "imdbID": "tt1111111",
                      "Type": "movie",
                      "Poster": "javascript:alert(1)"
                    },
                    {
                      "Title": "Local Poster",
                      "Year": "2024",
                      "imdbID": "tt2222222",
                      "Type": "movie",
                      "Poster": "file:///Users/example/private.png"
                    },
                    {
                      "Title": "Unknown Host Poster",
                      "Year": "2024",
                      "imdbID": "tt2222223",
                      "Type": "movie",
                      "Poster": "https://example.com/tracker.jpg"
                    },
                    {
                      "Title": "Credential Poster",
                      "Year": "2024",
                      "imdbID": "tt2222224",
                      "Type": "movie",
                      "Poster": "https://token@m.media-amazon.com/images/M/leak.jpg"
                    },
                    {
                      "Title": "Lookalike Host Poster",
                      "Year": "2024",
                      "imdbID": "tt2222225",
                      "Type": "movie",
                      "Poster": "https://cdn.media-amazon.com/images/M/lookalike.jpg"
                    },
                    {
                      "Title": "OMDb Key Query Poster",
                      "Year": "2024",
                      "imdbID": "tt2222226",
                      "Type": "movie",
                      "Poster": "https://img.omdbapi.com/?i=tt2222226&h=600&\(apiKeyName)=secret-key"
                    },
                    {
                      "Title": "Token Query Poster",
                      "Year": "2024",
                      "imdbID": "tt2222227",
                      "Type": "movie",
                      "Poster": "https://m.media-amazon.com/images/M/token.jpg?token=secret"
                    },
                    {
                      "Title": "Password Query Poster",
                      "Year": "2024",
                      "imdbID": "tt2222228",
                      "Type": "movie",
                      "Poster": "https://m.media-amazon.com/images/M/password.jpg?\(passwordName)=secret"
                    },
                    {
                      "Title": "Secret Query Poster",
                      "Year": "2024",
                      "imdbID": "tt2222229",
                      "Type": "movie",
                      "Poster": "https://m.media-amazon.com/images/M/secret.jpg?secret=secret"
                    },
                    {
                      "Title": "Safe Poster",
                      "Year": "2024",
                      "imdbID": "tt3333333",
                      "Type": "movie",
                      "Poster": "https://m.media-amazon.com/images/M/safe.jpg"
                    }
                  ],
                  "totalResults": "3",
                  "Response": "True"
                }
                """
            )
        }
        let service = OMDbService(apiKey: "test-key", session: session)

        let result = try await service.search(query: "poster", type: .movie, page: 1)

        #expect(result.items.map(\.posterPath) == [nil, nil, nil, nil, nil, nil, nil, nil, nil, "https://m.media-amazon.com/images/M/safe.jpg"])
    }

    @Test
    func detailDropsUnsafePosterURLFromOMDbResult() async throws {
        let session = URLProtocolHarness.makeSession { request in
            try Self.jsonResponse(
                for: request,
                body: """
                {
                  "Title": "Unsafe Detail",
                  "Year": "2024",
                  "Runtime": "101 min",
                  "Poster": "data:text/html,<script>alert(1)</script>",
                  "imdbRating": "6.5",
                  "imdbID": "tt4444444",
                  "Type": "movie",
                  "Response": "True"
                }
                """
            )
        }
        let service = OMDbService(apiKey: "test-key", session: session)

        let item = try await service.getDetail(id: "tt4444444", type: .movie)

        #expect(item.posterPath == nil)
        #expect(item.posterURL == nil)
        #expect(item.hasArtwork == false)
    }

    @Test
    func detailDropsCredentialBearingOMDbPosterURL() async throws {
        let session = URLProtocolHarness.makeSession { request in
            try Self.jsonResponse(
                for: request,
                body: """
                {
                  "Title": "Credential Detail",
                  "Year": "2024",
                  "Runtime": "101 min",
                  "Poster": "https://user:password@m.media-amazon.com/images/M/poster.jpg",
                  "imdbRating": "6.5",
                  "imdbID": "tt5555556",
                  "Type": "movie",
                  "Response": "True"
                }
                """
            )
        }
        let service = OMDbService(apiKey: "test-key", session: session)

        let item = try await service.getDetail(id: "tt5555556", type: .movie)

        #expect(item.posterPath == nil)
        #expect(item.posterURL == nil)
        #expect(item.hasArtwork == false)
    }

    @Test
    func detailDropsOMDbPosterURLWithSensitiveQuery() async throws {
        let apiKeyName = "api" + "key"
        let session = URLProtocolHarness.makeSession { request in
            try Self.jsonResponse(
                for: request,
                body: """
                {
                  "Title": "Sensitive Query Detail",
                  "Year": "2024",
                  "Runtime": "101 min",
                  "Poster": "https://img.omdbapi.com/?i=tt5555557&h=600&\(apiKeyName)=secret-key",
                  "imdbRating": "6.5",
                  "imdbID": "tt5555557",
                  "Type": "movie",
                  "Response": "True"
                }
                """
            )
        }
        let service = OMDbService(apiKey: "test-key", session: session)

        let item = try await service.getDetail(id: "tt5555557", type: .movie)

        #expect(item.posterPath == nil)
        #expect(item.posterURL == nil)
        #expect(item.hasArtwork == false)
    }

    @Test
    func detailDropsOMDbPosterURLWithSensitiveFragment() async throws {
        let session = URLProtocolHarness.makeSession { request in
            try Self.jsonResponse(
                for: request,
                body: """
                {
                  "Title": "Sensitive Fragment Detail",
                  "Year": "2024",
                  "Runtime": "101 min",
                  "Poster": "https://m.media-amazon.com/images/M/poster.jpg#token%3Dsecret",
                  "imdbRating": "6.5",
                  "imdbID": "tt5555559",
                  "Type": "movie",
                  "Response": "True"
                }
                """
            )
        }
        let service = OMDbService(apiKey: "test-key", session: session)

        let item = try await service.getDetail(id: "tt5555559", type: .movie)

        #expect(item.posterPath == nil)
        #expect(item.posterURL == nil)
        #expect(item.hasArtwork == false)
    }

    @Test
    func detailAcceptsKnownRegionalIMDbAmazonPosterHosts() async throws {
        let session = URLProtocolHarness.makeSession { request in
            try Self.jsonResponse(
                for: request,
                body: """
                {
                  "Title": "Regional Poster Detail",
                  "Year": "2024",
                  "Runtime": "101 min",
                  "Poster": "https://images-eu.ssl-images-amazon.com/images/M/MV5B._V1_UX300_.jpg",
                  "imdbRating": "6.5",
                  "imdbID": "tt5555558",
                  "Type": "movie",
                  "Response": "True"
                }
                """
            )
        }
        let service = OMDbService(apiKey: "test-key", session: session)

        let item = try await service.getDetail(id: "tt5555558", type: .movie)

        #expect(item.posterPath == "https://images-eu.ssl-images-amazon.com/images/M/MV5B._V1_QL90_UX600_.jpg")
        #expect(item.posterURL?.host == "images-eu.ssl-images-amazon.com")
        #expect(item.hasArtwork == true)
    }

    @Test
    func detailDropsUnknownHTTPSPosterHostFromOMDbResult() async throws {
        let session = URLProtocolHarness.makeSession { request in
            try Self.jsonResponse(
                for: request,
                body: """
                {
                  "Title": "Unknown Host Detail",
                  "Year": "2024",
                  "Runtime": "101 min",
                  "Poster": "https://example.com/poster.jpg",
                  "imdbRating": "6.5",
                  "imdbID": "tt5555555",
                  "Type": "movie",
                  "Response": "True"
                }
                """
            )
        }
        let service = OMDbService(apiKey: "test-key", session: session)

        let item = try await service.getDetail(id: "tt5555555", type: .movie)

        #expect(item.posterPath == nil)
        #expect(item.posterURL == nil)
        #expect(item.hasArtwork == false)
    }

    @Test
    func detailUpgradesLowResolutionAmazonPosterTransformBeforeDisplay() async throws {
        let session = URLProtocolHarness.makeSession { request in
            try Self.jsonResponse(
                for: request,
                body: """
                {
                  "Title": "Poster Quality",
                  "Year": "2024",
                  "Runtime": "101 min",
                  "Poster": "https://m.media-amazon.com/images/M/MV5Bquality._V1_SX300.jpg",
                  "imdbRating": "6.5",
                  "imdbID": "tt5555558",
                  "Type": "movie",
                  "Response": "True"
                }
                """
            )
        }
        let service = OMDbService(apiKey: "test-key", session: session)

        let item = try await service.getDetail(id: "tt5555558", type: .movie)

        #expect(item.posterPath == "https://m.media-amazon.com/images/M/MV5Bquality._V1_QL90_UX600_.jpg")
        #expect(item.posterURL?.absoluteString == item.posterPath)
    }

    @Test
    func searchUpgradesLowResolutionAmazonPosterTransformBeforeDisplay() async throws {
        let session = URLProtocolHarness.makeSession { request in
            try Self.jsonResponse(
                for: request,
                body: """
                {
                  "Search": [
                    {
                      "Title": "Poster Search",
                      "Year": "2024",
                      "imdbID": "tt5555559",
                      "Type": "movie",
                      "Poster": "https://images-na.ssl-images-amazon.com/images/M/MV5Bsearch._V1_UX182_CR0,0,182,268_AL_.jpg"
                    }
                  ],
                  "totalResults": "1",
                  "Response": "True"
                }
                """
            )
        }
        let service = OMDbService(apiKey: "test-key", session: session)

        let result = try await service.search(query: "poster search", type: .movie, page: 1)
        let preview = try Self.require(result.items.first)

        #expect(preview.posterPath == "https://images-na.ssl-images-amazon.com/images/M/MV5Bsearch._V1_QL90_UX600_.jpg")
        #expect(preview.posterURL?.absoluteString == preview.posterPath)
    }

    @Test
    func searchUpgradesIMDbMediaPosterTransformBeforeDisplay() async throws {
        let session = URLProtocolHarness.makeSession { request in
            try Self.jsonResponse(
                for: request,
                body: """
                {
                  "Search": [
                    {
                      "Title": "IMDb Poster",
                      "Year": "2024",
                      "imdbID": "tt5555560",
                      "Type": "movie",
                      "Poster": "https://ia.media-imdb.com/images/M/MV5Bsearch._V1_UX182_CR0,0,182,268_AL_.jpg"
                    }
                  ],
                  "totalResults": "1",
                  "Response": "True"
                }
                """
            )
        }
        let service = OMDbService(apiKey: "test-key", session: session)

        let result = try await service.search(query: "imdb poster", type: .movie, page: 1)
        let preview = try Self.require(result.items.first)

        #expect(preview.posterPath == "https://ia.media-imdb.com/images/M/MV5Bsearch._V1_QL90_UX600_.jpg")
        #expect(preview.posterURL?.absoluteString == preview.posterPath)
    }

    @Test
    func detailDropsOMDbPlaceholderFieldsBeforeTheyReachUI() async throws {
        let session = URLProtocolHarness.makeSession { request in
            try Self.jsonResponse(
                for: request,
                body: """
                {
                  "Title": "N/A",
                  "Year": "N/A",
                  "Rated": "n/a",
                  "Runtime": "N/A",
                  "Genre": "N/A",
                  "Plot": "n/a",
                  "Poster": "N/A",
                  "imdbRating": "N/A",
                  "imdbID": "tt6666666",
                  "Type": "movie",
                  "Response": "True"
                }
                """
            )
        }
        let service = OMDbService(apiKey: "test-key", session: session)

        let item = try await service.getDetail(id: "tt6666666", type: .movie)

        #expect(item.title == "Unknown")
        #expect(item.year == nil)
        #expect(item.status == nil)
        #expect(item.runtime == nil)
        #expect(item.genres.isEmpty)
        #expect(item.overview == nil)
        #expect(item.posterPath == nil)
        #expect(item.posterURL == nil)
        #expect(item.imdbRating == nil)
        #expect(item.hasArtwork == false)
    }

    @Test
    func detailFiltersPlaceholderGenresWithoutDroppingRealGenres() async throws {
        let session = URLProtocolHarness.makeSession { request in
            try Self.jsonResponse(
                for: request,
                body: """
                {
                  "Title": "Genre Fixture",
                  "Year": "2024",
                  "Rated": "PG",
                  "Runtime": "95 min",
                  "Genre": "Action, n/a, Drama, N/A",
                  "Poster": "https://m.media-amazon.com/images/M/genre-fixture.jpg",
                  "imdbRating": "7.1",
                  "imdbID": "tt7777777",
                  "Type": "movie",
                  "Response": "True"
                }
                """
            )
        }
        let service = OMDbService(apiKey: "test-key", session: session)

        let item = try await service.getDetail(id: "tt7777777", type: .movie)

        #expect(item.genres == ["Action", "Drama"])
        #expect(item.imdbRating == 7.1)
        #expect(item.posterPath == "https://m.media-amazon.com/images/M/genre-fixture.jpg")
    }

    @Test
    func episodesUseOMDbScopedSeriesAndEpisodeIDs() async throws {
        let session = URLProtocolHarness.makeSession { request in
            try Self.jsonResponse(
                for: request,
                body: """
                {
                  "Title": "Example Show",
                  "Season": "1",
                  "Episodes": [
                    {
                      "Title": "Pilot",
                      "Released": "2024-01-01",
                      "Episode": "1",
                      "imdbRating": "7.8",
                      "imdbID": "TT9990001"
                    }
                  ],
                  "Response": "True"
                }
                """
            )
        }
        let service = OMDbService(apiKey: "test-key", session: session)

        let episodes = try await service.getEpisodes(id: "series-omdb-TT7654321", type: .series, season: 1)
        let episode = try Self.require(episodes.first)

        #expect(episode.id == "episode-omdb-tt9990001")
        #expect(episode.mediaId == "series-omdb-tt7654321")
        #expect(episode.seasonNumber == 1)
        #expect(episode.episodeNumber == 1)
        #expect(episode.title == "Pilot")
    }

    @Test
    func episodesIgnoreNonSeriesLookupsEvenWithIMDbID() async throws {
        let capture = RequestCapture()
        let session = URLProtocolHarness.makeSession { request in
            capture.record(request)
            return try Self.jsonResponse(
                for: request,
                body: """
                {
                  "Response": "False",
                  "Error": "Should not be requested"
                }
                """
            )
        }
        let service = OMDbService(apiKey: "test-key", session: session)

        let episodes = try await service.getEpisodes(id: "tt1160419", type: .movie, season: 1)

        #expect(episodes.isEmpty)
        #expect(capture.urls().isEmpty)
    }

    @Test
    func episodesIgnoreNonPositiveSeasonsWithoutNetworkLookup() async throws {
        let capture = RequestCapture()
        let session = URLProtocolHarness.makeSession { request in
            capture.record(request)
            return try Self.jsonResponse(
                for: request,
                body: """
                {
                  "Response": "False",
                  "Error": "Should not be requested"
                }
                """
            )
        }
        let service = OMDbService(apiKey: "test-key", session: session)

        let zeroSeasonEpisodes = try await service.getEpisodes(id: "tt7654321", type: .series, season: 0)
        let negativeSeasonEpisodes = try await service.getEpisodes(id: "Example Show", type: .series, season: -1)

        #expect(zeroSeasonEpisodes.isEmpty)
        #expect(negativeSeasonEpisodes.isEmpty)
        #expect(capture.urls().isEmpty)
    }

    @Test
    func seasonsResolveTitleToIMDbBackedSeriesDetail() async throws {
        let capture = RequestCapture()
        let session = URLProtocolHarness.makeSession { request in
            capture.record(request)
            return try Self.jsonResponse(
                for: request,
                body: """
                {
                  "Title": "Example Show",
                  "Year": "2024",
                  "Type": "series",
                  "imdbID": "tt7654321",
                  "totalSeasons": "2",
                  "Response": "True"
                }
                """
            )
        }
        let service = OMDbService(apiKey: "test-key", session: session)

        let seasons = try await service.getSeasons(id: " Example Show ", type: .series)
        let requestURL = try Self.require(capture.firstURL())

        #expect(Self.queryValue("t", in: requestURL) == "Example Show")
        #expect(Self.queryValue("type", in: requestURL) == "series")
        #expect(seasons.map(\.seasonNumber) == [1, 2])
    }

    @Test
    func seasonsReturnShellsWithoutEagerEpisodeFanOut() async throws {
        let capture = RequestCapture()
        let session = URLProtocolHarness.makeSession { request in
            capture.record(request)
            let requestURL = try Self.require(request.url)
            switch Self.queryValue("Season", in: requestURL) {
            case "1":
                return try Self.jsonResponse(
                    for: request,
                    body: """
                    {
                      "Title": "Example Show",
                      "Season": "1",
                      "Episodes": [
                        { "Title": "Pilot", "Released": "2024-01-01", "Episode": "1", "imdbID": "tt9000001" },
                        { "Title": "Second", "Released": "2024-01-08", "Episode": "2", "imdbID": "tt9000002" }
                      ],
                      "Response": "True"
                    }
                    """
                )
            case "2":
                return try Self.jsonResponse(
                    for: request,
                    body: """
                    {
                      "Title": "Example Show",
                      "Season": "2",
                      "Episodes": [
                        { "Title": "Return", "Released": "2025-01-01", "Episode": "1", "imdbID": "tt9000101" }
                      ],
                      "Response": "True"
                    }
                    """
                )
            default:
                return try Self.jsonResponse(
                    for: request,
                    body: """
                    {
                      "Title": "Example Show",
                      "Year": "2024",
                      "Type": "series",
                      "imdbID": "tt7654321",
                      "totalSeasons": "2",
                      "Response": "True"
                    }
                    """
                )
            }
        }
        let service = OMDbService(apiKey: "test-key", session: session)

        let seasons = try await service.getSeasons(id: "Example Show", type: .series)
        let requestURLs = capture.urls()

        #expect(seasons.map(\.seasonNumber) == [1, 2])
        #expect(seasons.map(\.episodeCount) == [0, 0])
        #expect(requestURLs.count == 1)
        #expect(Self.queryValue("t", in: try Self.require(requestURLs.first)) == "Example Show")
        #expect(Self.queryValue("Season", in: try Self.require(requestURLs.first)) == nil)
    }

    @Test
    func getSeasonsSplitsTitleYearLookupIntoOMDbTitleAndYearParameters() async throws {
        let capture = RequestCapture()
        let session = URLProtocolHarness.makeSession { request in
            capture.record(request)
            return try Self.jsonResponse(
                for: request,
                body: """
                {
                  "Title": "Example Show",
                  "Year": "2024",
                  "Type": "series",
                  "imdbID": "tt7654321",
                  "totalSeasons": "2",
                  "Response": "True"
                }
                """
            )
        }
        let service = OMDbService(apiKey: "test-key", session: session)

        let seasons = try await service.getSeasons(id: " Example Show (2024) ", type: .series)
        let requestURL = try Self.require(capture.firstURL())

        #expect(Self.queryValue("t", in: requestURL) == "Example Show")
        #expect(Self.queryValue("y", in: requestURL) == "2024")
        #expect(Self.queryValue("type", in: requestURL) == "series")
        #expect(seasons.map(\.seasonNumber) == [1, 2])
    }

    @Test
    func episodesResolveTitleToIMDbBeforeSeasonRequest() async throws {
        let capture = RequestCapture()
        let session = URLProtocolHarness.makeSession { request in
            capture.record(request)
            let requestURL = try Self.require(request.url)
            if Self.queryValue("t", in: requestURL) == "Example Show" {
                return try Self.jsonResponse(
                    for: request,
                    body: """
                    {
                      "Title": "Example Show",
                      "Year": "2024",
                      "Type": "series",
                      "imdbID": "tt7654321",
                      "totalSeasons": "2",
                      "Response": "True"
                    }
                    """
                )
            }

            return try Self.jsonResponse(
                for: request,
                body: """
                {
                  "Title": "Example Show",
                  "Season": "2",
                  "Episodes": [
                    {
                      "Title": "Second Season",
                      "Released": "2024-02-01",
                      "Episode": "1",
                      "imdbID": "tt9990002"
                    }
                  ],
                  "Response": "True"
                }
                """
            )
        }
        let service = OMDbService(apiKey: "test-key", session: session)

        let episodes = try await service.getEpisodes(id: "Example Show", type: .series, season: 2)
        let requestURLs = capture.urls()
        let episode = try Self.require(episodes.first)

        #expect(requestURLs.count == 2)
        #expect(Self.queryValue("t", in: try Self.require(requestURLs.first)) == "Example Show")
        #expect(Self.queryValue("i", in: try Self.require(requestURLs.last)) == "tt7654321")
        #expect(Self.queryValue("Season", in: try Self.require(requestURLs.last)) == "2")
        #expect(episode.id == "episode-omdb-tt9990002")
        #expect(episode.mediaId == "series-omdb-tt7654321")
    }

    @Test
    func episodesWithoutIMDbIDsUseSyncCompatibleOMDbSeasonEpisodeFallbacks() async throws {
        let session = URLProtocolHarness.makeSession { request in
            try Self.jsonResponse(
                for: request,
                body: """
                {
                  "Title": "Example Show",
                  "Season": "1",
                  "Episodes": [
                    {
                      "Title": "Fallback Episode",
                      "Released": "2024-01-08",
                      "Episode": "2",
                      "imdbID": "N/A"
                    }
                  ],
                  "Response": "True"
                }
                """
            )
        }
        let service = OMDbService(apiKey: "test-key", session: session)

        let episodes = try await service.getEpisodes(id: "series-omdb-tt7654321", type: .series, season: 1)
        let episode = try Self.require(episodes.first)

        #expect(episode.id == "series-omdb-tt7654321-s01e02")
        #expect(episode.mediaId == "series-omdb-tt7654321")
        #expect(TraktEpisodeIdentifierPolicy.seasonEpisode(from: episode.id)?.season == 1)
        #expect(TraktEpisodeIdentifierPolicy.seasonEpisode(from: episode.id)?.episode == 2)
    }

    private static func jsonResponse(
        for request: URLRequest,
        statusCode: Int = 200,
        headers: [String: String] = [:],
        body: String
    ) throws -> (HTTPURLResponse, Data) {
        let url = try Self.require(request.url)
        var responseHeaders = headers
        responseHeaders["Content-Type"] = "application/json"
        let response = try Self.require(HTTPURLResponse(
            url: url,
            statusCode: statusCode,
            httpVersion: nil,
            headerFields: responseHeaders
        ))
        return (response, Data(body.utf8))
    }

    private static func require<T>(_ value: T?) throws -> T {
        guard let value else { throw OMDbServiceTestError.missingRequiredValue }
        return value
    }

    private static func queryValue(_ name: String, in url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?
            .first(where: { $0.name == name })?
            .value
    }
}

private enum OMDbServiceTestError: Error {
    case missingRequiredValue
}

private actor OMDbResponseStoreFetchCounter {
    private(set) var count = 0

    func fetched(_ data: Data) -> Data {
        count += 1
        return data
    }
}

private actor OMDbSingleFlightControlledFetch {
    private(set) var startCount = 0
    private(set) var cancellationCount = 0
    private var continuation: CheckedContinuation<Data, Error>?

    func fetch() async throws -> Data {
        startCount += 1
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
            }
        } onCancel: {
            Task { await self.cancelFetch() }
        }
    }

    func succeed(_ data: Data) {
        let continuation = self.continuation
        self.continuation = nil
        continuation?.resume(returning: data)
    }

    private func cancelFetch() {
        cancellationCount += 1
        let continuation = self.continuation
        self.continuation = nil
        continuation?.resume(throwing: CancellationError())
    }
}

private final class RequestCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [URLRequest] = []
    private var requestDates: [Date] = []

    @discardableResult
    func record(_ request: URLRequest) -> Int {
        lock.lock()
        requests.append(request)
        requestDates.append(Date())
        let count = requests.count
        lock.unlock()
        return count
    }

    func firstURL() -> URL? {
        lock.lock()
        defer { lock.unlock() }
        return requests.first?.url
    }

    func urls() -> [URL] {
        lock.lock()
        defer { lock.unlock() }
        return requests.compactMap(\.url)
    }

    func dates() -> [Date] {
        lock.lock()
        defer { lock.unlock() }
        return requestDates
    }
}
