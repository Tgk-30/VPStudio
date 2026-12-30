import Foundation
import Testing
#if canImport(UIKit)
import SwiftUI
import UIKit
#endif
@testable import VPStudio

@Suite("Catalog language and release region")
struct CatalogLocaleTests {
    @Test func localPreferencesSurviveAndDoNotOverwriteEachOtherOrNewerValues() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let secrets = TestSecretStore()
        let settings = SettingsManager(database: db, secretStore: secrets)
        try await settings.setString(key: SettingsKeys.omdbApiKey, value: "fixture-omdb")
        await #expect(throws: CatalogLocaleError.changed) {
            try await settings.changeCatalogLocale(.region(.canada), from: .init())
        }
        try await settings.setString(key: SettingsKeys.tmdbApiKey, value: "fixture-tmdb")
        let before = try await settings.getMetadataProviderConfiguration()
        #expect(before.catalogLocale == .init())
        let french = try await settings.changeCatalogLocale(.language(.french), from: before.catalogLocale)
        let canadian = try await settings.changeCatalogLocale(.region(.canada), from: french)
        #expect(canadian == .init(language: .french, region: .canada))
        let restored = try await SettingsManager(database: db, secretStore: secrets).getMetadataProviderConfiguration()
        #expect(restored.catalogLocale == canadian)
        #expect(restored != before)
        await #expect(throws: CatalogLocaleError.changed) {
            try await settings.changeCatalogLocale(.language(.japanese), from: french)
        }
        let unknown = #"{"language":"future","region":"CA"}"#
        try await settings.setString(key: SettingsKeys.catalogLocale, value: unknown)
        let safe = try await settings.getMetadataProviderConfiguration()
        #expect(safe.isConfigured && safe.catalogLocale == .init())
        await #expect(throws: (any Error).self) {
            try await settings.changeCatalogLocale(.language(.french), from: safe.catalogLocale)
        }
        #expect(try await db.getSetting(key: SettingsKeys.catalogLocale) == unknown)
    }

    @Test func differentLanguagesAndRegionsCannotShareBrowseResults() async throws {
        let cache = MetadataResponseCache()
        func title(_ locale: CatalogLocale) async throws -> String? {
            let session = URLProtocolHarness.makeSession { request in
                let url = try #require(request.url)
                let values = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
                let language = try #require(values.first { $0.name == "language" }?.value)
                let region = try #require(values.first { $0.name == "region" }?.value)
                let name = "\(language) \(region)"
                let body = #"{"page":1,"total_pages":1,"total_results":1,"results":[{"id":1,"title":"\#(name)","release_date":"2026-10-20"}]}"#
                return (try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)), Data(body.utf8))
            }
            let upstream = TMDBService(apiKey: "fixture", locale: locale, session: session)
            let cached = CachingMetadataProvider(wrapping: upstream, configuration: .init(tmdbApiKey: "fixture", catalogLocale: locale),
                                                 namespace: .legacyTMDb, cache: cache)
            return try await cached.search(query: "Arrival", type: .movie, page: 1).items.first?.title
        }
        #expect(try await title(.init()) == "en-US US")
        #expect(try await title(.init(language: .french)) == "fr-FR US")
        #expect(try await title(.init(language: .french, region: .canada)) == "fr-FR CA")
        #expect(try await title(.init()) == "en-US US")
        #expect(await cache.entryCount == 3)
    }

    @MainActor @Test func retainedSearchChangesItsDisplayLocaleWithoutLosingTheQueryOrIdentity() async throws {
        let session = URLProtocolHarness.makeSession { request in
            let url = try #require(request.url)
            let values = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            let query = Dictionary(uniqueKeysWithValues: values.map { ($0.name, $0.value ?? "") })
            let english = query["language"] == "en-US"
            let title = english ? "Arrival" : query["region"] == "CA" ? "L’arrivée" : "Premier contact"
            let body = #"{"page":1,"total_pages":1,"total_results":1,"results":[{"id":42,"media_type":"movie","title":"\#(title)","original_title":"Arrival","release_date":"2016-11-11"}]}"#
            return (try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)), Data(body.utf8))
        }
        let model = SearchViewModel(metadataConfigurationServiceFactory: { configuration in
            TMDBService(apiKey: "fixture", locale: configuration.catalogLocale, session: session)
        })
        defer { model.cancelInFlightWork() }
        var configuration = MetadataProviderConfiguration(omdbApiKey: "omdb", tmdbApiKey: "tmdb")
        model.configure(configuration: configuration)
        model.search(queryText: "Arrival")
        for title in ["Arrival", "Premier contact", "L’arrivée"] {
            if title != "Arrival" {
                model.cancelInFlightWork()
                model.queryDraft = "Not submitted"
                if title == "Premier contact" { configuration.catalogLocale.language = .french }
                else { configuration.catalogLocale.region = .canada }
                model.restoreAfterNavigation(configuration: configuration)
            }
            let deadline = ContinuousClock.now.advanced(by: .seconds(3))
            while model.isSearching && .now < deadline { try await Task.sleep(for: .milliseconds(5)) }
            #expect(model.results.first?.title == title)
            #expect(model.results.map(\.id) == ["movie-tmdb-42"])
            #expect(model.submittedQuery == "Arrival")
            if title != "Arrival" { #expect(model.queryDraft == "Not submitted") }
        }
    }

    @Test func languageAppliesToTitlesEpisodesGenresAndReleaseListsButDoesNotFilterOrigin() async throws {
        let session = URLProtocolHarness.makeSession { request in
            let url = try #require(request.url)
            let values = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            let query = Dictionary(uniqueKeysWithValues: values.map { ($0.name, $0.value ?? "") })
            let path = url.path
            #expect(query["language"] == (path == "/3/search/movie" ? "ja-JP" : "fr-FR"))
            let movieList = ["/3/movie/now_playing", "/3/movie/upcoming", "/3/discover/movie", "/3/search/movie"].contains(path)
            #expect(query["region"] == (movieList ? "CA" : nil))
            #expect(query["with_original_language"] == (path == "/3/discover/movie" ? "ja" : nil))
            let body: String
            switch path {
            case "/3/tv/22/season/3":
                body = #"{"season_number":3,"episodes":[{"id":4,"show_id":22,"episode_number":2,"name":"Le départ","overview":"Une visite inattendue."}]}"#
            case "/3/genre/movie/list":
                body = #"{"genres":[{"id":1,"name":"Comédie"}]}"#
            case "/3/movie/42":
                body = #"{"id":42,"title":"Premier contact","original_title":"Arrival","overview":"Une visite.","release_date":"2016-11-11","genres":[{"id":1,"name":"Drame"}],"external_ids":{"imdb_id":"tt2543164"}}"#
            default:
                body = #"{"page":1,"total_pages":1,"total_results":1,"results":[{"id":42,"title":"Premier contact","release_date":"2016-11-11"}]}"#
            }
            return (try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)), Data(body.utf8))
        }
        let client = TMDBService(apiKey: "fixture", locale: .init(language: .french, region: .canada), session: session)
        _ = try await client.search(query: "Arrival", type: .movie, language: "ja-JP")
        _ = try await client.discover(type: .movie, filters: .init(originalLanguage: "ja"))
        #expect(try await client.getGenres(type: .movie).first?.name == "Comédie")
        let rows = try await client.getEpisodes(tmdbId: 22, season: 3)
        #expect(rows.first?.title == "Le départ")
        #expect(rows.first?.episodeNumber == 2)
        for source in CalendarMovieRelease.Source.allCases {
            let films = try await client.getCalendarMovieReleases(source: source)
            #expect(films.first?.media.title == "Premier contact")
        }
        let ratings = StubMetadataProvider()
        await ratings.setDetailResult(.init(id: "tt2543164", type: .movie, title: "Arrival", year: 2016,
                                            overview: "A visit.", genres: ["Drama"], imdbRating: 7.9))
        let provider = CompositeMetadataProvider(omdbProvider: ratings, tmdbProvider: client, prefersLocalizedDetails: true)
        let film = try await provider.getDetail(id: "movie-tmdb-42", type: .movie)
        #expect(film.title == "Premier contact")
        #expect(film.overview == "Une visite.")
        #expect(film.genres == ["Drame"])
        #expect(film.imdbRating == 7.9)
        #expect(film.catalogOriginalTitle == "Arrival")
        #expect(IMDbIdentifierPolicy.appScopedID(in: film.id) == "tt2543164")
    }

    @Test func localizationCannotReplaceDetailsOnAnUnverifiedTitleMatch() async throws {
        let primary = StubMetadataProvider()
        let alternate = StubMetadataProvider()
        let film = MediaItem(id: "movie-omdb-tt2543164", type: .movie, title: "Arrival", year: 2016, overview: "A visit.")
        await primary.setDetailResult(film)
        let provider = CompositeMetadataProvider(omdbProvider: primary, tmdbProvider: alternate, prefersLocalizedDetails: true)
        for key in ["movie-tmdb-42", "movie-omdb-tt1000000"] {
            await alternate.setDetailResult(.init(id: key, type: .movie, title: "Arrival", year: 2016, overview: "Other."))
            let retained = try await provider.getDetail(id: film.id, type: .movie)
            #expect(retained.overview == film.overview)
            #expect(retained.id == film.id)
        }
        await alternate.setDetailResult(.init(id: film.id, type: .movie, title: "Premier contact", year: 2016, overview: "  "))
        let changed = try await provider.getDetail(id: film.id, type: .movie)
        #expect(changed.title == "Premier contact")
        #expect(changed.overview == film.overview)
        let english = CompositeMetadataProvider(omdbProvider: primary, tmdbProvider: alternate)
        #expect(try await english.getDetail(id: film.id, type: .movie).title == "Arrival")
    }

    @Test func bothModesCanFindCatalogPreferencesWithoutAffectingTitleSearch() {
        for experience in BrowsingExperience.allCases {
            for query in ["metadata language", "release region", "YAWF language"] {
                let rows = QuickJump.results(query, preferences: .init(), canSaveTheme: false, experience: experience)
                #expect(rows.contains(.catalog(query)))
                #expect(rows.contains(.setting(.metadata)))
                #expect(experience.groups(matching: query, pinsAppearance: false, recent: nil).flatMap(\.destinations).contains(.metadata))
            }
        }
    }

    #if canImport(UIKit)
    @MainActor @Test func choicesAndLongNamesAtAccessibleSizes() throws {
        guard let path = ProcessInfo.processInfo.environment["VPSTUDIO_LOCALE_OUTPUT"] else { return }
        let locale = CatalogLocale(language: .portuguese, region: .uae)
        func render(_ view: some View, _ name: String, large: Bool) throws {
            let content = view.frame(width: large ? 430 : 660).padding(14).background(VPColor.abyss)
                .environment(\.colorScheme, .dark)
                .environment(\.dynamicTypeSize, large ? .accessibility5 : .large)
            let image = try #require(ImageRenderer(content: content).uiImage)
            try #require(image.pngData()).write(to: URL(fileURLWithPath: path).appending(path: name + ".png"))
        }
        for large in [false, true] {
            let suffix = large ? "-large" : "-regular"
            let local = CatalogLocaleCard(title: "On this device", locale: locale, editable: true) { _ in }
            try render(local, "device" + suffix, large: large)
            let shared = CatalogLocaleCard(title: "YAWF · Evening", locale: locale, editable: false, isProfile: true) { _ in }
            try render(shared, "restricted" + suffix, large: large)
            try render(CatalogLocaleChoices(field: .language, locale: locale) { _ in }, "languages" + suffix, large: large)
            try render(CatalogLocaleChoices(field: .region, locale: locale) { _ in }, "regions" + suffix, large: large)
        }
    }
    #endif
}
