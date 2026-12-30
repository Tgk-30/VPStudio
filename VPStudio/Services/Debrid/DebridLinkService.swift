import Foundation

actor DebridLinkService: DebridScopedLinkProviding {
    let serviceType: DebridServiceType = .debridLink
    private let apiToken: String
    private let baseURL = "https://debrid-link.com/api/v2"
    private let session: URLSession
    private var selectedFileIDsByTorrent: [String: Set<Int>] = [:]
    private var episodeSelectionByTorrent: [String: DebridEpisodeFileRequest] = [:]

    init(apiToken: String, session: URLSession = DebridHTTPSession.hardened) {
        self.apiToken = apiToken
        self.session = session
    }

    func validateToken() async throws -> Bool {
        let _: DLResponse<DLAccountInfo> = try await request(method: "GET", path: "/account/infos")
        return true
    }

    func getAccountInfo() async throws -> DebridAccountInfo {
        let response: DLResponse<DLAccountInfo> = try await request(method: "GET", path: "/account/infos")
        return DebridAccountInfo(
            username: response.value?.pseudo ?? "Unknown",
            email: response.value?.email,
            // premiumLeft is SECONDS REMAINING (a countdown), not an absolute
            // epoch — Debrid-Link differs from Premiumize's premium_until here.
            // Treating it as epoch dated every valid account to Jan 1970 and
            // showed "Premium expired" while isPremium was true.
            premiumExpiry: response.value?.premiumLeft.flatMap { Date(timeIntervalSinceNow: TimeInterval($0)) },
            isPremium: (response.value?.premiumLeft ?? 0) > 0
        )
    }

    func checkCache(hashes: [String]) async throws -> [String: CacheStatus] {
        guard !hashes.isEmpty else { return [:] }
        var cacheComponents = URLComponents()
        cacheComponents.queryItems = [URLQueryItem(name: "url", value: hashes.joined(separator: ","))]
        let cacheQuery = cacheComponents.percentEncodedQuery ?? ""
        let response: DLResponse<[String: DLCacheResult]> = try await request(method: "GET", path: "/seedbox/cached?\(cacheQuery)")

        var result: [String: CacheStatus] = [:]
        for hash in hashes {
            if let cached = response.value?[hash.lowercased()], cached.files != nil {
                result[hash.lowercased()] = .cached(fileId: nil, fileName: nil, fileSize: nil)
            } else {
                result[hash.lowercased()] = .notCached
            }
        }
        return result
    }

    func addMagnet(hash: String) async throws -> String {
        try await addMagnet(hash: hash, magnetURI: nil)
    }

    func addMagnet(hash: String, magnetURI: String?) async throws -> String {
        let magnet = try DebridMagnetInput.preferredMagnetURI(
            hash: hash,
            suppliedMagnetURI: magnetURI
        )
        let body = formBody([
            URLQueryItem(name: "url", value: magnet),
            URLQueryItem(name: "async", value: "true"),
        ])
        let response: DLResponse<DLAddResponse> = try await request(method: "POST", path: "/seedbox/add", body: body)
        if response.success == false {
            let reason = response.error ?? response.message ?? "Debrid-Link rejected the magnet"
            throw DebridError.networkError(reason)
        }
        guard let id = response.value?.id, !id.isEmpty else {
            throw DebridError.networkError("Debrid-Link did not return a torrent id")
        }
        return id
    }

    func selectFiles(torrentId: String, fileIds: [Int]) async throws {
        if fileIds.isEmpty {
            selectedFileIDsByTorrent.removeValue(forKey: torrentId)
            episodeSelectionByTorrent.removeValue(forKey: torrentId)
            return
        }
        selectedFileIDsByTorrent[torrentId] = Set(fileIds)
        episodeSelectionByTorrent.removeValue(forKey: torrentId)
    }

    func selectMatchingEpisodeFile(
        torrentId: String,
        seasonNumber: Int,
        episodeNumber: Int,
        resolvedFileNameHint: String?,
        resolvedFileSizeHint: Int64?
    ) async throws -> Bool {
        selectedFileIDsByTorrent.removeValue(forKey: torrentId)
        episodeSelectionByTorrent[torrentId] = DebridEpisodeFileRequest(season: seasonNumber, episode: episodeNumber,
            fileNameHint: resolvedFileNameHint, fileSizeHint: resolvedFileSizeHint)
        return true
    }

    func cleanupRemoteTransfer(torrentId: String) async throws {
        selectedFileIDsByTorrent.removeValue(forKey: torrentId)
        episodeSelectionByTorrent.removeValue(forKey: torrentId)
        let _: DLResponse<DLDeleteResponse> = try await request(
            method: "DELETE",
            path: "/seedbox/\(torrentId)/remove"
        )
    }

    func getStreamURL(torrentId: String) async throws -> StreamInfo {
        try await getStreamURL(torrentId: torrentId, scopedSelection: nil)
    }

    func getStreamURL(torrentId: String, selection: DebridLinkFileSelection) async throws -> StreamInfo {
        try await getStreamURL(torrentId: torrentId, scopedSelection: selection)
    }

    private func getStreamURL(torrentId: String, scopedSelection: DebridLinkFileSelection?) async throws -> StreamInfo {
        let legacy = scopedSelection == nil
        let episodeSelection = legacy ? episodeSelectionByTorrent[torrentId] : scopedSelection?.episodeRequest
        let selectedIDs = legacy ? selectedFileIDsByTorrent[torrentId] ?? [] : []
        var listComponents = URLComponents()
        listComponents.queryItems = [URLQueryItem(name: "ids", value: torrentId)]
        let listQuery = listComponents.percentEncodedQuery ?? ""
        let response: DLResponse<[DLTorrentInfo]> = try await request(method: "GET", path: "/seedbox/list?\(listQuery)")
        guard let torrent = response.value?.first else { throw DebridError.torrentNotFound(torrentId) }
        guard torrent.downloadPercent == 100 else {
            throw DebridError.fileNotReady("downloading")
        }

        let files = torrent.files ?? []
        let chosenFile: DLFile?
        if let episodeSelection {
            chosenFile = episodeSelection.preferredFile(in: files, name: \.resolvedFileName, size: \.size)
        } else if !legacy {
            chosenFile = DebridMovieFile.preferred(in: files, name: \.resolvedFileName, size: \.size)
            guard chosenFile != nil else { throw DebridMovieFile.unavailable }
        } else {
            chosenFile = files.enumerated().first { selectedIDs.contains($0.element.id ?? ($0.offset + 1)) }?.element
                ?? files.first
        }
        guard let link = chosenFile?.downloadUrl else {
            if legacy { clearSelectionState(for: torrentId) }
            if episodeSelection != nil {
                throw DebridError.noEpisodeFile(service: "Debrid-Link")
            }
            throw DebridError.torrentNotFound(torrentId)
        }
        let url = try DebridRemoteStreamURLPolicy.validatedURL(
            from: link,
            errorMessage: "Invalid URL"
        )
        if legacy { clearSelectionState(for: torrentId) }
        let fileName = chosenFile?.resolvedFileName ?? torrent.name ?? "Unknown"
        let sizeBytes = chosenFile?.size ?? (files.count == 1 ? torrent.totalSize : nil)
        return StreamInfo(
            streamURL: url,
            quality: VideoQuality.parse(from: fileName),
            codec: VideoCodec.parse(from: fileName),
            audio: AudioFormat.parse(from: fileName),
            source: SourceType.parse(from: fileName),
            hdr: HDRFormat.parse(from: fileName),
            fileName: fileName,
            sizeBytes: sizeBytes,
            debridService: serviceType.rawValue
        )
    }

    func unrestrict(link: String) async throws -> URL {
        try DebridRemoteStreamURLPolicy.validatedURL(from: link, errorMessage: "Invalid URL")
    }

    private func request<T: Decodable>(method: String, path: String, body: String? = nil) async throws -> T {
        guard let url = URL(string: baseURL + path) else {
            throw DebridError.networkError("Invalid request URL")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 30
        request.setValue("Bearer \(apiToken)", forHTTPHeaderField: "Authorization")
        if let body {
            request.httpBody = Data(body.utf8)
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        }
        let (data, http) = try await DebridHTTPExecutor.data(for: request, session: session)

        switch http.statusCode {
        case 200...299:
            break
        case 401:
            throw DebridError.unauthorized
        case 429:
            throw DebridError.rateLimited
        default:
            let message = String(data: data, encoding: .utf8) ?? ""
            throw DebridError.httpError(http.statusCode, message)
        }

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(T.self, from: data)
    }

    private func formBody(_ items: [URLQueryItem]) -> String {
        var components = URLComponents()
        components.queryItems = items
        return components.percentEncodedQuery ?? ""
    }

    private func clearSelectionState(for torrentId: String) {
        selectedFileIDsByTorrent.removeValue(forKey: torrentId)
        episodeSelectionByTorrent.removeValue(forKey: torrentId)
    }
}

private struct DLResponse<T: Decodable & Sendable>: Sendable {
    let success: Bool?
    let value: T?
    let error: String?
    let message: String?
}
extension DLResponse: Decodable {}

private struct DLAccountInfo: Sendable { let pseudo: String?; let email: String?; let premiumLeft: Int? }
extension DLAccountInfo: Decodable {}

private struct DLCacheResult: Sendable { let files: [DLFile]? }
extension DLCacheResult: Decodable {}

private struct DLFile: Sendable {
    let id: Int?
    let name: String?
    let size: Int64?
    let downloadUrl: String?

    var resolvedFileName: String? {
        name ?? downloadUrl.flatMap { URL(string: $0)?.lastPathComponent }
    }
}
extension DLFile: Decodable {}

private struct DLAddResponse: Sendable { let id: String? }
extension DLAddResponse: Decodable {}

private struct DLDeleteResponse: Sendable {
    let removed: Int?
}
extension DLDeleteResponse: Decodable {}

private struct DLTorrentInfo: Sendable { let name: String?; let totalSize: Int64?; let downloadPercent: Int?; let files: [DLFile]? }
extension DLTorrentInfo: Decodable {}
