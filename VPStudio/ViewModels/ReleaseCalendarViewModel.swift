import Foundation
import Observation

struct ReleaseCalendarLoadContext: Sendable {
    let configuration: MetadataProviderConfiguration
    let followed: [MediaPreview]
    var missingTitleCount = 0
}

@MainActor
@Observable
final class ReleaseCalendarViewModel {
    private(set) var snapshot = ReleaseCalendarSnapshot() {
        didSet { dayIndex = ReleaseCalendarDayIndex(entries: snapshot.entries) }
    }
    private(set) var dayIndex = ReleaseCalendarDayIndex()
    private(set) var isLoading = false
    private(set) var isSupported = true
    private(set) var usesYAWFSource = false
    private(set) var errorMessage: String?
    private(set) var updatedAt: Date?
    private(set) var missingTitleCount = 0
    private(set) var badgeRevision = UUID()
    private(set) var totalSeriesCount = 0
    private(set) var pendingSeriesCount = 0
    var completedSeriesCount: Int { max(0, totalSeriesCount - pendingSeriesCount) }
    var badgeEntries: [ReleaseCalendarEntry] { episodeSnapshot.entries }
    var badgeHasError: Bool { !isSupported || errorMessage != nil || episodeSnapshot.failedLookups > 0 || pendingSeriesCount > 0 || missingTitleCount > 0 }
    private(set) var today: ReleaseCalendarDay
    private(set) var selectedDay: ReleaseCalendarDay
    private(set) var displayedMonth: ReleaseCalendarDay
    private var libraryEpisodeReleases = LibraryScheduledEpisodeIndex()
    @ObservationIgnored private var followsToday = true
    @ObservationIgnored private var localDayRevision: UInt64 = 0
    @ObservationIgnored private var requestID = UUID()
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var loadedFollowed: [String: MediaPreview] = [:]
    @ObservationIgnored private var seriesCache: [String: CachedSeries] = [:]
    @ObservationIgnored private var pendingSeriesKeys: Set<String> = []
    @ObservationIgnored private var loadedConfiguration: MetadataProviderConfiguration?
    @ObservationIgnored private var visitedYAWFCatalog: YAWFCatalogAccess?
    @ObservationIgnored private var movieDay: ReleaseCalendarDay?
    @ObservationIgnored private var episodeSnapshot = ReleaseCalendarSnapshot()
    @ObservationIgnored private var movieSnapshot = ReleaseCalendarSnapshot()
    @ObservationIgnored private var movieUpdatedAt: Date?
    @ObservationIgnored private let providerFactory: @Sendable (MetadataProviderConfiguration) -> any MetadataProvider

    private struct CachedSeries {
        let snapshot: ReleaseCalendarSnapshot
        let updatedAt: Date
        let day: ReleaseCalendarDay
        let resolvedTMDbID: Int?
    }

    init(now: Date = Date(), timeZone: TimeZone = .current,
         providerFactory: @escaping @Sendable (MetadataProviderConfiguration) -> any MetadataProvider = { MetadataProviderFactory.make(configuration: $0) }) {
        let today = ReleaseCalendarDay.today(now: now, timeZone: timeZone)
        self.today = today
        selectedDay = today
        displayedMonth = ReleaseCalendarPolicy.monthStart(containing: today)
        self.providerFactory = providerFactory
    }

    func select(_ day: ReleaseCalendarDay) {
        followsToday = false
        show(day)
    }

    func selectToday() {
        followsToday = true
        show(today)
    }

    func detailsForRelease(_ id: ReleaseCalendarEntry.ID) -> MediaPreview? {
        // A refresh can replace the opaque episode ID without changing its
        // series, season, episode number, or scheduled date.
        guard let current = snapshot.entries.first(where: { $0.id == id }) else { return nil }
        select(current.date)
        return current.detailPreview
    }

    func scheduledEpisode(for savedTitle: MediaPreview) -> LibraryScheduledEpisode? {
        libraryEpisodeReleases.release(for: savedTitle).map { LibraryScheduledEpisode(release: $0, today: today) }
    }

