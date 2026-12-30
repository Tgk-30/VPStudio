import Foundation

enum SubtitleCatalogProvider: Equatable, Sendable {
    case openSubtitles
    case yawfStream

    init(stream: StreamInfo) {
        self = stream.isTrustedConfiguredServerURL || stream.recoveryContext?.effectiveResolutionAuthority == .yawfStream
            ? .yawfStream : .openSubtitles
    }

    var label: String { self == .yawfStream ? "YAWF Stream" : "OpenSubtitles" }
}

enum PlayerSubtitleCatalogCandidate: Identifiable {
    case direct(Subtitle)
    case server(YAWFSubtitleCatalogEntry)

    var subtitle: Subtitle {
        switch self {
        case .direct(let subtitle): subtitle
        case .server(let entry): entry.subtitle
        }
    }
    var id: String { subtitle.id }

    var playbackLibraryKey: ExternalSubtitleCatalogKey? {
        switch self {
        case .direct(let subtitle): .direct(subtitle)
        case .server(let entry): entry.playbackLibraryKey
        }
    }
}

/// A complete release-name match can break an otherwise equal tie. It
/// isn't a media hash, an episode identity, or proof of synchronization.
nonisolated struct SubtitleReleaseNameMatch {
    private static let videoExtensions: Set<String> = [
        "mkv", "mp4", "m4v", "mov", "avi", "divx", "webm", "m2ts", "mts", "ts", "wmv", "mpg", "mpeg", "flv"
    ]
    private static let releaseMarkers: Set<String> = [
        "webrip", "webdl", "bluray", "bdrip", "brrip", "remux", "hdtv", "dvdrip",
        "x264", "h264", "x265", "h265", "avc", "hevc", "av1", "xvid"
    ]
    private static let subtitleSuffixes: Set<String> = ["sdh", "hi", "cc", "forced"]
    private let release: [String]

    init?(videoFileName: String?) {
        guard let name = videoFileName.flatMap(Self.catalogName),
              Self.hasVideoExtension(name), let tokens = Self.releaseTokens(name) else { return nil }
        release = tokens
    }

    static func catalogName(_ value: String) -> String? {
        guard value.utf8.count <= 512, !value.contains("/"), !value.contains("\\"),
              !value.contains(":"), !value.contains("?"), !value.contains("="),
              !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }

    func matches(_ subtitle: Subtitle) -> Bool {
        let labels = [subtitle.fileName, subtitle.releaseName].compactMap { $0.flatMap(Self.catalogName) }
            .compactMap(Self.releaseTokens)
        guard !labels.isEmpty else { return false }
        let language = Self.words(subtitle.language)
        let languageTag = PlayerTitlePreferences.Track(name: "", language: subtitle.language).preferredLanguageIdentifier
        // Reject contradictory release names rather than preferring one
        // over a different explicit release named by the same result.
        return labels.allSatisfy { tokens in
            guard tokens.starts(with: release) else { return false }
            var remainder = Array(tokens.dropFirst(release.count))
            if let last = remainder.last, Self.subtitleSuffixes.contains(last) { remainder.removeLast() }
            guard !remainder.isEmpty else { return true }
            guard (1...3).contains(remainder.count), (1...3).contains(language.count) else { return false }
            if remainder == language { return true }
            guard let languageTag else { return false }
            // Canonicalize language aliases, but keep script and region
            // exact; a different dialect is not an exact release label.
            let suffix = PlayerTitlePreferences.Track(name: "", language: remainder.joined(separator: "-"))
            return suffix.preferredLanguageIdentifier == languageTag
        }
    }

    /// Stable partition: rank only verified filename matches. For every
    /// other result, keep the provider's own ordering and its file identity.
    static func prioritize<Result>(_ results: [Result], for videoFileName: String?,
                                   subtitle: (Result) -> Subtitle) -> [Result] {
        guard let matcher = Self(videoFileName: videoFileName) else { return results }
        var matching: [Result] = []
        var others: [Result] = []
        for result in results {
            if matcher.matches(subtitle(result)) { matching.append(result) }
            else { others.append(result) }
        }
        return matching + others
    }

    private static func hasVideoExtension(_ name: String) -> Bool {
        videoExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    private static func releaseTokens(_ name: String) -> [String]? {
        let stem = hasVideoExtension(name) || SubtitleFormat.parse(from: name).isSupportedSubtitle
            ? (name as NSString).deletingPathExtension : name
        let tokens = words(stem)
        guard tokens.count >= 5 else { return nil }
        var normalized: [String] = []
        // Treat alternate spellings of the same release marker as equal.
        // Don't normalize distinct cuts, codecs, resolutions, or groups.
        for token in tokens {
            switch (normalized.last, token) {
            case ("web"?, "dl"): normalized[normalized.count - 1] = "webdl"
            case ("web"?, "rip"): normalized[normalized.count - 1] = "webrip"
            case ("blu"?, "ray"): normalized[normalized.count - 1] = "bluray"
            default: normalized.append(token)
            }
        }
        return normalized.contains(where: releaseMarkers.contains) ? normalized : nil
    }

    private static func words(_ name: String) -> [String] {
        name.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

}

enum SubtitleCatalogLanguage: String, CaseIterable, Identifiable, Sendable {
    case preferred, english = "en", french = "fr", spanish = "es", german = "de"
    case portuguese = "pt-pt", brazilianPortuguese = "pt-br", italian = "it", japanese = "ja", korean = "ko"
    case czech = "cs", danish = "da", dutch = "nl", finnish = "fi", greek = "el", hungarian = "hu"
    case norwegian = "no", polish = "pl", romanian = "ro", russian = "ru", serbian = "sr", swedish = "sv", ukrainian = "uk"
    case simplifiedChinese = "zh-cn", traditionalChinese = "zh-tw", indonesian = "id", malay = "ms"
    case tagalog = "tl", thai = "th", vietnamese = "vi"
    case arabic = "ar", bengali = "bn", hebrew = "he", hindi = "hi", malayalam = "ml"
    case persian = "fa", tamil = "ta", telugu = "te", turkish = "tr", urdu = "ur"

    enum Group: String, CaseIterable, Identifiable, Sendable {
        case common, european, eastAndSoutheastAsian, southAndWestAsian

        var id: String { rawValue }

        var label: String {
            switch self {
            case .common: "Common"
            case .european: "More European Languages"
            case .eastAndSoutheastAsian: "East & Southeast Asia"
            case .southAndWestAsian: "South & West Asia"
            }
        }

        var choices: [SubtitleCatalogLanguage] {
            switch self {
            case .common: [.english, .french, .spanish, .german, .italian, .japanese, .portuguese, .brazilianPortuguese, .korean]
            case .european: [.czech, .danish, .dutch, .finnish, .greek, .hungarian, .norwegian, .polish,
                             .romanian, .russian, .serbian, .swedish, .ukrainian]
            case .eastAndSoutheastAsian: [.simplifiedChinese, .traditionalChinese, .indonesian, .malay, .tagalog, .thai, .vietnamese]
            case .southAndWestAsian: [.arabic, .bengali, .hebrew, .hindi, .malayalam, .persian, .tamil, .telugu, .turkish, .urdu]
            }
        }
    }

    var id: String { rawValue }

    var label: String {
        switch self {
        case .preferred: "Preferred languages"
        case .portuguese: "Portuguese (Portugal)"
        case .brazilianPortuguese: "Portuguese (Brazil)"
        case .simplifiedChinese: "Chinese (Simplified)"
        case .traditionalChinese: "Chinese (Traditional)"
        default: Locale.current.localizedString(forLanguageCode: rawValue) ?? rawValue
        }
    }

    func codes(preferred: [String]) -> [String] {
        self == .preferred ? preferred : [rawValue]
    }
}

struct SubtitleCatalogLookup: Equatable, Sendable {
    let imdbID: String?
    let tmdbID: Int?
    let titleQuery: String?
    let coordinate: EpisodePlaybackCoordinate?
    private let usesEpisodeID: Bool
    private var sequelSeason: Int?

    private var providerCoordinate: EpisodePlaybackCoordinate? {
        guard !usesEpisodeID, let coordinate else { return nil }
        guard let sequelSeason else { return coordinate }
        return .init(season: sequelSeason, episode: coordinate.episode)
    }

    static let missingEpisodeMessage = "Couldn’t identify this episode for online search. You can still use the video’s own subtitles or loaded tracks."
    static let missingTitleMessage = "Couldn’t identify this title for online search."

    static func resolve(imdbID: String?, tmdbID: Int?, mediaTitle: String?, fallbackQuery: String,
                        episodeID: String?, catalogCoordinate: EpisodePlaybackCoordinate?,
                        requiresEpisode: Bool) -> Self? {
        let encoded = episodeID.flatMap(EpisodePlaybackCoordinate.init(episodeID:))
        if let encoded, let catalogCoordinate, encoded != catalogCoordinate { return nil }
        let coordinate = episodeID == nil ? nil : catalogCoordinate ?? encoded
        let episodeIMDbID = IMDbIdentifierPolicy.episodeScopedID(in: episodeID)
        guard !requiresEpisode || (episodeID != nil && (coordinate != nil || episodeIMDbID != nil)) else { return nil }
        let imdbID = episodeIMDbID ?? IMDbIdentifierPolicy.appScopedID(in: imdbID)
        if episodeIMDbID == nil, let coordinate,
           let source = YAWFEpisodeGuide.sequelSeason(mediaID: imdbID ?? tmdbID.map({ "tmdb-\($0)" }),
                episodeID: episodeID, season: coordinate.season, episode: coordinate.episode) {
            guard tmdbID == nil || tmdbID == YAWFEpisodeGuide.parentTMDB else { return nil }
            return Self(imdbID: YAWFEpisodeGuide.sequelIMDb, tmdbID: nil, titleQuery: nil, coordinate: coordinate,
                        usesEpisodeID: false, sequelSeason: source)
        }
        let tmdbID = imdbID == nil ? tmdbID.flatMap { $0 > 0 ? $0 : nil } : nil
        // Stable title identifiers are quite different from release filenames.
        // Don't also send a free-text constraint if the identifier is known.
        let query = imdbID == nil && tmdbID == nil
            ? cleanTitle(mediaTitle) ?? cleanTitle(fallbackQuery) : nil
        guard imdbID != nil || tmdbID != nil || query != nil else { return nil }
        return Self(imdbID: imdbID, tmdbID: tmdbID, titleQuery: query, coordinate: coordinate,
                    usesEpisodeID: episodeIMDbID != nil)
    }

    /// Supplies a nonempty seed for the existing settings preflight even
    /// when the filename is unavailable and the provider lookup is ID-only.
    var preflightSeed: String {
        titleQuery ?? imdbID ?? tmdbID.map(String.init) ?? ""
    }

    func search(using service: any OpenSubtitlesServicing, languages: [String]) async throws -> [Subtitle] {
        return try await service.search(imdbId: imdbID, tmdbId: tmdbID, query: titleQuery,
                                 season: providerCoordinate?.season, episode: providerCoordinate?.episode, languages: languages)
    }

    func downloadFirstMatch(using service: any OpenSubtitlesServicing, languages: [String]) async throws -> Subtitle {
        return try await service.downloadFirstMatch(imdbId: imdbID, tmdbId: tmdbID, query: titleQuery ?? "",
                                             languages: languages, season: providerCoordinate?.season, episode: providerCoordinate?.episode)
    }

    @MainActor
    func downloadSavedMatch(using service: any OpenSubtitlesServicing, savedTrack: PlayerTitlePreferences.Track,
                            isCurrent: () -> Bool) async throws -> Subtitle {
        guard !Task.isCancelled, isCurrent() else { throw CancellationError() }
        guard let language = PlayerSubtitlePolicy.catalogSearchLanguage(for: savedTrack)
        else { throw SubtitleError.noSubtitlesFound }
        let entries = try await search(using: service, languages: [language])
        guard !Task.isCancelled, isCurrent() else { throw CancellationError() }
        guard var selected = PlayerSubtitlePolicy.savedCatalogMatch(
            in: entries.filter { $0.fileId != nil }, savedTrack: savedTrack, subtitle: { $0 }),
              let fileID = selected.fileId else { throw SubtitleError.noSubtitlesFound }
        let content = try await service.downloadSubtitle(fileId: fileID, language: selected.language)
        guard !Task.isCancelled, isCurrent() else { throw CancellationError() }
        selected.url = try PlayerExternalSubtitleWriter.write(content: content, source: selected).absoluteString
        return selected
    }

    func yawfSearchRequest(title: String?, languages: [String]) -> YAWFSubtitleSearchRequest? {
        let id = yawfIMDbID
        let suggestedTitle = sequelSeason == nil ? Self.cleanTitle(title) : YAWFEpisodeGuide.sequelTitle
        let query = id == nil ? titleQuery ?? suggestedTitle : nil
        guard id != nil || query != nil else { return nil }
        // The server's upstream adapter omits season zero. Without an exact
        // episode ID it would broaden a special to a different season.
        guard providerCoordinate?.season != 0 else { return nil }
        return YAWFSubtitleSearchRequest(imdbId: id, query: query,
            season: providerCoordinate?.season, episode: providerCoordinate?.episode,
            languages: YAWFSubtitleCatalogPolicy.languages(languages))
    }

    private var yawfIMDbID: String? {
        // The server accepts IMDb and text, not parent IDs or TMDB.
        // A series IMDb identifier is not interchangeable with an episode ID.
        usesEpisodeID || coordinate == nil ? imdbID : nil
    }

    func manualTitleSeed(for provider: SubtitleCatalogProvider, mediaTitle: String?) -> String? {
        guard permitsManualTitle(for: provider) else { return nil }
        if provider == .yawfStream {
            if sequelSeason != nil { return titleQuery ?? YAWFEpisodeGuide.sequelTitle }
            return Self.cleanTitle(mediaTitle) ?? titleQuery ?? ""
        }
        return titleQuery ?? ""
    }

    func replacingTitleQuery(_ draft: String, for provider: SubtitleCatalogProvider) -> Self? {
        guard permitsManualTitle(for: provider), let title = Self.normalizedManualTitle(draft) else { return nil }
        return Self(imdbID: imdbID, tmdbID: tmdbID, titleQuery: title, coordinate: coordinate,
                    usesEpisodeID: usesEpisodeID, sequelSeason: sequelSeason)
    }

    static func normalizedManualTitle(_ draft: String) -> String? {
        cleanTitle(draft)
    }

    private func permitsManualTitle(for provider: SubtitleCatalogProvider) -> Bool {
        switch provider {
        case .openSubtitles: return imdbID == nil && tmdbID == nil
        case .yawfStream: return yawfIMDbID == nil && coordinate?.season != 0
        }
    }

    func scopeLabel(title: String?) -> String {
        let title = Self.cleanTitle(title) ?? "Current video"
        guard let coordinate else { return usesEpisodeID ? "\(title) · Current episode" : title }
        return "\(title) · Season \(coordinate.season), Episode \(coordinate.episode)"
    }

    private static func cleanTitle(_ candidate: String?) -> String? {
        guard let candidate else { return nil }
        let clean = candidate.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        // Provider lookup needs a title, not a potentially signed URL or path.
        guard !clean.isEmpty, !clean.contains("://"), !clean.contains("/"), !clean.contains("\\"),
              !clean.contains("?"), !clean.contains("=") else { return nil }
        return String(clean.prefix(180))
    }
}
