import Foundation
@testable import VPStudio

actor StubMetadataProvider: MetadataProvider, DetailMetadataProviding {
    var searchResult = MetadataSearchResult(items: [], page: 1, totalPages: 1, totalResults: 0)
    var detailResult = MediaItem(id: "tt1", type: .movie, title: "Title")
    var seasonsResult: [Season] = []
    var episodesResult: [Episode] = []
    var externalIdsResult = ExternalIds(imdbId: nil, tvdbId: nil)

    func setSearchResult(_ result: MetadataSearchResult) {
        searchResult = result
    }

    func setDetailResult(_ result: MediaItem) {
        detailResult = result
    }

    func setSeasonsResult(_ result: [Season]) {
        seasonsResult = result
    }

    func setEpisodesResult(_ result: [Episode]) {
        episodesResult = result
    }

    func search(query: String, type: MediaType?, page: Int) async throws -> MetadataSearchResult { searchResult }
    func getDetail(id: String, type: MediaType) async throws -> MediaItem { detailResult }
    func getTrending(type: MediaType, timeWindow: TrendingWindow, page: Int) async throws -> MetadataSearchResult { searchResult }
    func getCategory(_ category: MediaCategory, type: MediaType, page: Int) async throws -> MetadataSearchResult { searchResult }
    func discover(type: MediaType, filters: DiscoverFilters) async throws -> MetadataSearchResult { searchResult }
    func getGenres(type: MediaType) async throws -> [Genre] { [] }
    func getSeasons(id: String, type: MediaType) async throws -> [Season] { seasonsResult }
    func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] { episodesResult }
    func getSeasons(tmdbId: Int) async throws -> [Season] { seasonsResult }
    func getEpisodes(tmdbId: Int, season: Int) async throws -> [Episode] { episodesResult }
    func getExternalIds(tmdbId: Int, type: MediaType) async throws -> ExternalIds { externalIdsResult }
}

actor StubIndexerManager: DetailIndexerManaging {
    var searchResults: [TorrentResult] = []
    var searchByQueryResults: [TorrentResult] = []
    var initializeError: Error?
    var searchError: Error?
    var searchByQueryError: Error?

    func setSearchResults(_ results: [TorrentResult]) {
        searchResults = results
    }

    func initialize() async throws {
        if let initializeError { throw initializeError }
    }

    func search(imdbId: String, type: MediaType, season: Int?, episode: Int?) async throws -> [TorrentResult] {
        if let searchError { throw searchError }
        return searchResults
    }

    func searchByQuery(query: String, type: MediaType) async throws -> [TorrentResult] {
        if let searchByQueryError { throw searchByQueryError }
        return searchByQueryResults
    }
}

actor StubDebridManager: DetailDebridManaging {
    var cacheResults: [String: (CacheStatus, DebridServiceType)] = [:]
    var resolvedStream = Fixtures.stream()
    var unrestrictedStream = Fixtures.stream(
        url: "https://rd.example.com/refreshed/direct.mkv",
        fileName: "direct.mkv",
        debridService: DebridServiceType.realDebrid.rawValue
    )
    var resolveError: Error?
    var unrestrictError: Error?
    private(set) var lastResolvedHash: String?
    private(set) var lastResolvedMagnetURI: String?
    private(set) var lastResolvedSeasonNumber: Int?
    private(set) var lastResolvedEpisodeNumber: Int?
    private(set) var instantResolutionCount = 0
    private(set) var lastUnrestrictedLink: String?
    private(set) var lastUnrestrictedServiceType: DebridServiceType?

    func setResolvedStream(_ stream: StreamInfo) {
        resolvedStream = stream
    }

    func setUnrestrictedStream(_ stream: StreamInfo) {
        unrestrictedStream = stream
    }

    func resolveInstantStream(hash: String, preferredService: DebridServiceType?, magnetURI: String?,
                              seasonNumber: Int?, episodeNumber: Int?) async throws -> StreamInfo {
        instantResolutionCount += 1
        return try await resolveStream(hash: hash, preferredService: preferredService, magnetURI: magnetURI,
            seasonNumber: seasonNumber, episodeNumber: episodeNumber)
    }

    func checkCacheAcrossServices(hashes: [String]) async throws -> [String: (CacheStatus, DebridServiceType)] {
        cacheResults
    }

    func resolveStream(
        hash: String,
        preferredService: DebridServiceType?,
        magnetURI: String?,
        seasonNumber: Int?,
        episodeNumber: Int?
    ) async throws -> StreamInfo {
        lastResolvedHash = hash
        lastResolvedMagnetURI = magnetURI
        lastResolvedSeasonNumber = seasonNumber
        lastResolvedEpisodeNumber = episodeNumber
        if let resolveError { throw resolveError }
        return resolvedStream
    }

    func unrestrict(link: String, serviceType: DebridServiceType) async throws -> StreamInfo {
        lastUnrestrictedLink = link
        lastUnrestrictedServiceType = serviceType
        if let unrestrictError { throw unrestrictError }
        return unrestrictedStream
    }
}

