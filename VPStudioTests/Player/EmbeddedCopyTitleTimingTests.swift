import AVFoundation
import Foundation
import Testing
@testable import VPStudio

/// A subtitle delay set for a title survives closing and reopening it on both
/// players. VPStudio Player shifts the embedded track itself. AVPlayer can't
/// shift a local embedded text track, so its timing goes through a text copy,
/// and that copy's timing is the title's delay. Both are saved per title in
/// the same place. The fixture is silent: one video track and one text track.
@MainActor
@Suite("Subtitle delay kept per title on both players", .serialized)
struct EmbeddedCopyTitleTimingTests {
    private actor NoSecrets: SecretStore {
        func getSecret(for key: String) async throws -> String? { nil }
        func setSecret(_ secret: String, for key: String) async throws { Issue.record("Timing never writes credentials") }
        func deleteSecret(for key: String) async throws {}
        func deleteAllSecrets() async throws {}
    }

    private final class FixedTrack: VPSubtitleTrack {
        let subtitleID = "embedded-en"
        let name = "English"
        let languageCode: String? = "en"
        let isImageSubtitle = false
        let isForced = false
        func parts(at time: TimeInterval) -> [VPSubtitlePart] {
            [VPSubtitlePart(start: 1.123, end: 2.345, text: NSAttributedString(string: "First local cue")),
             VPSubtitlePart(start: 3.0, end: 4.5, text: NSAttributedString(string: "Second local cue"))]
                .filter { $0.isActive(at: time) }
        }
    }

    private let title = PlayerSubtitleSyncPolicy.titleKey(imdbId: "tt7000001", mediaTitle: "Timing Fixture")
    private let otherTitle = PlayerSubtitleSyncPolicy.titleKey(imdbId: "tt7000002", mediaTitle: "Other Fixture")

    /// What the player window reads on open (SettingsManager.playerSubtitleTimings).
    private func savedDelay(_ database: DatabaseManager, for key: String?) async throws -> Int {
        let saved = try await SettingsManager(database: database, secretStore: NoSecrets()).playerSubtitleTimings()
        return PlayerSubtitleSyncPolicy.resolvedOffset(forTitleKey: key, in: saved.offsets,
                                                       defaultMilliseconds: saved.defaultMilliseconds)
    }

    /// What the player window writes for a title delay (applySubtitleOffset).
    private func save(_ milliseconds: Int, _ database: DatabaseManager, for key: String?) async throws {
        let settings = SettingsManager(database: database, secretStore: NoSecrets())
        let key = try #require(key)
        let saved = try await settings.savePlayerSubtitleTiming(milliseconds, forTitleKey: key)
        #expect(saved)
    }

    private func fixture() -> URL {
        TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/NativeMedia/NativeLocalEmbeddedCaption.mp4")
    }

    private func textAt(_ time: TimeInterval, _ engine: VPPlayerEngine) -> String? {
        engine.currentTime = time
        engine.updateSubtitleText(at: time)
        return engine.currentSubtitleText
    }

    /// One AVPlayer session: the local file's embedded text track selected,
    /// the saved delay restored on open, and the copy made the way the window
    /// makes it after the first picture.
    @MainActor
    private struct AVSession {
        let engine = VPPlayerEngine()
        let item: AVPlayerItem
        let group: AVMediaSelectionGroup
        let request: NativeLocalEmbeddedTextCopy.Request
        let key: ExternalSubtitleCatalogKey

        init(url: URL) async throws {
            item = AVPlayerItem(url: url)
            group = try #require(try await item.asset.loadMediaSelectionGroup(for: .legible))
            let option = try #require(group.options.first { !$0.hasMediaCharacteristic(.containsOnlyForcedSubtitles) })
            item.select(option, in: group)
            request = try #require(NativeLocalEmbeddedTextCopy.request(item: item, group: group, option: option, sourceURL: url))
            key = .localEmbeddedTextCopy(sourceID: "timing-fixture", language: request.selection.language)
            engine.embeddedCopyTimingFollowsTitle = true
            engine.subtitlesEnabled = true
        }

        func restoresCopy(savedMilliseconds: Int, captionsOn: Bool = true) -> Bool {
            PlayerSubtitleSyncPolicy.restoresSavedTimingWithTextCopy(hasPlayedOnce: true, captionsOn: captionsOn,
                loadedTrackSelected: engine.selectedSubtitleTrack >= 0, canTimeDirectly: false,
                canCopy: engine.hasSpaceForAnotherSourceSubtitle, savedMilliseconds: savedMilliseconds, isExpanded: false)
        }

