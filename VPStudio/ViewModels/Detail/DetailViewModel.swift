import Foundation
import Observation
import os

enum DetailErrorPresentationPolicy {
    static func displayMessage(for error: Error) -> String {
        IndexerLogSanitizer.displayMessage(for: error)
    }

    static func transportMessage(for error: Error) -> String {
        displayMessage(for: error)
    }

    static func prefixedMessage(_ prefix: String, error: Error) -> String {
        "\(prefix): \(displayMessage(for: error))"
    }
}

struct DetailMetadataPage: Sendable {
    let item: MediaItem
    /// nil means the provider has a separate recommendations endpoint.
    let related: [MediaPreview]?
    var cast: [TitleCastMember] = []
}

protocol DetailMetadataProviding: Sendable {
    var detailLookupPreference: DetailMetadataLookupPreference { get }

    func getDetail(id: String, type: MediaType) async throws -> MediaItem
    func getDetailPage(id: String, type: MediaType) async throws -> DetailMetadataPage
    func getSeasons(id: String, type: MediaType) async throws -> [Season]
    func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode]
    /// Related titles for the Detail rail. Deliberately has no protocol-level default:
    /// a silent empty default here is how a wrapper suppresses the rail without anyone
    /// noticing, so every conformer must state its behavior.
    func getRecommendations(tmdbId: Int, type: MediaType, page: Int) async throws -> MetadataSearchResult
}

enum DetailMetadataLookupPreference: Sendable {
    case providerIDOrStableID
    case tmdbOrStableID
    case imdbOrTitle
    case omdbOrProviderID
}

enum DetailMetadataConfigurationPolicy {
    static let setupRequiredFeature = "Details"

    static func allowsRemoteDetailLookup(_ configuration: MetadataProviderConfiguration) -> Bool {
        configuration.isConfigured
    }
}

extension DetailMetadataProviding {
    var detailLookupPreference: DetailMetadataLookupPreference { .providerIDOrStableID }

    func getDetailPage(id: String, type: MediaType) async throws -> DetailMetadataPage {
        DetailMetadataPage(item: try await getDetail(id: id, type: type), related: nil)
    }
}

enum DetailMetadataLookupPolicy {
    /// A legacy TMDb identifier is trusted only when it is encoded in the
    /// provider-scoped id itself. A detached preview.tmdbId can be stale or
    /// injected and must not become an authoritative lookup alias.
    private static func explicitLegacyTMDBID(in id: String) -> Int? {
        guard IMDbIdentifierPolicy.appScopedID(in: id) == nil else { return nil }
        return MetadataProviderIdentifierPolicy.tmdbID(from: id)
    }

    static func detailID(
        for preview: MediaPreview,
        preference: DetailMetadataLookupPreference
    ) -> String {
        detailIDs(for: preview, preference: preference).first ?? preview.id
    }

    static func detailIDs(
        for preview: MediaPreview,
        preference: DetailMetadataLookupPreference
    ) -> [String] {
        var ids: [String] = []
        func append(_ candidate: String?) {
            guard let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !trimmed.isEmpty,
                  !ids.contains(trimmed) else {
                return
            }
            ids.append(trimmed)
        }

        let imdbID = IMDbIdentifierPolicy.appScopedID(in: preview.id)
        append(imdbID)
        switch preference {
        case .providerIDOrStableID:
            append(explicitLegacyTMDBID(in: preview.id).map(String.init))
            append(preview.id)
        case .tmdbOrStableID:
            append(explicitLegacyTMDBID(in: preview.id).map(String.init))
            append(preview.id)
        case .imdbOrTitle:
            if imdbID == nil {
                let title = preview.title.trimmingCharacters(in: .whitespacesAndNewlines)
                append(title.isEmpty ? preview.id : OMDbTitleLookupPolicy.lookupID(title: title, year: preview.year))
            }
        case .omdbOrProviderID:
            append(explicitLegacyTMDBID(in: preview.id).map(String.init))
            if imdbID == nil {
                let title = preview.title.trimmingCharacters(in: .whitespacesAndNewlines)
                append(title.isEmpty ? nil : OMDbTitleLookupPolicy.lookupID(title: title, year: preview.year))
            }
            append(preview.id)
        }
        return ids
    }

    static func episodeLookupID(
        for item: MediaItem,
        preference: DetailMetadataLookupPreference
    ) -> String {
        episodeLookupIDs(for: item, preference: preference).first ?? item.id
    }

    static func episodeLookupIDs(
        for item: MediaItem,
        preference: DetailMetadataLookupPreference
    ) -> [String] {
        var ids: [String] = []
        func append(_ candidate: String?) {
            guard let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !trimmed.isEmpty,
                  !ids.contains(trimmed) else {
                return
            }
            ids.append(trimmed)
        }

        switch preference {
        case .providerIDOrStableID:
            append(IMDbIdentifierPolicy.appScopedID(in: item.id))
            append(item.tmdbId.map { "tmdb-\($0)" })
            append(item.id)
        case .tmdbOrStableID:
            append(item.tmdbId.map { "tmdb-\($0)" })
            append(IMDbIdentifierPolicy.appScopedID(in: item.id))
            append(item.id)
        case .imdbOrTitle:
            let imdbID = IMDbIdentifierPolicy.appScopedID(in: item.id)
            append(imdbID)
            if imdbID == nil {
                let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
                append(title.isEmpty ? item.id : OMDbTitleLookupPolicy.lookupID(title: title, year: item.year))
            }
        case .omdbOrProviderID:
            let imdbID = IMDbIdentifierPolicy.appScopedID(in: item.id)
            append(imdbID)
            append(item.tmdbId.map { "tmdb-\($0)" })
            append(MetadataProviderIdentifierPolicy.tmdbID(from: item.id).map { "tmdb-\($0)" })
            if imdbID == nil {
                let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
                append(title.isEmpty ? nil : OMDbTitleLookupPolicy.lookupID(title: title, year: item.year))
            }
            append(item.id)
        }
        return ids
    }
}

enum DetailMediaIdentityPolicy {
    static func imdbID(mediaItem: MediaItem?, preview: MediaPreview?) -> String? {
        IMDbIdentifierPolicy.appScopedID(in: mediaItem?.id) ?? IMDbIdentifierPolicy.appScopedID(in: preview?.id)
    }

    static func canonicalMediaID(mediaItem: MediaItem?, preview: MediaPreview?) -> String? {
        let candidates: [(id: String?, type: MediaType?)] = [
            (mediaItem?.id, mediaItem?.type),
            (preview?.id, preview?.type),
        ]
        for candidate in candidates {
            if let imdbID = IMDbIdentifierPolicy.appScopedID(in: candidate.id),
               let mediaType = candidate.type {
                return omdbMediaID(imdbID: imdbID, type: mediaType)
            }
        }

        for candidate in candidates {
            guard let trimmed = candidate.id?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !trimmed.isEmpty else {
                continue
            }
            if let tmdbID = MetadataProviderIdentifierPolicy.tmdbID(from: trimmed) {
                return candidate.type.map { tmdbMediaID(tmdbID: tmdbID, type: $0) } ?? "tmdb-\(tmdbID)"
            }
        }

        if let mediaItem, let tmdbID = mediaItem.tmdbId {
            return tmdbMediaID(tmdbID: tmdbID, type: mediaItem.type)
        }

        for candidate in candidates {
            guard let trimmed = candidate.id?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !trimmed.isEmpty else {
                continue
            }
            return trimmed
        }

        return nil
    }

    /// Identity used for torrent-search context keys ("<id>-sXeY"). Prefers the
    /// bare IMDb id when one can be derived from the loaded item or the preview
    /// alias, then falls back to the raw (trimmed) id. Unlike `canonicalMediaID`,
    /// this never rewrites the id into the OMDb/TMDB-scoped persistence forms.
    static func searchContextMediaID(mediaItem: MediaItem?, preview: MediaPreview?) -> String? {
        if let imdbID = imdbID(mediaItem: mediaItem, preview: preview) {
            return imdbID
        }
        for id in [mediaItem?.id, preview?.id] {
            guard let trimmed = id?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !trimmed.isEmpty else {
                continue
            }
            return trimmed
        }
        return nil
    }

    /// Identity carried into a player session. Persistence rows use the
    /// OMDb-scoped canonical form so ratings, watch history, resume checkpoints,
    /// and sync all converge on the same media identity shape.
    static func playerSessionMediaID(mediaItem: MediaItem?, preview: MediaPreview?) -> String? {
        canonicalMediaID(mediaItem: mediaItem, preview: preview)
    }

    static func matchesSeriesPlaybackReturn(_ returnedID: String, currentID: String, series: MediaItem) -> Bool {
        guard series.type == .series else { return false }
        let id = returnedID.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowerID = id.lowercased()
        guard !id.isEmpty, !lowerID.hasPrefix("movie-"), !lowerID.hasPrefix("episode-") else { return false }
        if id == currentID { return true }
        if let imdb = IMDbIdentifierPolicy.appScopedID(in: id) {
            // These spellings share IMDb's global title identity.
            return imdb == (IMDbIdentifierPolicy.appScopedID(in: series.id)
                ?? IMDbIdentifierPolicy.appScopedID(in: currentID))
        }
        // TMDB movie and TV numbers overlap. Require the typed series ID
        // and a cross-reference from the loaded item, never its display name.
        guard lowerID.hasPrefix("series-tmdb-"),
              let returnedTMDb = MetadataProviderIdentifierPolicy.tmdbID(from: id) else { return false }
        let itemID = MetadataProviderIdentifierPolicy.tmdbID(from: series.id)
        if let itemID, let mapped = series.tmdbId, itemID != mapped { return false }
        return returnedTMDb == (series.tmdbId ?? itemID)
    }

    private static func omdbMediaID(imdbID: String, type: MediaType) -> String {
        "\(type.rawValue)-omdb-\(imdbID)"
    }

    private static func tmdbMediaID(tmdbID: Int, type: MediaType) -> String {
        "\(type.rawValue)-tmdb-\(tmdbID)"
    }

    static func mediaItemPreservingLegacyAliases(_ item: MediaItem, preview _: MediaPreview?) -> MediaItem {
        // Provider-returned aliases (including Composite's verified TMDb
        // mapping) are retained. Never graft an unverified preview alias onto
        // an OMDb response based only on mutable title/year similarity.
        item
    }

    static func isSameCatalogTitle(_ item: MediaItem, as preview: MediaPreview) -> Bool {
        guard item.type == preview.type else { return false }
        if let itemIMDb = IMDbIdentifierPolicy.appScopedID(in: item.id),
           let previewIMDb = IMDbIdentifierPolicy.appScopedID(in: preview.id) {
            return itemIMDb == previewIMDb
        }
        if item.id == preview.id, !item.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        let itemTMDb = item.tmdbId ?? MetadataProviderIdentifierPolicy.tmdbID(from: item.id)
        let previewTMDb = preview.tmdbId ?? MetadataProviderIdentifierPolicy.tmdbID(from: preview.id)
        return itemTMDb.map { $0 > 0 && $0 == previewTMDb } ?? false
    }

    static func cacheItemRetainingPreviewArtwork(_ item: MediaItem, preview: MediaPreview) -> MediaItem {
        guard isSameCatalogTitle(item, as: preview) else { return item }
        var cached = item
        if item.posterURL == nil, preview.posterURL != nil {
            cached.posterPath = preview.posterPath
        }
        if item.backdropURL == nil, preview.backdropURL != nil {
            cached.backdropPath = preview.backdropPath
        }
        return cached
    }

    static func identitiesAreCompatible(item: MediaItem, preview: MediaPreview) -> Bool {
        guard item.type == preview.type else { return false }

        let itemIMDbID = IMDbIdentifierPolicy.appScopedID(in: item.id)
        let previewIMDbID = IMDbIdentifierPolicy.appScopedID(in: preview.id)
        if let itemIMDbID, let previewIMDbID {
            return itemIMDbID == previewIMDbID
        }

        guard let itemYear = item.year,
              let previewYear = preview.year,
              itemYear == previewYear else { return false }
        let itemTitle = normalizedIdentityTitle(item.title)
        let previewTitle = normalizedIdentityTitle(preview.title)
        return !itemTitle.isEmpty && itemTitle == previewTitle
    }

    private static func normalizedIdentityTitle(_ title: String) -> String {
        title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
    }
}

enum DetailTaskTimeoutOutcome: Sendable, Equatable {
    case completed
    case timedOut
    case cancelled
}

private final class DetailTaskTimeoutGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<DetailTaskTimeoutOutcome, Never>?
    private var pendingOutcome: DetailTaskTimeoutOutcome?
    private var tasks: [Task<Void, Never>] = []

    func install(_ continuation: CheckedContinuation<DetailTaskTimeoutOutcome, Never>) {
        lock.lock()
        if let pendingOutcome {
            lock.unlock()
            continuation.resume(returning: pendingOutcome)
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    func setTasks(_ tasks: [Task<Void, Never>]) {
        lock.lock()
        if pendingOutcome != nil {
            lock.unlock()
            tasks.forEach { $0.cancel() }
            return
        }
        self.tasks = tasks
        lock.unlock()
    }

    func finish(_ outcome: DetailTaskTimeoutOutcome) {
        let continuation: CheckedContinuation<DetailTaskTimeoutOutcome, Never>?
        let tasks: [Task<Void, Never>]
        lock.lock()
        guard pendingOutcome == nil else {
            lock.unlock()
            return
        }
        pendingOutcome = outcome
        continuation = self.continuation
        self.continuation = nil
        tasks = self.tasks
        self.tasks.removeAll(keepingCapacity: false)
        lock.unlock()
        tasks.forEach { $0.cancel() }
        continuation?.resume(returning: outcome)
    }
}

enum DetailTaskTimeoutPolicy {
    static func wait(for task: Task<Void, Never>, timeout: Duration) async -> DetailTaskTimeoutOutcome {
        let gate = DetailTaskTimeoutGate()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                gate.install(continuation)
                let waiter = Task {
                    await task.value
                    gate.finish(.completed)
                }
                let timer = Task {
                    do {
                        try await Task.sleep(for: timeout)
                        gate.finish(.timedOut)
                    } catch {
                        // The winner cancels this losing timer.
                    }
                }
                gate.setTasks([waiter, timer])
            }
        } onCancel: {
            gate.finish(.cancelled)
        }
    }
}

enum DetailWatchStatusState: Equatable {
    case watched
    case inProgress
    case notWatched
    case selectionRequired

    var label: String {
        switch self {
        case .watched:
            return "Watched"
        case .inProgress:
            return "In Progress"
        case .notWatched:
            return "Not watched"
        case .selectionRequired:
            return "Select an episode"
        }
    }

    var toggleButtonTitle: String? {
        switch self {
        case .watched:
            return "Mark Unwatched"
        case .inProgress, .notWatched:
            return "Mark Watched"
        case .selectionRequired:
            return nil
        }
    }

    var isWatched: Bool {
        if case .watched = self {
            return true
        }
        return false
    }
}

struct DetailWatchProgressEdit: Sendable {
    enum Scope: Equatable, Sendable { case episode, season, series }

    let scope: Scope
    let markWatched: Bool
    let scopeTitle: String
    let seriesTitle: String
    let mediaID: String
    let detailRevision: UInt64
    let dataGeneration: UInt64
    let reviewedAt: Date
    let episodes: [Episode]

    var actionTitle: String { markWatched ? "Mark Watched" : "Clear Watched Marks" }
    var effect: String {
        if !markWatched { return "Only completed watch marks will be cleared. Unfinished episodes will keep their resume points." }
        return scope == .episode
            ? "This episode will be marked complete, replacing its current resume point. Any newer progress will be kept."
            : "Episodes not already watched will be marked complete, replacing their current resume points. Any newer progress will be kept."
    }
}

enum EpisodeWatchStateAliasPolicy {
    static func lookupKeys(for episode: Episode) -> [String] {
        var keys: [String] = []
        func append(_ key: String?) {
            guard let trimmed = key?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !trimmed.isEmpty,
                  !keys.contains(trimmed) else {
                return
            }
            keys.append(trimmed)
        }

        append(episode.id)
        append(TraktEpisodeIdentifierPolicy.canonicalID(from: episode.id))

        if episode.seasonNumber > 0, episode.episodeNumber > 0 {
            append(String(format: "s%02de%02d", episode.seasonNumber, episode.episodeNumber))
            append("s\(episode.seasonNumber)e\(episode.episodeNumber)")
        }

        return keys
    }

    static func watchHistory(
        for episode: Episode,
        in states: [String: WatchHistory]
    ) -> WatchHistory? {
        for key in lookupKeys(for: episode) {
            if let history = states[key] {
                return history
            }
        }
        return nil
    }
}

protocol DetailIndexerManaging: Sendable {
    func initialize() async throws
    func ensureInitialized() async throws
    func search(imdbId: String, type: MediaType, season: Int?, episode: Int?) async throws -> [TorrentResult]
    func searchByQuery(query: String, type: MediaType) async throws -> [TorrentResult]
    func searchSources(_ query: PlaybackSourceQuery, onBatch: PlaybackSourceBatchHandler?) async throws -> [TorrentResult]
}

extension DetailIndexerManaging {
    func ensureInitialized() async throws {
        try await initialize()
    }

    func searchSources(_ query: PlaybackSourceQuery, onBatch: PlaybackSourceBatchHandler?) async throws -> [TorrentResult] {
        try await ensureInitialized()
        let rows = try await query.lookup(
            byID: { try await search(imdbId: $0, type: query.type, season: query.season, episode: query.episode) },
            byTitle: { try await searchByQuery(query: $0, type: query.type) })
        try Task.checkCancellation()
        if !rows.isEmpty { await onBatch?(rows) }
        return rows
    }
}

protocol DetailDebridManaging: Sendable {
    func checkCacheAcrossServices(hashes: [String]) async throws -> [String: (CacheStatus, DebridServiceType)]
    func checkCacheAcrossServices(hashes: [String], onCachedBatch: PlaybackSourceCacheBatchHandler?) async throws -> PlaybackSourceCacheResults
    func resolveStream(
        hash: String,
        preferredService: DebridServiceType?,
        magnetURI: String?,
        seasonNumber: Int?,
        episodeNumber: Int?
    ) async throws -> StreamInfo
    func resolveInstantStream(
        hash: String,
        preferredService: DebridServiceType?,
        magnetURI: String?,
        seasonNumber: Int?,
        episodeNumber: Int?
    ) async throws -> StreamInfo
    func resolveInstantStream(
        hash: String, preferredService: DebridServiceType?, magnetURI: String?,
        seasonNumber: Int?, episodeNumber: Int?,
        preferringReadyFile: (@MainActor @Sendable (StreamInfo) -> Bool)?
    ) async throws -> StreamInfo
    func resolveConfirmedInstantStream(hash: String, service: DebridServiceType, magnetURI: String?,
        seasonNumber: Int?, episodeNumber: Int?) async throws -> StreamInfo
    func unrestrict(link: String, serviceType: DebridServiceType) async throws -> StreamInfo
    func cleanupRemoteTransfer(from context: StreamRecoveryContext) async
}

protocol DetailYAWFStreamProviding: Sendable {
    func searchServerSources(_ query: PlaybackSourceQuery, onBatch: PlaybackSourceBatchHandler?) async throws -> [TorrentResult]
    func search(
        imdbID: String,
        type: MediaType,
        season: Int?,
        episode: Int?,
        title: String?,
        year: Int?
    ) async throws -> [TorrentResult]
    func search(imdbID: String, type: MediaType, season: Int?, episode: Int?, title: String?, year: Int?,
        onBatch: PlaybackSourceBatchHandler?) async throws -> [TorrentResult]
    func resolveStream(
        infoHash: String,
        preferredService: DebridServiceType?,
        mediaID: String?,
        mediaType: MediaType?,
        seasonNumber: Int?,
        episodeNumber: Int?
    ) async throws -> StreamInfo
    func resolveReadyStream(infoHash: String, preferredService: DebridServiceType?, mediaID: String?,
        mediaType: MediaType?, seasonNumber: Int?, episodeNumber: Int?) async throws -> StreamInfo
}

extension DetailYAWFStreamProviding {
    func searchServerSources(_ query: PlaybackSourceQuery, onBatch: PlaybackSourceBatchHandler?) async throws -> [TorrentResult] {
        guard let imdbID = query.imdbID else { return [] }
        return try await search(imdbID: imdbID, type: query.type, season: query.season, episode: query.episode,
                                title: query.title, year: query.year, onBatch: onBatch)
    }

    func search(imdbID: String, type: MediaType, season: Int?, episode: Int?, title: String?, year: Int?,
        onBatch: PlaybackSourceBatchHandler?) async throws -> [TorrentResult] {
        let rows = try await search(imdbID: imdbID, type: type, season: season, episode: episode, title: title, year: year)
        try Task.checkCancellation()
        if !rows.isEmpty { await onBatch?(rows) }
        return rows
    }

    func resolveReadyStream(infoHash: String, preferredService: DebridServiceType?, mediaID: String?,
        mediaType: MediaType?, seasonNumber: Int?, episodeNumber: Int?) async throws -> StreamInfo {
        throw DebridError.fileNotReady("This server cannot open a ready source without waiting.")
    }
}

extension DetailDebridManaging {
    func checkCacheAcrossServices(
        hashes: [String], onCachedBatch: PlaybackSourceCacheBatchHandler?
    ) async throws -> PlaybackSourceCacheResults {
        try await checkCacheAcrossServices(hashes: hashes)
    }

    func resolveInstantStream(
        hash: String, preferredService: DebridServiceType?, magnetURI: String?,
        seasonNumber: Int?, episodeNumber: Int?
    ) async throws -> StreamInfo {
        throw DebridError.fileNotReady("This resolver cannot open a ready stream without waiting.")
    }

    func resolveInstantStream(
        hash: String, preferredService: DebridServiceType?, magnetURI: String?,
        seasonNumber: Int?, episodeNumber: Int?,
        preferringReadyFile: (@MainActor @Sendable (StreamInfo) -> Bool)?
    ) async throws -> StreamInfo {
        try await resolveInstantStream(hash: hash, preferredService: preferredService, magnetURI: magnetURI,
            seasonNumber: seasonNumber, episodeNumber: episodeNumber)
    }

    func unrestrict(link: String, serviceType: DebridServiceType) async throws -> StreamInfo {
        throw DebridError.networkError("Direct debrid link refresh is not supported.")
    }

    func resolveConfirmedInstantStream(hash: String, service: DebridServiceType, magnetURI: String?,
        seasonNumber: Int?, episodeNumber: Int?) async throws -> StreamInfo {
        throw DebridError.fileNotReady("This resolver cannot confirm a ready copy on one provider.")
    }

    func cleanupRemoteTransfer(from context: StreamRecoveryContext) async {}
}

protocol DetailDownloadManaging: Sendable {
    func enqueueDownload(stream: StreamInfo, mediaId: String, episodeId: String?, mediaTitle: String, mediaType: String, posterPath: String?, seasonNumber: Int?, episodeNumber: Int?, episodeTitle: String?) async throws -> DownloadTask
    func downloadStatuses(for taskIDs: Set<String>) async throws -> [String: DownloadStatus]
    /// Failed tasks Retry can't help (`DownloadRetryPolicy`), with their reason.
    func downloadRetryRefusals(for taskIDs: Set<String>) async throws -> [String: String]
}

extension DetailDownloadManaging {
    func downloadRetryRefusals(for taskIDs: Set<String>) async throws -> [String: String] { [:] }
}

extension TMDBService: DetailMetadataProviding {
    nonisolated var detailLookupPreference: DetailMetadataLookupPreference { .tmdbOrStableID }
}
extension OMDbService: DetailMetadataProviding {
    nonisolated var detailLookupPreference: DetailMetadataLookupPreference { .imdbOrTitle }
}
extension CompositeMetadataProvider: DetailMetadataProviding {
    nonisolated var detailLookupPreference: DetailMetadataLookupPreference { .omdbOrProviderID }
}
extension IndexerManager: DetailIndexerManaging {}
extension DebridManager: DetailDebridManaging {}
extension YAWFStreamClient: DetailYAWFStreamProviding {}
extension DownloadManager: DetailDownloadManaging {}

enum DetailRefreshRetentionPolicy {
    static func shouldPreserveExistingContent(
        currentMediaItem: MediaItem?,
        incomingPreview: MediaPreview
    ) -> Bool {
        guard let currentMediaItem else { return false }
        guard currentMediaItem.type == incomingPreview.type else { return false }

        if currentMediaItem.id == incomingPreview.id {
            return true
        }

        if let currentIMDbID = IMDbIdentifierPolicy.appScopedID(in: currentMediaItem.id),
           let incomingIMDbID = IMDbIdentifierPolicy.appScopedID(in: incomingPreview.id),
           currentIMDbID == incomingIMDbID {
            return true
        }

        if let currentTMDBId = currentMediaItem.tmdbId,
           let incomingTMDBId = incomingPreview.tmdbId,
           currentTMDBId == incomingTMDBId {
            return true
        }

        return false
    }
}

enum DetailSeriesCatalogBudgetError: LocalizedError, Sendable, Equatable {
    case tooManySeasons(limit: Int)
    case tooManyEpisodes(limit: Int)
    case tooManyRequests(limit: Int)

    var errorDescription: String? {
        switch self {
        case .tooManySeasons(let limit):
            return "Series catalog exceeds the safe limit of \(limit) seasons."
        case .tooManyEpisodes(let limit):
            return "Series catalog exceeds the safe limit of \(limit) episodes."
        case .tooManyRequests(let limit):
            return "Series catalog required more than \(limit) metadata requests."
        }
    }
}

enum DetailSeriesCatalogBudgetPolicy {
    static let maximumSeasons = 100
    static let maximumEpisodes = WatchHistoryBatchPolicy.maximumEpisodeCompletions
    static let maximumMetadataRequests = 256

    static func boundedSeasons(_ seasons: [Season]) throws -> [Season] {
        guard seasons.count <= maximumSeasons else {
            throw DetailSeriesCatalogBudgetError.tooManySeasons(limit: maximumSeasons)
        }

        var seenSeasonNumbers: Set<Int> = []
        return seasons
            .sorted(by: { $0.seasonNumber < $1.seasonNumber })
            .filter { seenSeasonNumbers.insert($0.seasonNumber).inserted }
    }

    static func validateEpisodeCount(_ count: Int) throws {
        guard count <= maximumEpisodes else {
            throw DetailSeriesCatalogBudgetError.tooManyEpisodes(limit: maximumEpisodes)
        }
    }
}

/// The root owns this slot, not the view model. Scrolling should not
/// invalidate every tab observing the navigation path.
@MainActor
final class DetailVersionWorkspace {
    nonisolated init() {}
    fileprivate struct Scope: Equatable {
        let mediaID: String
        let type: MediaType
        let episodeID: String?
        let season: Int?
        let episode: Int?
        let generation: UInt64
        let authority: PlaybackTrackingAuthority
    }

    fileprivate var owner: UUID?
    fileprivate var saved: (Scope, DetailVersionPosition)?
}

@Observable
@MainActor
final class DetailViewModel {
    private static let torrentResultBatchSize = 10
    private static let qaLogger = Logger(subsystem: "com.tgk30.VPStudio", category: "qa.detail")

    var mediaItem: MediaItem?
    var seasons: [Season] = []
    /// Related titles for the "More Like This" rail. Empty means the rail is hidden —
    /// no provider support, no matches, or a failed best-effort load.
    var relatedTitles: [MediaPreview] = []
    private(set) var includedCast: [TitleCastMember] = []
    private var ratingVisit: TitleRatingVisit?

    func titleRatingVisit(for configuration: MetadataProviderConfiguration) -> TitleRatingVisit? {
        guard let ratingVisit, !appState.isResettingAllData,
              currentMetadataConfiguration == configuration,
              mediaItem?.type == ratingVisit.target.type, mediaItem?.tmdbId == ratingVisit.target.tmdbID else { return nil }
        return ratingVisit
    }

    var episodes: [Episode] = []
    var selectedSeason: Int = 1 {
        didSet { if selectedSeason != oldValue { episodeGuideVisitID = UUID() } }
    }
    private(set) var episodeGuideVisitID = UUID()
    var selectedEpisode: Episode?
    var episodeRailRestorationID: String?
    private struct PrefetchedSeason {
        let episodes: [Episode]
        let lookupIDs: [String]
    }

    private typealias EpisodeCatalog = (lookupID: String, episodes: [Episode])

    private struct RetainedSeasonCatalog {
        let season: Int
        let mediaID: String
        let dataGeneration: UInt64
        let loadedAt: ContinuousClock.Instant
        let catalog: EpisodeCatalog
    }

    // Short-lived metadata only. Episode selection and watch progress are
    // always read for the new visit, never inherited from a retained rail.
    @ObservationIgnored private var retainedSeasonCatalogs: [RetainedSeasonCatalog] = []

    /// Retain the verified next season so the explicit Next action can switch
    /// without blanking the current selection or fetching the same catalog again.
    private var prefetchedNextSeason: PrefetchedSeason?
    private struct NextSeasonCatalogRead {
        let id = UUID()
        let mediaID: String
        let fromSeason: Int
        let nextSeason: Int
        let dataGeneration: UInt64
        var isChecking = true
    }
    private var nextSeasonCatalogRead: NextSeasonCatalogRead?
    @ObservationIgnored private var nextSeasonPrefetchTask: Task<Void, Never>?
    @ObservationIgnored private var guideSeasonLoad: (id: UUID, task: Task<Void, Never>)?
    private var seriesViewingPosition: SeriesViewingPosition?
    private(set) var unavailableEpisodeTarget: DetailEpisodeSelectionTarget?
    private(set) var manualEpisodeID: String?
    @ObservationIgnored private var seriesSelectionSaveTask: Task<Void, Never>?
    @MainActor private final class QueuedGuideChoice {
        let mediaID: String
        let scope: SeriesGuideScope
        let generation: UInt64
        var position: SeriesViewingPosition

        init(mediaID: String, scope: SeriesGuideScope, generation: UInt64, position: SeriesViewingPosition) {
            self.mediaID = mediaID
            self.scope = scope
            self.generation = generation
            self.position = position
        }
    }
    @ObservationIgnored private var queuedGuideChoice: QueuedGuideChoice?
    @ObservationIgnored private var guideContext: RelatedTitleNavigation.Context?
    @ObservationIgnored private var guideScope: SeriesGuideScope = .device
    enum SeriesReturnRecovery: Equatable {
        case checking
        case retryAvailable
        case retrying
    }
    private struct SeriesReturnRequest: Equatable {
        let id = UUID()
        let mediaID: String
        let detailGeneration: Int
        let dataGeneration: UInt64
        let selection: SeriesViewingPosition?
        let season: Int
        let episodeID: String?
    }
    @ObservationIgnored private var seriesReturnRequest: SeriesReturnRequest?
    private(set) var seriesReturnRecovery: SeriesReturnRecovery?
    private struct SeasonBookmarkRequest: Equatable {
        let id = UUID()
        let mediaID: String
        let season: Int
        let seasonGeneration: Int
        let dataGeneration: UInt64
        let selection: SeriesViewingPosition?
    }
    @ObservationIgnored private var seasonBookmarkRequest: SeasonBookmarkRequest?
    private(set) var seasonBookmarkRecovery: SeriesReturnRecovery?
    private(set) var seriesOpeningReadFailed = false
    enum MovieSavedPositionRecovery: Equatable {
        case checking
        case retryAvailable
    }
    private(set) var movieSavedPositionRecovery: MovieSavedPositionRecovery?
    private var movieWatchMarkMediaID: String?
    enum SavedEpisodeGuideIssue: Equatable {
        case unavailable
        case episodeMissing
    }
    private(set) var savedEpisodeGuideIssue: SavedEpisodeGuideIssue?
    struct SeasonGuideFailure: Equatable {
        let id = UUID()
        let season: Int
    }

    private struct FailedSeasonLoad {
        let mediaID: String?
        let season: Int
        let selection: SeriesViewingPosition?
        let restoration: SeriesViewingPosition?
        let restoresPreviousEpisode: Bool
        let dataGeneration: UInt64
        let guideFailure: SeasonGuideFailure?
        var requestedTarget: DetailEpisodeSelectionTarget? = nil
        var pendingVisit: SeriesViewingPosition? = nil
    }
    private var failedSeasonLoad: FailedSeasonLoad?
    let torrentSearch = TorrentSearchState()
    let debridResolver = DebridResolverState()
    let mediaLibrary = MediaLibraryState()
    private var libraryEdits: [UserLibraryEntry.ListType: LibraryMembershipIntent] = [:]
    var pendingLibraryMembership: Set<UserLibraryEntry.ListType> { Set(libraryEdits.keys) }
    private var pendingMark: (mediaID: String, episode: Episode?, marked: Bool, generation: UInt64)?
    private(set) var isUpdatingWatchProgress = false
    var viewState: ViewState = .idle
    var feedbackScaleMode: FeedbackScaleMode = .likeDislike
    var currentFeedbackValue: Double?
    var aiAnalysis: AIPersonalizedAnalysis?
    var isLoadingAIAnalysis = false
    var aiAnalysisError: String?
    private var aiAnalysisGeneration = 0
    private var sourceDownloads = DetailSourceDownloads()
    @ObservationIgnored private var visibleDownloadRequest: UUID?
    @ObservationIgnored private var lastFailedDownload: DownloadIntent?
    @ObservationIgnored private var downloadRefreshRevision: UInt64 = 0
    private var downloadedPrimaryIdentity: DetailPrimaryPlaybackIdentity?
    @ObservationIgnored private var downloadedPrimaryReadRevision: UInt64 = 0
    var episodeWatchStates: [String: WatchHistory] = [:]
    private var episodePlaybackStates: [String: WatchHistory] = [:]
    private struct GuideHistoryScope: Equatable {
        let visit: UUID
        let dataGeneration: UInt64
    }
    private var verifiedGuideHistory: GuideHistoryScope?
    @ObservationIgnored private var episodeHistoryReadRevision: UInt64 = 0

