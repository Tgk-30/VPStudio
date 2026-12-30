import Foundation

struct SourceSession: Sendable, Codable {
    let userID: String
    let access: String
    let clientID: String

    static func validID(_ value: String) -> Bool {
        (1...160).contains(value.utf8.count) && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }

    func validate() throws {
        guard Self.validID(userID), Self.validID(clientID), (1...4096).contains(access.utf8.count),
              access.utf8.allSatisfy({ (33...126).contains($0) && $0 != 34 && $0 != 92 }) else {
            throw SourceIssue.authentication
        }
    }
}

struct ServerVideo: Sendable, Hashable {
    struct Caption: Sendable, Hashable {
        let path: String
        let language: String
        let fileName: String
    }

    let itemID: String
    let sourceID: String
    let path: String
    let captions: [Caption]
    let resume: TimeInterval?
    let duration: TimeInterval?
    var markers: [ServerSkipMarker] = []
}

struct ServerPage: Sendable {
    let rows: [SourceItem]
    let nextOffset: Int?
    var nfsCursor: NFSSource.Cursor?
    var cloudCursor: CloudSource.Cursor?
}

struct ServerLibrary: Sendable {
    let kind: MediaSource.Kind
    let http: SourceHTTP
    let session: SourceSession

    init(kind: MediaSource.Kind, http: SourceHTTP, session: SourceSession) throws {
        guard kind.isLibrary else { throw SourceIssue.address }
        try Self.requireSecureTransport(http)
        try session.validate()
        self.kind = kind
        self.http = http
        self.session = session
    }

    static func requireSecureTransport(_ http: SourceHTTP) throws {
        guard http.origin.base.scheme == "https" || SourceAddressPolicy.allowsUnencrypted(http.origin.base.host) else {
            throw SourceIssue.address
        }
    }

    func request(_ path: String) throws -> URLRequest {
        var request = URLRequest(url: try http.origin.url(path))
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if kind == .plex {
            request.setValue("VPStudio", forHTTPHeaderField: "X-Plex-Product")
            request.setValue(session.clientID, forHTTPHeaderField: "X-Plex-Client-Identifier")
            request.setValue(session.access, forHTTPHeaderField: "X-Plex-Token")
        } else {
            Self.authorize(&request, kind: kind, clientID: session.clientID, session: session)
        }
        return request
    }

    private static func authorize(_ request: inout URLRequest, kind: MediaSource.Kind, clientID: String, session: SourceSession? = nil) {
        let scheme = kind == .jellyfin ? "MediaBrowser" : "Emby"
        var value = "\(scheme) Client=\"VPStudio\", Device=\"visionOS\", DeviceId=\"\(clientID)\", Version=\"1.0\""
        if let session {
            if kind == .emby {
                value += ", UserId=\"\(session.userID)\""
                request.setValue(session.access, forHTTPHeaderField: "X-Emby-Token")
            } else {
                value += ", Token=\"\(session.access)\""
            }
        }
        request.setValue(value, forHTTPHeaderField: "Authorization")
    }

