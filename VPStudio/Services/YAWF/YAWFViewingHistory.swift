import Foundation

/// The live server catalog, not a cached preview, confirms these aliases
/// describe the same movie or series.
struct YAWFDetailResumeCatalog: Equatable, Sendable {
    let type: MediaType
    let tmdbID: Int
    let imdbID: String?

    init?(verified: YAWFWatchlist.Preview) {
        guard let tmdb = verified.tmdbId, tmdb > 0 else { return nil }
        let imdb = IMDbIdentifierPolicy.normalizedID(from: verified.id)
        guard verified.id == imdb || verified.id == "tmdb-\(tmdb)" else { return nil }
        type = verified.type
        tmdbID = tmdb
        imdbID = imdb
    }

    var mediaIDs: [String] {
        ["tmdb-\(tmdbID)", "\(type.rawValue)-tmdb-\(tmdbID)"] + (imdbID.map { [$0] } ?? [])
    }

    func stillIdentifies(_ title: YAWFCatalogProvider.Title) -> Bool {
        title.type == type && title.tmdbId == tmdbID && (imdbID == nil || title.id == imdbID)
    }
}

enum YAWFDetailResumeRead: Equatable, Sendable {
    case hidden, restricted, none, watchedMovie
    case watchedEpisode(YAWFExactSearchResume)
    case saved(YAWFExactSearchResume)
}

/// A committed, exact match from the server catalog, not a name-based join to history.
struct YAWFExactSearchResumeTarget: Equatable, Sendable {
    let key: YAWFViewingHistory.Entry.Key
    let desktopKey: YAWFViewingHistory.Entry.Key
    let type: MediaType
    let tmdbID: Int
    let detailCatalog: YAWFDetailResumeCatalog?

    var selectsLastPlayedEpisode: Bool { type == .series && key.episode == nil }
    var lookupKeys: [YAWFViewingHistory.Entry.Key] {
        (detailCatalog?.mediaIDs ?? [desktopKey.media, key.media]).map { .init(media: $0, episode: key.episode) }
    }

    init?(spotlight: MediaPreview, query: String) {
        guard TitleSearchQueryPolicy.exactPresentationMatcher(for: query)(spotlight),
              let tmdb = spotlight.tmdbId, tmdb > 0,
              spotlight.id == "\(spotlight.type.rawValue)-tmdb-\(tmdb)" else { return nil }
        let coordinate = TitleSearchQueryPolicy.intent(for: query).episode
        switch spotlight.type {
        case .movie:
            guard coordinate == nil else { return nil }
            key = .init(media: spotlight.id, episode: nil)
        case .series:
            guard coordinate.map({ (0...200).contains($0.season) }) ?? true else { return nil }
            key = .init(media: spotlight.id,
                episode: coordinate.map { "\(tmdb)-s\($0.season)e\($0.episode)" })
        }
        desktopKey = .init(media: "tmdb-\(tmdb)", episode: key.episode)
        type = spotlight.type
        tmdbID = tmdb
        detailCatalog = nil
    }

    init(verified catalog: YAWFDetailResumeCatalog, episodeID: String? = nil) {
        type = catalog.type
        tmdbID = catalog.tmdbID
        key = .init(media: "\(type.rawValue)-tmdb-\(tmdbID)", episode: episodeID)
        desktopKey = .init(media: "tmdb-\(tmdbID)", episode: episodeID)
        detailCatalog = catalog
    }

    init?(homeSeries entry: YAWFViewingHistory.Entry) {
        guard entry.type == .series, let key = entry.homeTMDBMediaID,
              let tmdb = MetadataProviderIdentifierPolicy.tmdbID(from: key) else { return nil }
        self.key = .init(media: key, episode: nil)
        desktopKey = .init(media: "tmdb-\(tmdb)", episode: nil)
        type = .series
        tmdbID = tmdb
        detailCatalog = nil
    }

    func savedEpisodeDestination(spotlight: MediaPreview, entry: YAWFViewingHistory.Entry) -> MediaPreview? {
        guard spotlight.id == key.media, spotlight.type == type, spotlight.tmdbId == tmdbID,
              let coordinate = verifiedCoordinate(for: entry) else { return nil }
        var destination = spotlight
        destination.episodeId = entry.guideEpisodeID(tmdbID: tmdbID)
        destination.seasonNumber = coordinate.season
        destination.episodeNumber = coordinate.episode
        return destination
    }

