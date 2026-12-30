import Foundation

/// Traditional short PIN flow. Nothing polls in the background. The account
/// token is used only at the fixed resource endpoint, never at a media server.
struct PlexSignIn: Sendable {
    struct Pin: Decodable, Sendable {
        let id: Int
        let code: String
    }

    let clientID: String
    let accounts: SourceHTTP
    let resources: SourceHTTP

    init(clientID: String) throws {
        guard SourceSession.validID(clientID) else { throw SourceIssue.authentication }
        self.clientID = clientID
        accounts = try SourceHTTP(origin: SourceOrigin("https://plex.tv"))
        resources = try SourceHTTP(origin: SourceOrigin("https://clients.plex.tv"))
    }

    #if DEBUG
    init(clientID: String, loopbackFixture: URLSessionConfiguration) throws {
        self.clientID = clientID
        accounts = try SourceHTTP(origin: SourceOrigin("https://127.0.0.1:9100"), configuration: loopbackFixture)
        resources = try SourceHTTP(origin: SourceOrigin("https://127.0.0.1:9101"), configuration: loopbackFixture)
    }
    #endif

    private func request(_ host: SourceHTTP, path: String) throws -> URLRequest {
        var request = URLRequest(url: try host.origin.url(path))
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("VPStudio", forHTTPHeaderField: "X-Plex-Product")
        request.setValue(clientID, forHTTPHeaderField: "X-Plex-Client-Identifier")
        return request
    }

    func begin() async throws -> Pin {
        var request = try request(accounts, path: "api/v2/pins")
        request.httpMethod = "POST"
        let result = try await accounts.send(request, maximum: 32 * 1024, status: 201, query: ["strong": "false"])
        guard let pin = try? JSONDecoder().decode(Pin.self, from: result.data),
              pin.id > 0, pin.code.count == 4, SourceSession.validID(pin.code) else { throw SourceIssue.authentication }
        return pin
    }

    func finish(_ pin: Pin, matching origin: SourceOrigin) async throws -> SourceSession {
        struct Check: Decodable { let authToken: String? }
        struct Resource: Decodable {
            struct Endpoint: Decodable { let uri: String }
            let clientIdentifier: String
            let provides: String
            let accessToken: String?
            let connections: [Endpoint]?
        }
        let check = try request(accounts, path: "api/v2/pins/\(pin.id)")
        let result = try await accounts.send(check, maximum: 32 * 1024)
        guard let token = try? JSONDecoder().decode(Check.self, from: result.data).authToken,
              !token.isEmpty, token.utf8.count <= 4096,
              token.utf8.allSatisfy({ (33...126).contains($0) }) else { throw SourceIssue.authentication }
        var lookup = try request(resources, path: "api/v2/resources")
        lookup.setValue(token, forHTTPHeaderField: "X-Plex-Token")
        let reply = try await resources.send(lookup, maximum: 1024 * 1024, query: ["includeHttps": "1"])
        guard let devices = try? JSONDecoder().decode([Resource].self, from: reply.data) else { throw SourceIssue.invalidResponse }
        for device in devices where device.provides.split(separator: ",").contains("server") {
            guard let access = device.accessToken, let endpoints = device.connections,
                  endpoints.contains(where: { endpoint in
                guard let url = URL(string: endpoint.uri) else { return false }
                return PlayerStreamURLPolicy.isTrustedConfiguredServerURL(url, sameOriginAs: origin.base)
            }) else { continue }
            let session = SourceSession(userID: device.clientIdentifier, access: access, clientID: clientID)
            try session.validate()
            return session
        }
        throw SourceIssue.address
    }
}

extension ServerLibrary {
    func plexPage(parent: String, offset: Int) async throws -> ServerPage {
        let path: String
        if parent.isEmpty {
            path = "library/sections"
        } else if parent.hasPrefix("section-"), Self.numeric(String(parent.dropFirst(8))) {
            path = "library/sections/\(parent.dropFirst(8))/all"
        } else if Self.numeric(parent) {
            path = "library/metadata/\(parent)/children"
        } else {
            throw SourceIssue.invalidResponse
        }
        var request = try request(path)
        request.setValue(String(offset), forHTTPHeaderField: "X-Plex-Container-Start")
        request.setValue(String(SourceListing.pageSize), forHTTPHeaderField: "X-Plex-Container-Size")
        let reply = try await http.send(request, maximum: 8 * 1024 * 1024)
        guard let root = try? JSONDecoder().decode(PlexReply.self, from: reply.data).MediaContainer else {
            throw SourceIssue.invalidResponse
        }
        if parent.isEmpty {
            let rows = (root.Directory ?? []).compactMap { section -> SourceItem? in
                guard Self.numeric(section.key), ["movie", "show"].contains(section.type) else { return nil }
                return SourceItem(id: "section-" + section.key, name: String(section.title.prefix(256)), isFolder: true)
            }
            return ServerPage(rows: rows, nextOffset: nil)
        }
        let entries = root.Metadata ?? []
        let next = offset + entries.count
        return ServerPage(rows: entries.compactMap(Self.plexItem),
                          nextOffset: !entries.isEmpty && next < (root.totalSize ?? 0) ? next : nil)
    }

