import Foundation
import Testing
@testable import VPStudio

/// A season answered from memory, with its reads counted.
private final class SeasonCatalogStub: MetadataProvider, @unchecked Sendable {
    enum Reply { case rows([Episode]), failure, hangs }
    private let lock = NSLock()
    private var count = 0
    private let identity: (id: String, tmdb: Int?)
    private let reply: Reply
    var seasonReads: Int { lock.withLock { count } }

    init(_ reply: Reply, id: String = "series-omdb-tt7000001", tmdb: Int? = nil) {
        self.reply = reply
        identity = (id, tmdb)
    }

    private func season() async throws -> [Episode] {
        lock.withLock { count += 1 }
        switch reply {
        case .rows(let rows): return rows
        case .failure: throw URLError(.badServerResponse)
        case .hangs:
            try await Task.sleep(for: .seconds(60))
            return []
        }
    }

    func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] { try await self.season() }
    func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] { try await self.season() }
    func getDetail(id: String, type: MediaType) async throws -> MediaItem {
        var item = MediaItem(id: identity.id, type: type, title: "Tide House")
        item.tmdbId = identity.tmdb
        return item
    }
    private var none: MetadataSearchResult { MetadataSearchResult(items: [], page: 1, totalPages: 1, totalResults: 0) }
    func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult { none }
    func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult { none }
    func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult { none }
    func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult { none }
    func getGenres(type: MediaType) async throws -> [Genre] { [] }
}

@Suite("Two catalogs list one season")
struct EpisodeListReconciliationTests {
    private static let series = "series-omdb-tt7000001"
    private static let today = ReleaseCalendarDay(rawValue: "2026-12-27")!

    private static func omdb(_ number: Int, _ title: String?, _ date: String?) -> Episode {
        Episode(id: "episode-omdb-tt900000\(number)", mediaId: series, seasonNumber: 1, episodeNumber: number,
                title: title, airDate: date)
    }
    private static func tmdb(_ number: Int, _ title: String?, _ date: String?, season: Int = 1, show: Int = 501) -> Episode {
        Episode(id: "\(show)-s\(season)e\(number)", mediaId: "series-tmdb-\(show)", seasonNumber: season, episodeNumber: number,
                title: title, overview: "Synopsis \(number)", airDate: date, stillPath: "/\(number).jpg", runtime: 50)
    }
    private static let first = omdb(1, "Low Water", "2026-12-14")
    private static let pair = [tmdb(1, "Low Water", "2026-12-14"), tmdb(2, "The Bell", "2026-12-21")]

    private static func provider(_ primary: SeasonCatalogStub?, _ other: SeasonCatalogStub?) -> CompositeMetadataProvider {
        CompositeMetadataProvider(omdbProvider: primary, tmdbProvider: other)
    }
    private static func other(_ reply: SeasonCatalogStub.Reply, id: String = series) -> SeasonCatalogStub {
        SeasonCatalogStub(reply, id: id, tmdb: 501)
    }

    // MARK: Which list is shown

    /// OMDb lists one episode, TMDB two: both are shown, the first with the
    /// identity its history and downloads already use.
    @Test func theSecondReleasedEpisodeIsAddedFromTheFullerCatalog() async throws {
        let other = Self.other(.rows(Self.pair))
        let rows = try await Self.provider(SeasonCatalogStub(.rows([Self.first])), other)
            .getEpisodes(id: Self.series, type: .series, season: 1)
        try #require(rows.count == 2)
        #expect(rows[0] == Self.first)
        #expect(rows[1].id == "\(Self.series)-s01e02" && rows[1].mediaId == Self.series)
        #expect(rows[1].title == "The Bell" && rows[1].airDate == "2026-12-21" && rows[1].stillPath == "/2.jpg")
        #expect(EpisodePlaybackCoordinate(episodeID: rows[1].id) == EpisodePlaybackCoordinate(season: 1, episode: 2))
        #expect(other.seasonReads == 1)
    }

    @Test func aFullerPrimaryListIsUnchangedByAShorterCatalog() async throws {
        let listed = [Self.first, Self.omdb(2, "The Bell", "2026-12-21")]
        let rows = try await Self.provider(SeasonCatalogStub(.rows(listed)), Self.other(.rows([Self.pair[0]])))
            .getEpisodes(id: Self.series, type: .series, season: 1)
        #expect(rows == listed)
    }

