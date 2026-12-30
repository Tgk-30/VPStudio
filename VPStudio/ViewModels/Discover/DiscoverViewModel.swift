import Foundation
import Observation

typealias DiscoverContinueWatchingRow = (history: WatchHistory, preview: MediaPreview)

enum DiscoverContinueWatchingReadIssue: Equatable {
    case history
    case nextEpisodes
}

@Observable
@MainActor
final class DiscoverViewModel {
    #if DEBUG
    /// How often Home's page description has been worked out (`DiscoverView.body`), for tests.
    @ObservationIgnored var homeBodyEvaluations = 0
    #endif

    private enum RemoteRowKind: CaseIterable, Sendable {
        case trendingMovies
        case trendingShows
        case popularMovies
        case topRatedMovies
        case nowPlayingMovies
        case upcomingMovies
    }

    private struct ContinueWatchingRead: Sendable {
        var rows: [DiscoverContinueWatchingRow]
        var nextEpisodeReadFailed = false
        var metadataReadFailed = false
        var unreadTitleArtwork: Set<String> = []
    }

    private struct PreloadedContinueWatching {
        let version: DatabaseManager.DiscoverShelfReadVersion
        let loadGeneration: Int
    }

    var continueWatching: [DiscoverContinueWatchingRow] = []
    private(set) var continueWatchingReadIssue: DiscoverContinueWatchingReadIssue?
    var continueWatchingNeedsRetry: Bool { continueWatchingReadIssue != nil }
    private(set) var savedHomeShelves: [UserLibraryEntry.ListType: [MediaPreview]] = [:]
    private(set) var settledSavedHomeShelfLists: Set<UserLibraryEntry.ListType> = []
    private(set) var failedSavedHomeShelfLists: Set<UserLibraryEntry.ListType> = []
    private(set) var isRefreshingSavedHomeShelves = false
    private(set) var allowsLocalSavedShelves = false
    var trendingMovies: [MediaPreview] = []
    var trendingShows: [MediaPreview] = []
    var popularMovies: [MediaPreview] = []
    var topRatedMovies: [MediaPreview] = []
    var nowPlayingMovies: [MediaPreview] = []
    var upcomingMovies: [MediaPreview] = []
    /// The server's validated lineup can include titles without wide art.
    var featuredBackdrops: [MediaPreview] = []
    var isLoading = true
    var error: AppError?

    // MARK: - AI Curated Recommendations

    var aiRecommendations: [AIMovieRecommendation] = []
    var aiHeroPreview: MediaPreview?
    var isLoadingAIRecommendations = false
    var aiRecommendationsEnabled = false
    var aiAutoGenerate = true
    var hasPerformedInitialLoad = false
    var hasCompletedInitialLoad: Bool { hasPerformedInitialLoad && initialLoadAttemptID == nil }
    let homeViewport = DiscoverHomeViewport()
    let featuredWorkspace = DiscoverFeaturedWorkspace()
    let featuredDetails = DiscoverFeaturedDetails()
    private(set) var initialLoadRetryGeneration = 0
    private var initialLoadAttemptID: UUID?
    private var aiRecommendationsLoaded = false
    private var aiResolvedPreviews: [String: MediaPreview] = [:]

    private var metadataService: (any MetadataProvider)? {
        didSet { featuredDetails.reset() }
    }
    private var database: DatabaseManager?
    private let metadataServiceFactory: @Sendable (MetadataProviderConfiguration) -> any MetadataProvider
    /// A test's URL protocol session for the default catalog and the services shelf.
    private let metadataSession: URLSession?
    private let continueWatchingRowsLoader: @Sendable (DatabaseManager) async throws -> ContinueWatchingRead
    private let savedHomeShelfLoader: @Sendable (DatabaseManager, Set<UserLibraryEntry.ListType>) async throws -> [UserLibraryEntry.ListType: [MediaPreview]]
    private var configuredMetadataConfiguration: MetadataProviderConfiguration?
    private(set) var serviceBrowser: ServiceBrowser?

    /// Banner extras for the Featured title on screen and the one after it.
    func loadFeaturedDetails(for items: [MediaPreview]) async {
        await featuredDetails.load(items, using: metadataService)
    }

    /// Logos in the catalog's language read first.
    var featuredLogoLanguage: CatalogLocale.Language {
        configuredMetadataConfiguration?.catalogLocale.language ?? .english
    }

    func retireServiceBrowser() {
        serviceBrowser?.retire()
        serviceBrowser = nil
    }
    private(set) var yawfDiscoveryAudience: YAWFDiscoveryAudience?
    private var needsYAWFConfigurationReload = false
    private var loadGeneration = 0
    private var continueWatchingLoadGeneration = 0
    @ObservationIgnored private var preloadedContinueWatching: PreloadedContinueWatching?
    private var savedHomeShelfGeneration = 0
    private var personalizedStateGeneration = 0
    private var localRecommendationFilterGeneration = 0
    private var publishedBundledSnapshotVersion: String?

    var isUsingYAWFCatalog: Bool { configuredMetadataConfiguration?.yawfCatalog != nil }
    var yawfHomeHistoryAccess: YAWFCatalogAccess? {
        guard !needsYAWFConfigurationReload, yawfDiscoveryAudience != nil else { return nil }
        return configuredMetadataConfiguration?.yawfCatalog
    }
    var visibleFeaturedTitles: [MediaPreview] {
        guard !needsYAWFConfigurationReload else { return [] }
        if isUsingYAWFCatalog { return yawfDiscoveryAudience == nil ? [] : featuredBackdrops }
        return DiscoverHeroPresentationPolicy.heroItems(
            featuredBackdrops: featuredBackdrops, trendingMovies: trendingMovies,
            trendingShows: trendingShows, popularMovies: popularMovies,
            topRatedMovies: topRatedMovies, nowPlayingMovies: nowPlayingMovies
        )
    }

    var showsPersonalizedRecommendations: Bool {
        !needsYAWFConfigurationReload && (!isUsingYAWFCatalog || yawfDiscoveryAudience == .full)
    }
    var discoverySemantics: MetadataDiscoverySemantics {
        if needsYAWFConfigurationReload || (isUsingYAWFCatalog && yawfDiscoveryAudience == nil) { return .unavailable }
        return metadataService?.capabilities.discoverySemantics ?? .curatedSnapshot
    }

    private static let minimumUniqueRegeneratedRecommendations = 4
    private static let maximumRegenerationAttempts = 3
    /// Row-level concurrency stays below OMDb's own per-ID detail fan-out. This lets a slow
    /// curated row coexist with useful live replacements without multiplying an uncached load
    /// into an unbounded request burst.
    nonisolated static let maximumConcurrentRemoteRows = 3

    init(
        metadataService: (any MetadataProvider)? = nil,
        database: DatabaseManager? = nil,
        metadataServiceFactory: (@Sendable (String) -> any MetadataProvider)? = nil,
        metadataConfigurationServiceFactory: (@Sendable (MetadataProviderConfiguration) -> any MetadataProvider)? = nil,
        continueWatchingRowsLoader: (@Sendable (DatabaseManager) async throws -> [DiscoverContinueWatchingRow])? = nil,
        savedHomeShelfLoader: (@Sendable (DatabaseManager, Set<UserLibraryEntry.ListType>) async throws -> [UserLibraryEntry.ListType: [MediaPreview]])? = nil,
        metadataSession: URLSession? = nil
    ) {
        self.metadataService = metadataService
        self.database = database
        self.metadataSession = metadataSession
        if let continueWatchingRowsLoader {
            self.continueWatchingRowsLoader = { database in
                ContinueWatchingRead(rows: try await continueWatchingRowsLoader(database))
            }
        } else {
            self.continueWatchingRowsLoader = { database in
                try await Self.fetchContinueWatchingRows(from: database)
            }
        }
        self.savedHomeShelfLoader = savedHomeShelfLoader ?? { database, lists in
            try await database.fetchSavedHomeShelves(lists: lists)
        }
        if let metadataConfigurationServiceFactory {
            self.metadataServiceFactory = metadataConfigurationServiceFactory
        } else if let metadataServiceFactory {
            self.metadataServiceFactory = { configuration in
                metadataServiceFactory(configuration.omdbApiKey ?? "")
            }
        } else {
            self.metadataServiceFactory = { configuration in
                if let access = configuration.yawfCatalog { return YAWFCatalogProvider(access: access) }
                return CachingMetadataProvider(
                    wrapping: MetadataProviderFactory.make(configuration: configuration, session: metadataSession),
                    configuration: configuration
                )
            }
        }
    }

    func configure(database: DatabaseManager) {
        let isFirstConfiguration = self.database == nil
        if isFirstConfiguration {
            self.database = database
        }

        guard isFirstConfiguration, hasCompletedInitialLoad else { return }
        Task { [weak self] in
            await self?.refreshLocalPersonalizationState()
        }
    }

