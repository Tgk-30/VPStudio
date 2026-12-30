import Foundation
import GRDB
import Observation

struct UserTasteProfile: Codable, Sendable, Identifiable, Equatable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "user_taste_profiles"

    var id: String
    var likedGenres: [String]
    var dislikedGenres: [String]
    var preferredDecades: [String]
    var preferredLanguages: [String]
    var eventCount: Int
    var updatedAt: Date

    enum Columns: String, ColumnExpression {
        case id, likedGenres, dislikedGenres, preferredDecades
        case preferredLanguages, eventCount, updatedAt
    }

    func encode(to container: inout PersistenceContainer) {
        container[Columns.id] = id
        container[Columns.likedGenres] = try? JSONEncoder().encode(likedGenres)
        container[Columns.dislikedGenres] = try? JSONEncoder().encode(dislikedGenres)
        container[Columns.preferredDecades] = try? JSONEncoder().encode(preferredDecades)
        container[Columns.preferredLanguages] = try? JSONEncoder().encode(preferredLanguages)
        container[Columns.eventCount] = eventCount
        container[Columns.updatedAt] = updatedAt
    }

    init(row: Row) throws {
        id = row[Columns.id]
        if let data = row[Columns.likedGenres] as Data? {
            likedGenres = (try? JSONDecoder().decode([String].self, from: data)) ?? []
        } else { likedGenres = [] }
        if let data = row[Columns.dislikedGenres] as Data? {
            dislikedGenres = (try? JSONDecoder().decode([String].self, from: data)) ?? []
        } else { dislikedGenres = [] }
        if let data = row[Columns.preferredDecades] as Data? {
            preferredDecades = (try? JSONDecoder().decode([String].self, from: data)) ?? []
        } else { preferredDecades = [] }
        if let data = row[Columns.preferredLanguages] as Data? {
            preferredLanguages = (try? JSONDecoder().decode([String].self, from: data)) ?? []
        } else { preferredLanguages = [] }
        eventCount = row[Columns.eventCount]
        updatedAt = row[Columns.updatedAt]
    }

    init(
        id: String = "default",
        likedGenres: [String] = [],
        dislikedGenres: [String] = [],
        preferredDecades: [String] = [],
        preferredLanguages: [String] = [],
        eventCount: Int = 0,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.likedGenres = likedGenres
        self.dislikedGenres = dislikedGenres
        self.preferredDecades = preferredDecades
        self.preferredLanguages = preferredLanguages
        self.eventCount = eventCount
        self.updatedAt = updatedAt
    }
}

struct TasteEvent: Codable, Sendable, Identifiable, Equatable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "taste_events"

    var id: String
    var userId: String
    var mediaId: String?
    var episodeId: String?
    var eventType: EventType
    var signalStrength: Double
    var watchedState: WatchedState?
    var feedbackScale: FeedbackScaleMode?
    var feedbackValue: Double?
    var source: FeedbackSource?
    var metadata: [String: String]
    var createdAt: Date

    enum EventType: String, Codable, Sendable {
        case watched, rated, added, removed, searched, browsed, skipped
    }

    enum WatchedState: String, Codable, Sendable {
        case watching, completed, dropped, planToWatch = "plan_to_watch"
    }

    enum FeedbackSource: String, Codable, Sendable {
        case manual, automatic, ai
    }

    enum Columns: String, ColumnExpression {
        case id, userId, mediaId, episodeId, eventType, signalStrength
        case watchedState, feedbackScale, feedbackValue, source, metadata, createdAt
    }

    func encode(to container: inout PersistenceContainer) {
        container[Columns.id] = id
        container[Columns.userId] = userId
        container[Columns.mediaId] = mediaId
        container[Columns.episodeId] = episodeId
        container[Columns.eventType] = eventType.rawValue
        container[Columns.signalStrength] = signalStrength
        container[Columns.watchedState] = watchedState?.rawValue
        container[Columns.feedbackScale] = feedbackScale?.rawValue
        container[Columns.feedbackValue] = feedbackValue
        container[Columns.source] = source?.rawValue
        container[Columns.metadata] = try? JSONEncoder().encode(metadata)
        container[Columns.createdAt] = createdAt
    }

    init(row: Row) throws {
        id = row[Columns.id]
        userId = row[Columns.userId]
        mediaId = row[Columns.mediaId]
        episodeId = row[Columns.episodeId]
        let eventRaw: String = row[Columns.eventType]
        eventType = EventType(rawValue: eventRaw) ?? .browsed
        signalStrength = row[Columns.signalStrength]
        let wsRaw: String? = row[Columns.watchedState]
        watchedState = wsRaw.flatMap(WatchedState.init(rawValue:))
        let fsRaw: String? = row[Columns.feedbackScale]
        if let fsRaw {
            feedbackScale = FeedbackScaleMode.fromStoredValue(fsRaw)
        } else {
            feedbackScale = nil
        }
        feedbackValue = row[Columns.feedbackValue]
        let srcRaw: String? = row[Columns.source]
        source = srcRaw.flatMap(FeedbackSource.init(rawValue:))
        if let data = row[Columns.metadata] as Data? {
            metadata = (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
        } else { metadata = [:] }
        createdAt = row[Columns.createdAt]
    }

    init(
        id: String = UUID().uuidString,
        userId: String = "default",
        mediaId: String? = nil,
        episodeId: String? = nil,
        eventType: EventType,
        signalStrength: Double = 1.0,
        watchedState: WatchedState? = nil,
        feedbackScale: FeedbackScaleMode? = nil,
        feedbackValue: Double? = nil,
        source: FeedbackSource? = nil,
        metadata: [String: String] = [:],
        createdAt: Date = Date()
    ) {
        self.id = id
        self.userId = userId
        self.mediaId = mediaId
        self.episodeId = episodeId
        self.eventType = eventType
        self.signalStrength = signalStrength
        self.watchedState = watchedState
        self.feedbackScale = feedbackScale
        self.feedbackValue = feedbackValue
        self.source = source
        self.metadata = metadata
        self.createdAt = createdAt
    }
}

