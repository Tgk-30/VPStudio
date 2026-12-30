import Foundation
import SwiftUI
import Testing
#if os(visionOS)
import UIKit
#endif
@testable import VPStudio

@Suite("Regional title ratings", .serialized)
@MainActor
struct RegionalTitleRatingTests {
    private let movie = MediaItem(id: "movie-omdb-tt1260001", type: .movie, title: "Tide Country",
                                  year: 2026, imdbRating: 8.4, runtime: 108, tmdbId: 42)
    private let card = MediaPreview(id: "movie-omdb-tt1260001", type: .movie, title: "Tide Country")
    private let configuration = MetadataProviderConfiguration(omdbApiKey: "fixture", tmdbApiKey: "fixture",
                                                               catalogLocale: .init(language: .french, region: .canada))

    private static let film = """
    {"id":42,"external_ids":{"imdb_id":"tt1260001"},"credits":{"cast":[{"id":27,"name":"Alex Rivera"}]},
     "release_dates":{"results":[
       {"iso_3166_1":"FR","release_dates":[{"certification":"12"}]},
       {"iso_3166_1":"CA","release_dates":[{"certification":""},{"certification":" PG "},
          {"certification":"14A"},{"certification":"PG"}]},
       {"iso_3166_1":"US","release_dates":[{"certification":"PG-13"}]}]}}
    """
    private static let series = """
    {"id":42,"external_ids":{"id":42,"imdb_id":"tt1260001"},"credits":{"cast":[{"id":35,"name":"Rae"}]},
     "content_ratings":{"id":42,"results":[{"iso_3166_1":"CA","rating":"14+"},{"iso_3166_1":"US","rating":"TV-14"}]}}
    """

    private func target(type: MediaType = .movie, region: CatalogLocale.Region = .canada) throws -> TitleRatingTarget {
        var settings = configuration
        settings.catalogLocale.region = region
        var item = movie
        item.type = type
        item.id = "\(type.rawValue)-omdb-tt1260001"
        let preview = MediaPreview(id: item.id, type: type, title: card.title)
        return try #require(TitleRatingTarget(item: item, preview: preview, configuration: settings))
    }

    private func decode(_ json: String) throws -> TMDBTitleBillingResponse {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(TMDBTitleBillingResponse.self, from: Data(json.utf8))
    }

