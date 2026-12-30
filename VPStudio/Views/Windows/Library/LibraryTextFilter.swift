import Foundation

struct LibraryBrowseScope: Equatable, Sendable {
    var folderID: String?
    var sort: LibrarySortOption = .dateAddedDesc
    var text = ""
    var historyVisibleCount = 0
    var historyAnchor: LibraryHistoryPolicy.Identity?

    mutating func changeText(to newText: String, isHistory: Bool) {
        if isHistory, LibraryTextFilter.Query(newText, acceptsEpisodeLabels: true)
            != LibraryTextFilter.Query(text, acceptsEpisodeLabels: true) {
            historyVisibleCount = 0
            historyAnchor = nil
        }
        text = newText
    }
}

enum LibraryTextFilter {
    static let maximumQueryLength = 128

    struct Query: Equatable, Sendable {
        enum Term: Equatable, Sendable {
            case word(String)
            case year(Int)
            case identity(TitleSearchQueryPolicy.CatalogIdentity, year: Int?)
            case season(Int)
            case episode(season: Int, number: Int)
        }

        let terms: [Term]
        var isEmpty: Bool { terms.isEmpty }

        init(_ input: String, acceptsEpisodeLabels: Bool = false) {
            var text = String(input.prefix(LibraryTextFilter.maximumQueryLength))
            guard !text.isEmpty else { terms = []; return }
            var qualifiers: [Term] = []
            if acceptsEpisodeLabels, let episode = TitleSearchQueryPolicy.standaloneEpisodeCoordinate(text) {
                terms = [.episode(season: episode.season, number: episode.episode)]
                return
            }
            // Read coordinates before punctuation is stripped. A title list
            // must not silently drop a requested episode or guide season.
            let intent = TitleSearchQueryPolicy.intent(for: text, inferSeasonYear: false)
            if let episode = intent.episode {
                qualifiers.append(.episode(season: episode.season, number: episode.episode))
            } else if let season = intent.requestedSeason {
                qualifiers.append(.season(season))
            }
            if let identity = TitleSearchQueryPolicy.CatalogIdentity(intent) {
                terms = [.identity(identity, year: intent.year)] + qualifiers
                return
            }
            if acceptsEpisodeLabels, !qualifiers.isEmpty {
                text = intent.title
                if let year = intent.year { qualifiers.insert(.year(year), at: 0) }
            } else {
                qualifiers.removeAll()
            }
            var result: [Term] = []
            let tokens = LibraryTextFilter.words(in: text)
            var index = 0
            while index < tokens.count {
                let current = tokens[index]
                if current.hasPrefix("s"), index + 1 < tokens.count,
                   let coordinate = LibraryTextFilter.episode(current + tokens[index + 1]) {
                    result.append(coordinate)
                    index += 2
                    continue
                }
                if let coordinate = LibraryTextFilter.episode(current) {
                    result.append(coordinate)
                } else if current.count == 4, let year = Int(current), (1800...2199).contains(year) {
                    result.append(.year(year))
                } else {
                    result.append(.word(current))
                }
                index += 1
            }
            terms = result + qualifiers
        }

        enum Match: Equatable {
            case displayed
            case original(String)
        }

        func matches(_ preview: MediaPreview, additionalTitles: [String] = [], downloadName: String? = nil,
                     coversEpisode: ((Int, Int) -> Bool)? = nil) -> Bool {
            match(preview, additionalTitles: additionalTitles, downloadName: downloadName, coversEpisode: coversEpisode) != nil
        }

        func match(_ preview: MediaPreview, additionalTitles: [String] = [], downloadName: String? = nil,
                   coversEpisode: ((Int, Int) -> Bool)? = nil) -> Match? {
            if isEmpty { return .displayed }
            var item = preview
            let original = item.catalogOriginalTitle
            item.catalogOriginalTitle = nil
            if case .identity(let reference, let year) = terms.first {
                guard matches(terms.dropFirst(), titles: [], year: nil, season: item.seasonNumber,
                              episode: item.episodeNumber, coversEpisode: coversEpisode) else { return nil }
                // A download can carry its release year in the file name.
                // An episode name containing that number is not evidence.
                if item.year == nil, let year, let downloadName,
                   LibraryTextFilter.words(in: downloadName).contains(String(year)) { item.year = year }
                if reference.matches(item, year: year, allowsUndatedName: true) { return .displayed }
                guard let original else { return nil }
                item.title = original
                return reference.matches(item, year: year, allowsUndatedName: true) ? .original(original) : nil
            }
            var titles = [item.title] + additionalTitles
            if let downloadName { titles.append(downloadName) }
            if matches(titles: titles, year: item.year, season: item.seasonNumber, episode: item.episodeNumber,
                       coversEpisode: coversEpisode) { return .displayed }
            // Do not splice a partial local name and a partial original name
            // into a title that never existed in either language.
            guard let original else { return nil }
            titles[0] = original
            return matches(titles: titles, year: item.year, season: item.seasonNumber, episode: item.episodeNumber,
                           coversEpisode: coversEpisode) ? .original(original) : nil
        }

