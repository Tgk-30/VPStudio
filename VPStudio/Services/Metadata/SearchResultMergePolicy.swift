import Foundation

enum SearchResultMergePolicy {
    static func merge(
        primary: MetadataSearchResult,
        secondary: MetadataSearchResult,
        verifiedAliases: [SearchTitleAliasPolicy.Probe] = []
    ) -> MetadataSearchResult {
        guard !secondary.items.isEmpty else { return primary }
        let mergedItems = mergeRows(primary.items, with: secondary.items, verifiedAliases: verifiedAliases)
        let totalResults = primary.items.isEmpty
            ? max(primary.totalResults, secondary.totalResults, mergedItems.count)
            : max(primary.totalResults, mergedItems.count)

        return MetadataSearchResult(
            items: mergedItems,
            page: primary.page,
            totalPages: max(primary.totalPages, primary.items.isEmpty ? secondary.totalPages : primary.totalPages),
            totalResults: totalResults,
            titleSearchSource: primary.titleSearchSource,
            titleSearchCoverageIssue: primary.titleSearchCoverageIssue ?? secondary.titleSearchCoverageIssue,
            mixedTitleContinuation: primary.mixedTitleContinuation
        )
    }

    /// Fills missing approved artwork without replacing a title's identity, sort keys or provenance.
    /// The primary order is preserved, with genuinely new rows at the end.
    static func mergeRows(_ primary: [MediaPreview], with secondary: [MediaPreview],
                          verifiedAliases: [SearchTitleAliasPolicy.Probe] = []) -> [MediaPreview] {
        guard !secondary.isEmpty else { return primary }
        var merged = primary
        var locations: [MediaPreview.ID: Int] = [:]
        locations.reserveCapacity(primary.count + secondary.count)
        for (index, item) in primary.enumerated() where locations[item.id] == nil {
            locations[item.id] = index
        }
        var hiddenAliases: Set<Int> = []
        for alias in verifiedAliases {
            guard primary.indices.contains(alias.primaryIndex), secondary.indices.contains(alias.secondaryIndex),
                  primary[alias.primaryIndex].id == alias.primaryID,
                  secondary[alias.secondaryIndex].id == alias.secondaryID else { continue }
            hiddenAliases.insert(alias.secondaryIndex)
            fillMissingArtwork(of: &merged[alias.primaryIndex], from: secondary[alias.secondaryIndex])
        }
        for (index, item) in secondary.enumerated() where !hiddenAliases.contains(index) {
            if let destination = locations[item.id] {
                guard sameArtworkIdentity(merged[destination], item) else { continue }
                fillMissingArtwork(of: &merged[destination], from: item)
            } else {
                locations[item.id] = merged.count
                merged.append(item)
            }
        }
        return merged
    }

    struct PageArtworkAlias: Sendable {
        let retainedID: MediaPreview.ID
        let alternate: MediaPreview
    }

    struct PageRows {
        let additions: [MediaPreview]
        let newIDs: Set<MediaPreview.ID>
        let retainedArtwork: [MediaPreview]
    }

    /// Keep the first copy's identity/order and pick up better artwork from
    /// its duplicates, including when they arrive in the same provider page.
    static func gatherPageRows(_ items: [MediaPreview], displayedIDs: Set<MediaPreview.ID>) -> PageRows {
        var additions: [MediaPreview] = []
        var locations: [MediaPreview.ID: Int] = [:]
        var alternates: [MediaPreview] = []
        for item in items {
            if displayedIDs.contains(item.id) {
                if item.posterPath != nil || item.backdropPath != nil { alternates.append(item) }
            } else if let index = locations[item.id] {
                if sameArtworkIdentity(additions[index], item) {
                    fillMissingArtwork(of: &additions[index], from: item)
                }
            } else {
                locations[item.id] = additions.count
                additions.append(item)
            }
        }
        return PageRows(additions: additions, newIDs: Set(locations.keys), retainedArtwork: alternates)
    }

    struct PageArtworkPatch: Sendable {
        let rows: [MediaPreview]
        let updatesByID: [MediaPreview.ID: MediaPreview]
    }

    struct DeferredCreditMerge: Sendable {
        let rows: [MediaPreview]
        let additions: [MediaPreview]
        let newIDs: Set<MediaPreview.ID>
        let artworkUpdates: [MediaPreview.ID: MediaPreview]
    }

    @concurrent
    static func verifiedCreditAliases(_ credits: [MediaPreview], retained: [MediaPreview],
                                      using provider: any MetadataProvider) async -> [MediaPreview.ID: MediaPreview.ID] {
        // Filmography results come from TMDB. A single-catalog grid doesn't
        // need to tokenize all of its titles or request external IDs.
        guard credits.contains(where: { $0.id.hasPrefix("movie-tmdb-") || $0.id.hasPrefix("series-tmdb-") }),
              retained.contains(where: { $0.id.hasPrefix("movie-omdb-") || $0.id.hasPrefix("series-omdb-") })
        else { return [:] }
        return await SearchTitleAliasPolicy.continuationAliases(incoming: credits, retained: retained,
                                                               source: .catalog, using: provider)
    }

    @concurrent
    static func preparingDeferredCredits(_ credits: [MediaPreview], retained: [MediaPreview],
                                         displayedIDs: Set<MediaPreview.ID>,
                                         verifiedAliases: [MediaPreview.ID: MediaPreview.ID]) async throws -> DeferredCreditMerge? {
        try Task.checkCancellation()
        var items: [MediaPreview] = []
        var artworkAliases: [PageArtworkAlias] = []
        if verifiedAliases.isEmpty {
            items = credits
        } else {
            // The lookup may have been issued before another page arrived.
            // Recheck the current release and prefer an existing exact ID.
            let targetIDs = Set(verifiedAliases.values)
            var targets: [MediaPreview.ID: MediaPreview] = [:]
            for row in retained where targetIDs.contains(row.id) && targets[row.id] == nil {
                targets[row.id] = row
                if targets.count == targetIDs.count { break }
            }
            for credit in credits {
                if !displayedIDs.contains(credit.id), let targetID = verifiedAliases[credit.id],
                   let target = targets[targetID], SearchTitleAliasPolicy.matchesReleaseForArtwork(target, credit) {
                    if credit.posterPath != nil || credit.backdropPath != nil {
                        artworkAliases.append(.init(retainedID: targetID, alternate: credit))
                    }
                } else {
                    items.append(credit)
                }
            }
        }
        let page = gatherPageRows(items, displayedIDs: displayedIDs)
        let patch = try await fillingPageArtwork(in: retained, from: page.retainedArtwork, verifiedAliases: artworkAliases)
        guard !page.additions.isEmpty || patch != nil else { return nil }
        try Task.checkCancellation()
        return .init(rows: (patch?.rows ?? retained) + page.additions, additions: page.additions,
                     newIDs: page.newIDs, artworkUpdates: patch?.updatesByID ?? [:])
    }

    /// The ordinary page path has no artwork candidates and never scans retained rows.
    /// For overlapping pages, keep the retained scan and copy off the UI actor.
    @concurrent
    static func fillingPageArtwork(in retained: [MediaPreview], from alternates: [MediaPreview],
                                   verifiedAliases: [PageArtworkAlias] = []) async throws -> PageArtworkPatch? {
        guard !alternates.isEmpty || !verifiedAliases.isEmpty else { return nil }
        var candidates = Dictionary(grouping: alternates, by: \.id)
        var aliases = Dictionary(grouping: verifiedAliases, by: \.retainedID)
        var patched: [MediaPreview]?
        var updates: [MediaPreview.ID: MediaPreview] = [:]
        for (index, original) in retained.enumerated() {
            if index.isMultiple(of: 256) { try Task.checkCancellation() }
            let matches = candidates.removeValue(forKey: original.id) ?? []
            let verified = aliases.removeValue(forKey: original.id) ?? []
            guard !matches.isEmpty || !verified.isEmpty else { continue }
            var updated = original
            for alternate in matches where sameArtworkIdentity(original, alternate) {
                fillMissingArtwork(of: &updated, from: alternate)
            }
            for alias in verified where SearchTitleAliasPolicy.matchesReleaseForArtwork(original, alias.alternate) {
                fillMissingArtwork(of: &updated, from: alias.alternate)
            }
            if updated != original {
                if patched == nil { patched = retained }
                patched?[index] = updated
                updates[updated.id] = updated
            }
            if candidates.isEmpty && aliases.isEmpty { break }
        }
        try Task.checkCancellation()
        return patched.map { PageArtworkPatch(rows: $0, updatesByID: updates) }
    }

    private static func sameArtworkIdentity(_ original: MediaPreview, _ alternate: MediaPreview) -> Bool {
        original.id == alternate.id && original.type == alternate.type && original.episodeId == alternate.episodeId
            && (original.year == nil || alternate.year == nil || original.year == alternate.year)
            && (original.tmdbId == nil || alternate.tmdbId == nil || original.tmdbId == alternate.tmdbId)
    }

    private static func fillMissingArtwork(of item: inout MediaPreview, from alternate: MediaPreview) {
        if item.posterURL == nil, alternate.posterURL != nil { item.posterPath = alternate.posterPath }
        if item.backdropURL == nil, alternate.backdropURL != nil { item.backdropPath = alternate.backdropPath }
    }
}

enum SearchTitleAliasPolicy {
    static let maximumLookups = 2
    static let lookupBudget: Duration = .milliseconds(250)

    struct Probe: Sendable {
        let primaryIndex: Int
        let secondaryIndex: Int
        let type: MediaType
        let tmdbID: Int
        let imdbID: String

        var primaryID: String { "\(type.rawValue)-tmdb-\(tmdbID)" }
        var secondaryID: String { "\(type.rawValue)-omdb-\(imdbID)" }