    @Test func oneConfiguredCatalogStillAnswersAlone() async throws {
        let omdbOnly = try await Self.provider(SeasonCatalogStub(.rows([Self.first])), nil)
            .getEpisodes(id: Self.series, type: .series, season: 1)
        let tmdbOnly = try await Self.provider(nil, Self.other(.rows(Self.pair)))
            .getEpisodes(id: Self.series, type: .series, season: 1)
        #expect(omdbOnly == [Self.first] && tmdbOnly == Self.pair)
    }

    /// A TMDB-identified title stays TMDB's; a calendar must not spend OMDb's
    /// daily allowance.
    @Test func aTMDBIdentifiedSeriesDoesNotAskOMDb() async throws {
        let omdb = SeasonCatalogStub(.rows([Self.first]))
        let rows = try await Self.provider(omdb, Self.other(.rows(Self.pair)))
            .getEpisodes(id: "series-tmdb-501", type: .series, season: 1)
        #expect(rows == Self.pair && omdb.seasonReads == 0)
    }

    // MARK: Failure, delay and cancellation

    @Test func eitherCatalogCanFailWithoutLosingTheOther() async throws {
        let primaryOnly = try await Self.provider(SeasonCatalogStub(.rows([Self.first])), Self.other(.failure))
            .getEpisodes(id: Self.series, type: .series, season: 1)
        let otherOnly = try await Self.provider(SeasonCatalogStub(.failure), Self.other(.rows(Self.pair)))
            .getEpisodes(id: Self.series, type: .series, season: 1)
        #expect(primaryOnly == [Self.first] && otherOnly == Self.pair)
    }

    @Test(.timeLimit(.minutes(1))) func aSlowCatalogDoesNotHoldBackTheListInHand() async throws {
        let started = ContinuousClock.now
        let rows = try await Self.provider(SeasonCatalogStub(.rows([Self.first])), Self.other(.hangs))
            .getEpisodes(id: Self.series, type: .series, season: 1)
        #expect(rows == [Self.first])
        #expect(started.duration(to: .now) < .seconds(20))
    }

    /// What the short wait missed arrives with the details, under the same identity.
    @Test func theLateFillAddsTheMissingEpisodeAndKeepsTheRowsIdentity() async throws {
        let provider = Self.provider(SeasonCatalogStub(.rows([Self.first])), Self.other(.rows(Self.pair)))
        let filled = await provider.fillEpisodeDetails([Self.first], id: Self.series, type: .series, season: 1)
        let listed = try await provider.getEpisodes(id: Self.series, type: .series, season: 1)
        #expect(filled.map(\.id) == listed.map(\.id))
        #expect(filled.first?.id == Self.first.id && filled.map(\.stillPath) == ["/1.jpg", "/2.jpg"])
        let again = await provider.fillEpisodeDetails(filled, id: Self.series, type: .series, season: 1)
        #expect(again == filled)
    }

    @Test(.timeLimit(.minutes(1))) func leavingTheTitleCancelsTheComparison() async {
        let provider = Self.provider(SeasonCatalogStub(.rows([Self.first])), Self.other(.hangs))
        let read = Task { try await provider.getEpisodes(id: Self.series, type: .series, season: 1) }
        read.cancel()
        await #expect(throws: CancellationError.self) { try await read.value }
    }

    // MARK: What may not be added

    @Test(arguments: ["series-omdb-tt7000002", "series-tmdb-501"])
    func aCatalogEntryForAnotherOrUnconfirmedTitleAddsNothing(identity: String) async throws {
        let provider = Self.provider(SeasonCatalogStub(.rows([Self.first])), Self.other(.rows(Self.pair), id: identity))
        let rows = try await provider.getEpisodes(id: Self.series, type: .series, season: 1)
        let filled = await provider.fillEpisodeDetails(rows, id: Self.series, type: .series, season: 1)
        #expect(rows == [Self.first] && filled.map(\.id) == [Self.first.id])
    }

    @Test func rowsBelongingToAnotherSeriesAddNothing() async throws {
        let foreign = [Self.pair[0], Self.tmdb(2, "The Bell", "2026-12-21", show: 777)]
        let rows = try await Self.provider(SeasonCatalogStub(.rows([Self.first])), Self.other(.rows(foreign)))
            .getEpisodes(id: Self.series, type: .series, season: 1)
        #expect(rows == [Self.first])
    }

    @Test func onlyReleasedDistinctEpisodesOfThisSeasonAreAdded() {
        let candidates = Self.pair + [
            Self.tmdb(2, "The Bell, again", "2026-12-21"),
            Self.tmdb(0, "Preview", "2026-12-01"),
            Self.tmdb(3, "Episode 3", nil),
            Self.tmdb(4, "Next Week", "2026-12-28"),
            Self.tmdb(5, "Bad date", "2026-02-30"),
            Self.tmdb(6, "Season two", "2026-12-20", season: 2),
            Self.tmdb(20_000, "Out of range", "2026-12-20")
        ]
        let rows = EpisodeListReconciliation.adding(candidates, to: [Self.first], season: 1, today: Self.today)
        #expect(rows.map(\.episodeNumber) == [1, 2] && rows.last?.title == "The Bell")
    }

