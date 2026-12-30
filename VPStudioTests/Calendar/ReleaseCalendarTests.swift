import Foundation
import Testing
@testable import VPStudio

private let calendarToday = ReleaseCalendarDay(rawValue: "2026-10-22")!

private func calendarMedia(_ id: Int, type: MediaType = .series) -> MediaPreview {
    MediaPreview(id: "\(type.rawValue)-tmdb-\(id)", type: type, title: "Title \(id)", tmdbId: id)
}

private actor CalendarProviderProbe: MetadataProvider {
    nonisolated let supportsReleaseCalendar = true
    private let datedSeasons: [Season]?
    private let datedEpisodes: [Int: [String]]
    var requests: [String] = []
    var active = 0
    var maximumActive = 0
    var failureMode = ""
    var episodeIDSuffix = ""
    private var isHeld = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(datedSeasons: [Season]? = nil, datedEpisodes: [Int: [String]] = [:]) {
        self.datedSeasons = datedSeasons
        self.datedEpisodes = datedEpisodes
    }

    func setFailure(_ mode: String) { failureMode = mode }
    func replaceEpisodeIdentifiers() { episodeIDSuffix = "-refreshed" }
    func hold(_ value: Bool) {
        isHeld = value
        if !value {
            let pending = waiters
            waiters = []
            for waiter in pending { waiter.resume() }
        }
    }
    private func record(_ key: String) async throws {
        requests.append(key)
        active += 1
        maximumActive = max(active, maximumActive)
        defer { active -= 1 }
        if isHeld { await withCheckedContinuation { waiters.append($0) } }
        try await Task.sleep(for: .milliseconds(2))
        if failureMode == "all" || failureMode == key { throw URLError(.cannotConnectToHost) }
    }
    func getCalendarMovieReleases(source: CalendarMovieRelease.Source) async throws -> [CalendarMovieRelease] {
        try await record(source.rawValue)
        return [CalendarMovieRelease(media: calendarMedia(1, type: .movie), date: calendarToday, source: source)]
    }
    func getSeasons(id: String, type: MediaType) async throws -> [Season] {
        try await record("seasons:\(id)")
        if let datedSeasons { return datedSeasons }
        return [0, 1, 2, 3, 3].map { Season(id: $0, seasonNumber: $0, name: "Season \($0)", episodeCount: 8) }
    }
    func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] {
        try await record("episodes:\(id):\(season)")
        let dates = datedSeasons == nil ? ["2026-10-07", "2026-10-08", "2026-10-22", "2026-11-01", "2026", "2026-02-30"]
            : datedEpisodes[season, default: []]
        return dates.enumerated().map {
            Episode(id: "\(id)-s\(season)e\($0.offset + 1)\(episodeIDSuffix)", mediaId: id, seasonNumber: season,
                episodeNumber: $0.offset + 1, airDate: $0.element)
        }
    }
    func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult { throw URLError(.unsupportedURL) }
    func getDetail(id: String, type: MediaType) async throws -> MediaItem {
        try await record("detail:\(id)")
        return MediaItem(id: id, type: type, title: "Resolved title", genres: [], tmdbId: 12)
    }
    func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult { throw URLError(.unsupportedURL) }
    func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult { throw URLError(.unsupportedURL) }
    func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult { throw URLError(.unsupportedURL) }
    func getGenres(type: MediaType) async throws -> [Genre] { [] }
}

