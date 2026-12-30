import CryptoKit
import Foundation

enum ExternalSubtitlePreparationError: LocalizedError, Equatable {
    case invalidPair, unavailableFile, unsupportedFormat, unsupportedTimedText, tooLarge, noVisibleCues, trackLibraryFull
    case episodeClockChanged, episodeTimingDoesNotFit, noVisibleCuesInEpisode

    var errorDescription: String? {
        switch self {
        case .invalidPair: "Choose one subtitle file, or select the matching .idx and .sub files together."
        case .unavailableFile: "The subtitle file could not be opened. Your current subtitles haven’t changed."
        case .unsupportedFormat: "This subtitle format isn’t supported. Choose another subtitle."
        case .unsupportedTimedText: "This TTML file couldn’t be read as timed dialogue. Try another TTML, WebVTT or SRT file. Your current subtitles haven’t changed."
        case .tooLarge: "This subtitle exceeds the file size limit. Your current subtitles haven’t changed."
        case .noVisibleCues: "This file contains no readable timed captions. Choose another subtitle."
        case .trackLibraryFull: "The loaded subtitle list is full. Remove a track before adding another."
        case .episodeClockChanged: "The episode’s timing changed. Your subtitles haven’t changed. Check this subtitle again."
        case .episodeTimingDoesNotFit: "These subtitle times don’t fit this episode. Choose a file for this episode, or use Full Video timing."
        case .noVisibleCuesInEpisode: "This subtitle has no timed captions in this episode. Choose another subtitle."
        }
    }
}

/// Identifies an already admitted caption, never an authority to fetch one.
/// Server results are scoped to the issuing destination and search title.
enum ExternalSubtitleCatalogKey: Hashable, Sendable {
    case openSubtitles(Int)
    case yawfStream(destination: UUID, fileID: String, imdbID: String?, catalogScope: String? = nil)
    case localFile(String)
    case localEpisodeFile(String, LocalSubtitleEpisodeClock)
    case embeddedTextCopy(session: UUID, track: Int32)
    case localEmbeddedTextCopy(sourceID: String, language: String?)

    static func direct(_ subtitle: Subtitle) -> Self? {
        guard let fileID = subtitle.fileId, fileID > 0 else { return nil }
        return .openSubtitles(fileID)
    }

    /// Compare only against fresh search results. A session ID expires on
    /// relaunch; the catalog, title and file identify the choice, not a grant.
    var preferenceFingerprint: String? {
        switch self {
        case .openSubtitles(let id) where id > 0:
            return Self.digest(["opensubtitles", String(id)])
        case let .yawfStream(_, fileID, imdbID?, scope?):
            return Self.digest(["yawf", scope, imdbID, fileID])
        default:
            return nil
        }
    }

    private static let hex = Array("0123456789abcdef".utf8)