enum TasteEventSyncTombstone {
    static let metadataKey = "sync_tombstone"
    static let watchlist = "watchlist"
    static let rating = "rating"

    static func matches(_ event: TasteEvent, collection: String) -> Bool {
        event.eventType == .removed && event.metadata[metadataKey] == collection
    }
}

enum TasteRatingExpectation: Sendable {
    case unconditional
    case matchingEvent(String?)
}

enum TasteRatingWriteError: LocalizedError {
    case savedRatingChanged

    var errorDescription: String? {
        "Your saved rating changed while this sheet was open. Reload the rating before saving."
    }
}

enum TasteRatingLookupPolicy {
    struct Alias: FetchableRecord, TableRecord, Sendable {
        static let databaseTableName = MediaItem.databaseTableName
        static let databaseSelection: [any SQLSelectable] = [
            MediaItem.Columns.id, MediaItem.Columns.type, MediaItem.Columns.tmdbId
        ]

        let id: String
        let type: MediaType
        let tmdbId: Int?

        init(_ item: MediaItem) {
            id = item.id
            type = item.type
            tmdbId = item.tmdbId
        }

        init(row: Row) {
            id = row[MediaItem.Columns.id]
            type = MediaType(rawValue: row[MediaItem.Columns.type]) ?? .movie
            tmdbId = row[MediaItem.Columns.tmdbId]
        }
    }

    static func lookup(from events: [TasteEvent]) -> [String: TasteEvent] {
        var ratingsByKey: [String: TasteEvent] = [:]
        for event in events where event.eventType == .rated {
            guard let mediaId = normalizedLookupKey(event.mediaId) else { continue }
            let keys = lookupKeys(for: mediaId)
            for key in keys {
                if shouldReplace(existing: ratingsByKey[key], with: event) {
                    ratingsByKey[key] = event
                }
            }
        }
        return ratingsByKey
    }

    static func lookup(from events: [TasteEvent], mediaItems: [MediaItem]) -> [String: TasteEvent] {
        lookup(from: events, aliases: mediaItems.map(Alias.init))
    }