@Suite("Civil release dates and calendar policy")
struct ReleaseCalendarPolicyTests {
    @Test func calendarPreviewsNeedSpaceForEachDayAndRespectLargeText() {
        #expect(ReleaseCalendarMonthLayout.previewLimit(windowWidth: 1_107, accessibility: false) == 0)
        #expect(ReleaseCalendarMonthLayout.previewLimit(windowWidth: 1_108, accessibility: false) == 2)
        let month = ReleaseCalendarPolicy.monthGrid(containing: ReleaseCalendarDay(rawValue: "2026-12-17")!)
        let weeks = ReleaseCalendarMonthLayout.weeks(month)
        #expect(weeks.allSatisfy { $0.count == 7 } && weeks.flatMap { $0 } == month)
        #expect(ReleaseCalendarMonthLayout.weeks([]).isEmpty)
        #expect(ReleaseCalendarMonthLayout.previewLimit(windowWidth: 1_280, accessibility: false) == 2)
        #expect(ReleaseCalendarMonthLayout.previewLimit(windowWidth: 1_600, accessibility: true) == 0)
        #expect(ReleaseCalendarMonthLayout.previewLimit(windowWidth: .nan, accessibility: false) == 0)
    }

    @Test func releaseCountsUseSingularAndPluralLabels() {
        #expect(ReleaseCalendarPolicy.countLabel(1) == "1 release")
        #expect(ReleaseCalendarPolicy.countLabel(0) == "0 releases")
        #expect(ReleaseCalendarPolicy.countLabel(2, noun: "episode") == "2 episodes")
    }
    @Test(arguments: ["2026-10-22", "2000-02-29", "2024-02-29", "0001-01-01", "9999-12-31"])
    func acceptsOnlyValidExactCivilDays(_ value: String) {
        #expect(ReleaseCalendarDay(rawValue: value)?.rawValue == value)
    }

    @Test(arguments: ["", "2026", "2026-1-01", "2026-01-1", "2026-10-22T00:00:00Z", " 2026-10-22", "2026-10-22 ",
                      "2026-00-01", "2026-13-01", "2026-04-31", "1900-02-29", "2026-02-29", "0000-01-01", "٢٠٢٦-10-22", "2026/10/22"])
    func rejectsGuessesMalformedDatesAndNormalization(_ value: String) {
        #expect(ReleaseCalendarDay(rawValue: value) == nil)
    }

    @Test func localTodayDoesNotMoveTheProviderDateAcrossTimeZones() throws {
        let instant = try #require(ISO8601DateFormatter().date(from: "2026-10-22T01:00:00Z"))
        #expect(ReleaseCalendarDay.today(now: instant, timeZone: TimeZone(identifier: "America/Los_Angeles")!).rawValue == "2026-10-21")
        #expect(ReleaseCalendarDay.today(now: instant, timeZone: TimeZone(identifier: "Asia/Tokyo")!).rawValue == "2026-10-22")
        #expect(calendarToday.label(template: "yyyyMMdd", locale: Locale(identifier: "en_US")).contains("2026"))
    }

    @Test func gridsRespectWeekStartLeapDaysYearRolloverAndDST() throws {
        let sunday = ReleaseCalendarPolicy.monthGrid(containing: calendarToday, firstWeekday: 1)
        let monday = ReleaseCalendarPolicy.monthGrid(containing: calendarToday, firstWeekday: 2)
        #expect(sunday.count == 35)
        #expect(sunday.first?.rawValue == "2026-09-27")
        #expect(sunday.last?.rawValue == "2026-10-31")
        #expect(monday.count == 35)
        #expect(monday.first?.rawValue == "2026-09-28")
        #expect(monday.last?.rawValue == "2026-11-01")
        #expect(Set(sunday).count == sunday.count)
        let leap = ReleaseCalendarPolicy.monthGrid(containing: ReleaseCalendarDay(rawValue: "2024-02-10")!)
        #expect(leap.contains { $0.rawValue == "2024-02-29" })
        #expect(ReleaseCalendarDay(rawValue: "2026-11-01")!.adding(days: -14)?.rawValue == "2026-10-18")
        #expect(ReleaseCalendarPolicy.monthOffset(1, from: ReleaseCalendarDay(rawValue: "2026-12-20")!)?.rawValue == "2027-01-01")
        #expect(ReleaseCalendarPolicy.monthOffset(-1, from: ReleaseCalendarDay(rawValue: "0001-01-01")!) == nil)
        #expect(ReleaseCalendarDay(rawValue: "9999-12-31")!.adding(days: 1) == nil)
    }

