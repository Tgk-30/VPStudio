import Foundation

/// Regional listings are a browse facet, never a playback source. Preserve the
/// provider IDs per medium: a TV-only add-on isn't a movie subscription.
struct StreamingService: Identifiable, Hashable, Sendable {
    struct Provider: Decodable, Sendable {
        let providerId: Int
        let providerName: String
        let displayPriority: Int?
        var logoPath: String? = nil
    }

    let id: String
    let name: String
    let movies: [Int]
    let series: [Int]
    let priority: Int
    /// The JustWatch provider mark TMDB publishes with the listing, if any.
    var logoPath: String? = nil

    func providers(for type: MediaType) -> [Int] { type == .movie ? movies : series }

    /// Only a plain TMDB image path becomes a logo; anything else falls back to the name.
    var logoURL: URL? {
        guard let logoPath, logoPath.hasPrefix("/"), (6...96).contains(logoPath.utf8.count),
              logoPath.utf8.dropFirst().allSatisfy({
                  (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 46 || $0 == 95
              }),
              ["jpg", "jpeg", "png", "webp"].contains(logoPath.split(separator: ".").last?.lowercased() ?? "")
        else { return nil }
        return MediaArtworkURLPolicy.url(for: logoPath, legacyTMDBSizePath: "w300")
    }

    var universes: [ServiceUniverse] {
        (ServiceUniverse.catalog[id == "Apple TV" ? "Apple TV+" : id] ?? []).filter(\.valid)
    }

    private static let featured = ["Netflix", "Disney+", "Max", "Paramount+", "Hulu", "Prime Video",
        "Apple TV+", "Peacock", "Crunchyroll", "Crave", "MUBI", "BritBox", "Starz", "Shudder", "Tubi"]
    private static let aliases = [
        "Disney Plus": "Disney+", "HBO Max": "Max",
        "Amazon Prime Video": "Prime Video", "Amazon Prime Video with Ads": "Prime Video",
        "Netflix Standard with Ads": "Netflix", "Paramount Plus": "Paramount+",
        "Paramount Plus Premium": "Paramount+", "Paramount Plus Essential": "Paramount+",
        "Peacock Premium": "Peacock", "Peacock Premium Plus": "Peacock",
        "Apple TV Plus": "Apple TV+", "Tubi TV": "Tubi"
    ]

    static func directory(movies: [Provider], series: [Provider]) throws -> [Self] {
        var groups: [String: (movies: Set<Int>, series: Set<Int>, priority: Int)] = [:]
        var identities: [Int: String] = [:]
        // Prefer the canonical listing's mark (Netflix over Netflix with Ads).
        var logos: [String: (rank: (Int, Int), path: String)] = [:]
        for (rows, isMovie) in [(movies, true), (series, false)] {
            guard rows.count <= 2_000 else { throw URLError(.cannotParseResponse) }
            for row in rows {
                let label = row.providerName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard row.providerId > 0, CatalogText.valid(label) else { continue }
                let name = aliases[label] ?? label
                if let existing = identities[row.providerId], existing != name { throw URLError(.cannotParseResponse) }
                identities[row.providerId] = name
                var group = groups[name] ?? ([], [], .max)
                if isMovie { group.movies.insert(row.providerId) } else { group.series.insert(row.providerId) }
                group.priority = min(group.priority, row.displayPriority ?? .max)
                groups[name] = group
                if let path = row.logoPath {
                    // A plan tier's mark ("Paramount Plus Premium") reads as a different service.
                    let tier = ["Premium", "Essential", "Standard", "with Ads"].contains { label.contains($0) }
                    let rank = (aliases[label] == nil ? 0 : tier ? 2 : 1, row.displayPriority ?? .max)
                    if logos[name].map({ rank < $0.rank }) ?? true { logos[name] = (rank, path) }
                }
            }
        }
        return groups.map { name, row in
            Self(id: name, name: name == "Max" ? "HBO Max" : name, movies: row.movies.sorted(),
                 series: row.series.sorted(), priority: row.priority, logoPath: logos[name]?.path)
        }.sorted {
            (featured.firstIndex(of: $0.id) ?? .max, $0.priority, $0.name) <
            (featured.firstIndex(of: $1.id) ?? .max, $1.priority, $1.name)
        }
    }

    func matches(_ query: String) -> Bool {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty || name.localizedCaseInsensitiveContains(text)
            || Self.aliases.contains { $0.value == id && $0.key.localizedCaseInsensitiveContains(text) }
    }

    // These start a company search, not an assertion that a studio's full
    // catalog is licensed here. Only a selected TMDB result filters titles.
    var suggestedStudios: [String] {
        switch id {
        case "Disney+": ["Marvel Studios", "Lucasfilm", "Pixar", "Walt Disney Animation", "National Geographic", "20th Century"]
        case "Paramount+": ["Paramount Pictures", "CBS Studios", "Nickelodeon", "Showtime", "MTV"]
        case "Max": ["HBO", "Warner Bros.", "DC Studios", "Cartoon Network", "Adult Swim", "Discovery"]
        case "Hulu": ["FX Productions", "20th Television", "ABC Signature", "Searchlight Pictures"]
        case "Netflix": ["Netflix Animation", "Netflix Studios", "Shondaland", "Studio Dragon"]
        case "Prime Video": ["Amazon MGM Studios", "Amazon Studios", "Metro-Goldwyn-Mayer"]
        case "Peacock": ["Universal Pictures", "NBC", "DreamWorks Animation", "Illumination", "Focus Features"]
        case "Crunchyroll": ["Toei Animation", "MAPPA", "Bones", "Madhouse", "ufotable"]
        case "Apple TV+", "Apple TV": ["Apple Studios", "Apple Original Films"]
        default: []
        }
    }

    var collections: [(String, [String])] {
        FranchiseBrand.all.first { $0.services.contains(id) }?.collections ?? []
    }
}

/// A service's hub, like Marvel or Star Wars on Disney+. Its titles are the
/// service's own regional listings narrowed to these TMDB production credits
/// (or keywords), so a universe never claims rights the listing lacks.
struct ServiceUniverse: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    /// Where the titles come from, shown under the name.
    let credit: String
    var companies: [Int] = []
    var keywords: [Int] = []
    /// Related watch-order slugs from the franchise directory.
    var guides: [String] = []

