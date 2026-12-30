import Foundation

struct DiscoverFilters: Sendable, Equatable {
    var genreId: Int?
    var year: Int?
    var minRating: Double?
    var sortBy: SortOption
    var page: Int
    var language: String?
    var releaseDateGte: String?
    var releaseDateLte: String?
    var originalLanguage: String?
    var genreIds: [Int] = []
    var minVotes: Int?
    var maxRuntimeMinutes: Int?
    /// Catalog browsing uses the provider's rating/order and primary movie release dates.
    /// Existing Explore callers retain their IMDb reconciliation and regional date behavior.
    var usesCatalogSemantics = false

    init(genreId: Int? = nil, year: Int? = nil, minRating: Double? = nil, sortBy: SortOption = .popularityDesc, page: Int = 1, language: String? = nil, releaseDateGte: String? = nil, releaseDateLte: String? = nil, originalLanguage: String? = nil) {
        self.genreId = genreId
        self.year = year
        self.minRating = minRating
        self.sortBy = sortBy
        self.page = page
        self.language = language
        self.releaseDateGte = releaseDateGte
        self.releaseDateLte = releaseDateLte
        self.originalLanguage = originalLanguage
    }

    enum SortOption: String, Sendable, CaseIterable {
        case popularityDesc = "popularity.desc"
        case popularityAsc = "popularity.asc"
        case ratingDesc = "vote_average.desc"
        case ratingAsc = "vote_average.asc"
        case releaseDateDesc = "primary_release_date.desc"
        case releaseDateAsc = "primary_release_date.asc"
        case titleAsc = "title.asc"

        var displayName: String {
            switch self {
            case .popularityDesc: return "Most Popular"
            case .popularityAsc: return "Least Popular"
            case .ratingDesc: return "Highest Rated"
            case .ratingAsc: return "Lowest Rated"
            case .releaseDateDesc: return "Newest"
            case .releaseDateAsc: return "Oldest"
            case .titleAsc: return "Title A-Z"
            }
        }
    }

    // MARK: - Date Helpers

    /// The current date formatted as yyyy-MM-dd, suitable for metadata date parameters.
    static func todayString(now: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: now)
    }

    /// A date string offset by the given number of days from `now`.
    static func dateString(daysFromNow days: Int, now: Date = Date()) -> String {
        guard let date = Calendar(identifier: .gregorian).date(byAdding: .day, value: days, to: now) else {
            return todayString(now: now)
        }
        return todayString(now: date)
    }

    /// Extracts the ISO 639-1 language code from a locale identifier (e.g. "en-US" -> "en", "ja-JP" -> "ja").
    static func iso639LanguageCode(from localeCode: String) -> String {
        let parts = localeCode.split(separator: "-")
        return String(parts.first ?? Substring(localeCode)).lowercased()
    }
}

struct Genre: Codable, Sendable, Identifiable, Hashable {
    var id: Int
    var name: String
}

enum MetadataDiscoverySemantics: String, Codable, Sendable, Equatable {
    /// Provider-backed lists whose ordering/freshness can change with the live catalog.
    case live
    /// A deliberately maintained featured snapshot; UI must not label it live/trending/now-playing.
    case curatedSnapshot
    case unavailable
}

enum MetadataArtworkCoverage: String, Codable, Sendable, Equatable {
    case none
    case posterOnly
    case posterAndBackdrop
}

/// Fills what a primary episode guide left empty, after it is shown.
protocol EpisodeDetailFilling: Sendable {
    func fillEpisodeDetails(_ episodes: [Episode], id: String, type: MediaType, season: Int) async -> [Episode]
}

extension CompositeMetadataProvider: EpisodeDetailFilling {}

enum MetadataFeaturedDetailPolicy {
    /// A banner can't wait long; past this it keeps TMDB's text.
    static let latencyBudget: Duration = .milliseconds(1500)

    static func aligned(_ details: FeaturedTitleDetails, toPage page: MediaItem) -> FeaturedTitleDetails {
        var aligned = details
        if let overview = page.overview?.trimmingCharacters(in: .whitespacesAndNewlines), !overview.isEmpty {
            aligned.overview = overview
        }
        if let runtime = page.runtime, runtime > 0 { aligned.runtimeMinutes = runtime }
        if !page.genres.isEmpty { aligned.genres = page.genres }
        return aligned
    }
}

enum MetadataEpisodeDetailPolicy {
    /// An upper bound for the late fill; the rows are already on screen.
    static let latencyBudget: Duration = .seconds(8)