        func confirms(_ ids: ExternalIds?) -> Bool {
            ids?.id == tmdbID && IMDbIdentifierPolicy.normalizedID(from: ids?.imdbId) == imdbID
        }
    }

    private struct ReleaseScope: Hashable {
        let type: MediaType
        let year: Int
    }

    private struct Release: Hashable {
        let scope: ReleaseScope
        let title: String

        init?(_ row: MediaPreview) {
            guard let year = row.year, year > 0, row.title.utf8.count <= 256 else { return nil }
            let title = TitleSearchQueryPolicy.presentationKey(row.title)
            guard !title.isEmpty else { return nil }
            scope = ReleaseScope(type: row.type, year: year)
            self.title = title
        }
    }

    private struct ReleaseOccurrence {
        let index: Int
        var isAmbiguous = false
    }

    /// Only use artwork from the already verified ID pair, and confirm the
    /// currently displayed release still matches before filling its slots.
    static func matchesReleaseForArtwork(_ retained: MediaPreview, _ alternate: MediaPreview) -> Bool {
        guard retained.episodeId == nil, alternate.episodeId == nil, let release = Release(retained) else { return false }
        return Release(alternate) == release
    }

    /// Names only nominate a bounded cross-reference. They never merge a row.
    static func probes(primary: [MediaPreview], secondary: [MediaPreview]) -> [Probe] {
        // A page often comes from the same catalog as every retained title.
        // Check the provider namespaces before folding or indexing any names.
        guard primary.contains(where: { row in
            (row.tmdbId ?? 0) > 0 && (row.id.hasPrefix("movie-tmdb-") || row.id.hasPrefix("series-tmdb-"))
        }), secondary.contains(where: { row in
            row.id.hasPrefix("movie-omdb-") || row.id.hasPrefix("series-omdb-")
        }) else { return [] }

        func index(_ rows: [MediaPreview], matching releases: Set<Release>? = nil) -> [Release: ReleaseOccurrence] {
            let scopes = releases.map { Set($0.map(\.scope)) }
            var byRelease: [Release: ReleaseOccurrence] = [:]
            for (i, row) in rows.enumerated() {
                if i.isMultiple(of: 256), Task.isCancelled { return [:] }
                if let scopes {
                    guard let year = row.year, scopes.contains(.init(type: row.type, year: year)) else { continue }
                }
                guard let release = Release(row), releases?.contains(release) != false else { continue }
                if byRelease[release] != nil {
                    byRelease[release]?.isAmbiguous = true
                } else {
                    byRelease[release] = ReleaseOccurrence(index: i)
                }
            }
            return byRelease
        }

        // On later pages one side can be the entire retained grid. Only
        // index releases that exist on the smaller side, but count collisions
        // from every row in that release, not just rows with canonical IDs.
        let first: [Release: ReleaseOccurrence]
        let second: [Release: ReleaseOccurrence]
        if primary.count <= secondary.count {
            first = index(primary)
            guard !first.isEmpty else { return [] }
            second = index(secondary, matching: Set(first.keys))
        } else {
            second = index(secondary)
            guard !second.isEmpty else { return [] }
            first = index(primary, matching: Set(second.keys))
        }
        let candidates: [Probe] = first.compactMap { release, left in
            guard !left.isAmbiguous, let right = second[release], !right.isAmbiguous else { return nil }
            let row = primary[left.index]
            let alias = secondary[right.index]
            guard let tmdbID = row.tmdbId, tmdbID > 0,
                  let imdbID = IMDbIdentifierPolicy.appScopedID(in: alias.id) else { return nil }
            let probe = Probe(primaryIndex: left.index, secondaryIndex: right.index, type: row.type,
                              tmdbID: tmdbID, imdbID: imdbID)
            return row.id == probe.primaryID && alias.id == probe.secondaryID ? probe : nil
        }
        return Array(candidates.sorted { $0.primaryIndex < $1.primaryIndex }.prefix(maximumLookups))
    }
}

/// Bounded literal-title recovery, not AI recommendations or fabricated results.
enum TitleSearchQueryPolicy {
    struct TMDBTitleLink: Equatable, Sendable {
        let id: Int
        let type: MediaType
        var providerID: String { "\(type.rawValue)-tmdb-\(id)" }
        var canonicalURL: String { "https://www.themoviedb.org/\(type == .series ? "tv" : "movie")/\(id)" }

        func matches(type: MediaType, identifier: String, catalogID: Int?) -> Bool {
            let identifierID = MetadataProviderIdentifierPolicy.tmdbID(from: identifier)
            guard type == self.type, (catalogID ?? identifierID) == id else { return false }
            if identifierID != nil {
                return [String(id), "tmdb-\(id)", providerID].contains(identifier.lowercased())
            }
            return true
        }
    }

    struct Intent: Equatable, Sendable {
        let title: String
        let year: Int?
        var episode: EpisodePlaybackCoordinate? = nil
        var requestedSeason: Int? = nil
        var tmdbLink: TMDBTitleLink? = nil

        var episodeLabel: String? {
            episode.map { String(format: "S%02dE%02d", $0.season, $0.episode) }
        }

        var guideLabel: String? { episodeLabel ?? requestedSeason.map { "Season \($0)" } }
        var requestsSeriesGuide: Bool { episode != nil || requestedSeason != nil }

        /// Format a query the parser can open again. A bare "Season 2"
        /// can be part of a title, so keep the explicit guide divider.
        func qualifiedQuery(title: String, year: Int?) -> String {
            var query = title
            if let year { query += " (\(year))" }
            if let episodeLabel { query += " \(episodeLabel)" }
            else if let requestedSeason { query += " · Season \(requestedSeason)" }
            return query
        }

        func searchType(respecting selected: MediaType?) -> MediaType? {
            selected ?? tmdbLink?.type ?? (requestsSeriesGuide ? .series : nil)
        }
    }

    /// A bare year is explicit only alongside a known catalog identity.
    /// Otherwise keep it in the literal title and offer a separate search
    /// only after finding an exact catalog match for the qualified form.
    static func intent(for query: String, inferSeasonYear: Bool = true) -> Intent {
        let entered = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmed = looksLikeTitleLink(entered) ? entered : asciiWidthForm(entered)
        let literal = literalIntent(for: trimmed)
        if let parsed = tmdbTitleLink(in: literal.title) {
            // The path and a typed suffix may confirm each other, but must
            // never redirect the viewer to a different coordinate.
            guard !literal.requestsSeriesGuide || parsed.link.type == .series,
                  literal.episode.map({ parsed.season == nil || $0.season == parsed.season }) ?? true,
                  literal.episode.map({ parsed.episode == nil || $0 == parsed.episode }) ?? true else {
                return .init(title: trimmed, year: nil)
            }
            let episode = parsed.episode ?? literal.episode
            return .init(title: parsed.link.canonicalURL, year: literal.year, episode: episode,
                         requestedSeason: episode == nil ? parsed.season : nil, tmdbLink: parsed.link)
        }
        if let alternate = possibleBareReleaseYear(in: trimmed, literal: literal),
           knownTitle(for: alternate.title) != nil || imdbTitleID(in: alternate.title) != nil {
            return alternate
        }
        if inferSeasonYear, literal.requestedSeason != nil, literal.year == nil, let known = knownTitle(for: literal.title) {
            // A season number belongs to the verified edition. Carry its
            // release year through the same provider request and cursor.
            return .init(title: literal.title, year: known.year, requestedSeason: literal.requestedSeason)
        }
        return literal
    }

    private static func literalIntent(for trimmed: String) -> Intent {
        if trimmed.utf8.count <= 512, trimmed.contains(where: isEpisodeNameSeparator),
           let labeled = labeledEpisodeIntent(for: trimmed) { return labeled }
        return unlabeledIntent(for: trimmed)
    }

    private static func isEpisodeNameSeparator(_ character: Character) -> Bool {
        character == "-" || character == "–" || character == "—"
    }

    /// Episode cards include a name after the coordinate. Treat that name
    /// as display text, not another release/year filter or catalog identity.
    private static func labeledEpisodeIntent(for query: String) -> Intent? {
        guard !query.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        var result: Intent?
        for delimiter in query.indices where isEpisodeNameSeparator(query[delimiter]) {
            let after = query.index(after: delimiter)
            guard delimiter != query.startIndex, after != query.endIndex,
                  query[query.index(before: delimiter)].isWhitespace, query[after].isWhitespace else { continue }
            let prefix = query[..<delimiter].trimmingCharacters(in: .whitespacesAndNewlines)
            let candidate = unlabeledIntent(for: prefix)
            guard candidate.episode != nil else { continue }
            let label = query[after...].trimmingCharacters(in: .whitespacesAndNewlines)
            // Do not convert a range, a second episode token, or a URL
            // following the coordinate into a single-episode action.
            guard result == nil, label.unicodeScalars.contains(where: CharacterSet.letters.contains),
                  !looksLikeTitleLink(label), episodeSuffix(in: label, requiresTitle: false) == nil,
                  !hasLeadingEpisodeToken(label) else { return .init(title: query, year: nil) }
            result = candidate
        }
        return result
    }

    private static func hasLeadingEpisodeToken(_ text: String) -> Bool {
        // A copied episode name can contain ordinary dashes and numbers.
        // Reject only a compact episode token or an explicit compound
        // coordinate at its start, not words such as "Season of Change".
        let words = text.split(maxSplits: 5, whereSeparator: \.isWhitespace)
        guard let first = words.first else { return false }
        if episodeToken(first) != nil { return true }
        guard words.count > 1 else { return false }
        for count in 2...min(5, words.count) {
            let prefix = words.prefix(count).joined(separator: " ")
            if let suffix = episodeSuffix(in: prefix, requiresTitle: false), suffix.prefix.isEmpty { return true }
        }
        return false
    }

