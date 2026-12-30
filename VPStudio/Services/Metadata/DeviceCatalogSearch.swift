import Foundation
import GRDB

struct DeviceCatalogQuery: Hashable, Sendable {
    var text: String
    var type: MediaType?

    var titleIntent: TitleSearchQueryPolicy.Intent {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if TitleSearchQueryPolicy.looksLikeTitleLink(trimmed) {
            // Truncating a URL before the episode path can turn an exact
            // episode into a title-only request.
            return TitleSearchQueryPolicy.intent(for: trimmed)
        }
        return TitleSearchQueryPolicy.intent(for: String(text.prefix(DeviceCatalogSearch.maximumQueryLength)))
    }
}

struct DeviceCatalogCursor: Equatable, Sendable {
    let score: Int
    let title: String
    let id: String
}

struct DeviceCatalogPage: Sendable {
    let titles: [MediaItem]
    let next: DeviceCatalogCursor?
    var originalTitleMatchIDs: Set<String> = []
}

struct DeviceCatalogSearch: Sendable {
    let database: DatabaseManager
    static let maximumQueryLength = 180
    static let pageSize = 30

    func search(_ query: DeviceCatalogQuery, after cursor: DeviceCatalogCursor? = nil) async throws -> DeviceCatalogPage {
        let intent = query.titleIntent
        let raw = intent.title
        let phrase = Self.normalize(raw)
        if !raw.isEmpty, phrase.isEmpty { return .init(titles: [], next: nil) }
        if intent.requestsSeriesGuide, query.type == .movie { return .init(titles: [], next: nil) }
        let identity = TitleSearchQueryPolicy.exactIdentityMatcher(for: intent)
        if identity == nil, TitleSearchQueryPolicy.looksLikeTitleLink(raw) { return .init(titles: [], next: nil) }
        let match = TitleMatch(phrase)
        let type = intent.searchType(respecting: query.type)?.rawValue
        try Task.checkCancellation()
        let page = try await database.readSnapshot { db in
            let function = DatabaseFunction("vp_device_title_score", argumentCount: 6, pure: true) { values in
                guard let title = String.fromDatabaseValue(values[0]) else { return 0 }
                if let identity {
                    guard let id = String.fromDatabaseValue(values[1]),
                          let kind = String.fromDatabaseValue(values[2]).flatMap(MediaType.init(rawValue:)) else { return 0 }
                    let tmdbID = Int.fromDatabaseValue(values[5])
                    var candidate = MediaPreview(id: id, type: kind, title: title, year: Int.fromDatabaseValue(values[3]),
                                                 posterPath: nil, backdropPath: nil, imdbRating: nil, tmdbId: tmdbID)
                    if identity(candidate) { return 14 }
                    // Known aliases may need the approved original name when
                    // the saved row uses a localized display title. Reuse the
                    // same identity checks; an IMDb mismatch still cannot win.
                    candidate.catalogOriginalTitle = MediaItem.decodedCatalogOriginalTitle(
                        String.fromDatabaseValue(values[4]), tmdbID: tmdbID)
                    return candidate.catalogOriginalTitle != nil && identity(candidate) ? 13 : 0
                }
                let display = match.score(Self.normalize(title))
                guard display < 7,
                      let original = MediaItem.decodedCatalogOriginalTitle(String.fromDatabaseValue(values[4]),
                        tmdbID: Int.fromDatabaseValue(values[5])) else { return display * 2 }
                // Keep title quality first, then prefer the displayed title
                // on a tie. Odd scores identify rows won by the original name
                // with no additional lookup or unstable pagination key.
                let alternate = match.score(Self.normalize(original))
                return max(display * 2, alternate * 2 - 1)
            }
            if !phrase.isEmpty { db.add(function: function) }
            defer { if !phrase.isEmpty { db.remove(function: function) } }

            var arguments = StatementArguments()
            let typeFilter: String
            if let type {
                typeFilter = "type = ?"
                arguments += [type]
            } else {
                typeFilter = "type IN ('movie', 'series')"
            }
            var yearFilter = ""
            if let year = intent.year {
                yearFilter = " AND year = ?"
                arguments += [year]
            }
            let score = phrase.isEmpty ? "2" : "vp_device_title_score(title, id, type, year, catalogOriginalTitle, tmdbId)"
            var seek = ""
            if let cursor {
                seek = """
                    AND (r.score < ? OR (r.score = ? AND
                        (r.title COLLATE NOCASE > ? OR (r.title COLLATE NOCASE = ? AND r.id > ?))))
                    """
                arguments += [cursor.score, cursor.score, cursor.title, cursor.title, cursor.id]
            }
            arguments += [Self.pageSize + 1]

            // Rank lightweight keys before joining the requested page's payload.
            // Collapse only explicit, type-scoped TMDb identities, never a title
            // string (which could join remakes, films and series incorrectly).
            let rows = try Row.fetchAll(db, sql: """
                WITH scored AS MATERIALIZED (
                    SELECT id, title, type, tmdbId, lastFetched, \(score) AS score
                    FROM media_cache WHERE \(typeFilter)\(yearFilter)
                ), ranked AS (
                    SELECT id, title, score, ROW_NUMBER() OVER (
                        PARTITION BY type, CASE WHEN tmdbId > 0 THEN 'tmdb:' || tmdbId ELSE 'row:' || id END
                        ORDER BY score DESC, lastFetched DESC, id ASC
                    ) AS choice
                    FROM scored WHERE score > 0
                ), page AS (
                    SELECT r.id, r.title, r.score FROM ranked r WHERE r.choice = 1 \(seek)
                    ORDER BY r.score DESC, r.title COLLATE NOCASE ASC, r.id ASC LIMIT ?
                )
                SELECT m.*, p.score FROM page p JOIN media_cache m ON m.id = p.id
                ORDER BY p.score DESC, p.title COLLATE NOCASE ASC, p.id ASC
                """, arguments: arguments)
            let visible = rows.prefix(Self.pageSize)
            let titles = try visible.map { try MediaItem(row: $0) }
            let originalTitleMatchIDs = Set(zip(visible, titles).compactMap { row, title -> String? in
                let score: Int = row["score"]
                return score.isMultiple(of: 2) ? nil : title.id
            })
            let next: DeviceCatalogCursor?
            if rows.count > Self.pageSize, let last = titles.last {
                next = .init(score: rows[Self.pageSize - 1]["score"], title: last.title, id: last.id)
            } else {
                next = nil
            }
            return DeviceCatalogPage(titles: titles, next: next, originalTitleMatchIDs: originalTitleMatchIDs)
        }
        try Task.checkCancellation()
        return page
    }