    /// Library pages often omit external streams. Resolve details only for
    /// the selected item and require the original part to be unchanged.
    func plexDetail(for video: ServerVideo) async throws -> ServerVideo {
        guard Self.numeric(video.itemID) else { throw SourceIssue.invalidResponse }
        let detail = try request("library/metadata/" + video.itemID)
        let reply = try await http.send(detail, maximum: 2 * 1024 * 1024, query: ["includeMarkers": "1"])
        guard let metadata = try? JSONDecoder().decode(PlexReply.self, from: reply.data).MediaContainer.Metadata,
              let selected = metadata.compactMap(Self.plexItem).first(where: { $0.id == video.itemID })?.media,
              selected.path == video.path, selected.sourceID == video.sourceID else { throw SourceIssue.changed }
        return selected
    }

    private static func numeric(_ id: String) -> Bool {
        (1...20).contains(id.utf8.count) && id.utf8.allSatisfy { (48...57).contains($0) }
    }

    private static func plexItem(_ entry: PlexReply.Entry) -> SourceItem? {
        let id = entry.ratingKey
        guard numeric(id) else { return nil }
        let title = String(entry.title.prefix(256))
        if entry.type == "show" || entry.type == "season" {
            return SourceItem(id: id, name: title, isFolder: true)
        }
        guard entry.type == "movie" || entry.type == "episode",
              let version = entry.Media?.first, version.Part?.count == 1,
              let part = version.Part?.first, let ext = part.container ?? version.container,
              SourceSession.validID(ext), part.id > 0 else { return nil }
        let segments = part.key.components(separatedBy: "/")
        guard segments.count == 5 || segments.count == 6,
              segments.prefix(4).elementsEqual(["", "library", "parts", String(part.id)]),
              segments.last == "file." + ext, segments.count == 5 || numeric(segments[4]) else { return nil }
        let tracks = (part.Stream ?? []).compactMap { stream -> ServerVideo.Caption? in
            guard stream.streamType == 3, let key = stream.key, let id = stream.id, id > 0,
                  key == "/library/streams/\(id)", let codec = stream.codec,
                  ["srt", "ass", "ssa", "vtt", "webvtt"].contains(codec.lowercased()) else { return nil }
            return .init(path: String(key.dropFirst()), language: String((stream.languageCode ?? "und").prefix(16)),
                         fileName: "Subtitle-\(id).\(codec)")
        }
        let video = ServerVideo(itemID: id, sourceID: String(part.id), path: String(part.key.dropFirst()),
                                captions: tracks, resume: entry.viewOffset.map { $0 / 1000 },
                                duration: entry.duration.map { $0 / 1000 }, markers: entry.Marker?.plex ?? [])
        let label = entry.type == "episode" ? "S\(entry.parentIndex ?? 0) E\(entry.index ?? 0) · " : ""
        return SourceItem(id: id, name: label + title + "." + ext, isFolder: false, size: part.size,
                          modified: entry.addedAt.map { Date(timeIntervalSince1970: $0) },
                          media: video, watched: (entry.viewCount ?? 0) > 0)
    }

    private struct PlexReply: Decodable {
        struct Track: Decodable {
            let streamType: Int
            let id: Int?
            let key, codec, languageCode: String?
        }
        struct Part: Decodable {
            let id: Int
            let key: String
            let container: String?
            let size: Int64?
            let Stream: [Track]?
        }
        struct Version: Decodable {
            let container: String?
            let Part: [Part]?
        }
        struct Entry: Decodable {
            let ratingKey, title, type: String
            let index, parentIndex, viewCount: Int?
            let duration, viewOffset, addedAt: Double?
            let Media: [Version]?
            let Marker: ServerMarkerRows?
        }
        struct Section: Decodable { let key, title, type: String }
        struct Container: Decodable {
            let Directory: [Section]?
            let Metadata: [Entry]?
            let totalSize: Int?
        }
        let MediaContainer: Container
    }

    func plexReport(_ event: Event, video: ServerVideo, position: TimeInterval, duration: TimeInterval,
                    playID: UUID) async throws {
        let watched = event == .watched
        var request = try request(watched ? ":/scrobble" : ":/timeline")
        request.httpMethod = watched ? "PUT" : "POST"
        request.setValue(playID.uuidString, forHTTPHeaderField: "X-Plex-Session-Identifier")
        var query = ["key": video.itemID, "identifier": "com.plexapp.plugins.library"]
        if !watched {
            query["ratingKey"] = video.itemID
            query["key"] = "/library/metadata/" + video.itemID
            query["state"] = event == .stopped ? "stopped" : "playing"
            query["time"] = String(Int64(position * 1000))
            query["duration"] = String(Int64(duration * 1000))
        }
        _ = try await http.send(request, maximum: 256 * 1024, query: query)
    }
}