    func nextEpisodeDestination(spotlight: MediaPreview, episode: Episode) -> MediaPreview? {
        guard selectsLastPlayedEpisode, spotlight.id == key.media, spotlight.type == .series,
              spotlight.tmdbId == tmdbID, episode.mediaId == desktopKey.media,
              episode.id == "\(tmdbID)-s\(episode.seasonNumber)e\(episode.episodeNumber)" else { return nil }
        var destination = spotlight
        destination.episodeId = episode.id
        destination.seasonNumber = episode.seasonNumber
        destination.episodeNumber = episode.episodeNumber
        destination.episodeTitle = episode.title
        destination.episodeStillPath = episode.stillPath
        return destination
    }

    func latestPosition(in entries: [YAWFViewingHistory.Entry], includeCompleted: Bool = false,
                        includeQueued: Bool = false)
        -> YAWFViewingHistory.Entry? {
        guard selectsLastPlayedEpisode else {
            guard let result = preferredCopy(of: entries.filter { !$0.queuedNext }),
                  result.canChooseResumeSource || (includeCompleted && result.completed) else { return nil }
            return result
        }

        // A Details view with no playback is not a newer episode. But a
        // completed or reset copy of a previously played episode is
        // authoritative; don't replace it with a different unfinished one.
        let episodes = Dictionary(grouping: entries.filter { $0.id.episode != nil }) {
            $0.guideEpisodeID(tmdbID: tmdbID) ?? $0.id.episode
        }
        var latestDate: Date?
        var selection: YAWFViewingHistory.Entry?
        for group in episodes.values {
            let copies = YAWFViewingHistory.continuationCopies(group, includeQueued: includeQueued)
            guard copies.contains(where: { $0.position > 0 || $0.completed || $0.queuedNext }),
                  let date = copies.map(\.watchedAt).max() else { continue }
            if latestDate == date {
                // Two different episodes with the same latest timestamp
                // don't prove which one should be opened.
                selection = nil
            } else if latestDate.map({ date > $0 }) ?? true {
                latestDate = date
                selection = preferredCopy(of: copies)
            }
        }
        guard let selection, verifiedCoordinate(for: selection) != nil else { return nil }
        return selection
    }

    func verifiedCoordinate(for entry: YAWFViewingHistory.Entry) -> EpisodePlaybackCoordinate? {
        guard type == .series, entry.type == .series,
              key.media == entry.id.media || desktopKey.media == entry.id.media || detailCatalog?.imdbID == entry.id.media,
              let value = entry.coordinate, (0...200).contains(value.season),
              let display = entry.guideEpisodeID(tmdbID: tmdbID),
              key.episode == nil || key.episode == display else { return nil }
        return value
    }

    private func preferredCopy(of entries: [YAWFViewingHistory.Entry]) -> YAWFViewingHistory.Entry? {
        YAWFViewingHistory.orderedCopies(entries).first
    }
}

struct YAWFPlayerGuideProgress: Equatable, Sendable {
    enum Status: Equatable, Sendable {
        case watched
        case stoppedAt(String)

        var label: String {
            switch self {
            case .watched: "Watched"
            case .stoppedAt(let label): label
            }
        }
    }

    struct Mark: Equatable, Sendable {
        let status: Status
        let fraction: Double?
    }

    private let catalog: YAWFDetailResumeCatalog
    private let marks: [String: Mark]

    init(catalog: YAWFDetailResumeCatalog, entries: [YAWFViewingHistory.Entry]) {
        self.catalog = catalog
        let title = YAWFExactSearchResumeTarget(verified: catalog)
        let byEpisode = Dictionary(grouping: entries.compactMap { entry in
            title.verifiedCoordinate(for: entry) == nil ? nil : entry
        }, by: { $0.guideEpisodeID(tmdbID: catalog.tmdbID) })
        var marks: [String: Mark] = [:]
        for (id, copies) in byEpisode {
            guard let id, let latest = YAWFExactSearchResumeTarget(verified: catalog, episodeID: id)
                .latestPosition(in: copies, includeCompleted: true) else { continue }
            // A rewatch can supersede a completion under another catalog ID.
            // Never borrow the older copy's runtime for its progress bar.
            marks[id] = Mark(status: latest.completed ? .watched : .stoppedAt(latest.status),
                             fraction: latest.progressFraction)
        }
        self.marks = marks
    }

