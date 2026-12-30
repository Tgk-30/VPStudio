import Foundation

struct CloudVersion: Hashable, Sendable {
    let parent: String?
    let revision: String
}

struct CloudSource: Sendable {
    struct Cursor: Sendable {
        let next: String
        let seen: Set<String>
    }

    let source: MediaSource
    let store: MediaSourceStore
    let network: CloudTransport
    /// Available only while testing the first page before committing a source.
    var initial: CloudGrant?

    func page(path: String, cursor: Cursor? = nil) async throws -> ServerPage {
        try network.checkMode()
        guard source.address == source.kind.cloudOrigin, path.isEmpty || Self.validID(path) else {
            throw SourceIssue.address
        }
        let rows: [SourceItem]
        let next: String?
        switch source.kind {
        case .googleDrive:
            guard path.isEmpty else { throw SourceIssue.address }
            var parameters = ["pageSize": "80", "q": "trashed = false", "spaces": "drive",
                              "fields": "nextPageToken,files(\(GoogleFile.fields))"]
            parameters["pageToken"] = cursor?.next
            let request = try api("/drive/v3/files", query: parameters)
            let result: GooglePage = try await decode(request)
            rows = result.files.compactMap(\.item)
            next = result.nextPageToken
        case .dropbox:
            let request: URLRequest
            if let cursor {
                request = try dropbox("list_folder/continue", body: ["cursor": cursor.next])
            } else {
                request = try dropbox("list_folder", body: ["path": path, "limit": 80])
            }
            let result: DropboxPage = try await decode(request)
            rows = result.entries.compactMap { $0.item(parent: path) }
            next = result.has_more ? result.cursor : nil
        case .oneDrive:
            let folder = path.isEmpty ? "root" : "items/" + path
            let path = "/v1.0/me/drive/" + folder + "/children"
            var request = try api(path, query: ["$top": "80", "$select": GraphItem.fields])
            if let cursor {
                guard let url = URL(string: cursor.next, encodingInvalidCharacters: false),
                      url.host == "graph.microsoft.com", url.path(percentEncoded: true) == path,
                      url.query != nil else { throw SourceIssue.invalidResponse }
                request.url = url
            }
            let result: GraphPage = try await decode(request)
            rows = result.value.compactMap(\.item)
            next = result.next
        default: throw SourceIssue.address
        }
        guard rows.count <= 2_000 else { throw SourceIssue.tooLarge }
        guard let next else { return ServerPage(rows: rows, nextOffset: nil) }
        var seen = cursor?.seen ?? []
        guard (1...16_384).contains(next.utf8.count), seen.insert(next).inserted else { throw SourceIssue.invalidResponse }
        guard seen.count <= 256 else { throw SourceIssue.tooLarge }
        return ServerPage(rows: rows, nextOffset: seen.count, cloudCursor: Cursor(next: next, seen: seen))
    }

