import Foundation
import Testing
@testable import VPStudio

private actor ProgressCalendarProvider: MetadataProvider {
    nonisolated let supportsReleaseCalendar: Bool
    nonisolated let supportsPersonCreditSearch = false
    nonisolated let supportsAdvancedDiscoveryFilters = false
    nonisolated let capabilities = MetadataProviderCapabilities.conservative
    var requests: [String] = []
    var seasonIDs: [String] = []
    var maximumActive = 0
    private var active = 0
    private var holdAfter: Int?
    private var held: [CheckedContinuation<Void, Never>] = []
    private var heldObservers: [CheckedContinuation<Void, Never>] = []
    private var failingIDs: Set<Int> = []
    func holdAfterFirstBatch() { holdAfter = ReleaseCalendarPolicy.maximumConcurrentLookups }
    func setFailingIDs(_ ids: Set<Int>) { failingIDs = ids }
    func waitUntilHeld() async {
        if held.isEmpty { await withCheckedContinuation { heldObservers.append($0) } }
    }
    func releaseHeld() {
        holdAfter = nil
        let pending = held
        held = []
        for continuation in pending { continuation.resume() }
    }
    var fail = false
    var delay: Duration = .milliseconds(5)
    private var startObservers: [CheckedContinuation<Void, Never>] = []
    init(supported: Bool = true) { supportsReleaseCalendar = supported }
    func setFailure(_ value: Bool) { fail = value }
    func setDelay(_ value: Duration) { delay = value }
    func waitUntilStarted() async {
        if requests.isEmpty { await withCheckedContinuation { startObservers.append($0) } }
    }
    private func record(_ key: String, id: String? = nil) async throws {
        try Task.checkCancellation()
        requests.append(key)
        if key == "seasons", let id { seasonIDs.append(id) }
        active += 1
        maximumActive = max(maximumActive, active)
        defer { active -= 1 }
        if let id, let number = Int(id.split(separator: "-").last ?? ""), let holdAfter, number > holdAfter {
            // Deliberately retain this read through cancellation until the
            // test releases it, proving replacement waits for real drainage.
            await withCheckedContinuation {
                held.append($0)
                let observers = heldObservers
                heldObservers = []
                for observer in observers { observer.resume() }
            }
        }
        try Task.checkCancellation()
        try await Task.sleep(for: delay)
        if fail || id.flatMap({ Int($0.split(separator: "-").last ?? "") }).map({ failingIDs.contains($0) }) == true {
            throw URLError(.notConnectedToInternet)
        }
    }
    func getSeasons(id: String, type: MediaType) async throws -> [Season] {
        try await record("seasons", id: id)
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

@Suite("Complete progressive followed-series coverage", .timeLimit(.minutes(1)))
@MainActor
struct ReleaseCalendarProgressTests {
    private let now = ISO8601DateFormatter().date(from: "2026-11-17T18:00:00Z")!
    private func context(_ count: Int = 35) -> ReleaseCalendarLoadContext {
        ReleaseCalendarLoadContext(configuration: MetadataProviderConfiguration(tmdbApiKey: "fixture-not-a-key"),
            followed: (1...count).map { MediaPreview(id: "series-tmdb-\($0)", type: .series, title: "Show \($0)", tmdbId: $0) })
    }

    @Test func moreThanThirtyShowsCompleteWithoutDroppingAnyAndKeepSixWorkers() async {
        let provider = ProgressCalendarProvider()
        let model = ReleaseCalendarViewModel(providerFactory: { _ in provider })
        await model.load(context: { context() }, now: now, includeMovies: false)
        #expect(model.totalSeriesCount == 35 && model.completedSeriesCount == 35 && model.pendingSeriesCount == 0)
        #expect(model.snapshot.followedSeriesCount == 35 && model.snapshot.omittedSeriesCount == 0)
        #expect(model.badgeEntries.count == 35 && !model.badgeHasError)
        #expect(Set(await provider.seasonIDs).count == 35)
        #expect(await provider.maximumActive <= ReleaseCalendarPolicy.maximumConcurrentLookups)
    }

    @Test func partialProgressSurvivesCancellationAndResumeSkipsCompletedShows() async {
        let provider = ProgressCalendarProvider()
        await provider.holdAfterFirstBatch()
        let model = ReleaseCalendarViewModel(providerFactory: { _ in provider })
        let first = Task { await model.load(context: { context() }, now: now, includeMovies: false) }
        await provider.waitUntilHeld()
        #expect(model.completedSeriesCount == 6 && model.pendingSeriesCount == 29)
        #expect(model.badgeEntries.count == 6 && model.badgeHasError)
        model.cancel()
        let signal = Signal()
        var replacementContextReads = 0
        let replacement = Task {
            signal.send()
            await model.load(context: { replacementContextReads += 1; return context() }, now: now, includeMovies: false)
        }
        await signal.wait()
        #expect(replacementContextReads == 0)
        #expect(model.isLoading)
        #expect(model.completedSeriesCount == 6)
        await provider.releaseHeld()
        await first.value
        await replacement.value
        #expect(replacementContextReads == 1)
        #expect(model.completedSeriesCount == 35 && model.pendingSeriesCount == 0 && !model.badgeHasError)
        let ids = await provider.seasonIDs
        for id in 1...6 { #expect(ids.filter { $0 == "series-tmdb-\(id)" }.count == 1) }
        #expect(await provider.maximumActive <= 6)
    }

    @Test func removingShowsPrunesRowsWithoutRefetchingTheRetainedSubset() async {
        let provider = ProgressCalendarProvider()
        let model = ReleaseCalendarViewModel(providerFactory: { _ in provider })
        await model.load(context: { context(35) }, now: now, includeMovies: false)
        let before = await provider.seasonIDs.count
        await model.load(context: { context(3) }, now: now.addingTimeInterval(1), includeMovies: false)
        #expect(await provider.seasonIDs.count == before)
        #expect(model.totalSeriesCount == 3 && model.badgeEntries.count == 3)
        #expect(Set(model.badgeEntries.map { $0.media.tmdbId }) == Set([1, 2, 3]))
    }

    @Test func resumeAfterExpiryPrioritizesUncheckedShowsInsteadOfRepeatingTheOldPrefix() async {
        let provider = ProgressCalendarProvider()
        await provider.holdAfterFirstBatch()
        let model = ReleaseCalendarViewModel(providerFactory: { _ in provider })
        let first = Task { await model.load(context: { context() }, now: now, includeMovies: false) }
        await provider.waitUntilHeld()
        model.cancel()
        await provider.releaseHeld()
        await first.value
        let previousCount = await provider.seasonIDs.count
        await model.load(context: { context() }, now: now.addingTimeInterval(901), includeMovies: false)
        let ids = Array((await provider.seasonIDs).dropFirst(previousCount).prefix(6))
        #expect(Set(ids) == Set((7...12).map { "series-tmdb-\($0)" }))
        #expect(model.completedSeriesCount == 35 && !model.badgeHasError)
    }

    @Test func changingOnlyNavigationAliasReusesDatesButRebindsTheDetailIdentity() async {
        let provider = ProgressCalendarProvider()
        let model = ReleaseCalendarViewModel(providerFactory: { _ in provider })
        await model.load(context: { context(1) }, now: now, includeMovies: false)
        let before = await provider.seasonIDs.count
        let changed = ReleaseCalendarLoadContext(configuration: context(1).configuration,
            followed: [MediaPreview(id: "series-tt-alias", type: .series, title: "Updated title", tmdbId: 1)])
        await model.load(context: { changed }, now: now, includeMovies: false)
        #expect(await provider.seasonIDs.count == before)
        #expect(model.badgeEntries.first?.media.id == "series-tt-alias")
        #expect(model.badgeEntries.first?.media.title == "Updated title")
    }

    @Test func retryRefreshesOnlyTheFailedTitleAfterItsCooldown() async {
        let provider = ProgressCalendarProvider()
        await provider.setFailingIDs([2])
        let model = ReleaseCalendarViewModel(providerFactory: { _ in provider })
        await model.load(context: { context(3) }, now: now, includeMovies: false)
        #expect(model.badgeHasError && model.completedSeriesCount == 3)
        await model.load(context: { context(3) }, now: now.addingTimeInterval(60), includeMovies: false)
        #expect(await provider.seasonIDs.count == 3)
        await provider.setFailingIDs([])
        await model.load(context: { context(3) }, now: now.addingTimeInterval(301), includeMovies: false)
        let ids = await provider.seasonIDs
        #expect(ids.filter { $0 == "series-tmdb-1" }.count == 1)
        #expect(ids.filter { $0 == "series-tmdb-2" }.count == 2)
        #expect(ids.filter { $0 == "series-tmdb-3" }.count == 1)
        #expect(model.badgeEntries.count == 3 && !model.badgeHasError)
    }

    @Test func invalidNumericProviderIDsDoNotCollapseUnrelatedTitles() {
        let entries = [MediaPreview(id: "first", type: .series, title: "First", tmdbId: 0),
            MediaPreview(id: "second", type: .series, title: "Second", tmdbId: 0),
            MediaPreview(id: "first", type: .series, title: "Duplicate", tmdbId: -1)]
        #expect(ReleaseCalendarPolicy.uniqueFollowedSeries(entries).map(\.id) == ["first", "second"])
    }

    @Test func unresolvedSavedMetadataCannotMasqueradeAsACompleteLibraryIndicator() async {
        let provider = ProgressCalendarProvider()
        let model = ReleaseCalendarViewModel(providerFactory: { _ in provider })
        await model.load(context: { context(1) }, now: now, includeMovies: false)
        #expect(!model.badgeHasError)
        var missing = context(1)
        missing.missingTitleCount = 2
        let incomplete = missing
        let revision = model.badgeRevision
        await model.load(context: { incomplete }, now: now, includeMovies: false)
        #expect(model.badgeHasError && model.missingTitleCount == 2)
        #expect(model.badgeRevision != revision)
    }

    @Test func forcedRefreshChecksEveryTitleWhileOrdinaryReappearanceUsesTheCache() async {
        let provider = ProgressCalendarProvider()
        let model = ReleaseCalendarViewModel(providerFactory: { _ in provider })
        await model.load(context: { context(35) }, now: now, includeMovies: false)
        let revision = model.badgeRevision
        await model.load(context: { context(35) }, now: now, includeMovies: false)
        #expect(await provider.seasonIDs.count == 35)
        #expect(model.badgeRevision == revision)
        await model.load(context: { context(35) }, force: true, now: now, includeMovies: false)
        #expect(await provider.seasonIDs.count == 70)
    }

    @Test func progressUIAndCompleteBadgeGateAreWiredToRealModelState() throws {
        let root = TestSourceTree.url(#filePath).resolvingSymlinksInPath()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let view = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Calendar/ReleaseCalendarView.swift"), encoding: .utf8)
        #expect(view.contains("model.pendingSeriesCount > 0"))
        #expect(view.contains("model.completedSeriesCount"))
        #expect(view.contains("Refresh to continue loading dates."))
    }

    @MainActor private final class Signal {
        private var sent = false
        private var continuation: CheckedContinuation<Void, Never>?
        func send() { sent = true; continuation?.resume(); continuation = nil }
        func wait() async { if !sent { await withCheckedContinuation { continuation = $0 } } }
    }
}

