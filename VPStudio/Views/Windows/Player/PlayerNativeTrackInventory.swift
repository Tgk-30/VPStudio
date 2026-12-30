import AVFoundation
import MediaAccessibility

/// A refresh may suspend while reading settings, media groups or option metadata.
/// None of those waits gives it the right to publish into a different item.
@MainActor
struct PlayerNativeTrackInventory {
    struct Read: Equatable {
        fileprivate let id: UUID
        fileprivate let player: ObjectIdentifier
        fileprivate let item: ObjectIdentifier
    }

    private var latest: Read?
    private var published: Read?

    mutating func begin(player: AVPlayer, item: AVPlayerItem) -> Read {
        let read = Read(id: UUID(), player: ObjectIdentifier(player), item: ObjectIdentifier(item))
        latest = read
        return read
    }

    func owns(_ read: Read, player: AVPlayer) -> Bool {
        read == latest && read.player == ObjectIdentifier(player)
            && player.currentItem.map(ObjectIdentifier.init) == read.item
    }

    mutating func publish(_ read: Read, player: AVPlayer) -> Bool {
        guard owns(read, player: player) else { return false }
        published = read
        return true
    }

    func ownsPublishedOptions(item: AVPlayerItem, read: Read? = nil) -> Bool {
        guard let published, published.item == ObjectIdentifier(item) else { return false }
        return read == nil || published == read
    }

    mutating func reset() {
        latest = nil
        published = nil
    }

    static func authoredAudioAvailability(for item: AVPlayerItem) -> PlayerAudioTrackAvailability? {
        // AVFoundation can advertise an audio option on a video-only HLS
        // variant. Prefer the verified source inventory when it proves silence.
        guard (item as? NativeMediaVODPlayerItem)?.nativeMediaSession.authoredRenditionCounts?.audio == 0
        else { return nil }
        return .videoOnly
    }

    static func selectableOptions(for item: AVPlayerItem, group: AVMediaSelectionGroup) -> [AVMediaSelectionOption] {
        #if os(visionOS)
        if #available(visionOS 27.0, *) {
            return item.selectableMediaSelectionOptions(in: group)
        }
        #endif
        return group.options.filter(\.isPlayable)
    }

    /// AVFoundation adds a "Forced" companion to every MP4 timed-text track,
    /// even one with no forced lines. Choosing it usually shows nothing, so
    /// menus list the full track only. A separately authored forced track,
    /// or the companion that is already selected, stays.
    static func isDerivedForcedCompanion(_ option: AVMediaSelectionOption, in group: AVMediaSelectionGroup,
                                         selected: AVMediaSelectionOption?) -> Bool {
        guard option != selected, option.hasMediaCharacteristic(.containsOnlyForcedSubtitles) else { return false }
        return group.options.contains { $0 != option && $0.associatedMediaSelectionOption(in: group) == option }
    }

    static func suppressEmbeddedSubtitles(in group: AVMediaSelectionGroup?, item: AVPlayerItem) {
        guard let group else { return }
        let selection = item.currentMediaSelection
        if selection.selectedMediaOption(in: group) != nil
            || selection.mediaSelectionCriteriaCanBeAppliedAutomatically(to: group) {
            item.select(nil, in: group)
        }
    }
}

enum PlayerNativeSubtitlePolicy {
    typealias Track = PlayerTitlePreferences.Track
    static let accessibilityCharacteristics: [AVMediaCharacteristic] = [
        .transcribesSpokenDialogForAccessibility, .describesMusicAndSoundForAccessibility
    ]

    enum WindowedSelectionOwner: Equatable {
        case source, appRendered, off
    }

    @MainActor
    static func windowedSelectionOwner(item: AVPlayerItem, group: AVMediaSelectionGroup?, isWindowed: Bool,
                                       hasAppRenderedCaption: Bool, hasOffIntent: Bool) -> WindowedSelectionOwner {
        let selection = item.currentMediaSelection
        let hasExplicitSourceSelection = group.map {
            selection.selectedMediaOption(in: $0) != nil
                && !selection.mediaSelectionCriteriaCanBeAppliedAutomatically(to: $0)
        } ?? false
        return windowedSelectionOwner(isWindowed: isWindowed, hasAppRenderedCaption: hasAppRenderedCaption,
            hasOffIntent: hasOffIntent, allowsEmptySelection: group?.allowsEmptySelection == true,
            hasExplicitSourceSelection: hasExplicitSourceSelection)
    }