    private static func unlabeledIntent(for trimmed: String) -> Intent {
        let yearAtEnd = releaseYearIntent(for: trimmed)
        guard let suffix = episodeSuffix(in: yearAtEnd.title) else {
            guard let season = seasonSuffix(in: yearAtEnd.title) else { return yearAtEnd }
            let beforeSeason = releaseYearIntent(for: season.prefix)
            guard yearAtEnd.year == nil || beforeSeason.year == nil,
                  episodeSuffix(in: beforeSeason.title, requiresTitle: false) == nil,
                  seasonSuffix(in: beforeSeason.title) == nil else { return yearAtEnd }
            return .init(title: beforeSeason.title, year: yearAtEnd.year ?? beforeSeason.year,
                         requestedSeason: season.number)
        }
        let beforeEpisode = releaseYearIntent(for: suffix.prefix)
        guard yearAtEnd.year == nil || beforeEpisode.year == nil,
              episodeSuffix(in: beforeEpisode.title, requiresTitle: false) == nil,
              seasonSuffix(in: beforeEpisode.title) == nil else { return yearAtEnd }
        return .init(title: beforeEpisode.title, year: yearAtEnd.year ?? beforeEpisode.year, episode: suffix.coordinate)
    }

    private static func seasonSuffix(in value: String, allowsBareQualifier: Bool = false) -> (prefix: String, number: Int)? {
        guard value.utf8.count <= 512,
              !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              let range = value.range(of: " season ", options: [.backwards, .caseInsensitive]) else { return nil }
        let digits = value[range.upperBound...].trimmingCharacters(in: .whitespaces)
        guard (1...3).contains(digits.utf8.count), digits.utf8.allSatisfy({ (48...57).contains($0) }),
              let number = Int(digits), number > 0 else { return nil }
        var prefix = value[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
        let hasDivider = prefix.last.map { ["·", "—", "–", ","].contains($0) } == true
        if hasDivider { prefix = prefix.dropLast().trimmingCharacters(in: .whitespaces) }
        let title = releaseYearIntent(for: prefix).title
        let imdbID = imdbTitleID(in: title)
        // "Open Season 2" is a film, not a season qualifier. Without a
        // delimiter, require an explicit catalog identity or a verified alias.
        guard !prefix.isEmpty, !looksLikeTitleLink(title) || imdbID != nil,
              hasDivider || allowsBareQualifier || knownTitle(for: title) != nil || imdbID != nil else { return nil }
        return (prefix, number)
    }

    /// An unmarked season can be part of a real title. Only use this parse
    /// to verify an optional suggestion after the literal lookup finishes.
    static func bareSeasonSuggestion(for literal: Intent) -> Intent? {
        guard !literal.requestsSeriesGuide, literal.tmdbLink == nil,
              let suffix = seasonSuffix(in: literal.title, allowsBareQualifier: true) else { return nil }
        let base = releaseYearIntent(for: suffix.prefix)
        guard literal.year == nil || base.year == nil,
              !presentationKey(base.title).isEmpty, !looksLikeTitleLink(base.title),
              imdbTitleID(in: base.title) == nil,
              episodeSuffix(in: base.title, requiresTitle: false) == nil,
              seasonSuffix(in: base.title, allowsBareQualifier: true) == nil else { return nil }
        return .init(title: base.title, year: literal.year ?? base.year, requestedSeason: suffix.number)
    }

    static func verifiedBareSeasonSuggestion(for intent: Intent, in rows: [MediaPreview]) -> String? {
        guard intent.requestedSeason != nil else { return nil }
        let match = presentationMatch(for: intent)
        let exact = rows.filter { match($0) != nil }
        guard exact.count == 1, let year = exact.first?.year, (1870...2199).contains(year) else { return nil }
        return intent.qualifiedQuery(title: intent.title, year: year)
    }

    /// A guide field already knows the series. Accept the same displayed
    /// labels as title search without interpreting a leading title or release.
    static func standaloneEpisodeCoordinate(_ label: String) -> EpisodePlaybackCoordinate? {
        let trimmed = asciiWidthForm(label.trimmingCharacters(in: .whitespacesAndNewlines))
        guard let suffix = episodeSuffix(in: trimmed, requiresTitle: false), suffix.prefix.isEmpty else { return nil }
        return suffix.coordinate
    }

    static func bareReleaseYearSuggestion(for query: String, literal: Intent) -> Intent? {
        let entered = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard entered.utf8.count <= 120, !looksLikeTitleLink(entered) else { return nil }
        let trimmed = asciiWidthForm(entered)
        guard
              let alternate = possibleBareReleaseYear(in: trimmed, literal: literal),
              !looksLikeTitleLink(alternate.title), presentationKey(alternate.title).isEmpty == false,
              !alternate.title.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        return alternate
    }

    private static func possibleBareReleaseYear(in trimmed: String, literal: Intent) -> Intent? {
        guard literal.year == nil else { return nil }
        // If the original query already ends in an episode, read the
        // year only from its title. "Season 1 Episode 2022" isn't a year.
        let source = literal.requestsSeriesGuide ? literal.title : trimmed
        let digits = source.utf8.suffix(4)
        guard digits.count == 4, digits.allSatisfy({ (48...57).contains($0) }),
              source.utf8.count >= 6,
              let value = Int(String(decoding: digits, as: UTF8.self)),
              (1870...2199).contains(value) else { return nil }
        let prefix = source.dropLast(4)
        guard prefix.last?.isWhitespace == true else { return nil }
        let titleAndEpisode = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !titleAndEpisode.isEmpty else { return nil }
        if literal.requestsSeriesGuide {
            // A double episode suffix is ambiguous, even with a year.
            guard episodeSuffix(in: titleAndEpisode, requiresTitle: false) == nil,
                  releaseYearIntent(for: titleAndEpisode).year == nil else { return nil }
            return .init(title: titleAndEpisode, year: value, episode: literal.episode, requestedSeason: literal.requestedSeason)
        }
        let beforeYear = literalIntent(for: titleAndEpisode)
        guard beforeYear.year == nil else { return nil }
        return .init(title: beforeYear.title, year: value, episode: beforeYear.episode, requestedSeason: beforeYear.requestedSeason)
    }

    static func verifiedBareReleaseYearSuggestion(for intent: Intent, in rows: [MediaPreview], type: MediaType?) -> String? {
        guard let year = intent.year else { return nil }
        let spelling = intent.qualifiedQuery(title: intent.title, year: year)
        let matches = exactPresentationMatcher(for: spelling)
        if intent.requestedSeason != nil {
            return rows.filter { (type == nil || $0.type == type) && matches($0) }.count == 1 ? spelling : nil
        }
        return rows.contains { (type == nil || $0.type == type) && matches($0) } ? spelling : nil
    }

    private static func episodeSuffix(in query: String, requiresTitle: Bool = true)
        -> (prefix: String, coordinate: EpisodePlaybackCoordinate)? {
        guard let lastByte = query.utf8.last, (48...57).contains(lastByte) || lastByte == 41 || lastByte == 93 else {
            return nil
        }
        var cursor = query.endIndex
        // Do not retokenize the title just to read the bounded suffix.
        func popWord() -> Substring? {
            while cursor > query.startIndex {
                let previous = query.index(before: cursor)
                if !query[previous].isWhitespace { break }
                cursor = previous
            }
            let end = cursor
            while cursor > query.startIndex {
                let previous = query.index(before: cursor)
                if query[previous].isWhitespace { break }
                cursor = previous
            }
            return cursor < end ? query[cursor..<end] : nil
        }

        func attach(_ coordinate: EpisodePlaybackCoordinate, startingAt start: String.Index)
            -> (prefix: String, coordinate: EpisodePlaybackCoordinate)? {
            var title = query[..<start].trimmingCharacters(in: .whitespacesAndNewlines)
            // Also accept title/episode strings copied from a series guide.
            if let divider = title.last, [",", ":", "·", "–", "—"].contains(divider)
                || (divider == "-" && title.dropLast().last?.isWhitespace == true) {
                title = title.dropLast().trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard !requiresTitle || !title.isEmpty else { return nil }
            return (title, coordinate)
        }

        guard let last = popWord() else { return nil }
        if let coordinate = episodeToken(last) {
            return attach(coordinate, startingAt: last.startIndex)
        }
        guard let previous = popWord() else { return nil }
        // Accept the compact label used in History and Continue Watching,
        // including when pasted inside brackets. Require both S and E markers.
        let separateDivider = previous.count == 1 && isEpisodeLabelDivider(previous.first)
        let compactSeason: Substring? = separateDivider ? popWord() : previous
        if let compactSeason,
           let pair = unwrappedEpisodePair(first: compactSeason, last: last),
           !separateDivider || !isEpisodeLabelDivider(pair.0.last),
           let coordinate = compoundEpisode(season: pair.0, episode: pair.1, compact: true) {
            return attach(coordinate, startingAt: compactSeason.startIndex)
        }
        guard previous.lowercased() == "episode", let seasonWord = popWord() else { return nil }
        let separatesWords = seasonWord.count == 1 && isEpisodeLabelDivider(seasonWord.first)
        guard let seasonNumber = separatesWords ? popWord() : seasonWord,
              let first = popWord(), let pair = unwrappedEpisodePair(first: first, last: last),
              pair.0.lowercased() == "season" else { return nil }
        let attachedDivider = seasonNumber.last == "," || isEpisodeLabelDivider(seasonNumber.last)
        guard !separatesWords || !attachedDivider else { return nil }
        let season = attachedDivider ? seasonNumber.dropLast() : seasonNumber
        guard let coordinate = compoundEpisode(season: season, episode: pair.1, compact: false)
        else { return nil }
        return attach(coordinate, startingAt: first.startIndex)
    }

    private static func isEpisodeLabelDivider(_ character: Character?) -> Bool {
        character == "·" || character == ":" || character == "."
    }

    private static func unwrappedEpisodePair(first: Substring, last: Substring) -> (Substring, Substring)? {
        switch first.first {
        case "[": return last.last == "]" ? (first.dropFirst(), last.dropLast()) : nil
        case "(": return last.last == ")" ? (first.dropFirst(), last.dropLast()) : nil
        default: return (first, last)
        }
    }

    private static func compoundEpisode(season: Substring, episode: Substring, compact: Bool) -> EpisodePlaybackCoordinate? {
        if compact {
            guard season.first == "s" || season.first == "S", episode.first == "e" || episode.first == "E" else { return nil }
        }
        var seasonDigits = compact ? season.dropFirst() : season
        if compact, isEpisodeLabelDivider(seasonDigits.last) {
            seasonDigits = seasonDigits.dropLast()
        }
        let episodeDigits = compact ? episode.dropFirst() : episode
        guard (1...3).contains(seasonDigits.utf8.count), (1...5).contains(episodeDigits.utf8.count),
              seasonDigits.utf8.allSatisfy({ (48...57).contains($0) }),
              episodeDigits.utf8.allSatisfy({ (48...57).contains($0) }),
              let season = Int(seasonDigits), let episode = Int(episodeDigits) else { return nil }
        return .init(season: season, episode: episode)
    }

    private static func episodeToken(_ token: Substring) -> EpisodePlaybackCoordinate? {
        let raw: Substring
        if (token.hasPrefix("[") && token.hasSuffix("]")) || (token.hasPrefix("(") && token.hasSuffix(")")) {
            raw = token.dropFirst().dropLast()
        } else {
            raw = token
        }
        guard (4...12).contains(raw.utf8.count) else { return nil }
        if raw.first == "S" || raw.first == "s" {
            guard let divider = raw.firstIndex(where: { $0 == "e" || $0 == "E" }), divider != raw.startIndex else { return nil }
            return compoundEpisode(season: raw[..<divider], episode: raw[divider...], compact: true)
        }
        guard let divider = raw.firstIndex(where: { $0 == "x" || $0 == "X" }) else { return nil }
        let season = raw[..<divider], episode = raw[raw.index(after: divider)...]
        // Accept 2x04, not generic 2x4 phrases or screen resolutions.
        guard (1...2).contains(season.utf8.count), (2...3).contains(episode.utf8.count) else { return nil }
        return compoundEpisode(season: season, episode: episode, compact: false)
    }

    private static func releaseYearIntent(for trimmed: String) -> Intent {
        let opening: Character
        switch trimmed.last {
        case ")": opening = "("
        case "]": opening = "["
        default: return .init(title: trimmed, year: nil)
        }
        guard let index = trimmed.lastIndex(of: opening) else { return .init(title: trimmed, year: nil) }
        let title = trimmed[..<index].trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = trimmed[trimmed.index(after: index)..<trimmed.index(before: trimmed.endIndex)]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, digits.utf8.count == 4, digits.utf8.allSatisfy({ (48...57).contains($0) }),
              let year = Int(digits), (1870...2199).contains(year) else { return .init(title: trimmed, year: nil) }
        return .init(title: title, year: year)
    }

    struct Lookup: Sendable {
        var result: MetadataSearchResult
        let query: String
        var isExactIdentityMatch = false
        var continuesMatchingTitle = false
    }

    private struct KnownTitle: Equatable, Sendable {
        let imdbID: String
        let type: MediaType
        let year: Int
        let searchAliases: [String]
        let lookupKeys: Set<String>
    }

    // IMDb catalogs the sequel separately from the 2004 series.
    // https://www.imdb.com/title/tt14986406/
    private static let knownTitles = [
        KnownTitle(imdbID: "tt14986406", type: .series, year: 2022,
                   searchAliases: ["Bleach Thousand-Year Blood War", "Bleach Sennen Kessen-hen"],
                   lookupKeys: ["bleachthousandyearbloodwar", "bleachthousandyearbloodwars",
                                "bleachtybw", "bleachsennenkessenhen"])
    ]
    private static let verifiedTitleFirstPageBudget: Duration = .milliseconds(1_500)
    private static let verifiedTitleRecoveryBudget: Duration = .seconds(3)

    private static func knownTitle(for query: String) -> KnownTitle? {
        let key = searchComparisonKey(query, separateWords: false)
        return knownTitles.first { $0.lookupKeys.contains(key) }
    }

    /// A release lookup starts from the already selected catalog identity.
    /// Do not derive these alternatives from the viewer's raw query.
    static func verifiedReleaseAliases(imdbID: String?, type: MediaType, year: Int?)
        -> (titles: [String], year: Int)? {
        guard let imdbID,
              let known = knownTitles.first(where: { $0.imdbID == imdbID.lowercased() && $0.type == type }),
              year == nil || year == known.year else { return nil }
        return (known.searchAliases, known.year)
    }

    /// Only an explicit episode/year or a known catalog identity constrains
    /// this search. Don't infer type or year from arbitrary title keywords.
    static func requiredFilters(for intent: Intent) -> (type: MediaType?, year: Int?) {
        let known = knownTitle(for: intent.title)
        return (intent.tmdbLink?.type ?? (intent.requestsSeriesGuide ? .series : known?.type), intent.year ?? known?.year)
    }

    /// Use the verified release to qualify the catalog request, not just to
    /// rank its results. Initial search and continuation must use the same
    /// type and year even when the viewer never typed a release date.
    static func catalogFilters(for intent: Intent, type: MediaType?, year: Int?) -> (type: MediaType?, year: Int?) {
        let required = requiredFilters(for: intent)
        let acceptsImpliedRelease = type == nil || required.type == nil || type == required.type
        return (type ?? required.type, year ?? (acceptsImpliedRelease ? required.year : intent.year))
    }

    static func titleKey(_ title: String) -> String {
        if let ascii = asciiTitleKey(title, separateWords: false) { return ascii }
        return unicodeTitleKey(title, separateWords: false)
    }

    private static func hasTitleLinkPrefix(_ value: String) -> Bool {
        let prefix = value.lowercased()
        return prefix.hasPrefix("https://") || prefix.hasPrefix("http://") || prefix.hasPrefix("//")
    }

    static func looksLikeTitleLink(_ value: String) -> Bool {
        // Recognize a pasted wide URL as a link without converting it to a
        // trusted IMDb URL or sending it to a title endpoint.
        hasTitleLinkPrefix(asciiWidthForm(String(value.prefix(8))))
    }

    private static func tmdbTitleLink(in value: String)
        -> (link: TMDBTitleLink, season: Int?, episode: EpisodePlaybackCoordinate?)? {
        guard hasTitleLinkPrefix(String(value.prefix(8))), value.utf8.count <= 2_048,
              !value.contains(where: \.isWhitespace),
              !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              let url = URLComponents(string: value), url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(), ["themoviedb.org", "www.themoviedb.org"].contains(host),
              url.user == nil, url.password == nil, url.port == nil || url.port == 443 else { return nil }
        var path = url.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false)
        if path.last?.isEmpty == true { path.removeLast() }
        guard [3, 5, 7].contains(path.count), path[0].isEmpty else { return nil }
        func number(_ text: Substring, in range: ClosedRange<Int>) -> Int? {
            guard !text.isEmpty, text.utf8.count <= 10, text.utf8.allSatisfy({ (48...57).contains($0) }),
                  let value = Int(text), range.contains(value) else { return nil }
            return value
        }
        let component = path[2].split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard let rawID = component.first, let id = number(rawID, in: 1...Int(Int32.max)) else { return nil }
        if path[1] == "movie", path.count == 3 { return (.init(id: id, type: .movie), nil, nil) }
        guard path[1] == "tv" else { return nil }
        let link = TMDBTitleLink(id: id, type: .series)
        if path.count == 3 { return (link, nil, nil) }
        guard path[3] == "season", let season = number(path[4], in: 0...999) else { return nil }
        if path.count == 5 { return (link, season, nil) }
        guard path[5] == "episode", let episode = number(path[6], in: 1...10_000),
              let coordinate = EpisodePlaybackCoordinate(season: season, episode: episode) else { return nil }
        return (link, season, coordinate)
    }

    static func imdbTitleID(in value: String) -> String? {
        func bareID(_ value: some StringProtocol) -> String? {
            let bytes = value.utf8
            guard (3...14).contains(bytes.count), value.prefix(2).lowercased() == "tt",
                  bytes.dropFirst(2).allSatisfy({ (48...57).contains($0) }) else { return nil }
            return value.lowercased()
        }
        if let id = bareID(value) { return id }
        guard hasTitleLinkPrefix(String(value.prefix(8))), value.utf8.count <= 2_048,
              let link = URLComponents(string: value), link.scheme?.lowercased() == "https",
              let host = link.host?.lowercased(), ["imdb.com", "www.imdb.com", "m.imdb.com"].contains(host),
              link.user == nil, link.password == nil, link.port == nil || link.port == 443 else { return nil }
        let path = link.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false)
        guard path.count == 3 || (path.count == 4 && path[3].isEmpty),
              path[0].isEmpty, path[1] == "title" else { return nil }
        return bareID(path[2])
    }