    /// Latches one initial-load attempt across the view teardown that triggered
    /// it, while retaining an identity that lets only that attempt finalize the
    /// latch. A cancelled attempt can therefore re-arm loading without a stale
    /// completion racing a newer retry.
    func beginInitialLoadAttempt() -> UUID? {
        guard !hasPerformedInitialLoad, initialLoadAttemptID == nil else { return nil }
        let attemptID = UUID()
        initialLoadAttemptID = attemptID
        hasPerformedInitialLoad = true
        return attemptID
    }

    func finishInitialLoadAttempt(_ attemptID: UUID, completed: Bool) {
        guard initialLoadAttemptID == attemptID else { return }
        initialLoadAttemptID = nil
        hasPerformedInitialLoad = completed
        if !completed {
            initialLoadRetryGeneration &+= 1
        }
    }

    func load(apiKey: String) async {
        await load(configuration: MetadataProviderConfiguration(omdbApiKey: apiKey))
    }

    func load(configuration: MetadataProviderConfiguration) async {
        needsYAWFConfigurationReload = false
        loadGeneration &+= 1
        let generation = loadGeneration
        if configuredMetadataConfiguration != configuration || serviceBrowser == nil {
            retireServiceBrowser()
            serviceBrowser = ServiceBrowser.local(configuration, session: metadataSession)
        }
        if configuration.yawfCatalog == nil { allowsLocalSavedShelves = true }
        else { invalidateLocalSavedShelves() }

        if !configuration.isConfigured {
            if Self.shouldResetRemoteServiceForMissingConfiguration(configuredMetadataConfiguration) {
                metadataService = nil
                configuredMetadataConfiguration = nil
                clearProviderOwnedDiscoverState()
                await refreshAIHeroPreview()
                guard generation == loadGeneration, !Task.isCancelled else { return }
                await loadContinueWatching()

                if QARuntimeOptions.traktRefreshFixturePath != nil {
                    if generation == loadGeneration {
                        isLoading = false
                        error = nil
                    }
                    return
                }

                if generation == loadGeneration {
                    isLoading = false
                    error = .metadataSetupRequired(feature: "Discover")
                }
                return
            }

            if metadataService == nil {
                await refreshAIHeroPreview()
                guard generation == loadGeneration, !Task.isCancelled else { return }
                await loadContinueWatching()

                if QARuntimeOptions.traktRefreshFixturePath != nil {
                    if generation == loadGeneration {
                        isLoading = false
                        error = nil
                    }
                    return
                }

                if generation == loadGeneration {
                    isLoading = false
                    error = .metadataSetupRequired(feature: "Discover")
                }
                return
            }
        } else if metadataService == nil {
            metadataService = metadataServiceFactory(configuration)
            configuredMetadataConfiguration = configuration
        } else if let configuredMetadataConfiguration, configuredMetadataConfiguration != configuration {
            metadataService = metadataServiceFactory(configuration)
            self.configuredMetadataConfiguration = configuration
            clearProviderOwnedDiscoverState()
        } else if configuredMetadataConfiguration == nil {
            // Preserve explicitly injected metadata services (tests/previews),
            // but still remember the current configuration for later refreshes.
            configuredMetadataConfiguration = configuration
        }

        guard let service = metadataService else {
            if generation == loadGeneration {
                isLoading = false
                error = .metadataSetupRequired(feature: "Discover")
            }
            return
        }
        isLoading = true
        error = nil

        // OMDb has no batch Discover endpoint. Publish the versioned, bundled snapshot before
        // the first suspension point so the hero and every standard row are immediately usable
        // while the provider performs cache-backed per-ID hydration. A refresh never overwrites
        // retained live rows with this fallback, and TMDb-only/unconfigured sessions never seed it.
        publishBundledSnapshotIfNeeded(configuration: configuration)

        // Local history and remote rows are independent. Start both lanes together so a busy
        // database cannot hold the first live OMDb row, and a slow hero/detail request cannot
        // serialize every secondary row. Each completed row replaces its fallback immediately.
        async let continueWatchingLoad: Void = loadContinueWatching()
        let firstFailure: Error?
        if let access = configuration.yawfCatalog {
            firstFailure = await loadYAWFHome(access: access, generation: generation)
        } else {
            firstFailure = await loadRemoteRows(using: service, generation: generation)
        }
        _ = await continueWatchingLoad

        guard generation == loadGeneration else { return }

        if Task.isCancelled {
            isLoading = false
            return
        }

        if !hasUsableRemoteDiscoverRows, let firstFailure {
            error = AppError(firstFailure, fallback: configuration.yawfCatalog == nil ? .network(.transport("Failed to load discover content.")) : nil)
        }

        isLoading = false

        if showsPersonalizedRecommendations, !aiRecommendations.isEmpty {
            await refreshAIHeroPreview()
        }
    }

    func refresh() async {
        await load(configuration: configuredMetadataConfiguration ?? MetadataProviderConfiguration())
    }

    func invalidateYAWFCatalog() {
        guard isUsingYAWFCatalog else { return }
        loadGeneration &+= 1
        personalizedStateGeneration &+= 1
        metadataService = nil
        configuredMetadataConfiguration = nil
        needsYAWFConfigurationReload = true
        clearProviderOwnedDiscoverState()
        isLoading = false
    }

    func showConfigurationError(_ failure: Error) {
        retireServiceBrowser()
        invalidateYAWFCatalog()
        invalidateLocalSavedShelves()
        isLoading = false
        error = AppError(failure)
    }

    private func loadYAWFHome(access: YAWFCatalogAccess, generation: Int) async -> Error? {
        do {
            let home = try await YAWFCatalogProvider(access: access).discoveryHome()
            guard generation == loadGeneration, !Task.isCancelled else { return nil }
            if let yawfDiscoveryAudience, yawfDiscoveryAudience != home.audience {
                featuredWorkspace.reset()
                homeViewport.forgetServerContinueWatching()
            }
            yawfDiscoveryAudience = home.audience
            // On Server Mode, an empty or restricted rail is authoritative.
            // Never fill it with bundled or previously authorized titles.
            trendingMovies = home.rails[.trendingMovies] ?? []
            trendingShows = home.rails[.trendingShows] ?? []
            popularMovies = home.rails[.popularMovies] ?? []
            topRatedMovies = home.rails[.topRatedMovies] ?? []
            nowPlayingMovies = home.rails[.nowPlayingMovies] ?? []
            upcomingMovies = home.rails[.upcomingMovies] ?? []
            featuredBackdrops = home.featuredTitles
            return nil
        } catch {
            guard generation == loadGeneration, !Task.isCancelled else { return nil }
            yawfDiscoveryAudience = nil
            if error is YAWFCatalogError {
                featuredWorkspace.reset()
                homeViewport.forgetServerContinueWatching()
            }
            clearRemoteDiscoverRows()
            return error
        }
    }

    /// On browser recreation, check configuration privately. A transient settings
    /// read failure isn't evidence that a provider was removed.
    func refreshAfterBrowserReturn(configuration: MetadataProviderConfiguration?) async {
        guard hasCompletedInitialLoad, !Task.isCancelled else { return }
        if let configuration {
            let changed = configuration.isConfigured
                ? configuration != configuredMetadataConfiguration
                : configuredMetadataConfiguration?.isConfigured == true
            if changed || needsYAWFConfigurationReload {
                preloadedContinueWatching = nil
                await load(configuration: configuration)
                return
            }
        }
        await refreshLocalPersonalizationState(reusingPreloadedShelf: true)
    }

    func preloadContinueWatchingForBrowserReturn(canPublish: @MainActor () -> Bool) async {
        guard let database, !Task.isCancelled, canPublish() else { return }
        let before = try? await database.discoverShelfReadVersion()
        guard !Task.isCancelled, canPublish(), let load = await readContinueWatching(canPublish: canPublish),
              let before else { return }
        let after = try? await database.discoverShelfReadVersion()
        guard !Task.isCancelled, canPublish(), load == continueWatchingLoadGeneration, before == after else { return }
        preloadedContinueWatching = .init(version: before, loadGeneration: load)
    }

    private func consumePreloadedContinueWatching() async -> Bool {
        let preload = preloadedContinueWatching
        preloadedContinueWatching = nil
        guard let preload, let database, preload.loadGeneration == continueWatchingLoadGeneration else { return false }
        let current = try? await database.discoverShelfReadVersion()
        return !Task.isCancelled && preload.loadGeneration == continueWatchingLoadGeneration && current == preload.version
    }

    func loadContinueWatching(canPublish: @MainActor () -> Bool = { true }) async {
        _ = await readContinueWatching(canPublish: canPublish)
    }

