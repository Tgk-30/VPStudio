import Foundation

/// Provider dates are civil days, not midnight UTC instants. Keep their exact
/// keys through grouping and use the viewer's local day only for Today.
struct ReleaseCalendarDay: RawRepresentable, Hashable, Comparable, Sendable, Identifiable {
    let rawValue: String
    var id: String { rawValue }
    var year: Int { Int(rawValue.prefix(4))! }
    var month: Int { Int(rawValue.dropFirst(5).prefix(2))! }
    var day: Int { Int(rawValue.suffix(2))! }

    init?(rawValue: String) {
        let bytes = Array(rawValue.utf8)
        guard bytes.count == 10, bytes[4] == 45, bytes[7] == 45,
              bytes.enumerated().allSatisfy({ [4, 7].contains($0.offset) || (48...57).contains($0.element) }),
              let year = Int(rawValue.prefix(4)), (1...9999).contains(year),
              let month = Int(rawValue.dropFirst(5).prefix(2)), (1...12).contains(month),
              let day = Int(rawValue.suffix(2)) else { return nil }
        let leap = year.isMultiple(of: 400) || (year.isMultiple(of: 4) && !year.isMultiple(of: 100))
        let lengths = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        guard (1...lengths[month - 1]).contains(day) else { return nil }
        self.rawValue = rawValue
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    static var gregorianUTC: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    var date: Date {
        Self.gregorianUTC.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    static func today(now: Date = Date(), timeZone: TimeZone = .current) -> Self {
        var calendar = gregorianUTC
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day], from: now)
        return Self(rawValue: String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!))!
    }

    func adding(days: Int) -> Self? {
        guard let result = Self.gregorianUTC.date(byAdding: .day, value: days, to: date) else { return nil }
        let parts = Self.gregorianUTC.dateComponents([.era, .year, .month, .day], from: result)
        guard parts.era == 1 else { return nil }
        return Self(rawValue: String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!))
    }

    func label(template: String, locale: Locale = .current) -> String {
        ReleaseCalendarDayLabels.shared.string(for: date, template: template, locale: locale,
                                               calendar: Self.gregorianUTC)
    }
}

/// Formatters for day labels, one per template and locale. A month grid asks for
/// 42 day labels and 14 weekday names on every pass, and each used to build its
/// own formatter: 8% of the main thread's time when Calendar opened (profile of
/// 2026-12-23, optimised build, simulator).
final class ReleaseCalendarDayLabels: @unchecked Sendable {
    static let shared = ReleaseCalendarDayLabels()

    /// Everything a label depends on besides the day. The locale itself, not its
    /// identifier: the viewer's own date settings are part of it. The calendar carries
    /// its time zone, so a different zone is a different formatter, never a stale one.
    private struct Key: Hashable {
        let template: String
        let locale: Locale
        let calendar: Calendar
    }

    private let lock = NSLock()
    private var formatters: [Key: DateFormatter] = [:]
    private var built = 0

    /// How many formatters have been built (for tests).
    var builtCount: Int { lock.withLock { built } }
    /// How many are held now (for tests).
    var heldCount: Int { lock.withLock { formatters.count } }

    init(notifications: NotificationCenter = .default) {
        // Nothing here reads the system's settings after a formatter is built, so
        // when they change, start again from nothing.
        self.notifications = notifications
        for name in [NSLocale.currentLocaleDidChangeNotification, .NSSystemTimeZoneDidChange, .NSSystemClockDidChange] {
            observers.append(notifications.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                self?.forgetAll()
            })
        }
    }

    deinit { observers.forEach(notifications.removeObserver) }

    private let notifications: NotificationCenter
    private var observers: [NSObjectProtocol] = []

    func forgetAll() { lock.withLock { formatters.removeAll() } }

    func string(for date: Date, template: String, locale: Locale, calendar: Calendar) -> String {
        lock.withLock {
            let key = Key(template: template, locale: locale, calendar: calendar)
            if let known = formatters[key] { return known.string(from: date) }
            let formatter = DateFormatter()
            formatter.locale = locale
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
            formatter.setLocalizedDateFormatFromTemplate(template)
            // A handful of templates and one or two locales in practice; never let it grow without end.
            if formatters.count >= 64 { formatters.removeAll() }
            formatters[key] = formatter
            built += 1
            return formatter.string(from: date)
        }
    }
}

enum ReleaseCalendarPolicy {
    static let maximumConcurrentLookups = 6
    static let recentEpisodeDays = 14

    static func seriesKey(id: String, tmdbId: Int?) -> String {
        tmdbId.flatMap { $0 > 0 ? "tmdb-\($0)" : nil } ?? id
    }