    static func lookup(from events: [TasteEvent], aliases: [Alias]) -> [String: TasteEvent] {
        var ratingsByKey = lookup(from: events)
        guard !ratingsByKey.isEmpty else { return ratingsByKey }
        let ratedIDs = Set(events.compactMap { $0.eventType == .rated ? normalizedLookupKey($0.mediaId) : nil })
        let ratedTMDBIDs = Set(ratedIDs.compactMap { MetadataProviderIdentifierPolicy.tmdbID(from: $0) })
        let ratedIMDbIDs = Set(ratedIDs.compactMap { IMDbIdentifierPolicy.appScopedID(in: $0) })
        var mediaItemsByID: [String: Alias] = [:]
        var mediaItemsByTMDBID: [Int: [Alias]] = [:]
        var mediaItemsByIMDbID: [String: [Alias]] = [:]
        for item in aliases {
            if ratedIDs.contains(item.id) { mediaItemsByID[item.id] = item }
            if let id = item.tmdbId, ratedTMDBIDs.contains(id) { mediaItemsByTMDBID[id, default: []].append(item) }
            if !ratedIMDbIDs.isEmpty, let id = IMDbIdentifierPolicy.appScopedID(in: item.id), ratedIMDbIDs.contains(id) {
                mediaItemsByIMDbID[id, default: []].append(item)
            }
        }
        for event in events where event.eventType == .rated {
            guard let mediaId = normalizedLookupKey(event.mediaId) else { continue }
            var aliasItems: [Alias] = []
            if let item = mediaItemsByID[mediaId] {
                aliasItems.append(item)
            }
            if let tmdbId = MetadataProviderIdentifierPolicy.tmdbID(from: mediaId) {
                aliasItems.append(
                    contentsOf: (mediaItemsByTMDBID[tmdbId] ?? [])
                        .filter { aliasExpansionIsCompatible(mediaId: mediaId, item: $0) }
                )
            }
            if let imdbID = IMDbIdentifierPolicy.appScopedID(in: mediaId) {
                aliasItems.append(
                    contentsOf: (mediaItemsByIMDbID[imdbID] ?? [])
                        .filter { aliasExpansionIsCompatible(mediaId: mediaId, item: $0) }
                )
            }

            var seenItemIDs = Set<String>()
            for item in aliasItems where seenItemIDs.insert(item.id).inserted {
                let keys = lookupKeys(
                    mediaId: mediaId,
                    type: item.type,
                    tmdbId: item.tmdbId,
                    resolvedMediaId: item.id
                )
                for key in keys {
                    if shouldReplace(existing: ratingsByKey[key], with: event) {
                        ratingsByKey[key] = event
                    }
                }
            }
        }
        return ratingsByKey
    }

    static func lookupKeys(for mediaId: String) -> Set<String> {
        guard let normalizedMediaId = normalizedLookupKey(mediaId) else { return [] }
        var keys = Set([normalizedMediaId])

        if let imdbID = IMDbIdentifierPolicy.appScopedID(in: normalizedMediaId) {
            keys.formUnion(untypedIMDbKeys(imdbID))
            if let declaredType = declaredMediaType(from: normalizedMediaId) {
                keys.formUnion(typedIMDbKeys(imdbID, type: declaredType))
            } else {
                for type in MediaType.allCases {
                    keys.formUnion(typedIMDbKeys(imdbID, type: type))
                }
            }
        }

        if let tmdbID = MetadataProviderIdentifierPolicy.tmdbID(from: normalizedMediaId) {
            if let declaredType = declaredTMDBMediaType(from: normalizedMediaId) {
                keys.insert("\(declaredType.rawValue)-tmdb-\(tmdbID)")
            } else {
                keys.formUnion([
                    "tmdb-\(tmdbID)",
                    "movie-tmdb-\(tmdbID)",
                    "series-tmdb-\(tmdbID)",
                ])
            }
        }

        return keys
    }

    static func lookupKeys(
        mediaId: String?,
        type: MediaType?,
        tmdbId: Int?,
        resolvedMediaId: String? = nil
    ) -> Set<String> {
        var keys = Set<String>()
        for id in [mediaId, resolvedMediaId] {
            guard let id else { continue }
            keys.formUnion(lookupKeys(for: id, constrainedTo: type))
        }
        if let tmdbId {
            keys.insert("tmdb-\(tmdbId)")
            if let type {
                keys.insert("\(type.rawValue)-tmdb-\(tmdbId)")
            } else {
                keys.formUnion([
                    "movie-tmdb-\(tmdbId)",
                    "series-tmdb-\(tmdbId)",
                ])
            }
        }
        return keys
    }

    static func rating(
        in ratingsByKey: [String: TasteEvent],
        mediaId: String?,
        type: MediaType?,
        tmdbId: Int?,
        resolvedMediaId: String? = nil
    ) -> TasteEvent? {
        var best: TasteEvent?
        for key in lookupKeys(mediaId: mediaId, type: type, tmdbId: tmdbId, resolvedMediaId: resolvedMediaId) {
            guard let event = ratingsByKey[key] else { continue }
            guard ratingEvent(event, isCompatibleWith: type) else { continue }
            if shouldReplace(existing: best, with: event) {
                best = event
            }
        }
        return best
    }

