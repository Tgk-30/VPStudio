import CryptoKit
import Foundation
import GRDB

struct MediaSource: Codable, FetchableRecord, PersistableRecord, Identifiable, Sendable, Hashable {
    static let databaseTableName = "media_sources"

    enum Kind: String, Codable, CaseIterable, Sendable {
        case file = "File"
        case folder = "Folder"
        case webDAV = "WebDAV"
        case jellyfin = "Jellyfin"
        case emby = "Emby"
        case plex = "Plex"
        case googleDrive = "Google Drive"
        case dropbox = "Dropbox"
        case oneDrive = "OneDrive"
        case nfs = "NFSv3"
        case upnp = "UPnP media server"
        case ftp = "FTP / FTPS"

        var isLibrary: Bool { self == .jellyfin || self == .emby || self == .plex }
    }

    let id: String
    let kind: Kind
    let name: String
    let address: String?
    var bookmark: Data?
    let requiresAccount: Bool

    var secretKey: String { "media-source.\(id)" }

    private static let mediaIDPrefix = "movie-source-"
    /// Whether this film was opened from Sources, not from a catalog.
    static func owns(mediaID: String) -> Bool { mediaID.hasPrefix(mediaIDPrefix) }

    func mediaID(for path: String) -> String {
        let digest = SHA256.hash(data: Data("\(id)/\(path)".utf8))
        return Self.mediaIDPrefix + digest.map { String(format: "%02x", $0) }.joined()
    }
}

enum SourceIssue: Error, LocalizedError, Equatable {
    case disc(NativeDiscSource.Failure), discFolder
    case ftpUnprotected, cloudIdentifier, cloudSelection, cloudCancelled, cloudAccount
    case sourceRemoved, address, authentication, missing, permission, unavailable, slow, changed, unsupported
    case range, invalidResponse, offline, tooLarge, storage, playerBusy, exportAccess

    var errorDescription: String? {
        switch self {
        case .disc(let failure): failure.errorDescription
        case .discFolder: "Choose Add Folder and select the disc folder, not index.bdmv on its own."
        case .cloudAccount: "Use the same registered app and account, or add a new location."
        case .cloudCancelled: "Sign-in was cancelled. Choose Sign In to try again."
        case .cloudIdentifier: "Enter the registered native app’s client ID or app key, not its secret."
        case .cloudSelection: "Sign in again and choose a video and its subtitles in Google Drive."
        case .ftpUnprotected: "Outside your own network anyone on the way can read plain FTP. Use ftps://, or turn on Connect Without Protection."
        case .address: "Start the address with its type, such as https://. Leave out sign-in details, queries, fragments, spaces and letters like ü. If the server’s name has such letters, enter its IP address. Outside your own network, use https or ftps."
        case .sourceRemoved: NativeSourceFailure.sourceRemoved.errorDescription
        case .authentication: "Couldn’t sign in. Check your account details and reconnect."
        case .missing: "This item is no longer here. Refresh the folder or choose it again."
        case .exportAccess: "Access denied. Check the export path and allow read-only anonymous access on your server."
        case .permission: "Access expired. Choose this location again in Files."
        case .unavailable: "Can’t reach this location. Check the address and connection, then retry."
        case .slow: "The server took too long. Check your connection and retry."
        case .changed: "The file changed. Refresh the folder and open it again."
        case .unsupported: "Choose a supported video file, not a shortcut or playlist."
        case .range: "This server can’t seek in the original file. Open a local copy in Files instead."
        case .invalidResponse: "The server returned an unexpected reply. Check the address and try again."
        case .offline: "Offline mode allows only local media. Change Network Mode or open a downloaded file."
        case .tooLarge: "This folder is too large. Choose a smaller folder."
        case .storage: "Couldn’t save or read this location. Try again."
        case .playerBusy: "Close the current video before opening another."
        }
    }

    static func from(_ error: Error) -> SourceIssue {
        if let issue = error as? SourceIssue { return issue }
        if let failure = error as? NativeDiscSource.Failure { return .disc(failure) }
        if error is CloudHTTPFailure { return .authentication }
        if error is SecretStoreError { return .storage }
        if let cocoa = error as? CocoaError {
            switch cocoa.code {
            case .fileNoSuchFile, .fileReadNoSuchFile: return .missing
            case .fileReadNoPermission: return .permission
            default: return .unavailable
            }
        }
        if let url = error as? URLError {
            switch url.code {
            case .timedOut: return .slow
            case .userAuthenticationRequired, .userCancelledAuthentication: return .authentication
            case .fileDoesNotExist: return .missing
            default: return .unavailable
            }
        }
        return .storage
    }
}