    @discardableResult
    func refreshLocalDay(now: Date, timeZone: TimeZone) -> Bool {
        let day = ReleaseCalendarDay.today(now: now, timeZone: timeZone)
        guard day != today else { return false }
        today = day
        updateLibrarySchedule()
        localDayRevision &+= 1
        cancel()
        if followsToday { show(day) }
        return true
    }

    private func show(_ day: ReleaseCalendarDay) {
        selectedDay = day
        displayedMonth = ReleaseCalendarPolicy.monthStart(containing: day)
    }

    func moveMonth(_ offset: Int) {
        guard let month = ReleaseCalendarPolicy.monthOffset(offset, from: displayedMonth) else { return }
        select(month)
    }

    func cancel() {
        requestID = UUID()
        loadTask?.cancel()
        // Retain the cancelled producer until it drains. Its replacement must
        // not open another six requests while old children still own reads.
        isLoading = false
    }

    func invalidate() {
        cancel()
        clearSnapshots()
        loadedConfiguration = nil
        visitedYAWFCatalog = nil
        usesYAWFSource = false
        errorMessage = nil
        badgeRevision = UUID()
    }

    func load(database: DatabaseManager, settings: SettingsManager, force: Bool = false,
              now: Date = Date(), includeMovies: Bool = true,
              configurationLoader: (@MainActor () async throws -> MetadataProviderConfiguration)? = nil) async {
        await load(context: {
            let configuration: MetadataProviderConfiguration
            if let configurationLoader { configuration = try await configurationLoader() }
            else { configuration = try await settings.getMetadataProviderConfiguration() }
            async let favorites = database.fetchLibraryEntries(listType: .favorites)
            async let watchlist = database.fetchLibraryEntries(listType: .watchlist)
            let entries = try await favorites + watchlist
            let items = try await database.fetchMediaItemsResolvingAliases(ids: entries.map(\.mediaId))
            try Task.checkCancellation()
            return ReleaseCalendarLoadContext(configuration: configuration,
                followed: ReleaseCalendarPolicy.followedSeries(entries: entries, items: items),
                missingTitleCount: Set(entries.filter { items[$0.mediaId] == nil }.map(\.mediaId)).count)
        }, force: force, now: now, includeMovies: includeMovies)
    }

    func load(context: @escaping @MainActor () async throws -> ReleaseCalendarLoadContext,
              force: Bool = false, now: Date = Date(), timeZone: TimeZone = .current,
              includeMovies: Bool = true) async {
        // The browser's episode badge and Calendar share one producer. A visit
        // waits for episode work, then fetches only missing/stale movie pages.
        let dayRevision = localDayRevision
        while let task = loadTask {
            let previousID = requestID
            isLoading = true
            await task.value
            if requestID == previousID { loadTask = nil; isLoading = false }
            guard !Task.isCancelled, dayRevision == localDayRevision else { return }
        }
        guard !Task.isCancelled else { return }
        let id = UUID()
        requestID = id
        let task = Task { await performLoad(context: context, force: force, now: now,
            timeZone: timeZone, includeMovies: includeMovies, requestID: id) }
        loadTask = task
        await task.value
        if requestID == id { loadTask = nil }
    }