    func mark(for episode: Episode) -> Mark? {
        guard episode.mediaId == "tmdb-\(catalog.tmdbID)",
              episode.id == "\(catalog.tmdbID)-s\(episode.seasonNumber)e\(episode.episodeNumber)" else { return nil }
        return marks[episode.id]
    }

    func status(for episode: Episode) -> Status? { mark(for: episode)?.status }
}

struct YAWFExactSearchResume: Equatable, Sendable {
    let entry: YAWFViewingHistory.Entry
    let authority: YAWFHistoryAuthority
    let privacyAuthority: PlaybackTrackingAuthority
    let detailCatalog: YAWFDetailResumeCatalog?

    init(entry: YAWFViewingHistory.Entry, authority: YAWFHistoryAuthority, privacyAuthority: PlaybackTrackingAuthority,
         detailCatalog: YAWFDetailResumeCatalog? = nil) {
        self.entry = entry
        self.authority = authority
        self.privacyAuthority = privacyAuthority
        self.detailCatalog = detailCatalog
    }
}

/// The server profile's shelf must never be merged into device watch history.
struct YAWFHomeContinueWatching: Equatable, Sendable {
    enum FeaturedPosition: Equatable, Sendable {
        case resume(YAWFExactSearchResume)
        case queued(YAWFExactSearchResume)
        case finished(YAWFExactSearchResume)
        case chooseEpisode
    }

    struct Card: Equatable, Sendable {
        let selection: YAWFExactSearchResume
        let preview: MediaPreview

        var episodeGuidePreview: MediaPreview? {
            let entry = selection.entry
            // Resume can resolve other history IDs on the server. Navigation
            // must start with a verified catalog title and exact episode.
            guard entry.type == .series, let id = entry.homeTMDBMediaID,
                  let tmdbID = MetadataProviderIdentifierPolicy.tmdbID(from: id),
                  let coordinate = entry.coordinate, (0...200).contains(coordinate.season),
                  entry.alternateCatalogCheckpointKey != nil,
                  preview.id == id, preview.type == .series, preview.episodeId == entry.guideEpisodeID(tmdbID: tmdbID),
                  preview.seasonNumber == coordinate.season, preview.episodeNumber == coordinate.episode else { return nil }
            var destination = preview
            destination.tmdbId = tmdbID
            return destination
        }
    }

    struct NextCandidate: Equatable, Sendable {
        let completion: YAWFExactSearchResume
        let target: YAWFExactSearchResumeTarget

        func destination(for episode: Episode) -> MediaPreview? {
            var series = completion.entry.homePreview
            series.tmdbId = target.tmdbID
            return target.nextEpisodeDestination(spotlight: series, episode: episode)
        }
    }

    private struct CardIdentity: Hashable {
        let type: MediaType
        let media: String
        let episode: String?
    }

    static let displayLimit = 8
    let profileName: String
    let cards: [Card]
    let nextCandidate: NextCandidate?
    private let playedEpisodes: Set<CardIdentity>
    private let featuredPositions: [String: FeaturedPosition]
    var selections: [YAWFExactSearchResume] { cards.map(\.selection) }

    func featuredPosition(for title: MediaPreview) -> FeaturedPosition? {
        guard let id = title.tmdbId, id > 0, title.id == "\(title.type.rawValue)-tmdb-\(id)",
              title.episodeId == nil, title.seasonNumber == nil, title.episodeNumber == nil else { return nil }
        return featuredPositions[title.id]
    }

    func retainedNextEpisode(_ next: YAWFHomeNextEpisode?) -> YAWFHomeNextEpisode? {
        // A refreshed ledger can reveal an older checkpoint for the proposed
        // successor even when that episode no longer owns the series card.
        guard let next, next.belongs(to: nextCandidate),
              !playedEpisodes.contains(.init(type: .series, media: next.preview.id.lowercased(),
                                             episode: next.preview.episodeId))
        else { return nil }
        return next
    }

    private func insertionIndex(for next: YAWFHomeNextEpisode?) -> Int? {
        guard let completion = nextCandidate?.completion, retainedNextEpisode(next) != nil else { return nil }
        let index = cards.prefix { $0.selection.entry.watchedAt >= completion.entry.watchedAt }.count
        return index < Self.displayLimit ? index : nil
    }

