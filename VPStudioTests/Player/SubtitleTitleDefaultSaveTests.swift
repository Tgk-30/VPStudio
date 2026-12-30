#if DEBUG
import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@Suite("Confirming a saved subtitle title default")
@MainActor
struct SubtitleTitleDefaultSaveTests {
    private actor NoSecrets: SecretStore {
        func getSecret(for key: String) async throws -> String? { nil }
        func setSecret(_ secret: String, for key: String) async throws {
            Issue.record("Subtitle timing must not write credentials")
        }
        func deleteSecret(for key: String) async throws {}
        func deleteAllSecrets() async throws {}
    }

    @Test func rejectedSaveKeepsTheCueAndRetryPromotesOnlyAfterCommit() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let settings = SettingsManager(database: db, secretStore: NoSecrets())
        let title = "imdb:tt99999999"
        let key = PlayerSubtitleSyncPolicy.perTitleStorageKey
        var fullMap = Dictionary(uniqueKeysWithValues: (0..<PlayerSubtitleSyncPolicy.maximumStoredTitles)
            .map { ("imdb:tt\(1000 + $0)", 300) })
        let raw = PlayerSubtitleSyncPolicy.encodeOffsets(fullMap)
        try await settings.setString(key: key, value: raw)

        let engine = try pausedEngine()
        let selection = try #require(engine.externalSubtitleTimingSelection)
        let authority = try await #require(settings.playbackTrackingAuthority())
        let save = PlayerSubtitleTitleDefaultSave()
        var applyCount = 0
        func start() -> Bool {
            save.start(for: selection, ownsTrack: {
                selection == engine.externalSubtitleTimingSelection
            }, persist: {
                try await settings.savePlayerSubtitleTiming(1_200, forTitleKey: title, expectedAuthority: authority)
            }, applyConfirmed: {
                applyCount += 1
                engine.subtitleOffset = 1.2
                #expect(engine.setExternalSubtitleTiming(nil, for: selection))
            })
        }

        #expect(start())
        #expect(!start())
        #expect(save.phase(for: selection) == .saving)
        #expect(engine.currentSubtitleText == "Adjusted cue")
        #expect(engine.subtitleOffset == 0)
        try render(engine, selection: selection, phase: .saving, name: "pending", type: .large)
        await save.waitForCurrent()
        #expect(save.phase(for: selection) == .failed && applyCount == 0)
        #expect(try await settings.getString(key: key) == raw)
        #expect(engine.externalSubtitleTiming(for: selection)?.usesTitleDefault == false)
        #expect(engine.externalSubtitleTiming(for: selection)?.milliseconds == 1_200)
        #expect(engine.currentSubtitleText == "Adjusted cue")
        try render(engine, selection: selection, phase: .failed, name: "rejected", type: .large)
        try render(engine, selection: selection, phase: .failed, name: "rejected-large-text", type: .accessibility5)