    @Test func visibleNeighborDaysKeepTheirReleasesWithoutInflatingMonthTotals() throws {
        let previous = try #require(ReleaseCalendarDay(rawValue: "2026-09-28"))
        let following = try #require(ReleaseCalendarDay(rawValue: "2026-11-01"))
        let dates = ReleaseCalendarPolicy.monthGrid(containing: calendarToday, firstWeekday: 2)
        #expect(dates.first == previous && dates.last == following)
        let show = calendarMedia(42)
        func episode(_ day: ReleaseCalendarDay, _ number: Int) -> ReleaseCalendarEntry {
            .init(media: show, date: day, episode: Episode(id: "episode-\(number)", mediaId: show.id,
                seasonNumber: 1, episodeNumber: number), movieSource: nil)
        }
        func movie(_ day: ReleaseCalendarDay) -> ReleaseCalendarEntry {
            .init(media: calendarMedia(29, type: .movie), date: day, episode: nil, movieSource: .upcoming)
        }
        let index = ReleaseCalendarDayIndex(entries: [episode(previous, 3), movie(calendarToday),
            episode(calendarToday, 4), movie(following), episode(following, 5)])
        #expect(index.entries(on: previous, kind: nil) == [episode(previous, 3)])
        #expect(index.entries(on: following, kind: nil) == [movie(following), episode(following, 5)])
        #expect(index.entries(on: following, kind: .episode) == [episode(following, 5)])
        #expect(index.entries(on: previous, kind: .movie).isEmpty)
        let month = index.month(containing: calendarToday, kind: nil)
        #expect(month.days == [calendarToday] && month.episodeCount == 1 && month.movieCount == 1 && month.count == 2)
        let movieMonth = index.month(containing: calendarToday, kind: .movie)
        #expect(movieMonth.days == [calendarToday] && movieMonth.episodeCount == 0 && movieMonth.movieCount == 1)
        #expect(index.nextDate(after: previous, kind: .movie) == calendarToday)
        #expect(index.nextDate(after: calendarToday, kind: .episode) == following)
        #expect(index.nextDate(after: following, kind: nil) == nil)
    }

    @Test func followsFavoritesAndWatchlistWithoutAliasDuplicatesOrHistory() {
        let item = MediaItem(id: "series-tmdb-12", type: .series, title: "Known show", genres: [], tmdbId: 12)
        let entries = [
            UserLibraryEntry(id: "old", mediaId: "series-tmdb-12", folderId: "x", listType: .favorites, addedAt: Date(timeIntervalSince1970: 1)),
            UserLibraryEntry(id: "new", mediaId: "series-tt1234567", folderId: "x", listType: .watchlist, addedAt: Date(timeIntervalSince1970: 2)),
            UserLibraryEntry(id: "history", mediaId: "history-only", folderId: "x", listType: .history, addedAt: .distantFuture)
        ]
        let followed = ReleaseCalendarPolicy.followedSeries(entries: entries, items: ["series-tmdb-12": item, "series-tt1234567": item, "history-only": item])
        #expect(followed.count == 1)
        #expect(followed.first?.id == "series-tt1234567")
        #expect(followed.first?.title == "Known show")
    }

    @Test func episodeDetailRouteKeepsSeriesIdentityAndExactEpisodeContext() {
        let episode = Episode(id: "ep-42", mediaId: "provider-alias", seasonNumber: 3, episodeNumber: 7, title: "A real title")
        let entry = ReleaseCalendarEntry(media: calendarMedia(12), date: calendarToday, episode: episode)
        #expect(entry.detailPreview.id == "series-tmdb-12")
        #expect(entry.detailPreview.episodeId == "ep-42")
        #expect(entry.detailPreview.seasonNumber == 3)
        #expect(entry.detailPreview.episodeNumber == 7)
        #expect(entry.detail.contains("S03E07"))
    }

