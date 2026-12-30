import Foundation

enum SettingsCategory: String, CaseIterable, Sendable, Equatable, Identifiable {
    case connect
    case watch
    case discover
    case library
    case about

    var id: String { rawValue }

    /// Display title shown as the section header in the Settings list.
    var title: String {
        switch self {
        case .connect:
            return "Connect"
        case .watch:
            return "Watch"
        case .discover:
            // Journey J6: no Settings section called "Discover"; what remains here is the look.
            return "Display"
        case .library:
            return "Library"
        case .about:
            return "About"
        }
    }

    /// Subtitle shown below the title in the section header to explain the category.
    var subtitle: String {
        switch self {
        case .connect:
            return "Accounts, providers, and API keys"
        case .watch:
            return "Playback, quality, and subtitles"
        case .discover:
            return "Appearance and layout"
        case .library:
            return "Downloads and local content"
        case .about:
            return "App info, health, and data"
        }
    }
}

enum SettingsDestination: String, CaseIterable, Sendable, Identifiable {
    case debrid
    case debridCloud
    case yawfStream
    case indexers
    case metadata
    case ai
    case trakt
    case simkl
    case imdbImport
    case player
    case subtitles
    case appearance
    case environments
    case library
    case downloads
    case privacy
    case resetData
    case testMode

    var id: String { rawValue }

    var title: String {
        switch self {
        case .debrid:
            return "Streaming Providers (Debrid)"
        case .debridCloud:
            return "Debrid Cloud"
        case .yawfStream:
            return "YAWF Stream Server"
        case .indexers:
            return "Search Providers"
        case .metadata:
            return "Movie & TV Metadata"
        case .ai:
            return "AI Recommendations"
        case .trakt:
            return "Trakt"
        case .simkl:
            return "Simkl"
        case .imdbImport:
            return "IMDb Import"
        case .player:
            return "Playback"
        case .subtitles:
            return "Subtitles"
        case .appearance:
            return "Appearance"
        case .environments:
            return "Environments"
        case .library:
            return "Library"
        case .downloads:
            return "Downloads"
        case .privacy:
            return "Privacy & Data"
        case .resetData:
            return "Reset All Data"
        case .testMode:
            return "Test Mode"
        }
    }

    var icon: String {
        switch self {
        case .debrid:
            return "cloud"
        case .debridCloud:
            return "cloud.fill"
        case .yawfStream:
            return "server.rack"
        case .indexers:
            return "magnifyingglass.circle"
        case .metadata:
            return "film"
        case .ai:
            return "brain"
        case .trakt:
            return "arrow.triangle.2.circlepath"
        case .simkl:
            return "arrow.triangle.2.circlepath.circle"
        case .imdbImport:
            return "film.stack"
        case .player:
            return "play.circle"
        case .subtitles:
            return "captions.bubble"
        case .appearance:
            return "paintpalette"
        case .environments:
            return "mountain.2"
        case .library:
            return "books.vertical"
        case .downloads:
            return "arrow.down.circle"
        case .privacy:
            return "hand.raised"
        case .resetData:
            return "trash"
        case .testMode:
            return "flame"
        }
    }

    var summary: String {
        switch self {
        case .debrid:
            return "Connect and prioritize debrid providers so streams can resolve reliably."
        case .debridCloud:
            return "Check account status, browse transfers, and share or import YAWF Stream hash lists."
        case .yawfStream:
            return "Connect a YAWF Stream or legacy DebridStreamer server for unified search and resolution."
        case .indexers:
            return "Add search providers so VPStudio can find sources quickly."
        case .metadata:
            return "Choose catalog language and release region, or set up OMDb and TMDB for titles, artwork and ratings."
        case .ai:
            return "Choose and configure your AI provider for personalized recommendations and rating help."
        case .trakt:
            return "Connect Trakt to sync watch history, ratings, and watchlist."
        case .simkl:
            return "Simkl sync isn’t available. Remove the sign-in saved on this device."
        case .imdbImport:
            return "Import your IMDb watchlist, ratings, and watch history from CSV exports."
        case .player:
            return "Choose the player, controls, stream quality and episode behavior."
        case .subtitles:
            return "Choose audio and subtitle languages, timing, style and automatic search."
        case .appearance:
            return "Customize themes, accents, native glass, typography and catalog layout."
        case .environments:
            return "Import and control immersive environment assets."
        case .library:
            return "Browse your locally saved and imported content."
        case .downloads:
            return "View and manage your downloaded episodes and movies."
        case .privacy:
            return "Choose which outside connections VPStudio may make: Standard, Full Local or Offline."
        case .resetData:
            return "Permanently erase all settings, credentials, and local data."
        case .testMode:
            return "Visual QA: preview all screens with mock data, no credentials required."
        }
    }

