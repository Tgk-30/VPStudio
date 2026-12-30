import Foundation
import GRDB

struct LibraryViewingStats: Equatable, Sendable {
    static let entryLimit = 500
    static let ratingLimit = 500
    private static let maximumRuntime: TimeInterval = 7 * 24 * 60 * 60

    struct Activity: Sendable {
        let progress: TimeInterval?
        let duration: TimeInterval?
        let watchedAt: Date?
        let isCompleted: Bool

        var estimatedSeconds: TimeInterval {
            let validDuration = duration.flatMap(Self.validSeconds)
            let validProgress = progress.flatMap(Self.validSeconds) ?? 0
            if isCompleted, let validDuration { return validDuration }
            return min(validProgress, validDuration ?? validProgress)
        }

        private static func validSeconds(_ value: TimeInterval) -> TimeInterval? {
            value > 0 && value <= LibraryViewingStats.maximumRuntime ? value : nil
        }
    }

    struct RatingChange: Sendable {
        let mediaID: String
        let isPositive: Bool
    }

    struct GenreCount: Equatable, Identifiable, Sendable {
        let id: String
        let name: String
        let count: Int
    }

    let entryCount: Int
    let isHistoryLimited: Bool
    let estimatedSeconds: TimeInterval
    let completedCount: Int
    let streakDays: Int
    let watchedToday: Bool
    let activeDays: Int
    let topGenres: [GenreCount]

    var completionRate: Double {
        entryCount > 0 ? Double(completedCount) / Double(entryCount) : 0
    }

    static func readActivity(in db: Database) throws -> [Activity] {
        // A watched edit isn't a viewing session. Filter before LIMIT so a
        // bulk mark doesn't replace real activity or extend a viewing streak.
        try Row.fetchAll(db, sql: """
            SELECT progress, duration, watchedAt, isCompleted
            FROM watch_history
            WHERE isSiblingEpisodeMark IS NULL
            ORDER BY watchedAt DESC, id DESC
            LIMIT ?
            """, arguments: [entryLimit + 1]).map { row in
            Activity(
                progress: Double.fromDatabaseValue(row["progress"]),
                duration: Double.fromDatabaseValue(row["duration"]),
                watchedAt: Date.fromDatabaseValue(row["watchedAt"]),
                isCompleted: Bool.fromDatabaseValue(row["isCompleted"]) ?? false
            )
        }
    }

    // The ordering is significant: rating removals and newer nonpositive
    // ratings must take precedence over old likes for the same title.
    static func readRatingChanges(in db: Database) throws -> [RatingChange] {
        try Row.fetchAll(db, sql: """
            SELECT mediaId, eventType, feedbackScale, feedbackValue, signalStrength
            FROM taste_events
            WHERE userId = ? AND mediaId IS NOT NULL AND trim(mediaId) <> ''
              AND (eventType = ? OR (
                  eventType = ? AND CASE WHEN json_valid(CAST(metadata AS TEXT))
                    THEN json_extract(CAST(metadata AS TEXT), ?) = ? ELSE 0 END
              ))
            ORDER BY createdAt DESC, id DESC
            LIMIT ?
            """, arguments: [
                "default", TasteEvent.EventType.rated.rawValue, TasteEvent.EventType.removed.rawValue,
                "$." + TasteEventSyncTombstone.metadataKey, TasteEventSyncTombstone.rating, ratingLimit,
            ]).compactMap { row in
            guard let id = String.fromDatabaseValue(row["mediaId"])?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !id.isEmpty else { return nil }
            let eventType = String.fromDatabaseValue(row["eventType"])
            let scale = String.fromDatabaseValue(row["feedbackScale"])
            let value = Double.fromDatabaseValue(row["feedbackValue"])
            let signal = Double.fromDatabaseValue(row["signalStrength"])
            let isPositive: Bool
            if eventType != TasteEvent.EventType.rated.rawValue {
                isPositive = false
            } else if let scale, let mode = FeedbackScaleMode(rawValue: scale)?.canonicalMode, let value {
                isPositive = (mode.minimumValue...mode.maximumValue).contains(value) && mode.sentiment(for: value) == .liked
            } else if scale == nil, value == nil, let signal {
                isPositive = (0...1).contains(signal) && FeedbackScaleMode.oneToHundred
                    .sentiment(for: 1 + signal * 99) == .liked
            } else {
                isPositive = false
            }
            return RatingChange(mediaID: id, isPositive: isPositive)
        }
    }

    static func summarize(
        activity: [Activity],
        ratingChanges: [RatingChange],
        mediaByID: [String: MediaItem],
        now: Date,
        calendar: Calendar
    ) -> Self {
        let sample = activity.prefix(entryLimit)
        var estimatedSeconds: TimeInterval = 0
        var completedCount = 0
        var days = Set<Date>()
        for record in sample {
            estimatedSeconds += record.estimatedSeconds
            if record.isCompleted { completedCount += 1 }
            if let date = record.watchedAt, date <= now, date.timeIntervalSinceReferenceDate.isFinite {
                days.insert(calendar.startOfDay(for: date))
            }
        }

        let today = calendar.startOfDay(for: now)
        let watchedToday = days.contains(today)
        var cursor: Date? = watchedToday ? today : calendar.date(byAdding: .day, value: -1, to: today)
        var streakDays = 0
        while let day = cursor, days.contains(day) {
            streakDays += 1
            cursor = calendar.date(byAdding: .day, value: -1, to: day)
        }

        return Self(
            entryCount: sample.count,
            isHistoryLimited: activity.count > sample.count,
            estimatedSeconds: estimatedSeconds,
            completedCount: completedCount,
            streakDays: streakDays,
            watchedToday: watchedToday,
            activeDays: days.count,
            topGenres: topGenres(from: ratingChanges, mediaByID: mediaByID)
        )
    }

    private static func topGenres(
        from ratingChanges: [RatingChange],
        mediaByID: [String: MediaItem]
    ) -> [GenreCount] {
        var seen = Set<String>()
        var counts: [String: GenreCount] = [:]
        for rating in ratingChanges {
            guard let media = mediaByID[rating.mediaID] else { continue }
            // Provider IDs are scoped by type: movie and series TMDB IDs can coincide.
            let key = media.tmdbId.map { "\(media.type.rawValue):tmdb:\($0)" }
                ?? IMDbIdentifierPolicy.appScopedID(in: media.id).map { "\(media.type.rawValue):imdb:\($0)" }
                ?? "\(media.type.rawValue):id:\(media.id)"
            guard seen.insert(key).inserted, rating.isPositive else { continue }

            var titleGenres = Set<String>()
            for genre in media.genres {
                let name = genre.trimmingCharacters(in: .whitespacesAndNewlines)
                let genreKey = name.lowercased()
                guard !genreKey.isEmpty, titleGenres.insert(genreKey).inserted else { continue }
                let previous = counts[genreKey]
                counts[genreKey] = GenreCount(id: genreKey, name: previous?.name ?? name, count: (previous?.count ?? 0) + 1)
            }
        }
        return Array(counts.values.sorted {
            if $0.count != $1.count { return $0.count > $1.count }
            return $0.id < $1.id
        }.prefix(5))
    }
}