    @Test func undatedFallbackKeepsTwoHighestUniqueNonSpecialSeasons() {
        let seasons = [season(-2), season(0), season(1), season(9, "2026-02-30"), season(8), season(9)]
        #expect(ReleaseCalendarPolicy.scheduledSeasonNumbers(in: seasons, today: calendarToday) == [9, 8])
        #expect(ReleaseCalendarPolicy.scheduledSeasonNumbers(in: [season(0), season(-2)], today: calendarToday).isEmpty)
    }

    @Test func upcomingOnlySeasonsUsePremiereOrderAndConsiderAnUnconfirmedPredecessor() {
        let confirmed = [season(6, "2027-01-01"), season(2, "2026-11-03"), season(7, "2026-12-01")]
        #expect(ReleaseCalendarPolicy.scheduledSeasonNumbers(in: confirmed, today: calendarToday) == [2, 7])
        #expect(ReleaseCalendarPolicy.scheduledSeasonNumbers(in: confirmed + [season(1)], today: calendarToday) == [2, 1])
    }

    @Test func anUnconfirmedSeasonCanFillTheGapWithoutDisplacingAConfirmedDate() {
        let seasons = [season(1, "2025-01-01"), season(2, "2026-09-01"), season(3, "2026-11-01"),
                       season(3, "2027-02-01"), season(4, "2026-12-01"), season(Int.max)]
        #expect(ReleaseCalendarPolicy.scheduledSeasonNumbers(in: seasons, today: calendarToday) == [2, 4, 3])
        #expect(ReleaseCalendarPolicy.scheduledSeasonNumbers(in: Array(seasons.reversed()), today: calendarToday) == [2, 4, 3])
    }

    @Test func rolloverPrioritizesPossibleRecentFinaleThenReturnsToTwoReads() {
        let seasons = [season(1, "2025-01-01"), season(2, "2026-10-08"), season(3, "2026-11-01"), season(4)]
        #expect(ReleaseCalendarPolicy.scheduledSeasonNumbers(in: seasons, today: calendarToday) == [2, 3, 1])
        let tomorrow = calendarToday.adding(days: 1)!
        #expect(ReleaseCalendarPolicy.scheduledSeasonNumbers(in: seasons, today: tomorrow) == [2, 3])
        #expect(ReleaseCalendarPolicy.scheduledSeasonNumbers(in: Array(seasons.dropLast(2)) + [season(4)],
                                                             today: tomorrow) == [2, 4])
    }

    private func season(_ number: Int, _ premiere: String? = nil) -> Season {
        Season(id: number, seasonNumber: number, name: "Season \(number)", episodeCount: 0, airDate: premiere)
    }
}

@Suite("Release calendar provider and bounded loading")
struct ReleaseCalendarServiceTests {
    @Test func canonicalIMDbFollowUsesKnownTMDBLookupWithoutChangingNavigationIdentity() async throws {
        let provider = CalendarProviderProbe()
        var media = calendarMedia(12)
        media.id = "series-tt1234567"
        let snapshot = try await ReleaseCalendarService.load(provider: provider, followed: [media], today: calendarToday)
        #expect(snapshot.entries.filter { $0.kind == .episode }.allSatisfy { $0.media.id == media.id })
        #expect(snapshot.entries.filter { $0.kind == .episode }.count == 6)
        let requests = await provider.requests
        #expect(requests.contains("seasons:series-tmdb-12"))
        #expect(!requests.contains { $0.hasPrefix("detail:") })
        #expect(!requests.contains { $0.hasSuffix(":0") || $0.hasSuffix(":1") })
        #expect(snapshot.entries.allSatisfy { $0.date >= ReleaseCalendarDay(rawValue: "2026-10-08")! })
        #expect(snapshot.entries.filter { $0.kind == .movie }.count == 1)
        #expect(snapshot.entries.first { $0.kind == .movie }?.movieSource == .nowPlaying)
    }

    @Test func missingTMDBIdentityIsResolvedInsteadOfInventingADateOrDroppingTheShow() async throws {
        let provider = CalendarProviderProbe()
        var media = calendarMedia(12)
        media.id = "series-tt1234567"
        media.tmdbId = nil
        let result = try await ReleaseCalendarService.load(provider: provider, followed: [media], today: calendarToday)
        #expect(result.entries.contains { $0.kind == .episode })
        #expect(await provider.requests.contains("detail:series-tt1234567"))
    }

