import Foundation

enum SourceFilterPreset: String, CaseIterable, Identifiable, Sendable, Codable {
    case balanced
    case instant
    case cinema
    case compact
    case custom

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .balanced: return "Balanced"
        case .instant: return "Instant"
        case .cinema: return "Cinema"
        case .compact: return "Compact"
        case .custom: return "Custom"
        }
    }

    var summary: String {
        switch self {
        case .balanced:
            return "Hides camera sources while keeping the broadest useful result set."
        case .instant:
            return "Hides known downloads and camera copies. Unchecked releases stay visible unless Instant Streams Only is on."
        case .cinema:
            return "Keeps 1080p-or-better releases with enough seeders for reliable resolving."
        case .compact:
            return "Keeps smaller files for quick starts and limited storage."
        case .custom:
            return "Uses your manual source rules below."
        }
    }

    var defaultOptions: SourceFilterOptions {
        switch self {
        case .balanced:
            return SourceFilterOptions(
                preset: self,
                hideConfirmedDownloads: false,
                hideCamSources: true,
                minimumSeeders: 0,
                maximumSizeGB: nil,
                minimumQuality: nil
            )
        case .instant:
            return SourceFilterOptions(
                preset: self,
                hideConfirmedDownloads: true,
                hideCamSources: true,
                minimumSeeders: 0,
                maximumSizeGB: nil,
                minimumQuality: nil
            )
        case .cinema:
            return SourceFilterOptions(
                preset: self,
                hideConfirmedDownloads: false,
                hideCamSources: true,
                minimumSeeders: 5,
                maximumSizeGB: nil,
                minimumQuality: .hd1080p
            )
        case .compact:
            return SourceFilterOptions(
                preset: self,
                hideConfirmedDownloads: false,
                hideCamSources: true,
                minimumSeeders: 1,
                maximumSizeGB: 12,
                minimumQuality: nil
            )
        case .custom:
            return SourceFilterOptions(
                preset: self,
                hideConfirmedDownloads: false,
                hideCamSources: true,
                minimumSeeders: 0,
                maximumSizeGB: nil,
                minimumQuality: nil
            )
        }
    }
}

struct SourceFilterOptions: Equatable, Sendable, Codable {
    static let maximumSizeLimitGB: Double = 500
    static let `default` = SourceFilterPreset.balanced.defaultOptions

    var preset: SourceFilterPreset
    var hideConfirmedDownloads: Bool
    var hideCamSources: Bool
    var minimumSeeders: Int
    var maximumSizeGB: Double?
    var minimumQuality: VideoQuality?
    var dataSaverEnabled = false
    var maximumQuality: VideoQuality?
    var instantStreamsOnly = false
    /// Show only versions encoded for 3D. Set by a title page's 3D toggle for
    /// that page; never saved (it isn't in `CodingKeys`).
    var threeDOnly = false
    /// The film or series title that toggle's search was for: a "3D" word that
    /// belongs to the title itself ("Step Up 3D") isn't a 3D version. Never saved.
    var threeDTitle: String?

    var effectiveMaximumQuality: VideoQuality? {
        let quality = maximumQuality == .unknown ? nil : maximumQuality
        guard dataSaverEnabled else { return quality }
        return min(quality ?? .hd720p, .hd720p)
    }

    var effectiveMaximumSizeGB: Double? {
        let size = maximumSizeGB.flatMap { $0.isFinite && $0 > 0 ? min($0, Self.maximumSizeLimitGB) : nil }
        guard dataSaverEnabled else { return size }
        return min(size ?? 5, 5)
    }

    var qualityConflictDescription: String? {
        guard let minimumQuality, let maximum = effectiveMaximumQuality,
              minimumQuality > maximum else { return nil }
        return "The \(minimumQuality.rawValue) minimum is above the \(maximum.rawValue) maximum. Known-quality sources cannot match both. Choose Balanced or lower the minimum."
    }

    var maximumSizeBytes: Int64? {
        guard let maximumSizeGB = effectiveMaximumSizeGB else { return nil }
        return Int64((maximumSizeGB * 1_073_741_824).rounded())
    }

    var activeDescriptions: [String] {
        var descriptions: [String] = []
        if threeDOnly { descriptions.append("3D only") }
        if instantStreamsOnly { descriptions.append("Instant Streams Only") }
        else if hideConfirmedDownloads { descriptions.append("Hide confirmed downloads") }
        if hideCamSources { descriptions.append("No CAM") }
        if minimumSeeders > 0 { descriptions.append("\(minimumSeeders)+ seeders") }
        if dataSaverEnabled { descriptions.append("Data Saver") }
        if let maximumSizeGB = effectiveMaximumSizeGB {
            descriptions.append("\(Self.formatGB(maximumSizeGB)) GB max")
        }
        if let maximumQuality = effectiveMaximumQuality { descriptions.append("\(maximumQuality.rawValue) max") }
        if let minimumQuality {
            descriptions.append("\(minimumQuality.rawValue)+")
        }
        return descriptions
    }