        func matches(titles: [String], year: Int?, season: Int? = nil, episode: Int? = nil,
                     coversEpisode: ((Int, Int) -> Bool)? = nil) -> Bool {
            matches(terms[...], titles: titles, year: year, season: season, episode: episode, coversEpisode: coversEpisode)
        }

        private func matches(_ filters: ArraySlice<Term>, titles: [String], year: Int?, season: Int?, episode: Int?,
                             coversEpisode: ((Int, Int) -> Bool)?) -> Bool {
            let termsInTitles = titles.flatMap(LibraryTextFilter.words(in:))
            return filters.allSatisfy { term in
                switch term {
                case .word(let word): termsInTitles.contains { $0.contains(word) }
                case .year(let sought): year == sought || termsInTitles.contains(String(sought))
                case .identity: false // Requires a typed catalog row, not just a string.
                case .season(let sought): season == sought
                case .episode(let soughtSeason, let soughtEpisode):
                    (season == soughtSeason && episode == soughtEpisode)
                        || coversEpisode?(soughtSeason, soughtEpisode) == true
                }
            }
        }
    }

    private static func words(in input: String) -> [String] {
        let folded = input.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                                   locale: Locale(identifier: "en_US_POSIX"))
        let withoutApostrophes = folded.replacingOccurrences(of: "’", with: "").replacingOccurrences(of: "'", with: "")
        return withoutApostrophes.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }

    private static func episode(_ token: String) -> Query.Term? {
        guard token.hasPrefix("s"),
              let separator = token.firstIndex(of: "e"),
              let season = Int(token[token.index(after: token.startIndex)..<separator]), season >= 0,
              let episode = Int(token[token.index(after: separator)...]), episode >= 0 else { return nil }
        return .episode(season: season, number: episode)
    }

    struct SavedMatches: Sendable {
        var entries: [UserLibraryEntry] = []
        var originalTitles: [String: String] = [:]
    }

    static func savedMatches(_ entries: [UserLibraryEntry], metadata: [String: MediaItem], query: Query) -> SavedMatches {
        guard !query.isEmpty else { return SavedMatches(entries: entries) }
        var result = SavedMatches()
        for entry in entries {
            guard !Task.isCancelled else { return SavedMatches() }
            guard let item = metadata[entry.mediaId] else { continue }
            let preview = MediaPreview(id: item.id, type: item.type, title: item.title, year: item.year,
                                       tmdbId: item.tmdbId, catalogOriginalTitle: item.catalogOriginalTitle)
            guard let match = query.match(preview) else { continue }
            result.entries.append(entry)
            if case .original(let title) = match { result.originalTitles[entry.id] = title }
        }
        return result
    }

    static func entries(_ entries: [UserLibraryEntry], metadata: [String: MediaItem], query: Query) -> [UserLibraryEntry] {
        savedMatches(entries, metadata: metadata, query: query).entries
    }

    static func history(_ rows: [LibraryHistoryPolicy.Row], query: Query) -> [LibraryHistoryPolicy.Row] {
        guard !query.isEmpty else { return rows }
        return rows.filter { row in
            guard !Task.isCancelled else { return false }
            return matchesHistory(row, query: query)
        }
    }

    static func matchesHistory(_ row: LibraryHistoryPolicy.Row, query: Query) -> Bool {
        guard !query.isEmpty else { return true }
        let extras = [row.history.title == row.preview.title ? nil : row.history.title, row.cachedEpisode?.title]
        return query.matches(row.preview, additionalTitles: extras.compactMap { $0 })
    }
}