    private func performLoad(context: @MainActor () async throws -> ReleaseCalendarLoadContext,
                             force: Bool, now: Date, timeZone: TimeZone, includeMovies: Bool, requestID id: UUID) async {
        isLoading = true
        defer { if requestID == id { isLoading = false } }
        do {
            let context = try await context()
            try Task.checkCancellation()
            guard requestID == id else { return }
            if context.configuration != loadedConfiguration { clearSnapshots() }
            let provider = providerFactory(context.configuration)
            isSupported = provider.supportsReleaseCalendar
            usesYAWFSource = context.configuration.yawfCatalog != nil
            loadedConfiguration = context.configuration
            guard isSupported else {
                clearSnapshots()
                errorMessage = nil
                badgeRevision = UUID()
                return
            }
            if let catalog = context.configuration.yawfCatalog {
                // Opening Calendar is an explicit request to check followed
                // shows on this server. Polling before that visit must not
                // send a local watchlist to a newly connected account.
                if includeMovies { visitedYAWFCatalog = catalog }
                guard visitedYAWFCatalog == catalog else { return }
            }
            let hadError = errorMessage != nil
            errorMessage = nil
            let followed = ReleaseCalendarPolicy.uniqueFollowedSeries(context.followed)
            let current = Dictionary(uniqueKeysWithValues: followed.map {
                (ReleaseCalendarPolicy.seriesKey(id: $0.id, tmdbId: $0.tmdbId), $0)
            })
            let selectionChanged = current != loadedFollowed
            // Opening the scheduled title can enrich its saved IMDb alias with
            // a TMDB ID. Transfer the fresh schedule only if the prior lookup
            // verified this exact identity; unrelated remaps still reload.
            for (key, media) in current where key != media.id && seriesCache[key] == nil {
                if let tmdbID = media.tmdbId, let cached = seriesCache[media.id], cached.resolvedTMDbID == tmdbID {
                    seriesCache[key] = cached
                }
            }
            seriesCache = seriesCache.filter { current[$0.key] != nil }
            let today = ReleaseCalendarDay.today(now: now, timeZone: timeZone)
            let needingRefresh = followed.filter { media in
                let key = ReleaseCalendarPolicy.seriesKey(id: media.id, tmdbId: media.tmdbId)
                guard let cached = seriesCache[key] else { return true }
                return force || cached.day != today || !isFresh(cached.updatedAt, now: now)
                    || shouldRetryFailure(cached.snapshot.failedLookups, updatedAt: cached.updatedAt, now: now)
            }
            // A short browsing visit must advance into unchecked shows even
            // when previously completed entries have aged out meanwhile.
            let required = needingRefresh.filter { seriesCache[ReleaseCalendarPolicy.seriesKey(id: $0.id, tmdbId: $0.tmdbId)] == nil }
                + needingRefresh.filter { seriesCache[ReleaseCalendarPolicy.seriesKey(id: $0.id, tmdbId: $0.tmdbId)] != nil }
            let needsMovies = includeMovies && (force || today != movieDay
                || shouldRetryFailure(movieSnapshot.failedLookups, updatedAt: movieUpdatedAt, now: now)
                || !isFresh(movieUpdatedAt, now: now))
            let missingChanged = missingTitleCount != context.missingTitleCount
            missingTitleCount = context.missingTitleCount
            totalSeriesCount = followed.count
            pendingSeriesKeys = Set(required.map { ReleaseCalendarPolicy.seriesKey(id: $0.id, tmdbId: $0.tmdbId) })
            pendingSeriesCount = pendingSeriesKeys.count
            loadedFollowed = current
            if required.isEmpty, !needsMovies, !selectionChanged, !missingChanged, !hadError { return }
            // Rebind cached rows to the current library/navigation identity,
            // without fetching a title again for a reorder or alias change.
            rebuildEpisodeSnapshot(followed: followed)
            if usesYAWFSource, !required.isEmpty, needsMovies {
                // Both results can paint independently. A large, slow
                // watchlist must not hold back the server's movie dates.
                try await withThrowingTaskGroup(of: Void.self) { group in
                    group.addTask { try await self.loadEpisodes(provider, required: required, followed: followed, today: today, now: now, id: id) }
                    group.addTask { try await self.loadMovies(provider, followed: followed, today: today, now: now, id: id) }
                    // Observe the first error, irrespective of which request
                    // started first. A denied result cannot be combined with
                    // a still-running sibling's data.
                    for try await _ in group {}
                }
            } else {
                if !required.isEmpty {
                    try await loadEpisodes(provider, required: required, followed: followed, today: today, now: now, id: id)
                }
                if needsMovies {
                    try Task.checkCancellation()
                    guard requestID == id else { return }
                    try await loadMovies(provider, followed: followed, today: today, now: now, id: id)
                }
            }
        } catch {
            guard requestID == id, !Task.isCancelled, !(error is CancellationError) else { return }
            if let denied = error as? YAWFCatalogError {
                clearSnapshots()
                visitedYAWFCatalog = nil
                errorMessage = denied.errorDescription
            } else {
                errorMessage = updatedAt == nil ? "The release schedule couldn't be loaded. Try again." : "Couldn't refresh. The previous schedule is still shown. Try again."
            }
            badgeRevision = UUID()
        }
    }