    /// The provider's opaque file ID, never a path or href, is our row identity.
    static func validID(_ id: String) -> Bool {
        guard id.utf8.count <= 512, SourceItem.isLeaf(id) else { return false }
        return id.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
                || [33, 45, 46, 58, 95].contains($0)
        }
    }

    func api(_ path: String, query: [String: String] = [:]) throws -> URLRequest {
        guard let origin = source.kind.cloudOrigin, source.address == origin else { throw SourceIssue.address }
        var request = try network.request(origin + path)
        if !query.isEmpty {
            guard let target = request.url, var components = URLComponents(url: target, resolvingAgainstBaseURL: false) else {
                throw SourceIssue.address
            }
            components.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
            let encoded = components.percentEncodedQuery
            components.percentEncodedQuery = encoded?.replacingOccurrences(of: "+", with: "%2B")
            guard let url = components.url else { throw SourceIssue.address }
            request.url = url
        }
        return request
    }

    func dropbox(_ method: String, body: [String: Any]) throws -> URLRequest {
        var request = try api("/2/files/" + method)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return request
    }

    func decode<T: Decodable>(_ request: URLRequest) async throws -> T {
        let response = try await authorized(request, maximum: 4 * 1024 * 1024)
        do { return try JSONDecoder().decode(T.self, from: response.data) }
        catch { throw SourceIssue.invalidResponse }
    }

    func authorized(_ request: URLRequest, maximum: Int, status: Int = 200) async throws -> SourceResponse {
        guard let host = request.url?.host, let origin = source.kind.cloudOrigin,
              "https://" + host == origin || (source.kind == .dropbox && host == "content.dropboxapi.com") else {
            throw SourceIssue.address
        }
        var rejected: String?
        for _ in 0..<2 {
            let grant: CloudGrant
            if let initial { grant = initial }
            else {
                grant = try await CloudAccess.shared.grant(for: source, store: store, network: network,
                                                           rejecting: rejected)
            }
            guard grant.kind == source.kind else { throw SourceIssue.authentication }
            var signed = request
            signed.setValue("Bearer " + grant.access, forHTTPHeaderField: "Authorization")
            do { return try await network.send(signed, maximum: maximum, status: status) }
            catch CloudHTTPFailure.expired {
                if initial != nil { break }
                rejected = grant.access
            }
        }
        throw SourceIssue.authentication
    }

    private struct GooglePage: Decodable {
        let nextPageToken: String?
        let files: [GoogleFile]
    }

    struct GoogleFile: Decodable {
        static let fields = "id,name,mimeType,size,modifiedTime,version,parents,capabilities(canDownload)"
        struct Capabilities: Decodable { let canDownload: Bool? }
        let id, name, mimeType: String
        let size, modifiedTime, version: String?
        let parents: [String]?
        let capabilities: Capabilities?
        var item: SourceItem? {
            guard !mimeType.hasPrefix("application/vnd.google-apps."), capabilities?.canDownload != false else {
                return nil
            }
            return row(id: id, name: name, folder: false, size: size.flatMap(Int64.init), modified: modifiedTime,
                       revision: version, parent: parents?.first)
        }
    }

    private struct DropboxPage: Decodable {
        let cursor: String
        let has_more: Bool
        let entries: [DropboxEntry]
    }

    struct DropboxEntry: Decodable {
        let tag: String
        let id, name, rev, server_modified, path_lower: String?
        let size: Int64?
        let is_downloadable: Bool?
        enum CodingKeys: String, CodingKey {
            case tag = ".tag"
            case id, name, rev, server_modified, path_lower, size, is_downloadable
        }
        func item(parent: String) -> SourceItem? {
            guard let id, id.hasPrefix("id:"), let name, tag == "folder" || tag == "file", is_downloadable != false else {
                return nil
            }
            return row(id: id, name: name, folder: tag == "folder", size: size, modified: server_modified,
                       revision: rev, parent: path_lower.map { ($0 as NSString).deletingLastPathComponent } ?? parent)
        }
    }

    private struct GraphPage: Decodable {
        let next: String?
        let value: [GraphItem]
        enum CodingKeys: String, CodingKey { case next = "@odata.nextLink", value }
    }

    struct GraphItem: Decodable {
        static let fields = "id,name,size,eTag,lastModifiedDateTime,folder,file,remoteItem,parentReference"
        struct Facet: Decodable {}
        struct Parent: Decodable { let id: String? }
        let id, name: String
        let size: Int64?
        let eTag, lastModifiedDateTime: String?
        let folder, file, remoteItem: Facet?
        let parentReference: Parent?
        let delivery: String?
        enum CodingKeys: String, CodingKey {
            case id, name, size, eTag, lastModifiedDateTime, folder, file, remoteItem, parentReference
            case delivery = "@microsoft.graph.downloadUrl"
        }
        var item: SourceItem? {
            guard remoteItem == nil, folder != nil || file != nil else { return nil }
            return row(id: id, name: name, folder: folder != nil, size: size, modified: lastModifiedDateTime,
                       revision: eTag, parent: parentReference?.id)
        }
    }

    private static func row(id: String, name: String, folder: Bool, size: Int64?, modified: String?,
                            revision: String?, parent: String?) -> SourceItem? {
        guard validID(id), SourceItem.isLeaf(name) else { return nil }
        let date = modified.flatMap { value in
            (try? Date(value, strategy: .iso8601)) ?? (try? Date(value, strategy: .iso8601.time(includingFractionalSeconds: true)))
        }
        if folder { return SourceItem(id: id, name: name, isFolder: true, modified: date) }
        guard let revision, (1...1024).contains(revision.utf8.count), let size, size >= 0 else { return nil }
        return SourceItem(id: id, name: name, isFolder: false, size: size, modified: date,
                          cloudVersion: CloudVersion(parent: parent, revision: revision))
    }
}