    @Test func partialFailureKeepsSuccessfulMovieAndSeasonDatesAndReportsTheGap() async throws {
        let provider = CalendarProviderProbe()
        await provider.setFailure("upcoming")
        let result = try await ReleaseCalendarService.load(provider: provider, followed: [], today: calendarToday)
        #expect(result.entries.count == 1)
        #expect(result.failedLookups == 1)
        await provider.setFailure("episodes:series-tmdb-12:3")
        let seasons = try await ReleaseCalendarService.load(provider: provider, followed: [calendarMedia(12)], today: calendarToday)
        #expect(seasons.failedLookups == 1)
        #expect(seasons.entries.filter { $0.kind == .episode }.count == 3)
        #expect(seasons.entries.filter { $0.kind == .episode }.allSatisfy { $0.episode?.seasonNumber == 2 })
    }

    @Test func everyFollowedSeriesIsLoadedWithBoundedConcurrency() async throws {
        let provider = CalendarProviderProbe()
        let followed = (10..<45).map { calendarMedia($0) } + [calendarMedia(10)]
        let result = try await ReleaseCalendarService.load(provider: provider, followed: followed, today: calendarToday)
        #expect(result.followedSeriesCount == 35)
        #expect(result.omittedSeriesCount == 0)
        #expect(await provider.maximumActive <= 6)
        #expect(await provider.requests.filter { $0.hasPrefix("seasons:") }.count == 35)
        #expect(await provider.requests.filter { $0.hasPrefix("episodes:") }.count == 70)
        #expect(result.entries.count == 211)
    }

    @Test func cancellationIsNotConvertedIntoAnEmptySuccessfulSchedule() async {
        let provider = CalendarProviderProbe()
        let task = Task { try await ReleaseCalendarService.load(provider: provider, followed: [calendarMedia(12)], today: calendarToday) }
        task.cancel()
        do { _ = try await task.value; Issue.record("Cancellation must propagate") }
        catch { #expect(error is CancellationError) }
    }

    @Test func providerWrappersForwardCapabilityAndDatedRows() async throws {
        let base = CalendarProviderProbe()
        let cached = CachingMetadataProvider(wrapping: base, configuration: MetadataProviderConfiguration(), cache: MetadataResponseCache())
        let composite = CompositeMetadataProvider(omdbProvider: UnconfiguredMetadataProvider(), tmdbProvider: cached)
        #expect(composite.supportsReleaseCalendar)
        #expect(!UnconfiguredMetadataProvider().supportsReleaseCalendar)
        #expect(try await composite.getCalendarMovieReleases(source: .upcoming).first?.date == calendarToday)
        #expect(try await cached.getCalendarMovieReleases(source: .upcoming).count == 1)
        #expect(await base.requests.filter { $0 == "upcoming" }.count == 1)
    }
}

@Suite("Release calendar workspace lifecycle", .serialized)
@MainActor
struct ReleaseCalendarViewModelTests {
    private actor NoSecrets: SecretStore {
        func getSecret(for key: String) async throws -> String? { nil }
        func setSecret(_ secret: String, for key: String) async throws { Issue.record("No calendar test writes credentials") }
        func deleteSecret(for key: String) async throws {}
        func deleteAllSecrets() async throws {}
    }