    var valid: Bool {
        CatalogText.slug(id) && CatalogText.valid(name) && !(companies.isEmpty && keywords.isEmpty)
            && (companies + keywords).count <= 16 && (companies + keywords).allSatisfy { $0 > 0 }
    }

    // IDs checked against themoviedb.org company and keyword pages on 2026-12-19.
    static let catalog: [String: [Self]] = [
        "Disney+": [
            Self(id: "marvel", name: "Marvel", credit: "Marvel Studios", companies: [420, 7505], guides: ["marvel"]),
            Self(id: "star-wars", name: "Star Wars", credit: "Lucasfilm", companies: [1], guides: ["star-wars", "indiana-jones"]),
            Self(id: "pixar", name: "Pixar", credit: "Pixar", companies: [3], guides: ["pixar", "toy-story"]),
            Self(id: "disney", name: "Disney", credit: "Walt Disney Pictures & Animation", companies: [2, 6125],
                 guides: ["tron", "pirates-of-the-caribbean", "percy-jackson", "narnia"]),
            Self(id: "national-geographic", name: "National Geographic", credit: "National Geographic", companies: [7521]),
            Self(id: "20th-century", name: "20th Century", credit: "20th Century Studios", companies: [25, 127928],
                 guides: ["avatar", "alien", "predator", "planet-of-the-apes"]),
        ],
        "Max": [
            Self(id: "hbo", name: "HBO", credit: "HBO", companies: [3268], guides: ["game-of-thrones", "the-last-of-us"]),
            Self(id: "dc", name: "DC", credit: "DC Studios", companies: [9993, 128064, 184898], guides: ["dc"]),
            Self(id: "warner-bros", name: "Warner Bros.", credit: "Warner Bros. Pictures", companies: [174],
                 guides: ["wizarding-world", "middle-earth", "dune", "matrix", "monsterverse"]),
            Self(id: "studio-ghibli", name: "Studio Ghibli", credit: "Studio Ghibli", companies: [10342]),
            Self(id: "cartoon-network", name: "Cartoon Network", credit: "Cartoon Network Studios", companies: [7899]),
        ],
        "Paramount+": [
            Self(id: "paramount", name: "Paramount", credit: "Paramount Pictures", companies: [4],
                 guides: ["star-trek", "mission-impossible", "top-gun", "transformers", "a-quiet-place", "sonic"]),
            Self(id: "nickelodeon", name: "Nickelodeon", credit: "Nickelodeon", companies: [2348, 4859], guides: ["tmnt"]),
            Self(id: "cbs", name: "CBS", credit: "CBS Studios", companies: [1081], guides: ["star-trek"]),
            Self(id: "showtime", name: "Showtime", credit: "Showtime", companies: [148935], guides: ["dexter"]),
        ],
        "Hulu": [
            Self(id: "fx", name: "FX", credit: "FX Productions", companies: [15990]),
            Self(id: "searchlight", name: "Searchlight", credit: "Searchlight Pictures", companies: [43, 127929]),
            Self(id: "20th-century", name: "20th Century", credit: "20th Century Studios", companies: [25, 127928],
                 guides: ["alien", "predator"]),
        ],
        "Netflix": [
            Self(id: "netflix-originals", name: "Netflix Originals", credit: "Produced by Netflix", companies: [178464],
                 guides: ["stranger-things", "the-witcher", "dark"]),
            Self(id: "netflix-animation", name: "Netflix Animation", credit: "Netflix Animation Studios", companies: [171251],
                 guides: ["arcane", "castlevania"]),
        ],
        "Prime Video": [
            Self(id: "amazon-mgm", name: "Amazon MGM Studios", credit: "Amazon MGM Studios", companies: [20580, 210099],
                 guides: ["the-boys", "invincible", "fallout", "jack-ryan"]),
            Self(id: "mgm", name: "MGM", credit: "Metro-Goldwyn-Mayer", companies: [21], guides: ["rocky", "stargate"]),
            Self(id: "james-bond", name: "James Bond", credit: "EON Productions", companies: [7576], guides: ["james-bond"]),
        ],
        "Peacock": [
            Self(id: "universal", name: "Universal", credit: "Universal Pictures", companies: [33],
                 guides: ["jurassic", "fast-furious", "bourne", "back-to-the-future"]),
            Self(id: "dreamworks", name: "DreamWorks", credit: "DreamWorks Animation", companies: [521],
                 guides: ["shrek", "kung-fu-panda", "how-to-train-your-dragon", "madagascar"]),
            Self(id: "illumination", name: "Illumination", credit: "Illumination", companies: [6704], guides: ["despicable-me"]),
            Self(id: "blumhouse", name: "Blumhouse", credit: "Blumhouse Productions", companies: [3172],
                 guides: ["the-purge", "five-nights-at-freddys"]),
        ],
        "Apple TV+": [
            Self(id: "apple-studios", name: "Apple Originals", credit: "Apple Studios", companies: [194232]),
        ],
        "Crunchyroll": [
            Self(id: "anime", name: "Anime", credit: "TMDB anime keyword", keywords: [210024],
                 guides: ["attack-on-titan", "one-piece", "jujutsu-kaisen", "demon-slayer"]),
            Self(id: "toei", name: "Toei Animation", credit: "Toei Animation", companies: [5542], guides: ["dragon-ball", "one-piece"]),
            Self(id: "mappa", name: "MAPPA", credit: "MAPPA", companies: [21444], guides: ["jujutsu-kaisen"]),
            Self(id: "ufotable", name: "ufotable", credit: "ufotable", companies: [5887], guides: ["demon-slayer", "fate"]),
        ],
        "Starz": [
            Self(id: "lionsgate", name: "Lionsgate", credit: "Lionsgate", companies: [1632],
                 guides: ["john-wick", "hunger-games", "saw"]),
        ],
        "AMC+": [
            Self(id: "amc", name: "AMC", credit: "AMC Studios", companies: [23242], guides: ["the-walking-dead", "breaking-bad"]),
        ],
    ]
}