    func presentedCards(with next: YAWFHomeNextEpisode?) -> [Card] {
        guard insertionIndex(for: next) != nil else { return cards }
        return Array(cards.prefix(Self.displayLimit - 1))
    }

    func presentedPreviews(with next: YAWFHomeNextEpisode?) -> [MediaPreview] {
        var previews = cards.map(\.preview)
        if let next, let index = insertionIndex(for: next) {
            previews.insert(next.preview, at: index)
        }
        return Array(previews.prefix(Self.displayLimit))
    }

    func episodeGuidePreview(for selection: YAWFExactSearchResume, next: YAWFHomeNextEpisode?) -> MediaPreview? {
        presentedCards(with: next).first { $0.selection == selection }?.episodeGuidePreview
    }

    init(history: YAWFViewingHistory, privacyAuthority: PlaybackTrackingAuthority, audience: YAWFDiscoveryAudience) {
        profileName = history.identity.displayName
        // Merge the Mac's bare catalog key and the app's type-scoped key only
        // when the catalog, media type and exact episode all agree.
        let ledger = Dictionary(grouping: history.entries.compactMap { entry -> (CardIdentity, YAWFViewingHistory.Entry)? in
            guard let type = entry.type, audience == .full || type == .movie else { return nil }
            let media = entry.homeTMDBMediaID ?? entry.id.media.lowercased()
            return (.init(type: type, media: media, episode: entry.homeEpisodeID), entry)
        }, by: { $0.0 }).mapValues { YAWFViewingHistory.continuationCopies($0.map(\.1), includeQueued: true) }
        // One current episode per series, scoped to this profile. Visiting a
        // detail page at zero is not playback. A later completion or reset
        // supersedes old bookmarks without deleting them from History.
        var latestEpisode: [String: Date] = [:]
        var played = Set<CardIdentity>()
        for (identity, copies) in ledger where identity.type == .series && identity.episode != nil {
            let hasProgress = copies.contains { $0.position > 0 || $0.completed }
            guard hasProgress || copies.contains(where: \.queuedNext),
                  let date = copies.map(\.watchedAt).max() else { continue }
            if hasProgress { played.insert(identity) }
            latestEpisode[identity.media] = max(latestEpisode[identity.media] ?? .distantPast, date)
        }
        playedEpisodes = played
        let eligible = ledger.values.compactMap { copies -> Card? in
            let ordered = YAWFViewingHistory.orderedCopies(copies)
            guard let latest = ordered.first, latest.canChooseResumeSource || latest.queuedNext else { return nil }
            var preview = latest.homePreview
            if latest.homeTMDBMediaID != nil {
                // Keep previously supplied, validated artwork for the same
                // title and episode when a newer checkpoint has no image.
                // Never attach an older raw record to the card's Resume.
                let aliases = ordered.dropFirst()
                preview.backdropPath = preview.backdropPath ?? aliases.lazy.compactMap(\.backdropPath).first
                preview.posterPath = preview.posterPath ?? aliases.lazy.compactMap(\.posterPath).first
            }
            return .init(selection: .init(entry: latest, authority: history.authority, privacyAuthority: privacyAuthority),
                         preview: preview)
        }
        let ordered = eligible.sorted {
            let a = $0.selection.entry.watchedAt, b = $1.selection.entry.watchedAt
            return a != b ? a > b : $0.preview.continueWatchingRowID < $1.preview.continueWatchingRowID
        }

        // Featured needs the latest played episode, not the first unfinished
        // card. Use the same profile read before the shelf's eight-card cut.
        var positions: [String: FeaturedPosition] = [:]
        for card in eligible where card.preview.type == .movie && card.selection.entry.alternateCatalogCheckpointKey != nil {
            positions[card.preview.id] = .resume(card.selection)
        }
        var candidates: [NextCandidate] = []
        if audience == .full {
            let series = Dictionary(grouping: history.entries.filter { $0.type == .series }, by: \.homeTMDBMediaID)
            for (key, entries) in series {
                guard let key, let first = entries.first, let target = YAWFExactSearchResumeTarget(homeSeries: first),
                      entries.contains(where: { $0.position > 0 || $0.completed || $0.queuedNext }) else { continue }
                // A tie, reset or malformed latest episode must not resurrect
                // an older Resume or send Play back to season one.
                positions[key] = .chooseEpisode
                guard let latest = target.latestPosition(in: entries, includeQueued: true) else { continue }
                let selection = YAWFExactSearchResume(entry: latest, authority: history.authority, privacyAuthority: privacyAuthority)
                if latest.completed {
                    positions[key] = .finished(selection)
                    if let coordinate = latest.coordinate, coordinate.season > 0 {
                        candidates.append(.init(completion: selection, target: target))
                    }
                } else if latest.queuedNext {
                    positions[key] = .queued(selection)
                } else if latest.canChooseResumeSource {
                    positions[key] = .resume(selection)
                }
            }
        }
        var seenSeries = Set<String>()
        cards = Array(ordered.filter { card in
            guard card.preview.type == .series else { return true }
            let key = card.preview.id.lowercased()
            guard latestEpisode[key] == card.selection.entry.watchedAt else { return false }
            if let position = positions[key] {
                let expected: FeaturedPosition = card.selection.entry.queuedNext ? .queued(card.selection) : .resume(card.selection)
                guard position == expected else { return false }
            }
            return seenSeries.insert(key).inserted
        }.prefix(Self.displayLimit))
        featuredPositions = positions
        // Still check only one guide on Home, never one per banner.
        nextCandidate = candidates.max {
            let a = $0.completion.entry, b = $1.completion.entry
            return a.watchedAt != b.watchedAt ? a.watchedAt < b.watchedAt : $0.target.tmdbID > $1.target.tmdbID
        }
    }
}