struct SourceItem: Identifiable, Sendable, Hashable {
    let id: String
    let name: String
    let isFolder: Bool
    var size: Int64?
    var modified: Date?
    var media: ServerVideo?
    var watched = false
    var resource: URL?
    var cloudVersion: CloudVersion?
    var nfsVersion: NFSSource.Version?
    // A disc is admitted only by the Files route, never by a remote listing.
    var isFileDisc = false

    var playable: Bool {
        guard !isFolder, size != 0 else { return false }
        if isFileDisc { return true }
        return switch (name as NSString).pathExtension.lowercased() {
        case "mkv", "webm", "mk3d", "mp4", "m4v", "mov", "3gp", "avi", "divx",
             "ts", "m2ts", "mts", "m2t", "tp", "trp", "tsv", "mpg", "mpeg", "vob", "m2p",
             "ps", "mpe", "wmv", "asf", "flv", "ogm", "ogv", "ogg", "rm", "rmvb": true
        default: false
        }
    }

    static func isLeaf(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && name.utf8.count <= 1024
            && !name.contains("/") && !name.contains("\\")
            && name.rangeOfCharacter(from: .controlCharacters) == nil
    }
}

struct SourceListing: Sendable {
    enum Order: String, CaseIterable, Sendable {
        case name = "Name"
        case modified = "Newest"
        case size = "Largest"
    }

    static let pageSize = 80
    let items: [SourceItem]
    var nextOffset: Int?

    init(_ items: [SourceItem], order: Order, videosOnly: Bool) {
        var seen = Set<String>()
        self.items = items.filter { (!videosOnly || $0.isFolder || $0.playable) && seen.insert($0.id).inserted }.sorted { a, b in
            if a.isFolder != b.isFolder { return a.isFolder }
            if order == .size, a.size != b.size { return (a.size ?? -1) > (b.size ?? -1) }
            if order == .modified, a.modified != b.modified {
                return (a.modified ?? .distantPast) > (b.modified ?? .distantPast)
            }
            let comparison = a.name.localizedStandardCompare(b.name)
            return comparison == .orderedSame ? a.id < b.id : comparison == .orderedAscending
        }
    }

    func page(at offset: Int) -> ArraySlice<SourceItem> {
        items.dropFirst(max(0, offset)).prefix(Self.pageSize)
    }
}

/// Secrets are separate even for a LAN-only server. Never repoint an existing
/// account to a different origin. A new origin always receives a new UUID.
struct MediaSourceStore: Sendable {
    let database: DatabaseManager
    let secrets: any SecretStore
    var gate = DataMutationGate()
    var generation: UInt64 = 0

    /// A location of a kind this version doesn't know stays saved and is left
    /// out, so the others still open.
    func all() async throws -> [MediaSource] {
        try await database.readSnapshot { db in
            try MediaSource.filter(MediaSource.Kind.allCases.map(\.rawValue).contains(Column("kind")))
                .order(Column("name").collating(.nocase), Column("id")).fetchAll(db)
        }
    }

    /// A UUID alone is not permission to keep using a previously opened
    /// endpoint. Guest sources have no secret to revoke. Reset changes the
    /// generation before it removes rows; never hold a permit over network IO.
    @discardableResult
    func requireSaved(_ source: MediaSource) async throws -> MediaSource {
        try Task.checkCancellation()
        guard await gate.isCurrent(generation: generation) else { throw SourceIssue.sourceRemoved }
        let row = try await database.readSnapshot { db in try MediaSource.fetchOne(db, key: source.id) }
        try Task.checkCancellation()
        guard let row, await gate.isCurrent(generation: generation) else { throw SourceIssue.sourceRemoved }
        var expected = source
        // Files may have refreshed its bookmark since this screen was loaded.
        if source.kind == .file || source.kind == .folder { expected.bookmark = row.bookmark }
        guard row == expected else { throw SourceIssue.sourceRemoved }
        return row
    }

