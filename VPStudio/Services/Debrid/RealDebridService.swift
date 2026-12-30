import Foundation

actor RealDebridService: DebridReadyTransferProviding, DebridCloudTransferRemoving, DebridCloudTransferAdding {
    let serviceType: DebridServiceType = .realDebrid
    private let apiToken: String
    private let baseURL = "https://api.real-debrid.com/rest/1.0"
    private let session: URLSession
    private var cacheEndpointAvailability: CacheEndpointAvailability = .unknown

    private enum CacheEndpointAvailability {
        case unknown
        case available
        case disabled
    }

    init(apiToken: String, session: URLSession = DebridHTTPSession.hardened) {
        self.apiToken = apiToken
        self.session = session
    }

    func validateToken() async throws -> Bool {
        let _: RDUserResponse = try await request(method: "GET", path: "/user")
        return true
    }

    private static func parseExpiration(_ raw: String) -> Date? {
        // ISO8601DateFormatter is mutable and not Sendable. Keep these account-refresh-only
        // parsers local rather than sharing mutable formatter instances across actor executors.
        let fractionalFormatter = ISO8601DateFormatter()
        fractionalFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractionalFormatter.date(from: raw) {
            return date
        }
        return ISO8601DateFormatter().date(from: raw)
    }

    func getAccountInfo() async throws -> DebridAccountInfo {
        let user: RDUserResponse = try await request(method: "GET", path: "/user")
        // RD returns expiration with fractional seconds (…T23:59:59.000Z); the
        // default formatter rejects the fraction and yielded nil, so premium
        // users never saw the expiry countdown. Try the fractional format first,
        // then fall back — matching parseHistoryDate elsewhere in the app.
        let expiry = user.expiration.flatMap { Self.parseExpiration($0) }
        return DebridAccountInfo(
            username: user.username,
            email: user.email,
            premiumExpiry: expiry,
            isPremium: user.type == "premium"
        )
    }

    func cloudTransfers(offset: Int) async throws -> DebridCloudTransferPage {
        try DebridCloudTransferPage.validateOffset(offset)
        let transfers: [RDCloudTransfer] = try await request(method: "GET",
            path: "/torrents?offset=\(offset)&limit=\(DebridCloudTransferPage.pageSize)")
        return try DebridCloudTransferPage(transfers: transfers.map { try $0.cloudTransfer() }, offset: offset)
    }

    func cloudVideoFiles(in transfer: DebridCloudTransfer) async throws -> [DebridCloudVideoFile] {
        guard transfer.canBrowseVideoFiles, DebridCloudTransfer.isValidID(transfer.id),
              let hash = transfer.hash else { throw DebridCloudTransferError.fileUnavailable }
        let info: RDTorrentInfo = try await request(method: "GET", path: "/torrents/info/\(transfer.id)")
        guard info.id == transfer.id, info.hash.flatMap(DebridHashValidator.normalizedInfoHash) == hash,
              info.status == "downloaded" else { throw DebridCloudTransferError.fileUnavailable }
        let selected = (info.files ?? []).filter { $0.selected == 1 }
        guard let links = info.links, links.count == selected.count else { return [] }
        let candidates = selected.indices.map { index in
            let file = selected[index]
            return DebridCloudVideoFile.Candidate(id: file.id, path: file.path,
                matchName: Self.normalizedDisplayFileName(file.path), size: file.bytes,
                hasIndividualLink: !links[index].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        return DebridCloudVideoFile.choices(in: candidates, service: serviceType, torrentID: transfer.id, hash: hash)
    }

    func removeCloudTransfer(_ transfer: DebridCloudTransfer,
                             beforeRemoval: @Sendable () async throws -> Void) async throws {
        guard DebridCloudTransfer.isValidID(transfer.id), let hash = transfer.hash else {
            throw DebridCloudTransferError.removalUnavailable
        }
        let info: RDTorrentInfo
        do { info = try await request(method: "GET", path: "/torrents/info/\(transfer.id)") }
        catch DebridError.httpError(404, _) { throw DebridCloudTransferError.transferChanged }
        guard info.id == transfer.id, info.hash.flatMap(DebridHashValidator.normalizedInfoHash) == hash else {
            throw DebridCloudTransferError.transferChanged
        }
        try await beforeRemoval()
        try Task.checkCancellation()
        do {
            let (_, response) = try await requestData(method: "DELETE", path: "/torrents/delete/\(transfer.id)",
                                                      delivery: .confirmedMutation)
            guard response.statusCode == 204 else { throw DebridCloudTransferError.removalUnconfirmed }
        } catch {
            // A lost response does not tell us whether the provider applied
            // the mutation. Never auto-retry a removal.
            throw DebridCloudTransferError.removalUnconfirmed
        }
    }

    func checkCache(hashes: [String]) async throws -> [String: CacheStatus] {
        guard !hashes.isEmpty else { return [:] }

        var result: [String: CacheStatus] = [:]
        let validHashes = hashes.compactMap(DebridHashValidator.normalizedInfoHash)
        for hash in hashes where DebridHashValidator.normalizedInfoHash(hash) == nil {
            result[hash] = .unknown
        }
        guard !validHashes.isEmpty else { return result }
        if case .disabled = cacheEndpointAvailability {
            return validHashes.reduce(into: result) { result, hash in
                result[hash] = .unknown
            }
        }

        // Batch hashes to keep URL under ~2000 chars. Each hash is 40 chars + 1 separator.
        // Path prefix "/torrents/instantAvailability/" = 30 chars, so ~48 hashes per batch.
        let batchSize = 48
        for batchStart in stride(from: 0, to: validHashes.count, by: batchSize) {
            let batch = Array(validHashes[batchStart ..< min(batchStart + batchSize, validHashes.count)])
            let hashStr = batch.joined(separator: "/")
            let response: [String: [RDCacheVariant]]
            do {
                response = try await request(
                    method: "GET",
                    path: "/torrents/instantAvailability/\(hashStr)"
                )
                cacheEndpointAvailability = .available
            } catch let error as DebridError where Self.isDisabledCacheEndpoint(error) {
                cacheEndpointAvailability = .disabled
                let remainingHashes = validHashes[batchStart...]
                for hash in remainingHashes {
                    result[hash] = .unknown
                }
                break
            }

            for hash in batch {
                let lowered = hash.lowercased()
                if let variants = response[lowered], !variants.isEmpty {
                    result[lowered] = .cached(fileId: nil, fileName: nil, fileSize: nil)
                } else {
                    result[lowered] = .notCached
                }
            }
        }
        return result
    }

    func addCloudTransfer(_ entry: DebridHashList.Entry) async throws {
        let magnet = DebridMagnetInput.bareMagnetURI(for: entry.id)
        let (data, _) = try await requestData(method: "POST", path: "/torrents/addMagnet",
            body: "magnet=\(Self.formEncodedValue(magnet))", delivery: .confirmedMutation)
        let reply = try JSONDecoder().decode(RDAddMagnetResponse.self, from: data)
        guard DebridCloudTransfer.isValidID(reply.id) else { throw DebridCloudTransferError.invalidPage }
    }

    func addMagnet(hash: String) async throws -> String {
        try await addMagnet(hash: hash, magnetURI: nil)
    }

    func addMagnet(hash: String, magnetURI: String?) async throws -> String {
        let magnet = try DebridMagnetInput.preferredMagnetURI(
            hash: hash,
            suppliedMagnetURI: magnetURI
        )
        let body = "magnet=\(Self.formEncodedValue(magnet))"
        let response: RDAddMagnetResponse = try await request(method: "POST", path: "/torrents/addMagnet", body: body)
        return response.id
    }

    func selectFiles(torrentId: String, fileIds: [Int]) async throws {
        let ids = fileIds.isEmpty ? "all" : fileIds.map(String.init).joined(separator: ",")
        let body = "files=\(ids)"
        do {
            let _: EmptyResponse = try await request(method: "POST", path: "/torrents/selectFiles/\(torrentId)", body: body)
        } catch is DecodingError {
            // 204 No Content — file selection succeeded
        }
    }

    func selectMatchingEpisodeFile(torrentId: String, seasonNumber: Int, episodeNumber: Int) async throws -> Bool {
        let info: RDTorrentInfo = try await request(method: "GET", path: "/torrents/info/\(torrentId)")
        guard let matchedFile = preferredEpisodeFile(
            in: info.files,
            seasonNumber: seasonNumber,
            episodeNumber: episodeNumber,
            resolvedFileNameHint: nil,
            resolvedFileSizeHint: nil,
            allowSingleVideoFallback: false
        ) else {
            return false
        }
        try await selectFiles(torrentId: torrentId, fileIds: [matchedFile.id])
        return true
    }

    func selectMatchingEpisodeFile(
        torrentId: String,
        seasonNumber: Int,
        episodeNumber: Int,
        resolvedFileNameHint: String?,
        resolvedFileSizeHint: Int64?
    ) async throws -> Bool {
        let info: RDTorrentInfo = try await request(method: "GET", path: "/torrents/info/\(torrentId)")
        guard let matchedFile = preferredEpisodeFile(
            in: info.files,
            seasonNumber: seasonNumber,
            episodeNumber: episodeNumber,
            resolvedFileNameHint: resolvedFileNameHint,
            resolvedFileSizeHint: resolvedFileSizeHint,
            allowSingleVideoFallback: false
        ) else {
            return false
        }
        try await selectFiles(torrentId: torrentId, fileIds: [matchedFile.id])
        return true
    }

    func cleanupRemoteTransfer(torrentId: String) async throws {
        do {
            let _: EmptyResponse = try await request(method: "DELETE", path: "/torrents/delete/\(torrentId)")
        } catch is DecodingError {
            // Real-Debrid returns 204 No Content for successful deletes.
        }
    }

    func getStreamURL(torrentId: String) async throws -> StreamInfo {
        let info: RDTorrentInfo = try await request(method: "GET", path: "/torrents/info/\(torrentId)")

        guard info.status == "downloaded" else {
            throw DebridError.fileNotReady(info.status ?? "unknown")
        }

        guard let candidate = try preferredStreamLinkCandidate(from: info) else {
            throw DebridError.torrentNotFound(torrentId)
        }
        return try await mintStream(candidate: candidate, torrent: info, expectedTorrentID: torrentId)
    }

    func getReadyStream(for reference: DebridReadyTransferReference) async throws -> StreamInfo {
        guard reference.service == serviceType else { throw DebridReadyTransferReference.unavailable }
        let info: RDTorrentInfo = try await request(method: "GET", path: "/torrents/info/\(reference.torrentID)")
        let selected = (info.files ?? []).filter { $0.selected == 1 }
        guard info.id == reference.torrentID, reference.matchesHash(info.hash), info.status == "downloaded",
              let links = info.links, !selected.isEmpty, links.count == selected.count else {
            throw DebridReadyTransferReference.unavailable
        }
        let matches = selected.indices.filter {
            reference.matches(fileName: Self.normalizedDisplayFileName(selected[$0].path), size: selected[$0].bytes)
        }
        guard matches.count == 1, let index = matches.first,
              reference.fileID.map({ $0 == selected[index].id }) ?? true,
              selected.filter({ $0.id == selected[index].id }).count == 1,
              !links[index].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DebridReadyTransferReference.unavailable
        }
        try Task.checkCancellation()
        // The provider's unlock response must confirm the filename and size,
        // not merely yield a playable URL for a different link in the pack.
        return try await mintStream(candidate: RDStreamLinkCandidate(link: links[index], file: selected[index]),
            torrent: info, reference: reference)
    }

    private func mintStream(candidate: RDStreamLinkCandidate, torrent: RDTorrentInfo,
                            reference: DebridReadyTransferReference? = nil,
                            expectedTorrentID: String? = nil) async throws -> StreamInfo {
        let unrestricted = try await unrestrictFile(link: candidate.link)
        let fileName = displayFileName(
            unrestrictFileName: unrestricted.filename,
            selectedPath: candidate.file?.path,
            torrentFileName: torrent.filename
        )
        let sizeBytes = normalizedPositiveBytes(unrestricted.filesize)
            ?? normalizedPositiveBytes(candidate.file?.bytes)
            ?? ((torrent.files?.count ?? 0) <= 1 ? normalizedPositiveBytes(torrent.bytes) : nil)
        if let reference {
            let confirmedSize = reference.fileID == nil ? sizeBytes : normalizedPositiveBytes(unrestricted.filesize)
            guard reference.matches(fileName: Self.normalizedDisplayFileName(unrestricted.filename), size: confirmedSize) else {
                throw DebridReadyTransferReference.unavailable
            }
        }

        let stream = StreamInfo(
            streamURL: unrestricted.downloadURL,
            quality: VideoQuality.parse(from: fileName),
            codec: VideoCodec.parse(from: fileName),
            audio: AudioFormat.parse(from: fileName),
            source: SourceType.parse(from: fileName),
            hdr: HDRFormat.parse(from: fileName),
            fileName: fileName,
            sizeBytes: sizeBytes,
            debridService: serviceType.rawValue
        )
        if let reference { return stream.confirmingDebridFile(reference) }
        // An ordinary unlock need not describe an exact file. Preserve the
        // ready proof only when the selected slot and unlocked metadata agree.
        let selected = (torrent.files ?? []).filter { $0.selected == 1 }
        guard torrent.id == expectedTorrentID, torrent.status == "downloaded", let hash = torrent.hash,
              let file = candidate.file, let name = Self.normalizedDisplayFileName(file.path),
              let bytes = normalizedPositiveBytes(file.bytes), bytes == unrestricted.filesize,
              name == Self.normalizedDisplayFileName(unrestricted.filename),
              let links = torrent.links, links.count == selected.count,
              selected.filter({ $0.id == file.id }).count == 1,
              let index = selected.firstIndex(where: { $0.id == file.id }), links[index] == candidate.link,
              links.filter({ $0 == candidate.link }).count == 1,
              let ready = DebridReadyTransferReference(service: serviceType, torrentID: torrent.id, hash: hash,
                                                        fileName: name, sizeBytes: bytes, fileID: file.id)
        else { return stream }
        return stream.confirmingDebridFile(ready, requiresURLResolution: true)
    }

    func unrestrict(link: String) async throws -> URL {
        try await unrestrictFile(link: link).downloadURL
    }

    private func unrestrictFile(link: String) async throws -> RDUnrestrictedFile {
        let body = "link=\(Self.formEncodedValue(link))"
        let response: RDUnrestrictResponse = try await request(method: "POST", path: "/unrestrict/link", body: body)
        let url = try DebridRemoteStreamURLPolicy.validatedURL(
            from: response.download,
            errorMessage: "Invalid unrestrict URL"
        )
        return RDUnrestrictedFile(
            downloadURL: url,
            filename: response.filename,
            filesize: response.filesize
        )
    }

    /// Nil when there is no playable link; throws when the selected files
    /// and links don't pair one-to-one, so no file is played on a guess.
    private func preferredStreamLinkCandidate(from info: RDTorrentInfo) throws -> RDStreamLinkCandidate? {
        guard let links = info.links, !links.isEmpty else {
            return nil
        }

        guard let files = info.files, !files.isEmpty else {
            // Some single-file listings provide only a torrent name and one link.
            guard links.count == 1, let name = info.filename,
                  DownloadedMediaTypePolicy.allows(fileName: name) else { return nil }
            return RDStreamLinkCandidate(link: links[0], file: nil)
        }

        let selected = files.filter { $0.selected == 1 }
        guard let preferred = Self.preferredPlayableFile(in: selected) else { return nil }
        guard selected.count == links.count,
              let index = selected.firstIndex(where: { $0.id == preferred.id }),
              selected.filter({ $0.id == preferred.id }).count == 1,
              links.filter({ $0 == links[index] }).count == 1 else { throw DebridError.fileUnmatched }
        guard !links[index].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return RDStreamLinkCandidate(link: links[index], file: preferred)
    }

    func preferredEpisodeFile(
        in files: [RDFile]?,
        seasonNumber: Int,
        episodeNumber: Int,
        resolvedFileNameHint: String?,
        resolvedFileSizeHint: Int64?,
        allowSingleVideoFallback: Bool = true
    ) -> RDFile? {
        guard let files else { return nil }
        let videoFiles = files.filter { file in
            guard let path = file.path?.lowercased() else { return false }
            return Self.isProbablyVideoFile(path)
        }
        let eligible = videoFiles.compactMap { file -> (file: RDFile, claim: EpisodeTokenMatcher.FileClaim)? in
            guard let basename = Self.normalizedFileName(file.path) else { return nil }
            let claim = EpisodeTokenMatcher.fileClaim(title: basename, season: seasonNumber, episode: episodeNumber)
            return claim == .conflicts ? nil : (file, claim)
        }

        if let exactMatch = bestExactMatch(
            in: eligible.map(\.file),
            resolvedFileNameHint: resolvedFileNameHint,
            resolvedFileSizeHint: resolvedFileSizeHint
        ) {
            return exactMatch
        }

        // A combined file may begin at an earlier episode. Only compare sizes
        // within the same kind of match; a valid recovery hint above keeps its clock.
        for claim: EpisodeTokenMatcher.FileClaim in [.standalone, .bundle, .episodeOnly] {
            let matches = eligible.filter { $0.claim == claim }.map(\.file)
            if let best = matches.max(by: { ($0.bytes ?? 0) < ($1.bytes ?? 0) }) { return best }
        }

        // A single unlabeled file may be valid; a contradictory file never is.
        return allowSingleVideoFallback && videoFiles.count == 1 ? eligible.first?.file : nil
    }

    func bestExactMatch(
        in files: [RDFile],
        resolvedFileNameHint: String?,
        resolvedFileSizeHint: Int64?
    ) -> RDFile? {
        guard let normalizedHint = Self.normalizedFileName(resolvedFileNameHint) else {
            return nil
        }

        let candidates = files.filter { file in
            Self.normalizedFileName(file.path) == normalizedHint
        }
        guard !candidates.isEmpty else { return nil }

        if let resolvedFileSizeHint {
            if let exactSize = candidates.first(where: { $0.bytes == resolvedFileSizeHint }) {
                return exactSize
            }
        }

        return candidates.max(by: { ($0.bytes ?? 0) < ($1.bytes ?? 0) })
    }

    func episodeMatchTokens(seasonNumber: Int, episodeNumber: Int) -> [String] {
        let s2 = String(format: "%02d", seasonNumber)
        let e2 = String(format: "%02d", episodeNumber)
        return [
            "s\(s2)e\(e2)",
            "\(seasonNumber)x\(e2)",
            "season \(seasonNumber) episode \(episodeNumber)",
            "season.\(seasonNumber).episode.\(episodeNumber)",
            "ep\(e2)"
        ]
    }

    static func isProbablyVideoFile(_ path: String) -> Bool {
        [".mkv", ".mp4", ".avi", ".mov", ".m4v", ".ts"].contains { path.hasSuffix($0) }
    }

    static func preferredPlayableFile(in files: [RDFile]) -> RDFile? {
        DebridMovieFile.preferred(in: files, name: \.path, size: \.bytes)
    }

    static func normalizedFileName(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return URL(fileURLWithPath: trimmed).lastPathComponent.lowercased()
    }

    private static func normalizedDisplayFileName(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lastComponent = URL(fileURLWithPath: trimmed).lastPathComponent
        return lastComponent.isEmpty ? trimmed : lastComponent
    }

    private func displayFileName(
        unrestrictFileName: String?,
        selectedPath: String?,
        torrentFileName: String?
    ) -> String {
        Self.normalizedDisplayFileName(unrestrictFileName)
            ?? Self.normalizedDisplayFileName(selectedPath)
            ?? Self.normalizedDisplayFileName(torrentFileName)
            ?? "Unknown"
    }

    private func normalizedPositiveBytes(_ bytes: Int64?) -> Int64? {
        guard let bytes, bytes > 0 else { return nil }
        return bytes
    }

    private static let formEncodingAllowed = CharacterSet.alphanumerics
        .union(CharacterSet(charactersIn: "-._*"))

    private static func formEncodedValue(_ value: String) -> String {
        value.precomposedStringWithCanonicalMapping
            .addingPercentEncoding(withAllowedCharacters: formEncodingAllowed) ?? value
    }

    // MARK: - HTTP

    private func request<T: Decodable>(method: String, path: String, body: String? = nil) async throws -> T {
        let (data, _) = try await requestData(method: method, path: path, body: body)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(T.self, from: data)
    }

    private func requestData(method: String, path: String, body: String? = nil,
                             delivery: DebridHTTPExecutor.Delivery = .standard) async throws -> (Data, HTTPURLResponse) {
        guard let url = URL(string: baseURL + path) else {
            throw DebridError.networkError("Invalid request URL")
        }
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = method
        urlRequest.timeoutInterval = 30
        urlRequest.setValue("Bearer \(apiToken)", forHTTPHeaderField: "Authorization")

        if let body {
            urlRequest.httpBody = Data(body.utf8)
            urlRequest.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        }

        let (data, httpResponse) = try await DebridHTTPExecutor.data(for: urlRequest, session: session, delivery: delivery)

        switch httpResponse.statusCode {
        case 200...299:
            break
        case 401:
            throw DebridError.unauthorized
        case 429:
            throw DebridError.rateLimited
        case 451:
            let message = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let detail = message?.isEmpty == false ? message ?? "HTTP 451" : "HTTP 451"
            throw DebridError.unavailableForLegalReasons(
                "Real-Debrid \(path) returned \(detail)"
            )
        default:
            let msg = String(data: data, encoding: .utf8) ?? ""
            throw DebridError.httpError(httpResponse.statusCode, msg)
        }

        return (data, httpResponse)
    }

    internal static func isDisabledCacheEndpoint(_ error: DebridError) -> Bool {
        guard case .httpError(403, let message) = error else {
            return false
        }
        return message.localizedCaseInsensitiveContains("disabled_endpoint")
    }
}

// MARK: - Real-Debrid API Models

private struct RDUserResponse: Sendable {
    let username: String
    let email: String
    let type: String
    let expiration: String?
}
extension RDUserResponse: Decodable {}

private struct RDCacheVariant: Sendable {}
extension RDCacheVariant: Decodable {}

private struct RDCloudTransfer: Decodable, Sendable {
    let id: String
    let hash: String?
    let filename: String?
    let bytes: Int64?
    let status: String?
    let progress: Double?

    func cloudTransfer() throws -> DebridCloudTransfer {
        let state: DebridCloudTransfer.Status
        switch status?.lowercased() {
        case "downloaded": state = .finished
        case "downloading": state = .downloading
        case "queued", "waiting_files_selection": state = .queued
        case "magnet_conversion", "compressing", "uploading": state = .preparing
        case "error", "magnet_error", "virus", "dead": state = .needsAttention
        default: state = .unknown
        }
        return try DebridCloudTransfer(id: id, title: filename, sizeBytes: bytes, status: state,
            fraction: progress.map { $0 / 100 }, hash: hash)
    }
}

private struct RDAddMagnetResponse: Sendable {
    let id: String
    let uri: String?
}
extension RDAddMagnetResponse: Decodable {}

private struct RDTorrentInfo: Sendable {
    let id: String
    let filename: String?
    let hash: String?
    let bytes: Int64?
    let status: String?
    let links: [String]?
    let files: [RDFile]?
}
extension RDTorrentInfo: Decodable {}

private struct RDStreamLinkCandidate: Sendable {
    let link: String
    let file: RDFile?
}

struct RDFile: Sendable {
    let id: Int
    let path: String?
    let bytes: Int64?
    let selected: Int?
}
extension RDFile: Decodable {}

private struct RDUnrestrictResponse: Sendable {
    let id: String
    let filename: String
    let download: String
    let filesize: Int64?
}
extension RDUnrestrictResponse: Decodable {}

private struct RDUnrestrictedFile: Sendable {
    let downloadURL: URL
    let filename: String
    let filesize: Int64?
}

private struct EmptyResponse: Sendable {}
extension EmptyResponse: Decodable {}