    var category: SettingsCategory {
        switch self {
        case .debrid, .debridCloud, .yawfStream, .indexers, .metadata, .ai, .trakt, .simkl, .imdbImport:
            return .connect
        case .player, .subtitles, .environments:
            // Environments are where a viewer looks for them: with watching (journey J6).
            return .watch
        case .appearance:
            return .discover
        case .library, .downloads:
            return .library
        case .privacy, .resetData:
            return .about
        case .testMode:
            return .about
        }
    }

    /// Whether this destination represents a service that requires explicit user
    /// configuration (API key, credentials, provider setup) to function.
    /// Destinations that work out-of-the-box with sensible defaults are not essential.
    var isEssential: Bool {
        switch self {
        case .debrid, .indexers, .metadata, .ai, .trakt:
            return true
        case .debridCloud, .yawfStream, .player, .subtitles, .appearance, .environments, .library, .downloads, .privacy, .resetData, .imdbImport, .testMode, .simkl:
            return false
        }
    }

    /// Listed when Settings is browsed. Library and Downloads repeat their tabs and Test Mode
    /// has its own Developer heading (journey J6); all three stay reachable by Search settings
    /// and Quick Jump.
    var showsInBrowseList: Bool {
        switch self {
        case .library, .downloads, .testMode: false
        default: true
        }
    }

    var searchTokens: [String] {
        switch self {
        case .debrid:
            return ["realdebrid", "all debrid", "premiumize", "offcloud", "torbox", "token", "provider"]
        case .debridCloud:
            return ["cloud", "account", "premium", "expiry", "realdebrid", "torbox", "premiumize",
                    "transfer lists", "hashlist", "dshl1", "copy", "export", "paste"]
        case .yawfStream:
            return ["yawf", "yawf stream", "debridstreamer", "server", "self hosted", "remote", "unified"]
        case .indexers:
            return ["torznab", "jackett", "prowlarr", "zilean", "stremio", "search"]
        case .metadata:
            return ["omdb", "tmdb", "imdb", "metadata", "movie database", "api key", "catalog language", "release region", "locale", "yawf"]
        case .ai:
            return ["openai", "anthropic", "ollama", "openrouter", "llm", "assistant", "ratings", "recommendations", "local", "on-device", "mlx", "download model", "qwen", "phi", "llama"]
        case .trakt:
            return ["watch history", "watchlist", "oauth", "scrobble"]
        case .simkl:
            return ["simkl", "oauth", "authorization", "disconnect", "cleanup", "cleanup-only"]
        case .imdbImport:
            return ["imdb", "import", "csv", "watchlist", "ratings", "watch history", "export"]
        case .player:
            return ["playback", "player", "quality", "stream", "hdr", "audio", "hardware"]
        case .subtitles:
            return ["opensubtitles", "caption", "language", "font", "preferred audio language", "default subtitles", "subtitle offset", "delay",
                    "use my style for ass and ssa", "subtitle style"]
        case .appearance:
            return ["theme", "accent", "density", "text size", "corners", "glass", "motion", "poster", "poster ratings",
                    "ratings on posters", "hide ratings", "IMDb scores", "hero", "customization", "navigation",
                    "sidebar", "labels", "menu order", "start screen", "hide tabs",
                    "smart preloading", "preload banners", "home banners", "low data mode", "metered connections"]
        case .environments:
            return ["immersive", "skybox", "hdri", "usdz", "reality"]
        case .library:
            return ["saved", "imported", "collection", "local"]
        case .downloads:
            return ["offline", "saved episodes", "downloaded movies"]
        case .privacy:
            return ["privacy", "offline mode", "full local", "network", "connections", "airplane", "no internet", "telemetry"]
        case .resetData:
            return ["erase", "delete all", "factory reset", "wipe"]
        case .testMode:
            return ["test", "qa", "preview", "visual", "mock", "debug"]
        }
    }