    static func recentSearchText(for query: String) -> String? {
        let intent = intent(for: query)
        if let link = intent.tmdbLink {
            var text = link.canonicalURL
            if let episode = intent.episode { text += "/season/\(episode.season)/episode/\(episode.episode)" }
            else if let season = intent.requestedSeason { text += "/season/\(season)" }
            if let year = intent.year { text += " (\(year))" }
            return text
        }
        guard looksLikeTitleLink(intent.title) else { return query }
        guard let id = imdbTitleID(in: intent.title) else { return nil }
        return intent.qualifiedQuery(title: id, year: intent.year)
    }

    /// Stronger than search recovery: do not feature a guessed singular title,
    /// a prefix match, or two distinct adaptations with the same name.
    static func exactSpotlight(in items: [MediaPreview], query: String) -> MediaPreview? {
        let matches = exactPresentationMatcher(for: query)
        var candidate: MediaPreview?
        for item in items where matches(item) {
            guard candidate == nil else { return nil }
            candidate = item
        }
        return candidate
    }

    /// Keep a canonical reference, not the pasted URL or its spelling, in
    /// saved-list queries. Resolve it once per query rather than per row.
    struct CatalogIdentity: Equatable, Sendable {
        private enum Target: Equatable, Sendable {
            case tmdb(TMDBTitleLink)
            case imdb(String, seriesOnly: Bool)
            case release(KnownTitle, Set<String>)
        }

