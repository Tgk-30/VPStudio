import AVFoundation

/// The alternate item is not visible until native track identity can be
/// resolved unambiguously. Never guess by an option's position in an array.
@MainActor
struct NativeLoadedSubtitleRendition {
    let item: AVPlayerItem
    let group: AVMediaSelectionGroup
    let preferredLoadedOption: AVMediaSelectionOption?
    let audio: TrackMapping?
    let embedded: TrackMapping?
    private let loadedOptions: [Int: AVMediaSelectionOption]
    private let fileComposition: NativeLoadedSubtitleComposition?

    init(_ composition: NativeLoadedSubtitleComposition, trackID: Int) {
        item = AVPlayerItem(asset: composition.asset)
        group = composition.group
        preferredLoadedOption = composition.option
        loadedOptions = [trackID: composition.option]
        audio = nil
        embedded = nil
        fileComposition = composition
    }

    private init(item: AVPlayerItem, group: AVMediaSelectionGroup, loadedOptions: [Int: AVMediaSelectionOption],
                 preferredID: Int?,
                 audio: TrackMapping?, embedded: TrackMapping?) {
        self.item = item
        self.group = group
        self.loadedOptions = loadedOptions
        preferredLoadedOption = preferredID.flatMap { loadedOptions[$0] }
        self.audio = audio
        self.embedded = embedded
        fileComposition = nil
    }

    func loadedID(for option: AVMediaSelectionOption) -> Int? {
        loadedOptions.first { $0.value == option }?.key
    }

    static func prepareHLS(original: NativeMediaVODPlayerItem, sources: [NativeLoadedSubtitleHLS.Source],
                           preferredID: Int?, sourceTime: TimeInterval,
                           indexedTiming: NativeIndexedSubtitleTiming? = nil) async throws -> Self {
        try await prepareHLS(original: original, session: original.nativeMediaSession, sources: sources,
                             preferredID: preferredID, sourceTime: sourceTime, indexedTiming: indexedTiming)
    }

    static func prepareRemoteProgressive(original: AVPlayerItem, stream: StreamInfo,
                                         sources: [NativeLoadedSubtitleHLS.Source], preferredID: Int,
                                         sourceTime: TimeInterval) async throws -> Self {
        guard sources.contains(where: { $0.id == preferredID }),
              sourceTime.isFinite, sourceTime >= 0 else { throw NativeLoadedSubtitleComposition.Failure.invalidComposition }
        let inventory = try await NativeLoadedSubtitleComposition.inspectRemoteProgressive(source: original.asset, stream: stream)
        try Task.checkCancellation()
        let session = try NativeMediaVODSession(stream: stream)
        return try await preparePacketPreserving(original: original, session: session, inventory: inventory,
                                                 sources: sources, preferredID: preferredID, sourceTime: sourceTime)
    }

