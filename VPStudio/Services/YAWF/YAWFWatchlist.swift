import Foundation

/// The Mac client's Server Mode watchlist, not the device's user_library.
struct YAWFWatchlist: Equatable, Sendable {
    struct Preview: Codable, Equatable, Sendable {
        let id: String
        let type: MediaType
        let title: String
        let year: Int?
        let posterPath: String?
        let backdropPath: String?
        let tmdbId: Int?

        var media: MediaPreview? {
            guard (try? YAWFServerReportPolicy.text(title, maximum: 512)) != nil,
                  MetadataProviderIdentifierPolicy.tmdbID(from: id) != nil || IMDbIdentifierPolicy.appScopedID(in: id) != nil,
                  YAWFWatchlist.isRouteID(id) else { return nil }
            let value = MediaPreview(id: id, type: type, title: title.trimmingCharacters(in: .whitespaces),
                year: year.flatMap { (1800...2199).contains($0) ? $0 : nil }, posterPath: boundedArtwork(posterPath),
                backdropPath: boundedArtwork(backdropPath), tmdbId: tmdbId.flatMap { $0 > 0 ? $0 : nil })
            return YAWFWatchlist.catalogID(value) != nil ? value : nil
        }

        private func boundedArtwork(_ value: String?) -> String? {
            guard let value, (try? YAWFServerReportPolicy.text(value, maximum: 2_048)) != nil else { return nil }
            return value
        }
    }

    struct Payload: Decodable {
        struct Item: Decodable {
            let mediaId: String
            let addedAt: String
            let preview: Preview?

            init(from decoder: any Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                mediaId = try container.decode(String.self, forKey: .mediaId)
                addedAt = try container.decode(String.self, forKey: .addedAt)
                preview = try? container.decode(Preview.self, forKey: .preview)
            }

            private enum CodingKeys: String, CodingKey { case mediaId, addedAt, preview }
        }

        let items: [Item]
    }

    struct Entry: Identifiable, Equatable, Sendable {
        let id: String
        let addedAt: Date
        let preview: MediaPreview?

        var title: String { preview?.title ?? "Title details unavailable" }
        var canRemove: Bool { YAWFWatchlist.isRouteID(id) }
    }

    enum Edit: Sendable {
        case add(MediaPreview)
        case remove(Entry)
    }

    enum Activity: Equatable, Sendable {
        case watched(EpisodePlaybackCoordinate?)
        case resume(YAWFExactSearchResume)

        var resumeSelection: YAWFExactSearchResume? {
            if case .resume(let selection) = self { return selection }
            return nil
        }
    }

    /// History is optional: a delayed or failed read must not hide the list.
    struct ActivityWorkspace {
        private(set) var request: UUID?
        private(set) var rows: [String: Activity] = [:]
        private(set) var failed = false

        mutating func reset(read: Bool) {
            request = read ? UUID() : nil
            rows = [:]
            failed = false
        }

        mutating func received(_ rows: [String: Activity], for id: UUID) {
            guard request == id else { return }
            self.rows = rows
            failed = false
        }

        mutating func unavailable(for id: UUID) {
            guard request == id else { return }
            rows = [:]
            failed = true
        }
    }

    private struct BrowseScope: Equatable {
        let authority: YAWFHistoryAuthority
        let canEdit: Bool
    }

    /// Keep navigation context, not a cached copy of the server's titles.
    struct BrowseContext {
        struct ScrollTarget: Equatable {
            let id: String
            fileprivate let query: LibraryTextFilter.Query
            private let lease = UUID()
        }

        var search = ""
        private var scope: BrowseScope?
        private var openedQuery: LibraryTextFilter.Query?
        private var candidates: [String] = []
        private(set) var scrollTarget: ScrollTarget?