        private let target: Target

        init?(_ intent: Intent) {
            if let link = intent.tmdbLink {
                target = .tmdb(link)
            } else if let id = imdbTitleID(in: intent.title) {
                target = .imdb(id, seriesOnly: intent.requestsSeriesGuide)
            } else if let known = knownTitle(for: intent.title) {
                target = .release(known, Set(known.searchAliases.map(titleKey)))
            } else {
                return nil
            }
        }

        func matches(_ item: MediaPreview, year: Int?, allowsUndatedName: Bool = false) -> Bool {
            guard year == nil || item.year == year else { return false }
            switch target {
            case .tmdb(let link):
                return link.matches(type: item.type, identifier: item.id, catalogID: item.tmdbId)
            case .imdb(let id, let seriesOnly):
                return (!seriesOnly || item.type == .series) && item.id.lowercased().contains(id)
                    && IMDbIdentifierPolicy.appScopedID(in: item.id) == id
            case .release(let known, let keys):
                guard item.type == known.type else { return false }
                if let imdbID = IMDbIdentifierPolicy.appScopedID(in: item.id) {
                    return imdbID == known.imdbID && (item.year == nil || item.year == known.year)
                }
                // Undated local copies can match an entire title, never a
                // filename fragment. This is not proof for a catalog lookup.
                guard item.year == known.year || (allowsUndatedName && item.year == nil) else { return false }
                return keys.contains(searchComparisonKey(item.title, separateWords: false))
                    || item.catalogOriginalTitle.map { keys.contains(searchComparisonKey($0, separateWords: false)) } == true
            }
        }
    }

    static func exactIdentityMatcher(for intent: Intent) -> (@Sendable (MediaPreview) -> Bool)? {
        guard let identity = CatalogIdentity(intent) else { return nil }
        return { identity.matches($0, year: intent.year) }
    }

    static func exactPresentationMatcher(for query: String) -> (MediaPreview) -> Bool {
        let match = presentationMatch(for: query)
        return { match($0) != nil }
    }

    /// Explain an exact original-name match without showing the alternate
    /// name for a localized query, a guessed spelling, or another edition.
    static func matchingOriginalTitle(for item: MediaPreview, query: String) -> String? {
        presentationMatch(for: query)(item) == .original ? item.catalogOriginalTitle : nil
    }

    private enum PresentationMatch { case displayed, original }

    private static func presentationMatch(for query: String) -> (MediaPreview) -> PresentationMatch? {
        presentationMatch(for: intent(for: query))
    }

    private static func presentationMatch(for intent: Intent) -> (MediaPreview) -> PresentationMatch? {
        if let match = exactIdentityMatcher(for: intent) { return { match($0) ? .displayed : nil } }
        let key = searchPresentationKey(intent.title)
        return { item in
            guard !key.isEmpty, !intent.requestsSeriesGuide || item.type == .series,
                  intent.year == nil || item.year == intent.year else { return nil }
            if searchPresentationKey(item.title) == key { return .displayed }
            if let original = item.catalogOriginalTitle, searchPresentationKey(original) == key { return .original }
            return nil
        }
    }

    /// This is a request to the existing Details catalog resolver, not a
    /// claim that the catalog contains this episode or a source can play it.
    static func episodeDestination(for item: MediaPreview, query: String) -> MediaPreview? {
        guard item.type == .series, let coordinate = intent(for: query).episode,
              exactPresentationMatcher(for: query)(item) else { return nil }
        var destination = item
        destination.episodeId = nil
        destination.seasonNumber = coordinate.season
        destination.episodeNumber = coordinate.episode
        destination.episodeTitle = nil
        destination.episodeStillPath = nil
        return destination
    }

    static func seasonDestination(for item: MediaPreview, query: String) -> MediaPreview? {
        guard item.type == .series, let season = intent(for: query).requestedSeason,
              exactPresentationMatcher(for: query)(item) else { return nil }
        var destination = item
        destination.episodeId = nil
        destination.seasonNumber = season
        destination.episodeNumber = nil
        destination.episodeTitle = nil
        destination.episodeStillPath = nil
        destination.requestsExactGuideSeason = true
        return destination
    }

    static func presentationKey(_ title: String) -> String {
        if let ascii = asciiTitleKey(title, separateWords: true) { return ascii }
        return unicodeTitleKey(title, separateWords: true)
    }

    /// East Asian keyboards may emit fullwidth Latin letters, digits, and
    /// punctuation. Fold just those forms, not other title characters such as
    /// Roman numerals, circled digits or Japanese syllables.
    private static func asciiWidthForm(_ text: String) -> String {
        let scalars = text.unicodeScalars
        guard let start = scalars.firstIndex(where: { $0.value == 0x3000 || (0xFF01...0xFF5E).contains($0.value) })
        else { return text }
        var output = String(scalars[..<start])
        for scalar in scalars[start...] {
            switch scalar.value {
            case 0x3000: output.append(" ")
            case 0xFF01...0xFF5E: output.unicodeScalars.append(UnicodeScalar(scalar.value - 0xFEE0)!)
            default: output.unicodeScalars.append(scalar)
            }
        }
        return output
    }

    private static func searchComparisonKey(_ title: String, separateWords: Bool) -> String {
        if let ascii = asciiTitleKey(title, separateWords: separateWords) { return ascii }
        // Keep the shared cross-catalog merge key unchanged.
        return unicodeTitleKey(asciiWidthForm(title), separateWords: separateWords)
    }

    private static func searchPresentationKey(_ title: String) -> String {
        searchComparisonKey(title, separateWords: true)
    }

    private static let titleFoldLocale = Locale(identifier: "en_US_POSIX")
    private static let titleAlphanumerics = CharacterSet.alphanumerics