    @Test func openingAReleaseUsesTheCurrentEpisodeAndKeepsItsDaySelected() async throws {
        let zone = TimeZone(secondsFromGMT: 0)!
        let provider = CalendarProviderProbe()
        let model = ReleaseCalendarViewModel(now: calendarToday.date, timeZone: zone, providerFactory: { _ in provider })
        let context = ReleaseCalendarLoadContext(configuration: MetadataProviderConfiguration(), followed: [calendarMedia(42)])
        await model.load(context: { context }, now: calendarToday.date, timeZone: zone, includeMovies: false)
        let old = try #require(model.snapshot.entries.first { $0.date > calendarToday && $0.kind == .episode })
        await provider.replaceEpisodeIdentifiers()
        await model.load(context: { context }, force: true, now: calendarToday.date, timeZone: zone, includeMovies: false)
        let current = try #require(model.detailsForRelease(old.id))
        let oldEpisodeID = try #require(old.episode?.id)
        #expect(current.episodeId == oldEpisodeID + "-refreshed")
        #expect(current.seasonNumber == old.episode?.seasonNumber && current.episodeNumber == old.episode?.episodeNumber)
        #expect(model.selectedDay == old.date && model.displayedMonth == ReleaseCalendarPolicy.monthStart(containing: old.date))
        model.invalidate()
        #expect(model.detailsForRelease(old.id) == nil && model.selectedDay == old.date)
    }

    @Test func publishedGridKeepsAdjacentEpisodesThroughRefreshAndDropsThemOnInvalidation() async throws {
        let zone = TimeZone(secondsFromGMT: 0)!
        let provider = CalendarProviderProbe()
        let model = ReleaseCalendarViewModel(now: calendarToday.date, timeZone: zone, providerFactory: { _ in provider })
        let context = ReleaseCalendarLoadContext(configuration: MetadataProviderConfiguration(), followed: [calendarMedia(42)])
        await model.load(context: { context }, now: calendarToday.date, timeZone: zone)
        let adjacent = try #require(ReleaseCalendarPolicy.monthGrid(containing: model.displayedMonth, firstWeekday: 2).last)
        let initial = model.dayIndex.entries(on: adjacent, kind: .episode)
        try #require(adjacent.rawValue == "2026-11-01" && !initial.isEmpty)
        let displayed = model.dayIndex.month(containing: model.displayedMonth, kind: .episode)
        #expect(!displayed.days.contains(adjacent))
        let requestCount = await provider.requests.count
        model.select(adjacent)
        #expect(model.dayIndex.entries(on: model.selectedDay, kind: .episode) == initial)
        #expect(await provider.requests.count == requestCount)
        await provider.replaceEpisodeIdentifiers()
        await model.load(context: { context }, force: true, now: calendarToday.date, timeZone: zone)
        let updated = model.dayIndex.entries(on: adjacent, kind: .episode)
        #expect(updated.map(\.id) == initial.map(\.id))
        #expect(updated.allSatisfy { $0.episode?.id.hasSuffix("-refreshed") == true })
        model.invalidate()
        #expect(model.dayIndex.entries(on: model.selectedDay, kind: .episode).isEmpty)
        #expect(model.dayIndex.month(containing: adjacent, kind: nil).count == 0)
    }