    /// OMDb's stand-in title for an episode it knows nothing about ("Episode #1.1").
    static func isPlaceholderTitle(_ title: String?) -> Bool {
        guard let title = title?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        return title.range(of: #"^Episode #\d+\.\d+$"#, options: .regularExpression) != nil
    }

    /// When two rows share a season and episode number and one has only the
    /// placeholder title, keep the real one. Nothing else is dropped.
    static func withoutPlaceholderDuplicates(_ episodes: [Episode]) -> [Episode] {
        let real = Set(episodes.filter { !isPlaceholderTitle($0.title) }
            .map { "\($0.seasonNumber)-\($0.episodeNumber)" })
        return episodes.filter {
            !isPlaceholderTitle($0.title) || !real.contains("\($0.seasonNumber)-\($0.episodeNumber)")
        }
    }

    static func lacksDetails(_ episode: Episode) -> Bool {
        episode.stillPath == nil || episode.runtime == nil || isPlaceholderTitle(episode.title)
            || (episode.overview ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Fill empty fields from the same season and episode number; never
    /// replace what the primary catalog already says.
    static func merge(primary: [Episode], details: [Episode]) -> [Episode] {
        var byCoordinate: [Int: Episode] = [:]
        for row in details where byCoordinate[row.episodeNumber] == nil { byCoordinate[row.episodeNumber] = row }
        return primary.map { episode in
            guard let detail = byCoordinate[episode.episodeNumber],
                  detail.seasonNumber == episode.seasonNumber else { return episode }
            var merged = episode
            // OMDb's stand-in title ("Episode #1.2") gives way to the real one.
            if isPlaceholderTitle(merged.title), let title = detail.title?.trimmingCharacters(in: .whitespacesAndNewlines),
               !title.isEmpty, !isPlaceholderTitle(title) {
                merged.title = title
            }
            if merged.stillPath == nil { merged.stillPath = detail.stillPath }
            if merged.runtime == nil { merged.runtime = detail.runtime }
            if (merged.overview ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                merged.overview = detail.overview
            }
            if merged.airDate == nil { merged.airDate = detail.airDate }
            return merged
        }
    }
}

enum MetadataLegacyArtworkPolicy {
    /// Detail metadata and rating are usable without a legacy backdrop. Give a
    /// cache hit or healthy `/find` request a short opportunity, then publish
    /// the OMDb-authoritative item instead of holding the screen behind an
    /// optional provider's full request timeout.
    static let detailLatencyBudget: Duration = .milliseconds(450)
    /// Discover artwork enrichment is a visual best effort, not an N-item
    /// metadata join. Two items cover the hero/first visible card while keeping
    /// the legacy wave small and deterministic.
    static let maximumBrowseItems = 2
}

/// Browse rows sourced from TMDb carry no `imdbRating` — TMDb's `vote_average` is a
/// different measure and OMDb is the app's sole rating authority. Restoring rating
/// badges therefore needs a real OMDb join, one lookup per row by title+year.
///
/// That join is metered, because it is not free: a full Discover screen of six rails
/// costs up to `maximumItems * 6` OMDb requests on a cold cache, against a free-tier
/// key of 1,000 requests/day. The enriched result is cached by the app-level
/// `CachingMetadataProvider` at `.primary`, so the cost is paid once per rail page
/// until that entry expires, not on every appearance.
enum MetadataBrowseRatingPolicy {
    /// Rows per page to decorate. A TMDb page is 20; covering it avoids a rail where
    /// the first few cards are rated and the rest are conspicuously blank.
    static let maximumItems = 20
    /// Matches the existing rating-enrichment window used for rating-sorted search.
    static let maximumConcurrency = 6
    /// A badge is decorative. If OMDb is slow, publish the rail unrated rather than
    /// holding Discover behind an optional enrichment.
    static let latencyBudget: Duration = .milliseconds(1500)
}

struct MetadataProviderCapabilities: Codable, Sendable, Equatable {
    var suppliesIMDbRatings: Bool
    var supportsYearFiltering: Bool
    var supportsGenreFiltering: Bool
    var supportsReleaseDateRangeFiltering: Bool
    var supportsOriginalLanguageFiltering: Bool
    var acceptsLegacyNumericIdentifiers: Bool
    var supportsPersonCreditSearch: Bool
    var discoverySemantics: MetadataDiscoverySemantics
    var artworkCoverage: MetadataArtworkCoverage

    static let conservative = MetadataProviderCapabilities(
        suppliesIMDbRatings: false,
        supportsYearFiltering: false,
        supportsGenreFiltering: false,
        supportsReleaseDateRangeFiltering: false,
        supportsOriginalLanguageFiltering: false,
        acceptsLegacyNumericIdentifiers: false,
        supportsPersonCreditSearch: false,
        discoverySemantics: .unavailable,
        artworkCoverage: .none
    )
}

enum MetadataProviderPlan: String, CaseIterable, Identifiable, Codable, Sendable {
    case free
    case paid

    var id: String { rawValue }

    var usesPaidResources: Bool {
        self == .paid
    }

    static func fromStoredValue(_ value: String?) -> MetadataProviderPlan {
        guard let value else { return .free }
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return MetadataProviderPlan(rawValue: normalized) ?? .free
    }
}

struct MetadataProviderConfiguration: Equatable, Sendable {
    var omdbApiKey: String?
    var tmdbApiKey: String?
    var omdbPlan: MetadataProviderPlan
    var tmdbPlan: MetadataProviderPlan
    var catalogLocale: CatalogLocale
    /// Only the browser supplies this account-bound catalog capability. It
    /// does not imply that any local provider key exists.
    var yawfCatalog: YAWFCatalogAccess?

    init(
        omdbApiKey: String? = nil,
        tmdbApiKey: String? = nil,
        omdbPlan: MetadataProviderPlan = .free,
        tmdbPlan: MetadataProviderPlan = .free,
        catalogLocale: CatalogLocale = .init()
    ) {
        self.omdbApiKey = Self.normalizedKey(omdbApiKey)
        self.tmdbApiKey = Self.normalizedKey(tmdbApiKey)
        self.omdbPlan = omdbPlan
        self.tmdbPlan = tmdbPlan
        self.catalogLocale = catalogLocale
    }

    /// A TMDB key alone gives the whole catalog; OMDb alone still works, and
    /// adds IMDb, Rotten Tomatoes and Metacritic ratings beside TMDB.
    /// `MetadataSetupCopy` names the key this rule asks for.
    var isConfigured: Bool {
        hasAnyProvider || yawfCatalog != nil
    }

    var hasOMDb: Bool { omdbApiKey != nil }
    var hasTMDb: Bool { tmdbApiKey != nil }
    var hasAnyProvider: Bool { hasOMDb || hasTMDb }

    var providerSummary: String {
        switch (hasOMDb, hasTMDb) {
        case (true, true): return "TMDB + OMDb"
        case (true, false): return "OMDb"
        case (false, true): return "TMDB"
        case (false, false): return "None"
        }
    }

    var configuredProviderNames: [String] {
        var names: [String] = []
        if hasTMDb { names.append("TMDB") }
        if hasOMDb { names.append("OMDb") }
        return names
    }

    private static func normalizedKey(_ key: String?) -> String? {
        guard let key else { return nil }
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

enum MetadataProviderFactoryMode: String, Equatable, Sendable {
    case unconfigured
    case omdbOnly
    case tmdbOnly
    case dualProviderOMDbArtwork
    case dualProviderOMDbPaidArtwork

    var prefersOMDbArtwork: Bool {
        self == .dualProviderOMDbPaidArtwork || self == .dualProviderOMDbArtwork
    }
}

typealias MetadataTitlePreviewDelivery = @MainActor @Sendable ([MediaPreview]) -> Void

protocol MetadataProvider: Sendable {
    var capabilities: MetadataProviderCapabilities { get }
    var supportsPersonCreditSearch: Bool { get }
    var supportsTitlePeople: Bool { get }
    var supportsReleaseCalendar: Bool { get }
    var supportsAdvancedDiscoveryFilters: Bool { get }
    /// Opt in only for local public-title catalogs, not authorized profiles.
    var supportsEarlyTitleResults: Bool { get }
    func getCalendarMovieReleases(source: CalendarMovieRelease.Source) async throws -> [CalendarMovieRelease]

    func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult
    func search(query: String, type: MediaType?, page: Int, year: Int?, language: String?) async throws -> MetadataSearchResult
    func search(query: String, type: MediaType?, page: Int, year: Int?, language: String?,
                onCatalogPreview: MetadataTitlePreviewDelivery?) async throws -> MetadataSearchResult
    func continueTitleSearch(query: String, type: MediaType?, page: Int, year: Int?, language: String?,
                             source: MetadataTitleSearchSource) async throws -> MetadataSearchResult
    func getDetail(id: String, type: MediaType) async throws -> MediaItem
    func getArtworkCandidate(id: String, type: MediaType) async throws -> MediaItem
    func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult
    func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult
    func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult
    func searchPersonCredits(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult
    func getTitleCast(tmdbId: Int, type: MediaType) async throws -> [TitleCastMember]
    func getTitleBilling(for target: TitleRatingTarget) async throws -> TitleBilling
    /// Logo, synopsis and metadata line for the Featured banner.
    func getFeaturedDetails(for item: MediaPreview) async throws -> FeaturedTitleDetails
    func getPersonFilmography(tmdbId: Int) async throws -> [MediaPreview]
    func getGenres(type: MediaType) async throws -> [Genre]
    func getRecommendations(tmdbId: Int, type: MediaType, page: Int) async throws -> MetadataSearchResult
    func getSeasons(tmdbId: Int) async throws -> [Season]
    func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode]
    func getSeasons(id: String, type: MediaType) async throws -> [Season]
    func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode]
    func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds
}

enum MetadataProviderFactory {
    static func mode(for configuration: MetadataProviderConfiguration) -> MetadataProviderFactoryMode {
        switch (configuration.hasOMDb, configuration.hasTMDb) {
        case (false, false):
            return .unconfigured
        case (true, false):
            return .omdbOnly
        case (false, true):
            return .tmdbOnly
        case (true, true):
            return .dualProviderOMDbArtwork
        }
    }

    /// A provider that can serve a title page (detail, seasons, episodes, cast),
    /// or nil when the plain OMDb path or no catalog applies. `make` wraps a
    /// lone TMDB service in a browse cache that is not a detail provider.
    /// `session` is a test transport; nil uses each service's own session.
    static func makeDetail(configuration: MetadataProviderConfiguration,
                           session: URLSession? = nil) -> (any DetailMetadataProviding)? {
        switch mode(for: configuration) {
        case .unconfigured:
            return nil
        case .tmdbOnly:
            guard let key = configuration.tmdbApiKey else { return nil }
            return TMDBService(apiKey: key, plan: configuration.tmdbPlan, locale: configuration.catalogLocale,
                               session: session)
        case .omdbOnly:
            guard configuration.omdbPlan.usesPaidResources, let key = configuration.omdbApiKey else { return nil }
            return OMDbService(apiKey: key, includesPaidArtwork: true, session: session)
        case .dualProviderOMDbArtwork, .dualProviderOMDbPaidArtwork:
            return make(configuration: configuration, session: session) as? any DetailMetadataProviding
        }
    }

    static func make(configuration: MetadataProviderConfiguration, session: URLSession? = nil) -> any MetadataProvider {
        if let access = configuration.yawfCatalog { return YAWFCatalogProvider(access: access) }
#if DEBUG && targetEnvironment(simulator)
        if FunctionalSimulatorQA.isEnabled { return FunctionalQAMetadataProvider() }
#endif
        let omdbProvider = configuration.omdbApiKey.map {
            OMDbService(apiKey: $0, includesPaidArtwork: configuration.omdbPlan.usesPaidResources, session: session)
        }
        let tmdbProvider = configuration.tmdbApiKey.map {
            TMDBService(apiKey: $0, plan: configuration.tmdbPlan, locale: configuration.catalogLocale, session: session)
        }

        if let omdbProvider, let tmdbProvider {
            return CompositeMetadataProvider(
                // Nested caching on OMDb too: the rating-badge join runs one
                // title+year detail lookup per browse row, which bypasses the outer
                // cache. Without this, five rails of twenty rows cost 100 OMDb
                // requests every time a browse entry ages out.
                omdbProvider: CachingMetadataProvider(
                    wrapping: omdbProvider,
                    configuration: configuration,
                    namespace: .authoritativeOMDb
                ),
                // Nested caching matters because Composite performs explicit
                // legacy artwork lookups that bypass its outer response cache.
                // It also coalesces duplicate titles shared by Discover rows.
                tmdbProvider: CachingMetadataProvider(
                    wrapping: tmdbProvider,
                    configuration: configuration,
                    namespace: .legacyTMDb
                ),
                prefersOMDbArtwork: mode(for: configuration).prefersOMDbArtwork,
                prefersLocalizedDetails: configuration.catalogLocale.language != .english
            )
        }

        if let omdbProvider {
            return omdbProvider
        }

        // A standalone TMDb credential now yields a working catalog provider rather
        // than an all-throwing one. Detail and `imdbRating` are simply unavailable in
        // this mode — TMDb declares `suppliesIMDbRatings: false`, so the capability
        // layer hides rating-dependent affordances instead of promising them.
        if let tmdbProvider {
            return CachingMetadataProvider(
                wrapping: tmdbProvider,
                configuration: configuration,
                namespace: .legacyTMDb
            )
        }

        return UnconfiguredMetadataProvider()
    }
}

/// No catalog: every title-page read fails as unconfigured, with no request.
struct UnconfiguredDetailMetadataProvider: DetailMetadataProviding {
    private static let error = MetadataProviderError.unsupportedIdentifier("unconfigured")
    func getDetail(id: String, type: MediaType) async throws -> MediaItem { throw Self.error }
    func getSeasons(id: String, type: MediaType) async throws -> [Season] { throw Self.error }
    func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] { throw Self.error }
    func getRecommendations(tmdbId: Int, type: MediaType, page: Int) async throws -> MetadataSearchResult {
        throw Self.error
    }
}

struct UnconfiguredMetadataProvider: MetadataProvider {
    private static let error = MetadataProviderError.unsupportedIdentifier("unconfigured")
    let capabilities = MetadataProviderCapabilities.conservative

    func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
        throw Self.error
    }

    func search(
        query: String,
        type: MediaType?,
        page: Int,
        year: Int?,
        language: String?
    ) async throws -> MetadataSearchResult {
        throw Self.error
    }

    func getDetail(id: String, type: MediaType) async throws -> MediaItem {
        throw Self.error
    }

    func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult {
        throw Self.error
    }

    func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult {
        throw Self.error
    }

    func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult {
        throw Self.error
    }

    func searchPersonCredits(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
        throw Self.error
    }

    func getGenres(type: MediaType) async throws -> [Genre] {
        throw Self.error
    }

    func getSeasons(tmdbId: Int) async throws -> [Season] {
        throw Self.error
    }

    func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] {
        throw Self.error
    }

    func getSeasons(id: String, type: MediaType) async throws -> [Season] {
        throw Self.error
    }

    func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] {
        throw Self.error
    }

    func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds {
        throw Self.error
    }
}

private enum OptionalCatalogDeadlineOutcome<Value: Sendable>: Sendable {
    case value(Value?)
    case timedOut
    case cancelled
}

/// A one-shot continuation race lets the primary result return at the deadline
/// even if an optional provider or cache layer is slow to observe task
/// cancellation. The losing work is still canceled immediately.
private final class OptionalCatalogDeadlineGate<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<OptionalCatalogDeadlineOutcome<Value>, Never>?
    private var workTask: Task<Void, Never>?
    private var timeoutTask: Task<Void, Never>?
    private var isResolved = false

    func start(
        continuation: CheckedContinuation<OptionalCatalogDeadlineOutcome<Value>, Never>,
        budget: Duration,
        operation: @escaping @Sendable () async -> Value?
    ) {
        lock.lock()
        guard !isResolved else {
            lock.unlock()
            continuation.resume(returning: .cancelled)
            return
        }
        self.continuation = continuation
        lock.unlock()

        let workTask = Task { [weak self] in
            let value = await operation()
            self?.resolve(.value(value))
        }
        let timeoutTask = Task { [weak self] in
            do {
                try await Task.sleep(for: budget)
                self?.resolve(.timedOut)
            } catch {
                // The work task won or the parent canceled the race.
            }
        }

        lock.lock()
        if isResolved {
            lock.unlock()
            workTask.cancel()
            timeoutTask.cancel()
        } else {
            self.workTask = workTask
            self.timeoutTask = timeoutTask
            lock.unlock()
        }
    }

    func cancel() {
        resolve(.cancelled)
    }

    private func resolve(_ outcome: OptionalCatalogDeadlineOutcome<Value>) {
        let continuation: CheckedContinuation<OptionalCatalogDeadlineOutcome<Value>, Never>?
        let workTask: Task<Void, Never>?
        let timeoutTask: Task<Void, Never>?

        lock.lock()
        guard !isResolved else {
            lock.unlock()
            return
        }
        isResolved = true
        continuation = self.continuation
        workTask = self.workTask
        timeoutTask = self.timeoutTask
        self.continuation = nil
        self.workTask = nil
        self.timeoutTask = nil
        lock.unlock()

        workTask?.cancel()
        timeoutTask?.cancel()
        continuation?.resume(returning: outcome)
    }
}

