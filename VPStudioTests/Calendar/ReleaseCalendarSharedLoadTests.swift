import Foundation
import Testing
@testable import VPStudio

private actor SharedCalendarProvider: MetadataProvider {
    nonisolated let supportsReleaseCalendar: Bool
    nonisolated let supportsPersonCreditSearch = false
    nonisolated let supportsAdvancedDiscoveryFilters = false
    nonisolated let capabilities = MetadataProviderCapabilities.conservative
    var requests: [String] = []
    var fail = false
    var delay: Duration = .milliseconds(5)
    private var holdsFirstRequest = false
    private var heldFirstRequest: CheckedContinuation<Void, Never>?
    private var startObservers: [CheckedContinuation<Void, Never>] = []
    init(supported: Bool = true) { supportsReleaseCalendar = supported }
    func setFailure(_ value: Bool) { fail = value }
    func setDelay(_ value: Duration) { delay = value }
    func holdFirstRequest() { holdsFirstRequest = true }
    func releaseFirstRequest() {
        heldFirstRequest?.resume()
        heldFirstRequest = nil
        holdsFirstRequest = false
    }
    func waitUntilStarted() async {
        if requests.isEmpty { await withCheckedContinuation { startObservers.append($0) } }
    }
    private func record(_ key: String) async throws {
        requests.append(key)
        let observers = startObservers
        startObservers = []
        for observer in observers { observer.resume() }
        if requests.count == 1 && holdsFirstRequest {
            await withCheckedContinuation { heldFirstRequest = $0 }
        }
        try await Task.sleep(for: delay)
        if fail { throw URLError(.notConnectedToInternet) }
    }
    func getSeasons(id: String, type: MediaType) async throws -> [Season] {
        try await record("seasons")
        return [Season(id: 1, seasonNumber: 1, name: "Season one", episodeCount: 1)]
    }
    func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] {
        try await record("episodes")
        return [Episode(id: "episode", mediaId: id, seasonNumber: season, episodeNumber: 1, airDate: "2026-11-17")]
    }
    func getCalendarMovieReleases(source: CalendarMovieRelease.Source) async throws -> [CalendarMovieRelease] {
        try await record(source.rawValue)
        return [CalendarMovieRelease(media: MediaPreview(id: "movie", type: .movie, title: "Movie"), date: ReleaseCalendarDay(rawValue: "2026-11-17")!, source: source)]
    }
    func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult { throw URLError(.unsupportedURL) }
    func search(query: String, type: MediaType?, page: Int, year: Int?, language: String?) async throws -> MetadataSearchResult { throw URLError(.unsupportedURL) }
    func getDetail(id: String, type: MediaType) async throws -> MediaItem { throw URLError(.unsupportedURL) }
    func getArtworkCandidate(id: String, type: MediaType) async throws -> MediaItem { throw URLError(.unsupportedURL) }
    func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult { throw URLError(.unsupportedURL) }
    func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult { throw URLError(.unsupportedURL) }
    func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult { throw URLError(.unsupportedURL) }
    func searchPersonCredits(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult { throw URLError(.unsupportedURL) }
    func getGenres(type: MediaType) async throws -> [Genre] { [] }
    func getRecommendations(tmdbId: Int, type: MediaType, page: Int) async throws -> MetadataSearchResult { throw URLError(.unsupportedURL) }
    func getSeasons(tmdbId: Int) async throws -> [Season] { throw URLError(.unsupportedURL) }
    func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] { throw URLError(.unsupportedURL) }
    func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds { throw URLError(.unsupportedURL) }
}

@Suite("Shared bounded episode and movie calendar loading")
@MainActor
struct ReleaseCalendarSharedLoadTests {
    private let now = ISO8601DateFormatter().date(from: "2026-11-17T18:00:00Z")!
    private var context: ReleaseCalendarLoadContext {
        ReleaseCalendarLoadContext(configuration: MetadataProviderConfiguration(tmdbApiKey: "fixture-not-a-key"),
            followed: [MediaPreview(id: "series-tmdb-42", type: .series, title: "Show", tmdbId: 42)])
    }