    static func digest(_ fields: [String]) -> String {
        let identity = fields.map { "\($0.utf8.count):\($0)" }.joined()
        var bytes: [UInt8] = []
        bytes.reserveCapacity(64)
        for byte in SHA256.hash(data: Data(identity.utf8)) {
            bytes.append(hex[Int(byte >> 4)])
            bytes.append(hex[Int(byte & 15)])
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}

enum SubtitleFileLanguage: Hashable, Sendable {
    case automatic
    case unspecified
    case language(String)

    private static let knownCodes = Set(NSLocale.isoLanguageCodes)
    private static let terminalCaptionQualifiers: Set<String> = ["forced", "sdh", "cc"]

    func code(for fileName: String) -> String {
        switch self {
        case .unspecified: return ""
        case .language(let code): return Self.validatedTag(code) ?? ""
        case .automatic:
            // A terminal, dotted tag is an explicit file convention. Do
            // not infer a language from the movie title or subtitle text.
            // One recognized caption qualifier may follow that tag.
            let stem = (fileName as NSString).deletingPathExtension
            guard let separator = stem.lastIndex(of: "."), separator != stem.startIndex else { return "" }
            let terminal = String(stem[stem.index(after: separator)...])
            guard Self.terminalCaptionQualifiers.contains(terminal.lowercased()) else {
                return Self.validatedTag(terminal) ?? ""
            }
            let preceding = stem[..<separator]
            guard let languageSeparator = preceding.lastIndex(of: "."),
                  languageSeparator != preceding.startIndex else { return "" }
            let language = String(preceding[preceding.index(after: languageSeparator)...])
            // SDH also has an ISO language interpretation. Two qualifier
            // tokens are not enough evidence to pick that interpretation.
            guard !Self.terminalCaptionQualifiers.contains(language.lowercased()) else { return "" }
            return Self.validatedTag(language) ?? ""
        }
    }

    private static func validatedTag(_ raw: String) -> String? {
        guard raw.utf8.count <= 15 else { return nil }
        let parts = raw.replacingOccurrences(of: "_", with: "-").lowercased()
            .split(separator: "-", omittingEmptySubsequences: false)
        func letters(_ value: Substring) -> Bool { value.utf8.allSatisfy { (97...122).contains($0) } }
        guard let first = parts.first, (2...3).contains(first.count), letters(first),
              !["und", "unk", "zxx", "mis", "mul"].contains(first), parts.count <= 3
        else { return nil }
        let language = Locale.LanguageCode(String(first))
        let base = language.identifier(.alpha2) ?? language.identifier(.alpha3) ?? String(first)
        guard knownCodes.contains(base) || knownCodes.contains(String(first)) else { return nil }
        var tag = base
        var tail = parts.dropFirst()
        if let script = tail.first, script.count == 4, letters(script) {
            tag += "-" + script.capitalized
            tail = tail.dropFirst()
        }
        if let region = tail.first {
            guard tail.count == 1,
                  (region.count == 2 && letters(region))
                  || (region.count == 3 && region.utf8.allSatisfy { (48...57).contains($0) }) else { return nil }
            tag += "-" + region.uppercased()
        }
        return tag
    }
}

/// Source-time proof for an episode in a combined video. Neither a release
/// name by itself nor a chapter number can supply the offset.
struct CatalogEpisodeSubtitleClock: Equatable, Sendable {
    let coordinate: EpisodePlaybackCoordinate
    let interval: Range<TimeInterval>

    init?(coordinate: EpisodePlaybackCoordinate, fileName: String, chapters: [VPPlayerEngine.ChapterInfo],
          duration: TimeInterval) {
        guard let placement = EpisodeTokenMatcher.combinedEpisodePlacement(in: fileName,
            for: .init(season: coordinate.season, episode: coordinate.episode)),
              let bounds = PlayerEpisodeChapterBounds.resolve(coordinate: coordinate, fileName: fileName,
                chapters: chapters, duration: duration), let start = bounds.start, start > 0,
              placement.following == nil || bounds.followingStart != nil else { return nil }
        let end = bounds.followingStart ?? duration
        guard end.isFinite, start < end else { return nil }
        self.coordinate = coordinate
        interval = start..<end
    }

    func alignedTimeline(_ timeline: SubtitleCueTimeline, for subtitle: Subtitle) -> SubtitleCueTimeline? {
        // Filename and provider release label can disagree. Use the
        // stronger claim only when the other label doesn't contradict it.
        let labels = [subtitle.fileName, subtitle.releaseName].compactMap { $0 }
        var hasExactClaim = false
        for raw in labels {
            if raw.isEmpty { continue }
            guard let label = SubtitleReleaseNameMatch.catalogName(raw) else { return nil }
            switch EpisodeTokenMatcher.fileClaim(title: label, season: coordinate.season, episode: coordinate.episode) {
            case .standalone:
                guard EpisodeTokenMatcher.hasStandaloneClockClaim(label, season: coordinate.season,
                    episode: coordinate.episode) else { return nil }
                hasExactClaim = true
            case .conflicts, .bundle: return nil
            case .episodeOnly, .unlabeled: break
            }
        }
        let start = interval.lowerBound
        let length = interval.upperBound - start
        guard hasExactClaim, timeline.inputCueCount == timeline.cues.count,
              timeline.cues.contains(where: { !$0.text.isEmpty && $0.startTime < start }),
              timeline.cues.allSatisfy({ $0.startTime.isFinite && $0.endTime.isFinite
                && $0.startTime >= 0 && $0.endTime > $0.startTime && $0.endTime <= length }) else { return nil }
        let aligned = timeline.cues.map {
            SubtitleParser.SubtitleCue(id: $0.id, startTime: start + $0.startTime,
                endTime: min(interval.upperBound, start + $0.endTime), text: $0.text)
        }
        return SubtitleCueTimeline(cues: aligned, styles: timeline.styles, usesScriptStyle: timeline.usesScriptStyle)
    }
}

enum LocalSubtitleFileTiming: String, CaseIterable, Sendable {
    case fullVideo, episode
}

struct LocalSubtitleEpisodeClock: Hashable, Sendable {
    let episodeID: String
    let coordinate: EpisodePlaybackCoordinate
    let interval: Range<TimeInterval>

    init?(scope: PlayerChapterBrowserScope) {
        guard case .episode(let id, let coordinate, let interval) = scope, !id.isEmpty,
              interval.lowerBound.isFinite, interval.upperBound.isFinite,
              interval.lowerBound >= 0, !interval.isEmpty else { return nil }
        episodeID = id
        self.coordinate = coordinate
        self.interval = interval
    }

    func align(_ timeline: SubtitleCueTimeline) throws -> SubtitleCueTimeline {
        let start = interval.lowerBound
        let length = interval.upperBound - start
        if !timeline.bitmapParts.isEmpty {
            guard timeline.inputCueCount == timeline.bitmapParts.count, timeline.bitmapParts.allSatisfy({
                $0.start >= 0 && $0.end > $0.start && $0.end <= length
            }) else { throw ExternalSubtitlePreparationError.episodeTimingDoesNotFit }
            let parts = timeline.bitmapParts.map {
                VPSubtitlePart(start: start + $0.start, end: min(interval.upperBound, start + $0.end),
                    image: $0.image, origin: $0.origin, bitmapCanvasSize: $0.bitmapCanvasSize)
            }
            return SubtitleCueTimeline(cues: [], bitmapParts: parts)
        }
        guard !timeline.cues.isEmpty, timeline.inputCueCount == timeline.cues.count,
              timeline.cues.allSatisfy({ $0.startTime.isFinite && $0.endTime.isFinite
                && $0.startTime >= 0 && $0.startTime < $0.endTime && $0.endTime <= length }) else {
            throw ExternalSubtitlePreparationError.episodeTimingDoesNotFit
        }
        let cues = timeline.cues.map {
            SubtitleParser.SubtitleCue(id: $0.id, startTime: start + $0.startTime,
                endTime: min(interval.upperBound, start + $0.endTime), text: $0.text)
        }
        return SubtitleCueTimeline(cues: cues, styles: timeline.styles, usesScriptStyle: timeline.usesScriptStyle)
    }
}

struct PreparedExternalSubtitle: Sendable {
    private static let maximumStyleBytes = 1_024 * 1_024
    let subtitle: Subtitle
    let timeline: SubtitleCueTimeline
    let localFileBody: Data?
    let catalogEpisodeClock: CatalogEpisodeSubtitleClock?
    // A source-clock track doesn't need a timing shift or episode-only
    // rendering. Keep the coverage proof separately for deferred installs.
    let automaticEpisodeCoverageClock: CatalogEpisodeSubtitleClock?
    let localEpisodeClock: LocalSubtitleEpisodeClock?

    private init(subtitle: Subtitle, timeline: SubtitleCueTimeline, localFileBody: Data? = nil,
                 catalogEpisodeClock: CatalogEpisodeSubtitleClock? = nil, localEpisodeClock: LocalSubtitleEpisodeClock? = nil,
                 automaticEpisodeCoverageClock: CatalogEpisodeSubtitleClock? = nil) {
        self.subtitle = subtitle
        self.timeline = timeline
        self.localFileBody = localFileBody
        self.catalogEpisodeClock = catalogEpisodeClock
        self.automaticEpisodeCoverageClock = automaticEpisodeCoverageClock
        self.localEpisodeClock = localEpisodeClock
    }

    var localFileTiming: LocalSubtitleFileTiming { localEpisodeClock == nil ? .fullVideo : .episode }

    var localFileTrackKey: ExternalSubtitleCatalogKey {
        if let localEpisodeClock { return .localEpisodeFile(subtitle.id, localEpisodeClock) }
        return .localFile(subtitle.id)
    }

    func usingLocalFileTiming(_ timing: LocalSubtitleFileTiming, episodeClock: LocalSubtitleEpisodeClock?) throws -> Self {
        guard timing == .episode else { return self }
        guard let episodeClock else { throw ExternalSubtitlePreparationError.episodeClockChanged }
        return try Self(subtitle: subtitle, timeline: episodeClock.align(timeline),
            localFileBody: localFileBody, localEpisodeClock: episodeClock)
    }

    static func load(_ source: Subtitle) throws -> Self {
        try Task.checkCancellation()
        let declaredFormat = source.resolvedFormat
        guard declaredFormat.isSupportedSubtitle else { throw ExternalSubtitlePreparationError.unsupportedFormat }
        guard let url = source.downloadURL, url.isFileURL,
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true else { throw ExternalSubtitlePreparationError.unavailableFile }
        return try parseBody(readBody(at: url, fileSize: values.fileSize), source: source)
    }

    private static func readBody(at url: URL, fileSize: Int?) throws -> Data {
        let limit = SubtitleParser.maximumInputBytes
        if let fileSize, fileSize > limit { throw ExternalSubtitlePreparationError.tooLarge }
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            return try handle.read(upToCount: limit + 1) ?? Data()
        } catch {
            throw ExternalSubtitlePreparationError.unavailableFile
        }
    }

    static func parseBody(_ data: Data, source: Subtitle) throws -> Self {
        guard data.count <= SubtitleParser.maximumInputBytes else { throw ExternalSubtitlePreparationError.tooLarge }
        try Task.checkCancellation()
        let declaredFormat = source.resolvedFormat
        guard declaredFormat.isSupportedSubtitle else { throw ExternalSubtitlePreparationError.unsupportedFormat }
        if declaredFormat == .bitmapSidecar {
            let parts = try NativeBitmapSidecar.decode(data)
            return Self(subtitle: source, timeline: SubtitleCueTimeline(cues: [], bitmapParts: parts))
        }
        guard let content = SubtitleTextDecoding.decode(data, language: source.language) else {
            throw ExternalSubtitlePreparationError.noVisibleCues
        }
        let format = declaredFormat == .timedSidecar ? declaredFormat : declaredFormat.confirmedByDecodedContent(content)
        var styles: [Int: NativeWindowCaptionContent.StyledCue] = [:]
        var styleBytesRemaining = maximumStyleBytes
        func retain(_ style: NativeWindowCaptionContent.StyledCue, for id: Int) {
            let cost = style.estimatedBytes
            guard cost <= styleBytesRemaining else { return }
            styles[id] = style
            styleBytesRemaining -= cost
        }
        func retainStyle(_ cue: SubtitleParser.SubtitleCue, _ payload: String, settings: String = "") {
            // Preserve portable emphasis and admitted static anchors.
            // Raw styles, fonts and animation never control the surface.
            guard styleBytesRemaining > 0, let style = NativeWindowCaptionContent.StyledCue(
                payload: payload, settings: settings, visibleText: cue.text, isSubRip: format == .srt,
                isWebVTT: format == .vtt) else { return }
            retain(style, for: cue.id)
        }
        let cues: [SubtitleParser.SubtitleCue]
        switch format {
        case .srt:
            cues = SubtitleParser.parseSubRip(content, usesOrdinalIDs: true) { cue, payload, alignment in
                retainStyle(cue, payload, settings: alignment.flatMap(NativeASSDialogue.staticAlignmentSettings) ?? "")
            }
        case .vtt:
            var leadingStyles: NativeWebVTTCue.PortableStyles?
            cues = SubtitleParser.parseVTT(content, onLeadingStyles: { leadingStyles = $0 }) { cue, payload, settings in
                guard styleBytesRemaining > 0 else { return }
                let safePayload: String
                if let leadingStyles, let structured = try? NativeWebVTTCue(identifier: nil, settings: nil, text: payload) {
                    safePayload = leadingStyles.applying(to: structured).text
                } else {
                    safePayload = payload
                }
                retainStyle(cue, safePayload, settings: settings)
            }
        case .ass, .ssa:
            cues = SubtitleParser.parseASS(content) { retainStyle($0, $1, settings: $2) }
        case .ttml:
            do {
                cues = try TTMLSubtitleParser.parse(content) { cueID, style in
                    retain(style, for: cueID)
                }
            } catch TTMLSubtitleParser.Failure.exceededLimits {
                throw ExternalSubtitlePreparationError.tooLarge
            } catch is TTMLSubtitleParser.Failure {
                throw ExternalSubtitlePreparationError.unsupportedTimedText
            }
        case .timedSidecar:
            cues = SubtitleParser.parseTimedSidecar(content)
            guard !cues.isEmpty else { throw ExternalSubtitlePreparationError.unsupportedFormat }
        case .bitmapSidecar, .unknown:
            cues = []
        }
        guard cues.contains(where: {
            $0.startTime < $0.endTime && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) else { throw ExternalSubtitlePreparationError.noVisibleCues }
        var subtitle = source
        subtitle.format = format
        let prepared = Self(subtitle: subtitle, timeline: SubtitleCueTimeline(cues: cues, styles: styles,
            usesScriptStyle: format == .ass || format == .ssa))
        try Task.checkCancellation()
        return prepared
    }

    static func loadAsync(_ source: Subtitle) async throws -> Self {
        try await loadCatalogAsync(source, episodeClock: nil)
    }

    static func loadCatalogAsync(_ source: Subtitle, episodeClock: CatalogEpisodeSubtitleClock?,
                                 requiresVisibleCueInEpisode: Bool = false) async throws -> Self {
        let work = Task.detached(priority: .userInitiated) {
            let prepared = try load(source)
            guard let episodeClock else { return prepared }
            let aligned = episodeClock.alignedTimeline(prepared.timeline, for: prepared.subtitle)
            let timeline = aligned ?? prepared.timeline
            if requiresVisibleCueInEpisode, !timeline.cues.contains(where: { cue in
                // A cue that only touches a chapter boundary isn't visible
                // in the episode. Don't guess offsets to make a file fit.
                max(cue.startTime, episodeClock.interval.lowerBound) < min(cue.endTime, episodeClock.interval.upperBound)
                    && !cue.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }) {
                throw ExternalSubtitlePreparationError.noVisibleCuesInEpisode
            }
            try Task.checkCancellation()
            if aligned == nil, !requiresVisibleCueInEpisode { return prepared }
            return Self(subtitle: prepared.subtitle, timeline: timeline,
                catalogEpisodeClock: aligned == nil ? nil : episodeClock,
                automaticEpisodeCoverageClock: requiresVisibleCueInEpisode ? episodeClock : nil)
        }
        return try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
        }
    }

    private static func selectedBytes(_ url: URL) throws -> Data {
        try Task.checkCancellation()
        guard url.isFileURL else { throw ExternalSubtitlePreparationError.unavailableFile }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink != true else {
            throw ExternalSubtitlePreparationError.unavailableFile
        }
        guard SubtitleFormat.localFilenameExtensions.contains(url.pathExtension.lowercased()) else {
            throw ExternalSubtitlePreparationError.unsupportedFormat
        }
        return try readBody(at: url, fileSize: values.fileSize)
    }

    static func loadLocalFile(_ url: URL, language: SubtitleFileLanguage = .automatic,
                              keepBody: Bool = false, indexFile: URL? = nil) throws -> Self {
        guard url.pathExtension.lowercased() != "idx" else { throw ExternalSubtitlePreparationError.invalidPair }
        var data = try selectedBytes(url)
        let format = SubtitleFormat.localFormat(for: url.lastPathComponent, data: data)
        if let indexFile {
            guard format == .bitmapSidecar, url.pathExtension.lowercased() == "sub",
                  indexFile.pathExtension.lowercased() == "idx",
                  indexFile.deletingPathExtension().lastPathComponent.caseInsensitiveCompare(
                    url.deletingPathExtension().lastPathComponent) == .orderedSame else {
                throw ExternalSubtitlePreparationError.invalidPair
            }
            data = try NativeVobSubIndex.pair(sub: data, index: selectedBytes(indexFile))
        }
        let name = url.lastPathComponent.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        let source = Subtitle(id: UUID().uuidString, language: language.code(for: url.lastPathComponent),
                              fileName: String(String.UnicodeScalarView(name).prefix(120)),
                              url: "", format: format)
        let prepared = try parseBody(data, source: source)
        return Self(subtitle: prepared.subtitle, timeline: prepared.timeline, localFileBody: keepBody ? data : nil)
    }

    static func loadBatch(_ sources: [Subtitle], limit: Int) -> [Self] {
        var prepared: [Self] = []
        for source in sources {
            guard !Task.isCancelled, prepared.count < limit else { break }
            if let track = try? load(source) { prepared.append(track) }
        }
        return prepared
    }
}

enum ExternalSubtitleFileImportTransaction {
    /// Reads the viewer's file but never owns it, including on failure or cancellation.
    @MainActor
    static func validateAndCommit(
        _ url: URL,
        isCurrent: () -> Bool,
        prepare: @Sendable (URL) async throws -> PreparedExternalSubtitle = { try await prepareFile($0) },
        commit: (PreparedExternalSubtitle) throws -> Void
    ) async throws {
        guard !Task.isCancelled, isCurrent() else { return }
        let prepared = try await prepare(url)
        guard !Task.isCancelled, isCurrent() else { return }
        try commit(prepared)
    }