/// Editorial relationships, independent of regional rights. Match these
/// sections against the latest directory; new unassigned guides stay visible.
struct FranchiseBrand: Identifiable, Sendable {
    let id: String
    let services: [String]
    let collections: [(String, [String])]

    func matches(_ text: String) -> Bool {
        ([id] + services).contains {
            $0.localizedCaseInsensitiveContains(text)
                || $0.replacingOccurrences(of: "+", with: " Plus").localizedCaseInsensitiveContains(text)
        }
    }

    struct Section: Identifiable {
        let id: String
        let guides: [FranchiseGuide]
    }

    static func sections(in directory: [FranchiseGuide], brandID: String?, search: String) -> [Section] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let byID = Dictionary(uniqueKeysWithValues: directory.map { ($0.id, $0) })
        var related = Set<String>()
        for brand in all where brandID == nil || brandID == brand.id {
            var sections = [Section]()
            for (name, ids) in brand.collections {
                let include = query.isEmpty || brand.matches(query) || name.localizedCaseInsensitiveContains(query)
                if include { related.formUnion(ids) }
                if brandID != nil {
                    let rows = ids.compactMap { byID[$0] }.filter { include || $0.name.localizedCaseInsensitiveContains(query) }
                    if !rows.isEmpty { sections.append(Section(id: name, guides: rows)) }
                }
            }
            if brandID != nil { return sections }
        }
        let rows = directory.filter { query.isEmpty || related.contains($0.id) || $0.name.localizedCaseInsensitiveContains(query) }
        return rows.isEmpty ? [] : [Section(id: "", guides: rows)]
    }

    static let all: [Self] = [
        Self(id: "Disney+", services: ["Disney+"], collections: [
            ("Marvel Studios", ["marvel"]),
            ("Lucasfilm", ["star-wars", "indiana-jones"]),
            ("Pixar", ["pixar", "toy-story"]),
            ("Disney", ["tron", "pirates-of-the-caribbean", "percy-jackson", "narnia"]),
            ("20th Century", ["avatar", "alien", "predator", "planet-of-the-apes", "ice-age", "die-hard", "kingsman", "independence-day", "taken"])
        ]),
        Self(id: "Paramount+", services: ["Paramount+"], collections: [
            ("Paramount", ["star-trek", "mission-impossible", "top-gun", "transformers", "a-quiet-place", "sonic", "cloverfield", "paranormal-activity", "scream"]),
            ("Series & spin-offs", ["yellowstone", "dexter", "halo", "tmnt"])
        ]),
        Self(id: "HBO Max", services: ["Max"], collections: [
            ("DC Studios", ["dc"]),
            ("Warner Bros.", ["wizarding-world", "middle-earth", "dune", "matrix", "monsterverse",
                              "mad-max", "conjuring", "it", "oceans", "lethal-weapon", "mortal-kombat",
                              "final-destination", "nightmare-on-elm-street", "lego", "pacific-rim"]),
            ("HBO", ["game-of-thrones", "the-last-of-us"])
        ]),
        Self(id: "Hulu", services: ["Hulu"], collections: [
            ("Series", ["the-x-files", "buffy", "simpsons", "bleach"]), ("Sci-fi & horror", ["alien", "predator", "hellraiser"])
        ]),
        Self(id: "Netflix", services: ["Netflix"], collections: [
            ("Netflix series", ["stranger-things", "the-witcher", "dark", "peaky-blinders", "karate-kid"]),
            ("Animation", ["arcane", "castlevania", "devil-may-cry", "one-piece", "evangelion"])
        ]),
        Self(id: "Prime Video", services: ["Prime Video"], collections: [
            ("Amazon originals", ["the-boys", "invincible", "fallout", "jack-ryan", "jack-reacher"]),
            ("MGM", ["james-bond", "rocky", "stargate"])
        ]),
        Self(id: "Peacock", services: ["Peacock"], collections: [
            ("Universal", ["jurassic", "fast-furious", "bourne", "back-to-the-future", "jaws", "the-mummy",
                            "the-purge", "chucky", "five-nights-at-freddys", "super-mario"]),
            ("DreamWorks & Illumination", ["shrek", "kung-fu-panda", "how-to-train-your-dragon", "despicable-me", "madagascar"])
        ]),
        Self(id: "Crunchyroll", services: ["Crunchyroll"], collections: [
            ("Anime", ["attack-on-titan", "one-piece", "jujutsu-kaisen", "demon-slayer", "dragon-ball",
                        "naruto", "my-hero-academia", "gundam", "fate", "hunter-x-hunter", "fullmetal-alchemist",
                        "ghost-in-the-shell", "jojo", "sailor-moon"])
        ]),
        Self(id: "Lionsgate", services: ["Starz", "Lionsgate+", "Lionsgate Play"], collections: [
            ("Lionsgate", ["john-wick", "hunger-games", "saw", "the-expendables", "twilight"])
        ]),
        Self(id: "AMC+", services: ["AMC+", "AMC Plus"], collections: [
            ("AMC", ["the-walking-dead", "breaking-bad"])
        ]),
        Self(id: "BBC", services: ["BBC iPlayer", "BritBox"], collections: [
            ("BBC", ["doctor-who", "peaky-blinders"])
        ]),
        Self(id: "Sony Pictures", services: ["Sony Pictures Core", "Sony Liv", "Sony Pictures"], collections: [
            ("Sony Pictures", ["ghostbusters", "jumanji", "men-in-black", "bad-boys", "the-equalizer",
                                "hotel-transylvania", "resident-evil", "twisted-metal"])
        ]),
    ]
}

