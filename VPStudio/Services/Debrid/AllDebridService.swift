import Foundation

actor AllDebridService: DebridScopedLinkProviding {
    let serviceType: DebridServiceType = .allDebrid
    private let apiToken: String
    private let baseURL = "https://api.alldebrid.com/v4"
    private let session: URLSession
    private let agent = "VPStudio"
    private var selectedFileIDsByTorrent: [String: Set<Int>] = [:]

    init(apiToken: String, session: URLSession = DebridHTTPSession.hardened) {
        self.apiToken = apiToken
        self.session = session
    }

    func validateToken() async throws -> Bool {
        let _: ADResponse<ADUser> = try await request(path: "/user", params: [:])
        return true
    }

    func getAccountInfo() async throws -> DebridAccountInfo {
        let response: ADResponse<ADUser> = try await request(path: "/user", params: [:])
        let user = response.data
        return DebridAccountInfo(
            username: user.user?.username ?? "Unknown",
            email: user.user?.email,
            premiumExpiry: nil,
            isPremium: user.user?.isPremium ?? false
        )
    }

    func checkCache(hashes: [String]) async throws -> [String: CacheStatus] {
        guard !hashes.isEmpty else { return [:] }
        let params = hashes.enumerated().reduce(into: [String: String]()) { result, pair in
            result["magnets[\(pair.offset)]"] = pair.element
        }
        let response: ADResponse<ADInstantResponse> = try await request(path: "/magnet/instant", params: params)

        var result: [String: CacheStatus] = hashes.reduce(into: [String: CacheStatus]()) { partialResult, hash in
            partialResult[hash.lowercased()] = .notCached
        }
        if let magnets = response.data.magnets {
            for magnet in magnets {
                let hash = (magnet.hash ?? "").lowercased()
                guard !hash.isEmpty else { continue }
                if magnet.instant == true {
                    result[hash] = .cached(fileId: nil, fileName: nil, fileSize: nil)
                } else {
                    result[hash] = .notCached
                }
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
        let params = ["magnets[0]": magnet]
        let response: ADResponse<ADUploadResponse> = try await request(path: "/magnet/upload", params: params, method: "POST")
        guard let id = response.data.magnets?.first?.id else {
            throw DebridError.invalidHash(hash)
        }
        return String(id)
    }

    func selectFiles(torrentId: String, fileIds: [Int]) async throws {
        if fileIds.isEmpty {
            selectedFileIDsByTorrent.removeValue(forKey: torrentId)
            return
        }
        selectedFileIDsByTorrent[torrentId] = Set(fileIds)
    }

    func selectMatchingEpisodeFile(
        torrentId: String,
        seasonNumber: Int,
        episodeNumber: Int
    ) async throws -> Bool {
        let params = ["id": torrentId]
        let response: ADResponse<ADMagnetStatus> = try await request(path: "/magnet/status", params: params)
        guard let links = response.data.links else { return false }
        return try await selectMatchingEpisodeFile(
            torrentId: torrentId,
            seasonNumber: seasonNumber,
            episodeNumber: episodeNumber,
            resolvedFileNameHint: nil,
            resolvedFileSizeHint: nil,
            links: links
        )
    }

    func selectMatchingEpisodeFile(
        torrentId: String,
        seasonNumber: Int,
        episodeNumber: Int,
        resolvedFileNameHint: String?,
        resolvedFileSizeHint: Int64?
    ) async throws -> Bool {
        let params = ["id": torrentId]
        let response: ADResponse<ADMagnetStatus> = try await request(path: "/magnet/status", params: params)
        guard let links = response.data.links else { return false }
        return try await selectMatchingEpisodeFile(
            torrentId: torrentId,
            seasonNumber: seasonNumber,
            episodeNumber: episodeNumber,
            resolvedFileNameHint: resolvedFileNameHint,
            resolvedFileSizeHint: resolvedFileSizeHint,
            links: links
        )
    }

    private func selectMatchingEpisodeFile(
        torrentId: String,
        seasonNumber: Int,
        episodeNumber: Int,
        resolvedFileNameHint: String?,
        resolvedFileSizeHint: Int64?,
        links: [ADLink]
    ) async throws -> Bool {
        let request = DebridEpisodeFileRequest(season: seasonNumber, episode: episodeNumber,
            fileNameHint: resolvedFileNameHint, fileSizeHint: resolvedFileSizeHint)
        guard let index = request.preferredFile(in: Array(links.indices),
                                                name: { links[$0].filename }, size: { links[$0].size }) else {
            selectedFileIDsByTorrent.removeValue(forKey: torrentId)
            return false
        }
        // The legacy API uses one-based indices. Scoped playback does not
        // carry any positional selection across status responses.
        try await selectFiles(torrentId: torrentId, fileIds: [index + 1])
        return true
    }

    func cleanupRemoteTransfer(torrentId: String) async throws {
        selectedFileIDsByTorrent.removeValue(forKey: torrentId)
        let _: ADResponse<ADDeleteResponse> = try await request(
            path: "/magnet/delete",
            params: ["id": torrentId],
            method: "POST"
        )
    }

    func getStreamURL(torrentId: String) async throws -> StreamInfo {
        try await getStreamURL(torrentId: torrentId, scopedSelection: nil)
    }

    func getStreamURL(torrentId: String, selection: DebridLinkFileSelection) async throws -> StreamInfo {
        try await getStreamURL(torrentId: torrentId, scopedSelection: selection)
    }

    private func getStreamURL(torrentId: String, scopedSelection: DebridLinkFileSelection?) async throws -> StreamInfo {
        let params = ["id": torrentId]
        let response: ADResponse<ADMagnetStatus> = try await request(path: "/magnet/status", params: params)
        let status = response.data

        guard status.statusCode == 4 else {
            throw DebridError.fileNotReady(status.status ?? "processing")
        }

        let links = status.links ?? []
        let chosenLink: ADLink?
        if let episode = scopedSelection?.episodeRequest {
            guard let file = episode.preferredFile(in: links, name: \.filename, size: \.size) else {
                throw DebridError.noEpisodeFile(service: "AllDebrid")
            }
            chosenLink = file
        } else if scopedSelection == nil {
            let selectedIDs = selectedFileIDsByTorrent[torrentId] ?? []
            chosenLink = links.enumerated().first { selectedIDs.contains($0.offset + 1) }?.element ?? links.first
        } else {
            chosenLink = DebridMovieFile.preferred(in: links, name: {
                $0.filename ?? (links.count == 1 ? status.filename : nil)
            }, size: \.size)
            guard chosenLink != nil else { throw DebridMovieFile.unavailable }
        }
        guard let chosenLink, let link = chosenLink.link else {
            throw DebridError.torrentNotFound(torrentId)
        }

        if scopedSelection == nil { selectedFileIDsByTorrent.removeValue(forKey: torrentId) }
        try Task.checkCancellation()
        let url = try await unrestrict(link: link)
        let fileName = chosenLink.filename ?? status.filename ?? "Unknown"
        let metadataCandidates = [chosenLink.filename, status.filename, url.lastPathComponent]
        let sizeBytes = chosenLink.size ?? (links.count == 1 ? status.size : nil)

        return StreamInfo(
            streamURL: url,
            quality: DebridStreamMetadata.quality(from: metadataCandidates),
            codec: DebridStreamMetadata.codec(from: metadataCandidates),
            audio: DebridStreamMetadata.audio(from: metadataCandidates),
            source: DebridStreamMetadata.source(from: metadataCandidates),
            hdr: DebridStreamMetadata.hdr(from: metadataCandidates),
            fileName: fileName,
            sizeBytes: sizeBytes,
            debridService: serviceType.rawValue
        )
    }

    func unrestrict(link: String) async throws -> URL {
        let params = ["link": link]
        let response: ADResponse<ADUnlockResponse> = try await request(path: "/link/unlock", params: params)
        guard let urlStr = response.data.link else {
            throw DebridError.networkError("Invalid unrestrict URL")
        }
        return try DebridRemoteStreamURLPolicy.validatedURL(
            from: urlStr,
            errorMessage: "Invalid unrestrict URL"
        )
    }

    private static let formEncodingAllowed: CharacterSet = {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=")
        return allowed
    }()

    // MARK: - HTTP

    private func request<T: Decodable>(path: String, params: [String: String], method: String = "GET") async throws -> T {
        guard var components = URLComponents(string: baseURL + path) else {
            throw DebridError.networkError("Invalid request URL")
        }
        var allParams = params
        allParams["agent"] = agent

        if method == "GET" {
            components.queryItems = allParams.map { URLQueryItem(name: $0.key, value: $0.value) }
        }

        guard let url = components.url else {
            throw DebridError.networkError("Invalid request URL")
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 30
        request.setValue("Bearer \(apiToken)", forHTTPHeaderField: "Authorization")

        if method == "POST" {
            let body = allParams.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: Self.formEncodingAllowed) ?? $0.value)" }.joined(separator: "&")
            request.httpBody = Data(body.utf8)
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        }

        let (data, httpResponse) = try await DebridHTTPExecutor.data(for: request, session: session)

        switch httpResponse.statusCode {
        case 200...299:
            break
        case 401, 403:
            throw DebridError.unauthorized
        case 429:
            throw DebridError.rateLimited
        default:
            let message = String(data: data, encoding: .utf8) ?? ""
            throw DebridError.httpError(httpResponse.statusCode, message)
        }

        // AllDebrid v4 returns application errors as HTTP 200 with
        // {"status":"error","error":{...}} and no "data" key. Decoding
        // ADResponse<T> (non-optional data) against that body surfaces an
        // opaque DecodingError — map the envelope to typed DebridErrors first
        // so expired tokens and body-level rate limits are classified.
        if let envelope = try? JSONDecoder().decode(ADErrorEnvelope.self, from: data),
           envelope.status == "error" {
            throw Self.debridError(fromCode: envelope.error?.code, message: envelope.error?.message)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    private static func debridError(fromCode code: String?, message: String?) -> DebridError {
        let code = code ?? ""
        if code.hasPrefix("AUTH_") { return .unauthorized }
        if code.contains("TOO_MANY") || code.contains("LIMIT") { return .rateLimited }
        return .httpError(200, message ?? code)
    }

}

// MARK: - AllDebrid API Models

private struct ADResponse<T: Decodable & Sendable>: Sendable {
    let status: String
    let data: T
}
extension ADResponse: Decodable {}

private struct ADErrorEnvelope: Sendable {
    struct Body: Decodable, Sendable {
        let code: String?
        let message: String?
    }
    let status: String
    let error: Body?
}
extension ADErrorEnvelope: Decodable {}

private struct ADUser: Sendable {
    let user: ADUserInfo?
}
extension ADUser: Decodable {}

private struct ADUserInfo: Sendable {
    let username: String?
    let email: String?
    let isPremium: Bool?
}
extension ADUserInfo: Decodable {}

private struct ADInstantResponse: Sendable {
    let magnets: [ADInstantMagnet]?
}
extension ADInstantResponse: Decodable {}

private struct ADInstantMagnet: Sendable {
    let hash: String?
    let instant: Bool?
}
extension ADInstantMagnet: Decodable {}

private struct ADUploadResponse: Sendable {
    let magnets: [ADUploadedMagnet]?
}
extension ADUploadResponse: Decodable {}

private struct ADUploadedMagnet: Sendable {
    // A rejected magnet inside an HTTP-200 success carries an error object and
    // no id; a non-optional Int would fail the whole response decode.
    let id: Int?
}
extension ADUploadedMagnet: Decodable {}

private struct ADMagnetStatus: Sendable {
    let id: Int?
    let filename: String?
    let size: Int64?
    let status: String?
    let statusCode: Int?
    let links: [ADLink]?
}
extension ADMagnetStatus: Decodable {}

private struct ADLink: Sendable {
    let link: String?
    let filename: String?
    let size: Int64?
}
extension ADLink: Decodable {}

private struct ADUnlockResponse: Sendable {
    let link: String?
    let filename: String?
    let filesize: Int64?
}
extension ADUnlockResponse: Decodable {}

private struct ADDeleteResponse: Sendable {
    let message: String?
}
extension ADDeleteResponse: Decodable {}
