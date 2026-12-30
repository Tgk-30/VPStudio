#if os(visionOS)
import Foundation
import Testing
@testable import VPStudio

@Suite("Room subtitle timing")
@MainActor
struct ImmersiveCaptionTimingTests {
    @Test func retimesActualLoadedCuesAtAFixedPausedPosition() throws {
        let engine = try makeEngine()
        let picker = engine.immersiveTrackPicker
        let menu = try open(engine)
        #expect(!picker.editCaptionTiming(.retryIndexed(UUID()), in: menu))
        #expect(picker.captionTiming(in: menu)?.milliseconds == 200)
        #expect(engine.currentSubtitleText == "Original timing")
        #expect(picker.editCaptionTiming(.nudge(1_000), in: menu))
        #expect(picker.captionTiming(in: menu)?.milliseconds == 1_200)
        #expect(engine.currentSubtitleText == "Later cue")
        #expect(picker.editCaptionTiming(.nudge(-100), in: menu))
        #expect(picker.captionTiming(in: menu)?.milliseconds == 1_100)
        #expect(picker.editCaptionTiming(.reset, in: menu))
        #expect(picker.captionTiming(in: menu)?.milliseconds == 0)
        if case .track(false, _)? = picker.captionTiming(in: menu)?.scope {} else {
            Issue.record("Zero must be a track override, not a return to the default")
        }
        #expect(picker.editCaptionTiming(.useTitleDefault, in: menu))
        #expect(picker.captionTiming(in: menu)?.milliseconds == 200)
        #expect(engine.currentSubtitleText == "Original timing")
        #expect(engine.currentTime == 8 && !engine.isPlaying && !engine.isPlaybackRequested)
        #expect(engine.subtitleOffset == 0.2 && picker.presentation?.id == menu)
    }

    @Test func oldActionsDoNotTouchOffReplacementOrBack() throws {
        let engine = try makeEngine()
        let picker = engine.immersiveTrackPicker
        let first = try open(engine)
        let previousTrack = try #require(engine.externalSubtitleTimingSelection)
        engine.selectSubtitleTrack(-1)
        #expect(picker.captionTiming(in: first) == nil)
        #expect(!picker.editCaptionTiming(.nudge(1_000), in: first))
        #expect(picker.presentation?.needsRefresh == true && !engine.subtitlesEnabled)

        engine.resetSessionState()
        try load(engine)
        let current = try open(engine)
        #expect(engine.externalSubtitleTimingSelection?.trackID == previousTrack.trackID)
        #expect(!picker.editCaptionTiming(.nudge(1_000), in: first))
        #expect(picker.presentation?.id == current)
        picker.dismiss(current)
        #expect(!picker.editCaptionTiming(.reset, in: current))
    }

    @Test func noActionForUnsupportedTrackAndNoGuestSave() throws {
        let engine = try makeEngine()
        let picker = engine.immersiveTrackPicker
        var available = false
        var guest = false
        var writes = 0
        let access = try timingAccess(engine, available: { available }, canSave: { !guest }) {
            writes += 1
            return true
        }
        picker.showSubtitles(choices: [], ownsInventory: { true }, timing: access) { _ in false }
        let unsupported = try #require(picker.presentation)
        #expect(!unsupported.offersCaptionTiming && !picker.openCaptionTiming(from: unsupported.id))
        available = true
        picker.showSubtitles(choices: [], ownsInventory: { true }, timing: access) { _ in false }
        #expect(picker.openCaptionTiming(from: try #require(picker.presentation?.id)))
        let menu = try #require(picker.presentation?.id)
        #expect(!picker.editCaptionTiming(.saveTitleDefault, in: menu))
        #expect(picker.editCaptionTiming(.nudge(100), in: menu))
        guest = true
        #expect(!picker.editCaptionTiming(.saveTitleDefault, in: menu))
        guest = false
        #expect(picker.editCaptionTiming(.saveTitleDefault, in: menu))
        #expect(writes == 1)
        available = false
        #expect(!picker.editCaptionTiming(.nudge(100), in: menu))
        #expect(picker.presentation?.needsRefresh == true)
    }

    @Test func roomWiresCaptionTimingToTheOwnerAndSharedApplyHandlers() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let player = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        let room = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Immersive/ImmersivePlayerControlsView.swift"), encoding: .utf8)
        let start = try #require(player.range(of: "private func immersiveCaptionTimingAccess("))
        let end = try #require(player.range(of: "private func immersiveAudioChoices("))
        let handler = player[start.lowerBound..<end.lowerBound]
        for anchor in ["engine.externalSubtitleTimingSelection", ".loadedTrack(engine: engine, selection: selection",
                       "saveExternalSubtitleTimingAsTitleDefault(for: selection)", "player.currentItem === item",
                       "selectedAVSubtitleID == track.id", "applySubtitleOffset(adjusted)",
                       "indexedLoadState: nativeApplePlayer.indexedSubtitleTimingLoadState",
                       "nativeApplePlayer.retryIndexedSubtitleTiming(id, for: player)"] {
            #expect(handler.contains(anchor))
        }
        #expect(player.contains("!appState.isNativePlayerExpanded && !nativeApplePlayer.isPresented"))
        #expect(room.contains("openCaptionTiming(from: presentation.id)"))
        #expect(room.contains("editCaptionTiming(edit, in: presentation.id)"))
        #expect(room.contains("ImmersiveCaptionTimingEditor(timing: captionTiming"))
        #expect(room.contains("if presentation.kind.returnsToSubtitles"))
    }

    private func timingAccess(_ engine: VPPlayerEngine, available: @escaping @MainActor () -> Bool,
                              canSave: @escaping @MainActor () -> Bool = { false },
                              save: @escaping @MainActor () -> Bool = { false }) throws -> ImmersiveTrackPicker.TimingAccess {
        .loadedTrack(engine: engine, selection: try #require(engine.externalSubtitleTimingSelection),
                     trackName: "English", isAvailable: available, canSaveTitleDefault: canSave, saveTitleDefault: save)
    }

    private func open(_ engine: VPPlayerEngine) throws -> UUID {
        let picker = engine.immersiveTrackPicker
        picker.showSubtitles(choices: [], ownsInventory: { true }, timing: try timingAccess(engine, available: { true })) { _ in false }
        let root = try #require(picker.presentation)
        #expect(root.offersCaptionTiming && picker.openCaptionTiming(from: root.id))
        let editor = try #require(picker.presentation)
        #expect(editor.kind == .captionTiming && editor.id != root.id && editor.kind.returnsToSubtitles)
        #expect(!picker.editCaptionTiming(.reset, in: root.id))
        return editor.id
    }

    private func makeEngine() throws -> VPPlayerEngine {
        let engine = VPPlayerEngine()
        engine.currentTime = 8
        engine.subtitleOffset = 0.2
        try load(engine)
        return engine
    }

    private func load(_ engine: VPPlayerEngine) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("room-timing-\(UUID()).srt")
        defer { try? FileManager.default.removeItem(at: url) }
        try """
            1
            00:00:07,900 --> 00:00:08,300
            Original timing

            2
            00:00:09,000 --> 00:00:09,400
            Later cue
            """.write(to: url, atomically: true, encoding: .utf8)
        engine.loadExternalSubtitles([.init(id: "English", language: "en", fileName: "English.srt",
                                           url: url.absoluteString, format: .srt)])
    }
}
#endif
