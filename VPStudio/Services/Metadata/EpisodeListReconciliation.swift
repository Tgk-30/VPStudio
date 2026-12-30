import Foundation

/// Two catalogs can list the same season with different lengths, most often
/// while it airs. The primary list keeps its rows, identities and order; the
/// other catalog may only add released episodes the primary does not list.
enum EpisodeListReconciliation {
    /// How long a non-empty primary list waits for the other catalog. The
    /// title page repeats the comparison after its rows are on screen.
    static let listLatencyBudget: Duration = .seconds(1)

    private static let maximumEpisode = 10_000
    /// The catalogs date a premiere by different regions.
    private static let dateTolerance = 3

    static func adding(
        _ candidates: [Episode], to primary: [Episode], season: Int,
        today: ReleaseCalendarDay = .today()
    ) -> [Episode] {
        guard season > 0, let owner = primary.first,
              primary.allSatisfy({ $0.seasonNumber == season && $0.mediaId == owner.mediaId }) else { return primary }
        var offered: [Int: Episode] = [:]
        for row in candidates where row.seasonNumber == season && (1...maximumEpisode).contains(row.episodeNumber) {
            if offered[row.episodeNumber] == nil { offered[row.episodeNumber] = row }
        }
        guard numberingAgrees(primary, offered) else { return primary }

        let listed = Set(primary.map(\.episodeNumber))
        var result = primary
        for number in offered.keys.sorted() where !listed.contains(number) {
            guard var row = offered[number], let aired = day(row.airDate), aired <= today else { continue }
            // The app's own series-scoped identity for a row without an IMDb
            // episode id. History and downloads find it by season and episode,
            // also after the primary catalog lists the episode itself.
            row.id = "\(owner.mediaId)-\(String(format: "s%02de%02d", season, number))"
            row.mediaId = owner.mediaId
            result.insert(row, at: result.firstIndex { $0.episodeNumber > number } ?? result.endIndex)
        }
        return result
    }

    /// At least one shared episode number is required, and where titles or
    /// dates can be compared most must match. Absolute numbering or another
    /// season order must not be mixed into this list.
    private static func numberingAgrees(_ primary: [Episode], _ offered: [Int: Episode]) -> Bool {
        var shared = 0, agreeing = 0, conflicting = 0
        for row in primary {
            guard let other = offered[row.episodeNumber] else { continue }
            shared += 1
            let titles = comparableTitle(row.title).flatMap { left in comparableTitle(other.title).map { left == $0 } }
            let dates = day(row.airDate).flatMap { left in
                day(other.airDate).map { abs(left.date.timeIntervalSince($0.date)) <= Double(dateTolerance) * 86_400 }
            }
            if titles == true || dates == true { agreeing += 1 } else if titles == false || dates == false { conflicting += 1 }
        }
        return shared > 0 && (conflicting == 0 || agreeing > conflicting)
    }

    private static func comparableTitle(_ title: String?) -> String? {
        guard let title, !MetadataEpisodeDetailPolicy.isPlaceholderTitle(title),
              title.range(of: #"^\s*Episode\s+\d+\s*$"#, options: [.regularExpression, .caseInsensitive]) == nil else { return nil }
        let words = title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .components(separatedBy: CharacterSet.alphanumerics.inverted).joined()
        return words.isEmpty ? nil : words
    }

    static func day(_ value: String?) -> ReleaseCalendarDay? { value.flatMap(ReleaseCalendarDay.init(rawValue:)) }
}

/// A season that is still airing gains rows weekly, so its list must not be
/// kept as long as a finished season's.
enum EpisodeListFreshness {
    static let airingLifetime: TimeInterval = 15 * 60
    /// Covers a mid-season break and a catalog that is a few weeks behind.
    private static let recentDays = 28

    /// True when the newest known date is recent or ahead, or no date is known.
    static func isAiring(_ episodes: [Episode], today: ReleaseCalendarDay = .today()) -> Bool {
        guard !episodes.isEmpty else { return false }
        guard let newest = episodes.compactMap({ EpisodeListReconciliation.day($0.airDate) }).max() else { return true }
        guard let cutoff = today.adding(days: -recentDays) else { return false }
        return newest >= cutoff
    }
}
