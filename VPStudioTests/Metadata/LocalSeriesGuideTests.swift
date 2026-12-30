import Foundation
import Testing
@testable import VPStudio

@Suite("Local series guides and next episode")
struct LocalSeriesGuideTests {
    @Test(arguments: [false, true])
    func theParentGuideCanContinueIntoTheSequelWithoutAServer(tmdb: Bool) async throws {
        let fixture = LocalGuideFixture()
        let provider = fixture.service(tmdb: tmdb)
        let series = tmdb ? "series-tmdb-30984" : "series-omdb-tt0434665"
        let seasons = try await provider.getSeasons(id: series, type: .series)
        #expect(seasons.filter { $0.seasonNumber > 0 }.map(\.seasonNumber) == Array(1...18))
        #expect(Set(seasons.map(\.id)).count == seasons.count)
        #expect(EpisodeSeasonGuide(seasons: seasons, selectedNumber: 17)
            .matching("Thousand-Year").map(\.seasonNumber) == [17, 18])
        #expect(fixture.reads.allSatisfy { !$0.contains("/season/") })

        let catalog = PlayerEpisodeCatalog(
            episodes: { try await provider.getEpisodes(id: series, type: .series, season: $0) },
            seasons: { try await provider.getSeasons(id: series, type: .series) },
            seriesAliases: [series])
        let first = try #require(try await catalog.successor(season: 16, episode: 2))
        #expect(first.episodeId == "30984-s17e1")
        let another = try #require(try await catalog.successor(season: 17, episode: 4))
        #expect(another.episodeId == "30984-s18e1")
        let rows = try await provider.getEpisodes(id: series, type: .series, season: 17)
        let selected = try #require(rows.last)
        #expect(selected.id == "30984-s17e4" && selected.mediaId == series)
        #expect(selected.title == "The Fourth Chapter" && selected.airDate == "2022-10-31")
        if tmdb { #expect(selected.stillPath == "/fourth.jpg" && selected.runtime == 24) }
        let source = PlaybackSourceQuery(imdbID: "tt0434665", type: .series, season: selected.seasonNumber,
                                         episode: selected.episodeNumber, title: "Bleach", year: 2004).providerQuery
        #expect(source.imdbID == "tt14986406" && source.season == 1 && source.episode == 4)
        let lookup = try #require(SubtitleCatalogLookup.resolve(imdbID: "tt0434665", tmdbID: tmdb ? 30984 : nil,
            mediaTitle: "Bleach", fallbackQuery: "", episodeID: selected.id, catalogCoordinate: nil, requiresEpisode: true))
        let captions = try #require(lookup.yawfSearchRequest(title: "Bleach", languages: ["en"]))
        #expect(captions.season == 1 && captions.episode == 4 && lookup.imdbID == source.imdbID)
        #expect(!fixture.reads.contains { $0.hasSuffix("/season/17") || $0.hasSuffix("/season/18") })
        #expect(fixture.reads.contains { $0.hasSuffix("/season/2") })
    }

    @Test(arguments: [false, true])
    func aColdEpisodeReadAndASeparateSequelVisitKeepDistinctHistoryKeys(tmdb: Bool) async throws {
        let fixture = LocalGuideFixture()
        let service = fixture.service(tmdb: tmdb)
        let parent = tmdb ? "tmdb-30984" : "tt0434665"
        let child = tmdb ? "tmdb-215105" : "tt14986406"
        let restored = try await service.getEpisodes(id: parent, type: .series, season: 17)
        let independent = try await service.getEpisodes(id: child, type: .series, season: 1)
        #expect(restored.last?.id == "30984-s17e4" && restored.count == 4)
        #expect(restored.last?.title == independent.last?.title)
        #expect(independent.last?.seasonNumber == 1 && independent.last?.id != restored.last?.id)
        #expect(independent.last?.mediaId != restored.last?.mediaId)
    }

    @Test(arguments: [false, true])
    @MainActor
    func switchingTabsKeepsTheSelectedSequelSeasonAndTheSavedTimeUnderTheOriginalTitle(useFallback: Bool) async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let secrets = TestSecretStore()
        let app = AppState(database: database, secretStore: secrets,
            settingsManager: SettingsManager(database: database, secretStore: secrets))
        // Local Details requires OMDb. Exercise TMDB in its actual
        // fallback role, when OMDb can identify the series but has no guide.
        let fixture = LocalGuideFixture(useFallback ? "noOMDbGuide" : "")
        let configuration = MetadataProviderConfiguration(omdbApiKey: "fixture", tmdbApiKey: useFallback ? "fixture" : nil)
        let omdb = fixture.service(tmdb: false)
        let provider: any DetailMetadataProviding
        if useFallback {
            provider = CompositeMetadataProvider(omdbProvider: omdb, tmdbProvider: fixture.service(tmdb: true))
        } else {
            provider = try #require(omdb as? any DetailMetadataProviding)
        }
        let preview = MediaPreview(id: useFallback ? "series-tmdb-30984" : "series-omdb-tt0434665",
            type: .series, title: "Bleach", episodeId: "30984-s17e4", seasonNumber: 17, episodeNumber: 4)
        app.selectedTab = .search
        app.openSearchDetail(preview, initialAction: .browseEpisodes)
        func enter() async throws -> DetailViewModel {
            let model = DetailViewModel(appState: app, metadataConfigurationProviderFactory: { _ in provider },
                indexerManager: StubIndexerManager(), debridManager: StubDebridManager(), downloadManager: StubDownloadManager())
            let route = try #require(app.searchDetailSelection)
            let origin = DetailBrowserOrigin(context: app.relatedTitleNavigation.context(for: .search), entryID: nil)
            await model.loadBrowserDetail(preview: route, action: app.searchDetailInitialAction,
                origin: origin, returningFromPlayback: false, configuration: configuration)
            #expect(!model.torrentSearch.didSearch && app.activePlayerSession == nil)
            return model
        }
        let original = try await enter()
        #expect(original.selectedSeason == 17 && original.selectedEpisode?.id == "30984-s17e4")
        await original.loadSeason(18, configuration: configuration)
        let selected = try #require(original.episodes.first)
        try #require(selected.id == "30984-s18e1" && original.selectEpisodeFromVisibleGuide(selected))
        original.cancelInFlightWork()
        app.selectedTab = .downloads
        let parent = "series-omdb-tt0434665"
        try await database.saveWatchHistory(.init(id: "saved", mediaId: parent, episodeId: selected.id,
            title: "Bleach", progress: 115, duration: 1440, watchedAt: .now.addingTimeInterval(10), isCompleted: false),
            catalogEpisode: selected)
        app.selectedTab = .search
        let restored = try await enter()
        defer { restored.cancelInFlightWork() }
        #expect(restored.selectedSeason == 18 && restored.selectedEpisode?.id == selected.id)
        #expect(restored.episodeRailRestorationID == selected.id && restored.primaryPlaybackResumeTime == 115)
        #expect(try await database.fetchWatchHistory().map(\.mediaId) == [parent])
        #expect(fixture.reads.contains(useFallback ? "/3/tv/215105/season/1" : "tt14986406/season/1"))
        #expect(fixture.reads.contains(useFallback ? "/3/tv/215105/season/2" : "tt14986406/season/2"))
    }

    @Test @MainActor func aTMDBKeyAloneOpensSeriesDetailsWithTheIMDbIdentity() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let secrets = TestSecretStore()
        let app = AppState(database: database, secretStore: secrets,
            settingsManager: SettingsManager(database: database, secretStore: secrets))
        let fixture = LocalGuideFixture()
        let provider = try #require(fixture.service(tmdb: true) as? any DetailMetadataProviding)
        let model = DetailViewModel(appState: app, metadataConfigurationProviderFactory: { _ in provider },
            indexerManager: StubIndexerManager(), debridManager: StubDebridManager(), downloadManager: StubDownloadManager())
        defer { model.cancelInFlightWork() }
        await model.loadDetail(preview: .init(id: "series-tmdb-30984", type: .series, title: "Bleach"),
                               configuration: .init(tmdbApiKey: "fixture"))
        #expect(model.error == nil)
        // The IMDb identity sources and sync use comes from TMDB's external IDs.
        #expect(IMDbIdentifierPolicy.appScopedID(in: model.mediaItem?.id ?? "") == "tt0434665")
        #expect(fixture.reads.contains { $0.hasPrefix("/3/tv/30984") })
        #expect(app.activePlayerSession == nil && !model.torrentSearch.didSearch)
    }

    @Test func tmdbCanOpenTheIMDbIdentityUsedByThePlayerEvenForAnUnrelatedSeries() async throws {
        let fixture = LocalGuideFixture()
        let service = fixture.service(tmdb: true)
        let rows = try await service.getEpisodes(id: "tt1234567", type: .series, season: 1)
        let seasons = try await service.getSeasons(id: "series-omdb-tt1234567", type: .series)
        #expect(rows.last?.id == "77-s1e4" && seasons.count == 1)
        #expect(fixture.reads.filter { $0.contains("/find/") }.count == 1)
        #expect(!fixture.reads.contains { $0.contains("215105") })
    }

    @Test(arguments: [false, true], ["shortParent", "wrongChild", "missingChild"])
    func anUnverifiedContinuationNeverHidesTheOriginalOrInventsASequel(tmdb: Bool, failure: String) async throws {
        let fixture = LocalGuideFixture(failure)
        let service = fixture.service(tmdb: tmdb)
        let parent = tmdb ? "tmdb-30984" : "tt0434665"
        let seasons = try await service.getSeasons(id: parent, type: .series)
        #expect(seasons.last?.seasonNumber == (failure == "shortParent" ? 15 : 16))
        let unsupported = try? await service.getEpisodes(id: parent, type: .series, season: 17)
        #expect(unsupported?.isEmpty != false)
        #expect(!fixture.reads.contains { $0.contains("/season/") })
    }

    @Test(arguments: [false, true])
    func aDifferentSeriesWithTheSameNameCannotClaimTheParent(tmdb: Bool) async throws {
        let fixture = LocalGuideFixture("wrongParent")
        let service = fixture.service(tmdb: tmdb)
        await #expect(throws: (any Error).self) {
            try await service.getSeasons(id: tmdb ? "tmdb-30984" : "tt0434665", type: .series)
        }
        #expect(fixture.reads.count == 1)
    }

    @Test(arguments: ["wrongShow", "wrongSeasonID", "shortSeason", "repeatID"])
    func tmdbRowsMustAgreeWithTheDeclaredSeasonAndSeries(_ failure: String) async throws {
        let fixture = LocalGuideFixture(failure)
        let service = fixture.service(tmdb: true)
        await #expect(throws: TMDBError.invalidResponse) {
            try await service.getEpisodes(tmdbId: 30984, season: 17)
        }
        #expect(fixture.reads.last == "/3/tv/215105/season/1")
    }

    @Test func theNextSeasonReusesOnlyTheConfirmedDeclarationAndRefreshRechecksBothTitles() async throws {
        let fixture = LocalGuideFixture()
        let service = fixture.service(tmdb: true)
        _ = try await service.getSeasons(tmdbId: 30984)
        _ = try await service.getEpisodes(tmdbId: 30984, season: 17)
        _ = try await service.getEpisodes(tmdbId: 30984, season: 18)
        #expect(fixture.reads == ["/3/tv/30984", "/3/tv/215105", "/3/tv/215105/season/1", "/3/tv/215105/season/2"])
        let refreshed = try await EpisodeCatalogReadPolicy.$freshSeason.withValue(17) {
            try await service.getEpisodes(tmdbId: 30984, season: 17)
        }
        #expect(refreshed.last?.id == "30984-s17e4")
        #expect(Array(fixture.reads.suffix(3)) == ["/3/tv/30984", "/3/tv/215105", "/3/tv/215105/season/1"])
    }

    @Test func anUnconfirmedIMDbLookupCannotSupplyGuideRowsOrPoisonTheNextRead() async throws {
        let fixture = LocalGuideFixture()
        let provider = fixture.service(tmdb: true)
        await #expect(throws: TMDBError.invalidResponse) {
            try await provider.getEpisodes(id: "tt7654321", type: .series, season: 1)
        }
        #expect(!fixture.reads.contains { $0.contains("/season/") })
        let rows = try await provider.getEpisodes(id: "tt1234567", type: .series, season: 1)
        #expect(rows.last?.id == "77-s1e4")
    }

    @Test(arguments: [false, true], ["gap", "wrongSeason", "duplicate"])
    func inconsistentEpisodesDoNotBecomeADifferentBookmark(tmdb: Bool, failure: String) async throws {
        let fixture = LocalGuideFixture(failure)
        let service = fixture.service(tmdb: tmdb)
        await #expect(throws: (any Error).self) {
            try await service.getEpisodes(id: tmdb ? "tmdb-30984" : "tt0434665", type: .series, season: 17)
        }
        #expect(fixture.reads.last?.hasSuffix("/season/1") == true)
    }
}

