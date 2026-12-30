import CoreGraphics
import Foundation

enum DiscoverCatalogKind: String, CaseIterable, Identifiable, Sendable {
    case trendingMovies
    case trendingShows
    case popularMovies
    case topRatedMovies
    case nowPlayingMovies
    case upcomingMovies

    var id: String { rawValue }

    var rowID: String {
        switch self {
        case .trendingMovies: return "trending-movies"
        case .trendingShows: return "trending-shows"
        case .popularMovies: return "popular-movies"
        case .topRatedMovies: return "top-rated-movies"
        case .nowPlayingMovies: return "now-playing-movies"
        case .upcomingMovies: return "upcoming-movies"
        }
    }

    var title: String {
        title(for: .live)
    }

    var mediaType: MediaType { self == .trendingShows ? .series : .movie }

    func isAvailable(for semantics: MetadataDiscoverySemantics) -> Bool {
        semantics != .unavailable && (self != .upcomingMovies || semantics == .live)
    }

    func usesRanking(for semantics: MetadataDiscoverySemantics) -> Bool {
        semantics == .live && (self == .trendingMovies || self == .trendingShows)
    }

    func railTitle(for semantics: MetadataDiscoverySemantics) -> String {
        guard usesRanking(for: semantics) else { return title(for: semantics) }
        return self == .trendingShows ? "Top 10 TV Shows" : "Top 10 Movies"
    }

    func fetch(using provider: any MetadataProvider, page: Int) async throws -> MetadataSearchResult {
        switch self {
        case .trendingMovies, .trendingShows:
            return try await provider.getTrending(type: mediaType, timeWindow: .week, page: page)
        case .popularMovies:
            return try await provider.getCategory(.popular, type: .movie, page: page)
        case .topRatedMovies:
            return try await provider.getCategory(.topRated, type: .movie, page: page)
        case .nowPlayingMovies:
            return try await provider.getCategory(.nowPlaying, type: .movie, page: page)
        case .upcomingMovies:
            return try await provider.getCategory(.upcoming, type: .movie, page: page)
        }
    }

    func title(for semantics: MetadataDiscoverySemantics) -> String {
        if semantics == .curatedSnapshot {
            switch self {
            case .trendingMovies: return "Featured Movies"
            case .trendingShows: return "Featured Series"
            case .popularMovies: return "Featured Collection"
            case .topRatedMovies: return "IMDb Favorites"
            case .nowPlayingMovies: return "Featured Recent"
            case .upcomingMovies: return "Upcoming"
            }
        }
        switch self {
        case .trendingMovies: return "Trending Now"
        case .trendingShows: return "Trending TV Shows"
        case .popularMovies: return "Popular"
        case .topRatedMovies: return "Top Rated"
        case .nowPlayingMovies: return "Now Playing"
        case .upcomingMovies: return "Upcoming"
        }
    }

    var symbol: String {
        switch self {
        case .trendingMovies: return "flame"
        case .trendingShows: return "tv"
        case .popularMovies: return "star"
        case .topRatedMovies: return "trophy"
        case .nowPlayingMovies: return "film"
        case .upcomingMovies: return "calendar.badge.clock"
        }
    }
}

enum DiscoverCatalogPreferencesPolicy {
    static let storageKey = "discover.catalog.enabled_ids"
    static let defaultKinds = Set(DiscoverCatalogKind.allCases)

    static var defaultStorageValue: String {
        encoded(defaultKinds)
    }

    static func enabledKinds(from rawValue: String) -> Set<DiscoverCatalogKind> {
        let ids = rawValue
            .split(separator: ",")
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let kinds = Set(ids.compactMap(DiscoverCatalogKind.init(rawValue:)))
        return kinds.isEmpty ? defaultKinds : kinds
    }

    static func encoded(_ kinds: Set<DiscoverCatalogKind>) -> String {
        DiscoverCatalogKind.allCases
            .filter { kinds.contains($0) }
            .map(\.rawValue)
            .joined(separator: ",")
    }

    static func selection(afterToggling kind: DiscoverCatalogKind, in current: Set<DiscoverCatalogKind>) -> Set<DiscoverCatalogKind> {
        var next = current
        if next.contains(kind) {
            next.remove(kind)
        } else {
            next.insert(kind)
        }
        return next.isEmpty ? current : next
    }
}

enum DiscoverErrorActionPolicy {
    enum RetryBehavior: Equatable {
        case dismissOnly
        case refreshAndDismiss
    }

    static func retryBehavior(isSetupError: Bool) -> RetryBehavior {
        isSetupError ? .dismissOnly : .refreshAndDismiss
    }
}

enum DiscoverLayoutPolicy {
    static let heroHeight: CGFloat = 560
    /// Between Home's sections (B8, adopted 2026-12-21; was 28).
    static let homeColumnSpacing: CGFloat = 20
    /// A leading banner is the column's first row (no spacing above it), so
    /// Home's top scroll anchor moves to an overlay instead of a column row.
    static func topAnchorIsOverlay(bannerLeads: Bool) -> Bool { bannerLeads }
    /// Added to the viewport inset below, which already clears the window edge.
    /// The tab bar hangs outside the window and needs no room in here.
    static let bottomContentPadding: CGFloat = VPSpace.roomy
    static let bottomViewportInset: CGFloat = 132

    static func heroHeight(viewportHeight: CGFloat, hasContinueWatching: Bool, accessibilitySize: Bool) -> CGFloat {
        guard !accessibilitySize, viewportHeight.isFinite, viewportHeight > 0 else { return heroHeight }
        // A cinematic first screen: the banner takes about half the window
        // when Continue Watching follows (its whole rail still fits below),
        // and about two thirds otherwise, with the next shelf peeking in.
        return hasContinueWatching
            ? min(heroHeight, max(340, viewportHeight * 0.5))
            : min(heroHeight, max(380, viewportHeight * 0.64))
    }

}

enum DiscoverHeroRotationPolicy {
    static let autoplayStorageKey = "discover.hero.autoplay_enabled"

    static func shouldRotate(count: Int, autoplayEnabled: Bool, voiceOver: Bool, reduceMotion: Bool) -> Bool {
        count > 1 && autoplayEnabled && !voiceOver && !reduceMotion
    }

    static func nextIndex(current: Int, count: Int) -> Int {
        guard count > 1, current >= 0, current < count - 1 else { return 0 }
        return current + 1
    }
}

enum DiscoverSetupSurfacePolicy {
    enum NoticePlacement: Equatable {
        case hidden
        case beforeContent
        case afterContinueWatching
        case afterSavedList(UserLibraryEntry.ListType)
    }

    static func noticePlacement(
        hasNotice: Bool,
        hasContinueWatching: Bool,
        suppressSetupSurface: Bool,
        lastVisibleSavedList: UserLibraryEntry.ListType? = nil
    ) -> NoticePlacement {
        guard hasNotice, !suppressSetupSurface else { return .hidden }
        if let lastVisibleSavedList { return .afterSavedList(lastVisibleSavedList) }
        return hasContinueWatching ? .afterContinueWatching : .beforeContent
    }
}