    nonisolated static func prepareSelection(_ files: [URL], language: SubtitleFileLanguage = .automatic,
                                             keepBody: Bool = false, timing: LocalSubtitleFileTiming = .fullVideo,
                                             episodeClock: LocalSubtitleEpisodeClock? = nil) async throws -> PreparedExternalSubtitle {
        guard (1...2).contains(files.count), let url = files.first(where: { $0.pathExtension.lowercased() != "idx" }) else {
            throw ExternalSubtitlePreparationError.invalidPair
        }
        let index = files.first { $0.pathExtension.lowercased() == "idx" }
        guard files.count == 1 || index != nil else { throw ExternalSubtitlePreparationError.invalidPair }
        return try await prepareFile(url, language: language, keepBody: keepBody, timing: timing,
            episodeClock: episodeClock, indexFile: index)
    }

    nonisolated static func prepareFile(_ url: URL, language: SubtitleFileLanguage = .automatic,
                                        keepBody: Bool = false, timing: LocalSubtitleFileTiming = .fullVideo,
                                        episodeClock: LocalSubtitleEpisodeClock? = nil,
                                        indexFile: URL? = nil) async throws -> PreparedExternalSubtitle {
        let work = Task.detached(priority: .userInitiated) {
            try PreparedExternalSubtitle.loadLocalFile(url, language: language, keepBody: keepBody, indexFile: indexFile)
                .usingLocalFileTiming(timing, episodeClock: episodeClock)
        }
        return try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
        }
    }
}