    static func uniqueFollowedSeries(_ followed: [MediaPreview]) -> [MediaPreview] {
        var seen = Set<String>()
        return followed.filter { $0.type == .series && seen.insert(seriesKey(id: $0.id, tmdbId: $0.tmdbId)).inserted }
    }

    static func scheduledSeasonNumbers(in seasons: [Season], today: ReleaseCalendarDay) -> [Int] {
        let byNumber = Dictionary(grouping: seasons.filter { $0.seasonNumber > 0 }, by: \.seasonNumber)
        var dated: [(number: Int, premiere: ReleaseCalendarDay)] = []
        var undated: [Int] = []
        for (number, records) in byNumber {
            let dates = Set(records.compactMap { $0.airDate.flatMap(ReleaseCalendarDay.init(rawValue:)) })
            // A missing duplicate needn't erase a known date; conflicting
            // valid dates have no authority to place the season in time.
            if dates.count == 1, let premiere = dates.first { dated.append((number, premiere)) }
            else { undated.append(number) }
        }
        undated.sort()
        dated.sort { $0.premiere == $1.premiere ? $0.number < $1.number : $0.premiere < $1.premiere }
        let upcoming = dated.filter { $0.premiere > today }
        let aired = dated.filter { $0.premiere <= today }.reversed()
        guard let active = aired.first else {
            guard let next = upcoming.first else { return Array(undated.suffix(2).reversed()) }
            let other = undated.last { $0 < next.number } ?? upcoming.dropFirst().first?.number
                ?? undated.first { $0 > next.number }
            return other.map { [next.number, $0] } ?? [next.number]
        }

        let next = upcoming.first?.number
        let undatedSuccessor = undated.first { number in
            number > active.number && (next.map { number < $0 } ?? true)
        }
        let previous = aired.dropFirst().first?.number ?? undated.last { $0 < active.number }
        let earliest = today.adding(days: -recentEpisodeDays) ?? today

        // Always check the current and closest known upcoming season first.
        // A recent rollover can straddle the boundary, so give the previous
        // season priority for the single extra read over an undated guess.
        var selected = [active.number]
        if let next { selected.append(next) }
        if let undatedSuccessor, next == nil { selected.append(undatedSuccessor) }
        if let previous, active.premiere >= earliest || selected.count == 1 { selected.append(previous) }
        else if let undatedSuccessor, next != nil { selected.append(undatedSuccessor) }
        return selected
    }

    static func countLabel(_ count: Int, noun: String = "release") -> String {
        "\(count) \(noun)\(count == 1 ? "" : "s")"
    }

    static func monthStart(containing day: ReleaseCalendarDay) -> ReleaseCalendarDay {
        ReleaseCalendarDay(rawValue: String(format: "%04d-%02d-01", day.year, day.month))!
    }

    static func monthOffset(_ offset: Int, from day: ReleaseCalendarDay) -> ReleaseCalendarDay? {
        let start = monthStart(containing: day)
        guard let date = ReleaseCalendarDay.gregorianUTC.date(byAdding: .month, value: offset, to: start.date) else { return nil }
        let parts = ReleaseCalendarDay.gregorianUTC.dateComponents([.era, .year, .month], from: date)
        guard parts.era == 1 else { return nil }
        return ReleaseCalendarDay(rawValue: String(format: "%04d-%02d-01", parts.year!, parts.month!))
    }

    static func monthGrid(containing day: ReleaseCalendarDay, firstWeekday: Int = Calendar.current.firstWeekday) -> [ReleaseCalendarDay] {
        let start = monthStart(containing: day)
        let weekday = ReleaseCalendarDay.gregorianUTC.component(.weekday, from: start.date)
        let first = (1...7).contains(firstWeekday) ? firstWeekday : 1
        let leading = (weekday - first + 7) % 7
        let count = ReleaseCalendarDay.gregorianUTC.range(of: .day, in: .month, for: start.date)!.count
        let cells = ((leading + count + 6) / 7) * 7
        return (-leading..<(cells - leading)).compactMap { start.adding(days: $0) }
    }

