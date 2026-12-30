import Foundation

actor TorBoxService: DebridReadyTransferProviding, DebridCachedMagnetAdding, DebridScopedLinkProviding,
                     DebridCloudTransferRemoving, DebridCloudTransferAdding {
    let serviceType: DebridServiceType = .torBox
    private let apiToken: String
    private let baseURL = "https://api.torbox.app/v1/api"
    private let session: URLSession
    private var selectedFileIDsByTorrent: [String: Set<Int>] = [:]
    private static let playbackRequestHeaders = [
        "User-Agent": "VPStudio/1.0",
        "Accept": "video/*,*/*;q=0.8"
    ]

    init(apiToken: String, session: URLSession = DebridHTTPSession.hardened) {
        self.apiToken = apiToken
        self.session = session
    }

    func validateToken() async throws -> Bool {
        let _: TBResponse<TBUser> = try await request(method: "GET", path: "/user/me")
        return true
    }

    func getAccountInfo() async throws -> DebridAccountInfo {
        let response: TBResponse<TBUser> = try await request(method: "GET", path: "/user/me")
        return DebridAccountInfo(
            username: response.data?.email ?? "Unknown",
            email: response.data?.email,
            premiumExpiry: nil,
            isPremium: response.data?.plan != nil
        )
    }

    func cloudTransfers(offset: Int) async throws -> DebridCloudTransferPage {
        try DebridCloudTransferPage.validateOffset(offset)
        let reply: TBResponse<[TBCloudTransfer]> = try await request(
            method: "GET", path: "/torrents/mylist",
            queryItems: [
                URLQueryItem(name: "offset", value: String(offset)),
                URLQueryItem(name: "limit", value: String(DebridCloudTransferPage.pageSize)),
                URLQueryItem(name: "files", value: "false"),
            ]
        )
        guard reply.success != false, let transfers = reply.data else { throw DebridCloudTransferError.invalidPage }
        return try DebridCloudTransferPage(transfers: transfers.map { try $0.cloudTransfer() }, offset: offset)
    }

    func cloudVideoFiles(in transfer: DebridCloudTransfer) async throws -> [DebridCloudVideoFile] {
        guard transfer.canBrowseVideoFiles, let id = Int(transfer.id), id > 0, String(id) == transfer.id,
              let hash = transfer.hash else { throw DebridCloudTransferError.fileUnavailable }
        let reply: TBResponse<TBTorrentInfo> = try await request(method: "GET", path: "/torrents/mylist",
            queryItems: [URLQueryItem(name: "id", value: transfer.id), URLQueryItem(name: "files", value: "true"),
                         URLQueryItem(name: "bypass_cache", value: "true")])
        guard reply.success != false, let value = reply.data, value.id == id,
              value.hash.flatMap(DebridHashValidator.normalizedInfoHash) == hash,
              value.downloadFinished == true, value.downloadPresent != false else {
            throw DebridCloudTransferError.fileUnavailable
        }
        let candidates = (value.files ?? []).map { file in
            DebridCloudVideoFile.Candidate(id: file.id, path: file.name, matchName: file.name, size: file.size)
        }
        return DebridCloudVideoFile.choices(in: candidates, service: serviceType, torrentID: transfer.id, hash: hash)
    }

    func removeCloudTransfer(_ transfer: DebridCloudTransfer,
                             beforeRemoval: @Sendable () async throws -> Void) async throws {
        guard let id = Int(transfer.id), id > 0, String(id) == transfer.id, let hash = transfer.hash else {
            throw DebridCloudTransferError.removalUnavailable
        }
        let reply: TBResponse<TBTorrentInfo>
        do {
            reply = try await request(method: "GET", path: "/torrents/mylist",
                queryItems: [URLQueryItem(name: "id", value: transfer.id), URLQueryItem(name: "files", value: "false"),
                             URLQueryItem(name: "bypass_cache", value: "true")])
        } catch DebridError.httpError(404, _) {
            throw DebridCloudTransferError.transferChanged
        }
        guard reply.success == true, let value = reply.data, value.id == id,
              value.hash.flatMap(DebridHashValidator.normalizedInfoHash) == hash else {
            throw DebridCloudTransferError.transferChanged
        }
        let body = try JSONEncoder().encode(CloudRemovalBody(torrentID: id))
        try await beforeRemoval()
        try Task.checkCancellation()
        do {
            let result: CloudRemovalReply = try await request(method: "POST", path: "/torrents/controltorrent",
                                                              body: body, contentType: "application/json",
                                                              delivery: .confirmedMutation)
            guard result.success else { throw DebridCloudTransferError.removalUnconfirmed }
        } catch {
            throw DebridCloudTransferError.removalUnconfirmed
        }
    }

    private struct CloudRemovalBody: Encodable {
        let torrentID: Int
        let operation = "delete"
        let all = false
        enum CodingKeys: String, CodingKey {
            case torrentID = "torrent_id"
            case operation, all
        }
    }

    private struct CloudRemovalReply: Decodable { let success: Bool }

    func checkCache(hashes: [String]) async throws -> [String: CacheStatus] {
        guard !hashes.isEmpty else { return [:] }
        let hashParam = hashes.joined(separator: ",")
        let response: TBResponse<TBCacheData> = try await request(
            method: "GET",
            path: "/torrents/checkcached",
            queryItems: [
                URLQueryItem(name: "hash", value: hashParam),
                URLQueryItem(name: "format", value: "list"),
            ]
        )
        var result: [String: CacheStatus] = [:]
        for hash in hashes {
            let lowered = hash.lowercased()
            if response.data?.items.contains(where: { $0.hash?.lowercased() == lowered }) == true {
                result[lowered] = .cached(fileId: nil, fileName: nil, fileSize: nil)
            } else {
                result[lowered] = .notCached
            }
        }
        return result
    }

    func addCloudTransfer(_ entry: DebridHashList.Entry) async throws {
        let magnet = DebridMagnetInput.bareMagnetURI(for: entry.id)
        let form = Self.multipartFormData(fields: [("magnet", magnet)])
        let response: TBResponse<TBCreateResponse> = try await request(
            method: "POST", path: "/torrents/createtorrent", body: form.body,
            contentType: form.contentType, delivery: .confirmedMutation)
        guard response.success == true, let id = response.data?.torrentId, id > 0 else {
            throw DebridCloudTransferError.invalidPage
        }
    }

    func addMagnet(hash: String) async throws -> String {
        try await addMagnet(hash: hash, magnetURI: nil)
    }

    func addMagnet(hash: String, magnetURI: String?) async throws -> String {
        try await createTorrent(hash: hash, magnetURI: magnetURI, cachedOnly: false)
    }

    func addCachedMagnet(hash: String, magnetURI: String?) async throws -> String {
        try await createTorrent(hash: hash, magnetURI: magnetURI, cachedOnly: true)
    }

    private func createTorrent(hash: String, magnetURI: String?, cachedOnly: Bool) async throws -> String {
        let magnet = try DebridMagnetInput.preferredMagnetURI(
            hash: hash,
            suppliedMagnetURI: magnetURI
        )
        var fields = [("magnet", magnet)]
        if cachedOnly { fields.append(("add_only_if_cached", "true")) }
        let multipart = Self.multipartFormData(fields: fields)
        let response: TBResponse<TBCreateResponse> = try await request(
            method: "POST",
            path: "/torrents/createtorrent",
            body: multipart.body,
            contentType: multipart.contentType
        )
        guard let id = response.data?.torrentId, !cachedOnly || (response.success != false && id > 0) else {
            if cachedOnly { throw DebridError.fileNotReady("This TorBox source is no longer ready to play.") }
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
        let response: TBResponse<TBTorrentInfo> = try await request(
            method: "GET",
            path: "/torrents/mylist",
            queryItems: [URLQueryItem(name: "id", value: torrentId)]
        )
        guard let torrent = response.data,
              let files = torrent.files else {
            return false
        }
        return try await selectMatchingEpisodeFile(
            torrentId: torrentId,
            seasonNumber: seasonNumber,
            episodeNumber: episodeNumber,
            resolvedFileNameHint: nil,
            resolvedFileSizeHint: nil,
            files: files
        )
    }

    func selectMatchingEpisodeFile(
        torrentId: String,
        seasonNumber: Int,
        episodeNumber: Int,
        resolvedFileNameHint: String?,
        resolvedFileSizeHint: Int64?
    ) async throws -> Bool {
        let response: TBResponse<TBTorrentInfo> = try await request(
            method: "GET",
            path: "/torrents/mylist",
            queryItems: [URLQueryItem(name: "id", value: torrentId)]
        )
        guard let torrent = response.data,
              let files = torrent.files else {
            return false
        }
        return try await selectMatchingEpisodeFile(
            torrentId: torrentId,
            seasonNumber: seasonNumber,
            episodeNumber: episodeNumber,
            resolvedFileNameHint: resolvedFileNameHint,
            resolvedFileSizeHint: resolvedFileSizeHint,
            files: files
        )
    }

    func cleanupRemoteTransfer(torrentId: String) async throws {
        selectedFileIDsByTorrent.removeValue(forKey: torrentId)

        guard let url = URL(string: baseURL + "/torrents/controltorrent") else {
            throw DebridError.networkError("Invalid request URL")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("Bearer \(apiToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(
            withJSONObject: ["torrent_id": torrentId, "operation": "delete"]
        )

        let (data, http) = try await DebridHTTPExecutor.data(for: request, session: session)
        switch http.statusCode {
        case 200...299:
            return
        case 401, 403:
            throw DebridError.unauthorized
        case 429:
            throw DebridError.rateLimited
        default:
            let message = String(data: data, encoding: .utf8) ?? ""
            throw DebridError.httpError(http.statusCode, message)
        }
    }

    private func selectMatchingEpisodeFile(
        torrentId: String,
        seasonNumber: Int,
        episodeNumber: Int,
        resolvedFileNameHint: String?,
        resolvedFileSizeHint: Int64?,
        files: [TBFile]
    ) async throws -> Bool {
        guard let file = scopedEpisodeFile(in: files, season: seasonNumber, number: episodeNumber,
                                           fileNameHint: resolvedFileNameHint, fileSizeHint: resolvedFileSizeHint),
              let fileID = file.id else {
            selectedFileIDsByTorrent.removeValue(forKey: torrentId)
            return false
        }
        try await selectFiles(torrentId: torrentId, fileIds: [fileID])
        return true
    }

    private func bestExactMatch(
        in files: [TBFile],
        resolvedFileNameHint: String?,
        resolvedFileSizeHint: Int64?
    ) -> TBFile? {
        guard let normalizedHint = Self.normalizedFileName(resolvedFileNameHint) else {
            return nil
        }

        let matches = files.filter { file in
            Self.normalizedFileName(file.name) == normalizedHint
        }
        guard !matches.isEmpty else { return nil }

        if let resolvedFileSizeHint,
           let exactSize = matches.first(where: { $0.size == resolvedFileSizeHint }) {
            return exactSize
        }

        return matches.max(by: { ($0.size ?? 0) < ($1.size ?? 0) })
    }

    func getStreamURL(torrentId: String) async throws -> StreamInfo {
        let response: TBResponse<TBTorrentInfo> = try await request(
            method: "GET",
            path: "/torrents/mylist",
            queryItems: [URLQueryItem(name: "id", value: torrentId)]
        )
        guard let torrent = response.data else { throw DebridError.torrentNotFound(torrentId) }
        guard torrent.downloadFinished == true else { throw DebridError.fileNotReady("downloading") }

        // Prefer explicitly selected files (episode-specific), fallback to largest file.
        let selectedFile: TBFile?
        let selectedIDs = selectedFileIDsByTorrent[torrentId] ?? []
        if let files = torrent.files,
           let selected = files.first(where: { file in
               guard let id = file.id else { return false }
               return selectedIDs.contains(id)
           }) {
            selectedFile = selected
        } else if let files = torrent.files,
                  let largest = files.max(by: { ($0.size ?? 0) < ($1.size ?? 0) }) {
            selectedFile = largest
        } else {
            selectedFile = nil
        }
        let stream = try await mintStream(torrentId: torrentId, torrent: torrent,
            selectedFile: selectedFile, fileId: selectedFile?.id.map(String.init) ?? "0")
        selectedFileIDsByTorrent.removeValue(forKey: torrentId)
        return stream
    }

    func getStreamURL(torrentId: String, selection: DebridLinkFileSelection) async throws -> StreamInfo {
        let response: TBResponse<TBTorrentInfo> = try await request(
            method: "GET", path: "/torrents/mylist",
            queryItems: [URLQueryItem(name: "id", value: torrentId)]
        )
        guard let torrent = response.data,
              torrent.id == nil || torrent.id.map(String.init) == torrentId else {
            throw DebridError.torrentNotFound(torrentId)
        }
        guard torrent.downloadFinished == true else { throw DebridError.fileNotReady("downloading") }

        // One immutable listing supplies both the exact file ID and its
        // metadata. Never consult the legacy transfer-wide selection.
        let selected: TBFile?
        switch selection {
        case .movie:
            guard let files = torrent.files,
                  let movie = DebridMovieFile.preferred(in: files, name: \.name, size: \.size),
                  let id = movie.id, id >= 0 else {
                throw DebridMovieFile.unavailable
            }
            // Another file under the same id: the slot names no one file.
            guard files.filter({ $0.id == id }).count == 1 else { throw DebridError.fileUnmatched }
            selected = movie
        case .episode(let season, let number, let name, let size):
            guard let files = torrent.files,
                  let file = scopedEpisodeFile(in: files, season: season, number: number,
                                               fileNameHint: name, fileSizeHint: size) else {
                // The episode's file is listed, but under an id another file shares.
                if let files = torrent.files,
                   let shared = scopedEpisodeFile(in: files, season: season, number: number, fileNameHint: name,
                                                  fileSizeHint: size, allowsSharedIDs: true),
                   files.filter({ $0.id == shared.id }).count > 1 {
                    throw DebridError.fileUnmatched
                }
                throw DebridError.networkError("Could not identify the requested episode in this TorBox source.")
            }
            selected = file
        }
        try Task.checkCancellation()
        return try await mintStream(torrentId: torrentId, torrent: torrent, selectedFile: selected,
                                    fileId: selected?.id.map(String.init) ?? "0")
    }

    private func scopedEpisodeFile(
        in files: [TBFile], season: Int, number: Int, fileNameHint: String?, fileSizeHint: Int64?,
        allowsSharedIDs: Bool = false
    ) -> TBFile? {
        let counts = files.reduce(into: [Int: Int]()) { counts, file in
            if let id = file.id { counts[id, default: 0] += 1 }
        }
        let candidates = files.compactMap { file -> (file: TBFile, claim: EpisodeTokenMatcher.FileClaim)? in
            guard let id = file.id, id >= 0, counts[id] == 1 || allowsSharedIDs, let name = file.name,
                  !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let basename = (name as NSString).lastPathComponent
            let ext = (basename as NSString).pathExtension.lowercased()
            guard !Self.nonVideoEpisodeExtensions.contains(ext) else { return nil }
            let claim = EpisodeTokenMatcher.fileClaim(title: basename, season: season, episode: number,
                                                      allowsEpisodeOnly: false)
            return claim == .conflicts ? nil : (file, claim)
        }
        if let exact = bestExactMatch(in: candidates.map(\.file), resolvedFileNameHint: fileNameHint,
                                     resolvedFileSizeHint: fileSizeHint) { return exact }

        for claim: EpisodeTokenMatcher.FileClaim in [.standalone, .bundle] {
            let matches = candidates.filter { $0.claim == claim }.map(\.file)
            if let best = matches.max(by: { ($0.size ?? 0) < ($1.size ?? 0) }) { return best }
        }
        // An unnamed episode is still valid for a single-file result, but
        // a conflicting explicit episode token was already rejected above.
        return files.count == 1 ? candidates.first?.file : nil
    }

    private static let nonVideoEpisodeExtensions = Set(SubtitleFormat.supportedFilenameExtensions)
        .union(["itt", "sub", "idx", "nfo", "txt", "sfv", "jpg", "jpeg", "png"])

    func getReadyStream(for reference: DebridReadyTransferReference) async throws -> StreamInfo {
        typealias Reference = DebridReadyTransferReference
        guard reference.service == serviceType else { throw Reference.unavailable(because: "torbox wrong-service") }
        let response: TBResponse<TBTorrentInfo> = try await request(
            method: "GET",
            path: "/torrents/mylist",
            queryItems: [URLQueryItem(name: "id", value: reference.torrentID),
                         URLQueryItem(name: "files", value: "true"),
                         URLQueryItem(name: "bypass_cache", value: "true")]
        )
        guard response.success != false, let torrent = response.data else {
            throw Reference.unavailable(because: "torbox transfer-missing")
        }
        guard torrent.id.map(String.init) == reference.torrentID else {
            throw Reference.unavailable(because: "torbox transfer-id-differs")
        }
        guard reference.matchesHash(torrent.hash) else { throw Reference.unavailable(because: "torbox hash-differs") }
        guard torrent.downloadFinished == true else { throw Reference.unavailable(because: "torbox not-finished") }
        guard torrent.downloadPresent != false else { throw Reference.unavailable(because: "torbox not-present") }
        let files = torrent.files ?? []
        let matches = files.filter { reference.matches(fileName: $0.name, size: $0.size) }
        guard matches.count == 1, let file = matches.first, let id = file.id, id >= 0,
              reference.fileID.map({ $0 == id }) ?? true,
              torrent.files?.filter({ $0.id == id }).count == 1 else {
            // Counts only: whether the name, the folder or the size moved.
            let base = (reference.fileName as NSString).lastPathComponent
            let sameSize = files.filter { reference.sizeBytes != nil && $0.size == reference.sizeBytes }.count
            let sameBase = files.filter { ($0.name.map { ($0 as NSString).lastPathComponent }) == base }.count
            throw Reference.unavailable(because: "torbox file matches \(matches.count) of \(files.count), same size \(sameSize), same basename \(sameBase), "
                + "saved size \(reference.sizeBytes != nil), file id \(reference.fileID != nil)")
        }
        try Task.checkCancellation()
        return try await mintStream(torrentId: reference.torrentID, torrent: torrent,
            selectedFile: file, fileId: String(id))
    }

    private func mintStream(torrentId: String, torrent: TBTorrentInfo,
                            selectedFile: TBFile?, fileId: String) async throws -> StreamInfo {
        // SECURITY: `/torrents/requestdl` requires the raw API token as a query param to mint the
        // CDN link (the Bearer header is not honored here), so it cannot be removed. The resulting
        // URL is therefore secret-bearing — never log `url.absoluteString` for this request, and rely
        // on the `token` query name being in the log sanitizer's redaction set.
        let linkResponse: TBResponse<TBDownloadLink> = try await request(
            method: "GET",
            path: "/torrents/requestdl",
            queryItems: [
                URLQueryItem(name: "token", value: apiToken),
                URLQueryItem(name: "torrent_id", value: torrentId),
                URLQueryItem(name: "file_id", value: fileId),
            ]
        )
        guard let urlStr = linkResponse.data?.urlString else {
            throw DebridError.networkError("No download link")
        }
        let url = try DebridRemoteStreamURLPolicy.validatedURL(
            from: urlStr,
            errorMessage: "Invalid unrestrict URL"
        )

        let fileName = selectedFile?.name ?? torrent.name ?? "Unknown"
        let metadataCandidates = [selectedFile?.name, torrent.name, url.lastPathComponent]
        let sizeBytes = selectedFile?.size ?? ((torrent.files?.count ?? 0) <= 1 ? torrent.size : nil)
        // `url` was just minted by `/torrents/requestdl` and passed
        // `DebridRemoteStreamURLPolicy.validatedURL`. Stamp trusted provenance so
        // the playback preflight bypass keys off the mint site rather than a CDN
        // host allowlist — a future TorBox CDN host then can't reintroduce the
        // extra-connection token-starvation bug (see TorBoxPlaybackPolicy).
        let stream = StreamInfo(
            streamURL: url,
            quality: DebridStreamMetadata.quality(from: metadataCandidates),
            codec: DebridStreamMetadata.codec(from: metadataCandidates),
            audio: DebridStreamMetadata.audio(from: metadataCandidates),
            source: DebridStreamMetadata.source(from: metadataCandidates),
            hdr: DebridStreamMetadata.hdr(from: metadataCandidates),
            fileName: fileName,
            sizeBytes: sizeBytes,
            debridService: serviceType.rawValue,
            requestHeaders: Self.playbackRequestHeaders
        ).markingTrustedDebridDirectURL()
        // The link is minted for this exact finished file. A guessed slot
        // or a transfer-level name/size is not file evidence.
        guard torrent.id.map(String.init) == torrentId, torrent.downloadFinished == true,
              torrent.downloadPresent != false, let hash = torrent.hash, let id = selectedFile?.id,
              String(id) == fileId, torrent.files?.filter({ $0.id == id }).count == 1,
              let name = selectedFile?.name, let bytes = selectedFile?.size,
              let ready = DebridReadyTransferReference(service: serviceType, torrentID: torrentId, hash: hash,
                                                        fileName: name, sizeBytes: bytes, fileID: id)
        else { return stream }
        return stream.confirmingDebridFile(ready)
    }

    func unrestrict(link: String) async throws -> URL {
        try DebridRemoteStreamURLPolicy.validatedURL(from: link, errorMessage: "Invalid URL")
    }

    private struct MultipartFormData {
        let body: Data
        let contentType: String
    }

    private static func multipartFormData(fields: [(name: String, value: String)]) -> MultipartFormData {
        let boundary = "Boundary-\(UUID().uuidString)"
        var body = Data()

        for field in fields {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(field.name)\"\r\n\r\n".data(using: .utf8)!)
            body.append("\(field.value)\r\n".data(using: .utf8)!)
        }

        body.append("--\(boundary)--\r\n".data(using: .utf8)!)
        return MultipartFormData(
            body: body,
            contentType: "multipart/form-data; boundary=\(boundary)"
        )
    }


    private func request<T: Decodable>(
        method: String,
        path: String,
        queryItems: [URLQueryItem] = [],
        body: Data? = nil,
        contentType: String? = nil,
        delivery: DebridHTTPExecutor.Delivery = .standard
    ) async throws -> T {
        guard var components = URLComponents(string: baseURL + path) else {
            throw DebridError.networkError("Invalid request URL")
        }
        if !queryItems.isEmpty {
            components.queryItems = queryItems
        }
        guard let url = components.url else {
            throw DebridError.networkError("Invalid request URL")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 30
        request.setValue("Bearer \(apiToken)", forHTTPHeaderField: "Authorization")
        if let body {
            request.httpBody = body
            if let contentType {
                request.setValue(contentType, forHTTPHeaderField: "Content-Type")
            }
        }
        let (data, http) = try await DebridHTTPExecutor.data(for: request, session: session, delivery: delivery)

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

        return try JSONDecoder().decode(T.self, from: data)
    }

    private static func normalizedFileName(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return URL(fileURLWithPath: trimmed).lastPathComponent.lowercased()
    }
}

private struct TBResponse<T: Decodable & Sendable>: Sendable {
    let success: Bool?
    let data: T?
}
extension TBResponse: Decodable {}

private struct TBUser: Sendable {
    let email: String?
    let plan: Int?
}
extension TBUser: Decodable {}

private struct TBCloudTransfer: Decodable, Sendable {
    let id: Int
    let hash: String?
    let name: String?
    let size: Int64?
    let progress: Double?
    let downloadState: String?
    let downloadFinished: Bool?
    let downloadPresent: Bool?

    enum CodingKeys: String, CodingKey {
        case id, hash, name, size, progress
        case downloadState = "download_state"
        case downloadFinished = "download_finished"
        case downloadPresent = "download_present"
    }

    func cloudTransfer() throws -> DebridCloudTransfer {
        guard id > 0 else { throw DebridCloudTransferError.invalidPage }
        let status: DebridCloudTransfer.Status
        if downloadFinished == true {
            status = downloadPresent == false ? .needsAttention : .finished
        } else {
            switch downloadState?.lowercased() {
            case "downloading": status = .downloading
            case "queued", "queueddl": status = .queued
            case "paused", "pauseddl": status = .paused
            case "checkingresumedata", "metadl", "completed", "cached", "uploading": status = .preparing
            case "error", "missingfiles", "stalled (no seeds)": status = .needsAttention
            default: status = .unknown
            }
        }
        return try DebridCloudTransfer(id: String(id), title: name, sizeBytes: size, status: status,
            fraction: progress, hash: hash)
    }
}

private struct TBCacheItem: Sendable {
    let hash: String?
    let name: String?
}
extension TBCacheItem: Decodable {}

/// TorBox's `checkcached` returns `"data": [ ... ]` when items are cached, but `"data": {}`
/// (empty object) or `"data": false` when nothing is cached. Decoding straight into
/// `[TBCacheItem]` makes those normal "nothing cached" payloads a hard decode error.
/// This wrapper normalizes any non-array payload to an empty list so an uncached batch is
/// reported as `.notCached` instead of throwing.
private struct TBCacheData: Decodable, Sendable {
    let items: [TBCacheItem]

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        items = (try? container.decode([TBCacheItem].self)) ?? []
    }
}

private struct TBCreateResponse: Sendable {
    let torrentId: Int?
    enum CodingKeys: String, CodingKey { case torrentId = "torrent_id" }
}
extension TBCreateResponse: Decodable {}

private struct TBTorrentInfo: Sendable {
    let id: Int?
    let hash: String?
    let name: String?
    let size: Int64?
    let downloadFinished: Bool?
    let downloadPresent: Bool?
    let files: [TBFile]?
    enum CodingKeys: String, CodingKey {
        case id, hash, name, size, files
        case downloadFinished = "download_finished"
        case downloadPresent = "download_present"
    }
}
extension TBTorrentInfo: Decodable {}

private struct TBFile: Sendable {
    let id: Int?
    let name: String?
    let size: Int64?
}
extension TBFile: Decodable {}

private struct TBDownloadLink: Decodable, Sendable {
    let urlString: String?

    enum CodingKeys: String, CodingKey {
        case data
    }

    init(from decoder: Decoder) throws {
        if let container = try? decoder.singleValueContainer(),
           let urlString = try? container.decode(String.self) {
            self.urlString = urlString
            return
        }

        let container = try decoder.container(keyedBy: CodingKeys.self)
        urlString = try container.decodeIfPresent(String.self, forKey: .data)
    }
}