    @Test func savedTitleUsesTheSharedEpisodeReadAndExpiresAtMidnight() async throws {
        let zone = TimeZone(secondsFromGMT: 0)!
        let today = ISO8601DateFormatter().date(from: "2026-11-17T23:59:59Z")!
        let provider = SharedCalendarProvider()
        let model = ReleaseCalendarViewModel(now: today, timeZone: zone, providerFactory: { _ in provider })
        let title = try #require(context.followed.first)
        #expect(model.scheduledEpisode(for: title) == nil)
        await model.load(context: { context }, now: today, timeZone: zone, includeMovies: false)
        #expect(model.scheduledEpisode(for: title)?.shortDate == "Today")
        #expect(model.scheduledEpisode(for: title)?.detail(for: title).episodeId == "episode")
        #expect(await provider.requests == ["seasons", "episodes"])

        #expect(model.refreshLocalDay(now: today.addingTimeInterval(1), timeZone: zone))
        #expect(model.scheduledEpisode(for: title) == nil)
        #expect(model.snapshot.entries.first?.date.rawValue == "2026-11-17")
        #expect(await provider.requests == ["seasons", "episodes"])
    }

    @Test func savedTitleScheduleClearsOnUnfollowOrProviderInvalidation() async throws {
        let zone = TimeZone(secondsFromGMT: 0)!
        let provider = SharedCalendarProvider()
        let model = ReleaseCalendarViewModel(now: now, timeZone: zone, providerFactory: { _ in provider })
        let title = try #require(context.followed.first)
        await model.load(context: { context }, now: now, timeZone: zone, includeMovies: false)
        #expect(model.scheduledEpisode(for: title) != nil)
        await model.load(context: {
            ReleaseCalendarLoadContext(configuration: context.configuration, followed: [])
        }, now: now, timeZone: zone, includeMovies: false)
        #expect(model.scheduledEpisode(for: title) == nil)
        await model.load(context: { context }, now: now, timeZone: zone, includeMovies: false)
        #expect(model.scheduledEpisode(for: title) != nil)
        model.invalidate()
        #expect(model.scheduledEpisode(for: title) == nil)
    }

    @Test func todayFollowsMidnightAcrossMonthsButManuallyBrowsedDatesStayPut() {
        let zone = TimeZone(secondsFromGMT: 0)!
        let before = ISO8601DateFormatter().date(from: "2026-11-30T23:59:59Z")!
        let after = before.addingTimeInterval(1)
        let model = ReleaseCalendarViewModel(now: before, timeZone: zone)
        #expect(model.today.rawValue == "2026-11-30")
        #expect(model.refreshLocalDay(now: after, timeZone: zone))
        #expect(model.selectedDay.rawValue == "2026-12-01")
        #expect(model.displayedMonth.rawValue == "2026-12-01")
        #expect(!model.refreshLocalDay(now: after.addingTimeInterval(60), timeZone: zone))

        model.moveMonth(-1)
        #expect(model.refreshLocalDay(now: after.addingTimeInterval(86_400), timeZone: zone))
        #expect(model.today.rawValue == "2026-12-02")
        #expect(model.selectedDay.rawValue == "2026-11-01")
        #expect(model.displayedMonth.rawValue == "2026-11-01")

        model.selectToday()
        #expect(model.selectedDay == model.today)
        #expect(model.displayedMonth.rawValue == "2026-12-01")
        #expect(model.refreshLocalDay(now: after.addingTimeInterval(2 * 86_400), timeZone: zone))
        #expect(model.selectedDay.rawValue == "2026-12-03")
    }

    @Test func timeZoneChangesTodayWithoutChangingAnExplicitCivilDay() {
        let utc = TimeZone(secondsFromGMT: 0)!
        let west = TimeZone(identifier: "America/Los_Angeles")!
        let instant = ISO8601DateFormatter().date(from: "2026-12-01T00:01:00Z")!
        let model = ReleaseCalendarViewModel(now: instant, timeZone: utc)
        model.select(model.today)
        #expect(model.refreshLocalDay(now: instant, timeZone: west))
        #expect(model.today.rawValue == "2026-11-30")
        #expect(model.selectedDay.rawValue == "2026-12-01")
        model.selectToday()
        #expect(model.selectedDay.rawValue == "2026-11-30")
        #expect(model.displayedMonth.rawValue == "2026-11-01")
    }

