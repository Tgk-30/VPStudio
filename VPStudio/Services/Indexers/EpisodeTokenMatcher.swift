import Foundation

enum EpisodeTokenMatcher {
    struct Context: Equatable, Sendable {
        let season: Int
        let episode: Int
    }

    enum FileClaim: Equatable {
        case standalone, bundle, episodeOnly, unlabeled, conflicts
    }

    /// Explicit episode tokens are discrete. Only a range connector claims
    /// the intervening episodes.
    private struct EpisodeMatch {
        let season: Int
        let firstEpisode: Int
        let claims: [ClosedRange<Int>]

        func covers(episode: Int) -> Bool {
            claims.contains { $0.contains(episode) }
        }

        var isBundle: Bool {
            claims.contains { $0.lowerBound != firstEpisode || $0.upperBound != firstEpisode }
        }
    }

    private struct Pattern {
        let regex: NSRegularExpression?

        init(_ pattern: String) {
            regex = SensitiveURLQueryPolicy.regularExpression(pattern: pattern, options: [.caseInsensitive])
        }
    }

    // Separators between the season and episode blocks vary across release
    // naming (`S01E02`, `S01.E02`, `S01_E02`, `S01-E02`), so accept the common
    // delimiter set rather than whitespace only.
    private static let episodeDigits = EpisodePlaybackCoordinate.episodeDigits
    private static let seasonEpisodePattern = Pattern(
        #"s\s*([0-9]{1,3})[\s._-]*e\s*(\#(episodeDigits))(?![pi]\b)"#
    )
    // A hyphen or "to" is a range, including when written "-E04".
    // A bare E04 is one episode, never the end of an inferred range.
    private static let continuationPattern = Pattern(
        #"[\s._]*(?:(-|to)[\s._-]*e?\s*|e\s*)(\#(episodeDigits))(?![pi])"#
    )
    // Keep the unlabeled 2x04 syntax narrow: 1920x1080 isn't an episode.
    private static let seasonByEpisodePattern = Pattern(#"(?<!\d)(\d{1,2})\s*x\s*(\d{1,3})(?!\d)"#)
    private static let seasonEpisodeWordsPattern = Pattern(
        #"season\D*([0-9]{1,3})(?!\d).{0,20}episode\D*(\#(episodeDigits))(?![pi]\b)"#
    )
    private static let leadingSeasonEpisodeWordsPattern = Pattern(
        #"season[\s.,:_-]*([0-9]{1,3})[\s.,:_-]*episode[\s.,:_-]*(\#(episodeDigits))(?![pi]\b)"#
    )
    private static let episodeOnlyPattern = Pattern(#"(?<![\p{L}\p{N}])ep[\s._-]*(\#(episodeDigits))(?![\p{L}\p{N}])"#)
    private static let chapterEpisodePattern = Pattern(#"\Aepisode\s+(\#(episodeDigits))\z"#)
    private static let chapterScopedPatterns = [
        Pattern(#"\As\s*([0-9]{1,3})[\s._-]*e\s*(\#(episodeDigits))\z"#),
        Pattern(#"\Aseason\s+([0-9]{1,3})\s+episode\s+(\#(episodeDigits))\z"#),
    ]

    /// The largest consecutive-episode span a single multi-episode release file
    /// is allowed to claim, past which the "range end" is treated as a stray
    /// resolution/bitrate token rather than a real episode number.
    private static let maximumMultiEpisodeSpan = 32
    private static let maximumContinuations = 32

    nonisolated static func context(fromQuery query: String) -> Context? {
        context(in: query.lowercased())
    }

    nonisolated static func matches(title: String, season: Int, episode: Int) -> Bool {
        guard let match = episodeMatch(in: title.lowercased()) else { return false }
        return match.season == season && match.covers(episode: episode)
    }

    /// For title-only discovery the episode must start at the verified
    /// title boundary, not appear after the name of a different series.
    nonisolated static func matchesLeadingToken(in suffix: Substring, season: Int, episode: Int) -> Bool {
        guard let match = episodeMatch(in: suffix.lowercased(), options: .anchored) else { return false }
        return match.season == season && match.covers(episode: episode)
    }

    nonisolated static func matchesIfPresent(title: String, season: Int, episode: Int) -> Bool {
        guard let match = episodeMatch(in: title.lowercased()) else { return true }
        return match.season == season && match.covers(episode: episode)
    }

    private nonisolated static func combinedMatch(in fileName: String) -> EpisodeMatch? {
        let basename = (fileName as NSString).lastPathComponent
        guard let match = episodeMatch(in: basename.lowercased()), match.isBundle else { return nil }
        return match
    }

    nonisolated static func isCombinedEpisodeFile(_ fileName: String) -> Bool {
        combinedMatch(in: fileName) != nil
    }

    /// Summarize what's explicitly named by the file, not by its folders.
    /// Contiguous claims can share a range, but missing episodes stay missing.
    nonisolated static func combinedEpisodeLabel(inFileName fileName: String) -> String? {
        guard let match = combinedMatch(in: fileName) else { return nil }
        let sorted = match.claims.sorted { $0.lowerBound < $1.lowerBound }
        var spans: [ClosedRange<Int>] = []
        for claim in sorted {
            if let last = spans.last, claim.lowerBound <= last.upperBound + 1 {
                spans[spans.count - 1] = last.lowerBound...max(last.upperBound, claim.upperBound)
            } else {
                spans.append(claim)
            }
        }
        let labels = spans.prefix(3).map { span in
            span.lowerBound == span.upperBound ? "\(span.lowerBound)" : "\(span.lowerBound)–\(span.upperBound)"
        }.joined(separator: ", ")
        let suffix = spans.count > 3 ? " and more" : ""
        return "Season \(match.season) · Episodes \(labels)\(suffix)"
    }

    nonisolated static func combinedEpisodePlacement(in fileName: String, for target: Context)
        -> (first: Int, following: Int?)? {
        guard let match = combinedMatch(in: fileName),
              match.season == target.season, match.covers(episode: target.episode) else { return nil }
        let following = match.claims.filter { $0.upperBound > target.episode }
            .map { max($0.lowerBound, target.episode + 1) }.min()
        return (match.firstEpisode, following)
    }

    /// A chapter ordinal or an episode mention inside a recap is not a start
    /// marker. Unscoped "Episode N" headers only inherit the file's season.
    nonisolated static func authoredEpisodeHeader(_ title: String, season: Int) -> Int? {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        for pattern in chapterScopedPatterns {
            if let regex = pattern.regex, let (namedSeason, episode) = firstMatch(using: regex, in: title, options: []) {
                return namedSeason == season ? episode : nil
            }
        }
        let range = NSRange(title.startIndex..<title.endIndex, in: title)
        if let match = chapterEpisodePattern.regex?.firstMatch(in: title, range: range),
           let number = Range(match.range(at: 1), in: title) {
            return Int(title[number])
        }
        return nil
    }

    /// A legacy episode-only file name can be a weaker match, but cannot
    /// override a conflicting explicit season/episode claim.
    nonisolated static func fileClaim(
        title: String, season: Int, episode: Int, allowsEpisodeOnly: Bool = true
    ) -> FileClaim {
        let title = title.lowercased()
        if let match = episodeMatch(in: title) {
            guard match.season == season && match.covers(episode: episode) else { return .conflicts }
            return match.isBundle ? .bundle : .standalone
        }
        guard allowsEpisodeOnly else { return .unlabeled }
        let range = NSRange(title.startIndex..<title.endIndex, in: title)
        if let match = episodeOnlyPattern.regex?.firstMatch(in: title, range: range),
           let numberRange = Range(match.range(at: 1), in: title), let number = Int(title[numberRange]) {
            return number == episode ? .episodeOnly : .conflicts
        }
        return .unlabeled
    }

    /// Moving an entire caption timeline needs stronger evidence than
    /// ranking a release. Later explicit tokens must not name another episode.
    nonisolated static func hasStandaloneClockClaim(_ label: String, season: Int, episode: Int) -> Bool {
        guard fileClaim(title: label, season: season, episode: episode, allowsEpisodeOnly: false) == .standalone else { return false }
        let range = NSRange(label.startIndex..<label.endIndex, in: label)
        var found = false
        for pattern in [seasonEpisodePattern, seasonByEpisodePattern, seasonEpisodeWordsPattern] {
            guard let regex = pattern.regex else { return false }
            for match in regex.matches(in: label, range: range) {
                guard let s = Range(match.range(at: 1), in: label), let e = Range(match.range(at: 2), in: label),
                      Int(label[s]) == season, Int(label[e]) == episode else { return false }
                found = true
            }
        }
        return found
    }

    nonisolated private static func context(in normalizedValue: String) -> Context? {
        guard let match = episodeMatch(in: normalizedValue) else { return nil }
        return Context(season: match.season, episode: match.firstEpisode)
    }

    /// Prefer the S/E form, which supports lists and ranges. Other forms
    /// still describe one exact episode.
    nonisolated private static func episodeMatch(in normalizedValue: String,
                                                 options: NSRegularExpression.MatchingOptions = []) -> EpisodeMatch? {
        if let regex = seasonEpisodePattern.regex,
           let match = firstSeasonEpisodeMatch(using: regex, in: normalizedValue, options: options) {
            return match
        }

        let wordsPattern = options.contains(.anchored) ? leadingSeasonEpisodeWordsPattern : seasonEpisodeWordsPattern
        for pattern in [seasonByEpisodePattern, wordsPattern] {
            if let regex = pattern.regex,
               let (season, episode) = firstMatch(using: regex, in: normalizedValue, options: options) {
                return EpisodeMatch(season: season, firstEpisode: episode, claims: [episode...episode])
            }
        }
        return nil
    }

    nonisolated private static func firstSeasonEpisodeMatch(using regex: NSRegularExpression, in value: String,
                                                           options: NSRegularExpression.MatchingOptions) -> EpisodeMatch? {
        let range = NSRange(value.startIndex..<value.endIndex, in: value)
        guard let match = regex.firstMatch(in: value, options: options, range: range),
              match.numberOfRanges >= 3,
              let seasonRange = Range(match.range(at: 1), in: value),
              let episodeRange = Range(match.range(at: 2), in: value),
              let season = Int(value[seasonRange]),
              let firstEpisode = Int(value[episodeRange]) else {
            return nil
        }

        var claims = [firstEpisode...firstEpisode]
        if let continuation = continuationPattern.regex {
            var cursor = episodeRange.upperBound
            for _ in 0..<maximumContinuations {
                let suffix = NSRange(cursor..<value.endIndex, in: value)
                guard let next = continuation.firstMatch(in: value, options: .anchored, range: suffix),
                      let numberRange = Range(next.range(at: 2), in: value),
                      let episode = Int(value[numberRange]) else { break }
                if next.range(at: 1).location == NSNotFound {
                    claims.append(episode...episode)
                } else if let previous = claims.last, episode >= previous.upperBound,
                          episode - previous.lowerBound <= maximumMultiEpisodeSpan {
                    // Preserve the bound across chained ranges; "1-20-40"
                    // cannot use two short hops to make a larger claim.
                    claims[claims.count - 1] = previous.lowerBound...episode
                } else {
                    break // An implausible suffix (e.g. "-720") is not an episode.
                }
                cursor = numberRange.upperBound
            }
        }

        return EpisodeMatch(season: season, firstEpisode: firstEpisode, claims: claims)
    }

    nonisolated private static func firstMatch(using regex: NSRegularExpression, in value: String,
                                               options: NSRegularExpression.MatchingOptions) -> (Int, Int)? {
        let range = NSRange(value.startIndex..<value.endIndex, in: value)
        guard let match = regex.firstMatch(in: value, options: options, range: range),
              match.numberOfRanges >= 3,
              let firstRange = Range(match.range(at: 1), in: value),
              let secondRange = Range(match.range(at: 2), in: value),
              let first = Int(value[firstRange]),
              let second = Int(value[secondRange]) else {
            return nil
        }
        return (first, second)
    }
}