enum ExternalSubtitleDownloadTransaction {
    private static let automaticDownloadLimit = 3

    /// A catalog match isn't proof that the file has timed dialogue. Try a
    /// small number of distinct results from this same language and title
    /// search; never continue after lifecycle, authorization or commit failure.
    @MainActor
    static func validateAndCommitFirstAutomatic(
        _ candidates: [PlayerSubtitleCatalogCandidate],
        languages: [String],
        prefersSDH: Bool = false,
        videoFileName: String? = nil,
        episodeClock: CatalogEpisodeSubtitleClock? = nil,
        preserving activeFile: URL?,
        isCurrent: () -> Bool,
        download: (PlayerSubtitleCatalogCandidate) async throws -> String,
        commit: (PreparedExternalSubtitle, URL, ExternalSubtitleCatalogKey) throws -> Void
    ) async throws {
        guard !Task.isCancelled, isCurrent() else { return }
        // Provider order breaks ties, but popularity must not override the
        // viewer's language order or select signs in place of full captions.
        let preferences = languages.map { PlayerTitlePreferences.Track(name: "", language: $0) }
        let releaseMatch = SubtitleReleaseNameMatch(videoFileName: videoFileName)
        typealias Ranked = (candidate: PlayerSubtitleCatalogCandidate, key: ExternalSubtitleCatalogKey,
                            rank: (partial: Int, language: Int, specificity: Int, accessibility: Int, release: Int, provider: Int))
        let ranked = candidates.enumerated().compactMap { index, candidate -> Ranked? in
            let subtitle = candidate.subtitle
            guard subtitle.isSupportedSubtitle, let key = candidate.playbackLibraryKey else { return nil }
            let track = PlayerSubtitlePolicy.catalogTrackPreference(for: subtitle)
            let role = track.role
            for (language, preference) in preferences.enumerated() {
                guard let specificity = preference.automaticLanguageRank(for: track) else { continue }
                return (candidate, key, (role == .forced ? 1 : 0, language, specificity,
                    (role == .sdh) == prefersSDH ? 0 : 1, releaseMatch?.matches(subtitle) == true ? 0 : 1, index))
            }
            return nil
        }.sorted { $0.rank < $1.rank }
        var attempted: Set<ExternalSubtitleCatalogKey> = []
        var lastUnusableFile: (any Error)?
        for (candidate, key, _) in ranked {
            guard !Task.isCancelled, isCurrent() else { return }
            if attempted.count == automaticDownloadLimit { break }
            guard attempted.insert(key).inserted else { continue }
            var subtitle = candidate.subtitle

            let content: String
            do {
                content = try await download(candidate)
            } catch let error where isUnusableDownload(error, candidate: candidate) {
                lastUnusableFile = error
                continue
            }
            guard !Task.isCancelled, isCurrent() else { return }
            subtitle.url = try PlayerExternalSubtitleWriter.write(content: content, source: subtitle).absoluteString
            var startedCommit = false
            do {
                try await validateAndCommit(subtitle, preserving: activeFile, isCurrent: isCurrent,
                    prepare: { try await PreparedExternalSubtitle.loadCatalogAsync($0, episodeClock: episodeClock,
                        requiresVisibleCueInEpisode: true) }) { prepared, file in
                    startedCommit = true
                    try commit(prepared, file, key)
                }
                return
            } catch let error as ExternalSubtitlePreparationError
                where !startedCommit && (error == .noVisibleCues || error == .tooLarge || error == .unsupportedTimedText
                    || error == .noVisibleCuesInEpisode) {
                lastUnusableFile = error
            }
        }
        guard !Task.isCancelled, isCurrent() else { return }
        throw lastUnusableFile ?? SubtitleError.noSubtitlesFound
    }