    static func orderedUnique(_ entries: [ReleaseCalendarEntry]) -> [ReleaseCalendarEntry] {
        var seen = Set<String>()
        return entries.filter { seen.insert($0.id).inserted }.sorted {
            if $0.date != $1.date { return $0.date < $1.date }
            let order = $0.media.title.localizedStandardCompare($1.media.title)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    static func followedSeries(entries: [UserLibraryEntry], items: [String: MediaItem]) -> [MediaPreview] {
        var seen = Set<String>()
        return entries.filter { $0.listType == .watchlist || $0.listType == .favorites }
            .sorted { $0.addedAt == $1.addedAt ? $0.id < $1.id : $0.addedAt > $1.addedAt }
            .compactMap { entry -> MediaPreview? in
                guard let item = items[entry.mediaId], item.type == .series else { return nil }
                let key = seriesKey(id: item.id, tmdbId: item.tmdbId)
                guard seen.insert(key).inserted else { return nil }
                return MediaPreview(id: entry.mediaId, type: .series, title: item.title, year: item.year,
                    posterPath: item.posterPath, backdropPath: item.backdropPath, imdbRating: item.imdbRating, tmdbId: item.tmdbId)
            }
    }
}

struct CalendarMovieRelease: Sendable, Equatable {
    enum Source: String, CaseIterable, Sendable { case nowPlaying = "now_playing", upcoming }
    var media: MediaPreview
    var date: ReleaseCalendarDay
    var source: Source
}

struct ReleaseCalendarEntry: Sendable, Identifiable, Equatable {
    enum Kind: String, CaseIterable, Sendable { case episode, movie }
    var media: MediaPreview
    var date: ReleaseCalendarDay
    var episode: Episode?
    var movieSource: CalendarMovieRelease.Source?
    var kind: Kind { episode == nil ? .movie : .episode }
    var id: String {
        if let episode { return "episode:\(media.id):s\(episode.seasonNumber)e\(episode.episodeNumber):\(date.rawValue)" }
        return "movie:\(media.id):\(date.rawValue)"
    }
    var detail: String {
        if let episode { return episode.displayTitle }
        return movieSource == .upcoming ? "Movie release · Upcoming" : "Movie release · Now playing"
    }
    var detailPreview: MediaPreview {
        var preview = media
        preview.episodeId = episode?.id
        preview.seasonNumber = episode?.seasonNumber
        preview.episodeNumber = episode?.episodeNumber
        return preview
    }
}

/// Retained with a published schedule. Selection and layout changes read
/// day buckets instead of filtering the full provider catalog again.
struct ReleaseCalendarDayIndex {
    struct Month {
        var days: [ReleaseCalendarDay] = []
        var episodeCount = 0
        var movieCount = 0
        var count: Int { episodeCount + movieCount }
    }

    private struct Day {
        let all: [ReleaseCalendarEntry]
        let episodes: [ReleaseCalendarEntry]
        let movies: [ReleaseCalendarEntry]

        init(_ entries: [ReleaseCalendarEntry]) {
            all = entries
            episodes = entries.filter { $0.kind == .episode }
            movies = entries.filter { $0.kind == .movie }
        }

        func entries(_ kind: ReleaseCalendarEntry.Kind?) -> [ReleaseCalendarEntry] {
            switch kind {
            case .episode: episodes
            case .movie: movies
            case nil: all
            }
        }
    }

    private let byDay: [ReleaseCalendarDay: Day]
    private let byMonth: [ReleaseCalendarDay: [ReleaseCalendarDay]]
    private let dates: [ReleaseCalendarDay]
    private let episodeDates: [ReleaseCalendarDay]
    private let movieDates: [ReleaseCalendarDay]

    init(entries: [ReleaseCalendarEntry] = []) {
        let grouped = Dictionary(grouping: entries, by: \.date).mapValues(Day.init)
        let sorted = grouped.keys.sorted()
        byDay = grouped
        dates = sorted
        byMonth = Dictionary(grouping: sorted, by: ReleaseCalendarPolicy.monthStart(containing:))
        episodeDates = sorted.filter { grouped[$0]?.episodes.isEmpty == false }
        movieDates = sorted.filter { grouped[$0]?.movies.isEmpty == false }
    }

    func entries(on day: ReleaseCalendarDay, kind: ReleaseCalendarEntry.Kind?) -> [ReleaseCalendarEntry] {
        byDay[day]?.entries(kind) ?? []
    }

    func month(containing day: ReleaseCalendarDay, kind: ReleaseCalendarEntry.Kind?) -> Month {
        let first = ReleaseCalendarPolicy.monthStart(containing: day)
        var month = Month()
        for date in byMonth[first] ?? [] {
            guard let day = byDay[date] else { continue }
            let episodes = kind == .movie ? 0 : day.episodes.count
            let movies = kind == .episode ? 0 : day.movies.count
            guard episodes + movies > 0 else { continue }
            month.days.append(date)
            month.episodeCount += episodes
            month.movieCount += movies
        }
        return month
    }

    func nextDate(after day: ReleaseCalendarDay, kind: ReleaseCalendarEntry.Kind?) -> ReleaseCalendarDay? {
        let candidates = switch kind {
        case .episode: episodeDates
        case .movie: movieDates
        case nil: dates
        }
        var lower = 0
        var upper = candidates.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if candidates[middle] <= day { lower = middle + 1 }
            else { upper = middle }
        }
        return candidates.indices.contains(lower) ? candidates[lower] : nil
    }
}