    // Only a fully delivered projection can stand in for the return read.
    private func readContinueWatching(canPublish: @MainActor () -> Bool) async -> Int? {
        guard let database, !Task.isCancelled, canPublish() else { return nil }
        preloadedContinueWatching = nil
        continueWatchingLoadGeneration &+= 1
        let generation = continueWatchingLoadGeneration
        func ownsLoad() -> Bool {
            !Task.isCancelled && generation == continueWatchingLoadGeneration && canPublish()
        }
        do {
            let read = try await continueWatchingRowsLoader(database)
            guard ownsLoad() else { return nil }
            var rows = read.rows
            if read.nextEpisodeReadFailed {
                let prior = continueWatching.filter { $0.history.isCompleted }
                let candidates = prior.compactMap { DiscoverPlayNextSelection(completion: $0.history, preview: $0.preview) }
                let retained = (try? await database.revalidateRetainedDiscoverNextCards(candidates)) ?? []
                guard ownsLoad() else { return nil }
                rows = Self.mergeContinueWatching(resumed: read.rows, next: prior.filter { retained.contains($0.history.id) })
            }
            if !read.unreadTitleArtwork.isEmpty {
                rows = retainContinueWatchingArtwork(in: rows, unreadHistoryIDs: read.unreadTitleArtwork)
            }
            let issue: DiscoverContinueWatchingReadIssue? = read.nextEpisodeReadFailed ? .nextEpisodes : nil
            if continueWatchingReadIssue != issue { continueWatchingReadIssue = issue }
            // Close can preload the exact same shelf before Home mounts again.
            // Include the full checkpoint and artwork: either can change in place.
            if !continueWatching.elementsEqual(rows, by: {
                $0.history == $1.history && $0.preview == $1.preview
            }) { continueWatching = rows }
            return read.nextEpisodeReadFailed || read.metadataReadFailed ? nil : generation
        } catch is CancellationError {
            return nil
        } catch {
            guard ownsLoad(), continueWatchingReadIssue != .history else { return nil }
            // An unread shelf is not an empty shelf. Keep the last confirmed
            // cards and keep this failure separate from catalog setup.
            continueWatchingReadIssue = .history
            return nil
        }
    }

    private func retainContinueWatchingArtwork(in rows: [DiscoverContinueWatchingRow],
                                              unreadHistoryIDs: Set<String>) -> [DiscoverContinueWatchingRow] {
        let previous = Dictionary(continueWatching.map { ($0.history.id, $0) }, uniquingKeysWith: { first, _ in first })
        return rows.map { row in
            guard unreadHistoryIDs.contains(row.history.id), let prior = previous[row.history.id],
                  prior.history.mediaId == row.history.mediaId,
                  prior.preview.type == row.preview.type, prior.preview.episodeId == row.preview.episodeId else { return row }
            // The new history and identity remain authoritative. Only
            // missing artwork for this already displayed card can carry over.
            var preview = row.preview
            preview.posterPath = preview.posterPath ?? prior.preview.posterPath
            preview.backdropPath = preview.backdropPath ?? prior.preview.backdropPath
            return (row.history, preview)
        }
    }

    /// Called synchronously from the ContentView-owned reset notification handler. Clearing first
    /// prevents a single frame of retained viewing history; advancing the generation prevents a
    /// database task that read before the reset transaction from publishing after it finishes.
    func handleSensitiveDataReset() {
        // Release the provider actor too: it owns the old in-memory OMDb credential and response
        // cache even after Settings/Keychain storage has been wiped.
        loadGeneration &+= 1
        continueWatchingLoadGeneration &+= 1
        preloadedContinueWatching = nil
        invalidateLocalSavedShelves()
        retireServiceBrowser()
        personalizedStateGeneration &+= 1
        metadataService = nil
        configuredMetadataConfiguration = nil
        needsYAWFConfigurationReload = false
        yawfDiscoveryAudience = nil
        publishedBundledSnapshotVersion = nil
        clearRemoteDiscoverRows()
        continueWatching = []
        if continueWatchingNeedsRetry { continueWatchingReadIssue = nil }
        homeViewport.reset()
        featuredWorkspace.reset()
        aiRecommendations = []
        aiResolvedPreviews = [:]
        aiHeroPreview = nil
        aiRecommendationsEnabled = false
        aiAutoGenerate = true
        aiRecommendationsLoaded = false
        isLoadingAIRecommendations = false
        isLoading = false
        error = nil
        initialLoadAttemptID = nil
        hasPerformedInitialLoad = false
        initialLoadRetryGeneration &+= 1
    }

    func refreshLocalPersonalizationState(reusingPreloadedShelf: Bool = false) async {
        guard !Task.isCancelled else { return }
        let generation = personalizedStateGeneration
        localRecommendationFilterGeneration &+= 1
        let filterGeneration = localRecommendationFilterGeneration
        let reused = reusingPreloadedShelf ? await consumePreloadedContinueWatching() : false
        guard generation == personalizedStateGeneration,
              filterGeneration == localRecommendationFilterGeneration, !Task.isCancelled else { return }
        if !reused { await loadContinueWatching() }
        guard generation == personalizedStateGeneration,
              filterGeneration == localRecommendationFilterGeneration, !Task.isCancelled else { return }
        guard showsPersonalizedRecommendations, !aiRecommendations.isEmpty else {
            if aiHeroPreview != nil { aiHeroPreview = nil }
            return
        }

        let recommendations = aiRecommendations
        let filtered = await filterOutWatchedAndRated(recommendations: recommendations)
        guard generation == personalizedStateGeneration, filterGeneration == localRecommendationFilterGeneration,
              !Task.isCancelled, showsPersonalizedRecommendations, aiRecommendations == recommendations else { return }
        // Filtering already-admitted recommendations is local. Keep their
        // resolved art even if the provider is offline after playback.
        if filtered != recommendations {
            let keys = Set(filtered.map { Self.aiRecommendationLookupKey(for: $0) })
            aiResolvedPreviews = aiResolvedPreviews.filter { keys.contains($0.key) }
            aiRecommendations = filtered
        }
        let hero = filtered.first.map { aiPreview(for: $0) }
        if aiHeroPreview != hero { aiHeroPreview = hero }
    }

    func invalidateLocalSavedShelves() {
        allowsLocalSavedShelves = false
        savedHomeShelfGeneration &+= 1
        savedHomeShelves = [:]
        settledSavedHomeShelfLists = []
        failedSavedHomeShelfLists = []
        isRefreshingSavedHomeShelves = false
    }

    func loadSavedHomeShelves(lists: Set<UserLibraryEntry.ListType>) async {
        guard !Task.isCancelled else { return }
        savedHomeShelfGeneration &+= 1
        let generation = savedHomeShelfGeneration
        let lists = lists.filter(\.supportsFolders)
        guard allowsLocalSavedShelves, !lists.isEmpty, let database else {
            savedHomeShelves = [:]
            settledSavedHomeShelfLists = []
            failedSavedHomeShelfLists = []
            isRefreshingSavedHomeShelves = false
            return
        }
        // A disabled shelf leaves immediately, not once the next read succeeds.
        let retained = savedHomeShelves.filter { lists.contains($0.key) }
        if retained != savedHomeShelves { savedHomeShelves = retained }
        let previousFailures = failedSavedHomeShelfLists.intersection(lists)
        if previousFailures != failedSavedHomeShelfLists { failedSavedHomeShelfLists = previousFailures }
        let previouslySettled = settledSavedHomeShelfLists.intersection(lists)
        if previouslySettled != settledSavedHomeShelfLists { settledSavedHomeShelfLists = previouslySettled }
        if !isRefreshingSavedHomeShelves { isRefreshingSavedHomeShelves = true }
        defer {
            if generation == savedHomeShelfGeneration { isRefreshingSavedHomeShelves = false }
        }
        func ownsRead() -> Bool {
            generation == savedHomeShelfGeneration && allowsLocalSavedShelves && !Task.isCancelled
        }
        do {
            let rows = try await savedHomeShelfLoader(database, lists)
            guard ownsRead() else { return }
            let refreshed = rows.filter { lists.contains($0.key) }
            if refreshed != savedHomeShelves { savedHomeShelves = refreshed }
            if !failedSavedHomeShelfLists.isEmpty { failedSavedHomeShelfLists = [] }
        } catch {
            guard ownsRead() else { return }
            // A read failure does not prove that these memberships were removed.
            if failedSavedHomeShelfLists != lists { failedSavedHomeShelfLists = lists }
        }
        if settledSavedHomeShelfLists != lists { settledSavedHomeShelfLists = lists }
    }