    func matches(_ normalizedQuery: String) -> Bool {
        guard !normalizedQuery.isEmpty else { return true }

        if self == .player, PlaybackSettingsRoute.match(normalizedQuery) != nil { return true }

        let terms = normalizedQuery
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)

        let haystack = ([title, summary] + searchTokens)
            .joined(separator: " ")
            .lowercased()

        return terms.allSatisfy { haystack.contains($0) }
    }
}

struct SettingsDestinationGroup: Equatable, Sendable, Identifiable {
    var id: SettingsCategory { category }
    let category: SettingsCategory
    let destinations: [SettingsDestination]
}

enum SettingsNavigationCatalog {
    /// True when this binary was compiled with the DEBUG flag.
    ///
    /// Exposed as a value rather than used only as `#if` so the release-shaped behavior
    /// stays reachable from tests, which always build in Debug.
    static let isDebugBuild: Bool = {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }()

    /// Internal tooling that must never ship in a Release build.
    ///
    /// Test Mode is visual QA — it previews every screen with mock data and no credentials —
    /// so a shipping user reaching it would land in a fake app. Gating it here (rather than
    /// removing the enum case) keeps every exhaustive `switch` intact while making the
    /// destination unreachable: it is filtered out of the Settings list *and* refused when
    /// resolved from a persisted or deep-linked raw value.
    static let debugOnlyDestinations: Set<SettingsDestination> = [.testMode]

    /// Every destination the app defines, before build-configuration filtering.
    static let allDestinations: [SettingsDestination] = [
        .debrid,
        .debridCloud,
        .yawfStream,
        .indexers,
        .metadata,
        .ai,
        .trakt,
        .simkl,
        .imdbImport,
        .player,
        .subtitles,
        .appearance,
        .environments,
        .library,
        .downloads,
        .privacy,
        .resetData,
        .testMode,
    ]

    /// Destinations reachable in this build.
    static let orderedDestinations: [SettingsDestination] = destinations(
        includingDebugOnly: isDebugBuild
    )

    /// The destination list a build of the given flavor exposes. Parameterized so a Debug
    /// test run can assert what a Release build would actually show.
    static func destinations(includingDebugOnly: Bool) -> [SettingsDestination] {
        guard !includingDebugOnly else { return allDestinations }
        return allDestinations.filter { !debugOnlyDestinations.contains($0) }
    }

    /// Destinations that require explicit user setup to function.
    /// Used as the denominator for configuration health scoring.
    static var essentialDestinations: [SettingsDestination] {
        orderedDestinations.filter(\.isEssential)
    }

    static func destination(from rawValue: String?) -> SettingsDestination? {
        destination(from: rawValue, includingDebugOnly: isDebugBuild)
    }

    /// Resolves a persisted or deep-linked raw value. Debug-only destinations are refused
    /// outside Debug so a raw value saved by a QA build cannot reopen internal tooling
    /// after the user upgrades to a Release build.
    static func destination(
        from rawValue: String?,
        includingDebugOnly: Bool
    ) -> SettingsDestination? {
        guard let rawValue, !rawValue.isEmpty,
              let destination = SettingsDestination(rawValue: rawValue) else { return nil }
        guard includingDebugOnly || !debugOnlyDestinations.contains(destination) else { return nil }
        return destination
    }

    static func groups(matching query: String) -> [SettingsDestinationGroup] {
        let normalizedQuery = query
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        return SettingsCategory.allCases.compactMap { category in
            let filtered = orderedDestinations.filter { destination in
                destination.category == category && destination.matches(normalizedQuery)
            }

            guard !filtered.isEmpty else { return nil }
            return SettingsDestinationGroup(category: category, destinations: filtered)
        }
    }
}