    static func signIn(kind: MediaSource.Kind, http: SourceHTTP, clientID: String,
                       account: SourceAccount) async throws -> SourceSession {
        struct Reply: Decodable {
            struct User: Decodable { let Id: String }
            let User: User
            let AccessToken: String
        }
        guard kind == .jellyfin || kind == .emby, SourceSession.validID(clientID),
              !account.username.isEmpty else { throw SourceIssue.authentication }
        try requireSecureTransport(http)
        var request = URLRequest(url: try http.origin.url("Users/AuthenticateByName"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        authorize(&request, kind: kind, clientID: clientID)
        request.httpBody = try JSONEncoder().encode(["Username": account.username, "Pw": account.password])
        let response = try await http.send(request, maximum: 512 * 1024)
        guard let reply = try? JSONDecoder().decode(Reply.self, from: response.data) else { throw SourceIssue.authentication }
        let session = SourceSession(userID: reply.User.Id, access: reply.AccessToken, clientID: clientID)
        try session.validate()
        return session
    }

    func page(parent: String, offset: Int) async throws -> ServerPage {
        if kind == .plex { return try await plexPage(parent: parent, offset: offset) }
        guard parent.isEmpty || SourceSession.validID(parent) else { throw SourceIssue.invalidResponse }
        let path: String
        var query = [String: String]()
        if parent.isEmpty {
            path = kind == .jellyfin ? "UserViews" : "Users/\(session.userID)/Views"
        } else {
            path = kind == .jellyfin ? "Items" : "Users/\(session.userID)/Items"
            let fields = kind == .emby ? "MediaSources,MediaStreams,DateCreated,Chapters" : "MediaSources,MediaStreams,DateCreated"
            query = ["ParentId": parent, "StartIndex": String(offset), "Limit": String(SourceListing.pageSize),
                     "Fields": fields, "Recursive": "false", "SortBy": "SortName"]
        }
        if kind == .jellyfin { query["UserId"] = session.userID }
        let result = try await http.send(request(path), maximum: 8 * 1024 * 1024, query: query)
        guard let reply = try? JSONDecoder().decode(Items.self, from: result.data) else { throw SourceIssue.invalidResponse }
        let rows = reply.Items.compactMap { $0.item() }
        let next = offset + reply.Items.count
        return ServerPage(rows: rows, nextOffset: !parent.isEmpty && next > offset && next < (reply.TotalRecordCount ?? 0) ? next : nil)
    }

    private struct Items: Decodable {
        struct Track: Decodable {
            let Index: Int?
            let Language, `Type`, Codec: String?
            let IsExternal, IsTextSubtitleStream: Bool?
        }
        struct Version: Decodable {
            let Id, Container: String?
            let Size: Int64?
            let MediaStreams: [Track]?
        }
        struct Progress: Decodable {
            let PlaybackPositionTicks: Int64?
            let Played: Bool?
        }
        struct Entry: Decodable {
            let Id, Name: String
            let `Type`, MediaType, Container, DateCreated: String?
            let IsFolder: Bool?
            let MediaSources: [Version]?
            let MediaStreams: [Track]?
            let UserData: Progress?
            let RunTimeTicks: Int64?
            let Chapters: ServerMarkerRows?
            let IndexNumber, ParentIndexNumber: Int?

            func item() -> SourceItem? {
                guard SourceSession.validID(Id), !Name.isEmpty else { return nil }
                let title = String(Name.prefix(256))
                if IsFolder == true || ["Series", "Season", "Folder", "CollectionFolder", "UserView", "BoxSet"].contains(Type ?? "") {
                    return SourceItem(id: Id, name: title, isFolder: true)
                }
                guard MediaType == "Video" || Type == "Episode" || Type == "Movie" else { return nil }
                let version = MediaSources?.first
                let sourceID = version?.Id ?? Id
                let ext = (version?.Container ?? Container ?? "").lowercased()
                guard SourceSession.validID(sourceID), SourceSession.validID(ext) else { return nil }
                let tracks = (version?.MediaStreams ?? MediaStreams ?? []).compactMap { track -> ServerVideo.Caption? in
                    guard track.Type == "Subtitle", track.IsExternal == true,
                          track.IsTextSubtitleStream != false, let index = track.Index, index >= 0,
                          let codec = track.Codec?.lowercased(),
                          ["subrip", "srt", "webvtt", "vtt", "ass", "ssa"].contains(codec) else { return nil }
                    let language = String((track.Language ?? "und").prefix(16))
                    let format = codec == "subrip" ? "srt" : codec == "webvtt" ? "vtt" : codec
                    return .init(path: "Videos/\(Id)/\(sourceID)/Subtitles/\(index)/Stream.\(format)",
                                 language: language, fileName: "Subtitle-\(index).\(format)")
                }
                let media = ServerVideo(itemID: Id, sourceID: sourceID, path: "Videos/\(Id)/stream", captions: tracks,
                    resume: UserData?.PlaybackPositionTicks.map { Double($0) / 10_000_000 },
                    duration: RunTimeTicks.map { Double($0) / 10_000_000 },
                    markers: Chapters?.emby(runtime: RunTimeTicks) ?? [])
                let label = Type == "Episode" ? "S\(ParentIndexNumber ?? 0) E\(IndexNumber ?? 0) · " : ""
                return SourceItem(id: Id, name: label + title + "." + ext, isFolder: false, size: version?.Size,
                                  modified: DateCreated.flatMap { try? Date($0, strategy: .iso8601) },
                                  media: media, watched: UserData?.Played == true)
            }
        }
        let Items: [Entry]
        let TotalRecordCount: Int?
    }

    func open(_ video: ServerVideo, size: Int64?) async throws -> SourceRangeInput {
        let selected = kind == .plex ? try await plexDetail(for: video) : video
        async let segments = skipMarkers(for: selected)
        let captions = try await subtitles(for: selected)
        var media = try request(video.path)
        media.setValue(nil, forHTTPHeaderField: "Accept")
        let query = kind == .plex ? [:] : ["Static": "true", "MediaSourceId": video.sourceID]
        return try await SourceRangeInput.http(http, request: media, expectedSize: size, query: query,
                                               subtitles: captions, markers: segments)
    }

    /// A failed sidecar must not prevent opening the original video. Bound
    /// count and aggregate size; the server never supplies a download origin.
    func subtitles(for video: ServerVideo) async throws -> [PreparedExternalSubtitle] {
        var remaining = 4 * 1024 * 1024
        var prepared = [PreparedExternalSubtitle]()
        for track in video.captions.prefix(8) where remaining > 0 {
            try Task.checkCancellation()
            do {
                var subtitle = try request(track.path)
                subtitle.setValue(nil, forHTTPHeaderField: "Accept")
                subtitle.timeoutInterval = 4
                let response = try await http.send(subtitle, maximum: remaining)
                remaining -= response.data.count
                let source = Subtitle(id: "\(video.itemID)-\(track.fileName)", language: track.language,
                                      fileName: track.fileName, url: "", format: SubtitleFormat.parse(from: track.fileName))
                prepared.append(try PreparedExternalSubtitle.parseBody(response.data, source: source))
            } catch SourceIssue.slow { break }
            catch SourceIssue.authentication { throw SourceIssue.authentication }
            catch is CancellationError { throw CancellationError() }
            catch { continue }
        }
        return prepared
    }

    enum Event: Sendable { case started, progress, stopped, watched }

    func report(_ event: Event, video: ServerVideo, position: TimeInterval, duration: TimeInterval,
                playID: UUID) async throws {
        guard position.isFinite, duration.isFinite, position >= 0, position <= duration,
              duration < 1_000_000_000 else { throw SourceIssue.invalidResponse }
        if kind == .plex {
            return try await plexReport(event, video: video, position: position, duration: duration, playID: playID)
        }
        let path: String
        switch event {
        case .started: path = "Sessions/Playing"
        case .progress: path = "Sessions/Playing/Progress"
        case .stopped: path = "Sessions/Playing/Stopped"
        case .watched: path = "Users/\(session.userID)/PlayedItems/\(video.itemID)"
        }
        var report = try request(path)
        report.httpMethod = "POST"
        if event != .watched {
            let body: [String: Any] = [
                "ItemId": video.itemID, "MediaSourceId": video.sourceID, "PlaySessionId": playID.uuidString,
                "PositionTicks": Int64(position * 10_000_000), "PlayMethod": "DirectStream",
                "CanSeek": true, "IsPaused": false, "EventName": "TimeUpdate"
            ]
            report.httpBody = try JSONSerialization.data(withJSONObject: body)
            report.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        _ = try await http.send(report, maximum: 256 * 1024, status: event == .watched ? 200 : 204)
    }
}