    static func fromStoredValues(
        presetRawValue: String?,
        hideConfirmedDownloads: Bool?,
        hideCamSources: Bool?,
        minimumSeedersRawValue: String?,
        maximumSizeGBRawValue: String?,
        minimumQualityRawValue: String?,
        dataSaverEnabled: Bool? = nil,
        maximumQualityRawValue: String? = nil,
        instantStreamsOnly: Bool? = nil
    ) -> SourceFilterOptions {
        let preset = presetRawValue
            .flatMap(SourceFilterPreset.init(rawValue:))
            ?? .balanced

        var options = preset.defaultOptions
        options.instantStreamsOnly = instantStreamsOnly ?? false
        options.dataSaverEnabled = dataSaverEnabled ?? false
        options.maximumQuality = maximumQualityRawValue
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap(VideoQuality.init(rawValue:))
        if options.maximumQuality == .unknown { options.maximumQuality = nil }
        guard preset == .custom else { return options }

        if let hideConfirmedDownloads {
            options.hideConfirmedDownloads = hideConfirmedDownloads
        }
        if let hideCamSources {
            options.hideCamSources = hideCamSources
        }
        if let parsedSeeders = minimumSeedersRawValue.flatMap({ Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }) {
            options.minimumSeeders = max(0, min(500, parsedSeeders))
        }
        if let parsedMaximumSize = maximumSizeGBRawValue.flatMap({ Double($0.trimmingCharacters(in: .whitespacesAndNewlines)) }),
           parsedMaximumSize.isFinite {
            options.maximumSizeGB = parsedMaximumSize > 0 ? min(Self.maximumSizeLimitGB, parsedMaximumSize) : nil
        }
        if let minimumQualityRawValue,
           !minimumQualityRawValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let quality = VideoQuality(rawValue: minimumQualityRawValue) {
            options.minimumQuality = quality == .unknown ? nil : quality
        }

        return options
    }

    static func formatGB(_ value: Double) -> String {
        value.rounded() == value ? String(Int(value)) : String(format: "%.1f", value)
    }

    static func load(settings: SettingsManager) async throws -> Self {
        let options = try await settings.sourceFilterOptions()
        try Task.checkCancellation()
        return options
    }

    var storageValues: [String: String] {
        [SettingsKeys.sourceFilterPreset: preset.rawValue,
         SettingsKeys.sourceFilterHideDownloads: String(hideConfirmedDownloads),
         SettingsKeys.sourceFilterInstantOnly: String(instantStreamsOnly),
         SettingsKeys.sourceFilterHideCam: String(hideCamSources),
         SettingsKeys.sourceFilterMinimumSeeders: String(max(0, min(500, minimumSeeders))),
         SettingsKeys.sourceFilterMaximumSizeGB: maximumSizeGB.flatMap {
             $0.isFinite && $0 > 0 ? String(min($0, Self.maximumSizeLimitGB)) : nil
         } ?? "",
         SettingsKeys.sourceFilterMinimumQuality: minimumQuality?.rawValue ?? "",
         SettingsKeys.dataSaverEnabled: String(dataSaverEnabled),
         SettingsKeys.sourceFilterMaximumQuality: maximumQuality?.rawValue ?? ""]
    }

    static func fromStorage(_ values: [String: String]) -> Self {
        fromStoredValues(presetRawValue: values[SettingsKeys.sourceFilterPreset],
            hideConfirmedDownloads: storedBool(values[SettingsKeys.sourceFilterHideDownloads]),
            hideCamSources: storedBool(values[SettingsKeys.sourceFilterHideCam]),
            minimumSeedersRawValue: values[SettingsKeys.sourceFilterMinimumSeeders],
            maximumSizeGBRawValue: values[SettingsKeys.sourceFilterMaximumSizeGB],
            minimumQualityRawValue: values[SettingsKeys.sourceFilterMinimumQuality],
            dataSaverEnabled: storedBool(values[SettingsKeys.dataSaverEnabled]),
            maximumQualityRawValue: values[SettingsKeys.sourceFilterMaximumQuality],
            instantStreamsOnly: storedBool(values[SettingsKeys.sourceFilterInstantOnly]))
    }