func optionalCatalogLookup<Value: Sendable>(
    budget: Duration, operation: @escaping @Sendable () async -> Value?
) async -> Value? {
    guard budget > .zero else { return nil }
    let gate = OptionalCatalogDeadlineGate<Value>()
    let outcome = await withTaskCancellationHandler {
        await withCheckedContinuation { continuation in
            gate.start(continuation: continuation, budget: budget, operation: operation)
        }
    } onCancel: {
        gate.cancel()
    }
    switch outcome {
    case .value(let value): return value
    case .timedOut, .cancelled: return nil
    }
}

extension SearchTitleAliasPolicy {
    static func verified(_ probes: [Probe], using provider: any MetadataProvider) async -> [Probe] {
        guard !probes.isEmpty, !Task.isCancelled else { return [] }
        return await withTaskGroup(of: Probe?.self) { group in
            for probe in probes {
                group.addTask {
                    let ids = await optionalCatalogLookup(budget: lookupBudget) {
                        try? await provider.getExternalIds(tmdbId: probe.tmdbID, type: probe.type)
                    }
                    return probe.confirms(ids) ? probe : nil
                }
            }
            var verified: [Probe] = []
            for await alias in group {
                if let alias { verified.append(alias) }
            }
            return verified
        }
    }

    /// Incoming ID → already visible ID. The original card is kept whichever
    /// catalog supplied it. Indexing a deep retained grid stays off MainActor.
    @concurrent
    static func continuationAliases(incoming: [MediaPreview], retained: [MediaPreview],
                                    source: MetadataTitleSearchSource,
                                    using provider: any MetadataProvider) async -> [MediaPreview.ID: MediaPreview.ID] {
        guard !Task.isCancelled, !incoming.isEmpty, !retained.isEmpty else { return [:] }
        let incomingIsCatalog = source == .catalog
        let candidates = probes(primary: incomingIsCatalog ? incoming : retained,
                                secondary: incomingIsCatalog ? retained : incoming)
        let aliases = await verified(candidates, using: provider)
        return aliases.reduce(into: [:]) { ids, alias in
            ids[incomingIsCatalog ? alias.primaryID : alias.secondaryID] =
                incomingIsCatalog ? alias.secondaryID : alias.primaryID
        }
    }
}

extension CompositeMetadataProvider: TitleTrailerProviding {
    func findByImdbId(_ imdbId: String, type: MediaType) async throws -> Int? {
        try await (tmdbProvider as? any TitleTrailerProviding)?.findByImdbId(imdbId, type: type)
    }

    func getTrailer(tmdbId: Int, type: MediaType) async throws -> TitleTrailer? {
        try await (tmdbProvider as? any TitleTrailerProviding)?.getTrailer(tmdbId: tmdbId, type: type)
    }
}

struct CompositeMetadataProvider: MetadataProvider {
    let omdbProvider: (any MetadataProvider)?
    let tmdbProvider: (any MetadataProvider)?
    let prefersOMDbArtwork: Bool
    let prefersLocalizedDetails: Bool
    let legacyArtworkLatencyBudget: Duration
    let maximumBrowseArtworkItems: Int

    var supportsReleaseCalendar: Bool { catalogProvider?.supportsReleaseCalendar == true }
    var supportsAdvancedDiscoveryFilters: Bool { catalogProvider?.supportsAdvancedDiscoveryFilters == true }
    var supportsTitlePeople: Bool { tmdbProvider?.supportsTitlePeople == true }
    var supportsEarlyTitleResults: Bool {
        let configured = [tmdbProvider, omdbProvider].compactMap { $0 }
        return !configured.isEmpty && configured.allSatisfy(\.supportsEarlyTitleResults)
    }

    func getTitleCast(tmdbId: Int, type: MediaType) async throws -> [TitleCastMember] {
        guard let tmdbProvider, tmdbProvider.supportsTitlePeople else {
            throw MetadataProviderError.unsupportedIdentifier("title-people")
        }
        return try await tmdbProvider.getTitleCast(tmdbId: tmdbId, type: type)
    }

    func getTitleBilling(for target: TitleRatingTarget) async throws -> TitleBilling {
        guard let tmdbProvider, tmdbProvider.supportsTitlePeople else {
            throw MetadataProviderError.unsupportedIdentifier("title-people")
        }
        return try await tmdbProvider.getTitleBilling(for: target)
    }

    func getFeaturedDetails(for item: MediaPreview) async throws -> FeaturedTitleDetails {
        guard let tmdbProvider else { throw MetadataProviderError.unsupportedIdentifier("featured-details") }
        let details = try await tmdbProvider.getFeaturedDetails(for: item)
        // The banner says what the title page will say: with OMDb beside TMDB
        // that page is OMDb-led, so take its synopsis, runtime and genres when
        // it answers in time; otherwise keep TMDB's.
        guard omdbProvider != nil, let tmdbID = item.tmdbId, tmdbID > 0 else { return details }
        let page = await optionalCatalogLookup(budget: MetadataFeaturedDetailPolicy.latencyBudget) {
            try? await self.titlePageDetail(tmdbID: tmdbID, type: item.type)
        }
        guard let page, !Task.isCancelled else { return details }
        return MetadataFeaturedDetailPolicy.aligned(details, toPage: page)
    }

    private func titlePageDetail(tmdbID: Int, type: MediaType) async throws -> MediaItem? {
        let ids = try await getExternalIds(tmdbId: tmdbID, type: type)
        guard let imdb = IMDbIdentifierPolicy.appScopedID(in: ids.imdbId),
              let id = IMDbIdentifierPolicy.canonicalMediaID(imdbID: imdb, type: type) else { return nil }
        return try await getDetail(id: id, type: type)
    }

    func getPersonFilmography(tmdbId: Int) async throws -> [MediaPreview] {
        guard let tmdbProvider, tmdbProvider.supportsTitlePeople else {
            throw MetadataProviderError.unsupportedIdentifier("title-people")
        }
        return try await tmdbProvider.getPersonFilmography(tmdbId: tmdbId)
    }

    func getCalendarMovieReleases(source: CalendarMovieRelease.Source) async throws -> [CalendarMovieRelease] {
        try await configuredCalendarProvider().getCalendarMovieReleases(source: source)
    }

    private func configuredCalendarProvider() throws -> any MetadataProvider {
        guard let provider = catalogProvider, provider.supportsReleaseCalendar else {
            throw MetadataProviderError.unsupportedIdentifier("release-calendar")
        }
        return provider
    }

    var supportsPersonCreditSearch: Bool {
        capabilities.supportsPersonCreditSearch
    }

    /// Catalog operations — discover, trending, category, genres — are served by the
    /// provider with a real discovery endpoint. OMDb has none (it advertises
    /// `discoverySemantics: .curatedSnapshot`), so when a TMDb credential is present it
    /// owns browsing. Detail and IMDb ratings prefer OMDb; a verified IMDb
    /// cross-reference can fill a missing detail without changing its identity.
    private var catalogProvider: (any MetadataProvider)? {
        tmdbProvider ?? omdbProvider
    }

    var capabilities: MetadataProviderCapabilities {
        guard let primary = omdbProvider ?? tmdbProvider else {
            return .conservative
        }
        var capabilities = primary.capabilities
        if let tmdbProvider {
            capabilities.acceptsLegacyNumericIdentifiers = tmdbProvider.capabilities.acceptsLegacyNumericIdentifiers
            capabilities.supportsPersonCreditSearch = tmdbProvider.capabilities.supportsPersonCreditSearch
                || capabilities.supportsPersonCreditSearch
            if tmdbProvider.capabilities.artworkCoverage == .posterAndBackdrop {
                capabilities.artworkCoverage = .posterAndBackdrop
            }

            // Browsing dimensions follow whoever actually executes the browse. Inheriting
            // OMDb's `false` flags here while TMDb serves `discover` would hide filters
            // the composite can genuinely honor. `suppliesIMDbRatings` is deliberately
            // NOT taken from TMDb: OMDb remains the sole authority for `imdbRating`.
            let catalog = tmdbProvider.capabilities
            capabilities.supportsGenreFiltering = catalog.supportsGenreFiltering
            capabilities.supportsYearFiltering = catalog.supportsYearFiltering
                || capabilities.supportsYearFiltering
            capabilities.supportsReleaseDateRangeFiltering = catalog.supportsReleaseDateRangeFiltering
            capabilities.supportsOriginalLanguageFiltering = catalog.supportsOriginalLanguageFiltering
            capabilities.discoverySemantics = catalog.discoverySemantics
        }
        return capabilities
    }

    init(
        omdbProvider: (any MetadataProvider)?,
        tmdbProvider: (any MetadataProvider)?,
        prefersOMDbArtwork: Bool = false,
        prefersLocalizedDetails: Bool = false,
        legacyArtworkLatencyBudget: Duration = MetadataLegacyArtworkPolicy.detailLatencyBudget,
        maximumBrowseArtworkItems: Int = MetadataLegacyArtworkPolicy.maximumBrowseItems
    ) {
        self.omdbProvider = omdbProvider
        self.tmdbProvider = tmdbProvider
        self.prefersOMDbArtwork = prefersOMDbArtwork
        self.prefersLocalizedDetails = prefersLocalizedDetails
        self.legacyArtworkLatencyBudget = min(
            max(.zero, legacyArtworkLatencyBudget),
            MetadataLegacyArtworkPolicy.detailLatencyBudget
        )
        self.maximumBrowseArtworkItems = min(
            max(0, maximumBrowseArtworkItems),
            MetadataLegacyArtworkPolicy.maximumBrowseItems
        )
    }