/// Profile-scoped server history is not a local WatchHistory record.
struct YAWFViewingHistory: Equatable, Sendable {
    static let limit = 100
    static let perTitleLimit = 5_000

    struct Payload: Decodable {
        struct Item: Decodable {
            struct Preview: Decodable {
                let title: String?
                let type: MediaType?
                let year: Int?
                let posterPath: String?
                let backdropPath: String?

                private enum CodingKeys: String, CodingKey { case title, type, year, posterPath, backdropPath }

                init(from decoder: any Decoder) throws {
                    // Server history predates the typed catalog; the preview
                    // is optional display metadata, not a checkpoint identity.
                    let fields = try? decoder.container(keyedBy: CodingKeys.self)
                    title = try? fields?.decode(String.self, forKey: .title)
                    type = try? fields?.decode(MediaType.self, forKey: .type)
                    year = try? fields?.decode(Int.self, forKey: .year)
                    posterPath = try? fields?.decode(String.self, forKey: .posterPath)
                    backdropPath = try? fields?.decode(String.self, forKey: .backdropPath)
                }
            }

            let mediaId: String
            let episodeId: String?
            let progressSeconds: Double
            let durationSeconds: Double?
            let completed: Bool
            var queuedNext: Bool? = nil
            let lastWatched: String
            let preview: Preview?
        }

        let items: [Item]
    }

    enum Filter: String, CaseIterable, Identifiable {
        case all = "All"
        case inProgress = "In Progress"
        case watched = "Watched"

        var id: Self { self }

        fileprivate func includes(_ entry: Entry) -> Bool {
            switch self {
            case .all: true
            case .inProgress: !entry.completed && entry.position > 0
            case .watched: entry.completed
            }
        }
    }

    struct Entry: Equatable, Identifiable, Sendable {
        struct Key: Hashable, Sendable {
            let media: String
            let episode: String?

            // Mac stores s2e4 under the raw catalog media key. Native saves
            // 42-s2e4, including under old raw keys. Never strip a foreign
            // prefix, infer the series from its name or create a new key.
            func desktopVariant(tmdbID: Int) -> Self? {
                guard media == "tmdb-\(tmdbID)" || IMDbIdentifierPolicy.normalizedID(from: media) == media,
                      let episode, let coordinate = EpisodePlaybackCoordinate(episodeID: episode),
                      coordinate.season <= 200 else { return nil }
                let suffix = "s\(coordinate.season)e\(coordinate.episode)"
                guard episode == "\(tmdbID)-\(suffix)" else { return nil }
                return Self(media: media, episode: suffix)
            }
        }

        let id: Key
        let title: String
        let type: MediaType?
        let year: Int?
        let coordinate: EpisodePlaybackCoordinate?
        let watchedAt: Date
        let position: Double
        let duration: Double?
        let completed: Bool
        var queuedNext = false
        var posterPath: String? = nil
        var backdropPath: String? = nil