        mutating func opened(_ id: String, in list: YAWFWatchlist) -> Bool {
            guard list.canEdit, list.browseScope == scope else { return false }
            let rows = list.matching(search)
            guard let index = rows.firstIndex(where: { $0.id == id }), rows[index].preview != nil else { return false }
            openedQuery = .init(search)
            candidates = [id]
            // Details can remove the opened title. Stay beside it in the
            // filtered list rather than jumping to the start.
            if index + 1 < rows.count { candidates.append(rows[index + 1].id) }
            if index > 0 { candidates.append(rows[index - 1].id) }
            return true
        }

        mutating func received(_ list: YAWFWatchlist) {
            if let scope, scope != list.browseScope { self = .init() }
            scope = list.browseScope
            if let openedQuery, openedQuery == LibraryTextFilter.Query(search) {
                let ids = Set(list.matching(search).map(\.id))
                scrollTarget = candidates.first { ids.contains($0) }.map { .init(id: $0, query: openedQuery) }
            } else {
                scrollTarget = nil
            }
            openedQuery = nil
            candidates.removeAll()
        }

        mutating func cancelScroll() { scrollTarget = nil }

        mutating func takeScrollTarget(_ target: ScrollTarget) -> Bool {
            guard scrollTarget == target else { return false }
            cancelScroll()
            return target.query == LibraryTextFilter.Query(search)
        }
    }

    let identity: YAWFServerIdentity
    let authority: YAWFHistoryAuthority
    let serverName: String
    let canEdit: Bool
    let entries: [Entry]

    private var browseScope: BrowseScope { .init(authority: authority, canEdit: canEdit) }

    init(identity: YAWFServerIdentity, authority: YAWFHistoryAuthority, serverName: String,
         canEdit: Bool, payload: Payload) throws {
        try YAWFServerReportPolicy.unique(payload.items.map(\.mediaId), maximum: 2_000)
        self.identity = identity
        self.authority = authority
        self.serverName = serverName
        self.canEdit = canEdit
        entries = try payload.items.map { row in
            guard let date = YAWFServerReportPolicy.date(row.addedAt) else { throw YAWFStreamError.invalidResponse }
            return .init(id: row.mediaId, addedAt: date,
                         preview: row.preview?.id == row.mediaId ? row.preview?.media : nil)
        }
    }

    func matching(_ search: String) -> [Entry] {
        let query = LibraryTextFilter.Query(search)
        return entries.filter { entry in
            guard let preview = entry.preview else { return query.matches(titles: [entry.title], year: nil) }
            return query.matches(preview)
        }
    }

    private struct ActivityKey: Hashable {
        let type: MediaType
        let catalogID: String

        init?(_ id: String, type: MediaType) {
            self.type = type
            if let tmdb = MetadataProviderIdentifierPolicy.tmdbID(from: id),
               id == "tmdb-\(tmdb)" || id == "\(type.rawValue)-tmdb-\(tmdb)" {
                catalogID = "tmdb-\(tmdb)"
            } else if IMDbIdentifierPolicy.normalizedID(from: id) == id {
                catalogID = id
            } else {
                return nil
            }
        }
    }

    func activity(from history: YAWFViewingHistory, privacy: PlaybackTrackingAuthority) -> [String: Activity] {
        guard canEdit, history.authority == authority else { return [:] }
        var byTitle: [ActivityKey: [YAWFViewingHistory.Entry]] = [:]
        for entry in history.entries {
            guard let type = entry.type, let key = ActivityKey(entry.id.media, type: type) else { continue }
            byTitle[key, default: []].append(entry)
        }
        var result: [String: Activity] = [:]
        for row in entries {
            guard let preview = row.preview, let key = ActivityKey(row.id, type: preview.type),
                  let ledger = byTitle[key],
                  let latest = Self.latestActivity(ledger, for: preview) else { continue }
            if latest.completed {
                result[row.id] = .watched(latest.coordinate)
            } else if latest.canChooseResumeSource {
                result[row.id] = .resume(.init(entry: latest, authority: authority, privacyAuthority: privacy))
            }
        }
        return result
    }