    func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
        try await search(query: query, type: type, page: page, year: nil, language: nil)
    }

    /// Title search is a catalog operation: it goes to TMDb when configured, for denser
    /// pages (20 vs OMDb's 10) and poster+backdrop coverage. Check configured
    /// OMDb for missing exact titles or a transient first-page TMDb outage.
    ///
    /// Previews therefore carry TMDb identity and no `imdbRating`. That is safe for the
    /// library because `getDetail` re-resolves a TMDb id through `tmdbLedDetail`, which
    /// returns the OMDb-primary item whenever OMDb can match it — so anything persisted
    /// keeps IMDb identity.
    func search(
        query: String,
        type: MediaType?,
        page: Int,
        year: Int?,
        language: String?
    ) async throws -> MetadataSearchResult {
        try await search(query: query, type: type, page: page, year: year, language: language, onCatalogPreview: nil)
    }

    func search(query: String, type: MediaType?, page: Int, year: Int?, language: String?,
                onCatalogPreview: MetadataTitlePreviewDelivery?) async throws -> MetadataSearchResult {
        var primary: MetadataSearchResult
        do {
            primary = try await catalogResult { provider in
                try await provider.search(query: query, type: type, page: page, year: year, language: language)
            }
        } catch {
            try Task.checkCancellation()
            guard page == 1, tmdbProvider != nil, let omdbProvider, Self.isTransientCatalogOutage(error) else { throw error }
            let issue = AppError(error, fallback: .network(.transport("TMDb search couldn’t finish.")))
            var available = try await omdbProvider.search(query: query, type: type, page: page, year: year, language: language)
            try Task.checkCancellation()
            available.items = TitleSearchQueryPolicy.items(available.items, matchingType: type, year: year)
            available.titleSearchSource = .imdbFallback
            // Even an empty fallback can't prove that a title does not exist
            // in the unavailable catalog, and the cache must not store it.
            available.titleSearchCoverageIssue = .primaryCatalog(issue)
            return TitleSearchQueryPolicy.ranked(available, query: query)
        }
        try Task.checkCancellation()
        // A provider can return the right title for a different year, notably
        // on an all-types query. Compare eligible rows before choosing which
        // catalog to continue; a remake must not suppress the original.
        primary.items = TitleSearchQueryPolicy.items(primary.items, matchingType: type, year: year)
        primary.titleSearchSource = .catalog
        // An empty catalog page is not evidence that the title does not exist.
        // Preserve real provider identities; never hide authentication/transport
        // failures by treating them as an empty catalog.
        guard TitleSearchQueryPolicy.shouldSupplement(primary, query: query), tmdbProvider != nil, let omdbProvider else {
            return TitleSearchQueryPolicy.ranked(primary, query: query)
        }
        if page == 1, supportsEarlyTitleResults, !primary.items.isEmpty, let onCatalogPreview {
            await onCatalogPreview(primary.items)
            try Task.checkCancellation()
        }
        var supplement: MetadataSearchResult
        do {
            supplement = try await omdbProvider.search(query: query, type: type, page: page, year: year, language: language)
        } catch {
            try Task.checkCancellation()
            guard !primary.items.isEmpty || primary.totalPages > page, !(error is CancellationError),
                  (error as? URLError)?.code != .cancelled else { throw error }
            primary.titleSearchCoverageIssue = .secondaryCatalog(AppError(
                error, fallback: .network(.transport("OMDb search couldn’t finish."))
            ))
            return TitleSearchQueryPolicy.ranked(primary, query: query)
        }
        try Task.checkCancellation()
        supplement.items = TitleSearchQueryPolicy.items(supplement.items, matchingType: type, year: year)
        if primary.items.isEmpty, primary.totalPages <= page,
           !supplement.items.isEmpty || supplement.totalPages > page {
            // Only OMDb can deliver more rows. A filtered page with another
            // TMDb page left isn't proof that the catalog is exhausted.
            supplement.titleSearchSource = .imdbFallback
            return TitleSearchQueryPolicy.ranked(supplement, query: query)
        }
        let aliases = if page == 1, let tmdbProvider {
            await SearchTitleAliasPolicy.verified(
                SearchTitleAliasPolicy.probes(primary: primary.items, secondary: supplement.items),
                using: tmdbProvider
            )
        } else {
            [SearchTitleAliasPolicy.Probe]()
        }
        try Task.checkCancellation()
        var merged = SearchResultMergePolicy.merge(primary: primary, secondary: supplement, verifiedAliases: aliases)
        if page == 1, primary.totalPages > page, supplement.totalPages > page {
            // Visible rows and continuation are independent. A provider's
            // first page can be entirely outside the requested year or type.
            let continuation = MetadataMixedTitleContinuation(catalog: primary, imdb: supplement)
            merged.mixedTitleContinuation = continuation
            merged.totalPages = page + continuation.remainingPages
            merged.totalResults = max(continuation.estimatedResults, merged.items.count)
        } else if page == 1, primary.totalPages <= page, supplement.totalPages > page {
            // Keep both sets of first-page rows, but continue the only
            // catalog that still has pages. Row provenance is not the cursor.
            merged.titleSearchSource = .imdbFallback
            merged.totalPages = supplement.totalPages
            merged.totalResults = max(supplement.totalResults, merged.items.count)
        }
        return TitleSearchQueryPolicy.ranked(merged, query: query)
    }

    private static func isTransientCatalogOutage(_ failure: Error) -> Bool {
        if let error = failure as? URLError {
            switch error.code {
            case .timedOut, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed: return true
            default: return false
            }
        }
        switch failure as? TMDBError {
        case .rateLimited: return true
        case .httpError(let status, _): return status == 429 || (500...599).contains(status)
        default: return false
        }
    }

    func continueTitleSearch(query: String, type: MediaType?, page: Int, year: Int?, language: String?,
                             source: MetadataTitleSearchSource) async throws -> MetadataSearchResult {
        var result: MetadataSearchResult
        switch source {
        case .catalog:
            result = try await catalogResult { provider in
                try await provider.search(query: query, type: type, page: page, year: year, language: language)
            }
        case .imdbFallback:
            guard let omdbProvider else {
                throw MetadataProviderError.unsupportedIdentifier("OMDb search continuation")
            }
            result = try await omdbProvider.search(query: query, type: type, page: page, year: year, language: language)
        }
        try Task.checkCancellation()
        result.titleSearchSource = source
        return result
    }

    func getDetail(id: String, type: MediaType) async throws -> MediaItem {
        guard let tmdbProvider, let omdbProvider else {
            return try await configuredProvider().getDetail(id: id, type: type)
        }

        if MetadataProviderIdentifierPolicy.tmdbID(from: id) != nil {
            return try await tmdbLedDetail(
                id: id,
                type: type,
                tmdbProvider: tmdbProvider,
                omdbProvider: omdbProvider
            )
        }

        // Canonical app previews carry an IMDb id, which both providers can
        // resolve independently. Start the optional artwork lookup alongside
        // OMDb so a cold detail open costs the slower request rather than the
        // sum of both requests. OMDb is still awaited as the authority and its
        // failure is never replaced by the legacy result.
        if let imdbID = IMDbIdentifierPolicy.appScopedID(in: id) {
            do {
                return try await concurrentOMDbLedDetail(
                    id: id,
                    type: type,
                    omdbProvider: omdbProvider,
                    tmdbProvider: tmdbProvider
                )
            } catch is CancellationError {
                throw CancellationError()
            } catch let omdbFailure {
                // OMDb is optional enrichment beside TMDB (owner, 2026-12-20).
                // Whatever OMDb could not serve (its own error body, not found,
                // an unreadable answer, a rate limit, a timeout, no connection,
                // a refused key), the title page loads from TMDB through its
                // IMDb lookup; OMDb's ratings are simply absent then. A refused
                // key is remembered for the session (OMDbKeyRejections) and
                // shown in Settings. Live, candidate 49: a saved series OMDb
                // answered with "Error getting data." would not open.
                // The normalized request lets Search and Details share the
                // same cached lookup even when one passes a scoped IMDb ID.
                try Task.checkCancellation()
                let alternate: MediaItem
                do {
                    alternate = try await tmdbProvider.getDetail(id: imdbID, type: type)
                } catch is CancellationError {
                    throw CancellationError()
                } catch let tmdbFailure {
                    throw Self.detailFailure(omdb: omdbFailure, tmdb: tmdbFailure)
                }
                try Task.checkCancellation()
                guard alternate.type == type, IMDbIdentifierPolicy.appScopedID(in: alternate.id) == imdbID else {
                    throw Self.detailFailure(omdb: omdbFailure, tmdb: TMDBError.invalidResponse)
                }
                return alternate
            }
        }

        do {
            let omdbItem = try await omdbProvider.getDetail(id: id, type: type)
            return try await omdbDetailEnrichedByTMDb(
                omdbItem,
                type: type,
                tmdbProvider: tmdbProvider
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // A configured OMDb provider remains authoritative. TMDb is not a
            // silent replacement for failed OMDb search/title lookups; it is
            // used only for an explicit legacy TMDb id and missing artwork.
            throw error
        }
    }

    /// Which error reaches the viewer when neither catalog could serve a
    /// title: the most informative one that happened. No connection, then a
    /// timeout, then a refused key; both catalogs confirming the title is
    /// absent stays "not found"; OMDb's "not found" beside any other TMDB
    /// failure (including a detail TMDB returned but could not be confirmed as
    /// the same title) is TMDB's failure, never "not found", so Search never
    /// reads an unconfirmed match as an empty catalog; an OMDb answer without
    /// data beside TMDB's "not found" is `titleUnavailable`; otherwise OMDb's
    /// own failure (the outage that actually happened).
    static func detailFailure(omdb: Error, tmdb: Error) -> Error {
        let offline: Set<URLError.Code> = [.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed,
                                           .internationalRoamingOff, .cannotConnectToHost, .cannotFindHost]
        for error in [omdb, tmdb] {
            if let code = (error as? URLError)?.code, offline.contains(code) { return error }
        }
        for error in [omdb, tmdb] where (error as? URLError)?.code == .timedOut { return error }
        if (omdb as? OMDbError) == .unauthorized { return omdb }
        if case TMDBError.unauthorized = tmdb { return tmdb }
        let tmdbAbsent: Bool = { if case TMDBError.notFound = tmdb { return true }; return false }()
        if (omdb as? OMDbError) == .notFound { return tmdbAbsent ? OMDbError.notFound : tmdb }
        if tmdbAbsent, OMDbFailurePolicy.answeredWithoutData(omdb) { return MetadataProviderError.titleUnavailable }
        return omdb
    }

    private func concurrentOMDbLedDetail(
        id: String,
        type: MediaType,
        omdbProvider: any MetadataProvider,
        tmdbProvider: any MetadataProvider
    ) async throws -> MediaItem {
        async let primary = omdbProvider.getDetail(id: id, type: type)
        async let legacy = legacyArtworkWithinBudget(
            id: id,
            type: type,
            provider: tmdbProvider
        )

        let omdbItem = try await primary
        try Task.checkCancellation()
        guard let tmdbItem = await legacy else {
            try Task.checkCancellation()
            return omdbItem
        }
        try Task.checkCancellation()
        return Self.omdbDetailWithLegacyArtwork(primary: omdbItem, legacy: tmdbItem, localize: prefersLocalizedDetails)
    }

    private func legacyArtworkWithinBudget(
        id: String,
        type: MediaType,
        provider: any MetadataProvider
    ) async -> MediaItem? {
        await optionalCatalogLookup(budget: legacyArtworkLatencyBudget) {
            if prefersLocalizedDetails { return try? await provider.getDetail(id: id, type: type) }
            return try? await provider.getArtworkCandidate(id: id, type: type)
        }
    }

    private func tmdbLedDetail(
        id: String,
        type: MediaType,
        tmdbProvider: any MetadataProvider,
        omdbProvider: any MetadataProvider
    ) async throws -> MediaItem {
        let tmdbItem = try await tmdbProvider.getDetail(id: id, type: type)
        let omdbItem = try await Self.firstDetail(
            from: omdbDetailLookupIDs(originalID: id, tmdbItem: tmdbItem),
            provider: omdbProvider,
            type: type
        )
        guard let omdbItem,
              Self.isIdentityCompatible(primary: omdbItem, secondary: tmdbItem) else {
            return tmdbItem
        }
        return Self.omdbDetailWithLegacyArtwork(primary: omdbItem, legacy: tmdbItem, localize: prefersLocalizedDetails)
    }

    private func omdbDetailEnrichedByTMDb(
        _ omdbItem: MediaItem,
        type: MediaType,
        tmdbProvider: any MetadataProvider
    ) async throws -> MediaItem {
        let tmdbItem = await legacyArtworkWithinBudget(
            id: omdbItem.id,
            type: type,
            provider: tmdbProvider
        )
        try Task.checkCancellation()
        guard let tmdbItem else { return omdbItem }
        return Self.omdbDetailWithLegacyArtwork(primary: omdbItem, legacy: tmdbItem, localize: prefersLocalizedDetails)
    }

    func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult {
        let result = try await catalogResult { provider in
            try await provider.getTrending(type: type, timeWindow: timeWindow, page: page)
        }
        return await resultWithIMDbRatings(try await resultWithLegacyArtwork(result))
    }

    func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult {
        let result = try await catalogResult { provider in
            try await provider.getCategory(category, type: type, page: page)
        }
        return await resultWithIMDbRatings(try await resultWithLegacyArtwork(result))
    }

    func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult {
        // `filters.genreId` is resolved against the catalog provider's own genre list,
        // so `discover` and `getGenres` must route to the SAME provider or the ids
        // mismatch. Both now go to `catalogProvider`, which keeps them consistent.
        let result = try await catalogResult { provider in
            try await provider.discover(type: type, filters: filters)
        }
        let decorated = await resultWithIMDbRatings(try await resultWithLegacyArtwork(result))
        return reconciledRatingBrowse(decorated, filters: filters)
    }

    func searchPersonCredits(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
        // OMDb has no person-credit endpoint. When the composite advertises
        // this legacy compatibility capability, route the operation to the
        // provider that actually implements it rather than returning OMDb's
        // default empty result.
        if let tmdbProvider, tmdbProvider.capabilities.supportsPersonCreditSearch {
            return try await tmdbProvider.searchPersonCredits(query: query, type: type, page: page)
        }
        return try await configuredProvider().searchPersonCredits(
            query: query,
            type: type,
            page: page
        )
    }

    func getGenres(type: MediaType) async throws -> [Genre] {
        // Must match `discover`'s routing — see the note there.
        guard let catalogProvider else {
            throw MetadataProviderError.unsupportedIdentifier("unconfigured")
        }
        return try await catalogProvider.getGenres(type: type)
    }

    /// Recommendations are a TMDb-only endpoint; route to whoever implements it rather
    /// than letting OMDb's empty default silently suppress the rail.
    func getRecommendations(tmdbId: Int, type: MediaType, page: Int) async throws -> MetadataSearchResult {
        if let tmdbProvider {
            return try await tmdbProvider.getRecommendations(tmdbId: tmdbId, type: type, page: page)
        }
        return try await configuredProvider().getRecommendations(tmdbId: tmdbId, type: type, page: page)
    }

    func getSeasons(tmdbId: Int) async throws -> [Season] {
        if let tmdbProvider {
            return try await tmdbProvider.getSeasons(tmdbId: tmdbId)
        }
        return try await configuredProvider().getSeasons(tmdbId: tmdbId)
    }

    func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] {
        if let tmdbProvider {
            return try await tmdbProvider.getEpisodes(tmdbId: tmdbId, season: season)
        }
        return try await configuredProvider().getEpisodes(tmdbId: tmdbId, season: season)
    }

    func getSeasons(id: String, type: MediaType) async throws -> [Season] {
        let seasons: [Season]
        do {
            seasons = try await episodeFirst(id: id) { provider in
                try await provider.getSeasons(id: id, type: type)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            do {
                if let fallback = try await tmdbSeasonCatalogFallback(id: id, type: type) {
                    return fallback
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Preserve the primary provider's error when compatibility fallback fails.
            }
            throw error
        }
        if seasons.isEmpty {
            return try await tmdbSeasonCatalogFallback(id: id, type: type) ?? seasons
        }
        // OMDb enumerates 1...N. Supplement only specials; keep the regular
        // guide, its bookmark coordinates and its initial order unchanged.
        guard type == .series, omdbProvider != nil, tmdbProvider != nil,
              IMDbIdentifierPolicy.appScopedID(in: id) != nil,
              !seasons.contains(where: { $0.seasonNumber == 0 }) else { return seasons }
        // Bound the whole find/detail/guide chain, not each request, so
        // an unavailable secondary catalog cannot strand the regular guide.
        let catalog = await optionalCatalogLookup(budget: .seconds(3)) {
            try? await tmdbSeasonCatalogFallback(id: id, type: type)
        }
        try Task.checkCancellation()
        guard var specials = catalog?.first(where: { $0.seasonNumber == 0 }) else { return seasons }
        // OMDb uses the season number as its SwiftUI id, TMDB a provider id.
        if seasons.contains(where: { $0.id == specials.id }) { specials.id = 0 }
        return seasons + [specials]
    }

    func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] {
        let episodes: [Episode]
        do {
            episodes = try await episodeFirst(id: id) { provider in
                try await provider.getEpisodes(id: id, type: type, season: season)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            do {
                if let fallback = try await tmdbEpisodeCatalogFallback(id: id, type: type, season: season) {
                    return fallback
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Preserve the primary provider's error when compatibility fallback fails.
            }
            throw error
        }
        guard episodes.isEmpty else {
            let listed = MetadataEpisodeDetailPolicy.withoutPlaceholderDuplicates(episodes)
            // Player and Search have no later fill, so a short wait lets the
            // other catalog add what this one does not list yet. Existing
            // rows are returned as they are. One season request, reused by the fill.
            guard canCompareEpisodeLists(id: id, type: type, season: season) else { return listed }
            let additions = await optionalCatalogLookup(budget: EpisodeListReconciliation.listLatencyBudget) {
                try? await verifiedTMDBEpisodes(id: id, type: type, season: season)
            }
            try Task.checkCancellation()
            guard let additions, additions.isVerified else { return listed }
            return EpisodeListReconciliation.adding(additions.episodes, to: listed, season: season)
        }
        return try await tmdbEpisodeCatalogFallback(id: id, type: type, season: season) ?? episodes
    }

    /// Only an IMDb-identified series can be matched in both catalogs. A
    /// TMDB-identified one stays TMDB's: asking OMDb for each would spend its
    /// daily allowance on calendar reads. The joined guide has its own rules.
    private func canCompareEpisodeLists(id: String, type: MediaType, season: Int) -> Bool {
        guard type == .series, season > 0, omdbProvider != nil, tmdbProvider != nil,
              MetadataProviderIdentifierPolicy.tmdbID(from: id) == nil,
              let imdb = IMDbIdentifierPolicy.appScopedID(in: id) else { return false }
        return imdb != YAWFEpisodeGuide.parentIMDb && imdb != YAWFEpisodeGuide.sequelIMDb
    }

    /// TMDB's season for this series. `isVerified` means TMDB's own detail
    /// names the requested IMDb id and the rows belong to that series;
    /// only then may rows be added to the other catalog's list.
    private func verifiedTMDBEpisodes(id: String, type: MediaType, season: Int) async throws
        -> (episodes: [Episode], isVerified: Bool)? {
        guard type == .series, let tmdbProvider, MetadataProviderIdentifierPolicy.tmdbID(from: id) == nil else { return nil }
        let detail = try await tmdbProvider.getDetail(id: id, type: type)
        guard let tmdbID = detail.tmdbId else { return nil }
        let episodes = try await tmdbProvider.getEpisodes(tmdbId: tmdbID, season: season)
        guard !episodes.isEmpty else { return nil }
        let requested = IMDbIdentifierPolicy.appScopedID(in: id)
        let isVerified = tmdbID > 0 && requested != nil && IMDbIdentifierPolicy.appScopedID(in: detail.id) == requested
            && episodes.allSatisfy { row in
                MetadataProviderIdentifierPolicy.tmdbID(from: row.mediaId).map { $0 == tmdbID } ?? true
            }
        return (episodes, isVerified)
    }

    /// OMDb lists episodes without stills or runtimes. With a TMDB key, the
    /// same season's TMDB rows fill only what OMDb left empty; OMDb keeps the
    /// identity, titles and dates. Released episodes OMDb does not list yet are
    /// added. Called after the rows are on screen, so it never delays them; a
    /// slow or missing TMDB season changes nothing.
    func fillEpisodeDetails(_ episodes: [Episode], id: String, type: MediaType, season: Int) async -> [Episode] {
        guard tmdbProvider != nil, omdbProvider != nil,
              episodes.contains(where: MetadataEpisodeDetailPolicy.lacksDetails) else { return episodes }
        let found = await optionalCatalogLookup(budget: MetadataEpisodeDetailPolicy.latencyBudget) {
            try? await verifiedTMDBEpisodes(id: id, type: type, season: season)
        }
        guard let found, !Task.isCancelled else { return episodes }
        let catalog = found.episodes
        let listed = found.isVerified && canCompareEpisodeLists(id: id, type: type, season: season)
            ? EpisodeListReconciliation.adding(catalog, to: episodes, season: season) : episodes
        return MetadataEpisodeDetailPolicy.merge(primary: listed, details: catalog)
            .filter { episode in
                // A placeholder row for a number TMDB's season doesn't list is not an episode.
                !MetadataEpisodeDetailPolicy.isPlaceholderTitle(episode.title)
                    || catalog.contains { $0.seasonNumber == episode.seasonNumber && $0.episodeNumber == episode.episodeNumber }
            }
    }

    /// OMDb has no episode catalog for many niche or newly-airing series (its
    /// series detail reports totalSeasons "N/A" and Season lookups return
    /// "Series or season not found!"), which surfaces as an empty seasons list
    /// or a thrown error rather than routing anywhere else. When a legacy TMDb
    /// provider is configured, resolve the title there (TMDb getDetail accepts
    /// IMDb ids via /find) and serve its season/episode catalog instead.
    private func tmdbSeasonCatalogFallback(id: String, type: MediaType) async throws -> [Season]? {
        guard let tmdbID = try await tmdbCatalogFallbackID(id: id, type: type) else { return nil }
        let seasons = try await tmdbProvider?.getSeasons(tmdbId: tmdbID) ?? []
        return seasons.isEmpty ? nil : seasons
    }

    private func tmdbEpisodeCatalogFallback(id: String, type: MediaType, season: Int) async throws -> [Episode]? {
        guard let tmdbID = try await tmdbCatalogFallbackID(id: id, type: type) else { return nil }
        let episodes = try await tmdbProvider?.getEpisodes(tmdbId: tmdbID, season: season) ?? []
        return episodes.isEmpty ? nil : episodes
    }

    private func tmdbCatalogFallbackID(id: String, type: MediaType) async throws -> Int? {
        guard type == .series,
              let tmdbProvider,
              MetadataProviderIdentifierPolicy.tmdbID(from: id) == nil else {
            return nil
        }
        do {
            return try await tmdbProvider.getDetail(id: id, type: type).tmdbId
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
    }

    func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds {
        guard let tmdbProvider else {
            return try await configuredProvider().getExternalIds(tmdbId: tmdbId, type: type)
        }
        return try await tmdbProvider.getExternalIds(tmdbId: tmdbId, type: type)
    }

    private func omdbDetailLookupIDs(originalID: String, tmdbItem: MediaItem) -> [String] {
        var ids: [String] = []

        func append(_ candidate: String?) {
            guard let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !trimmed.isEmpty,
                  !ids.contains(trimmed) else {
                return
            }
            ids.append(trimmed)
        }

        append(omdbCompatibleLookupID(from: originalID))
        append(IMDbIdentifierPolicy.appScopedID(in: tmdbItem.id))
        append(OMDbTitleLookupPolicy.lookupID(title: tmdbItem.title, year: tmdbItem.year))

        return ids
    }

    private func omdbCompatibleLookupID(from id: String) -> String? {
        if let imdbID = IMDbIdentifierPolicy.appScopedID(in: id) {
            return imdbID
        }

        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              MetadataProviderIdentifierPolicy.tmdbID(from: trimmed) == nil else {
            return nil
        }
        return OMDbTitleLookupPolicy.titleLookup(from: trimmed) == nil ? nil : trimmed
    }

    private static func firstDetail(
        from ids: [String],
        provider: any MetadataProvider,
        type: MediaType
    ) async throws -> MediaItem? {
        for id in ids {
            do {
                let item = try await provider.getDetail(id: id, type: type)
                return item
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                continue
            }
        }
        return nil
    }

    private func visualFirst<T>(
        operation: (any MetadataProvider) async throws -> T
    ) async throws -> T {
        guard let primary = omdbProvider ?? tmdbProvider else {
            throw MetadataProviderError.unsupportedIdentifier("unconfigured")
        }
        return try await operation(primary)
    }

    private func visualFirstResult(
        operation: (any MetadataProvider) async throws -> MetadataSearchResult
    ) async throws -> MetadataSearchResult {
        guard let primary = omdbProvider ?? tmdbProvider else {
            throw MetadataProviderError.unsupportedIdentifier("unconfigured")
        }
        return try await operation(primary)
    }

    /// Routes a catalog/browse operation to `catalogProvider` (TMDb when configured).
    private func catalogResult(
        operation: (any MetadataProvider) async throws -> MetadataSearchResult
    ) async throws -> MetadataSearchResult {
        guard let catalogProvider else {
            throw MetadataProviderError.unsupportedIdentifier("unconfigured")
        }
        return try await operation(catalogProvider)
    }

    /// Decorates a TMDb-sourced browse page with OMDb's IMDb ratings. Best effort:
    /// any failure leaves that row unrated rather than failing the rail, because a
    /// missing badge is cosmetic while a thrown error would blank the whole shelf.
    private func resultWithIMDbRatings(
        _ result: MetadataSearchResult
    ) async -> MetadataSearchResult {
        // Only meaningful when OMDb is present to answer and TMDb produced the rows.
        guard let omdbProvider,
              tmdbProvider != nil,
              omdbProvider.capabilities.suppliesIMDbRatings,
              !result.items.isEmpty else {
            return result
        }

        let candidates = Array(
            result.items.indices
                .filter { result.items[$0].imdbRating == nil }
                .prefix(MetadataBrowseRatingPolicy.maximumItems)
        )
        guard !candidates.isEmpty else { return result }

        var items = result.items
        var start = candidates.startIndex
        // The budget bounds the whole enrichment, not each row. Rows are fetched in waves of
        // `maximumConcurrency`, so charging each row a fresh budget would let one page stall for
        // `waves * budget` — 20 rows at 6-wide is four waves, i.e. 6s against a stated 1.5s.
        // That is exactly the "holding Discover behind an optional enrichment" this policy
        // exists to prevent, so each wave gets only the time actually left.
        let deadline = ContinuousClock.now + MetadataBrowseRatingPolicy.latencyBudget
        while start < candidates.endIndex {
            if Task.isCancelled { break }
            let remaining = deadline - ContinuousClock.now
            guard remaining > .zero else { break }
            let end = min(
                start + MetadataBrowseRatingPolicy.maximumConcurrency,
                candidates.endIndex
            )
            let ratings = await withTaskGroup(of: (Int, Double?).self) { group in
                for slot in start..<end {
                    let index = candidates[slot]
                    let preview = items[index]
                    group.addTask { [self] in
                        (
                            index,
                            await imdbRatingWithinBudget(
                                for: preview,
                                provider: omdbProvider,
                                budget: remaining
                            )
                        )
                    }
                }
                var collected: [(Int, Double?)] = []
                collected.reserveCapacity(end - start)
                for await value in group { collected.append(value) }
                return collected
            }

            for (index, rating) in ratings where rating != nil {
                items[index].imdbRating = rating
            }
            start = end
        }

        var decorated = result
        decorated.items = items
        return decorated
    }

    /// True when browse rows come from TMDb but `imdbRating` is borrowed from OMDb.
    private var browsesWithBorrowedRatings: Bool {
        omdbProvider != nil && tmdbProvider != nil
    }

    /// Re-applies rating filtering and sorting *after* the OMDb join.
    ///
    /// TMDb executes `minRating` and rating sorts against its own `vote_average`, which is a
    /// different measure from the `imdbRating` the cards actually display. Without this step
    /// the user asks for "8+" and gets cards badged 6.x, ordered by a number never shown —
    /// the filter and the badge disagree, and the badge is the one the user can see.
    ///
    /// A row whose rating could not be resolved is dropped under an explicit minimum, which is
    /// the rule OMDb's own discover already applies: an unrated row cannot be shown to clear a
    /// bar it was never measured against. Rating *sorts* keep unrated rows (they sort last),
    /// because a sort is a preference, not an assertion about the row.
    private func reconciledRatingBrowse(
        _ result: MetadataSearchResult,
        filters: DiscoverFilters
    ) -> MetadataSearchResult {
        guard browsesWithBorrowedRatings, !filters.usesCatalogSemantics else { return result }
        let sortsByRating = filters.sortBy == .ratingDesc || filters.sortBy == .ratingAsc
        guard filters.minRating != nil || sortsByRating else { return result }

        var items = result.items
        if let minRating = filters.minRating {
            items = items.filter { item in
                guard let rating = item.imdbRating else { return false }
                return rating >= minRating
            }
        }
        if sortsByRating {
            items = MetadataSearchResultSortPolicy.sort(items, by: filters.sortBy)
        }

        var reconciled = result
        reconciled.items = items
        return reconciled
    }

    /// One OMDb title+year lookup, deadline-gated. Returns nil unless the answer is
    /// identity-compatible with the row it decorates — a title lookup can land on a
    /// remake, and a wrong rating is worse than no rating.
    private func imdbRatingWithinBudget(
        for preview: MediaPreview,
        provider: any MetadataProvider,
        budget: Duration
    ) async -> Double? {
        let lookupID = OMDbTitleLookupPolicy.lookupID(title: preview.title, year: preview.year)
        guard !lookupID.isEmpty else { return nil }

        guard let item = await optionalCatalogLookup(budget: budget, operation: {
                  try? await provider.getDetail(id: lookupID, type: preview.type)
              }),
              let rating = item.imdbRating else {
            return nil
        }
        // A title lookup can land on a remake or an unrelated same-name release, and a
        // wrong rating is worse than no rating. Use the same identity test as every other
        // cross-provider join in this file rather than a weaker year-only check: a year
        // comparison alone lets an undated row accept whatever the title search returned.
        guard Self.isIdentityCompatible(primary: preview, secondary: item) else {
            return nil
        }
        return rating
    }

    /// OMDb owns every metadata and rating field. A configured legacy TMDb
    /// provider may fill only missing artwork (and its compatibility id) for a
    /// small visible-prefix budget; Search remains a single immediate OMDb call.
    private func resultWithLegacyArtwork(
        _ result: MetadataSearchResult
    ) async throws -> MetadataSearchResult {
        guard omdbProvider != nil,
              let tmdbProvider,
              !result.items.isEmpty,
              maximumBrowseArtworkItems > 0 else {
            return result
        }

        var items = result.items
        let candidateIndices = items.indices
            .filter { items[$0].posterPath == nil || items[$0].backdropPath == nil }
            .prefix(maximumBrowseArtworkItems)

        let enrichments = await withTaskGroup(of: (Int, MediaItem?).self) { group in
            for index in candidateIndices {
                let preview = items[index]
                group.addTask { [self] in
                    (
                        index,
                        await legacyArtworkWithinBudget(
                            id: preview.id,
                            type: preview.type,
                            provider: tmdbProvider
                        )
                    )
                }
            }

            var values: [(Int, MediaItem?)] = []
            for await value in group { values.append(value) }
            return values
        }
        try Task.checkCancellation()

        for (index, legacy) in enrichments {
            guard let legacy,
                  Self.isIdentityCompatible(primary: items[index], secondary: legacy) else {
                continue
            }
            let primary = items[index]
            items[index] = MediaPreview(
                id: primary.id,
                type: primary.type,
                title: primary.title,
                year: primary.year,
                posterPath: primary.posterPath ?? legacy.posterPath,
                backdropPath: primary.backdropPath ?? legacy.backdropPath,
                imdbRating: primary.imdbRating,
                tmdbId: primary.tmdbId ?? legacy.tmdbId,
                episodeId: primary.episodeId,
                seasonNumber: primary.seasonNumber,
                episodeNumber: primary.episodeNumber
            )
        }

        return MetadataSearchResult(
            items: items,
            page: result.page,
            totalPages: result.totalPages,
            totalResults: result.totalResults
        )
    }

    private func episodeFirst<T>(
        id: String,
        operation: (any MetadataProvider) async throws -> T
    ) async throws -> T {
        let hasTMDBID = MetadataProviderIdentifierPolicy.tmdbID(from: id) != nil
        let primary = hasTMDBID ? tmdbProvider ?? omdbProvider : omdbProvider ?? tmdbProvider
        let fallback = hasTMDBID ? omdbProvider : tmdbProvider
        return try await firstAvailable(primary: primary, fallback: fallback, operation: operation)
    }

    private func firstAvailable<T>(
        primary: (any MetadataProvider)?,
        fallback: (any MetadataProvider)?,
        operation: (any MetadataProvider) async throws -> T
    ) async throws -> T {
        guard let primary else {
            throw MetadataProviderError.unsupportedIdentifier("unconfigured")
        }

        do {
            return try await operation(primary)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            guard let fallback else { throw error }
            return try await operation(fallback)
        }
    }

    private func configuredProvider() throws -> any MetadataProvider {
        if let omdbProvider { return omdbProvider }
        if let tmdbProvider { return tmdbProvider }
        throw MetadataProviderError.unsupportedIdentifier("unconfigured")
    }

    private static func mergedDetail(
        primary: MediaItem,
        secondary: MediaItem?,
        prefersSecondaryArtwork: Bool = false,
        prefersPrimaryRating: Bool = false
    ) -> MediaItem {
        guard let secondary else { return primary }
        let trustedSecondary = isIdentityCompatible(primary: primary, secondary: secondary) ? secondary : nil
        let posterPath = prefersSecondaryArtwork
            ? (trustedSecondary?.posterPath ?? primary.posterPath)
            : (primary.posterPath ?? trustedSecondary?.posterPath)
        let backdropPath = prefersSecondaryArtwork
            ? (trustedSecondary?.backdropPath ?? primary.backdropPath)
            : (primary.backdropPath ?? trustedSecondary?.backdropPath)

        var merged = MediaItem(
            id: mergedDetailID(primary: primary, trustedSecondary: trustedSecondary),
            type: primary.type,
            title: primary.title.isEmpty ? (trustedSecondary?.title ?? primary.title) : primary.title,
            year: primary.year ?? trustedSecondary?.year,
            posterPath: posterPath,
            backdropPath: backdropPath,
            overview: primary.overview ?? trustedSecondary?.overview,
            genres: primary.genres.isEmpty ? (trustedSecondary?.genres ?? primary.genres) : primary.genres,
            imdbRating: prefersPrimaryRating
                ? (primary.imdbRating ?? trustedSecondary?.imdbRating)
                : (trustedSecondary?.imdbRating ?? primary.imdbRating),
            runtime: primary.runtime ?? trustedSecondary?.runtime,
            status: primary.status ?? trustedSecondary?.status,
            tmdbId: primary.tmdbId ?? trustedSecondary?.tmdbId,
            lastFetched: Date()
        )
        merged.catalogOriginalTitle = originalReleaseTitle(primary: primary, secondary: trustedSecondary)
        return merged
    }

    private static func omdbDetailWithLegacyArtwork(
        primary: MediaItem,
        legacy: MediaItem,
        localize: Bool
    ) -> MediaItem {
        guard isIdentityCompatible(primary: primary, secondary: legacy) else { return primary }
        // Title/year similarity can be sufficient for artwork, but replacing
        // the display text requires an exact cross-provider identity.
        let imdb = IMDbIdentifierPolicy.appScopedID(in: primary.id)
        let sharedIMDb = imdb != nil && imdb == IMDbIdentifierPolicy.appScopedID(in: legacy.id)
        let sharedTMDB = (primary.tmdbId ?? 0) > 0 && primary.tmdbId == legacy.tmdbId
        let useTranslation = localize && (sharedIMDb || sharedTMDB)
        let translated = legacy.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let overview = legacy.overview?.trimmingCharacters(in: .whitespacesAndNewlines)
        var merged = MediaItem(
            id: mergedDetailID(primary: primary, trustedSecondary: legacy),
            type: primary.type,
            title: useTranslation && !translated.isEmpty && translated != "Unknown" ? translated : primary.title,
            // One year for one title: TMDB's (the catalog Home, Search and the
            // Calendar show) when both providers name the same title.
            year: sharedIMDb || sharedTMDB ? (legacy.year ?? primary.year) : primary.year,
            posterPath: primary.posterPath ?? legacy.posterPath,
            backdropPath: primary.backdropPath ?? legacy.backdropPath,
            overview: useTranslation && overview?.isEmpty == false ? overview : primary.overview,
            genres: useTranslation && !legacy.genres.isEmpty ? legacy.genres : primary.genres,
            imdbRating: primary.imdbRating,
            runtime: primary.runtime,
            status: primary.status,
            tmdbId: primary.tmdbId ?? legacy.tmdbId,
            lastFetched: primary.lastFetched ?? Date()
        )
        merged.catalogOriginalTitle = originalReleaseTitle(primary: primary, secondary: legacy)
        return merged
    }

    private static func originalReleaseTitle(primary: MediaItem, secondary: MediaItem?) -> String? {
        if let title = primary.catalogOriginalTitle { return title }
        guard let secondary, let tmdbId = secondary.tmdbId, tmdbId > 0,
              primary.tmdbId == nil || primary.tmdbId == tmdbId,
              primary.year == nil || secondary.year == nil || primary.year == secondary.year else { return nil }
        // The artwork merger permits a text/year match. An extra release
        // lookup needs stronger evidence than a matching display title.
        let imdbID = IMDbIdentifierPolicy.appScopedID(in: primary.id)
        guard primary.tmdbId == tmdbId || (imdbID != nil && imdbID == IMDbIdentifierPolicy.appScopedID(in: secondary.id))
        else { return nil }
        return secondary.catalogOriginalTitle
    }

    private static func mergedDetailID(primary: MediaItem, trustedSecondary: MediaItem?) -> String {
        if let imdbID = IMDbIdentifierPolicy.appScopedID(in: primary.id) {
            return omdbMediaID(imdbID: imdbID, type: primary.type)
        }

        if let secondary = trustedSecondary,
           let imdbID = IMDbIdentifierPolicy.appScopedID(in: secondary.id) {
            return omdbMediaID(imdbID: imdbID, type: secondary.type)
        }

        return primary.id
    }

    private static func omdbMediaID(imdbID: String, type: MediaType) -> String {
        IMDbIdentifierPolicy.canonicalMediaID(imdbID: imdbID, type: type)
            ?? "\(type.rawValue)-omdb-\(normalizedIMDbID(imdbID))"
    }

    private static func normalizedIMDbID(_ imdbID: String) -> String {
        IMDbIdentifierPolicy.normalizedID(from: imdbID) ?? imdbID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func isIdentityCompatible(primary: MediaPreview, secondary: MediaItem) -> Bool {
        guard primary.type == secondary.type else { return false }

        if let primaryIMDb = IMDbIdentifierPolicy.appScopedID(in: primary.id),
           let secondaryIMDb = IMDbIdentifierPolicy.appScopedID(in: secondary.id) {
            return primaryIMDb == secondaryIMDb
        }

        if let primaryTMDB = primary.tmdbId,
           let secondaryTMDB = secondary.tmdbId {
            return primaryTMDB == secondaryTMDB
        }

        let primaryTitle = normalizedTitle(primary.title)
        let secondaryTitle = normalizedTitle(secondary.title)
        guard !primaryTitle.isEmpty,
              primaryTitle == secondaryTitle else {
            return false
        }

        guard let primaryYear = primary.year,
              let secondaryYear = secondary.year else {
            return false
        }
        return primaryYear == secondaryYear
    }

    private static func isIdentityCompatible(primary: MediaItem, secondary: MediaItem) -> Bool {
        guard primary.type == secondary.type else { return false }

        if let primaryIMDb = IMDbIdentifierPolicy.appScopedID(in: primary.id),
           let secondaryIMDb = IMDbIdentifierPolicy.appScopedID(in: secondary.id) {
            return primaryIMDb == secondaryIMDb
        }

        if let primaryTMDB = primary.tmdbId,
           let secondaryTMDB = secondary.tmdbId {
            return primaryTMDB == secondaryTMDB
        }

        let primaryTitle = normalizedTitle(primary.title)
        let secondaryTitle = normalizedTitle(secondary.title)
        guard !primaryTitle.isEmpty,
              primaryTitle == secondaryTitle else {
            return false
        }

        guard let primaryYear = primary.year,
              let secondaryYear = secondary.year else {
            return false
        }
        return primaryYear == secondaryYear
    }

    private static func normalizedTitle(_ value: String) -> String {
        value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}

extension MetadataProvider {
    var capabilities: MetadataProviderCapabilities { .conservative }
    var supportsPersonCreditSearch: Bool { capabilities.supportsPersonCreditSearch }
    var supportsTitlePeople: Bool { false }
    var supportsReleaseCalendar: Bool { false }
    var supportsAdvancedDiscoveryFilters: Bool { false }
    var supportsEarlyTitleResults: Bool { false }

    func getCalendarMovieReleases(source: CalendarMovieRelease.Source) async throws -> [CalendarMovieRelease] {
        throw MetadataProviderError.unsupportedIdentifier("release-calendar")
    }

    func getArtworkCandidate(id: String, type: MediaType) async throws -> MediaItem {
        try await getDetail(id: id, type: type)
    }

    /// Default: delegates to the 3-param search (ignoring year/language) for backward compatibility.
    func search(query: String, type: MediaType?, page: Int, year: Int?, language: String?) async throws -> MetadataSearchResult {
        try await search(query: query, type: type, page: page)
    }

    func search(query: String, type: MediaType?, page: Int, year: Int?, language: String?,
                onCatalogPreview: MetadataTitlePreviewDelivery?) async throws -> MetadataSearchResult {
        try await search(query: query, type: type, page: page, year: year, language: language)
    }

    func continueTitleSearch(query: String, type: MediaType?, page: Int, year: Int?, language: String?,
                             source: MetadataTitleSearchSource) async throws -> MetadataSearchResult {
        throw MetadataProviderError.unsupportedIdentifier("catalog search continuation")
    }

    func searchPersonCredits(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
        MetadataSearchResult(items: [], page: page, totalPages: 1, totalResults: 0)
    }

    func getTitleCast(tmdbId: Int, type: MediaType) async throws -> [TitleCastMember] {
        throw MetadataProviderError.unsupportedIdentifier("title-people")
    }

    func getTitleBilling(for target: TitleRatingTarget) async throws -> TitleBilling {
        TitleBilling(cast: try await getTitleCast(tmdbId: target.tmdbID, type: target.type))
    }

    func getFeaturedDetails(for item: MediaPreview) async throws -> FeaturedTitleDetails {
        throw MetadataProviderError.unsupportedIdentifier("featured-details")
    }

    func getPersonFilmography(tmdbId: Int) async throws -> [MediaPreview] {
        throw MetadataProviderError.unsupportedIdentifier("title-people")
    }

    /// Empty rather than throwing, matching `searchPersonCredits`: a provider without a
    /// recommendations endpoint should make the rail not render, not fail the screen.
    func getRecommendations(tmdbId: Int, type: MediaType, page: Int) async throws -> MetadataSearchResult {
        MetadataSearchResult(items: [], page: page, totalPages: 1, totalResults: 0)
    }

    func getSeasons(tmdbId: Int) async throws -> [Season] {
        throw MetadataProviderIdentifierPolicy.unsupportedIdentifierError("tmdb-\(tmdbId)")
    }

    func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] {
        throw MetadataProviderIdentifierPolicy.unsupportedIdentifierError("tmdb-\(tmdbId)")
    }

    func getSeasons(id: String, type: MediaType) async throws -> [Season] {
        guard let tmdbId = MetadataProviderIdentifierPolicy.tmdbID(from: id) else {
            throw MetadataProviderIdentifierPolicy.unsupportedIdentifierError(id)
        }
        return try await getSeasons(tmdbId: tmdbId)
    }

    func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] {
        guard let tmdbId = MetadataProviderIdentifierPolicy.tmdbID(from: id) else {
            throw MetadataProviderIdentifierPolicy.unsupportedIdentifierError(id)
        }
        return try await getEpisodes(tmdbId: tmdbId, season: season)
    }

    func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds {
        throw MetadataProviderIdentifierPolicy.unsupportedIdentifierError("tmdb-\(tmdbId)")
    }
}

enum MetadataProviderIdentifierPolicy {
    static func tmdbID(from id: String) -> Int? {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let direct = positiveInteger(from: trimmed) {
            return direct
        }

        let normalized = trimmed.lowercased()
        for prefix in ["tmdb-", "movie-tmdb-", "series-tmdb-", "episode-tmdb-", "tmdb-episode-"] {
            guard normalized.hasPrefix(prefix) else { continue }
            // A shorter prefix like "tmdb-" can match ahead of a more specific one
            // like "tmdb-episode-"; if the remainder isn't a bare positive integer,
            // keep trying the remaining prefixes rather than bailing out.
            if let value = positiveInteger(from: String(normalized.dropFirst(prefix.count))) {
                return value
            }
        }

        return nil
    }

    static func unsupportedIdentifierError(_ id: String) -> Error {
        MetadataProviderError.unsupportedIdentifier(id)
    }

    private static func positiveInteger(from value: String) -> Int? {
        guard !value.isEmpty, value.allSatisfy(\.isNumber), let number = Int(value), number > 0 else {
            return nil
        }
        return number
    }
}

/// OMDb answered, but with nothing usable: its own error body (not a rate
/// limit) or a reply that could not be read.
enum OMDbFailurePolicy {
    static func answeredWithoutData(_ error: Error) -> Bool {
        switch error as? OMDbError {
        case .apiError(let message):
            return !(message.localizedCaseInsensitiveContains("limit") || message.localizedCaseInsensitiveContains("too many"))
        case .invalidResponse: return true
        default: return error is DecodingError
        }
    }
}

enum MetadataProviderError: LocalizedError, Equatable, Sendable {
    case unsupportedIdentifier(String)
    /// Neither configured catalog could serve the title's details.
    case titleUnavailable

    var errorDescription: String? {
        switch self {
        case .unsupportedIdentifier(let id):
            return "Unsupported metadata identifier: \(id)"
        case .titleUnavailable:
            return "This title’s details couldn’t be loaded."
        }
    }
}

extension DiscoverFilters.SortOption {
    nonisolated func tmdbValue(for type: MediaType) -> String {
        switch (self, type) {
        case (.releaseDateDesc, .series):
            return "first_air_date.desc"
        case (.releaseDateAsc, .series):
            return "first_air_date.asc"
        case (.titleAsc, .series):
            return "name.asc"
        default:
            return rawValue
        }
    }
}

extension MediaType {
    nonisolated var tmdbSearchYearParameterName: String {
        switch self {
        case .movie:
            return "year"
        case .series:
            return "first_air_date_year"
        }
    }
}

enum MetadataTitleSearchSource: String, Sendable {
    case catalog, imdbFallback
}

/// The two catalogs have different page sizes and can change their counts.
/// Alternate independent requests rather than applying one shared page number.
struct MetadataMixedTitleContinuation: Sendable, Equatable {
    static let maximumProviderPage = 500

    struct Page: Sendable, Equatable {
        let source: MetadataTitleSearchSource
        let number: Int
        fileprivate let last: Int
    }

    private var queue: [Page]
    private(set) var estimatedResults: Int

    init(catalog: MetadataSearchResult, imdb: MetadataSearchResult) {
        queue = [
            Page(source: .catalog, number: 2, last: min(catalog.totalPages, Self.maximumProviderPage)),
            Page(source: .imdbFallback, number: 2, last: min(imdb.totalPages, Self.maximumProviderPage))
        ].filter { $0.number <= $0.last }
        estimatedResults = max(catalog.totalResults, imdb.totalResults)
    }

    var next: Page? { queue.first }
    var remainingPages: Int { queue.reduce(0) { $0 + ($1.last - $1.number + 1) } }

    mutating func recordPage(_ result: MetadataSearchResult) {
        guard !queue.isEmpty else { return }
        let delivered = queue.removeFirst()
        let last = min(result.totalPages, Self.maximumProviderPage)
        if delivered.number < last {
            queue.append(Page(source: delivered.source, number: delivered.number + 1, last: last))
        }
        estimatedResults = max(estimatedResults, result.totalResults)
    }
}

enum MetadataTitleSearchCoverageIssue: Equatable, Sendable {
    case primaryCatalog(AppError)
    case secondaryCatalog(AppError)
    case titleRecovery(AppError)
    case incompleteFirstPage(AppError)

    var error: AppError {
        switch self {
        case .primaryCatalog(let error), .secondaryCatalog(let error), .titleRecovery(let error),
             .incompleteFirstPage(let error): return error
        }
    }

    var message: String {
        switch self {
        case .primaryCatalog: return "TMDb is temporarily unavailable. Showing OMDb matches."
        case .secondaryCatalog: return "Couldn’t check OMDb for more matches."
        case .titleRecovery: return "Couldn’t finish checking alternate titles."
        case .incompleteFirstPage: return "Showing matches already found."
        }
    }
}

struct MetadataSearchResult: Sendable {
    var items: [MediaPreview]
    var page: Int
    var totalPages: Int
    var totalResults: Int
    var titleSearchSource: MetadataTitleSearchSource? = nil
    var titleSearchCoverageIssue: MetadataTitleSearchCoverageIssue? = nil
    var mixedTitleContinuation: MetadataMixedTitleContinuation? = nil
}

enum MetadataSearchResultSortPolicy {
    static func requiresPageOrdering(_ option: DiscoverFilters.SortOption) -> Bool {
        switch option {
        case .popularityDesc, .popularityAsc: false
        default: true
        }
    }

    @concurrent
    static func orderPage(_ page: [MediaPreview], after existing: [MediaPreview],
                          by option: DiscoverFilters.SortOption,
                          existingIsOrdered: Bool) async throws -> [MediaPreview] {
        try Task.checkCancellation()
        let ordered: [MediaPreview]
        // A small provider page only needs a few insertion points in a
        // confirmed sorted snapshot. Don't fold every retained title again.
        if existingIsOrdered, existing.count >= 128, page.count <= min(64, existing.count / 8) {
            switch option {
            case .ratingDesc:
                ordered = merging(page, into: existing, ascending: false, value: knownRating)
            case .ratingAsc:
                ordered = merging(page, into: existing, ascending: true, value: knownRating)
            case .releaseDateDesc:
                ordered = merging(page, into: existing, ascending: false) { $0.year }
            case .releaseDateAsc:
                ordered = merging(page, into: existing, ascending: true) { $0.year }
            case .titleAsc:
                ordered = merging(page, into: existing, ascending: true) { normalizedTitle($0.title) }
            case .popularityDesc, .popularityAsc:
                ordered = appendingPage(page, to: existing, by: option)
            }
        } else {
            ordered = appendingPage(page, to: existing, by: option)
        }
        try Task.checkCancellation()
        return ordered
    }

    /// Existing items are already presented in the selected order. In particular, reversing
    /// the whole collection again for popularity-ascending flips every previously loaded page.
    static func appendingPage(
        _ page: [MediaPreview],
        to existing: [MediaPreview],
        by option: DiscoverFilters.SortOption
    ) -> [MediaPreview] {
        switch option {
        case .popularityDesc: return existing + page
        case .popularityAsc: return Array(page.reversed()) + existing
        default: return sort(existing + page, by: option)
        }
    }

    static func sort(_ items: [MediaPreview], by option: DiscoverFilters.SortOption) -> [MediaPreview] {
        switch option {
        case .ratingDesc:
            return sorted(items, ascending: false, value: knownRating)
        case .ratingAsc:
            return sorted(items, ascending: true, value: knownRating)
        case .releaseDateDesc:
            return sorted(items, ascending: false) { $0.year }
        case .releaseDateAsc:
            return sorted(items, ascending: true) { $0.year }
        case .titleAsc:
            return sorted(items, ascending: true) { normalizedTitle($0.title) }
        case .popularityDesc:
            return items
        case .popularityAsc:
            // Search/discover providers already return popularity-descending pages.
            // MediaPreview intentionally carries no provider-specific popularity score,
            // so reversing that authoritative order is the only honest ascending form.
            return Array(items.reversed())
        }
    }

    private static func sorted<Value: Comparable>(
        _ items: [MediaPreview],
        ascending: Bool,
        value: (MediaPreview) -> Value?
    ) -> [MediaPreview] {
        guard items.count > 1 else { return items }
        // Do expensive key work (especially Unicode title folding) once per
        // result, not during every comparison when adding an Explore page.
        let keys = items.map(value)
        return stableOrder(keys, ascending: ascending).map { items[$0] }
    }

    private static func merging<Value: Comparable>(
        _ page: [MediaPreview],
        into existing: [MediaPreview],
        ascending: Bool,
        value: (MediaPreview) -> Value?
    ) -> [MediaPreview] {
        guard !page.isEmpty else { return existing }
        let keys = page.map(value)
        var ordered: [MediaPreview] = []
        ordered.reserveCapacity(existing.count + page.count)
        var cursor = 0
        for index in stableOrder(keys, ascending: ascending) {
            let key = keys[index]
            var low = cursor
            var high = existing.count
            // Upper bound: retained rows precede new rows with the same
            // key, just as in a stable sort of existing + page.
            while low < high {
                let middle = low + (high - low) / 2
                if precedes(key, value(existing[middle]), ascending: ascending) {
                    high = middle
                } else {
                    low = middle + 1
                }
            }
            ordered.append(contentsOf: existing[cursor..<low])
            ordered.append(page[index])
            cursor = low
        }
        ordered.append(contentsOf: existing[cursor...])
        return ordered
    }

    private static func stableOrder<Value: Comparable>(_ keys: [Value?], ascending: Bool) -> [Int] {
        keys.indices.sorted { lhs, rhs in
            if keys[lhs] == keys[rhs] { return lhs < rhs }
            return precedes(keys[lhs], keys[rhs], ascending: ascending)
        }
    }

    private static func precedes<Value: Comparable>(_ lhs: Value?, _ rhs: Value?, ascending: Bool) -> Bool {
        switch (lhs, rhs) {
        case let (lhs?, rhs?): return ascending ? lhs < rhs : lhs > rhs
        case (.some, nil): return true
        default: return false
        }
    }

    private static func knownRating(_ item: MediaPreview) -> Double? {
        guard let rating = item.imdbRating, rating.isFinite else { return nil }
        return rating
    }

    private static func normalizedTitle(_ title: String) -> String {
        title
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum TrendingWindow: String, Sendable {
    case day, week
}

enum MediaCategory: String, Sendable, CaseIterable {
    case popular
    case topRated = "top_rated"
    case nowPlaying = "now_playing"
    case upcoming
    case airingToday = "airing_today"
    case onTheAir = "on_the_air"

    var displayName: String {
        switch self {
        case .popular: return "Popular"
        case .topRated: return "Top Rated"
        case .nowPlaying: return "Now Playing"
        case .upcoming: return "Upcoming"
        case .airingToday: return "Airing Today"
        case .onTheAir: return "On The Air"
        }
    }

    static func categories(for type: MediaType) -> [MediaCategory] {
        switch type {
        case .movie: return [.popular, .topRated, .nowPlaying, .upcoming]
        case .series: return [.popular, .topRated, .airingToday, .onTheAir]
        }
    }
}

struct ExternalIds: Sendable {
    var imdbId: String?
    var tvdbId: Int?
    var id: Int? = nil
}
nonisolated extension ExternalIds: Codable {}