    var canFilterCompletedGuideEpisodes: Bool {
        !appState.isResettingAllData && verifiedGuideHistory == GuideHistoryScope(
            visit: episodeGuideVisitID, dataGeneration: appState.dataMutationGeneration)
    }

    // Backward-compatible mirrors for tests/callers that still bind old fields.
    var torrents: [TorrentResult] {
        get { torrentSearch.results }
        set { torrentSearch.setSearchResults(newValue, initialBatchSize: newValue.count) }
    }

    var streams: [StreamInfo] {
        get { debridResolver.streams }
        set { debridResolver.streams = newValue }
    }

    var didSearch: Bool {
        get { torrentSearch.didSearch }
        set { torrentSearch.didSearch = newValue }
    }

    var lastSearchEpisodeId: String? {
        get { torrentSearch.lastSearchEpisodeId }
        set { torrentSearch.lastSearchEpisodeId = newValue }
    }

    var lastSearchContextKey: String? {
        get { torrentSearch.lastSearchContextKey }
        set { torrentSearch.lastSearchContextKey = newValue }
    }

    var watchHistory: WatchHistory? {
        get { mediaLibrary.watchHistory }
        set { mediaLibrary.watchHistory = newValue }
    }

    var isInWatchlist: Bool {
        get { pendingMembership(.watchlist) ?? mediaLibrary.isInWatchlist }
        set { mediaLibrary.isInWatchlist = newValue }
    }

    var isInFavorites: Bool {
        get { pendingMembership(.favorites) ?? mediaLibrary.isInFavorites }
        set { mediaLibrary.isInFavorites = newValue }
    }

    var watchlistFolders: [LibraryFolder] {
        get { mediaLibrary.watchlistFolders }
        set { mediaLibrary.watchlistFolders = newValue }
    }

    var favoriteFolders: [LibraryFolder] {
        get { mediaLibrary.favoriteFolders }
        set { mediaLibrary.favoriteFolders = newValue }
    }

    var libraryStatusMessage: String? {
        get { mediaLibrary.statusMessage }
        set { mediaLibrary.statusMessage = newValue }
    }

    var error: AppError? {
        get {
            guard case .error(let appError) = viewState else { return nil }
            return appError
        }
        set {
            guard let newValue else {
                if case .error = viewState {
                    viewState = .idle
                }
                return
            }
            viewState = .error(newValue)
        }
    }

    var sourceSearchFailure: AppError? {
        guard let failure = lastSourceSearchFailure, failure.scope == currentTorrentSearchScope else { return nil }
        return failure.error
    }

    struct SourceLimitsFailure: Equatable {
        enum Action: Equatable { case check, retrySaving, useSaved }

        let id = UUID()
        let failedSaveRevision: UInt64?

        func offers(_ action: Action) -> Bool {
            failedSaveRevision == nil ? action == .check : action != .check
        }
    }

    var sourceLimitsFailure: SourceLimitsFailure? {
        guard let failure = lastSourceLimitsFailure, failure.scope == currentTorrentSearchScope else { return nil }
        return failure.presentation
    }

    var isLoadingDetail: Bool { isLoading(.detail) || isLoading(.seasonEpisodes) }
    var isLoadingTorrents: Bool { isLoading(.torrentSearch) }
    var isResolvingStream: Bool { isLoading(.streamResolution) || isLoading(.downloadQueue) }

    /// Non-special (season > 0) episode watch tally for the whole series. The total comes from
    /// season metadata so it's accurate even before every season's episodes are loaded; specials
    /// (season 0) are excluded per product spec.
    var seriesWatchTally: (watched: Int, total: Int) {
        let total = seasons.reduce(into: 0) { total, season in
            guard season.seasonNumber > 0, season.episodeCount > 0 else { return }
            let (sum, overflow) = total.addingReportingOverflow(season.episodeCount)
            total = overflow ? Int.max : sum
        }
        let watched = regularWatchedEpisodeCount()
        return (watched, total)
    }

    /// True when every aired regular episode of the series is watched (auto-derived from the
    /// ≥90% per-episode completion state — no manual marking required).
    var isSeriesFullyWatched: Bool {
        let tally = seriesWatchTally
        return tally.total > 0 && tally.watched >= tally.total
    }
    var currentFeedbackSummary: String? {
        guard let currentFeedbackValue else { return nil }
        return feedbackScaleMode.format(currentFeedbackValue)
    }
    var loadingPhase: LoadingPhase? {
        guard case .loading(let phase) = viewState else { return nil }
        return phase
    }

    private let appState: AppState
    var sourcePlaybackSettings: SettingsManager { appState.settingsManager }
    private let metadataProviderFactory: @Sendable (MetadataProviderConfiguration) -> any DetailMetadataProviding
    private let indexerManager: any DetailIndexerManaging
    private let debridManager: any DetailDebridManaging
    private let yawfStreamProvider: any DetailYAWFStreamProviding
    private let downloadManagerOverride: (any DetailDownloadManaging)?
    private var previewContext: MediaPreview?
    private var currentMetadataConfiguration = MetadataProviderConfiguration()
    /// The catalog the rest of this page reads, for lookups made by its views (trailers).
    var catalogProvider: any DetailMetadataProviding { metadataProviderFactory(currentMetadataConfiguration) }
    private let peopleCatalogFactory: @Sendable (MetadataProviderConfiguration) -> (any MetadataProvider)?
    /// Where the page's cast and credits come from. The app's own page uses the
    /// default catalog (on a test's session when one is given). A page built on
    /// an injected catalog uses that catalog if it can list people, otherwise
    /// shows no cast: it never builds a client of its own from the saved key.
    ///
    /// Kept for as long as the configuration is the same: the page asks on every
    /// redraw, and a new catalog each time makes its cast section redraw too.
    func peopleCatalog(for configuration: MetadataProviderConfiguration) -> (any MetadataProvider)? {
        if let kept = keptPeopleCatalog, kept.configuration == configuration { return kept.catalog }
        let catalog = peopleCatalogFactory(configuration)
        keptPeopleCatalog = (configuration, catalog)
        return catalog
    }
    @ObservationIgnored private var keptPeopleCatalog: (configuration: MetadataProviderConfiguration, catalog: (any MetadataProvider)?)?
    @ObservationIgnored private var episodeDetailTask: Task<Void, Never>?

    /// The guide is already on screen. With TMDB beside OMDb, empty stills,
    /// runtimes, synopses and dates fill in place when TMDB answers; if it is
    /// late or silent the rows stay as they are. Replaced rows are never touched.
    private func fillEpisodeDetails(_ catalog: EpisodeCatalog, type: MediaType, season: Int,
                                    service: any DetailMetadataProviding) {
        episodeDetailTask?.cancel()
        guard let filler = service as? any EpisodeDetailFilling,
              catalog.episodes.contains(where: MetadataEpisodeDetailPolicy.lacksDetails) else { return }
        let shown = catalog.episodes
        episodeDetailTask = Task { [weak self] in
            let filled = await filler.fillEpisodeDetails(shown, id: catalog.lookupID, type: type, season: season)
            guard let self, !Task.isCancelled, filled != shown, self.episodes == shown else { return }
            self.episodes = filled
            // TMDB may also add an episode OMDb does not list yet. Keep it when
            // the viewer returns to this season, and read its saved progress.
            let known = Set(shown.map(\.id))
            let added = filled.filter { !known.contains($0.id) }
            guard !added.isEmpty else { return }
            // The restored episode was missing only from the shorter list.
            if self.savedEpisodeGuideIssue == .episodeMissing, added.contains(where: { $0.id == self.selectedEpisode?.id }) {
                self.savedEpisodeGuideIssue = nil
            }
            self.retainSeasonCatalog((catalog.lookupID, filled), for: season)
            await self.loadPlaybackStates(forAdded: added)
        }
    }

    /// Adds progress for late rows only; anything the page already read stays.
    private func loadPlaybackStates(forAdded added: [Episode]) async {
        guard let mediaID = currentMediaIdentifier else { return }
        let visit = episodeGuideVisitID
        let generation = appState.dataMutationGeneration
        let saved = try? await appState.database.fetchEpisodePlaybackStates(
            mediaId: mediaID, episodeIDs: added.flatMap(EpisodeWatchStateAliasPolicy.lookupKeys(for:)), catalogEpisodes: added)
        guard let saved, !saved.isEmpty, !Task.isCancelled, visit == episodeGuideVisitID, currentMediaIdentifier == mediaID,
              generation == appState.dataMutationGeneration, !appState.isResettingAllData else { return }
        episodePlaybackStates.merge(saved) { current, _ in current }
    }
    private struct TorrentSearchScope: Equatable, Sendable {
        let contextKey: String
        let episodeID: String?
        let catalogOriginalTitle: String?
        let episodeAirYear: Int?
        let dataGeneration: UInt64
    }

    private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var torrentSearchWaiters: [UUID: AsyncStream<Void>.Continuation] = [:]
    private var activeTorrentSearchScope: TorrentSearchScope?
    private var publishedTorrentSearchScope: TorrentSearchScope?
    private var lastSourceSearchFailure: (scope: TorrentSearchScope, error: AppError)?
    private var lastSourceLimitsFailure: (scope: TorrentSearchScope, presentation: SourceLimitsFailure)?
    @ObservationIgnored private var sourceLimitsReadID: UUID?
    @ObservationIgnored private var sourceLimitsRecoveryID: UUID?
    @ObservationIgnored private var sourceDiscovery = DetailSourceDiscoveryBuffer() {
        didSet {
            // Observe queue membership, not the internal search buffer.
            if pendingSourceCacheKeys != sourceDiscovery.outstandingCacheKeys {
                pendingSourceCacheKeys = sourceDiscovery.outstandingCacheKeys
            }
        }
    }
    private var pendingSourceCacheKeys = Set<String>()
    @ObservationIgnored private var cacheEnrichmentProbes = PlaybackSourceCacheFlights()
    private var unverifiedSourceCacheKeys = Set<String>()
    private var cacheEnrichmentRevision: UInt64 = 0
    private var cacheReadinessWaiters: [UUID: AsyncStream<Void>.Continuation] = [:]
    private var recommendationsTask: Task<Void, Never>?
    private var detailLoadGeneration = 0
    private var seasonLoadGeneration = 0
    private var restoringSeasonGeneration: Int?
    var isRestoringSeasonSelection: Bool { restoringSeasonGeneration == seasonLoadGeneration }
    private var operationGeneration: UInt64 = 0
    private var libraryStateReadRevision: UInt64 = 0
    private var watchHistoryReadRevision: UInt64 = 0
    private var lastFailedPhase: LoadingPhase?

    /// The page alert's title for the failure it shows.
    var errorTitle: String { lastFailedPhase?.failureTitle ?? "Something Went Wrong" }
    private var lastFailedTorrent: TorrentResult?
    /// Versions whose files hold nothing for the selected episode (batch 51).
    /// Cleared with the title or episode; automatic Play skips them and their
    /// rows offer other versions instead of retrying.
    private(set) var versionsWithoutEpisodeFile: Set<TorrentResult.ID> = []

    func hasNoFileForSelectedEpisode(_ torrent: TorrentResult) -> Bool {
        versionsWithoutEpisodeFile.contains(torrent.id)
    }
    private var lastFailedPlaybackIntent: SourcePlaybackIntent?
    private var manualSourceResolutionRevision: UInt64 = 0
    private var readyLinkFailure: ReadyLinkFailure?

    var requiresFreshEpisodeSearch: Bool {
        guard mediaItem?.type == .series else { return false }
        guard torrentSearch.didSearch else { return false }
        guard let mediaID = currentSearchContextMediaID else { return false }
        let currentContext = searchContextKey(
            mediaID: mediaID,
            season: selectedSeason,
            episode: selectedEpisode?.episodeNumber
        )
        return currentContext != torrentSearch.lastSearchContextKey || selectedEpisode?.id != torrentSearch.lastSearchEpisodeId
    }

    var canLoadMoreTorrents: Bool { torrentSearch.canLoadMoreResults }
    private(set) var isCheckingSourceAvailability = false
    var unconfirmedSourceAvailabilityCount: Int { retryableSourceCacheKeys.count }
    var sourcePickerAvailability: (readiness: SourcePickerReadiness, unconfirmedCount: Int) {
        let count = unconfirmedSourceAvailabilityCount
        return (torrentSearch.pickerReadiness(pendingCacheKeys: pendingSourceCacheKeys, unconfirmedCount: count), count)
    }
    var isDiscoveringSources: Bool { activeTorrentSearchScope != nil || isCheckingSourceAvailability }
    var remainingTorrentCount: Int { torrentSearch.remainingResultCount }
    var nextTorrentBatchCount: Int { min(Self.torrentResultBatchSize, remainingTorrentCount) }
    private var currentMediaIdentifier: String? {
        DetailMediaIdentityPolicy.canonicalMediaID(mediaItem: mediaItem, preview: previewContext)
    }

    private var hasManualEpisodeAuthority: Bool {
        guard let mediaItem, currentMetadataConfiguration.yawfCatalog == nil else { return false }
        return ManualEpisodeFallbackPolicy.supports(mediaItem)
    }

    private var hasOfflineServer = false

    var offersPlaybackSources: Bool {
        guard NetworkModeState.shared.mode == .offline else { return true }
        guard hasOfflineServer, let item = mediaItem, manualEpisodeID == nil else { return false }
        return IMDbIdentifierPolicy.appScopedID(in: currentSearchContextMediaID ?? item.id) != nil
            || IMDbIdentifierPolicy.appScopedID(in: item.id) != nil
    }

    func refreshOfflineServer() async {
        guard NetworkModeState.shared.mode == .offline else {
            hasOfflineServer = false
            return
        }
        let settings = appState.settingsManager
        guard (try? await settings.getBool(key: SettingsKeys.yawfStreamEnabled)) == true,
              let address = try? await settings.getString(key: SettingsKeys.yawfStreamBaseURL),
              let allowsHTTP = try? await settings.getBool(key: SettingsKeys.yawfStreamAllowInsecureHTTP),
              let server = try? YAWFStreamURLPolicy.normalizedServerURL(address, allowsInsecureHTTP: allowsHTTP) else {
            hasOfflineServer = false
            return
        }
        guard !Task.isCancelled, NetworkModeState.shared.mode == .offline else { return }
        hasOfflineServer = NetworkModePolicy.allows(.yawfServer, mode: .offline, host: server.host())
    }

    private func allowsSource(_ torrent: TorrentResult) -> Bool {
        guard NetworkModeState.shared.mode == .offline else { return true }
        if let stream = immediateDirectStream(for: torrent) {
            return NetworkModePolicy.allowsPlayback(of: stream.streamURL, mode: .offline)
        }
        return hasOfflineServer && torrent.resolutionAuthority == .yawfStream
    }

    var offersManualEpisodeSearch: Bool {
        NetworkModeState.shared.mode != .offline && !seriesOpeningReadFailed && hasManualEpisodeAuthority && episodes.isEmpty && !isLoading(.detail)
            && !isLoading(.seasonEpisodes) && !appState.isResettingAllData
    }

    var manualEpisodeDefault: EpisodePlaybackCoordinate {
        let target = unavailableEpisodeTarget?.coordinate ?? previewContext.flatMap {
            DetailEpisodeSelectionTarget(preview: $0, cachedEpisode: nil).coordinate
        }
        let saved = mediaLibrary.watchHistory?.episodeId.flatMap(EpisodePlaybackCoordinate.init(episodeID:))
        if let selectedEpisode, let coordinate = EpisodePlaybackCoordinate(
            season: selectedEpisode.seasonNumber, episode: selectedEpisode.episodeNumber
        ) { return coordinate }
        if let target, seasons.isEmpty || target.season == selectedSeason { return target }
        if let saved, seasons.isEmpty || saved.season == selectedSeason { return saved }
        return EpisodePlaybackCoordinate(season: selectedSeason, episode: 1)
            ?? EpisodePlaybackCoordinate(season: 1, episode: 1)!
    }

    private var currentSearchContextMediaID: String? {
        DetailMediaIdentityPolicy.searchContextMediaID(mediaItem: mediaItem, preview: previewContext)
    }

    private var primaryPlaybackHistory: WatchHistory? {
        guard let mediaID = currentMediaIdentifier,
              let mediaType = mediaItem?.type ?? previewContext?.type else { return nil }
        if mediaType == .series {
            guard let selectedEpisode, let history = playbackHistory(for: selectedEpisode),
                  !history.isCompleted else { return nil }
            return history
        }
        let history = mediaLibrary.watchHistory
        guard let history, !history.isCompleted, history.episodeId == nil, history.mediaId == mediaID else { return nil }
        return history
    }

    var primaryPlaybackResumeTime: TimeInterval? {
        guard seriesReturnRecovery == nil, movieSavedPositionRecovery == nil else { return nil }
        return WatchProgressResumePolicy.resumeTime(for: primaryPlaybackHistory)
    }

    var primaryPlaybackIdentity: DetailPrimaryPlaybackIdentity? {
        guard !seriesOpeningReadFailed, seriesReturnRecovery == nil, movieSavedPositionRecovery == nil,
              let mediaID = currentMediaIdentifier, let type = mediaItem?.type else { return nil }
        let episodeID = type == .series ? selectedEpisode?.id : nil
        guard type != .series || episodeID != nil else { return nil }
        let history = primaryPlaybackHistory
        return DetailPrimaryPlaybackIdentity(mediaID: mediaID, type: type, episodeID: episodeID,
            checkpointID: history?.id, checkpointDate: history?.watchedAt, revision: operationGeneration)
    }

    var firstEpisodeForUnstartedSeries: Episode? {
        // One-tap Play may pick the first episode of a new series, but must
        // never disguise an unresolved saved or explicitly requested episode.
        guard mediaItem?.type == .series, selectedEpisode == nil, !seriesOpeningReadFailed,
              !isLoading(.seasonEpisodes), !isRestoringSeasonSelection, !appState.isSwitchingYAWFViewingProfile,
              seriesReturnRecovery == nil, seasonBookmarkRecovery == nil,
              unavailableEpisodeTarget == nil, seriesViewingPosition?.episodeNumber == nil,
              mediaLibrary.watchHistory.map({ $0.episodeId != nil && SeriesViewingPosition.hasPlaybackProgress($0) }) != true,
              let first = episodes.first(where: {
                  $0.seasonNumber == selectedSeason && !$0.id.isEmpty && $0.episodeNumber > 0
              }) else { return nil }
        let candidates = episodes.filter {
            $0.seasonNumber == selectedSeason && $0.episodeNumber == first.episodeNumber && !$0.id.isEmpty
        }
        return candidates.count == 1 ? first : nil
    }

    var nextPlaybackAction: DetailNextPlaybackAction? {
        nextEpisodeSuggestion?.playbackAction
    }

    var nextEpisodeSuggestion: DetailNextEpisodeSuggestion? {
        guard let item = mediaItem, item.type == .series,
              let selectedEpisode, selectedEpisode.seasonNumber == selectedSeason,
              currentWatchStatusState == .watched, let origin = primaryPlaybackIdentity else { return nil }
        switch DetailNextEpisodePolicy.browserResult(after: selectedEpisode,
            currentEpisodes: episodes, seasons: seasons, nextSeasonEpisodes: prefetchedNextSeason?.episodes ?? [],
            mediaIDs: successorSeriesIDs(for: item, mediaID: origin.mediaID)) {
        case .next(let next):
            return .play(.init(origin: origin, episode: next))
        case .checkSeason(let season):
            guard currentMetadataConfiguration.hasAnyProvider, !appState.isResettingAllData else { return nil }
            let read = nextSeasonCatalogRead.flatMap { read in
                read.mediaID == origin.mediaID && read.fromSeason == selectedSeason && read.nextSeason == season
                    && read.dataGeneration == appState.dataMutationGeneration ? read : nil
            }
            return .check(.init(origin: origin, nextSeason: season,
                state: read.map { $0.isChecking ? .checking : .retry } ?? .available, attemptID: read?.id))
        case nil:
            return nil
        }
    }

    @discardableResult
    func checkNextEpisodeCatalog(_ check: DetailNextEpisodeCatalogCheck) -> Bool {
        guard check.state != .checking, nextEpisodeSuggestion?.catalogCheck == check,
              let item = mediaItem, appState.activePlayerSession == nil,
              !Task.isCancelled, !appState.isResettingAllData else { return false }
        let service = metadataProviderFactory(currentMetadataConfiguration)
        let lookupIDs = DetailMetadataLookupPolicy.episodeLookupIDs(for: item, preference: service.detailLookupPreference)
        guard !lookupIDs.isEmpty else { return false }
        scheduleNextSeasonPrefetch(after: selectedSeason, lookupIDs: lookupIDs, service: service, forceRead: true)
        return true
    }

    private func successorSeriesIDs(for item: MediaItem, mediaID: String) -> Set<String> {
        var mediaIDs: Set<String> = [item.id, mediaID]
        if let tmdbID = item.tmdbId { mediaIDs.insert("series-tmdb-\(tmdbID)") }
        if let imdbID = IMDbIdentifierPolicy.appScopedID(in: mediaID)
            ?? IMDbIdentifierPolicy.appScopedID(in: item.id) {
            mediaIDs.formUnion([imdbID, "imdb-\(imdbID)", "omdb-\(imdbID)", "series-imdb-\(imdbID)"])
            if let canonical = IMDbIdentifierPolicy.canonicalMediaID(imdbID: imdbID, type: .series) {
                mediaIDs.insert(canonical)
            }
        }
        return mediaIDs
    }

    /// Read the new episode's checkpoint before committing the selection.
    /// A retarget, dismissal or reset during that read must not start playback.
    func prepareNextEpisodeForPlayback(_ action: DetailNextPlaybackAction) async throws -> DetailPrimaryPlaybackIdentity? {
        guard nextPlaybackAction == action, !Task.isCancelled, !appState.isResettingAllData else { return nil }
        let generation = appState.dataMutationGeneration
        let target = action.episode
        let adjacentSeason = target.seasonNumber == selectedSeason ? nil : prefetchedNextSeason
        let catalog = adjacentSeason?.episodes ?? episodes
        func ownsAction() -> Bool {
            nextPlaybackAction == action && !Task.isCancelled && !appState.isResettingAllData
                && generation == appState.dataMutationGeneration && appState.activePlayerSession == nil
        }
        guard ownsAction() else { return nil }
        try await appState.playbackCheckpointQueue.settleSubmittedWrites(
            for: .init(mediaID: action.origin.mediaID, episodeID: target.id), catalogEpisode: target, in: appState.database)
        guard ownsAction() else { return nil }
        let playback = try await appState.database.fetchEpisodePlaybackStates(mediaId: action.origin.mediaID,
            episodeIDs: catalog.flatMap(EpisodeWatchStateAliasPolicy.lookupKeys(for:)), catalogEpisodes: catalog)
        guard ownsAction() else { return nil }
        episodeHistoryReadRevision &+= 1
        episodePlaybackStates = playback
        if adjacentSeason != nil {
            selectedSeason = target.seasonNumber
            episodes = catalog
            prefetchedNextSeason = nil
        }
        selectEpisode(target)
        episodeRailRestorationID = target.id

        if let adjacentSeason {
            scheduleNextSeasonPrefetch(after: target.seasonNumber, lookupIDs: adjacentSeason.lookupIDs)
        }
        return primaryPlaybackIdentity
    }

    var hasDownloadedPrimaryCopy: Bool {
        downloadedPrimaryIdentity.map { $0 == primaryPlaybackIdentity } ?? false
    }

    func shouldAutoSearchPlaybackSources() async -> Bool {
        guard offersPlaybackSources else { return false }
        // A Resume tap will reacquire this exact link. Don't send a second,
        // broad catalog request just because this cut isn't a download.
        if WatchProgressResumePolicy.savedSource(for: primaryPlaybackHistory) == .directLink { return false }
        switch await primaryDownloadAdmission() {
        case .missing, .unsupported, .settingsUnavailable: return true
        case .playable, .libraryUnavailable, .superseded: return false
        }
    }

    private enum PrimaryDownloadAdmission: Sendable {
        case missing
        case playable(StreamInfo)
        case unsupported(PlayerPlaybackMode)
        case settingsUnavailable
        case libraryUnavailable
        case superseded
    }

    private func primaryDownloadAdmission() async -> PrimaryDownloadAdmission {
        guard let identity = primaryPlaybackIdentity else { return .superseded }
        let generation = appState.dataMutationGeneration
        let episode = identity.type == .series ? selectedEpisode : nil
        let history = primaryPlaybackHistory.flatMap { WatchProgressResumePolicy.resumeTime(for: $0) == nil ? nil : $0 }
        if WatchProgressResumePolicy.savedSource(for: history) == .directLink { return .missing }
        let fingerprint = history?.downloadedCopyFingerprint
        let savedContext = fingerprint == nil ? history.flatMap { record -> StreamRecoveryContext? in
            return record.savedPlaybackContext(type: identity.type,
                mediaIDs: [identity.mediaID, record.mediaId], cachedEpisode: episode)
        } : nil
        func stillSelected() -> Bool {
            !Task.isCancelled && primaryPlaybackIdentity == identity && appState.dataMutationGeneration == generation
                && !appState.isResettingAllData
        }
        let result: PlayerSessionRequest?
        do {
            result = try await appState.resolveDownloadedPlayback(mediaID: identity.mediaID, type: identity.type,
                episodeID: identity.episodeID, catalogEpisode: episode, savedContext: savedContext,
                savedCopyFingerprint: fingerprint, savedHistory: history)
        } catch is CancellationError {
            return .superseded
        } catch {
            return stillSelected() ? .libraryUnavailable : .superseded
        }
        guard stillSelected() else { return .superseded }
        guard let stream = result?.stream else { return .missing }
        #if os(visionOS)
        // A finished file is not necessarily playable by the saved engine.
        // Use the same admission check as the later embedded handoff.
        switch await EmbeddedPlaybackAdmission.confirm(stream: stream, ownsLaunch: stillSelected, readMode: {
            let raw = try await self.appState.settingsManager.getString(key: SettingsKeys.playerPlaybackMode)
            return PlayerPlaybackMode.resolved(raw)
        }) {
        case .allowed: break
        case .unsupported(let mode): return .unsupported(mode)
        case .sourceChanged: return .libraryUnavailable
        case .settingsUnavailable: return .settingsUnavailable
        // Downloads are local files, which Offline mode always allows.
        case .offline: return .libraryUnavailable
        case .superseded: return .superseded
        }
        #endif
        return .playable(stream)
    }

    /// Returns whether this read's own file check found a playable copy for
    /// the identity it started with, even when a newer read took over the
    /// badge. Only the newest read for the current identity updates the badge.
    @discardableResult
    func refreshDownloadedPrimaryCopy() async -> Bool {
        downloadedPrimaryReadRevision &+= 1
        let revision = downloadedPrimaryReadRevision
        let startingIdentity = primaryPlaybackIdentity
        let admission = await primaryDownloadAdmission()
        guard !Task.isCancelled else { return false }
        var playable = false
        if case .playable = admission { playable = true }
        guard revision == downloadedPrimaryReadRevision, primaryPlaybackIdentity == startingIdentity else { return playable }
        switch admission {
        case .playable: downloadedPrimaryIdentity = startingIdentity
        case .libraryUnavailable, .superseded: break
        case .missing, .unsupported, .settingsUnavailable: downloadedPrimaryIdentity = nil
        }
        return playable
    }

    var currentWatchStatusState: DetailWatchStatusState {
        guard let mediaType = mediaItem?.type ?? previewContext?.type else {
            return .notWatched
        }

        if mediaType == .series {
            guard let selectedEpisode else {
                return .selectionRequired
            }
            if primaryPlaybackResumeTime != nil { return .inProgress }
            return isEpisodeWatched(selectedEpisode) ? .watched : .notWatched
        }

        // Below, what a film is without a rewatch worth resuming: restarting a
        // watched film for a few seconds does not unwatch it, and the action
        // beside the status offers to clear that same mark.
        let settled: DetailWatchStatusState = hasMovieWatchMark ? .watched : .notWatched
        guard let watchHistory = mediaLibrary.watchHistory else {
            return settled
        }

        if watchHistory.isCompleted {
            return .watched
        }

        // The status agrees with the main button (journey J75): wherever Resume is offered the
        // film is in progress, and a start too short to resume (the button says Play) isn't.
        if WatchProgressResumePolicy.resumeTime(for: watchHistory) != nil {
            return .inProgress
        }
        if watchHistory.progressPercent > 0.02, watchHistory.progress >= WatchProgressResumePolicy.minimumResumeSeconds {
            return .inProgress
        }

        return settled
    }

    /// A finished viewing of this film is on record, whatever came after it.
    private var hasMovieWatchMark: Bool {
        movieWatchMarkMediaID != nil && movieWatchMarkMediaID == currentMediaIdentifier
    }

    // Display only: do not manufacture history, change Play Next routing,
    // or move a resume point while the database is still writing.
    func pendingWatchMark(for episode: Episode?) -> Bool? {
        guard let pendingMark, pendingMark.mediaID == currentMediaIdentifier,
              pendingMark.generation == appState.dataMutationGeneration,
              pendingMark.episode == episode else { return nil }
        return pendingMark.marked
    }

    var currentWatchMarkIsSet: Bool {
        if let mark = pendingWatchMark(for: mediaItem?.type == .series ? selectedEpisode : nil) { return mark }
        if (mediaItem?.type ?? previewContext?.type) == .series, let selectedEpisode {
            // Completion and an unfinished rewatch can coexist. An
            // "In Progress" label doesn't make the old mark disappear.
            return isEpisodeWatched(selectedEpisode)
        }
        return currentWatchStatusState.isWatched || hasMovieWatchMark
    }

    init(
        appState: AppState,
        metadataProviderFactory: (@Sendable (String) -> any DetailMetadataProviding)? = nil,
        metadataConfigurationProviderFactory: (@Sendable (MetadataProviderConfiguration) -> any DetailMetadataProviding)? = nil,
        indexerManager: (any DetailIndexerManaging)? = nil,
        debridManager: (any DetailDebridManaging)? = nil,
        yawfStreamProvider: (any DetailYAWFStreamProviding)? = nil,
        downloadManager: (any DetailDownloadManaging)? = nil,
        metadataSession: URLSession? = nil
    ) {
        self.appState = appState
        // `metadataSession` lets a test run the DEFAULT wiring over fixtures.
        let detailFactory: @Sendable (MetadataProviderConfiguration) -> any DetailMetadataProviding =
            metadataConfigurationProviderFactory ?? { configuration in
                Self.defaultDetailProvider(configuration: configuration, legacyFactory: metadataProviderFactory,
                                           session: metadataSession)
            }
        self.metadataProviderFactory = detailFactory
        if metadataConfigurationProviderFactory != nil || metadataProviderFactory != nil {
            self.peopleCatalogFactory = { detailFactory($0) as? any MetadataProvider }
        } else {
            self.peopleCatalogFactory = { configuration in
                CachingMetadataProvider(wrapping: MetadataProviderFactory.make(configuration: configuration, session: metadataSession),
                                        configuration: configuration)
            }
        }
        self.indexerManager = indexerManager ?? appState.indexerManager
        self.debridManager = debridManager ?? appState.debridManager
        self.yawfStreamProvider = yawfStreamProvider ?? appState.yawfStreamClient
        self.downloadManagerOverride = downloadManager
    }

    /// The title page's catalog when no factory is injected. A TMDB key alone
    /// gives a TMDB-backed page; OMDb-only and both keys are as before; no
    /// service is ever built with an empty OMDb key.
    nonisolated static func defaultDetailProvider(
        configuration: MetadataProviderConfiguration,
        legacyFactory: (@Sendable (String) -> any DetailMetadataProviding)? = nil,
        session: URLSession? = nil
    ) -> any DetailMetadataProviding {
        if let access = configuration.yawfCatalog { return YAWFCatalogProvider(access: access) }
        #if DEBUG && targetEnvironment(simulator)
        if let fixture = FunctionalSimulatorQA.detailMetadataProvider(configuration: configuration,
            hasInjectedLegacyFactory: legacyFactory != nil) { return fixture }
        #endif
        if let detailProvider = MetadataProviderFactory.makeDetail(configuration: configuration, session: session) {
            return CachingDetailMetadataProvider(wrapping: detailProvider, configuration: configuration)
        }
        if let omdbKey = configuration.omdbApiKey {
            return legacyFactory?(omdbKey) ?? CachingDetailMetadataProvider(
                wrapping: OMDbService(apiKey: omdbKey, includesPaidArtwork: configuration.omdbPlan.usesPaidResources,
                                      session: session),
                configuration: configuration
            )
        }
        return legacyFactory?("") ?? UnconfiguredDetailMetadataProvider()
    }

    func setPreviewContext(_ preview: MediaPreview) {
        previewContext = preview
    }

    func cancelInFlightWork() {
        ratingVisit = nil
        cancelInFlightWork(keepingNextSeasonPrefetch: false)
    }

    private func cancelInFlightWork(keepingNextSeasonPrefetch: Bool, keepingGuideSeasonLoad: Bool = false) {
        if !keepingGuideSeasonLoad {
            guideSeasonLoad?.task.cancel()
            guideSeasonLoad = nil
        }
        cancelSeriesPositionRecovery()
        cancelSeasonBookmarkRecovery()
        if visibleDownloadRequest != nil { finishLoadingIfNeeded(for: .downloadQueue) }
        visibleDownloadRequest = nil
        lastFailedDownload = nil
        operationGeneration &+= 1
        detailLoadGeneration &+= 1
        seasonLoadGeneration &+= 1
        cancelTorrentDiscovery(keepingPublishedCacheChecks: true)
        if !keepingNextSeasonPrefetch { cancelNextSeasonPrefetch() }
        recommendationsTask?.cancel()
        recommendationsTask = nil
    }