    private func loadRemoteRows(
        using service: any MetadataProvider,
        generation: Int
    ) async -> Error? {
        let rowKinds = RemoteRowKind.allCases.filter {
            $0 != .upcomingMovies || service.capabilities.discoverySemantics == .live
        }
        let concurrencyLimit = min(Self.maximumConcurrentRemoteRows, rowKinds.count)
        var nextRowIndex = 0
        var firstFailure: Error?

        await withTaskGroup(of: (RemoteRowKind, Result<MetadataSearchResult, Error>).self) { group in
            for _ in 0 ..< concurrencyLimit {
                let kind = rowKinds[nextRowIndex]
                nextRowIndex += 1
                group.addTask {
                    await Self.fetchRemoteRow(kind, using: service)
                }
            }

            while let (kind, result) = await group.next() {
                guard generation == loadGeneration, !Task.isCancelled else {
                    group.cancelAll()
                    return
                }

                switch result {
                case .success(let value):
                    publishLiveItemsIfUsable(value.items, for: kind)
                case .failure(let error):
                    if !(error is CancellationError), firstFailure == nil {
                        firstFailure = error
                    }
                }

                if nextRowIndex < rowKinds.count {
                    let nextKind = rowKinds[nextRowIndex]
                    nextRowIndex += 1
                    group.addTask {
                        await Self.fetchRemoteRow(nextKind, using: service)
                    }
                }
            }
        }

        return firstFailure
    }

    private nonisolated static func fetchRemoteRow(
        _ kind: RemoteRowKind,
        using service: any MetadataProvider
    ) async -> (RemoteRowKind, Result<MetadataSearchResult, Error>) {
        do {
            try Task.checkCancellation()
            let result: MetadataSearchResult
            switch kind {
            case .trendingMovies:
                result = try await service.getTrending(type: .movie, timeWindow: .week, page: 1)
            case .trendingShows:
                result = try await service.getTrending(type: .series, timeWindow: .week, page: 1)
            case .popularMovies:
                result = try await service.getCategory(.popular, type: .movie, page: 1)
            case .topRatedMovies:
                result = try await service.getCategory(.topRated, type: .movie, page: 1)
            case .nowPlayingMovies:
                result = try await service.getCategory(.nowPlaying, type: .movie, page: 1)
            case .upcomingMovies:
                result = try await service.getCategory(.upcoming, type: .movie, page: 1)
            }
            try Task.checkCancellation()
            return (kind, .success(result))
        } catch {
            return (kind, .failure(error))
        }
    }

    private nonisolated static let continueWatchingLimit = 10

    private nonisolated static func fetchContinueWatchingRows(
        from database: DatabaseManager
    ) async throws -> ContinueWatchingRead {
        var resumed = try await fetchResumableRows(from: database)
        try Task.checkCancellation()
        // Only ten distinct, visible bookmarks can establish a lower bound.
        // Replacing one with a newer Next still leaves ten titles on Home.
        let oldestVisible = resumed.rows.count == continueWatchingLimit
            ? resumed.rows.map(\.history.watchedAt).min() : nil
        let next: [(history: WatchHistory, episode: Episode)]
        do {
            next = try await database.fetchDiscoverEpisodeContinuations(notBefore: oldestVisible)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            resumed.nextEpisodeReadFailed = true
            return resumed
        }
        guard !next.isEmpty else { return resumed }
        let nextTitles = try? await database.fetchMediaItemsResolvingAliases(ids: next.map(\.history.mediaId))
        try Task.checkCancellation()
        if nextTitles == nil {
            resumed.metadataReadFailed = true
            resumed.unreadTitleArtwork.formUnion(next.map(\.history.id))
        }
        let knownTitles = nextTitles ?? [:]
        let additions: [DiscoverContinueWatchingRow] = next.compactMap { row in
            let cached = knownTitles[row.history.mediaId]
            let mediaID = cached?.id ?? row.history.mediaId
            guard cached?.type != .movie,
                  let title = PlayerMetadataTextPolicy.text(cached?.title, limit: 240)
                    ?? PlayerMetadataTextPolicy.text(row.history.title, limit: 240) else { return nil }
            return (row.history, MediaPreview(id: mediaID, type: .series, title: title,
                year: cached?.year, posterPath: cached?.posterPath, backdropPath: cached?.backdropPath,
                imdbRating: cached?.imdbRating, tmdbId: cached?.tmdbId, episodeId: row.episode.id,
                seasonNumber: row.episode.seasonNumber, episodeNumber: row.episode.episodeNumber,
                episodeTitle: row.episode.title, episodeStillPath: row.episode.stillPath))
        }
        resumed.rows = mergeContinueWatching(resumed: resumed.rows, next: additions)
        return resumed
    }

    private nonisolated static func mergeContinueWatching(
        resumed: [DiscoverContinueWatchingRow], next: [DiscoverContinueWatchingRow]
    ) -> [DiscoverContinueWatchingRow] {
        guard !next.isEmpty else { return resumed }
        var latestResume: [String: Date] = [:]
        for row in resumed where row.preview.type == .series {
            latestResume[row.preview.id] = max(latestResume[row.preview.id] ?? .distantPast, row.history.watchedAt)
        }
        let currentNext = next.filter { row in
            latestResume[row.preview.id].map { $0 < row.history.watchedAt } ?? true
        }
        let advancedTitles = Set(currentNext.map(\.preview.id))
        let remaining = resumed.filter { $0.preview.type != .series || !advancedTitles.contains($0.preview.id) }
        let ordered = (remaining + currentNext).enumerated().sorted { lhs, rhs in
            let a = lhs.element.history.watchedAt, b = rhs.element.history.watchedAt
            return a != b ? a > b : lhs.offset < rhs.offset
        }
        var seen = Set<String>()
        var shelf: [DiscoverContinueWatchingRow] = []
        for entry in ordered {
            let row = entry.element
            guard seen.insert(row.preview.id).inserted else { continue }
            shelf.append(row)
            if shelf.count == continueWatchingLimit { break }
        }
        return shelf
    }

    private nonisolated static func fetchResumableRows(
        from database: DatabaseManager
    ) async throws -> ContinueWatchingRead {
        var cursor: LibraryHistoryCursor?
        var seenRows = Set<String>()
        var result = ContinueWatchingRead(rows: [])
        // Stop after ten usable cards, not ten (or twenty) history events.
        // Completed watches don't use up the read window; quick starts,
        // invalid checkpoints and repeated identities don't use up the shelf.
        repeat {
            try Task.checkCancellation()
            let batch = try await database.fetchUnfinishedWatchHistoryBatch(after: cursor)
            cursor = batch.next
            let inProgress = batch.records.filter {
                guard !$0.isCompleted, WatchProgressResumePolicy.resumeTime(for: $0) != nil else { return false }
                // For episodes, transition from Play Next to Resume as soon
                // as the position is usable. Keep the extra quick-start
                // filter for movies, which have no Play Next card to replace.
                return $0.episodeId?.isEmpty == false || $0.duration <= 0
                    || $0.progressPercent > WatchProgressResumePolicy.minimumContinueWatchingFraction
            }
            guard !inProgress.isEmpty else { continue }

            let mediaIDs = inProgress.map(\.mediaId)
            async let metadata = try? database.fetchMediaItemsResolvingAliases(ids: mediaIDs)
            async let episodes = try? database.cachedEpisodesForWatchHistory(inProgress, includeCoordinateIDs: true)
            let titleMetadata = await metadata
            let cachedByID = titleMetadata ?? [:]
            let episodeMetadata = await episodes
            let cachedEpisodes = episodeMetadata ?? [:]
            try Task.checkCancellation()
            if titleMetadata == nil {
                result.unreadTitleArtwork.formUnion(inProgress.map(\.id))
            }
            if titleMetadata == nil || episodeMetadata == nil { result.metadataReadFailed = true }

            for entry in inProgress {
                guard let row = continueWatchingRow(entry, cached: cachedByID[entry.mediaId],
                                                    episode: cachedEpisodes[entry.id]),
                      seenRows.insert(row.preview.id).inserted,
                      !batch.removedIDs.contains(entry.id) else { continue }
                result.rows.append(row)
                if result.rows.count == continueWatchingLimit { return result }
            }
        } while cursor != nil
        return result
    }

