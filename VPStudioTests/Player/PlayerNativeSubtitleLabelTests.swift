import Foundation
import Testing
@testable import VPStudio

/// The dock's Subtitles label names the embedded track VPStudio's own engine
/// is actually drawing, not "No track selected".
@Suite("Native Engine Subtitle Label")
@MainActor
struct PlayerNativeSubtitleLabelTests {
    private func nativeTracks() -> [NativeSubtitleTrack] {
        [
            NativeEngineSubtitleTrack(index: 2, codec: "subrip", language: "eng", title: nil,
                isBitmap: false, isDefault: true, isForced: false),
            NativeEngineSubtitleTrack(index: 3, codec: "subrip", language: "fre", title: "Français",
                isBitmap: false, isDefault: false, isForced: false),
        ].map(NativeSubtitleTrack.init)
    }

    /// The same row IDs PlayerView builds for the dock and the subtitle menu.
    private func rowIDs(_ tracks: [NativeSubtitleTrack]) -> [String] {
        tracks.enumerated().map { index, track in
            PlayerViewStatePolicy.ksSubtitleOptionFields(from: PlayerViewStatePolicy.mediaTrackSnapshot(from: track),
                modelName: track.name, index: index).id
        }
    }

    @Test func theEnginesDefaultTrackIsTheSelectedRow() throws {
        let tracks = nativeTracks()
        let ids = rowIDs(tracks)
        // The renderer's ID and the row's ID differ on this engine.
        #expect(tracks[0].subtitleID == "native-2")
        #expect(ids == ["2", "3"])
        #expect(PlayerSubtitleSelectionPolicy.resolvedKSSubtitleID(selectedSubtitleInfoID: tracks[0].subtitleID,
            manualChoiceID: nil, permitsAutomaticChoice: true, optionIDs: ids) == nil)

        let selected = PlayerSubtitleSelectionPolicy.resolvedKSSubtitleID(selectedRenderer: tracks[0],
            tracks: tracks, optionIDs: ids, manualChoiceID: nil, permitsAutomaticChoice: true)
        #expect(selected == "2")

        let row = try #require(tracks.first { String($0.trackID) == selected })
        let fields = PlayerViewStatePolicy.ksSubtitleOptionFields(from: PlayerViewStatePolicy.mediaTrackSnapshot(from: row),
            modelName: row.name, index: 0)
        let label = PlayerSubtitleSelectionPresentation.semanticTrack(
            .init(name: fields.name, language: fields.language), .embedded)
        #expect(label.title != PlayerSubtitleSelectionPresentation.noTrack.title)
        #expect(label.title == PlayerTrackNamePolicy.subtitleTitle(.init(name: row.name, language: "eng")))
        #expect(!label.title.isEmpty)
        #expect(fields.language == "eng")
        #expect(label.origin == .embedded)
    }

    @Test func aManualChoiceSurvivesARefreshOnlyForTheTrackBeingDrawn() {
        let tracks = nativeTracks()
        let ids = rowIDs(tracks)
        #expect(PlayerSubtitleSelectionPolicy.resolvedKSSubtitleID(selectedRenderer: tracks[1], tracks: tracks,
            optionIDs: ids, manualChoiceID: "3", permitsAutomaticChoice: false) == "3")
        // The engine still draws English after the viewer picked French: don't claim French.
        #expect(PlayerSubtitleSelectionPolicy.resolvedKSSubtitleID(selectedRenderer: tracks[0], tracks: tracks,
            optionIDs: ids, manualChoiceID: "3", permitsAutomaticChoice: false) == nil)
    }

    @Test func aRendererFromAnotherDecoderIsNotSelected() {
        let tracks = nativeTracks()
        let ids = rowIDs(tracks)
        let stale = nativeTracks()[0]
        #expect(stale.subtitleID == tracks[0].subtitleID)
        #expect(PlayerSubtitleSelectionPolicy.resolvedKSSubtitleID(selectedRenderer: stale, tracks: tracks,
            optionIDs: ids, manualChoiceID: nil, permitsAutomaticChoice: true) == nil)
        #expect(PlayerSubtitleSelectionPolicy.resolvedKSSubtitleID(selectedRenderer: nil, tracks: tracks,
            optionIDs: ids, manualChoiceID: nil, permitsAutomaticChoice: true) == nil)
        #expect(PlayerSubtitleSelectionPolicy.resolvedKSSubtitleID(selectedRenderer: tracks[0], tracks: tracks,
            optionIDs: ["2"], manualChoiceID: nil, permitsAutomaticChoice: true) == nil)
    }
}