    private func loadEpisodes(_ provider: any MetadataProvider, required: [MediaPreview], followed: [MediaPreview],
                              today: ReleaseCalendarDay, now: Date, id: UUID) async throws {
        _ = try await ReleaseCalendarService.load(provider: provider, followed: required,
            today: today, includeMovies: false, onSeriesBatch: { [weak self] results in
                guard let self, self.requestID == id, !Task.isCancelled else { return }
                for result in results {
                    let key = ReleaseCalendarPolicy.seriesKey(id: result.media.id, tmdbId: result.media.tmdbId)
                    self.seriesCache[key] = CachedSeries(snapshot: result.snapshot, updatedAt: now, day: today,
                        resolvedTMDbID: result.resolvedTMDbID)
                    self.pendingSeriesKeys.remove(key)
                }
                self.pendingSeriesCount = self.pendingSeriesKeys.count
                self.rebuildEpisodeSnapshot(followed: followed)
            })
    }

    private func loadMovies(_ provider: any MetadataProvider, followed: [MediaPreview],
                            today: ReleaseCalendarDay, now: Date, id: UUID) async throws {
        let result = try await ReleaseCalendarService.load(provider: provider, followed: [],
            today: today, includeEpisodes: false)
        try Task.checkCancellation()
        guard requestID == id else { return }
        movieSnapshot = result
        movieUpdatedAt = now
        movieDay = today
        rebuildEpisodeSnapshot(followed: followed)
    }

    private func isFresh(_ date: Date?, now: Date) -> Bool {
        guard let date else { return false }
        return (0..<(15 * 60)).contains(now.timeIntervalSince(date))
    }

    private func shouldRetryFailure(_ count: Int, updatedAt: Date?, now: Date) -> Bool {
        count > 0 && updatedAt.map { now.timeIntervalSince($0) >= 5 * 60 } == true
    }

    private func rebuildEpisodeSnapshot(followed: [MediaPreview]) {
        var entries: [ReleaseCalendarEntry] = []
        var failures = 0
        var dates = [movieUpdatedAt].compactMap { $0 }
        for media in followed {
            let key = ReleaseCalendarPolicy.seriesKey(id: media.id, tmdbId: media.tmdbId)
            guard let cached = seriesCache[key] else { continue }
            entries += cached.snapshot.entries.map { value in
                var entry = value
                entry.media = media
                return entry
            }
            failures += cached.snapshot.failedLookups
            dates.append(cached.updatedAt)
        }
        episodeSnapshot = ReleaseCalendarSnapshot(entries: ReleaseCalendarPolicy.orderedUnique(entries),
            failedLookups: failures, followedSeriesCount: followed.count)
        updateLibrarySchedule()
        snapshot = ReleaseCalendarSnapshot(entries: ReleaseCalendarPolicy.orderedUnique(episodeSnapshot.entries + movieSnapshot.entries),
            failedLookups: failures + movieSnapshot.failedLookups, followedSeriesCount: followed.count)
        updatedAt = dates.max()
        badgeRevision = UUID()
    }

    private func updateLibrarySchedule() {
        let index = LibraryScheduledEpisodeIndex(releases: episodeSnapshot.entries, today: today)
        if libraryEpisodeReleases != index { libraryEpisodeReleases = index }
    }

    private func clearSnapshots() {
        missingTitleCount = 0
        totalSeriesCount = 0
        pendingSeriesCount = 0
        pendingSeriesKeys = []
        seriesCache = [:]
        loadedFollowed = [:]
        snapshot = ReleaseCalendarSnapshot()
        episodeSnapshot = ReleaseCalendarSnapshot()
        libraryEpisodeReleases = LibraryScheduledEpisodeIndex()
        movieSnapshot = ReleaseCalendarSnapshot()
        updatedAt = nil
        movieUpdatedAt = nil
        movieDay = nil
        badgeRevision = UUID()
    }
}
