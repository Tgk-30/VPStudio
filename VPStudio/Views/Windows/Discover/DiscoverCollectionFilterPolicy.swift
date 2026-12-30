import Foundation

enum DiscoverCollectionErrorPolicy {
    static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    static func message(for error: Error) -> String {
        guard let network = error as? URLError else { return IndexerLogSanitizer.displayMessage(for: error) }
        switch network.code {
        case .notConnectedToInternet: return "You're offline. Reconnect to the internet and try again."
        case .timedOut: return "The catalog took too long to respond. Try again."
        case .cannotConnectToHost, .cannotFindHost, .networkConnectionLost:
            return "The catalog connection was interrupted. Check your connection and try again."
        case .userAuthenticationRequired: return "Your catalog credentials were rejected. Check them in Settings."
        default: return "The catalog couldn't complete this request. Try again."
        }
    }
}

struct DiscoverCollectionFilterChip: Identifiable {
    let id: String
    let title: String
}

struct DiscoverCollectionFilterDraft: Equatable, Sendable {
    var type: MediaType
    var genreIDs: Set<Int> = []
    var yearFrom: Int?
    var yearTo: Int?
    var minimumRating: Double?
    var minimumVotes: Int?
    var maximumRuntime: Int?
    var originalLanguage: String?
    var sort: DiscoverFilters.SortOption = .popularityDesc

    static let languages = [
        (code: "en", title: "English"), (code: "ja", title: "Japanese"),
        (code: "ko", title: "Korean"), (code: "es", title: "Spanish"),
        (code: "fr", title: "French"), (code: "de", title: "German"),
        (code: "hi", title: "Hindi"),
    ]

    static var maximumYear: Int { Calendar(identifier: .gregorian).component(.year, from: Date()) + 5 }

    func normalized() throws -> Self {
        var result = self
        guard [yearFrom, yearTo].compactMap({ $0 }).allSatisfy({ (1800...Self.maximumYear).contains($0) }) else {
            throw ValidationError.year
        }
        if let lower = yearFrom, let upper = yearTo, lower > upper {
            result.yearFrom = upper
            result.yearTo = lower
        }
        guard genreIDs.count <= 100, genreIDs.allSatisfy({ $0 > 0 }),
              minimumRating.map({ $0.isFinite && (0...10).contains($0) }) ?? true,
              minimumVotes.map({ (0...1_000_000_000).contains($0) }) ?? true else { throw ValidationError.value }
        if type == .series { result.maximumRuntime = nil }
        guard result.maximumRuntime.map({ (1...1_440).contains($0) }) ?? true else { throw ValidationError.value }
        result.originalLanguage = originalLanguage?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if result.originalLanguage == "" { result.originalLanguage = nil }
        if let language = result.originalLanguage {
            guard language.utf8.count == 2, language.utf8.allSatisfy({ (97...122).contains($0) }) else {
                throw ValidationError.language
            }
        }
        return result
    }

    func isDefault(for kind: DiscoverCatalogKind) -> Bool { self == Self(type: kind.mediaType) }

    func request(page: Int) -> DiscoverFilters {
        var filters = DiscoverFilters(
            minRating: minimumRating, sortBy: sort, page: page,
            releaseDateGte: yearFrom.map { "\($0)-01-01" },
            releaseDateLte: yearTo.map { "\($0)-12-31" }, originalLanguage: originalLanguage
        )
        filters.genreIds = genreIDs.sorted()
        filters.minVotes = minimumVotes ?? (minimumRating == nil ? nil : 50)
        filters.maxRuntimeMinutes = type == .movie ? maximumRuntime : nil
        filters.usesCatalogSemantics = true
        return filters
    }

    func chips(for kind: DiscoverCatalogKind, genres: [Genre]) -> [DiscoverCollectionFilterChip] {
        var chips: [DiscoverCollectionFilterChip] = []
        if type != kind.mediaType { chips.append(.init(id: "type", title: type == .movie ? "Movies" : "TV Shows")) }
        for id in genreIDs.sorted() {
            chips.append(.init(id: "genre:\(id)", title: genres.first(where: { $0.id == id })?.name ?? "Genre \(id)"))
        }
        if let yearFrom { chips.append(.init(id: "from", title: "From \(yearFrom)")) }
        if let yearTo { chips.append(.init(id: "to", title: "Through \(yearTo)")) }
        if let minimumRating { chips.append(.init(id: "rating", title: "Catalog rating \(minimumRating.formatted())+")) }
        if let minimumVotes { chips.append(.init(id: "votes", title: "\(minimumVotes.formatted())+ votes")) }
        if let maximumRuntime, type == .movie { chips.append(.init(id: "runtime", title: "Up to \(maximumRuntime) min")) }
        if let originalLanguage {
            chips.append(.init(id: "language", title: Self.languages.first(where: { $0.code == originalLanguage })?.title ?? originalLanguage.uppercased()))
        }
        if sort != .popularityDesc { chips.append(.init(id: "sort", title: sort.displayName)) }
        return chips
    }

    func removing(_ id: String, kind: DiscoverCatalogKind) -> Self {
        var result = self
        switch id {
        case "type": result.type = kind.mediaType; result.genreIDs = []; result.maximumRuntime = nil
        case "from": result.yearFrom = nil
        case "to": result.yearTo = nil
        case "rating": result.minimumRating = nil
        case "votes": result.minimumVotes = nil
        case "runtime": result.maximumRuntime = nil
        case "language": result.originalLanguage = nil
        case "sort": result.sort = .popularityDesc
        default:
            if id.hasPrefix("genre:"), let genre = Int(id.dropFirst(6)) { result.genreIDs.remove(genre) }
        }
        return result
    }

    enum ValidationError: LocalizedError {
        case year, value, language
        var errorDescription: String? {
            switch self {
            case .year: return "Enter four-digit years from 1800 through \(DiscoverCollectionFilterDraft.maximumYear)."
            case .value: return "One or more filter values are outside the supported range."
            case .language: return "Choose a two-letter original-language code."
            }
        }
    }
}