    private static func normalize(_ string: String) -> String {
        let folded = string.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                                    locale: Locale(identifier: "en_US_POSIX"))
        return folded.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
    }

    private struct TitleMatch: Sendable {
        private struct Term: Sendable {
            let word: String
            let boundedWord: String
            let singular: String?
            let boundedSingular: String?

            init(_ word: String) {
                self.word = word
                boundedWord = " " + word + " "
                singular = word.count >= 4 && word.hasSuffix("s") && !word.hasSuffix("ss") && !word.hasSuffix("us")
                    ? String(word.dropLast()) : nil
                boundedSingular = singular.map { " " + $0 + " " }
            }

            func mayMatch(in title: String) -> Bool {
                title.contains(word) || singular.map { title.contains($0) } == true
            }

            func matchesWord(in title: String) -> Bool {
                title.contains(boundedWord) || matchesSingular(in: title)
            }

            func matchesSingular(in title: String) -> Bool {
                boundedSingular.map { title.contains($0) } ?? false
            }
        }

        private let phrase: String
        private let leadingPhrase: String
        private let boundedPhrase: String
        private let terms: [Term]

        init(_ phrase: String) {
            self.phrase = phrase
            leadingPhrase = phrase + " "
            boundedPhrase = " " + leadingPhrase
            terms = phrase.split(separator: " ").map { Term(String($0)) }
        }

        func score(_ title: String) -> Int {
            if title == phrase { return 7 }
            if title.hasPrefix(leadingPhrase) { return 6 }
            // SQLite calls this for each eligible row, even on later pages.
            // Don't construct boundary strings for titles with a missing term.
            guard terms.allSatisfy({ $0.mayMatch(in: title) }) else { return 0 }
            let boundedTitle = " " + title + " "
            if boundedTitle.contains(boundedPhrase) { return 5 }
            if terms.allSatisfy({ $0.matchesWord(in: boundedTitle) }) { return 4 }

            // Keep unfinished text and scripts that commonly omit spaces
            // searchable without ranking a word-internal match as a phrase.
            if title.hasPrefix(phrase) { return 3 }
            if title.contains(phrase) { return 2 }
            return terms.allSatisfy { title.contains($0.word) || $0.matchesSingular(in: boundedTitle) } ? 1 : 0
        }
    }
}