    /// Same show, another numbering: nothing shared, or shared numbers that
    /// name other episodes on other dates.
    @Test func aDifferentEpisodeNumberingAddsNothing() {
        let absolute = [Self.tmdb(11, "Low Water", "2026-12-14"), Self.tmdb(12, "The Bell", "2026-12-21")]
        let shifted = [Self.tmdb(1, "Prologue", "2026-10-01"), Self.tmdb(2, "Low Water", "2026-12-14")]
        for candidates in [absolute, shifted, []] {
            #expect(EpisodeListReconciliation.adding(candidates, to: [Self.first], season: 1, today: Self.today) == [Self.first])
        }
    }

    @Test func aPlaceholderOrARegionalDateDoesNotCountAsAnotherNumbering() {
        let placeholder = Self.omdb(1, "Episode #1.1", nil)
        let translated = Self.omdb(1, "Marée basse", "2026-12-15")
        for listed in [placeholder, translated] {
            let rows = EpisodeListReconciliation.adding(Self.pair, to: [listed], season: 1, today: Self.today)
            #expect(rows.map(\.episodeNumber) == [1, 2] && rows.first == listed)
        }
    }

    @Test func aGapIsFilledInOrderAndAnUnknownPrimaryRowStays() {
        let listed = [Self.first, Self.omdb(3, "Salt", "2026-12-26")]
        let rows = EpisodeListReconciliation.adding(Self.pair, to: listed, season: 1, today: Self.today)
        #expect(rows.map(\.episodeNumber) == [1, 2, 3] && rows[0] == listed[0] && rows[2] == listed[1])
    }

    // MARK: How long a list is kept

    @Test func onlyAnAiringSeasonIsKeptBriefly() async {
        #expect(EpisodeListFreshness.isAiring([Self.first], today: Self.today))
        #expect(EpisodeListFreshness.isAiring([Self.omdb(1, "Low Water", nil)], today: Self.today))
        #expect(EpisodeListFreshness.isAiring([Self.omdb(1, "Low Water", "2027-03-01")], today: Self.today))
        #expect(!EpisodeListFreshness.isAiring([Self.omdb(1, "Low Water", "2026-11-28")], today: Self.today))
        #expect(!EpisodeListFreshness.isAiring([], today: Self.today))
        let cache = MetadataResponseCache()
        let ended = await cache.lifetime(of: [Self.omdb(1, "Low Water", "2011-04-17")], class: .seasons)
        let airing = await cache.lifetime(of: [Self.omdb(1, "Low Water", "2099-01-01")], class: .seasons)
        #expect(ended == .seconds(3600) && airing == .seconds(900))
    }

    @Test func returningToTheSeasonRepeatsNoRequest() async throws {
        let configuration = MetadataProviderConfiguration(omdbApiKey: "fixture", tmdbApiKey: "fixture")
        let cache = MetadataResponseCache()
        let primary = SeasonCatalogStub(.rows([Self.first])), other = Self.other(.rows(Self.pair))
        let nested = CachingMetadataProvider(wrapping: other, configuration: configuration, namespace: .legacyTMDb, cache: cache)
        let provider = CachingMetadataProvider(
            wrapping: CompositeMetadataProvider(omdbProvider: primary, tmdbProvider: nested),
            configuration: configuration, cache: cache)
        for _ in 0..<3 {
            let rows = try await provider.getEpisodes(id: Self.series, type: .series, season: 1)
            let filled = await provider.fillEpisodeDetails(rows, id: Self.series, type: .series, season: 1)
            #expect(rows.count == 2 && filled.count == 2)
        }
        #expect(primary.seasonReads == 1 && other.seasonReads == 1)
    }

    /// OMDb replies are kept for a day; an airing season asks for a younger one.
    @Test func anOldStoredReplyIsReadAgainOnlyWhenAYoungerOneIsRequired() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OMDbSharedResponseStore(directoryURL: directory)
        let one = Data("one episode".utf8), two = Data("two episodes".utf8)
        _ = try await store.data(for: "season") { one }
        let young = try await store.data(for: "season", maximumAge: 900) { two }
        let refreshed = try await store.data(for: "season", maximumAge: 0) { two }
        let kept = try await store.data(for: "season") { one }
        #expect(young == one && refreshed == two && kept == two)
    }
}

