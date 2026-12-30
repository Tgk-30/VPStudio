import CryptoKit
import Foundation

// Only an explicit guide or Search episode check bypasses cached responses for that season.
// Provider fallbacks inherit this scope without refreshing title/season metadata.
enum EpisodeCatalogReadPolicy {
    @TaskLocal static var freshSeason: Int?
}

/// In-memory cache for metadata provider responses.
///
/// Bounds memory three ways: a hard entry cap with least-recently-used
/// eviction, per-request-class TTLs so stale metadata ages out instead of
/// accumulating, and a full flush on system memory pressure. Concurrent
/// requests for the same key are coalesced into a single upstream fetch,
/// which is what turns Discover's N-rows-times-M-items fan-out into one
/// network call per unique title. Errors are never cached.
actor MetadataResponseCache {
    struct Configuration: Sendable {
        var maxEntries: Int
        var searchTTL: Duration
        var browseTTL: Duration
        var detailTTL: Duration
        var genresTTL: Duration
        var seasonsTTL: Duration
        var externalIDsTTL: Duration

        static let `default` = Configuration(
            maxEntries: 512,
            searchTTL: .seconds(10 * 60),
            browseTTL: .seconds(15 * 60),
            detailTTL: .seconds(60 * 60),
            genresTTL: .seconds(24 * 60 * 60),
            seasonsTTL: .seconds(60 * 60),
            externalIDsTTL: .seconds(24 * 60 * 60)
        )
    }

    enum RequestClass: String, Sendable {
        case search
        case browse
        case detail
        case genres
        case seasons
        case externalIDs
    }

    static let shared = MetadataResponseCache()

    private struct Entry {
        var value: any Sendable
        var expiresAt: ContinuousClock.Instant
        var lastAccess: UInt64
    }

    private let configuration: Configuration
    private let clock = ContinuousClock()
    private var entries: [String: Entry] = [:]
    private struct Flight {
        let id: UUID
        let requestClass: RequestClass
        let cacheGeneration: UInt64
        let task: Task<any Sendable, any Error>
        var waiters: [UUID: CheckedContinuation<any Sendable, any Error>]
    }

    private var inFlight: [String: Flight] = [:]
    private var accessCounter: UInt64 = 0
    private var cacheGeneration: UInt64 = 0
    private var pressureSource: (any DispatchSourceMemoryPressure)?

    init(configuration: Configuration = .default) {
        self.configuration = configuration
    }

    var entryCount: Int { entries.count }

    func inFlightWaiterCount(class requestClass: RequestClass, key rawKey: String) -> Int {
        inFlight["\(requestClass.rawValue)|\(rawKey)"]?.waiters.count ?? 0
    }

    func value<T: Sendable>(
        class requestClass: RequestClass,
        key rawKey: String,
        refreshCachedValue: Bool = false,
        fetch: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        startMemoryPressureMonitoringIfNeeded()
        let key = "\(requestClass.rawValue)|\(rawKey)"
        let now = clock.now

        if !refreshCachedValue, var entry = entries[key], entry.expiresAt > now, let cached = entry.value as? T {
            accessCounter += 1
            entry.lastAccess = accessCounter
            entries[key] = entry
            try Task.checkCancellation()
            return cached
        }
        if !refreshCachedValue { entries[key] = nil }

        let fetched = try await singleFlightValue(
            class: requestClass,
            key: key,
            fetch: fetch
        )
        try Task.checkCancellation()
        guard let typed = fetched as? T else {
            // Two different result types under one key would be a caller bug;
            // fall through to an uncached fetch rather than trap.
            let fallback = try await fetch()
            try Task.checkCancellation()
            return fallback
        }
        return typed
    }

    private func singleFlightValue<T: Sendable>(
        class requestClass: RequestClass,
        key: String,
        fetch: @escaping @Sendable () async throws -> T
    ) async throws -> any Sendable {
        let waiterID = UUID()
        let flightID: UUID

        if let running = inFlight[key] {
            flightID = running.id
        } else {
            let id = UUID()
            let task = Task<any Sendable, any Error> {
                try await fetch() as any Sendable
            }
            inFlight[key] = Flight(
                id: id,
                requestClass: requestClass,
                cacheGeneration: cacheGeneration,
                task: task,
                waiters: [:]
            )
            flightID = id
            Task { [weak self] in
                let result = await task.result
                await self?.completeFlight(key: key, flightID: id, result: result)
            }
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard var flight = inFlight[key], flight.id == flightID else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                flight.waiters[waiterID] = continuation
                inFlight[key] = flight
                if Task.isCancelled {
                    Task { self.cancelWaiter(key: key, flightID: flightID, waiterID: waiterID) }
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(key: key, flightID: flightID, waiterID: waiterID) }
        }
    }

    private func completeFlight(
        key: String,
        flightID: UUID,
        result: Result<any Sendable, any Error>
    ) {
        guard let flight = inFlight[key], flight.id == flightID else { return }
        if case .success(let value) = result,
           flight.cacheGeneration == cacheGeneration {
            store(value, class: flight.requestClass, key: key)
        }
        inFlight[key] = nil
        for continuation in flight.waiters.values {
            continuation.resume(with: result)
        }
    }

    private func cancelWaiter(key: String, flightID: UUID, waiterID: UUID) {
        guard var flight = inFlight[key], flight.id == flightID,
              let continuation = flight.waiters.removeValue(forKey: waiterID) else {
            return
        }
        continuation.resume(throwing: CancellationError())
        if flight.waiters.isEmpty {
            inFlight[key] = nil
            flight.task.cancel()
        } else {
            inFlight[key] = flight
        }
    }

    func removeAll() {
        entries.removeAll(keepingCapacity: false)
        // Let current callers receive their result, but prevent work started
        // before the flush from silently warming the cache again afterwards.
        cacheGeneration &+= 1
    }

    private func store(_ value: any Sendable, class requestClass: RequestClass, key: String) {
        // Coalesce the in-flight request, but Retry must not replay a partial
        // page until the search TTL expires.
        guard (value as? MetadataSearchResult)?.titleSearchCoverageIssue == nil else { return }
        accessCounter += 1
        entries[key] = Entry(
            value: value,
            expiresAt: clock.now + lifetime(of: value, class: requestClass),
            lastAccess: accessCounter
        )
        evictIfNeeded()
    }

    func lifetime(of value: any Sendable, class requestClass: RequestClass) -> Duration {
        let ttl = ttl(for: requestClass)
        guard let episodes = value as? [Episode], EpisodeListFreshness.isAiring(episodes) else { return ttl }
        return min(ttl, .seconds(EpisodeListFreshness.airingLifetime))
    }

    private func ttl(for requestClass: RequestClass) -> Duration {
        switch requestClass {
        case .search: return configuration.searchTTL
        case .browse: return configuration.browseTTL
        case .detail: return configuration.detailTTL
        case .genres: return configuration.genresTTL
        case .seasons: return configuration.seasonsTTL
        case .externalIDs: return configuration.externalIDsTTL
        }
    }

    private func evictIfNeeded() {
        guard entries.count > configuration.maxEntries else { return }
        // Evict in a batch so the sort cost is amortized across many inserts.
        let batch = max(entries.count - configuration.maxEntries, configuration.maxEntries / 8)
        let victims = entries
            .sorted { $0.value.lastAccess < $1.value.lastAccess }
            .prefix(batch)
        for (key, _) in victims {
            entries[key] = nil
        }
    }

    private func startMemoryPressureMonitoringIfNeeded() {
        guard pressureSource == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical],
            queue: .global(qos: .utility)
        )
        source.setEventHandler { [weak self] in
            guard let self else { return }
            Task { await self.removeAll() }
        }
        source.activate()
        pressureSource = source
    }
}