        fullMap.removeValue(forKey: "imdb:tt1000")
        try await settings.setString(key: key, value: PlayerSubtitleSyncPolicy.encodeOffsets(fullMap))
        #expect(start())
        #expect(save.phase(for: selection) == .saving && applyCount == 0)
        await save.waitForCurrent()
        #expect(save.phase(for: selection) == .idle && applyCount == 1)
        let reopened = SettingsManager(database: db, secretStore: NoSecrets())
        let stored = try await reopened.playerSubtitleTimings().offsets
        #expect(stored[title] == 1_200)
        #expect(stored.count == PlayerSubtitleSyncPolicy.maximumStoredTitles)
        #expect(engine.externalSubtitleTiming(for: selection)?.usesTitleDefault == true)
        #expect(engine.currentSubtitleText == "Adjusted cue")
        #expect(engine.currentTime == 8 && !engine.isPlaying && !engine.isPlaybackRequested)
        try render(engine, selection: selection, phase: .idle, name: "confirmed", type: .large)
        try render(engine, selection: selection, phase: .failed, name: "failure-after-using-title-default", type: .large)
    }

    @Test func revokedAuthorityCannotCommitAfterLeavingGuestMode() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let owner = SettingsManager(database: db, secretStore: NoSecrets())
        let otherSession = SettingsManager(database: db, secretStore: NoSecrets())
        let stale = try await #require(owner.playbackTrackingAuthority())
        try await otherSession.setBool(key: SettingsKeys.guestModeEnabled, value: true)
        try await otherSession.setBool(key: SettingsKeys.guestModeEnabled, value: false)
        let current = try await #require(owner.playbackTrackingAuthority())
        #expect(current != stale)
        #expect(try await !owner.savePlayerSubtitleTiming(1_200, forTitleKey: "imdb:tt1", expectedAuthority: stale))
        #expect(try await owner.playerSubtitleTimings().offsets.isEmpty)
        #expect(try await owner.savePlayerSubtitleTiming(1_200, forTitleKey: "imdb:tt1", expectedAuthority: current))
    }

    @Test func completionCannotModifyAReplacementTrack() async throws {
        let engine = try pausedEngine()
        let selection = try #require(engine.externalSubtitleTimingSelection)
        let save = PlayerSubtitleTitleDefaultSave()
        let accepted = save.start(for: selection, ownsTrack: {
            selection == engine.externalSubtitleTimingSelection
        }, persist: {
            // Replace the track between starting the write and receiving its receipt.
            engine.selectSubtitleTrack(-1)
            engine.selectSubtitleTrack(selection.trackID)
            let replacement = try #require(engine.externalSubtitleTimingSelection)
            #expect(replacement != selection)
            #expect(engine.setExternalSubtitleTiming(100, for: replacement))
            return true
        }, applyConfirmed: {
            Issue.record("A retired selection must not change the next track's timing")
        })
        #expect(accepted)
        await save.waitForCurrent()
        let replacement = try #require(engine.externalSubtitleTimingSelection)
        #expect(save.phase(for: replacement) == .idle)
        #expect(engine.externalSubtitleTiming(for: replacement)?.milliseconds == 100)
        #expect(engine.externalSubtitleTiming(for: replacement)?.usesTitleDefault == false)
        #expect(engine.currentSubtitleText == "Original cue")
        #expect(engine.currentTime == 8 && engine.subtitleOffset == 0 && !engine.isPlaybackRequested)
    }

    #if os(visionOS)
    @Test func roomEditorWaitsForReceiptAndLetsTheViewerKeepOrRevertCustomTiming() async throws {
        let engine = try pausedEngine()
        let selection = try #require(engine.externalSubtitleTimingSelection)
        let save = PlayerSubtitleTitleDefaultSave()
        let access = ImmersiveTrackPicker.TimingAccess.loadedTrack(
            engine: engine, selection: selection, trackName: "English",
            isAvailable: { true }, canSaveTitleDefault: { true },
            saveTitleDefault: {
                save.start(for: selection, ownsTrack: {
                    selection == engine.externalSubtitleTimingSelection
                }, persist: { false }, applyConfirmed: {
                    Issue.record("A denied room save must keep the track adjustment")
                })
            }, defaultSavePhase: { save.phase(for: selection) })
        let picker = engine.immersiveTrackPicker
        picker.showSubtitles(choices: [], ownsInventory: { true }, timing: access) { _ in false }
        let root = try #require(picker.presentation?.id)
        #expect(picker.openCaptionTiming(from: root))
        let editor = try #require(picker.presentation?.id)
        #expect(picker.editCaptionTiming(.saveTitleDefault, in: editor))
        #expect(picker.captionTiming(in: editor)?.defaultSavePhase == .saving)
        #expect(!picker.editCaptionTiming(.nudge(100), in: editor))
        #expect(!picker.editCaptionTiming(.useTitleDefault, in: editor))
        await save.waitForCurrent()
        let failed = try #require(picker.captionTiming(in: editor))
        #expect(failed.defaultSavePhase == .failed)
        #expect(failed.milliseconds == 1_200 && engine.currentSubtitleText == "Adjusted cue")
        try saveRender(ImmersiveCaptionTimingEditor(timing: failed, onEdit: { _ in }),
                       name: "room-rejected-large-text", type: .accessibility5)
        #expect(picker.editCaptionTiming(.useTitleDefault, in: editor))
        let restored = try #require(picker.captionTiming(in: editor))
        guard case .track(true, true) = restored.scope else {
            Issue.record("Using the title default must clear the custom room timing")
            return
        }
        #expect(engine.currentSubtitleText == "Original cue")
        try saveRender(ImmersiveCaptionTimingEditor(timing: restored, onEdit: { _ in }),
                       name: "room-reverted-large-text", type: .accessibility5)
    }
    #endif

    private func pausedEngine() throws -> VPPlayerEngine {
        let engine = VPPlayerEngine()
        engine.currentTime = 8
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("timing-\(UUID()).srt")
        defer { try? FileManager.default.removeItem(at: url) }
        try """
        1
        00:00:07,900 --> 00:00:08,300
        Original cue

        2
        00:00:09,000 --> 00:00:09,400
        Adjusted cue
        """.write(to: url, atomically: true, encoding: .utf8)
        engine.loadExternalSubtitles([.init(id: "English", language: "en", fileName: "English.srt",
                                           url: url.absoluteString, format: .srt)])
        let selection = try #require(engine.externalSubtitleTimingSelection)
        #expect(engine.setExternalSubtitleTiming(1_200, for: selection))
        return engine
    }

    private func render(_ engine: VPPlayerEngine, selection: VPPlayerEngine.ExternalSubtitleTimingSelection,
                        phase: PlayerSubtitleTitleDefaultSave.Phase, name: String, type: DynamicTypeSize) throws {
        #if os(visionOS)
        let timing = try #require(engine.externalSubtitleTiming(for: selection))
        try saveRender(PlayerExternalCaptionTimingControl(
            trackName: "English", milliseconds: timing.milliseconds, usesTitleDefault: timing.usesTitleDefault,
            canSaveTitleDefault: true, defaultSavePhase: phase, onChange: { _ in },
            onUseTitleDefault: {}, onSaveTitleDefault: {}), name: name, type: type)
        #endif
    }

    #if os(visionOS)
    private func saveRender(_ content: some View, name: String, type: DynamicTypeSize) throws {
        guard let directory = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_SUBTITLE_DEFAULT_OUTPUT"] else { return }
        let renderer = ImageRenderer(content: content.padding(24).frame(width: 460, alignment: .leading)
            .foregroundStyle(.white).background(Color(white: 0.12))
            .environment(\.dynamicTypeSize, type).environment(\.colorScheme, .dark))
        let png = try #require(renderer.uiImage?.pngData())
        try png.write(to: URL(fileURLWithPath: directory, isDirectory: true).appendingPathComponent("\(name).png"))
    }
    #endif
}
#endif