struct CatalogStudio: Identifiable, Hashable, Decodable, Sendable {
    let id: Int
    let name: String
    let originCountry: String?

    var label: String {
        guard let originCountry, originCountry.count == 2, CatalogText.valid(originCountry) else { return name }
        return name + " · " + originCountry
    }
}

enum CatalogText {
    static func valid(_ value: String) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && value.utf8.count <= 512
            && !value.unicodeScalars.contains { $0.properties.generalCategory == .control || (0x202A...0x202E).contains($0.value) }
    }

    static func slug(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 180 && value.utf8.allSatisfy {
            (97...122).contains($0) || (48...57).contains($0) || $0 == 45
        }
    }
}

struct FranchiseGuide: Decodable, Hashable, Identifiable, Sendable {
    struct Order: Decodable, Hashable, Identifiable, Sendable {
        let id: String
        let name: String
    }
    let id: String
    let name: String
    let orders: [Order]
    var valid: Bool {
        CatalogText.slug(id) && CatalogText.valid(name) && !orders.isEmpty && orders.count <= 32
            && Set(orders.map(\.id)).count == orders.count
            && orders.allSatisfy { CatalogText.valid($0.name) && CatalogText.slug($0.id) }
    }
}

struct FranchiseTimeline: Decodable, Sendable {
    enum Importance: String, Decodable, Sendable {
        case essential, recommended, optional, skippable, unknown