    func invalidateSourceChoices() {
        cancelTorrentDiscovery()
        publishedTorrentSearchScope = nil
        torrentSearch.invalidateForEpisodeChange()
        torrentSearch.didSearch = false
    }

    /// Related titles for the open item. Loaded off the critical path: the rail simply
    /// does not appear if the provider has no recommendations endpoint or the call
    /// fails, and it can never delay or fail the detail modal.
    private func loadRecommendations(
        for item: MediaItem,
        included: [MediaPreview]?,
        service: any DetailMetadataProviding,
        generation: Int
    ) {
        recommendationsTask?.cancel()
        guard let tmdbId = item.tmdbId else {
            relatedTitles = []
            return
        }

        let type = item.type
        let excludedID = item.id
        if let included {
            relatedTitles = included.filter { $0.id != excludedID && $0.tmdbId != tmdbId }
            return
        }
        recommendationsTask = Task { @MainActor [weak self] in
            let result = try? await service.getRecommendations(
                tmdbId: tmdbId,
                type: type,
                page: 1
            )
            guard
                !Task.isCancelled,
                let self,
                self.isCurrentDetailLoad(generation)
            else { return }
            // Never offer the title you are already looking at.
            self.relatedTitles = (result?.items ?? [])
                .filter { $0.id != excludedID && $0.tmdbId != tmdbId }
        }
    }

    private func loadFirstDetail(
        from lookupIDs: [String],
        type: MediaType,
        service: any DetailMetadataProviding
    ) async throws -> DetailMetadataPage {
        var firstError: Error?
        for lookupID in lookupIDs {
            do {
                return try await service.getDetailPage(id: lookupID, type: type)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if firstError == nil { firstError = error }
            }
        }
        throw firstError ?? MetadataProviderError.unsupportedIdentifier("missing-detail-id")
    }