/// Wraps a production `MetadataProvider` with `MetadataResponseCache`.
///
/// Only production factory paths wrap their providers; test-injected factories
/// return their stubs directly so call-counting tests observe every request.
enum MetadataCacheNamespace: String, Sendable {
    /// The app-facing provider result, including Composite's OMDb-authoritative merge.
    case primary
    /// A nested provider used only for explicit legacy TMDb compatibility work.
    case legacyTMDb
    /// A nested OMDb provider. Composite's rating-badge join issues one title+year
    /// `getDetail` per browse row, and those bypass the outer `.primary` cache the
    /// same way legacy artwork lookups do — so they get their own namespace, where
    /// `detailTTL` applies and repeated titles across rails collapse to one request.
    case authoritativeOMDb
}

extension CachingMetadataProvider: EpisodeDetailFilling {
    func fillEpisodeDetails(_ episodes: [Episode], id: String, type: MediaType, season: Int) async -> [Episode] {
        await (base as? any EpisodeDetailFilling)?.fillEpisodeDetails(episodes, id: id, type: type, season: season)
            ?? episodes
    }
}

extension CachingMetadataProvider: TitleTrailerProviding {
    func findByImdbId(_ imdbId: String, type: MediaType) async throws -> Int? {
        try await (base as? any TitleTrailerProviding)?.findByImdbId(imdbId, type: type)
    }

