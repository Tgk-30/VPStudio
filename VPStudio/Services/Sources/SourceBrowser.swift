import Foundation
import GRDB

actor SourceBrowser {
    let store: MediaSourceStore
    let files: SystemFileSource
    private let cloudNetwork: CloudTransport
    private var snapshot: (source: String, path: String, page: ServerPage)?

    init(store: MediaSourceStore, cloudNetwork: CloudTransport = CloudTransport()) {
        self.store = store
        self.cloudNetwork = cloudNetwork
        files = SystemFileSource(store: store)
    }

    func save(_ url: URL) async throws -> MediaSource { try await files.save(url) }

    func connectCloud(kind: MediaSource.Kind, name: String, clientID: String, replacing saved: MediaSource?,
                      present: CloudAuthorization.Present = CloudAuthorization.present) async throws -> MediaSource {
        guard let origin = kind.cloudOrigin, await store.gate.isCurrent(generation: store.generation) else {
            throw SourceIssue.address
        }
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = saved ?? MediaSource(id: UUID().uuidString, kind: kind, name: label.isEmpty ? kind.rawValue : label,
                                          address: origin, bookmark: nil, requiresAccount: true)
        guard source.kind == kind, source.address == origin, source.requiresAccount else { throw SourceIssue.address }
        let auth = try CloudAuthorization(kind: kind, clientID: clientID)
        let grant: CloudGrant
        do { grant = try await auth.signIn(using: cloudNetwork, present: present) }
        catch is CancellationError {
            try Task.checkCancellation()
            throw SourceIssue.cloudCancelled
        }
        let candidate = CloudSource(source: source, store: store, network: cloudNetwork, initial: grant)
        let page = try await candidate.page(path: "")
        try Task.checkCancellation()
        if saved == nil { try await store.add(source, account: grant.account) }
        else { try await CloudAccess.shared.replace(grant, previous: nil, source: source, store: store) }
        snapshot = (source.id, "", page)
        return source
    }

    func connect(kind: MediaSource.Kind, name: String, address: String, account: SourceAccount?,
                 replacing saved: MediaSource?, acceptsUnprotected: Bool = false) async throws -> MediaSource {
        guard !kind.isCloud, account?.cloud == nil else { throw SourceIssue.address }
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if kind == .nfs {
            guard account == nil, saved == nil else { throw SourceIssue.authentication }
            let nfs = try NFSSource(address: address)
            let source = MediaSource(id: UUID().uuidString, kind: kind, name: label.isEmpty ? nfs.endpoint.host : label,
                                     address: address, bookmark: nil, requiresAccount: false)
            let page = try await nfs.page(path: "")
            try Task.checkCancellation()
            try await store.add(source)
            snapshot = (source.id, "", page)
            return source
        }
        if kind == .ftp {
            let ftp = try FTPSource(address: address, account: account)
            guard acceptsUnprotected || !ftp.leavesOwnNetworkUnprotected else { throw SourceIssue.ftpUnprotected }
            let source = saved ?? MediaSource(id: UUID().uuidString, kind: kind, name: label.isEmpty ? ftp.endpoint.host : label,
                                              address: address, bookmark: nil, requiresAccount: account != nil)
            guard source.kind == kind, source.address == address,
                  source.requiresAccount == (account != nil) else { throw SourceIssue.address }
            let rows = try await ftp.contents(path: "")
            try Task.checkCancellation()
            if saved == nil { try await store.add(source, account: account) }
            else if let account { try await store.saveAccount(account, for: source) }
            snapshot = (source.id, "", ServerPage(rows: rows, nextOffset: nil))
            return source
        }
        let origin = try SourceOrigin(address)
        let source = saved ?? MediaSource(id: UUID().uuidString, kind: kind,
                                         name: label.isEmpty ? origin.base.host ?? kind.rawValue : label,
                                         address: origin.base.absoluteString, bookmark: nil, requiresAccount: account != nil)
        guard source.kind == kind, source.address == origin.base.absoluteString,
              source.requiresAccount == (account != nil) else { throw SourceIssue.address }
        let page: ServerPage
        let savedAccount: SourceAccount?
        if kind == .upnp {
            guard account == nil else { throw SourceIssue.authentication }
            page = try await UPnPSource(address: address).page(parent: "", offset: 0)
            savedAccount = nil
        } else if kind.isLibrary {
            guard let account else { throw SourceIssue.authentication }
            let http = try SourceHTTP(origin: origin)
            let session: SourceSession
            if kind == .plex {
                guard let checked = account.session else { throw SourceIssue.authentication }
                session = checked
            } else {
                session = try await ServerLibrary.signIn(kind: kind, http: http, clientID: source.id, account: account)
            }
            if let saved, let previous = try? await store.account(for: saved)?.session,
               previous.userID != session.userID { throw SourceIssue.authentication }
            let library = try ServerLibrary(kind: kind, http: http, session: session)
            page = try await library.page(parent: "", offset: 0)
            savedAccount = SourceAccount(username: "", password: "", session: session)
        } else {
            let dav = WebDAVSource(http: try SourceHTTP(origin: origin, account: account))
            page = ServerPage(rows: try await dav.contents(path: ""), nextOffset: nil)
            savedAccount = account
        }
        try Task.checkCancellation()
        if saved == nil { try await store.add(source, account: savedAccount) }
        else if let savedAccount { try await store.saveAccount(savedAccount, for: source) }
        snapshot = (source.id, "", page)
        return source
    }

    func listing(_ source: MediaSource, path: String, order: SourceListing.Order, videosOnly: Bool,
                 refresh: Bool, offset: Int? = nil) async throws -> SourceListing {
        if let address = source.address {
            try await store.requireSaved(source)
            if source.kind.isCloud {
                guard address == source.kind.cloudOrigin else { throw SourceIssue.address }
                try cloudNetwork.checkMode()
                guard await store.gate.isCurrent(generation: store.generation),
                      try await store.account(for: source)?.cloud?.kind == source.kind else { throw SourceIssue.authentication }
            } else if source.kind == .nfs { try NFSSource(address: address).endpoint.checkMode() }
            else if source.kind == .ftp { try FTPSource(address: address, account: nil).endpoint.checkMode() }
            else { try SourceOrigin(address).checkMode() }
        }
        let page: ServerPage
        if let offset {
            guard let snapshot, snapshot.source == source.id, snapshot.path == path,
                  snapshot.page.nextOffset == offset else { throw SourceIssue.changed }
            let next: ServerPage
            if source.kind.isCloud {
                guard let cursor = snapshot.page.cloudCursor else { throw SourceIssue.changed }
                next = try await CloudSource(source: source, store: store, network: cloudNetwork).page(path: path, cursor: cursor)
                guard snapshot.page.rows.count + next.rows.count <= 20_000 else { throw SourceIssue.tooLarge }
            } else {
                next = try await serverPage(source, path: path, offset: offset, cursor: snapshot.page.nfsCursor)
            }
            var seen = Set(snapshot.page.rows.map(\.id))
            let fresh = next.rows.filter { seen.insert($0.id).inserted }
            guard fresh.count > 0 || next.rows.isEmpty else { throw SourceIssue.invalidResponse }
            page = ServerPage(rows: snapshot.page.rows + fresh, nextOffset: next.nextOffset,
                              nfsCursor: next.nfsCursor, cloudCursor: next.cloudCursor)
        } else if !refresh, let snapshot, snapshot.source == source.id, snapshot.path == path {
            page = snapshot.page
        } else {
            switch source.kind {
            case .googleDrive, .dropbox, .oneDrive:
                page = try await CloudSource(source: source, store: store, network: cloudNetwork).page(path: path)
            case .file, .folder:
                page = ServerPage(rows: try await files.contents(source, path: path), nextOffset: nil)
            case .ftp:
                let ftp = try FTPSource(address: source.address ?? "", account: await store.account(for: source))
                page = ServerPage(rows: try await ftp.contents(path: path), nextOffset: nil)
            case .webDAV:
                let http = try await client(source)
                page = ServerPage(rows: try await WebDAVSource(http: http).contents(path: path), nextOffset: nil)
            case .jellyfin, .emby, .plex, .upnp, .nfs:
                page = try await serverPage(source, path: path, offset: 0)
            }
        }
        try Task.checkCancellation()
        snapshot = (source.id, path, page)
        var listing = SourceListing(page.rows, order: order, videosOnly: videosOnly)
        listing.nextOffset = page.nextOffset
        return listing
    }

    private func serverPage(_ source: MediaSource, path: String, offset: Int,
                            cursor: NFSSource.Cursor? = nil) async throws -> ServerPage {
        if source.kind == .nfs {
            return try await NFSSource(address: source.address ?? "").page(path: path, cursor: cursor, offset: offset)
        }
        if source.kind == .upnp {
            return try await UPnPSource(address: source.address ?? "").page(parent: path, offset: offset)
        }
        return try await library(source).page(parent: path, offset: offset)
    }

    private func client(_ source: MediaSource) async throws -> SourceHTTP {
        guard let address = source.address, source.kind == .webDAV else { throw SourceIssue.address }
        let account = try await store.account(for: source)
        return try SourceHTTP(origin: SourceOrigin(address), account: account)
    }

    private func library(_ source: MediaSource) async throws -> ServerLibrary {
        guard let address = source.address, let session = try await store.account(for: source)?.session else {
            throw SourceIssue.authentication
        }
        return try ServerLibrary(kind: source.kind, http: SourceHTTP(origin: SourceOrigin(address)), session: session)
    }

    /// Fetch marks only for rows exposed by paging, without changing the
    /// immutable browse snapshot used to revalidate playback.
    func watched(_ source: MediaSource, listing: SourceListing, visible: Int) async throws -> Set<String> {
        guard let authority = try await store.database.playbackTrackingAuthority() else { return [] }
        var wanted = [String: String]()
        var result = Set<String>()
        for item in listing.items.prefix(max(0, visible)) where item.playable {
            try Task.checkCancellation()
            if item.watched { result.insert(item.id) }
            else { wanted[source.mediaID(for: item.id)] = item.id }
        }
        let ids = Array(wanted.keys)
        for start in stride(from: 0, to: ids.count, by: 400) {
            try Task.checkCancellation()
            let batch = Array(ids[start..<min(start + 400, ids.count)])
            let completed = try await store.database.readSnapshot { db in
                let columns = WatchHistory.Columns.self
                return try WatchHistory.filter(batch.contains(columns.mediaId))
                    .filter(columns.isCompleted == true && columns.episodeId == nil)
                    .select(columns.mediaId, as: String.self).distinct().fetchAll(db)
            }
            result.formUnion(completed.compactMap { wanted[$0] })
        }
        guard try await store.database.playbackTrackingAuthority() == authority,
              await store.gate.isCurrent(generation: store.generation) else { return [] }
        return result
    }

    func open(_ source: MediaSource, item: SourceItem) async throws -> SourcePlayback {
        guard item.playable else { throw SourceIssue.unsupported }
        if source.address == nil {
            let playback = try await files.open(source, item: item)
            await remember(item, in: item.id.split(separator: "/").dropLast().joined(separator: "/"), of: source)
            return playback
        }
        guard let snapshot, snapshot.source == source.id, snapshot.page.rows.contains(item) else { throw SourceIssue.changed }
        try await store.requireSaved(source)
        let input: SourceRangeInput
        var server: ServerLibrary?
        if source.kind.isCloud {
            let cloud = CloudSource(source: source, store: store, network: cloudNetwork)
            input = try await cloud.open(item, siblings: snapshot.page.rows)
        } else if source.kind == .ftp {
            let ftp = try FTPSource(address: source.address ?? "", account: await store.account(for: source))
            input = try await ftp.open(item, siblings: snapshot.page.rows)
        } else if source.kind == .nfs {
            input = try await NFSSource(address: source.address ?? "").open(item, siblings: snapshot.page.rows)
        } else if source.kind == .upnp {
            input = try await UPnPSource(address: source.address ?? "").open(item)
        } else if source.kind.isLibrary, let video = item.media {
            let client = try await library(source)
            input = try await client.open(video, size: item.size)
            server = client
        } else if source.kind == .webDAV {
            input = try await WebDAVSource(http: try await client(source)).open(item, siblings: snapshot.page.rows)
        } else {
            let http = try await client(source)
            let request = URLRequest(url: try http.origin.url(item.id))
            input = try await SourceRangeInput.http(http, request: request, expectedSize: item.size)
        }
        let folder = snapshot.path
        let playback = try await SourcePlayback.prepare(stream: input.stream(for: item), source: source, item: item,
                                                        store: store, server: server)
        await remember(item, in: folder, of: source)
        return playback
    }

    /// A place that can't be kept costs a later Resume, not this film.
    private func remember(_ item: SourceItem, in folder: String, of source: MediaSource) async {
        do { try await store.remember(item, in: folder, of: source) }
        catch { PlaybackTrace.emit("source place not kept") }
    }
}