    func add(_ source: MediaSource, account: SourceAccount? = nil) async throws {
        try await gate.withPermit(generation: generation) {
            try await self.insert(source, account: account)
        }
    }

    private func insert(_ source: MediaSource, account: SourceAccount?) async throws {
        guard source.requiresAccount == (account != nil), UUID(uuidString: source.id) != nil,
              !source.name.isEmpty else { throw SourceIssue.storage }
        if let address = source.address {
            guard source.bookmark == nil else { throw SourceIssue.address }
            if let origin = source.kind.cloudOrigin {
                guard address == origin, let grant = account?.cloud, grant.kind == source.kind,
                      account?.username == "", account?.password == "", account?.session == nil else {
                    throw SourceIssue.authentication
                }
            } else if source.kind == .nfs {
                guard account == nil else { throw SourceIssue.authentication }
                _ = try NFSSource(address: address)
            } else if source.kind == .ftp {
                _ = try FTPSource(address: address, account: account)
            } else {
                guard source.kind == .webDAV || source.kind.isLibrary || (source.kind == .upnp && account == nil) else { throw SourceIssue.address }
                _ = try SourceOrigin(address)
            }
        } else {
            guard source.bookmark != nil, source.kind == .file || source.kind == .folder,
                  account == nil else { throw SourceIssue.storage }
        }
        try Task.checkCancellation()
        try await database.writeInTransaction { db in
            try Task.checkCancellation()
            try source.insert(db)
        }
        // Reserve the UUID before touching its credentials. A duplicate
        // insert must never replace or delete an existing server's account.
        guard let account else { return }
        do {
            try Task.checkCancellation()
            try await writeAccount(account, for: source)
        } catch {
            var rollback = Rollback()
            await rollback.step { try await self.eraseRowAndAccount(of: source) }
            throw rollback.error(after: error)
        }
    }

    func saveAccount(_ account: SourceAccount, for source: MediaSource) async throws {
        try await gate.withPermit(generation: generation) {
            let saved = try await database.readSnapshot { db in try MediaSource.fetchOne(db, key: source.id) }
            guard saved == source else { throw SourceIssue.changed }
            try await writeAccount(account, for: source)
        }
    }

    private func writeAccount(_ account: SourceAccount, for source: MediaSource) async throws {
        guard source.requiresAccount, source.kind.isCloud == (account.cloud != nil) else {
            throw SourceIssue.authentication
        }
        let data = try JSONEncoder().encode(account)
        try await secrets.setSecret(String(decoding: data, as: UTF8.self), for: source.secretKey)
    }

    func account(for source: MediaSource) async throws -> SourceAccount? {
        guard source.requiresAccount else { return nil }
        guard let value = try await secrets.getSecret(for: source.secretKey),
              let account = try? JSONDecoder().decode(SourceAccount.self, from: Data(value.utf8))
        else { throw SourceIssue.authentication }
        return account
    }

    func refreshBookmark(_ data: Data, for source: MediaSource) async throws {
        try await gate.withPermit(generation: generation) {
            try await database.writeInTransaction { db in
                try db.execute(sql: "UPDATE media_sources SET bookmark = ? WHERE id = ? AND bookmark = ?",
                               arguments: [data, source.id, source.bookmark])
            }
        }
    }

    func forget(_ source: MediaSource) async throws {
        if source.kind.isCloud { try await CloudAccess.shared.forget(source, store: self) }
        else { try await removeSource(source) }
    }

    func removeSource(_ source: MediaSource) async throws {
        try await gate.withPermit(generation: generation) {
            try await self.eraseRowAndAccount(of: source)
        }
    }

    /// Without its row a source can't be opened, whatever happens to its account. A failed transaction leaves both
    /// as they were; an account the keychain keeps is noted and deleted later.
    private func eraseRowAndAccount(of source: MediaSource) async throws {
        try await database.writeInTransaction { db in
            if source.requiresAccount { try PendingRemovals.add(secret: source.secretKey, in: db) }
            try db.execute(sql: "DELETE FROM media_sources WHERE id = ?", arguments: [source.id])
        }
        if source.requiresAccount { await database.finishRemoval(ofSecret: source.secretKey, from: secrets) }
    }
}

struct SourceAccount: Sendable, Codable {
    var username: String
    var password: String
    var session: SourceSession?
    var cloud: CloudGrant?
}
