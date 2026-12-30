import Foundation

extension CloudSource {
    func open(_ item: SourceItem, siblings: [SourceItem]) async throws -> SourceRangeInput {
        guard item.playable, item.cloudVersion != nil, initial == nil else { throw SourceIssue.unsupported }
        let delivery = try await inspect(item)
        let captions = try await subtitles(for: item, siblings: siblings)
        let download = CloudDownload(owner: self, item: item, delivery: delivery)
        return try await SourceRangeInput.validatedHTTP(expectedSize: item.size, subtitles: captions,
                                                        checkMode: { try network.checkMode() }) { range, validator in
            try await download.read(range: range, validator: validator)
        }
    }

    /// Never promote a metadata URL to a media URL. Only to the OneDrive
    /// delivery host, and only anonymously, may a short-lived link be sent.
    fileprivate func inspect(_ item: SourceItem) async throws -> URL? {
        guard Self.validID(item.id), let version = item.cloudVersion else { throw SourceIssue.missing }
        let current: SourceItem?
        var delivery: URL?
        switch source.kind {
        case .googleDrive:
            let file: GoogleFile = try await decode(api("/drive/v3/files/" + item.id, query: ["fields": GoogleFile.fields]))
            current = file.item
        case .dropbox:
            let file: DropboxEntry = try await decode(dropbox("get_metadata", body: ["path": item.id]))
            current = file.item(parent: version.parent ?? "")
        case .oneDrive:
            let file: GraphItem = try await decode(api("/v1.0/me/drive/items/" + item.id,
                                                      query: ["$select": GraphItem.fields + ",@microsoft.graph.downloadUrl"]))
            current = file.item
            guard let address = file.delivery, address.utf8.count <= 16_384,
                  let url = URL(string: address, encodingInvalidCharacters: false), url.scheme == "https",
                  let host = url.host, CloudTransport.isDeliveryHost(host.lowercased()),
                  url.user == nil, url.password == nil, url.port == nil, url.fragment == nil else {
                throw SourceIssue.invalidResponse
            }
            delivery = url
        default: throw SourceIssue.address
        }
        guard let current, current.id == item.id, current.name == item.name, current.size == item.size,
              current.cloudVersion == version else { throw SourceIssue.changed }
        return delivery
    }

    private func subtitles(for movie: SourceItem, siblings: [SourceItem]) async throws -> [PreparedExternalSubtitle] {
        guard let parent = movie.cloudVersion?.parent else { return [] }
        let stem = (movie.name as NSString).deletingPathExtension.lowercased()
        var remaining = 4 * 1024 * 1024
        var attempts = 0
        var tracks = [PreparedExternalSubtitle]()
        for item in siblings {
            try Task.checkCancellation()
            if attempts == 8 || remaining <= 0 { break }
            let name = item.name as NSString
            let base = name.deletingPathExtension.lowercased()
            guard !item.isFolder, item.cloudVersion?.parent == parent,
                  let size = item.size, size > 0, size <= Int64(remaining),
                  ["srt", "vtt", "ass", "ssa"].contains(name.pathExtension.lowercased()),
                  base == stem || base.hasPrefix(stem + ".") else { continue }
            attempts += 1
            remaining -= Int(size)
            do {
                let download = CloudDownload(owner: self, item: item, delivery: try await inspect(item))
                let result = try await download.read(range: nil, validator: nil)
                guard result.data.count == size else { continue }
                let language = base.dropFirst(stem.count + 1).split(separator: ".").first.map(String.init) ?? "und"
                let subtitle = Subtitle(id: item.id, language: language, fileName: item.name, url: "",
                                        format: SubtitleFormat.parse(from: item.name))
                tracks.append(try PreparedExternalSubtitle.parseBody(result.data, source: subtitle))
            } catch is CancellationError { throw CancellationError() }
            catch SourceIssue.offline { throw SourceIssue.offline }
            catch SourceIssue.slow { break }
            catch SourceIssue.unavailable { break }
            catch SourceIssue.authentication { break }
            catch { continue }
        }
        return tracks
    }
}

/// A capability lasts only for this open file. Readers share neither a byte
/// cursor nor a buffer. A renewed capability still has to pass If-Range.
private actor CloudDownload {
    private let owner: CloudSource
    private let item: SourceItem
    private var delivery: URL?

    init(owner: CloudSource, item: SourceItem, delivery: URL?) {
        self.owner = owner
        self.item = item
        self.delivery = delivery
    }

    func read(range: Range<Int64>?, validator: String?) async throws -> SourceResponse {
        try owner.network.checkMode()
        let maximum = range?.count ?? Int(item.size ?? 0)
        guard (1...4 * 1024 * 1024).contains(maximum) else { throw SourceIssue.tooLarge }
        let status = range == nil ? 200 : 206
        var request: URLRequest
        switch owner.source.kind {
        case .googleDrive:
            request = try owner.api("/drive/v3/files/" + item.id, query: ["alt": "media"])
        case .dropbox:
            request = try owner.network.request("https://content.dropboxapi.com/2/files/download")
            let args = try JSONSerialization.data(withJSONObject: ["path": item.id])
            request.setValue(String(decoding: args, as: UTF8.self), forHTTPHeaderField: "Dropbox-API-Arg")
        case .oneDrive:
            guard let delivery else { throw SourceIssue.invalidResponse }
            request = URLRequest(url: delivery)
        default: throw SourceIssue.address
        }
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if let range {
            request.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range")
            request.setValue(validator, forHTTPHeaderField: "If-Range")
        }
        guard owner.source.kind == .oneDrive else {
            return try await owner.authorized(request, maximum: maximum, status: status)
        }
        guard await owner.store.gate.isCurrent(generation: owner.store.generation),
              try await owner.store.account(for: owner.source)?.cloud != nil else { throw SourceIssue.authentication }
        do { return try await owner.network.send(request, maximum: maximum, status: status) }
        catch CloudHTTPFailure.expired {}
        catch SourceIssue.authentication {}
        if delivery == request.url { delivery = try await owner.inspect(item) }
        guard let delivery else { throw SourceIssue.changed }
        request.url = delivery
        do { return try await owner.network.send(request, maximum: maximum, status: status) }
        catch CloudHTTPFailure.expired { throw SourceIssue.authentication }
    }
}
