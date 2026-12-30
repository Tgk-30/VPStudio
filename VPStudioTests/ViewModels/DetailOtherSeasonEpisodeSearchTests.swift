import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@Suite("Find an episode title across seasons", .serialized)
@MainActor
struct DetailOtherSeasonEpisodeSearchTests {
    private static let series = MediaItem(id: "series-omdb-tt1234567", type: .series, title: "Fixture Series")
    private let configuration = MetadataProviderConfiguration()

    @Test func titleSearchFindsAnotherSeasonWithoutChangingSelectionOrHistory() async throws {
        let (model, app, provider) = try await fixture()
        let first = Self.episode(season: 1, title: "Opening")
        let saved = SeriesViewingPosition(seasonNumber: 1, episodeNumber: 1, episodeID: first.id, updatedAt: Date())
        try await app.database.saveSeriesViewingPosition(saved, mediaId: Self.series.id)
        let initialWatchHistory = try await app.database.fetchWatchHistory()

        let scope = model.otherSeasonEpisodeSearchScope(configuration: configuration)
        #expect(EpisodeOtherSeasonSearch(scope: scope, query: .number(2)) == nil)
        #expect(EpisodeOtherSeasonSearch(scope: scope, query: .all) == nil)
        #expect(EpisodeOtherSeasonSearch(scope: scope, query: .title([])) == nil)
        #expect(model.episodeGuideProjection(findText: "echo", hidingWatched: false).episodes.isEmpty)
        var search = try #require(EpisodeOtherSeasonSearch(scope: scope, query: PlayerEpisodeFindQuery("Écho")))
        search.beginBatch()
        let batch = try #require(search.batch)
        #expect(batch.seasons == [2, 3, 4, 5, 6, 7])
        let outcome = await model.searchOtherEpisodeSeasons(search, batch: batch, configuration: configuration)
        search.finish(batch, with: outcome)
        #expect(await provider.readSeasons == batch.seasons)
        #expect(search.matches.map(\.id) == [3])
        #expect(search.matches.first?.preview.first?.displayTitle == "S03E01 - The Echo Across the Valley")
        #expect(search.pending == [8] && search.failed.isEmpty)
        #expect(model.selectedEpisode == first && model.selectedSeason == 1)
        #expect(app.activePlayerSession == nil)
        #expect(try await app.database.fetchSeriesViewingPosition(mediaId: Self.series.id) == saved)
        #expect(try await app.database.fetchWatchHistory() == initialWatchHistory)

        search.beginBatch()
        let tail = try #require(search.batch)
        let tailResult = await model.searchOtherEpisodeSeasons(search, batch: tail, configuration: configuration)
        search.finish(tail, with: tailResult)
        #expect(await provider.readSeasons == [2, 3, 4, 5, 6, 7, 8])
        #expect(search.matches.map(\.id) == [3, 8] && search.pending.isEmpty)

        let other = try #require(search.matches.first)
        #expect(model.chooseSeasonFromGuide(other.id, configuration: configuration, restoresPreviousEpisode: false))
        for _ in 0..<100 where model.selectedSeason != other.id || model.episodes.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.episodeGuideProjection(findText: "echo", hidingWatched: false).episodes == other.preview)
        #expect(model.selectedEpisode == nil && app.activePlayerSession == nil)
        #expect(try await app.database.fetchWatchHistory() == initialWatchHistory)
    }

    @Test func missingCatalogIsRetryableWithoutSearchingCompletedSeasonsAgain() async throws {
        let (model, _, provider) = try await fixture()
        await provider.setUnavailable(3, unavailable: true)
        let scope = model.otherSeasonEpisodeSearchScope(configuration: configuration)
        var search = try #require(EpisodeOtherSeasonSearch(scope: scope, query: PlayerEpisodeFindQuery("echo")))
        search.beginBatch()
        let batch = try #require(search.batch)
        let result = await model.searchOtherEpisodeSeasons(search, batch: batch, configuration: configuration)
        search.finish(batch, with: result)
        #expect(search.matches.isEmpty)
        #expect(search.failed == [3] && search.pending == [8])
        await provider.setUnavailable(3, unavailable: false)

        search.beginBatch(retrying: true)
        let retry = try #require(search.batch)
        #expect(retry.seasons == [3])
        search.finish(batch, with: .found([], failed: []))
        #expect(search.batch == retry)
        let recovered = await model.searchOtherEpisodeSeasons(search, batch: retry, configuration: configuration)
        search.finish(retry, with: recovered)
        #expect(search.matches.map(\.id) == [3] && search.failed.isEmpty && search.pending == [8])
        #expect((await provider.readSeasons).suffix(2) == [7, 3])
    }

    @Test func aFoundTargetRejectsAReusedIDOrAConflictingEpisodeNumber() throws {
        let found = Self.episode(season: 3, title: "The Echo Across the Valley")
        let target = try #require(EpisodeOtherSeasonSearch.Target(found))
        var anotherEpisode = found
        anotherEpisode.episodeNumber += 1
        var conflictingNumber = found
        conflictingNumber.id = "another-episode-with-the-same-number"
        var anotherSeries = found
        anotherSeries.mediaId = "different-series"
        #expect(target.episode(in: [found]) == found)
        #expect(target.episode(in: [found, anotherEpisode]) == nil)
        #expect(target.episode(in: [found, conflictingNumber]) == nil)
        #expect(target.episode(in: [anotherSeries]) == nil)
    }

    @Test(arguments: [false, true])
    func choosingAFoundEpisodeRechecksItsIdentityAndOnlyRemembersTheExactRow(replaced: Bool) async throws {
        let (model, app, provider) = try await fixture()
        let first = Self.episode(season: 1, title: "Opening")
        let baseline = SeriesViewingPosition(seasonNumber: 1, episodeNumber: 1,
            episodeID: first.id, updatedAt: Date())
        try await app.database.saveSeriesViewingPosition(baseline, mediaId: Self.series.id)
        let history = try await app.database.fetchWatchHistory()
        var search = try #require(EpisodeOtherSeasonSearch(
            scope: model.otherSeasonEpisodeSearchScope(configuration: configuration), query: PlayerEpisodeFindQuery("echo")))
        search.beginBatch()
        let batch = try #require(search.batch)
        search.finish(batch, with: await model.searchOtherEpisodeSeasons(search, batch: batch, configuration: configuration))
        let found = try #require(search.matches.first?.preview.first)
        let target = try #require(EpisodeOtherSeasonSearch.Target(found))
        var replacement = found
        replacement.id = "substitute-same-coordinate"
        let substitute = try #require(EpisodeOtherSeasonSearch.Target(replacement))
        #expect(!model.chooseOtherSeasonEpisode(substitute, from: search, configuration: configuration))
        if replaced { await provider.replaceEpisode(replacement) }

        try #require(model.chooseOtherSeasonEpisode(target, from: search, configuration: configuration))
        let deadline = ContinuousClock.now + .seconds(3)
        while (model.selectedSeason != found.seasonNumber || model.isLoading(.seasonEpisodes)
               || model.isRestoringSeasonSelection), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(model.selectedSeason == found.seasonNumber)
        #expect(model.selectedEpisode == (replaced ? nil : found))
        #expect(model.episodeRailRestorationID == (replaced ? nil : found.id))
        #expect(model.unavailableEpisodeTarget?.catalogMatch == (replaced ? target : nil))
        var saved = try await app.database.fetchSeriesViewingPosition(mediaId: Self.series.id)
        while !replaced, saved?.episodeID != found.id, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
            saved = try await app.database.fetchSeriesViewingPosition(mediaId: Self.series.id)
        }
        if replaced {
            #expect(saved == baseline && model.primaryPlaybackIdentity == nil)
            #expect(model.episodes == [replacement])
        } else {
            #expect(saved?.episodeID == found.id && saved?.seasonNumber == found.seasonNumber)
            #expect(model.primaryPlaybackIdentity?.episodeID == found.id)
        }
        #expect((await provider.readSeasons).filter { $0 == found.seasonNumber }.count == 2)
        #expect(try await app.database.fetchWatchHistory() == history && app.activePlayerSession == nil)
        #expect(!model.chooseOtherSeasonEpisode(target, from: search, configuration: configuration))
    }

    @Test func aPartialSeasonShowsItsMatchesButDoesNotClaimTheSearchIsComplete() async throws {
        let (model, _, provider) = try await fixture()
        model.seasons[2].episodeCount = 2
        var search = try #require(EpisodeOtherSeasonSearch(
            scope: model.otherSeasonEpisodeSearchScope(configuration: configuration), query: PlayerEpisodeFindQuery("echo")))
        search.beginBatch()
        let batch = try #require(search.batch)
        let result = await model.searchOtherEpisodeSeasons(search, batch: batch, configuration: configuration)
        search.finish(batch, with: result)
        #expect(search.matches.map(\.id) == [3] && search.failed == [3])
        search.beginBatch(retrying: true)
        let retry = try #require(search.batch)
        let next = await model.searchOtherEpisodeSeasons(search, batch: retry, configuration: configuration)
        search.finish(retry, with: next)
        #expect(search.matches.map(\.id) == [3] && search.failed == [3])
        #expect((await provider.readSeasons).suffix(2) == [7, 3])
    }

    @Test func heldCatalogCannotPublishAfterTheGuideVisitChanges() async throws {
        let (model, app, provider) = try await fixture()
        await provider.holdNextRead()
        var search = try #require(EpisodeOtherSeasonSearch(
            scope: model.otherSeasonEpisodeSearchScope(configuration: configuration), query: PlayerEpisodeFindQuery("echo")))
        search.beginBatch()
        let snapshot = search
        let batch = try #require(snapshot.batch)
        let task = Task { await model.searchOtherEpisodeSeasons(snapshot, batch: batch, configuration: configuration) }
        for _ in 0..<100 where !(await provider.isHeld) {
            try await Task.sleep(for: .milliseconds(10))
        }
        let wasHeld = await provider.isHeld
        model.selectedSeason = 2
        model.selectedSeason = 1
        await provider.release()
        #expect(wasHeld)
        let result = await task.value
        #expect(result == .abandoned)
        #expect(await provider.readSeasons == [2])
        #expect(app.activePlayerSession == nil)
    }

    #if os(visionOS)
    @Test(arguments: [false, true]) func otherSeasonResultsAndRetryFitAtBothTextSizes(largest: Bool) throws {
        let scope = EpisodeOtherSeasonSearch.Scope(owner: .details(mediaID: Self.series.id, guideVisit: UUID(),
            dataGeneration: 0, detailGeneration: 0), currentSeason: 1, seasons: Self.seasons)
        var search = try #require(EpisodeOtherSeasonSearch(scope: scope, query: PlayerEpisodeFindQuery("echo")))
        search.beginBatch()
        let batch = try #require(search.batch)
        let episode = Self.episode(season: 3, title: "The Echo Across the Valley")
        search.finish(batch, with: .found([.init(season: Self.seasons[2], preview: [episode], count: 5)], failed: [4]))
        var activations = 0
        let width: CGFloat = largest ? 410 : 690
        let view = EpisodeOtherSeasonFinder(search: search, onSearch: { activations += 1 },
            onRetry: { activations += 1 }, onCancel: { activations += 1 }, onOpen: { _ in activations += 1 })
            .padding(24).frame(width: width, alignment: .leading)
            .background(VPColor.abyss)
            .environment(\.colorScheme, .dark)
            .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try #require(renderer.uiImage)
        #expect(image.size.width == width && image.size.height > 160 && activations == 0)
        if let out = ProcessInfo.processInfo.environment["VPSTUDIO_EPISODE_GUIDE_NAV_OUTPUT"] {
            try #require(image.pngData()).write(to: URL(fileURLWithPath: out)
                .appendingPathComponent(largest ? "other-seasons-largest.png" : "other-seasons-standard.png"))
        }
    }
    #endif

    private static let seasons = (1...8).map {
        Season(id: $0, seasonNumber: $0, name: "Season \($0)", episodeCount: 1)
    }

    private static func episode(season: Int, title: String) -> Episode {
        .init(id: "other-season-\(season)", mediaId: series.id, seasonNumber: season, episodeNumber: 1, title: title)
    }

    private func fixture() async throws -> (DetailViewModel, AppState, Catalog) {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        try await database.saveMediaItem(Self.series)
        let secrets = TestSecretStore()
        let app = AppState(database: database, secretStore: secrets,
            settingsManager: SettingsManager(database: database, secretStore: secrets))
        let provider = Catalog(series: Self.series, seasons: Self.seasons,
            inventory: (1...8).map { Self.episode(season: $0, title: $0 == 3 ? "The Echo Across the Valley"
                : $0 == 8 ? "A Final Echo" : "Opening") })
        let model = DetailViewModel(appState: app, metadataProviderFactory: { _ in provider })
        model.mediaItem = Self.series
        model.seasons = Self.seasons
        model.episodes = [Self.episode(season: 1, title: "Opening")]
        model.selectedEpisode = model.episodes.first
        return (model, app, provider)
    }

    private actor Catalog: DetailMetadataProviding {
        let series: MediaItem
        let seasons: [Season]
        private var inventory: [Episode]
        private(set) var readSeasons: [Int] = []
        private var unavailable: Set<Int> = []
        private var holdNext = false
        private var continuation: CheckedContinuation<Void, Never>?
        var isHeld: Bool { continuation != nil }

        init(series: MediaItem, seasons: [Season], inventory: [Episode]) {
            self.series = series; self.seasons = seasons; self.inventory = inventory
        }

        func getDetail(id: String, type: MediaType) async throws -> MediaItem { series }
        func getSeasons(id: String, type: MediaType) async throws -> [Season] { seasons }
        func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] {
            readSeasons.append(season)
            if holdNext {
                holdNext = false
                await withCheckedContinuation { continuation = $0 }
            }
            if unavailable.contains(season) { throw URLError(.timedOut) }
            return inventory.filter { $0.seasonNumber == season }
        }
        func release() {
            holdNext = false
            continuation?.resume()
            continuation = nil
        }
        func holdNextRead() { holdNext = true }
        func replaceEpisode(_ episode: Episode) {
            inventory.removeAll { $0.seasonNumber == episode.seasonNumber && $0.episodeNumber == episode.episodeNumber }
            inventory.append(episode)
        }
        func setUnavailable(_ number: Int, unavailable isUnavailable: Bool) {
            if isUnavailable { unavailable.insert(number) } else { unavailable.remove(number) }
        }
        func getRecommendations(tmdbId: Int, type: MediaType, page: Int) async throws -> MetadataSearchResult {
            .init(items: [], page: page, totalPages: 1, totalResults: 0)
        }
    }
}
