import Foundation

/// Refines a supplied episode inventory. For a single online season, a
/// coordinate in a different season is a suggestion, never a request.
enum PlayerEpisodeFindQuery: Equatable {
    case all
    case number(Int)
    case coordinate(EpisodePlaybackCoordinate)
    case labeledCoordinate(EpisodePlaybackCoordinate, title: String)
    case title([String])

    static let maximumLength = 120

    init(_ raw: String) {
        let text = String(raw.prefix(Self.maximumLength)).trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { self = .all; return }
        if let coordinate = Self.coordinate(in: text) {
            self = .coordinate(coordinate)
            return
        }
        if let separator = text.range(of: #"\s+[-–—]\s+"#, options: .regularExpression),
           let coordinate = Self.coordinate(in: String(text[..<separator.lowerBound])) {
            let title = String(text[separator.upperBound...])
            let normalized = Self.words(title).joined(separator: " ")
            if !normalized.isEmpty, Self.coordinate(in: title) == nil, Self.number(in: title) == nil {
                self = .labeledCoordinate(coordinate, title: normalized)
                return
            }
        }
        let digits = Self.numberDigits(in: text)
        if let number = Self.number(from: digits) {
            self = .number(number)
            return
        }
        let runs = digits.split(whereSeparator: \.isWhitespace)
        if runs.count > 1, runs.allSatisfy({ Self.isASCIIDigits($0) }) {
            // Don't let a split number match the words in a fallback
            // title such as "Episode 204" either.
            self = .title([])
            return
        }
        self = .title(Self.words(text))
    }

    private static func coordinate(in text: String) -> EpisodePlaybackCoordinate? {
        if let coordinate = TitleSearchQueryPolicy.standaloneEpisodeCoordinate(text) { return coordinate }
        // Accept spacing around markers, not within a number. Do not
        // accidentally turn "S0 2 E0 4" into the valid episode "S02E04".
        guard let match = numberForm(text).wholeMatch(of: #/s\s*([0-9]{1,3})\s*e\s*([0-9]{1,5})/#),
              let season = Int(match.1), let episode = Int(match.2) else { return nil }
        return .init(season: season, episode: episode)
    }

    private static func number(in text: String) -> Int? {
        number(from: numberDigits(in: text))
    }

    private static func numberDigits(in text: String) -> String {
        let form = numberForm(text)
        let value: Substring = if form.hasPrefix("episode") { form.dropFirst(7) }
            else if form.hasPrefix("e") { form.dropFirst() } else { form[...] }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func number(from digits: String) -> Int? {
        guard isASCIIDigits(digits),
              let number = Int(digits), number > 0 else { return nil }
        return number
    }

    private static func isASCIIDigits(_ text: some StringProtocol) -> Bool {
        !text.isEmpty && text.utf8.allSatisfy { (48...57).contains($0) }
    }

    private static func numberForm(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    var isActive: Bool { self != .all }

    func suggestedSeason(current: Int?, known: [Season]) -> Season? {
        let coordinate: EpisodePlaybackCoordinate
        switch self {
        case .coordinate(let target), .labeledCoordinate(let target, _): coordinate = target
        default: return nil
        }
        guard coordinate.season != current else { return nil }
        return known.first { $0.seasonNumber == coordinate.season }
    }

    func matching(_ episodes: [Episode]) -> [Episode] {
        guard isActive else { return episodes }
        return episodes.filter(includes)
    }

    func includes(_ episode: Episode) -> Bool {
        switch self {
        case .all: return true
        case .number(let number): return episode.episodeNumber == number
        case .coordinate(let coordinate):
            return episode.seasonNumber == coordinate.season && episode.episodeNumber == coordinate.episode
        case .labeledCoordinate(let coordinate, let title):
            guard episode.seasonNumber == coordinate.season, episode.episodeNumber == coordinate.episode else { return false }
            return Self.words(String((episode.title ?? "").prefix(180))).joined(separator: " ").hasPrefix(title)
        case .title(let terms):
            guard !terms.isEmpty else { return false }
            let normalized = Self.words(String((episode.title ?? "").prefix(180))).joined(separator: " ")
            return terms.allSatisfy { normalized.contains($0) }
        }
    }

    private static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }
}
