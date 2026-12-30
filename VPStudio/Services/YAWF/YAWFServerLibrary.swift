import Foundation

/// The YAWF server's per-profile Library ("favorites" list): titles saved into
/// folders, including the system Watched and Release Wait folders. This is
/// separate from the server Watchlist and from VPStudio's on-device Library.
struct YAWFServerLibrary: Equatable, Sendable {
    struct Folder: Decodable, Equatable, Identifiable, Sendable {
        let id: String
        let name: String
        let parentId: String?
        let listType: String
        let folderKind: String
        let isSystem: Bool
        let createdAt: String
        let updatedAt: String

        var isRoot: Bool { folderKind == "system_root" }
        var canEdit: Bool { !isSystem && folderKind == "manual" }
    }

    struct Entry: Equatable, Identifiable, Sendable {
        let id: String
        let mediaId: String
        let folderId: String
        let addedAt: String
        let media: MediaPreview?

        var title: String { media?.title ?? "Title details unavailable" }
    }

    struct EntryPayload: Decodable {
        let id: String
        let mediaId: String
        let folderId: String?
        let listType: String
        let addedAt: String
        let preview: YAWFWatchlist.Preview?

        private enum CodingKeys: String, CodingKey { case id, mediaId, folderId, listType, addedAt, preview }
        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            mediaId = try c.decode(String.self, forKey: .mediaId)
            folderId = try c.decodeIfPresent(String.self, forKey: .folderId)
            listType = try c.decode(String.self, forKey: .listType)
            addedAt = try c.decode(String.self, forKey: .addedAt)
            preview = try? c.decodeIfPresent(YAWFWatchlist.Preview.self, forKey: .preview)
        }
    }

    struct FolderList: Decodable { let folders: [Folder] }
    struct EntryList: Decodable { let items: [EntryPayload] }
    struct CreatedFolder: Decodable { let folder: Folder }

    static let listType = "favorites"
    static let maximumFolderName = 120

    let profileName: String
    let folders: [Folder]
    let entries: [Entry]
    let authority: YAWFHistoryAuthority

    init(profileName: String, folders: [Folder], entries payload: [EntryPayload], authority: YAWFHistoryAuthority) throws {
        try YAWFServerReportPolicy.unique(folders.map(\.id), maximum: 1_000)
        try YAWFServerReportPolicy.unique(payload.map(\.id), maximum: 5_000)
        for folder in folders {
            guard YAWFWatchlist.isRouteID(folder.id), folder.listType == Self.listType else { throw YAWFStreamError.invalidResponse }
            try YAWFServerReportPolicy.text(folder.name, maximum: 512)
        }
        let known = Set(folders.map(\.id))
        let root = folders.first(where: \.isRoot)?.id
        entries = try payload.compactMap { row in
            guard row.listType == Self.listType else { return nil }
            guard YAWFWatchlist.isRouteID(row.id), YAWFWatchlist.isRouteID(row.mediaId) else { throw YAWFStreamError.invalidResponse }
            try YAWFServerReportPolicy.timestamp(row.addedAt)
            guard let folder = row.folderId ?? root, known.contains(folder) else { return nil }
            return Entry(id: row.id, mediaId: row.mediaId, folderId: folder, addedAt: row.addedAt,
                         media: row.preview?.id == row.mediaId ? row.preview?.media : nil)
        }
        self.profileName = profileName
        self.folders = folders
        self.authority = authority
    }

    var root: Folder? { folders.first(where: \.isRoot) }

    /// Root first, then the system folders, then the viewer's own by name.
    var browsableFolders: [Folder] {
        folders.filter { $0.listType == Self.listType }.sorted { lhs, rhs in
            if lhs.isRoot != rhs.isRoot { return lhs.isRoot }
            if lhs.isSystem != rhs.isSystem { return lhs.isSystem }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    /// The root shows everything saved; any other folder shows its own titles.
    func entries(in folder: Folder?) -> [Entry] {
        guard let folder, !folder.isRoot else { return entries }
        return entries.filter { $0.folderId == folder.id }
    }

    func folder(_ id: String) -> Folder? { folders.first { $0.id == id } }

    func displayName(of folder: Folder) -> String { folder.isRoot ? "All Saved" : folder.name }

    static func normalizedFolderName(_ input: String) -> String? {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= maximumFolderName, !name.contains(where: \.isNewline) else { return nil }
        return name
    }
}

enum YAWFServerLibraryError: LocalizedError, Equatable {
    case unavailable, invalidName, protectedFolder, unsupportedTitle, changed, unconfirmed

    var errorDescription: String? {
        switch self {
        case .unavailable: "Couldn’t read this profile’s YAWF Library. Check the connection and try again."
        case .invalidName: "Enter a folder name of up to 120 characters."
        case .protectedFolder: "This folder belongs to YAWF Stream and can’t be renamed or deleted."
        case .unsupportedTitle: "Couldn’t match this title on your YAWF server. Nothing was saved."
        case .changed: "The YAWF Library changed. Reload before trying again."
        case .unconfirmed: "Couldn’t confirm the server change. Reload before trying again."
        }
    }
}