    static func prepareLocalFile(original: AVPlayerItem, sources: [NativeLoadedSubtitleHLS.Source],
                                 preferredID: Int?, sourceTime: TimeInterval, scratch: URL) async throws -> Self {
        let preferred = preferredID.flatMap { id in sources.first { $0.id == id } }
        guard !sources.isEmpty, preferredID == nil || preferred != nil else {
            throw NativeLoadedSubtitleComposition.Failure.invalidComposition
        }
        let inventory = try await NativeLoadedSubtitleComposition.inspect(
            source: original.asset, allowsEmbeddedText: true, allowsMultipleAudio: true, allowsPacketCopiedHEVC: true,
            allowsIndexedChapters: true)
        let (url, tracks, _, forcedByTextID, videoCodec, _, chapters) = inventory
        let audioCount = tracks.lazy.filter { $0.mediaType == .audio }.count
        // Prefer WebVTT for styled text when the source can be indexed.
        // The reference composition can carry one caption, but not alternate
        // audio, embedded captions or chapter identity.
        let prefersStyledHLS = preferred.map { !$0.styles.isEmpty } ?? false
        let requiresHEVCPacketCopy = videoCodec == .hevc
        if requiresHEVCPacketCopy || sources.count > 1 || preferred == nil || !forcedByTextID.isEmpty
            || prefersStyledHLS || audioCount > 1 || chapters.requiresIndex {
            do {
                let filePin = NativeMediaFileReader.RepresentationPin()
                let session = try NativeMediaVODSession(container: .isoBaseMedia, maximumVideoLookahead: 0) { _ in
                    try NativeMediaFileReader(url: url, representationPin: filePin)
                }
                return try await preparePacketPreserving(original: original, session: session, inventory: inventory,
                    sources: sources, preferredID: preferredID, sourceTime: sourceTime)
            } catch {
                try Task.checkCancellation()
                guard !requiresHEVCPacketCopy, preferred != nil, forcedByTextID.isEmpty,
                      (!prefersStyledHLS || sources.count == 1), audioCount <= 1, !chapters.requiresIndex else { throw error }
                // An unindexable file can still carry its selected caption
                // without re-encoding the original picture.
            }
        }
        guard let preferred else { throw NativeLoadedSubtitleComposition.Failure.invalidComposition }
        let composition = try await NativeLoadedSubtitleComposition.prepare(source: original.asset, cues: preferred.cues, styles: preferred.styles,
            offset: preferred.offset, language: preferred.language, scratch: scratch, mediaInterval: preferred.mediaInterval)
        return .init(composition, trackID: preferred.id)
    }

    private static func preparePacketPreserving(original: AVPlayerItem, session: NativeMediaVODSession,
                                               inventory: NativeLoadedSubtitleComposition.Inventory,
                                               sources: [NativeLoadedSubtitleHLS.Source], preferredID: Int?,
                                               sourceTime: TimeInterval) async throws -> Self {
        let (_, tracks, duration, forcedByTextID, videoCodec, hdr, chapters) = inventory
        let audioCount = tracks.lazy.filter { $0.mediaType == .audio }.count
        do {
            _ = try await session.start(preparingSourceTime: sourceTime,
                                        verifiesAuthoredCaptionsAtStartup: !forcedByTextID.isEmpty,
                                        requiresPacketPreservation: true)
            try Task.checkCancellation()
            // The alternate has its own validator-pinned source reader. Do
            // not mount it unless it represents the original authored media.
            guard session.matchesPacketPreservingFile(duration: duration.seconds, audioCount: audioCount,
                                                      forcedByTextID: forcedByTextID, videoCodec: videoCodec,
                                                      hdr: hdr, chapters: chapters) else {
                throw NativeLoadedSubtitleComposition.Failure.invalidComposition
            }
            return try await prepareHLS(original: original, session: session, sources: sources,
                                        preferredID: preferredID, sourceTime: sourceTime,
                                        localInventory: (audioCount, forcedByTextID.count))
        } catch {
            await session.shutdown()
            throw error
        }
    }

    private static func prepareHLS(original: AVPlayerItem, session: NativeMediaVODSession,
                                   sources: [NativeLoadedSubtitleHLS.Source], preferredID: Int?,
                                   sourceTime: TimeInterval, localInventory: (audio: Int, text: Int)? = nil,
                                   indexedTiming: NativeIndexedSubtitleTiming? = nil) async throws -> Self {
        let (url, endpoint, choices) = try await session.loadedSubtitleEndpoint(sources: sources, requiredID: preferredID,
                                                                                sourceTime: sourceTime, indexedTiming: indexedTiming)
        let item = NativeMediaVODPlayerItem(url: url, session: session, loadedSubtitleEndpoint: endpoint)
        item.preferredForwardBufferDuration = original.preferredForwardBufferDuration
        do {
            return try await withTaskCancellationHandler {
                try Task.checkCancellation()
                return try await matchHLSOptions(in: item, original: original, choices: choices, preferredID: preferredID,
                                                 localInventory: localInventory)
            } onCancel: {
                // Only retire the alternate endpoint. The original item and
                // the shared indexed media session still belong to playback.
                endpoint.stop()
            }
        } catch {
            endpoint.stop()
            throw error
        }
    }