    @Test func currentAndNextEpisodesReachCalendarAndLibraryDespiteLaterAnnouncedSeasons() async throws {
        let zone = TimeZone(secondsFromGMT: 0)!
        let now = calendarToday.date
        let title = MediaPreview(id: "series-tt1234567", type: .series, title: "Orbit", tmdbId: 42)
        let seasons: [(Int, String?)] = [
            (5, nil), (1, "2026-08-01"), (0, "2026-10-21"), (4, "2028-01-01"),
            (2, "2026-10-19"), (3, "2026-11-20"), (2, nil)
        ]
        let provider = CalendarProviderProbe(datedSeasons: seasons.enumerated().map {
            Season(id: $0.offset, seasonNumber: $0.element.0, name: "Season \($0.element.0)", episodeCount: 0,
                   airDate: $0.element.1)
        }, datedEpisodes: [
            1: ["2026-10-07", "2026-10-18", "2026-10-99"], 2: ["2026-10-19", "2026-10-22", "2026-10-29"],
            3: ["2026-11-20"], 4: ["2028-01-01"]
        ])
        let model = ReleaseCalendarViewModel(now: now, timeZone: zone, providerFactory: { _ in provider })
        let context = ReleaseCalendarLoadContext(configuration: MetadataProviderConfiguration(), followed: [title])
        await model.load(context: { context }, now: now, timeZone: zone, includeMovies: false)

        let entries = model.snapshot.entries
        #expect(entries.map(\.date.rawValue) == ["2026-10-18", "2026-10-19", "2026-10-22", "2026-10-29", "2026-11-20"])
        #expect(entries.compactMap { $0.episode?.seasonNumber } == [1, 2, 2, 2, 3])
        #expect(model.badgeEntries == entries)
        #expect(!model.badgeHasError)
        let scheduled = try #require(model.scheduledEpisode(for: title))
        #expect(scheduled.shortDate == "Today")
        let detail = scheduled.detail(for: title)
        #expect(detail.id == title.id)
        #expect(detail.episodeId == "series-tmdb-42-s2e2")
        #expect(detail.seasonNumber == 2)
        #expect(detail.episodeNumber == 2)
        #expect(entries.first { $0.date == calendarToday }?.detailPreview == detail)
        let requests = await provider.requests
        #expect(requests.first == "seasons:series-tmdb-42")
        #expect(requests.count == 4)
        #expect(Set(requests.dropFirst()) == Set([1, 2, 3].map { "episodes:series-tmdb-42:\($0)" }))
        #expect(await provider.maximumActive == 1)
    }

    @Test func successfulReappearanceRetainsWorkspaceAndRefreshRetriesFailures() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: NoSecrets())
        let provider = CalendarProviderProbe()
        let model = ReleaseCalendarViewModel(providerFactory: { _ in provider })
        let now = ISO8601DateFormatter().date(from: "2026-11-19T18:00:00Z")!
        await model.load(database: database, settings: settings, now: now)
        #expect(model.snapshot.entries.count == 1)
        let requests = await provider.requests.count
        model.select(ReleaseCalendarDay(rawValue: "2026-11-10")!)
        await model.load(database: database, settings: settings, now: now)
        #expect(await provider.requests.count == requests)
        #expect(model.selectedDay.rawValue == "2026-11-10")
        #expect(model.displayedMonth.rawValue == "2026-11-01")
        await provider.setFailure("all")
        await model.load(database: database, settings: settings, force: true, now: now)
        #expect(model.snapshot.failedLookups == 2)
        #expect(!model.isLoading)
        await provider.setFailure("")
        let failedRequestCount = await provider.requests.count
        await model.load(database: database, settings: settings, now: now.addingTimeInterval(299))
        #expect(await provider.requests.count == failedRequestCount)
        #expect(model.snapshot.failedLookups == 2)
        await model.load(database: database, settings: settings, now: now.addingTimeInterval(300))
        #expect(model.snapshot.failedLookups == 0)
        #expect(model.snapshot.entries.count == 1)
    }

    @Test func unsupportedProviderDoesNotFabricateASchedule() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: NoSecrets())
        let model = ReleaseCalendarViewModel(providerFactory: { _ in UnconfiguredMetadataProvider() })
        await model.load(database: database, settings: settings)
        #expect(!model.isSupported)
        #expect(model.snapshot.entries.isEmpty)
        #expect(model.updatedAt == nil)
        #expect(model.errorMessage == nil)
        #expect(!model.isLoading)
    }

    @Test func cancelledWorkspaceCannotPublishLateResults() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: NoSecrets())
        let provider = CalendarProviderProbe()
        let model = ReleaseCalendarViewModel(providerFactory: { _ in provider })
        await provider.hold(true)
        let load = Task { await model.load(database: database, settings: settings) }
        for _ in 0..<1_000 {
            if await provider.requests.count > 0 { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        guard await provider.requests.count > 0 else {
            await provider.hold(false)
            load.cancel()
            await load.value
            Issue.record("Controlled calendar request never started")
            return
        }
        model.cancel()
        await provider.hold(false)
        await load.value
        #expect(model.updatedAt == nil)
        #expect(model.snapshot.entries.isEmpty)
        #expect(!model.isLoading)
    }
}