    static func windowedSelectionOwner(isWindowed: Bool, hasAppRenderedCaption: Bool,
                                       hasOffIntent: Bool, allowsEmptySelection: Bool,
                                       hasExplicitSourceSelection: Bool) -> WindowedSelectionOwner {
        guard isWindowed else { return .source }
        if hasAppRenderedCaption { return .appRendered }
        // Reclaim Off from AVFoundation's automatic selection, but do not
        // reinterpret an explicit track chosen in Apple's Expanded player.
        return hasOffIntent && allowsEmptySelection && !hasExplicitSourceSelection ? .off : .source
    }

    @MainActor
    static func selectSourceOption(_ option: AVMediaSelectionOption, in group: AVMediaSelectionGroup,
                                   on item: AVPlayerItem) -> Bool {
        // An option can be present in the group but unable to supply cues
        // with the current media selection. AVFoundation may still accept it.
        guard PlayerNativeTrackInventory.selectableOptions(for: item, group: group).contains(option) else { return false }
        item.select(option, in: group)
        return item.currentMediaSelection.selectedMediaOption(in: group) == option
    }

    static func track(for option: AVMediaSelectionOption, name: String, language: String?) -> Track {
        let role: Track.Role?
        if option.hasMediaCharacteristic(.containsOnlyForcedSubtitles) { role = .forced }
        else if accessibilityCharacteristics.contains(where: option.hasMediaCharacteristic) { role = .sdh }
        else { role = nil }
        return Track(name: name, language: Track.languageIdentifier(authored: option.extendedLanguageTag, locale: language),
                     declaredRole: role)
    }

    static func preferredCharacteristics(for saved: Track?, systemWantsSDH: Bool) -> [AVMediaCharacteristic]? {
        let wantsSDH = saved.map { $0.role == .sdh } ?? systemWantsSDH
        return wantsSDH ? accessibilityCharacteristics : nil
    }

    static func matchingIndex(for saved: Track, in candidates: [Track]) -> Int? {
        if saved.languageTag == nil, saved.declaredRole == nil, !saved.name.isEmpty {
            // Old subtitle preferences recorded the title before the native
            // role was available. Preserve a uniquely named exact choice.
            let exact = candidates.indices.filter {
                candidates[$0].language == saved.language
                    && candidates[$0].name.caseInsensitiveCompare(saved.name) == .orderedSame
            }
            if exact.count == 1 { return exact.first }
        }
        return saved.matchingIndex(in: candidates)
    }

    @MainActor
    static func suppressUnavailableAutomaticVariant(
        saved: Track?, candidates: [Track], item: AVPlayerItem, group: AVMediaSelectionGroup
    ) -> Bool {
        guard let saved, saved.languageTag != nil, group.allowsEmptySelection,
              matchingIndex(for: saved, in: candidates) == nil,
              item.currentMediaSelection.mediaSelectionCriteriaCanBeAppliedAutomatically(to: group) else { return false }
        item.select(nil, in: group)
        return true
    }
}

enum PlayerNativeAudioPolicy {
    typealias Track = PlayerTitlePreferences.Track

    // Use the attributes for this exact option. A variant's global format
    // list, the file name and the output device don't describe its mix.
    static func advertisedChannels(for option: AVMediaSelectionOption, in variants: [AVAssetVariant]) -> Int? {
        guard option.mediaType == .audio, variants.count <= 64 else { return nil }
        let renditions = variants.lazy.compactMap {
            $0.audioAttributes?.renditionSpecificAttributes(for: option)
        }
        return consistentChannelCount(renditions.map(\.channelCount))
    }

    // Skip variants without this rendition, but if the rendition exists
    // and its channel count is unknown, don't guess from another variant.
    static func consistentChannelCount(_ counts: some Sequence<Int?>) -> Int? {
        var result: Int?
        for value in counts {
            guard let count = value, (1...64).contains(count), result == nil || result == count else { return nil }
            result = count
        }
        return result
    }