        init(from decoder: Decoder) throws {
            // A new or malformed optional rating must not hide the full order.
            let raw = try? decoder.singleValueContainer().decode(String.self)
            self = raw.flatMap(Self.init(rawValue:)) ?? .unknown
        }
    }

    struct Entry: Decodable, Identifiable, Equatable, Sendable {
        let position: Int
        let titleId: String
        let title: String
        let kind: String
        let season: Int?
        let releaseDate: String?
        let continuityId: String?
        var importance: Importance? = nil
        var id: Int { position }
        var year: String? { releaseDate.flatMap { ReleaseCalendarDay(rawValue: $0).map { String($0.year) } } }
    }

    enum Length: CaseIterable, Sendable {
        case full, highlights, essentials

        func includes(_ row: Entry) -> Bool {
            switch self {
            case .full: true
            case .highlights: row.importance == .essential || row.importance == .recommended
            case .essentials: row.importance == .essential
            }
        }
    }

    struct Plan {
        let rows: [Entry]
        let lengths: [Length]
        let length: Length
        let total: Int
        private let counts: [Length: Int]

        init(items: [Entry], continuity: String?, length: Length) {
            let scoped = continuity.map { id in items.filter { $0.continuityId == id } } ?? items
            let essential = scoped.count { $0.importance == .essential }
            let highlights = essential + scoped.count { $0.importance == .recommended }
            total = scoped.count
            counts = [.full: scoped.count, .highlights: highlights, .essentials: essential]
            // Never offer identical cuts or an empty filter.
            var choices: [Length] = [.full]
            if highlights > essential && highlights < scoped.count { choices.append(.highlights) }
            if essential > 0 && essential < scoped.count { choices.append(.essentials) }
            lengths = choices
            let requested = length == .highlights && highlights == essential ? Length.essentials : length
            let selected = choices.contains(requested) ? requested : .full
            self.length = selected
            rows = selected == .full ? scoped : scoped.filter(selected.includes)
        }

        func count(_ length: Length) -> Int { counts[length, default: 0] }
    }