    func getTrailer(tmdbId: Int, type: MediaType) async throws -> TitleTrailer? {
        try await (base as? any TitleTrailerProviding)?.getTrailer(tmdbId: tmdbId, type: type)
    }
}

struct CachingMetadataProvider: MetadataProvider {
    private let base: any MetadataProvider
    private let cache: MetadataResponseCache
    private let fingerprint: String
    private let namespace: MetadataCacheNamespace

    init(
        wrapping base: any MetadataProvider,
        configuration: MetadataProviderConfiguration,
        namespace: MetadataCacheNamespace = .primary,
        cache: MetadataResponseCache = .shared
    ) {
        self.base = base
        self.cache = cache
        self.fingerprint = MetadataCacheKey.fingerprint(for: configuration)
        self.namespace = namespace
    }

    private var cachePrefix: String { "\(fingerprint)|\(namespace.rawValue)" }

    var capabilities: MetadataProviderCapabilities { base.capabilities }
    var supportsPersonCreditSearch: Bool { capabilities.supportsPersonCreditSearch }
    var supportsTitlePeople: Bool { base.supportsTitlePeople }
    var supportsReleaseCalendar: Bool { base.supportsReleaseCalendar }
    var supportsAdvancedDiscoveryFilters: Bool { base.supportsAdvancedDiscoveryFilters }
    var supportsEarlyTitleResults: Bool { base.supportsEarlyTitleResults }

    func getCalendarMovieReleases(source: CalendarMovieRelease.Source) async throws -> [CalendarMovieRelease] {
        try await cache.value(class: .browse, key: "\(cachePrefix)|calendarMovies|\(source.rawValue)") {
            try await base.getCalendarMovieReleases(source: source)
        }
    }

