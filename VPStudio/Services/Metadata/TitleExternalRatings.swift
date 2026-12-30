import Foundation

/// IMDb, Rotten Tomatoes and Metacritic scores for one title, as YAWF Stream
/// shows them beside the title. A score OMDb leaves out, or sends as "N/A",
/// stays nil and is never displayed.
struct TitleExternalRatings: Sendable, Equatable {
    var imdb: Double?
    var rottenTomatoesPercent: Int?
    var metascore: Int?

    static let empty = Self()

    var isEmpty: Bool { imdb == nil && rottenTomatoesPercent == nil && metascore == nil }

    /// One display badge. `value` is the visible text and `label` the source.
    struct Score: Identifiable, Equatable, Sendable {
        enum Source: String, Sendable { case imdb, rottenTomatoes, metacritic }
        let source: Source
        let value: String
        var id: Source { source }

        var label: String {
            switch source {
            case .imdb: "IMDb"
            case .rottenTomatoes: "Rotten Tomatoes"
            case .metacritic: "Metacritic"
            }
        }

        var accessibilityLabel: String { "\(label) \(value)" }
    }

    /// Visible badges in YAWF's order (IMDb, Rotten Tomatoes, Metacritic).
    /// `fallbackIMDb` fills IMDb from the cached detail when this lookup has
    /// no IMDb value of its own.
    func scores(fallbackIMDb: Double? = nil) -> [Score] {
        var scores: [Score] = []
        let imdbText = MediaRatingPolicy.displayText(imdb ?? fallbackIMDb)
        if !imdbText.isEmpty { scores.append(.init(source: .imdb, value: imdbText)) }
        if let rottenTomatoesPercent {
            scores.append(.init(source: .rottenTomatoes, value: "\(rottenTomatoesPercent)%"))
        }
        if let metascore { scores.append(.init(source: .metacritic, value: String(metascore))) }
        return scores
    }

    // MARK: - OMDb parsing (same rules as YAWF Stream's OMDb client)

    /// `imdbRating` as a decimal, `Ratings[Source == "Rotten Tomatoes"].Value`
    /// as one whole percentage ("85%"), and `Metascore` (or the Metacritic
    /// rating, "85/100") as a whole number, each within 0–100. Anything else
    /// is dropped rather than shown: "85/100" is not a Rotten Tomatoes score,
    /// and "85.5%" isn't one either.
    static func fromOMDb(imdbRating: String?, ratings: [(source: String, value: String)],
                         metascore: String?) -> Self {
        Self(imdb: MediaRatingPolicy.normalizedOMDbIMDbRating(imdbRating),
             rottenTomatoesPercent: rottenTomatoesPercent(in: ratings),
             metascore: wholeScore(metascore)
                ?? wholeScore(ratings.first(where: { $0.source == "Metacritic" })?.value))
    }

    static func rottenTomatoesPercent(in ratings: [(source: String, value: String)]) -> Int? {
        guard let entry = ratings.first(where: { $0.source == "Rotten Tomatoes" }) else { return nil }
        let trimmed = entry.value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasSuffix("%") else { return nil }
        return score(trimmed.dropLast())
    }

    /// "85" or "85/100".
    static func wholeScore(_ value: String?) -> Int? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        if trimmed.hasSuffix("/100") { return score(trimmed.dropLast(4)) }
        return score(Substring(trimmed))
    }

    /// One to three ASCII digits, 0–100.
    private static func score(_ text: Substring) -> Int? {
        guard (1...3).contains(text.count), text.allSatisfy({ $0.isASCII && $0.isNumber }),
              let value = Int(text), (0...100).contains(value) else { return nil }
        return value
    }

    // MARK: - YAWF server (`GET /api/omdb/:imdbId` → `{ "ratings": { … } | null }`)

    struct YAWFServerResponse: Decodable {
        struct Ratings: Decodable {
            let imdbRating: Double?
            let rtPercent: Double?
            let metascore: Double?
        }
        let ratings: Ratings?

        var externalRatings: TitleExternalRatings {
            guard let ratings else { return .empty }
            return TitleExternalRatings(
                imdb: MediaRatingPolicy.normalizedIMDbRating(ratings.imdbRating),
                rottenTomatoesPercent: Self.percent(ratings.rtPercent),
                metascore: Self.percent(ratings.metascore))
        }

        private static func percent(_ value: Double?) -> Int? {
            guard let value, value.isFinite, (0...100).contains(value), value == value.rounded() else { return nil }
            return Int(value)
        }
    }
}

/// Reads the scores for the title page. OMDb is used when a key is set (the
/// request is the one the detail page already made, so it is normally served
/// from the shared OMDb cache); Server Mode asks the YAWF server, which holds
/// the household's OMDb key. Neither present means no external scores.
enum TitleExternalRatingsLookup {
    enum Source: Equatable, Sendable {
        case omdb(apiKey: String)
        case yawfServer(YAWFCatalogAccess)
    }

    static func source(for configuration: MetadataProviderConfiguration) -> Source? {
        #if DEBUG && targetEnvironment(simulator)
        // Seeded QA titles use fixture metadata; never reach a live provider.
        if FunctionalSimulatorQA.isEnabled { return nil }
        #endif
        if let access = configuration.yawfCatalog { return .yawfServer(access) }
        if let key = configuration.omdbApiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
            return .omdb(apiKey: key)
        }
        return nil
    }

    static func imdbID(for item: MediaItem?) -> String? {
        guard let item else { return nil }
        return IMDbIdentifierPolicy.appScopedID(in: item.id)
    }

    /// `session` lets a test's URL protocol harness answer (nil in the app).
    static func load(imdbID: String, source: Source, session: URLSession? = nil) async -> TitleExternalRatings? {
        switch source {
        case .omdb(let apiKey):
            return try? await OMDbService(apiKey: apiKey, session: session).getExternalRatings(imdbID: imdbID)
        case .yawfServer(let access):
            let response = try? await access.read(.omdbRatings(imdbID), as: TitleExternalRatings.YAWFServerResponse.self)
            return response?.externalRatings
        }
    }
}