private final class LocalGuideFixture: @unchecked Sendable {
    private let failure: String
    private let lock = NSLock()
    private var paths: [String] = []
    var reads: [String] { lock.withLock { paths } }

    init(_ failure: String = "") { self.failure = failure }

    func service(tmdb: Bool) -> any MetadataProvider {
        let session = URLProtocolHarness.makeSession(handler: respond)
        if tmdb { return TMDBService(apiKey: "fixture", session: session) }
        return OMDbService(apiKey: "fixture", session: session)
    }

    private func respond(_ request: URLRequest) throws -> (HTTPURLResponse, Data) {
        let url = try #require(request.url)
        let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        func param(_ name: String) -> String? { parts?.first { $0.name == name }?.value }
        let tmdb = url.host == "api.themoviedb.org"
        #expect(request.httpMethod == "GET" && (tmdb || url.host == "www.omdbapi.com"))
        let path = tmdb ? url.path : (param("i") ?? "") + (param("Season").map { "/season/" + $0 } ?? "")
        lock.withLock { paths.append(path) }
        let child = path.contains("/215105") || path.hasPrefix("tt14986406")
        let other = path.contains("/77")
        let count = other ? 1 : child ? 2 : failure == "shortParent" ? 15 : 16
        let mismatch = child ? failure == "wrongChild" : failure == "wrongParent"
        let imdb = mismatch ? "tt9999999" : other ? "tt1234567" : child ? "tt14986406" : "tt0434665"
        let id = other ? 77 : child ? 215105 : 30984
        let name = child ? "Bleach: Thousand-Year Blood War" : "Bleach"
        let payload: [String: Any]
        if child && failure == "missingChild" { throw URLError(.timedOut) }
        if path.hasSuffix("/recommendations") {
            payload = ["page": 1, "results": [], "total_pages": 1, "total_results": 0]
        } else if path.contains("/find/") {
            let found = path.hasSuffix("tt0434665") ? 30984 : 77
            payload = ["movie_results": [], "tv_results": [["id": found, "name": "Bleach"]]]
        } else if path.contains("/season/") {
            let season = try #require(Int(url.lastPathComponent) ?? param("Season").flatMap(Int.init))
            let returned = failure == "wrongSeason" ? season + 1 : season
            let numbers: [Int] = switch failure {
            case "gap": [1, 3, 4, 5]
            case "duplicate": [1, 2, 2, 4]
            case "shortSeason": [1, 2, 3]
            default: Array(1...(season == 16 ? 2 : 4))
            }
            let rows = numbers.map { n -> [String: Any] in
                let title = n == 4 ? "The Fourth Chapter" : "Chapter \(n)"
                if tmdb {
                    return ["id": self.failure == "repeatID" ? 10000 : 10000 + n, "season_number": season,
                            "show_id": self.failure == "wrongShow" ? 99 : id, "episode_number": n, "name": title,
                            "still_path": "/fourth.jpg", "runtime": 24, "air_date": "2022-10-31"]
                }
                return ["Episode": "\(n)", "Title": title, "Released": "2022-10-31", "imdbID": "tt987654\(n)"]
            }
            let seasonID = failure == "wrongSeasonID" ? 606 : id * 100 + season
            payload = tmdb ? ["id": seasonID, "season_number": returned, "episodes": rows]
                : ["Season": "\(returned)", "Episodes": rows, "Response": "True"]
        } else if tmdb {
            let seasons = (1...count).map { n -> [String: Any] in
                ["id": id * 100 + n, "season_number": n, "name": "Season \(n)", "episode_count": n == 16 ? 2 : 4]
            }
            payload = ["id": id, "name": name, "external_ids": ["imdb_id": imdb], "seasons": seasons]
        } else {
            payload = ["Title": name, "Type": "series", "imdbID": imdb, "totalSeasons": failure == "noOMDbGuide" ? "N/A" : "\(count)", "Response": "True"]
        }
        return (try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)),
                try JSONSerialization.data(withJSONObject: payload))
    }
}