    struct Sequence: Decodable, Sendable {
        let id: String
        let items: [Entry]
    }
    struct Continuity: Decodable, Sendable {
        let id: String
        let name: String
    }
    let id: String
    let revision = UUID()
    let order: Sequence
    let continuities: [Continuity]
    let stories: [FranchiseStory]
    private let searchKeys: [String]

    private enum CodingKeys: String, CodingKey { case id, order, continuities, routes }

    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        id = try data.decode(String.self, forKey: .id)
        order = try data.decode(Sequence.self, forKey: .order)
        continuities = try data.decode([Continuity].self, forKey: .continuities)
        // Index once on the directory actor, not on every keypress or scroll.
        guard order.items.count <= 2_000 else { throw URLError(.dataLengthExceedsMaximum) }
        searchKeys = order.items.map { row in
            guard CatalogText.valid(row.title) else { return "" }
            let name = Self.words(row.title)
            var key = " " + name + " " + name.replacingOccurrences(of: " ", with: "")
            if let year = row.year { key += " " + year }
            if let season = row.season {
                key += " season \(season) s\(season) " + String(format: "s%02ld", season)
                if season == 0 { key += " specials" }
            }
            return key + " "
        }
        if let routes = try? data.superDecoder(forKey: .routes) {
            stories = FranchiseStory.decode(from: routes, entries: order.items)
        } else {
            stories = []
        }
    }

    private static func words(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                     locale: Locale(identifier: "en_US_POSIX"))
            .filter { $0 != "’" && $0 != "'" }
            .split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }

    func find(_ query: String) -> [Entry] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return order.items }
        guard text.utf8.count <= 512 else { return [] }
        if text.hasPrefix("#") {
            guard let step = Int(text.dropFirst()) else { return [] }
            return order.items.filter { $0.position == step }
        }
        let words = Self.words(text).split(separator: " ")
        let tokens = words.map { token in
            // A season number or S2 must not find S20.
            token.last?.isNumber == true ? " \(token) " : String(token)
        }
        guard !tokens.isEmpty else { return [] }
        let matches = order.items.indices.compactMap { index in
            tokens.allSatisfy { searchKeys[index].contains($0) } ? order.items[index] : nil
        }
        // A making-of film can mention the exact season in its title. Prefer
        // the actual season, but still allow a search for the film by name.
        for (word, number) in zip(words, words.dropFirst()) where word == "season" {
            guard let season = Int(number) else { continue }
            let exact = matches.filter { $0.season == season }
            if !exact.isEmpty { return exact }
        }
        return matches
    }

    func counterpart(of row: Entry) -> Entry? {
        let matches = order.items.filter {
            $0.titleId == row.titleId && $0.kind == row.kind && $0.season == row.season
        }
        return matches.count == 1 ? matches.first : nil
    }

    func validate(for guide: FranchiseGuide, orderID: String) throws {
        guard id == guide.id, order.id == orderID, order.items.count <= 2_000,
              continuities.count <= 200, Set(continuities.map(\.id)).count == continuities.count,
              continuities.allSatisfy({ CatalogText.valid($0.name) && CatalogText.slug($0.id) }),
              Set(order.items.map(\.position)).count == order.items.count,
              order.items.allSatisfy({ row in
                  row.position > 0 && CatalogText.valid(row.title) && CatalogText.slug(row.titleId)
                      && row.season.map { (0...10_000).contains($0) } != false
              }) else { throw URLError(.cannotParseResponse) }
    }
}

struct GuideTitle: Decodable, Sendable {
    let id: String
    let title: String
    let tmdbId: Int?
    let tmdbType: String?
    let imdbId: String?
    let releaseDate: String?
    let kind: String

    struct Membership: Decodable, Sendable { let id: String }
    let franchises: [Membership]
    var posterUrl: Poster? = nil

    /// Keep only a TMDB asset key. Neither the publisher's URL nor its
    /// choice of download size becomes a destination for the image loader.
    struct Poster: Decodable, Sendable {
        let path: String?

        init(from decoder: Decoder) throws {
            let prefix = "https://image.tmdb.org/t/p/w500/"
            guard let value = try? decoder.singleValueContainer().decode(String.self),
                  value.hasPrefix(prefix), value.hasSuffix(".jpg") else { path = nil; return }
            let key = value.dropFirst(prefix.count).dropLast(4)
            guard (1...100).contains(key.utf8.count), key.utf8.allSatisfy({
                (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
            }) else { path = nil; return }
            path = "/\(key).jpg"
        }
    }