    private static func isUnusableDownload(_ error: any Error, candidate: PlayerSubtitleCatalogCandidate) -> Bool {
        switch candidate {
        case .direct:
            guard let error = error as? SubtitleError else { return false }
            return [.decodingFailed, .subtitleDownloadTooLarge, .subtitleFileUnavailable].contains(error)
        case .server:
            // The existing YAWF fetch endpoint uses 422 for cue parsing
            // failure. A missing endpoint (404) or generic upstream (502)
            // is not evidence against a particular caption candidate.
            if case .server(422, _)? = error as? YAWFStreamError { return true }
            return false
        }
    }

    /// Owns only the newly downloaded temporary file until installation. The
    /// current track and its file belong to the player, not to the pending job.
    @MainActor
    static func validateAndCommit(
        _ candidate: Subtitle,
        preserving activeFile: URL?,
        isCurrent: () -> Bool,
        prepare: @Sendable (Subtitle) async throws -> PreparedExternalSubtitle = PreparedExternalSubtitle.loadAsync,
        commit: (PreparedExternalSubtitle, URL) throws -> Void
    ) async throws {
        guard let file = candidate.downloadURL, file.isFileURL else {
            throw ExternalSubtitlePreparationError.unavailableFile
        }
        var installed = false
        defer {
            if !installed, file != activeFile { try? FileManager.default.removeItem(at: file) }
        }
        guard !Task.isCancelled, isCurrent() else { return }
        let prepared = try await prepare(candidate)
        guard !Task.isCancelled, isCurrent() else { return }
        try commit(prepared, file)
        installed = true
    }
}
