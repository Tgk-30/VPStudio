import Foundation
import Testing
@testable import VPStudio

@Suite("Compatibility Track Choices")
struct PlayerCompatibilityTrackChoiceTests {
    private final class Track {
        let id: Int
        init(_ id: Int) { self.id = id }
    }

    @Test func sameTrackIndexFromARecreatedDecoderCannotCommitAnOldRow() {
        let coordinator = Track(0), player = Track(0), replacementPlayer = Track(0)
        let oldTrack = Track(8), newTrack = Track(8)
        let revision = UUID()
        let scope = PlayerCompatibilityTrackChoice.Scope(sourceRevision: revision, streamID: "source",
            coordinatorID: ObjectIdentifier(coordinator), playerID: ObjectIdentifier(player))
        let choice = PlayerCompatibilityTrackChoice(scope: scope, decoderTrack: oldTrack)
        #expect(oldTrack.id == newTrack.id)
        #expect(choice.owns(oldTrack, in: scope))
        #expect(!choice.owns(newTrack, in: scope))
        #expect(!choice.owns(oldTrack, in: .init(sourceRevision: revision, streamID: "source",
            coordinatorID: ObjectIdentifier(coordinator), playerID: ObjectIdentifier(replacementPlayer))))
        #expect(!choice.owns(oldTrack, in: .init(sourceRevision: revision, streamID: "source",
            coordinatorID: ObjectIdentifier(replacementPlayer), playerID: ObjectIdentifier(player))))
        #expect(!choice.owns(oldTrack, in: .init(sourceRevision: revision, streamID: "another",
            coordinatorID: scope.coordinatorID, playerID: scope.playerID)))
        #expect(!choice.owns(oldTrack, in: .init(sourceRevision: UUID(), streamID: "source",
            coordinatorID: scope.coordinatorID, playerID: scope.playerID)))
    }

    @Test func aNewCaptionCannotSelectUntilItsExactRendererIsAvailable() {
        let active = Track(7), next = Track(8), priorItemInfo = Track(8)
        #expect(priorItemInfo.id == next.id)
        #expect(PlayerCompatibilityTrackChoice.captionRenderer(for: next,
            available: [active, priorItemInfo], selected: active) == nil)
        #expect(PlayerCompatibilityTrackChoice.captionRenderer(for: next,
            available: [priorItemInfo, active, next], selected: active) === next)
        #expect(PlayerCompatibilityTrackChoice.captionRenderer(for: active,
            available: [priorItemInfo], selected: active) === active)
    }

    @Test func detachedTrackIsNotHeldAliveByAVisiblePickerRow() throws {
        let coordinator = Track(0), player = Track(0)
        let scope = PlayerCompatibilityTrackChoice.Scope(sourceRevision: UUID(), streamID: "source",
            coordinatorID: ObjectIdentifier(coordinator), playerID: ObjectIdentifier(player))
        var oldTrack: Track? = Track(8)
        weak let weakTrack = oldTrack
        let choice = PlayerCompatibilityTrackChoice(scope: scope, decoderTrack: try #require(oldTrack))
        oldTrack = nil
        #expect(weakTrack == nil)
        #expect(!choice.owns(Track(8), in: scope))
    }

    @Test func actualRenderTrackDoesNotOverrideOffOrAnotherManualChoice() {
        let ids = ["sub-en", "sub-fr"]
        #expect(PlayerSubtitleSelectionPolicy.resolvedKSSubtitleID(selectedSubtitleInfoID: "sub-en",
            manualChoiceID: nil, permitsAutomaticChoice: false, optionIDs: ids) == nil)
        #expect(PlayerSubtitleSelectionPolicy.resolvedKSSubtitleID(selectedSubtitleInfoID: "sub-en",
            manualChoiceID: "sub-fr", permitsAutomaticChoice: false, optionIDs: ids) == nil)
        #expect(PlayerSubtitleSelectionPolicy.resolvedKSSubtitleID(selectedSubtitleInfoID: "sub-fr",
            manualChoiceID: "sub-fr", permitsAutomaticChoice: false, optionIDs: ids) == "sub-fr")
        #expect(PlayerSubtitleSelectionPolicy.resolvedKSSubtitleID(selectedSubtitleInfoID: "sub-en",
            manualChoiceID: nil, permitsAutomaticChoice: true, optionIDs: ids) == "sub-en")
        #expect(PlayerSubtitleSelectionPolicy.resolvedKSSubtitleID(selectedSubtitleInfoID: nil,
            manualChoiceID: nil, permitsAutomaticChoice: true, optionIDs: ids) == nil)
        #expect(PlayerSubtitleSelectionPolicy.resolvedKSSubtitleID(selectedSubtitleInfoID: "stale",
            manualChoiceID: nil, permitsAutomaticChoice: true, optionIDs: ids) == nil)
    }

    @Test func liveMenuValidatesChoicesBeforeClearingCaptionsOrPersistingAudio() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent(
            "VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        func body(_ name: String) throws -> Substring {
            let start = try #require(source.range(of: "private func \(name)("))
            let end = try #require(source.range(of: "\n    }", range: start.upperBound..<source.endIndex))
            return source[start.lowerBound..<end.upperBound]
        }
        let ksSubtitle = try body("selectKSSubtitle")
        let ksAudio = try body("selectEngineAudio")
        let external = try body("selectExternalSubtitle")
        let owner = try #require(ksSubtitle.range(of: "choice.owns($0, in: scope)"))
        let renderer = try #require(ksSubtitle.range(of: "let subtitleInfo = PlayerCompatibilityTrackChoice.captionRenderer("))
        #expect(owner.lowerBound < renderer.lowerBound)
        let clears = try #require(ksSubtitle.range(of: "engine.clearSubtitleSelection()"))
        #expect(renderer.lowerBound < clears.lowerBound)
        let externalGuard = try #require(external.range(of: "let track = engine.subtitleTracks.first("))
        let externalActivation = try #require(external.range(of: "activateLoadedSubtitleTrack(index)"))
        #expect(externalGuard.lowerBound < externalActivation.lowerBound)
        #expect(try body("activateLoadedSubtitleTrack").contains("clearKSSubtitleSelection()"))
        let decoderEnabled = try #require(ksAudio.range(of: "guard mediaTrack.isEnabled else { return false }"))
        let persist = try #require(ksAudio.range(of: "rememberTitleAudio("))
        #expect(decoderEnabled.lowerBound < persist.lowerBound)
        #expect(!ksAudio.contains("engine.selectAudioTrack("))
        #expect(source.contains("if !selectKSSubtitle(track) { trackPickerNeedsRefresh = true }"))
        #expect(source.contains("if track.choice != nil {"))
        #expect(source.contains("status: \"Getting track ready…\""))
        #expect(source.contains("if selectEngineAudio(track, choice: choice) { isShowingAudioPicker = false }"))
    }
}