    func preview(for entry: FranchiseTimeline.Entry, in guideID: String, allowsTMDB: Bool) throws -> MediaPreview {
        guard franchises.contains(where: { $0.id == guideID }), id == entry.titleId, CatalogText.valid(title), kind == entry.kind,
              tmdbType == "tv" || tmdbType == "movie",
              tmdbType == "tv" || entry.season == nil else { throw URLError(.cannotParseResponse) }
        let type: MediaType = tmdbType == "tv" ? .series : .movie
        let key: String
        if allowsTMDB, let tmdbId, tmdbId > 0 {
            key = "\(type.rawValue)-tmdb-\(tmdbId)"
        } else if let imdb = IMDbIdentifierPolicy.normalizedID(from: imdbId) {
            key = "\(type.rawValue)-omdb-\(imdb)"
        } else { throw URLError(.resourceUnavailable) }
        var result = MediaPreview(id: key, type: type, title: title,
            year: releaseDate.flatMap { ReleaseCalendarDay(rawValue: $0)?.year },
            posterPath: posterUrl?.path, backdropPath: nil, imdbRating: nil, tmdbId: allowsTMDB ? tmdbId : nil)
        result.seasonNumber = entry.season
        result.requestsExactGuideSeason = entry.season != nil
        return result
    }
}

/// No profile, search, account, or library data goes to the guide provider.
/// Only fixed public paths and checked guide/title IDs are requested.
actor FranchiseDirectory {
    private let session: URLSession
    private var retryAfter: Date?
    private var recent: [Date] = []
    init(session: URLSession? = nil) {
        self.session = session ?? URLSession(configuration: URLSessionConfiguration.ephemeral.gated(.metadata))
    }

    func list() async throws -> [FranchiseGuide] {
        struct Directory: Decodable { let franchises: [FranchiseGuide] }
        let response: Directory = try await fetch("franchises")
        var seen = Set<String>()
        guard response.franchises.count <= 2_000 else { throw URLError(.dataLengthExceedsMaximum) }
        let guides = response.franchises.filter { $0.valid && seen.insert($0.id).inserted }
        guard !guides.isEmpty || response.franchises.isEmpty else { throw URLError(.cannotParseResponse) }
        return guides.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func timeline(_ guide: FranchiseGuide, order: String) async throws -> FranchiseTimeline {
        guard guide.valid, guide.orders.contains(where: { $0.id == order }) else { throw URLError(.badURL) }
        let value: FranchiseTimeline = try await fetch("franchises/\(guide.id)", order: order)
        try value.validate(for: guide, orderID: order)
        return value
    }

    func resolve(_ entry: FranchiseTimeline.Entry, in guideID: String, allowsTMDB: Bool) async throws -> MediaPreview {
        guard CatalogText.slug(entry.titleId) else { throw URLError(.badURL) }
        let result: GuideTitle = try await fetch("titles/\(entry.titleId)")
        return try result.preview(for: entry, in: guideID, allowsTMDB: allowsTMDB)
    }

    private func fetch<T: Decodable & Sendable>(_ path: String, order: String? = nil) async throws -> T {
        try Task.checkCancellation()
        let now = Date()
        recent.removeAll { now.timeIntervalSince($0) >= 60 }
        guard recent.count < 60, retryAfter.map({ now >= $0 }) ?? true else { throw URLError(.resourceUnavailable) }
        recent.append(now)
        let query = order.map { "order=\($0)&lang=en" } ?? "lang=en"
        guard let url = URL(string: "https://watchlist.wxlter.dev/api/v1/\(path)?\(query)") else { throw URLError(.badURL) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await BoundedHTTPResponseLoader.data(for: request, session: session,
            redirectPolicy: .never, isolatesSensitiveRequest: true, maximumBytes: 2_097_152)
        guard let http = response as? HTTPURLResponse, http.url == url else { throw URLError(.badServerResponse) }
        if http.statusCode == 429 {
            retryAfter = now.addingTimeInterval(max(1, Double(http.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 60))
        }
        guard http.statusCode == 200 else { throw URLError(.badServerResponse) }
        try Task.checkCancellation()
        return try JSONDecoder().decode(T.self, from: data)
    }
}
