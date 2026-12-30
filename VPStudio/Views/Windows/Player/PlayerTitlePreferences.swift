import CryptoKit
import Foundation

/// AVKit can reapply automatic criteria just after initial track restoration.
/// Reconcile only that bounded startup transaction, never a later native Auto
/// choice or an explicit choice made through either track picker.
struct PlayerNativeSubtitleRestoration {
    let playerID: ObjectIdentifier
    let preferenceRevision: Int
    let defaultTrack: PlayerTitlePreferences.Track?
    let deadline: ContinuousClock.Instant
    private(set) var remainingAttempts = 8
    private(set) var hasPendingCaptionRefresh = false

    init(playerID: ObjectIdentifier, preferenceRevision: Int, defaultTrack: PlayerTitlePreferences.Track? = nil,
         now: ContinuousClock.Instant = .now) {
        self.playerID = playerID
        self.preferenceRevision = preferenceRevision
        self.defaultTrack = defaultTrack
        deadline = now.advanced(by: .seconds(2))
    }

    mutating func takeAttempt(playerID: ObjectIdentifier, preferenceRevision: Int,
                              now: ContinuousClock.Instant = .now) -> Bool {
        guard self.playerID == playerID, self.preferenceRevision == preferenceRevision,
              now < deadline, remainingAttempts > 0 else { return false }
        remainingAttempts -= 1
        hasPendingCaptionRefresh = true
        return true
    }

    mutating func takeCaptionRefresh(playerID: ObjectIdentifier, preferenceRevision: Int,
                                     now: ContinuousClock.Instant = .now) -> Bool {
        guard self.playerID == playerID, self.preferenceRevision == preferenceRevision,
              now < deadline, hasPendingCaptionRefresh else { return false }
        hasPendingCaptionRefresh = false
        return true
    }

    func keepsConfiguredDefault(playerID: ObjectIdentifier, preferenceRevision: Int,
                                matchesSelectedOption: Bool, now: ContinuousClock.Instant = .now) -> Bool {
        self.playerID == playerID && self.preferenceRevision == preferenceRevision
            && now < deadline && matchesSelectedOption && defaultTrack != nil
    }
}

enum PlayerNativeDefaultSubtitlePolicy {
    static func startupIndex(preferences: PlayerTitlePreferences,
                             candidates: [PlayerTitlePreferences.Track], languages: [String],
                             usesAutomaticSelection: Bool, prefersSDH: Bool = false) -> Int? {
        guard usesAutomaticSelection, preferences.subtitlesOff != true,
              preferences.subtitle == nil else { return nil }
        return PlayerTitlePreferences.Track.preferredIndex(in: candidates, languages: languages, prefersSDH: prefersSDH)
    }
}

/// Durable choices use content identity and semantic track descriptions, never
/// source URLs, file paths or a decoder's source-specific numeric track IDs.
struct PlayerTitlePreferences: Codable, Equatable, Sendable {
    struct Track: Codable, Equatable, Sendable {
        enum Role: String, Codable, Sendable {
            case main, commentary, audioDescription, enhancedDialogue, auxiliary, forced, sdh
        }

        var name: String
        /// Base code remains compatible with existing saved preferences and catalog queries.
        var language: String?
        private(set) var languageTag: String?
        var declaredRole: Role?
        private(set) var catalogFingerprint: String?
        private(set) var sourceChannelCount: Int?