    private static func storedBool(_ raw: String?) -> Bool? {
        raw.map { $0 == "1" || $0.lowercased() == "true" }
    }
}

extension SourceFilterOptions {
    private enum CodingKeys: String, CodingKey {
        case preset, hideConfirmedDownloads, hideCamSources, minimumSeeders, maximumSizeGB, minimumQuality
        case dataSaverEnabled, maximumQuality, instantStreamsOnly
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(preset: try values.decode(SourceFilterPreset.self, forKey: .preset),
                  hideConfirmedDownloads: try values.decode(Bool.self, forKey: .hideConfirmedDownloads),
                  hideCamSources: try values.decode(Bool.self, forKey: .hideCamSources),
                  minimumSeeders: try values.decode(Int.self, forKey: .minimumSeeders),
                  maximumSizeGB: try values.decodeIfPresent(Double.self, forKey: .maximumSizeGB),
                  minimumQuality: try values.decodeIfPresent(VideoQuality.self, forKey: .minimumQuality),
                  dataSaverEnabled: try values.decodeIfPresent(Bool.self, forKey: .dataSaverEnabled) ?? false,
                  maximumQuality: try values.decodeIfPresent(VideoQuality.self, forKey: .maximumQuality),
                  instantStreamsOnly: try values.decodeIfPresent(Bool.self, forKey: .instantStreamsOnly) ?? false)
    }
}

enum SourceFilterError: LocalizedError {
    case excluded

    var errorDescription: String? {
        "This stream does not match your source filters. Choose another stream or adjust Playback settings."
    }
}

enum SourceFilterPolicy {
    static func filtered(
        _ torrents: [TorrentResult],
        options: SourceFilterOptions
    ) -> [TorrentResult] {
        torrents.filter { shouldKeep($0, options: options) }
    }

    static func shouldKeep(
        _ torrent: TorrentResult,
        options: SourceFilterOptions
    ) -> Bool {
        guard !options.instantStreamsOnly || torrent.isInstantPlaybackCandidate else { return false }
        return matchesLimits(torrent, options: options)
    }

    // A pending local cache lookup can turn a hidden row into an instant one.
    // Keep these candidates out of the picker and the final selection policy.
    static func discoveryCandidates(_ rows: [TorrentResult], options: SourceFilterOptions) -> [TorrentResult] {
        rows.filter { isDiscoveryCandidate($0, options: options) }
    }

    static func isDiscoveryCandidate(_ row: TorrentResult, options: SourceFilterOptions) -> Bool {
        guard matchesLimits(row, options: options) else { return false }
        if !options.instantStreamsOnly || row.isInstantPlaybackCandidate { return true }
        return row.cacheAvailability == .unknown && row.localCacheKey != nil
    }

    private static func matchesLimits(_ torrent: TorrentResult, options: SourceFilterOptions) -> Bool {
        if options.threeDOnly, !torrent.isStereo3DRelease(forTitle: options.threeDTitle) {
            return false
        }

        if options.hideConfirmedDownloads,
           torrent.cacheAvailability == .notCached,
           torrent.requiresDebridResolution {
            return false
        }

        if options.hideCamSources, torrent.source == .cam {
            return false
        }

        if torrent.seeders < options.minimumSeeders {
            return false
        }

        if let maximumSizeBytes = options.maximumSizeBytes,
           torrent.sizeBytes > maximumSizeBytes {
            return false
        }

        if let minimumQuality = options.minimumQuality,
           torrent.quality != .unknown,
           torrent.quality.sortOrder < minimumQuality.sortOrder {
            return false
        }

        if let maximumQuality = options.effectiveMaximumQuality,
           torrent.quality != .unknown, torrent.quality > maximumQuality {
            return false
        }

        return true
    }

    static func shouldKeepResolved(_ stream: StreamInfo, options: SourceFilterOptions) -> Bool {
        var filters = options
        // A resolved file has no swarm count. That rule belongs to the search row.
        filters.minimumSeeders = 0
        // So does Watch in 3D: the viewer chose a release that says 3D, and its
        // file often doesn't repeat that. Only a file marked 2D (a 2D copy in
        // a pack that holds both) is turned away here.
        if filters.threeDOnly {
            filters.threeDOnly = false
            let words = stream.fileName.lowercased().split { !$0.isLetter && !$0.isNumber }
            if words.contains("2d"), !words.contains("3d") { return false }
        }
        return shouldKeep(TorrentResult(
            infoHash: "", title: stream.fileName, sizeBytes: stream.sizeBytes ?? 0,
            seeders: 0, leechers: 0, quality: stream.quality, codec: stream.codec,
            audio: stream.audio, source: stream.source, hdr: stream.hdr,
            indexerName: stream.debridService, isCached: true
        ), options: filters)
    }
}