    private nonisolated static func continueWatchingRow(
        _ entry: WatchHistory, cached: MediaItem?, episode: Episode?
    ) -> DiscoverContinueWatchingRow? {
        let coordinates = TraktEpisodeIdentifierPolicy.seasonEpisode(from: entry.episodeId)
        let episodeTitle = episode?.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let savedTitle = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cachedTitle = cached?.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let title = cachedTitle.flatMap({ $0.isEmpty ? nil : $0 }) ?? (savedTitle.isEmpty ? nil : savedTitle)
        else { return nil }
        let storedSeriesID = entry.mediaId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("series-")
        let type: MediaType = entry.episodeId == nil ? cached?.type ?? (storedSeriesID ? .series : .movie) : .series
        guard type == .movie || entry.episodeId != nil else { return nil }
        let preview = MediaPreview(
            id: cached?.id ?? entry.mediaId,
            type: type,
            title: title,
            year: cached?.year,
            posterPath: cached?.posterPath,
            backdropPath: cached?.backdropPath,
            imdbRating: cached?.imdbRating,
            tmdbId: cached?.tmdbId,
            episodeId: entry.episodeId,
            seasonNumber: coordinates?.season ?? episode?.seasonNumber,
            episodeNumber: coordinates?.episode ?? episode?.episodeNumber,
            episodeTitle: episodeTitle.flatMap { $0.isEmpty ? nil : $0 },
            episodeStillPath: episode?.stillPath
        )
        return (entry, preview)
    }

    private var hasUsableRemoteDiscoverRows: Bool {
        !trendingMovies.isEmpty
            || !trendingShows.isEmpty
            || !popularMovies.isEmpty
            || !topRatedMovies.isEmpty
            || !nowPlayingMovies.isEmpty
            || !upcomingMovies.isEmpty
    }

    private func publishBundledSnapshotIfNeeded(configuration: MetadataProviderConfiguration) {
        guard configuration.yawfCatalog == nil, configuration.hasOMDb,
              publishedBundledSnapshotVersion == nil else {
            return
        }

        let snapshot = BundledDiscoverSnapshot.current
        guard snapshot.hasUsableStandardRows else { return }

        if trendingMovies.isEmpty { trendingMovies = snapshot.trendingMovies }
        if trendingShows.isEmpty { trendingShows = snapshot.trendingShows }
        if popularMovies.isEmpty { popularMovies = snapshot.popularMovies }
        if topRatedMovies.isEmpty { topRatedMovies = snapshot.topRatedMovies }
        if nowPlayingMovies.isEmpty { nowPlayingMovies = snapshot.nowPlayingMovies }
        if featuredBackdrops.isEmpty { featuredBackdrops = snapshot.featuredBackdrops }
        publishedBundledSnapshotVersion = snapshot.version
    }

    /// A successful empty provider result is not useful hydration and must not erase a usable
    /// bundled or previously-live row. Provider clients own transport/identity validation; this
    /// layer keeps a renderable hero until wide art arrives. Upcoming is different: a successful
    /// empty response must clear expired release entries rather than advertise stale releases.
    private func publishLiveItemsIfUsable(_ items: [MediaPreview], for kind: RemoteRowKind) {
        guard !items.isEmpty || kind == .upcomingMovies else { return }

        switch kind {
        case .trendingMovies:
            trendingMovies = items
            let liveBackdrops = Array(items.filter { $0.backdropURL != nil }.prefix(5))
            if !liveBackdrops.isEmpty {
                featuredBackdrops = liveBackdrops
            }
        case .trendingShows:
            trendingShows = items
        case .popularMovies:
            popularMovies = items
        case .topRatedMovies:
            topRatedMovies = items
        case .nowPlayingMovies:
            nowPlayingMovies = items
        case .upcomingMovies:
            upcomingMovies = items
        }
    }

    private func clearRemoteDiscoverRows() {
        trendingMovies = []
        trendingShows = []
        popularMovies = []
        topRatedMovies = []
        nowPlayingMovies = []
        upcomingMovies = []
        featuredBackdrops = []
    }

    private func clearProviderOwnedDiscoverState() {
        publishedBundledSnapshotVersion = nil
        yawfDiscoveryAudience = nil
        clearRemoteDiscoverRows()
        featuredWorkspace.reset()
        homeViewport.forgetServerContinueWatching()
        aiHeroPreview = nil
        error = nil
    }

    nonisolated static func shouldResetRemoteServiceForMissingKey(configuredApiKey: String?) -> Bool {
        shouldResetRemoteServiceForMissingConfiguration(MetadataProviderConfiguration(omdbApiKey: configuredApiKey))
    }

    nonisolated static func shouldResetRemoteServiceForMissingConfiguration(
        _ configuration: MetadataProviderConfiguration?
    ) -> Bool {
        configuration?.isConfigured == true
    }

    nonisolated static func shouldKeepRecommendation(
        title: String,
        recommendationMediaID: String,
        recommendationType: MediaType,
        imdbId: String?,
        tmdbId: Int?,
        ratedMediaIds: Set<String>,
        libraryMediaIds: Set<String>,
        watchedMediaIds: Set<String>,
        ratedTitles: Set<String>,
        watchedTitles: Set<String>,
        libraryTitles: Set<String>
    ) -> Bool {
        let titleLower = title.lowercased()

        if ratedMediaIds.contains(recommendationMediaID) { return false }
        if libraryMediaIds.contains(recommendationMediaID) { return false }
        if watchedMediaIds.contains(recommendationMediaID) { return false }

        if let imdbId {
            let normalizedIMDbID = IMDbIdentifierPolicy.appScopedID(in: imdbId) ?? imdbId.lowercased()
            let imdbCandidates: Set<String> = [
                imdbId,
                normalizedIMDbID,
                "imdb-\(normalizedIMDbID)",
                "\(recommendationType.rawValue)-imdb-\(normalizedIMDbID)",
                "\(recommendationType.rawValue)-omdb-\(normalizedIMDbID)",
            ]
            if !ratedMediaIds.isDisjoint(with: imdbCandidates) { return false }
            if !libraryMediaIds.isDisjoint(with: imdbCandidates) { return false }
            if !watchedMediaIds.isDisjoint(with: imdbCandidates) { return false }
        }

        if let tmdbId {
            let tmdbCandidates: Set<String> = [
                "tmdb-\(tmdbId)",
                "\(recommendationType.rawValue)-tmdb-\(tmdbId)",
            ]
            if !ratedMediaIds.isDisjoint(with: tmdbCandidates) { return false }
            if !libraryMediaIds.isDisjoint(with: tmdbCandidates) { return false }
            if !watchedMediaIds.isDisjoint(with: tmdbCandidates) { return false }
        }

        if ratedTitles.contains(titleLower) { return false }
        if watchedTitles.contains(titleLower) { return false }
        if libraryTitles.contains(titleLower) { return false }

        return true
    }

    nonisolated static func imdbIDsMatch(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let left = IMDbIdentifierPolicy.appScopedID(in: lhs),
              let right = IMDbIdentifierPolicy.appScopedID(in: rhs) else {
            return false
        }
        return left == right
    }

    // MARK: - AI Curated Recommendations

    func loadAIRecommendationsIfNeeded(aiManager: AIAssistantManager, settingsManager: SettingsManager) async {
        guard showsPersonalizedRecommendations, !aiRecommendationsLoaded else { return }
        let generation = personalizedStateGeneration
        // Latch synchronously, BEFORE any await. The owning DiscoverView's `.task` is torn down
        // and its task cancelled whenever the user leaves the Discover tab (ContentView hosts tabs
        // via a `switch`, recreating the view on return). If we only set the latch after the slow
        // `await aiManager.getRecommendations(...)`, a tab-leave mid-flight would leave the latch
        // `false`, re-firing the expensive LLM request on every tab switch. Setting it here — on the
        // view model that persists as ContentView `@State` — makes the cache sticky for the app
        // launch. A real config change (reloadAIRecommendationSettings) or an explicit user action
        // (refresh/regenerate) resets the latch deliberately to force a fresh fetch.
        aiRecommendationsLoaded = true
        let enabled = (try? await settingsManager.getBool(key: SettingsKeys.discoverAIRecommendationsEnabled)) ?? false
        guard generation == personalizedStateGeneration, !Task.isCancelled else { return }
        aiRecommendationsEnabled = enabled
        guard enabled else { return }

        // On when never set. When it can't be read, nothing is sent, and the next reload of the row reads it again.
        let savedAutoGen = try? await settingsManager.getBool(key: SettingsKeys.aiAutoGenerate, default: true)
        let autoGen = savedAutoGen ?? false
        guard generation == personalizedStateGeneration, !Task.isCancelled else { return }
        aiAutoGenerate = autoGen

        if !autoGen {
            // Load cached recommendations instead of fetching new ones
            await loadCachedRecommendations(settingsManager: settingsManager)
            guard generation == personalizedStateGeneration, !Task.isCancelled else { return }
            aiRecommendationsLoaded = savedAutoGen != nil
            return
        }

        let hasConfiguredProvider = await aiManager.hasConfiguredProvider
        guard generation == personalizedStateGeneration, !Task.isCancelled else { return }
        guard hasConfiguredProvider else {
            clearAIRowState()
            aiRecommendationsLoaded = true
            return
        }

        await fetchAIRecommendations(aiManager: aiManager, settingsManager: settingsManager)
    }