    @Test func dayChangeRefreshesMountedMoviesAndEpisodesWithoutDuplicatingSharedReads() async {
        let zone = TimeZone(secondsFromGMT: 0)!
        let before = ISO8601DateFormatter().date(from: "2026-11-17T23:59:59Z")!
        let after = before.addingTimeInterval(1)
        let provider = SharedCalendarProvider()
        let model = ReleaseCalendarViewModel(now: before, timeZone: zone, providerFactory: { _ in provider })
        await model.load(context: { context }, now: before, timeZone: zone)
        #expect(model.refreshLocalDay(now: after, timeZone: zone))
        let badge = Task { await model.load(context: { context }, now: after, timeZone: zone, includeMovies: false) }
        let calendar = Task { await model.load(context: { context }, now: after, timeZone: zone) }
        await badge.value
        await calendar.value

        let requests = await provider.requests
        for request in ["seasons", "episodes", "now_playing", "upcoming"] {
            #expect(requests.filter { $0 == request }.count == 2)
        }
        #expect(model.today.rawValue == "2026-11-18")
        #expect(model.snapshot.entries.allSatisfy { $0.date.rawValue == "2026-11-17" })
        #expect(model.snapshot.entries.count == 2)
    }

    @Test func obsoleteWaiterCannotRestartYesterdayAfterTheOldProducerDrains() async {
        let zone = TimeZone(secondsFromGMT: 0)!
        let before = ISO8601DateFormatter().date(from: "2026-11-17T23:59:59Z")!
        let after = before.addingTimeInterval(1)
        let provider = SharedCalendarProvider()
        await provider.holdFirstRequest()
        let model = ReleaseCalendarViewModel(now: before, timeZone: zone, providerFactory: { _ in provider })
        let first = Task { await model.load(context: { context }, now: before, timeZone: zone, includeMovies: false) }
        await provider.waitUntilStarted()
        var willWait = false
        var loadedObsoleteContext = false
        let obsolete = Task {
            willWait = true
            await model.load(context: { loadedObsoleteContext = true; return context }, now: before, timeZone: zone)
        }
        while !willWait { await Task.yield() }
        #expect(model.refreshLocalDay(now: after, timeZone: zone))
        let current = Task { await model.load(context: { context }, now: after, timeZone: zone) }
        await provider.releaseFirstRequest()
        await first.value
        await obsolete.value
        await current.value

        #expect(!loadedObsoleteContext)
        let requests = await provider.requests
        #expect(requests.count == 5)
        #expect(requests.filter { $0 == "episodes" }.count == 1)
        #expect(model.updatedAt == after)
    }

    @Test func backgroundBadgeLoadsEpisodesButNoMovieCatalogPages() async {
        let provider = SharedCalendarProvider()
        let model = ReleaseCalendarViewModel(providerFactory: { _ in provider })
        await model.load(context: { context }, now: now, includeMovies: false)
        #expect(await provider.requests == ["seasons", "episodes"])
        #expect(model.badgeEntries.count == 1 && model.snapshot.entries.allSatisfy { $0.episode != nil })
    }

    @Test func openingCalendarFetchesOnlyTheMissingMoviesAndRetainsEpisodeData() async {
        let provider = SharedCalendarProvider()
        let model = ReleaseCalendarViewModel(providerFactory: { _ in provider })
        await model.load(context: { context }, now: now, includeMovies: false)
        await model.load(context: { context }, now: now)
        #expect(await provider.requests.filter { $0 == "episodes" }.count == 1)
        #expect(await provider.requests.filter { $0 == "now_playing" || $0 == "upcoming" }.count == 2)
        #expect(model.badgeEntries.count == 1 && model.snapshot.entries.contains { $0.kind == .movie })
    }

    @Test func concurrentBadgeAndCalendarRequestsShareOneEpisodeProducer() async {
        let provider = SharedCalendarProvider()
        let model = ReleaseCalendarViewModel(providerFactory: { _ in provider })
        let first = Task { await model.load(context: { context }, now: now, includeMovies: false) }
        let second = Task { await model.load(context: { context }, now: now) }
        await first.value
        await second.value
        #expect(await provider.requests.filter { $0 == "episodes" }.count == 1)
        #expect(await provider.requests.count == 4)
    }

    @Test func stableFollowedIdentityCachesReorderingAndRefreshesOnLocalDayChange() async {
        let provider = SharedCalendarProvider()
        let model = ReleaseCalendarViewModel(providerFactory: { _ in provider })
        await model.load(context: { context }, now: now, includeMovies: false)
        await model.load(context: { context }, now: now.addingTimeInterval(60), includeMovies: false)
        #expect(await provider.requests.count == 2)
        await model.load(context: { context }, now: now.addingTimeInterval(86_400), includeMovies: false)
        #expect(await provider.requests.count == 4)
    }