    private static func unicodeTitleKey(_ title: String, separateWords: Bool) -> String {
        // Keep Foundation's whole-string fold. Collect words directly from
        // its scalars instead of repeatedly copying, splitting and joining.
        let folded = title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: titleFoldLocale)
        var key = ""
        key.reserveCapacity(folded.utf8.count)
        var pendingSpace = false
        for scalar in folded.unicodeScalars {
            if titleAlphanumerics.contains(scalar) {
                if pendingSpace {
                    key.unicodeScalars.append(" ")
                    pendingSpace = false
                }
                key.unicodeScalars.append(scalar)
            } else if separateWords && scalar != "'" && scalar != "’" {
                pendingSpace = !key.isEmpty
            }
        }
        return key
    }

    /// Avoid Foundation folding, splitting and joining every plain ASCII
    /// release name in a retained grid. Mixed Unicode still uses the whole
    /// original string and the same locale-aware normalization as before.
    private static func asciiTitleKey(_ title: String, separateWords: Bool) -> String? {
        title.utf8.withContiguousStorageIfAvailable { source -> String? in
            var requiresUnicode = false
            let key = String(unsafeUninitializedCapacity: source.count) { output in
                var count = 0
                var pendingSpace = false
                for byte in source {
                    let lower: UInt8
                    switch byte {
                    case 65...90: lower = byte + 32
                    case 48...57, 97...122: lower = byte
                    case 128...255:
                        requiresUnicode = true
                        return 0
                    case 39: // An apostrophe inside a word disappears.
                        continue
                    default:
                        pendingSpace = separateWords && count > 0
                        continue
                    }
                    if pendingSpace {
                        output[count] = 32
                        count += 1
                        pendingSpace = false
                    }
                    output[count] = lower
                    count += 1
                }
                return count
            }
            return requiresUnicode ? nil : key
        } ?? nil
    }

    /// Bounded catalog probes, never a replacement for the actual search.
    /// Require a long word so we can ask for a selective stem without needing
    /// a spelling dictionary or turning a two-letter typo into a broad browse.
    struct SpellingProbe: Sendable {
        let terms: [String]
        fileprivate let intent: Intent
        fileprivate let literal: [UInt8]
    }

    enum SpellingVerdict: Equatable {
        case noCandidate
        case withhold
        case suggest(String)
    }

    static func spellingProbe(for intent: Intent) -> SpellingProbe? {
        guard intent.title.utf8.count <= 96,
              imdbTitleID(in: intent.title) == nil, !looksLikeTitleLink(intent.title),
              knownTitle(for: intent.title) == nil else { return nil }
        let key = searchPresentationKey(intent.title)
        let bytes = Array(key.utf8)
        guard !bytes.isEmpty, bytes.allSatisfy({ $0 == 32 || (97...122).contains($0) }) else { return nil }
        let words = key.split(separator: " ")
        guard let anchor = words.first(where: { $0.utf8.count >= 8 }) else { return nil }
        let stem = String(anchor.prefix(6))
        var terms = [stem]
        // Only an explicit year or episode earns a second page-one probe.
        // A typo inside the first stem may hide the right title entirely;
        // query one intact-looking independent word, not a broader prefix.
        if intent.year != nil || intent.requestsSeriesGuide,
           let other = words.first(where: { $0.utf8.count >= 6 && $0.prefix(6) != stem }) {
            terms.append(String(other.prefix(6)))
        }
        return .init(terms: terms, intent: intent, literal: bytes)
    }

    static func spellingSuggestion(in rows: [MediaPreview], for probe: SpellingProbe) -> String? {
        guard case .suggest(let corrected) = spellingVerdict(in: rows, for: probe) else { return nil }
        return corrected
    }

    static func spellingVerdict(in rows: [MediaPreview], for probe: SpellingProbe) -> SpellingVerdict {
        guard rows.count <= 50 else { return .withhold }
        var candidate: (key: [UInt8], title: String)?
        for row in rows {
            guard (!probe.intent.requestsSeriesGuide || row.type == .series),
                  (probe.intent.year == nil || row.year == probe.intent.year),
                  row.title.utf8.count <= 96, !looksLikeTitleLink(row.title),
                  !row.title.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
            else { continue }
            let key = Array(searchPresentationKey(row.title).utf8)
            if key == probe.literal { return .withhold }
            guard oneLetterEdit(probe.literal, key) else { continue }
            // Identical spellings in different editions are fine: the action
            // searches again, and does not choose an edition for the viewer.
            if let candidate, candidate.key != key { return .withhold }
            if candidate == nil { candidate = (key, row.title) }
        }
        guard let candidate else { return .noCandidate }
        return .suggest(probe.intent.qualifiedQuery(title: candidate.title, year: probe.intent.year))
    }

    private static func oneLetterEdit(_ original: [UInt8], _ candidate: [UInt8]) -> Bool {
        let isLetter: (UInt8) -> Bool = { (97...122).contains($0) }
        guard abs(original.count - candidate.count) <= 1,
              candidate.allSatisfy({ $0 == 32 || isLetter($0) }) else { return false }
        let first = zip(original, candidate).prefix(while: { $0 == $1 }).count
        if original.count == candidate.count {
            guard first < original.count, isLetter(original[first]), isLetter(candidate[first]) else { return false }
            if original.dropFirst(first + 1).elementsEqual(candidate.dropFirst(first + 1)) { return true }
            return first + 1 < original.count && original[first] == candidate[first + 1]
                && original[first + 1] == candidate[first]
                && original.dropFirst(first + 2).elementsEqual(candidate.dropFirst(first + 2))
        }
        let longer = original.count > candidate.count ? original : candidate
        let shorter = original.count > candidate.count ? candidate : original
        return isLetter(longer[first]) && longer.dropFirst(first + 1).elementsEqual(shorter.dropFirst(first))
    }

    static func hasTitleMatch(in items: [MediaPreview], query: String) -> Bool {
        items.contains(where: exactPresentationMatcher(for: query))
    }

    /// A related result alone is not enough to rule out a qualified typo.
    /// A literal or already recovered title still beats a spelling guess.
    static func hasResolvedTitle(in items: some Sequence<MediaPreview>, query: String) -> Bool {
        let literal = exactPresentationMatcher(for: query)
        let recovered = recoveryMatcher(for: query)
        return items.contains { literal($0) || recovered($0) }
    }

    /// The catalog recognized the entire phrase in a longer title. That
    /// supports waiting for more pages, not selecting that related title.
    static func hasRelatedLiteralPhrase(in items: some Sequence<MediaPreview>, intent: Intent) -> Bool {
        let key = searchPresentationKey(intent.title)
        guard !key.isEmpty else { return false }
        let wholePhrase = " \(key) "
        func matches(_ title: String) -> Bool {
            let titleKey = searchPresentationKey(title)
            return titleKey != key && " \(titleKey) ".contains(wholePhrase)
        }
        return items.contains { item in
            guard !intent.requestsSeriesGuide || item.type == .series,
                  intent.year == nil || item.year == intent.year else { return false }
            return matches(item.title) || item.catalogOriginalTitle.map(matches) == true
        }
    }

    static func items(_ items: [MediaPreview], matchingType type: MediaType?, year: Int? = nil,
                      releaseYears: ClosedRange<Int>? = nil, admitsUndatedForYear: Bool = false) -> [MediaPreview] {
        guard type != nil || year != nil || releaseYears != nil else { return items }
        return items.filter {
            guard type == nil || $0.type == type else { return false }
            if let year, $0.year != year, !(admitsUndatedForYear && $0.year == nil) { return false }
            guard let releaseYears else { return true }
            return $0.year.map(releaseYears.contains) == true
        }
    }

    private static func recoveryMatcher(for query: String) -> (MediaPreview) -> Bool {
        // Explicit catalog aliases already use identity, not guesses.
        let intent = intent(for: query)
        guard knownTitle(for: intent.title) == nil else { return { _ in false } }
        let literal = searchPresentationKey(intent.title)
        let alternatives = Set(candidates(for: query).dropFirst().map(searchPresentationKey))
        return {
            let key = searchPresentationKey($0.title)
            return (!intent.requestsSeriesGuide || $0.type == .series)
                && (intent.year == nil || $0.year == intent.year) && key != literal && alternatives.contains(key)
        }
    }

    private static func leadingPhraseMatcher(for query: String) -> (MediaPreview) -> Bool {
        let intent = intent(for: query)
        guard !intent.requestsSeriesGuide, knownTitle(for: intent.title) == nil,
              imdbTitleID(in: intent.title) == nil, !looksLikeTitleLink(intent.title) else { return { _ in false } }
        let phrase = searchPresentationKey(intent.title)
        // Promote complete leading words, not common one-word searches or
        // a different title whose next syllable only happens to match.
        guard phrase.contains(" ") else { return { _ in false } }
        let prefix = phrase + " "
        return { (intent.year == nil || $0.year == intent.year) && searchPresentationKey($0.title).hasPrefix(prefix) }
    }

    static func rankedItems(_ items: [MediaPreview], query: String) -> [MediaPreview] {
        let match = presentationMatch(for: query)
        let recovered = recoveryMatcher(for: query)
        let leadingPhrase = leadingPhraseMatcher(for: query)
        var exactItems: [MediaPreview] = []
        var originalTitleItems: [MediaPreview] = []
        var recoveredItems: [MediaPreview] = []
        var prefixItems: [MediaPreview] = []
        var others: [MediaPreview] = []
        for item in items {
            switch match(item) {
            case .displayed: exactItems.append(item)
            case .original: originalTitleItems.append(item)
            case nil:
                if recovered(item) { recoveredItems.append(item) }
                else if leadingPhrase(item) { prefixItems.append(item) }
                else { others.append(item) }
            }
        }
        return listedOnce(exactItems + originalTitleItems + recoveredItems + prefixItems
            + wordMatchOrdered(others, query: query))
    }

    /// Among the remaining rows: titles containing every query word as a whole
    /// word, then as a word start ("bea" → "Bear"), then rows that matched on
    /// something other than the title (alternative titles, keywords).
    private static func wordMatchOrdered(_ items: [MediaPreview], query: String) -> [MediaPreview] {
        let intent = intent(for: query)
        guard !intent.requestsSeriesGuide, imdbTitleID(in: intent.title) == nil,
              !looksLikeTitleLink(intent.title) else { return items }
        let words = searchPresentationKey(intent.title).split(separator: " ").map(String.init)
        guard !words.isEmpty else { return items }
        var whole: [MediaPreview] = [], starts: [MediaPreview] = [], rest: [MediaPreview] = []
        for item in items {
            let titleWords = searchPresentationKey(item.title).split(separator: " ").map(String.init)
            if words.allSatisfy(titleWords.contains) { whole.append(item) }
            else if words.allSatisfy({ word in titleWords.contains { $0.hasPrefix(word) } }) { starts.append(item) }
            else { rest.append(item) }
        }
        return whole + starts + rest
    }

    /// A release spelled with "&" in one row and "and" in another (often one
    /// row per catalog) appears once. Identical titles with different IDs stay
    /// separate, as before; undated rows are never folded.
    private static func listedOnce(_ items: [MediaPreview]) -> [MediaPreview] {
        var firstSpelling: [String: String] = [:]
        return items.filter { item in
            guard let year = item.year else { return true }
            let key = searchPresentationKey(item.title)
            let words = key.split(separator: " ").filter { $0 != "and" }
            guard !words.isEmpty else { return true }
            let folded = "\(item.type.rawValue)|\(year)|\(words.joined(separator: " "))"
            guard let spelling = firstSpelling[folded] else {
                firstSpelling[folded] = key
                return true
            }
            return spelling == key
        }
    }

    static func ranked(_ result: MetadataSearchResult, query: String) -> MetadataSearchResult {
        var ranked = result
        ranked.items = rankedItems(result.items, query: query)
        return ranked
    }

    static func rankedFollowingPage(_ result: MetadataSearchResult, query: String) -> MetadataSearchResult {
        let match = presentationMatch(for: query)
        var displayed: [MediaPreview] = []
        var originals: [MediaPreview] = []
        var remaining: [MediaPreview] = []
        for item in result.items {
            switch match(item) {
            case .displayed: displayed.append(item)
            case .original: originals.append(item)
            case nil: remaining.append(item)
            }
        }
        if !displayed.isEmpty || !originals.isEmpty {
            // Surface an exact title above the newly delivered alternatives,
            // without reordering previous pages or changing the cursor.
            var ordered = result
            ordered.items = displayed + originals + remaining
            return ordered
        }
        let leadingPhrase = leadingPhraseMatcher(for: query)
        let recovered = recoveryMatcher(for: query)
        // Don't reorder weaker matches ahead of a recovered spelling.
        guard result.items.contains(where: leadingPhrase),
              !result.items.contains(where: recovered) else { return result }
        return ranked(result, query: query)
    }

    static func shouldSupplement(_ result: MetadataSearchResult, query: String) -> Bool {
        // A related result isn't proof that this catalog found the title.
        // Even a perfectly spelled title can exist only in the other catalog.
        result.items.isEmpty || (result.page == 1 && !hasTitleMatch(in: result.items, query: query))
    }

    static func candidates(for query: String) -> [String] {
        let literal = intent(for: query).title
        guard !literal.isEmpty else { return [] }
        let normalized = presentationKey(literal)
        var candidates = [literal]
        if let known = knownTitle(for: literal) {
            candidates += known.searchAliases
        } else {
            let entered = query.trimmingCharacters(in: .whitespacesAndNewlines)
            // The fold above is one scalar for one scalar; the parsed title
            // is always a prefix. Keep a provider route using the viewer's
            // original title form, without its release or episode suffix.
            let original = String(entered.unicodeScalars.prefix(literal.unicodeScalars.count))
            if original != literal, asciiWidthForm(original) == literal { candidates.append(original) }
            if !normalized.isEmpty { candidates.append(normalized) }
            var words = normalized.split(separator: " ").map(String.init)
            if let last = words.last, last.count > 3, last.hasSuffix("s"),
               !["ss", "us", "is", "series"].contains(where: { last.hasSuffix($0) }) {
                words[words.count - 1] = String(last.dropLast())
                candidates.append(words.joined(separator: " "))
            }
        }
        var seen = Set<String>()
        return Array(candidates.filter {
            seen.insert($0.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))).inserted
        }.prefix(3))
    }

    static func search(service: any MetadataProvider, query: String, type: MediaType?, page: Int,
                       year: Int?, language: String?,
                       releaseYears: ClosedRange<Int>? = nil,
                       onCatalogPreview: MetadataTitlePreviewDelivery? = nil) async throws -> Lookup {
        let parsed = intent(for: query)
        if parsed.requestsSeriesGuide, type == .movie {
            return Lookup(result: .init(items: [], page: page, totalPages: 1, totalResults: 0), query: parsed.title)
        }
        if let year, let requested = parsed.year, year != requested {
            return Lookup(result: .init(items: [], page: page, totalPages: 1, totalResults: 0), query: parsed.title)
        }
        let (type, effectiveYear) = catalogFilters(for: parsed, type: type, year: year)
        // A typed provider query can return an undated row already matched
        // by the server, not a preview with a conflicting known year.
        let localYear = parsed.year ?? (releaseYears == nil ? effectiveYear : nil)
        let admitsUndatedForYear = type != nil && parsed.year == nil
        if let link = parsed.tmdbLink {
            return try await lookupTMDBLink(link, service: service, type: type, year: effectiveYear,
                                            releaseYears: releaseYears, page: page)
        }
        if let id = imdbTitleID(in: parsed.title) {
            var lookup = try await lookupExplicitTitle(id, service: service, type: type, year: effectiveYear, page: page)
            if let releaseYears {
                lookup.result.items = items(lookup.result.items, matchingType: nil, releaseYears: releaseYears)
                lookup.result.totalResults = lookup.result.items.count
            }
            return lookup
        }
        if looksLikeTitleLink(parsed.title) {
            throw AppError.unknown("Paste an IMDb or TMDb title link, or enter a movie or show name.")
        }
        let candidates = page == 1 ? candidates(for: query) : [parsed.title]
        let known: KnownTitle? = if page == 1, let candidate = knownTitle(for: parsed.title),
            type == nil || type == candidate.type, effectiveYear == nil || effectiveYear == candidate.year,
            releaseYears?.contains(candidate.year) != false {
            candidate
        } else {
            nil
        }
        let literal = exactPresentationMatcher(for: query)
        let titleBeforeYearFiltering = presentationMatch(for: Intent(title: parsed.title, year: nil, episode: parsed.episode,
            requestedSeason: parsed.requestedSeason))
        let recovered = recoveryMatcher(for: query)
        let leadingPhrase = leadingPhraseMatcher(for: query)
        var initial: MetadataSearchResult?
        var firstNonempty: Lookup?
        var firstRecovery: Lookup?
        var firstLeadingPhrase: Lookup?
        var firstContinuable: Lookup?
        var firstMatchingContinuation: Lookup?
        var firstCoverageIssue: MetadataTitleSearchCoverageIssue?
        var recoveryFailure: (any Error)?
        var verifiedTitleRecoveryDeadline: ContinuousClock.Instant?
        for (index, candidate) in candidates.enumerated() {
            try Task.checkCancellation()
            let preview = index == 0 && page == 1 && service.supportsEarlyTitleResults ? onCatalogPreview : nil
            // Only a query with a verified identity has an independent
            // route that can recover from a stalled initial text endpoint.
            let firstDeadline = index == 0 && known != nil
                ? ContinuousClock.now + verifiedTitleFirstPageBudget : nil
            let providerPreview: MetadataTitlePreviewDelivery?
            if let firstDeadline, let preview {
                providerPreview = { rows in
                    // A provider that ignores cancellation cannot publish a
                    // related title after the search has moved to recovery.
                    guard !Task.isCancelled, ContinuousClock.now < firstDeadline else { return }
                    preview(rows)
                }
            } else {
                providerPreview = preview
            }
            var result: MetadataSearchResult
            do {
                result = try await verifiedTitleRecoveryStep(until: firstDeadline ?? verifiedTitleRecoveryDeadline,
                    stepsRemaining: firstDeadline == nil ? candidates.count - index : 1) {
                    try await service.search(query: candidate, type: type, page: page,
                        year: effectiveYear, language: language, onCatalogPreview: providerPreview)
                }
            } catch {
                try Task.checkCancellation()
                // Don't retain rows when the authenticated catalog denies
                // access, even if a previous spelling returned results.
                guard permitsPartialResults(after: error) else { throw error }
                if index == 0, let known, isTransientAliasFailure(error) {
                    // The text endpoint and a typed lookup can fail
                    // independently. Recover only a verified release and
                    // keep the original outage if the bounded check misses.
                    if let recovery = try await recoverAfterFirstSearchOutage(known, service: service,
                        query: query, aliases: Array(candidates.dropFirst()), type: type, year: effectiveYear,
                        localYear: localYear, releaseYears: releaseYears, language: language) {
                        return recovery
                    }
                    throw error
                }
                // A successful literal search can be empty. A temporary
                // failure for one alternate should not prevent the remaining
                // bounded variants from finding the title.
                let canCheckNextVariant = initial != nil && isTransientAliasFailure(error)
                guard firstNonempty != nil || firstContinuable != nil || canCheckNextVariant else { throw error }
                recoveryFailure = recoveryFailure ?? error
                continue
            }
            try Task.checkCancellation()
            // Providers only accept an exact year. Apply the user's local
            // range before a literal match can rule out alternate spellings,
            // but keep the actual provider's cursor for eligible later pages.
            let typed = items(result.items, matchingType: type)
            let supportsRequestedType = result.items.isEmpty || !typed.isEmpty
            result.items = items(typed, matchingType: nil, year: localYear,
                releaseYears: releaseYears, admitsUndatedForYear: admitsUndatedForYear)
            firstCoverageIssue = firstCoverageIssue ?? result.titleSearchCoverageIssue
            // A genuinely empty first page can continue. A page populated
            // only with the wrong media type shouldn't displace eligible rows.
            if firstContinuable == nil, result.totalPages > page, supportsRequestedType {
                firstContinuable = Lookup(result: result, query: candidate)
            }
            if !result.items.isEmpty {
                if page != 1 || result.items.contains(where: literal) {
                    return Lookup(result: ranked(result, query: query), query: candidate)
                }
                if let preview, candidates.count > 1 || knownTitle(for: parsed.title) != nil,
                   result.titleSearchCoverageIssue == nil {
                    await preview(result.items)
                    try Task.checkCancellation()
                }
                // Keep genuine correction results, with their original
                // cursor, but don't return one before checking for the literal.
                if firstRecovery == nil, result.items.contains(where: recovered) {
                    firstRecovery = Lookup(result: result, query: candidate)
                }
                // Prefer an open cursor between equally strong phrases.
                // An exhausted bonus feature shouldn't hide the later pages
                // of a spelling that recognizes the same complete words.
                if firstLeadingPhrase == nil || (result.totalPages > page
                    && (firstLeadingPhrase?.result.totalPages ?? 0) <= page), result.items.contains(where: {
                    (effectiveYear == nil || $0.year == effectiveYear) && leadingPhrase($0)
                }) {
                    firstLeadingPhrase = Lookup(result: result, query: candidate)
                }
                if firstNonempty == nil { firstNonempty = Lookup(result: result, query: candidate) }
            }
            // The right name at a filtered-out year is evidence for the
            // query's cursor, not an eligible card. Keep that cursor whether
            // the filtered page is empty or still contains related rows.
            if page == 1, result.totalPages > page, firstMatchingContinuation == nil,
               typed.contains(where: { titleBeforeYearFiltering($0) != nil }) {
                firstMatchingContinuation = Lookup(result: result, query: candidate, continuesMatchingTitle: true)
            }
            if initial == nil {
                initial = result
                // The literal search may return a different franchise entry
                // or nothing. Try a typed identity before more text variants.
                if let known {
                    let deadline = ContinuousClock.now + verifiedTitleRecoveryBudget
                    verifiedTitleRecoveryDeadline = deadline
                    do {
                        let detail = try await verifiedTitleRecoveryStep(until: deadline, stepsRemaining: candidates.count) {
                            try await lookupKnownTitle(known, service: service, year: effectiveYear)
                        }
                        if let exact = detail {
                            // A title found by identity supplements a successful
                            // text search. Keep that query's actual continuation,
                            // even when its first page was emptied by filters.
                            if supportsRequestedType, result.totalPages > page || !result.items.isEmpty {
                                result.items = SearchResultMergePolicy.mergeRows([exact], with: result.items)
                                result.totalResults = max(result.totalResults, result.items.count)
                                return Lookup(result: result, query: candidate, isExactIdentityMatch: true)
                            }
                            return Lookup(result: .init(items: [exact], page: 1, totalPages: 1, totalResults: 1),
                                          query: exact.title, isExactIdentityMatch: true)
                        }
                    } catch {
                        // A detail endpoint can fail while catalog text search
                        // still works. Never present a failed check as "no match."
                        try Task.checkCancellation()
                        guard permitsPartialResults(after: error) else { throw error }
                        recoveryFailure = error
                    }
                }
            }
        }
        // An exhausted related result cannot find the requested title on a
        // later page. Keep the first still-open query and its own rows/cursor
        // when no candidate has stronger title evidence.
        if var available = firstMatchingContinuation ?? firstRecovery ?? firstLeadingPhrase
            ?? firstContinuable ?? firstNonempty {
            available.result = ranked(available.result, query: query)
            available.result.titleSearchCoverageIssue = available.result.titleSearchCoverageIssue ?? firstCoverageIssue
            if available.result.titleSearchCoverageIssue == nil, let recoveryFailure {
                available.result.titleSearchCoverageIssue = .titleRecovery(AppError(
                    recoveryFailure, fallback: .network(.transport("The title check couldn’t finish."))
                ))
            }
            return available
        }
        if let recoveryFailure { throw recoveryFailure }
        return Lookup(
            result: initial ?? MetadataSearchResult(items: [], page: page, totalPages: 1, totalResults: 0), query: parsed.title)
    }

    private static func verifiedTitleRecoveryStep<Value: Sendable>(
        until deadline: ContinuousClock.Instant?, stepsRemaining: Int,
        operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        guard let deadline else { return try await operation() }
        // Reserve time for later spellings even if the detail endpoint or an
        // earlier alias ignores cancellation. A fast reply leaves its time
        // for the remaining candidates. Ordinary text queries have no deadline.
        let budget = ContinuousClock.now.duration(to: deadline) / max(1, stepsRemaining)
        let result: Result<Value, any Error>? = await optionalCatalogLookup(budget: budget) {
            do { return .success(try await operation()) }
            catch { return .failure(error) }
        }
        try Task.checkCancellation()
        guard let result else { throw URLError(.timedOut) }
        return try result.get()
    }

    private static func recoverAfterFirstSearchOutage(
        _ known: KnownTitle, service: any MetadataProvider, query: String, aliases: [String], type: MediaType?, year: Int?,
        localYear: Int?, releaseYears: ClosedRange<Int>?, language: String?
    ) async throws -> Lookup? {
        // Keep one deadline after the failed first page, but don't let an
        // optional detail read or early spelling spend all of it.
        let deadline = ContinuousClock.now + verifiedTitleRecoveryBudget
        try Task.checkCancellation()
        do {
            let detail = try await verifiedTitleRecoveryStep(until: deadline, stepsRemaining: aliases.count + 1) {
                try await lookupKnownTitle(known, service: service, year: known.year)
            }
            if let exact = detail {
                return Lookup(result: .init(items: [exact], page: 1, totalPages: 1, totalResults: 1),
                              query: exact.title, isExactIdentityMatch: true)
            }
        } catch MetadataProviderError.unsupportedIdentifier {
            // This provider can still find the release by title.
        } catch {
            try Task.checkCancellation()
            guard isTransientAliasFailure(error) else { throw error }
        }
        for (index, alias) in aliases.enumerated() {
            try Task.checkCancellation()
            var result: MetadataSearchResult
            do {
                result = try await verifiedTitleRecoveryStep(until: deadline, stepsRemaining: aliases.count - index) {
                    try await service.search(query: alias, type: type, page: 1,
                        year: year, language: language, onCatalogPreview: nil)
                }
            } catch {
                try Task.checkCancellation()
                guard permitsPartialResults(after: error), isTransientAliasFailure(error) else { throw error }
                continue
            }
            result.items = items(result.items, matchingType: type, year: localYear, releaseYears: releaseYears)
            // Leave ambiguity and wrong editions unresolved, rather
            // than attaching the requested episode to another show.
            if exactSpotlight(in: result.items, query: query)?.year == known.year {
                return Lookup(result: ranked(result, query: query), query: alias)
            }
        }
        try Task.checkCancellation()
        return nil
    }

    private static func permitsPartialResults(after error: any Error) -> Bool {
        !(error is YAWFCatalogError) && !(error is CancellationError) && (error as? URLError)?.code != .cancelled
    }

    static func canKeepCatalogPreview(after error: any Error) -> Bool {
        permitsPartialResults(after: error) && isTransientAliasFailure(error)
    }

    private static func isTransientAliasFailure(_ error: any Error) -> Bool {
        if let transport = error as? URLError {
            return transport.code == .timedOut || transport.code == .networkConnectionLost
        }
        if case .httpError(let status, _) = error as? TMDBError {
            return (500...599).contains(status)
        }
        if case .httpError(let status, _) = error as? OMDbError {
            return (500...599).contains(status)
        }
        return false
    }

    private static func lookupKnownTitle(_ known: KnownTitle, service: any MetadataProvider,
                                         year: Int?) async throws -> MediaPreview? {
        try await lookupIMDbDetail(known.imdbID, service: service, type: known.type, year: year)
    }

    private static func lookupExplicitTitle(_ id: String, service: any MetadataProvider, type: MediaType?,
                                            year: Int?, page: Int) async throws -> Lookup {
        var firstFailure: (any Error)?
        if page == 1 {
            let kinds = type.map { [$0] } ?? [.movie, .series]
            let deadline = ContinuousClock.now + verifiedTitleRecoveryBudget
            for (index, kind) in kinds.enumerated() {
                do {
                    let exact = try await verifiedTitleRecoveryStep(until: deadline, stepsRemaining: kinds.count - index) {
                        try await lookupIMDbDetail(id, service: service, type: kind, year: year)
                    }
                    if let exact {
                        return Lookup(result: .init(items: [exact], page: 1, totalPages: 1, totalResults: 1),
                                      query: exact.title, isExactIdentityMatch: true)
                    }
                } catch {
                    try Task.checkCancellation()
                    // Trying another type can recover a missing or delayed
                    // row. It cannot substitute for catalog access.
                    guard permitsAlternateIMDbType(after: error) else { throw error }
                    firstFailure = firstFailure ?? error
                }
            }
        }
        if let firstFailure { throw firstFailure }
        return Lookup(result: .init(items: [], page: page, totalPages: 1, totalResults: 0),
                      query: id, isExactIdentityMatch: true)
    }

    private static func lookupTMDBLink(_ link: TMDBTitleLink, service: any MetadataProvider, type: MediaType?,
                                       year: Int?, releaseYears: ClosedRange<Int>?, page: Int) async throws -> Lookup {
        func empty() -> Lookup { .init(result: .init(items: [], page: page, totalPages: 1, totalResults: 0),
                                      query: link.canonicalURL, isExactIdentityMatch: true) }
        guard page == 1, type == nil || link.type == type else { return empty() }
        let item: MediaItem
        do {
            let deadline = ContinuousClock.now + verifiedTitleRecoveryBudget
            item = try await verifiedTitleRecoveryStep(until: deadline, stepsRemaining: 1) {
                try await service.getDetail(id: link.providerID, type: link.type)
            }
        } catch OMDbError.notFound {
            return empty()
        } catch TMDBError.notFound {
            return empty()
        } catch MetadataProviderError.unsupportedIdentifier {
            throw AppError.unknown("This catalog can’t open TMDb links. Try an IMDb link or search by title.")
        }
        try Task.checkCancellation()
        guard link.matches(type: item.type, identifier: item.id, catalogID: item.tmdbId),
              year == nil || item.year == year, releaseYears.map({ range in item.year.map(range.contains) == true }) ?? true,
              !titleKey(item.title).isEmpty else { return empty() }
        let id = IMDbIdentifierPolicy.canonicalMediaID(from: item.id, type: link.type) ?? link.providerID
        let row = MediaPreview(id: id, type: item.type, title: item.title, year: item.year, posterPath: item.posterPath,
            backdropPath: item.backdropPath, imdbRating: item.imdbRating, tmdbId: link.id,
            catalogOriginalTitle: item.catalogOriginalTitle)
        return .init(result: .init(items: [row], page: 1, totalPages: 1, totalResults: 1),
                     query: item.title, isExactIdentityMatch: true)
    }

    private static func permitsAlternateIMDbType(after error: any Error) -> Bool {
        guard permitsPartialResults(after: error) else { return false }
        switch error {
        case TMDBError.unauthorized, TMDBError.rateLimited, OMDbError.unauthorized:
            return false
        case TMDBError.httpError(let status, _), OMDbError.httpError(let status, _):
            return ![401, 403, 429].contains(status)
        default:
            return true
        }
    }

    private static func lookupIMDbDetail(_ imdbID: String, service: any MetadataProvider,
                                         type: MediaType, year: Int?) async throws -> MediaPreview? {
        guard let id = IMDbIdentifierPolicy.canonicalMediaID(imdbID: imdbID, type: type) else { return nil }
        try Task.checkCancellation()
        let item: MediaItem
        do {
            item = try await service.getDetail(id: id, type: type)
        } catch OMDbError.notFound {
            return nil
        } catch TMDBError.notFound {
            return nil
        }
        try Task.checkCancellation()
        guard item.type == type, IMDbIdentifierPolicy.appScopedID(in: item.id) == imdbID,
              year == nil || item.year == year, !titleKey(item.title).isEmpty else { return nil }
        return MediaPreview(id: id, type: item.type, title: item.title, year: item.year,
                            posterPath: item.posterPath, backdropPath: item.backdropPath,
                            imdbRating: item.imdbRating, tmdbId: item.tmdbId,
                            catalogOriginalTitle: item.catalogOriginalTitle)
    }
}