    func reloadAIRecommendationSettings(aiManager: AIAssistantManager, settingsManager: SettingsManager) async {
        guard showsPersonalizedRecommendations else { return }
        let generation = personalizedStateGeneration
        let enabled = (try? await settingsManager.getBool(key: SettingsKeys.discoverAIRecommendationsEnabled)) ?? false
        guard generation == personalizedStateGeneration, !Task.isCancelled else { return }
        aiRecommendationsEnabled = enabled
        // On when never set. When it can't be read, nothing is sent, and the next reload of the row reads it again.
        let savedAutoGen = try? await settingsManager.getBool(key: SettingsKeys.aiAutoGenerate, default: true)
        let autoGen = savedAutoGen ?? false
        guard generation == personalizedStateGeneration, !Task.isCancelled else { return }
        aiAutoGenerate = autoGen
        aiRecommendationsLoaded = false

        guard enabled else {
            aiRecommendations = []
            aiResolvedPreviews = [:]
            aiHeroPreview = nil
            isLoadingAIRecommendations = false
            return
        }

        if !autoGen {
            await loadCachedRecommendations(settingsManager: settingsManager)
            guard generation == personalizedStateGeneration, !Task.isCancelled else { return }
            aiRecommendationsLoaded = savedAutoGen != nil
            return
        }

        let hasConfiguredProvider = await aiManager.hasConfiguredProvider
        guard generation == personalizedStateGeneration, !Task.isCancelled else { return }
        guard hasConfiguredProvider else {
            clearAIRowState()
            aiRecommendationsLoaded = true
            return
        }

        await fetchAIRecommendations(aiManager: aiManager, settingsManager: settingsManager)
    }

    func refreshAIRecommendations(aiManager: AIAssistantManager) async {
        let generation = personalizedStateGeneration
        guard await aiManager.hasConfiguredProvider else {
            guard generation == personalizedStateGeneration, !Task.isCancelled else { return }
            clearAIRowState()
            aiRecommendationsLoaded = true
            return
        }
        guard generation == personalizedStateGeneration, !Task.isCancelled else { return }
        aiRecommendationsLoaded = false
        await fetchAIRecommendations(aiManager: aiManager, settingsManager: nil)
    }

    func regenerateAIRecommendations(aiManager: AIAssistantManager, settingsManager: SettingsManager) async {
        let generation = personalizedStateGeneration
        guard await aiManager.hasConfiguredProvider else {
            guard generation == personalizedStateGeneration, !Task.isCancelled else { return }
            clearAIRowState()
            aiRecommendationsLoaded = true
            return
        }
        guard generation == personalizedStateGeneration, !Task.isCancelled else { return }
        aiRecommendationsLoaded = false
        await fetchRegeneratedAIRecommendations(
            aiManager: aiManager,
            settingsManager: settingsManager,
            excludingRecommendations: aiRecommendations
        )
    }

    func refreshResolvedAIPreviewsIfNeeded() async {
        guard showsPersonalizedRecommendations, !aiRecommendations.isEmpty else { return }
        let generation = personalizedStateGeneration
        let (sanitizedRecommendations, resolvedPreviews) = await sanitizeAIRecommendations(aiRecommendations)
        guard generation == personalizedStateGeneration, !Task.isCancelled else { return }
        await updateAIRecommendations(sanitizedRecommendations, resolvedPreviews: resolvedPreviews)
    }

    @MainActor
    private func clearAIRowState() {
        aiRecommendationsEnabled = false
        aiRecommendations = []
        aiResolvedPreviews = [:]
        aiHeroPreview = nil
        isLoadingAIRecommendations = false
    }

    private func fetchAIRecommendations(aiManager: AIAssistantManager, settingsManager: SettingsManager?) async {
        let generation = personalizedStateGeneration
        isLoadingAIRecommendations = true
        defer {
            if generation == personalizedStateGeneration {
                isLoadingAIRecommendations = false
            }
        }
        do {
            let context = AssistantContext()
            let recommendations = try await aiManager.getRecommendations(context: context)
            let (sanitizedRecommendations, resolvedPreviews) = await sanitizeAIRecommendations(recommendations)
            let filtered = await filterOutWatchedAndRated(recommendations: sanitizedRecommendations)
            guard generation == personalizedStateGeneration, !Task.isCancelled else { return }
            await updateAIRecommendations(filtered, resolvedPreviews: resolvedPreviews)
            guard generation == personalizedStateGeneration, !Task.isCancelled else { return }
            aiRecommendationsLoaded = true

            // Cache the recommendations for offline / auto-generate-off use
            if let settingsManager {
                await cacheRecommendations(filtered, settingsManager: settingsManager)
            }
        } catch {
            // A real (non-cancellation) first-fetch failure — no network, rate limit, parse miss —
            // must NOT permanently latch the row empty for the whole launch. Reset the latch so the
            // next Discover appearance retries. Cancellation (tab-leave teardown) keeps the latch
            // sticky so we don't re-fire the expensive LLM on every tab switch (the original bug).
            if generation == personalizedStateGeneration, !Task.isCancelled {
                aiRecommendationsLoaded = false
            }
        }
    }

    private func fetchRegeneratedAIRecommendations(
        aiManager: AIAssistantManager,
        settingsManager: SettingsManager,
        excludingRecommendations: [AIMovieRecommendation]
    ) async {
        let generation = personalizedStateGeneration
        isLoadingAIRecommendations = true
        defer {
            if generation == personalizedStateGeneration {
                isLoadingAIRecommendations = false
            }
        }

        let exclusions = excludingRecommendations
        var accumulated: [AIMovieRecommendation] = []
        var accumulatedPreviews: [String: MediaPreview] = [:]

        for _ in 0 ..< Self.maximumRegenerationAttempts {
            do {
                let context = AssistantContext()
                let excludedTitles = Self.exclusionTitles(from: exclusions + accumulated)
                let recommendations = try await aiManager.getRecommendations(
                    context: context,
                    excludingTitles: excludedTitles
                )
                let (sanitizedRecommendations, resolvedPreviews) = await sanitizeAIRecommendations(recommendations)
                let filtered = await filterOutWatchedAndRated(recommendations: sanitizedRecommendations)
                guard generation == personalizedStateGeneration, !Task.isCancelled else { return }
                let uniqueRecommendations = Self.uniqueRecommendations(
                    from: filtered,
                    excluding: exclusions + accumulated
                )

                for recommendation in uniqueRecommendations {
                    let key = Self.aiRecommendationLookupKey(for: recommendation)
                    guard accumulatedPreviews[key] == nil else { continue }
                    if let preview = resolvedPreviews[key] {
                        accumulatedPreviews[key] = preview
                    }
                }

                accumulated.append(contentsOf: uniqueRecommendations)

                if accumulated.count >= Self.minimumUniqueRegeneratedRecommendations {
                    break
                }
            } catch {
                if !accumulated.isEmpty {
                    break
                }
                return
            }
        }

        guard !accumulated.isEmpty else {
            guard generation == personalizedStateGeneration, !Task.isCancelled else { return }
            aiRecommendationsLoaded = true
            return
        }

        guard generation == personalizedStateGeneration, !Task.isCancelled else { return }
        await updateAIRecommendations(accumulated, resolvedPreviews: accumulatedPreviews)
        guard generation == personalizedStateGeneration, !Task.isCancelled else { return }
        aiRecommendationsLoaded = true
        await cacheRecommendations(accumulated, settingsManager: settingsManager)
    }

    // MARK: - Recommendation Caching

    private func cacheRecommendations(_ recommendations: [AIMovieRecommendation], settingsManager: SettingsManager) async {
        guard let data = try? JSONEncoder().encode(recommendations),
              let json = String(data: data, encoding: .utf8) else { return }
        try? await settingsManager.setString(key: SettingsKeys.aiCachedRecommendations, value: json)
    }

    private func loadCachedRecommendations(settingsManager: SettingsManager) async {
        let generation = personalizedStateGeneration
        guard let json = try? await settingsManager.getString(key: SettingsKeys.aiCachedRecommendations),
              let data = json.data(using: .utf8),
              let cached = try? JSONDecoder().decode([AIMovieRecommendation].self, from: data) else {
            guard generation == personalizedStateGeneration, !Task.isCancelled else { return }
            await updateAIRecommendations([], resolvedPreviews: [:])
            return
        }

        let (sanitizedRecommendations, resolvedPreviews) = await sanitizeAIRecommendations(cached)
        // The cached list is a candidate list, not a snapshot of the
        // current library/activity. Apply the same local exclusions as a
        // fresh generation; leave the on-disk candidates untouched.
        let eligibleRecommendations = await filterOutWatchedAndRated(recommendations: sanitizedRecommendations)
        guard generation == personalizedStateGeneration, !Task.isCancelled else { return }
        await publishResolvedAIRecommendations(eligibleRecommendations, resolvedPreviews: resolvedPreviews)
    }