    func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
        try await cache.value(
            class: .search,
            key: "\(cachePrefix)|search|\(MetadataCacheKey.escaped(query))|\(type?.rawValue ?? "-")|\(page)"
        ) {
            try await base.search(query: query, type: type, page: page)
        }
    }

    func search(
        query: String,
        type: MediaType?,
        page: Int,
        year: Int?,
        language: String?
    ) async throws -> MetadataSearchResult {
        try await cache.value(
            class: .search,
            key: "\(cachePrefix)|searchFiltered|\(MetadataCacheKey.escaped(query))|\(type?.rawValue ?? "-")|\(page)|\(year.map(String.init) ?? "-")|\(MetadataCacheKey.escaped(language ?? "-"))"
        ) {
            try await base.search(query: query, type: type, page: page, year: year, language: language)
        }
    }

    func search(query: String, type: MediaType?, page: Int, year: Int?, language: String?,
                onCatalogPreview: MetadataTitlePreviewDelivery?) async throws -> MetadataSearchResult {
        guard let onCatalogPreview, let composite = base as? CompositeMetadataProvider,
              composite.supportsEarlyTitleResults else {
            return try await search(query: query, type: type, page: page, year: year, language: language)
        }
        // The two local adapters are already independently cached/coalesced.
        // An outer merged-flight wait would hide the early page from other
        // consumers and risk caching an incomplete result as authoritative.
        return try await composite.search(query: query, type: type, page: page,
            year: year, language: language, onCatalogPreview: onCatalogPreview)
    }

    func continueTitleSearch(query: String, type: MediaType?, page: Int, year: Int?, language: String?,
                             source: MetadataTitleSearchSource) async throws -> MetadataSearchResult {
        let queryKey = MetadataCacheKey.escaped(query)
        let languageKey = MetadataCacheKey.escaped(language ?? "-")
        let key = "\(cachePrefix)|searchContinuation|\(source.rawValue)|\(queryKey)|\(type?.rawValue ?? "-")|\(page)|\(year.map(String.init) ?? "-")|\(languageKey)"
        return try await cache.value(class: .search, key: key) {
            try await base.continueTitleSearch(query: query, type: type, page: page, year: year,
                                              language: language, source: source)
        }
    }

    func getDetail(id: String, type: MediaType) async throws -> MediaItem {
        try await cache.value(
            class: .detail,
            key: "\(cachePrefix)|detail|\(MetadataCacheKey.escaped(id))|\(type.rawValue)"
        ) {
            try await base.getDetail(id: id, type: type)
        }
    }

    func getArtworkCandidate(id: String, type: MediaType) async throws -> MediaItem {
        try await cache.value(
            class: .detail,
            key: "\(cachePrefix)|artworkCandidate|\(MetadataCacheKey.escaped(id))|\(type.rawValue)"
        ) {
            try await base.getArtworkCandidate(id: id, type: type)
        }
    }

    func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult {
        try await cache.value(
            class: .browse,
            key: "\(cachePrefix)|trending|\(type.rawValue)|\(timeWindow.rawValue)|\(page)"
        ) {
            try await base.getTrending(type: type, timeWindow: timeWindow, page: page)
        }
    }

    func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult {
        try await cache.value(
            class: .browse,
            key: "\(cachePrefix)|category|\(category.rawValue)|\(type.rawValue)|\(page)"
        ) {
            try await base.getCategory(category, type: type, page: page)
        }
    }

    func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult {
        try await cache.value(
            class: .browse,
            key: "\(cachePrefix)|discover|\(type.rawValue)|\(MetadataCacheKey.component(for: filters))"
        ) {
            try await base.discover(type: type, filters: filters)
        }
    }

    func searchPersonCredits(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult {
        try await cache.value(
            class: .search,
            key: "\(cachePrefix)|personCredits|\(MetadataCacheKey.escaped(query))|\(type?.rawValue ?? "-")|\(page)"
        ) {
            try await base.searchPersonCredits(query: query, type: type, page: page)
        }
    }

    func getTitleCast(tmdbId: Int, type: MediaType) async throws -> [TitleCastMember] {
        try await cache.value(class: .detail, key: "\(cachePrefix)|titleCast|\(type.rawValue)|\(tmdbId)") {
            try await base.getTitleCast(tmdbId: tmdbId, type: type)
        }
    }

    func getTitleBilling(for target: TitleRatingTarget) async throws -> TitleBilling {
        let key = "\(cachePrefix)|billing|\(target.type.rawValue)|\(target.tmdbID)|\(target.imdbID ?? "-")|\(target.region.rawValue)"
        return try await cache.value(class: .detail, key: key) {
            try await base.getTitleBilling(for: target)
        }
    }

    func getFeaturedDetails(for item: MediaPreview) async throws -> FeaturedTitleDetails {
        let key = "\(cachePrefix)|featuredDetails|\(item.type.rawValue)|\(MetadataCacheKey.escaped(item.id))|\(item.tmdbId ?? 0)"
        return try await cache.value(class: .detail, key: key) {
            try await base.getFeaturedDetails(for: item)
        }
    }

    func getPersonFilmography(tmdbId: Int) async throws -> [MediaPreview] {
        try await cache.value(class: .detail, key: "\(cachePrefix)|personFilmography|\(tmdbId)") {
            try await base.getPersonFilmography(tmdbId: tmdbId)
        }
    }

    func getGenres(type: MediaType) async throws -> [Genre] {
        try await cache.value(
            class: .genres,
            key: "\(cachePrefix)|genres|\(type.rawValue)"
        ) {
            try await base.getGenres(type: type)
        }
    }

    /// Must forward explicitly. The protocol's default returns an empty result, so an
    /// unforwarded member here would silently suppress the Detail rail for every
    /// wrapped provider — and TMDb is always wrapped inside the composite.
    func getRecommendations(tmdbId: Int, type: MediaType, page: Int) async throws -> MetadataSearchResult {
        try await cache.value(
            class: .browse,
            key: "\(cachePrefix)|recommendations|\(tmdbId)|\(type.rawValue)|\(page)"
        ) {
            try await base.getRecommendations(tmdbId: tmdbId, type: type, page: page)
        }
    }

    func getSeasons(tmdbId: Int) async throws -> [Season] {
        try await cache.value(
            class: .seasons,
            key: "\(cachePrefix)|seasonsTMDB|\(tmdbId)"
        ) {
            try await base.getSeasons(tmdbId: tmdbId)
        }
    }

    func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] {
        try await cache.value(
            class: .seasons,
            key: "\(cachePrefix)|episodesTMDB|\(tmdbId)|\(season)",
            refreshCachedValue: EpisodeCatalogReadPolicy.freshSeason == season
        ) {
            try await base.getEpisodes(tmdbId: tmdbId, season: season)
        }
    }

    func getSeasons(id: String, type: MediaType) async throws -> [Season] {
        try await cache.value(
            class: .seasons,
            key: "\(cachePrefix)|seasons|\(MetadataCacheKey.escaped(id))|\(type.rawValue)"
        ) {
            try await base.getSeasons(id: id, type: type)
        }
    }

    func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] {
        try await cache.value(
            class: .seasons,
            key: "\(cachePrefix)|episodes|\(MetadataCacheKey.escaped(id))|\(type.rawValue)|\(season)",
            refreshCachedValue: EpisodeCatalogReadPolicy.freshSeason == season
        ) {
            try await base.getEpisodes(id: id, type: type, season: season)
        }
    }

    func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds {
        try await cache.value(
            class: .externalIDs,
            key: "\(cachePrefix)|externalIds|\(tmdbId)|\(type.rawValue)"
        ) {
            try await base.getExternalIds(tmdbId: tmdbId, type: type)
        }
    }
}