    private static func matchHLSOptions(in item: NativeMediaVODPlayerItem, original: AVPlayerItem,
                                        choices: [NativeLoadedSubtitleHLS.Choice], preferredID: Int?,
                                        localInventory: (audio: Int, text: Int)?) async throws -> Self {
        let sourceInventory = item.nativeMediaSession.authoredRenditionCounts
        guard let group = try await item.asset.loadMediaSelectionGroup(for: .legible)
        else { throw NativeLoadedSubtitleComposition.Failure.invalidComposition }
        let previousSubtitles = try await original.asset.loadMediaSelectionGroup(for: .legible)
        let sharesIndexedSource = (original as? NativeMediaVODPlayerItem)?.nativeMediaSession === item.nativeMediaSession
        let embedded: TrackMapping?
        let loadedOptions: [Int: AVMediaSelectionOption]
        let regular = group.options.filter { !$0.hasMediaCharacteristic(.containsOnlyForcedSubtitles) }
        if let localInventory {
            guard group.allowsEmptySelection, group.options.count == choices.count + localInventory.text
            else { throw NativeLoadedSubtitleComposition.Failure.invalidComposition }
            // Demultiplex by actual authored name before matching embedded
            // options. A loaded French track is not the embedded French track.
            loadedOptions = try await matchLoaded(choices, in: regular)
            let sourceOptions = group.options.filter { !loadedOptions.values.contains($0) }
            switch (previousSubtitles, localInventory.text) {
            case (nil, 0): embedded = nil
            case let (source?, count) where count > 0:
                embedded = try TrackMapping(localText: source, alternate: group, embeddedOptions: sourceOptions)
            default: throw NativeLoadedSubtitleComposition.Failure.invalidComposition
            }
        } else if sourceInventory?.text == 0, let previousSubtitles, previousSubtitles.options.count == 1,
                  isAdvisoryGroup(previousSubtitles, type: .closedCaption),
                  group.allowsEmptySelection, group.options.count == choices.count {
            // With no timed-text rendition in the original master, AVKit
            // can still expose an unlabelled in-band CC option. Keep the
            // group for the selection check at presentation time. If that
            // option is selected, it must not be silently treated as Off.
            loadedOptions = try await matchLoaded(choices, in: regular)
            embedded = TrackMapping(unmappedOriginal: previousSubtitles, alternate: group)
        } else {
            if sharesIndexedSource, let previousSubtitles, previousSubtitles.options.count > 1 {
                embedded = try await TrackMapping(indexedHLSText: previousSubtitles, alternate: group,
                    renditionNames: item.nativeMediaSession.subtitleRenditionNames)
            } else {
                embedded = try previousSubtitles.map { try TrackMapping(original: $0, alternate: group, isLegible: true) }
            }
            let authored = regular.filter { embedded?.original(for: $0) == nil }
            guard authored.count == choices.count else { throw NativeLoadedSubtitleComposition.Failure.invalidComposition }
            loadedOptions = try await matchLoaded(choices, in: authored, permitsSingleUnnamed: true)
        }
        let originalAudio = try await original.asset.loadMediaSelectionGroup(for: .audible)
        let alternateAudio = try await item.asset.loadMediaSelectionGroup(for: .audible)
        let audio: TrackMapping?
        if let localInventory {
            switch localInventory.audio {
            case 0: audio = nil // No authored audio; HLS can expose an "Unknown" virtual option.
            case 1:
                guard let target = alternateAudio, target.options.count == 1 else {
                    throw NativeLoadedSubtitleComposition.Failure.invalidComposition
                }
                audio = try originalAudio.map { try TrackMapping(singleSource: $0, alternate: target) }
            default:
                guard let originalAudio, let alternateAudio else {
                    throw NativeLoadedSubtitleComposition.Failure.invalidComposition
                }
                audio = try await TrackMapping(localAudio: originalAudio, alternate: alternateAudio,
                    verifiedTrackCount: localInventory.audio, plannedNames: item.nativeMediaSession.localAudioNames)
            }
        } else if sourceInventory?.audio == 0, isAdvisoryGroup(originalAudio, type: .audio),
                  isAdvisoryGroup(alternateAudio, type: .audio) {
            audio = nil
        } else {
            switch (originalAudio, alternateAudio) {
            case (nil, nil): audio = nil
            case let (source?, target?):
                if sharesIndexedSource, source.options.count > 1 {
                    audio = try await TrackMapping(indexedHLSAudio: source, alternate: target,
                        renditionNames: item.nativeMediaSession.audioRenditionNames)
                } else {
                    audio = try TrackMapping(original: source, alternate: target, isLegible: false)
                }
                guard audio?.count == target.options.count else { throw NativeLoadedSubtitleComposition.Failure.invalidComposition }
            default: throw NativeLoadedSubtitleComposition.Failure.invalidComposition
            }
        }
        try Task.checkCancellation()
        return Self(item: item, group: group, loadedOptions: loadedOptions, preferredID: preferredID, audio: audio, embedded: embedded)
    }