        fileprivate var homeTMDBMediaID: String? {
            let media = id.media.lowercased()
            guard let type, let tmdb = MetadataProviderIdentifierPolicy.tmdbID(from: media),
                  media == "tmdb-\(tmdb)" || media == "\(type.rawValue)-tmdb-\(tmdb)" else { return nil }
            return "\(type.rawValue)-tmdb-\(tmdb)"
        }

        /// For presentation and verified guide lookups only. Server reads,
        /// revision checks and saves always use the exact original id.
        func guideEpisodeID(tmdbID: Int) -> String? {
            guard type == .series, tmdbID > 0, let coordinate, coordinate.season <= 200,
                  id.media == "tmdb-\(tmdbID)" || id.media == "series-tmdb-\(tmdbID)"
                    || IMDbIdentifierPolicy.normalizedID(from: id.media) == id.media else { return nil }
            let display = "\(tmdbID)-s\(coordinate.season)e\(coordinate.episode)"
            let scoped = Key(media: id.media, episode: display)
            guard id == scoped || id == scoped.desktopVariant(tmdbID: tmdbID) else { return nil }
            return display
        }

        fileprivate var homeEpisodeID: String? {
            guard let mediaID = homeTMDBMediaID, let tmdb = MetadataProviderIdentifierPolicy.tmdbID(from: mediaID)
            else { return id.episode }
            return guideEpisodeID(tmdbID: tmdb) ?? id.episode
        }

        var alternateCatalogCheckpointKey: Key? {
            guard let typed = homeTMDBMediaID, let type, let tmdb = MetadataProviderIdentifierPolicy.tmdbID(from: typed)
            else { return nil }
            let bare = "tmdb-\(tmdb)"
            // A series lookup must carry the exact catalog episode. A
            // matching number alone is not evidence of the same title.
            if type == .series {
                guard guideEpisodeID(tmdbID: tmdb) != nil else { return nil }
            } else if id.episode != nil {
                return nil
            }
            return .init(media: id.media.lowercased() == bare ? typed : bare, episode: homeEpisodeID)
        }

        var homePreview: MediaPreview {
            MediaPreview(id: homeTMDBMediaID ?? id.media, type: type ?? .movie, title: title, year: year,
                posterPath: posterPath, backdropPath: backdropPath, episodeId: homeEpisodeID,
                seasonNumber: coordinate?.season, episodeNumber: coordinate?.episode)
        }

        var detail: String? {
            if let coordinate { return "S\(coordinate.season) · E\(coordinate.episode)" }
            if id.episode != nil { return "Episode" }
            let values = [type?.displayName, year.map(String.init)].compactMap { $0 }
            return values.isEmpty ? nil : values.joined(separator: " · ")
        }

        var status: String {
            if completed { return "Watched" }
            if queuedNext { return "Up Next" }
            guard position > 0 else { return "Viewed" }
            return "Stopped at \(Self.clock(position))"
        }

        var progressFraction: Double? {
            guard !completed, let duration, duration > 0, position > 0 else { return nil }
            return min(1, position / duration)
        }

        var canChooseResumeSource: Bool {
            guard !completed, position > 0, duration.map({ $0 > position }) ?? true,
                  let type, Self.routeID(id.media),
                  IMDbIdentifierPolicy.appScopedID(in: id.media) != nil
                    || MetadataProviderIdentifierPolicy.tmdbID(from: id.media) != nil else { return false }
            if type == .movie { return id.episode == nil }
            return id.episode.map(Self.routeID) == true && coordinate != nil
        }

        private static func routeID(_ value: String) -> Bool {
            (1...128).contains(value.utf8.count) && value.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
            }
        }