extension TorrentResult {
    /// The release name marks a 3D encoding VPStudio can present in depth:
    /// side-by-side, over-under, MV-HEVC spatial, or 180°/360° stereo. Frame-
    /// packed Blu-ray 3D (MVC) and "Spatial Audio" don't count.
    var isStereo3DRelease: Bool { isStereo3DRelease(forTitle: nil) }

    /// The same, knowing the film's own title (see `ThreeDReleaseName`).
    func isStereo3DRelease(forTitle catalogueTitle: String?) -> Bool {
        ThreeDReleaseName.counts(title, catalogueTitle: catalogueTitle)
    }
}

/// Which release names the title page's Watch in 3D counts, filters and
/// merges: one rule for all of them. A name that gives a layout counts, as
/// before. So does a name that only says "3D" (YTS: "<Title> (<Year>) [3D]
/// [bluray]"), once the title's own words are set aside, unless it is a disc,
/// MVC or anaglyph release. `SpatialVideoTitleDetector.stereoMode` still says
/// mono for such names: playback learns the layout from the chosen release's
/// claim and the picture (`StreamInfo.releaseClaims3D`, `StereoLayoutGuess`).
enum ThreeDReleaseName {
    static func counts(_ release: String, catalogueTitle: String?) -> Bool {
        SpatialVideoTitleDetector.stereoMode(fromTitle: release) != .mono
            || claims3DWithoutLayout(release, catalogueTitle: catalogueTitle)
    }

    /// "3D" after the title's own words, and not a disc, MVC or anaglyph form.
    static func claims3DWithoutLayout(_ release: String, catalogueTitle: String?) -> Bool {
        var words = Self.words(release)
        if let catalogueTitle {
            let titleWords = Self.words(catalogueTitle)
            if !titleWords.isEmpty, words.starts(with: titleWords) { words.removeFirst(titleWords.count) }
        }
        guard words.contains("3d") else { return false }
        let all = Set(Self.words(release))
        if !all.isDisjoint(with: ["mvc", "iso", "bdmv", "bd25", "bd50", "anaglyph", "redcyan"]) { return false }
        if all.contains("avc") && all.contains("remux") { return false }
        if all.contains("complete") && (all.contains("bluray") || all.contains("blu")) { return false }
        if all.contains("red") && all.contains("cyan") { return false }
        return true
    }

    private static func words(_ value: String) -> [String] {
        value.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }
}

/// The extra search a title page's 3D toggle makes. Ordinary searches often
/// rank 3D releases out, so it also asks indexers for "<title> 3D", and keeps
/// only rows that name this title (not a sequel or a longer title).
enum ThreeDReleaseSearchPolicy {
    /// "3D" goes to the indexer as a search word. The title a release has to
    /// prove stays the film's own: releases are named "<title> <year> 3D …"
    /// far more often than "<title> 3D …", and a query titled "<title> 3D"
    /// turned every one of those away.
    static func query(for query: PlaybackSourceQuery) -> PlaybackSourceQuery {
        PlaybackSourceQuery(imdbID: nil, type: query.type, season: query.season, episode: query.episode,
                            title: query.title, year: query.year, episodeAirYear: query.episodeAirYear,
                            searchTag: "3D")
    }

    static func matches(_ release: String, title: String, year: Int?, season: Int?, episode: Int?) -> Bool {
        let releaseWords = words(release), titleWords = words(title)
        guard !titleWords.isEmpty, releaseWords.count > titleWords.count,
              Array(releaseWords.prefix(titleWords.count)) == titleWords else { return false }
        let next = releaseWords[titleWords.count]
        if next == "3d" { return true }
        if let season, let episode {
            return next == String(format: "s%02de%02d", season, episode) || next == String(format: "s%02d", season)
        }
        if let year { return next == String(year) }
        return next.count == 4 && Int(next) != nil
    }

    private static func words(_ value: String) -> [String] {
        value.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// Adds the matching 3D rows a normal search missed, without duplicates.
    static func merging(_ extra: [TorrentResult], into results: [TorrentResult], for query: PlaybackSourceQuery) -> [TorrentResult] {
        var seen = Set(results.map { $0.infoHash.lowercased() })
        let wanted = extra.filter {
            $0.isStereo3DRelease(forTitle: query.title)
                && matches($0.title, title: query.title, year: query.year, season: query.season, episode: query.episode)
                && seen.insert($0.infoHash.lowercased()).inserted
        }
        return results + wanted
    }
}