actor StubDownloadManager: DetailDownloadManaging, DownloadManaging {
    var downloads: [DownloadTask] = []
    var enqueueError: Error?
    var retryError: Error?
    var removeError: Error?
    var retryFailures: Set<String> = []
    var removeFailures: Set<String> = []
    private(set) var statusRequests: [Set<String>] = []
    private var enqueueSnapshotStatus: DownloadStatus?

    func setDownloads(_ tasks: [DownloadTask]) {
        downloads = tasks
    }

    func setEnqueueSnapshotStatus(_ status: DownloadStatus) {
        enqueueSnapshotStatus = status
    }

    func setRetryError(_ error: Error?) {
        retryError = error
    }

    func setRemoveError(_ error: Error?) {
        removeError = error
    }

    func setRetryFailures(_ ids: Set<String>) {
        retryFailures = ids
    }

    func setRemoveFailures(_ ids: Set<String>) {
        removeFailures = ids
    }

    func enqueueDownload(stream: StreamInfo, mediaId: String, episodeId: String?, mediaTitle: String = "", mediaType: String = "movie", posterPath: String? = nil, seasonNumber: Int? = nil, episodeNumber: Int? = nil, episodeTitle: String? = nil) async throws -> DownloadTask {
        if let enqueueError { throw enqueueError }
        let task = DownloadTask(mediaId: mediaId, episodeId: episodeId, streamURL: stream.streamURL.absoluteString, fileName: stream.fileName, mediaTitle: mediaTitle, mediaType: mediaType, posterPath: posterPath, seasonNumber: seasonNumber, episodeNumber: episodeNumber, episodeTitle: episodeTitle)
        var snapshot = task
        if let enqueueSnapshotStatus { snapshot.status = enqueueSnapshotStatus }
        downloads.append(snapshot)
        return task
    }

    func listDownloads() async throws -> [DownloadTask] { downloads }

    func downloadStatuses(for taskIDs: Set<String>) async throws -> [String: DownloadStatus] {
        statusRequests.append(taskIDs)
        return Dictionary(downloads.lazy.filter { taskIDs.contains($0.id) }.map { ($0.id, $0.status) },
                          uniquingKeysWith: { first, _ in first })
    }

    func pauseDownload(id: String) async throws {
        if let index = downloads.firstIndex(where: { $0.id == id }), !downloads[index].status.isTerminal {
            downloads[index].status = .paused
        }
    }

    func resumeDownload(id: String) async throws {
        if let index = downloads.firstIndex(where: { $0.id == id }), downloads[index].status == .paused {
            downloads[index].status = .queued
        }
    }

    func cancelDownload(id: String) async {
        if let index = downloads.firstIndex(where: { $0.id == id }) {
            downloads[index].status = .cancelled
        }
    }

    func retryDownload(id: String) async throws {
        if let retryError { throw retryError }
        if retryFailures.contains(id) {
            throw NSError(domain: "StubDownloadManager", code: 1, userInfo: [NSLocalizedDescriptionKey: "Retry failed for \(id)"])
        }
        if let index = downloads.firstIndex(where: { $0.id == id }) {
            downloads[index].status = .queued
        }
    }

    func removeDownload(id: String) async throws {
        if let removeError { throw removeError }
        if removeFailures.contains(id) {
            throw NSError(domain: "StubDownloadManager", code: 2, userInfo: [NSLocalizedDescriptionKey: "Remove failed for \(id)"])
        }
        downloads.removeAll { $0.id == id }
    }

    func removeReviewedCompletedDownload(_ item: CompletedDownloadsReview.Item) async throws -> Bool {
        guard let task = downloads.first(where: { $0.id == item.id }), item.matches(task) else { return false }
        try await removeDownload(id: item.id)
        return true
    }

    func removeDownloads(mediaId: String) async throws {
        if let removeError { throw removeError }
        downloads.removeAll { $0.mediaId == mediaId }
    }
}

struct StubAIProvider: AIProvider {
    let providerKind: AIProviderKind
    let result: Result<AIProviderResponse, Error>

    func complete(system: String, userMessage: String) async throws -> AIProviderResponse {
        switch result {
        case .success(let response): return response
        case .failure(let error): throw error
        }
    }
}

actor TestSecretStore: SecretStore {
    private var values: [String: String] = [:]

    func setSecret(_ value: String, for key: String) async throws {
        values[key] = value
    }

    func getSecret(for key: String) async throws -> String? {
        values[key]
    }

    func deleteSecret(for key: String) async throws {
        values[key] = nil
    }

    func deleteAllSecrets() async throws {
        values.removeAll()
    }
}
