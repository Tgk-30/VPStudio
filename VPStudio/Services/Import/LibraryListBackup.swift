import Foundation

enum LibraryListBackupError: LocalizedError, Equatable {
    case unreadable, wrongFormat, unsupportedVersion, tooLarge, invalidContents, folderConflict, staleReview

    var errorDescription: String? {
        switch self {
        case .unreadable: "Couldn’t read the selected backup file."
        case .wrongFormat: "Choose a VPStudio list backup. For CSV files, use Import CSV."
        case .unsupportedVersion: "This backup needs a newer version of VPStudio."
        case .tooLarge: "The lists exceed the supported backup size. No partial backup was used."
        case .invalidContents: "The backup contains invalid or conflicting list data. Nothing was changed."
        case .folderConflict: "A destination folder conflicts with this backup. Review your folder names, then try again."
        case .staleReview: "App data changed. Choose and review the backup again."
        }
    }
}

struct LibraryListBackup: Codable, Equatable, Sendable {
    static let maximumBytes = 8 * 1024 * 1024
    static let maximumFolders = 1_024
    static let maximumEntries = 24_000
    static let watched = "watched"
    static let releaseWait = "release-wait"
    private static let formatName = "vpstudio.saved-lists"

    enum List: String, Codable, CaseIterable, Sendable {
        case watchlist, favorites
        var type: UserLibraryEntry.ListType { self == .watchlist ? .watchlist : .favorites }
    }

    struct Folder: Codable, Equatable, Sendable {
        let key: String
        let list: List
        let parent: String?
        let name: String
    }

    struct Title: Codable, Equatable, Sendable {
        let id: String
        let type: MediaType
        let name: String
        let year: Int?
        let poster: String?
        let backdrop: String?
        let rating: Double?
        let tmdbID: Int?

        init(id: String, item: MediaItem) {
            self.id = id
            type = item.type
            name = item.title
            year = item.year.flatMap { (1...9999).contains($0) ? $0 : nil }
            poster = LibraryListBackup.safeArtwork(item.posterPath, size: "w500")
            backdrop = LibraryListBackup.safeArtwork(item.backdropPath, size: "w1280")
            rating = MediaRatingPolicy.normalizedIMDbRating(item.imdbRating)
            tmdbID = item.tmdbId.flatMap { $0 > 0 ? $0 : nil }
        }

        var mediaItem: MediaItem {
            .init(id: id, type: type, title: name, year: year, posterPath: poster,
                backdropPath: backdrop, imdbRating: rating, tmdbId: tmdbID, lastFetched: nil)
        }
    }

    struct Entry: Codable, Equatable, Sendable {
        let mediaID: String
        let list: List
        let folder: String?
        let addedAt: Date
        let customListName: String?
        let releaseDateHint: String?
        let renewalStatus: String?
    }

    let format: String
    let version: Int
    let exportedAt: Date
    /// Parent before child. Array order retains the relative order of siblings.
    let folders: [Folder]
    let titles: [Title]
    let entries: [Entry]

    init(exportedAt: Date = Date(), folders: [Folder], titles: [Title], entries: [Entry]) {
        format = Self.formatName
        version = 1
        self.exportedAt = exportedAt
        self.folders = folders
        self.titles = titles
        self.entries = entries
    }

    func count(_ list: List) -> Int { entries.lazy.filter { $0.list == list }.count }

    func encoded() throws -> Data {
        try validate()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(self)
        guard data.count <= Self.maximumBytes else { throw LibraryListBackupError.tooLarge }
        return data
    }

    static func decode(_ data: Data) throws -> Self {
        guard data.count <= maximumBytes else { throw LibraryListBackupError.tooLarge }
        struct Header: Decodable { let format: String; let version: Int }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        guard let header = try? decoder.decode(Header.self, from: data),
              header.format == formatName else { throw LibraryListBackupError.wrongFormat }
        guard header.version == 1 else { throw LibraryListBackupError.unsupportedVersion }
        guard let result = try? decoder.decode(Self.self, from: data) else { throw LibraryListBackupError.invalidContents }
        try result.validate()
        return result
    }