        private static func clock(_ time: Double) -> String {
            let seconds = Int(time)
            let hours = seconds / 3_600
            let minutes = (seconds / 60) % 60
            let tail = String(format: "%02d", seconds % 60)
            return hours > 0 ? "\(hours):\(String(format: "%02d", minutes)):\(tail)" : "\(minutes):\(tail)"
        }
    }

    let identity: YAWFServerIdentity
    let authority: YAWFHistoryAuthority
    let entries: [Entry]

    init(identity: YAWFServerIdentity, authority: YAWFHistoryAuthority, payload: Payload) throws {
        try identity.validate()
        self.identity = identity
        self.authority = authority
        entries = try Self.validatedEntries(payload.items, limit: Self.limit)
    }

    // Mac can queue a bare key while the typed alias has real progress.
    // A queue is never a seek, reset, or reason to discard a watched mark.
    static func continuationCopies(_ entries: [Entry], includeQueued: Bool) -> [Entry] {
        guard !includeQueued || entries.contains(where: { $0.position > 0 || $0.completed }) else { return entries }
        return entries.filter { !$0.queuedNext }
    }

    // Shelf, banner and activation must choose the same exact key when
    // both clients recorded an identical position at the same time.
    static func orderedCopies(_ entries: [Entry]) -> [Entry] {
        let ordered = entries.sorted {
            if $0.watchedAt != $1.watchedAt { return $0.watchedAt > $1.watchedAt }
            if $0.id.media.hasPrefix("tmdb-") != $1.id.media.hasPrefix("tmdb-") {
                return $0.id.media.hasPrefix("tmdb-")
            }
            if $0.id.media == $1.id.media { return ($0.id.episode ?? "") < ($1.id.episode ?? "") }
            return $0.id.media < $1.id.media
        }
        guard let latest = ordered.first, !ordered.dropFirst().contains(where: {
            $0.watchedAt == latest.watchedAt &&
                ($0.position != latest.position || $0.duration != latest.duration
                 || $0.completed != latest.completed || $0.queuedNext != latest.queuedNext)
        }) else { return [] }
        return ordered
    }

    static func validatedEntries(_ items: [Payload.Item], limit: Int) throws -> [Entry] {
        guard items.count <= limit else { throw YAWFStreamError.invalidResponse }
        var seen = Set<Entry.Key>()
        return try items.map { row in
            try YAWFServerReportPolicy.text(row.mediaId, maximum: 256)
            if let episode = row.episodeId {
                try YAWFServerReportPolicy.text(episode, maximum: 256)
            }
            // Keep formatting and progress calculations within finite, safe
            // bounds without confusing a missing duration with zero progress.
            let maximumSeconds = 31_536_000.0
            let key = Entry.Key(media: row.mediaId, episode: row.episodeId)
            guard seen.insert(key).inserted, let date = YAWFServerReportPolicy.date(row.lastWatched),
                  (0...maximumSeconds).contains(row.progressSeconds),
                  row.durationSeconds.map({ (0...maximumSeconds).contains($0) }) ?? true else {
                throw YAWFStreamError.invalidResponse
            }
            let year = row.preview?.year.flatMap { (1800...2199).contains($0) ? $0 : nil }
            let coordinate = row.episodeId.flatMap(EpisodePlaybackCoordinate.init(episodeID:))
            let conflictsWithMovie = row.preview?.type == .movie && row.episodeId?.hasPrefix("s") == true
            var entry = Entry(id: key, title: Self.title(row.preview?.title),
                         type: row.episodeId == nil ? row.preview?.type : .series, year: year,
                         coordinate: conflictsWithMovie ? nil : coordinate,
                         watchedAt: date, position: row.progressSeconds, duration: row.durationSeconds,
                         completed: row.completed,
                         posterPath: Self.artwork(row.preview?.posterPath, size: "w342"),
                         backdropPath: Self.artwork(row.preview?.backdropPath, size: "w1280"))
            if row.queuedNext == true, row.preview?.type != .movie, !row.completed,
               row.progressSeconds == 0, row.durationSeconds == nil,
               let coordinate, (1...200).contains(coordinate.season), coordinate.episode > 0,
               entry.alternateCatalogCheckpointKey != nil {
                entry.queuedNext = true
            }
            return entry
        }
    }

    private static func title(_ value: String?) -> String {
        do {
            try YAWFServerReportPolicy.text(value, maximum: 512)
            return value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Title unavailable"
        } catch {
            return "Title unavailable"
        }
    }

    private static func artwork(_ value: String?, size: String) -> String? {
        guard let value, value.utf8.count <= 2_048 else { return nil }
        return MediaArtworkURLPolicy.url(for: value, legacyTMDBSizePath: size)?.absoluteString
    }

    func matching(_ search: String, filter: Filter) -> [Entry] {
        let query = LibraryTextFilter.Query(search, acceptsEpisodeLabels: true)
        return entries.filter { filter.includes($0) && (query.isEmpty || query.matches($0.homePreview)) }
    }
}
