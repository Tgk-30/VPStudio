import Foundation

/// A picker row is a choice on one prepared source, not a stream-index shortcut.
struct PlayerCompatibilityTrackChoice {
    struct Scope: Equatable {
        let sourceRevision: UUID
        let streamID: String
        let coordinatorID: ObjectIdentifier
        let playerID: ObjectIdentifier
    }

    private let scope: Scope
    private weak var decoderTrack: AnyObject?

    init(scope: Scope, decoderTrack: AnyObject) {
        self.scope = scope
        self.decoderTrack = decoderTrack
    }

    func owns(_ candidate: AnyObject, in scope: Scope) -> Bool {
        self.scope == scope && decoderTrack === candidate
    }

    /// The session publishes the decoder track itself as the cue source.
    /// A previous decoder or sidecar can advertise the same ID without rendering its cues.
    static func captionRenderer<Info>(
        for decoderTrack: AnyObject,
        available: some Sequence<Info>,
        selected: Info?
    ) -> Info? {
        if let selected, (selected as AnyObject) === decoderTrack { return selected }
        return available.first { ($0 as AnyObject) === decoderTrack }
    }
}

enum PlayerSubtitleSelectionPolicy {
    static func resolvedKSSubtitleID(
        selectedSubtitleInfoID: String?,
        manualChoiceID: String?,
        permitsAutomaticChoice: Bool,
        optionIDs: [String]
    ) -> String? {
        guard let selectedSubtitleInfoID, optionIDs.contains(selectedSubtitleInfoID),
              permitsAutomaticChoice || selectedSubtitleInfoID == manualChoiceID else { return nil }
        return selectedSubtitleInfoID
    }

    /// The renderer's own ID is engine-specific: FFmpeg reports its stream
    /// index, VPStudio's engine reports "native-<index>". Match the decoder
    /// track that is the renderer, then use that row's ID.
    static func resolvedKSSubtitleID(
        selectedRenderer: AnyObject?,
        tracks: [AnyObject],
        optionIDs: [String],
        manualChoiceID: String?,
        permitsAutomaticChoice: Bool
    ) -> String? {
        guard tracks.count == optionIDs.count, let selectedRenderer,
              let index = tracks.firstIndex(where: { $0 === selectedRenderer }) else { return nil }
        return resolvedKSSubtitleID(selectedSubtitleInfoID: optionIDs[index], manualChoiceID: manualChoiceID,
            permitsAutomaticChoice: permitsAutomaticChoice, optionIDs: optionIDs)
    }
}