    private static func isAdvisoryGroup(_ group: AVMediaSelectionGroup?, type: AVMediaType) -> Bool {
        guard let group else { return true }
        return group.allowsEmptySelection && group.options.count <= 1 && group.options.allSatisfy {
            $0.mediaType == type && $0.extendedLanguageTag == nil && $0.locale == nil
                && $0.commonMetadata.isEmpty && !$0.hasMediaCharacteristic(.containsOnlyForcedSubtitles)
                && !$0.hasMediaCharacteristic(.describesVideoForAccessibility)
                && !$0.hasMediaCharacteristic(.enhancesSpeechIntelligibility)
                && !$0.hasMediaCharacteristic(.isAuxiliaryContent)
        }
    }

    private static func matchLoaded(_ choices: [NativeLoadedSubtitleHLS.Choice], in options: [AVMediaSelectionOption],
                                    permitsSingleUnnamed: Bool = false) async throws -> [Int: AVMediaSelectionOption] {
        let labels = try await authoredLabels(for: options)
        var loaded: [Int: AVMediaSelectionOption] = [:]
        for choice in choices {
            let matches = zip(options, labels).compactMap { option, label in label == choice.name ? option : nil }
            let onlyOption = permitsSingleUnnamed && choices.count == 1 && options.count == 1 ? options.first : nil
            guard let option = matches.count == 1 ? matches.first : onlyOption,
                  loaded[choice.id] == nil, !loaded.values.contains(option)
            else { throw NativeLoadedSubtitleComposition.Failure.invalidComposition }
            loaded[choice.id] = option
        }
        return loaded
    }

    private static func authoredLabels(for options: [AVMediaSelectionOption]) async throws -> [String] {
        var labels: [String] = []
        for option in options {
            labels.append(try await renditionName(of: option) ?? option.displayName)
        }
        return labels
    }

    private static func renditionName(of option: AVMediaSelectionOption) async throws -> String? {
        // displayName is localized and can append a language. Read the
        // manifest's own NAME through the public AVMetadataItem surface.
        let names = option.commonMetadata.filter { $0.identifier?.rawValue == "m3u8/NAME" }
        guard names.count <= 1 else { throw NativeLoadedSubtitleComposition.Failure.invalidComposition }
        return try await names.first?.load(.stringValue)
    }

    struct TrackMapping {
        let originalGroup: AVMediaSelectionGroup
        let alternateGroup: AVMediaSelectionGroup
        private let options: [(original: AVMediaSelectionOption, alternate: AVMediaSelectionOption)]
        var count: Int { options.count }

        private static func audioRoles(of option: AVMediaSelectionOption) -> Set<AVMediaCharacteristic> {
            let roles: [AVMediaCharacteristic] = [.describesVideoForAccessibility, .enhancesSpeechIntelligibility, .isAuxiliaryContent]
            return Set(roles.filter { option.hasMediaCharacteristic($0) })
        }

        private struct AudioIdentity: Hashable {
            let language: String
            let roles: Set<AVMediaCharacteristic>
        }

        private struct AudioKey: Hashable {
            let identity: AudioIdentity
            let authoredName: String?
        }