        func copy(_ intent: PlayerEmbeddedTextCopyOperation.Intent) async throws {
            let engine = engine, key = key, request = request, item = item, group = group
            try await PlayerEmbeddedTextCopyOperation.perform(intent: intent, ownsRequest: { true },
                existing: { engine.loadedSubtitleTrackID(for: key) },
                hasSpace: { engine.hasSpaceForAnotherSourceSubtitle },
                prepare: { try await NativeLocalEmbeddedTextCopy.prepare(request) },
                install: { try engine.addEmbeddedTextCopy($0, key: key, name: "English", language: "en") },
                useForTiming: { id in
                    item.select(nil, in: group)
                    engine.selectSubtitleTrack(id)
                })
        }

        var timing: (milliseconds: Int, usesTitleDefault: Bool, followsTitle: Bool)? {
            guard let selection = engine.externalSubtitleTimingSelection,
                  let timing = engine.externalSubtitleTiming(for: selection) else { return nil }
            return (timing.milliseconds, timing.usesTitleDefault, engine.externalSubtitleTimingFollowsTitle(for: selection))
        }
    }

    @Test func anAVPlayerDelaySetOnTheEmbeddedTracksCopyIsShownAndAppliedAfterReopening() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()

        // First visit: nothing saved, so opening makes no copy.
        let first = try await AVSession(url: fixture())
        #expect(try await savedDelay(database, for: title) == 0)
        #expect(!first.restoresCopy(savedMilliseconds: 0))
        // The viewer's Adjust Subtitle Timing, then "0.1s later" three times.
        try await first.copy(.adjustTiming)
        let selection = try #require(first.engine.externalSubtitleTimingSelection)
        #expect(first.timing?.followsTitle == true)
        for _ in 0..<3 {
            let live = try #require(first.engine.externalSubtitleTiming(for: selection))
            #expect(first.engine.setExternalSubtitleTiming(
                PlayerSubtitleSyncPolicy.adjusted(live.milliseconds, by: -PlayerSubtitleSyncPolicy.fineStepMilliseconds),
                for: selection))
        }
        let edit = try #require(first.engine.titleTimingFromEmbeddedCopy)
        #expect(edit.milliseconds == -300)
        #expect(first.timing?.milliseconds == -300)
        #expect(textAt(2.5, first.engine) == "First local cue", "shown 0.3 s later")
        try await save(edit.milliseconds, database, for: title)

        // Close, then reopen the same title in a new session.
        let reopened = try await AVSession(url: fixture())
        let restored = try await savedDelay(database, for: title)
        #expect(restored == -300)
        reopened.engine.subtitleOffset = PlayerSubtitleSyncPolicy.offsetSeconds(forMilliseconds: restored)
        #expect(reopened.restoresCopy(savedMilliseconds: restored))
        try await reopened.copy(.useCopy)
        #expect(reopened.engine.selectedSubtitleTrack >= 0)
        #expect(reopened.item.currentMediaSelection.selectedMediaOption(in: reopened.group) == nil)
        let shown = try #require(reopened.timing)
        #expect(shown.milliseconds == -300 && shown.followsTitle)
        #expect(textAt(1.3, reopened.engine) == nil, "the cue starts 0.3 s later")
        #expect(textAt(1.5, reopened.engine) == "First local cue")
        #expect(textAt(2.5, reopened.engine) == "First local cue")
        #expect(textAt(3.2, reopened.engine) == nil)
        #expect(textAt(3.4, reopened.engine) == "Second local cue")
        // Restoring is not a new edit to save.
        #expect(reopened.engine.titleTimingFromEmbeddedCopy == nil)
    }

    @Test func aDifferentTitleStartsInSyncAndMakesNoCopy() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        try await save(-300, database, for: title)

        let other = try await AVSession(url: fixture())
        let restored = try await savedDelay(database, for: otherTitle)
        #expect(restored == 0)
        #expect(!other.restoresCopy(savedMilliseconds: restored))
        #expect(other.engine.subtitleTracks.isEmpty)
        // A copy the viewer makes there is in sync too.
        try await other.copy(.adjustTiming)
        #expect(other.timing?.milliseconds == 0)
        #expect(textAt(1.2, other.engine) == "First local cue")
    }

    @Test func resetOnTheCopyClearsTheSavedDelay() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        try await save(-300, database, for: title)

        let session = try await AVSession(url: fixture())
        let saved = try await savedDelay(database, for: title)
        session.engine.subtitleOffset = PlayerSubtitleSyncPolicy.offsetSeconds(forMilliseconds: saved)
        try await session.copy(.useCopy)
        let selection = try #require(session.engine.externalSubtitleTimingSelection)
        // Reset is an explicit zero; "use title default" has nothing to return to.
        #expect(!session.engine.setExternalSubtitleTiming(nil, for: selection))
        #expect(session.engine.setExternalSubtitleTiming(0, for: selection))
        let edit = try #require(session.engine.titleTimingFromEmbeddedCopy)
        #expect(edit.milliseconds == 0)
        #expect(textAt(1.2, session.engine) == "First local cue")
        try await save(edit.milliseconds, database, for: title)

        let reopened = try await AVSession(url: fixture())
        let restored = try await savedDelay(database, for: title)
        #expect(restored == 0)
        #expect(!reopened.restoresCopy(savedMilliseconds: restored))
    }

    @Test func captionsOffMakesNoCopyAndNothingBeforeTheFirstPictureOrInExpanded() async throws {
        let session = try await AVSession(url: fixture())
        #expect(!session.restoresCopy(savedMilliseconds: -300, captionsOn: false))
        #expect(session.restoresCopy(savedMilliseconds: -300))
        func restores(firstPicture: Bool = true, loadedTrack: Bool = false, direct: Bool = false,
                      canCopy: Bool = true, expanded: Bool = false) -> Bool {
            PlayerSubtitleSyncPolicy.restoresSavedTimingWithTextCopy(hasPlayedOnce: firstPicture, captionsOn: true,
                loadedTrackSelected: loadedTrack, canTimeDirectly: direct, canCopy: canCopy,
                savedMilliseconds: -300, isExpanded: expanded)
        }
        #expect(restores())
        #expect(!restores(firstPicture: false))
        #expect(!restores(loadedTrack: true))
        #expect(!restores(direct: true))
        #expect(!restores(canCopy: false))
        #expect(!restores(expanded: true))
        #expect(session.engine.subtitleTracks.isEmpty)
    }

    @Test func aDownloadedSubtitleKeepsItsOwnSessionTiming() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("CopyTiming-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("en-1.srt")
        try "1\n00:00:04,000 --> 00:00:08,000\nDownloaded line\n".write(to: url, atomically: true, encoding: .utf8)
        let subtitle = Subtitle(id: "opensub-1", language: "en", fileName: "en-1.srt",
                                url: url.absoluteString, format: .srt, fileId: 1)
        let engine = VPPlayerEngine()
        engine.embeddedCopyTimingFollowsTitle = true
        let prepared = try await PreparedExternalSubtitle.loadAsync(subtitle)
        let id = try engine.addPreparedExternalSubtitle(prepared, key: .localFile(subtitle.id))
        engine.selectSubtitleTrack(id)
        let selection = try #require(engine.externalSubtitleTimingSelection)
        #expect(!engine.externalSubtitleTimingFollowsTitle(for: selection))
        #expect(engine.setExternalSubtitleTiming(500, for: selection))
        let timing = try #require(engine.externalSubtitleTiming(for: selection))
        #expect(!timing.usesTitleDefault && timing.milliseconds == 500)
        #expect(engine.titleTimingFromEmbeddedCopy == nil)
        #expect(engine.subtitleOffset == 0)
    }

    @Test func aVPStudioPlayerDelayOnTheEmbeddedTrackIsAppliedAfterReopening() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let track = FixedTrack()

        // The same three nudges, saved the same way.
        var milliseconds = 0
        for _ in 0..<3 { milliseconds = PlayerSubtitleSyncPolicy.adjusted(milliseconds, by: -PlayerSubtitleSyncPolicy.fineStepMilliseconds) }
        #expect(milliseconds == -300)
        try await save(milliseconds, database, for: title)

        func open(_ key: String?) async throws -> VPSubtitleModel {
            let restored = try await savedDelay(database, for: key)
            let model = VPSubtitleModel()
            model.setTracks([track])
            model.select(track)
            model.delay = PlayerSubtitleSyncPolicy.embeddedDelay(
                offsetSeconds: PlayerSubtitleSyncPolicy.offsetSeconds(forMilliseconds: restored), track: track)
            return model
        }
        func text(_ model: VPSubtitleModel, at time: TimeInterval) -> String? {
            model.update(at: time)
            return model.parts.first?.text?.string
        }
        let reopened = try await open(title)
        #expect(text(reopened, at: 1.3) == nil)
        #expect(text(reopened, at: 1.5) == "First local cue")
        #expect(text(reopened, at: 2.5) == "First local cue")

        let other = try await open(otherTitle)
        #expect(other.delay == 0)
        #expect(text(other, at: 1.2) == "First local cue")
        #expect(text(other, at: 2.5) == nil)

        try await save(0, database, for: title)
        let afterReset = try await open(title)
        #expect(afterReset.delay == 0)
        #expect(text(afterReset, at: 2.5) == nil)
    }
}