    private static func normalizedLookupKey(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func lookupKeys(for mediaId: String, constrainedTo type: MediaType?) -> Set<String> {
        guard let normalizedMediaId = normalizedLookupKey(mediaId) else { return [] }

        if let tmdbID = MetadataProviderIdentifierPolicy.tmdbID(from: normalizedMediaId) {
            var keys = Set<String>()
            let declaredType = declaredTMDBMediaType(from: normalizedMediaId)
            if declaredType == nil || declaredType == type || type == nil {
                keys.insert(normalizedMediaId)
            }

            keys.insert("tmdb-\(tmdbID)")
            if let type {
                keys.insert("\(type.rawValue)-tmdb-\(tmdbID)")
            } else if let declaredType {
                keys.insert("\(declaredType.rawValue)-tmdb-\(tmdbID)")
            } else {
                keys.formUnion([
                    "movie-tmdb-\(tmdbID)",
                    "series-tmdb-\(tmdbID)",
                ])
            }
            return keys
        }

        if let imdbID = IMDbIdentifierPolicy.appScopedID(in: normalizedMediaId) {
            guard let type else { return lookupKeys(for: normalizedMediaId) }
            let declaredType = declaredMediaType(from: normalizedMediaId)
            guard declaredType == nil || declaredType == type else { return [] }
            var keys = Set([normalizedMediaId])
            keys.formUnion(untypedIMDbKeys(imdbID))
            keys.formUnion(typedIMDbKeys(imdbID, type: type))
            return keys
        }

        return lookupKeys(for: normalizedMediaId)
    }

    private static func untypedIMDbKeys(_ imdbID: String) -> Set<String> {
        [
            imdbID,
            "imdb-\(imdbID)",
            "omdb-\(imdbID)",
        ]
    }

    private static func typedIMDbKeys(_ imdbID: String, type: MediaType) -> Set<String> {
        [
            "\(type.rawValue)-imdb-\(imdbID)",
            "\(type.rawValue)-omdb-\(imdbID)",
        ]
    }

    private static func aliasExpansionIsCompatible(mediaId: String, item: Alias) -> Bool {
        guard let declaredType = declaredMediaType(from: mediaId) else { return true }
        return declaredType == item.type
    }

    /// Untyped IMDb keys remain readable for ratings written by older builds,
    /// but a typed rating must never cross the movie/series boundary merely
    /// because both records expose the same bare IMDb alias.
    private static func ratingEvent(_ event: TasteEvent, isCompatibleWith requestedType: MediaType?) -> Bool {
        guard let requestedType,
              let mediaId = normalizedLookupKey(event.mediaId),
              let storedType = declaredMediaType(from: mediaId) else {
            return true
        }
        return storedType == requestedType
    }

    private static func declaredMediaType(from mediaId: String) -> MediaType? {
        let normalized = mediaId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for type in MediaType.allCases {
            for provider in ["tmdb", "imdb", "omdb"] where normalized.hasPrefix("\(type.rawValue)-\(provider)-") {
                return type
            }
        }
        return nil
    }

    private static func declaredTMDBMediaType(from mediaId: String) -> MediaType? {
        let normalized = mediaId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for type in MediaType.allCases where normalized.hasPrefix("\(type.rawValue)-tmdb-") {
            return type
        }
        return nil
    }

    private static func shouldReplace(existing: TasteEvent?, with candidate: TasteEvent) -> Bool {
        guard let existing else { return true }
        if candidate.createdAt != existing.createdAt {
            return candidate.createdAt > existing.createdAt
        }
        return candidate.id > existing.id
    }
}

/// Retained with the browser's navigation state, not with an individual window.
/// A refresh failure isn't evidence that the viewer removed all their ratings.
@MainActor
@Observable
final class BrowserTasteRatingStore {
    private(set) var ratings: [String: TasteEvent] = [:]
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var epoch: UInt64 = 0
    @ObservationIgnored private var revision: UInt64 = 0

    @discardableResult
    func request(invalidatePending: Bool = false,
                 load: @escaping @MainActor () async throws -> [String: TasteEvent]) -> Task<Void, Never> {
        if invalidatePending { revision &+= 1 }
        if let worker { return worker }
        let owner = epoch
        let task = Task { [weak self] in
            defer {
                if self?.epoch == owner { self?.worker = nil }
            }
            while !Task.isCancelled, self?.epoch == owner, let requested = self?.revision {
                let next = try? await load()
                guard !Task.isCancelled, let self, self.epoch == owner else { return }
                // A write notification during a read forces a fresh snapshot;
                // don't publish the superseded read even briefly.
                guard requested == self.revision else { continue }
                if let next, next != self.ratings { self.ratings = next }
                return
            }
        }
        worker = task
        return task
    }

