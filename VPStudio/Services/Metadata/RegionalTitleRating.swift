import Foundation
import Observation

/// A local catalog rating describes a title in one market. It does not grant
/// playback permission or replace a server's profile restrictions.
struct TitleRatingTarget: Equatable, Sendable {
    let type: MediaType
    let tmdbID: Int
    let imdbID: String?
    let region: CatalogLocale.Region

    init?(item: MediaItem, preview: MediaPreview, configuration: MetadataProviderConfiguration) {
        guard configuration.yawfCatalog == nil, configuration.hasTMDb,
              item.type == preview.type, let id = item.tmdbId, id > 0,
              preview.tmdbId == nil || preview.tmdbId == id else { return nil }

        // A /find artwork candidate is not proof of an IMDb cross-reference.
        // Collect every asserted identity; the billing response must confirm it.
        var expectedIMDb: String?
        for raw in [item.id, preview.id] {
            let key = raw.lowercased()
            if key == "\(item.type.rawValue)-tmdb-\(id)" { continue }
            guard !key.hasPrefix("movie-") || item.type == .movie,
                  !key.hasPrefix("series-") || item.type == .series,
                  let imdb = IMDbIdentifierPolicy.appScopedID(in: key),
                  expectedIMDb == nil || expectedIMDb == imdb else { return nil }
            expectedIMDb = imdb
        }
        type = item.type
        tmdbID = id
        imdbID = expectedIMDb
        region = configuration.catalogLocale.region
    }
}

struct RegionalTitleRating: Equatable, Sendable {
    let region: CatalogLocale.Region
    let codes: [String]

    var display: String { codes.joined(separator: " / ") }
    var accessibilityLabel: String {
        let description = codes.count == 1 ? "Content rating" : "Content ratings vary by release"
        return "\(description) in \(region.title): \(codes.joined(separator: ", "))"
    }
}

struct TitleBilling: Sendable {
    let cast: [TitleCastMember]
    var rating: RegionalTitleRating?
}

/// A new accepted detail gets its own destination, even on A → B → A.
/// A late response can only update the visit that made the request.
@MainActor @Observable
final class TitleRatingVisit {
    let id = UUID()
    let target: TitleRatingTarget
    private(set) var billing: TitleBilling?
    var rating: RegionalTitleRating? { billing?.rating }

    init(target: TitleRatingTarget) { self.target = target }

    func load(using provider: any MetadataProvider) async throws -> [TitleCastMember] {
        if let billing { return billing.cast }
        var result = try await provider.getTitleBilling(for: target)
        try Task.checkCancellation()
        if result.rating?.region != target.region { result.rating = nil }
        billing = result
        return result.cast
    }
}

/// The outer title ID owns all appended results. Optional sections may omit
/// their redundant ID. Reject contradicting IDs and never cross markets.
struct TMDBTitleBillingResponse: Decodable, Sendable {
    private struct Ratings: Decodable, Sendable {
        struct Entry: Decodable, Sendable {
            struct Release: Decodable, Sendable { let certification: String? }
            let iso31661: String
            let releaseDates: [Release]?
            let rating: String?
        }
        let id: Int?
        let results: [Entry]
    }

    let id: Int
    let credits: TMDBTitleCastResponse?
    private let external: ExternalIds?
    private let imdbId: String?
    private let releaseDates: Ratings?
    private let contentRatings: Ratings?

    private enum CodingKeys: CodingKey { case id, credits, externalIds, imdbId, releaseDates, contentRatings }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(Int.self, forKey: .id)
        credits = try? values.decode(TMDBTitleCastResponse.self, forKey: .credits)
        external = try? values.decode(ExternalIds.self, forKey: .externalIds)
        imdbId = try? values.decode(String.self, forKey: .imdbId)
        releaseDates = try? values.decode(Ratings.self, forKey: .releaseDates)
        contentRatings = try? values.decode(Ratings.self, forKey: .contentRatings)
    }

    func rating(for target: TitleRatingTarget) -> RegionalTitleRating? {
        guard id == target.tmdbID, external?.id == nil || external?.id == id,
              let section = target.type == .movie ? releaseDates : contentRatings,
              section.id == nil || section.id == id, section.results.count <= 256 else { return nil }
        if let expected = target.imdbID {
            guard IMDbIdentifierPolicy.normalizedID(from: external?.imdbId) == expected,
                  imdbId == nil || IMDbIdentifierPolicy.normalizedID(from: imdbId) == expected else { return nil }
        }
        var codes: Set<String> = []
        for entry in section.results where entry.iso31661 == target.region.rawValue {
            let values: [String]
            if target.type == .movie {
                guard let releases = entry.releaseDates, releases.count <= 256 else { return nil }
                values = releases.compactMap(\.certification)
            } else {
                values = [entry.rating].compactMap { $0 }
            }
            for value in values {
                let code = value.trimmingCharacters(in: .whitespaces)
                guard !code.isEmpty, code.uppercased() != "N/A" else { continue }
                guard code.utf8.count <= 16, code.contains(where: { $0.isLetter || $0.isNumber }),
                      code.allSatisfy({ $0.isLetter || $0.isNumber || " +-".contains($0) }) else { return nil }
                codes.insert(code)
            }
        }
        // A market can list more than one cut. Don't choose the first, rank
        // unfamiliar rating systems, or attribute one cut's label to all.
        guard (1...3).contains(codes.count) else { return nil }
        return RegionalTitleRating(region: target.region, codes: codes.sorted())
    }
}
