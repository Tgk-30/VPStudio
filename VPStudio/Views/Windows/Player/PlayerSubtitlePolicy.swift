import Foundation

struct PlayerLoadedSubtitleRemoval: Hashable {
    let trackID: Int
    let title: String
    let revision: UInt64
    let isTranslation: Bool
    let isCurrentTrack: Bool
    let dependentTranslations: Int
    let turnsOffSubtitles: Bool
}

enum PlayerSubtitlePolicy {
    static func preferredLanguageCodes(from rawValue: String) -> [String] {
        orderedLanguageCodes(rawValue.split(separator: ",").map(String.init))
    }

    private static func orderedLanguageCodes(_ languages: [String]) -> [String] {
        var seen: Set<String> = []
        return languages.compactMap { language in
            guard let code = PlayerTitlePreferences.Track(name: "", language: language).preferredLanguageIdentifier,
                  seen.insert(code).inserted else { return nil }
            return code
        }
    }

    static func automaticSubtitleLanguageCodes(
        configuredLanguageSetting: String?,
        systemPreferredLanguages: [String],
        closedCaptioningEnabled: Bool
    ) -> [String] {
        let configuredCodes = configuredLanguageSetting.map(preferredLanguageCodes(from:)) ?? []
        let systemCodes = orderedLanguageCodes(systemPreferredLanguages)

        if closedCaptioningEnabled, !systemCodes.isEmpty {
            return systemCodes + configuredCodes.filter { !systemCodes.contains($0) }
        }

        if !configuredCodes.isEmpty {
            return configuredCodes
        }

        if !systemCodes.isEmpty {
            return systemCodes
        }

        return ["en"]
    }

    /// A saved title choice is narrower than app and accessibility defaults.
    /// If its language is unknown, don't substitute a different track online.
    static func automaticCatalogLanguages(
        savedTrack: PlayerTitlePreferences.Track?,
        configuredLanguageSetting: String?,
        systemPreferredLanguages: [String],
        closedCaptioningEnabled: Bool
    ) -> [String] {
        if let savedTrack { return catalogSearchLanguage(for: savedTrack).map { [$0] } ?? [] }
        let preferred = automaticSubtitleLanguageCodes(configuredLanguageSetting: configuredLanguageSetting,
            systemPreferredLanguages: systemPreferredLanguages, closedCaptioningEnabled: closedCaptioningEnabled)
        var seen: Set<String> = []
        return preferred.compactMap { language in
            guard let code = catalogSearchLanguage(for: .init(name: "", language: language)),
                  seen.insert(code).inserted else { return nil }
            return code
        }
    }

    static func catalogSearchLanguage(for saved: PlayerTitlePreferences.Track) -> String? {
        // Both catalog adapters use OpenSubtitles language codes. Only
        // translate known codes; arbitrary BCP 47 tags can fail the request.
        switch saved.languageTag {
        case "pt-BR": "pt-br"
        case "pt-PT": "pt-pt"
        case "zh-Hant", "zh-Hant-TW", "zh-TW": "zh-tw"
        case "zh-Hans", "zh-Hans-CN", "zh-CN": "zh-cn"
        default: saved.language
        }
    }

    private static func catalogTrackLanguage(_ raw: String?) -> String? {
        // These catalog codes describe scripts. Keep the region too so a
        // saved Chinese locale does not match an explicitly different one.
        switch raw?.lowercased() {
        case "zh-tw": "zh-Hant-TW"
        case "zh-cn": "zh-Hans-CN"
        default: raw
        }
    }

    static func catalogTrackPreference(for subtitle: Subtitle) -> PlayerTitlePreferences.Track {
        var track = PlayerTitlePreferences.Track(name: subtitle.fileName, language: catalogTrackLanguage(subtitle.language),
            declaredRole: subtitle.isHearingImpaired == true ? .sdh : nil)
        // Some catalogs only mark captions in the filename. A terminal CC
        // marker is meaningful; a title containing those letters isn't.
        if subtitle.isHearingImpaired == nil, track.role == .main,
           let name = SubtitleReleaseNameMatch.catalogName(subtitle.fileName),
           SubtitleFormat.parse(from: name).isSupportedSubtitle {
            let stem = (name as NSString).deletingPathExtension
            let words = stem.lowercased().split { !$0.isLetter && !$0.isNumber }
            if words.last == "cc" || words.suffix(2).elementsEqual(["closed", "captions"]) {
                track.declaredRole = .sdh
            }
        }
        return track
    }