/// Wraps a production `DetailMetadataProviding` with the shared response cache.
extension CachingDetailMetadataProvider: TitleTrailerProviding, EpisodeDetailFilling {
    func findByImdbId(_ imdbId: String, type: MediaType) async throws -> Int? {
        try await (base as? any TitleTrailerProviding)?.findByImdbId(imdbId, type: type)
    }

    func getTrailer(tmdbId: Int, type: MediaType) async throws -> TitleTrailer? {
        try await (base as? any TitleTrailerProviding)?.getTrailer(tmdbId: tmdbId, type: type)
    }

    func fillEpisodeDetails(_ episodes: [Episode], id: String, type: MediaType, season: Int) async -> [Episode] {
        await (base as? any EpisodeDetailFilling)?.fillEpisodeDetails(episodes, id: id, type: type, season: season)
            ?? episodes
    }
}

struct CachingDetailMetadataProvider: DetailMetadataProviding {
    private let base: any DetailMetadataProviding
    private let cache: MetadataResponseCache
    private let fingerprint: String
    private let namespace: MetadataCacheNamespace

    init(
        wrapping base: any DetailMetadataProviding,
        configuration: MetadataProviderConfiguration,
        namespace: MetadataCacheNamespace = .primary,
        cache: MetadataResponseCache = .shared
    ) {
        self.base = base
        self.cache = cache
        self.fingerprint = MetadataCacheKey.fingerprint(for: configuration)
        self.namespace = namespace
    }