    static func read(_ url: URL) throws -> Self {
        guard url.isFileURL else { throw LibraryListBackupError.unreadable }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink != true else {
            throw LibraryListBackupError.unreadable
        }
        if let size = values.fileSize, size > maximumBytes { throw LibraryListBackupError.tooLarge }
        var data = Data()
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            while data.count <= maximumBytes {
                try Task.checkCancellation()
                let remaining = maximumBytes + 1 - data.count
                let bytes = try handle.read(upToCount: min(remaining, 256 * 1024)) ?? Data()
                if bytes.isEmpty { break }
                data.append(bytes)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw LibraryListBackupError.unreadable
        }
        try Task.checkCancellation()
        return try decode(data)
    }

    func validate() throws {
        guard format == Self.formatName else { throw LibraryListBackupError.wrongFormat }
        guard version == 1 else { throw LibraryListBackupError.unsupportedVersion }
        guard folders.count <= Self.maximumFolders, entries.count <= Self.maximumEntries, titles.count <= Self.maximumEntries else {
            throw LibraryListBackupError.tooLarge
        }
        guard Self.validDate(exportedAt) else { throw LibraryListBackupError.invalidContents }
        var foldersByKey: [String: List] = [:]
        var folderNames: Set<FolderName> = []
        for folder in folders {
            guard !folder.key.isEmpty, folder.key.utf8.count <= 8,
                  folder.key.utf8.allSatisfy({ (48...57).contains($0) }), foldersByKey[folder.key] == nil,
                  Self.validText(folder.name, max: 512, nonempty: true),
                  folder.parent.map({ foldersByKey[$0] == folder.list }) != false,
                  folderNames.insert(.init(list: folder.list, parent: folder.parent, name: Self.folderNameKey(folder.name))).inserted else {
                throw LibraryListBackupError.invalidContents
            }
            foldersByKey[folder.key] = folder.list
        }
        var memberships: Set<Membership> = []
        var referenced: Set<String> = []
        for entry in entries {
            let validFolder: Bool
            switch entry.folder {
            case nil: validFolder = true
            case Self.watched?, Self.releaseWait?: validFolder = entry.list == .favorites
            case let key?: validFolder = foldersByKey[key] == entry.list
            }
            guard Self.validID(entry.mediaID), validFolder, Self.validDate(entry.addedAt),
                  Self.validOptionalText(entry.customListName, max: 512),
                  Self.validOptionalText(entry.releaseDateHint, max: 128),
                  Self.validOptionalText(entry.renewalStatus, max: 128),
                  memberships.insert(.init(list: entry.list, folder: entry.folder, mediaID: entry.mediaID)).inserted else {
                throw LibraryListBackupError.invalidContents
            }
            referenced.insert(entry.mediaID)
        }
        var seen: Set<String> = []
        for title in titles {
            guard referenced.contains(title.id), seen.insert(title.id).inserted,
                  Self.validText(title.name, max: 1_024, nonempty: true),
                  Self.validTitleType(title),
                  title.year.map({ (1...9999).contains($0) }) != false,
                  title.tmdbID.map({ $0 > 0 }) != false,
                  title.rating == MediaRatingPolicy.normalizedIMDbRating(title.rating),
                  title.poster == Self.safeArtwork(title.poster, size: "w500"),
                  title.backdrop == Self.safeArtwork(title.backdrop, size: "w1280") else {
                throw LibraryListBackupError.invalidContents
            }
        }
    }

    private struct FolderName: Hashable { let list: List; let parent: String?; let name: String }
    private struct Membership: Hashable { let list: List; let folder: String?; let mediaID: String }

    static func folderNameKey(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    private static func validID(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 180 && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }

    private static func validTitleType(_ title: Title) -> Bool {
        let id = title.id.lowercased()
        if id.hasPrefix("movie-") { return title.type == .movie }
        if id.hasPrefix("series-") { return title.type == .series }
        return title.type == .movie || title.type == .series
    }

    private static func validDate(_ date: Date) -> Bool {
        let seconds = date.timeIntervalSince1970
        return seconds.isFinite && (-62_135_596_800...253_402_300_799).contains(seconds)
    }

    private static func validText(_ value: String, max: Int, nonempty: Bool) -> Bool {
        value.utf8.count <= max && (!nonempty || !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            && !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }

    private static func validOptionalText(_ value: String?, max: Int) -> Bool {
        value.map { validText($0, max: max, nonempty: false) } != false
    }

    private static func safeArtwork(_ value: String?, size: String) -> String? {
        guard let value, value.utf8.count <= 2_048,
              let url = MediaArtworkURLPolicy.url(for: value, legacyTMDBSizePath: size),
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else { return nil }
        return url.absoluteString
    }
}