    static func savedCatalogMatch<Entry>(in entries: [Entry], savedTrack: PlayerTitlePreferences.Track,
                                         subtitle: (Entry) -> Subtitle,
                                         catalogKey: ((Entry) -> ExternalSubtitleCatalogKey?)? = nil) -> Entry? {
        guard savedTrack.language != nil else { return nil }
        let requested = PlayerTitlePreferences.Track(name: savedTrack.name,
            language: catalogTrackLanguage(savedTrack.preferredLanguageIdentifier), declaredRole: savedTrack.declaredRole)
        if let fingerprint = savedTrack.catalogFingerprint {
            // A same-named file may be timed to a different cut. Never
            // substitute it if the chosen result was withdrawn or changed.
            let matches = entries.filter { entry in
                let result = subtitle(entry)
                guard result.isSupportedSubtitle else { return false }
                let key = catalogKey?(entry) ?? .direct(result)
                return key?.preferenceFingerprint == fingerprint
            }
            guard matches.count == 1, let match = matches.first,
                  requested.matchingIndex(in: [catalogTrackPreference(for: subtitle(match))]) != nil else { return nil }
            return match
        }
        let supported = entries.filter { subtitle($0).isSupportedSubtitle }
        let tracks = supported.map { catalogTrackPreference(for: subtitle($0)) }
        // Older catalog saves recorded only a filename and language. Recover
        // its exact file when unambiguous, without treating a different SDH
        // result as a match for a regular track or guessing between twins.
        if requested.declaredRole == nil, requested.role == .main,
           SubtitleFormat.parse(from: requested.name).isSupportedSubtitle {
            let exact = requested.matchingLanguageIndices(in: tracks, including: Array(tracks.indices)).filter {
                tracks[$0].name.caseInsensitiveCompare(requested.name) == .orderedSame
            }
            if exact.contains(where: { tracks[$0].declaredRole == .sdh }) {
                guard exact.count == 1, let index = exact.first else { return nil }
                return supported[index]
            }
        }
        return requested.matchingIndex(in: tracks).map { supported[$0] }
    }

    /// Only label a file the viewer actually chose. A legacy language
    /// preference can restore a suitable track without identifying a file.
    static func lastChosenID(in candidates: [PlayerSubtitleCatalogCandidate],
                             savedTrack: PlayerTitlePreferences.Track?) -> String? {
        guard let savedTrack, savedTrack.catalogFingerprint != nil,
              let chosen = savedCatalogMatch(in: candidates, savedTrack: savedTrack,
                                             subtitle: \.subtitle, catalogKey: \.playbackLibraryKey),
              candidates.count(where: { $0.id == chosen.id }) == 1 else { return nil }
        return chosen.id
    }

    static func matchesPreferredLanguage(
        localeIdentifier: String?,
        extendedLanguageTag: String?,
        preferredLanguages: [String]
    ) -> Bool {
        let localeIdentifier = normalizedLanguageTag(localeIdentifier)
        let extendedLanguageTag = normalizedLanguageTag(extendedLanguageTag)

        return preferredLanguages.contains { preferred in
            let normalizedPreferred = normalizedLanguageTag(preferred)
            guard !normalizedPreferred.isEmpty else { return false }
            return languageTag(localeIdentifier, matches: normalizedPreferred)
                || languageTag(extendedLanguageTag, matches: normalizedPreferred)
        }
    }

    static func subtitleSearchQuery(from fileName: String) -> String {
        let trimmed = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        let withoutExtension = (trimmed as NSString).deletingPathExtension
        let cleaned = withoutExtension.replacingOccurrences(
            of: "[._]+",
            with: " ",
            options: .regularExpression
        )
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func mediaTrackDisplayName(
        fallback: String?,
        name: String?,
        description: String?,
        index: Int,
        kind: String
    ) -> String {
        for candidate in [fallback, name, description] {
            let cleaned = candidate?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !cleaned.isEmpty {
                return cleaned
            }
        }
        return "\(kind) \(index + 1)"
    }

    private static func normalizedLanguageTag(_ value: String?) -> String {
        (value ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "_", with: "-")
    }

    private static func languageTag(_ tag: String, matches preferred: String) -> Bool {
        tag == preferred || tag.hasPrefix("\(preferred)-")
    }
}