    private var cachePrefix: String { "\(fingerprint)|\(namespace.rawValue)" }

    var detailLookupPreference: DetailMetadataLookupPreference { base.detailLookupPreference }

    func getDetail(id: String, type: MediaType) async throws -> MediaItem {
        try await cache.value(
            class: .detail,
            key: "\(cachePrefix)|detail|\(MetadataCacheKey.escaped(id))|\(type.rawValue)"
        ) {
            try await base.getDetail(id: id, type: type)
        }
    }

    func getRecommendations(tmdbId: Int, type: MediaType, page: Int) async throws -> MetadataSearchResult {
        try await cache.value(
            class: .browse,
            key: "\(cachePrefix)|recommendations|\(tmdbId)|\(type.rawValue)|\(page)"
        ) {
            try await base.getRecommendations(tmdbId: tmdbId, type: type, page: page)
        }
    }

    func getSeasons(id: String, type: MediaType) async throws -> [Season] {
        try await cache.value(
            class: .seasons,
            key: "\(cachePrefix)|seasons|\(MetadataCacheKey.escaped(id))|\(type.rawValue)"
        ) {
            try await base.getSeasons(id: id, type: type)
        }
    }

    func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] {
        try await cache.value(
            class: .seasons,
            key: "\(cachePrefix)|episodes|\(MetadataCacheKey.escaped(id))|\(type.rawValue)|\(season)",
            refreshCachedValue: EpisodeCatalogReadPolicy.freshSeason == season
        ) {
            try await base.getEpisodes(id: id, type: type, season: season)
        }
    }
}

enum MetadataCacheKey {
    /// Escapes the key delimiter in user-influenced components (search text,
    /// media ids, language/date filters) so crafted values can never collide
    /// two different requests onto one cache entry.
    static func escaped(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "%", with: "%25")
            .replacingOccurrences(of: "|", with: "%7C")
        guard escaped.utf8.count > 1_024 else { return escaped }
        let digest = SHA256.hash(data: Data(value.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        return "sha256:\(digest)"
    }

    /// Cache keys never embed raw API keys: configurations are partitioned by
    /// a stable SHA-256 digest, so distinct keys can never collide onto one
    /// partition and a key change naturally points lookups at fresh entries.
    static func fingerprint(for configuration: MetadataProviderConfiguration) -> String {
        let canonical = [
            "omdb", configuration.omdbApiKey ?? "-", configuration.omdbPlan.rawValue,
            "tmdb", configuration.tmdbApiKey ?? "-", configuration.tmdbPlan.rawValue,
            "locale", configuration.catalogLocale.language.rawValue, configuration.catalogLocale.region.rawValue,
        ].map { "\($0.count):\($0)" }.joined(separator: "|")
        let digest = SHA256.hash(data: Data(canonical.utf8))
        return digest.prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    static func component(for filters: DiscoverFilters) -> String {
        [
            filters.genreId.map(String.init) ?? "-",
            filters.year.map(String.init) ?? "-",
            filters.minRating.map { String($0) } ?? "-",
            filters.sortBy.rawValue,
            String(filters.page),
            escaped(filters.language ?? "-"),
            escaped(filters.releaseDateGte ?? "-"),
            escaped(filters.releaseDateLte ?? "-"),
            escaped(filters.originalLanguage ?? "-"),
            Array(Set(filters.genreIds)).sorted().map(String.init).joined(separator: ","),
            filters.minVotes.map(String.init) ?? "-",
            filters.maxRuntimeMinutes.map(String.init) ?? "-",
            String(filters.usesCatalogSemantics),
        ].joined(separator: "|")
    }
}