        init(name: String, language: String?, declaredRole: Role? = nil, catalogFingerprint: String? = nil,
             sourceChannelCount: Int? = nil) {
            self.name = name.contains("://") ? "" : String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(256))
            let identity = LanguageIdentity(language)
            self.language = identity?.base
            languageTag = identity?.qualifiedTag
            self.declaredRole = declaredRole
            if let sourceChannelCount, (1...64).contains(sourceChannelCount) {
                self.sourceChannelCount = sourceChannelCount
            }
            if let catalogFingerprint, catalogFingerprint.utf8.count == 64,
               catalogFingerprint.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) {
                self.catalogFingerprint = catalogFingerprint
            }
        }

        var preferredLanguageIdentifier: String? { languageTag ?? language }

        /// Prefer an authored tag, but don't discard a qualifier if the
        /// framework only puts it in the locale for the same base language.
        static func languageIdentifier(authored: String?, locale: String?) -> String? {
            let authored = LanguageIdentity(authored)
            let locale = LanguageIdentity(locale)
            if let authored, authored.qualifiedTag != nil || authored.base != locale?.base {
                return authored.qualifiedTag ?? authored.base
            }
            return locale?.qualifiedTag ?? authored?.base ?? locale?.base
        }

        private struct LanguageIdentity {
            let base: String
            let script: String?
            let region: String?
            let variants: Set<String>

            init?(_ raw: String?) {
                guard let raw, raw.utf8.count <= 64 else { return nil }
                var parts = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    .replacingOccurrences(of: "_", with: "-")
                    .split(separator: "-", omittingEmptySubsequences: false)[...]
                func isAlpha(_ value: Substring) -> Bool { value.utf8.allSatisfy { (97...122).contains($0) } }
                func isDigit(_ byte: UInt8) -> Bool { (48...57).contains(byte) }
                guard let first = parts.popFirst(), (2...3).contains(first.count), isAlpha(first),
                      !["und", "unk", "zxx", "mis", "mul"].contains(first) else { return nil }
                base = Locale.LanguageCode(String(first)).identifier(.alpha2) ?? String(first)
                if let value = parts.first, value.count == 4, isAlpha(value) {
                    script = value.prefix(1).uppercased() + value.dropFirst()
                    _ = parts.popFirst()
                } else { script = nil }
                if let value = parts.first, (value.count == 2 && isAlpha(value))
                    || (value.count == 3 && value.utf8.allSatisfy(isDigit)) {
                    region = value.uppercased()
                    _ = parts.popFirst()
                } else { region = nil }
                // Ignore unsupported identifiers rather than persisting locale
                // extensions or arbitrary private-use metadata as track IDs.
                guard parts.allSatisfy({ value in
                    ((5...8).contains(value.count) || (value.count == 4 && value.utf8.first.map(isDigit) == true))
                        && value.utf8.allSatisfy { isDigit($0) || (97...122).contains($0) }
                }) else { return nil }
                variants = Set(parts.map(String.init))
                guard variants.count == parts.count else { return nil }
            }

            var qualifiedTag: String? {
                let qualifiers = [script, region].compactMap { $0 } + variants.sorted()
                return qualifiers.isEmpty ? nil : ([base] + qualifiers).joined(separator: "-")
            }

            func isSatisfied(by candidate: Self) -> Bool {
                base == candidate.base
                    && (effectiveScript == nil || effectiveScript == candidate.effectiveScript)
                    && (region == nil || region == candidate.region)
                    && variants.isSubset(of: candidate.variants)
            }

            private var effectiveScript: String? {
                if let script { return script }
                guard base == "zh" else { return nil }
                switch region {
                case "TW", "HK", "MO": return "Hant"
                case "CN", "SG": return "Hans"
                default: return nil
                }
            }
        }

        private var validatedLanguageIdentifier: String? {
            // Decoding an old payload leaves languageTag nil. Reject a tag
            // inconsistent with its base instead of changing the saved language.
            guard let tag = LanguageIdentity(languageTag), tag.base == LanguageIdentity(language)?.base
            else { return language }
            return tag.qualifiedTag ?? language
        }

        var semanticChoice: Self {
            Self(name: name, language: validatedLanguageIdentifier, declaredRole: declaredRole,
                 sourceChannelCount: sourceChannelCount)
        }

        var normalized: Self {
            Self(name: name, language: validatedLanguageIdentifier, declaredRole: declaredRole,
                 catalogFingerprint: catalogFingerprint)
        }

        var role: Role {
            if let declaredRole { return declaredRole }
            let lower = name.lowercased()
            let words = lower.split { !$0.isLetter && !$0.isNumber }
            let label = words.joined(separator: " ")
            if ["audio description", "audio described", "descriptive audio", "described video"].contains(where: label.contains)
                || words.contains("dvs") || lower.hasSuffix("(ad)") || lower.hasSuffix("[ad]") { return .audioDescription }
            if label.contains("enhanced dialogue") || label.contains("dialogue enhancement") { return .enhancedDialogue }
            if label.contains("commentary") { return .commentary }
            if label.contains("forced") || label.contains("signs") { return .forced }
            if label.contains("sdh") || label.contains("hearing impaired") { return .sdh }
            return .main
        }

        func matchingLanguageIndices(in candidates: [Track], including indices: [Int]) -> [Int] {
            let sameBase = indices.filter { candidates[$0].language == language }
            guard let languageTag, let requested = LanguageIdentity(languageTag) else { return sameBase }
            let compatible = sameBase.filter { index in
                guard let candidate = LanguageIdentity(candidates[index].languageTag) else { return false }
                return requested.isSatisfied(by: candidate)
            }
            let exact = compatible.filter { candidates[$0].languageTag == languageTag }
            return exact.isEmpty ? compatible : exact
        }

        /// A qualified default may use generic text, but not an explicitly
        /// different script or region. Rank the generic track after every
        /// compatible qualified track so a bad file can fall through safely.
        func automaticLanguageRank(for candidate: Track) -> Int? {
            guard let language, language == candidate.language else { return nil }
            guard let languageTag, let requested = LanguageIdentity(languageTag) else { return 0 }
            guard let candidateTag = candidate.languageTag else { return 2 }
            guard let identity = LanguageIdentity(candidateTag), requested.isSatisfied(by: identity) else { return nil }
            return languageTag == candidateTag ? 0 : 1
        }

        func matchingIndex(in candidates: [Track]) -> Int? {
            let requestedRole = role
            let compatible = matchingLanguageIndices(in: candidates, including: candidates.indices.filter {
                candidates[$0].role == requestedRole
            })
            func named(_ name: String) -> [Int] {
                compatible.filter { candidates[$0].name.caseInsensitiveCompare(name) == .orderedSame }
            }
            // The name as it was saved comes first: a title of the file's own may look like an old label.
            let saved = named(name), exact = saved.isEmpty ? named(currentName) : saved
            if exact.count == 1 { return exact.first }
            // An identical title can denote several mixes. Never use a
            // channel count to cross roles, regions or named editions.
            if exact.count > 1, let sourceChannelCount {
                let sameMix = exact.filter { candidates[$0].sourceChannelCount == sourceChannelCount }
                if sameMix.count == 1 { return sameMix.first }
            }
            return language != nil && compatible.count == 1 ? compatible.first : nil
        }

        /// Up to candidate 97 an AAC track carried its profile's name ("LC Stereo"). A choice saved then still
        /// finds its track.
        private var currentName: String {
            name.replacingOccurrences(of: #"(^| · )(?:LC|MAIN|SSR|LTP|LD|ELD|AAC_LATM) (?=Stereo|Mono|5\.1|7\.1|\d+ channels)"#,
                                      with: "$1AAC ", options: .regularExpression)
        }

        // Only break a tie after language, regional variant and role have
        // been chosen. Channel counts come from the rendition, not its
        // label or the number of speakers on the current route.
        static func automaticMix(in candidates: [Track], startingAt index: Int) -> Int {
            let selected = candidates[index]
            guard selected.role == .main, selected.language != nil,
                  let count = selected.sourceChannelCount, count <= 2 else { return index }
            let edition = selected.mixEdition
            return candidates.firstIndex { other in
                (other.sourceChannelCount == 6 || other.sourceChannelCount == 8)
                    && other.role == .main
                    && other.preferredLanguageIdentifier == selected.preferredLanguageIdentifier
                    && other.mixEdition == edition
            } ?? index
        }

        private var mixEdition: String {
            let label = name.lowercased()
            // Ignore a trailing layout annotation only. Keep the rest of
            // the title, including edition and dub names, significant.
            let separators = CharacterSet(charactersIn: " \t–—-·()[]")
            let trimmed = label.trimmingCharacters(in: separators)
            guard let last = trimmed.components(separatedBy: separators).last,
                  ["stereo", "2.0", "5.1", "7.1", "surround"].contains(last) else { return trimmed }
            return String(trimmed.dropLast(last.count)).trimmingCharacters(in: separators)
        }

        static func preferredAudioIndex(in candidates: [Track], languages: [String]) -> Int? {
            guard let first = preferredIndex(in: candidates, languages: languages) else { return nil }
            return automaticMix(in: candidates, startingAt: first)
        }

        static func preferredIndex(in candidates: [Track], languages: [String], prefersSDH: Bool = false) -> Int? {
            preferredIndex(in: candidates, languages: languages, roles: prefersSDH ? [.sdh, .main] : [.main, .sdh])
        }

        static func preferredIndex(in candidates: [Track], languages: [String], roles: [Role]) -> Int? {
            for raw in languages {
                let requested = Track(name: "", language: raw)
                guard let language = requested.language else { continue }
                for role in roles {
                    let indices = candidates.indices.filter { candidates[$0].role == role }
                    if let index = requested.matchingLanguageIndices(in: candidates, including: indices).first { return index }
                }
                // Only automatic defaults can fall back to a track tagged with
                // the generic language; never substitute another named variant.
                if requested.languageTag != nil {
                    for role in roles {
                        if let index = candidates.firstIndex(where: {
                            $0.language == language && $0.languageTag == nil && $0.role == role
                        }) { return index }
                    }
                }
            }
            return nil
        }
    }

    var playbackRate: Float?
    var audio: Track?
    /// nil follows app/system defaults; true is an explicit Off choice.
    var subtitlesOff: Bool?
    var subtitle: Track?
    var audioDelayMilliseconds: Int?
    var rememberedDownloadSubtitle: SavedDownloadSubtitle.RememberedChoice?
    /// Percentage of available picture travel. Nil keeps automatic placement.
    var subtitlePosition: Int?
    var framing: PlayerPictureFraming?

    static let empty = Self()

    /// Continue language and role, not the previous episode's file or timing correction.
    var forEpisodeContinuation: Self {
        Self(playbackRate: playbackRate, audio: audio,
             subtitlesOff: rememberedDownloadSubtitle == nil ? subtitlesOff : nil, subtitle: subtitle?.semanticChoice).normalized
    }

    func merging(_ newer: Self) -> Self {
        let replacesCaptionChoice = newer.rememberedDownloadSubtitle != nil || newer.subtitle != nil || newer.subtitlesOff != nil
        return Self(playbackRate: newer.playbackRate ?? playbackRate, audio: newer.audio ?? audio,
             subtitlesOff: newer.subtitlesOff ?? (newer.rememberedDownloadSubtitle == nil ? subtitlesOff : false),
             subtitle: replacesCaptionChoice ? newer.subtitle : subtitle,
             audioDelayMilliseconds: newer.audioDelayMilliseconds ?? audioDelayMilliseconds,
             rememberedDownloadSubtitle: replacesCaptionChoice ? newer.rememberedDownloadSubtitle
                 : rememberedDownloadSubtitle,
             subtitlePosition: newer.subtitlePosition ?? subtitlePosition,
             framing: newer.framing ?? framing).normalized
    }

    static func storageKey(mediaID: String?, episodeID: String?) -> String? {
        guard let mediaID, !mediaID.isEmpty, mediaID.count <= 512, !mediaID.contains("://") else { return nil }
        if let episodeID, episodeID.count > 512 || episodeID.contains("://") { return nil }
        let identity = [mediaID, episodeID ?? ""].map { "\($0.utf8.count):\($0)" }.joined()
        return "player.title.preferences.v1." + SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func isStorageKey(_ key: String) -> Bool {
        let prefix = "player.title.preferences.v1."
        guard key.hasPrefix(prefix) else { return false }
        let digest = key.dropFirst(prefix.count)
        return digest.count == 64 && digest.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    var normalized: Self {
        var copy = self
        if let playbackRate, !PlayerControlPreferences.playbackSpeeds.contains(playbackRate) { copy.playbackRate = nil }
        copy.audio = audio?.semanticChoice
        copy.subtitle = subtitle?.normalized
        if subtitlesOff == true { copy.subtitle = nil }
        if subtitlesOff == true || rememberedDownloadSubtitle?.isValid != true {
            copy.rememberedDownloadSubtitle = nil
        } else {
            copy.subtitle = nil
            copy.subtitlesOff = false
        }
        copy.audioDelayMilliseconds = audioDelayMilliseconds.map(PlayerAudioSyncPolicy.bounded)
        copy.framing = framing?.validated
        copy.subtitlePosition = subtitlePosition.flatMap { WindowCaptionPosition.range.contains($0) ? $0 : nil }
        return copy
    }

    static func decode(_ value: String?) -> Self {
        guard let value, value.utf8.count <= 8_192,
              let decoded = try? JSONDecoder().decode(Self.self, from: Data(value.utf8)) else { return .empty }
        return decoded.normalized
    }

    var encoded: String? {
        guard self != .empty, let data = try? JSONEncoder().encode(normalized) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