    func reset() {
        epoch &+= 1
        worker?.cancel()
        worker = nil
        if !ratings.isEmpty { ratings = [:] }
    }
}

enum FeedbackScaleMode: String, Codable, Sendable, CaseIterable {
    case likeDislike = "like_dislike"
    case oneToTen = "one_to_ten"
    case oneToHundred = "one_to_hundred"
    case zeroToHundred = "zero_to_hundred"

    // Backward compatibility for earlier builds.
    case fiveStar = "five_star"
    case tenPoint = "ten_point"

    static var selectableCases: [Self] {
        [.likeDislike, .oneToTen, .zeroToHundred]
    }

    static func fromStoredValue(_ rawValue: String?) -> Self {
        guard let rawValue, let mode = Self(rawValue: rawValue) else {
            return .likeDislike
        }
        return mode.canonicalMode
    }

    var canonicalMode: Self {
        switch self {
        case .likeDislike, .oneToTen, .oneToHundred, .zeroToHundred:
            return self
        case .fiveStar:
            return .oneToTen
        case .tenPoint:
            return .oneToTen
        }
    }

    /// Upgrade the editor preference, not the interpretation of old events.
    var editorMode: Self { canonicalMode == .oneToHundred ? .zeroToHundred : canonicalMode }

    func projectedValue(_ value: Double, from source: Self) -> Double? {
        guard value.isFinite else { return nil }
        if canonicalMode == source.canonicalMode || (self == .zeroToHundred && source == .oneToHundred) {
            return clamp(source.clamp(value))
        }
        return self.value(fromNormalized: source.normalizedValue(value))
    }

    var displayName: String {
        switch self {
        case .likeDislike:
            return "Like / Dislike"
        case .oneToTen, .fiveStar, .tenPoint:
            return "1-10"
        case .oneToHundred:
            return "1-100"
        case .zeroToHundred:
            return "0–100"
        }
    }

    var minimumValue: Double {
        switch self {
        case .likeDislike, .zeroToHundred:
            return 0
        case .oneToTen, .fiveStar, .tenPoint:
            return 1
        case .oneToHundred:
            return 1
        }
    }

    var maximumValue: Double {
        switch self {
        case .likeDislike:
            return 1
        case .oneToTen, .fiveStar, .tenPoint:
            return 10
        case .oneToHundred, .zeroToHundred:
            return 100
        }
    }

    func clamp(_ value: Double) -> Double {
        min(max(value, minimumValue), maximumValue)
    }

    func normalizedValue(_ value: Double) -> Double {
        let clamped = clamp(value)
        switch self {
        case .likeDislike:
            return clamped >= 0.5 ? 1.0 : 0.0
        case .oneToTen, .fiveStar, .tenPoint:
            return (clamped - 1.0) / 9.0
        case .oneToHundred:
            return (clamped - 1.0) / 99.0
        case .zeroToHundred:
            return clamped / 100.0
        }
    }

    func value(fromNormalized normalized: Double) -> Double {
        let bounded = min(max(normalized, 0.0), 1.0)
        switch self {
        case .likeDislike:
            return bounded >= 0.5 ? 1.0 : 0.0
        case .oneToTen, .fiveStar, .tenPoint:
            return round((bounded * 9.0) + 1.0)
        case .oneToHundred:
            return round((bounded * 99.0) + 1.0)
        case .zeroToHundred:
            return round(bounded * 100)
        }
    }

    func sentiment(for value: Double) -> FeedbackSentiment {
        let normalized = normalizedValue(value)
        if normalized >= 0.6 {
            return .liked
        }
        if normalized <= 0.4 {
            return .disliked
        }
        return .neutral
    }

    func format(_ value: Double) -> String {
        let clamped = clamp(value)
        switch self {
        case .likeDislike:
            return clamped >= 0.5 ? "Liked" : "Disliked"
        case .oneToTen, .fiveStar, .tenPoint:
            return "\(Int(clamped))/10"
        case .oneToHundred, .zeroToHundred:
            return "\(Int(clamped))/100"
        }
    }
}

enum FeedbackSentiment: String, Codable, Sendable {
    case liked
    case disliked
    case neutral
}