        private static func audioIdentity(of option: AVMediaSelectionOption, isManualAlternate: Bool = false) -> AudioIdentity? {
            guard option.mediaType == .audio,
                  let language = NativeMediaVODPlan.language(option.extendedLanguageTag)?.lowercased(),
                  !language.isEmpty, language != "und" else { return nil }
            var roles = audioRoles(of: option)
            // AVFoundation can infer auxiliary-content from AUTOSELECT=NO.
            // Disregard that synthesized role only for an exact rendition
            // from our ISO plan, never for an original or remote option.
            if isManualAlternate { roles.remove(.isAuxiliaryContent) }
            return AudioIdentity(language: language, roles: roles)
        }

        fileprivate init(unmappedOriginal: AVMediaSelectionGroup, alternate: AVMediaSelectionGroup) {
            originalGroup = unmappedOriginal
            alternateGroup = alternate
            options = []
        }

        /// Used only after AVAsset and the packet-copy plan verify one actual
        /// audio track on both sides. Different container display labels do
        /// not make that track a different language or edition.
        init(singleSource: AVMediaSelectionGroup, alternate: AVMediaSelectionGroup) throws {
            guard singleSource.options.count == 1, let source = singleSource.options.first,
                  alternate.options.count == 1, let target = alternate.options.first else {
                throw NativeLoadedSubtitleComposition.Failure.invalidComposition
            }
            originalGroup = singleSource
            alternateGroup = alternate
            options = [(source, target)]
        }

        /// Both items serve the same owned audio master. AVFoundation may
        /// localize different authored mixes to the same display name.
        init(indexedHLSAudio source: AVMediaSelectionGroup, alternate: AVMediaSelectionGroup,
             renditionNames: Set<String>) async throws {
            guard source.options.count == alternate.options.count,
                  source.allowsEmptySelection == alternate.allowsEmptySelection else {
                throw NativeLoadedSubtitleComposition.Failure.invalidComposition
            }
            func names(in group: AVMediaSelectionGroup) async throws -> [String: AVMediaSelectionOption]? {
                var result: [String: AVMediaSelectionOption] = [:]
                for option in group.options {
                    guard let name = try await NativeLoadedSubtitleRendition.renditionName(of: option) else { return nil }
                    guard renditionNames.contains(name), result.updateValue(option, forKey: name) == nil else {
                        throw NativeLoadedSubtitleComposition.Failure.invalidComposition
                    }
                }
                return result
            }
            guard let original = try await names(in: source), let target = try await names(in: alternate) else {
                // Without names, the existing strict language/role/display
                // comparison is still safe if it yields a unique match.
                try self.init(original: source, alternate: alternate, isLegible: false)
                return
            }
            try Task.checkCancellation()
            let pairs = try original.map { name, before in
                guard let after = target[name], before.mediaType == .audio, after.mediaType == .audio,
                      before.extendedLanguageTag == after.extendedLanguageTag, Self.audioRoles(of: before) == Self.audioRoles(of: after)
                else { throw NativeLoadedSubtitleComposition.Failure.invalidComposition }
                return (before, after)
            }
            self.init(originalGroup: source, alternateGroup: alternate, options: pairs)
        }

        private init(originalGroup: AVMediaSelectionGroup, alternateGroup: AVMediaSelectionGroup,
                     options: [(AVMediaSelectionOption, AVMediaSelectionOption)]) {
            self.originalGroup = originalGroup
            self.alternateGroup = alternateGroup
            self.options = options
        }

        /// Match only embedded tracks from the shared master. Other NAMEs in
        /// the alternate group are loaded captions, even in the same language.
        init(indexedHLSText source: AVMediaSelectionGroup, alternate: AVMediaSelectionGroup,
             renditionNames: Set<String>) async throws {
            guard source.options.count == renditionNames.count,
                  source.allowsEmptySelection == alternate.allowsEmptySelection else {
                throw NativeLoadedSubtitleComposition.Failure.invalidComposition
            }
            var targetByName: [String: AVMediaSelectionOption] = [:]
            for option in alternate.options {
                guard let name = try await NativeLoadedSubtitleRendition.renditionName(of: option),
                      renditionNames.contains(name) else { continue }
                guard targetByName.updateValue(option, forKey: name) == nil else {
                    throw NativeLoadedSubtitleComposition.Failure.invalidComposition
                }
            }
            var pairs: [(AVMediaSelectionOption, AVMediaSelectionOption)] = []
            for option in source.options {
                guard let name = try await NativeLoadedSubtitleRendition.renditionName(of: option),
                      let target = targetByName.removeValue(forKey: name),
                      target.mediaType == option.mediaType, target.extendedLanguageTag == option.extendedLanguageTag,
                      Self.preservesCaptionRole(from: option, to: target)
                else { throw NativeLoadedSubtitleComposition.Failure.invalidComposition }
                pairs.append((option, target))
            }
            try Task.checkCancellation()
            self.init(originalGroup: source, alternateGroup: alternate, options: pairs)
        }