    @Test func partialFailuresSuppressBadgesAndUseACooldownInsteadOfMinutePolling() async {
        let provider = SharedCalendarProvider()
        await provider.setFailure(true)
        let model = ReleaseCalendarViewModel(providerFactory: { _ in provider })
        await model.load(context: { context }, now: now, includeMovies: false)
        #expect(model.badgeHasError)
        let calls = await provider.requests.count
        await model.load(context: { context }, now: now.addingTimeInterval(60), includeMovies: false)
        #expect(await provider.requests.count == calls)
        await provider.setFailure(false)
        await model.load(context: { context }, now: now.addingTimeInterval(301), includeMovies: false)
        #expect(!model.badgeHasError && model.badgeEntries.count == 1)
    }

    @Test func unsupportedAndChangedProvidersNeverExposeThePreviousSchedule() async {
        let supported = SharedCalendarProvider()
        let unsupported = SharedCalendarProvider(supported: false)
        let model = ReleaseCalendarViewModel(providerFactory: { $0.tmdbApiKey == "fixture-not-a-key" ? supported : unsupported })
        await model.load(context: { context }, now: now, includeMovies: false)
        #expect(model.badgeEntries.count == 1)
        await model.load(context: { ReleaseCalendarLoadContext(configuration: .init(), followed: []) }, now: now)
        #expect(!model.isSupported && model.badgeEntries.isEmpty && model.snapshot.entries.isEmpty)
    }

    @Test func explicitInvalidationClearsTheCachedIndicatorInputs() async {
        let provider = SharedCalendarProvider()
        let model = ReleaseCalendarViewModel(providerFactory: { _ in provider })
        await model.load(context: { context }, now: now, includeMovies: false)
        model.invalidate()
        #expect(model.badgeEntries.isEmpty && model.updatedAt == nil && !model.isLoading)
    }

    @Test func cancelledSharedWorkCannotPublishLateAndCanRestart() async {
        let provider = SharedCalendarProvider()
        await provider.setDelay(.seconds(2))
        let model = ReleaseCalendarViewModel(providerFactory: { _ in provider })
        let task = Task { await model.load(context: { context }, now: now, includeMovies: false) }
        await provider.waitUntilStarted()
        model.cancel()
        await task.value
        #expect(model.badgeEntries.isEmpty && model.updatedAt == nil && !model.isLoading)
        await provider.setDelay(.milliseconds(5))
        await model.load(context: { context }, now: now, includeMovies: false)
        #expect(model.badgeEntries.count == 1 && !model.isLoading)
    }

    @Test func moviePageFailureDoesNotInvalidateAHealthyEpisodeIndicator() async {
        let provider = SharedCalendarProvider()
        let model = ReleaseCalendarViewModel(providerFactory: { _ in provider })
        await model.load(context: { context }, now: now, includeMovies: false)
        await provider.setFailure(true)
        await model.load(context: { context }, now: now)
        #expect(model.snapshot.failedLookups == 2)
        #expect(!model.badgeHasError && model.badgeEntries.count == 1)
    }

    @Test func failedContextReadKeepsPriorScheduleButSuppressesTheIndicator() async {
        let provider = SharedCalendarProvider()
        let model = ReleaseCalendarViewModel(providerFactory: { _ in provider })
        await model.load(context: { context }, now: now, includeMovies: false)
        await model.load(context: { throw URLError(.cannotOpenFile) }, now: now, includeMovies: false)
        #expect(model.badgeHasError && model.badgeEntries.count == 1 && model.errorMessage != nil)
    }

    @Test func reorderingFollowedSeriesDoesNotStartAnotherEpisodeFetch() async {
        let provider = SharedCalendarProvider()
        let model = ReleaseCalendarViewModel(providerFactory: { _ in provider })
        var first = context
        first = ReleaseCalendarLoadContext(configuration: first.configuration, followed: first.followed + [
            MediaPreview(id: "series-tmdb-43", type: .series, title: "Another show", tmdbId: 43)])
        let initial = first
        await model.load(context: { initial }, now: now, includeMovies: false)
        let requests = await provider.requests.count
        let reversed = ReleaseCalendarLoadContext(configuration: initial.configuration, followed: Array(initial.followed.reversed()))
        await model.load(context: { reversed }, now: now.addingTimeInterval(1), includeMovies: false)
        #expect(await provider.requests.count == requests)
    }

    @Test func noFollowedSeriesMeansNoBackgroundProviderRequests() async {
        let provider = SharedCalendarProvider()
        let model = ReleaseCalendarViewModel(providerFactory: { _ in provider })
        await model.load(context: { ReleaseCalendarLoadContext(configuration: context.configuration, followed: []) }, now: now, includeMovies: false)
        #expect(await provider.requests.isEmpty)
        #expect(model.badgeEntries.isEmpty && !model.badgeHasError)
    }
}