    private func loadFirstSeasonCatalog(
        from lookupIDs: [String],
        type: MediaType,
        service: any DetailMetadataProviding
    ) async throws -> (lookupID: String, seasons: [Season]) {
        var firstError: Error?
        var firstEmptyCatalog: (lookupID: String, seasons: [Season])?
        for lookupID in lookupIDs {
            do {
                let loadedSeasons = try await service.getSeasons(id: lookupID, type: type)
                if !loadedSeasons.isEmpty {
                    return (lookupID, loadedSeasons)
                }
                if firstEmptyCatalog == nil {
                    firstEmptyCatalog = (lookupID, loadedSeasons)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if firstError == nil { firstError = error }
            }
        }
        if let firstEmptyCatalog { return firstEmptyCatalog }
        throw firstError ?? MetadataProviderError.unsupportedIdentifier("missing-season-lookup-id")
    }

    private func loadFirstEpisodeCatalog(
        from lookupIDs: [String],
        type: MediaType,
        season: Int,
        service: any DetailMetadataProviding,
        beforeRequest: () async throws -> Void = {}
    ) async throws -> EpisodeCatalog {
        var firstError: Error?
        var firstEmptyCatalog: (lookupID: String, episodes: [Episode])?
        for lookupID in lookupIDs {
            do {
                try Task.checkCancellation()
                try await beforeRequest()
                let loadedEpisodes = try await service.getEpisodes(id: lookupID, type: type, season: season)
                if !loadedEpisodes.isEmpty {
                    return (lookupID, loadedEpisodes)
                }
                if firstEmptyCatalog == nil {
                    firstEmptyCatalog = (lookupID, loadedEpisodes)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as DataMutationGateError {
                throw error
            } catch let error as DetailSeriesCatalogBudgetError {
                throw error
            } catch {
                if firstError == nil { firstError = error }
            }
        }
        if let firstEmptyCatalog { return firstEmptyCatalog }
        throw firstError ?? MetadataProviderError.unsupportedIdentifier("missing-episode-lookup-id")
    }

    private func retainedSeasonCatalog(for season: Int) -> EpisodeCatalog? {
        guard currentMetadataConfiguration.yawfCatalog == nil, let mediaID = currentMediaIdentifier,
              !appState.isResettingAllData else { return nil }
        let now = ContinuousClock.now
        let generation = appState.dataMutationGeneration
        return retainedSeasonCatalogs.first {
            $0.season == season && $0.mediaID == mediaID && $0.dataGeneration == generation
                && $0.loadedAt.duration(to: now) < .seconds(90)
        }?.catalog
    }

    private func retainSeasonCatalog(_ catalog: EpisodeCatalog, for season: Int) {
        // Hosted catalogs remain subject to the provider's authorization
        // check on every selection. Don't cache empty or inconsistent lists.
        guard currentMetadataConfiguration.yawfCatalog == nil, currentMetadataConfiguration.hasAnyProvider,
              let mediaID = currentMediaIdentifier, !appState.isResettingAllData, !Task.isCancelled,
              !catalog.episodes.isEmpty, catalog.episodes.count <= DetailSeriesCatalogBudgetPolicy.maximumEpisodes,
              catalog.episodes.allSatisfy({ $0.seasonNumber == season }),
              Set(catalog.episodes.map(\.id)).count == catalog.episodes.count else { return }
        let now = ContinuousClock.now
        let generation = appState.dataMutationGeneration
        retainedSeasonCatalogs.removeAll {
            $0.season == season || $0.mediaID != mediaID || $0.dataGeneration != generation
                || $0.loadedAt.duration(to: now) >= .seconds(90)
        }
        if retainedSeasonCatalogs.count == 3 { retainedSeasonCatalogs.removeFirst() }
        retainedSeasonCatalogs.append(.init(season: season, mediaID: mediaID, dataGeneration: generation,
                                            loadedAt: now, catalog: catalog))
    }

    private func prioritizedLookupIDs(_ preferredID: String, fallbackIDs: [String]) -> [String] {
        var ids = [preferredID]
        for id in fallbackIDs where !ids.contains(id) {
            ids.append(id)
        }
        return ids
    }

    func loadMoreTorrentResults() {
        _ = torrentSearch.revealMoreResults(batchSize: Self.torrentResultBatchSize)
    }

    func loadDetail(preview: MediaPreview, apiKey: String) async {
        await loadDetail(preview: preview, configuration: MetadataProviderConfiguration(omdbApiKey: apiKey))
    }

    func loadBrowserDetail(preview: MediaPreview, action: DetailInitialAction, origin: DetailBrowserOrigin?,
                           returningFromPlayback: Bool, configuration: MetadataProviderConfiguration) async {
        let context = action == .browseEpisodes && preview.type == .series && origin?.entryID == nil ? origin?.context : nil
        let visit = context.flatMap { appState.relatedTitleNavigation.guideBrowse(in: $0) }
        var restoringBrowse = false
        if let context, let visit, configuration.yawfCatalog == nil, visit.scope == .device {
            // The previous detail can disappear immediately after the tap. A
            // failed or guest-mode write must not expose an older bookmark.
            await visit.save.value
            if !Task.isCancelled, (try? await appState.settingsManager.getBool(key: SettingsKeys.guestModeEnabled)) == false,
               let saved = try? await appState.database.fetchSeriesViewingPosition(mediaId: visit.mediaID) {
                restoringBrowse = saved.updatedAt >= visit.updatedAt
            }
            guard !Task.isCancelled, !appState.isResettingAllData, !appState.isSwitchingYAWFViewingProfile,
                  appState.relatedTitleNavigation.context(for: context.scope) == context else { return }
        }
        guideContext = context
        let opening = DetailInitialActionPolicy.episodeGuideOpeningPreview(preview, action: action,
            returningFromPlayback: returningFromPlayback, restoringBrowse: restoringBrowse)
        let opensSources = action == .chooseSources || DetailInitialActionPolicy.isPlayOnOpen(action)
        await loadDetail(preview: opening, configuration: configuration, retryingOpeningCheckpoint: false,
                         guideVisit: visit, returningFromPlayback: returningFromPlayback,
                         profileGuide: opensSources ? .sourceRequest : .browse)
    }

    func loadDetail(preview: MediaPreview, configuration: MetadataProviderConfiguration) async {
        await loadDetail(preview: preview, configuration: configuration, retryingOpeningCheckpoint: false)
    }

    private enum ProfileGuideOpening { case browse, sourceRequest, withoutBookmark }

    private func loadDetail(preview: MediaPreview, configuration: MetadataProviderConfiguration,
                            retryingOpeningCheckpoint: Bool, guideVisit: RelatedTitleNavigation.GuideBrowse? = nil,
                            returningFromPlayback: Bool = false, profileGuide: ProfileGuideOpening = .browse) async {
        retainedSeasonCatalogs.removeAll()
        if currentMetadataConfiguration.yawfCatalog != configuration.yawfCatalog {
            includedCast = []
            relatedTitles = []
        }
        currentMetadataConfiguration = configuration
        guideScope = configuration.yawfCatalog == nil ? .device : .unavailable
        savedEpisodeGuideIssue = nil
        failedSeasonLoad = nil
        let requestedEpisode = DetailEpisodeSelectionTarget(preview: preview, cachedEpisode: nil)
        let canRetainSelection = !requestedEpisode.isExplicit || selectedEpisode.map {
            requestedEpisode.episode(in: [$0], season: selectedSeason) != nil
        } == true
        let isSameTitle = DetailRefreshRetentionPolicy.shouldPreserveExistingContent(
            currentMediaItem: mediaItem,
            incomingPreview: preview
        )
        let shouldPreserveExistingContent = isSameTitle && canRetainSelection

        cancelInFlightWork()
        previewContext = preview
        let detailGeneration = nextDetailLoadGeneration()
        let mutationGeneration = appState.dataMutationGeneration
        let database = appState.database
        let mutationGate = appState.dataMutationGate
        _ = nextSeasonLoadGeneration()
        beginLoading(.detail)
        seriesOpeningReadFailed = retryingOpeningCheckpoint
        movieSavedPositionRecovery = preview.type == .movie ? .checking : nil

        if !isSameTitle {
            // These projections are title-owned. Episode aliases such as
            // S01E01 are only unique after the series has been verified.
            mediaLibrary.watchHistory = nil
            movieWatchMarkMediaID = nil
            episodeWatchStates = [:]
        }
        if !shouldPreserveExistingContent {
            prepareForDetailLoad(preview: preview)
        }

        await refreshOfflineServer()
        guard !Task.isCancelled, isCurrentDetailLoad(detailGeneration),
              appState.dataMutationGeneration == mutationGeneration, !appState.isResettingAllData else { return }
        guard NetworkModeState.shared.mode != .offline || (configuration.yawfCatalog != nil && hasOfflineServer),
              DetailMetadataConfigurationPolicy.allowsRemoteDetailLookup(configuration) else {
            await loadCachedDetailWithoutCatalog(preview, detailGeneration: detailGeneration,
                                                 mutationGeneration: mutationGeneration)
            return
        }

        let service = metadataProviderFactory(configuration)
        var requestedEpisodeGuide = false
        var seriesCheckpoint: WatchHistory?
        var openingSeasonRead: (season: Int, target: DetailEpisodeSelectionTarget)?
        func ownsOpening() -> Bool {
            ownsSeriesOpening(detailGeneration: detailGeneration, dataGeneration: mutationGeneration)
                && appState.activePlayerSession == nil
        }

        do {
            let detailIDs = DetailMetadataLookupPolicy.detailIDs(
                for: preview,
                preference: service.detailLookupPreference
            )
            // The client shares the cold sign-in. Neither request depends on
            // the other; no bookmark can be used until both have completed.
            let checksViewer = preview.type == .series && profileGuide != .sourceRequest
            async let viewer = SeriesGuideScope.resolve(configuration.yawfCatalog, opensGuide: checksViewer)
            let page = try await loadFirstDetail(
                from: detailIDs,
                type: preview.type,
                service: service
            )
            guard isCurrentDetailLoad(detailGeneration) else { return }
            let item = DetailMediaIdentityPolicy.mediaItemPreservingLegacyAliases(
                page.item,
                preview: preview
            )
            // A sparse detail payload must not erase the card's artwork on
            // the next Library/History launch. Keep the real reply in memory
            // so the hero can still reuse the browse-size decoded artwork.
            let cachedItem = DetailMediaIdentityPolicy.cacheItemRetainingPreviewArtwork(item, preview: preview)
            do {
                try await mutationGate.withPermit(generation: mutationGeneration) {
                    try? await database.saveMediaItem(cachedItem)
                }
            } catch {
                return
            }
            guard isCurrentDetailLoad(detailGeneration) else { return }
            self.mediaItem = item
            includedCast = page.cast
            if let target = TitleRatingTarget(item: item, preview: preview, configuration: configuration) {
                ratingVisit = TitleRatingVisit(target: target)
            }
            loadRecommendations(for: item, included: page.related, service: service, generation: detailGeneration)

            // Detail hydration is the point where a canonical (IMDb-shaped) row
            // first persists a trusted tmdbId from external_ids. Converge any
            // pre-existing tmdb-shaped stub into it, off the UI-critical path and
            // fully error-isolated so it can never affect detail loading.
            if let foldTMDbID = item.tmdbId,
               IMDbIdentifierPolicy.appScopedID(in: item.id) != nil {
                let foldCanonicalID = item.id
                let foldType = item.type
                Task.detached(priority: .utility) {
                    _ = try? await database.foldTMDbStub(
                        intoCanonicalID: foldCanonicalID,
                        tmdbID: foldTMDbID,
                        type: foldType
                    )
                }
            }

            var requestedCatalogEpisode: Episode?
            var restoresProfileVisit = false
            if let mediaIdentifier = currentMediaIdentifier {
                if item.type == .series {
                    do {
                        let scope = await viewer
                        guard ownsSeriesOpening(detailGeneration: detailGeneration, dataGeneration: mutationGeneration) else { return }
                        guideScope = scope
                        if case .profile = scope, let guideVisit, guideVisit.scope == scope, guideVisit.mediaID == mediaIdentifier {
                            await guideVisit.save.value
                            guard ownsSeriesOpening(detailGeneration: detailGeneration, dataGeneration: mutationGeneration) else { return }
                            restoresProfileVisit = true
                        }
                        async let read = readSeriesNavigation(mediaID: mediaIdentifier,
                            includeDevicePlayback: scope == .device || returningFromPlayback || profileGuide == .sourceRequest,
                            restoreBookmark: profileGuide != .withoutBookmark)
                        async let requested = database.fetchCachedEpisode(mediaId: mediaIdentifier, episodeId: preview.episodeId)
                        let (navigation, requestedEpisode) = try await (read, requested)
                        guard ownsSeriesOpening(detailGeneration: detailGeneration, dataGeneration: mutationGeneration) else { return }
                        seriesCheckpoint = navigation.checkpoint
                        mediaLibrary.watchHistory = navigation.checkpoint
                        seriesViewingPosition = navigation.position
                        if restoresProfileVisit, let guideVisit {
                            restoresProfileVisit = navigation.position.map { $0.updatedAt >= guideVisit.updatedAt } == true
                        }
                        requestedCatalogEpisode = requestedEpisode
                    } catch {
                        showSeriesOpeningReadFailure(detailGeneration: detailGeneration, dataGeneration: mutationGeneration)
                        return
                    }
                }
            }

            // Load seasons for TV shows
            var prefetchAfterSeason: (lookupIDs: [String], season: Int)?
            var opensSeriesGuide = false
            if preview.type == .series {
                requestedEpisodeGuide = true
                let lookupIDs = DetailMetadataLookupPolicy.episodeLookupIDs(
                    for: item,
                    preference: service.detailLookupPreference
                )
                // Only a confirmed return has a known season before the new
                // list arrives. A joined sequel needs the parent's list first.
                let returningSeason = restoresProfileVisit && !returningFromPlayback
                    && service is YAWFCatalogProvider && item.tmdbId != YAWFEpisodeGuide.parentTMDB
                    && seriesViewingPosition?.updatedAt == guideVisit?.updatedAt
                    ? seriesViewingPosition?.seasonNumber : nil
                async let returningRows: EpisodeCatalog? = if let returningSeason {
                    try await loadFirstEpisodeCatalog(from: lookupIDs, type: item.type,
                        season: returningSeason, service: service)
                } else { nil }
                let loadedSeasonCatalog = try await loadFirstSeasonCatalog(
                    from: lookupIDs,
                    type: item.type,
                    service: service
                )
                guard isCurrentDetailLoad(detailGeneration) else { return }
                seasons = loadedSeasonCatalog.seasons
                let opening = DetailInitialActionPolicy.episodeGuideOpeningPreview(preview, action: .browseEpisodes,
                    returningFromPlayback: false, restoringBrowse: restoresProfileVisit)
                let target = DetailEpisodeSelectionTarget(preview: opening, cachedEpisode: requestedCatalogEpisode)
                opensSeriesGuide = !target.isExplicit
                let initialSeason = resolveInitialSeason(target: target)
                if QARuntimeOptions.isEnabled {
                    let summary = loadedSeasonCatalog.seasons.map { "s\($0.seasonNumber):\($0.episodeCount)eps" }.joined(separator: ",")
                    Self.qaLogger.info("QA-DETAIL seasons=[\(summary, privacy: .public)] initial=\(String(describing: initialSeason), privacy: .public)")
                }
                let savedSeason = target.isExplicit ? target.preferredSeason : seriesViewingPosition?.seasonNumber
                let restoredWithoutSeason: Bool
                if !target.requestsExactSeason, let savedSeason, (target.id != nil || seriesCheckpoint != nil),
                   !seasons.contains(where: { $0.seasonNumber == savedSeason }) {
                    restoredWithoutSeason = await restoreSavedEpisodeFromHistory(.episodeMissing,
                        preview: preview, ownsLoad: ownsOpening)
                    guard ownsSeriesOpening(detailGeneration: detailGeneration, dataGeneration: mutationGeneration) else { return }
                } else {
                    restoredWithoutSeason = false
                }
                if !restoredWithoutSeason, let initialSeason {
                    if guideScope == .device { selectedSeason = initialSeason }
                    prefetchedNextSeason = nil
                    let episodeLookupIDs = prioritizedLookupIDs(loadedSeasonCatalog.lookupID, fallbackIDs: lookupIDs)
                    openingSeasonRead = (initialSeason, target)
                    let loadedEpisodeCatalog: EpisodeCatalog
                    if returningSeason == initialSeason, loadedSeasonCatalog.lookupID == lookupIDs.first,
                       let fresh = try await returningRows {
                        loadedEpisodeCatalog = fresh
                    } else {
                        loadedEpisodeCatalog = try await loadFirstEpisodeCatalog(
                            from: episodeLookupIDs, type: item.type, season: initialSeason, service: service)
                    }
                    openingSeasonRead = nil
                    guard isCurrentDetailLoad(detailGeneration) else { return }
                    if case .profile = guideScope, !target.isExplicit, profileGuide == .browse,
                       let position = seriesViewingPosition {
                        // A season query fixes the season, not the episode.
                        // Even its within-season highlight belongs to a viewer.
                        let current = await SeriesGuideScope.resolve(configuration.yawfCatalog)
                        guard ownsOpening() else { return }
                        let stillAvailable = position.seasonNumber == initialSeason
                            ? position.episodeNumber == nil || position.episode(in: loadedEpisodeCatalog.episodes)?.id == position.episodeID
                            : target.requestsExactSeason
                        if current != guideScope || !stillAvailable {
                            await loadDetail(preview: preview, configuration: configuration,
                                retryingOpeningCheckpoint: false, profileGuide: .withoutBookmark)
                            return
                        }
                    }
                    if guideScope != .device { selectedSeason = initialSeason }
                    if appState.dataMutationGeneration == mutationGeneration {
                        retainSeasonCatalog(loadedEpisodeCatalog, for: initialSeason)
                    }
                    episodes = loadedEpisodeCatalog.episodes
                    fillEpisodeDetails(loadedEpisodeCatalog, type: item.type, season: initialSeason, service: service)
                    manualEpisodeID = nil
                    if QARuntimeOptions.isEnabled {
                        Self.qaLogger.info("QA-DETAIL episodes=\(loadedEpisodeCatalog.episodes.count, privacy: .public) forSeason=\(initialSeason, privacy: .public)")
                    }
                    selectedEpisode = resolveInitialEpisode(in: episodes, target: target)
                    episodeRailRestorationID = selectedEpisode?.id
                    if !target.requestsExactSeason, selectedEpisode == nil, (target.id != nil || seriesCheckpoint != nil) {
                        _ = await restoreSavedEpisodeFromHistory(.episodeMissing, preview: preview, ownsLoad: ownsOpening)
                        guard ownsSeriesOpening(detailGeneration: detailGeneration, dataGeneration: mutationGeneration) else { return }
                    }
                    // episodeWatchStates loaded via reloadLibraryState() -> refreshWatchHistoryState() below
                    prefetchAfterSeason = (
                        lookupIDs: prioritizedLookupIDs(loadedEpisodeCatalog.lookupID, fallbackIDs: lookupIDs),
                        season: initialSeason
                    )
                } else if !restoredWithoutSeason, target.isExplicit || target.requestsExactSeason {
                    if target.requestsExactSeason, let season = target.preferredSeason { selectedSeason = season }
                    episodes = []
                    selectedEpisode = nil
                    manualEpisodeID = nil
                    episodeRailRestorationID = nil
                }
                let missingSeason = target.requestsExactSeason && initialSeason == nil
                unavailableEpisodeTarget = (target.isExplicit && selectedEpisode == nil) || missingSeason ? target : nil
                guard await restoreManualCheckpointDuringDetailLoad(preview, history: seriesCheckpoint,
                    detailGeneration: detailGeneration, mutationGeneration: mutationGeneration) else { return }
            }

            async let libraryState: Void = reloadLibraryState()
            async let feedbackState: Void = refreshFeedbackState()
            _ = await (libraryState, feedbackState)
            guard isCurrentDetailLoad(detailGeneration) else { return }
            if opensSeriesGuide, selectedEpisode == nil, !episodes.isEmpty, let mediaID = currentMediaIdentifier,
               guideScope == .device || (profileGuide == .browse && seriesViewingPosition != nil) {
                let season = selectedSeason
                let revision = operationGeneration
                let generation = appState.dataMutationGeneration
                let bookmark: SeriesViewingPosition?
                do {
                    bookmark = try await database.fetchSeriesEpisodeSelection(mediaId: mediaID, season: season, scope: guideScope)
                } catch {
                    guard operationGeneration == revision, currentMediaIdentifier == mediaID, selectedSeason == season else { return }
                    showSeriesOpeningReadFailure(detailGeneration: detailGeneration, dataGeneration: generation)
                    return
                }
                guard !Task.isCancelled, isCurrentDetailLoad(detailGeneration),
                      operationGeneration == revision, currentMediaIdentifier == mediaID, selectedSeason == season,
                      generation == appState.dataMutationGeneration, !appState.isResettingAllData else { return }
                if selectedEpisode == nil, let episode = rememberedEpisode(in: season, bookmark: bookmark) {
                    applyEpisodeRestoration(episode)
                }
            }
            seriesOpeningReadFailed = false
            markLoaded()

            // Prefetch the next season's first episode AFTER the detail page is shown so the
            // opening flow (which loads the initial season here, not via loadSeason) can still
            // cross the season boundary at a finale. Best-effort and guarded by the detail-load
            // generation; runs only when the initial season is still the selected one.
            if let prefetchAfterSeason, let read = beginNextSeasonRead(after: prefetchAfterSeason.season) {
                await prefetchNextSeasonFirstEpisode(
                    read: read,
                    lookupIDs: prefetchAfterSeason.lookupIDs,
                    type: item.type,
                    service: service,
                    isStillCurrent: { [weak self] in
                        guard let self else { return false }
                        return self.isCurrentDetailLoad(detailGeneration)
                            && self.selectedSeason == prefetchAfterSeason.season
                    }
                )
            }
        } catch {
            guard isCurrentDetailLoad(detailGeneration) else { return }
            if Self.isTransientLocalCatalogFailure(error),
               await restoreSavedEpisodeFromHistory(.unavailable, preview: preview, ownsLoad: ownsOpening) {
                async let libraryState: Void = reloadLibraryState()
                async let feedbackState: Void = refreshFeedbackState()
                _ = await (libraryState, feedbackState)
                if ownsSeriesOpening(detailGeneration: detailGeneration, dataGeneration: mutationGeneration) { markLoaded() }
                return
            }
            guard ownsSeriesOpening(detailGeneration: detailGeneration, dataGeneration: mutationGeneration) else { return }
            seriesOpeningReadFailed = false
            // A saved position can name a season this catalog doesn't list. Reopen
            // that episode below instead of reporting a failed Season 1.
            let checkpointSeason = seriesCheckpoint == nil ? nil : seriesViewingPosition?.seasonNumber
            let resumesUnlistedSeason = openingSeasonRead?.target.isExplicit == false
                && checkpointSeason.map { saved in !seasons.contains { $0.seasonNumber == saved } } == true
            if let openingSeasonRead, !resumesUnlistedSeason, configuration.yawfCatalog == nil,
               Self.isTransientLocalCatalogFailure(error), (!shouldPreserveExistingContent || episodes.isEmpty),
               appState.activePlayerSession == nil {
                // We already have the title and season navigation. The one
                // failed episode read must not send the viewer back to Details.
                let season = openingSeasonRead.season
                let requested = openingSeasonRead.target.isExplicit ? openingSeasonRead.target : nil
                let restoration = requested == nil && seriesViewingPosition?.seasonNumber == season
                    ? seriesViewingPosition : nil
                episodes = []
                selectedEpisode = nil
                manualEpisodeID = nil
                episodeRailRestorationID = nil
                unavailableEpisodeTarget = nil
                clearEpisodePlaybackStates()
                invalidateSearchResultsForEpisodeChange()
                failedSeasonLoad = .init(mediaID: currentMediaIdentifier, season: season, selection: seriesViewingPosition,
                    restoration: restoration, restoresPreviousEpisode: requested == nil, dataGeneration: mutationGeneration,
                    guideFailure: SeasonGuideFailure(season: season), requestedTarget: requested)
                async let libraryState: Void = reloadLibraryState()
                async let feedbackState: Void = refreshFeedbackState()
                _ = await (libraryState, feedbackState)
                if ownsOpening() { markLoaded() }
                return
            }
            if error is YAWFCatalogError { prepareForDetailLoad(preview: preview) }
            if QARuntimeOptions.isEnabled {
                let redactedError = DetailErrorPresentationPolicy.displayMessage(for: error)
                Self.qaLogger.info("QA-DETAIL loadDetail error=\(redactedError, privacy: .public)")
            }
            let recoveredWithoutGuide = requestedEpisodeGuide && hasManualEpisodeAuthority && episodes.isEmpty
                && !(error is CancellationError)
            if recoveredWithoutGuide {
                guard await restoreManualCheckpointDuringDetailLoad(preview, history: seriesCheckpoint,
                    detailGeneration: detailGeneration, mutationGeneration: mutationGeneration) else { return }
            } else {
                setError(error, fallback: .network(.transport(DetailErrorPresentationPolicy.transportMessage(for: error))))
            }
            async let libraryState: Void = reloadLibraryState()
            async let feedbackState: Void = refreshFeedbackState()
            _ = await (libraryState, feedbackState)
            if recoveredWithoutGuide, !Task.isCancelled, isCurrentDetailLoad(detailGeneration),
               appState.dataMutationGeneration == mutationGeneration, !appState.isResettingAllData {
                markLoaded()
            }
        }
    }

    private func manualCheckpointEpisode(for preview: MediaPreview, mediaID: String,
                                         position: SeriesViewingPosition?, history: WatchHistory?) async -> Episode? {
        let target = DetailEpisodeSelectionTarget(preview: preview, cachedEpisode: nil)
        guard !target.requestsExactSeason else { return nil }
        if target.isExplicit {
            guard let coordinate = target.coordinate,
                  preview.seasonNumber.map({ $0 == coordinate.season }) ?? true,
                  preview.episodeNumber.map({ $0 == coordinate.episode }) ?? true else { return nil }
            let requested = ManualEpisodeFallbackPolicy.episode(mediaID: mediaID, coordinate: coordinate)
            guard target.id == nil || target.id == requested.id else { return nil }
            let exact = if history?.episodeId == requested.id { history }
                else { try? await appState.database.fetchWatchHistory(mediaId: mediaID, episodeId: requested.id) }
            return ManualEpisodeFallbackPolicy.checkpointEpisode(exact, mediaID: mediaID)
        }
        guard let episode = ManualEpisodeFallbackPolicy.checkpointEpisode(history, mediaID: mediaID),
              position?.episodeID == episode.id, position?.seasonNumber == episode.seasonNumber,
              position?.episodeNumber == episode.episodeNumber else { return nil }
        return episode
    }

    private func restoreManualCheckpointDuringDetailLoad(_ preview: MediaPreview, history: WatchHistory?,
                                                         detailGeneration: Int, mutationGeneration: UInt64) async -> Bool {
        func ownsLoad() -> Bool {
            !Task.isCancelled && isCurrentDetailLoad(detailGeneration)
                && appState.dataMutationGeneration == mutationGeneration && !appState.isResettingAllData
        }
        guard ownsLoad() else { return false }
        guard selectedEpisode == nil, episodes.isEmpty, hasManualEpisodeAuthority,
              let mediaID = currentMediaIdentifier else { return true }
        let restored = await manualCheckpointEpisode(for: preview, mediaID: mediaID,
            position: seriesViewingPosition, history: history)
        guard ownsLoad(), currentMediaIdentifier == mediaID else { return false }
        if let restored { applyManualEpisode(restored) }
        return true
    }

    private func loadCachedDetailWithoutCatalog(_ preview: MediaPreview, detailGeneration: Int,
                                                mutationGeneration: UInt64) async {
        func ownsLoad() -> Bool {
            !Task.isCancelled && isCurrentDetailLoad(detailGeneration)
                && appState.dataMutationGeneration == mutationGeneration && !appState.isResettingAllData
        }

        // An absent configuration can also mean a connected catalog failed
        // its profile/session check. Local metadata must not mask that.
        let serverEnabled = try? await appState.settingsManager.getBool(key: SettingsKeys.yawfStreamEnabled)
        guard ownsLoad() else { return }
        let database = appState.database
        let cached = serverEnabled == false ? try? await database.fetchMediaItemResolvingAliases(id: preview.id) : nil
        guard ownsLoad() else { return }
        prepareForDetailLoad(preview: preview)
        guard let item = cached, item.type == preview.type,
              item.type == .movie || ManualEpisodeFallbackPolicy.supports(item) else {
            seriesOpeningReadFailed = false
            error = NetworkModeState.shared.mode == .offline
                ? .unknown("This title isn’t available in Offline mode. Open Downloads to play a saved file.")
                : .metadataSetupRequired(feature: DetailMetadataConfigurationPolicy.setupRequiredFeature)
            return
        }
        mediaItem = item
        if item.type == .series,
           let mediaID = DetailMediaIdentityPolicy.canonicalMediaID(mediaItem: item, preview: preview) {
            let navigation: SeriesNavigation
            let requestedEpisode: Episode?
            do {
                async let read = readSeriesNavigation(mediaID: mediaID)
                async let requested = database.fetchCachedEpisode(mediaId: mediaID, episodeId: preview.episodeId)
                (navigation, requestedEpisode) = try await (read, requested)
            } catch {
                showSeriesOpeningReadFailure(detailGeneration: detailGeneration, dataGeneration: mutationGeneration)
                return
            }
            let position = navigation.position
            let target = DetailEpisodeSelectionTarget(preview: preview, cachedEpisode: requestedEpisode)
            let restored: Episode?
            do {
                if target.isExplicit {
                    let candidate: Episode?
                    if let requestedEpisode {
                        candidate = requestedEpisode
                    } else if let coordinate = target.coordinate,
                              target.id == nil || target.id.flatMap(EpisodePlaybackCoordinate.init(episodeID:)) == coordinate {
                        candidate = try await database.fetchEpisodes(mediaId: mediaID, season: coordinate.season)
                            .first { $0.episodeNumber == coordinate.episode }
                    } else {
                        candidate = nil
                    }
                    restored = candidate.flatMap { episode in
                        guard preview.seasonNumber.map({ $0 == episode.seasonNumber }) ?? true,
                              preview.episodeNumber.map({ $0 == episode.episodeNumber }) ?? true else { return nil }
                        return target.episode(in: [episode], season: episode.seasonNumber)
                    }
                } else if let position, !target.requestsExactSeason || position.seasonNumber == target.preferredSeason,
                          let episodeID = position.episodeID {
                    let candidate = try await database.fetchCachedEpisode(mediaId: mediaID, episodeId: episodeID)
                    restored = candidate.flatMap {
                        $0.seasonNumber == position.seasonNumber && $0.episodeNumber == position.episodeNumber ? $0 : nil
                    }
                } else {
                    restored = nil
                }
            } catch {
                showSeriesOpeningReadFailure(detailGeneration: detailGeneration, dataGeneration: mutationGeneration)
                return
            }
            let manual: Episode? = if restored == nil {
                await manualCheckpointEpisode(for: preview, mediaID: mediaID,
                                              position: position, history: navigation.checkpoint)
            } else { nil }
            guard ownsLoad() else { return }
            seriesViewingPosition = position
            selectedSeason = restored?.seasonNumber ?? target.preferredSeason ?? position?.seasonNumber ?? selectedSeason
            selectedEpisode = restored
            unavailableEpisodeTarget = (target.isExplicit || target.requestsExactSeason) && restored == nil ? target : nil
            if let manual { applyManualEpisode(manual) }
        }
        async let libraryState: Void = reloadLibraryState()
        async let feedbackState: Void = refreshFeedbackState()
        _ = await (libraryState, feedbackState)
        guard ownsLoad() else { return }
        seriesOpeningReadFailed = false
        markLoaded()
    }

    private struct SeriesNavigation: Sendable {
        let checkpoint: WatchHistory?
        let position: SeriesViewingPosition?
        let catalogEpisode: Episode?
    }

    /// The watch and browse rows must both be readable before either can win.
    private func readSeriesNavigation(mediaID: String, includeDevicePlayback: Bool = true,
                                      restoreBookmark: Bool = true) async throws -> SeriesNavigation {
        let database = appState.database
        let scope = guideScope
        if !includeDevicePlayback {
            let saved = restoreBookmark ? try await database.fetchSeriesViewingPosition(mediaId: mediaID, scope: scope) : nil
            return SeriesNavigation(checkpoint: nil, position: saved, catalogEpisode: nil)
        }
        async let history = database.fetchSeriesNavigationCheckpoint(mediaID: mediaID)
        async let selection = database.fetchSeriesViewingPosition(mediaId: mediaID, scope: scope)
        let (checkpoint, saved) = try await (history, selection)
        let episode = try await database.fetchCachedEpisode(mediaId: mediaID, episodeId: checkpoint?.episodeId)
        return SeriesNavigation(checkpoint: checkpoint,
            position: SeriesViewingPosition.latest(saved: saved, history: checkpoint, catalogEpisode: episode),
            catalogEpisode: episode)
    }

    private func restoreSavedEpisodeFromHistory(
        _ issue: SavedEpisodeGuideIssue, preview: MediaPreview,
        expectedPosition: SeriesViewingPosition? = nil, ownsLoad: () -> Bool
    ) async -> Bool {
        guard preview.type == .series,
              currentMetadataConfiguration.hasAnyProvider, currentMetadataConfiguration.yawfCatalog == nil, ownsLoad(),
              (try? await appState.settingsManager.getBool(key: SettingsKeys.yawfStreamEnabled)) == false, ownsLoad() else {
            return false
        }
        do {
            let database = appState.database
            guard let item = try await database.fetchMediaItemResolvingAliases(id: preview.id),
                  item.type == .series, ManualEpisodeFallbackPolicy.supports(item), ownsLoad(),
                  let mediaID = DetailMediaIdentityPolicy.canonicalMediaID(mediaItem: item, preview: preview) else { return false }
            let navigation = try await readSeriesNavigation(mediaID: mediaID)
            guard ownsLoad() else { return false }
            let episode: Episode
            let checkpoint: WatchHistory
            if expectedPosition == nil, let requestedID = preview.episodeId {
                // History can open an earlier episode without making it the
                // series' latest choice. A coordinate alone doesn't prove it.
                guard let cached = try await database.fetchCachedEpisode(mediaId: mediaID, episodeId: requestedID),
                      ownsLoad(),
                      let coordinate = EpisodePlaybackCoordinate(season: cached.seasonNumber, episode: cached.episodeNumber),
                      preview.seasonNumber.map({ $0 == coordinate.season }) ?? true,
                      preview.episodeNumber.map({ $0 == coordinate.episode }) ?? true else { return false }
                let target = DetailEpisodeSelectionTarget(preview: preview, cachedEpisode: cached)
                guard target.id == cached.id, target.coordinate == coordinate,
                      let exact = try await database.fetchWatchHistory(mediaId: mediaID, episodeId: cached.id),
                      SeriesViewingPosition.hasPlaybackProgress(exact), ownsLoad() else { return false }
                episode = cached
                checkpoint = exact
            } else {
                guard let position = navigation.position, let latest = navigation.checkpoint,
                      let cached = navigation.catalogEpisode, latest.episodeId == cached.id,
                      position.episodeID == cached.id, position.updatedAt == latest.watchedAt,
                      position.seasonNumber == cached.seasonNumber, position.episodeNumber == cached.episodeNumber else { return false }
                if let expectedPosition {
                    guard expectedPosition == position else { return false }
                } else {
                    let target = DetailEpisodeSelectionTarget(preview: preview, cachedEpisode: cached)
                    guard preview.seasonNumber.map({ $0 == cached.seasonNumber }) ?? true,
                          !target.isExplicit || target.episode(in: [cached], season: cached.seasonNumber) == cached
                          else { return false }
                }
                episode = cached
                checkpoint = latest
            }
            // Keep actual guide rows if only this episode is absent. A watched
            // row is not a season listing, and old-season rows cannot follow it.
            if issue == .unavailable {
                mediaItem = item
                seasons = []
                episodes = []
            } else {
                guard currentMediaIdentifier == mediaID else { return false }
                if selectedSeason != episode.seasonNumber || !seasons.contains(where: { $0.seasonNumber == episode.seasonNumber }) {
                    episodes = []
                } else if episodes.contains(where: { $0.id == episode.id }) {
                    return false
                }
            }
            mediaLibrary.watchHistory = navigation.checkpoint
            seriesViewingPosition = navigation.position
            selectedSeason = episode.seasonNumber
            cancelNextSeasonPrefetch()
            prefetchedNextSeason = nil
            manualEpisodeID = nil
            unavailableEpisodeTarget = nil
            seriesOpeningReadFailed = false
            savedEpisodeGuideIssue = issue
            clearEpisodePlaybackStates()
            episodePlaybackStates[episode.id] = checkpoint
            applyEpisodeRestoration(episode)
            return true
        } catch {
            return false
        }
    }

    private static func isTransientLocalCatalogFailure(_ error: Error) -> Bool {
        if let urlError = error as? URLError {
            return [.notConnectedToInternet, .timedOut, .networkConnectionLost, .cannotConnectToHost,
                    .cannotFindHost, .dnsLookupFailed].contains(urlError.code)
        }
        if case .httpError(let status, _)? = error as? OMDbError { return status == 429 || (500...599).contains(status) }
        switch error as? TMDBError {
        case .rateLimited: return true
        case .httpError(let status, _): return status == 429 || (500...599).contains(status)
        default: return false
        }
    }

    func refreshSavedEpisodeGuide() async {
        guard savedEpisodeGuideIssue != nil, !isLoadingDetail, !Task.isCancelled,
              appState.activePlayerSession == nil, let episode = selectedEpisode,
              var preview = previewContext else { return }
        // Refresh the recovered episode, not the route that originally
        // opened Details before Up Next moved into another season.
        preview.episodeId = episode.id
        preview.seasonNumber = episode.seasonNumber
        preview.episodeNumber = episode.episodeNumber
        await loadDetail(preview: preview, configuration: currentMetadataConfiguration)
    }

    private func ownsSeriesOpening(detailGeneration: Int, dataGeneration: UInt64) -> Bool {
        !Task.isCancelled && isCurrentDetailLoad(detailGeneration)
            && appState.dataMutationGeneration == dataGeneration && !appState.isResettingAllData
    }

    private func showSeriesOpeningReadFailure(detailGeneration: Int, dataGeneration: UInt64) {
        guard ownsSeriesOpening(detailGeneration: detailGeneration, dataGeneration: dataGeneration) else { return }
        seriesOpeningReadFailed = true
        markLoaded()
    }

    func retrySeriesOpeningCheckpoint() async {
        guard seriesOpeningReadFailed, !isLoading(.detail), let preview = previewContext,
              !Task.isCancelled else { return }
        await loadDetail(preview: preview, configuration: currentMetadataConfiguration, retryingOpeningCheckpoint: true)
    }

    private func prepareForDetailLoad(preview: MediaPreview) {
        episodeGuideVisitID = UUID()
        retainedSeasonCatalogs.removeAll()
        savedEpisodeGuideIssue = nil
        mediaItem = nil
        ratingVisit = nil
        seasons = []
        episodes = []
        clearEpisodePlaybackStates()
        relatedTitles = []
        includedCast = []
        selectedEpisode = nil
        manualEpisodeID = nil
        prefetchedNextSeason = nil
        seriesViewingPosition = nil
        failedSeasonLoad = nil
        unavailableEpisodeTarget = nil
        episodeRailRestorationID = nil
        selectedSeason = preview.seasonNumber ?? 1
        lastFailedTorrent = nil
        versionsWithoutEpisodeFile = []
        // Every other per-media field is reset here; the AI-analysis trio was
        // the gap, so title A's analysis lingered under title B (and an
        // in-flight A request could overwrite B — see the generation guard in
        // fetchAIAnalysis). Drop any per-torrent download latches too so a
        // stale .resolving/.failed state can't bleed across titles.
        aiAnalysis = nil
        aiAnalysisError = nil
        isLoadingAIAnalysis = false
        aiAnalysisGeneration &+= 1
        sourceDownloads = DetailSourceDownloads()

        torrentSearch.invalidateForEpisodeChange()
        torrentSearch.didSearch = false
        torrentSearch.lastSearchEpisodeId = nil
        torrentSearch.lastSearchContextKey = nil
    }

    private func resolveInitialSeason(target: DetailEpisodeSelectionTarget) -> Int? {
        let availableSeasons = Set(seasons.map(\.seasonNumber))

        if let seasonNumber = target.preferredSeason, availableSeasons.contains(seasonNumber) {
            return seasonNumber
        }
        if target.requestsExactSeason { return nil }

        if let position = seriesViewingPosition, availableSeasons.contains(position.seasonNumber) {
            return position.seasonNumber
        }

        if let recentEpisodeId = mediaLibrary.watchHistory?.episodeId,
           let parsedSeason = parseSeasonAndEpisode(from: recentEpisodeId)?.seasonNumber,
           availableSeasons.contains(parsedSeason) {
            return parsedSeason
        }

        // OMDb can report zero until the season loads. A populated
        // Specials row must not displace a regular season on a fresh visit.
        let defaultSeason = seasons.first { $0.seasonNumber > 0 && $0.episodeCount > 0 }
            ?? seasons.first { $0.seasonNumber > 0 }
            ?? seasons.first
        return defaultSeason?.seasonNumber
    }

    private func resolveInitialEpisode(in episodes: [Episode], target: DetailEpisodeSelectionTarget) -> Episode? {
        if target.isExplicit {
            return target.episode(in: episodes, season: selectedSeason)
        }

        if let position = seriesViewingPosition, position.seasonNumber == selectedSeason {
            return position.episode(in: episodes)
        }

        if let recentEpisodeId = mediaLibrary.watchHistory?.episodeId {
            if let matchingEpisode = episodes.first(where: { $0.id == recentEpisodeId }) {
                return matchingEpisode
            }

            if let context = parseSeasonAndEpisode(from: recentEpisodeId), context.seasonNumber == selectedSeason,
               let matchingEpisode = episodes.first(where: { $0.episodeNumber == context.episodeNumber }) {
                return matchingEpisode
            }
        }

        return nil
    }

    private func parseSeasonAndEpisode(from episodeId: String?) -> (seasonNumber: Int, episodeNumber: Int)? {
        guard let context = TraktEpisodeIdentifierPolicy.seasonEpisode(from: episodeId) else { return nil }
        return (context.season, context.episode)
    }

    private func regularWatchedEpisodeCount() -> Int {
        let loadedRegularEpisodeKeys = episodes
            .filter { $0.seasonNumber > 0 }
            .reduce(into: [String: String]()) { keys, episode in
                let coordinateKey = episodeCoordinateKey(
                    seasonNumber: episode.seasonNumber,
                    episodeNumber: episode.episodeNumber
                )
                for lookupKey in EpisodeWatchStateAliasPolicy.lookupKeys(for: episode) {
                    keys[lookupKey] = coordinateKey
                }
            }

        let watchedEpisodeKeys = episodeWatchStates.reduce(into: Set<String>()) { watched, item in
            let episodeId = item.key
            let history = item.value
            guard history.isCompleted else { return }

            if let loadedEpisodeKey = loadedRegularEpisodeKeys[episodeId] {
                watched.insert(loadedEpisodeKey)
                return
            }

            // Imported/synced history often uses synthetic IDs such as "...-s1e2".
            // OMDb episode IDs are IMDb IDs, so they are counted only when the
            // loaded episode list proves the season relationship above.
            guard let parsed = parseSeasonAndEpisode(from: episodeId),
                  parsed.seasonNumber > 0 else {
                return
            }
            watched.insert(episodeCoordinateKey(
                seasonNumber: parsed.seasonNumber,
                episodeNumber: parsed.episodeNumber
            ))
        }
        return watchedEpisodeKeys.count
    }

    private func episodeCoordinateKey(seasonNumber: Int, episodeNumber: Int) -> String {
        "s\(seasonNumber)e\(episodeNumber)"
    }

    func watchHistory(for episode: Episode) -> WatchHistory? {
        EpisodeWatchStateAliasPolicy.watchHistory(for: episode, in: episodeWatchStates)
    }

    func playbackHistory(for episode: Episode) -> WatchHistory? {
        EpisodeWatchStateAliasPolicy.lookupKeys(for: episode)
            .compactMap { episodePlaybackStates[$0] }
            .max { lhs, rhs in
                if lhs.watchedAt != rhs.watchedAt { return lhs.watchedAt < rhs.watchedAt }
                return lhs.id < rhs.id
            }
    }

    func isEpisodeWatched(_ episode: Episode) -> Bool {
        watchHistory(for: episode)?.isCompleted == true
    }

    private func episodeWatchStateLookupKeys(for episode: Episode) -> [String] {
        EpisodeWatchStateAliasPolicy.lookupKeys(for: episode)
    }

    private func markEpisodeUnwatchedAcrossKnownAliases(
        mediaId: String,
        episode: Episode
    ) async throws {
        for episodeId in episodeWatchStateLookupKeys(for: episode) {
            try await appState.database.markEpisodeUnwatched(mediaId: mediaId, episodeId: episodeId)
        }
    }

    func loadSeason(_ seasonNumber: Int, apiKey: String, restoresPreviousEpisode: Bool = true) async {
        await loadSeason(seasonNumber, configuration: MetadataProviderConfiguration(omdbApiKey: apiKey),
                         restoresPreviousEpisode: restoresPreviousEpisode)
    }

    func loadSeason(_ seasonNumber: Int, configuration: MetadataProviderConfiguration,
                    restoresPreviousEpisode: Bool = true) async {
        await loadSeason(seasonNumber, configuration: configuration, restoring: nil,
                         restoresPreviousEpisode: restoresPreviousEpisode)
    }

    var canBrowseEpisodeSeasons: Bool {
        mediaItem?.type == .series && !isLoading(.detail) && !seriesOpeningReadFailed && !appState.isResettingAllData
    }

    enum LastWatchedGuideOutcome: Equatable {
        case selected(EpisodePlaybackCoordinate)
        case noHistory, guest, restricted, unavailable, changed, superseded
    }

    func goToLastWatchedEpisode(configuration: MetadataProviderConfiguration,
                                stillOwnsNavigation: () -> Bool = { true }) async -> LastWatchedGuideOutcome {
        guard let item = mediaItem, let mediaID = currentMediaIdentifier,
              currentMetadataConfiguration == configuration,
              canBrowseEpisodeSeasons, !isLoading(.seasonEpisodes), !seasons.isEmpty else { return .superseded }
        let revision = operationGeneration
        let dataGeneration = appState.dataMutationGeneration
        let visit = episodeGuideVisitID
        let selected = selectedEpisode
        let requestedAt = Date()
        func ownsGuide() -> Bool {
            !Task.isCancelled && stillOwnsNavigation()
                && currentMediaIdentifier == mediaID && currentMetadataConfiguration == configuration
                && revision == operationGeneration && episodeGuideVisitID == visit && selectedEpisode == selected
                && dataGeneration == appState.dataMutationGeneration && !appState.isResettingAllData
                && !appState.isSwitchingYAWFViewingProfile && appState.activePlayerSession == nil
        }
        guard ownsGuide() else { return .superseded }
        if let access = configuration.yawfCatalog {
            guard let preview = previewContext, preview.type == .series else { return .unavailable }
            // This request identifies the series, not the particular
            // episode that opened Details from Search or Continue Watching.
            let series = MediaPreview(id: preview.id, type: .series, title: preview.title, tmdbId: preview.tmdbId)
            return await goToLastWatchedServerEpisode(preview: series, access: access, browsedAt: requestedAt,
                ownsGuide: ownsGuide)
        }
        let database = appState.database
        func readAfterSubmittedCheckpoints() async throws -> SeriesLastWatchedRead {
            // Close can restore Details before its checkpoint write has
            // landed. A held write for another title must not block this guide.
            let authority = try await database.playbackTrackingAuthority()
            guard ownsGuide() else { throw CancellationError() }
            guard authority != nil else { return .guest }
            try await appState.playbackCheckpointQueue.settleSubmittedSeriesWrites(mediaID: mediaID, in: database)
            guard ownsGuide() else { throw CancellationError() }
            return try await database.fetchSeriesLastWatchedEpisode(mediaID: mediaID)
        }
        do {
            let original = try await readAfterSubmittedCheckpoints()
            guard ownsGuide() else { return .superseded }
            let target: SeriesLastWatchedEpisode
            switch original {
            case .guest: return .guest
            case .noHistory: return .noHistory
            case .unverified: return .unavailable
            case .episode(let episode): target = episode
            }
            let season = target.coordinate.season
            guard seasons.contains(where: { $0.seasonNumber == season }) else { return .unavailable }
            let seriesIDs = successorSeriesIDs(for: item, mediaID: mediaID)
            let loaded: EpisodeCatalog?
            if season == selectedSeason, !episodes.isEmpty {
                loaded = nil
            } else {
                let service = metadataProviderFactory(configuration)
                let lookupIDs = DetailMetadataLookupPolicy.episodeLookupIDs(for: item, preference: service.detailLookupPreference)
                // Keep the current guide visible until the exact destination
                // and the latest saved position are both confirmed.
                loaded = try await loadFirstEpisodeCatalog(from: lookupIDs, type: .series, season: season, service: service) {
                    guard ownsGuide() else { throw CancellationError() }
                }
            }
            guard ownsGuide() else { return .superseded }
            let rows = loaded?.episodes ?? episodes
            try DetailSeriesCatalogBudgetPolicy.validateEpisodeCount(rows.count)
            guard let episode = target.episode(in: rows, seriesIDs: seriesIDs),
                  rows.allSatisfy({ $0.seasonNumber == season && !$0.id.isEmpty && seriesIDs.contains($0.mediaId) }),
                  Set(rows.map(\.id)).count == rows.count, Set(rows.map(\.episodeNumber)).count == rows.count
            else { return .unavailable }
            let episodeIDs = rows.flatMap(EpisodeWatchStateAliasPolicy.lookupKeys(for:))
            async let completed = database.fetchEpisodeWatchStates(mediaId: mediaID)
            async let playback = database.fetchEpisodePlaybackStates(mediaId: mediaID,
                episodeIDs: episodeIDs, catalogEpisodes: rows)
            let (watched, progress) = try await (completed, playback)
            guard ownsGuide() else { return .superseded }
            let latest = try await readAfterSubmittedCheckpoints()
            guard ownsGuide() else { return .superseded }
            if latest == .guest { return .guest }
            guard latest == original else { return .changed }

            if let loaded {
                selectedSeason = season
                episodes = rows
                retainSeasonCatalog(loaded, for: season)
            } else if episodes != rows {
                // A refresh removed or changed a row during the history read.
                return .superseded
            }
            if selectedEpisode?.id == episode.id, selectedEpisode != episode { selectedEpisode = nil }
            selectEpisode(episode, browsedAt: requestedAt)
            if episodeGuideVisitID == visit { episodeGuideVisitID = UUID() }
            episodeRailRestorationID = episode.id
            episodeHistoryReadRevision &+= 1
            episodeWatchStates = watched
            episodePlaybackStates = progress
            verifiedGuideHistory = GuideHistoryScope(visit: episodeGuideVisitID, dataGeneration: dataGeneration)
            failedSeasonLoad = nil
            if let loaded { scheduleNextSeasonPrefetch(after: season, lookupIDs: [loaded.lookupID]) }
            return .selected(target.coordinate)
        } catch {
            return ownsGuide() ? .unavailable : .superseded
        }
    }

    private func goToLastWatchedServerEpisode(preview: MediaPreview, access: YAWFCatalogAccess, browsedAt: Date,
                                            ownsGuide: () -> Bool) async -> LastWatchedGuideOutcome {
        do {
            let original = try await access.client.serverTitleResume(preview, catalogAccess: access)
            guard ownsGuide() else { return .superseded }
            let selection: YAWFExactSearchResume
            switch original {
            case .saved(let bookmark), .watchedEpisode(let bookmark): selection = bookmark
            case .hidden: return .guest
            case .restricted: return .restricted
            case .none: return .noHistory
            case .watchedMovie: return .unavailable
            }
            guard let catalog = selection.detailCatalog, catalog.type == .series,
                  catalog.tmdbID == mediaItem?.tmdbId,
                  let episodeID = selection.entry.guideEpisodeID(tmdbID: catalog.tmdbID),
                  let coordinate = YAWFExactSearchResumeTarget(verified: catalog).verifiedCoordinate(for: selection.entry),
                  seasons.contains(where: { $0.seasonNumber == coordinate.season }) else { return .unavailable }
            let changesSeason = selectedSeason != coordinate.season || episodes.isEmpty
            let rows = if changesSeason {
                try await YAWFCatalogProvider(access: access).getEpisodes(tmdbId: catalog.tmdbID, season: coordinate.season)
            } else {
                episodes
            }
            guard ownsGuide() else { return .superseded }
            let verifiedRows = try YAWFCatalogProvider.validatedEpisodes(rows, tmdbId: catalog.tmdbID, season: coordinate.season)
            guard let episode = verifiedRows.first(where: {
                $0.id == episodeID && $0.seasonNumber == coordinate.season && $0.episodeNumber == coordinate.episode
            }) else { return .unavailable }
            // The guide may take time to load. Don't read a replacement
            // profile's history or navigate using a retired checkpoint.
            let latest = try await access.client.serverTitleResume(preview, catalogAccess: access, rechecking: selection)
            guard ownsGuide() else { return .superseded }
            if latest == .hidden { return .guest }
            if latest == .restricted { return .restricted }
            guard latest == original else { return .changed }
            if changesSeason {
                selectedSeason = coordinate.season
                episodes = verifiedRows
                clearEpisodePlaybackStates()
            } else if episodes != rows {
                return .superseded
            }
            let visit = episodeGuideVisitID
            if selectedEpisode?.id == episode.id, selectedEpisode != episode { selectedEpisode = nil }
            selectEpisode(episode, browsedAt: browsedAt, remembersBrowse: false)
            if episodeGuideVisitID == visit { episodeGuideVisitID = UUID() }
            episodeRailRestorationID = episode.id
            failedSeasonLoad = nil
            return .selected(coordinate)
        } catch {
            return ownsGuide() ? .unavailable : .superseded
        }
    }

    func otherSeasonEpisodeSearchScope(configuration: MetadataProviderConfiguration) -> EpisodeOtherSeasonSearch.Scope? {
        guard canBrowseEpisodeSeasons, !isLoading(.seasonEpisodes), !appState.isSwitchingYAWFViewingProfile,
              currentMetadataConfiguration == configuration, let item = mediaItem,
              let catalog = try? DetailSeriesCatalogBudgetPolicy.boundedSeasons(seasons) else { return nil }
        let others = catalog.filter {
            $0.seasonNumber != selectedSeason && EpisodePlaybackCoordinate(season: $0.seasonNumber, episode: 1) != nil
        }
        return .init(owner: .details(mediaID: item.id, guideVisit: episodeGuideVisitID,
            dataGeneration: appState.dataMutationGeneration, detailGeneration: detailLoadGeneration),
            currentSeason: selectedSeason, seasons: others)
    }

    func searchOtherEpisodeSeasons(_ search: EpisodeOtherSeasonSearch, batch: EpisodeOtherSeasonSearch.Batch,
                                   configuration: MetadataProviderConfiguration) async -> EpisodeOtherSeasonSearch.Outcome {
        func ownsSearch() -> Bool {
            !Task.isCancelled && search.scope == otherSeasonEpisodeSearchScope(configuration: configuration)
                && appState.activePlayerSession == nil
        }
        guard ownsSearch(), search.batch == batch, let item = mediaItem else { return .abandoned }
        let provider = metadataProviderFactory(configuration)
        let lookupIDs = DetailMetadataLookupPolicy.episodeLookupIDs(for: item, preference: provider.detailLookupPreference)
        var found: [EpisodeOtherSeasonSearch.Match] = [], failed: [Int] = []
        for number in batch.seasons {
            guard ownsSearch(), let season = search.scope.seasons.first(where: { $0.seasonNumber == number }) else { return .abandoned }
            do {
                let catalog: EpisodeCatalog
                // A partial retained season must not trap Retry on the same
                // incomplete list. Only reuse a full advertised inventory.
                if let retained = retainedSeasonCatalog(for: number), retained.episodes.count >= season.episodeCount {
                    catalog = retained
                } else {
                    catalog = try await loadFirstEpisodeCatalog(from: lookupIDs, type: item.type, season: number, service: provider) {
                        guard ownsSearch() else { throw CancellationError() }
                    }
                }
                guard ownsSearch() else { return .abandoned }
                let rows = catalog.episodes
                let coordinates = Set(rows.map(\.episodeNumber))
                guard rows.count <= DetailSeriesCatalogBudgetPolicy.maximumEpisodes,
                      coordinates.count == rows.count, Set(rows.map(\.id)).count == rows.count,
                      rows.allSatisfy({ $0.seasonNumber == number && !$0.id.isEmpty
                          && EpisodePlaybackCoordinate(season: number, episode: $0.episodeNumber) != nil }) else {
                    failed.append(number)
                    continue
                }
                if let match = search.match(in: rows, season: season) { found.append(match) }
                if rows.count < season.episodeCount { failed.append(number) }
            } catch {
                guard ownsSearch() else { return .abandoned }
                failed.append(number)
            }
        }
        return .found(found, failed: failed)
    }

    var seasonGuideFailure: SeasonGuideFailure? {
        guard canBrowseEpisodeSeasons, !isLoading(.seasonEpisodes), selectedEpisode == nil else { return nil }
        return currentFailedSeasonLoad?.guideFailure
    }

    private var currentFailedSeasonLoad: FailedSeasonLoad? {
        guard let retry = failedSeasonLoad, retry.mediaID == currentMediaIdentifier,
              retry.season == selectedSeason, retry.selection == seriesViewingPosition,
              retry.dataGeneration == appState.dataMutationGeneration, !appState.isResettingAllData else { return nil }
        return retry
    }

    func retrySeasonGuide(_ failure: SeasonGuideFailure, configuration: MetadataProviderConfiguration) async {
        guard seasonGuideFailure == failure, let retry = currentFailedSeasonLoad,
              configuration == currentMetadataConfiguration else { return }
        await loadSeason(retry.season, configuration: configuration, restoring: retry.restoration,
            restoresPreviousEpisode: retry.restoresPreviousEpisode, remembersVisit: false,
            presentsGuideFailureInline: true, requestedTarget: retry.requestedTarget, pendingVisit: retry.pendingVisit)
    }

    @discardableResult
    func chooseSeasonFromGuide(_ seasonNumber: Int, configuration: MetadataProviderConfiguration,
                               restoresPreviousEpisode: Bool = true) -> Bool {
        scheduleGuideSeason(seasonNumber, configuration: configuration, restoresPreviousEpisode: restoresPreviousEpisode)
    }

    @discardableResult
    func chooseOtherSeasonEpisode(_ target: EpisodeOtherSeasonSearch.Target, from search: EpisodeOtherSeasonSearch,
                                  configuration: MetadataProviderConfiguration) -> Bool {
        guard search.contains(target),
              search.scope == otherSeasonEpisodeSearchScope(configuration: configuration),
              appState.activePlayerSession == nil else { return false }
        return scheduleGuideSeason(target.coordinate.season, configuration: configuration, restoresPreviousEpisode: false,
            exactSearchScope: search.scope, requestedTarget: .init(catalogMatch: target))
    }

    private func scheduleGuideSeason(_ seasonNumber: Int, configuration: MetadataProviderConfiguration,
                                    restoresPreviousEpisode: Bool, exactSearchScope: EpisodeOtherSeasonSearch.Scope? = nil,
                                    requestedTarget: DetailEpisodeSelectionTarget? = nil) -> Bool {
        guard canBrowseEpisodeSeasons, seasonNumber != selectedSeason,
              seasons.contains(where: { $0.seasonNumber == seasonNumber }) else { return false }
        // A season read is not a reason to lock the navigator. Retire its
        // task, and leave the existing load-generation guard in place for
        // providers whose callbacks can arrive after cancellation.
        guideSeasonLoad?.task.cancel()
        let id = UUID()
        let task = Task { [weak self] in
            guard let self, self.guideSeasonLoad?.id == id else { return }
            defer {
                if self.guideSeasonLoad?.id == id { self.guideSeasonLoad = nil }
            }
            guard !Task.isCancelled, self.canBrowseEpisodeSeasons else { return }
            if let exactSearchScope {
                guard exactSearchScope == self.otherSeasonEpisodeSearchScope(configuration: configuration),
                      self.appState.activePlayerSession == nil else { return }
            }
            await self.loadSeason(seasonNumber, configuration: configuration, restoring: nil,
                                  restoresPreviousEpisode: restoresPreviousEpisode, keepsGuideSeasonLoad: true,
                                  presentsGuideFailureInline: true, requestedTarget: requestedTarget)
        }
        guideSeasonLoad = (id, task)
        return true
    }

    private func loadSeason(_ seasonNumber: Int, configuration: MetadataProviderConfiguration,
                            restoring position: SeriesViewingPosition?, restoresPreviousEpisode: Bool = true,
                            remembersVisit: Bool = true, keepsGuideSeasonLoad: Bool = false,
                            presentsGuideFailureInline: Bool = false,
                            requestedTarget: DetailEpisodeSelectionTarget? = nil,
                            pendingVisit: SeriesViewingPosition? = nil) async {
        guard !Task.isCancelled, let item = mediaItem else { return }
        guard selectedSeason != seasonNumber || episodes.isEmpty else { return }

        let mutationGeneration = appState.dataMutationGeneration
        let mediaID = currentMediaIdentifier
        if currentMetadataConfiguration != configuration { retainedSeasonCatalogs.removeAll() }
        if currentMetadataConfiguration.yawfCatalog != configuration.yawfCatalog {
            guideScope = configuration.yawfCatalog == nil ? .device : .unavailable
            seriesViewingPosition = nil
        }
        currentMetadataConfiguration = configuration
        cancelInFlightWork(keepingNextSeasonPrefetch: false, keepingGuideSeasonLoad: keepsGuideSeasonLoad)
        let seasonGeneration = nextSeasonLoadGeneration()
        failedSeasonLoad = nil
        savedEpisodeGuideIssue = nil
        unavailableEpisodeTarget = nil
        selectedSeason = seasonNumber
        manualEpisodeID = nil
        episodeRailRestorationID = nil
        // Navigation intent is not a visit until a usable guide arrives.
        // Carry its original timestamp through Retry so a delayed result
        // cannot sort ahead of playback or another newer episode choice.
        let visit = pendingVisit ?? (position == nil && remembersVisit
            ? SeriesViewingPosition(seasonNumber: seasonNumber, updatedAt: Date()) : nil)
        let selectionAtStart = seriesViewingPosition
        episodes = []
        clearEpisodePlaybackStates()
        selectedEpisode = nil
        prefetchedNextSeason = nil
        invalidateSearchResultsForEpisodeChange()
        beginLoading(.seasonEpisodes)

        func ownsSeasonLoad() -> Bool {
            !Task.isCancelled && isCurrentSeasonLoad(seasonGeneration, seasonNumber: seasonNumber)
                && currentMediaIdentifier == mediaID && appState.dataMutationGeneration == mutationGeneration
                && !appState.isResettingAllData
        }
        let service = metadataProviderFactory(configuration)
        do {
            let lookupIDs = DetailMetadataLookupPolicy.episodeLookupIDs(
                for: item,
                preference: service.detailLookupPreference
            )
            // A Retry or playback-return restoration still queries the
            // provider. Only ordinary guide navigation uses retained rows.
            let retained = keepsGuideSeasonLoad && requestedTarget?.catalogMatch == nil ? retainedSeasonCatalog(for: seasonNumber) : nil
            let loadedEpisodeCatalog: EpisodeCatalog
            if let retained {
                loadedEpisodeCatalog = retained
            } else {
                loadedEpisodeCatalog = try await loadFirstEpisodeCatalog(
                    from: lookupIDs,
                    type: item.type,
                    season: seasonNumber,
                    service: service
                )
            }
            guard ownsSeasonLoad() else { return }
            if retained == nil { retainSeasonCatalog(loadedEpisodeCatalog, for: seasonNumber) }
            episodes = loadedEpisodeCatalog.episodes
            fillEpisodeDetails(loadedEpisodeCatalog, type: item.type, season: seasonNumber, service: service)
            selectedEpisode = nil
            // Rows are usable now. A choice advances the season generation,
            // so late history can fill in progress but cannot move selection.
            restoringSeasonGeneration = seasonGeneration
            defer {
                if restoringSeasonGeneration == seasonGeneration { restoringSeasonGeneration = nil }
            }
            finishLoadingIfNeeded(for: .seasonEpisodes)
            let hasFreshPlayback = await loadEpisodeWatchStates()
            guard ownsSeasonLoad() else { return }
            let expectedSelection: SeriesViewingPosition?
            let requestedEpisode = requestedTarget?.episode(in: episodes, season: seasonNumber)
            if let visit, seriesViewingPosition == selectionAtStart, appState.activePlayerSession == nil {
                if requestedTarget?.catalogMatch != nil {
                    if let requestedEpisode, !appState.isSwitchingYAWFViewingProfile {
                        rememberSeriesSelection(.init(seasonNumber: seasonNumber, episodeNumber: requestedEpisode.episodeNumber,
                            episodeID: requestedEpisode.id, updatedAt: visit.updatedAt))
                    }
                } else if episodes.contains(where: { $0.seasonNumber == seasonNumber && !$0.id.isEmpty && $0.episodeNumber > 0 }) {
                    rememberSeriesSelection(visit)
                }
                expectedSelection = seriesViewingPosition
            } else {
                expectedSelection = selectionAtStart
            }
            if let requestedTarget, selectedEpisode == nil, seriesViewingPosition == expectedSelection,
               appState.activePlayerSession == nil {
                if requestedTarget.catalogMatch == nil || !appState.isSwitchingYAWFViewingProfile {
                    applyEpisodeRestoration(requestedEpisode)
                    if requestedEpisode == nil { unavailableEpisodeTarget = requestedTarget }
                }
            } else if requestedTarget == nil, restoresPreviousEpisode,
                      seriesViewingPosition == expectedSelection, appState.activePlayerSession == nil {
                if let position, position.episodeNumber != nil {
                    if let restored = position.episode(in: episodes) {
                        applyEpisodeRestoration(restored)
                    } else if let previewContext,
                              await restoreSavedEpisodeFromHistory(.episodeMissing, preview: previewContext,
                                  expectedPosition: position, ownsLoad: {
                                      ownsSeasonLoad() && selectedEpisode == nil
                                          && seriesViewingPosition == expectedSelection && appState.activePlayerSession == nil
                                  }) {
                        await loadEpisodeWatchStates()
                    }
                    guard ownsSeasonLoad() else { return }
                } else if let mediaID, !episodes.isEmpty {
                    let request = SeasonBookmarkRequest(mediaID: mediaID, season: seasonNumber,
                        seasonGeneration: seasonGeneration, dataGeneration: mutationGeneration, selection: expectedSelection)
                    seasonBookmarkRequest = request
                    if hasFreshPlayback {
                        await restoreSeasonBookmark(request, after: seriesSelectionSaveTask, renewPlaybackHistory: false)
                    } else if ownsSeasonBookmark(request) {
                        seasonBookmarkRecovery = .retryAvailable
                    }
                    guard ownsSeasonLoad() else { return }
                }
            }
            // The current season is ready. Next season's metadata is optional.
            scheduleNextSeasonPrefetch(after: seasonNumber,
                lookupIDs: prioritizedLookupIDs(loadedEpisodeCatalog.lookupID, fallbackIDs: lookupIDs),
                service: service)
        } catch {
            guard ownsSeasonLoad() else { return }
            if let position, restoresPreviousEpisode, let previewContext, Self.isTransientLocalCatalogFailure(error),
               await restoreSavedEpisodeFromHistory(.unavailable, preview: previewContext, expectedPosition: position,
                   ownsLoad: { ownsSeasonLoad() && appState.activePlayerSession == nil && seriesViewingPosition == selectionAtStart }) {
                await loadEpisodeWatchStates()
                if ownsSeasonLoad() { markLoaded() }
                return
            }
            guard ownsSeasonLoad() else { return }
            if error is YAWFCatalogError, let previewContext { prepareForDetailLoad(preview: previewContext) }
            let inlineFailure = presentsGuideFailureInline && configuration.yawfCatalog == nil
                && Self.isTransientLocalCatalogFailure(error) && seasons.contains { $0.seasonNumber == seasonNumber }
                ? SeasonGuideFailure(season: seasonNumber) : nil
            if let inlineFailure {
                failedSeasonLoad = .init(mediaID: mediaID, season: seasonNumber, selection: selectionAtStart,
                    restoration: position, restoresPreviousEpisode: restoresPreviousEpisode,
                    dataGeneration: mutationGeneration, guideFailure: inlineFailure, requestedTarget: requestedTarget,
                    pendingVisit: visit)
                finishLoadingIfNeeded(for: .seasonEpisodes)
            } else if position?.episodeNumber == nil, hasManualEpisodeAuthority, episodes.isEmpty, !(error is CancellationError) {
                markLoaded()
            } else {
                // Retrying the guide after Close is not a new season visit.
                // Keep the exact playback target instead of replacing it
                // with a newer, season-only browsing bookmark.
                failedSeasonLoad = .init(mediaID: mediaID, season: seasonNumber, selection: selectionAtStart,
                    restoration: position, restoresPreviousEpisode: restoresPreviousEpisode,
                    dataGeneration: mutationGeneration, guideFailure: nil, requestedTarget: requestedTarget,
                    pendingVisit: visit)
                setError(error, fallback: .network(.transport(DetailErrorPresentationPolicy.transportMessage(for: error))))
            }
        }
    }

    /// Best-effort prefetch of the next season's first episode so autoplay can cross the season
    /// boundary at a finale. Runs only after the visible season has loaded, never throws
    /// into the load flow, and re-checks ownership before publishing its result.
    private func beginNextSeasonRead(after season: Int) -> NextSeasonCatalogRead? {
        guard !Task.isCancelled, !appState.isResettingAllData, selectedSeason == season,
              let mediaID = currentMediaIdentifier,
              let next = DetailNextEpisodePolicy.prefetchSeasonNumber(after: season, seasons: seasons) else { return nil }
        let read = NextSeasonCatalogRead(mediaID: mediaID, fromSeason: season, nextSeason: next,
            dataGeneration: appState.dataMutationGeneration)
        nextSeasonCatalogRead = read
        return read
    }

    private func prefetchNextSeasonFirstEpisode(
        read: NextSeasonCatalogRead,
        lookupIDs: [String],
        type: MediaType,
        service: any DetailMetadataProviding,
        forceRead: Bool = false,
        isStillCurrent: @escaping () -> Bool
    ) async {
        func ownsRead() -> Bool {
            !Task.isCancelled && nextSeasonCatalogRead?.id == read.id && selectedSeason == read.fromSeason
                && currentMediaIdentifier == read.mediaID && appState.dataMutationGeneration == read.dataGeneration
                && !appState.isResettingAllData && isStillCurrent()
        }
        defer {
            if nextSeasonCatalogRead?.id == read.id {
                if ownsRead() {
                    nextSeasonCatalogRead?.isChecking = false
                } else {
                    nextSeasonCatalogRead = nil
                }
            }
        }
        guard ownsRead() else { return }
        let nextSeason = read.nextSeason
        let retained = forceRead ? nil : retainedSeasonCatalog(for: nextSeason)
        let nextSeasonCatalog: EpisodeCatalog
        if let retained {
            nextSeasonCatalog = retained
        } else {
            let fetched = await EpisodeCatalogReadPolicy.$freshSeason.withValue(forceRead ? nextSeason : nil) {
                try? await loadFirstEpisodeCatalog(from: lookupIDs, type: type, season: nextSeason, service: service) {
                    guard ownsRead() else { throw CancellationError() }
                }
            }
            guard let fetched else { return }
            nextSeasonCatalog = fetched
        }
        guard ownsRead() else { return }
        if retained == nil { retainSeasonCatalog(nextSeasonCatalog, for: nextSeason) }
        let episodes = nextSeasonCatalog.episodes.filter { $0.seasonNumber == nextSeason }
        prefetchedNextSeason = episodes.isEmpty ? nil : PrefetchedSeason(episodes: episodes,
            lookupIDs: prioritizedLookupIDs(nextSeasonCatalog.lookupID, fallbackIDs: lookupIDs))
    }

    private func cancelNextSeasonPrefetch() {
        nextSeasonCatalogRead = nil
        nextSeasonPrefetchTask?.cancel()
        nextSeasonPrefetchTask = nil
    }

    private func scheduleNextSeasonPrefetch(after season: Int, lookupIDs: [String],
                                            service: (any DetailMetadataProviding)? = nil, forceRead: Bool = false) {
        cancelNextSeasonPrefetch()
        guard let read = beginNextSeasonRead(after: season) else { return }
        let service = service ?? metadataProviderFactory(currentMetadataConfiguration)
        nextSeasonPrefetchTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.nextSeasonCatalogRead == nil || self.nextSeasonCatalogRead?.id == read.id {
                    self.nextSeasonPrefetchTask = nil
                }
            }
            await self.prefetchNextSeasonFirstEpisode(read: read, lookupIDs: lookupIDs,
                type: .series, service: service, forceRead: forceRead, isStillCurrent: { true })
        }
    }

    func retryLastFailedOperation(apiKey: String) async {
        await retryLastFailedOperation(configuration: MetadataProviderConfiguration(omdbApiKey: apiKey))
    }

    func retryLastFailedOperation(configuration: MetadataProviderConfiguration) async {
        switch lastFailedPhase {
        case .detail:
            guard let previewContext else { return }
            await loadDetail(preview: previewContext, configuration: configuration)
        case .seasonEpisodes:
            guard let retry = currentFailedSeasonLoad else { return }
            await loadSeason(retry.season, configuration: configuration, restoring: retry.restoration,
                restoresPreviousEpisode: retry.restoresPreviousEpisode, remembersVisit: false,
                requestedTarget: retry.requestedTarget, pendingVisit: retry.pendingVisit)
        case .torrentSearch:
            await searchTorrents()
        case .librarySync:
            await reloadLibraryState()
        case .streamResolution:
            guard let failedTorrent = lastFailedTorrent else {
                clearError()
                return
            }
            _ = await resolveStream(torrent: failedTorrent, intent: lastFailedPlaybackIntent)
        case .downloadQueue:
            guard let failed = lastFailedDownload else {
                clearError()
                return
            }
            await queueDownload(failed)
        case .none:
            clearError()
        }
    }

    @discardableResult
    func selectEpisodeFromVisibleGuide(_ episode: Episode) -> Bool {
        // A retained visible row can outlive a season or restored catalog.
        // Use the actual current row, never its stale title metadata or a
        // number that happens to identify another season's episode.
        guard !appState.isResettingAllData, !isLoading(.seasonEpisodes),
              selectedSeason == episode.seasonNumber,
              let current = episodes.first(where: { $0.id == episode.id && $0.mediaId == episode.mediaId
                  && $0.seasonNumber == episode.seasonNumber && $0.episodeNumber == episode.episodeNumber })
        else { return false }
        selectEpisode(current)
        return selectedEpisode?.id == current.id && selectedEpisode?.mediaId == current.mediaId
            && selectedEpisode?.seasonNumber == current.seasonNumber && selectedEpisode?.episodeNumber == current.episodeNumber
    }

    func selectEpisode(_ episode: Episode) {
        selectEpisode(episode, browsedAt: Date())
    }

    private func selectEpisode(_ episode: Episode, browsedAt: Date, remembersBrowse: Bool = true) {
        // Choosing the highlighted row again during return is an explicit
        // choice, not permission for a delayed checkpoint to replace it.
        guard selectedEpisode?.id != episode.id || seriesReturnRecovery != nil else { return }
        let sameSeason = episode.seasonNumber == selectedSeason
        cancelInFlightWork(keepingNextSeasonPrefetch: sameSeason,
                           keepingGuideSeasonLoad: sameSeason && isRestoringSeasonSelection)
        selectedEpisode = episode
        savedEpisodeGuideIssue = nil
        manualEpisodeID = nil
        unavailableEpisodeTarget = nil
        episodeRailRestorationID = nil
        if remembersBrowse {
            rememberSeriesSelection(SeriesViewingPosition(seasonNumber: episode.seasonNumber,
                episodeNumber: episode.episodeNumber, episodeID: episode.id, updatedAt: browsedAt))
        }
        invalidateSearchResultsForEpisodeChange()
    }

    /// A local source coordinate, not a catalog row. Do not save an episode
    /// record or overwrite the viewer's saved selection just for looking.
    func selectManualEpisode(_ coordinate: EpisodePlaybackCoordinate) async -> Bool {
        guard !Task.isCancelled, offersManualEpisodeSearch, let mediaID = currentMediaIdentifier else { return false }
        cancelInFlightWork()
        let revision = operationGeneration
        let generation = appState.dataMutationGeneration
        let episode = ManualEpisodeFallbackPolicy.episode(mediaID: mediaID, coordinate: coordinate)
        applyManualEpisode(episode)
        await loadEpisodeWatchStates()
        return !Task.isCancelled && operationGeneration == revision && currentMediaIdentifier == mediaID
            && appState.dataMutationGeneration == generation && !appState.isResettingAllData
            && manualEpisodeID == episode.id && selectedEpisode?.id == episode.id
    }

    private func applyManualEpisode(_ episode: Episode) {
        selectedSeason = episode.seasonNumber
        selectedEpisode = episode
        savedEpisodeGuideIssue = nil
        manualEpisodeID = episode.id
        unavailableEpisodeTarget = nil
        episodeRailRestorationID = nil
        clearEpisodePlaybackStates()
        invalidateSearchResultsForEpisodeChange()
    }

    private func rememberSeriesSelection(_ position: SeriesViewingPosition) {
        guard mediaItem?.type == .series, let mediaID = currentMediaIdentifier, position.isValid else { return }
        seriesViewingPosition = position
        let scope = guideScope
        guard scope != .unavailable, !appState.isSwitchingYAWFViewingProfile else { return }
        let save = saveGuideChoice(position, mediaID: mediaID, scope: scope)
        seriesSelectionSaveTask = save
        if let guideContext, appState.browserWritebackRevision(in: guideContext) != nil {
            appState.relatedTitleNavigation.rememberGuideBrowse(
                .init(mediaID: mediaID, updatedAt: position.updatedAt, save: save, scope: scope), in: guideContext)
        }
    }

    private func saveGuideChoice(_ choice: SeriesViewingPosition, mediaID: String,
                                 scope: SeriesGuideScope) -> Task<Void, Never> {
        let access = currentMetadataConfiguration.yawfCatalog
        let database = appState.database
        let gate = appState.dataMutationGate
        let generation = appState.dataMutationGeneration
        let previousSave = seriesSelectionSaveTask
        // Keep only the latest pending episode for this season. Once its
        // viewer check starts, another choice needs its own fresh check.
        let queued: QueuedGuideChoice?
        if case .profile = scope, choice.episodeNumber != nil {
            if let pending = queuedGuideChoice, let previousSave,
               pending.mediaID == mediaID, pending.scope == scope, pending.generation == generation,
               pending.position.seasonNumber == choice.seasonNumber, pending.position.updatedAt < choice.updatedAt {
                pending.position = choice
                return previousSave
            }
            queued = QueuedGuideChoice(mediaID: mediaID, scope: scope, generation: generation, position: choice)
        } else {
            queued = nil
        }
        queuedGuideChoice = queued
        return Task { [weak self] in
            await previousSave?.value
            let position = queued?.position ?? choice
            if let queued, self?.queuedGuideChoice === queued { self?.queuedGuideChoice = nil }
            if case .profile = scope, await SeriesGuideScope.resolve(access) != scope { return }
            do {
                try await gate.withPermit(generation: generation) {
                    try await database.saveSeriesViewingPosition(position, mediaId: mediaID, scope: scope)
                }
            } catch is DataMutationGateError {
                return
            } catch {
                guard self?.seriesViewingPosition == position else { return }
                self?.mediaLibrary.statusMessage = "Couldn't remember this episode. Your watch progress is unchanged."
            }
        }
    }

    /// Reconcile a continued episode only after playback ends, not while the user browses seasons.
    func restoreSeriesPositionAfterPlayback(for playedMediaID: String) async {
        guard let mediaItem, let mediaID = currentMediaIdentifier,
              DetailMediaIdentityPolicy.matchesSeriesPlaybackReturn(playedMediaID, currentID: mediaID, series: mediaItem),
              !appState.isResettingAllData,
              appState.activePlayerSession == nil, unavailableEpisodeTarget == nil,
              !isLoading(.detail), !isLoading(.seasonEpisodes), !Task.isCancelled else { return }
        cancelSeasonBookmarkRecovery()
        let request = SeriesReturnRequest(mediaID: mediaID, detailGeneration: detailLoadGeneration,
            dataGeneration: appState.dataMutationGeneration, selection: seriesViewingPosition,
            season: selectedSeason, episodeID: selectedEpisode?.id)
        seriesReturnRequest = request
        seriesReturnRecovery = .checking
        await restoreSeriesPosition(request)
    }

    func retrySeriesPositionAfterPlayback() async {
        guard seriesReturnRecovery == .retryAvailable, let request = seriesReturnRequest else { return }
        guard !Task.isCancelled else { return }
        guard ownsSeriesReturn(request) else {
            cancelSeriesPositionRecovery()
            return
        }
        seriesReturnRecovery = .retrying
        await restoreSeriesPosition(request)
    }

    func cancelSeriesPositionRecovery() {
        seriesReturnRequest = nil
        seriesReturnRecovery = nil
    }

    private func ownsSeriesReturn(_ request: SeriesReturnRequest) -> Bool {
        seriesReturnRequest == request && request.mediaID == currentMediaIdentifier
            && request.detailGeneration == detailLoadGeneration
            && request.dataGeneration == appState.dataMutationGeneration && !appState.isResettingAllData
            && seriesViewingPosition == request.selection && selectedSeason == request.season
            && selectedEpisode?.id == request.episodeID && appState.activePlayerSession == nil
    }

    private func restoreSeriesPosition(_ request: SeriesReturnRequest) async {
        let mediaID = request.mediaID
        await seriesSelectionSaveTask?.value
        defer {
            // Don't leave an old retry visible after this viewer moves on.
            if seriesReturnRequest == request {
                if !ownsSeriesReturn(request) {
                    cancelSeriesPositionRecovery()
                } else if Task.isCancelled {
                    if seriesReturnRecovery == .retrying { seriesReturnRecovery = .retryAvailable }
                    else { cancelSeriesPositionRecovery() }
                }
            }
        }
        guard ownsSeriesReturn(request), !Task.isCancelled else { return }
        let database = appState.database
        let history: WatchHistory?
        let position: SeriesViewingPosition?
        let bookmark: SeriesViewingPosition?
        do {
            let navigation = try await readSeriesNavigation(mediaID: mediaID)
            history = navigation.checkpoint
            position = navigation.position
            if let position, position.episodeNumber == nil, position.seasonNumber == request.season {
                bookmark = try await database.fetchSeriesEpisodeSelection(mediaId: mediaID, season: position.seasonNumber,
                                                                          scope: guideScope)
            } else {
                bookmark = nil
            }
        } catch {
            guard ownsSeriesReturn(request), !Task.isCancelled else { return }
            seriesReturnRecovery = .retryAvailable
            return
        }
        guard ownsSeriesReturn(request), !Task.isCancelled else { return }
        await refreshWatchHistoryState()
        guard ownsSeriesReturn(request), !Task.isCancelled else { return }
        if let position, let previewContext, (
            !seasons.contains(where: { $0.seasonNumber == position.seasonNumber })
                || (selectedSeason == position.seasonNumber && !episodes.isEmpty
                    && position.episodeNumber != nil && position.episode(in: episodes) == nil)
        ), await restoreSavedEpisodeFromHistory(savedEpisodeGuideIssue ?? .episodeMissing,
            preview: previewContext, expectedPosition: position,
            ownsLoad: { ownsSeriesReturn(request) && !Task.isCancelled }) {
            cancelSeriesPositionRecovery()
            await loadEpisodeWatchStates()
            return
        }
        guard ownsSeriesReturn(request), !Task.isCancelled else { return }
        cancelSeriesPositionRecovery()
        guard let position else { return }
        if episodes.isEmpty, hasManualEpisodeAuthority,
           let episode = ManualEpisodeFallbackPolicy.checkpointEpisode(history, mediaID: mediaID),
           position.episodeID == episode.id, position.seasonNumber == episode.seasonNumber,
           position.episodeNumber == episode.episodeNumber {
            seriesViewingPosition = position
            if selectedEpisode?.id != episode.id {
                applyManualEpisode(episode)
                await loadEpisodeWatchStates()
            }
            return
        }
        guard seasons.contains(where: { $0.seasonNumber == position.seasonNumber }) else { return }
        seriesViewingPosition = position
        if selectedSeason != position.seasonNumber || episodes.isEmpty {
            await loadSeason(position.seasonNumber, configuration: currentMetadataConfiguration, restoring: position)
        } else if position.episodeNumber != nil {
            savedEpisodeGuideIssue = nil
            applyEpisodeRestoration(position)
        } else if let episode = rememberedEpisode(in: position.seasonNumber, bookmark: bookmark) {
            applyEpisodeRestoration(episode)
        }
    }

    private func rememberedEpisode(in season: Int, bookmark: SeriesViewingPosition?) -> Episode? {
        let sameSeason = episodes.filter { $0.seasonNumber == season }
        let selected = bookmark?.episode(in: sameSeason)
        if guideScope != .device { return selected?.id == bookmark?.episodeID ? selected : nil }
        let watched = sameSeason.compactMap { episode -> (episode: Episode, history: WatchHistory)? in
            guard let history = playbackHistory(for: episode),
                  SeriesViewingPosition.hasPlaybackProgress(history) else { return nil }
            return (episode, history)
        }.max { lhs, rhs in
            if lhs.history.watchedAt != rhs.history.watchedAt { return lhs.history.watchedAt < rhs.history.watchedAt }
            return lhs.history.id < rhs.history.id
        }
        if let selected, let bookmark, watched.map({ $0.history.watchedAt > bookmark.updatedAt }) != true {
            return selected
        }
        return watched?.episode
    }

    func retrySeasonBookmark() async {
        guard seasonBookmarkRecovery == .retryAvailable, let request = seasonBookmarkRequest, !Task.isCancelled else { return }
        guard ownsSeasonBookmark(request) else {
            cancelSeasonBookmarkRecovery()
            return
        }
        seasonBookmarkRecovery = .retrying
        await restoreSeasonBookmark(request, after: seriesSelectionSaveTask, renewPlaybackHistory: true)
    }

    private func cancelSeasonBookmarkRecovery() {
        seasonBookmarkRequest = nil
        seasonBookmarkRecovery = nil
    }

    private func ownsSeasonBookmark(_ request: SeasonBookmarkRequest) -> Bool {
        seasonBookmarkRequest == request && currentMediaIdentifier == request.mediaID
            && isCurrentSeasonLoad(request.seasonGeneration, seasonNumber: request.season)
            && appState.dataMutationGeneration == request.dataGeneration && !appState.isResettingAllData
            && seriesViewingPosition == request.selection && selectedEpisode == nil && appState.activePlayerSession == nil
    }

    private func restoreSeasonBookmark(_ request: SeasonBookmarkRequest, after pendingSave: Task<Void, Never>?,
                                       renewPlaybackHistory: Bool) async {
        defer {
            if seasonBookmarkRequest == request {
                if !ownsSeasonBookmark(request) { cancelSeasonBookmarkRecovery() }
                else if Task.isCancelled { seasonBookmarkRecovery = .retryAvailable }
            }
        }
        // Include an earlier explicit choice from a rapid season change and
        // the legacy bookmark preserved by the season visit's write.
        await pendingSave?.value
        guard ownsSeasonBookmark(request), !Task.isCancelled else { return }
        do {
            if renewPlaybackHistory {
                let read = await loadEpisodeWatchStates()
                guard ownsSeasonBookmark(request), !Task.isCancelled else { return }
                guard read else { seasonBookmarkRecovery = .retryAvailable; return }
            }
            let bookmark = try await appState.database.fetchSeriesEpisodeSelection(mediaId: request.mediaID,
                season: request.season, scope: guideScope)
            if case .profile = guideScope, bookmark != nil,
               await SeriesGuideScope.resolve(currentMetadataConfiguration.yawfCatalog) != guideScope {
                if ownsSeasonBookmark(request) { cancelSeasonBookmarkRecovery() }
                return
            }
            guard ownsSeasonBookmark(request), !Task.isCancelled else { return }
            cancelSeasonBookmarkRecovery()
            if let episode = rememberedEpisode(in: request.season, bookmark: bookmark) {
                applyEpisodeRestoration(episode)
            }
        } catch {
            guard ownsSeasonBookmark(request), !Task.isCancelled else { return }
            // A failed read isn't a missing bookmark. Don't promote any
            // watched fallback until both sources are actually available.
            seasonBookmarkRecovery = .retryAvailable
        }
    }

    private func applyEpisodeRestoration(_ position: SeriesViewingPosition) {
        applyEpisodeRestoration(position.episode(in: episodes))
    }

    private func applyEpisodeRestoration(_ restoredEpisode: Episode?) {
        episodeRailRestorationID = restoredEpisode?.id
        if selectedEpisode?.id != restoredEpisode?.id {
            selectedEpisode = restoredEpisode
            invalidateSearchResultsForEpisodeChange()
        }
    }

    enum InitialSourceChoice: Equatable {
        case deferred, unavailable, openedMovie
        case openedEpisode(EpisodePlaybackCoordinate)
    }

    /// A browser handoff reveals sources for precisely the requested video.
    /// It doesn't resolve a stream, make a transfer, or consume a Resume tap.
    func openInitialSourceChoices(for preview: MediaPreview) -> InitialSourceChoice {
        guard offersPlaybackSources else { return .unavailable }
        guard !Task.isCancelled, !appState.isResettingAllData, let item = mediaItem else { return .deferred }
        guard DetailRefreshRetentionPolicy.shouldPreserveExistingContent(currentMediaItem: item, incomingPreview: preview)
        else { return .unavailable }
        if let requested = IMDbIdentifierPolicy.appScopedID(in: preview.id),
           let loaded = IMDbIdentifierPolicy.appScopedID(in: item.id), requested != loaded {
            return .unavailable
        }
        if item.type == .movie {
            guard preview.episodeId == nil, preview.seasonNumber == nil, preview.episodeNumber == nil else { return .unavailable }
            guard primaryPlaybackIdentity != nil else { return .deferred }
            showSourceChoices()
            return .openedMovie
        }
        guard !seriesOpeningReadFailed, seriesReturnRecovery == nil else { return .deferred }
        guard let episode = selectedEpisode,
              episode.seasonNumber == selectedSeason, episode.seasonNumber == preview.seasonNumber,
              episode.episodeNumber == preview.episodeNumber,
              let coordinate = EpisodePlaybackCoordinate(season: episode.seasonNumber, episode: episode.episodeNumber)
        else { return .unavailable }
        showSourceChoices()
        return .openedEpisode(coordinate)
    }

    /// Return immediately so Detail can reveal and anchor the picker while
    /// source discovery continues. An existing job is not restarted.
    func showSourceChoices() {
        guard primaryPlaybackIdentity != nil else { return }
        startTorrentSearch(allowRetained: true)
    }

    /// Bind only when the viewer actually opens Versions. Rebuilding the
    /// browser must not trigger discovery or reissue a previous row action.
    func bindVersionList(_ panel: DetailSourcePanelPresentation, origin: DetailBrowserOrigin?) async {
        guard !Task.isCancelled, panel.identity == primaryPlaybackIdentity else { return }
        torrentSearch.beginPickerPresentation()
        torrentSearch.onVersionEdit = nil
        guard let origin, let workspace = appState.relatedTitleNavigation.versions(for: origin),
              let revision = appState.browserWritebackRevision(in: origin.context),
              let search = currentTorrentSearchScope, currentMetadataConfiguration.yawfCatalog == nil else { return }
        workspace.owner = panel.id
        let edits = torrentSearch.versionEditRevision
        let authority = try? await appState.settingsManager.playbackTrackingAuthority()
        let local = (try? await appState.settingsManager.getBool(key: SettingsKeys.yawfStreamEnabled)) == false
        guard !Task.isCancelled, workspace.owner == panel.id, panel.identity == primaryPlaybackIdentity,
              search == currentTorrentSearchScope, appState.browserWritebackRevision(in: origin.context) == revision,
              appState.relatedTitleNavigation.versions(for: origin) === workspace else { return }
        guard local, let authority, !appState.isSwitchingYAWFViewingProfile else {
            workspace.saved = nil
            return
        }

        let scope = DetailVersionWorkspace.Scope(mediaID: panel.identity.mediaID, type: panel.identity.type,
            episodeID: panel.identity.episodeID, season: selectedEpisode?.seasonNumber,
            episode: selectedEpisode?.episodeNumber, generation: search.dataGeneration, authority: authority)
        if let (previous, position) = workspace.saved, previous == scope, edits == torrentSearch.versionEditRevision {
            torrentSearch.restoreVersionPosition(position)
        } else {
            workspace.saved = nil
        }
        torrentSearch.onVersionEdit = { [weak self, weak workspace] position in
            guard let self, let workspace, workspace.owner == panel.id,
                  panel.identity == self.primaryPlaybackIdentity, search == self.currentTorrentSearchScope,
                  self.appState.browserWritebackRevision(in: origin.context) == revision,
                  !self.appState.isSwitchingYAWFViewingProfile else { return }
            workspace.saved = position.map { (scope, $0) }
        }
        // A slow privacy read must not undo a filter or gesture made while
        // the sheet was already interactive.
        if edits != torrentSearch.versionEditRevision { torrentSearch.publishVersionEdit() }
    }

    func prepareEpisodeSourceSelection() async {
        guard !Task.isCancelled, let scope = currentTorrentSearchScope else { return }
        if activeTorrentSearchScope == scope {
            await waitForTorrentSearchToSettle()
        } else if retainsSearchResults(for: scope) {
            await refreshSourceFilters()
        } else {
            await searchTorrents()
        }
    }

    // MARK: 3D

    /// The title page's 3D toggle: show only 3D versions, let Play pick the best
    /// one, and search for 3D releases the normal search missed.
    var watchesIn3D: Bool { torrentSearch.threeDOnly }
    var threeDVersionCount: Int { torrentSearch.threeDVersionCount }
    private var threeDSearchedScope: TorrentSearchScope?

    func setWatchesIn3D(_ on: Bool) {
        guard on != torrentSearch.threeDOnly else { return }
        torrentSearch.setThreeDOnly(on)
        guard on, let scope = currentTorrentSearchScope, threeDSearchedScope != scope else { return }
        // A finished search didn't ask for "<title> 3D" yet; ask now.
        if activeTorrentSearchScope == scope { activeTorrentSearchScope = nil }
        startTorrentSearch()
    }

    func searchTorrents() async {
        await refreshOfflineServer()
        guard !Task.isCancelled else { return }
        startTorrentSearch()
        await waitForTorrentSearchToSettle()
    }

    private func waitForTorrentSearchToSettle() async {
        guard !Task.isCancelled, searchTask != nil else { return }
        // A provider can take longer to acknowledge cancellation than this
        // view lives. Await the model's search, not the provider task's exit.
        let id = UUID()
        let (signal, continuation) = AsyncStream<Void>.makeStream()
        torrentSearchWaiters[id] = continuation
        defer { torrentSearchWaiters.removeValue(forKey: id)?.finish() }
        var iterator = signal.makeAsyncIterator()
        _ = await iterator.next()
    }

    private func finishTorrentSearchWaiters() {
        let waiters = torrentSearchWaiters
        torrentSearchWaiters.removeAll()
        for waiter in waiters.values { waiter.finish() }
    }

    private var currentTorrentSearchScope: TorrentSearchScope? {
        guard let item = mediaItem else { return nil }
        let series = item.type == .series
        let mediaID = currentSearchContextMediaID ?? item.id
        return TorrentSearchScope(
            contextKey: searchContextKey(mediaID: mediaID, season: series ? selectedSeason : nil,
                episode: series ? selectedEpisode?.episodeNumber : nil),
            episodeID: series ? selectedEpisode?.id : nil, catalogOriginalTitle: item.catalogOriginalTitle,
            episodeAirYear: series ? selectedEpisode?.airDate.flatMap(ReleaseCalendarDay.init(rawValue:))?.year : nil,
            dataGeneration: appState.dataMutationGeneration)
    }

    private func retainsSearchResults(for scope: TorrentSearchScope) -> Bool {
        publishedTorrentSearchScope == scope && torrentSearch.didSearch && torrentSearch.hasRetainedResults
            && torrentSearch.lastSearchContextKey == scope.contextKey && torrentSearch.lastSearchEpisodeId == scope.episodeID
    }

    private var retryableSourceCacheKeys: [String] {
        guard let scope = currentTorrentSearchScope, publishedTorrentSearchScope == scope else { return [] }
        return torrentSearch.retryableCacheKeys(in: unverifiedSourceCacheKeys)
    }

    var canReviewFailedAvailability: Bool {
        guard torrentSearch.hasOtherVersions, !isDiscoveringSources, !unverifiedSourceCacheKeys.isEmpty,
              sourceLimitsFailure == nil, sourceSearchFailure == nil,
              let scope = currentTorrentSearchScope else { return false }
        return publishedTorrentSearchScope == scope
    }

    func reviewFailedAvailability(owner: UUID) {
        guard canReviewFailedAvailability else { return }
        torrentSearch.revealFailedChecks(unverifiedSourceCacheKeys, owner: owner)
    }

    func retrySourceAvailability() {
        guard let scope = currentTorrentSearchScope, publishedTorrentSearchScope == scope,
              activeTorrentSearchScope == nil, !isCheckingSourceAvailability else { return }
        let keys = retryableSourceCacheKeys
        guard !keys.isEmpty else { return }
        sourceDiscovery.retryUnverifiedCacheKeys(keys)
        startCacheEnrichment(scope: scope, revision: cacheEnrichmentRevision)
    }

    private func startTorrentSearch(allowRetained: Bool = false) {
        guard offersPlaybackSources else { return }
        guard let item = mediaItem, let scope = currentTorrentSearchScope else { return }
        guard activeTorrentSearchScope != scope else { return }
        if allowRetained, retainsSearchResults(for: scope) { return }
        if !allowRetained, torrentSearch.hasRetainedResults { torrentSearch.resetVersionPage() }
        cancelTorrentDiscovery()
        torrentSearch.clearResolvedReadyRejections()
        beginLoading(.torrentSearch)
        let revision = cacheEnrichmentRevision
        activeTorrentSearchScope = scope
        publishedTorrentSearchScope = nil

        let season: Int? = item.type == .series ? selectedSeason : nil
        let episode: Int? = item.type == .series ? selectedEpisode?.episodeNumber : nil
        let mediaIdentifier = currentSearchContextMediaID ?? item.id
        let displayQuery = PlaybackSourceQuery(
            imdbID: IMDbIdentifierPolicy.appScopedID(in: mediaIdentifier) ?? IMDbIdentifierPolicy.appScopedID(in: item.id),
            type: item.type, season: season, episode: episode, title: item.title, year: item.year,
            catalogOriginalTitle: scope.catalogOriginalTitle, episodeAirYear: scope.episodeAirYear)
        let isManualEpisode = manualEpisodeID != nil && manualEpisodeID == selectedEpisode?.id
        let sequel = YAWFEpisodeGuide.sequelSeason(mediaID: mediaIdentifier, episodeID: selectedEpisode?.id,
                                                    season: season, episode: episode)
        let query = sequel != nil && !isManualEpisode ? displayQuery.providerQuery : displayQuery
        let sources = PlaybackSourceSearch(local: indexerManager, server: isManualEpisode ? nil : yawfStreamProvider)

        searchTask = Task { [weak self] in
            defer { self?.finishTorrentSearch(scope: scope, revision: revision) }
            do {
                // The provisional list must honor saved limits even before any
                // provider or cache check returns.
                guard let options = await self?.readPickerSourceLimits(scope: scope, revision: revision),
                      self?.ownsTorrentDiscovery(scope: scope, revision: revision) == true else { return }
                // Count 3D versions against this search's title from its first
                // streamed row, not from when it finishes.
                self?.torrentSearch.setThreeDTitle(query.title)
                self?.torrentSearch.setSourceFilterOptions(options)
                let receive: PlaybackSourceBatchHandler = { [weak self] rows in
                    await self?.receiveSourceBatch(rows, scope: scope, revision: revision)
                }
                var results: [TorrentResult]
                if NetworkModeState.shared.mode == .offline {
                    // Never fan a LAN query out to device indexers or debrid cache checks.
                    guard self?.hasOfflineServer == true, let server = sources.server, query.imdbID != nil else { return }
                    results = try await server.searchServerSources(query, onBatch: receive)
                } else {
                    results = try await sources.search(query, onBatch: receive)
                }
                try Task.checkCancellation()
                guard let self else { return }
                if self.torrentSearch.threeDOnly, NetworkModeState.shared.mode != .offline {
                    let threeDQuery = ThreeDReleaseSearchPolicy.query(for: query)
                    let extra = (try? await sources.search(threeDQuery)) ?? []
                    try Task.checkCancellation()
                    results = ThreeDReleaseSearchPolicy.merging(extra, into: results, for: query)
                    self.threeDSearchedScope = scope
                }
                let ranking = (try? await PlayerSourcePreferences.load(settings: self.sourcePlaybackSettings)) ?? .init()
                results = await TorrentRanking.sortConcurrently(results, preferredQuality: ranking.quality,
                    preferCached: ranking.preferCached, preferAtmos: ranking.preferAtmos, hdrPreference: ranking.hdr)
                try Task.checkCancellation()
                // Ranking can suspend. Publish against the current saved
                // limits rather than restoring the pre-sort projection.
                guard let sourceFilterOptions = await self.readPickerSourceLimits(scope: scope, revision: revision),
                      self.ownsTorrentDiscovery(scope: scope, revision: revision) else { return }
                self.torrentSearch.setSourceFilterOptions(sourceFilterOptions)
                self.torrentSearch.setPrioritizesInstantPlayback(ranking.preferCached)
                if NetworkModeState.shared.mode == .offline {
                    results = results.filter { self.allowsSource($0) }
                }
                let enriched = self.sourceDiscovery.finishSearch(with: results, filters: self.torrentSearch.sourceFilterOptions)
                self.torrentSearch.setSearchResults(enriched, initialBatchSize: Self.torrentResultBatchSize)
                self.torrentSearch.markCompletedSearch(episodeId: scope.episodeID, contextKey: scope.contextKey)
                self.publishedTorrentSearchScope = scope
                self.finishLoadingIfNeeded(for: .torrentSearch)
                self.startCacheEnrichment(scope: scope, revision: revision)
            } catch is CancellationError {
                // Never publish a cancelled request as a completed catalog.
            } catch {
                guard let self, self.ownsTorrentDiscovery(scope: scope, revision: revision) else { return }
                // The source picker owns its search feedback. Publishing this
                // through the Detail alert can steal focus and clear the card
                // when the alert dismisses, even though the search is unchanged.
                self.lastSourceSearchFailure = (scope, AppError(error,
                    fallback: .indexer(.queryFailed(DetailErrorPresentationPolicy.displayMessage(for: error)))))
            }
        }
    }

    private func ownsTorrentDiscovery(scope: TorrentSearchScope, revision: UInt64) -> Bool {
        !Task.isCancelled && cacheEnrichmentRevision == revision && currentTorrentSearchScope == scope
    }

    private func receiveSourceBatch(_ rows: [TorrentResult], scope: TorrentSearchScope, revision: UInt64) {
        guard ownsTorrentDiscovery(scope: scope, revision: revision) else { return }
        let allowed = NetworkModeState.shared.mode == .offline ? rows.filter { allowsSource($0) } : rows
        if sourceDiscovery.receive(allowed, filters: torrentSearch.sourceFilterOptions) {
            publishReadySourceChoices()
        }
        startCacheEnrichment(scope: scope, revision: revision)
        finishCacheReadinessWaiters()
    }

    private func finishTorrentSearch(scope: TorrentSearchScope, revision: UInt64) {
        guard cacheEnrichmentRevision == revision else { return }
        if publishedTorrentSearchScope != scope {
            torrentSearch.discardReadySearchPreview()
            cancelCacheEnrichment()
            sourceDiscovery = DetailSourceDiscoveryBuffer()
        }
        searchTask = nil
        activeTorrentSearchScope = nil
        finishCacheReadinessWaiters()
        finishLoadingIfNeeded(for: .torrentSearch)
        finishTorrentSearchWaiters()
    }

    private func finishCacheReadinessWaiters() {
        let waiters = cacheReadinessWaiters
        cacheReadinessWaiters.removeAll()
        for waiter in waiters.values { waiter.finish() }
    }

    private func cancelTorrentDiscovery(keepingPublishedCacheChecks: Bool = false) {
        cacheEnrichmentRevision &+= 1
        searchTask?.cancel()
        searchTask = nil
        activeTorrentSearchScope = nil
        lastSourceSearchFailure = nil
        lastSourceLimitsFailure = nil
        sourceLimitsReadID = nil
        sourceLimitsRecoveryID = nil
        cancelCacheEnrichment()
        sourceDiscovery = DetailSourceDiscoveryBuffer()
        if !keepingPublishedCacheChecks || publishedTorrentSearchScope != currentTorrentSearchScope {
            unverifiedSourceCacheKeys = []
        }
        torrentSearch.discardReadySearchPreview()
        finishCacheReadinessWaiters()
        finishLoadingIfNeeded(for: .torrentSearch)
        finishTorrentSearchWaiters()
    }

    private func cancelCacheEnrichment() {
        cacheEnrichmentProbes.cancelAll()
        if isCheckingSourceAvailability { isCheckingSourceAvailability = false }
    }

    private func startCacheEnrichment(scope: TorrentSearchScope, revision: UInt64) {
        guard NetworkModeState.shared.mode != .offline else { return }
        let now = ContinuousClock.now
        guard ownsTorrentDiscovery(scope: scope, revision: revision), cacheEnrichmentProbes.canStart(at: now) else { return }
        let batch = sourceDiscovery.nextCacheBatch(limit: PlaybackSourceCacheFlights.batchSize)
        guard !batch.isEmpty else {
            if cacheEnrichmentProbes.isEmpty, isCheckingSourceAvailability { isCheckingSourceAvailability = false }
            return
        }

        if !isCheckingSourceAvailability { isCheckingSourceAvailability = true }
        cacheEnrichmentProbes.start(batch, at: now, wake: { [weak self] in
            await self?.startCacheEnrichment(scope: scope, revision: revision)
        }) { [debridManager, weak self] id in
            let results = try? await debridManager.checkCacheAcrossServices(hashes: batch, onCachedBatch: { [weak self] hits in
                await self?.receiveSourceCache(hits, probeID: id, scope: scope, revision: revision)
            })
            await self?.completeCacheEnrichment(results, probeID: id, scope: scope, revision: revision)
        }
    }

    private func completeCacheEnrichment(_ results: PlaybackSourceCacheResults?, probeID: UUID,
                                         scope: TorrentSearchScope, revision: UInt64) {
        guard ownsTorrentDiscovery(scope: scope, revision: revision),
              let batch = cacheEnrichmentProbes.hashes(for: probeID) else { return }
        if let results { receiveSourceCache(results, probeID: probeID, scope: scope, revision: revision) }
        cacheEnrichmentProbes.finish(probeID)
        let requested = Set(batch)
        var unverified = unverifiedSourceCacheKeys.subtracting(requested)
        unverified.formUnion(sourceDiscovery.unverifiedCacheKeys(in: batch))
        if unverified != unverifiedSourceCacheKeys { unverifiedSourceCacheKeys = unverified }
        sourceDiscovery.completeCacheBatch(requested)
        startCacheEnrichment(scope: scope, revision: revision)
        finishCacheReadinessWaiters()
    }

    private func receiveSourceCache(_ results: PlaybackSourceCacheResults, probeID: UUID,
                                    scope: TorrentSearchScope, revision: UInt64) {
        guard ownsTorrentDiscovery(scope: scope, revision: revision),
              let batch = cacheEnrichmentProbes.hashes(for: probeID) else { return }
        let requested = Set(batch)
        let assessed = results.filter { requested.contains($0.key) }
        guard !assessed.isEmpty else { return }
        let update = sourceDiscovery.applyCache(assessed)
        if activeTorrentSearchScope == nil {
            torrentSearch.updateCacheStatus(update.results)
        } else if update.hasNewReadyRows {
            publishReadySourceChoices()
        }
        finishCacheReadinessWaiters()
    }

    private func publishReadySourceChoices() {
        torrentSearch.showReadySearchPreview(sourceDiscovery.readyRows, limit: Self.torrentResultBatchSize)
    }

    @MainActor
    private final class ReadySettingsChange {
        var routeRevision: UInt64 = 0
        var limitsRevision: UInt64 = 0
    }

    func refreshInFlightReadySourcePreview() {
        guard activeTorrentSearchScope != nil else { return }
        publishReadySourceChoices()
    }

    func findInstantTorrent(timeout: Duration = .seconds(12)) async -> TorrentResult? {
        startTorrentSearch(allowRetained: true)
        return await bestCachedTorrent(timeout: timeout)
    }

    func resolvePrimaryPlaybackSource(
        isExplicitResume: Bool = false,
        historyCommitFence: ResumeHistoryCommitFence? = nil
    ) async -> DetailPrimaryPlaybackSource {
        guard let identity = primaryPlaybackIdentity else { return .superseded }
        let generation = appState.dataMutationGeneration
        func stillSelected() -> Bool {
            !Task.isCancelled && primaryPlaybackIdentity == identity && appState.dataMutationGeneration == generation
                && !appState.isResettingAllData
        }
        if isExplicitResume, let history = primaryPlaybackHistory,
           let savedSource = WatchProgressResumePolicy.savedSource(for: history),
           let item = mediaItem {
            // A saved copy identifies a particular cut. Use the same final
            // file and checkpoint validation as Continue Watching.
            let isSavedDownload = savedSource == .download
            if savedSource == .directLink, activeTorrentSearchScope != nil {
                cancelTorrentDiscovery()
            }
            let preview = previewContext ?? MediaPreview(id: identity.mediaID, type: identity.type, title: item.title)
            do {
                guard let request = try await appState.resolveContinueWatchingSession(history: history, preview: preview,
                    requiresCurrentCheckpoint: true, historyCommitFence: historyCommitFence),
                    let position = request.initialContinueWatchingResume else {
                    throw isSavedDownload ? ContinueWatchingResumeError.savedDownloadUnavailable : .savedSourceUnavailable
                }
                guard stillSelected() else { return .superseded }
                if isSavedDownload {
                    downloadedPrimaryReadRevision &+= 1
                    downloadedPrimaryIdentity = identity
                }
                return .savedResume(request.stream, position: position)
            } catch is CancellationError {
                return .superseded
            } catch let error as ContinueWatchingResumeError {
                guard stillSelected() else { return .superseded }
                guard isSavedDownload else { return .savedResumeFailed(error) }
                switch error {
                case .savedDownloadUnavailable, .playbackModeUnavailable:
                    downloadedPrimaryReadRevision &+= 1
                    downloadedPrimaryIdentity = nil
                    if case .playbackModeUnavailable(let mode) = error { return .savedDownloadUnavailable(mode: mode) }
                    return .savedDownloadUnavailable(mode: nil)
                case .downloadLibraryUnavailable: return .downloadLibraryUnavailable
                default: return .savedResumeFailed(error)
                }
            } catch {
                guard stillSelected() else { return .superseded }
                return .savedResumeFailed(isSavedDownload ? .savedDownloadUnavailable : .savedSourceUnavailable)
            }
        }
        // A bookmark can outlive its source. Verify the displayed cut and
        // position after finding a new file or link, not before the search.
        let shown = isExplicitResume ? primaryPlaybackHistory : nil
        let episode = identity.type == .series ? selectedEpisode : nil
        func confirmResume() async -> DetailPrimaryPlaybackSource? {
            guard isExplicitResume, let historyCommitFence else { return nil }
            guard let shown, let position = WatchProgressResumePolicy.resumeTime(for: shown) else {
                return .savedResumeFailed(.checkpointUnconfirmed)
            }
            do {
                try await historyCommitFence.readForCommit {
                    let current = try await PlaybackResumeCheckpointLookup.history(
                        in: appState.database, mediaID: shown.mediaId, episodeID: shown.episodeId,
                        catalogEpisode: episode, afterSubmittedWrites: appState.playbackCheckpointQueue)
                    guard let current, current.id == shown.id, current.mediaId == shown.mediaId,
                          current.episodeId == shown.episodeId, current.episodeInterval == shown.episodeInterval,
                          current.recoveryContextJSON == shown.recoveryContextJSON,
                          current.downloadedCopyFingerprint == shown.downloadedCopyFingerprint,
                          WatchProgressResumePolicy.resumeTime(for: current) == position else {
                        throw ContinueWatchingResumeError.checkpointUnconfirmed
                    }
                }
                return stillSelected() ? nil : .superseded
            } catch {
                return stillSelected() ? .savedResumeFailed(.checkpointUnconfirmed) : .superseded
            }
        }

        let deadline = ContinuousClock.now + DetailInstantPlayback.foregroundBudget
        let promisedLocalCopy = hasDownloadedPrimaryCopy
        let local: PrimaryDownloadAdmission
        let downloadCheckDeferred: Bool
        if isExplicitResume {
            local = await primaryDownloadAdmission()
            downloadCheckDeferred = false
        } else {
            let grace = promisedLocalCopy ? DetailInstantPlayback.readyLinkBudget : DetailInstantPlayback.downloadCheckGrace
            do {
                local = try await AutomaticPlaybackSourceBudget.resolveLink(
                    until: min(deadline, ContinuousClock.now + grace)
                ) {
                    await self.primaryDownloadAdmission()
                }
                downloadCheckDeferred = false
            } catch PlayerEpisodeContinuationError.readyLinkTimedOut {
                // A slow file check is neither a playable local copy nor a
                // confirmed miss. Ordinary Play can try already-ready links;
                // Resume must not replace the viewer's saved cut this way.
                local = .libraryUnavailable
                downloadCheckDeferred = true
            } catch {
                return stillSelected() ? .downloadLibraryUnavailable : .superseded
            }
        }
        guard stillSelected() else { return .superseded }
        // Reconcile the visible cue too, in case the file was removed since
        // the card last checked. The tap never trusts the published badge.
        downloadedPrimaryReadRevision &+= 1
        let unsupportedDownloadMode: PlayerPlaybackMode?
        switch local {
        case .playable(let stream):
            downloadedPrimaryIdentity = identity
            if let failure = await confirmResume() { return failure }
            return .downloaded(stream)
        case .unsupported(let mode):
            unsupportedDownloadMode = mode
        case .missing:
            unsupportedDownloadMode = nil
        case .settingsUnavailable:
            downloadedPrimaryIdentity = nil
            return .playbackSettingsUnavailable
        case .libraryUnavailable:
            // The current Play action may explicitly promise no streaming.
            // A timeout cannot turn that promise into an online handoff.
            guard downloadCheckDeferred, !promisedLocalCopy else { return .downloadLibraryUnavailable }
            unsupportedDownloadMode = nil
        case .superseded:
            return .superseded
        }
        if !downloadCheckDeferred { downloadedPrimaryIdentity = nil }
        guard offersPlaybackSources else { return .noInstantSource }
        startTorrentSearch(allowRetained: true)
        guard stillSelected() else { return .superseded }
        let searchRevision = cacheEnrichmentRevision
        func ownsSourceSearch() -> Bool {
            stillSelected() && searchRevision == cacheEnrichmentRevision
        }
        let settings = appState.settingsManager
        let settingsChange = ReadySettingsChange()
        let limitsObservation = NotificationCenter.default.addObserver(forName: .sourceFilterOptionsDidChange,
            object: settings, queue: .main) { [weak self, weak settingsChange] _ in
            MainActor.assumeIsolated {
                guard let settingsChange else { return }
                settingsChange.limitsRevision &+= 1
                self?.finishCacheReadinessWaiters()
            }
        }
        defer { NotificationCenter.default.removeObserver(limitsObservation) }
        #if os(visionOS)
        let observation = NotificationCenter.default.addObserver(forName: .sourcePickerRouteDidChange,
            object: settings, queue: .main) { [weak self, weak settingsChange] _ in
            MainActor.assumeIsolated {
                guard let settingsChange else { return }
                settingsChange.routeRevision &+= 1
                self?.finishCacheReadinessWaiters()
            }
        }
        defer { NotificationCenter.default.removeObserver(observation) }
        #endif
        let initialLimitsRevision = settingsChange.limitsRevision
        let readyDeadline = isExplicitResume ? ContinuousClock.now + DetailInstantPlayback.foregroundBudget : deadline
        let preferences: PlayerSourcePreferences
        do {
            preferences = try await PlayerPlaybackSettingsRead.value(
                until: min(readyDeadline, ContinuousClock.now + PlayerPlaybackSettingsRead.budget)
            ) {
                try await PlayerSourcePreferences.load(settings: settings)
            }
        } catch {
            return ownsSourceSearch() ? .playbackSettingsUnavailable : .superseded
        }
        let readPlaybackRoute: @Sendable () async throws -> ReadyPlaybackModePolicy? = {
            #if os(visionOS)
            let externalPlayer = isExplicitResume ? nil
                : try? await settings.getString(key: SettingsKeys.externalPlayerApp)
            let raw = try await settings.getString(key: SettingsKeys.playerPlaybackMode)
            return ReadyPlaybackModePolicy(mode: PlayerPlaybackMode.resolved(raw),
                allowsExternalPlayback: ExternalPlayerApp.fromStoredValue(externalPlayer) != .builtIn)
            #else
            return nil
            #endif
        }
        var routePolicy: ReadyPlaybackModePolicy?
        var checkedRouteRevision: UInt64?
        var checkedLimitsRevision: UInt64?
        guard ownsSourceSearch() else { return .superseded }
        if initialLimitsRevision == settingsChange.limitsRevision {
            applySourceFilters(preferences.filters, resumeChecks: true)
            checkedLimitsRevision = initialLimitsRevision
        }
        var unavailableSourceMode: PlayerPlaybackMode?
        var rankingSettingsReadFailed = false
        func retainPlaybackRoute(_ confirmed: ReadyPlaybackModePolicy?, revision: UInt64) {
            if confirmed != routePolicy { unavailableSourceMode = nil }
            routePolicy = confirmed
            checkedRouteRevision = revision
        }
        func refreshBeforeRanking(until limit: ContinuousClock.Instant) async -> Bool {
            // A settings change can admit an already delivered release or
            // enqueue a previously excluded cache check. Don't wait for an
            // indexer to return again, or rank against the pre-save limits.
            while checkedLimitsRevision != settingsChange.limitsRevision || checkedRouteRevision != settingsChange.routeRevision {
                let limitsRevision = settingsChange.limitsRevision
                let routeRevision = settingsChange.routeRevision
                do {
                    if limitsRevision != checkedLimitsRevision {
                        let current = try await AutomaticPlaybackSourceBudget.resolveLink(until: limit) {
                            try await SourceFilterOptions.load(settings: settings)
                        }
                        guard ownsSourceSearch(), ContinuousClock.now < limit else { return false }
                        guard limitsRevision == settingsChange.limitsRevision else { continue }
                        if current != torrentSearch.sourceFilterOptions { unavailableSourceMode = nil }
                        applySourceFilters(current, resumeChecks: true)
                        checkedLimitsRevision = limitsRevision
                    }
                    if routeRevision != checkedRouteRevision {
                        let current = try await AutomaticPlaybackSourceBudget.resolveLink(until: limit,
                            operation: readPlaybackRoute)
                        guard ownsSourceSearch(), ContinuousClock.now < limit else { return false }
                        guard routeRevision == settingsChange.routeRevision else { continue }
                        retainPlaybackRoute(current, revision: routeRevision)
                    }
                } catch {
                    guard ownsSourceSearch(), ContinuousClock.now < limit else { return false }
                    guard limitsRevision == settingsChange.limitsRevision,
                          routeRevision == settingsChange.routeRevision else { continue }
                    rankingSettingsReadFailed = true
                    unavailableSourceMode = nil
                    return false
                }
            }
            rankingSettingsReadFailed = false
            return true
        }
        func allowsAutomaticSource(_ source: TorrentResult) -> Bool {
            guard !hasNoFileForSelectedEpisode(source) else { return false }
            let context: SourcePickerPlaybackContext = isExplicitResume ? .recovery : .title
            if torrentSearch.hasObservedNativeRejection(for: source, route: routePolicy, context: context) {
                unavailableSourceMode = .apple
                return false
            }
            if let mode = routePolicy?.unavailableMode(forKnownDirect: source, filters: torrentSearch.sourceFilterOptions) {
                unavailableSourceMode = mode
                return false
            }
            return true
        }
        let nextAlternate: DetailInstantPlayback.ReadyAlternate?
        if isExplicitResume {
            nextAlternate = nil
        } else {
            nextAlternate = { preferred, attempted, scope, linkDeadline in
                await self.waitForReadyTorrent(preferences: preferences, excluding: attempted, deadline: linkDeadline,
                    beforeRanking: refreshBeforeRanking,
                    isEligible: {
                        (AutomaticPlaybackSourceBudget.canUseDirectFallback($0, whileWaitingFor: preferred, scope: scope)
                            || AutomaticPlaybackSourceBudget.confirmedBackupProvider(for: $0, whileWaitingFor: preferred) != nil)
                            && allowsAutomaticSource($0)
                    }, ownsSelection: ownsSourceSearch)
            }
        }
        var outcome = await DetailInstantPlayback.resolve(
            deadline: readyDeadline,
            nextReady: { attempted in
                await self.waitForReadyTorrent(preferences: preferences, excluding: attempted, deadline: readyDeadline,
                    beforeRanking: refreshBeforeRanking, isEligible: allowsAutomaticSource, ownsSelection: ownsSourceSearch)
            },
            nextAlternate: nextAlternate,
            stillSelected: ownsSourceSearch,
            refreshPlaybackRoute: { ownsReply in
                while ownsReply() {
                    let revision = settingsChange.routeRevision
                    let confirmed = try await readPlaybackRoute()
                    guard ownsReply() else { throw CancellationError() }
                    guard revision == settingsChange.routeRevision else { continue }
                    retainPlaybackRoute(confirmed, revision: revision)
                    return
                }
                throw CancellationError()
            },
            unavailablePlaybackMode: { routePolicy?.unavailableMode(for: $0) },
            onUnsupportedReadyFile: { source, stream, mode in
                self.torrentSearch.recordResolvedReadyRejection(for: source, resolved: stream, mode: mode)
            },
            resolveCachedBackup: { source, service, ownsLink in
                await self.resolveStream(torrent: source, intent: .readyOnly, automatic: true,
                    confirmedBackupProvider: service, stillSelected: ownsLink)
            },
            resolveSource: { source, ownsLink in
                await self.resolveStream(torrent: source, intent: .readyOnly, automatic: true,
                    preferringReadyFile: { stream, filters in
                        // A newer setting will be read by the final admission
                        // check. Never pursue more providers for the old route.
                        guard ownsSourceSearch(), checkedRouteRevision == settingsChange.routeRevision,
                              let routePolicy, routePolicy.mode == .apple else { return true }
                        return routePolicy.prefersReadyFile(stream, filters: filters)
                    }, stillSelected: ownsLink)
            }
        )
        guard ownsSourceSearch() else { return .superseded }
        if rankingSettingsReadFailed {
            switch outcome {
            case .noInstantSource, .resolutionFailed: return .playbackSettingsUnavailable
            default: break
            }
        }
        if let unavailableSourceMode {
            switch outcome {
            case .noInstantSource, .resolutionFailed:
                outcome = .noReadySourceForPlaybackMode(unavailableSourceMode)
            default: break
            }
        }
        if case .instant(let stream, _) = outcome {
            if let failure = await confirmResume() { return failure }
            guard ownsSourceSearch() else { return .superseded }
            debridResolver.appendStreamIfNeeded(stream)
            lastFailedTorrent = nil
        } else if downloadCheckDeferred {
            switch outcome {
            case .noInstantSource, .noReadySourceForPlaybackMode, .resolutionFailed:
                return .downloadLibraryUnavailable
            default: break
            }
        } else if let unsupportedDownloadMode, routePolicy?.mode == unsupportedDownloadMode {
            switch outcome {
            case .noInstantSource, .noReadySourceForPlaybackMode, .resolutionFailed:
                return .noPlayableDownloadOrReadySource(unsupportedDownloadMode)
            default: break
            }
        }
        return outcome
    }

    func resolvedReadyFileRejectionHandler(for source: TorrentResult, requiresAppleExpanded: Bool = false)
        -> @MainActor (StreamInfo, PlayerPlaybackMode) -> Void {
        let scope = currentTorrentSearchScope
        let revision = cacheEnrichmentRevision
        return { [weak self] stream, mode in
            guard let self, let scope, self.ownsTorrentDiscovery(scope: scope, revision: revision) else { return }
            self.torrentSearch.recordResolvedReadyRejection(for: source, resolved: stream, mode: mode,
                requiresAppleExpanded: requiresAppleExpanded)
        }
    }

    /// Direct and already-confirmed sources don't have to wait for unknown
    /// rows. If none is ready, wait for the first admitted hit (or completion)
    /// without canceling the remaining checks for the source list.
    func bestCachedTorrent(timeout: Duration = .seconds(12)) async -> TorrentResult? {
        guard let scope = currentTorrentSearchScope else { return nil }
        let revision = cacheEnrichmentRevision
        let deadline = ContinuousClock.now.advanced(by: timeout)
        let settings = sourcePlaybackSettings
        guard let preferences = try? await PlayerPlaybackSettingsRead.value(until: deadline, read: {
            try await PlayerSourcePreferences.load(settings: settings)
        }),
              ownsTorrentDiscovery(scope: scope, revision: revision) else { return nil }
        applySourceFilters(preferences.filters, resumeChecks: true)
        return await waitForReadyTorrent(preferences: preferences, excluding: [], deadline: deadline) {
            self.ownsTorrentDiscovery(scope: scope, revision: revision)
        }
    }

    private func rankedInstantTorrent(preferences: PlayerSourcePreferences,
                                      excluding attempted: Set<DetailInstantSourceIdentity>,
                                      isEligible: (TorrentResult) -> Bool) -> TorrentResult? {
        guard let scope = currentTorrentSearchScope else { return nil }
        let results: [TorrentResult]
        if activeTorrentSearchScope == scope {
            results = SourceFilterPolicy.filtered(sourceDiscovery.readyRows, options: torrentSearch.sourceFilterOptions)
        } else if publishedTorrentSearchScope == scope {
            results = torrentSearch.allResultsSnapshot
        } else { return nil }
        return DetailPlaybackSelectionPolicy.bestCachedResult(from: results,
            preferredQuality: preferences.quality, preferCached: preferences.preferCached,
            preferAtmos: preferences.preferAtmos, hdrPreference: preferences.hdr, excluding: attempted,
            isEligible: isEligible)
    }

    private func waitForReadyTorrent(preferences: PlayerSourcePreferences,
        excluding attempted: Set<DetailInstantSourceIdentity>, deadline: ContinuousClock.Instant,
        beforeRanking: ((ContinuousClock.Instant) async -> Bool)? = nil,
        isEligible: (TorrentResult) -> Bool = { _ in true },
        ownsSelection: () -> Bool
    ) async -> TorrentResult? {
        while ownsSelection(), ContinuousClock.now < deadline {
            if let beforeRanking {
                guard await beforeRanking(deadline), ownsSelection(), ContinuousClock.now < deadline else { return nil }
            }
            if let ready = rankedInstantTorrent(preferences: preferences, excluding: attempted, isEligible: isEligible) {
                return ready
            }
            let remaining = ContinuousClock.now.duration(to: deadline)
            guard remaining > .zero, searchTask != nil || isCheckingSourceAvailability else { return nil }
            let id = UUID()
            let (signal, continuation) = AsyncStream<Void>.makeStream()
            cacheReadinessWaiters[id] = continuation
            let readiness = Task { for await _ in signal {} }
            defer {
                cacheReadinessWaiters.removeValue(forKey: id)?.finish()
                readiness.cancel()
            }
            let outcome = await DetailTaskTimeoutPolicy.wait(for: readiness, timeout: remaining)
            guard outcome == .completed else { return nil }
        }
        return nil
    }

    func resolveStream(torrent: TorrentResult, intent: SourcePlaybackIntent? = nil) async -> StreamInfo? {
        let intent = intent ?? (torrent.isInstantPlaybackCandidate ? .readyOnly : .waitForTransfer)
        guard case .ready(let stream) = await resolveManualPlaybackSource(torrent: torrent, intent: intent) else { return nil }
        return stream
    }

    func cancelManualSourceResolution() {
        manualSourceResolutionRevision &+= 1
        readyLinkFailure = nil
        finishLoadingIfNeeded(for: .streamResolution)
    }

    private struct ReadyLinkFailure: Equatable {
        let source: TorrentResult.ID
        let selection: DetailPrimaryPlaybackIdentity
        let request: UInt64
        let search: UInt64
    }

    struct ReadyAlternative {
        let version: TorrentResult
        let current: @MainActor () -> TorrentResult?
    }

    /// Offer a different ready version only for a failed link lookup, not
    /// for a resume, player admission, or settings error after resolution.
    func readyAlternative(after failed: TorrentResult.ID, context: SourcePickerPlaybackContext) -> ReadyAlternative? {
        guard let failure = readyLinkFailure, failure.source == failed, ownsReadyFailure(failure),
              let version = torrentSearch.readyAlternative(after: failed, context: context) else { return nil }
        return ReadyAlternative(version: version) { [weak self] in
            guard let self, self.readyLinkFailure == failure, self.ownsReadyFailure(failure),
                  self.torrentSearch.readyAlternative(after: failed, context: context)?.id == version.id
            else { return nil }
            return self.torrentSearch.currentReadySelection(matching: version)
        }
    }

    private func ownsReadyFailure(_ failure: ReadyLinkFailure) -> Bool {
        guard failure.request == manualSourceResolutionRevision, failure.search == cacheEnrichmentRevision,
              failure.selection == primaryPlaybackIdentity, !appState.isResettingAllData,
              !appState.isSwitchingYAWFViewingProfile, sourceSearchFailure == nil, sourceLimitsFailure == nil,
              let scope = currentTorrentSearchScope else { return false }
        return scope == activeTorrentSearchScope || scope == publishedTorrentSearchScope
    }

    func resolveManualPlaybackSource(torrent: TorrentResult, intent: SourcePlaybackIntent,
                                     choice: TorrentSearchState.ManualVersionChoice? = nil,
                                     preferringReadyFile: SourcePickerReadyFilePreference? = nil,
                                     readyLinkBudget: Duration = AutomaticPlaybackSourceBudget.readyLink) async -> DetailManualPlaybackSource {
        guard !Task.isCancelled, !appState.isResettingAllData else { return .superseded }
        manualSourceResolutionRevision &+= 1
        let revision = manualSourceResolutionRevision
        readyLinkFailure = nil
        let attempt = primaryPlaybackIdentity.map {
            ReadyLinkFailure(source: torrent.id, selection: $0, request: revision, search: cacheEnrichmentRevision)
        }
        let generation = operationGeneration
        let dataGeneration = appState.dataMutationGeneration
        let mediaID = mediaItem?.id
        let episodeID = selectedEpisode?.id
        @MainActor @Sendable func ownsResolution() -> Bool {
            !Task.isCancelled && manualSourceResolutionRevision == revision && operationGeneration == generation
                && appState.dataMutationGeneration == dataGeneration && !appState.isResettingAllData
                && mediaItem?.id == mediaID && selectedEpisode?.id == episodeID
        }

        // Only the foreground owner publishes loading or admits a stream.
        // A provider that ignores cancellation must not hold either open.
        beginLoading(.streamResolution)
        defer { if manualSourceResolutionRevision == revision { finishLoadingIfNeeded(for: .streamResolution) } }
        let stream: StreamInfo?
        if intent == .readyOnly {
            let deadline = ContinuousClock.now + readyLinkBudget
            do {
                stream = try await AutomaticPlaybackSourceBudget.resolveLink(until: deadline) {
                    await self.resolveStream(torrent: torrent, intent: intent, automatic: false,
                        choice: choice, readyAttempt: attempt,
                        preferringReadyFile: preferringReadyFile,
                        stillSelected: { ownsResolution() && ContinuousClock.now < deadline })
                }
            } catch PlayerEpisodeContinuationError.readyLinkTimedOut {
                guard ownsResolution() else { return .superseded }
                readyLinkFailure = attempt
                return .readyLinkTimedOut
            } catch {
                return ownsResolution() ? .failed : .superseded
            }
        } else {
            stream = await resolveStream(torrent: torrent, intent: intent, automatic: false, choice: choice,
                                         stillSelected: ownsResolution)
        }
        guard ownsResolution() else { return .superseded }
        guard let stream else { return .failed }
        debridResolver.appendStreamIfNeeded(stream)
        lastFailedTorrent = nil
        return .ready(stream)
    }

    #if os(visionOS)
    /// Use the same delayed alternate as one-tap Play, without a new search.
    /// A fast preferred answer leaves the unissued alternative for a later
    /// opening failure. Two lookups on the same provider must stay serial.
    func resolveOpeningChoice(_ preferred: TorrentResult, alternate: TorrentResult?,
                              deadline: ContinuousClock.Instant,
                              ownsOpening: @escaping @MainActor () -> Bool,
                              accepts: @escaping @MainActor (StreamInfo) -> Bool) async
        -> (source: DetailPrimaryPlaybackSource, usedAlternate: Bool) {
        let generation = operationGeneration
        let dataGeneration = appState.dataMutationGeneration
        let route = ReadyPlaybackModePolicy(mode: .apple, allowsExternalPlayback: false)
        let canOverlap = preferred.requiresDebridResolution && alternate.map {
            AutomaticPlaybackSourceBudget.canUseDirectFallback($0, whileWaitingFor: preferred, scope: .anyKnownFormat)
                || AutomaticPlaybackSourceBudget.confirmedBackupProvider(for: $0, whileWaitingFor: preferred) != nil
        } == true
        let now = ContinuousClock.now
        let limit = alternate != nil && !canOverlap ? now + now.duration(to: deadline) / 2 : deadline
        var usedAlternate = false
        let result = await DetailInstantPlayback.resolve(
            deadline: limit,
            nextReady: { $0.isEmpty ? preferred : nil },
            nextAlternate: { _, _, _, _ in canOverlap ? alternate : nil },
            stillSelected: {
                self.operationGeneration == generation && self.appState.dataMutationGeneration == dataGeneration
                    && !self.appState.isResettingAllData && ownsOpening()
            },
            unavailablePlaybackMode: { accepts($0) ? nil : .apple },
            resolveCachedBackup: { source, provider, ownsLink in
                usedAlternate = true
                return await self.resolveStream(torrent: source, intent: .readyOnly, automatic: true,
                    confirmedBackupProvider: provider, stillSelected: ownsLink)
            },
            resolveSource: { source, ownsLink in
                if PlaybackSourceIdentity(source) != PlaybackSourceIdentity(preferred) { usedAlternate = true }
                return await self.resolveStream(torrent: source, intent: .readyOnly, automatic: true,
                    preferringReadyFile: { route.prefersReadyFile($0, filters: $1) }, stillSelected: ownsLink)
            })
        return (result, usedAlternate)
    }
    #endif

    private func resolveStream(torrent: TorrentResult, intent: SourcePlaybackIntent, automatic: Bool,
                               choice: TorrentSearchState.ManualVersionChoice? = nil,
                               readyAttempt: ReadyLinkFailure? = nil,
                               confirmedBackupProvider: DebridServiceType? = nil,
                               preferringReadyFile: SourcePickerReadyFilePreference? = nil,
                               stillSelected: @MainActor () -> Bool) async -> StreamInfo? {
        guard allowsSource(torrent) else { return nil }
        let resolveGeneration = operationGeneration
        let sourceListRevision = cacheEnrichmentRevision
        let sourceScope = currentTorrentSearchScope
        let expectedMediaID = mediaItem?.id
        let resolvesSeriesEpisode = mediaItem?.type == .series
        let expectedEpisodeID = resolvesSeriesEpisode ? selectedEpisode?.id : nil
        func ownsSource() -> Bool {
            !Task.isCancelled && stillSelected() && resolveGeneration == operationGeneration
                && expectedMediaID == mediaItem?.id && (!resolvesSeriesEpisode || expectedEpisodeID == selectedEpisode?.id)
        }
        func releaseLocalStream(_ stream: StreamInfo) async {
            if let context = stream.recoveryContext, context.effectiveResolutionAuthority == .localDebrid {
                await debridManager.cleanupRemoteTransfer(from: context)
            }
        }
        var requestingLink = false
        do {
            let filters = try await sourceFilterOptionsFromSettings()
            guard ownsSource() else { return nil }
            if let confirmedBackupProvider {
                guard automatic, intent == .readyOnly, torrent.requiresDebridResolution, torrent.isCached,
                      torrent.resolutionAuthority == .localDebrid,
                      torrent.readyPlaybackServiceName == confirmedBackupProvider.rawValue else { return nil }
            }
            applySourceFilters(filters)
            guard torrentSearch.admitsRelease(torrent, limits: filters, choice: automatic ? nil : choice, intent: intent)
            else { throw SourceFilterError.excluded }

            if let stream = torrent.directPlaybackStream(mediaID: currentMediaIdentifier ?? mediaItem?.id,
                type: mediaItem?.type,
                season: resolvesSeriesEpisode ? selectedEpisode?.seasonNumber : nil,
                episode: resolvesSeriesEpisode ? selectedEpisode?.episodeNumber : nil) {
                guard SourceFilterPolicy.shouldKeepResolved(stream, options: filters) else { throw SourceFilterError.excluded }
                return stream.claiming3D(from: torrent.title, catalogueTitle: torrentSearch.threeDTitle)
            }

            let provider = intent == .readyOnly ? torrent.readyPlaybackServiceName : torrent.cachedOnService
            let preferredService = provider.flatMap(DebridServiceType.init(rawValue:))
            let seasonNumber = mediaItem?.type == .series ? selectedEpisode?.seasonNumber : nil
            let episodeNumber = mediaItem?.type == .series ? selectedEpisode?.episodeNumber : nil
            let stream: StreamInfo
            requestingLink = true
            switch torrent.resolutionAuthority {
            case .localDebrid:
                let preference: (@MainActor @Sendable (StreamInfo) -> Bool)?
                if let preferringReadyFile {
                    preference = { preferringReadyFile($0, filters) }
                } else {
                    preference = nil
                }
                let displayID = currentMediaIdentifier ?? mediaItem?.id
                let sequel = YAWFEpisodeGuide.sequelSeason(mediaID: displayID, episodeID: selectedEpisode?.id,
                                                           season: seasonNumber, episode: episodeNumber)
                let resolvedStream = if let confirmedBackupProvider {
                    try await debridManager.resolveConfirmedInstantStream(hash: torrent.infoHash,
                        service: confirmedBackupProvider, magnetURI: torrent.magnetURI,
                        seasonNumber: sequel ?? seasonNumber, episodeNumber: episodeNumber)
                } else if intent == .readyOnly {
                    try await debridManager.resolveInstantStream(hash: torrent.infoHash,
                        preferredService: preferredService, magnetURI: torrent.magnetURI,
                        seasonNumber: sequel ?? seasonNumber, episodeNumber: episodeNumber,
                        preferringReadyFile: preference)
                } else {
                    try await debridManager.resolveStream(hash: torrent.infoHash,
                        preferredService: preferredService, magnetURI: torrent.magnetURI,
                        seasonNumber: sequel ?? seasonNumber, episodeNumber: episodeNumber)
                }
                stream = attachRecoveryContext(
                    to: resolvedStream,
                    torrent: torrent,
                    preferredService: preferredService,
                    seasonNumber: seasonNumber,
                    episodeNumber: episodeNumber,
                    sequelParentID: sequel == nil ? nil : displayID,
                    retainsReadyTransferForPlayback: true
                )
            case .yawfStream:
                guard intent == .waitForTransfer || torrent.isInstantPlaybackCandidate else {
                    throw DebridError.fileNotReady("The server did not confirm a ready copy.")
                }
                if intent == .readyOnly {
                    stream = try await yawfStreamProvider.resolveReadyStream(infoHash: torrent.infoHash,
                        preferredService: preferredService, mediaID: currentMediaIdentifier ?? mediaItem?.id,
                        mediaType: mediaItem?.type, seasonNumber: seasonNumber, episodeNumber: episodeNumber)
                } else {
                    stream = try await yawfStreamProvider.resolveStream(infoHash: torrent.infoHash,
                        preferredService: preferredService, mediaID: currentMediaIdentifier ?? mediaItem?.id,
                        mediaType: mediaItem?.type, seasonNumber: seasonNumber, episodeNumber: episodeNumber)
                }
            }
            requestingLink = false
            guard ownsSource() else {
                await releaseLocalStream(stream)
                return nil
            }
            // A provider can resolve a different quality or file size, and
            // the viewer can save new limits while the request is in flight.
            let currentFilters: SourceFilterOptions
            do {
                currentFilters = try await sourceFilterOptionsFromSettings()
            } catch {
                await releaseLocalStream(stream)
                throw error
            }
            guard ownsSource() else {
                await releaseLocalStream(stream)
                return nil
            }
            applySourceFilters(currentFilters)
            guard torrentSearch.admitsRelease(torrent, limits: currentFilters, choice: automatic ? nil : choice, intent: intent),
                  SourceFilterPolicy.shouldKeepResolved(stream, options: currentFilters) else {
                await releaseLocalStream(stream)
                throw SourceFilterError.excluded
            }
            // The release the viewer chose may say "3D" where its file doesn't.
            return stream.claiming3D(from: torrent.title, catalogueTitle: torrentSearch.threeDTitle)
        } catch {
            guard ownsSource() else { return nil }
            if requestingLink, let readyAttempt { readyLinkFailure = readyAttempt }
            if case .noEpisodeFile? = error as? DebridError {
                versionsWithoutEpisodeFile.insert(torrent.id)
            }
            if intent == .readyOnly, case .fileNotReady? = error as? DebridError,
               let claim = PlaybackSourceReadyClaim(torrent),
               let sourceScope, sourceListRevision == cacheEnrichmentRevision,
               currentTorrentSearchScope == sourceScope,
               activeTorrentSearchScope == sourceScope || publishedTorrentSearchScope == sourceScope {
                let key = torrent.localCacheKey
                sourceDiscovery.withdrawReadyClaim(claim, localCacheKey: key)
                torrentSearch.withdrawReadyClaim(claim)
                if let key { unverifiedSourceCacheKeys.insert(key) }
                if activeTorrentSearchScope == sourceScope { publishReadySourceChoices() }
                finishCacheReadinessWaiters()
            }
            guard !automatic else { return nil }
            lastFailedTorrent = torrent
            lastFailedPlaybackIntent = intent
            // Publish the provider's own sentence ("TorBox isn't set up…")
            // but never its request: a description quoting a URL, even with
            // the token redacted, becomes the plain message for every surface.
            let failure = AppError(error, fallback: .debrid(.networkError(DetailErrorPresentationPolicy.displayMessage(for: error))))
            // Judge the provider's text before it is cleaned: once the address is taken out, what is
            // left ("HTTP 503 from") no longer says it quoted a request (chain 77).
            let providerText = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            let shown = DetailPlaybackCopyPolicy.versionFailureMessage(
                providerDescription: providerText.contains("://") ? nil : failure.errorDescription, for: .playTorrent)
            setError(shown == failure.errorDescription ? failure : AppError.unknown(shown), fallback: failure)
            return nil
        }
    }

    struct DownloadIntent: Sendable {
        let torrent: TorrentResult
        let key: DetailSourceDownloadKey
        let revision: UInt64
        let dataGeneration: UInt64
    }

    private func downloadKey(for torrent: TorrentResult) -> DetailSourceDownloadKey? {
        guard let item = mediaItem else { return nil }
        let episode = item.type == .series ? selectedEpisode : nil
        let coordinate = episode.flatMap { EpisodePlaybackCoordinate(season: $0.seasonNumber, episode: $0.episodeNumber) }
        guard item.type != .series || coordinate != nil else { return nil }
        return DetailSourceDownloadKey(mediaID: currentMediaIdentifier ?? item.id,
            mediaType: item.type, episodeID: episode?.id, episode: coordinate,
            infoHash: torrent.infoHash, authority: torrent.resolutionAuthority)
    }

    func downloadIntent(for torrent: TorrentResult) -> DownloadIntent? {
        guard allowsSource(torrent), let key = downloadKey(for: torrent), !appState.isResettingAllData else { return nil }
        return DownloadIntent(torrent: torrent, key: key, revision: operationGeneration,
                              dataGeneration: appState.dataMutationGeneration)
    }

    func queueDownload(torrent: TorrentResult) async {
        guard let intent = downloadIntent(for: torrent) else { return }
        await queueDownload(intent)
    }

    func queueDownload(_ intent: DownloadIntent) async {
        let torrent = intent.torrent
        guard allowsSource(torrent) else { return }
        let key = intent.key
        func ownsSelection() -> Bool {
            !Task.isCancelled && intent.revision == operationGeneration && intent.dataGeneration == appState.dataMutationGeneration
                && !appState.isResettingAllData && downloadKey(for: torrent) == key
        }
        guard ownsSelection(), let item = mediaItem, let requestID = sourceDownloads.begin(for: key) else { return }
        let episodeTitle = item.type == .series ? selectedEpisode?.title : nil
        var streamRequiringCleanup: StreamInfo?
        visibleDownloadRequest = requestID
        lastFailedDownload = nil
        beginLoading(.downloadQueue)
        defer {
            if visibleDownloadRequest == requestID {
                visibleDownloadRequest = nil
                finishLoadingIfNeeded(for: .downloadQueue)
            }
        }

        do {
            let seasonNumber = key.episode?.season
            let episodeNumber = key.episode?.episode
            let stream: StreamInfo
            if let directStream = immediateDirectStream(for: torrent) {
                stream = attachDirectStreamRecoveryContextIfPossible(
                    to: directStream,
                    torrent: torrent,
                    preferredService: nil,
                    seasonNumber: seasonNumber,
                    episodeNumber: episodeNumber
                )
            } else {
                let preferredService = torrent.cachedOnService.flatMap(DebridServiceType.init(rawValue:))
                switch torrent.resolutionAuthority {
                case .localDebrid:
                    let sequel = YAWFEpisodeGuide.sequelSeason(mediaID: key.mediaID, episodeID: key.episodeID,
                                                               season: seasonNumber, episode: episodeNumber)
                    let resolvedStream = try await debridManager.resolveStream(
                        hash: torrent.infoHash,
                        preferredService: preferredService,
                        magnetURI: torrent.magnetURI,
                        seasonNumber: sequel ?? seasonNumber,
                        episodeNumber: episodeNumber
                    )
                    stream = attachRecoveryContext(
                        to: resolvedStream,
                        torrent: torrent,
                        preferredService: preferredService,
                        seasonNumber: seasonNumber,
                        episodeNumber: episodeNumber,
                        sequelParentID: sequel == nil ? nil : key.mediaID
                    )
                case .yawfStream:
                    stream = try await yawfStreamProvider.resolveStream(
                        infoHash: torrent.infoHash,
                        preferredService: preferredService,
                        mediaID: key.mediaID,
                        mediaType: item.type,
                        seasonNumber: seasonNumber,
                        episodeNumber: episodeNumber
                    )
                }
                streamRequiringCleanup = stream
            }
            guard ownsSelection(), mediaItem?.id == item.id else {
                if let context = streamRequiringCleanup?.recoveryContext {
                    if context.effectiveResolutionAuthority == .localDebrid {
                        await debridManager.cleanupRemoteTransfer(from: context)
                    }
                }
                sourceDownloads.update(key, requestID: requestID, state: .idle)
                return
            }
            sourceDownloads.update(key, requestID: requestID, state: .downloading)
            // Discovery-only consumers must not initialize the persistent
            // download queue (which can resume previously queued transfers).
            let manager = downloadManagerOverride ?? appState.downloadManager
            let enqueuedTask = try await manager.enqueueDownload(
                stream: stream,
                mediaId: key.mediaID,
                episodeId: key.episodeID,
                mediaTitle: item.title,
                mediaType: item.type.rawValue,
                posterPath: item.posterPath,
                seasonNumber: seasonNumber,
                episodeNumber: episodeNumber,
                episodeTitle: episodeTitle
            )
            streamRequiringCleanup = nil // DownloadManager owns the transfer after enqueue succeeds.
            guard intent.dataGeneration == appState.dataMutationGeneration, !appState.isResettingAllData else {
                sourceDownloads.update(key, requestID: requestID, state: .idle)
                return
            }
            sourceDownloads.update(key, requestID: requestID, state: .downloading, taskID: enqueuedTask.id)
            if ownsSelection(), visibleDownloadRequest == requestID {
                mediaLibrary.statusMessage = "Added to downloads."
            }
            // A fast transfer can notify before its ID has been bound to
            // this source button. Catch up once the ID is known.
            await refreshDownloadStates()
        } catch {
            if let context = streamRequiringCleanup?.recoveryContext {
                if context.effectiveResolutionAuthority == .localDebrid {
                    await debridManager.cleanupRemoteTransfer(from: context)
                }
            }
            if !ownsSelection() {
                sourceDownloads.update(key, requestID: requestID, state: .idle)
                return
            }
            let failure = Self.downloadFailure(error, torrent: torrent)
            let refusal = DownloadRetryPolicy.outcome(for: failure) == .chooseAnotherVersion
                ? DetailErrorPresentationPolicy.displayMessage(for: failure) : nil
            sourceDownloads.update(key, requestID: requestID, state: .failed, retryRefusal: refusal)
            guard visibleDownloadRequest == requestID, loadingPhase == .downloadQueue else { return }
            lastFailedDownload = intent
            setError(Self.downloadFailure(error, torrent: torrent),
                     fallback: .debrid(.networkError(DetailErrorPresentationPolicy.displayMessage(for: error))))
        }
    }

    /// A release the debrid service hasn't got ready can't become a device
    /// download yet: say so plainly (Turn AB). Other failures keep their reason.
    nonisolated static func downloadFailure(_ error: Error, torrent: TorrentResult) -> Error {
        guard !torrent.isCached, case .fileNotReady? = error as? DebridError else { return error }
        return AppError.unknown(AppError.versionNotReadyForDownloadMessage)
    }

    func downloadState(for torrent: TorrentResult) -> DownloadButtonState {
        downloadKey(for: torrent).map { sourceDownloads.state(for: $0) } ?? .idle
    }

    /// Why retrying this version's failed download can't help, when it can't.
    func downloadRetryRefusal(for torrent: TorrentResult) -> String? {
        downloadKey(for: torrent).flatMap { sourceDownloads.retryRefusal(for: $0) }
    }

    private func immediateDirectStream(for torrent: TorrentResult) -> StreamInfo? {
        guard let directStream = torrent.directStreamInfo else { return nil }
        guard !torrent.prefersDebridResolutionOverDirectURL else { return nil }
        return directStream
    }

    func refreshDownloadStates() async {
        let requested = sourceDownloads.taskIDs
        let generation = appState.dataMutationGeneration
        guard !Task.isCancelled, !requested.isEmpty, !appState.isResettingAllData else { return }
        downloadRefreshRevision &+= 1
        let revision = downloadRefreshRevision
        let manager = downloadManagerOverride ?? appState.downloadManager
        guard let statuses = try? await manager.downloadStatuses(for: Set(requested.values)), !Task.isCancelled else { return }
        let failed = Set(requested.values.filter { statuses[$0] == .failed })
        let refusals = failed.isEmpty ? [:] : (try? await manager.downloadRetryRefusals(for: failed)) ?? [:]
        guard !Task.isCancelled, revision == downloadRefreshRevision, generation == appState.dataMutationGeneration,
              !appState.isResettingAllData else { return }
        var refreshed = sourceDownloads
        if refreshed.refresh(statuses, for: requested, retryRefusals: refusals) { sourceDownloads = refreshed }
    }

    struct LibraryMembershipIntent: Sendable {
        let mediaID: String?
        let listType: UserLibraryEntry.ListType
        let included: Bool
        let dataGeneration: UInt64
    }

    func libraryMembershipIntent(for listType: UserLibraryEntry.ListType, included: Bool) -> LibraryMembershipIntent {
        LibraryMembershipIntent(mediaID: currentMediaIdentifier, listType: listType,
                                included: included, dataGeneration: appState.dataMutationGeneration)
    }

    /// Carry the exact title and action shown by the control across its async
    /// boundary. A refresh must not turn an Add into a Remove or affect another title.
    @discardableResult
    func startLibraryMembership(_ intent: LibraryMembershipIntent) -> Task<Void, Never>? {
        guard beginMembership(intent) else { return nil }
        return Task { await saveMembership(intent) }
    }

    func applyLibraryMembership(_ intent: LibraryMembershipIntent) async {
        guard beginMembership(intent) else { return }
        await saveMembership(intent)
    }

    private func pendingMembership(_ list: UserLibraryEntry.ListType) -> Bool? {
        guard let edit = libraryEdits[list], edit.mediaID == currentMediaIdentifier,
              edit.dataGeneration == appState.dataMutationGeneration else { return nil }
        return edit.included
    }

    private func beginMembership(_ intent: LibraryMembershipIntent) -> Bool {
        guard !Task.isCancelled, intent.mediaID == currentMediaIdentifier,
              intent.dataGeneration == appState.dataMutationGeneration,
              !appState.isResettingAllData, intent.listType.supportsFolders,
              libraryEdits[intent.listType] == nil else { return false }
        guard intent.mediaID != nil else {
            mediaLibrary.statusMessage = "Library update failed: missing media identifier."
            return false
        }
        libraryEdits[intent.listType] = intent
        return true
    }

    private func saveMembership(_ intent: LibraryMembershipIntent) async {
        let listType = intent.listType
        defer { libraryEdits[listType] = nil }
        guard let mediaID = intent.mediaID, mediaID == currentMediaIdentifier else { return }
        let database = appState.database
        do {
            try await appState.dataMutationGate.withPermit(generation: intent.dataGeneration) {
                try Task.checkCancellation()
                if intent.included {
                    try await database.addToLibraryIfMissing(mediaId: mediaID, listType: listType)
                } else {
                    try await database.removeFromLibrary(mediaId: mediaID, listType: listType)
                }
            }
            guard intent.dataGeneration == appState.dataMutationGeneration else { return }
            if mediaID == currentMediaIdentifier {
                await refreshLibraryState()
                if mediaID == currentMediaIdentifier, intent.dataGeneration == appState.dataMutationGeneration,
                   !Task.isCancelled {
                    let listName = listType.displayName.lowercased()
                    mediaLibrary.statusMessage = intent.included ? "In your \(listName)." : "Removed from \(listName)."
                }
            }
            guard intent.dataGeneration == appState.dataMutationGeneration else { return }
            NotificationCenter.default.post(name: .libraryDidChange, object: nil)
        } catch {
            guard !Task.isCancelled, mediaID == currentMediaIdentifier,
                  intent.dataGeneration == appState.dataMutationGeneration else { return }
            mediaLibrary.statusMessage = AppError(error, fallback:
                .unknown(DetailErrorPresentationPolicy.prefixedMessage("Library update failed", error: error))
            ).errorDescription
        }
    }

    func addOrMoveToLibrary(
        listType: UserLibraryEntry.ListType,
        folderId: String,
        folderName: String? = nil
    ) async {
        let mediaIdentifier = currentMediaIdentifier
        guard let mediaIdentifier else {
            mediaLibrary.statusMessage = "Library update failed: missing media identifier."
            return
        }

        beginLoading(.librarySync)
        defer { finishLoadingIfNeeded(for: .librarySync) }
        let generation = appState.dataMutationGeneration
        let database = appState.database
        let mutationGate = appState.dataMutationGate

        do {
            let resolvedFolderID: String
            if folderId.isEmpty {
                resolvedFolderID = try await database.fetchSystemLibraryFolderID(listType: listType)
            } else {
                resolvedFolderID = folderId
            }

            let alreadyInList = try await database.isInLibrary(mediaId: mediaIdentifier, listType: listType)
            let targetFolderName = folderName ?? resolvedFolderName(for: listType, folderId: resolvedFolderID)
            let isRootFolder = targetFolderName.localizedCaseInsensitiveCompare(listType.displayName) == .orderedSame

            if alreadyInList {
                guard listType.supportsFolders else { return }
                try await mutationGate.withPermit(generation: generation) {
                    try await database.moveLibraryEntry(
                        mediaId: mediaIdentifier,
                        listType: listType,
                        toFolderId: resolvedFolderID
                    )
                }

                mediaLibrary.statusMessage = isRootFolder
                    ? "Moved within \(listType.displayName)."
                    : "Moved to \(targetFolderName) in \(listType.displayName)."
            } else {
                let entry = UserLibraryEntry(
                    id: "\(mediaIdentifier)-\(listType.rawValue)",
                    mediaId: mediaIdentifier,
                    folderId: resolvedFolderID,
                    listType: listType,
                    addedAt: Date()
                )
                try await mutationGate.withPermit(generation: generation) {
                    try await database.addToLibrary(entry)
                }
                mediaLibrary.statusMessage = isRootFolder
                    ? "Added to \(listType.displayName.lowercased())."
                    : "Added to \(targetFolderName) in \(listType.displayName)."
            }

            await refreshLibraryState()
            NotificationCenter.default.post(name: .libraryDidChange, object: nil)
        } catch {
            handleLibraryError(error, fallbackPrefix: "Library update failed")
        }
    }

    func reloadLibraryState() async {
        await refreshLibraryState()
        guard !Task.isCancelled else { return }
        await refreshWatchHistoryState()
    }

    func reloadWatchHistoryState() async {
        await refreshWatchHistoryState()
    }

    func retryMovieSavedPosition() async {
        guard movieSavedPositionRecovery == .retryAvailable, mediaItem?.type == .movie,
              !Task.isCancelled, !appState.isResettingAllData else { return }
        movieSavedPositionRecovery = .checking
        await refreshWatchHistoryState()
    }

    func readRatingDraft() async throws -> DetailRatingDraft {
        guard let mediaID = currentMediaIdentifier else { throw DetailRatingEditError.unavailableTitle }
        let target = DetailRatingDraft.Target(mediaID: mediaID,
            title: mediaItem?.title ?? previewContext?.title ?? "Untitled",
            detailRevision: operationGeneration, dataRevision: appState.dataMutationGeneration)
        try verifyRatingTarget(target)
        async let selected = appState.settingsManager.getFeedbackScaleMode()
        async let saved = appState.database.fetchLatestTasteRating(mediaId: mediaID)
        let (scale, event) = try await (selected, saved)
        try verifyRatingTarget(target)
        return DetailRatingDraft(target: target, scale: scale, savedEvent: event)
    }

    /// The thumbs menu: saves the choice at once, or clears the rating (journey J20).
    func startQuickRating(_ value: Double?) {
        Task { @MainActor in
            do {
                var draft = try await readRatingDraft()
                guard draft.scale == .likeDislike else { return }
                if let value { draft.choose(value) } else { draft.remove() }
                try await commitRatingDraft(draft)
            } catch is CancellationError {
                return
            } catch {
                mediaLibrary.statusMessage = (error as? DetailRatingEditError)?.errorDescription
                    ?? "Couldn’t save your rating. Try again."
            }
        }
    }

    func commitRatingDraft(_ draft: DetailRatingDraft) async throws {
        guard let change = draft.change else { return }
        try verifyRatingTarget(draft.target)
        let database = appState.database
        let expectation = TasteRatingExpectation.matchingEvent(draft.savedEventID)
        try await appState.dataMutationGate.withPermit(generation: draft.target.dataRevision) {
            try await self.verifyRatingTarget(draft.target)
            switch change {
            case .set(let score):
                try await database.replaceTasteRating(draft.event(for: score), expectation: expectation)
            case .remove:
                _ = try await database.deleteTasteRatings(mediaId: draft.target.mediaID, expectation: expectation)
            }
        }
        if (try? verifyRatingTarget(draft.target)) != nil {
            feedbackScaleMode = draft.scale
            switch change {
            case .set(let score):
                currentFeedbackValue = score
                mediaLibrary.statusMessage = "Saved rating: \(draft.scale.format(score))."
            case .remove:
                currentFeedbackValue = nil
                mediaLibrary.statusMessage = "Rating cleared."
            }
        }
        NotificationCenter.default.post(name: .tasteProfileDidChange, object: nil)
    }

    private func verifyRatingTarget(_ target: DetailRatingDraft.Target) throws {
        try Task.checkCancellation()
        guard currentMediaIdentifier == target.mediaID, operationGeneration == target.detailRevision,
              appState.dataMutationGeneration == target.dataRevision, !appState.isResettingAllData else {
            throw DetailRatingEditError.expiredEditor
        }
    }

    func submitFeedback(value: Double) async {
        let mediaIdentifier = currentMediaIdentifier
        guard let mediaIdentifier else {
            mediaLibrary.statusMessage = "Rating failed: missing media identifier."
            return
        }
        guard value.isFinite else {
            mediaLibrary.statusMessage = "Rating failed: invalid numeric value."
            return
        }

        beginLoading(.librarySync)
        defer { finishLoadingIfNeeded(for: .librarySync) }
        let generation = appState.dataMutationGeneration
        let database = appState.database

        do {
            let selectedScale = (try? await appState.settingsManager.getFeedbackScaleMode()) ?? .likeDislike
            let canonicalScale = selectedScale.editorMode
            let clampedValue = canonicalScale.clamp(value)
            let normalized = canonicalScale.normalizedValue(clampedValue)
            let title = mediaItem?.title ?? previewContext?.title ?? "Untitled"

            let event = TasteEvent(
                userId: "default",
                mediaId: mediaIdentifier,
                episodeId: nil,
                eventType: .rated,
                signalStrength: normalized,
                watchedState: nil,
                feedbackScale: canonicalScale,
                feedbackValue: clampedValue,
                source: .manual,
                metadata: ["title": title]
            )
            try await appState.dataMutationGate.withPermit(generation: generation) {
                try await database.replaceTasteRating(event)
            }

            feedbackScaleMode = canonicalScale
            currentFeedbackValue = clampedValue
            mediaLibrary.statusMessage = "Saved rating: \(canonicalScale.format(clampedValue))."

            NotificationCenter.default.post(name: .tasteProfileDidChange, object: nil)
        } catch {
            let appError = AppError(
                error,
                fallback: .unknown(DetailErrorPresentationPolicy.prefixedMessage("Rating update failed", error: error))
            )
            mediaLibrary.statusMessage = appError.errorDescription
            viewState = .error(appError)
        }
    }

    func clearFeedback() async {
        let mediaIdentifier = currentMediaIdentifier
        guard let mediaIdentifier else {
            mediaLibrary.statusMessage = "Clear rating failed: missing media identifier."
            return
        }

        beginLoading(.librarySync)
        defer { finishLoadingIfNeeded(for: .librarySync) }
        let generation = appState.dataMutationGeneration
        let database = appState.database

        do {
            _ = try await appState.dataMutationGate.withPermit(generation: generation) {
                try await database.deleteTasteRatings(mediaId: mediaIdentifier)
            }
            currentFeedbackValue = nil
            mediaLibrary.statusMessage = "Rating cleared."
            NotificationCenter.default.post(name: .tasteProfileDidChange, object: nil)
        } catch {
            let appError = AppError(
                error,
                fallback: .unknown(DetailErrorPresentationPolicy.prefixedMessage("Clear rating failed", error: error))
            )
            mediaLibrary.statusMessage = appError.errorDescription
            viewState = .error(appError)
        }
    }

    func reloadFeedbackState() async {
        await refreshFeedbackState()
    }

    func fetchAIAnalysis() async {
        guard let item = mediaItem else { return }
        // Tie the result to the media generation: if the VM switches to another
        // title mid-request (prepareForDetailLoad bumps the generation), this
        // response must not overwrite the new title's screen.
        let generation = aiAnalysisGeneration
        isLoadingAIAnalysis = true
        aiAnalysisError = nil

        do {
            let analysis = try await appState.aiAssistantManager.getPersonalizedAnalysis(
                title: item.title,
                year: item.year,
                type: item.type,
                genres: item.genres,
                overview: item.overview
            )
            guard generation == aiAnalysisGeneration else { return }
            aiAnalysis = analysis
        } catch let error as AIError {
            guard generation == aiAnalysisGeneration else { return }
            switch error {
            case .noProviderConfigured:
                aiAnalysisError = "No AI provider configured. Set one up in Settings \u{2192} AI Assistant."
            default:
                aiAnalysisError = DetailErrorPresentationPolicy.displayMessage(for: error)
            }
        } catch {
            guard generation == aiAnalysisGeneration else { return }
            aiAnalysisError = DetailErrorPresentationPolicy.displayMessage(for: error)
        }

        guard generation == aiAnalysisGeneration else { return }
        isLoadingAIAnalysis = false
    }

    @discardableResult
    func loadEpisodeWatchStates() async -> Bool {
        guard mediaItem?.type ?? previewContext?.type == .series else { return false }
        guard let mediaIdentifier = currentMediaIdentifier else { return false }
        episodeHistoryReadRevision &+= 1
        let revision = episodeHistoryReadRevision
        let visit = episodeGuideVisitID
        let generation = appState.dataMutationGeneration
        // The selected cached episode may be absent from a partial guide.
        // Include its proof for progress reads without adding a guide row.
        let cachedSelection = selectedEpisode.flatMap { selected -> Episode? in
            guard selected.id != manualEpisodeID, episodes.isEmpty ||
                    (savedEpisodeGuideIssue != nil && !episodes.contains(where: { $0.id == selected.id })) else { return nil }
            return selected
        }
        let catalog = episodes + (cachedSelection.map { [$0] } ?? [])
        let manual = selectedEpisode.flatMap { $0.id == manualEpisodeID ? $0 : nil }
        let episodeIDs = catalog.flatMap(EpisodeWatchStateAliasPolicy.lookupKeys(for:))
            + (manual.map(EpisodeWatchStateAliasPolicy.lookupKeys(for:)) ?? [])
        // The watch tally reads completed episodes across the series. The
        // playback rail also needs unfinished progress, scoped to this season.
        let database = appState.database
        async let completed = try? database.fetchEpisodeWatchStates(mediaId: mediaIdentifier)
        async let playback = try? database.fetchEpisodePlaybackStates(
            mediaId: mediaIdentifier, episodeIDs: episodeIDs, catalogEpisodes: catalog)
        let (freshCompleted, freshPlayback) = await (completed, playback)
        guard !Task.isCancelled, revision == episodeHistoryReadRevision,
              currentMediaIdentifier == mediaIdentifier, visit == episodeGuideVisitID,
              generation == appState.dataMutationGeneration, !appState.isResettingAllData else { return false }
        if let freshStates = freshCompleted, freshStates != episodeWatchStates {
            episodeWatchStates = freshStates
        }
        if let freshPlayback, freshPlayback != episodePlaybackStates { episodePlaybackStates = freshPlayback }
        verifiedGuideHistory = freshCompleted != nil && freshPlayback != nil
            ? GuideHistoryScope(visit: visit, dataGeneration: generation) : nil
        return freshPlayback != nil
    }

    private func clearEpisodePlaybackStates() {
        episodeHistoryReadRevision &+= 1
        episodePlaybackStates = [:]
        verifiedGuideHistory = nil
    }

    @discardableResult
    func startWatchMark(episode: Episode? = nil) -> Task<Void, Never>? {
        guard let edit = beginWatchMark(episode: episode) else { return nil }
        return Task { await edit() }
    }

    func toggleEpisodeWatched(_ episode: Episode) async {
        await beginWatchMark(episode: episode)?()
    }

    private func beginWatchMark(episode: Episode?) -> (@MainActor () async -> Void)? {
        guard let mediaItem, let mediaID = currentMediaIdentifier, !isUpdatingWatchProgress,
              !appState.isResettingAllData, !Task.isCancelled else { return nil }
        let target = mediaItem.type == .series ? (episode ?? selectedEpisode) : nil
        if mediaItem.type == .series && target == nil {
            mediaLibrary.statusMessage = "Select an episode first."
            return nil
        }
        guard target != nil || (episode == nil && movieSavedPositionRecovery == nil) else { return nil }
        let wasMarked = target.map { isEpisodeWatched($0) } ?? currentWatchMarkIsSet
        let generation = appState.dataMutationGeneration
        let revision = operationGeneration
        let requestedAt = Date()
        pendingMark = (mediaID, target, !wasMarked, generation)
        isUpdatingWatchProgress = true
        return { [self] in
            defer {
                pendingMark = nil
                isUpdatingWatchProgress = false
            }
            guard currentMediaIdentifier == mediaID, generation == appState.dataMutationGeneration,
                  !appState.isResettingAllData, !Task.isCancelled else { return }
            if let target {
                await saveEpisodeMark(target, mediaIdentifier: mediaID, wasWatched: wasMarked,
                                      requestedAt: requestedAt, mutationGeneration: generation)
            } else if revision == operationGeneration {
                await saveMovieMark(mediaItem, mediaIdentifier: mediaID, wasMarked: wasMarked,
                                    reviewedAt: requestedAt, mutationGeneration: generation)
            }
        }
    }

    private func saveEpisodeMark(_ episode: Episode, mediaIdentifier: String, wasWatched: Bool,
                                 requestedAt: Date, mutationGeneration: UInt64) async {
        let database = appState.database
        let mutationGate = appState.dataMutationGate

        do {
            if wasWatched {
                try await mutationGate.withPermit(generation: mutationGeneration) {
                    try await database.clearEpisodeWatchCompletions(mediaId: mediaIdentifier,
                        episodes: [episode], reviewedAt: requestedAt)
                }
            } else {
                let successor = nextEpisodeCandidate(after: episode, mediaID: mediaIdentifier)
                let completion = WatchEpisodeCompletion(episodeId: episode.id, title: episode.displayTitle, catalogEpisode: episode)
                try await mutationGate.withPermit(generation: mutationGeneration) {
                    try await database.markEpisodesWatched(mediaId: mediaIdentifier, episodes: [completion],
                        reviewedAt: requestedAt, nextEpisode: successor)
                }
            }
            guard await mutationGate.isCurrent(generation: mutationGeneration) else { return }
            await refreshWatchHistoryState()
            // The control itself changes; no separate grey line (journey J20).
            if mediaLibrary.statusMessage != nil { mediaLibrary.statusMessage = nil }
            NotificationCenter.default.post(name: .watchHistoryDidChange, object: nil)
        } catch is CancellationError {
            return
        } catch is DataMutationGateError {
            return
        } catch {
            handleLibraryError(error, fallbackPrefix: "Watch state update failed")
        }
    }

    var watchProgressSeasonEpisodes: [Episode] {
        guard !isLoading(.seasonEpisodes) else { return [] }
        return episodes.filter { $0.seasonNumber == selectedSeason }
    }

    var watchProgressSeasonName: String {
        seasons.first { $0.seasonNumber == selectedSeason }?.name ?? "Season \(selectedSeason)"
    }

    func reviewWatchProgress(_ scope: DetailWatchProgressEdit.Scope, markWatched: Bool) -> DetailWatchProgressEdit? {
        guard !isUpdatingWatchProgress, !appState.isResettingAllData, let item = mediaItem,
              item.type == .series, let mediaID = currentMediaIdentifier else { return nil }
        let target: (title: String, episodes: [Episode])
        switch scope {
        case .episode:
            guard !isLoading(.seasonEpisodes), let episode = selectedEpisode,
                  episode.seasonNumber == selectedSeason else { return nil }
            target = (episode.displayTitle, [episode])
        case .season:
            let loaded = watchProgressSeasonEpisodes
            guard !loaded.isEmpty else { return nil }
            target = (watchProgressSeasonName, loaded)
        case .series:
            target = ("Entire Series", [])
        }
        return DetailWatchProgressEdit(scope: scope, markWatched: markWatched, scopeTitle: target.title,
            seriesTitle: item.title, mediaID: mediaID, detailRevision: operationGeneration,
            dataGeneration: appState.dataMutationGeneration, reviewedAt: Date(), episodes: target.episodes)
    }

    private func ownsWatchProgress(_ edit: DetailWatchProgressEdit) -> Bool {
        guard !Task.isCancelled, currentMediaIdentifier == edit.mediaID, mediaItem?.type == .series,
              operationGeneration == edit.detailRevision, appState.dataMutationGeneration == edit.dataGeneration,
              !appState.isResettingAllData else { return false }
        switch edit.scope {
        case .episode:
            guard let selectedEpisode, selectedEpisode.seasonNumber == selectedSeason,
                  !isLoading(.seasonEpisodes) else { return false }
            return [selectedEpisode] == edit.episodes
        case .season:
            return !edit.episodes.isEmpty && watchProgressSeasonEpisodes == edit.episodes
        case .series:
            return true
        }
    }

    @discardableResult
    func applyWatchProgress(_ edit: DetailWatchProgressEdit) async -> String? {
        let expired = "The selected title or episodes changed. Review your choice again."
        guard !isUpdatingWatchProgress, ownsWatchProgress(edit) else { return expired }
        isUpdatingWatchProgress = true
        defer { isUpdatingWatchProgress = false }

        let database = appState.database
        let mutationGate = appState.dataMutationGate
        do {
            let target = edit.scope == .series && edit.markWatched
                ? try await fetchAllEpisodesForSeries(mutationGeneration: edit.dataGeneration)
                : edit.episodes
            guard ownsWatchProgress(edit) else { return expired }
            try DetailSeriesCatalogBudgetPolicy.validateEpisodeCount(target.count)
            if edit.markWatched {
                guard !target.isEmpty else { return "No episodes are available to mark yet." }
                let completions = target.map {
                    WatchEpisodeCompletion(episodeId: $0.id, title: $0.displayTitle, catalogEpisode: $0)
                }
                // A single episode has an ordered successor. A batch with a
                // shared review time does not establish a playback order.
                let successor = nextEpisodeCandidate(after: edit.scope == .episode ? target.first : nil, mediaID: edit.mediaID)
                try await mutationGate.withPermit(generation: edit.dataGeneration) {
                    guard await self.ownsWatchProgress(edit) else { throw CancellationError() }
                    try await database.markEpisodesWatched(mediaId: edit.mediaID, episodes: completions,
                                                          reviewedAt: edit.reviewedAt, nextEpisode: successor)
                }
            } else {
                let episodes = edit.scope == .series ? nil : target
                try await mutationGate.withPermit(generation: edit.dataGeneration) {
                    guard await self.ownsWatchProgress(edit) else { throw CancellationError() }
                    try await database.clearEpisodeWatchCompletions(mediaId: edit.mediaID,
                        episodes: episodes, reviewedAt: edit.reviewedAt)
                }
            }
            guard await mutationGate.isCurrent(generation: edit.dataGeneration) else { return expired }
            NotificationCenter.default.post(name: .watchHistoryDidChange, object: nil)
            guard ownsWatchProgress(edit) else { return nil }
            await refreshWatchHistoryState()
            if ownsWatchProgress(edit) {
                mediaLibrary.statusMessage = edit.markWatched
                    ? "Marked \(edit.scopeTitle) as watched."
                    : "Cleared watched marks for \(edit.scopeTitle)."
            }
            return nil
        } catch is CancellationError {
            return expired
        } catch is DataMutationGateError {
            return expired
        } catch WatchHistoryScopeError.ambiguousEpisode {
            return "An episode couldn’t be matched safely. Reopen the series and review the change again."
        } catch let error as DetailSeriesCatalogBudgetError {
            return error.localizedDescription
        } catch {
            return "Watch progress couldn’t be updated. Try again."
        }
    }

    func markSeasonWatched() async { await applyWatchProgress(.season, markWatched: true) }
    func markSeasonUnwatched() async { await applyWatchProgress(.season, markWatched: false) }
    func markSeriesWatched() async { await applyWatchProgress(.series, markWatched: true) }
    func markSeriesUnwatched() async { await applyWatchProgress(.series, markWatched: false) }

    private func applyWatchProgress(_ scope: DetailWatchProgressEdit.Scope, markWatched: Bool) async {
        guard let edit = reviewWatchProgress(scope, markWatched: markWatched) else { return }
        if let error = await applyWatchProgress(edit), ownsWatchProgress(edit) { mediaLibrary.statusMessage = error }
    }

    func toggleCurrentWatchState() async {
        await beginWatchMark(episode: nil)?()
    }

    private func saveMovieMark(_ mediaItem: MediaItem, mediaIdentifier: String, wasMarked: Bool,
                               reviewedAt: Date, mutationGeneration: UInt64) async {
        let detailRevision = operationGeneration
        let database = appState.database
        let mutationGate = appState.dataMutationGate
        let ownsEdit: @MainActor @Sendable () -> Bool = {
            !Task.isCancelled && !self.appState.isResettingAllData && self.mediaItem?.type == .movie
                && self.currentMediaIdentifier == mediaIdentifier && self.operationGeneration == detailRevision
                && self.appState.dataMutationGeneration == mutationGeneration
        }

        do {
            try await appState.playbackCheckpointQueue.settleSubmittedWrites(
                for: .init(mediaID: mediaIdentifier, episodeID: nil), catalogEpisode: nil, in: database)
            let changed = try await mutationGate.withPermit(generation: mutationGeneration) {
                guard await ownsEdit() else { throw CancellationError() }
                return try await database.setMovieWatchMark(mediaID: mediaIdentifier, title: mediaItem.title,
                    marked: !wasMarked, at: reviewedAt)
            }
            guard await mutationGate.isCurrent(generation: mutationGeneration) else { return }
            if changed { NotificationCenter.default.post(name: .watchHistoryDidChange, object: nil) }
            guard ownsEdit() else { return }
            await refreshWatchHistoryState()
            if changed, ownsEdit() {
                if mediaLibrary.statusMessage != nil { mediaLibrary.statusMessage = nil }
            }
        } catch is CancellationError {
            return
        } catch is DataMutationGateError {
            return
        } catch {
            if ownsEdit() { handleLibraryError(error, fallbackPrefix: "Watch state update failed") }
        }
    }

    func makePlayerSessionRequest(
        stream: StreamInfo,
        preview: MediaPreview,
        availableStreams: [StreamInfo]? = nil,
        automaticRelease: TorrentResult? = nil,
        resumeRelease: TorrentResult? = nil
    ) -> PlayerSessionRequest {
        let title = mediaItem?.title ?? preview.title
        let mediaIdentifier = DetailMediaIdentityPolicy.playerSessionMediaID(
            mediaItem: mediaItem,
            preview: preview
        ) ?? preview.id
        let tmdbId = mediaItem?.tmdbId ?? preview.tmdbId
        // The stream carries the season/episode it was RESOLVED for. If the user
        // switched episodes while the debrid resolve was in flight, the live
        // selection no longer matches the stream — trust the stream's identity so
        // playback, scrobbling, and watch progress all describe the same episode.
        let streamCarriesEpisodeCoordinates = stream.recoveryContext?.seasonNumber != nil
            && stream.recoveryContext?.episodeNumber != nil
        let activeEpisode: Episode?
        if mediaItem?.type == .series {
            activeEpisode = resolvedStreamEpisode(for: stream)
                ?? (streamCarriesEpisodeCoordinates ? nil : selectedEpisode)
        } else {
            activeEpisode = nil
        }
        let activeEpisodeId = activeEpisode?.id
        let nextEpisode = nextEpisodeCandidate(after: activeEpisode, mediaID: mediaIdentifier)
        let streamPool = PlayerSessionRouting.sessionStreams(
            primary: stream,
            available: availableStreams ?? debridResolver.streams
        )

        var request = PlayerSessionRequest(
            stream: stream,
            availableStreams: streamPool,
            mediaTitle: title,
            mediaId: mediaIdentifier,
            imdbId: DetailMediaIdentityPolicy.imdbID(mediaItem: mediaItem, preview: preview),
            tmdbId: tmdbId,
            posterPath: mediaItem?.posterPath ?? preview.posterPath,
            backdropPath: mediaItem?.backdropPath ?? preview.backdropPath,
            episodeId: activeEpisodeId,
            episodeDisplayTitle: activeEpisode?.displayTitle,
            nextEpisode: nextEpisode,
            pendingNextEpisodeLookup: activeEpisode.flatMap {
                EpisodePlaybackCoordinate(season: $0.seasonNumber, episode: $0.episodeNumber)
            },
            mediaDetails: PlayerMediaDetails(media: mediaItem, preview: preview),
            episodeDetails: activeEpisode.map(PlayerEpisodeDetails.init)
        )
        #if os(visionOS)
        let resuming = resumeRelease != nil
        if let release = resumeRelease ?? automaticRelease, availableStreams == nil, streamPool.count == 1,
           !stream.streamURL.isFileURL, resuming == (primaryPlaybackResumeTime != nil),
           let scope = currentTorrentSearchScope, scope.episodeID == activeEpisodeId,
           activeTorrentSearchScope == scope || publishedTorrentSearchScope == scope,
           let target = PlayerInSessionSourceTarget(session: request, episodeID: activeEpisodeId) {
            // A fast indexer can deliver the winning release while the rest
            // are still running. Never wait for them or start a second search.
            let rows = activeTorrentSearchScope == scope ? sourceDiscovery.readyRows : torrentSearch.allResultsSnapshot
            if let reserve = PlayerOpeningReserve(target: target, generation: appState.dataMutationGeneration,
                primary: stream, release: release, rows: rows, search: torrentSearch, forResume: resuming) {
                if resuming { request.resumeVersions = PlayerResumeVersions(reserve) }
                else { request.openingReserve = reserve }
            }
        }
        #endif
        return request
    }

    private func resolvedStreamEpisode(for stream: StreamInfo) -> Episode? {
        guard mediaItem?.type == .series,
              let season = stream.recoveryContext?.seasonNumber,
              let episodeNumber = stream.recoveryContext?.episodeNumber else {
            return nil
        }
        if let selectedEpisode,
           selectedEpisode.seasonNumber == season,
           selectedEpisode.episodeNumber == episodeNumber {
            return selectedEpisode
        }
        return episodes.first { $0.seasonNumber == season && $0.episodeNumber == episodeNumber }
    }

    private func nextEpisodeCandidate(after episode: Episode?, mediaID: String) -> PlayerSessionRequest.NextEpisodeCandidate? {
        guard let item = mediaItem, item.type == .series, let episode else { return nil }
        return DetailNextEpisodePolicy.nextCandidate(
            selectedEpisode: episode,
            currentEpisodes: episodes,
            seasons: seasons,
            nextSeasonEpisodes: prefetchedNextSeason?.episodes ?? [],
            mediaIDs: successorSeriesIDs(for: item, mediaID: mediaID)
        )
    }

    private func attachRecoveryContext(
        to stream: StreamInfo,
        torrent: TorrentResult,
        preferredService: DebridServiceType?,
        seasonNumber: Int?,
        episodeNumber: Int?,
        sequelParentID: String? = nil,
        retainsReadyTransferForPlayback: Bool = false
    ) -> StreamInfo {
        if retainsReadyTransferForPlayback,
           var context = stream.recoveryContext?.borrowingReadyTransfer(
               mediaID: sequelParentID ?? currentMediaIdentifier ?? mediaItem?.id, mediaType: mediaItem?.type
           ) {
            if sequelParentID != nil { context.seasonNumber = seasonNumber }
            return stream.withRecoveryContext(context)
        }
        let actualService = DebridServiceType(rawValue: stream.debridService) ?? preferredService
        let recoveryContext = StreamRecoveryContext(
            infoHash: torrent.infoHash,
            preferredService: actualService,
            magnetURI: torrent.magnetURI,
            seasonNumber: seasonNumber,
            episodeNumber: episodeNumber,
            mediaID: sequelParentID, mediaType: sequelParentID == nil ? nil : .series
        )
        return stream.withRecoveryContext(recoveryContext)
    }

    private func attachDirectStreamRecoveryContextIfPossible(
        to stream: StreamInfo,
        torrent: TorrentResult,
        preferredService: DebridServiceType?,
        seasonNumber: Int?,
        episodeNumber: Int?
    ) -> StreamInfo {
        let magnetHash = JSONValueParsing.extractInfoHash(from: torrent.magnetURI)
            .flatMap(DebridHashValidator.normalizedInfoHash)
        let recoveryHash = DebridHashValidator.normalizedInfoHash(torrent.infoHash)
            ?? magnetHash
        guard let recoveryHash else {
            return stream
        }

        guard let recoveryContext = StreamRecoveryContext(
            infoHash: recoveryHash,
            preferredService: preferredService,
            magnetURI: torrent.magnetURI,
            seasonNumber: seasonNumber,
            episodeNumber: episodeNumber
        ) else {
            return stream
        }

        return stream.withRecoveryContext(recoveryContext)
    }

    private func fetchAllEpisodesForSeries(mutationGeneration: UInt64) async throws -> [Episode] {
        guard let mediaItem, mediaItem.type == .series else { return [] }
        try await ensureWatchCatalogMutationIsCurrent(mutationGeneration)

        let loadedBySeason = Dictionary(grouping: episodes, by: \.seasonNumber)
        guard !seasons.isEmpty else {
            let loadedEpisodes = deduplicatedEpisodes(Array(loadedBySeason.values.joined()))
            try DetailSeriesCatalogBudgetPolicy.validateEpisodeCount(loadedEpisodes.count)
            return loadedEpisodes
        }

        let boundedSeasons = try DetailSeriesCatalogBudgetPolicy.boundedSeasons(seasons)
        let service = metadataProviderFactory(currentMetadataConfiguration)
        let lookupIDs = DetailMetadataLookupPolicy.episodeLookupIDs(
            for: mediaItem,
            preference: service.detailLookupPreference
        )
        var allEpisodes: [Episode] = []
        var metadataRequestCount = 0

        for season in boundedSeasons {
            try await ensureWatchCatalogMutationIsCurrent(mutationGeneration)
            if let loadedSeasonEpisodes = loadedBySeason[season.seasonNumber],
               !loadedSeasonEpisodes.isEmpty,
               loadedSeasonEpisodes.count >= season.episodeCount {
                allEpisodes.append(contentsOf: loadedSeasonEpisodes)
                try DetailSeriesCatalogBudgetPolicy.validateEpisodeCount(allEpisodes.count)
                continue
            }

            let seasonCatalog = try await loadFirstEpisodeCatalog(
                from: lookupIDs,
                type: mediaItem.type,
                season: season.seasonNumber,
                service: service,
                beforeRequest: { [weak self] in
                    guard let self else { throw CancellationError() }
                    try await self.ensureWatchCatalogMutationIsCurrent(mutationGeneration)
                    metadataRequestCount += 1
                    guard metadataRequestCount <= DetailSeriesCatalogBudgetPolicy.maximumMetadataRequests else {
                        throw DetailSeriesCatalogBudgetError.tooManyRequests(
                            limit: DetailSeriesCatalogBudgetPolicy.maximumMetadataRequests
                        )
                    }
                }
            )
            try await ensureWatchCatalogMutationIsCurrent(mutationGeneration)
            allEpisodes.append(contentsOf: seasonCatalog.episodes)
            try DetailSeriesCatalogBudgetPolicy.validateEpisodeCount(allEpisodes.count)
        }

        let deduplicated = deduplicatedEpisodes(allEpisodes)
        try DetailSeriesCatalogBudgetPolicy.validateEpisodeCount(deduplicated.count)
        return deduplicated
    }

    private func ensureWatchCatalogMutationIsCurrent(_ generation: UInt64) async throws {
        try Task.checkCancellation()
        guard await appState.dataMutationGate.isCurrent(generation: generation) else {
            throw DataMutationGateError.staleGeneration
        }
    }

    private func deduplicatedEpisodes(_ episodes: [Episode]) -> [Episode] {
        var seenEpisodeIDs: Set<String> = []
        return episodes.filter { episode in
            seenEpisodeIDs.insert(episode.id).inserted
        }
    }

    private func refreshLibraryState() async {
        guard !Task.isCancelled, !appState.isResettingAllData, let mediaIdentifier = currentMediaIdentifier else { return }
        libraryStateReadRevision &+= 1
        let revision = libraryStateReadRevision
        let detailGeneration = detailLoadGeneration
        let dataGeneration = appState.dataMutationGeneration
        let database = appState.database

        async let watchlistMembership = try? database.isInLibrary(mediaId: mediaIdentifier, listType: .watchlist)
        async let favoritesMembership = try? database.isInLibrary(mediaId: mediaIdentifier, listType: .favorites)
        async let watchlistFolders = try? database.fetchAllLibraryFolders(listType: .watchlist)
        async let favoriteFolders = try? database.fetchAllLibraryFolders(listType: .favorites)
        let (watchlist, favorites, watchFolders, favFolders) = await (watchlistMembership, favoritesMembership, watchlistFolders, favoriteFolders)

        guard !Task.isCancelled, !appState.isResettingAllData, revision == libraryStateReadRevision,
              detailGeneration == detailLoadGeneration, dataGeneration == appState.dataMutationGeneration,
              mediaIdentifier == currentMediaIdentifier else { return }
        if let watchlist { mediaLibrary.isInWatchlist = watchlist }
        if let favorites { mediaLibrary.isInFavorites = favorites }
        if let watchFolders { mediaLibrary.watchlistFolders = sortedFolders(watchFolders) }
        if let favFolders { mediaLibrary.favoriteFolders = sortedFolders(favFolders) }
    }

    private func refreshWatchHistoryState() async {
        guard !Task.isCancelled, !appState.isResettingAllData else { return }
        watchHistoryReadRevision &+= 1
        let revision = watchHistoryReadRevision
        let detailGeneration = detailLoadGeneration
        let dataGeneration = appState.dataMutationGeneration
        guard let mediaIdentifier = currentMediaIdentifier,
              let mediaType = mediaItem?.type ?? previewContext?.type else {
            mediaLibrary.watchHistory = nil
            movieWatchMarkMediaID = nil
            episodeWatchStates = [:]
            clearEpisodePlaybackStates()
            return
        }
        // A movie preview key is not the resolved title key. Let the
        // active Details load own the first read after metadata is known.
        if mediaType == .movie && mediaItem?.type != .movie { return }
        func ownsRead() -> Bool {
            !Task.isCancelled && !appState.isResettingAllData && revision == watchHistoryReadRevision
                && detailGeneration == detailLoadGeneration && dataGeneration == appState.dataMutationGeneration
                && mediaIdentifier == currentMediaIdentifier
        }

        do {
            if mediaType == .movie {
                try await appState.playbackCheckpointQueue.settleSubmittedWrites(
                    for: .init(mediaID: mediaIdentifier, episodeID: nil), catalogEpisode: nil, in: appState.database)
                let movieState = try await appState.database.fetchMovieWatchState(mediaID: mediaIdentifier)
                guard ownsRead() else { return }
                mediaLibrary.watchHistory = movieState.history
                movieWatchMarkMediaID = movieState.hasMark ? mediaIdentifier : nil
                movieSavedPositionRecovery = nil
            } else {
                let history = try await appState.database.fetchTitlePlaybackCheckpoint(mediaID: mediaIdentifier, type: mediaType)
                guard ownsRead() else { return }
                mediaLibrary.watchHistory = history
                movieWatchMarkMediaID = nil
            }
        } catch {
            // A failed read is not evidence that the movie has no checkpoint.
            // Preserve the last known row, but don't launch from it.
            if mediaType == .movie, ownsRead() { movieSavedPositionRecovery = .retryAvailable }
            return
        }

        if mediaType == .series {
            await loadEpisodeWatchStates()
        } else {
            if !episodePlaybackStates.isEmpty { clearEpisodePlaybackStates() }
            if !episodeWatchStates.isEmpty {
                episodeWatchStates = [:]
            }
        }
    }

    private func refreshFeedbackState() async {
        let mediaID = currentMediaIdentifier
        let generation = operationGeneration
        let dataRevision = appState.dataMutationGeneration
        let draft = try? await readRatingDraft()
        guard !Task.isCancelled, mediaID == currentMediaIdentifier, generation == operationGeneration,
              dataRevision == appState.dataMutationGeneration else { return }
        if let draft { feedbackScaleMode = draft.scale }
        currentFeedbackValue = draft?.savedValue
    }

    private func sortedFolders(_ folders: [LibraryFolder]) -> [LibraryFolder] {
        folders.sorted { lhs, rhs in
            if lhs.isSystem != rhs.isSystem {
                return lhs.isSystem
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    private func resolvedFolderName(for listType: UserLibraryEntry.ListType, folderId: String) -> String {
        let folders: [LibraryFolder]
        switch listType {
        case .watchlist:
            folders = mediaLibrary.watchlistFolders
        case .favorites:
            folders = mediaLibrary.favoriteFolders
        case .history:
            folders = []
        }
        return folders.first(where: { $0.id == folderId })?.name ?? listType.displayName
    }

    private func handleLibraryError(_ error: Error, fallbackPrefix: String) {
        let appError = AppError(
            error,
            fallback: .unknown(DetailErrorPresentationPolicy.prefixedMessage(fallbackPrefix, error: error))
        )
        mediaLibrary.statusMessage = appError.errorDescription
        viewState = .error(appError)
    }

    private func invalidateSearchResultsForEpisodeChange() {
        cancelTorrentDiscovery()
        torrentSearch.invalidateForEpisodeChange()
        debridResolver.clearStreams()
        lastFailedTorrent = nil
        versionsWithoutEpisodeFile = []
        clearError()
    }

    private func setError(_ error: Error, fallback: AppError) {
        lastFailedPhase = loadingPhase
        viewState = .error(AppError(error, fallback: fallback))
    }

    func searchContextKey(mediaID: String, season: Int?, episode: Int?) -> String {
        guard mediaItem?.type == .series else {
            return mediaID
        }
        let seasonPart = season.map(String.init) ?? "0"
        let episodePart = episode.map(String.init) ?? "0"
        return "\(mediaID)-s\(seasonPart)e\(episodePart)"
    }

    private func sourceFilterOptionsFromSettings() async throws -> SourceFilterOptions {
        try await SourceFilterOptions.load(settings: appState.settingsManager)
    }

    private func applySourceFilters(_ options: SourceFilterOptions, resumeChecks: Bool = false) {
        let changed = options != torrentSearch.sourceFilterOptions
        torrentSearch.setSourceFilterOptions(options)
        guard let scope = currentTorrentSearchScope else { return }
        if activeTorrentSearchScope == scope {
            guard changed else { return }
            sourceDiscovery.updateEligibleSources(SourceFilterPolicy.discoveryCandidates(sourceDiscovery.partialRows, options: options))
            publishReadySourceChoices()
        } else {
            guard retainsSearchResults(for: scope), changed || (resumeChecks && !isCheckingSourceAvailability) else { return }
            // A retained catalog can outlive the check that was interrupted
            // when Detail was covered. Completed failures still require Retry.
            sourceDiscovery.updateEligibleSources(torrentSearch.cacheCheckCandidates, excluding: unverifiedSourceCacheKeys)
        }
        startCacheEnrichment(scope: scope, revision: cacheEnrichmentRevision)
    }

    @discardableResult
    func refreshSourceFilters() async -> Bool {
        guard let scope = currentTorrentSearchScope else { return false }
        let revision = cacheEnrichmentRevision
        guard let options = await readPickerSourceLimits(scope: scope, revision: revision),
              ownsTorrentDiscovery(scope: scope, revision: revision) else { return false }
        applySourceFilters(options, resumeChecks: true)
        return true
    }

    /// A resolved link is not the last authority: renderer and external-app
    /// admission can both suspend after it was returned to Detail.
    func confirmSourceLimitsForHandoff(release: TorrentResult, stream: StreamInfo,
                                       choice: TorrentSearchState.ManualVersionChoice? = nil,
                                       ownsLaunch: () -> Bool) async -> DetailSourceLimitsAdmission {
        guard let scope = currentTorrentSearchScope else { return .superseded }
        let revision = cacheEnrichmentRevision
        func isCurrent() -> Bool { ownsLaunch() && ownsTorrentDiscovery(scope: scope, revision: revision) }
        guard isCurrent() else { return .superseded }
        let limits = await readPickerSourceLimits(scope: scope, revision: revision)
        guard isCurrent() else { return .superseded }
        guard let limits else { return .unavailable }
        applySourceFilters(limits)
        return torrentSearch.admitsRelease(release, limits: limits, choice: choice)
            && SourceFilterPolicy.shouldKeepResolved(stream, options: limits) ? .allowed : .excluded
    }

    private func readPickerSourceLimits(scope: TorrentSearchScope, revision: UInt64) async -> SourceFilterOptions? {
        guard ownsTorrentDiscovery(scope: scope, revision: revision) else { return nil }
        let id = UUID()
        sourceLimitsReadID = id
        do {
            let options = try await sourceFilterOptionsFromSettings()
            guard ownsTorrentDiscovery(scope: scope, revision: revision) else { return nil }
            if sourceLimitsReadID == id { lastSourceLimitsFailure = nil }
            return options
        } catch is CancellationError { return nil }
        catch {
            guard sourceLimitsReadID == id, ownsTorrentDiscovery(scope: scope, revision: revision) else { return nil }
            let failedSave = await sourcePlaybackSettings.failedSourceFilterSaveRevision()
            guard sourceLimitsReadID == id, ownsTorrentDiscovery(scope: scope, revision: revision) else { return nil }
            if lastSourceLimitsFailure?.scope != scope || lastSourceLimitsFailure?.presentation.failedSaveRevision != failedSave {
                lastSourceLimitsFailure = (scope, .init(failedSaveRevision: failedSave))
            }
            return nil
        }
    }

    func recoverSourceLimits(_ failure: SourceLimitsFailure, action: SourceLimitsFailure.Action,
                             ownsPage: () -> Bool = { true }) async {
        guard !Task.isCancelled, ownsPage(), let scope = currentTorrentSearchScope,
              sourceLimitsFailure == failure, failure.offers(action),
              sourceLimitsRecoveryID == nil, activeTorrentSearchScope == nil else { return }
        let id = UUID()
        let revision = cacheEnrichmentRevision
        sourceLimitsRecoveryID = id
        defer { if sourceLimitsRecoveryID == id { sourceLimitsRecoveryID = nil } }
        if let failedSave = failure.failedSaveRevision {
            switch action {
            case .check: return
            case .retrySaving: try? await sourcePlaybackSettings.retryFailedSourceFilterSave(revision: failedSave)
            case .useSaved: await sourcePlaybackSettings.discardFailedSourceFilterSave(revision: failedSave)
            }
        }
        guard sourceLimitsRecoveryID == id, ownsPage(), ownsTorrentDiscovery(scope: scope, revision: revision) else { return }
        if publishedTorrentSearchScope == scope, torrentSearch.didSearch {
            await refreshSourceFilters()
        } else {
            await searchTorrents()
        }
    }

    func isLoading(_ phase: LoadingPhase) -> Bool {
        loadingPhase == phase || (phase == .torrentSearch && activeTorrentSearchScope != nil)
    }

    private func beginLoading(_ phase: LoadingPhase) {
        lastFailedPhase = nil
        viewState = .loading(phase)
    }

    private func markLoaded() {
        lastFailedPhase = nil
        viewState = .loaded
    }

    private func finishLoadingIfNeeded(for phase: LoadingPhase) {
        guard case .loading(let activePhase) = viewState, activePhase == phase else { return }
        lastFailedPhase = nil
        viewState = .loaded
    }

    private func clearError() {
        if case .error = viewState {
            viewState = .idle
        }
    }

    private func nextDetailLoadGeneration() -> Int {
        detailLoadGeneration &+= 1
        return detailLoadGeneration
    }

    private func nextSeasonLoadGeneration() -> Int {
        seasonLoadGeneration &+= 1
        return seasonLoadGeneration
    }

    private func isCurrentDetailLoad(_ generation: Int) -> Bool {
        detailLoadGeneration == generation
    }

    private func isCurrentSeasonLoad(_ generation: Int, seasonNumber: Int) -> Bool {
        seasonLoadGeneration == generation && selectedSeason == seasonNumber
    }
}