        /// Use language and role first. Within a repeated identity require
        /// a bijection of authored names from the persistent-track-ID join.
        /// One untitled complement can match; two identical keys cannot.
        init(localAudio: AVMediaSelectionGroup, alternate: AVMediaSelectionGroup,
             verifiedTrackCount: Int, plannedNames: [NativeMediaVODPlan.LocalAudioName]) async throws {
            guard localAudio.options.count == verifiedTrackCount, alternate.options.count == verifiedTrackCount,
                  plannedNames.count == verifiedTrackCount,
                  localAudio.allowsEmptySelection == alternate.allowsEmptySelection else {
                throw NativeLoadedSubtitleComposition.Failure.invalidComposition
            }
            let planned = Dictionary(grouping: plannedNames, by: \.rendition)
            let hasManualAlternate = plannedNames.contains(where: \.isManualAlternate)
            var targets: [(option: AVMediaSelectionOption, identity: AudioIdentity, planned: NativeMediaVODPlan.LocalAudioName?)] = []
            var matchedLabels = Set<String>()
            for target in alternate.options {
                let match: NativeMediaVODPlan.LocalAudioName?
                if let label = try await NativeLoadedSubtitleRendition.renditionName(of: target) {
                    guard let entries = planned[label], entries.count == 1, matchedLabels.insert(label).inserted else {
                        throw NativeLoadedSubtitleComposition.Failure.invalidComposition
                    }
                    match = entries[0]
                } else {
                    guard !hasManualAlternate else { throw NativeLoadedSubtitleComposition.Failure.invalidComposition }
                    match = nil
                }
                guard let identity = Self.audioIdentity(of: target, isManualAlternate: match?.isManualAlternate == true) else {
                    throw NativeLoadedSubtitleComposition.Failure.invalidComposition
                }
                targets.append((target, identity, match))
            }
            let duplicates = Set(Dictionary(grouping: targets, by: \.identity).filter { $0.value.count > 1 }.keys)
            var byIdentity: [AudioKey: AVMediaSelectionOption] = [:]
            for (target, identity, match) in targets {
                guard !duplicates.contains(identity) || match != nil else {
                    throw NativeLoadedSubtitleComposition.Failure.invalidComposition
                }
                let name = duplicates.contains(identity) ? match?.authored : nil
                guard byIdentity.updateValue(target, forKey: AudioKey(identity: identity, authoredName: name)) == nil
                else { throw NativeLoadedSubtitleComposition.Failure.invalidComposition }
            }

            var pairs: [(AVMediaSelectionOption, AVMediaSelectionOption)] = []
            for source in localAudio.options {
                guard let identity = Self.audioIdentity(of: source) else {
                    throw NativeLoadedSubtitleComposition.Failure.invalidComposition
                }
                let name = duplicates.contains(identity) ? await NativeISOAudioName.read(from: source.commonMetadata) : nil
                guard let target = byIdentity.removeValue(forKey: AudioKey(identity: identity, authoredName: name))
                else { throw NativeLoadedSubtitleComposition.Failure.invalidComposition }
                pairs.append((source, target))
            }
            try Task.checkCancellation()
            originalGroup = localAudio
            alternateGroup = alternate
            options = pairs
        }