    private func filterOutWatchedAndRated(recommendations: [AIMovieRecommendation]) async -> [AIMovieRecommendation] {
        guard !recommendations.isEmpty, let database else { return recommendations }
        do {
            let snapshot = try await database.fetchDiscoverRecommendationExclusions()
            try Task.checkCancellation()
            return recommendations.filter { rec in
                Self.shouldKeepRecommendation(
                    title: rec.title,
                    recommendationMediaID: rec.toMediaPreview().id,
                    recommendationType: rec.type,
                    imdbId: rec.imdbId,
                    tmdbId: rec.tmdbId,
                    ratedMediaIds: snapshot.rated.mediaIDs,
                    libraryMediaIds: snapshot.library.mediaIDs,
                    watchedMediaIds: snapshot.watched.mediaIDs,
                    ratedTitles: snapshot.rated.titles,
                    watchedTitles: snapshot.watched.titles,
                    libraryTitles: snapshot.library.titles
                )
            }
        } catch {
            return recommendations
        }
    }

    func removeAIRecommendation(matchingMediaId mediaId: String) {
        aiRecommendations.removeAll { recommendation in
            Self.recommendation(recommendation, matchesMediaID: mediaId, resolvedPreview: aiResolvedPreviews[
                Self.aiRecommendationLookupKey(for: recommendation)
            ])
        }
        aiResolvedPreviews = aiResolvedPreviews.filter { key, _ in
            aiRecommendations.contains { Self.aiRecommendationLookupKey(for: $0) == key }
        }
        aiHeroPreview = aiRecommendations.first.flatMap { aiResolvedPreviews[Self.aiRecommendationLookupKey(for: $0)] } ?? aiRecommendations.first?.toMediaPreview()

        Task {
            await refreshAIHeroPreview()
        }
    }

    func removeAIRecommendation(matchingTitle title: String) {
        let lower = title.lowercased()
        aiRecommendations.removeAll { $0.title.lowercased() == lower }
        aiResolvedPreviews = aiResolvedPreviews.filter { key, _ in
            aiRecommendations.contains { Self.aiRecommendationLookupKey(for: $0) == key }
        }
        aiHeroPreview = aiRecommendations.first.flatMap { aiResolvedPreviews[Self.aiRecommendationLookupKey(for: $0)] } ?? aiRecommendations.first?.toMediaPreview()

        Task {
            await refreshAIHeroPreview()
        }
    }

    func updateAIRecommendations(
        _ recommendations: [AIMovieRecommendation],
        resolvedPreviews: [String: MediaPreview] = [:]
    ) async {
        let generation = personalizedStateGeneration
        var effectiveRecommendations = recommendations
        var effectiveResolvedPreviews = resolvedPreviews

        if effectiveResolvedPreviews.isEmpty {
            let sanitized = await sanitizeAIRecommendations(recommendations)
            effectiveRecommendations = sanitized.0
            effectiveResolvedPreviews = sanitized.1
        }

        guard generation == personalizedStateGeneration, !Task.isCancelled else { return }
        await publishResolvedAIRecommendations(effectiveRecommendations, resolvedPreviews: effectiveResolvedPreviews)
    }

    private func publishResolvedAIRecommendations(
        _ recommendations: [AIMovieRecommendation], resolvedPreviews: [String: MediaPreview]
    ) async {
        aiRecommendations = recommendations
        aiResolvedPreviews = recommendations.reduce(into: [String: MediaPreview]()) { partialResult, recommendation in
            let key = Self.aiRecommendationLookupKey(for: recommendation)
            if let preview = resolvedPreviews[key] {
                partialResult[key] = preview
            }
        }
        await refreshAIHeroPreview()
    }

    func aiPreview(for recommendation: AIMovieRecommendation) -> MediaPreview {
        aiResolvedPreviews[Self.aiRecommendationLookupKey(for: recommendation)] ?? recommendation.toMediaPreview()
    }

    func refreshAIHeroPreview() async {
        let generation = personalizedStateGeneration
        guard let firstRecommendation = aiRecommendations.first else {
            aiHeroPreview = nil
            return
        }

        if let cachedPreview = aiResolvedPreviews[Self.aiRecommendationLookupKey(for: firstRecommendation)] {
            aiHeroPreview = cachedPreview
            return
        }

        let fallbackPreview = firstRecommendation.toMediaPreview()
        aiHeroPreview = fallbackPreview

        guard let metadataService else {
            return
        }

        guard let resolvedPreview = await resolveAIPreview(for: firstRecommendation, using: metadataService) else {
            return
        }

        guard generation == personalizedStateGeneration,
              !Task.isCancelled,
              aiRecommendations.first?.id == firstRecommendation.id else {
            return
        }

        aiResolvedPreviews[Self.aiRecommendationLookupKey(for: firstRecommendation)] = resolvedPreview
        aiHeroPreview = resolvedPreview
    }

    private func sanitizeAIRecommendations(
        _ recommendations: [AIMovieRecommendation]
    ) async -> ([AIMovieRecommendation], [String: MediaPreview]) {
        guard let metadataService else {
            return (recommendations, [:])
        }

        var sanitized: [AIMovieRecommendation] = []
        var resolvedPreviews: [String: MediaPreview] = [:]

        for recommendation in recommendations {
            let resolvedPreview = await resolveAIPreview(for: recommendation, using: metadataService)
            let sanitizedRecommendation = Self.sanitizedRecommendation(
                recommendation,
                resolvedPreview: resolvedPreview
            )
            let key = Self.aiRecommendationLookupKey(for: sanitizedRecommendation)
            if let resolvedPreview {
                resolvedPreviews[key] = resolvedPreview
            }
            sanitized.append(sanitizedRecommendation)
        }

        return (sanitized, resolvedPreviews)
    }

    private func resolveAIPreview(
        for recommendation: AIMovieRecommendation,
        using metadataService: any MetadataProvider
    ) async -> MediaPreview? {
        if let imdbId = recommendation.imdbId,
           let detail = try? await metadataService.getDetail(id: imdbId, type: recommendation.type),
           Self.isMatchingMetadata(
               recommendationTitle: recommendation.title,
               recommendationYear: recommendation.year,
               candidateTitle: detail.title,
               candidateYear: detail.year
            ) {
            let resolvedID = Self.canonicalOMDbMediaID(from: detail.id, fallbackID: imdbId, type: recommendation.type)
                ?? imdbId
            return MediaPreview(
                id: resolvedID,
                type: recommendation.type,
                title: detail.title,
                year: detail.year ?? recommendation.year,
                posterPath: detail.posterPath,
                backdropPath: detail.backdropPath,
                imdbRating: detail.imdbRating,
                tmdbId: detail.tmdbId
            )
        }

        let declaredMatch = await bestSearchMatch(
            for: recommendation,
            as: recommendation.type,
            using: metadataService
        )
        if let declaredMatch, declaredMatch.score >= Self.exactTitleAndYearMatchScore {
            return Self.canonicalizedOMDbPreview(declaredMatch.preview)
        }

        let alternateType: MediaType = recommendation.type == .movie ? .series : .movie
        let alternateMatch = await bestSearchMatch(
            for: recommendation,
            as: alternateType,
            using: metadataService
        )

        if let searchMatch = Self.strongerCandidate(declaredMatch, alternateMatch) {
            return Self.canonicalizedOMDbPreview(searchMatch.preview)
        }

        if let tmdbId = recommendation.tmdbId,
           metadataService.capabilities.acceptsLegacyNumericIdentifiers,
           let detail = try? await metadataService.getDetail(id: String(tmdbId), type: recommendation.type),
            Self.isMatchingMetadata(
               recommendationTitle: recommendation.title,
               recommendationYear: recommendation.year,
               candidateTitle: detail.title,
               candidateYear: detail.year
            ) {
            let resolvedID = Self.canonicalOMDbMediaID(from: detail.id, fallbackID: nil, type: recommendation.type)
                ?? "\(recommendation.type.rawValue)-tmdb-\(tmdbId)"
            let preview = MediaPreview(
                id: resolvedID,
                type: recommendation.type,
                title: detail.title,
                year: detail.year ?? recommendation.year,
                posterPath: detail.posterPath,
                backdropPath: detail.backdropPath,
                imdbRating: detail.imdbRating,
                tmdbId: detail.tmdbId ?? tmdbId
            )
            return Self.canonicalizedOMDbPreview(preview)
        }

        return nil
    }

    private static let exactTitleAndYearMatchScore = 7