    private static func latestActivity(_ ledger: [YAWFViewingHistory.Entry], for preview: MediaPreview)
        -> YAWFViewingHistory.Entry? {
        let candidates: [YAWFViewingHistory.Entry]
        if preview.type == .series {
            guard let tmdb = MetadataProviderIdentifierPolicy.tmdbID(from: preview.id) ?? preview.tmdbId else { return nil }
            let valid = ledger.filter { $0.guideEpisodeID(tmdbID: tmdb) != nil }
            // A visit to a different episode isn't playback. A zero reset
            // for an already played episode still supersedes the old copy.
            let played = Set(valid.filter { $0.position > 0 || $0.completed }.compactMap(\.coordinate))
            candidates = valid.filter { row in row.coordinate.map(played.contains) == true }
        } else {
            candidates = ledger.filter { $0.id.episode == nil }
        }
        guard let latest = candidates.max(by: { $0.watchedAt < $1.watchedAt }) else { return nil }
        let tied = candidates.filter { $0.watchedAt == latest.watchedAt }
        guard tied.allSatisfy({
            $0.coordinate == latest.coordinate && $0.completed == latest.completed
                && $0.position == latest.position && $0.duration == latest.duration
        }) else { return nil }
        // Keep the server's exact checkpoint key (deterministic for equal
        // copies). A matching badge does not author a canonical new row.
        return tied.min {
            if $0.id.media == $1.id.media { return ($0.id.episode ?? "") < ($1.id.episode ?? "") }
            return $0.id.media < $1.id.media
        }
    }

    static func catalogID(_ preview: MediaPreview) -> String? {
        guard preview.episodeId == nil else { return nil }
        let storedTMDB = MetadataProviderIdentifierPolicy.tmdbID(from: preview.id)
        if let storedTMDB, let metadataTMDB = preview.tmdbId, storedTMDB != metadataTMDB { return nil }
        return IMDbIdentifierPolicy.appScopedID(in: preview.id)
            ?? (storedTMDB ?? preview.tmdbId).flatMap { $0 > 0 ? "tmdb-\($0)" : nil }
    }

    static func isRouteID(_ id: String) -> Bool {
        (1...128).contains(id.utf8.count) && id.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }
}

/// A title verified against this profile's catalog before offering an edit.
struct YAWFWatchlistTitle: Equatable, Sendable {
    enum Membership: Equatable {
        case notSaved, saved(YAWFWatchlist.Entry), unverified
    }

    let selected: MediaPreview
    let title: YAWFWatchlist.Preview
    let list: YAWFWatchlist

    var membership: Membership {
        guard let tmdbID = title.tmdbId, tmdbID > 0 else { return .unverified }
        let matches = list.entries.filter {
            $0.id == title.id || ($0.preview?.type == title.type && $0.preview?.tmdbId == tmdbID)
        }
        if matches.isEmpty { return .notSaved }
        guard matches.count == 1, let row = matches.first, row.id == title.id,
              row.preview?.type == title.type, row.preview?.tmdbId == tmdbID else { return .unverified }
        return .saved(row)
    }

    var edit: YAWFWatchlist.Edit? {
        guard list.canEdit else { return nil }
        switch membership {
        case .notSaved: return .add(selected)
        case .saved(let entry): return .remove(entry)
        case .unverified: return nil
        }
    }

    func identifies(_ other: YAWFWatchlist.Preview) -> Bool {
        title.id == other.id && title.type == other.type && title.tmdbId == other.tmdbId
    }
}

enum YAWFWatchlistError: LocalizedError, Equatable {
    case changed, unavailable, unsupportedTitle, unconfirmed

    var errorDescription: String? {
        switch self {
        case .changed: "The server profile or this saved entry changed. Reload before trying again."
        case .unavailable: "Couldn’t read this profile’s Watchlist. Check the saved YAWF connection and retry."
        case .unsupportedTitle: "Couldn’t verify the same title on this server. Nothing was added."
        case .unconfirmed: "Couldn’t confirm the server change. Reload before trying again. Your on-device list is unchanged."
        }
    }
}