#if os(visionOS)
/// The title page showed one row; the second arrives late, with its saved place.
@MainActor
@Suite("A late episode on the title page")
struct LateEpisodeOnTitlePageTests {
    private struct Provider: DetailMetadataProviding, EpisodeDetailFilling {
        let listed: [Episode], filled: [Episode]
        /// The fill answers only after the test has seen the short list.
        let gate = AsyncStream.makeStream(of: Void.self)
        func getDetail(id: String, type: MediaType) async throws -> MediaItem {
            MediaItem(id: "series-omdb-tt7000001", type: type, title: "Tide House")
        }
        func getSeasons(id: String, type: MediaType) async throws -> [Season] {
            [Season(id: 1, seasonNumber: 1, name: "Season 1", episodeCount: 0)]
        }
        func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] { listed }
        func getRecommendations(tmdbId: Int, type: MediaType, page: Int) async throws -> MetadataSearchResult {
            MetadataSearchResult(items: [], page: 1, totalPages: 1, totalResults: 0)
        }
        func fillEpisodeDetails(_ episodes: [Episode], id: String, type: MediaType, season: Int) async -> [Episode] {
            for await _ in gate.stream { break }
            return filled
        }
    }

    private static let series = "series-omdb-tt7000001"
    private static let first = Episode(id: "episode-omdb-tt9000001", mediaId: series, seasonNumber: 1, episodeNumber: 1,
                                       title: "Low Water", airDate: "2026-12-14")
    private static let second = Episode(id: "\(series)-s01e02", mediaId: series, seasonNumber: 1, episodeNumber: 2,
                                        title: "The Bell", airDate: "2026-12-21")

    /// The page as it is before TMDB answers.
    private func openedPage(watched: [(Episode, progress: Double, hoursAgo: Double)]) async throws -> (DetailViewModel, Provider) {
        let app = IsolatedAppState.make()
        for (episode, progress, hoursAgo) in watched {
            try await app.database.saveWatchHistory(WatchHistory(id: "saved-\(episode.episodeNumber)", mediaId: Self.series,
                episodeId: episode.id, title: episode.title ?? "", progress: progress, duration: 3000,
                watchedAt: Date(timeIntervalSinceNow: -hoursAgo * 3600), isCompleted: false), catalogEpisode: episode)
        }
        let provider = Provider(listed: [Self.first], filled: [Self.first, Self.second])
        let model = DetailViewModel(appState: app, metadataConfigurationProviderFactory: { _ in provider },
            indexerManager: StubIndexerManager(), debridManager: StubDebridManager(), downloadManager: StubDownloadManager())
        await model.loadDetail(preview: .init(id: Self.series, type: .series, title: "Tide House"),
            configuration: MetadataProviderConfiguration(omdbApiKey: "fixture", tmdbApiKey: "fixture"))
        #expect(model.episodes.map(\.id) == [Self.first.id])
        return (model, provider)
    }

    private func wait(until done: () -> Bool) async throws {
        for _ in 0..<200 where !done() { try await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func aLateEpisodeAppearsWithoutMovingTheSelectionAndShowsItsSavedPlace() async throws {
        let (model, provider) = try await openedPage(watched: [(Self.first, 120, 1), (Self.second, 300, 2)])
        defer { model.cancelInFlightWork() }
        #expect(model.selectedEpisode?.id == Self.first.id && model.playbackHistory(for: Self.second) == nil)
        provider.gate.continuation.yield()
        try await wait { model.playbackHistory(for: Self.second) != nil }
        #expect(model.episodes.map(\.id) == [Self.first.id, Self.second.id])
        #expect(model.playbackHistory(for: Self.second)?.progress == 300)
        #expect(model.playbackHistory(for: Self.first)?.progress == 120)
        #expect(model.selectedEpisode?.id == Self.first.id)
    }

    /// The viewer last watched the episode the short list lacks. The page says
    /// it is missing only until the late row lists it.
    @Test func theLateRowEndsTheMissingEpisodeNotice() async throws {
        let (model, provider) = try await openedPage(watched: [(Self.second, 300, 1)])
        defer { model.cancelInFlightWork() }
        #expect(model.selectedEpisode?.id == Self.second.id && model.savedEpisodeGuideIssue == .episodeMissing)
        provider.gate.continuation.yield()
        try await wait { model.episodes.count == 2 }
        #expect(model.episodes.map(\.id) == [Self.first.id, Self.second.id])
        #expect(model.savedEpisodeGuideIssue == nil)
        #expect(model.selectedEpisode?.id == Self.second.id && model.primaryPlaybackResumeTime == 300)
    }
}
#endif