    private typealias AIPreviewMatch = (preview: MediaPreview, score: Int)

    private func bestSearchMatch(
        for recommendation: AIMovieRecommendation,
        as type: MediaType,
        using metadataService: any MetadataProvider
    ) async -> AIPreviewMatch? {
        let searchResult = try? await metadataService.search(
            query: recommendation.title,
            type: type,
            page: 1,
            year: recommendation.year,
            language: "en-US"
        )

        return searchResult?.items
            .filter { $0.type == type }
            .map { ($0, Self.matchScore(for: recommendation, candidate: $0)) }
            .filter { $0.1 > 0 }
            .sorted { lhs, rhs in
                if lhs.1 == rhs.1 {
                    return (lhs.0.year ?? Int.max) < (rhs.0.year ?? Int.max)
                }
                return lhs.1 > rhs.1
            }
            .first
            .map { (preview: $0.0, score: $0.1) }
    }

    private static func strongerCandidate(
        _ declared: AIPreviewMatch?,
        _ alternate: AIPreviewMatch?
    ) -> AIPreviewMatch? {
        guard let declared else { return alternate }
        guard let alternate else { return declared }

        if declared.score != alternate.score {
            return declared.score > alternate.score ? declared : alternate
        }

        // Same evidence from both namespaces: prefer the better-rated entry,
        // then the newer one, while retaining the declared type as the final tie-break.
        let declaredRating = declared.preview.imdbRating ?? 0
        let alternateRating = alternate.preview.imdbRating ?? 0
        if declaredRating != alternateRating {
            return declaredRating > alternateRating ? declared : alternate
        }

        let declaredYear = declared.preview.year ?? Int.min
        let alternateYear = alternate.preview.year ?? Int.min
        if declaredYear != alternateYear {
            return declaredYear > alternateYear ? declared : alternate
        }

        return declared
    }

    private nonisolated static func canonicalizedOMDbPreview(
        _ preview: MediaPreview,
        fallbackIMDbID: String? = nil
    ) -> MediaPreview {
        guard let canonicalID = canonicalOMDbMediaID(
            from: preview.id,
            fallbackID: fallbackIMDbID,
            type: preview.type
        ) else {
            return preview
        }

        var canonicalPreview = preview
        canonicalPreview.id = canonicalID
        return canonicalPreview
    }

    private nonisolated static func canonicalOMDbMediaID(
        from id: String?,
        fallbackID: String?,
        type: MediaType
    ) -> String? {
        guard let imdbID = IMDbIdentifierPolicy.appScopedID(in: id)
            ?? IMDbIdentifierPolicy.appScopedID(in: fallbackID) else {
            return nil
        }
        return "\(type.rawValue)-omdb-\(imdbID)"
    }

    private static func sanitizedRecommendation(
        _ recommendation: AIMovieRecommendation,
        resolvedPreview: MediaPreview?
    ) -> AIMovieRecommendation {
        guard let resolvedPreview else {
            var sanitizedRecommendation = recommendation
            sanitizedRecommendation.imdbId = IMDbIdentifierPolicy.appScopedID(in: recommendation.imdbId)
            sanitizedRecommendation.tmdbId = nil
            return sanitizedRecommendation
        }

        var sanitizedRecommendation = recommendation
        sanitizedRecommendation.title = resolvedPreview.title
        sanitizedRecommendation.year = resolvedPreview.year ?? recommendation.year
        sanitizedRecommendation.imdbId = IMDbIdentifierPolicy.appScopedID(in: resolvedPreview.id)
            ?? IMDbIdentifierPolicy.appScopedID(in: recommendation.imdbId)
        sanitizedRecommendation.tmdbId = resolvedPreview.tmdbId
        // The resolved preview is validated against the live catalog, so its type
        // outranks whatever the assistant declared.
        sanitizedRecommendation.type = resolvedPreview.type
        return sanitizedRecommendation
    }

    private static func recommendation(
        _ recommendation: AIMovieRecommendation,
        matchesMediaID mediaId: String,
        resolvedPreview: MediaPreview?
    ) -> Bool {
        let requestedID = mediaId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !requestedID.isEmpty else { return false }
        let normalizedRequestedID = requestedID.lowercased()

        var candidates: Set<String> = [
            recommendation.id,
            recommendation.toMediaPreview().id,
        ]
        if let resolvedPreview {
            candidates.insert(resolvedPreview.id)
        }
        if let imdbID = IMDbIdentifierPolicy.appScopedID(in: recommendation.imdbId)
            ?? IMDbIdentifierPolicy.appScopedID(in: resolvedPreview?.id) {
            candidates.formUnion([
                imdbID,
                "imdb-\(imdbID)",
                "\(recommendation.type.rawValue)-imdb-\(imdbID)",
                "\(recommendation.type.rawValue)-omdb-\(imdbID)",
            ])
        }
        if let tmdbID = recommendation.tmdbId
            ?? resolvedPreview?.tmdbId {
            candidates.formUnion([
                "tmdb-\(tmdbID)",
                "\(recommendation.type.rawValue)-tmdb-\(tmdbID)",
            ])
        }
        return candidates.contains(requestedID)
            || candidates.contains(normalizedRequestedID)
            || candidates.contains { $0.lowercased() == normalizedRequestedID }
    }

    private static func aiRecommendationLookupKey(for recommendation: AIMovieRecommendation) -> String {
        aiRecommendationLookupKey(
            title: recommendation.title,
            year: recommendation.year,
            type: recommendation.type
        )
    }

    private static func aiRecommendationLookupKey(title: String, year: Int?, type: MediaType) -> String {
        "\(normalizeRecommendationTitle(title))-\(year ?? 0)-\(type.rawValue)"
    }

    private static func normalizeRecommendationTitle(_ title: String) -> String {
        title
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .replacingOccurrences(of: "[^a-z0-9]+", with: " ", options: .regularExpression)
            .split(separator: " ")
            .joined(separator: " ")
    }

    private static func matchScore(for recommendation: AIMovieRecommendation, candidate: MediaPreview) -> Int {
        guard isMatchingMetadata(
            recommendationTitle: recommendation.title,
            recommendationYear: recommendation.year,
            candidateTitle: candidate.title,
            candidateYear: candidate.year
        ) else {
            return 0
        }

        let recommendationTitle = normalizeRecommendationTitle(recommendation.title)
        let candidateTitle = normalizeRecommendationTitle(candidate.title)
        var score = 1

        if recommendationTitle == candidateTitle {
            score += 4
        } else if recommendationTitle.contains(candidateTitle) || candidateTitle.contains(recommendationTitle) {
            score += 2
        }

        if let recommendationYear = recommendation.year,
           let candidateYear = candidate.year,
           recommendationYear == candidateYear {
            score += 2
        }

        if imdbIDsMatch(recommendation.imdbId, candidate.id) {
            score += 2
        }

        if recommendation.tmdbId == candidate.tmdbId {
            score += 1
        }

        return score
    }

    private static func isMatchingMetadata(
        recommendationTitle: String,
        recommendationYear: Int?,
        candidateTitle: String,
        candidateYear: Int?
    ) -> Bool {
        let normalizedRecommendationTitle = normalizeRecommendationTitle(recommendationTitle)
        let normalizedCandidateTitle = normalizeRecommendationTitle(candidateTitle)

        guard !normalizedRecommendationTitle.isEmpty,
              !normalizedCandidateTitle.isEmpty else {
            return false
        }

        let titlesCompatible = normalizedRecommendationTitle == normalizedCandidateTitle
            || normalizedRecommendationTitle.contains(normalizedCandidateTitle)
            || normalizedCandidateTitle.contains(normalizedRecommendationTitle)

        guard titlesCompatible else {
            return false
        }

        guard let recommendationYear, let candidateYear else {
            return true
        }

        return recommendationYear == candidateYear
    }

    private static func exclusionTitles(from recommendations: [AIMovieRecommendation]) -> [String] {
        var seen = Set<String>()
        var titles: [String] = []

        for recommendation in recommendations {
            let key = aiRecommendationLookupKey(for: recommendation)
            guard seen.insert(key).inserted else { continue }
            titles.append(recommendation.title)
        }

        return titles
    }

    private static func uniqueRecommendations(
        from recommendations: [AIMovieRecommendation],
        excluding excludedRecommendations: [AIMovieRecommendation]
    ) -> [AIMovieRecommendation] {
        var seen = Set(excludedRecommendations.map { aiRecommendationLookupKey(for: $0) })
        var unique: [AIMovieRecommendation] = []

        for recommendation in recommendations {
            let key = aiRecommendationLookupKey(for: recommendation)
            guard seen.insert(key).inserted else { continue }
            unique.append(recommendation)
        }

        return unique
    }
}
