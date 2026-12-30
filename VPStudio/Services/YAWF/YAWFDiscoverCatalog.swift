import Foundation

enum YAWFDiscoveryAudience: Equatable, Sendable {
    case full
    case moviesOnly

    func allows(_ kind: DiscoverCatalogKind) -> Bool {
        self == .full || (kind != .trendingShows && kind != .upcomingMovies)
    }

    func collectionTitle(for kind: DiscoverCatalogKind) -> String? {
        guard self == .moviesOnly else { return nil }
        switch kind {
        case .trendingMovies: return "Popular Movies"
        case .popularMovies: return "Family Movies"
        case .nowPlayingMovies: return "Animated Movies"
        case .topRatedMovies: return "Top Rated Movies"
        case .trendingShows, .upcomingMovies: return nil
        }
    }
}

struct YAWFDiscoveryHome: Sendable {
    let audience: YAWFDiscoveryAudience
    let rails: [DiscoverCatalogKind: [MediaPreview]]
    let hero: MediaPreview?

    var featuredTitles: [MediaPreview] {
        let trending = (rails[.trendingMovies] ?? []) + (rails[.trendingShows] ?? [])
        // The validated server pick outranks its artwork. Only choose a
        // native fallback when the response did not nominate a hero.
        guard let lead = hero
            ?? trending.first(where: { $0.backdropURL != nil })
            ?? trending.first(where: { $0.posterURL != nil })
            ?? trending.first else { return [] }
        var titles = [lead]
        var seen = Set([lead.id])
        for title in trending where seen.insert(title.id).inserted {
            titles.append(title)
            if titles.count == 5 { break }
        }
        return titles
    }
}

extension YAWFCatalogProvider {
    func discoveryAudience() async throws -> YAWFDiscoveryAudience {
        let response: DiscoveryIdentity = try await access.read(.catalogIdentity)
        if response.session.isKid || response.session.maturityMax?.isEmpty == false { return .moviesOnly }
        return .full
    }

    func discoveryHome() async throws -> YAWFDiscoveryHome {
        // Read the same authenticated home as the Mac, including its
        // certification-capped substitutes, not six independent categories.
        async let currentAudience = discoveryAudience()
        async let currentHome: HomePayload = access.read(.discoverHome)
        let (audience, payload) = try await (currentAudience, currentHome)
        try Task.checkCancellation()
        let wireRails: [DiscoverCatalogKind: [Title]] = [
            .trendingMovies: payload.trendingMovies, .trendingShows: payload.trendingTV,
            .popularMovies: payload.popularMovies, .topRatedMovies: payload.topRatedMovies,
            .nowPlayingMovies: payload.nowPlayingMovies, .upcomingMovies: payload.upcomingMovies,
        ]
        var rails: [DiscoverCatalogKind: [MediaPreview]] = [:]
        for (kind, rows) in wireRails {
            guard rows.count <= 100, audience.allows(kind) || rows.isEmpty else { throw YAWFStreamError.invalidResponse }
            var seen = Set<String>()
            rails[kind] = try rows.compactMap { row in
                guard row.type == kind.mediaType else { throw YAWFStreamError.invalidResponse }
                let preview = try row.preview()
                return seen.insert(preview.id).inserted ? preview : nil
            }
        }
        let hero: MediaPreview?
        if let wireHero = payload.hero {
            let reference = try wireHero.preview()
            // Use the validated row, not a separate set of hero fields.
            let trending = (rails[.trendingMovies] ?? []) + (rails[.trendingShows] ?? [])
            guard let selected = trending.first(where: { $0.id == reference.id }) else { throw YAWFStreamError.invalidResponse }
            hero = selected
        } else { hero = nil }
        return .init(audience: audience, rails: rails, hero: hero)
    }

    func collection(kind: DiscoverCatalogKind, audience: YAWFDiscoveryAudience, page: Int) async throws -> MetadataSearchResult {
        guard audience.allows(kind) else { throw YAWFCatalogError.accessDenied }
        if audience == .moviesOnly {
            switch kind {
            case .popularMovies, .nowPlayingMovies:
                // These Home shelves are Family and Animation on a capped
                // profile. The generic category endpoints mean something else.
                return try await discover(type: .movie, filters: .init(genreId: kind == .popularMovies ? 10751 : 16, page: page))
            case .trendingMovies, .topRatedMovies:
                break
            case .trendingShows, .upcomingMovies:
                throw YAWFCatalogError.accessDenied
            }
        }
        return try await kind.fetch(using: self, page: page)
    }

    private struct DiscoveryIdentity: Decodable {
        struct Session: Decodable {
            let isKid: Bool
            let maturityMax: String?
        }
        let session: Session
    }

    private struct HomePayload: Decodable {
        let hero: Title?
        let trendingMovies: [Title]
        let trendingTV: [Title]
        let popularMovies: [Title]
        let topRatedMovies: [Title]
        let nowPlayingMovies: [Title]
        let upcomingMovies: [Title]
    }
}