    static func track(for option: AVMediaSelectionOption, name: String, language: String?,
                      sourceChannelCount: Int? = nil) -> Track {
        let role: Track.Role?
        if option.hasMediaCharacteristic(.describesVideoForAccessibility) { role = .audioDescription }
        else if option.hasMediaCharacteristic(.enhancesSpeechIntelligibility) { role = .enhancedDialogue }
        else if option.hasMediaCharacteristic(.isAuxiliaryContent) {
            let named = Track(name: name, language: language).role
            role = named == .main ? .auxiliary : named
        } else { role = nil }
        return Track(name: name, language: language, declaredRole: role, sourceChannelCount: sourceChannelCount)
    }

    static func systemPreferredCharacteristics() -> [AVMediaCharacteristic] {
        let values = MAAudibleMediaCopyPreferredCharacteristics().takeRetainedValue() as NSArray
        return values.compactMap { ($0 as? String).map(AVMediaCharacteristic.init(rawValue:)) }
    }

    static func preferredCharacteristics(for saved: Track?, system: [AVMediaCharacteristic]) -> [AVMediaCharacteristic] {
        guard let saved else { return system }
        switch saved.role {
        case .audioDescription: return [.describesVideoForAccessibility]
        case .enhancedDialogue: return [.enhancesSpeechIntelligibility]
        default: return []
        }
    }

    static func selectionPlan(currentIndex: Int?, candidates: [(id: String, track: Track)],
                              languages: [String], prefersConfiguredLanguage: Bool,
                              preferredCharacteristics: [AVMediaCharacteristic],
                              savedTrack: Track? = nil,
                              allowsAutomaticMix: Bool = true) -> PlayerAVMediaSelectionPolicy.SelectionPlan {
        let current = currentIndex.flatMap { candidates.indices.contains($0) ? $0 : nil }
        let keepCurrent = PlayerAVMediaSelectionPolicy.SelectionPlan(selectedID: current.map { candidates[$0].id }, autoSelectIndex: nil)
        guard prefersConfiguredLanguage || current == nil else { return keepCurrent }

        let desiredRole: Track.Role? = preferredCharacteristics.contains(.describesVideoForAccessibility) ? .audioDescription
            : preferredCharacteristics.contains(.enhancesSpeechIntelligibility) ? .enhancedDialogue : nil
        let tracks = candidates.map(\.track)
        if let index = savedTrack?.matchingIndex(in: tracks) {
            return index == current ? keepCurrent : .init(selectedID: candidates[index].id, autoSelectIndex: index)
        }
        func automaticChoice(_ initial: Int) -> PlayerAVMediaSelectionPolicy.SelectionPlan {
            let canChooseMix = allowsAutomaticMix && prefersConfiguredLanguage
                && savedTrack == nil && preferredCharacteristics.isEmpty
            let index = canChooseMix ? Track.automaticMix(in: tracks, startingAt: initial) : initial
            return index == current ? keepCurrent : .init(selectedID: candidates[index].id, autoSelectIndex: index)
        }
        let startedOnCommentary = current.map { tracks[$0].role == .commentary } ?? false
        let preferredMatch = languages.lazy.compactMap { language -> (Int, Track)? in
            guard let index = Track.preferredIndex(in: tracks, languages: [language], roles: [desiredRole ?? .main])
            else { return nil }
            return (index, Track(name: "", language: language))
        }.first
        // Don't replace an already selected descriptive/system alternate
        // with the first same-language option just because the menu hydrated.
        guard let (preferred, requested) = preferredMatch else {
            if startedOnCommentary, let index = tracks.firstIndex(where: { $0.role == .main }) {
                return automaticChoice(index)
            }
            return current.map(automaticChoice) ?? keepCurrent
        }
        if let current, !startedOnCommentary, desiredRole == nil,
           !requested.matchingLanguageIndices(in: tracks, including: [current]).isEmpty { return automaticChoice(current) }
        return automaticChoice(preferred)
    }
}