    @Test func allEditionsAreNamedWithoutInferringAnAgeLimitOrBorrowingAnotherCountry() throws {
        let response = try decode(Self.film)
        let result = try #require(response.rating(for: target()))
        #expect(result.codes == ["14A", "PG"])
        #expect(result.accessibilityLabel == "Content ratings vary by release in Canada: 14A, PG")
        let reversed = Self.film.replacingOccurrences(of: #"{"certification":"14A"},{"certification":"PG"}"#,
                                                     with: #"{"certification":"PG"},{"certification":"14A"}"#)
        #expect(reversed != Self.film)
        #expect(try decode(reversed).rating(for: target()) == result)
        #expect(try response.rating(for: target(region: .us))?.display == "PG-13")
        #expect(try response.rating(for: target(region: .japan)) == nil)
        #expect(try response.rating(for: target(type: .series)) == nil)
        #expect(try decode(Self.series).rating(for: target(type: .series))?.display == "14+")
        #expect(try decode(Self.series).rating(for: target()) == nil)
    }

    @Test func unverifiableCodesAndCrossReferencesNeverReplaceTheCast() throws {
        let request = try target(type: .series)
        for (needle, replacement) in [
            ("tt1260001", "tt1260999"), ("imdb_id", "missing"),
            (#""external_ids":{"id":42"#, #""external_ids":{"id":99"#),
            (#""content_ratings":{"id":42"#, #""content_ratings":{"id":99"#),
            (#""14+""#, "false"), ("14+", " "), ("14+", "N/A"), ("14+", "R\\n"),
            ("14+", "https://example.org"), ("14+", "TV-14\\u202e"), ("14+", String(repeating: "G", count: 17))
        ] {
            let changed = Self.series.replacingOccurrences(of: needle, with: replacement)
            #expect(changed != Self.series)
            let result = try decode(changed)
            #expect(result.credits?.cast.map(\.id) == [35])
            #expect(result.rating(for: request) == nil)
        }
    }

    @Test func aDetachedArtworkAliasIsNotAuthorityForContentRatings() throws {
        for bad in ["42", "episode-tmdb-42", "series-tmdb-42", "movie-tmdb-41", "movie-omdb-tt1260002",
                    "series-omdb-tt1260001", "unknown"] {
            var preview = card
            preview.id = bad
            preview.tmdbId = 42
            #expect(TitleRatingTarget(item: movie, preview: preview, configuration: configuration) == nil)
        }
        var preview = card
        preview.tmdbId = 43
        #expect(TitleRatingTarget(item: movie, preview: preview, configuration: configuration) == nil)
        let typed = movie.withID("movie-tmdb-42")
        let catalog = MediaPreview(id: typed.id, type: .movie, title: card.title)
        let request = try #require(TitleRatingTarget(item: typed, preview: catalog, configuration: configuration))
        #expect(try decode(Self.film).rating(for: request)?.region == .canada)
        #expect(try decode(Self.film.replacingOccurrences(of: "42", with: "43")).rating(for: request) == nil)
    }

    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var log: [String] = []
        var paths: [String] { lock.withLock { log } }
        func add(_ path: String) { lock.withLock { log.append(path) } }
    }

    private func catalog(_ session: URLSession, cache: MetadataResponseCache = MetadataResponseCache(),
                         region: CatalogLocale.Region = .canada) -> any MetadataProvider {
        var settings = configuration
        settings.catalogLocale.region = region
        let client = TMDBService(apiKey: "fixture", locale: settings.catalogLocale, session: session)
        let service = CompositeMetadataProvider(omdbProvider: StubMetadataProvider(), tmdbProvider: client)
        return CachingMetadataProvider(wrapping: service, configuration: settings, cache: cache)
    }

    @Test func oneRequestServesBothCastAndRatingsAndSeparatesMovieSeriesAndMarkets() async throws {
        let recorder = Recorder()
        let session = URLProtocolHarness.makeSession { request in
            let url = try #require(request.url)
            recorder.add(url.path)
            let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            let movie = url.path == "/3/movie/42"
            let resource = movie ? "release_dates" : "content_ratings"
            #expect(query.first { $0.name == "append_to_response" }?.value == "credits,external_ids,\(resource)")
            #expect(query.first { $0.name == "language" }?.value == "fr-FR")
            let reply = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (reply, Data((movie ? Self.film : Self.series).utf8))
        }
        let cache = MetadataResponseCache()
        let client = catalog(session, cache: cache)
        let first = try await client.getTitleBilling(for: target())
        #expect(first.rating?.display == "14A / PG" && first.cast.map(\.id) == [27])
        let second = try await client.getTitleBilling(for: target(type: .series))
        #expect(second.rating?.display == "14+" && second.cast.map(\.id) == [35])
        let us = catalog(session, cache: cache, region: .us)
        #expect(try await us.getTitleBilling(for: target(region: .us)).rating?.display == "PG-13")
        #expect(try await client.getTitleBilling(for: target()).cast == first.cast)
        let other = movie.withID("movie-omdb-tt1260999")
        let anotherCard = MediaPreview(id: other.id, type: other.type, title: card.title)
        let conflict = try #require(TitleRatingTarget(item: other, preview: anotherCard, configuration: configuration))
        #expect(try await client.getTitleBilling(for: conflict).rating == nil)
        #expect(recorder.paths == ["/3/movie/42", "/3/tv/42", "/3/movie/42", "/3/movie/42"])
    }

    @Test func missingCreditsUseTheStandaloneCastButMalformedRatingsDoNotRetry() async throws {
        let recorder = Recorder()
        let session = URLProtocolHarness.makeSession { request in
            let url = try #require(request.url)
            recorder.add(url.path)
            let body: String
            switch url.path {
            case "/3/movie/42": body = #"{"id":42}"#
            case "/3/movie/42/credits": body = #"{"cast":[{"id":7,"name":"Morgan"}]}"#
            case "/3/tv/42": body = Self.series.replacingOccurrences(of: #""14+""#, with: "true")
            default: throw URLError(.badURL)
            }
            return (try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)), Data(body.utf8))
        }
        let client = catalog(session)
        let film = try await client.getTitleBilling(for: target())
        let tv = try await client.getTitleBilling(for: target(type: .series))
        #expect(film.cast.map(\.id) == [7] && film.rating == nil)
        #expect(tv.cast.map(\.id) == [35] && tv.rating == nil)
        #expect(recorder.paths == ["/3/movie/42", "/3/movie/42/credits", "/3/tv/42"])
    }

    @Test func onlyAcceptedLocalDetailsOwnAVisitAndOldRepliesCannotRepopulateIt() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let app = IsolatedAppState.make(database: database)
        let service = StubMetadataProvider()
        await service.setDetailResult(movie)
        let vm = DetailViewModel(appState: app, metadataConfigurationProviderFactory: { _ in service },
                                 downloadManager: StubDownloadManager())
        var server = configuration
        server.yawfCatalog = .init(client: app.yawfStreamClient, generation: UUID())
        for config in [server, .init(), .init(omdbApiKey: "fixture")] {
            #expect(TitleRatingTarget(item: movie, preview: card, configuration: config) == nil)
        }
        // Owner decision 2026-12-20: a TMDB key alone is a full catalog, including the
        // regional rating it publishes.
        let tmdbOnly = TitleRatingTarget(item: movie, preview: card, configuration: .init(tmdbApiKey: "fixture"))
        #expect(tmdbOnly?.tmdbID == 42 && tmdbOnly?.imdbID == "tt1260001")
        await vm.loadDetail(preview: card, configuration: configuration)
        let old = try #require(vm.titleRatingVisit(for: configuration))
        let recorder = Recorder()
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let session = URLProtocolHarness.makeSession { request in
            let url = try #require(request.url)
            recorder.add(url.path)
            guard !Thread.isMainThread, release.wait(timeout: .now() + 5) == .success else {
                throw URLError(.timedOut)
            }
            return (try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)), Data(Self.film.utf8))
        }
        let client = catalog(session)
        let pending = Task { try await old.load(using: client) }
        let deadline = ContinuousClock.now + .seconds(3)
        while recorder.paths.isEmpty && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(recorder.paths == ["/3/movie/42"])
        var changed = configuration
        changed.catalogLocale.region = .us
        #expect(vm.titleRatingVisit(for: changed) == nil)
        let remake = movie.withID("movie-omdb-tt1260999")
        await service.setDetailResult(remake)
        await vm.loadDetail(preview: MediaPreview(id: remake.id, type: .movie, title: card.title), configuration: changed)
        let next = try #require(vm.titleRatingVisit(for: changed))
        #expect(next.target.region == .us && next.target.imdbID == "tt1260999")
        await service.setDetailResult(movie)
        await vm.loadDetail(preview: card, configuration: configuration)
        let current = try #require(vm.titleRatingVisit(for: configuration))
        #expect(old.billing == nil)
        release.signal()
        _ = try await pending.value
        #expect(old.rating != nil && next.rating == nil && current.rating == nil)
        #expect(current === vm.titleRatingVisit(for: configuration))
        _ = try await current.load(using: client)
        #expect(current.rating?.display == "14A / PG")
        #expect(recorder.paths == ["/3/movie/42"])
        vm.cancelInFlightWork()
        #expect(vm.titleRatingVisit(for: configuration) == nil)
        await vm.loadDetail(preview: card, configuration: .init())
        #expect(vm.titleRatingVisit(for: .init()) == nil)
    }

    #if os(visionOS)
    @Test func titleFactsAtNormalNarrowAndLargestSizes() throws {
        func render(type: MediaType, width: CGFloat, size: DynamicTypeSize, region: CatalogLocale.Region, name: String) throws {
            let response = try decode(type == .movie ? Self.film : Self.series)
            let rating = try #require(response.rating(for: target(type: type, region: region)))
            var item = movie
            item.type = type
            let seasons = (1...4).map { Season(id: $0, seasonNumber: $0, name: "Season \($0)", episodeCount: 13) }
            let view = DetailFactsRow(mediaType: type, item: item, seasons: type == .movie ? [] : seasons,
                                      contentRating: rating) {
                Button("Rate", systemImage: "star") {}.buttonStyle(VPButtonStyle(kind: .secondary))
                Button("Favorite", systemImage: "heart") {}.labelStyle(.iconOnly).buttonStyle(VPButtonStyle(kind: .icon))
            }
            .frame(width: width).padding(20).background(VPColor.abyss)
            .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
            let image = try #require(ImageRenderer(content: view).uiImage)
            #expect(image.size.width == width + 40)
            #expect(image.size.height > 90)
            if let dir = ProcessInfo.processInfo.environment["VPSTUDIO_RATING_OUTPUT"] {
                let data = try #require(image.pngData())
                try data.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
            }
        }
        try render(type: .movie, width: 820, size: .large, region: .canada, name: "movie")
        try render(type: .series, width: 680, size: .large, region: .us, name: "series")
        try render(type: .movie, width: 340, size: .large, region: .canada, name: "narrow")
        try render(type: .series, width: 390, size: .accessibility5, region: .canada, name: "large")
    }
    #endif
}
