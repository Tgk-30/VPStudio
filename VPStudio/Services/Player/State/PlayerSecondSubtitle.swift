import Foundation

struct PlayerSecondSubtitleChoice: Identifiable {
    enum ID: Hashable {
        case loaded(Int, revision: UInt64)
        case embedded(ObjectIdentifier)
    }

    let id: ID
    let name: String
    let selected: Bool
}

extension VPPlayerEngine {
    private var embeddedModel: VPSubtitleModel? {
        #if os(visionOS)
        roomEmbeddedCaptions?.model
        #else
        nil
        #endif
    }

    var hasTextPrimary: Bool {
        guard subtitlesEnabled else { return false }
        if selectedSubtitleTrack >= 0 { return isLoadedTextTrack(selectedSubtitleTrack) }
        // The system player's bitmap selection is checked at its menu and
        // renderer. Its single legible output cannot decode a second option.
        guard let embeddedModel else { return true }
        return embeddedModel.selected?.isImageSubtitle == false
    }

    var secondSubtitleChoices: [PlayerSecondSubtitleChoice] {
        guard hasTextPrimary else { return [] }
        var options = subtitleTracks.compactMap { track -> PlayerSecondSubtitleChoice? in
            guard track.id != selectedSubtitleTrack, isLoadedTextTrack(track.id) else { return nil }
            return .init(id: .loaded(track.id, revision: subtitleTranslationRevision),
                         name: PlayerTrackNamePolicy.subtitleTitle(track.subtitlePreference),
                         selected: secondLoadedSubtitleID == track.id)
        }
        if let model = embeddedModel {
            for track in model.tracks where !track.isImageSubtitle && track !== model.selected {
                options.append(.init(id: .embedded(ObjectIdentifier(track)), name: track.name,
                                     selected: model.secondTrack === track))
            }
        }
        return options
    }

    func clearSecondSubtitle() {
        secondLoadedSubtitleID = nil
        embeddedModel?.selectSecond(nil)
    }

    func selectSecondSubtitle(_ id: PlayerSecondSubtitleChoice.ID) {
        guard secondSubtitleChoices.contains(where: { $0.id == id }) else { return }
        switch id {
        case .loaded(let track, _):
            embeddedModel?.selectSecond(nil)
            secondLoadedSubtitleID = track
        case .embedded(let identity):
            guard let model = embeddedModel, let track = model.tracks.first(where: { ObjectIdentifier($0) == identity }) else { return }
            secondLoadedSubtitleID = nil
            model.selectSecond(track)
        }
    }

    var hasSecondSubtitle: Bool {
        (secondLoadedSubtitleID != nil || embeddedModel?.secondTrack != nil) && hasTextPrimary
    }

    /// The embedded clock is the same settled clock as the first caption;
    /// loaded tracks retain their own timing override and episode boundary.
    var secondSubtitleText: String? {
        guard hasSecondSubtitle, !hasPlaybackEnded, playbackState != .failed else { return nil }
        if secondLoadedSubtitleID != nil { return secondLoadedText(at: currentTime) }
        return embeddedModel?.secondText(offset: subtitleOffset)
    }
}