        init(original: AVMediaSelectionGroup, alternate: AVMediaSelectionGroup, isLegible: Bool) throws {
            originalGroup = original
            alternateGroup = alternate
            var pairs: [(AVMediaSelectionOption, AVMediaSelectionOption)] = []
            for source in original.options {
                let matches = alternate.options.filter { option in
                    let sameRole = isLegible
                        ? Self.preservesCaptionRole(from: source, to: option)
                        : Self.audioRoles(of: source) == Self.audioRoles(of: option)
                    return sameRole && option.displayName == source.displayName && option.mediaType == source.mediaType
                        && option.extendedLanguageTag == source.extendedLanguageTag && option.locale == source.locale
                }
                guard matches.count == 1, let match = matches.first, !pairs.contains(where: { $0.1 == match })
                else { throw NativeLoadedSubtitleComposition.Failure.invalidComposition }
                pairs.append((source, match))
            }
            options = pairs
        }

        private static func preservesCaptionRole(from source: AVMediaSelectionOption, to target: AVMediaSelectionOption) -> Bool {
            let roles = PlayerNativeSubtitlePolicy.accessibilityCharacteristics + [.containsOnlyForcedSubtitles]
            return roles.allSatisfy { source.hasMediaCharacteristic($0) == target.hasMediaCharacteristic($0) }
        }

        /// Match actual indexed text by language and forcing. An MP4 option
        /// can be virtual forced-only even where no forced samples exist.
        init(localText: AVMediaSelectionGroup, alternate: AVMediaSelectionGroup,
             embeddedOptions: [AVMediaSelectionOption]) throws {
            func isForced(_ option: AVMediaSelectionOption) -> Bool {
                option.hasMediaCharacteristic(.containsOnlyForcedSubtitles)
            }
            func language(_ option: AVMediaSelectionOption) -> String? {
                guard let tag = NativeMediaVODPlan.language(option.extendedLanguageTag)?.lowercased(),
                      !tag.isEmpty, tag != "und" else { return nil }
                return tag
            }
            let forced = embeddedOptions.filter(isForced)
            let forcedTags = Set(forced.compactMap(language))
            let sources = localText.options.filter { option in
                !isForced(option) || language(option).map { forcedTags.contains($0) } == true
            }
            guard !sources.isEmpty, sources.count == embeddedOptions.count
            else { throw NativeLoadedSubtitleComposition.Failure.invalidComposition }
            // The indexed alternate has already qualified any forced cues
            // inherited by an imported rendition. Map original options only.
            var pairs: [(AVMediaSelectionOption, AVMediaSelectionOption)] = []
            for source in sources {
                guard let tag = language(source) else { throw NativeLoadedSubtitleComposition.Failure.invalidComposition }
                let matches = embeddedOptions.filter { language($0) == tag && isForced($0) == isForced(source) }
                guard matches.count == 1, let match = matches.first, !pairs.contains(where: { $0.1 == match })
                else { throw NativeLoadedSubtitleComposition.Failure.invalidComposition }
                pairs.append((source, match))
            }
            originalGroup = localText
            alternateGroup = alternate
            options = pairs
        }

        func original(for option: AVMediaSelectionOption) -> AVMediaSelectionOption? {
            options.first { $0.alternate == option }?.original
        }

        func alternateSelection(in item: AVPlayerItem) -> AVMediaSelectionOption? {
            guard let selected = item.currentMediaSelection.selectedMediaOption(in: originalGroup) else { return nil }
            return options.first { $0.original == selected }?.alternate
        }

        func canCopySelection(from item: AVPlayerItem) -> Bool {
            if let selected = item.currentMediaSelection.selectedMediaOption(in: originalGroup) {
                return options.contains { $0.original == selected }
            }
            return alternateGroup.allowsEmptySelection
        }

        func copyToAlternate(from source: AVPlayerItem, to target: AVPlayerItem) -> Bool {
            if let selected = source.currentMediaSelection.selectedMediaOption(in: originalGroup) {
                guard let option = options.first(where: { $0.original == selected })?.alternate else { return false }
                target.select(option, in: alternateGroup)
            } else if alternateGroup.allowsEmptySelection {
                target.select(nil, in: alternateGroup)
            } else {
                return false
            }
            return true
        }
    }
}
