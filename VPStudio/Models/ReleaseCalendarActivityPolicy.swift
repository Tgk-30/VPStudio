import Foundation

enum ReleaseCalendarActivityPolicy {
    static func timestamp(_ raw: String?) -> Date? {
        guard let raw, let seconds = Double(raw), seconds.isFinite, seconds > 0 else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    static func newEpisodeCount(entries: [ReleaseCalendarEntry], lastSeenAt: Date?, now: Date,
                                timeZone: TimeZone = .current) -> Int {
        guard let lastSeenAt, lastSeenAt.timeIntervalSince1970.isFinite, lastSeenAt.timeIntervalSince1970 > 0,
              now.timeIntervalSince1970.isFinite, lastSeenAt <= now else { return 0 }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var seen = Set<String>()
        for entry in entries {
            guard entry.media.type == .series, let episode = entry.episode,
                  episode.seasonNumber > 0, episode.episodeNumber > 0,
                  let date = calendar.date(from: DateComponents(year: entry.date.year, month: entry.date.month, day: entry.date.day)) else { continue }
            let parts = calendar.dateComponents([.year, .month, .day], from: date)
            guard parts.year == entry.date.year, parts.month == entry.date.month, parts.day == entry.date.day,
                  date > lastSeenAt, date <= now else { continue }
            let mediaKey = entry.media.tmdbId.flatMap { $0 > 0 ? "tmdb-\($0)" : nil } ?? entry.media.id
            seen.insert("\(mediaKey):s\(episode.seasonNumber)e\(episode.episodeNumber)")
        }
        return seen.count
    }
}
